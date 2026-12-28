#include "window_title_bar.h"

#include <commctrl.h>
#include <dwmapi.h>
#include <windowsx.h>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <utility>

namespace grchat {
namespace {

// The project also builds against SDKs predating the Windows 11 names.
constexpr DWORD kDarkMode = 20;      // DWMWA_USE_IMMERSIVE_DARK_MODE
constexpr DWORD kCaptionColor = 35;  // DWMWA_CAPTION_COLOR
constexpr COLORREF kDefaultCaption = 0xffffffffu;  // DWMWA_COLOR_DEFAULT
constexpr int kButtons[] = {2, 3, 5};  // TITLEBARINFOEX, screen coordinates.
constexpr LRESULT kHit[] = {HTMINBUTTON, HTMAXBUTTON, HTCLOSE};

bool HighContrast() {
  HIGHCONTRASTW settings{};
  settings.cbSize = sizeof(settings);
  return !SystemParametersInfoW(SPI_GETHIGHCONTRAST, settings.cbSize, &settings,
                                0) ||
         (settings.dwFlags & HCF_HIGHCONTRASTON) != 0;
}

bool Extend(HWND window, LONG height) {
  const MARGINS margins{0, 0, height, 0};
  return SUCCEEDED(DwmExtendFrameIntoClientArea(window, &margins));
}

LONG TopBorder(UINT dpi) {
  return GetSystemMetricsForDpi(SM_CYSIZEFRAME, dpi) +
         GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi);
}

}  // namespace

bool TitleBarLayout::Valid() const {
  const auto coordinate = [](double n) { return std::isfinite(n) && n >= 0; };
  return height >= 36 && height <= 40 && coordinate(start) && coordinate(end) &&
         coordinate(center_start) && coordinate(center_end) &&
         center_start <= center_end;
}

bool TitleBarLayout::Interactive(double x, double controls_left) const {
  return x >= 0 && x < controls_left &&
         (x < start || x >= controls_left - end ||
          (x >= center_start && x < center_end));
}

bool TitleBarState::Equivalent(const TitleBarState& other) const {
  // Flutter already has the client width. Resizing alone does not require
  // a platform channel message unless the actual trailing inset changed.
  return active == other.active && std::strcmp(reason, other.reason) == 0 &&
         height == other.height && dpi == other.dpi &&
         client_width - controls_left ==
             other.client_width - other.controls_left &&
         client_width - controls_right ==
             other.client_width - other.controls_right;
}

void WindowTitleBar::Attach(HWND window, HWND child) {
  window_ = window;
  child_ = child;
}

void WindowTitleBar::SetNotify(Notify notify) { notify_ = std::move(notify); }

void WindowTitleBar::Detach() {
  notify_ = nullptr;
  if (scheduled_) {
    KillTimer(window_, reinterpret_cast<UINT_PTR>(this));
    scheduled_ = false;
  }
  ResetChild();
  ResetTheme();
  priming_ = primed_ = active_ = false;
  layout_.enabled = false;
  window_ = child_ = nullptr;
}

TitleBarState WindowTitleBar::Configure(const TitleBarLayout& layout) {
  const bool update_frame =
      !active_ || !layout.enabled || layout_.height != layout.height ||
      layout_.dark != layout.dark || layout_.caption != layout.caption;
  layout_ = layout.Valid() ? layout : TitleBarLayout{};
  if (update_frame || !layout_.enabled) {
    Refresh();
  }
  sent_ = state_;
  return state_;
}

void WindowTitleBar::Publish() {
  if (!state_.Equivalent(sent_)) {
    sent_ = state_;
    if (notify_) {
      notify_(sent_);
    }
  }
}

void WindowTitleBar::Schedule() {
  if (!scheduled_ && !updating_ && layout_.enabled && window_) {
    scheduled_ =
        SetTimer(window_, reinterpret_cast<UINT_PTR>(this), 40, nullptr) != 0;
  }
}

