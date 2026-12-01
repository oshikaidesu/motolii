// The present inside's stage (engine/out/libmotolii.dll, motolii.h) as Flutter textures, without a copy: the engine
// draws each frame into a D3D12 texture shared by a DXGI handle (engine/stage/live_shared_windows.cpp), and its last
// finished one is handed to Flutter, whose ANGLE opens the handle. The Mac's twin is StageTexture in
// macos/Runner/MainFlutterWindow.swift.
// Channel "motolii/stage", method "start" {lib, handle (the Motolii* as a number), and which picture: front and
// frames, the names of its two calls ("motolii_front" and "motolii_frames" unless told)} -> texture id, or -1.
#include "live_texture.h"

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <flutter_texture_registrar.h>
#include <windows.h>

#include <atomic>
#include <cstdint>
#include <cstdlib>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

namespace {

// As engine/entry/motolii.h declares it.
struct MotoliiSharedFrame {
  void* handle;
  unsigned int width, height;
};
using FrontFn = void* (*)(void*);
using FramesFn = unsigned long long (*)(void*);
using FinishedFn = void (*)(void*, void (*)(void*), void*);
using FreeFn = void (*)(void*);
using CloseFn = void (*)(void*);

// One picture of the engine, registered as a texture.
struct LiveTexture {
  FlutterDesktopTextureRegistrarRef textures = nullptr;
  FrontFn front = nullptr;
  FreeFn freeFrame = nullptr;
  void* inside = nullptr;
  int64_t id = -1;
  std::mutex callMu;
  std::atomic<bool> stopped{false};
  FlutterDesktopGpuSurfaceDescriptor told{};

  // Flutter's raster thread asks for the picture to draw.
  static const FlutterDesktopGpuSurfaceDescriptor* Picture(size_t, size_t, void* self) {
    auto* t = static_cast<LiveTexture*>(self);
    std::lock_guard<std::mutex> lock(t->callMu);
    if (t->stopped.load(std::memory_order_acquire) || !t->front || !t->inside) return nullptr;
    auto* frame = static_cast<MotoliiSharedFrame*>(t->front(t->inside));
    if (!frame) return nullptr;
    t->told.struct_size = sizeof(FlutterDesktopGpuSurfaceDescriptor);
    t->told.handle = frame->handle;
    t->told.width = t->told.visible_width = frame->width;
    t->told.height = t->told.visible_height = frame->height;
    t->told.format = kFlutterDesktopPixelFormatBGRA8888;
    // Engine duplicates the DXGI NT handle per frame; close it once Flutter finishes reading.
    t->told.release_context = frame->handle;
    t->told.release_callback = +[](void* h) {
      if (h) CloseHandle(static_cast<HANDLE>(h));
    };
    // Free through libmotolii.dll's CRT so we never cross DLL heap boundaries.
    if (t->freeFrame) {
      t->freeFrame(frame);
    } else {
      std::free(frame);
    }
    return &t->told;
  }
};

std::mutex sharedMu;
std::map<std::string, std::unique_ptr<LiveTexture>> shared;
HMODULE activeLib = nullptr;
void* activeHandle = nullptr;
FlutterDesktopTextureRegistrarRef textures = nullptr;

void UnregisterAsync(std::unique_ptr<LiveTexture> tex,
                     FlutterDesktopTextureRegistrarRef reg) {
  if (!tex) return;
  {
    // Wait for any in-flight Picture() call to finish before caller closes `inside`.
    std::lock_guard<std::mutex> lock(tex->callMu);
    tex->stopped.store(true, std::memory_order_release);
    tex->inside = nullptr;
    tex->front = nullptr;
  }
  if (reg && tex->id >= 0) {
    LiveTexture* raw = tex.release();
    FlutterDesktopTextureRegistrarUnregisterExternalTexture(
        reg, raw->id,
        +[](void* p) { delete static_cast<LiveTexture*>(p); }, raw);
  }
}

void StopAllTextures() {
  std::vector<std::unique_ptr<LiveTexture>> old;
  FlutterDesktopTextureRegistrarRef reg = nullptr;
  {
    std::lock_guard<std::mutex> lock(sharedMu);
    reg = textures;
    old.reserve(shared.size());
    for (auto& [_, t] : shared) old.push_back(std::move(t));
    shared.clear();
  }
  for (auto& t : old) UnregisterAsync(std::move(t), reg);
}

void DetachFinished(HMODULE lib, void* inside) {
  if (!lib || !inside) return;
  if (auto finished = (FinishedFn)GetProcAddress(lib, "motolii_finished")) {
    finished(inside, +[](void*) {}, nullptr);
  }
}

// The engine says a picture is finished, on its own thread: each texture is marked new (any thread may).
void Finished(void*) {
  std::lock_guard<std::mutex> lock(sharedMu);
  if (!textures) return;
  for (const auto& [_, t] : shared) {
    if (t && !t->stopped.load(std::memory_order_acquire) && t->id >= 0) {
      FlutterDesktopTextureRegistrarMarkExternalTextureFrameAvailable(textures,
                                                                      t->id);
    }
  }
}

std::wstring Wide(const std::string& utf8) {
  int len = MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(), -1, nullptr, 0);
  if (len <= 0) return {};
  std::wstring out((size_t)len, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(), -1, out.data(), len);
  if (!out.empty()) out.pop_back();
  return out;
}

