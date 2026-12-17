// Native Windows platform channels mirroring macOS MainFlutterWindow.swift + PasteboardFiles.swift.
#include "platform_channels.h"

#include <dwmapi.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <flutter_windows.h>
#include <shlobj.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <limits>
#include <memory>
#include <string>
#include <vector>

namespace {

#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif

#ifndef DWMWA_CAPTION_COLOR
#define DWMWA_CAPTION_COLOR 35
#endif

constexpr const wchar_t kSamplerWindowClass[] = L"MOTOLII_COLOR_SAMPLER_OVERLAY";

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) return {};
  const int len =
      MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(),
                          static_cast<int>(utf8.size()), nullptr, 0);
  if (len <= 0) return {};
  std::wstring out(static_cast<size_t>(len), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(), static_cast<int>(utf8.size()),
                      out.data(), len);
  return out;
}

std::string WideToUtf8(const std::wstring& wide) {
  if (wide.empty()) return {};
  const int len =
      WideCharToMultiByte(CP_UTF8, 0, wide.c_str(),
                          static_cast<int>(wide.size()), nullptr, 0, nullptr,
                          nullptr);
  if (len <= 0) return {};
  std::string out(static_cast<size_t>(len), '\0');
  WideCharToMultiByte(CP_UTF8, 0, wide.c_str(), static_cast<int>(wide.size()),
                      out.data(), len, nullptr, nullptr);
  return out;
}

std::string WriteTempBytes(const uint8_t* data, size_t size,
                           const wchar_t* ext) {
  if (!data || size == 0) return {};
  const DWORD needed = GetTempPathW(0, nullptr);
  if (needed == 0) return {};
  std::wstring temp_root(static_cast<size_t>(needed), L'\0');
  const DWORD got = GetTempPathW(needed, temp_root.data());
  if (got == 0 || got >= needed) return {};
  temp_root.resize(got);

  static std::atomic<uint64_t> seq{0};
  const auto pid = static_cast<unsigned long long>(GetCurrentProcessId());
  const auto stamp = static_cast<unsigned long long>(
      std::chrono::duration_cast<std::chrono::milliseconds>(
          std::chrono::system_clock::now().time_since_epoch())
          .count());

  std::wstring dir;
  bool created = false;
  for (int attempt = 0; attempt < 8; ++attempt) {
    const unsigned long long id = seq.fetch_add(1, std::memory_order_relaxed);
    dir = temp_root + L"motolii_pasted_" + std::to_wstring(pid) + L"_" +
          std::to_wstring(stamp) + L"_" + std::to_wstring(id);
    if (CreateDirectoryW(dir.c_str(), nullptr)) {
      created = true;
      break;
    }
    if (GetLastError() != ERROR_ALREADY_EXISTS) return {};
  }
  if (!created) return {};

  const std::wstring path = dir + L"\\pasted." + ext;
  FILE* fp = nullptr;
  if (_wfopen_s(&fp, path.c_str(), L"wb") != 0 || !fp) {
    RemoveDirectoryW(dir.c_str());
    return {};
  }
  const size_t written = std::fwrite(data, 1, size, fp);
  std::fclose(fp);
  if (written != size) {
    DeleteFileW(path.c_str());
    RemoveDirectoryW(dir.c_str());
    return {};
  }
  return WideToUtf8(path);
}

