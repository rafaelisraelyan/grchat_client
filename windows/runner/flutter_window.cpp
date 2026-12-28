#include "flutter_window.h"

#include <optional>

#include "flutter/generated_plugin_registrant.h"

namespace {

using Map = flutter::EncodableMap;
using Value = flutter::EncodableValue;

Value EncodeFrame(const grchat::TitleBarState& state) {
  return Value(Map{
      {Value("version"), Value(1)},
      {Value("active"), Value(state.active)},
      {Value("reason"), Value(state.reason)},
      {Value("heightDp"), Value(state.Logical(state.height))},
      {Value("clientWidthDp"), Value(state.Logical(state.client_width))},
      {Value("controlsLeftDp"), Value(state.Logical(state.controls_left))},
      {Value("controlsRightDp"), Value(state.Logical(state.controls_right))},
  });
}

bool DecodeFrame(const Value* args, grchat::TitleBarLayout& out) {
  const auto* map = std::get_if<Map>(args);
  if (!map) {
    return false;
  }
  const auto version = map->find(Value("version"));
  const auto enabled = map->find(Value("enabled"));
  if (version == map->end() ||
      !std::holds_alternative<int32_t>(version->second) ||
      std::get<int32_t>(version->second) != 1 ||
      enabled == map->end() || !std::holds_alternative<bool>(enabled->second)) {
    return false;
  }
  out.enabled = std::get<bool>(enabled->second);
  if (const auto it = map->find(Value("dark")); it != map->end()) {
    const auto* dark = std::get_if<bool>(&it->second);
    if (!dark) {
      return false;
    }
    out.dark = *dark;
  }
  if (const auto it = map->find(Value("captionColor")); it != map->end()) {
    // Opaque ARGB values use StandardMessageCodec's 64-bit integer form.
    const auto* color = std::get_if<int64_t>(&it->second);
    if (!color || *color < 0xff000000LL || *color > 0xffffffffLL) {
      return false;
    }
    out.caption = RGB((*color >> 16) & 255, (*color >> 8) & 255, *color & 255);
  }
  const auto number = [map](const char* name, double& target) {
    const auto item = map->find(Value(name));
    if (item == map->end()) {
      return true;
    }
    if (const auto* n = std::get_if<double>(&item->second)) {
      target = *n;
    } else if (const auto* n32 = std::get_if<int32_t>(&item->second)) {
      target = *n32;
    } else if (const auto* n64 = std::get_if<int64_t>(&item->second)) {
      target = static_cast<double>(*n64);
    } else {
      return false;
    }
    return true;
  };
  return map->count(Value("centerStartDp")) == map->count(Value("centerEndDp")) &&
         number("heightDp", out.height) &&
         number("interactiveStartDp", out.start) &&
         number("interactiveEndDp", out.end) &&
         number("centerStartDp", out.center_start) &&
         number("centerEndDp", out.center_end) && out.Valid();
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {
  // WM_QUIT can end the loop while the top-level HWND is still alive.
  // Detach the title bar and reset the controller before member destruction.
  // Destroying the child synchronously sends WM_PARENTNOTIFY to this window.
  Destroy();
}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  window_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "grchat/window",
          &flutter::StandardMethodCodec::GetInstance());
  window_channel_->SetMethodCallHandler(
      [this](const auto& call, auto result) {
        if (call.method_name() == "restorePlacement") {
          result->Success(flutter::EncodableValue(EnablePlacement()));
        } else if (call.method_name() == "configureTitleBar") {
          grchat::TitleBarLayout layout{};
          if (!DecodeFrame(call.arguments(), layout)) {
            result->Error("invalid_arguments", "Invalid title bar layout");
            return;
          }
          result->Success(EncodeFrame(TitleBar().Configure(layout)));
        } else {
          result->NotImplemented();
        }
      });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());
  TitleBar().SetNotify([this](const grchat::TitleBarState& state) {
    window_channel_->InvokeMethod("titleBarChanged",
                                  std::make_unique<Value>(EncodeFrame(state)));
  });

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  if (window_channel_) {
    window_channel_->SetMethodCallHandler(nullptr);
    window_channel_.reset();
  }
  flutter_controller_.reset();

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      if (flutter_controller_ && flutter_controller_->engine()) {
        flutter_controller_->engine()->ReloadSystemFonts();
      }
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
