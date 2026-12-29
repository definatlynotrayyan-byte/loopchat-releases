#ifndef LOOPCHAT_INCOMING_CALL_POPUP_H_
#define LOOPCHAT_INCOMING_CALL_POPUP_H_
#include <windows.h>
#include <functional>
#include <string>

class IncomingCallPopup {
 public:
  explicit IncomingCallPopup(HWND owner) : owner_(owner) {}
  ~IncomingCallPopup() { Hide(); }
  bool Show(const std::wstring& caller, unsigned int duration,
            std::function<void(bool)> respond, std::function<void()> expired);
  void Hide();
  bool visible() const { return window_ && IsWindowVisible(window_); }
 private:
  static LRESULT CALLBACK Procedure(HWND, UINT, WPARAM, LPARAM);
  HWND owner_, window_ = nullptr;
  HFONT font_ = nullptr;
  std::function<void(bool)> respond_;
  std::function<void()> expired_;
};
#endif