std::string WriteDibAsBmpTemp(const uint8_t* dib, size_t dib_size) {
  if (!dib || dib_size < sizeof(BITMAPINFOHEADER)) return {};
  BITMAPINFOHEADER bih{};
  std::memcpy(&bih, dib, sizeof(bih));
  if (bih.biSize < sizeof(BITMAPINFOHEADER) ||
      static_cast<uint64_t>(bih.biSize) > static_cast<uint64_t>(dib_size)) {
    return {};
  }

  uint64_t color_table_bytes = 0;
  if (bih.biBitCount <= 8) {
    if (bih.biBitCount == 0) return {};
    const uint64_t max_entries = 1ull << bih.biBitCount;
    const uint64_t entries =
        bih.biClrUsed != 0 ? static_cast<uint64_t>(bih.biClrUsed) : max_entries;
    if (entries > 256ull) return {};
    color_table_bytes = entries * static_cast<uint64_t>(sizeof(RGBQUAD));
  } else if (bih.biCompression == BI_BITFIELDS &&
             bih.biSize == sizeof(BITMAPINFOHEADER)) {
    color_table_bytes = 3ull * static_cast<uint64_t>(sizeof(DWORD));
  }

  const uint64_t total_size =
      static_cast<uint64_t>(sizeof(BITMAPFILEHEADER)) +
      static_cast<uint64_t>(dib_size);
  const uint64_t pixel_offset =
      static_cast<uint64_t>(sizeof(BITMAPFILEHEADER)) +
      static_cast<uint64_t>(bih.biSize) + color_table_bytes;
  if (total_size > (std::numeric_limits<uint32_t>::max)() ||
      pixel_offset > total_size) {
    return {};
  }

  BITMAPFILEHEADER bfh{};
  bfh.bfType = 0x4D42;  // "BM"
  bfh.bfSize = static_cast<DWORD>(total_size);
  bfh.bfOffBits = static_cast<DWORD>(pixel_offset);

  std::vector<uint8_t> bmp(static_cast<size_t>(total_size));
  std::memcpy(bmp.data(), &bfh, sizeof(bfh));
  std::memcpy(bmp.data() + sizeof(bfh), dib, dib_size);
  return WriteTempBytes(bmp.data(), bmp.size(), L"bmp");
}

std::vector<std::string> ReadClipboardPaths(HWND owner) {
  std::vector<std::string> paths;
  std::vector<uint8_t> png_bytes;
  std::vector<uint8_t> dib_bytes;

  if (!OpenClipboard(owner)) return paths;

  if (IsClipboardFormatAvailable(CF_HDROP)) {
    if (HANDLE h = GetClipboardData(CF_HDROP)) {
      // CF_HDROP clipboard data is itself an HDROP (HGLOBAL); DragQueryFileW locks it internally.
      auto hdrop = static_cast<HDROP>(h);
      const UINT count = DragQueryFileW(hdrop, 0xFFFFFFFFu, nullptr, 0);
      for (UINT i = 0; i < count; ++i) {
        const UINT chars = DragQueryFileW(hdrop, i, nullptr, 0);
        if (chars == 0) continue;
        std::wstring buf(static_cast<size_t>(chars) + 1, L'\0');
        const UINT got = DragQueryFileW(hdrop, i, buf.data(), chars + 1);
        if (got > 0) {
          buf.resize(got);
          paths.push_back(WideToUtf8(buf));
        }
      }
    }
  }

  if (paths.empty()) {
    const UINT cf_png = RegisterClipboardFormatW(L"PNG");
    if (cf_png != 0 && IsClipboardFormatAvailable(cf_png)) {
      if (HANDLE h = GetClipboardData(cf_png)) {
        const size_t sz = GlobalSize(h);
        if (const auto* bytes = static_cast<const uint8_t*>(GlobalLock(h))) {
          if (sz > 0) png_bytes.assign(bytes, bytes + sz);
          GlobalUnlock(h);
        }
      }
    }
    if (IsClipboardFormatAvailable(CF_DIB)) {
      if (HANDLE h = GetClipboardData(CF_DIB)) {
        const size_t sz = GlobalSize(h);
        if (const auto* bytes = static_cast<const uint8_t*>(GlobalLock(h))) {
          if (sz > 0) dib_bytes.assign(bytes, bytes + sz);
          GlobalUnlock(h);
        }
      }
    }
  }

  // Release the system clipboard before performing disk I/O.
  CloseClipboard();

  if (paths.empty() && !png_bytes.empty()) {
    std::string p = WriteTempBytes(png_bytes.data(), png_bytes.size(), L"png");
    if (!p.empty()) paths.push_back(std::move(p));
  }
  if (paths.empty() && !dib_bytes.empty()) {
    std::string p = WriteDibAsBmpTemp(dib_bytes.data(), dib_bytes.size());
    if (!p.empty()) paths.push_back(std::move(p));
  }
  return paths;
}

