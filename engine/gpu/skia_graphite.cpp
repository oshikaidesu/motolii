#include "gpu/skia_graphite.h"

// Match libskia.a's release build so SkRefCntBase ABI aligns across TU boundaries.
#ifndef SK_RELEASE
#define SK_RELEASE 1
#endif
#include <include/core/SkCanvas.h>
#include <include/core/SkColorSpace.h>
#include <include/core/SkFontMgr.h>
#include <include/core/SkSurface.h>
#include <include/core/SkTypeface.h>
#include <include/gpu/graphite/BackendTexture.h>
#include <include/gpu/graphite/Context.h>
#include <include/gpu/graphite/ContextOptions.h>
#include <include/gpu/graphite/Image.h>
#include <include/gpu/graphite/ImageProvider.h>
#include <include/gpu/graphite/Recorder.h>
#include <include/gpu/graphite/Recording.h>
#include <include/gpu/graphite/Surface.h>
#include <include/gpu/graphite/dawn/DawnBackendContext.h>
#include <include/gpu/graphite/dawn/DawnGraphiteTypes.h>
#ifdef __APPLE__
#include <include/ports/SkFontMgr_mac_ct.h>
#endif

#include <cstdio>
#include <map>
#include <mutex>
#include <vector>

#include "base/runtime_errors.h"
#include "gpu/dawn_host.h"
#include "gpu/shared_image.h"

namespace motolii {

namespace {

class GraphiteImageProvider final : public skgpu::graphite::ImageProvider {
 public:
  sk_sp<SkImage> findOrCreate(skgpu::graphite::Recorder* r, const SkImage* img,
                              SkImage::RequiredProperties props) override {
    if (!r || !img) return nullptr;
    const uint64_t key =
        (uint64_t(img->uniqueID()) << 1) | uint64_t(props.fMipmapped ? 1 : 0);
    if (auto it = cache_.find(key); it != cache_.end()) return it->second;
    sk_sp<SkImage> tex = SkImages::TextureFromImage(r, img, props);
    if (!tex && props.fMipmapped)
      tex = SkImages::TextureFromImage(r, img, {false});
    if (tex) {
      if (cache_.size() >= 64) cache_.clear();
      cache_[key] = tex;
    }
    return tex;
  }
  void clear() { cache_.clear(); }

