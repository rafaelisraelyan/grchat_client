#include "../runner/window_geometry.h"

#include <cstdio>
#include <cstdlib>
#include <initializer_list>

namespace {

using grchat::SavedPlacement;
using grchat::WindowGeometry;
using grchat::WindowMetrics;

int checks = 0;
#define CHECK(test)                                                           \
  do {                                                                        \
    ++checks;                                                                 \
    if (!(test)) {                                                            \
      std::fprintf(stderr, "line %d: %s\n", __LINE__, #test);                 \
      std::exit(1);                                                           \
    }                                                                         \
  } while (false)

void CheckMinimum() {
  struct Case {
    UINT dpi;
    LONG width;
    LONG height;
    LONG title;
  };
  const Case cases[] = {{96, 400, 600, 38}, {120, 500, 750, 48},
                        {144, 600, 900, 57}, {168, 700, 1050, 67},
                        {192, 800, 1200, 76}};
  for (const auto& test : cases) {
    RECT frame{};
    CHECK(AdjustWindowRectExForDpi(&frame, WS_OVERLAPPEDWINDOW, FALSE, 0,
                                  test.dpi));
    const SIZE decoration{frame.right - frame.left, frame.bottom - frame.top};
    WindowMetrics m{{-3200, 80, 0, 2080}, test.dpi, decoration};
    CHECK(m.Minimum().cx == test.width + decoration.cx);
    CHECK(m.Minimum().cy == test.height + decoration.cy);
    m.title_dp = 38;
    CHECK(m.Minimum().cy == test.height + test.title + decoration.cy);
    const RECT below = m.Fit({-300, -20, -280, -10});
    CHECK(below.right == 0 && below.top == 80);
    CHECK(below.bottom - below.top == m.Minimum().cy);
    const RECT larger = m.Fit({-8500, -6000, 8000, 7500});
    CHECK(EqualRect(&larger, &m.work));
    // Keep an active drag free to cross the edge between monitors.
    const RECT dragging = m.Fit({-100, -500, 1000, 50}, true);
    CHECK(dragging.left == -100 && dragging.top == -500);
    for (const LONG height : {test.height, test.height - 70}) {
      m.work.bottom = m.work.top + height;
      CHECK(m.Minimum().cy == height);
      const auto shrunken = m.Fit({200, 320, 700, 1500});
      CHECK(shrunken.top == m.work.top && shrunken.bottom == m.work.bottom);
    }
    m.work.right = m.work.left + test.width - 30;
    CHECK(m.Minimum().cx == test.width - 30);
    std::printf("%u dpi, client %ldx%ld, native frame +%ldx%ld, "
                "optional title +%ld\n",
                test.dpi, test.width, test.height, decoration.cx, decoration.cy,
                test.title);
  }
}

SavedPlacement Example() {
  return {1, 120, {-2560, 80}, {100, 50}, {750, 825}, 0, L"removed"};
}

void CheckRestore() {
  auto s = Example();
  CHECK(s.Valid());
  const WindowMetrics target{{-1920, 60, 0, 1280}, 144, {24, 58}};
  const auto scaled = s.Restore(target);
  CHECK(scaled.left == -1800 && scaled.top == 120);
  CHECK(scaled.right - scaled.left == 900 + 24);
  CHECK(scaled.bottom - scaled.top == 990 + 58);
  const WindowMetrics reduced{{80, 0, 790, 820}, 144, {24, 58}};
  const auto moved = s.Restore(reduced);
  CHECK(EqualRect(&moved, &reduced.work));
  s.offset = {-8000, -700};
  const auto clipped = s.Restore(target);
  CHECK(clipped.left == -1920 && clipped.top == 60);
  s.version++;
  CHECK(!s.Valid());
  s = Example();
  s.dpi = 0;
  CHECK(!s.Valid());
  s = Example();
  s.client.cx = -1;
  CHECK(!s.Valid());
  s = Example();
  s.anchor.y = LONG_MAX;
  CHECK(!s.Valid());
  s = Example();
  s.device[CCHDEVICENAME - 1] = L'x';
  CHECK(!s.Valid());
  s = Example();
  s.maximized = 2;
  CHECK(!s.Valid());
}

class MemoryStore final : public grchat::PlacementStore {
 public:
  SavedPlacement stored{};
  int reads = 0;
  int writes = 0;
  bool writable = true;

  bool Read(SavedPlacement& value) override {
    ++reads;
    value = stored;
    return true;
  }
  bool Write(const SavedPlacement& value) override {
    ++writes;
    if (writable) {
      stored = value;
    }
    return writable;
  }
};

LRESULT CALLBACK WindowProc(HWND hwnd, UINT msg, WPARAM w, LPARAM l) {
  if (msg == WM_NCCREATE) {
    const auto params = reinterpret_cast<CREATESTRUCT*>(l);
    SetWindowLongPtrW(hwnd, GWLP_USERDATA,
                      reinterpret_cast<LONG_PTR>(params->lpCreateParams));
  }
  auto geometry = reinterpret_cast<WindowGeometry*>(
      GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  if (geometry) {
    geometry->Observe(hwnd, msg, w);
    // Simulate window_manager handling these before the runner.
    if (msg == WM_GETMINMAXINFO) {
      auto info = reinterpret_cast<MINMAXINFO*>(l);
      info->ptMinTrackSize = {1, 1};
      geometry->Constrain(hwnd, *info);
      return 0;
    }
    if (msg == WM_CLOSE || msg == WM_EXITSIZEMOVE) {
      return 0;
    }
  }
  return DefWindowProcW(hwnd, msg, w, l);
}

UINT MonitorDpi(HMONITOR) { return GetDpiForSystem(); }

HWND CreateHidden(WindowGeometry& geometry) {
  HWND hwnd = CreateWindowExW(0, L"GRChatGeometryTest", L"GRChat test",
                              WS_OVERLAPPEDWINDOW, 80, 60, 850, 900, nullptr,
                              nullptr, GetModuleHandle(nullptr), &geometry);
  CHECK(hwnd != nullptr && !IsWindowVisible(hwnd));
  return hwnd;
}

void CheckWindow() {
  WNDCLASSW cls{};
  cls.lpfnWndProc = WindowProc;
  cls.hInstance = GetModuleHandle(nullptr);
  cls.lpszClassName = L"GRChatGeometryTest";
  CHECK(RegisterClassW(&cls));

  MemoryStore store;
  WindowGeometry demo(&MonitorDpi, store);
  HWND hwnd = CreateHidden(demo);
  const UINT dpi = GetDpiForWindow(hwnd);
  MONITORINFO info{};
  info.cbSize = sizeof(info);
  CHECK(GetMonitorInfoW(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST),
                        &info));
  MINMAXINFO tracking{};
  SendMessageW(hwnd, WM_GETMINMAXINFO, 0, reinterpret_cast<LPARAM>(&tracking));
  CHECK(SetWindowPos(hwnd, nullptr, 0, 0, 1, 1,
                     SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOMOVE));
  RECT client{}, outer{};
  CHECK(GetClientRect(hwnd, &client) && GetWindowRect(hwnd, &outer));
  CHECK(outer.right - outer.left == tracking.ptMinTrackSize.x);
  CHECK(outer.bottom - outer.top == tracking.ptMinTrackSize.y);
  if (tracking.ptMinTrackSize.x < info.rcWork.right - info.rcWork.left) {
    CHECK(client.right == MulDiv(400, dpi, 96));
  }
  if (tracking.ptMinTrackSize.y < info.rcWork.bottom - info.rcWork.top) {
    CHECK(client.bottom == MulDiv(600, dpi, 96));
  }
  std::printf("hidden HWND %u dpi, work %ldx%ld, outer %ldx%ld, "
              "actual client %ldx%ld\n", dpi,
              info.rcWork.right - info.rcWork.left,
              info.rcWork.bottom - info.rcWork.top,
              outer.right - outer.left, outer.bottom - outer.top,
              client.right, client.bottom);
  SendMessageW(hwnd, WM_CLOSE, 0, 0);
  CHECK(DestroyWindow(hwnd));
  CHECK(store.reads == 0 && store.writes == 0);

  WindowGeometry app(&MonitorDpi, store);
  hwnd = CreateHidden(app);
  store.stored = Example();
  store.stored.version = 99;
  CHECK(app.EnablePlacement(hwnd));
  CHECK(app.EnablePlacement(hwnd));
  CHECK(store.reads == 1 && store.writes == 0);
  CHECK(app.FirstShowCommand() == SW_SHOW);
  SendMessageW(hwnd, WM_ENTERSIZEMOVE, 0, 0);
  for (int i = 0; i < 50; i++) {
    CHECK(SetWindowPos(hwnd, nullptr, 80 + i, 80, 1, 1,
                       SWP_NOZORDER | SWP_NOACTIVATE));
  }
  CHECK(store.writes == 0);
  SendMessageW(hwnd, WM_EXITSIZEMOVE, 0, 0);
  CHECK(store.writes == 1 && store.stored.Valid());
  CHECK(GetClientRect(hwnd, &client));
  CHECK(store.stored.client.cx == client.right);
  CHECK(store.stored.client.cy == client.bottom);
  const auto saved = store.stored;
  CHECK(GetWindowRect(hwnd, &outer));
  CHECK(DestroyWindow(hwnd));
  CHECK(store.writes == 1);

  WindowGeometry restart(&MonitorDpi, store);
  hwnd = CreateHidden(restart);
  CHECK(restart.EnablePlacement(hwnd));
  RECT restored{};
  CHECK(GetWindowRect(hwnd, &restored));
  CHECK(EqualRect(&outer, &restored));
  CHECK(SetWindowPos(hwnd, nullptr, 100000, 90000, 0, 0,
                     SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOSIZE));
  SendMessageW(hwnd, WM_DISPLAYCHANGE, 32, 0);
  CHECK(GetWindowRect(hwnd, &restored));
  MONITORINFO current{};
  current.cbSize = sizeof(current);
  CHECK(GetMonitorInfoW(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST),
                        &current));
  CHECK(restored.right <= current.rcWork.right &&
        restored.bottom <= current.rcWork.bottom);
  const RECT tiny{info.rcWork.left, info.rcWork.top,
                  info.rcWork.left + 10, info.rcWork.top + 10};
  restart.DpiChanged(hwnd, dpi, tiny);
  CHECK(GetWindowRect(hwnd, &restored));
  CHECK(restored.left == info.rcWork.left && restored.top == info.rcWork.top);
  store.writable = false;
  SendMessageW(hwnd, WM_CLOSE, 0, 0);
  CHECK(store.writes == 2 && IsWindow(hwnd));
  store.writable = true;
  CHECK(DestroyWindow(hwnd));
  CHECK(store.writes == 3);

  WindowGeometry missing(&MonitorDpi, store);
  hwnd = CreateHidden(missing);
  store.stored = saved;
  store.stored.maximized = 1;
  wcscpy_s(store.stored.device, L"removed");
  store.stored.offset = {90000, -10000};
  CHECK(missing.EnablePlacement(hwnd));
  CHECK(missing.FirstShowCommand() == SW_SHOWMAXIMIZED);
  CHECK(missing.FirstShowCommand() == SW_SHOW);
  CHECK(GetWindowRect(hwnd, &restored));
  CHECK(restored.right == info.rcWork.right && restored.top == info.rcWork.top);
  CHECK(!IsWindowVisible(hwnd));
  CHECK(DestroyWindow(hwnd));
  CHECK(store.stored.maximized == 1);

  MemoryStore deferred;
  WindowGeometry status(&MonitorDpi, deferred);
  hwnd = CreateHidden(status);
  CHECK(status.EnablePlacement(hwnd));
  SendMessageW(hwnd, WM_TIMER, 7, 0);
  CHECK(deferred.writes == 0);
  SendMessageW(hwnd, WM_TIMER, reinterpret_cast<WPARAM>(&status), 0);
  CHECK(deferred.writes == 1);
  const auto normal = deferred.stored;
  const auto style = GetWindowLongPtrW(hwnd, GWL_STYLE);
  SetWindowLongPtrW(hwnd, GWL_STYLE, style | WS_MAXIMIZE);
  CHECK(IsZoomed(hwnd));
  status.Observe(hwnd, WM_WINDOWPOSCHANGED, 0);
  status.Observe(hwnd, WM_CLOSE, 0);
  CHECK(deferred.stored.maximized == 1);
  CHECK(deferred.stored.client.cx == normal.client.cx &&
        deferred.stored.client.cy == normal.client.cy);
  SetWindowLongPtrW(hwnd, GWL_STYLE, style | WS_MINIMIZE);
  CHECK(IsIconic(hwnd));
  status.Observe(hwnd, WM_WINDOWPOSCHANGED, 0);
  status.Observe(hwnd, WM_CLOSE, 0);
  CHECK(deferred.stored.maximized == 1 && deferred.writes == 2);
  SetWindowLongPtrW(hwnd, GWL_STYLE, style);
  SendMessageW(hwnd, WM_ENTERSIZEMOVE, 0, 0);
  CHECK(SetWindowPos(hwnd, nullptr, info.rcWork.left, info.rcWork.top - 10,
                     0, 0, SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOSIZE));
  SendMessageW(hwnd, WM_SETTINGCHANGE, SPI_SETWORKAREA, 0);
  CHECK(GetWindowRect(hwnd, &restored));
  CHECK(restored.top == info.rcWork.top - 10);
  SendMessageW(hwnd, WM_EXITSIZEMOVE, 0, 0);
  CHECK(GetWindowRect(hwnd, &restored));
  CHECK(restored.top == info.rcWork.top);
  CHECK(deferred.stored.maximized == 0 && deferred.writes == 3);
  CHECK(!IsWindowVisible(hwnd));
  CHECK(DestroyWindow(hwnd));
  CHECK(UnregisterClassW(cls.lpszClassName, cls.hInstance));
}

}  // namespace

int main() {
  CHECK(SetProcessDpiAwarenessContext(
      DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2));
  CheckMinimum();
  CheckRestore();
  CheckWindow();
  std::printf("%d checks passed\n", checks);
  return 0;
}