template <class T>
const T* Said(const flutter::EncodableMap& a, const char* name) {
  auto at = a.find(flutter::EncodableValue(name));
  return at == a.end() ? nullptr : std::get_if<T>(&at->second);
}

}  // namespace

void DetachLiveTextures() {
  HMODULE lib = nullptr;
  void* handle = nullptr;
  {
    std::lock_guard<std::mutex> lock(sharedMu);
    lib = activeLib;
    handle = activeHandle;
    activeLib = nullptr;
    activeHandle = nullptr;
  }
  // Detach engine callback first, then unregister all textures while `textures`
  // registrar is still valid, and only then clear the registrar pointer.
  DetachFinished(lib, handle);
  StopAllTextures();
  {
    std::lock_guard<std::mutex> lock(sharedMu);
    textures = nullptr;
  }
}

void AttachLiveTextures(flutter::FlutterEngine* engine) {
  textures = FlutterDesktopRegistrarGetTextureRegistrar(engine->GetRegistrarForPlugin("MotoliiStage"));
  static flutter::MethodChannel<flutter::EncodableValue> stage(engine->messenger(), "motolii/stage",
                                                              &flutter::StandardMethodCodec::GetInstance());
  stage.SetMethodCallHandler([](const auto& call, auto result) {
    const auto* a = std::get_if<flutter::EncodableMap>(call.arguments());
    if (call.method_name() == "stop") {
      void* target = nullptr;
      if (a) {
        auto at = a->find(flutter::EncodableValue("handle"));
        if (at != a->end() && !at->second.IsNull()) target = (void*)(intptr_t)at->second.LongValue();
      }
      HMODULE lib = nullptr;
      void* handle = nullptr;
      bool shouldStop = false;
      {
        std::lock_guard<std::mutex> lock(sharedMu);
        if (!target || activeHandle == target) {
          lib = activeLib;
          handle = activeHandle;
          activeLib = nullptr;
          activeHandle = nullptr;
          shouldStop = true;
        }
      }
      if (shouldStop) {
        StopAllTextures();
        DetachFinished(lib, handle);
      }
      return result->Success();
    }
    if (call.method_name() == "releaseLeaked") {
      StopAllTextures();
      HMODULE prevLib = nullptr;
      void* prevHandle = nullptr;
      {
        std::lock_guard<std::mutex> lock(sharedMu);
        prevLib = activeLib;
        prevHandle = activeHandle;
        activeLib = nullptr;
        activeHandle = nullptr;
      }
      if (!prevLib || !prevHandle) return result->Success(flutter::EncodableValue(false));
      DetachFinished(prevLib, prevHandle);
      if (auto closeFn = (CloseFn)GetProcAddress(prevLib, "motolii_close")) {
        closeFn(prevHandle);
        return result->Success(flutter::EncodableValue(true));
      }
      return result->Success(flutter::EncodableValue(false));
    }
    const std::string* lib = a ? Said<std::string>(*a, "lib") : nullptr;
    const flutter::EncodableValue* handle = nullptr;
    if (a) {
      auto at = a->find(flutter::EncodableValue("handle"));
      if (at != a->end() && !at->second.IsNull()) handle = &at->second;
    }
    if (call.method_name() != "start" || !lib || !handle) return result->NotImplemented();
    const std::string* f = Said<std::string>(*a, "front");
    const std::string* n = Said<std::string>(*a, "frames");
    const std::string frontName = f ? *f : "motolii_front", framesName = n ? *n : "motolii_frames";
    void* inside = (void*)(intptr_t)handle->LongValue();
    // If switching to a different engine handle without an intervening stop, tear down stale textures first.
    HMODULE staleLib = nullptr;
    void* staleHandle = nullptr;
    bool switchedHandle = false;
    {
      std::lock_guard<std::mutex> lock(sharedMu);
      if (activeHandle && activeHandle != inside) {
        staleLib = activeLib;
        staleHandle = activeHandle;
        activeLib = nullptr;
        activeHandle = nullptr;
        switchedHandle = true;
      }
    }
    if (switchedHandle) {
      StopAllTextures();
      DetachFinished(staleLib, staleHandle);
    } else {
      std::unique_ptr<LiveTexture> prev;
      FlutterDesktopTextureRegistrarRef reg = nullptr;
      {
        std::lock_guard<std::mutex> lock(sharedMu);
        reg = textures;
        if (auto old = shared.find(frontName); old != shared.end()) {
          prev = std::move(old->second);
          shared.erase(old);
        }
      }
      UnregisterAsync(std::move(prev), reg);
    }
    // The library Dart opened (dart:ffi): reuse the already-loaded module when present.
    const std::wstring wlib = Wide(*lib);
    HMODULE h = GetModuleHandleW(wlib.c_str());
    if (!h) h = LoadLibraryW(wlib.c_str());
    auto front = h ? (FrontFn)GetProcAddress(h, frontName.c_str()) : nullptr;
    auto frames = h ? (FramesFn)GetProcAddress(h, framesName.c_str()) : nullptr;
    auto freeFrame = h ? (FreeFn)GetProcAddress(h, "motolii_free") : nullptr;
    if (!front || !frames) return result->Success(flutter::EncodableValue((int64_t)-1));
    auto t = std::make_unique<LiveTexture>();
    t->textures = textures;
    t->front = front;
    t->freeFrame = freeFrame;
    t->inside = inside;
    FlutterDesktopTextureInfo info{};
    info.type = kFlutterDesktopGpuSurfaceTexture;
    info.gpu_surface_config.struct_size = sizeof(FlutterDesktopGpuSurfaceTextureConfig);
    info.gpu_surface_config.type = kFlutterDesktopGpuSurfaceTypeDxgiSharedHandle;
    info.gpu_surface_config.callback = &LiveTexture::Picture;
    info.gpu_surface_config.user_data = t.get();
    t->id = FlutterDesktopTextureRegistrarRegisterExternalTexture(textures, &info);
    const int64_t id = t->id;
    {
      std::lock_guard<std::mutex> lock(sharedMu);
      activeLib = h;
      activeHandle = inside;
      shared[frontName] = std::move(t);
    }
    if (auto finished = (FinishedFn)GetProcAddress(h, "motolii_finished")) finished(inside, &Finished, nullptr);
    Finished(nullptr);  // (a picture finished before the listener above was set would otherwise wait for the next one)
    result->Success(flutter::EncodableValue(id));
  });
  // The live glass study and the screen's eyedropper are the Mac's alone so far.
  for (const char* name : {"motolii/glass", "motolii/sampler"}) {
    static std::map<std::string, std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>> others;
    others[name] = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
        engine->messenger(), name, &flutter::StandardMethodCodec::GetInstance());
    others[name]->SetMethodCallHandler([](const auto&, auto result) { result->NotImplemented(); });
  }
}