flutter::EncodableList ToEncodableList(const std::vector<std::string>& items) {
  flutter::EncodableList out;
  out.reserve(items.size());
  for (const auto& s : items) out.emplace_back(s);
  return out;
}

// Asynchronous non-blocking screen pixel eyedropper overlay.
struct ScreenSampler {
  HWND overlay = nullptr;
  std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> pending;
  bool class_registered = false;

  void Cancel() {
    if (overlay) {
      HWND w = overlay;
      overlay = nullptr;
      DestroyWindow(w);
    }
    if (pending) {
      auto res = std::move(pending);
      res->Success();
    }
  }

  void FinishWithPoint(POINT pt) {
    // Detach overlay before hiding/destroying so synchronous WM_ACTIVATE(WA_INACTIVE) never cancels us.
    HWND w = overlay;
    overlay = nullptr;
    if (w) {
      DestroyWindow(w);
    }
    std::string hex;
    if (HDC hdc = GetDC(nullptr)) {
      const COLORREF c = GetPixel(hdc, pt.x, pt.y);
      ReleaseDC(nullptr, hdc);
      if (c != CLR_INVALID) {
        char buf[16] = {};
        snprintf(buf, sizeof(buf), "%02x%02x%02x",
                 static_cast<unsigned int>(GetRValue(c)),
                 static_cast<unsigned int>(GetGValue(c)),
                 static_cast<unsigned int>(GetBValue(c)));
        hex = buf;
      }
    }
    if (pending) {
      auto res = std::move(pending);
      if (hex.empty()) {
        res->Success();
      } else {
        res->Success(flutter::EncodableValue(hex));
      }
    }
  }

  static LRESULT CALLBACK WndProc(HWND hwnd, UINT msg, WPARAM wparam,
                                  LPARAM lparam) noexcept {
    auto* self = reinterpret_cast<ScreenSampler*>(
        GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    switch (msg) {
      case WM_NCCREATE: {
        auto* cs = reinterpret_cast<CREATESTRUCTW*>(lparam);
        SetWindowLongPtrW(hwnd, GWLP_USERDATA,
                          reinterpret_cast<LONG_PTR>(cs->lpCreateParams));
        return TRUE;
      }
      case WM_SETCURSOR:
        SetCursor(LoadCursorW(nullptr, IDC_CROSS));
        return TRUE;
      case WM_LBUTTONDOWN:
        if (self) {
          POINT pt{};
          GetCursorPos(&pt);
          self->FinishWithPoint(pt);
        }
        return 0;
      case WM_RBUTTONDOWN:
      case WM_MBUTTONDOWN:
        if (self) self->Cancel();
        return 0;
      case WM_KEYDOWN:
        if (wparam == VK_ESCAPE && self) {
          self->Cancel();
          return 0;
        }
        break;
      case WM_ACTIVATE:
        if (LOWORD(wparam) == WA_INACTIVE && self && self->overlay == hwnd) {
          self->Cancel();
          return 0;
        }
        break;
      case WM_NCDESTROY:
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, 0);
        if (self && self->overlay == hwnd) {
          self->overlay = nullptr;
          if (self->pending) {
            auto res = std::move(self->pending);
            res->Success();
          }
        }
        break;
      default:
        break;
    }
    return DefWindowProcW(hwnd, msg, wparam, lparam);
  }

