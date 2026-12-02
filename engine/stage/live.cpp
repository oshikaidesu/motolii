#include "stage/live.h"

#include <filament/Engine.h>
#include <filament/Fence.h>
#include <filament/RenderTarget.h>
#include <filament/Renderer.h>
#include <filament/Texture.h>
#include <filament/View.h>
#include <math/vec2.h>
#include <thorvg.h>
#include <webgpu/webgpu.h>

#include <cmath>
#include <cstdint>
#include <initializer_list>

#include "gpu/gpu_interop.h"
#include "stage/effects/screen_fx.h"
#include "stage/render/render_layers.h"
#include "stage/render/render_stage.h"

namespace motolii {

using filament::Engine;
using filament::Fence;
using filament::RenderTarget;
using filament::Texture;
using filament::math::float2;

namespace {

// Draws the editing overlay on top of the frame in buffer i of the editing
// window's Live.
//
// ThorVG draws into the same buffer after Filament has finished, without
// clearing it, on the same device and queue (the approach canvas.h uses). The
// overlay has a half-transparent cover over the area outside the stage, then
// for the selected layer its outline, four corner handles, a rotation handle,
// and the pivot, and a thin outline for the layer under the pointer. It
// reproduces what stage_view.dart used to draw in the app.
void desk_marks(Stage& s, Live* l, int i) {
  const auto k = s.desk;

  void *device = s.dawn_device() ? (void*)s.dawn_device()
                                 : interop::device(s.engine),
       *instance = s.dawn_instance() ? (void*)s.dawn_instance()
                                     : interop::instance(s.engine);
  const int s_w = s.w, s_h = s.h;
  interop::on_driver(s.engine, [l, i, k, device, instance, s_w, s_h] {
    auto& canvas = reinterpret_cast<tvg::WgCanvas*&>(l->marks[i]);
    if (!canvas) {
      // Same as canvas.h. Initialization is reference counted, so once is
      // enough.
      tvg::Initializer::init(0);
      canvas = tvg::WgCanvas::gen();
      // The last argument, 2, selects drawing over existing content
      // (thorvg_over.patch).
      if (!canvas ||
          canvas->target(device, instance, l->shared[i], k.w, k.h,
                         tvg::ColorSpace::ABGR8888S, 2) !=
              tvg::Result::Success) {
        delete canvas;
        canvas = nullptr;
        return;
      }
    }
    canvas->remove();
    const float pt = (float)k.point;
    const auto at = [&](double x, double y) {
      return float2{(float)(x * k.scale + k.x), (float)(y * k.scale + k.y)};
    };
    struct Frame {
      float2 c[4], top, mid, pivot;
    };
    // Corners of a layer's box on the screen, rotated clockwise about its
    // center. f holds the center x, y, width, height, rotation in degrees, and
    // the pivot x, y.
    const auto frame = [&](const double* f) {
      const double turn = f[4] * 3.14159265358979 / 180.0, cs = std::cos(turn),
                   sn = std::sin(turn);
      const auto local = [&](double u, double v) {
        const double x = u * 0.5 * f[2], y = v * 0.5 * f[3];
        return at(f[0] + x * cs - y * sn, f[1] + x * sn + y * cs);
      };
      return Frame{{local(-1, -1), local(1, -1), local(1, 1), local(-1, 1)},
                   local(0, -1),
                   at(f[0], f[1]),
                   at(f[5], f[6])};
    };
    // The overlay is deliberately quiet: no dark edging, thin lines, small
    // handles, and slight transparency. The accent color matches the app's.
    const auto line = [&](std::initializer_list<float2> pts, bool closed,
                          float width, uint8_t a) {
      tvg::Shape* sh = tvg::Shape::gen();
      bool first = true;
      for (float2 p : pts) {
        if (first)
          sh->moveTo(p.x, p.y);
        else
          sh->lineTo(p.x, p.y);
        first = false;
      }
      if (closed) sh->close();
      sh->strokeWidth(width * pt), sh->strokeFill(0xB3, 0xC6, 0x6B, a),
          sh->strokeCap(tvg::StrokeCap::Round);
      canvas->add(sh);
    };
    const auto square = [&](float2 c, float half) {
      tvg::Shape* sh = tvg::Shape::gen();
      sh->appendRect(c.x - half * pt, c.y - half * pt, 2.f * half * pt,
                     2.f * half * pt, 0.6f * pt, 0.6f * pt);
      sh->fill(0xB3, 0xC6, 0x6B, 230);
      canvas->add(sh);
    };
    const auto dot = [&](float2 c, float r) {
      tvg::Shape* sh = tvg::Shape::gen();
      sh->appendCircle(c.x, c.y, r * pt, r * pt);
      sh->fill(0xB3, 0xC6, 0x6B, 230);
      canvas->add(sh);
    };
    // Half-cover the area outside the stage so the stage reads as the picture.
    tvg::Shape* off = tvg::Shape::gen();
    off->appendRect(0, 0, (float)k.w, (float)k.h);
    off->appendRect((float)k.x, (float)k.y, (float)(s_w * k.scale),
                    (float)(s_h * k.scale), 0, 0, false);
    // The app's surround color, Grey.g10, at about half opacity.
    off->fill(0x19, 0x19, 0x19, 140);
    canvas->add(off);
    // Boxcam camera gizmos in Edit View: rendered directly on the stage buffer
    // so camera frames stay locked to the rendered picture at 60fps.
    for (const Stage::CameraGizmo& cam : k.cameras) {
      const uint8_t cr = cam.picked ? 0xB3 : 0xC2;
      const uint8_t cg = cam.picked ? 0xC6 : 0xC2;
      const uint8_t cb = cam.picked ? 0x6B : 0xC2;
      const auto legible = [&](std::initializer_list<float2> pts, bool closed,
                               float width) {
        tvg::Shape* bg = tvg::Shape::gen();
        tvg::Shape* fg = tvg::Shape::gen();
        bool first = true;
        for (float2 p : pts) {
          if (first)
            bg->moveTo(p.x, p.y), fg->moveTo(p.x, p.y);
          else
            bg->lineTo(p.x, p.y), fg->lineTo(p.x, p.y);
          first = false;
        }
        if (closed) bg->close(), fg->close();
        bg->strokeWidth((width + 2.f) * pt), bg->strokeFill(0x00, 0x00, 0x00, 210),
            bg->strokeCap(tvg::StrokeCap::Round),
            bg->strokeJoin(tvg::StrokeJoin::Round);
        fg->strokeWidth(width * pt), fg->strokeFill(cr, cg, cb, 240),
            fg->strokeCap(tvg::StrokeCap::Round),
            fg->strokeJoin(tvg::StrokeJoin::Round);
        canvas->add(bg);
        canvas->add(fg);
      };
      if (cam.hasFrame) {
        const float2 c0 = at(cam.corners[0][0], cam.corners[0][1]);
        const float2 c1 = at(cam.corners[1][0], cam.corners[1][1]);
        const float2 c2 = at(cam.corners[2][0], cam.corners[2][1]);
        const float2 c3 = at(cam.corners[3][0], cam.corners[3][1]);
        legible({c0, c1, c2, c3}, true, cam.picked ? 2.f : 1.2f);
        // Rule-of-thirds guides.
        for (float t : {1.f / 3.f, 2.f / 3.f}) {
          const float2 v0 = c0 + (c1 - c0) * t, v1 = c3 + (c2 - c3) * t;
          const float2 h0 = c0 + (c3 - c0) * t, h1 = c1 + (c2 - c1) * t;
          for (const auto& seg :
               std::initializer_list<std::pair<float2, float2>>{{v0, v1},
                                                                {h0, h1}}) {
            tvg::Shape* g = tvg::Shape::gen();
            g->moveTo(seg.first.x, seg.first.y);
            g->lineTo(seg.second.x, seg.second.y);
            g->strokeWidth(1.f * pt), g->strokeFill(cr, cg, cb, 61);
            canvas->add(g);
          }
        }
        if (cam.picked) {
          for (float2 p : {c0, c1, c2, c3}) {
            tvg::Shape* out = tvg::Shape::gen();
            out->appendRect(p.x - 4.5f * pt, p.y - 4.5f * pt, 9.f * pt,
                            9.f * pt);
            out->fill(0x00, 0x00, 0x00, 230);
            canvas->add(out);
            tvg::Shape* in = tvg::Shape::gen();
            in->appendRect(p.x - 3.5f * pt, p.y - 3.5f * pt, 7.f * pt,
                           7.f * pt);
            in->fill(cr, cg, cb, 255);
            canvas->add(in);
          }
          // Roll knob extending 20pt above the top midpoint (matches
          // cameraFrameRollKnob in camera_gestures.dart).
          const float2 topMid = (c0 + c1) * 0.5f;
          const float2 botMid = (c3 + c2) * 0.5f;
          const float2 up = topMid - botMid;
          const float upLen = length(up);
          if (upLen >= 12.f * pt) {
            const float2 knob = topMid + (up / upLen) * (20.f * pt);
            legible({topMid, knob}, false, 1.2f);
            tvg::Shape* kOut = tvg::Shape::gen();
            kOut->appendCircle(knob.x, knob.y, 4.5f * pt, 4.5f * pt);
            kOut->fill(0x00, 0x00, 0x00, 230);
            canvas->add(kOut);
            tvg::Shape* kIn = tvg::Shape::gen();
            kIn->appendCircle(knob.x, knob.y, 3.5f * pt, 3.5f * pt);
            kIn->fill(cr, cg, cb, 255);
            canvas->add(kIn);
          }
        }
      }
      if (cam.hasLook) {
        const float2 lk = at(cam.look[0], cam.look[1]);
        tvg::Shape* bg = tvg::Shape::gen();
        bg->appendCircle(lk.x, lk.y, 3.5f * pt, 3.5f * pt);
        bg->strokeWidth(2.8f * pt), bg->strokeFill(0x00, 0x00, 0x00, 210);
        canvas->add(bg);
        tvg::Shape* fg = tvg::Shape::gen();
        fg->appendCircle(lk.x, lk.y, 3.5f * pt, 3.5f * pt);
        fg->strokeWidth(1.4f * pt), fg->strokeFill(cr, cg, cb, 240);
        canvas->add(fg);
      }
    }
    // The layer under the pointer gets a thin pale outline.
    if (k.hovered) {
      const Frame f = frame(k.hover);
      tvg::Shape* sh = tvg::Shape::gen();
      sh->moveTo(f.c[0].x, f.c[0].y);
      for (int i = 1; i < 4; ++i) sh->lineTo(f.c[i].x, f.c[i].y);
      sh->close();
      sh->strokeWidth(1.f * pt), sh->strokeFill(0xE6, 0xE6, 0xE6, 150);
      canvas->add(sh);
    }
    if (k.picked) {
      const Frame f = frame(k.pick);
      // Outline of the selected layer: the four corners joined.
      line({f.c[0], f.c[1], f.c[2], f.c[3]}, true, 1.f, 220);
      // The rotation handle sits one stem length out from the middle of the top
      // edge.
      if (k.rotateHandle) {
        float2 n = f.top - f.mid;
        const float len = length(n);
        n = len < 1.f ? float2{0.f, -1.f} : n / len;
        // The stem length matches the one the app hit-tests (stage_view.dart
        // _V.stem).
        const float2 handle = f.top + n * 18.f * pt;
        line({f.top, handle}, false, 0.75f, 140);
        dot(handle, 2.75f);
      }
      // Corner handles, used to resize.
      for (float2 c : f.c) square(c, 2.75f);
      // Side-middle handles, shown only together with the rotation handle (see
      // stage_view.dart _handles).
      if (k.rotateHandle)
        for (int i = 0; i < 4; ++i)
          square((f.c[i] + f.c[(i + 1) % 4]) * 0.5f, 2.75f);
      // The pivot that rotation turns about: a small ring and four short ticks.
      tvg::Shape* ring = tvg::Shape::gen();
      ring->appendCircle(f.pivot.x, f.pivot.y, 4.f * pt, 4.f * pt);
      ring->strokeWidth(1.f * pt), ring->strokeFill(0xB3, 0xC6, 0x6B, 200);
      canvas->add(ring);
      for (float2 d :
           {float2{1, 0}, float2{-1, 0}, float2{0, 1}, float2{0, -1}})
        line({f.pivot + d * 2.f * pt, f.pivot + d * 7.f * pt}, false, 1.f, 200);
    }
    canvas->update();
    // Clears the canvas's own content but draws over the buffer instead of
    // replacing it (target type 2, thorvg_over.patch).
    canvas->draw(true);
    canvas->sync();
  });
}

}  // namespace

Live* live_open(Stage& s, uint32_t w, uint32_t h) {
  Live* l = new Live;
  if (!w) w = (uint32_t)s.w, h = (uint32_t)s.h;
  l->w = w, l->h = h;
  if (!live_buffers(l)) {
    live_unshare(l);
    delete l;
    return nullptr;
  }
  Engine* engine = s.engine;
  interop::on_driver(engine, [l, engine, w, h] {
    for (int i = 0; i < Live::N; ++i) {
      l->lent[i] = live_share(l, i, interop::device(engine));
      if (!l->lent[i]) continue;
      WGPUTextureDescriptor as{};
      as.size = {w, h, 1};
      as.format = WGPUTextureFormat_BGRA8Unorm;
      as.usage =
          WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding;
      as.dimension = WGPUTextureDimension_2D;
      as.mipLevelCount = 1;
      as.sampleCount = 1;
      l->shared[i] = wgpuSharedTextureMemoryCreateTexture(l->lent[i], &as);
      if (!l->shared[i]) continue;
      // Access stays open while the stage is live. On macOS this locks nothing.
      WGPUSharedTextureMemoryBeginAccessDescriptor lend{};
      lend.initialized = false;
      wgpuSharedTextureMemoryBeginAccess(l->lent[i], l->shared[i], &lend);
    }
  });
  s.engine->flushAndWait();
  for (int i = 0; i < Live::N; ++i) {
    if (!l->shared[i]) {
      live_close(s, l);
      return nullptr;
    }
    l->seen[i] = Texture::Builder()
                     .width(w)
                     .height(h)
                     .levels(1)
                     .sampler(Texture::Sampler::SAMPLER_2D)
                     .format(Texture::InternalFormat::RGBA8)
                     .usage(Texture::Usage::COLOR_ATTACHMENT |
                            Texture::Usage::SAMPLEABLE)
                     .import((intptr_t)l->shared[i])
                     .build(*s.engine);
    l->target[i] =
        RenderTarget::Builder()
            .texture(RenderTarget::AttachmentPoint::COLOR, l->seen[i])
            .build(*s.engine);
  }
  return l;
}

void live_close(Stage& s, Live* l) {
  if (!l) return;
  s.engine->flushAndWait();
  interop::on_driver(s.engine, [l] {
    for (void* c : l->marks) delete reinterpret_cast<tvg::WgCanvas*>(c);
  });
  for (int i = 0; i < Live::N; ++i) {
    if (l->target[i]) s.engine->destroy(l->target[i]);
    if (l->seen[i]) s.engine->destroy(l->seen[i]);
  }
  s.engine->flushAndWait();
  interop::on_driver(s.engine, [l] {
    for (int i = 0; i < Live::N; ++i) {
      if (l->lent[i] && l->shared[i]) {
        WGPUSharedTextureMemoryEndAccessState ended{};
        wgpuSharedTextureMemoryEndAccess(l->lent[i], l->shared[i], &ended);
        wgpuSharedTextureMemoryEndAccessStateFreeMembers(ended);
      }
      if (l->shared[i]) wgpuTextureRelease(l->shared[i]);
      if (l->lent[i]) wgpuSharedTextureMemoryRelease(l->lent[i]);
    }
  });
  s.engine->flushAndWait();
  live_unshare(l);
  for (int i = 0; i < l->flightCount; ++i) {
    auto& f = l->flight[(l->flightHead + i) % Live::MAX_FLIGHT];
    if (f.fence) s.engine->destroy(f.fence), f.fence = nullptr;
  }
  l->flightCount = 0;
  delete l;
}

void live_draw(Stage& s, Live* l) {
  interop::begin_frame();
  Live* desk = l->desk && s.desk.w ? l->desk : nullptr;
  // A full-screen effect reads the whole frame, so the stage is drawn the way
  // an exported video frame is drawn -- into an offscreen comp-sized target --
  // and then placed in the editing window where the stage lies. This is the
  // usual post-processing arrangement: render the scene into an offscreen
  // target, apply the effect to that, then present.
  //
  // A per-layer effect does not need this: its own image is drawn ahead of the
  // frame (see s.before / layer_fx.h), and the result is a sheet in the scene.
  // So in the editor it draws straight into the desk, the same path as a plain
  // layer, and what falls outside the comp frame is kept rather than clipped at
  // the comp buffer's edge (the desk shows off-stage; see render_stage.h).
  // Export has no desk, so `placed` is false there and the comp target is used
  // either way -- its frame is the comp, as it should be.
  const bool placed = desk && s.over;
  s.out = desk && !placed ? desk->target[desk->next] : l->target[l->next];
  if (desk && !placed) desk_lay(s, true);
  // The texture the views draw into, for a view that reads what is beneath it
  // (see render.h).
  Texture* const wasInto = s.drawTarget;
  if (!s.over)
    s.drawTarget = desk && !placed ? desk->seen[desk->next] : l->seen[l->next];
  if (placed) {
    const int i = l->next, j = desk->next;
    const int at[4] = {
        (int)std::lround(s.desk.x),
        (int)std::lround((double)s.desk.h - s.desk.y - s.h * s.desk.scale),
        (int)std::lround(s.w * s.desk.scale),
        (int)std::lround(s.h * s.desk.scale)};
    s.lastly = [&s, l, desk, i, j, at] {
      screen_place(s, l->seen[i], desk->target[j], s.desk.w, s.desk.h, at);
    };
  }
  // With a full-screen effect the stage draws to its own texture and the effect
  // draws to this one (see screen_fx.h).
  if (!s.over) {
    s.view->setRenderTarget(s.out);
  }
  s.view->setBlendMode(s.transparentStage ? filament::View::BlendMode::TRANSLUCENT
                                          : filament::View::BlendMode::OPAQUE);
  draw(s, nullptr, false);
  s.lastly = nullptr;
  s.drawTarget = wasInto;
  if (desk) desk_marks(s, desk, desk->next);
  int deskSlot = -1;
  if (desk) {
    if (!placed) desk_lay(s, false);
    deskSlot = desk->next;
    desk->next = (desk->next + 1) % Live::N;
  }
  const int mainSlot = (desk && !placed) ? -1 : l->next;
  if (mainSlot >= 0) l->next = (l->next + 1) % Live::N;
  // Queue a fence for this slot; live_ready drains completed entries in FIFO
  // order while up to N - 1 frames overlap on CPU/GPU.
  if (l->flightCount >= Live::MAX_FLIGHT) {
    auto& oldest = l->flight[l->flightHead];
    if (oldest.fence) {
      oldest.fence->wait(Fence::Mode::FLUSH);
      s.engine->destroy(oldest.fence);
      oldest.fence = nullptr;
    }
    if (oldest.mainSlot >= 0) l->front = oldest.mainSlot, ++l->frames;
    if (Live* d = l->desk; d && oldest.deskSlot >= 0)
      d->front = oldest.deskSlot, ++d->frames;
    l->flightHead = (l->flightHead + 1) % Live::MAX_FLIGHT;
    --l->flightCount;
  }
  auto& slot = l->flight[(l->flightHead + l->flightCount) % Live::MAX_FLIGHT];
  slot = {s.engine->createFence(), mainSlot, deskSlot};
  ++l->flightCount;
  s.engine->flush();
  if (!s.over) {
    s.view->setRenderTarget(nullptr);
  }
  s.out = nullptr;
}

void live_show(Stage& s, Live* l, Texture* frameTexture) {
  interop::begin_frame();
  Live* desk = l->desk && s.desk.w ? l->desk : nullptr;
  if (!begins(s)) return;
  if (desk) {
    const int at[4] = {
        (int)std::lround(s.desk.x),
        (int)std::lround((double)s.desk.h - s.desk.y - s.h * s.desk.scale),
        (int)std::lround(s.w * s.desk.scale),
        (int)std::lround(s.h * s.desk.scale)};
    screen_place(s, frameTexture, desk->target[desk->next], s.desk.w, s.desk.h,
                 at);
  } else
    screen_place(s, frameTexture, l->target[l->next], (uint32_t)s.w,
                 (uint32_t)s.h, nullptr);
  s.renderer->endFrame();
  int deskSlot = -1;
  if (desk) {
    desk_marks(s, desk, desk->next);
    deskSlot = desk->next;
    desk->next = (desk->next + 1) % Live::N;
  }
  const int mainSlot = desk ? -1 : l->next;
  if (mainSlot >= 0) l->next = (l->next + 1) % Live::N;
  if (l->flightCount >= Live::MAX_FLIGHT) {
    auto& oldest = l->flight[l->flightHead];
    if (oldest.fence) {
      oldest.fence->wait(Fence::Mode::FLUSH);
      s.engine->destroy(oldest.fence);
      oldest.fence = nullptr;
    }
    if (oldest.mainSlot >= 0) l->front = oldest.mainSlot, ++l->frames;
    if (Live* d = l->desk; d && oldest.deskSlot >= 0)
      d->front = oldest.deskSlot, ++d->frames;
    l->flightHead = (l->flightHead + 1) % Live::MAX_FLIGHT;
    --l->flightCount;
  }
  auto& slot = l->flight[(l->flightHead + l->flightCount) % Live::MAX_FLIGHT];
  slot = {s.engine->createFence(), mainSlot, deskSlot};
  ++l->flightCount;
  s.engine->flush();
}

bool live_ready(Stage& s, Live* l) {
  while (l->flightCount > 0) {
    auto& f = l->flight[l->flightHead];
    if (f.fence->wait(Fence::Mode::DONT_FLUSH, 0) !=
        Fence::FenceStatus::CONDITION_SATISFIED)
      break;
    s.engine->destroy(f.fence);
    f.fence = nullptr;
    if (f.mainSlot >= 0) l->front = f.mainSlot, ++l->frames;
    if (Live* desk = l->desk; desk && f.deskSlot >= 0)
      desk->front = f.deskSlot, ++desk->frames;
    l->flightHead = (l->flightHead + 1) % Live::MAX_FLIGHT;
    --l->flightCount;
  }
  return l->flightCount < Live::N - 1;
}

bool live_idle(const Live* l) { return !l || l->flightCount == 0; }

}  // namespace motolii
