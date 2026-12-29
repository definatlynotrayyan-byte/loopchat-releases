#ifndef LOOPCHAT_NATIVE_SHARING_H_
#define LOOPCHAT_NATIVE_SHARING_H_
#include <windows.h>
#include <flutter/method_channel.h>
#include <flutter/encodable_value.h>
#include <memory>
#include <thread>
#include <vector>
#include <map>
#include <optional>
#include "incoming_call_popup.h"

class NativeSharing {
 public:
  NativeSharing(HWND owner, HWND view, flutter::BinaryMessenger* messenger);
  ~NativeSharing();
  bool HandleMessage(UINT message, WPARAM wparam, LPARAM lparam);
  bool StartInTray();
 private:
  class DropTarget;
  HWND owner_, view_;
  DropTarget* drop_ = nullptr;
  bool ole_ = false;
  bool background_ = false, tray_ = false, quitting_ = false;
  bool startup_tray_ = false;
  bool configured_ = false;
  bool ringing_ = false;
  std::unique_ptr<IncomingCallPopup> call_popup_;
  struct IncomingCall {
    std::string account, chat, call;
    std::wstring caller;
    ULONGLONG until;
  };
  std::optional<IncomingCall> incoming_call_;
  bool PresentIncomingCall(bool force = false);
  void ClearIncomingCall();
  void RequestQuit();
  bool ShowTray();
  void RemoveTray();
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> background_channel_;
  struct ImageJob;
  unsigned long next_job_ = 1;
  std::map<unsigned long, std::shared_ptr<ImageJob>> image_jobs_;
  std::vector<std::thread> workers_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
};
#endif