void WindowTitleBar::Deactivate(const char* reason) {
  if (scheduled_) {
    KillTimer(window_, reinterpret_cast<UINT_PTR>(this));
    scheduled_ = false;
  }
  const bool was_active = active_ || priming_;
  priming_ = false;
  ResetTheme();
  active_ = false;
  ResetChild();
  if (was_active) {
    updating_ = true;
    Extend(window_, 0);
    geometry_.SetTitleHeight(window_, 0);
    updating_ = false;
  }
  state_ = {};
  state_.reason = reason;
}

WindowTitleBar::Support WindowTitleBar::SystemSupport(HWND window) {
  if (HighContrast()) {
    return Support::high_contrast;
  }
  BOOL composition = FALSE;
  if (FAILED(DwmIsCompositionEnabled(&composition)) || !composition) {
    return Support::no_composition;
  }
  const auto style = GetWindowLongPtrW(window, GWL_STYLE);
  if ((style & WS_OVERLAPPEDWINDOW) != WS_OVERLAPPEDWINDOW ||
      (GetWindowLongPtrW(window, GWL_EXSTYLE) & WS_EX_LAYOUTRTL)) {
    return Support::unsupported;
  }
  return Support::enabled;
}

void WindowTitleBar::BeginShow(WINDOWPOS& position) {
  if (updating_ || priming_ || !(position.flags & SWP_SHOWWINDOW) ||
      IsWindowVisible(window_) || !child_) {
    return;
  }
  primed_ = false;
  if (check_support_(window_) != Support::enabled || !ApplyTheme()) {
    return;
  }
  const UINT dpi = GetDpiForWindow(window_);
  const auto height = static_cast<LONG>(std::ceil(layout_.height * dpi / 96.0));
  if (!dpi || !Extend(window_, height)) {
    ResetTheme();
    return;
  }
  // Start the first visible frame with a full client. On some DWM builds
  // a partial frame here reports hit targets but paints no caption glyphs.
  priming_ = true;
  position.flags |= SWP_FRAMECHANGED;
}

void WindowTitleBar::FinishShow() {
  if (!IsWindowVisible(window_) || IsIconic(window_)) {
    Deactivate("pending");
  } else {
    Refresh();
  }
  Publish();
}

bool WindowTitleBar::ApplyTheme() {
  if (!layout_.dark && !layout_.caption) {
    ResetTheme();
    return true;
  }
  if (!themed_) {
    if (FAILED(DwmGetWindowAttribute(window_, kDarkMode, &native_dark_,
                                     sizeof(native_dark_)))) {
      return false;
    }
    // Reading an unset caption can fail with E_INVALIDARG. Restore the
    // system default used by the runner unless an override was readable.
    if (FAILED(DwmGetWindowAttribute(window_, kCaptionColor, &native_caption_,
                                     sizeof(native_caption_)))) {
      native_caption_ = kDefaultCaption;
    }
    themed_ = true;
  }
  const BOOL dark = layout_.dark.value_or(native_dark_ != FALSE);
  const COLORREF caption = layout_.caption.value_or(native_caption_);
  if (FAILED(DwmSetWindowAttribute(window_, kDarkMode, &dark, sizeof(dark))) ||
      FAILED(DwmSetWindowAttribute(window_, kCaptionColor, &caption,
                                   sizeof(caption)))) {
    ResetTheme();
    return false;
  }
  return true;
}

void WindowTitleBar::ResetTheme() {
  if (themed_) {
    DwmSetWindowAttribute(window_, kCaptionColor, &native_caption_,
                          sizeof(native_caption_));
    DwmSetWindowAttribute(window_, kDarkMode, &native_dark_,
                          sizeof(native_dark_));
    themed_ = false;
  }
}

