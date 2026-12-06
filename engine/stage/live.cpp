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

// Draws only the off-stage pasteboard dim and crisp 1px composition border into
// buffer `i` of the editing window's Live. All interactive chrome (selection
// frame, handles, hover outline, camera gizmos, path points) is rendered by
// Flutter's ViewPainter in lockstep with GPU frame completion so UI never
// flickers between two divergent renderers.
void desk_marks(Stage& s, Live* l, int i) {
  if (!s.dawn || !l || !l->shared[i]) return;
  SkiaGraphiteHost* skia = s.ensure_skia();
  if (!skia) return;
  const auto k = s.desk;
  const int s_w = s.w, s_h = s.h;
  skia->draw(l->shared[i], [&](SkCanvas& canvas) {
    const float x = (float)k.x;
    const float y = (float)k.y;
    const float cw = (float)(s_w * k.scale);
    const float ch = (float)(s_h * k.scale);
    // Half-cover the area outside the stage so the stage reads as the picture.
    {
      SkPathBuilder off;
      off.setFillType(SkPathFillType::kEvenOdd);
      off.addRect(SkRect::MakeWH((float)k.w, (float)k.h));
      off.addRect(SkRect::MakeXYWH(x, y, cw, ch));
      SkPaint p;
      p.setAntiAlias(false);
      p.setStyle(SkPaint::kFill_Style);
      // The app's surround color, Grey.g10, at about half opacity.
      p.setColor(SkColorSetARGB(140, 0x19, 0x19, 0x19));
      canvas.drawPath(off.detach(), p);
    }
    // Crisp 1px composition boundary aligned directly to the GPU stage rect.
    {
      const float pt = std::max(1.f, (float)k.point);
      SkPaint border;
      border.setAntiAlias(false);
      border.setStyle(SkPaint::kStroke_Style);
      border.setStrokeWidth(pt);
      border.setColor(SkColorSetARGB(255, 0x42, 0x42, 0x42));
      canvas.drawRect(SkRect::MakeXYWH(std::floor(x) - 0.5f * pt,
                                       std::floor(y) - 0.5f * pt,
                                       std::ceil(cw) + pt, std::ceil(ch) + pt),
                      border);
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
    if (oldest.syncSeq > l->completedSyncSeq)
      l->completedSyncSeq = oldest.syncSeq;
    l->flightHead = (l->flightHead + 1) % Live::MAX_FLIGHT;
    --l->flightCount;
  }
  auto& slot = l->flight[(l->flightHead + l->flightCount) % Live::MAX_FLIGHT];
  if (s.dawn) {
    if (!desk && !s.vizOver) filament_sync_submit(s);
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
