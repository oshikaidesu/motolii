#include "stage/live.h"

#include <filament/Engine.h>
#include <filament/Fence.h>
#include <filament/RenderTarget.h>
#include <filament/Renderer.h>
#include <filament/Texture.h>
#include <filament/View.h>
#include <include/core/SkCanvas.h>
#include <include/core/SkColor.h>
#include <include/core/SkPaint.h>
#include <include/core/SkPath.h>
#include <include/core/SkPathBuilder.h>
#include <include/core/SkRRect.h>
#include <math/vec2.h>
#include <webgpu/webgpu.h>

#include <chrono>
#include <cmath>
#include <cstdint>
#include <initializer_list>
#include <thread>

#include "gpu/skia_graphite.h"
#include "stage/effects/screen_fx.h"
#include "stage/effects/screen_pool.h"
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
// Skia Graphite draws directly on DawnHost into buffer i after Filament has
// submitted (zero CPU GPU-wait, zero extra overlay render target), preserving
// existing stage pixels without clearing.
void desk_marks(Stage& s, Live* l, int i) {
  if (!s.dawn || !l || !l->shared[i]) return;
  SkiaGraphiteHost* skia = s.ensure_skia();
  if (!skia) return;
  const auto k = s.desk;
  const int s_w = s.w, s_h = s.h;
  skia->draw(l->shared[i], [&](SkCanvas& canvas) {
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
    const auto make_poly = [](std::initializer_list<float2> pts, bool closed) {
      SkPathBuilder pb;
      bool first = true;
      for (float2 p : pts) {
        if (first)
          pb.moveTo(p.x, p.y);
        else
          pb.lineTo(p.x, p.y);
        first = false;
      }
      if (closed) pb.close();
      return pb.detach();
    };
    // The overlay is deliberately quiet: no dark edging, thin lines, small
    // handles, and slight transparency. The accent color matches the app's.
    const auto line = [&](std::initializer_list<float2> pts, bool closed,
                          float width, uint8_t a) {
      SkPaint p;
      p.setAntiAlias(true);
      p.setStyle(SkPaint::kStroke_Style);
      p.setStrokeWidth(width * pt);
      p.setStrokeCap(SkPaint::kRound_Cap);
      p.setColor(SkColorSetARGB(a, 0xB3, 0xC6, 0x6B));
      canvas.drawPath(make_poly(pts, closed), p);
    };
    const auto square = [&](float2 c, float half) {
      const SkRect r = SkRect::MakeXYWH(c.x - half * pt, c.y - half * pt,
                                        2.f * half * pt, 2.f * half * pt);
      const SkRRect rr = SkRRect::MakeRectXY(r, 0.8f * pt, 0.8f * pt);
      SkPaint fill;
      fill.setAntiAlias(true);
      fill.setStyle(SkPaint::kFill_Style);
      fill.setColor(SkColorSetARGB(245, 0x19, 0x19, 0x19));
      canvas.drawRRect(rr, fill);
      SkPaint stroke;
      stroke.setAntiAlias(true);
      stroke.setStyle(SkPaint::kStroke_Style);
      stroke.setStrokeWidth(1.25f * pt);
      stroke.setColor(SkColorSetARGB(235, 0xB3, 0xC6, 0x6B));
      canvas.drawRRect(rr, stroke);
    };
    const auto dot = [&](float2 c, float r) {
      SkPaint fill;
      fill.setAntiAlias(true);
      fill.setStyle(SkPaint::kFill_Style);
      fill.setColor(SkColorSetARGB(245, 0x19, 0x19, 0x19));
      canvas.drawCircle(c.x, c.y, r * pt, fill);
      SkPaint stroke;
      stroke.setAntiAlias(true);
      stroke.setStyle(SkPaint::kStroke_Style);
      stroke.setStrokeWidth(1.25f * pt);
      stroke.setColor(SkColorSetARGB(235, 0xB3, 0xC6, 0x6B));
      canvas.drawCircle(c.x, c.y, r * pt, stroke);
    };
    // Half-cover the area outside the stage so the stage reads as the picture.
    {
      SkPathBuilder off;
      off.setFillType(SkPathFillType::kEvenOdd);
      off.addRect(SkRect::MakeWH((float)k.w, (float)k.h));
      off.addRect(SkRect::MakeXYWH((float)k.x, (float)k.y,
                                   (float)(s_w * k.scale),
                                   (float)(s_h * k.scale)));
      SkPaint p;
      p.setAntiAlias(false);
      p.setStyle(SkPaint::kFill_Style);
      // The app's surround color, Grey.g10, at about half opacity.
      p.setColor(SkColorSetARGB(140, 0x19, 0x19, 0x19));
      canvas.drawPath(off.detach(), p);
    }
    // Boxcam camera gizmos in Edit View: rendered directly on the stage buffer
    // so camera frames stay locked to the rendered picture at 60fps.
    for (const Stage::CameraGizmo& cam : k.cameras) {
      const uint8_t cr = cam.picked ? 0xB3 : 0xC2;
      const uint8_t cg = cam.picked ? 0xC6 : 0xC2;
      const uint8_t cb = cam.picked ? 0x6B : 0xC2;
      const auto legible = [&](std::initializer_list<float2> pts, bool closed,
                               float width) {
        const SkPath path = make_poly(pts, closed);
        SkPaint bg;
        bg.setAntiAlias(true);
        bg.setStyle(SkPaint::kStroke_Style);
        bg.setStrokeWidth((width + 2.f) * pt);
        bg.setStrokeCap(SkPaint::kRound_Cap);
        bg.setStrokeJoin(SkPaint::kRound_Join);
        bg.setColor(SkColorSetARGB(210, 0x00, 0x00, 0x00));
        canvas.drawPath(path, bg);
        SkPaint fg;
        fg.setAntiAlias(true);
        fg.setStyle(SkPaint::kStroke_Style);
        fg.setStrokeWidth(width * pt);
        fg.setStrokeCap(SkPaint::kRound_Cap);
        fg.setStrokeJoin(SkPaint::kRound_Join);
        fg.setColor(SkColorSetARGB(240, cr, cg, cb));
        canvas.drawPath(path, fg);
      };
      if (cam.hasFrame) {
        const float2 c0 = at(cam.corners[0][0], cam.corners[0][1]);
        const float2 c1 = at(cam.corners[1][0], cam.corners[1][1]);
        const float2 c2 = at(cam.corners[2][0], cam.corners[2][1]);
        const float2 c3 = at(cam.corners[3][0], cam.corners[3][1]);
        legible({c0, c1, c2, c3}, true, cam.picked ? 2.f : 1.2f);
        // Rule-of-thirds guides.
        SkPaint gp;
        gp.setAntiAlias(true);
        gp.setStyle(SkPaint::kStroke_Style);
        gp.setStrokeWidth(1.f * pt);
        gp.setColor(SkColorSetARGB(61, cr, cg, cb));
        for (float t : {1.f / 3.f, 2.f / 3.f}) {
          const float2 v0 = c0 + (c1 - c0) * t, v1 = c3 + (c2 - c3) * t;
          const float2 h0 = c0 + (c3 - c0) * t, h1 = c1 + (c2 - c1) * t;
          canvas.drawLine(v0.x, v0.y, v1.x, v1.y, gp);
          canvas.drawLine(h0.x, h0.y, h1.x, h1.y, gp);
        }
        if (cam.picked) {
          SkPaint outP, inP;
          outP.setAntiAlias(true);
          outP.setStyle(SkPaint::kFill_Style);
          outP.setColor(SkColorSetARGB(230, 0x00, 0x00, 0x00));
          inP.setAntiAlias(true);
          inP.setStyle(SkPaint::kFill_Style);
          inP.setColor(SkColorSetARGB(255, cr, cg, cb));
          for (float2 p : {c0, c1, c2, c3}) {
            canvas.drawRect(SkRect::MakeXYWH(p.x - 4.5f * pt, p.y - 4.5f * pt,
                                             9.f * pt, 9.f * pt),
                            outP);
            canvas.drawRect(SkRect::MakeXYWH(p.x - 3.5f * pt, p.y - 3.5f * pt,
                                             7.f * pt, 7.f * pt),
                            inP);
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
            canvas.drawCircle(knob.x, knob.y, 4.5f * pt, outP);
            canvas.drawCircle(knob.x, knob.y, 3.5f * pt, inP);
          }
        }
      }
      if (cam.hasLook) {
        const float2 lk = at(cam.look[0], cam.look[1]);
        SkPaint bg, fg;
        bg.setAntiAlias(true);
        bg.setStyle(SkPaint::kStroke_Style);
        bg.setStrokeWidth(2.8f * pt);
        bg.setColor(SkColorSetARGB(210, 0x00, 0x00, 0x00));
        fg.setAntiAlias(true);
        fg.setStyle(SkPaint::kStroke_Style);
        fg.setStrokeWidth(1.4f * pt);
        fg.setColor(SkColorSetARGB(240, cr, cg, cb));
        canvas.drawCircle(lk.x, lk.y, 3.5f * pt, bg);
        canvas.drawCircle(lk.x, lk.y, 3.5f * pt, fg);
      }
    }
    // The layer under the pointer gets a thin pale outline.
    if (k.hovered) {
      const Frame f = frame(k.hover);
      SkPaint p;
      p.setAntiAlias(true);
      p.setStyle(SkPaint::kStroke_Style);
      p.setStrokeWidth(1.f * pt);
      p.setColor(SkColorSetARGB(150, 0xE6, 0xE6, 0xE6));
      canvas.drawPath(make_poly({f.c[0], f.c[1], f.c[2], f.c[3]}, true), p);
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
      // Side-middle handles, shown only on edges >= 28pt to match selection_handles.dart hit-testing.
      if (k.rotateHandle)
        for (int i = 0; i < 4; ++i) {
          const float2 a = f.c[i], b = f.c[(i + 1) % 4];
          if (length(b - a) >= 28.f * pt) square((a + b) * 0.5f, 3.0f);
        }
      // The pivot that rotation turns about: a small ring and four short ticks.
      SkPaint ringP;
      ringP.setAntiAlias(true);
      ringP.setStyle(SkPaint::kStroke_Style);
      ringP.setStrokeWidth(1.f * pt);
      ringP.setColor(SkColorSetARGB(200, 0xB3, 0xC6, 0x6B));
      canvas.drawCircle(f.pivot.x, f.pivot.y, 4.f * pt, ringP);
      for (float2 d :
           {float2{1, 0}, float2{-1, 0}, float2{0, 1}, float2{0, -1}})
        line({f.pivot + d * 2.f * pt, f.pivot + d * 7.f * pt}, false, 1.f, 200);
    }
  });
}

