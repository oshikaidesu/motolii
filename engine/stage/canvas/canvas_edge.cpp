// GPU Jump-Flood signed distance field passes for bevelled canvas sheets.
#include "stage/canvas/canvas_edge.h"

#include <algorithm>
#include <map>
#include <mutex>

#include "base/file_read.h"
#include "shelf/shelf_folders.h"
#include "stage/canvas/canvas_renderables.h"
#include "stage/render/render_layers.h"

namespace motolii {

using filament::Texture;

namespace {

constexpr WGPUTextureUsage kEdgeUsage =
    WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding;

const std::string& edge_wgsl(const char* name) {
  static std::mutex lock;
  static std::map<std::string, std::string> cache;
  std::lock_guard<std::mutex> hold(lock);
  if (auto it = cache.find(name); it != cache.end()) return it->second;
  return cache[name] = read_text(
             doc_engine((std::string("stage/canvas/") + name).c_str()));
}

Texture* alloc_edge_triplet(Stage& s, WGPUTexture wgpu[3], uint32_t w,
                            uint32_t h, const char* label) {
  for (int k = 0; k < 3; ++k)
    wgpu[k] = s.dawn->create_texture(w, h, WGPUTextureFormat_RGBA16Float,
                                     kEdgeUsage, label);
  return canvas_import_edge_tex(s, wgpu[2]);
}

void release_edge_scratch(Stage& s) {
  auto& sc = s.edge_scratch;
  if (sc.outTex) {
    stage_destroy_texture(s, sc.outTex);
    filament_sync_submit(s);
  }
  for (int k = 0; k < 3; ++k) release_wgpu_texture(s.dawn.get(), sc.wgpu[k]);
  sc.w = sc.h = 0;
}

void edge_run_jfa_wgpu(Stage& s, WGPUTexture src, WGPUTexture const wgpu[3],
                       int reach) {
  auto& built = s.edge_screens;
  if (!s.dawn || !src || !built[0] || !built[1] || !built[2]) return;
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

}  // namespace

void edge_make(Stage& s, Canvas2D* d, uint32_t w, uint32_t h) {
  if (!s.dawn) return;
  d->edge[2] = alloc_edge_triplet(s, d->edgeWgpu, w, h, "canvas_edge");
  d->edgeW = w, d->edgeH = h;
}

void edge_off(Stage& s, Canvas2D* d) {
  s.once.erase(d);
  bool anyTex = false;
  for (int k = 0; k < 3; ++k)
    if (d->edge[k]) stage_destroy_texture(s, d->edge[k]), anyTex = true;
  if (anyTex) filament_sync_submit(s);
  for (int k = 0; k < 3; ++k)
    release_wgpu_texture(s.dawn.get(), d->edgeWgpu[k]);
}

void edge_cache_off(Stage& s) {
  for (auto& sc : s.edge_screens) sc.reset();
  release_edge_scratch(s);
}

void edge_prepare(Stage& s) {
  if (!s.dawn || s.edge_screens[0]) return;
  s.edgeDrop = edge_cache_off;
  static constexpr struct {
    const char *label, *file;
    uint32_t uniformBytes;
  } kPasses[3] = {
      {"edge seeds", "canvas_edge_seeds.wgsl", 0},
      {"edge flood", "canvas_edge_flood.wgsl", 16},
      {"edge length", "canvas_edge_length.wgsl", 0},
  };
  for (int i = 0; i < 3; ++i)
    s.edge_screens[i] = DawnPass::create(
        *s.dawn, kPasses[i].label, edge_wgsl(kPasses[i].file).c_str(), 1,
        kPasses[i].uniformBytes);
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
  if (!s.edge_screens[0] || !s.edge_screens[1] || !s.edge_screens[2])
    return nullptr;
  Stage::EdgeScratch& sc = s.edge_scratch;
  if (sc.w != w || sc.h != h || !sc.outTex) {
    release_edge_scratch(s);
    sc.w = w, sc.h = h;
    sc.outTex = alloc_edge_triplet(s, sc.wgpu, w, h, "edge_scratch");
  }
  edge_run_jfa_wgpu(s, srcWgpu, sc.wgpu, reach);
  return sc.outTex;
}

}  // namespace motolii
