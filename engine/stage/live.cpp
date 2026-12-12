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

// Draws the pasteboard boundary and Google Slides-style clean vector gizmos
// (selection frame, white-filled accent handles, hover outline, Boxcam frames)
// directly into GPU buffer `i` via Skia Graphite in lockstep with the rendered
// frame—zero frame lag and no heavy black outlines.
void desk_marks(Stage& s, Live* l, int i) {
  if (!s.dawn || !l || !l->shared[i]) return;
  SkiaGraphiteHost* skia = s.ensure_skia();
  if (!skia) return;
  const auto& k = s.desk;
  const int s_w = s.w, s_h = s.h;
  const float pt = std::max(1.f, (float)k.point);
  const float x = (float)k.x;
  const float y = (float)k.y;
  const float sc = (float)k.scale;
  const float cw = (float)s_w * sc;
  const float ch = (float)s_h * sc;
  auto toDesk = [&](float cx, float cy) -> float2 {
    return float2{x + cx * sc, y + cy * sc};
  };
  skia->draw(l->shared[i], [&](SkCanvas& canvas) {
    // Soft pasteboard dim outside the composition so long scroll artworks stay clearly legible.
    {
      SkPathBuilder off;
      off.setFillType(SkPathFillType::kEvenOdd);
      off.addRect(SkRect::MakeWH((float)k.w, (float)k.h));
      off.addRect(SkRect::MakeXYWH(x, y, cw, ch));
      SkPaint p;
      p.setAntiAlias(false);
      p.setStyle(SkPaint::kFill_Style);
      p.setColor(SkColorSetARGB(76, 0x17, 0x17, 0x17));
      canvas.drawPath(off.detach(), p);
    }
    // Crisp 1pt composition boundary aligned directly to the GPU stage rect.
    {
      SkPaint border;
      border.setAntiAlias(false);
      border.setStyle(SkPaint::kStroke_Style);
      border.setStrokeWidth(pt);
      border.setColor(SkColorSetARGB(255, 0x4A, 0x4A, 0x4A));
      canvas.drawRect(SkRect::MakeXYWH(std::floor(x) - 0.5f * pt,
                                       std::floor(y) - 0.5f * pt,
                                       std::ceil(cw) + pt, std::ceil(ch) + pt),
                      border);
    }

    auto strokePoly = [&](const float2* pts, int count, bool closed,
                          SkColor col, float widthPt) {
      SkPathBuilder pb;
      pb.moveTo(pts[0].x, pts[0].y);
      for (int idx = 1; idx < count; ++idx) pb.lineTo(pts[idx].x, pts[idx].y);
      if (closed) pb.close();
      SkPaint p;
      p.setAntiAlias(true);
      p.setStyle(SkPaint::kStroke_Style);
      p.setStrokeWidth(widthPt * pt);
      p.setStrokeJoin(SkPaint::kRound_Join);
      p.setColor(col);
      canvas.drawPath(pb.detach(), p);
    };

    auto slideHandleSquare = [&](float2 c, float sizePt, SkColor col) {
      const float half = 0.5f * sizePt * pt;
      const SkRRect rr = SkRRect::MakeRectXY(
          SkRect::MakeLTRB(c.x - half, c.y - half, c.x + half, c.y + half),
          1.5f * pt, 1.5f * pt);
      SkPaint fill;
      fill.setAntiAlias(true);
      fill.setStyle(SkPaint::kFill_Style);
      fill.setColor(SkColorSetARGB(255, 0xFF, 0xFF, 0xFF));
      canvas.drawRRect(rr, fill);
      SkPaint rim;
      rim.setAntiAlias(true);
      rim.setStyle(SkPaint::kStroke_Style);
      rim.setStrokeWidth(1.25f * pt);
      rim.setColor(col);
      canvas.drawRRect(rr, rim);
    };

    auto slideHandleCircle = [&](float2 c, float radiusPt, SkColor col) {
      SkPaint fill;
      fill.setAntiAlias(true);
      fill.setStyle(SkPaint::kFill_Style);
      fill.setColor(SkColorSetARGB(255, 0xFF, 0xFF, 0xFF));
      canvas.drawCircle(c.x, c.y, radiusPt * pt, fill);
      SkPaint rim;
      rim.setAntiAlias(true);
      rim.setStyle(SkPaint::kStroke_Style);
      rim.setStrokeWidth(1.25f * pt);
      rim.setColor(col);
      canvas.drawCircle(c.x, c.y, radiusPt * pt, rim);
    };

    // Camera (Boxcam) gizmos in Edit View (also stay visible during playback).
    for (const auto& cam : k.cameras) {
      const SkColor ink = cam.picked ? SkColorSetARGB(255, 0xB3, 0xC6, 0x6B)
                                     : SkColorSetARGB(210, 0xC1, 0xC1, 0xC1);
      if (cam.hasFrame) {
        float2 f[4];
        for (int idx = 0; idx < 4; ++idx) {
          f[idx] = toDesk(cam.frame[idx * 2], cam.frame[idx * 2 + 1]);
        }
        strokePoly(f, 4, true, ink, cam.picked ? 1.5f : 1.0f);
        SkPaint guide;
        guide.setAntiAlias(true);
        guide.setStyle(SkPaint::kStroke_Style);
        guide.setStrokeWidth(1.0f * pt);
        guide.setColor(SkColorSetA(ink, 56));
        for (float t : {1.f / 3.f, 2.f / 3.f}) {
          const float2 t0 = f[0] + (f[1] - f[0]) * t;
          const float2 b0 = f[3] + (f[2] - f[3]) * t;
          canvas.drawLine(t0.x, t0.y, b0.x, b0.y, guide);
          const float2 l0 = f[0] + (f[3] - f[0]) * t;
          const float2 r0 = f[1] + (f[2] - f[1]) * t;
          canvas.drawLine(l0.x, l0.y, r0.x, r0.y, guide);
        }
        if (cam.picked && !k.hideMarks) {
          for (int idx = 0; idx < 4; ++idx) slideHandleSquare(f[idx], 6.5f, ink);
          const float2 topMid = (f[0] + f[1]) * 0.5f;
          const float2 botMid = (f[3] + f[2]) * 0.5f;
          const float2 up = topMid - botMid;
          const float upLen = std::hypot(up.x, up.y);
          if (upLen >= 12.f * pt) {
            const float2 knob = topMid + (up / upLen) * (20.f * pt);
            const float2 stem[2] = {topMid, knob};
            strokePoly(stem, 2, false, ink, 1.0f);
            slideHandleCircle(knob, 3.5f, ink);
          }
        }
      }
      if (cam.hasLook) {
        const float2 lk = toDesk(cam.look[0], cam.look[1]);
        SkPaint dot;
        dot.setAntiAlias(true);
        dot.setStyle(SkPaint::kStroke_Style);
        dot.setStrokeWidth(1.25f * pt);
        dot.setColor(ink);
        canvas.drawCircle(lk.x, lk.y, 3.2f * pt, dot);
      }
    }

    if (k.hideMarks) return;

    // Hover outline: clean 1pt single stroke without black border.
    if (k.hover.active) {
      float2 c[4];
      for (int idx = 0; idx < 4; ++idx) {
        c[idx] = toDesk(k.hover.corners[idx * 2], k.hover.corners[idx * 2 + 1]);
      }
      strokePoly(c, 4, true, SkColorSetA((SkColor)k.hover.color, 215), 1.0f);
    }

    // Selected layer: Google Slides-style clean 1.25pt frame + crisp white-filled handles.
    if (k.picked.active) {
      const SkColor accent = (SkColor)k.picked.color;
      float2 c[4];
      for (int idx = 0; idx < 4; ++idx) {
        c[idx] =
            toDesk(k.picked.corners[idx * 2], k.picked.corners[idx * 2 + 1]);
      }
      strokePoly(c, 4, true, accent, 1.25f);
      const float2 top = toDesk(k.picked.top[0], k.picked.top[1]);
      const float2 mid = toDesk(k.picked.center[0], k.picked.center[1]);
      if (k.picked.rotateHandle) {
        float2 n = top - mid;
        const float nLen = std::hypot(n.x, n.y);
        n = nLen < 1.f ? float2{0.f, -1.f} : n / nLen;
        const float2 knob = top + n * (18.f * pt);
        const float2 stem[2] = {top, knob};
        strokePoly(stem, 2, false, accent, 1.0f);
        slideHandleCircle(knob, 3.6f, accent);
      }
      for (int idx = 0; idx < 4; ++idx) slideHandleSquare(c[idx], 7.0f, accent);
      if (k.picked.rotateHandle) {
        for (int idx = 0; idx < 4; ++idx) {
          const float2 a = c[idx];
          const float2 b = c[(idx + 1) % 4];
          const float2 edge = b - a;
          const float len = std::hypot(edge.x, edge.y);
          if (len < 28.f * pt) continue;
          const float2 m = (a + b) * 0.5f;
          const float angleDeg =
              std::atan2(edge.y, edge.x) * (180.f / 3.14159265f);
          canvas.save();
          canvas.translate(m.x, m.y);
          canvas.rotate(angleDeg);
          const float hw = 4.25f * pt, hh = 1.75f * pt;
          const SkRRect rr = SkRRect::MakeRectXY(
              SkRect::MakeLTRB(-hw, -hh, hw, hh), 1.6f * pt, 1.6f * pt);
          SkPaint fill;
          fill.setAntiAlias(true);
          fill.setStyle(SkPaint::kFill_Style);
          fill.setColor(SkColorSetARGB(255, 0xFF, 0xFF, 0xFF));
          canvas.drawRRect(rr, fill);
          SkPaint rim;
          rim.setAntiAlias(true);
          rim.setStyle(SkPaint::kStroke_Style);
          rim.setStrokeWidth(1.25f * pt);
          rim.setColor(accent);
          canvas.drawRRect(rr, rim);
          canvas.restore();
        }
      }
      // Quiet minimal pivot ring without heavy black outline.
      const float2 piv = toDesk(k.picked.pivot[0], k.picked.pivot[1]);
      SkPaint pivFill;
      pivFill.setAntiAlias(true);
      pivFill.setStyle(SkPaint::kFill_Style);
      pivFill.setColor(SkColorSetARGB(210, 0xFF, 0xFF, 0xFF));
      canvas.drawCircle(piv.x, piv.y, 3.2f * pt, pivFill);
      SkPaint pivRim;
      pivRim.setAntiAlias(true);
      pivRim.setStyle(SkPaint::kStroke_Style);
      pivRim.setStrokeWidth(1.15f * pt);
      pivRim.setColor(accent);
      canvas.drawCircle(piv.x, piv.y, 3.2f * pt, pivRim);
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
  const bool hasOver = (s.vizOver != nullptr);
  const bool placed = desk && hasOver;
  s.out = desk && !placed ? desk->target[desk->next] : l->target[l->next];
  s.outShared = desk && !placed ? desk->sharedImg[desk->next].get()
                                : l->sharedImg[l->next].get();
  if (desk && !placed) desk_lay(s, true);
  Texture* const wasInto = s.drawTarget;
  if (!hasOver)
    s.drawTarget = desk && !placed ? desk->seen[desk->next] : l->seen[l->next];
  if (placed) {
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
    // Ensure Filament submitted the frame before Skia Graphite draws directly on Dawn.
    if (!hasOver) filament_sync_submit(s);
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
    if (oldest.syncSeq > l->completedSyncSeq)
      l->completedSyncSeq = oldest.syncSeq;
    l->flightHead = (l->flightHead + 1) % Live::MAX_FLIGHT;
    --l->flightCount;
  }
  auto& slot = l->flight[(l->flightHead + l->flightCount) % Live::MAX_FLIGHT];
  if (s.dawn) {
    if (!desk && !hasOver) filament_sync_submit(s);
    slot = {nullptr, queue_dawn_done(s), mainSlot, deskSlot, 0};
  } else {
    slot = {s.engine->createFence(), nullptr, mainSlot, deskSlot, 0};
    s.engine->flush();
  }
  ++l->flightCount;
  ++l->submitCount;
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
    if (oldest.syncSeq > l->completedSyncSeq)
      l->completedSyncSeq = oldest.syncSeq;
    l->flightHead = (l->flightHead + 1) % Live::MAX_FLIGHT;
    --l->flightCount;
  }
  auto& slot = l->flight[(l->flightHead + l->flightCount) % Live::MAX_FLIGHT];
  if (s.dawn) {
    if (!desk) filament_sync_submit(s);
    slot = {nullptr, queue_dawn_done(s), mainSlot, deskSlot, 0};
  } else {
    slot = {s.engine->createFence(), nullptr, mainSlot, deskSlot, 0};
    s.engine->flush();
  }
  ++l->flightCount;
  ++l->submitCount;
}

void live_tag_latest(Live* l, uint64_t syncSeq) {
  if (!l || l->flightCount <= 0 || syncSeq == 0) return;
  const int idx = (l->flightHead + l->flightCount - 1) % Live::MAX_FLIGHT;
  if (syncSeq > l->flight[idx].syncSeq) l->flight[idx].syncSeq = syncSeq;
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
    if (f.syncSeq > l->completedSyncSeq) l->completedSyncSeq = f.syncSeq;
    l->flightHead = (l->flightHead + 1) % Live::MAX_FLIGHT;
    --l->flightCount;
  }
  return l->flightCount < Live::N - 1;
}

bool live_idle(const Live* l) { return !l || l->flightCount == 0; }

}  // namespace motolii