std::shared_ptr<std::atomic<bool>> queue_dawn_done(Stage& s) {
  auto done = std::make_shared<std::atomic<bool>>(false);
  if (!s.dawn_queue()) {
    done->store(true, std::memory_order_release);
    return done;
  }
  auto* holder = new std::shared_ptr<std::atomic<bool>>(done);
  WGPUQueueWorkDoneCallbackInfo info{};
  info.mode = WGPUCallbackMode_AllowProcessEvents;
  info.callback = [](WGPUQueueWorkDoneStatus, WGPUStringView, void* u1, void*) {
    auto* p = static_cast<std::shared_ptr<std::atomic<bool>>*>(u1);
    (*p)->store(true, std::memory_order_release);
    delete p;
  };
  info.userdata1 = holder;
  wgpuQueueOnSubmittedWorkDone(s.dawn_queue(), info);
  return done;
}

}  // namespace

Live* live_open(Stage& s, uint32_t w, uint32_t h) {
  if (!s.dawn) return nullptr;
  Live* l = new Live;
  if (!w) w = (uint32_t)s.w, h = (uint32_t)s.h;
  l->w = w, l->h = h;
  if (!live_buffers(l)) {
    live_unshare(l);
    delete l;
    return nullptr;
  }
  for (int i = 0; i < Live::N; ++i) {
    WGPUSharedTextureMemory mem = live_share(l, i, (void*)s.dawn_device());
    if (!mem) continue;
    auto img = SharedImage::wrap_shared_memory(
        *s.dawn, mem, w, h, SharedImageFormat::BGRA8, live_surface(l, i));
    if (!img) continue;
    WGPUTexture tex = img->begin_dawn(false);
    if (!tex) continue;
    l->sharedImg[i] = std::shared_ptr<SharedImage>(std::move(img));
    l->shared[i] = tex;
  }
  for (int i = 0; i < Live::N; ++i) {
    if (!l->shared[i]) {
      live_close(s, l);
      return nullptr;
    }
    l->seen[i] = stage_import_texture(
        s, l->shared[i], Texture::InternalFormat::RGBA8,
        Texture::Usage::COLOR_ATTACHMENT | Texture::Usage::SAMPLEABLE);
    l->target[i] = stage_make_rt(s, l->seen[i]);
  }
  return l;
}