void WindowTitleBar::Refresh() {
  if (!layout_.enabled) {
    Deactivate("disabled");
    return;
  }
  if (!window_ || !child_ || !IsWindowVisible(window_) || IsIconic(window_)) {
    // DWM does not promise valid caption bounds while a window is hidden.
    if (!active_) {
      state_.reason = "pending";
    }
    return;
  }
  switch (check_support_(window_)) {
    case Support::high_contrast:
      Deactivate("highContrast");
      return;
    case Support::no_composition:
      Deactivate("dwmUnavailable");
      return;
    case Support::unsupported:
      Deactivate("unsupported");
      return;
    case Support::enabled:
      break;
  }
  if (!primed_) {
    // Late opt-in keeps the ordinary caption until the next natural show.
    Deactivate("pending");
    return;
  }
  if (!ApplyTheme()) {
    Deactivate("unsupported");
    return;
  }
  if (!subclassed_) {
    // Never replace a shape owned by another plugin.
    HRGN current = CreateRectRgn(0, 0, 0, 0);
    const bool clear = current && GetWindowRgn(child_, current) == ERROR;
    if (current) {
      DeleteObject(current);
    }
    if (!clear ||
        !SetWindowSubclass(child_, ChildProc, reinterpret_cast<UINT_PTR>(this),
                           reinterpret_cast<DWORD_PTR>(this))) {
      Deactivate("unsupported");
      return;
    }
    subclassed_ = true;
  }
  const UINT dpi = GetDpiForWindow(window_);
  const auto height = static_cast<LONG>(std::ceil(layout_.height * dpi / 96.0));
  if (!dpi || !Extend(window_, height)) {
    Deactivate("dwmUnavailable");
    return;
  }
  // Restore native non-client borders for UI Automation and resize handles.
  const bool reframe = priming_ || !active_ || state_.height != height;
  priming_ = false;
  active_ = true;
  zoomed_ = IsZoomed(window_) != FALSE;
  state_ = {"active", true, dpi, height};
  updating_ = true;
  const bool ready =
      !reframe || geometry_.SetTitleHeight(window_, layout_.height);
  updating_ = false;
  if (!ready || !ReadControls() || !ClipChild()) {
    Deactivate("dwmUnavailable");
  }
}

bool WindowTitleBar::ReadControls() {
  RECT outer{}, buttons{};
  POINT origin{};
  if (!GetWindowRect(window_, &outer) || !ClientToScreen(window_, &origin) ||
      FAILED(DwmGetWindowAttribute(window_, DWMWA_CAPTION_BUTTON_BOUNDS,
                                   &buttons, sizeof(buttons))) ||
      IsRectEmpty(&buttons)) {
    return false;
  }
  OffsetRect(&buttons, outer.left - origin.x, outer.top - origin.y);
  RECT client{};
  if (!GetClientRect(window_, &client)) {
    return false;
  }
  TITLEBARINFOEX info{};
  info.cbSize = sizeof(info);
  SendMessageW(window_, WM_GETTITLEBARINFOEX, 0,
               reinterpret_cast<LPARAM>(&info));
  for (int i = 0; i < 3; ++i) {
    RECT rect = info.rgrect[kButtons[i]];
    OffsetRect(&rect, -origin.x, -origin.y);
    if (!IntersectRect(&rect, &rect, &client) || rect.top >= state_.height ||
        rect.bottom > state_.height) {
      return false;
    }
    UnionRect(&buttons, &buttons, &rect);
    // Keep x coordinates relative to the right edge through live resize.
    OffsetRect(&rect, -client.right, 0);
    button_rects_[i] = rect;
  }
  reserved_ = client.right - buttons.left;
  right_gap_ = std::max(0L, client.right - buttons.right);
  controls_height_ = buttons.bottom;
  clipped_size_ = {};
  return reserved_ > right_gap_ && reserved_ < client.right &&
         controls_height_ > 0 && controls_height_ <= state_.height;
}

