#ifndef RUNNER_PLATFORM_CHANNELS_H_
#define RUNNER_PLATFORM_CHANNELS_H_

#include <windows.h>

#include <flutter/flutter_engine.h>
#include <shellapi.h>

#include <string>
#include <vector>

// Native Windows platform channels matching macOS Runner parity:
// - motolii/shade      (set {light: bool}) -> DWM dark/light title bar & caption color
// - motolii/pasteboard (read, drainOpened) -> clipboard file paths / pasted images / launch args
// - motolii/drops      (paths {paths, x, y}) -> WM_DROPFILES delivery to Dart
// - motolii/sampler    (sample) -> screen pixel eyedropper returning 6-digit hex or null
// - motolii/recent     (note <path>) -> Explorer Recent / Taskbar Jump List
void DeliverOpenedFiles(const std::vector<std::string>& paths);
void ApplyWindowShade(HWND window, bool light);
void AttachPlatformChannels(flutter::FlutterEngine* engine, HWND window);
void DetachPlatformChannels();
void HandleDropFiles(HWND window, HDROP hdrop);

#endif  // RUNNER_PLATFORM_CHANNELS_H_