void live_close(Stage& s, Live* l) {
  if (!l) return;
  if (s.engine) s.engine->flushAndWait();
  if (s.dawn) s.dawn->wait_idle();
  for (int i = 0; i < Live::N; ++i) {
    stage_destroy_rt(s, l->target[i]);
    stage_destroy_texture(s, l->seen[i]);
  }
  if (s.engine) s.engine->flushAndWait();
  for (int i = 0; i < Live::N; ++i) {
    l->sharedImg[i].reset();
    l->shared[i] = nullptr;
  }
  live_unshare(l);
  for (int i = 0; i < l->flightCount; ++i) {
    auto& f = l->flight[(l->flightHead + i) % Live::MAX_FLIGHT];
    if (f.fence) s.engine->destroy(f.fence), f.fence = nullptr;
    f.dawnDone.reset();
  }
  l->flightCount = 0;
  delete l;
}

void live_draw(Stage& s, Live* l) {
  Live* desk = l->desk && s.desk.w ? l->desk : nullptr;
  const bool hasOver = (s.over != nullptr || s.vizOver != nullptr);
  const bool placed = desk && hasOver;
  s.out = desk && !placed ? desk->target[desk->next] : l->target[l->next];
  s.outShared = desk && !placed ? desk->sharedImg[desk->next].get()
                                : l->sharedImg[l->next].get();
  if (desk && !placed) desk_lay(s, true);
  Texture* const wasInto = s.drawTarget;
  if (!hasOver)
    s.drawTarget = desk && !placed ? desk->seen[desk->next] : l->seen[l->next];
  if (placed && s.vizOver) {
    const int j = desk->next;
    const int atTopLeft[4] = {(int)std::lround(s.desk.x),
                              (int)std::lround(s.desk.y),
                              (int)std::lround(s.w * s.desk.scale),
                              (int)std::lround(s.h * s.desk.scale)};
    s.vizLastly = [&s, desk, j, atTopLeft] {
      if (s.vizOut && desk->sharedImg[j]) {
        screen_copy_shared(s, *s.vizOut, *desk->sharedImg[j],
                           SharedImageOrigin::TopLeft, atTopLeft);
      }
    };
  }
  if (!hasOver) {
    s.view->setRenderTarget(s.out);
  }
  s.view->setBlendMode(s.transparentStage ? filament::View::BlendMode::TRANSLUCENT
                                          : filament::View::BlendMode::OPAQUE);
  const bool drew = draw(s, nullptr, false);
  s.vizLastly = nullptr;
  s.drawTarget = wasInto;
  if (!drew) {
    if (desk && !placed) desk_lay(s, false);
    if (!hasOver) s.view->setRenderTarget(nullptr);
    s.out = nullptr;
    s.outShared = nullptr;
    return;
  }
  if (desk) {
    // Ensure Filament submitted the frame before ThorVG draws directly on Dawn.
    if (!s.vizOver && !placed) filament_sync_submit(s);
    desk_marks(s, desk, desk->next);
  }
  int deskSlot = -1;
  if (desk) {
    if (!placed) desk_lay(s, false);
    deskSlot = desk->next;
    desk->next = (desk->next + 1) % Live::N;
  }
  const int mainSlot = (desk && !placed) ? -1 : l->next;
  if (mainSlot >= 0) l->next = (l->next + 1) % Live::N;
  if (l->flightCount >= Live::MAX_FLIGHT) {
    auto& oldest = l->flight[l->flightHead];
    if (oldest.dawnDone) {
      const auto deadline =
          std::chrono::steady_clock::now() + std::chrono::seconds(2);
      while (!oldest.dawnDone->load(std::memory_order_acquire)) {
        if (!s.dawn_instance() || std::chrono::steady_clock::now() >= deadline)
          break;
        wgpuInstanceProcessEvents(s.dawn_instance());
        std::this_thread::yield();
      }
      oldest.dawnDone.reset();
    }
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
  if (s.dawn) {
    if (!desk && !s.vizOver) filament_sync_submit(s);
    slot = {nullptr, queue_dawn_done(s), mainSlot, deskSlot};
  } else {
    slot = {s.engine->createFence(), nullptr, mainSlot, deskSlot};
    s.engine->flush();
  }
  ++l->flightCount;
  if (!hasOver) {
    s.view->setRenderTarget(nullptr);
  }
  s.out = nullptr;
  s.outShared = nullptr;
}

void live_show(Stage& s, Live* l, WGPUTexture frameTexture) {
  if (!s.dawn || !frameTexture) return;
  Live* desk = l->desk && s.desk.w ? l->desk : nullptr;
  DawnPass* copy = screen_shared_copy(s);
  if (!copy) return;
  if (desk) {
    const int vp[4] = {(int)std::lround(s.desk.x), (int)std::lround(s.desk.y),
                       (int)std::lround(s.w * s.desk.scale),
                       (int)std::lround(s.h * s.desk.scale)};
    copy->draw(*s.dawn, &frameTexture, 1, desk->shared[desk->next], nullptr, 0,
               true, false, vp);
  } else {
    copy->draw(*s.dawn, &frameTexture, 1, l->shared[l->next]);
  }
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
    if (oldest.dawnDone) {
      const auto deadline =
          std::chrono::steady_clock::now() + std::chrono::seconds(2);
      while (!oldest.dawnDone->load(std::memory_order_acquire)) {
        if (!s.dawn_instance() || std::chrono::steady_clock::now() >= deadline)
          break;
        wgpuInstanceProcessEvents(s.dawn_instance());
        std::this_thread::yield();
      }
      oldest.dawnDone.reset();
    }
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
  if (s.dawn) {
    if (!desk) filament_sync_submit(s);
    slot = {nullptr, queue_dawn_done(s), mainSlot, deskSlot};
  } else {
    slot = {s.engine->createFence(), nullptr, mainSlot, deskSlot};
    s.engine->flush();
  }
  ++l->flightCount;
}

bool live_ready(Stage& s, Live* l) {
  if (s.dawn_instance()) wgpuInstanceProcessEvents(s.dawn_instance());
  while (l->flightCount > 0) {
    auto& f = l->flight[l->flightHead];
    if (f.dawnDone) {
      if (!f.dawnDone->load(std::memory_order_acquire)) break;
      f.dawnDone.reset();
    } else if (f.fence) {
      if (f.fence->wait(Fence::Mode::DONT_FLUSH, 0) !=
          Fence::FenceStatus::CONDITION_SATISFIED)
        break;
      s.engine->destroy(f.fence);
      f.fence = nullptr;
    }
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
