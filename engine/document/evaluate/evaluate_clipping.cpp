// Evaluates layer and group clipping masks (clip-to-below, group_mask, and crop).
#include "document/evaluate/evaluate_clipping.h"

#include <math/mat4.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <map>
#include <string>
#include <vector>

#include "document/document.h"
#include "document/edit/arrange.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/material.h"
#include "document/evaluate/place.h"
#include "document/evaluate/value_at.h"
#include "media/video_layer.h"
#include "stage/canvas/canvas_cache.h"
#include "stage/layer_effects/layer_fx.h"
#include "stage/render/render_layers.h"
#include "stage/render/render_stage.h"

namespace motolii {

bool doc_is_null_group(Doc& d, int layer) {
  return layer > 0 && doc_word(d, layer, "shape") == "null";
}

bool doc_is_descendant_of(Doc& d, int layer, int ancestor) {
  for (int cur = layer, depth = 0; cur > 0 && ancestor > 0 && depth < 16; ++depth) {
    const int p = (int)std::lround(doc_number(d, cur, "parent", 0, 0));
    if (p <= 0 || p == cur) return false;
    if (p == ancestor) return true;
    cur = p;
  }
  return false;
}

std::map<int, int> doc_mask_group_tops(Doc& d, const std::vector<int>& lie) {
  std::map<int, int> tops;
  for (int layer : lie) {
    const auto it = d.on_stage.shown.find(layer);
    if (it == d.on_stage.shown.end()) continue;
    const DocShownLayer& t = it->second;
    if (!t.in || t.camera || t.environment || !t.light.isNull()) continue;
    const int g = (int)std::lround(doc_number(d, layer, "parent", 0, 0));
    if (g <= 0) continue;
    const std::string how = doc_word(d, g, "group_mask");
    if (how == "mask" || how == "exclude") tops[g] = layer;
  }
  return tops;
}

std::map<int, int> doc_compute_before_map(Doc& d, const std::vector<int>& lie,
                                          double now) {
  std::map<int, int> beforeOf;
  for (size_t i = 0; i < lie.size(); ++i) {
    for (size_t j = i; j-- > 0;) {
      const auto it = d.on_stage.shown.find(lie[j]);
      if (it == d.on_stage.shown.end()) continue;
      const DocShownLayer& t = it->second;
      if (t.in && !t.camera && !t.environment && t.light.isNull() &&
          doc_number(d, lie[j], "clip", now, 0) <= 0.5 &&
          !doc_is_descendant_of(d, lie[j], lie[i])) {
        beforeOf[lie[i]] = lie[j];
        break;
      }
    }
  }
  return beforeOf;
}

// Walks self -> ancestors so `clip = 1` on a layer/group and `group_mask` share one path.
DocClipSpec doc_resolve_clip(Doc& d, int layer, const std::map<int, int>& tops,
                             const std::map<int, int>& beforeOf, double now) {
  DocClipSpec spec{};
  for (int cur = layer, depth = 0; cur > 0 && depth < 16; ++depth) {
    if (doc_number(d, cur, "clip", now, 0) > 0.5) {
      if (const auto it = beforeOf.find(cur); it != beforeOf.end()) {
        spec.by = it->second;
        spec.invert = doc_number(d, cur, "clip_invert", now, 0);
        spec.feather = doc_number(d, cur, "clip_feather", now, 0);
        spec.matteMode = doc_word(d, cur, "clip_matte");
        spec.active = spec.by > 0;
        return spec;
      }
    }
    const int p = (int)std::lround(doc_number(d, cur, "parent", 0, 0));
    if (p <= 0 || p == cur) break;
    if (const auto it = tops.find(p); it != tops.end()) {
      if (it->second == cur) return spec.isMaskSelf = true, spec;
      spec.by = it->second;
      spec.invert = doc_word(d, p, "group_mask") == "exclude" ? 1.0 : 0.0;
      const std::string ownMatte = doc_word(d, layer, "clip_matte");
      spec.matteMode = !ownMatte.empty() ? ownMatte : doc_word(d, p, "clip_matte");
      const double ownF = doc_number(d, layer, "clip_feather", now, 0);
      spec.feather = ownF > 0.0 ? ownF : doc_number(d, p, "clip_feather", now, 0);
      spec.active = spec.by > 0;
      return spec;
    }
    cur = p;
  }
  return spec;
}

namespace {

using filament::MaterialInstance;
using filament::Scene;
using filament::math::mat4f;

struct MatteSource {
  int layer = 0;
  const Canvas2D* drawn = nullptr;
  Mesh* sheet = nullptr;
  filament::Texture* tex = nullptr;
};

template <class Fn>
void for_copy_mis(Doc& d, const DocShownLayer& t, Fn&& fn) {
  if (!t.drawn || !t.drawn->sheet) return;
  for (const Stage::Renderable& r : d.stage->renderables) {
    if (r.of != t.drawn->sheet || r.matte) continue;
    if (const auto it = d.copy_materials.looks.find(r.thing.getId());
        it != d.copy_materials.looks.end() && it->second)
      fn(it->second);
    if (const auto it = d.copy_materials.edges.find(r.thing.getId());
        it != d.copy_materials.edges.end() && it->second)
      fn(it->second);
  }
}

std::vector<MatteSource> collect_matte_sources(Doc& d, Stage& s, int by,
                                               const std::vector<int>& lie) {
  std::vector<MatteSource> out;
  if (by <= 0) return out;
  auto pushIf = [&](int id) {
    const auto it = d.on_stage.shown.find(id);
    if (it == d.on_stage.shown.end() || !it->second.in) return;
    const DocShownLayer& src = it->second;
    const auto fx = d.effects.layerFx.find(id);
    filament::Texture* tex =
        fx != d.effects.layerFx.end() ? thing_fx_seen(fx->second.st) : nullptr;
    // Video without layerFx stores planar NV12; only use as matte when FX produces RGBA.
    Mesh* sheet = src.drawn ? src.drawn->sheet
                            : (src.video && tex ? src.video->sheet : nullptr);
    if (!sheet) return;
    if (!tex)
      tex = src.drawn && src.drawn->texture ? src.drawn->texture : white_point(s);
    out.push_back({id, src.drawn, sheet, tex});
  };
  if (!doc_is_null_group(d, by)) {
    pushIf(by);
  } else {
    for (int id : lie)
      if (id != by && !doc_is_null_group(d, id) && doc_is_descendant_of(d, id, by)) pushIf(id);
  }
  return out;
}

void unmatte(Stage& s, MaterialInstance* look, bool there) {
  if (!look) return;
  if (there) unmatte_look(s, look);
  else std::erase_if(s.cuts, [&](const Stage::Cut& c) { return c.look == look; });
}

void drop_matte_shapes(Stage& s, int slot) {
  if (slot < 0 || slot >= (int)s.mattes.size()) return;
  if (Scene* sc = s.mattes[(size_t)slot].scene)
    doc_unshape(s, [sc](const Stage::Renderable& r) { return stage_scene_has(sc, r.thing); });
}

bool layer_matted(Doc& d, int layer, DocShownLayer& t, const DocClipSpec& spec,
                  const std::vector<int>& lie, double now) {
  Stage& s = *d.stage;
  const auto sources =
      spec.active ? collect_matte_sources(d, s, spec.by, lie) : std::vector<MatteSource>{};
  MaterialInstance* const base = t.video ? t.video->look : t.drawn ? t.drawn->look : t.look;
  const auto fx = d.effects.layerFx.find(layer);
  MaterialInstance* const own =
      fx != d.effects.layerFx.end() && fx->second.look && !fx->second.solid ? fx->second.look
                                                                            : base;
  const bool shaped = !sources.empty() && (t.drawn || t.video || t.look || t.solid || own);
  DocOnStage::Cut& cut = d.on_stage.cuts[layer];
  std::string key;
  if (shaped) {
    key = spec.matteMode + "|" + std::to_string(spec.invert) + "|" + std::to_string(spec.feather);
    for (const MatteSource& src : sources)
      key += "|" + std::to_string(src.layer) + ":" +
             std::to_string(reinterpret_cast<uintptr_t>(src.sheet)) + ":" +
             std::to_string(reinterpret_cast<uintptr_t>(src.tex));
  }
  if (shaped && (cut.from != spec.by || cut.how != key || cut.matte < 0)) {
    if (t.solid && cut.look) {
      doc_material_instances(s, t, [&](MaterialInstance* mi) { unmatte(s, mi, true); });
      cut.look = nullptr;
    }
    unmatte(s, cut.look, cut.look == base || cut.look == own);
    for_copy_mis(d, t, [&](MaterialInstance* mi) { unmatte(s, mi, true); });
    if (cut.matte >= 0) drop_matte_shapes(s, cut.matte);
    int slot = cut.matte;
    for (const MatteSource& src : sources)
      slot = matte(s, src.sheet, {mat4f(doc_place(d, src.layer, now))}, src.tex,
                   spec.matteMode == "luma", 1.f, slot);
    cut = {slot, spec.by, sources[0].drawn, sources[0].tex, nullptr, key};
  } else if (shaped && cut.matte >= 0 && cut.matte < (int)s.mattes.size() &&
             s.mattes[(size_t)cut.matte].scene) {
    Scene* sc = s.mattes[(size_t)cut.matte].scene;
    size_t k = 0;
    for (Stage::Renderable& r : s.renderables) {
      if (!r.matte || !stage_scene_has(sc, r.thing) || k >= sources.size()) continue;
      r.place = mat4f(doc_place(d, sources[k++].layer, now));
      doc_set_entity_transform(s, r.thing, r.place);
    }
  }
  if (shaped && cut.matte >= 0) {
    const bool inside = spec.invert < 0.5;
    if (own && cut.look != own) {
      unmatte(s, cut.look, false);
      unmatte(s, base, base && base != own);
      unmatte(s, t.drawn ? t.drawn->edgeLook : nullptr, own != base);
      if (own != base)
        for_copy_mis(d, t, [&](MaterialInstance* mi) { unmatte(s, mi, true); });
      matted(s, own, cut.matte, inside, (float)spec.feather);
      if (own == base && t.drawn && t.drawn->edgeLook)
        matted(s, t.drawn->edgeLook, cut.matte, inside, (float)spec.feather);
      cut.look = own;
    } else if (t.solid && !own) {
      MaterialInstance* first = nullptr;
      doc_material_instances(s, t, [&](MaterialInstance* mi) { if (!first) first = mi; });
      if (cut.look != first) {
        doc_material_instances(s, t, [&](MaterialInstance* mi) { unmatte(s, mi, true); });
        doc_material_instances(s, t, [&](MaterialInstance* mi) {
          matted(s, mi, cut.matte, inside, (float)spec.feather);
        });
        cut.look = first;
      }
    }
    if (own && own == base) {
      for_copy_mis(d, t, [&](MaterialInstance* mi) {
        const bool has = std::any_of(
            s.cuts.begin(), s.cuts.end(), [&](const Stage::Cut& c) {
              return c.look == mi && c.matte == cut.matte;
            });
        if (!has) matted(s, mi, cut.matte, inside, (float)spec.feather);
      });
    }
  } else if (!shaped && (cut.look || cut.matte >= 0)) {
    if (t.solid) doc_material_instances(s, t, [&](MaterialInstance* mi) { unmatte(s, mi, true); });
    unmatte(s, cut.look, cut.look == own && own);
    for_copy_mis(d, t, [&](MaterialInstance* mi) { unmatte(s, mi, true); });
    drop_matte_shapes(s, cut.matte);
    release_matte(s, cut.matte);
    cut = DocOnStage::Cut{};
  }
  return shaped;
}

void layer_scissored(Stage& s, DocShownLayer& t, bool shaped, bool clipped, const double* box) {
  auto drop = [&](MaterialInstance* mi) {
    std::erase_if(s.scissors, [mi](const Stage::Scissor& sc) { return sc.look == mi; });
    stage_mi_unset_scissor(mi);
  };
  if (shaped) {
    if (t.clipped) doc_material_instances(s, t, drop), t.clipped = false;
    return;
  }
  if (!clipped && !t.clipped) return;
  doc_material_instances(s, t, [&](MaterialInstance* mi) {
    if (!clipped) return drop(mi);
    auto it = std::find_if(s.scissors.begin(), s.scissors.end(),
                           [mi](const Stage::Scissor& sc) { return sc.look == mi; });
    Stage::Scissor& sc = it == s.scissors.end() ? s.scissors.emplace_back() : *it;
    sc.look = mi;
    for (int i = 0; i < 4; ++i) sc.box[i] = box[i];
    apply_scissor(s, mi, box, false);
  });
  t.clipped = clipped;
}

void layer_clipped(Doc& d, int layer, DocShownLayer& t, const std::map<int, int>& tops,
                   const std::map<int, int>& beforeOf, const std::vector<int>& lie, double now) {
  if (t.in) {
    for (const char* k : {"clip", "clip_matte", "clip_invert", "clip_feather"})
      doc_note_used(d.build_track, layer, k);
  }
  if (doc_is_null_group(d, layer) && !doc_holds_fx(d, layer)) return;
  const DocClipSpec spec = t.in ? doc_resolve_clip(d, layer, tops, beforeOf, now) : DocClipSpec{};
  if (spec.isMaskSelf) {
    if (MaterialInstance* look = t.video ? t.video->look : t.drawn ? t.drawn->look : nullptr)
      stage_param_float(look, "opacity", 0.f);
    if (t.drawn && t.drawn->edgeLook) stage_param_float(t.drawn->edgeLook, "opacity", 0.f);
    if (const auto fx = d.effects.layerFx.find(layer);
        fx != d.effects.layerFx.end() && fx->second.look)
      stage_param_float(fx->second.look, "opacity", 0.f);
    for_copy_mis(d, t, [](MaterialInstance* mi) { stage_param_float(mi, "opacity", 0.f); });
  }
  const bool shaped = layer_matted(d, layer, t, spec, lie, now);
  double box[4] = {0, 0, 0, 0}, crop[4] = {0, 0, 0, 0};
  // An active clip whose matte source currently has zero geometry (e.g. empty ""
  // text before typewriter starts) clips to an empty box when not inverted so
  // the clipped layer never pops full-screen on 0-char frames.
  bool emptyMask = false;
  if (spec.active && !shaped && spec.invert < 0.5) {
    const auto bit = d.on_stage.shown.find(spec.by);
    emptyMask = bit != d.on_stage.shown.end() && bit->second.in &&
                !bit->second.drawn && !bit->second.video && !bit->second.solid &&
                !bit->second.shape && !doc_is_null_group(d, spec.by);
  }
  const bool scissored =
      spec.active && !shaped && (emptyMask || doc_covers(d, spec.by, now, box));
  bool cropped = false;
  if (!t.cropPath) {
    const double cl = doc_number(d, layer, "crop_left", now, 0),
                 ct = doc_number(d, layer, "crop_top", now, 0),
                 cr = doc_number(d, layer, "crop_right", now, 0),
                 cb = doc_number(d, layer, "crop_bottom", now, 0);
    if (cl + ct + cr + cb > 0 && doc_covers(d, layer, now, crop)) {
      crop[0] += cl * crop[2], crop[1] += ct * crop[3];
      crop[2] = std::max(0.0, crop[2] * (1 - cl - cr));
      crop[3] = std::max(0.0, crop[3] * (1 - ct - cb));
      cropped = true;
    }
  }
  if (cropped && scissored) {
    const double r = std::min(box[0] + box[2], crop[0] + crop[2]),
                 b = std::min(box[1] + box[3], crop[1] + crop[3]);
    box[0] = std::max(box[0], crop[0]), box[1] = std::max(box[1], crop[1]);
    box[2] = std::max(0.0, r - box[0]), box[3] = std::max(0.0, b - box[1]);
  } else if (cropped) {
    for (int i = 0; i < 4; ++i) box[i] = crop[i];
  }
  layer_scissored(*d.stage, t, shaped && !cropped, scissored || cropped, box);
}

}  // namespace

void evaluate_clipping(const Evaluation& evaluation) {
  Doc& d = evaluation.d;
  const auto tops = doc_mask_group_tops(d, evaluation.lie);
  const auto beforeOf = doc_compute_before_map(d, evaluation.lie, evaluation.now);
  for (int layer : evaluation.lie) {
    const auto found = d.on_stage.shown.find(layer);
    if (found == d.on_stage.shown.end()) continue;
    DocShownLayer& t = found->second;
    if (t.camera || t.environment || !t.light.isNull()) continue;
    DocBuildTrackScope used_track(d.build_track, layer, nullptr, &t.used);
    layer_clipped(d, layer, t, tops, beforeOf, evaluation.lie, evaluation.now);
  }
}

}  // namespace motolii