bool WindowTitleBar::ClipChild() {
  RECT client{};
  if (!GetClientRect(child_, &client)) {
    return false;
  }
  if (client.right == clipped_size_.cx && client.bottom == clipped_size_.cy) {
    return true;
  }
  state_.client_width = client.right;
  state_.controls_left = std::max(0L, client.right - reserved_);
  state_.controls_right = std::max(0L, client.right - right_gap_);
  // Flutter hosts an opaque child HWND. Let the native caption buttons
  // remain visible and receive their own non-client mouse messages.
  HRGN shape = CreateRectRgnIndirect(&client);
  HRGN controls =
      CreateRectRgn(state_.controls_left, 0, client.right, controls_height_);
  const bool ok = shape && controls &&
                  CombineRgn(shape, shape, controls, RGN_DIFF) != ERROR &&
                  SetWindowRgn(child_, shape, TRUE) != 0;
  if (controls) {
    DeleteObject(controls);
  }
  if (!ok) {
    if (shape) {
      DeleteObject(shape);
    }
    return false;
  }
  // Windows takes ownership of shape on success.
  clipped_ = true;

  // A move/resize may copy the previous opaque Flutter pixels into the
  // exposed part of the parent. A child region alone does not clear them.
  // Leave zero alpha behind the DWM buttons, without touching Flutter.
  const RECT cutout{state_.controls_left, 0, client.right, controls_height_};
  const HDC dc = GetDCEx(window_, nullptr, DCX_CACHE | DCX_CLIPCHILDREN);
  if (!dc) {
    return false;
  }
  const int cleared =
      FillRect(dc, &cutout, static_cast<HBRUSH>(GetStockObject(BLACK_BRUSH)));
  ReleaseDC(window_, dc);
  if (!cleared) {
    return false;
  }
  clipped_size_ = {client.right, client.bottom};
  return true;
}

void WindowTitleBar::ResetChild() {
  if (child_ && subclassed_) {
    RemoveWindowSubclass(child_, ChildProc, reinterpret_cast<UINT_PTR>(this));
  }
  if (child_ && clipped_) {
    SetWindowRgn(child_, nullptr, TRUE);
  }
  clipped_ = subclassed_ = false;
  clipped_size_ = {};
}

void WindowTitleBar::ChildResized() {
  if (!layout_.enabled || updating_ || !window_ || IsIconic(window_)) {
    return;
  }
  if (active_ && !ClipChild()) {
    Deactivate("dwmUnavailable");
    Publish();
    return;
  }
  if (zoomed_ != (IsZoomed(window_) != FALSE) ||
      (!active_ && std::strcmp(state_.reason, "pending") == 0)) {
    Schedule();
  }
}

bool WindowTitleBar::Keyboard(UINT message, WPARAM wparam,
                              LPARAM lparam) const {
  if (wparam != VK_SPACE || !(lparam & (1LL << 29))) {
    return false;
  }
  if (message == WM_SYSKEYDOWN) {
    if (!(lparam & (1LL << 30))) {
      PostMessageW(window_, WM_SYSCOMMAND, SC_KEYMENU, L' ');
    }
    return true;
  }
  return message == WM_SYSCHAR;
}

LRESULT WindowTitleBar::HitTest(LPARAM point) const {
  LRESULT dwm{};
  if (DwmDefWindowProc(window_, WM_NCHITTEST, 0, point, &dwm)) {
    return dwm;
  }
  const LRESULT standard = DefWindowProcW(window_, WM_NCHITTEST, 0, point);
  POINT local{GET_X_LPARAM(point), GET_Y_LPARAM(point)};
  if (!ScreenToClient(window_, &local)) {
    return standard;
  }
  if (local.y < 0 || local.y >= state_.height) {
    return standard;
  }
  if (local.x >= state_.controls_left && local.y < controls_height_) {
    local.x -= state_.client_width;
    for (int i = 0; i < 3; ++i) {
      if (PtInRect(&button_rects_[i], local)) {
        return kHit[i];
      }
    }
    return standard;
  }
  if (!IsZoomed(window_) && local.y < TopBorder(state_.dpi)) {
    if (local.x < TopBorder(state_.dpi)) {
      return HTTOPLEFT;
    }
    if (local.x >= state_.client_width - TopBorder(state_.dpi)) {
      return HTTOPRIGHT;
    }
    return HTTOP;
  }
  if (standard != HTCLIENT && standard != HTCAPTION) {
    return standard;
  }
  return layout_.Interactive(state_.Logical(local.x),
                             state_.Logical(state_.controls_left))
             ? HTCLIENT
             : HTCAPTION;
}

