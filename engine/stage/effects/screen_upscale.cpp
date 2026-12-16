// Pure Dawn GPU spatial upscaler using external AMD FSR 1.0 WGSL shaders.

#include <cstdint>
#include <string>

#include "base/file_read.h"
#include "shelf/shelf_folders.h"
#include "stage/effects/screen_fx.h"
#include "stage/effects/screen_pool.h"
#include "stage/render/render_stage.h"

namespace motolii {

namespace {
bool ensure_fsr(Stage& s, int idx, const char* label, const char* relPath,
                uint32_t uBytes) {
  if (!s.place_fsr[idx]) {
    screen_cache(s);
    const std::string code = read_text(doc_engine(relPath));
    if (!code.empty())
      s.place_fsr[idx] =
          DawnPass::create(*s.dawn, label, code.c_str(), 1, uBytes);
  }
  return s.place_fsr[idx] != nullptr;
}
}  // namespace

void screen_upscale_wgpu(Stage& s, WGPUTexture fromWgpu, WGPUTexture toWgpu,
                         uint32_t w, uint32_t h, float sharpness) {
  if (!fromWgpu || !toWgpu || !s.dawn || !w || !h) return;
  if (wgpuTextureGetWidth(fromWgpu) >= w && wgpuTextureGetHeight(fromWgpu) >= h)
    return screen_place_wgpu(s, fromWgpu, toWgpu);

  if (!ensure_fsr(s, 0, "fsr1_easu", "stage/effects/fsr1_easu.wgsl", 0) ||
      !ensure_fsr(s, 1, "fsr1_rcas", "stage/effects/fsr1_rcas.wgsl", 16))
    return screen_place_wgpu(s, fromWgpu, toWgpu);

  if (!s.fsr_mid_wgpu || s.fsr_mid_w != w || s.fsr_mid_h != h) {
    s.dawn->release_texture(s.fsr_mid_wgpu);
    s.fsr_mid_wgpu = s.dawn->create_texture(
        w, h, WGPUTextureFormat_RGBA8Unorm,
        WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding,
        "fsr_mid");
    s.fsr_mid_w = w, s.fsr_mid_h = h;
  }
  if (!s.fsr_mid_wgpu) return screen_place_wgpu(s, fromWgpu, toWgpu);

  s.place_fsr[0]->draw(*s.dawn, &fromWgpu, 1, s.fsr_mid_wgpu);
  const float u[4] = {sharpness, 0.0f, 0.0f, 0.0f};
  s.place_fsr[1]->draw(*s.dawn, &s.fsr_mid_wgpu, 1, toWgpu, u, sizeof u);
}

}  // namespace motolii
