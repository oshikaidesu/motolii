// Evaluates layer and group clipping masks (clip-to-below, group_mask, and crop).
#include "document/evaluate/passes/evaluate_clipping.h"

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
#include "document/evaluate/relations.h"
#include "document/evaluate/value_at.h"
#include "media/video/video_layer.h"
#include "stage/canvas/canvas_cache.h"
#include "stage/layer_effects/layer_fx.h"
#include "stage/render/render_layers.h"
#include "stage/render/render_stage.h"

namespace motolii {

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

// Walks self -> ancestors collecting up to 3 nested masks (`clip = 1` and `group_mask`).
std::vector<DocClipSpec> doc_resolve_clips(Doc& d, int layer,
                                           const std::map<int, int>& tops,
                                           const std::map<int, int>& beforeOf,
                                           double now) {
  std::vector<DocClipSpec> specs;
  auto pushUnique = [&](const DocClipSpec& s) {
    if (!s.active || s.by <= 0 || specs.size() >= 3) return;
    for (const DocClipSpec& prev : specs)
      if (prev.by == s.by) return;
    specs.push_back(s);
  };
  for (int cur = layer, depth = 0; cur > 0 && depth < 16; ++depth) {
    if (doc_number(d, cur, "clip", now, 0) > 0.5) {
      if (const auto it = beforeOf.find(cur); it != beforeOf.end()) {
        DocClipSpec spec{};
        spec.by = it->second;
        spec.invert = doc_number(d, cur, "clip_invert", now, 0);
        spec.feather = doc_number(d, cur, "clip_feather", now, 0);
        spec.matteMode = doc_word(d, cur, "clip_matte");
        spec.active = spec.by > 0;
        pushUnique(spec);
      }
    }
    const int p = (int)std::lround(doc_number(d, cur, "parent", 0, 0));
    if (p <= 0 || p == cur) break;
    if (const auto it = tops.find(p); it != tops.end()) {
      if (it->second == cur) {
        DocClipSpec self{};
        self.isMaskSelf = true;
        return {self};
      }
      DocClipSpec spec{};
      spec.by = it->second;
      spec.invert = doc_word(d, p, "group_mask") == "exclude" ? 1.0 : 0.0;
      const std::string ownMatte = doc_word(d, layer, "clip_matte");
      spec.matteMode = !ownMatte.empty() ? ownMatte : doc_word(d, p, "clip_matte");
      const double ownF = doc_number(d, layer, "clip_feather", now, 0);
      spec.feather = ownF > 0.0 ? ownF : doc_number(d, p, "clip_feather", now, 0);
      spec.active = spec.by > 0;
      pushUnique(spec);
    }
    cur = p;
  }
  return specs;
}

DocClipSpec doc_resolve_clip(Doc& d, int layer, const std::map<int, int>& tops,
                             const std::map<int, int>& beforeOf, double now) {
  const auto specs = doc_resolve_clips(d, layer, tops, beforeOf, now);
  return specs.empty() ? DocClipSpec{} : specs.front();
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
  if (!doc_is_group(d, by)) {
    pushIf(by);
  } else {
    for (int id : lie)
      if (id != by && !doc_is_group(d, id) && doc_is_descendant_of(d, id, by)) pushIf(id);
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

struct ResolvedMatteEntry {
  DocClipSpec spec;
  std::vector<MatteSource> sources;
  std::string key;
};

int matte_source_count(Doc& d, const MatteSource& src) {
  if (src.drawn && !src.drawn->letters.empty())
    return (int)src.drawn->letters.size();
  return std::max(1, doc_members(d, src.layer));
}

std::vector<mat4f> matte_source_places(Doc& d, const MatteSource& src,
                                       double now) {
  const int n = matte_source_count(d, src);
  const bool staggered = doc_staggered(d, src.layer, now);
  const mat4f base = mat4f(doc_place(d, src.layer, now));
  std::vector<mat4f> out;
  out.reserve((size_t)n);
  for (int c = 0; c < n; ++c)
    out.push_back((c || staggered)
                      ? mat4f(doc_place(d, src.layer, now, 0, c, staggered))
                      : base);
  return out;
}

int add_matte_source(Doc& d, Stage& s, const MatteSource& src, bool luma,
                     double now, int id) {
  const std::vector<mat4f> places = matte_source_places(d, src, now);
  if (src.drawn && !src.drawn->letters.empty()) {
    const float mode = src.drawn->lettersDown ? 2.f : 1.f;
    for (size_t c = 0; c < places.size() && c < src.drawn->letters.size(); ++c) {
      id = matte(s, src.sheet, {places[c]}, src.tex, luma, 1.f, id);
      if (id < 0 || s.renderables.empty()) break;
      const filament::math::float2 cut = src.drawn->letters[c];
      stage_entity_for_each_material(
          s, s.renderables.back().thing, [&](MaterialInstance* mi) {
            if (stage_mi_has_param(mi, "window"))
              stage_param_float4(mi, "window",
                                 filament::math::float4{cut.x, cut.y, mode, 0.f});
          });
    }
    return id;
  }
  return matte(s, src.sheet, places, src.tex, luma, 1.f, id);
}

std::string matte_entry_key(Doc& d, const DocClipSpec& spec,
                            const std::vector<MatteSource>& sources) {
  std::string key = spec.matteMode + "|" + std::to_string(spec.invert) + "|" +
                    std::to_string(spec.feather);
  for (const MatteSource& src : sources) {
    const size_t letters = src.drawn ? src.drawn->letters.size() : 0;
    key += "|" + std::to_string(src.layer) + ":" +
           std::to_string(reinterpret_cast<uintptr_t>(src.sheet)) + ":" +
           std::to_string(reinterpret_cast<uintptr_t>(src.tex)) + ":" +
           std::to_string(matte_source_count(d, src)) + ":" +
           std::to_string(letters);
  }
  return key;
}

bool sync_matte_slot(Doc& d, Stage& s, DocOnStage::CutSlot& slot,
                     const ResolvedMatteEntry& entry, double now) {
  const bool luma = entry.spec.matteMode == "luma";
  if (slot.from != entry.spec.by || slot.how != entry.key || slot.matte < 0) {
    if (slot.matte >= 0) drop_matte_shapes(s, slot.matte);
    int id = slot.matte;
    for (const MatteSource& src : entry.sources)
      id = add_matte_source(d, s, src, luma, now, id);
    slot = {id, entry.spec.by, entry.sources[0].drawn, entry.sources[0].tex, entry.key};
    return true;
  }
  if (slot.matte < (int)s.mattes.size() && s.mattes[(size_t)slot.matte].scene) {
    Scene* sc = s.mattes[(size_t)slot.matte].scene;
    std::vector<mat4f> allPlaces;
    for (const MatteSource& src : entry.sources) {
      auto p = matte_source_places(d, src, now);
      allPlaces.insert(allPlaces.end(), p.begin(), p.end());
    }
    size_t k = 0;
    for (Stage::Renderable& r : s.renderables) {
      if (!r.matte || !stage_scene_has(sc, r.thing) || k >= allPlaces.size()) continue;
      r.place = allPlaces[k++];
      doc_set_entity_transform(s, r.thing, r.place);
    }
  }
  return false;
}

void bind_cut_slots(Stage& s, MaterialInstance* mi,
                    const std::vector<DocOnStage::CutSlot>& slots,
                    const std::vector<ResolvedMatteEntry>& entries) {
  if (!mi) return;
  for (size_t i = 0; i < slots.size() && i < entries.size(); ++i)
    if (slots[i].matte >= 0)
      matted(s, mi, slots[i].matte, entries[i].spec.invert < 0.5,
             (float)entries[i].spec.feather);
}

void clear_layer_matting(Doc& d, Stage& s, DocShownLayer& t, DocOnStage::Cut& cut,
                         MaterialInstance* own,
                         const std::vector<DocOnStage::CutSlot>& slots) {
  if (!cut.look && slots.empty()) return;
  if (t.solid) {
    doc_material_instances(s, t, [&](MaterialInstance* mi) {
      unmatte(s, mi, true);
    });
  }
  unmatte(s, cut.look, cut.look == own && own);
  for_copy_mis(d, t, [&](MaterialInstance* mi) { unmatte(s, mi, true); });
  for (const DocOnStage::CutSlot& sl : slots) {
    if (sl.matte >= 0) {
      drop_matte_shapes(s, sl.matte);
      release_matte(s, sl.matte);
    }
  }
  cut = DocOnStage::Cut{};
}

void apply_layer_matting(Doc& d, Stage& s, DocShownLayer& t, DocOnStage::Cut& cut,
                         MaterialInstance* base, MaterialInstance* own,
                         const std::vector<DocOnStage::CutSlot>& slots,
                         const std::vector<ResolvedMatteEntry>& entries) {
  if (own && cut.look != own) {
    unmatte(s, cut.look, false);
    unmatte(s, base, base && base != own);
    unmatte(s, t.drawn ? t.drawn->edgeLook : nullptr, own != base);
    if (own != base)
      for_copy_mis(d, t, [&](MaterialInstance* mi) { unmatte(s, mi, true); });
    bind_cut_slots(s, own, slots, entries);
    if (own == base && t.drawn && t.drawn->edgeLook)
      bind_cut_slots(s, t.drawn->edgeLook, slots, entries);
    cut.look = own;
  } else if (t.solid && !own) {
    MaterialInstance* first = nullptr;
    doc_material_instances(s, t, [&](MaterialInstance* mi) {
      if (!first) first = mi;
    });
    if (cut.look != first) {
      doc_material_instances(s, t, [&](MaterialInstance* mi) {
        unmatte(s, mi, true);
      });
      doc_material_instances(s, t, [&](MaterialInstance* mi) {
        bind_cut_slots(s, mi, slots, entries);
      });
      cut.look = first;
    }
  }
  if (!own || own != base) return;
  for_copy_mis(d, t, [&](MaterialInstance* mi) {
    for (size_t i = 0; i < slots.size() && i < entries.size(); ++i) {
      if (slots[i].matte < 0) continue;
      const bool has = std::any_of(
          s.cuts.begin(), s.cuts.end(), [&](const Stage::Cut& c) {
            return c.look == mi && c.matte == slots[i].matte;
          });
      if (!has) {
        matted(s, mi, slots[i].matte, entries[i].spec.invert < 0.5,
               (float)entries[i].spec.feather);
      }
    }
  });
}

bool layer_matted(Doc& d, int layer, DocShownLayer& t,
                  const std::vector<DocClipSpec>& specs,
                  const std::vector<int>& lie, double now) {
  Stage& s = *d.stage;
  MaterialInstance* const base = t.video ? t.video->look : t.drawn ? t.drawn->look : t.look;
  const auto fx = d.effects.layerFx.find(layer);
  MaterialInstance* const own =
      fx != d.effects.layerFx.end() && fx->second.look && !fx->second.solid ? fx->second.look
                                                                            : base;
  const bool canMatte = t.drawn || t.video || t.look || t.solid || own;
  std::vector<ResolvedMatteEntry> entries;
  if (canMatte) {
    for (const DocClipSpec& spec : specs) {
      if (!spec.active || entries.size() >= 3) continue;
      auto sources = collect_matte_sources(d, s, spec.by, lie);
      if (sources.empty()) continue;
      std::string key = matte_entry_key(d, spec, sources);
      entries.push_back({spec, std::move(sources), std::move(key)});
    }
  }
  DocOnStage::Cut& cut = d.on_stage.cuts[layer];
  std::vector<DocOnStage::CutSlot> slots;
  if (cut.matte >= 0 || cut.from > 0)
    slots.push_back({cut.matte, cut.from, cut.by, cut.tex, cut.how});
  for (const DocOnStage::CutSlot& ex : cut.extra) slots.push_back(ex);

  if (entries.empty()) {
    clear_layer_matting(d, s, t, cut, own, slots);
    return false;
  }

  bool changed = slots.size() != entries.size();
  while (slots.size() > entries.size()) {
    const int id = slots.back().matte;
    if (id >= 0) {
      drop_matte_shapes(s, id);
      release_matte(s, id);
    }
    slots.pop_back();
  }
  if (slots.size() < entries.size()) slots.resize(entries.size());
  for (size_t i = 0; i < entries.size(); ++i)
    changed = sync_matte_slot(d, s, slots[i], entries[i], now) || changed;

  if (changed) {
    if (t.solid && cut.look) {
      doc_material_instances(s, t, [&](MaterialInstance* mi) {
        unmatte(s, mi, true);
      });
    }
    unmatte(s, cut.look, cut.look == base || cut.look == own);
    if (t.drawn && t.drawn->edgeLook) unmatte(s, t.drawn->edgeLook, true);
    for_copy_mis(d, t, [&](MaterialInstance* mi) { unmatte(s, mi, true); });
    cut.look = nullptr;
  }
  cut.matte = slots[0].matte;
  cut.from = slots[0].from;
  cut.by = slots[0].by;
  cut.tex = slots[0].tex;
  cut.how = slots[0].how;
  cut.extra.assign(slots.begin() + 1, slots.end());
  apply_layer_matting(d, s, t, cut, base, own, slots, entries);
  return true;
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
  if (doc_is_group(d, layer) && !doc_holds_fx(d, layer)) return;
  const auto specs = t.in ? doc_resolve_clips(d, layer, tops, beforeOf, now)
                          : std::vector<DocClipSpec>{};
  const bool isMaskSelf = !specs.empty() && specs.front().isMaskSelf;
  if (isMaskSelf) {
    if (MaterialInstance* look = t.video ? t.video->look : t.drawn ? t.drawn->look : nullptr)
      stage_param_float(look, "opacity", 0.f);
    if (t.drawn && t.drawn->edgeLook) stage_param_float(t.drawn->edgeLook, "opacity", 0.f);
    if (const auto fx = d.effects.layerFx.find(layer);
        fx != d.effects.layerFx.end() && fx->second.look)
      stage_param_float(fx->second.look, "opacity", 0.f);
    for_copy_mis(d, t, [](MaterialInstance* mi) { stage_param_float(mi, "opacity", 0.f); });
  }
  const bool shaped = layer_matted(d, layer, t, specs, lie, now);
  double box[4] = {0, 0, 0, 0}, crop[4] = {0, 0, 0, 0};
  // An active clip whose matte source currently has zero geometry (e.g. empty ""
  // text before typewriter starts) clips to an empty box when not inverted so
  // the clipped layer never pops full-screen on 0-char frames.
  bool emptyMask = false;
  int fallbackBy = 0;
  for (const DocClipSpec& spec : specs) {
    if (!spec.active) continue;
    if (!fallbackBy) fallbackBy = spec.by;
    if (spec.invert < 0.5) {
      const auto bit = d.on_stage.shown.find(spec.by);
      if (bit != d.on_stage.shown.end() && bit->second.in && !bit->second.drawn &&
          !bit->second.video && !bit->second.solid && !bit->second.shape &&
          !doc_is_group(d, spec.by))
        emptyMask = true;
    }
  }
  const bool scissored =
      emptyMask || (fallbackBy > 0 && !shaped && doc_covers(d, fallbackBy, now, box));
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
