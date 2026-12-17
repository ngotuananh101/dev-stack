#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter_windows.h>
#include <Windows.h>

#include <algorithm>
#include <utility>

#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  auto command_line_arguments = GetCommandLineArguments();
  const bool start_minimized =
      std::find(command_line_arguments.begin(), command_line_arguments.end(),
                "--minimized") != command_line_arguments.end();

  // Consume the internal restart flag instead of forwarding it to Dart.
  const auto restart_flag =
      std::find(command_line_arguments.begin(), command_line_arguments.end(),
                "--wait-for-instance");
  const bool wait_for_instance = restart_flag != command_line_arguments.end();
  if (wait_for_instance) {
    command_line_arguments.erase(restart_flag);
  }

  // Keep ownership for the lifetime of this instance. Process exit also
  // releases the mutex when Dart exits immediately after scheduling a restart.
  const wchar_t mutex_name[] = L"Ponta_DevStack_SingleInstance_Mutex";
  HANDLE hMutex = CreateMutex(nullptr, TRUE, mutex_name);
  const DWORD mutex_status = GetLastError();
  if (!hMutex) {
    return EXIT_FAILURE;
  }

  if (mutex_status == ERROR_ALREADY_EXISTS && wait_for_instance) {
    constexpr DWORD kRestartWaitMs = 30000;
    const DWORD wait_status = WaitForSingleObject(hMutex, kRestartWaitMs);
    if (wait_status != WAIT_OBJECT_0 && wait_status != WAIT_ABANDONED) {
      CloseHandle(hMutex);
      return EXIT_FAILURE;
    }
  } else if (mutex_status == ERROR_ALREADY_EXISTS) {
    // A login launch should not change the visibility of an existing window.
    if (!start_minimized) {
      HWND hWnd = FindWindow(L"FLUTTER_RUNNER_WIN32_WINDOW", nullptr);
      if (!hWnd) {
        hWnd = FindWindow(nullptr, L"DevStack Dashboard");
      }
      if (hWnd) {
        ShowWindow(hWnd, IsIconic(hWnd) ? SW_RESTORE : SW_SHOW);
        SetForegroundWindow(hWnd);
        SetFocus(hWnd);
        BringWindowToTop(hWnd);
      }
    }
    CloseHandle(hMutex);
    return 0;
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
  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  window.set_show_on_first_frame(!start_minimized);
  // The window is created at its final size and position: Dart no longer
  // resizes, centers, or shows it (see the comment in `lib/main.dart`), so
  // the runner has to create it right, or the first frame is drawn for the
  // wrong size and the window opens blank until a resize. The origin is
  // centered on the primary monitor's work area, in logical pixels — the
  // same units `Win32Window::Create` expects, so it can apply its DPI
  // scaling exactly as before. The origin is clamped to the work area so a
  // display smaller than the window cannot push it off-screen (Point takes
  // unsigned ints, so a negative offset would wrap).
  const int window_width = 1024;
  const int window_height = 640;
  HMONITOR monitor = MonitorFromPoint({0, 0}, MONITOR_DEFAULTTOPRIMARY);
  MONITORINFO monitor_info = {};
  monitor_info.cbSize = sizeof(monitor_info);
  GetMonitorInfo(monitor, &monitor_info);
  const RECT work_area = monitor_info.rcWork;
  const UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
  const double scale_factor = dpi / 96.0;
  const auto work_width =
      static_cast<int>((work_area.right - work_area.left) / scale_factor);
  const auto work_height =
      static_cast<int>((work_area.bottom - work_area.top) / scale_factor);
  const auto work_left = static_cast<int>(work_area.left / scale_factor);
  const auto work_top = static_cast<int>(work_area.top / scale_factor);
  Win32Window::Point origin(
      static_cast<unsigned int>(
          std::max(0, work_left + (work_width - window_width) / 2)),
      static_cast<unsigned int>(
          std::max(0, work_top + (work_height - window_height) / 2)));
  Win32Window::Size size(window_width, window_height);
  if (!window.Create(L"DevStack", origin, size)) {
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
