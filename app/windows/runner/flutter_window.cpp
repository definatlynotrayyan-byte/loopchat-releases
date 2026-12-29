#include "flutter_window.h"
#include "native_sharing.h"

#include <optional>
#include <future>
#include <flutter/standard_method_codec.h>
#include <winrt/Windows.Devices.Bluetooth.h>
#include <winrt/Windows.Foundation.h>

#include "flutter/generated_plugin_registrant.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project, bool start_in_background)
    : project_(project), start_in_background_(start_in_background) {}

FlutterWindow::~FlutterWindow() {}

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
  sharing_ = std::make_unique<NativeSharing>(GetHandle(), flutter_controller_->view()->GetNativeWindow(), flutter_controller_->engine()->messenger());
  capabilities_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "dev.loopchat/capabilities",
      &flutter::StandardMethodCodec::GetInstance());
  capabilities_channel_->SetMethodCallHandler([this](const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
    if (call.method_name() == "appVersion") {
      result->Success(flutter::EncodableValue(FLUTTER_VERSION));
      return;
    }
    if (call.method_name() == "activate") {
      ::ShowWindow(GetHandle(), SW_RESTORE);
      ::SetForegroundWindow(GetHandle());
      result->Success();
      return;
    }
    if (call.method_name() != "inspect") { result->NotImplemented(); return; }
    // WinRT asynchronous .get() must run on an MTA worker, never the UI STA.
    auto value = std::async(std::launch::async, []() {
      flutter::EncodableMap data;
      try {
        winrt::init_apartment(winrt::apartment_type::multi_threaded);
        auto adapter = winrt::Windows::Devices::Bluetooth::BluetoothAdapter::GetDefaultAsync().get();
        bool central = adapter && adapter.IsCentralRoleSupported();
        bool peripheral = adapter && adapter.IsPeripheralRoleSupported();
        data[flutter::EncodableValue("central")] = flutter::EncodableValue(central);
        data[flutter::EncodableValue("peripheral")] = flutter::EncodableValue(peripheral);
        data[flutter::EncodableValue("detail")] = flutter::EncodableValue(
            central || peripheral ? "Native Windows BLE capability check" : "No supported Bluetooth LE adapter found");
      } catch (const winrt::hresult_error&) {
        data[flutter::EncodableValue("central")] = flutter::EncodableValue(false);
        data[flutter::EncodableValue("peripheral")] = flutter::EncodableValue(false);
        data[flutter::EncodableValue("detail")] = flutter::EncodableValue("Windows could not access the Bluetooth adapter");
      }
      return data;
    }).get();
    result->Success(flutter::EncodableValue(value));
  });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    if(!start_in_background_ || !sharing_->StartInTray())this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  sharing_ = nullptr;
  capabilities_channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (sharing_ && sharing_->HandleMessage(message, wparam, lparam)) return 0;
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