  void Start(std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
    Cancel();
    HINSTANCE hinst = GetModuleHandleW(nullptr);
    if (!class_registered) {
      WNDCLASSW wc{};
      wc.lpfnWndProc = &ScreenSampler::WndProc;
      wc.hInstance = hinst;
      wc.hCursor = LoadCursorW(nullptr, IDC_CROSS);
      wc.hbrBackground = static_cast<HBRUSH>(GetStockObject(BLACK_BRUSH));
      wc.lpszClassName = kSamplerWindowClass;
      if (RegisterClassW(&wc) != 0 ||
          GetLastError() == ERROR_CLASS_ALREADY_EXISTS) {
        class_registered = true;
      } else {
        result->Success();
        return;
      }
    }

    const int vx = GetSystemMetrics(SM_XVIRTUALSCREEN);
    const int vy = GetSystemMetrics(SM_YVIRTUALSCREEN);
    const int vw = GetSystemMetrics(SM_CXVIRTUALSCREEN);
    const int vh = GetSystemMetrics(SM_CYVIRTUALSCREEN);
    pending = std::move(result);
    overlay = CreateWindowExW(
        WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_LAYERED, kSamplerWindowClass,
        L"", WS_POPUP, vx, vy, vw, vh, nullptr, nullptr, hinst, this);
    if (!overlay) {
      Cancel();
      return;
    }
    // Alpha=1 keeps the overlay visually invisible while receiving cursor and mouse events.
    SetLayeredWindowAttributes(overlay, 0, 1, LWA_ALPHA);
    ShowWindow(overlay, SW_SHOW);
    if (overlay) {
      SetForegroundWindow(overlay);
      SetFocus(overlay);
    }
  }
};

struct ChannelState {
  HWND window = nullptr;
  bool dart_ready = false;
  bool last_light_shade = false;
  std::vector<std::string> pending_opened;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> recent;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> shade;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> pasteboard;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> drops;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> sampler;
  ScreenSampler screen_sampler;
};

ChannelState& State() {
  static ChannelState s;
  return s;
}

}  // namespace

void DeliverOpenedFiles(const std::vector<std::string>& paths) {
  if (paths.empty()) return;
  auto& st = State();
  if (st.dart_ready && st.drops) {
    flutter::EncodableMap args;
    args[flutter::EncodableValue("paths")] =
        flutter::EncodableValue(ToEncodableList(paths));
    st.drops->InvokeMethod("paths",
                           std::make_unique<flutter::EncodableValue>(args));
  } else {
    st.pending_opened.insert(st.pending_opened.end(), paths.begin(),
                             paths.end());
  }
}

void ApplyWindowShade(HWND window, bool light) {
  State().last_light_shade = light;
  if (!window) return;
  const BOOL dark = light ? FALSE : TRUE;
  DwmSetWindowAttribute(window, DWMWA_USE_IMMERSIVE_DARK_MODE, &dark,
                        sizeof(dark));
  // Match Motolii's title bar tone on Windows 11 (ignored on Windows 10).
  const COLORREF caption = light ? RGB(244, 244, 246) : RGB(20, 20, 22);
  DwmSetWindowAttribute(window, DWMWA_CAPTION_COLOR, &caption, sizeof(caption));
}

