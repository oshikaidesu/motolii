// Host-level GPU spatial upscaler using external AMD FSR 1.0 WGSL shaders
// (`fsr1_easu.wgsl` and `fsr1_rcas.wgsl` beside this file).

#include <filament/RenderTarget.h>
#include <filament/Texture.h>

#include <cstdint>
#include <string>

#include "base/file_read.h"
#include "shelf/shelf_folders.h"
#include "stage/effects/screen_fx.h"
#include "stage/effects/screen_pool.h"
#include "stage/render/render_stage.h"

namespace motolii {

using filament::RenderTarget;
using filament::Texture;

namespace {
const std::string& fsr_wgsl(const char* name) {
  if (std::string(name) == "fsr1_easu.wgsl") {
    static const std::string easu =
        read_text(doc_engine("stage/effects/fsr1_easu.wgsl"));
    return easu;
  }
  static const std::string rcas =
      read_text(doc_engine("stage/effects/fsr1_rcas.wgsl"));
  return rcas;
}
}  // namespace

void screen_upscale(Stage& s, Texture* from, RenderTarget* to, uint32_t w,
                    uint32_t h, float sharpness) {
  if (!from || !s.dawn || !w || !h) return;
  if (from->getWidth() >= w && from->getHeight() >= h)
    return screen_place(s, from, to, w, h, nullptr);

  WGPUTexture fromWgpu = stage_wgpu_of(s, from);
  WGPUTexture toWgpu = stage_wgpu_of(s, to);
  if (!fromWgpu || !toWgpu) return screen_place(s, from, to, w, h, nullptr);

  if (!s.place_fsr[0]) {
    screen_cache(s);
    const std::string& easu = fsr_wgsl("fsr1_easu.wgsl");
    if (!easu.empty())
      s.place_fsr[0] = DawnPass::create(*s.dawn, "fsr1_easu", easu.c_str(), 1, 0);
  }
  if (!s.place_fsr[1]) {
    screen_cache(s);
    const std::string& rcas = fsr_wgsl("fsr1_rcas.wgsl");
    if (!rcas.empty())
      s.place_fsr[1] = DawnPass::create(*s.dawn, "fsr1_rcas", rcas.c_str(), 1, 16);
  }
  if (!s.place_fsr[0] || !s.place_fsr[1])
    return screen_place(s, from, to, w, h, nullptr);

  if (!s.fsr_mid_wgpu || s.fsr_mid_w != w || s.fsr_mid_h != h) {
    if (s.fsr_mid_wgpu) {
      wgpuTextureRelease(s.fsr_mid_wgpu), s.fsr_mid_wgpu = nullptr;
      s.dawn->bump_texture_gen();
    }
    s.fsr_mid_wgpu = s.dawn->create_texture(
        w, h, WGPUTextureFormat_RGBA8Unorm,
        WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding,
        "fsr_mid");
    s.fsr_mid_w = w, s.fsr_mid_h = h;
  }

  s.place_fsr[0]->draw(*s.dawn, &fromWgpu, 1, s.fsr_mid_wgpu);
  const float u[4] = {sharpness, 0.0f, 0.0f, 0.0f};
  s.place_fsr[1]->draw(*s.dawn, &s.fsr_mid_wgpu, 1, toWgpu, u, sizeof u);
}

}  // namespace motolii
