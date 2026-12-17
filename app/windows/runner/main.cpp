// Windows application entry point matching macOS AppDelegate.swift + MainFlutterWindow.swift.
#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter_windows.h>
#include <windows.h>

#include <algorithm>
#include <filesystem>
#include <string>
#include <system_error>
#include <vector>

#include "flutter_window.h"
#include "platform_channels.h"
#include "utils.h"

namespace {

void ConfigureRuntimeEnvironment() {
  // Mirror macOS HOME semantics so app and engine resolve ~/.motolii uniformly.
  if (!_wgetenv(L"HOME") && _wgetenv(L"USERPROFILE")) {
    _wputenv_s(L"HOME", _wgetenv(L"USERPROFILE"));
  }

  wchar_t self[MAX_PATH] = {};
  const DWORD self_len = ::GetModuleFileNameW(nullptr, self, MAX_PATH);
  if (self_len == 0 || self_len >= MAX_PATH) return;

  std::error_code ec;
  const std::filesystem::path exe_dir =
      std::filesystem::path(self).parent_path();
  const auto bundled_gst_plugins = exe_dir / L"gstreamer-1.0";
  const bool has_bundled_gst =
      std::filesystem::is_directory(bundled_gst_plugins, ec);

  std::wstring path = _wgetenv(L"PATH") ? _wgetenv(L"PATH") : L"";
  if (std::filesystem::exists(exe_dir / L"engine" / L"out", ec)) {
    path = (exe_dir / L"engine" / L"out").wstring() + L";" +
           exe_dir.wstring() + L";" + path;
  } else {
    for (std::filesystem::path d = exe_dir; d.has_relative_path();
         d = d.parent_path()) {
      if (std::filesystem::exists(d / L"engine" / L"edit.sh", ec)) {
        path = (d / L"engine" / L"out").wstring() + L";" + path;
        break;
      }
    }
  }
  if (!has_bundled_gst) {
    if (const wchar_t* gst = _wgetenv(L"GSTREAMER_1_0_ROOT_MSVC_X86_64")) {
      path = (std::filesystem::path(gst) / L"bin").wstring() + L";" + path;
    }
  }
  _wputenv_s(L"PATH", path.c_str());

  // Pin bundled GStreamer plugins and disable external scanner to avoid host DLL collisions.
  if (has_bundled_gst) {
    _wputenv_s(L"GST_PLUGIN_PATH_1_0", bundled_gst_plugins.c_str());
    _wputenv_s(L"GST_PLUGIN_SYSTEM_PATH_1_0", bundled_gst_plugins.c_str());
    _wputenv_s(L"GST_REGISTRY_FORK", L"no");
  }
}

void ComputeInitialWindowRect(Win32Window::Point& origin,
                              Win32Window::Size& size) {
  // Match macOS MainFlutterWindow (NSScreen.main?.visibleFrame): open filling the work area.
  RECT work{};
  if (!::SystemParametersInfoW(SPI_GETWORKAREA, 0, &work, 0)) {
    origin = Win32Window::Point(10, 10);
    size = Win32Window::Size(1512, 900);
    return;
  }
  const POINT top_left = {work.left, work.top};
  HMONITOR monitor = ::MonitorFromPoint(top_left, MONITOR_DEFAULTTONEAREST);
  const UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
  const double scale = dpi > 0 ? static_cast<double>(dpi) / 96.0 : 1.0;

  const double phys_x = static_cast<double>((std::max)(0L, work.left));
  const double phys_y = static_cast<double>((std::max)(0L, work.top));
  const double phys_w = static_cast<double>((std::max)(800L, work.right - work.left));
  const double phys_h = static_cast<double>((std::max)(600L, work.bottom - work.top));

  origin = Win32Window::Point(static_cast<unsigned int>(phys_x / scale),
                              static_cast<unsigned int>(phys_y / scale));
  size = Win32Window::Size(static_cast<unsigned int>(phys_w / scale),
                           static_cast<unsigned int>(phys_h / scale));
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t* command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Prevent CWD DLL planting when launched via file association from Downloads or external folders.
  ::SetDllDirectoryW(L"");

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  ConfigureRuntimeEnvironment();

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments = GetCommandLineArguments();
  std::vector<std::string> opened_files;
  for (const auto& arg : command_line_arguments) {
    if (arg.empty() || arg[0] == '-') continue;
    const int wlen = MultiByteToWideChar(
        CP_UTF8, 0, arg.c_str(), static_cast<int>(arg.size()), nullptr, 0);
    if (wlen <= 0) continue;
    std::wstring warg(static_cast<size_t>(wlen), L'\0');
    MultiByteToWideChar(CP_UTF8, 0, arg.c_str(), static_cast<int>(arg.size()),
                        warg.data(), wlen);
    std::error_code ec;
    if (std::filesystem::is_regular_file(std::filesystem::path(warg), ec)) {
      opened_files.push_back(arg);
    }
  }
  if (!opened_files.empty()) {
    DeliverOpenedFiles(opened_files);
  }

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1512, 900);
  ComputeInitialWindowRect(origin, size);
  if (!window.Create(L"Motolii", origin, size)) {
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
