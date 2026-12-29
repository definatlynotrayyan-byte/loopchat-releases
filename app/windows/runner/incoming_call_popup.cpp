#include "incoming_call_popup.h"
#include <algorithm>
#include <utility>

bool IncomingCallPopup::Show(const std::wstring& caller, unsigned int duration,
                            std::function<void(bool)> respond, std::function<void()> expired) {
  Hide();
  const auto instance = GetModuleHandleW(nullptr);
  static const wchar_t* name = L"LoopChat.IncomingCall";
  WNDCLASSW wc{}; wc.lpfnWndProc = Procedure; wc.hInstance = instance;
  wc.lpszClassName = name; wc.hCursor = LoadCursor(nullptr, IDC_ARROW);
  wc.hbrBackground = GetSysColorBrush(COLOR_WINDOW);
  if (!RegisterClassW(&wc) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS) return false;
  MONITORINFO monitor{}; monitor.cbSize = sizeof(monitor);
  if (!GetMonitorInfoW(MonitorFromWindow(owner_, MONITOR_DEFAULTTOPRIMARY), &monitor)) return false;
  const auto dpi = GetDpiForWindow(owner_);
  const auto scale = [dpi](int value) { return MulDiv(value, dpi ? dpi : 96, 96); };
  const int width = scale(365), height = scale(190);
  const int x = std::max<int>(monitor.rcWork.left, monitor.rcWork.right - width - scale(20));
  const int y = std::max<int>(monitor.rcWork.top, monitor.rcWork.bottom - height - scale(20));
  respond_ = std::move(respond);
  expired_ = std::move(expired);
  // Independent top-level window: a hidden/minimized owner must not hide the
  // call surface. No activation is stolen until the user presses a button.
  window_ = CreateWindowExW(WS_EX_TOPMOST | WS_EX_TOOLWINDOW,
      name, L"Incoming LoopChat call", WS_POPUP | WS_CAPTION | WS_SYSMENU,
      x, y, width, height, nullptr, nullptr, instance, this);
  if (!window_) { respond_ = nullptr; return false; }
  font_ = CreateFontW(-scale(18),0,0,0,FW_NORMAL,FALSE,FALSE,FALSE,DEFAULT_CHARSET,
      OUT_DEFAULT_PRECIS,CLIP_DEFAULT_PRECIS,CLEARTYPE_QUALITY,DEFAULT_PITCH,L"Segoe UI");
  auto label = CreateWindowW(L"STATIC", caller.c_str(), WS_CHILD | WS_VISIBLE | SS_CENTER,
      scale(16), scale(15), width - scale(40), scale(45), window_, nullptr, instance, nullptr);
  auto answer = CreateWindowW(L"BUTTON", L"Answer", WS_CHILD | WS_VISIBLE | WS_TABSTOP | BS_DEFPUSHBUTTON,
      scale(36), scale(87), scale(130), scale(36), window_, reinterpret_cast<HMENU>(1), instance, nullptr);
  auto decline = CreateWindowW(L"BUTTON", L"Decline", WS_CHILD | WS_VISIBLE | WS_TABSTOP,
      scale(183), scale(87), scale(130), scale(36), window_, reinterpret_cast<HMENU>(2), instance, nullptr);
  for (auto control : {label, answer, decline}) SendMessageW(control, WM_SETFONT, reinterpret_cast<WPARAM>(font_), TRUE);
  SetTimer(window_, 1, std::clamp(duration, 1U, 60000U), nullptr);
  ShowWindow(window_, SW_SHOWNOACTIVATE);
  SetWindowPos(window_, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
  return true;
}
void IncomingCallPopup::Hide() {
  respond_ = nullptr;
  expired_ = nullptr;
  const auto window = window_; window_ = nullptr;
  if (window && IsWindow(window)) DestroyWindow(window);
  if (font_) DeleteObject(font_);
  font_ = nullptr;
}
LRESULT CALLBACK IncomingCallPopup::Procedure(HWND window, UINT message, WPARAM wparam, LPARAM lparam) {
  auto self = reinterpret_cast<IncomingCallPopup*>(GetWindowLongPtrW(window, GWLP_USERDATA));
  if (message == WM_NCCREATE) {
    self = static_cast<IncomingCallPopup*>(reinterpret_cast<CREATESTRUCTW*>(lparam)->lpCreateParams);
    SetWindowLongPtrW(window, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(self));
  }
  if (self && (message == WM_COMMAND || message == WM_CLOSE)) {
    const auto button = LOWORD(wparam);
    if (message == WM_CLOSE || button == 1 || button == 2) {
      auto respond = std::move(self->respond_);
      self->Hide();
      if (respond) respond(message == WM_COMMAND && button == 1);
      return 0;
    }
  }
  if (self && message == WM_TIMER) {
    auto expired=std::move(self->expired_);self->Hide();if(expired)expired();return 0;
  }
  return DefWindowProcW(window, message, wparam, lparam);
}