LRESULT CALLBACK WindowTitleBar::ChildProc(HWND child, UINT message,
                                           WPARAM wparam, LPARAM lparam,
                                           UINT_PTR id, DWORD_PTR data) {
  auto& bar = *reinterpret_cast<WindowTitleBar*>(data);
  if (message == WM_NCDESTROY) {
    RemoveWindowSubclass(child, ChildProc, id);
    bar.child_ = nullptr;
    bar.subclassed_ = bar.clipped_ = false;
  } else if (bar.active_) {
    if (message == WM_NCHITTEST && bar.HitTest(lparam) != HTCLIENT) {
      return HTTRANSPARENT;
    }
    if (bar.Keyboard(message, wparam, lparam)) {
      return 0;
    }
  }
  return DefSubclassProc(child, message, wparam, lparam);
}

std::optional<LRESULT> WindowTitleBar::Handle(UINT message, WPARAM wparam,
                                              LPARAM lparam) {
  // Forget the previous compositor frame even if the feature is currently
  // disabled. A later opt-in on a visible unprepared frame must stay native.
  if (message == WM_WINDOWPOSCHANGED && lparam &&
      (reinterpret_cast<WINDOWPOS*>(lparam)->flags & SWP_HIDEWINDOW)) {
    primed_ = false;
  }
  if (!layout_.enabled) {
    return std::nullopt;
  }
  switch (message) {
    case WM_WINDOWPOSCHANGING:
      if (lparam) {
        BeginShow(*reinterpret_cast<WINDOWPOS*>(lparam));
      }
      break;
    case WM_NCCALCSIZE:
      if (priming_ && lparam) {
        primed_ = true;
        return 0;
      }
      break;
    case WM_WINDOWPOSCHANGED:
      if (!updating_ && lparam &&
          (reinterpret_cast<WINDOWPOS*>(lparam)->flags & SWP_SHOWWINDOW)) {
        FinishShow();
      }
      break;
    case WM_TIMER:
      if (scheduled_ && wparam == reinterpret_cast<UINT_PTR>(this)) {
        KillTimer(window_, wparam);
        scheduled_ = false;
        Refresh();
        Publish();
        return 0;
      }
      break;
    case WM_SHOWWINDOW:
    case WM_SETTINGCHANGE:
    case WM_DWMCOLORIZATIONCOLORCHANGED:
    case WM_THEMECHANGED:
    case WM_STYLECHANGED:
    case WM_DISPLAYCHANGE:
    case WM_DPICHANGED:
      Schedule();
      break;
    case WM_DWMCOMPOSITIONCHANGED:
      // Recreating the compositor can discard caption surfaces. Never claim
      // an extended frame on a visible window until its next natural show.
      primed_ = false;
      Schedule();
      break;
  }
  if (!active_) {
    return std::nullopt;
  }
  if (message == WM_NCCALCSIZE && lparam) {
    // Keep native side and bottom borders. With the window maximized the
    // resize border sits outside the work area and must not hide Flutter.
    auto rect = reinterpret_cast<RECT*>(lparam);
    const auto top = rect->top;
    DefWindowProcW(window_, message, wparam, lparam);
    rect->top =
        top + (IsZoomed(window_) ? TopBorder(GetDpiForWindow(window_)) : 0);
    return 0;
  }
  if (message == WM_NCHITTEST) {
    return HitTest(lparam);
  }
  if (Keyboard(message, wparam, lparam)) {
    return 0;
  }
  if ((message >= WM_NCMOUSEMOVE && message <= WM_NCXBUTTONDBLCLK) ||
      message == WM_NCMOUSELEAVE || message == WM_NCMOUSEHOVER) {
    LRESULT result{};
    if (DwmDefWindowProc(window_, message, wparam, lparam, &result)) {
      return result;
    }
  }
  return std::nullopt;
}

}  // namespace grchat
