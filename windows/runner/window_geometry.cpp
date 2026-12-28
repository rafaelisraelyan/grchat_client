#include "window_geometry.h"

#include <algorithm>
#include <cmath>
#include <cstring>

namespace grchat {
namespace {

constexpr DWORD kVersion = 1;
constexpr WCHAR kPreferences[] = L"Software\\GRChat\\Desktop";
constexpr WCHAR kPlacement[] = L"WindowPlacementV1";
static_assert(sizeof(SavedPlacement) == 100, "Unexpected placement layout");

class RegistryStore final : public PlacementStore {
 public:
  bool Read(SavedPlacement& value) override {
    DWORD bytes = sizeof(value);
    return RegGetValueW(HKEY_CURRENT_USER, kPreferences, kPlacement,
                        RRF_RT_REG_BINARY, nullptr, &value,
                        &bytes) == ERROR_SUCCESS &&
           bytes == sizeof(value);
  }

  bool Write(const SavedPlacement& value) override {
    return RegSetKeyValueW(HKEY_CURRENT_USER, kPreferences, kPlacement,
                           REG_BINARY, &value, sizeof(value)) == ERROR_SUCCESS;
  }
};

LONG Pixels(double dp, UINT dpi) {
  return static_cast<LONG>(std::ceil(dp * dpi / 96.0));
}

struct MonitorSearch {
  const WCHAR* device;
  HMONITOR match = nullptr;
};

BOOL CALLBACK FindMonitor(HMONITOR monitor, HDC, LPRECT, LPARAM data) {
  auto& search = *reinterpret_cast<MonitorSearch*>(data);
  MONITORINFOEXW info{};
  info.cbSize = sizeof(info);
  if (GetMonitorInfoW(monitor, &info) &&
      lstrcmpiW(info.szDevice, search.device) == 0) {
    search.match = monitor;
    return FALSE;
  }
  return TRUE;
}

HMONITOR TargetMonitor(const SavedPlacement& saved) {
  MonitorSearch search{saved.device};
  EnumDisplayMonitors(nullptr, nullptr, FindMonitor,
                      reinterpret_cast<LPARAM>(&search));
  return search.match ? search.match
                      : MonitorFromPoint(saved.anchor, MONITOR_DEFAULTTONEAREST);
}

bool Move(HWND window, const RECT& rect) {
  return SetWindowPos(window, nullptr, rect.left, rect.top,
                      rect.right - rect.left, rect.bottom - rect.top,
                      SWP_NOZORDER | SWP_NOACTIVATE) != FALSE;
}

}  // namespace

PlacementStore& UserPlacementStore() {
  static RegistryStore store;
  return store;
}

LONG WindowMetrics::TitlePixels() const {
  return Pixels(title_dp, dpi);
}

SIZE WindowMetrics::Minimum() const {
  const LONG width = Pixels(400, dpi) + frame.cx;
  const LONG height = Pixels(600, dpi) + TitlePixels() + frame.cy;
  return {std::min(width, work.right - work.left),
          std::min(height, work.bottom - work.top)};
}

RECT WindowMetrics::Fit(RECT rect, bool keep_position) const {
  const SIZE minimum = Minimum();
  const LONG width = std::clamp(rect.right - rect.left, minimum.cx,
                                work.right - work.left);
  const LONG height = std::clamp(rect.bottom - rect.top, minimum.cy,
                                 work.bottom - work.top);
  if (!keep_position) {
    rect.left = std::clamp(rect.left, work.left, work.right - width);
    rect.top = std::clamp(rect.top, work.top, work.bottom - height);
  }
  rect.right = rect.left + width;
  rect.bottom = rect.top + height;
  return rect;
}

bool SavedPlacement::Valid() const {
  const auto coordinate = [](LONG n) { return n >= -1000000 && n <= 1000000; };
  return version == kVersion && maximized <= 1 && dpi >= 48 && dpi <= 960 &&
         client.cx > 0 && client.cy > 0 && client.cx <= 100000 &&
         client.cy <= 100000 && coordinate(anchor.x) && coordinate(anchor.y) &&
         coordinate(offset.x) && coordinate(offset.y) && device[0] != 0 &&
         device[CCHDEVICENAME - 1] == 0;
}

RECT SavedPlacement::Restore(const WindowMetrics& target) const {
  const auto scale = [&](LONG n) { return MulDiv(n, target.dpi, dpi); };
  const LONG x = target.work.left + scale(offset.x);
  const LONG y = target.work.top + scale(offset.y);
  return target.Fit({x, y, x + scale(client.cx) + target.frame.cx,
                     y + scale(client.cy) + target.TitlePixels() +
                         target.frame.cy});
}

WindowMetrics WindowGeometry::Metrics(HWND window, HMONITOR monitor,
                                      UINT dpi) const {
  MONITORINFO info{};
  info.cbSize = sizeof(info);
  if (!GetMonitorInfoW(monitor, &info)) {
    SystemParametersInfoW(SPI_GETWORKAREA, 0, &info.rcWork, 0);
  }
  if (!dpi) {
    dpi = restoring_ ? dpi_for_monitor_(monitor) : GetDpiForWindow(window);
  }
  if (!dpi) {
    dpi = USER_DEFAULT_SCREEN_DPI;
  }
  RECT frame{};
  const auto style = static_cast<DWORD>(GetWindowLongPtrW(window, GWL_STYLE));
  const auto ex = static_cast<DWORD>(GetWindowLongPtrW(window, GWL_EXSTYLE));
  AdjustWindowRectExForDpi(&frame, style & ~(WS_MINIMIZE | WS_MAXIMIZE),
                           FALSE, ex, dpi);
  // The custom frame extends the normal client to the very top. Side and
  // bottom borders stay native. Saved sizes always exclude any client title.
  return {info.rcWork, dpi,
          {frame.right - frame.left, frame.bottom - (title_dp_ ? 0 : frame.top)},
          title_dp_};
}

bool WindowGeometry::SetTitleHeight(HWND window, double title_dp) {
  RECT rect{};
  if (!GetWindowRect(window, &rect)) {
    return false;
  }
  const auto monitor = MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST);
  const auto before = Metrics(window, monitor);
  title_dp_ = title_dp;
  const auto after = Metrics(window, monitor);
  UINT flags = SWP_FRAMECHANGED | SWP_NOZORDER | SWP_NOACTIVATE;
  if (IsZoomed(window) || IsIconic(window)) {
    flags |= SWP_NOMOVE | SWP_NOSIZE;
  } else {
    // Keep the content area stable across activation and fallback. Never
    // convert an explicitly off-screen window into a visible one here.
    const bool offscreen = !MonitorFromRect(&rect, MONITOR_DEFAULTTONULL);
    rect.bottom += after.frame.cy + after.TitlePixels() -
                   before.frame.cy - before.TitlePixels();
    rect = after.Fit(rect, dragging_ || offscreen);
  }
  if (SetWindowPos(window, nullptr, rect.left, rect.top, rect.right - rect.left,
                   rect.bottom - rect.top, flags)) {
    return true;
  }
  title_dp_ = before.title_dp;
  return false;
}

