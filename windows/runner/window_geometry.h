#ifndef RUNNER_WINDOW_GEOMETRY_H_
#define RUNNER_WINDOW_GEOMETRY_H_

#include <windows.h>

namespace grchat {

// Work area and non-client dimensions are in physical screen pixels. The
// native caption is part of frame. An in-client caption would be additional.
struct WindowMetrics {
  RECT work;
  UINT dpi;
  SIZE frame;
  double title_dp = 0;

  LONG TitlePixels() const;
  SIZE Minimum() const;
  RECT Fit(RECT bounds, bool keep_position = false) const;
};

// Do not use WINDOWPLACEMENT.rcNormalPosition as screen coordinates. Store
// the last normal client size and the offset from its own monitor's work area.
struct SavedPlacement {
  DWORD version;
  UINT dpi;
  POINT anchor;
  POINT offset;
  SIZE client;
  DWORD maximized;
  WCHAR device[CCHDEVICENAME];

  bool Valid() const;
  RECT Restore(const WindowMetrics& target) const;
};

class PlacementStore {
 public:
  virtual ~PlacementStore() = default;
  virtual bool Read(SavedPlacement& value) = 0;
  virtual bool Write(const SavedPlacement& value) = 0;
};

PlacementStore& UserPlacementStore();

class WindowGeometry {
 public:
  using DpiForMonitor = UINT (*)(HMONITOR);
  WindowGeometry(DpiForMonitor dpi_for_monitor, PlacementStore& store)
      : dpi_for_monitor_(dpi_for_monitor), store_(store) {}

  // Persistence is opt-in. A demo, test, or legacy client never accesses
  // the user's placement. Minimum tracking applies to every runner window.
  bool EnablePlacement(HWND window);
  bool SetTitleHeight(HWND window, double title_dp);
  int FirstShowCommand();
  void Observe(HWND window, UINT message, WPARAM wparam);
  void Constrain(HWND window, MINMAXINFO& info) const;
  void DpiChanged(HWND window, UINT dpi, const RECT& suggested);

 private:
  WindowMetrics Metrics(HWND window, HMONITOR monitor, UINT dpi = 0) const;
  void Capture(HWND window);
  void Flush(HWND window);
  void Refit(HWND window);

  DpiForMonitor dpi_for_monitor_;
  PlacementStore& store_;
  SavedPlacement last_{};
  double title_dp_ = 0;
  HMONITOR restoring_ = nullptr;
  bool active_ = false;
  bool show_maximized_ = false;
  bool dragging_ = false;
  bool refit_pending_ = false;
  bool dirty_ = false;
  bool pending_ = false;
};

}  // namespace grchat

#endif  // RUNNER_WINDOW_GEOMETRY_H_
