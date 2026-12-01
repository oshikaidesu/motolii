// Host-level GPU spatial upscaler using external AMD FSR 1.0 WGSL shaders
// (`fsr1_easu.wgsl` and `fsr1_rcas.wgsl` beside this file).

#include <filament/Engine.h>
#include <filament/RenderTarget.h>
#include <filament/Texture.h>

#include <cstdint>
#include <string>

#include "base/file_read.h"
#include "gpu/screen_interop.h"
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
  if (!from || !w || !h) return;
  if (from->getWidth() >= w && from->getHeight() >= h)
    return screen_place(s, from, to, w, h, nullptr);

  if (!s.place_fsr[0]) {
    screen_cache(s);
    const std::string& easu = fsr_wgsl("fsr1_easu.wgsl");
    if (!easu.empty())
      s.place_fsr[0] = interop::screen(s.engine, "fsr1_easu", easu.c_str(), 0);
  }
  if (!s.place_fsr[1]) {
    screen_cache(s);
    const std::string& rcas = fsr_wgsl("fsr1_rcas.wgsl");
    if (!rcas.empty())
      s.place_fsr[1] = interop::screen(s.engine, "fsr1_rcas", rcas.c_str(), 16);
  }
  if (!s.place_fsr[0] || !s.place_fsr[1])
    return screen_place(s, from, to, w, h, nullptr);

  if (!s.fsr_mid_tex || s.fsr_mid_w != w || s.fsr_mid_h != h) {
    if (s.fsr_mid_rt) s.engine->destroy(s.fsr_mid_rt), s.fsr_mid_rt = nullptr;
    if (s.fsr_mid_tex) {
      interop::invalidate_textures(s.engine);
      s.engine->destroy(s.fsr_mid_tex), s.fsr_mid_tex = nullptr;
    }
    s.fsr_mid_tex = Texture::Builder()
                        .width(w)
                        .height(h)
                        .levels(1)
                        .format(Texture::InternalFormat::RGBA8)
                        .usage(Texture::Usage::COLOR_ATTACHMENT |
                               Texture::Usage::SAMPLEABLE)
                        .build(*s.engine);
    s.fsr_mid_rt =
        RenderTarget::Builder()
            .texture(RenderTarget::AttachmentPoint::COLOR, s.fsr_mid_tex)
            .build(*s.engine);
    s.fsr_mid_w = w, s.fsr_mid_h = h;
  }

  interop::draw(s.engine, s.place_fsr[0], from, s.fsr_mid_rt, w, h, nullptr);
  const float u[4] = {sharpness, 0.0f, 0.0f, 0.0f};
  interop::parameters(s.engine, s.place_fsr[1], u, sizeof u, 0);
  interop::draw(s.engine, s.place_fsr[1], s.fsr_mid_tex, to, w, h, nullptr);
}

}  // namespace motolii
