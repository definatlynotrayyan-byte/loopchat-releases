#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>
#include <memory>

#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  auto command_line_arguments = GetCommandLineArguments();
  const bool start_in_background = (command_line_arguments.size()==1 && command_line_arguments[0]=="--background") ||
      (command_line_arguments.size()==2 && command_line_arguments[0]=="--startup-check");
  const bool isolated_check = (command_line_arguments.size() == 2 &&
      (command_line_arguments[0] == "--isolated-check" ||
       command_line_arguments[0] == "--notification-check" ||
       command_line_arguments[0] == "--alert-audio-check" ||
       command_line_arguments[0] == "--incoming-popup-check" ||
       command_line_arguments[0] == "--microphone-capture-check" ||
       command_line_arguments[0] == "--design-check" ||
       command_line_arguments[0] == "--startup-check" ||
       command_line_arguments[0] == "--background-check")) ||
      (command_line_arguments.size()==3 && command_line_arguments[0]=="--media-check") ||
      (command_line_arguments.size()==3 && command_line_arguments[0]=="--call-check") ||
      (command_line_arguments.size()==4 && command_line_arguments[0]=="--update-check");
  std::unique_ptr<void, decltype(&::CloseHandle)> single_instance(nullptr, ::CloseHandle);
  if (!isolated_check) {
    single_instance.reset(::CreateMutexW(nullptr, FALSE, L"Local\\dev.loopchat.desktop"));
    if (single_instance && ::GetLastError() == ERROR_ALREADY_EXISTS) {
      if(start_in_background)return EXIT_SUCCESS;
      // Clicking the desktop shortcut restores the existing app. A second
      // process must never open a competing writer on the account vault.
      for (int attempt = 0; attempt < 40; ++attempt) {
        HWND existing = ::FindWindowW(nullptr, L"LoopChat");
        if (existing != nullptr) {
          ::ShowWindow(existing, SW_RESTORE);
          ::SetForegroundWindow(existing);
          return EXIT_SUCCESS;
        }
        ::Sleep(50);
      }
      return EXIT_SUCCESS;
    }
  }
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  const bool design_check = command_line_arguments.size() == 2 && command_line_arguments[0] == "--design-check";
  const bool background_check = command_line_arguments.size() == 2 && command_line_arguments[0] == "--background-check";
  const bool incoming_popup_check = command_line_arguments.size() == 2 && command_line_arguments[0] == "--incoming-popup-check";
  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project, start_in_background);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(design_check ? L"LoopChat Design Preview" : background_check ? L"LoopChat Background Check" : incoming_popup_check ? L"LoopChat Incoming Call Check" : L"LoopChat", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
