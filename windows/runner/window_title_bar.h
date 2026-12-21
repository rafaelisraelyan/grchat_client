#ifndef RUNNER_WINDOW_TITLE_BAR_H_
#define RUNNER_WINDOW_TITLE_BAR_H_

#include "window_geometry.h"

#include <functional>
#include <optional>

namespace grchat {

// Coordinates are in logical client pixels. Start/end are reserved widths.
// Center boundaries are absolute x values from the left edge.
struct TitleBarLayout {
  bool enabled = false;
  double height = 38;
  double start = 0;
  double end = 0;
  double center_start = 0;
  double center_end = 0;
  std::optional<bool> dark{};
  std::optional<COLORREF> caption{};

  bool Valid() const;
  bool Interactive(double x, double controls_left) const;
};

struct TitleBarState {
  const char* reason = "disabled";
  bool active = false;
  UINT dpi = USER_DEFAULT_SCREEN_DPI;
  LONG height = 0;
  LONG client_width = 0;
  LONG controls_left = 0;
  LONG controls_right = 0;

  double Logical(LONG pixels) const { return pixels * 96.0 / dpi; }
  bool Equivalent(const TitleBarState& other) const;
};

// Keeps the system frame style, menu and caption buttons. All hit-testing is
// synchronous on the window thread and never waits on the Flutter isolate.
class WindowTitleBar {
 public:
  using Notify = std::function<void(const TitleBarState&)>;
  enum class Support { enabled, high_contrast, no_composition, unsupported };
  using CheckSupport = Support (*)(HWND);
  static Support SystemSupport(HWND window);

  explicit WindowTitleBar(WindowGeometry& geometry,
                          CheckSupport support = SystemSupport)
      : geometry_(geometry), check_support_(support) {}
  WindowTitleBar(const WindowTitleBar&) = delete;
  WindowTitleBar& operator=(const WindowTitleBar&) = delete;

  void Attach(HWND window, HWND child);
  void SetNotify(Notify notify);
  void Detach();
  TitleBarState Configure(const TitleBarLayout& layout);
  std::optional<LRESULT> Handle(UINT message, WPARAM wparam, LPARAM lparam);
  void ChildResized();

 private:
  static LRESULT CALLBACK ChildProc(HWND child, UINT message, WPARAM wparam,
                                    LPARAM lparam, UINT_PTR id, DWORD_PTR data);
  bool Keyboard(UINT message, WPARAM wparam, LPARAM lparam) const;
  LRESULT HitTest(LPARAM point) const;
  bool ReadControls();
  bool ClipChild();
  void ResetChild();
  void BeginShow(WINDOWPOS& position);
  void FinishShow();
  bool ApplyTheme();
  void ResetTheme();
  void Refresh();
  void Schedule();
  void Deactivate(const char* reason);
  void Publish();

  WindowGeometry& geometry_;
  CheckSupport check_support_;
  HWND window_ = nullptr;
  HWND child_ = nullptr;
  TitleBarLayout layout_{};
  TitleBarState state_{};
  TitleBarState sent_{};
  Notify notify_;
  LONG controls_height_ = 0;
  LONG right_gap_ = 0;
  LONG reserved_ = 0;
  SIZE clipped_size_{};
  RECT button_rects_[3]{};
  BOOL native_dark_ = FALSE;
  COLORREF native_caption_ = 0;
  bool themed_ = false;
  bool priming_ = false;
  bool primed_ = false;
  bool active_ = false;
  bool updating_ = false;
  bool subclassed_ = false;
  bool clipped_ = false;
  bool scheduled_ = false;
  bool zoomed_ = false;
};

}  // namespace grchat

#endif  // RUNNER_WINDOW_TITLE_BAR_H_
