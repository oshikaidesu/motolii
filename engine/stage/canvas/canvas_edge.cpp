#include "stage/canvas/canvas_edge.h"

#include <filament/Engine.h>
#include <filament/Texture.h>

#include <algorithm>
#include <array>
#include <map>
#include <mutex>

#include "base/file_read.h"
#include "shelf/shelf_folders.h"
#include "stage/canvas/canvas_cache.h"
#include "stage/render/render_stage.h"

namespace motolii {

using filament::Texture;

namespace {

const std::string& edge_wgsl(const char* name) {
  static std::mutex lock;
  static std::map<std::string, std::string> cache;
  std::lock_guard<std::mutex> hold(lock);
  if (auto it = cache.find(name); it != cache.end()) return it->second;
  return cache[name] = read_text(
             doc_engine((std::string("stage/canvas/") + name).c_str()));
}

constexpr WGPUTextureUsage kEdgeUsage =
    WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding;

}  // namespace

void edge_make(Stage& s, Canvas2D* d, uint32_t w, uint32_t h) {
  if (!s.dawn) return;
  for (int k = 0; k < 3; k++) {
    d->edgeWgpu[k] = s.dawn->create_texture(
        w, h, WGPUTextureFormat_RGBA16Float, kEdgeUsage, "canvas_edge");
  }
  d->edge[2] = stage_import_texture(
      s, d->edgeWgpu[2], Texture::InternalFormat::RGBA16F,
      Texture::Usage::COLOR_ATTACHMENT | Texture::Usage::SAMPLEABLE);
  d->edgeW = w, d->edgeH = h;
}

void edge_off(Stage& s, Canvas2D* d) {
  s.once.erase(d);
  for (int k = 0; k < 3; k++) {
    if (d->edge[k]) stage_destroy_texture(s, d->edge[k]);
    if (s.dawn) {
      s.dawn->release_texture(d->edgeWgpu[k]);
    } else if (d->edgeWgpu[k]) {
      wgpuTextureRelease(d->edgeWgpu[k]);
      d->edgeWgpu[k] = nullptr;
    }
  }
}

void edge_cache_off(Stage& s) {
  for (auto& sc : s.edge_screens) sc.reset();
  if (s.edge_scratch.outTex) stage_destroy_texture(s, s.edge_scratch.outTex);
  for (int k = 0; k < 3; ++k) {
    if (s.dawn) {
      s.dawn->release_texture(s.edge_scratch.wgpu[k]);
    } else if (s.edge_scratch.wgpu[k]) {
      wgpuTextureRelease(s.edge_scratch.wgpu[k]);
      s.edge_scratch.wgpu[k] = nullptr;
    }
  }
  s.edge_scratch.w = s.edge_scratch.h = 0;
}

void edge_prepare(Stage& s) {
  if (!s.dawn) return;
  auto& built = s.edge_screens;
  if (!built[0]) {
    s.edgeDrop = edge_cache_off;
    built[0] = DawnPass::create(*s.dawn, "edge seeds",
                                edge_wgsl("canvas_edge_seeds.wgsl").c_str(), 1,
                                0);
    built[1] = DawnPass::create(*s.dawn, "edge flood",
                                edge_wgsl("canvas_edge_flood.wgsl").c_str(), 1,
                                16);
    built[2] = DawnPass::create(*s.dawn, "edge length",
                                edge_wgsl("canvas_edge_length.wgsl").c_str(), 1,
                                0);
  }
}

static void edge_run_jfa_wgpu(Stage& s, WGPUTexture src,
                              WGPUTexture const wgpu[3], int reach) {
  if (!s.dawn || !src) return;
  auto& built = s.edge_screens;
  if (!built[0] || !built[1] || !built[2]) return;
  built[0]->draw(*s.dawn, &src, 1, wgpu[0]);
  int front = 0, step = 1;
  while (step < std::max(reach, 8)) step *= 2;
  for (; step >= 1; step /= 2) {
    const float k[4] = {(float)step, 0.f, 0.f, 0.f};
    WGPUTexture from = wgpu[front];
    built[1]->draw(*s.dawn, &from, 1, wgpu[!front], k, sizeof k);
    front = !front;
  }
  WGPUTexture from = wgpu[front];
  built[2]->draw(*s.dawn, &from, 1, wgpu[2]);
}

void edge_ask(Stage& s, Canvas2D* d, int reach) {
  d->stale = false;
  s.once[d] = [&s, d, reach] {
    edge_prepare(s);
    WGPUTexture src = stage_wgpu_of(s, d->texture);
    if (!src && d->target) src = static_cast<WGPUTexture>(d->target);
    edge_run_jfa_wgpu(s, src, d->edgeWgpu, reach);
  };
}

Texture* edge_compute(Stage& s, Texture* src, uint32_t w, uint32_t h,
                      int reach) {
  if (!src || !s.dawn || w == 0 || h == 0) return nullptr;
  WGPUTexture srcWgpu = stage_wgpu_of(s, src);
  if (!srcWgpu) return nullptr;
  edge_prepare(s);
  auto& built = s.edge_screens;
  if (!built[0] || !built[1] || !built[2]) return nullptr;
  Stage::EdgeScratch& sc = s.edge_scratch;
  if (sc.w != w || sc.h != h || !sc.outTex) {
    if (sc.outTex) stage_destroy_texture(s, sc.outTex);
    for (int k = 0; k < 3; ++k) {
      s.dawn->release_texture(sc.wgpu[k]);
    }
    sc.w = w, sc.h = h;
    for (int k = 0; k < 3; ++k) {
      sc.wgpu[k] = s.dawn->create_texture(
          w, h, WGPUTextureFormat_RGBA16Float, kEdgeUsage, "edge_scratch");
    }
    sc.outTex = stage_import_texture(
        s, sc.wgpu[2], Texture::InternalFormat::RGBA16F,
        Texture::Usage::COLOR_ATTACHMENT | Texture::Usage::SAMPLEABLE);
  }
  edge_run_jfa_wgpu(s, srcWgpu, sc.wgpu, reach);
  return sc.outTex;
}

}  // namespace motolii