void WindowGeometry::Constrain(HWND window, MINMAXINFO& info) const {
  const auto monitor = restoring_ ? restoring_ : MonitorFromWindow(
      window, MONITOR_DEFAULTTONEAREST);
  const auto metrics = Metrics(window, monitor);
  const auto minimum = metrics.Minimum();
  auto& limit = info.ptMinTrackSize;
  limit.x = std::min(std::max(limit.x, minimum.cx),
                     metrics.work.right - metrics.work.left);
  limit.y = std::min(std::max(limit.y, minimum.cy),
                     metrics.work.bottom - metrics.work.top);
}

void WindowGeometry::DpiChanged(HWND window, UINT dpi, const RECT& suggested) {
  if (restoring_) {
    // An explicit cross-monitor restore already computed the destination
    // rectangle at its new DPI. Do not apply a second scaling operation.
    return;
  }
  if (IsZoomed(window) || IsIconic(window)) {
    Move(window, suggested);
    return;
  }
  const auto monitor = MonitorFromRect(&suggested, MONITOR_DEFAULTTONEAREST);
  Move(window, Metrics(window, monitor, dpi).Fit(suggested, dragging_));
}

void WindowGeometry::Refit(HWND window) {
  RECT bounds{};
  refit_pending_ = dragging_ || IsZoomed(window) || IsIconic(window);
  if (refit_pending_ || !GetWindowRect(window, &bounds)) {
    return;
  }
  const auto monitor = MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST);
  const auto target = Metrics(window, monitor).Fit(bounds);
  if (!EqualRect(&target, &bounds)) {
    Move(window, target);
  }
}

