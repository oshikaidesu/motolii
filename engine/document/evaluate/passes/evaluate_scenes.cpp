// Render-run partitioning, scene assignment, blend ordering, and post-process overlay routing.
#include "document/evaluate/passes/evaluate_scenes.h"

#include <utils/Entity.h>

#include <algorithm>
#include <cstddef>
#include <cstdint>
#include <string>
#include <utility>
#include <vector>

#include "document/document.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/passes/evaluate_lights.h"
#include "document/evaluate/material.h"
#include "document/evaluate/moment_fx.h"
#include "document/evaluate/value_at.h"
#include "stage/layer_effects/layer_fx.h"
#include "stage/render/render_stage.h"

namespace motolii {

using filament::MaterialInstance;
using filament::Scene;

namespace {

int run_of_layer(const Evaluation& ev, int layer) {
  for (size_t i = 0; i < ev.lies.size(); ++i)
    if (ev.lies[i].layer == layer) return ev.runOf[i];
  return -1;
}

uint16_t blend_order_for(size_t i, uint16_t stride) {
  return (uint16_t)std::min<size_t>(32767, i * (size_t)stride);
}

template <class Fn>
void for_fx_renderables(const Stage& s, const ThingFx& fx, Fn&& fn) {
  for (const Stage::Renderable& made : s.renderables)
    if (made.of == fx.sheet || (fx.solid && made.of == fx.solid)) fn(made.thing);
}

// All non-normal blend modes evaluate in sRGB via blend_way.glsl (`blendWay` uniform).
ThingFx& layer_fx_built(Doc& d, int layer, bool shows) {
  ThingFx& fx = d.effects.layerFx[layer];
  return thing_fx_built(*d.stage, fx, "",
                        !shows && doc_layer_stands(d, layer, fx), shows);
}

Scene* scene_holding(const Evaluation& evaluation, int layer) {
  Doc& d = evaluation.d;
  for (int up = (int)doc_number(d, layer, "parent", 0, 0), n = 0;
       up > 0 && n < 64; up = (int)doc_number(d, up, "parent", 0, 0), ++n) {
    if (doc_holds_fx(d, up) && run_of_layer(evaluation, up) >= 0)
      return stage_view_get_scene(layer_fx_built(d, up, false).view);
  }
  return evaluation.s.scene;
}

void layer_ordered(Stage& s, DocShownLayer& t, int run, size_t i, bool solid,
                   uint16_t stride) {
  // Channel 0 is reserved exclusively for the stage backdrop (`d.look.backdrop`).
  if (const int channel = std::min(run + 1, 7); channel != t.channel) {
    doc_entities(s, t, [&](utils::Entity e) {
      stage_entity_set_channel(s, e, (uint8_t)channel);
    });
    t.channel = channel;
  }
  // Sync depth test/write and global blend order on initial placement or 2D<->3D toggle.
  if (t.run < 0 || t.wasSolid != solid) {
    doc_material_instances(s, t, [solid](MaterialInstance* look) {
      // Preserve depthWrite=false on transparent/fade glTF primitives (glTF 2.0 alphaMode BLEND).
      stage_mi_set_depth(look, solid && !stage_mi_is_transparent(look), solid);
    });
    if (solid)
      doc_entities(s, t, [&](utils::Entity e) {
        size_t part = 0;
        stage_entity_for_each_material(s, e, [&](MaterialInstance*) {
          stage_entity_set_global_blend_order(s, e, part++, false);
        });
      });
    t.wasSolid = solid;
  }
  if ((t.lies != (int)i || t.run < 0 || t.blendStride != stride) && !solid) {
    const uint16_t order = blend_order_for(i, stride);
    doc_entities(s, t, [&](utils::Entity e) {
      size_t part = 0;
      stage_entity_for_each_material(s, e, [&](MaterialInstance*) {
        stage_entity_set_blend_order(s, e, part, order);
        stage_entity_set_global_blend_order(s, e, part++, true);
      });
    });
  }
  t.run = run, t.lies = (int)i, t.blendStride = stride;
}

void fx_sheet_laid(Doc& d, int layer, Scene* above, int run, size_t i,
                   bool solid, uint16_t stride) {
  Stage& s = *d.stage;
  ThingFx& fx = d.effects.layerFx[layer];
  thing_fx_into(s, fx, above);
  const bool stood = fx.world, deep = stood && solid;
  if (stood) stage_mi_set_depth(fx.look, deep, deep);
  const uint16_t order = blend_order_for(i, stride);
  const uint8_t ch = (uint8_t)std::min(run + 1, 7);
  for_fx_renderables(s, fx, [&](utils::Entity ent) {
    // Screen-corner vertices are never culled.
    stage_entity_set_culling(s, ent, false);
    stage_entity_set_channel(s, ent, ch);
    stage_entity_set_blend_order(s, ent, 0, order);
    stage_entity_set_global_blend_order(s, ent, 0, !deep);
  });
}

void layer_into_scene(const Evaluation& evaluation, size_t i) {
  Doc& d = evaluation.d;
  Stage& s = evaluation.s;
  const EvaluatedLayer& lie = evaluation.lies[i];
  const int layer = lie.layer, run = evaluation.runOf[i];
  DocShownLayer& t = *lie.shown;
  const bool own = doc_own_fx(d, layer);
  // A solid that shows its own image stays in `above` and is also filmed by its FX view.
  const bool shows = own && doc_layer_shows(d, layer, d.effects.layerFx[layer]);
  Scene* const above = scene_holding(evaluation, layer);
  Scene* into = own ? stage_view_get_scene(layer_fx_built(d, layer, shows).view) : above;
  if (shows) {
    if (doc_number(d, layer, "use_scene_lights", d.stage->now, 1.0) >= 0.5)
      doc_copy_stage_lights(s, into);
    doc_entities(s, t, [film = into](utils::Entity e) { stage_scene_add(film, e); });
    into = above;
  }
  if (Scene* const was = t.scene ? t.scene : s.scene; was != into) {
    if (t.in)
      doc_entities(s, t, [&](utils::Entity e) {
        stage_scene_remove(was, e);
        stage_scene_add(into, e);
      });
    t.scene = into;
  }
  // Keep self depth-testing on for 3D solids/extruded layers inside offscreen FX scenes.
  const bool selfSolid =
      lie.solid || (own && !shows && (t.solid || t.shape || lie.open));
  const uint16_t stride = d.on_stage.blendStride;
  layer_ordered(s, t, run, i, selfSolid, stride);
  if (own) fx_sheet_laid(d, layer, above, run, i, lie.solid, stride);
  // Route foreground layers with `post_process == 0` into the post-process-free
  // overlay view (`0x04`). Layers beneath a 3D run stay in the main view for
  // ordering, but keep toneKeep compensation so `post_process == 0` is honored.
  if (above != s.scene) return;
  t.used.insert("post_process");
  const bool behindWorld = evaluation.base == 1 && run == 0;
  const bool wantPost =
      doc_number(d, layer, "post_process", d.stage->now, t.space == 2 ? 0.0 : 1.0) > 0.5;
  const bool useOverlay = !behindWorld && !wantPost;
  const auto setLayerOverlay = [&](utils::Entity ent, bool isOverlay) {
    if (isOverlay)
      stage_entity_set_layer_mask(s, ent, 0xFF, 0x04);
    else if (stage_entity_layer_mask(s, ent) == 0x04)
      stage_entity_set_layer_mask(s, ent, 0xFF, 0x01);
  };
  if (useOverlay) s.hasOverlay = true;
  if (own && !shows) {
    ThingFx& fx = d.effects.layerFx[layer];
    for_fx_renderables(s, fx, [&](utils::Entity ent) { setLayerOverlay(ent, useOverlay); });
    if (stage_mi_has_param(fx.look, "toneKeep")) {
      if (useOverlay)
        stage_param_float(fx.look, "toneKeep", 0.f);
      else if (behindWorld && !wantPost)
        stage_param_float(fx.look, "toneKeep", s.toneKeep);
    }
  } else {
    doc_entities(s, t, [&](utils::Entity ent) { setLayerOverlay(ent, useOverlay); });
    if (useOverlay) {
      doc_material_instances(s, t, [](MaterialInstance* mi) {
        if (stage_mi_has_param(mi, "toneKeep")) stage_param_float(mi, "toneKeep", 0.f);
      });
    } else if (behindWorld && !wantPost) {
      doc_material_instances(s, t, [&](MaterialInstance* mi) {
        if (stage_mi_has_param(mi, "toneKeep")) stage_param_float(mi, "toneKeep", s.toneKeep);
      });
    }
  }
}

}  // namespace

// Partition active drawn layers into alternating flat (0) and depth-sorted (1) channel runs.
void evaluate_runs(Evaluation& evaluation) {
  const std::vector<EvaluatedLayer>& lies = evaluation.lies;
  std::vector<int>&runOf = evaluation.runOf, &sorts = evaluation.sorts;
  runOf.assign(lies.size(), -1);
  for (size_t i = 0; i < lies.size(); ++i) {
    const EvaluatedLayer& lie = lies[i];
    if (!lie.on || lie.shown->camera || lie.shown->environment || !lie.shown->light.isNull())
      continue;
    // Screen-space FX sheets do not test/write 3D depth; keep them in a flat run (sort 0).
    bool screenSpaceFx = false;
    if (lie.solid && doc_own_fx(evaluation.d, lie.layer)) {
      ThingFx& fx = evaluation.d.effects.layerFx[lie.layer];
      screenSpaceFx = !doc_layer_shows(evaluation.d, lie.layer, fx) &&
                      !doc_layer_stands(evaluation.d, lie.layer, fx);
    }
    const int sort = (lie.solid && !screenSpaceFx) ? 1 : 0;
    if (sorts.empty() || sorts.back() != sort) sorts.push_back(sort);
    runOf[i] = (int)sorts.size() - 1;
  }
  evaluation.base = sorts.size() > 1 && sorts[0] == 0 && sorts[1] == 1 ? 1 : 0;
}

void evaluate_scenes(const Evaluation& evaluation) {
  evaluation.s.hasOverlay = false;
  evaluation.d.on_stage.blendStride = (uint16_t)std::max<size_t>(
      1, std::min<size_t>(128, 32767 / std::max<size_t>(1, evaluation.lies.size())));
  for (size_t i = 0; i < evaluation.lies.size(); ++i)
    if (evaluation.runOf[i] >= 0) layer_into_scene(evaluation, i);
}

void evaluate_effects_released(const Evaluation& evaluation) {
  Doc& d = evaluation.d;
  Stage& s = evaluation.s;
  for (auto e = d.effects.layerFx.begin(); e != d.effects.layerFx.end();) {
    if (run_of_layer(evaluation, e->first) < 0 || !doc_own_fx(d, e->first)) {
      // Detach all layers and nested FX sheets before Filament destroys the FX scene.
      Scene* const gone = stage_view_get_scene(e->second.view);
      for (auto& [layer, t] : d.on_stage.shown)
        if (gone && t.scene == gone) {
          if (t.in)
            doc_entities(s, t, [&](utils::Entity x) { stage_scene_remove(gone, x); });
          t.scene = nullptr, t.in = false;
        }
      for (auto& [layer, other] : d.effects.layerFx)
        if (gone && other.in == gone) thing_fx_into(s, other, s.scene);
      thing_fx_off(s, e->second), e = d.effects.layerFx.erase(e);
    } else {
      ++e;
    }
  }
}

void evaluate_layers_read(const Evaluation& evaluation,
                          bool includeBlendReads) {
  std::vector<std::pair<int, DocShownLayer*>> laid;
  for (size_t i = 0; i < evaluation.lies.size(); ++i)
    if (evaluation.runOf[i] >= 0)
      laid.emplace_back(evaluation.lies[i].layer, evaluation.lies[i].shown);
  doc_layers_read(evaluation.d, laid, includeBlendReads);
}

}  // namespace motolii
