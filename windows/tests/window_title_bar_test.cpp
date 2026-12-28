#include "../runner/window_title_bar.h"

#include <dwmapi.h>
#include <windowsx.h>
#include <cstdio>
#include <cstdlib>
#include <limits>

#include <UIAutomation.h>
#include <wrl/client.h>
#include <thread>
namespace {
using Microsoft::WRL::ComPtr;

int checks = 0;
#define CHECK(test)                                           \
  do {                                                        \
    ++checks;                                                 \
    if (!(test)) {                                            \
      std::fprintf(stderr, "line %d: %s\n", __LINE__, #test); \
      std::exit(1);                                           \
    }                                                         \
  } while (false)

using grchat::TitleBarLayout;
using grchat::TitleBarState;
using grchat::WindowTitleBar;
using Support = WindowTitleBar::Support;
Support fixture_support = Support::enabled;

struct MemoryStore final : grchat::PlacementStore {
  grchat::SavedPlacement last{};

  bool Read(grchat::SavedPlacement&) override { return false; }
  bool Write(const grchat::SavedPlacement& value) override {
    last = value;
    return true;
  }
};

struct Fixture {
  MemoryStore store{};
  grchat::WindowGeometry geometry{[](HMONITOR) { return GetDpiForSystem(); },
                                  store};
  WindowTitleBar bar{geometry, [](HWND window) {
                       return fixture_support == Support::enabled
                                  ? WindowTitleBar::SystemSupport(window)
                                  : fixture_support;
                     }};
  HWND child = nullptr;
  UINT command = 0;
  LPARAM argument = 0;
};

LRESULT CALLBACK WindowProc(HWND hwnd, UINT message, WPARAM w, LPARAM l) {
  if (message == WM_NCCREATE) {
    auto params = reinterpret_cast<CREATESTRUCT*>(l);
    SetWindowLongPtrW(hwnd, GWLP_USERDATA,
                      reinterpret_cast<LONG_PTR>(params->lpCreateParams));
  }
  auto f = reinterpret_cast<Fixture*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  if (f) {
    if (auto result = f->bar.Handle(message, w, l)) {
      return *result;
    }
    f->geometry.Observe(hwnd, message, w);
    switch (message) {
      case WM_SYSCOMMAND:
        // Verify commands without triggering any OS menu or desktop action.
        f->command = static_cast<UINT>(w & 0xfff0);
        f->argument = l;
        return 0;
      case WM_GETMINMAXINFO:
        f->geometry.Constrain(hwnd, *reinterpret_cast<MINMAXINFO*>(l));
        return 0;
      case WM_SIZE:
        if (f->child) {
          RECT client{};
          GetClientRect(hwnd, &client);
          MoveWindow(f->child, 0, 0, client.right, client.bottom, TRUE);
          f->bar.ChildResized();
        }
        break;
    }
  }
  return DefWindowProcW(hwnd, message, w, l);
}

void CheckLayout() {
  TitleBarLayout layout{true, 38, 0, 104, 48, 144};
  CHECK(layout.Valid());
  CHECK(!layout.Interactive(47.99, 262));
  CHECK(layout.Interactive(48, 262));
  CHECK(layout.Interactive(143.99, 262));
  CHECK(!layout.Interactive(144, 262));
  CHECK(!layout.Interactive(157.99, 262));
  CHECK(layout.Interactive(158, 262));
  CHECK(layout.Interactive(261.99, 262));
  CHECK(!layout.Interactive(262, 262));
  layout.end = 0;
  CHECK(!layout.Interactive(158, 262));
  layout.start = 28;
  CHECK(layout.Interactive(0, 262));
  CHECK(!layout.Interactive(28, 262));
  layout.center_end = 12;
  CHECK(!layout.Valid());
  layout.center_end = std::numeric_limits<double>::quiet_NaN();
  CHECK(!layout.Valid());
  layout = {};
  layout.height = 35;
  CHECK(!layout.Valid());
  layout.height = 41;
  CHECK(!layout.Valid());
  layout = {};
  layout.end = std::numeric_limits<double>::infinity();
  CHECK(!layout.Valid());
  TitleBarState first{"active", true, 144, 57, 600, 393, 600};
  auto wider = first;
  wider.client_width += 90;
  wider.controls_left += 90;
  wider.controls_right += 90;
  CHECK(first.Equivalent(wider));
  wider.controls_left -= 1;
  CHECK(!first.Equivalent(wider));
  CHECK(first.Logical(393) == 262);
}

LPARAM ClientPoint(HWND window, int x, int y) {
  POINT pt{x, y};
  CHECK(ClientToScreen(window, &pt));
  return MAKELPARAM(pt.x, pt.y);
}

void CheckMenu(HWND window, Fixture& f, LPARAM position) {
  const auto menu = GetSystemMenu(window, FALSE);
  CHECK(menu);
  const int commands[] = {SC_CLOSE,    SC_RESTORE, SC_MAXIMIZE,
                          SC_MINIMIZE, SC_SIZE,    SC_MOVE};
  for (const int command : commands) {
    WCHAR label[256]{};
    CHECK(GetMenuStringW(menu, command, label, 256, MF_BYCOMMAND) > 0);
  }
  f.command = 0;
  SendMessageW(window, WM_NCLBUTTONDBLCLK, HTCAPTION, position);
  CHECK(f.command == SC_MAXIMIZE);
  f.command = 0;
  SendMessageW(f.child, WM_SYSKEYDOWN, VK_SPACE, 1LL << 29);
  SendMessageW(f.child, WM_SYSKEYDOWN, VK_SPACE, 3LL << 29);
  SendMessageW(f.child, WM_SYSCHAR, L' ', 1LL << 29);
  MSG msg{};
  CHECK(PeekMessageW(&msg, window, WM_SYSCOMMAND, WM_SYSCOMMAND, PM_REMOVE));
  DispatchMessageW(&msg);
  CHECK(f.command == SC_KEYMENU && f.argument == L' ');
  CHECK(!PeekMessageW(&msg, window, WM_SYSCOMMAND, WM_SYSCOMMAND, PM_REMOVE));
}

void CheckButtons(HWND window, HWND child) {
  TITLEBARINFOEX info{};
  info.cbSize = sizeof(info);
  SendMessageW(window, WM_GETTITLEBARINFOEX, 0,
               reinterpret_cast<LPARAM>(&info));
  const int indexes[] = {2, 3, 5};
  const LRESULT expected[] = {HTMINBUTTON, HTMAXBUTTON, HTCLOSE};
  HRGN shape = CreateRectRgn(0, 0, 0, 0);
  CHECK(GetWindowRgn(child, shape) != ERROR);
  for (int i = 0; i < 3; ++i) {
    const auto& rect = info.rgrect[indexes[i]];
    CHECK(!IsRectEmpty(&rect));
    POINT center{(rect.left + rect.right) / 2, (rect.top + rect.bottom) / 2};
    const auto position = MAKELPARAM(center.x, center.y);
    CHECK(SendMessageW(window, WM_NCHITTEST, 0, position) == expected[i]);
    CHECK(ScreenToClient(child, &center));
    CHECK(!PtInRegion(shape, center.x, center.y));
    CHECK(PtInRegion(shape, center.x, center.y + 100));
  }
  CHECK(DeleteObject(shape));
  SendMessageW(window, WM_NCMOUSELEAVE, 0, 0);
}

void CheckAccessibility(HWND hwnd) {
  HANDLE ready = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  int buttons = 0, labels = 0, invoke = 0;
  std::thread worker([&] {
    const HRESULT init = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    if (SUCCEEDED(init)) {
      {
        ComPtr<IUIAutomation> automation;
        ComPtr<IUIAutomationElement> root;
        ComPtr<IUIAutomationElementArray> controls;
        ComPtr<IUIAutomationCondition> criterion;
        VARIANT kind{};
        kind.vt = VT_I4;
        kind.lVal = UIA_ButtonControlTypeId;
        if (SUCCEEDED(CoCreateInstance(CLSID_CUIAutomation, nullptr,
                                       CLSCTX_INPROC_SERVER,
                                       IID_PPV_ARGS(&automation))) &&
            SUCCEEDED(automation->ElementFromHandle(hwnd, &root)) && root &&
            SUCCEEDED(automation->CreatePropertyCondition(
                UIA_ControlTypePropertyId, kind, &criterion)) &&
            SUCCEEDED(root->FindAll(TreeScope_Descendants, criterion.Get(),
                                    &controls)) &&
            controls) {
          controls->get_Length(&buttons);
          for (int i = 0; i < buttons; ++i) {
            ComPtr<IUIAutomationElement> node;
            if (FAILED(controls->GetElement(i, &node)) || !node) continue;
            BSTR label = nullptr;
            if (SUCCEEDED(node->get_CurrentName(&label)) &&
                SysStringLen(label) > 0)
              ++labels;
            SysFreeString(label);
            ComPtr<IUnknown> pattern;
            if (SUCCEEDED(
                    node->GetCurrentPattern(UIA_InvokePatternId, &pattern)) &&
                pattern)
              ++invoke;
          }
        }
      }
      CoUninitialize();
    }
    SetEvent(ready);
  });
  const auto start = GetTickCount64();
  while (WaitForSingleObject(ready, 0) != WAIT_OBJECT_0) {
    if (GetTickCount64() - start > 12000) ExitProcess(24);
    MsgWaitForMultipleObjectsEx(1, &ready, 100, QS_ALLINPUT,
                                MWMO_INPUTAVAILABLE);
    MSG msg{};
    while (PeekMessageW(&msg, nullptr, 0, 0, PM_REMOVE)) {
      TranslateMessage(&msg);
      DispatchMessageW(&msg);
    }
  }
  worker.join();
  CloseHandle(ready);
  std::printf("  UIA buttons=%d labels=%d invoke=%d\n", buttons, labels,
              invoke);
  CHECK(buttons >= 3 && labels >= 3 && invoke >= 3);
}

void CheckDesktop() {
  WNDCLASSW cls{};
  cls.lpfnWndProc = WindowProc;
  cls.hInstance = GetModuleHandle(nullptr);
  cls.lpszClassName = L"GRChatDwmTest";
  cls.style = CS_HREDRAW | CS_VREDRAW;
  CHECK(RegisterClassW(&cls));

  // DWM requires a logically shown window. Keep this synthetic owned HWND
  // outside every display, without activation or a taskbar entry.
  const int left = GetSystemMetrics(SM_XVIRTUALSCREEN) - 3000;
  const int top = GetSystemMetrics(SM_YVIRTUALSCREEN) - 3000;
  CHECK(left >= -31000 && top >= -31000);
  HWND owner =
      CreateWindowExW(WS_EX_NOACTIVATE, L"STATIC", L"", WS_POPUP, left, top, 10,
                      10, nullptr, nullptr, cls.hInstance, nullptr);
  CHECK(owner);
  Fixture f;
  HWND h = CreateWindowExW(WS_EX_NOACTIVATE, cls.lpszClassName,
                           L"GRChat synthetic", WS_OVERLAPPEDWINDOW, left, top,
                           900, 1080, owner, nullptr, cls.hInstance, &f);
  CHECK(h);
  CHECK(f.geometry.EnablePlacement(h));
  CHECK(SetWindowPos(h, nullptr, left, top, 900, 1080,
                     SWP_NOZORDER | SWP_NOACTIVATE));
  RECT bounds{}, client{};
  CHECK(GetWindowRect(h, &bounds));
  CHECK(!MonitorFromRect(&bounds, MONITOR_DEFAULTTONULL));
  CHECK(GetClientRect(h, &client));
  cls.lpszClassName = L"GRChatDwmChild";
  cls.lpfnWndProc = DefWindowProcW;
  CHECK(RegisterClassW(&cls));
  f.child = CreateWindowExW(0, cls.lpszClassName, L"", WS_CHILD | WS_VISIBLE, 0,
                            0, client.right, client.bottom, h, nullptr,
                            cls.hInstance, nullptr);
  CHECK(f.child);
  f.bar.Attach(h, f.child);
  int notifications = 0;
  TitleBarState changed{};
  f.bar.SetNotify([&](const TitleBarState& update) {
    ++notifications;
    changed = update;
  });
  TitleBarLayout layout{true, 38, 0, 104, 48, 144};
  layout.dark = true;
  layout.caption = RGB(28, 38, 51);
  CHECK(!f.bar.Configure(layout).active);
  CHECK(SetWindowPos(h, nullptr, 0, 0, 0, 0,
                     SWP_NOSIZE | SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE |
                         SWP_SHOWWINDOW));
  DwmFlush();
  CHECK(notifications == 1 && changed.active);
  auto state = f.bar.Configure(layout);
  std::printf("DWM status %s, dpi %u, height %ld, reserved %ld\n", state.reason,
              state.dpi, state.height,
              state.client_width - state.controls_left);
  CHECK(state.active);
  CHECK(state.height == MulDiv(38, state.dpi, 96) ||
        state.height == MulDiv(38, state.dpi, 96) + 1);
  CHECK(GetWindowRect(h, &bounds));
  CHECK(!MonitorFromRect(&bounds, MONITOR_DEFAULTTONULL));
  RECT resized{};
  CHECK(GetClientRect(h, &resized));
  CHECK(resized.bottom - state.height == client.bottom);
  CHECK(resized.right == client.right);
  f.geometry.Observe(h, WM_CLOSE, 0);
  CHECK(f.store.last.Valid() && f.store.last.client.cy == client.bottom);
  CheckButtons(h, f.child);
  const auto dpi = GetDpiForWindow(h);
  const int y = MulDiv(20, dpi, 96);
  LPARAM drag = ClientPoint(h, MulDiv(20, dpi, 96), y);
  CHECK(SendMessageW(h, WM_NCHITTEST, 0, drag) == HTCAPTION);
  CHECK(SendMessageW(f.child, WM_NCHITTEST, 0, drag) == HTTRANSPARENT);
  const auto center = ClientPoint(h, MulDiv(80, dpi, 96), y);
  CHECK(SendMessageW(h, WM_NCHITTEST, 0, center) == HTCLIENT);
  CHECK(SendMessageW(f.child, WM_NCHITTEST, 0, center) == HTCLIENT);
  const auto update = ClientPoint(h, state.controls_left - 5, y);
  CHECK(SendMessageW(h, WM_NCHITTEST, 0, update) == HTCLIENT);
  CHECK(SendMessageW(h, WM_NCHITTEST, 0, ClientPoint(h, 150, 1)) == HTTOP);
  CHECK(SendMessageW(h, WM_NCHITTEST, 0, ClientPoint(h, 1, 1)) == HTTOPLEFT);
  CHECK(SendMessageW(h, WM_NCHITTEST, 0, ClientPoint(h, -2, 200)) == HTLEFT);
  CHECK(SendMessageW(h, WM_NCHITTEST, 0,
                     ClientPoint(h, client.right + 2, 200)) == HTRIGHT);
  CHECK(SendMessageW(h, WM_NCHITTEST, 0,
                     ClientPoint(h, 200, resized.bottom + 2)) == HTBOTTOM);
  CHECK(SendMessageW(h, WM_NCHITTEST, 0,
                     ClientPoint(h, resized.right + 2, 0)) == HTTOPRIGHT);
  CHECK(SendMessageW(h, WM_NCHITTEST, 0,
                     ClientPoint(h, -2, resized.bottom + 2)) == HTBOTTOMLEFT);
  CHECK(SendMessageW(h, WM_NCHITTEST, 0,
                     ClientPoint(h, resized.right + 2, resized.bottom + 2)) ==
        HTBOTTOMRIGHT);
  CHECK(SendMessageW(h, WM_NCHITTEST, 0,
                     ClientPoint(h, 100, state.height + 5)) == HTCLIENT);
  CheckMenu(h, f, drag);
  CheckAccessibility(h);
  // Inject the environment result locally. No system preferences change.
  const auto switch_to = [&](Support next) {
    fixture_support = next;
    SendMessageW(h, WM_SETTINGCHANGE, SPI_SETHIGHCONTRAST, 0);
    SendMessageW(h, WM_TIMER, reinterpret_cast<UINT_PTR>(&f.bar), 0);
  };
  switch_to(Support::high_contrast);
  CHECK(!changed.active && lstrcmpA(changed.reason, "highContrast") == 0);
  CHECK(GetClientRect(h, &resized) && EqualRect(&resized, &client));
  switch_to(Support::no_composition);
  CHECK(!changed.active && lstrcmpA(changed.reason, "dwmUnavailable") == 0);
  switch_to(Support::enabled);
  CHECK(changed.active && changed.height == state.height);
  CHECK(notifications == 4);
  switch_to(Support::enabled);
  CHECK(notifications == 4);
  CheckButtons(h, f.child);
  auto idle = layout;
  idle.center_start = idle.center_end = idle.end = 0;
  CHECK(f.bar.Configure(idle).active);
  CHECK(SendMessageW(h, WM_NCHITTEST, 0, center) == HTCAPTION);
  CHECK(SendMessageW(h, WM_NCHITTEST, 0, update) == HTCAPTION);
  for (int i = 0; i < 10; ++i) {
    CHECK(!f.bar.Configure({}).active);
    CHECK(GetClientRect(h, &resized));
    CHECK(EqualRect(&client, &resized));
    CHECK(f.bar.Configure(layout).active);
    CHECK(GetClientRect(h, &resized));
    CHECK(resized.bottom - state.height == client.bottom);
  }
  const DWORD gdi = GetGuiResources(GetCurrentProcess(), GR_GDIOBJECTS);
  for (int i = 0; i < 96; ++i) {
    CHECK(SetWindowPos(h, nullptr, 0, 0, 900 + (i % 24) * 15, 1080,
                       SWP_NOACTIVATE | SWP_NOMOVE | SWP_NOZORDER));
  }
  const DWORD after = GetGuiResources(GetCurrentProcess(), GR_GDIOBJECTS);
  std::printf("GDI %lu -> %lu after 96 size changes\n", gdi, after);
  CHECK(after <= gdi + 1);
  CHECK(notifications == 4);
  CHECK(SetWindowPos(h, nullptr, 0, 0, 1, 1,
                     SWP_NOACTIVATE | SWP_NOMOVE | SWP_NOZORDER));
  CHECK(GetClientRect(h, &resized));
  CHECK(resized.right == MulDiv(400, dpi, 96));
  CHECK(resized.bottom == MulDiv(600, dpi, 96) + state.height);
  state = f.bar.Configure(layout);
  std::printf("minimum %.2f x %.2f dp, controls %.2f to %.2f dp\n",
              state.Logical(resized.right),
              state.Logical(resized.bottom - state.height),
              state.Logical(state.controls_left),
              state.Logical(state.controls_right));
  CheckButtons(h, f.child);
  CheckAccessibility(h);
  f.geometry.Observe(h, WM_CLOSE, 0);
  CHECK(f.store.last.client.cy == MulDiv(600, dpi, 96));
  CHECK(!f.bar.Configure({}).active);
  HRGN empty = CreateRectRgn(0, 0, 0, 0);
  CHECK(GetWindowRgn(f.child, empty) == ERROR);
  const auto hide = [&] {
    ShowWindow(h, SW_HIDE);
    CHECK(!IsWindowVisible(h));
  };
  const auto show = [&] {
    ShowWindow(h, SW_SHOWNOACTIVATE);
    CHECK(IsWindowVisible(h));
    CHECK(GetWindowRect(h, &bounds));
    CHECK(!MonitorFromRect(&bounds, MONITOR_DEFAULTTONULL));
    DwmFlush();
  };
  // No forced visibility changes for a late request. The next normal
  // restore from the tray is the first safe point for an extended frame.
  hide();
  show();
  CHECK(!f.bar.Configure(layout).active);
  CHECK(IsWindowVisible(h));
  CHECK(GetWindowRgn(f.child, empty) == ERROR);
  hide();
  show();
  CHECK(changed.active && f.bar.Configure(layout).active);
  CheckButtons(h, f.child);
  CheckAccessibility(h);
  hide();
  show();
  CHECK(f.bar.Configure(layout).active);
  CheckButtons(h, f.child);
  // A real compositor reset invalidates the first frame even if a subsequent
  // capability query succeeds. Keep the system frame until shown again.
  SendMessageW(h, WM_DWMCOMPOSITIONCHANGED, 0, 0);
  SendMessageW(h, WM_TIMER, reinterpret_cast<UINT_PTR>(&f.bar), 0);
  CHECK(!changed.active && lstrcmpA(changed.reason, "pending") == 0);
  CHECK(GetWindowRgn(f.child, empty) == ERROR);
  hide();
  fixture_support = Support::high_contrast;
  show();
  CHECK(!changed.active && lstrcmpA(changed.reason, "highContrast") == 0);
  CHECK(GetWindowRgn(f.child, empty) == ERROR);
  hide();
  fixture_support = Support::enabled;
  layout.dark = false;
  layout.caption = RGB(218, 230, 241);
  CHECK(!f.bar.Configure(layout).active);
  show();
  CHECK(changed.active && f.bar.Configure(layout).active);
  CheckButtons(h, f.child);
  CheckAccessibility(h);
  CHECK(GetClientRect(h, &resized));
  CHECK(resized.right == MulDiv(400, dpi, 96));
  CHECK(resized.bottom == MulDiv(600, dpi, 96) + state.height);
  CHECK(!f.bar.Configure({}).active);
  CHECK(DeleteObject(empty));
  f.bar.Detach();
  CHECK(DestroyWindow(h));
  CHECK(DestroyWindow(owner));
  CHECK(UnregisterClassW(cls.lpszClassName, cls.hInstance));
  CHECK(UnregisterClassW(L"GRChatDwmTest", cls.hInstance));
}

}  // namespace

int main() {
  CHECK(SetProcessDpiAwarenessContext(
      DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2));
  CheckLayout();
  CheckDesktop();
  std::printf("%d title bar checks passed\n", checks);
  return 0;
}