bool WindowGeometry::EnablePlacement(HWND window) {
  if (active_) {
    return true;
  }
  SavedPlacement saved{};
  if (store_.Read(saved) && saved.Valid()) {
    restoring_ = TargetMonitor(saved);
    const auto target = saved.Restore(Metrics(window, restoring_));
    const bool success = Move(window, target);
    restoring_ = nullptr;
    if (!success) {
      return false;
    }
    show_maximized_ = saved.maximized != 0;
  } else {
    Refit(window);
  }
  active_ = true;
  Capture(window);
  if (show_maximized_ && IsWindowVisible(window)) {
    ShowWindow(window, FirstShowCommand());
  }
  return true;
}

int WindowGeometry::FirstShowCommand() {
  const bool maximize = show_maximized_;
  show_maximized_ = false;
  // SW_SHOWNORMAL would undo a restore that already showed a maximized window.
  return maximize ? SW_SHOWMAXIMIZED : SW_SHOW;
}

void WindowGeometry::Capture(HWND window) {
  if (IsIconic(window)) {
    return;
  }
  MONITORINFOEXW monitor{};
  monitor.cbSize = sizeof(monitor);
  if (!GetMonitorInfoW(MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST),
                       &monitor)) {
    return;
  }
  // A maximized window may have moved to another monitor. Keep its saved
  // normal size, offset and source DPI, but refresh the destination.
  SavedPlacement value = last_;
  value.anchor = {monitor.rcWork.left, monitor.rcWork.top};
  std::copy_n(monitor.szDevice, CCHDEVICENAME, value.device);
  const bool maximized = IsZoomed(window) != FALSE;
  value.maximized = maximized || show_maximized_ ? 1 : 0;
  if (!maximized) {
    RECT bounds{}, client{};
    if (!GetWindowRect(window, &bounds) || !GetClientRect(window, &client)) {
      return;
    }
    value.version = kVersion;
    value.dpi = GetDpiForWindow(window);
    value.offset = {bounds.left - monitor.rcWork.left,
                    bounds.top - monitor.rcWork.top};
    value.client = {client.right - client.left,
                    client.bottom - client.top - Pixels(title_dp_, value.dpi)};
  }
  if (!value.Valid() || std::memcmp(&value, &last_, sizeof(value)) == 0) {
    return;
  }
  last_ = value;
  dirty_ = true;
  if (!dragging_) {
    pending_ = SetTimer(window, reinterpret_cast<UINT_PTR>(this), 500,
                        nullptr) != 0;
    if (!pending_) {
      Flush(window);
    }
  }
}

void WindowGeometry::Flush(HWND window) {
  if (pending_) {
    KillTimer(window, reinterpret_cast<UINT_PTR>(this));
    pending_ = false;
  }
  if (dirty_ && store_.Write(last_)) {
    dirty_ = false;
  }
}

void WindowGeometry::Observe(HWND window, UINT message, WPARAM wparam) {
  if (!active_) {
    return;
  }
  switch (message) {
    case WM_ENTERSIZEMOVE:
      dragging_ = true;
      break;
    case WM_EXITSIZEMOVE:
      dragging_ = false;
      if (refit_pending_) {
        Refit(window);
      }
      Capture(window);
      Flush(window);
      break;
    case WM_WINDOWPOSCHANGED:
      if (!dragging_) {
        if (refit_pending_) {
          Refit(window);
        }
        Capture(window);
      }
      break;
    case WM_TIMER:
      if (!dragging_ && pending_ && wparam == reinterpret_cast<UINT_PTR>(this)) {
        Flush(window);
      }
      break;
    case WM_DISPLAYCHANGE:
      Refit(window);
      break;
    case WM_SETTINGCHANGE:
      if (wparam == SPI_SETWORKAREA) {
        Refit(window);
      }
      break;
    case WM_CLOSE:
      Capture(window);
      Flush(window);
      break;
    case WM_DESTROY:
    case WM_ENDSESSION:
      Flush(window);
      break;
    case WM_SHOWWINDOW:
      if (!wparam) {
        Flush(window);
      }
      break;
  }
}

}  // namespace grchat
