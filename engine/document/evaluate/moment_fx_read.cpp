// Backdrop read scheduling, standing-FX bounds, shell swapping, and AviUtl queries.
#include <algorithm>
#include <cctype>
#include <charconv>
#include <cmath>
#include <cstdlib>
#include <string>
#include <string_view>
#include <unordered_map>
#include <unordered_set>
#include <vector>

#include "base/math_util.h"
#include "document/document.h"
#include "document/edit/arrange.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/material.h"
#include "document/evaluate/moment_fx.h"
#include "document/evaluate/shown.h"
#include "document/kinds.h"
#include "document/marks.h"
#include "stage/render/render_layers.h"

namespace motolii {

namespace math = filament::math;
using filament::Camera;
using filament::MaterialInstance;
using filament::RenderTarget;
using filament::Texture;
using filament::math::float2;
using filament::math::mat4f;

namespace {

ThingFx* layer_fx_of(Doc& d, int layer) {
  const auto it = d.effects.layerFx.find(layer);
  return it != d.effects.layerFx.end() ? &it->second : nullptr;
}

DocShownLayer* shown_of(Doc& d, int layer) {
  const auto it = d.on_stage.shown.find(layer);
  return it != d.on_stage.shown.end() ? &it->second : nullptr;
}

void destroy_read_resources(Stage& s, DocEffects::Read& r) {
  stage_destroy_rt(s, r.into);
  const bool hadSeen = r.seen != nullptr;
  stage_destroy_texture(s, r.seen);
  if (hadSeen && r.seenWgpu) filament_sync_submit(s);
  if (s.dawn) s.dawn->release_texture(r.seenWgpu);
  stage_destroy_texture(s, r.deep);
}

void ensure_read_target(Stage& s, DocEffects::Read& r, uint32_t rw,
                        uint32_t rh) {
  if (r.seen && r.w == rw && r.h == rh) return;
  destroy_read_resources(s, r);
  r.w = rw;
  r.h = rh;
  r.seenWgpu = s.dawn->create_texture(rw, rh, WGPUTextureFormat_RGBA16Float,
                                      WGPUTextureUsage_RenderAttachment |
                                          WGPUTextureUsage_TextureBinding |
                                          WGPUTextureUsage_CopySrc,
                                      "layer_backdrop");
  r.seen = stage_tex_import_native(s, rw, rh, 1, StageTexFormat::Rgba16f,
                                   (uint32_t)StageTexUsage::ColorAttachment |
                                       (uint32_t)StageTexUsage::Sampleable,
                                   (intptr_t)r.seenWgpu);
  if (r.seen) stage_register_wgpu(s, r.seen, r.seenWgpu);
  r.deep = stage_tex_create_2d(s, rw, rh, 1, StageTexFormat::Depth24,
                               (uint32_t)StageTexUsage::DepthAttachment);
  r.into = stage_make_rt(s, r.seen, r.deep);
}

void collect_fx_deps(Doc& d, int rootLayer,
                     const std::unordered_map<int, size_t>& passIdx,
                     const std::vector<uint8_t>& emitted,
                     std::vector<size_t>& needed) {
  needed.clear();
  if (!passIdx.count(rootLayer) && !d.on_stage.cuts.count(rootLayer)) return;
  const auto& finalImgs = d.dag.sync_cache().finalImgByLayer;
  std::vector<int> layerStack = {rootLayer};
  std::unordered_set<int> visitedLayers;
  while (!layerStack.empty()) {
    const int lid = layerStack.back();
    layerStack.pop_back();
    if (!visitedLayers.insert(lid).second) continue;
    if (const auto kIt = passIdx.find(lid);
        kIt != passIdx.end() && !emitted[kIt->second])
      needed.push_back(kIt->second);
    if (const auto it = finalImgs.find(lid); it != finalImgs.end()) {
      std::vector<uint32_t> nodeStack = {it->second};
      std::unordered_set<uint32_t> seenNodes;
      while (!nodeStack.empty()) {
        const uint32_t nid = nodeStack.back();
        nodeStack.pop_back();
        if (!seenNodes.insert(nid).second) continue;
        if (const core::DagNode* node = d.dag.node(nid)) {
          if (node->layerId > 0 && node->layerId != lid)
            layerStack.push_back(node->layerId);
          nodeStack.insert(nodeStack.end(), node->inputs.begin(),
                           node->inputs.end());
        }
      }
    }
    if (const auto cutIt = d.on_stage.cuts.find(lid);
        cutIt != d.on_stage.cuts.end()) {
      if (cutIt->second.from > 0) layerStack.push_back(cutIt->second.from);
      for (const DocOnStage::CutSlot& extra : cutIt->second.extra)
        if (extra.from > 0) layerStack.push_back(extra.from);
    }
    if (const ThingFx* e = layer_fx_of(d, lid))
      if (filament::Scene* const ownScene = stage_view_get_scene(e->view))
        for (const auto& [cid, cfx] : d.effects.layerFx)
          if (cid != lid && cfx.in == ownScene) layerStack.push_back(cid);
  }
  std::sort(needed.begin(), needed.end());
}

void push_backdrop_capture(Stage& s, std::vector<utils::Entity> over,
                           RenderTarget* into, uint32_t rw, uint32_t rh) {
  s.before.push_back([&s, over = std::move(over), into, rw, rh] {
    if (!stage_ensure_behind(s)) return;
    std::vector<uint8_t> masks;
    masks.reserve(over.size());
    for (utils::Entity e : over) {
      masks.push_back(stage_entity_layer_mask(s, e));
      stage_entity_set_layer_mask(s, e, 0xFF, 0x02);
    }
    RenderTarget* const was = stage_view_get_rt(s.view_behind);
    const StageViewport wasVp = stage_view_viewport(s.view_behind);
    stage_view_set_rt(s.view_behind, into);
    stage_set_view_viewport(s.view_behind, {0, 0, rw, rh});
    filament_render_offscreen(s, s.view_behind);
    filament_sync_submit(s);
    stage_view_set_rt(s.view_behind, was);
    stage_set_view_viewport(s.view_behind, wasVp);
    for (size_t k = 0; k < over.size(); ++k)
      stage_entity_set_layer_mask(s, over[k], 0xFF, masks[k]);
  });
}

double aviutl_view_ppp(Doc& d) {
  return doc_comp_size(d).h / std::max(1.0, stage_space(*d.stage).h);
}

double aviutl_ask_self(Doc& d, int layer, const std::string& name,
                       double usual) {
  const size_t atPos = name.find('@', 12);
  if (atPos == std::string::npos) return usual;
  const std::string_view what(name.data() + 12, atPos - 12);
  const double now = d.stage->now;
  const double target = doc_number(d, layer, "start", 0, 0) +
                        std::strtod(name.c_str() + atPos + 1, nullptr);
  const auto delta = [&](const char* k) {
    return doc_number(d, layer, k, target, 0) - doc_number(d, layer, k, now, 0);
  };
  const auto ratio = [&](const char* k, double scale) {
    const double v = doc_number(d, layer, k, now, 1);
    return std::abs(v) > 1e-6 ? scale * doc_number(d, layer, k, target, 1) / v
                              : scale;
  };
  if (what == "x" || what == "y") {
    double fNow[8], fAt[8];
    if (!doc_frame(d, layer, now, fNow) || !doc_frame(d, layer, target, fAt))
      return usual;
    const int idx = what == "x" ? 0 : 1;
    return usual + (fAt[idx] - fNow[idx]) * aviutl_view_ppp(d);
  }
  if (what == "z")
    return delta("z") / std::max(1e-9, doc_stage_pixel(d, layer, now));
  if (what == "rx") return delta("rotate_x");
  if (what == "ry") return delta("rotate_y");
  if (what == "rz") return delta("rotate");
  if (what == "zoom") return ratio("scale_x", 100.0);
  if (what == "alpha") return ratio("opacity", 1.0);
  return usual;
}

double aviutl_ask_other(Doc& d, const std::vector<int>& laid, const double* box,
                        const std::string& name) {
  size_t p = 12;
  while (p < name.size() && std::isdigit((unsigned char)name[p])) ++p;
  unsigned long long parsed = 0;
  if (p == 12 ||
      std::from_chars(name.data() + 12, name.data() + p, parsed).ec !=
          std::errc{} ||
      parsed < 1 || parsed > laid.size())
    return NAN;
  const int other = laid[(size_t)parsed - 1];
  std::string_view what;
  std::string atSpec;
  if (p < name.size() && name[p] == '.') {
    const size_t wStart = ++p;
    while (p < name.size() &&
           (std::isalnum((unsigned char)name[p]) || name[p] == '_'))
      ++p;
    if (p == wStart) return NAN;
    what = std::string_view(name.data() + wStart, p - wStart);
  }
  if (p < name.size() && name[p] == '@') {
    if (p + 1 >= name.size()) return NAN;
    atSpec = name.substr(p + 1);
    p = name.size();
  }
  if (p != name.size()) return NAN;
  if (what.empty()) return 1;
  const double start = doc_number(d, other, "start", 0, 0);
  const double now =
      !atSpec.empty() ? start + std::atof(atSpec.c_str()) : d.stage->now;
  if (what == "time") return now - start;
  double frame[8];
  if (!doc_frame(d, other, now, frame)) return NAN;
  if (what == "x" || what == "y") {
    const int idx = what == "x" ? 0 : 1;
    return (frame[idx] - (box[idx] + box[idx + 2]) / 2.0) * aviutl_view_ppp(d);
  }
  if (what == "z" || what == "rx" || what == "ry" || what == "cx" ||
      what == "cy" || what == "cz")
    return 0;
  if (what == "rz") return frame[4];
  if (what == "alpha") return doc_number(d, other, "opacity", now, 1);
  if (what == "zoom") return 100;
  return NAN;
}

bool is_overlay_layer(Doc& d, Stage& s, int layer) {
  if (const ThingFx* fx = layer_fx_of(d, layer); fx && !fx->shell) {
    for (const Mesh* m : {fx->sheet, fx->solid}) {
      if (!m) continue;
      for (size_t ridx : stage_renderables_for(s, m)) {
        const Stage::Renderable& r = s.renderables[ridx];
        if (!r.matte && stage_entity_layer_mask(s, r.thing) == 0x04)
          return true;
      }
    }
    return false;
  }
  const DocShownLayer* sh = shown_of(d, layer);
  if (!sh) return false;
  bool ov = false;
  doc_entities(s, *sh, [&](utils::Entity e) {
    if (!ov && stage_entity_layer_mask(s, e) == 0x04) ov = true;
  });
  return ov;
}

bool layer_in_composite_group(Doc& d, int layer) {
  for (int up = (int)std::lround(doc_number(d, layer, "parent", 0, 0)), n = 0;
       up > 0 && n < 64;
       up = (int)std::lround(doc_number(d, up, "parent", 0, 0)), ++n) {
    if (doc_holds_fx(d, up)) return true;
  }
  return false;
}

// Semi-transparent unlit layers / FX sheets on an HDR toneKeep stage (where #FFFFFF is ~23.6
// linear) wash out under hardware linear blending; route them through blend_way.glsl Normal sRGB over.
bool layer_needs_srgb_opacity_blend(Doc& d, Stage& s, int layer) {
  if (s.toneKeep <= 0.5f || is_overlay_layer(d, s, layer)) return false;
  const DocShownLayer* sh = shown_of(d, layer);
  if (!sh) return false;
  if (layer_in_composite_group(d, layer)) return false;
  const ThingFx* fx = layer_fx_of(d, layer);
  if (!fx && sh->scene && sh->scene != s.scene) return false;
  const bool lit3d =
      sh->solid || sh->shape || !doc_sheet_material(d, layer).empty();
  if (!fx && lit3d) return false;
  const double op = doc_number(d, layer, "opacity", s.now, 1.0) *
                    doc_group_opacity(d, layer, s.now);
  return op > 1e-4 && op < 0.999;
}

bool layer_reads_behind(Doc& d, Stage& s, int layer, bool includeBlendReads) {
  const ThingFx* fx = layer_fx_of(d, layer);
  return (fx && fx->st.readsBehind) ||
         (includeBlendReads &&
          (doc_blend_way_sample(d, layer, s.now) > 0.5f ||
           layer_needs_srgb_opacity_blend(d, s, layer))) ||
         doc_word(d, layer, "fill") == "behind" ||
         doc_sheet_material(d, layer) == "glass";
}

// If any 0x04 overlay sits below a 0x01 backdrop reader, render overlays in Filament so
// view_behind sees up-to-date 0x04 textures.
void sync_overlay_backdrop_order(
    Doc& d, Stage& s, const std::vector<std::pair<int, DocShownLayer*>>& laid,
    bool includeBlendReads) {
  if (!s.dawnOverlay) return;
  bool seenOverlay = false;
  for (const auto& [lid, _] : laid) {
    if (is_overlay_layer(d, s, lid)) {
      seenOverlay = true;
    } else if (seenOverlay && layer_reads_behind(d, s, lid, includeBlendReads)) {
      s.dawnOverlay = nullptr;
      s.hasOverlay = true;
      return;
    }
  }
}

}  // namespace

PendingLayerPassStore& doc_pending_layer_passes() {
  thread_local PendingLayerPassStore store;
  return store;
}

void doc_layers_read(Doc& d,
                     const std::vector<std::pair<int, DocShownLayer*>>& laid,
                     bool includeBlendReads) {
  Stage& s = *d.stage;
  std::vector<PendingLayerPass> passes;
  if (PendingLayerPassStore& pending = doc_pending_layer_passes();
      pending.doc == &d) {
    passes = std::move(pending.passes);
    pending.passes.clear();
    pending.doc = nullptr;
  }
  sync_overlay_backdrop_order(d, s, laid, includeBlendReads);
  const auto reads = [&](int layer) {
    return !(s.dawnOverlay && is_overlay_layer(d, s, layer)) &&
           layer_reads_behind(d, s, layer, includeBlendReads);
  };
  for (auto r = d.effects.reads.begin(); r != d.effects.reads.end();) {
    if (d.on_stage.shown.count(r->first) && reads(r->first)) {
      ++r;
      continue;
    }
    if (ThingFx* fx = layer_fx_of(d, r->first)) fx->st.backdropWgpu = nullptr;
    if (DocShownLayer* sh = shown_of(d, r->first))
      doc_reading(s, *sh, 0.f, 0.f, white_point(s));
    doc_sheet_reads(d, r->first, 0.f, white_point(s));
    destroy_read_resources(s, r->second);
    r = d.effects.reads.erase(r);
  }
  if (std::none_of(laid.begin(), laid.end(),
                   [&](const auto& l) { return reads(l.first); })) {
    s.before.reserve(s.before.size() + passes.size());
    for (PendingLayerPass& pass : passes)
      s.before.push_back(std::move(pass.run));
    return;
  }

  std::vector<uint8_t> emitted(passes.size(), 0);
  std::unordered_map<int, size_t> passIdx;
  passIdx.reserve(passes.size());
  for (size_t k = 0; k < passes.size(); ++k) passIdx[passes[k].layer] = k;

  std::vector<utils::Entity> parts;
  std::vector<size_t> from(laid.size());
  for (size_t i = 0; i < laid.size(); ++i) {
    from[i] = parts.size();
    doc_entities(s, *laid[i].second,
                 [&](utils::Entity e) { parts.push_back(e); });
    if (const ThingFx* own = layer_fx_of(d, laid[i].first))
      for (const Stage::Renderable& made : s.renderables)
        if (made.of == own->sheet) parts.push_back(made.thing);
  }

  std::vector<size_t> needed;
  for (size_t i = 0; i < laid.size(); ++i) {
    const int layer = laid[i].first;
    if (reads(layer)) {
      DocEffects::Read& r = d.effects.reads[layer];
      const StageTargetSize tgt = stage_target_size(s);
      const uint32_t rw = tgt.w, rh = tgt.h;
      ensure_read_target(s, r, rw, rh);
      float way = doc_blend_way_sample(d, layer, s.now);
      if (way < 0.5f && includeBlendReads &&
          layer_needs_srgb_opacity_blend(d, s, layer))
        way = 1024.f;  // kA=0 Normal sRGB over in blend_way.glsl
      ThingFx* fx = layer_fx_of(d, layer);
      if (fx) fx->st.backdropWgpu = r.seenWgpu;
      doc_reading(s, *laid[i].second, fx ? 0.f : way,
                  doc_word(d, layer, "fill") == "behind"
                      ? (s.toneKeep > 0.5f ? 2.f : 1.f)
                      : 0.f,
                  r.seen);
      doc_sheet_reads(d, layer, way, r.seen);
      push_backdrop_capture(s,
                            std::vector<utils::Entity>(
                                parts.begin() + (long)from[i], parts.end()),
                            r.into, rw, rh);
    }
    collect_fx_deps(d, layer, passIdx, emitted, needed);
    for (size_t k : needed)
      if (!emitted[k]) {
        emitted[k] = 1;
        s.before.push_back(std::move(passes[k].run));
      }
  }
  // Never drop FX passes for layers absent from `laid` (e.g. matte/off-stack).
  for (size_t k = 0; k < passes.size(); ++k)
    if (!emitted[k]) s.before.push_back(std::move(passes[k].run));
}

void doc_layer_shell(Doc& d, int layer, ThingFx& e, bool on) {
  std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
  DocShownLayer* sh = shown_of(d, layer);
  if (!sh || on != e.looks.empty()) return;
  size_t n = 0;
  doc_entities(*d.stage, *sh, [&](utils::Entity ent) {
    size_t part = 0;
    stage_entity_for_each_material(*d.stage, ent, [&](MaterialInstance* cur) {
      if (on) {
        e.looks.push_back(cur);
        stage_entity_set_material_at(*d.stage, ent, part, e.look);
      } else if (n < e.looks.size() && cur == e.look) {
        stage_entity_set_material_at(*d.stage, ent, part, e.looks[n]);
      }
      ++part;
      ++n;
    });
  });
  if (!on) e.looks.clear();
}

// Quantize to 256pt steps to reuse textures across small moves; cap at 3x
// stage.
void doc_fx_sides(Doc& d, const math::mat4& place, double seen, double* sides) {
  const math::double3 x = normalize(place[0].xyz);
  const math::double3 y = normalize(place[1].xyz - dot(place[1].xyz, x) * x);
  const math::double2 at = doc_seen(d, place[3].xyz);
  const math::double2 across = doc_seen(d, place[3].xyz + x) - at;
  const math::double2 up = doc_seen(d, place[3].xyz + y) - at;
  const double det = across.x * up.y - across.y * up.x;
  const StageSpace sp = stage_space(*d.stage);
  const double w = sp.w, h = sp.h;
  std::fill(sides, sides + 4, 0.0);
  if (std::fabs(det) < 1e-9 || seen <= 0.0) return;
  for (const math::double2& q : {math::double2{0, 0}, {w, 0}, {0, h}, {w, h}}) {
    const math::double2 v = q - at;
    const double a = (v.x * up.y - v.y * up.x) / det;
    const double b = (across.x * v.y - across.y * v.x) / det;
    sides[0] = std::max(sides[0], -a);
    sides[1] = std::max(sides[1], a);
    sides[2] = std::max(sides[2], -b);
    sides[3] = std::max(sides[3], b);
  }
  const double most = 3.0 * std::max(w, h) / seen;
  const double step = (256.0 * h / doc_comp_size(d).h) / seen;
  for (int i = 0; i < 4; ++i)
    sides[i] = std::ceil(std::min(sides[i], most) / step) * step;
}

void doc_layer_stand(Doc& d, int layer, ThingFx& e) {
  math::mat4 place;
  float2 half{0.5f};
  double seen = 0.0;
  double compHigh = 1080.0;
  {
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    compHigh = std::max(1.0, doc_comp_high(d));
    place = doc_shown_at(d, layer, d.stage->now);
    doc_half(d, layer, &half);
    const math::double3 right =
        normalize(stage_cam_model(d.stage->camera)[0].xyz);
    seen =
        length(doc_seen(d, place[3].xyz + right) - doc_seen(d, place[3].xyz));
    if (e.st.boundPadPx > 0.0) {
      double stageSides[4];
      doc_fx_sides(d, place, seen, stageSides);
      const double usual = stage_pixels_per_unit(compHigh);
      const double padWorld =
          std::ceil((e.st.boundPadPx + 8.0) / 64.0) * 64.0 / usual;
      const double hx = half.x * length(place[0].xyz) + padWorld;
      const double hy = half.y * length(place[1].xyz) + padWorld;
      for (int i = 0; i < 4; ++i)
        e.sides[i] = std::min(stageSides[i], i < 2 ? hx : hy);
    } else if (e.st.boundPadPx == 0.0 || e.st.allPointwiseTight ||
               (e.st.hasExternalSteps() && e.st.externalStepsWorldEligible())) {
      std::fill(e.sides, e.sides + 4, 0.0);
    } else {
      doc_fx_sides(d, place, seen, e.sides);
    }
  }
  thing_fx_stand(*d.stage, e, place, half, seen, compHigh);
}

bool doc_fx_frame(Doc& d, int layer, const ThingFx& e, double* frame) {
  if (!e.world) return doc_frame(d, layer, d.stage->now, frame);
  std::copy(e.own, e.own + 4, frame);
  frame[4] = 0;
  return true;
}

double doc_aviutl_asked(Doc& d, int layer, const double* box,
                        const std::string& name, double usual) {
  const std::vector<int>& laid = doc_laid(d);
  const auto layerOf = [&](int t) {
    const auto at = std::find(laid.begin(), laid.end(), t);
    return at == laid.end() ? NAN : (double)(at - laid.begin() + 1);
  };
  if (name == "aviutl.layer")
    return std::isnan(layerOf(layer)) ? usual : layerOf(layer);
  if (name == "aviutl.layer_max")
    return (double)std::max<size_t>(1, laid.size());
  if (name.rfind("aviutl.self.", 0) == 0)
    return aviutl_ask_self(d, layer, name, usual);
  if (name.rfind("aviutl.group", 0) == 0 && name.size() > 12 &&
      std::all_of(name.begin() + 12, name.end(),
                  [](unsigned char c) { return std::isdigit(c); })) {
    int in = layer;
    for (int n = std::min(std::atoi(name.c_str() + 12), 64); in && n >= 0; --n)
      in = (int)doc_number(d, in, "parent", d.stage->now, 0);
    return in ? layerOf(in) : NAN;
  }
  if (name.rfind("aviutl.layer", 0) != 0) return NAN;
  return aviutl_ask_other(d, laid, box, name);
}

void doc_reading(Stage& s, DocShownLayer& t, float way, float behind,
                 Texture* picture) {
  const Camera* eye = stage_view_get_camera(s.view);
  const mat4f seen = mat4f(stage_cam_proj(eye) * stage_cam_view(eye));
  doc_entities(s, t, [&](utils::Entity ent) {
    stage_entity_for_each_material(s, ent, [&](MaterialInstance* look) {
      if (!stage_mi_has_param(look, "blendWay")) return;
      stage_param_float(look, "blendWay", way);
      stage_param_float(look, "behind", behind);
      stage_param_mat4(look, "behindEye", seen);
      doc_bind_texture(look, "backdrop", picture);
    });
  });
}

void doc_sheet_reads(Doc& d, int layer, float way, Texture* picture) {
  if (ThingFx* own = layer_fx_of(d, layer);
      own && stage_mi_has_param(own->look, "blendWay")) {
    stage_param_float(own->look, "blendWay", way);
    doc_bind_texture(own->look, "backdrop", picture);
  }
}

}  // namespace motolii