 private:
  std::map<uint64_t, sk_sp<SkImage>> cache_;
};

}  // namespace

struct SkiaGraphiteHost::Impl {
  std::unique_ptr<skgpu::graphite::Context> context;
  sk_sp<GraphiteImageProvider> image_provider;
  std::unique_ptr<skgpu::graphite::Recorder> recorder;
  sk_sp<SkFontMgr> font_mgr;
  std::mutex font_mu;
  std::map<std::string, sk_sp<SkTypeface>> typefaces;
  sk_sp<SkTypeface> default_typeface;
  int batch_depth = 0;
  bool batch_dirty = false;
  std::vector<WGPUTextureView> batch_views;
};

SkiaGraphiteHost::SkiaGraphiteHost(std::unique_ptr<Impl> impl)
    : impl_(std::move(impl)) {}

SkiaGraphiteHost::~SkiaGraphiteHost() {
  if (!impl_) return;
  if (impl_->image_provider) impl_->image_provider->clear();
  impl_->recorder.reset();
  impl_->image_provider.reset();
  if (impl_->context) {
    impl_->context->submit(skgpu::graphite::SyncToCpu::kYes);
    impl_->context.reset();
  }
  for (WGPUTextureView v : impl_->batch_views) wgpuTextureViewRelease(v);
  impl_->batch_views.clear();
}

std::unique_ptr<SkiaGraphiteHost> SkiaGraphiteHost::create(DawnHost& dawn) {
  if (!dawn.instance() || !dawn.device() || !dawn.queue()) return nullptr;
  skgpu::graphite::DawnBackendContext bc{};
  bc.fInstance = wgpu::Instance(dawn.instance());
  bc.fDevice = wgpu::Device(dawn.device());
  bc.fQueue = wgpu::Queue(dawn.queue());
  bc.fTick = skgpu::graphite::DawnNativeProcessEventsFunction;

  skgpu::graphite::ContextOptions opts{};
  auto ctx = skgpu::graphite::ContextFactory::MakeDawn(bc, opts);
  if (!ctx) {
    report_runtime_error("skia", "ContextFactory::MakeDawn failed");
    return nullptr;
  }
  auto provider = sk_make_sp<GraphiteImageProvider>();
  skgpu::graphite::RecorderOptions recOpts{};
  recOpts.fImageProvider = provider;
  auto rec = ctx->makeRecorder(recOpts);
  if (!rec) {
    report_runtime_error("skia", "makeRecorder failed");
    return nullptr;
  }
  auto impl = std::make_unique<Impl>();
  impl->context = std::move(ctx);
  impl->image_provider = std::move(provider);
  impl->recorder = std::move(rec);
#ifdef __APPLE__
  impl->font_mgr = SkFontMgr_New_CoreText(nullptr);
  if (impl->font_mgr) {
    impl->default_typeface =
        impl->font_mgr->legacyMakeTypeface("Helvetica Neue", SkFontStyle());
    if (!impl->default_typeface)
      impl->default_typeface =
          impl->font_mgr->legacyMakeTypeface(nullptr, SkFontStyle());
  }
#endif
  return std::unique_ptr<SkiaGraphiteHost>(
      new SkiaGraphiteHost(std::move(impl)));
}

bool SkiaGraphiteHost::draw(WGPUTexture target,
                            const std::function<void(SkCanvas&)>& fn) {
  if (!impl_ || !impl_->context || !impl_->recorder || !target || !fn)
    return false;

  const uint32_t w = wgpuTextureGetWidth(target);
  const uint32_t h = wgpuTextureGetHeight(target);
  if (w == 0 || h == 0) return false;

  // Wrap mip-level 0 explicitly so mipmapped Canvas2D textures (mipLevelCount>1)
  // wrap cleanly as single-level render targets without requiring Skia mipgen.
  WGPUTextureViewDescriptor vd{};
  vd.format = wgpuTextureGetFormat(target);
  vd.dimension = WGPUTextureViewDimension_2D;
  vd.baseMipLevel = 0;
  vd.mipLevelCount = 1;
  vd.baseArrayLayer = 0;
  vd.arrayLayerCount = 1;
  vd.aspect = WGPUTextureAspect_All;
  WGPUTextureView view = wgpuTextureCreateView(target, &vd);
  if (!view) {
    report_runtime_error("skia", "wgpuTextureCreateView failed");
    return false;
  }

  const skgpu::graphite::DawnTextureInfo info(
      skgpu::graphite::SampleCount::k1, skgpu::Mipmapped::kNo,
      static_cast<wgpu::TextureFormat>(vd.format),
      static_cast<wgpu::TextureUsage>(wgpuTextureGetUsage(target)),
      wgpu::TextureAspect::All);
  const auto btex = skgpu::graphite::BackendTextures::MakeDawn(
      SkISize::Make((int)w, (int)h), info, view);

  sk_sp<SkSurface> surface = SkSurfaces::WrapBackendTexture(
      impl_->recorder.get(), btex, SkColorSpace::MakeSRGB(), nullptr);
  if (!surface) {
    report_runtime_error("skia", "WrapBackendTexture failed (" +
                                     std::to_string(w) + "x" +
                                     std::to_string(h) + ")");
    wgpuTextureViewRelease(view);
    return false;
  }

  fn(*surface->getCanvas());
  surface.reset();

  if (impl_->batch_depth > 0) {
    impl_->batch_dirty = true;
    impl_->batch_views.push_back(view);
    return true;
  }

  auto recording = impl_->recorder->snap();
  if (!recording) {
    report_runtime_error("skia", "Recorder::snap returned null");
    wgpuTextureViewRelease(view);
    return false;
  }
  skgpu::graphite::InsertRecordingInfo insert{};
  insert.fRecording = recording.get();
  if (!impl_->context->insertRecording(insert)) {
    report_runtime_error("skia", "Context::insertRecording failed");
    wgpuTextureViewRelease(view);
    return false;
  }
  if (!impl_->context->submit(skgpu::graphite::SyncToCpu::kNo)) {
    report_runtime_error("skia", "Context::submit failed");
    wgpuTextureViewRelease(view);
    return false;
  }
  wgpuTextureViewRelease(view);
  return true;
}

void SkiaGraphiteHost::begin_batch() {
  if (impl_) ++impl_->batch_depth;
}

void SkiaGraphiteHost::end_batch() {
  if (!impl_ || impl_->batch_depth <= 0) return;
  if (--impl_->batch_depth > 0) return;
  if (impl_->batch_dirty && impl_->recorder && impl_->context) {
    auto recording = impl_->recorder->snap();
    if (!recording) {
      report_runtime_error("skia", "batched Recorder::snap returned null");
    } else {
      skgpu::graphite::InsertRecordingInfo insert{};
      insert.fRecording = recording.get();
      if (!impl_->context->insertRecording(insert)) {
        report_runtime_error("skia", "batched Context::insertRecording failed");
      } else if (!impl_->context->submit(skgpu::graphite::SyncToCpu::kNo)) {
        report_runtime_error("skia", "batched Context::submit failed");
      }
    }
  }
  impl_->batch_dirty = false;
  for (WGPUTextureView v : impl_->batch_views) wgpuTextureViewRelease(v);
  impl_->batch_views.clear();
}

bool SkiaGraphiteHost::draw(SharedImage& target,
                            const std::function<void(SkCanvas&)>& fn) {
  WGPUTexture tex = target.begin_dawn();
  if (!tex) {
    report_runtime_error("skia", "SharedImage::begin_dawn failed");
    return false;
  }
  const bool ok = draw(tex, fn);
  if (ok) {
    target.set_origin(SharedImageOrigin::TopLeft);
    target.set_cleared(true);
  }
  return ok;
}

sk_sp<SkTypeface> SkiaGraphiteHost::typeface(const std::string& font_path) {
  if (!impl_) return nullptr;
  std::lock_guard<std::mutex> lock(impl_->font_mu);
  if (font_path.empty()) return impl_->default_typeface;
  if (auto it = impl_->typefaces.find(font_path); it != impl_->typefaces.end())
    return it->second ? it->second : impl_->default_typeface;
  sk_sp<SkTypeface> tf;
  if (impl_->font_mgr) tf = impl_->font_mgr->makeFromFile(font_path.c_str());
  impl_->typefaces[font_path] = tf;
  return tf ? tf : impl_->default_typeface;
}

sk_sp<SkFontMgr> SkiaGraphiteHost::font_mgr() const {
  return impl_ ? impl_->font_mgr : nullptr;
}

}  // namespace motolii
