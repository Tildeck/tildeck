#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"
#include "single_instance.h"
#include "window_placement.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  title_bar_ = std::make_unique<TitleBar>(GetHandle());
  ::SetWindowPos(GetHandle(), nullptr, 0, 0, 0, 0,
                 SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER |
                     SWP_NOACTIVATE);
  show_command_ = RestoreWindowPlacement(GetHandle());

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
  biometric_channel_ = std::make_unique<BiometricChannel>(
      flutter_controller_->engine()->messenger(), GetHandle());
  link_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "tildeck/link",
          &flutter::StandardMethodCodec::GetInstance());
  window_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "tildeck/window",
          &flutter::StandardMethodCodec::GetInstance());
  window_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (title_bar_ && title_bar_->HandleMethodCall(call)) {
          result->Success();
          return;
        }
        const auto* dark = std::get_if<bool>(call.arguments());
        if (call.method_name() != "setDark" || dark == nullptr) {
          result->NotImplemented();
          return;
        }
        SetDarkTitleBar(*dark);
        result->Success();
      });
  clipboard_channel_ = std::make_unique<ClipboardChannel>(
      flutter_controller_->engine()->messenger(), GetHandle());
  title_bar_->Attach(flutter_controller_->view()->GetNativeWindow(),
                     window_channel_.get());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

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
  title_bar_ = nullptr;
  link_channel_ = nullptr;
  window_channel_ = nullptr;
  biometric_channel_ = nullptr;
  clipboard_channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Results of Windows Hello calls finished on a worker thread.
  if (BiometricChannel::HandleWindowMessage(message, wparam, lparam)) {
    return 0;
  }

  if (message == WM_COPYDATA && link_channel_) {
    const auto* data = reinterpret_cast<const COPYDATASTRUCT*>(lparam);
    if (data->dwData == kOpenLinkMessage && data->cbData > 0 &&
        data->cbData <= kMaxLinkLength) {
      link_channel_->InvokeMethod(
          "open",
          std::make_unique<flutter::EncodableValue>(std::string(
              static_cast<const char*>(data->lpData), data->cbData)));
      return TRUE;
    }
  }

  if (message == WM_CLOSE || (message == WM_ENDSESSION && wparam)) {
    SaveWindowPlacement(hwnd);
  }

  if (title_bar_) {
    if (const auto result =
            title_bar_->HandleWindowMessage(message, wparam, lparam)) {
      return *result;
    }
  }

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
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