void AttachPlatformChannels(flutter::FlutterEngine* engine, HWND window) {
  auto& st = State();
  st.window = window;
  auto* messenger = engine->messenger();
  const auto* codec = &flutter::StandardMethodCodec::GetInstance();

  st.recent = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "motolii/recent", codec);
  st.recent->SetMethodCallHandler([](const auto& call, auto result) {
    const auto* path = std::get_if<std::string>(call.arguments());
    if (call.method_name() != "note" || !path) {
      result->NotImplemented();
      return;
    }
    std::wstring wide = Utf8ToWide(*path);
    std::replace(wide.begin(), wide.end(), L'/', L'\\');
    if (!wide.empty()) {
      SHAddToRecentDocs(SHARD_PATHW, wide.c_str());
    }
    result->Success();
  });

  st.shade = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "motolii/shade", codec);
  st.shade->SetMethodCallHandler([](const auto& call, auto result) {
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    if (call.method_name() != "set" || !args) {
      result->NotImplemented();
      return;
    }
    const auto it = args->find(flutter::EncodableValue("light"));
    const auto* light =
        it != args->end() ? std::get_if<bool>(&it->second) : nullptr;
    if (!light) {
      result->NotImplemented();
      return;
    }
    ApplyWindowShade(State().window, *light);
    result->Success();
  });

  st.pasteboard =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          messenger, "motolii/pasteboard", codec);
  st.pasteboard->SetMethodCallHandler([](const auto& call, auto result) {
    auto& s = State();
    if (call.method_name() == "read") {
      result->Success(
          flutter::EncodableValue(ToEncodableList(ReadClipboardPaths(s.window))));
      return;
    }
    if (call.method_name() == "drainOpened") {
      s.dart_ready = true;
      auto queued = std::move(s.pending_opened);
      s.pending_opened.clear();
      result->Success(flutter::EncodableValue(ToEncodableList(queued)));
      return;
    }
    result->NotImplemented();
  });

  st.drops = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "motolii/drops", codec);

  st.sampler = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "motolii/sampler", codec);
  st.sampler->SetMethodCallHandler([](const auto& call, auto result) {
    if (call.method_name() != "sample") {
      result->NotImplemented();
      return;
    }
    State().screen_sampler.Start(std::move(result));
  });
}

void DetachPlatformChannels() {
  auto& st = State();
  st.screen_sampler.Cancel();
  if (st.recent) st.recent->SetMethodCallHandler(nullptr);
  if (st.shade) st.shade->SetMethodCallHandler(nullptr);
  if (st.pasteboard) st.pasteboard->SetMethodCallHandler(nullptr);
  if (st.drops) st.drops->SetMethodCallHandler(nullptr);
  if (st.sampler) st.sampler->SetMethodCallHandler(nullptr);
  st.recent.reset();
  st.shade.reset();
  st.pasteboard.reset();
  st.drops.reset();
  st.sampler.reset();
  st.window = nullptr;
  st.dart_ready = false;
}

void HandleDropFiles(HWND window, HDROP hdrop) {
  if (!hdrop) return;
  std::vector<std::string> paths;
  const UINT count = DragQueryFileW(hdrop, 0xFFFFFFFFu, nullptr, 0);
  paths.reserve(count);
  for (UINT i = 0; i < count; ++i) {
    const UINT chars = DragQueryFileW(hdrop, i, nullptr, 0);
    if (chars == 0) continue;
    std::wstring buf(static_cast<size_t>(chars) + 1, L'\0');
    const UINT got = DragQueryFileW(hdrop, i, buf.data(), chars + 1);
    if (got > 0) {
      buf.resize(got);
      paths.push_back(WideToUtf8(buf));
    }
  }
  POINT pt{};
  const BOOL has_pt = DragQueryPoint(hdrop, &pt);
  DragFinish(hdrop);

  auto& st = State();
  if (paths.empty() || !st.drops) return;

  flutter::EncodableMap args;
  args[flutter::EncodableValue("paths")] =
      flutter::EncodableValue(ToEncodableList(paths));
  if (has_pt && window) {
    HMONITOR mon = MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST);
    const UINT dpi = FlutterDesktopGetDpiForMonitor(mon);
    const double scale = dpi > 0 ? static_cast<double>(dpi) / 96.0 : 1.0;
    args[flutter::EncodableValue("x")] =
        flutter::EncodableValue(static_cast<double>(pt.x) / scale);
    args[flutter::EncodableValue("y")] =
        flutter::EncodableValue(static_cast<double>(pt.y) / scale);
  }
  st.drops->InvokeMethod("paths",
                         std::make_unique<flutter::EncodableValue>(args));
}
