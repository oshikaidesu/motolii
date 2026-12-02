#ifndef MOTOLII_GPU_SKIA_GRAPHITE_H_
#define MOTOLII_GPU_SKIA_GRAPHITE_H_

// Native Skia Graphite 2D GPU host running directly on Motolii's shared Dawn
// WGPUDevice / WGPUQueue. Renders Canvas2D / p5.js / Dwitter / tixy / vector
// graphics directly into any Dawn WGPUTexture or SharedImage with zero copies.

#include <webgpu/webgpu.h>

#include <cstdint>
#include <functional>
#include <memory>
#include <string>

class SkCanvas;
class SkFontMgr;
class SkTypeface;
template <typename T>
class sk_sp;

namespace motolii {

class DawnHost;
class SharedImage;

class SkiaGraphiteHost {
 public:
  ~SkiaGraphiteHost();
  SkiaGraphiteHost(const SkiaGraphiteHost&) = delete;
  SkiaGraphiteHost& operator=(const SkiaGraphiteHost&) = delete;

  // Attaches a Skia Graphite Context to Motolii's existing DawnHost (no extra
  // GPU device or queue is created).
  static std::unique_ptr<SkiaGraphiteHost> create(DawnHost& dawn);

  // Draws directly onto `target` (WGPUTexture with RenderAttachment usage,
  // e.g. RGBA8Unorm or BGRA8Unorm) via Skia Graphite and submits to Dawn's
  // queue without CPU blocking (SyncToCpu::kNo).
  bool draw(WGPUTexture target, const std::function<void(SkCanvas&)>& fn);

  // Convenience overload for drawing directly into a SharedImage.
  bool draw(SharedImage& target, const std::function<void(SkCanvas&)>& fn);

  // Groups multiple `draw()` calls into one Graphite recording & Dawn queue
  // submit. Nested scopes are supported; the outermost `end_batch()` submits.
  void begin_batch();
  void end_batch();

  // Loads and caches a typeface from a font file path, falling back to the
  // system default (macOS CoreText) if empty or unreadable.
  sk_sp<SkTypeface> typeface(const std::string& font_path);

  // Returns the platform FontMgr (CoreText on macOS) for SkSVGDOM text nodes.
  sk_sp<SkFontMgr> font_mgr() const;

 private:
  struct Impl;
  std::unique_ptr<Impl> impl_;
  explicit SkiaGraphiteHost(std::unique_ptr<Impl> impl);
};

}  // namespace motolii

#endif  // MOTOLII_GPU_SKIA_GRAPHITE_H_
