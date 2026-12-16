// Stage layer lifecycle: tearing down stale layers, building new ones, and doc teardown.
#include "document/match/match_layers.h"

#include <utils/Entity.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <filesystem>
#include <map>
#include <string>
#include <vector>

#include "document/core_bridge.h"
#include "document/document.h"
#include "document/evaluate/fx_list.h"
#include "document/evaluate/material.h"
#include "document/kinds.h"
#include "document/marks.h"
#include "document/match.h"
#include "document/match/match_image.h"
#include "document/match/match_light.h"
#include "document/match/match_look.h"
#include "document/match/match_models.h"
#include "document/match/match_shape.h"
#include "document/match/match_text.h"
#include "document/match/match_video.h"
#include "document/match/rebuild.h"
#include "media/video/video_layer.h"
#include "stage/canvas/canvas_flat.h"
#include "stage/layer_effects/layer_fx.h"
#include "stage/render/gltf_model.h"
#include "stage/render/render_layers.h"
#include "stage/render/render_stage.h"

namespace motolii {

namespace {

void drop_matte_cut(Doc& d, Stage& s, int cutLayer, const auto& cut,
                    bool unmatteOwner) {
  if (cut.look) {
    if (unmatteOwner) {
      if (const auto owner = d.on_stage.shown.find(cutLayer);
          owner != d.on_stage.shown.end()) {
        doc_material_instances(s, owner->second,
                               [&](filament::MaterialInstance* mi) {
                                 if (mi == cut.look ||
                                     (owner->second.drawn &&
                                      mi == owner->second.drawn->edgeLook))
                                   unmatte_look(s, mi);
                               });
      }
    }
    // Unbind matte0..3 on surviving layerFx.look before release_matte frees its texture.
    if (const auto fx = d.effects.layerFx.find(cutLayer);
        fx != d.effects.layerFx.end() && fx->second.look == cut.look &&
        fx->second.look)
      unmatte_look(s, fx->second.look);
    std::erase_if(
        s.cuts, [look = cut.look](const Stage::Cut& c) { return c.look == look; });
  }
  auto dropSlot = [&](int matteIdx) {
    if (matteIdx < 0) return;
    if ((size_t)matteIdx < s.mattes.size()) {
      if (filament::Scene* sc = s.mattes[(size_t)matteIdx].scene)
        doc_unshape(s, [sc](const Stage::Renderable& made) {
          return stage_scene_has(sc, made.thing);
        });
    }
    release_matte(s, matteIdx);
  };
  dropSlot(cut.matte);
  for (const DocOnStage::CutSlot& extra : cut.extra) dropSlot(extra.matte);
}

bool cut_uses_layer(const DocOnStage::Cut& cut, int layer) {
  if (cut.from == layer) return true;
  for (const DocOnStage::CutSlot& extra : cut.extra)
    if (extra.from == layer) return true;
  return false;
}

void take_layer_off(Doc& d, Stage& s,
                    std::map<int, DocShownLayer>::iterator it) {
  const int layer = it->first;
  DocShownLayer& shown = it->second;
  doc_material_instances(s, shown, [&](filament::MaterialInstance* look) {
    if (!look) return;
    std::erase_if(s.cuts, [look](const Stage::Cut& c) { return c.look == look; });
    std::erase_if(s.scissors,
                  [look](const Stage::Scissor& sc) { return sc.look == look; });
  });
  if (const auto cut = d.on_stage.cuts.find(layer);
      cut != d.on_stage.cuts.end()) {
    drop_matte_cut(d, s, layer, cut->second, false);
    d.on_stage.cuts.erase(cut);
  }
  for (auto cit = d.on_stage.cuts.begin(); cit != d.on_stage.cuts.end();) {
    if (!cut_uses_layer(cit->second, layer)) {
      ++cit;
      continue;
    }
    drop_matte_cut(d, s, cit->first, cit->second, true);
    cit = d.on_stage.cuts.erase(cit);
  }
  // Detach from non-main scenes first; removal below only touches s.scene.
  if (shown.scene && shown.scene != s.scene)
    doc_entities(s, shown,
                 [&](utils::Entity e) { stage_scene_remove(shown.scene, e); });
  if (const auto fxIt = d.effects.layerFx.find(layer);
      fxIt != d.effects.layerFx.end() && fxIt->second.view) {
    if (filament::Scene* fxScene = stage_view_get_scene(fxIt->second.view);
        fxScene && fxScene != shown.scene)
      doc_entities(s, shown,
                   [&](utils::Entity e) { stage_scene_remove(fxScene, e); });
  }
  if (const Mesh* m = shown.video   ? shown.video->sheet
                      : shown.drawn ? shown.drawn->sheet
                                    : shown.shape) {
    doc_copy_looks_off(d, m,
                       shown.video   ? shown.video->look
                       : shown.drawn ? shown.drawn->look
                                     : shown.look);
    doc_unshape(s, [m](const Stage::Renderable& made) { return made.of == m; });
  }
  if (shown.video) video_off(s, shown.video);
  if (shown.drawn) canvas_off(s, shown.drawn);
  for (const auto& deep : shown.deep) canvas_off(s, deep.sheet);
  if (shown.solid) solid_off(s, shown.solid);
  if (!shown.light.isNull()) {
    stage_scene_remove(s.scene, shown.light);
    for (const auto& [fxLayer, fx] : d.effects.layerFx)
      if (filament::Scene* fxScene = stage_view_get_scene(fx.view))
        stage_scene_remove(fxScene, shown.light);
    stage_entity_destroy_full(s, shown.light);
  }
  points_fx_free(shown.pointsFx);
  if (shown.shape) {
    // Restore `look` on primitives holding splatPlain/sketchPaints so take_off frees look once.
    if (shown.look && (shown.splatDone || !shown.sketchPaints.empty())) {
      for (const Stage::Renderable& r : s.renderables) {
        if (r.of != shown.shape) continue;
        size_t part = 0;
        stage_entity_for_each_material(
            s, r.thing, [&](filament::MaterialInstance*) {
              if ((part == 0 && shown.splatDone) ||
                  (part > 0 && !shown.sketchPaints.empty()))
                stage_entity_set_material_at(s, r.thing, part, shown.look);
              ++part;
            });
      }
    }
    s.playing.erase(shown.shape);
    take_off(s, shown.shape);
    delete shown.shape;
    shown.shape = nullptr, shown.look = nullptr;
  }
  for (Canvas2D* pic : shown.sketchPics)
    if (pic) canvas_off(s, pic);
  shown.sketchPics.clear();
  for (SketchPaint& paint : shown.sketchPaints) {
    for (filament::MaterialInstance* mi : paint.looks)
      stage_destroy_material_instance(s, mi);
    paint.looks.clear();
    if (paint.material)
      stage_destroy_material(s, paint.material), paint.material = nullptr;
  }
  shown.sketchPaints.clear();
  if (shown.splatPlain) {
    stage_destroy_material_instance(s, shown.splatPlain);
    shown.splatPlain = nullptr;
  }
}

bool shape_morph_base(Doc& d, int layer, double now, std::string& out) {
  const DocSample s = doc_sample(d, layer, "shape", EvalCtx{now}, 0.0);
  if (s.is_word && s.blending() && s.how != Transition::Step) {
    out = s.a_word;
    return true;
  }
  return false;
}

std::string build_refusal_error(const LayerBuild& build) {
  return build.why + ": the " + build.kind + " " +
         std::filesystem::path(build.file + build.shape)
             .filename()
             .generic_string() +
         " could not be made";
}

void layer_words(LayerBuild& build) {
  Doc& d = build.d;
  const int layer = build.layer;
  build.kind = build.word("kind");
  build.file = doc_resolve_file(d, build.word("file"));
  // Morphing `shape` builds the base mesh from `a_word` and morphs toward `b_word` per frame.
  if (shape_morph_base(d, layer, doc_stage_now(d), build.shape)) {
    if (d.build_track.deps && d.build_track.pause == 0)
      d.build_track.deps->words["shape"] = build.shape;
  } else {
    build.shape = build.word("shape");
  }
  const std::string ext =
      std::filesystem::path(build.file).extension().generic_string();
  build.traits = core::layer_traits_for(build.kind, build.shape, ext);
  if (!build.traits.hasBlend) return;
  build.laid = build.word("blend");
  // All non-normal blend modes run in sRGB shader space (blend_way.glsl / DawnCompositor),
  // so layers never need a Filament material rebuild when `blend` changes.
  build.lay = nullptr;
  if (d.build_track.deps) d.build_track.deps->words.erase("blend");
}

void build_camera(LayerBuild& build) { build.made.camera = true; }
void build_environment(LayerBuild& build) { build.made.environment = true; }

using LayerBuilderFn = void (*)(LayerBuild&);

constexpr std::array<LayerBuilderFn,
                     static_cast<size_t>(core::LayerKind::Count)>
    kLayerBuilders = {
        nullptr,            // Unknown
        &match_video,       // Video
        &match_image,       // Image
        &match_text,        // Text
        &match_model,       // Solid
        &match_shape,       // Shape
        &build_camera,      // Camera
        &match_light,       // Light
        &build_environment, // Environment
        nullptr,            // Stage
};

void build_by_kind(LayerBuild& build) {
  const auto idx = static_cast<size_t>(build.traits.kind);
  const LayerBuilderFn fn =
      idx < kLayerBuilders.size() ? kLayerBuilders[idx] : nullptr;
  if (!fn) {
    build.why = std::string("its kind is one of: ") + doc_kinds;
    return;
  }
  std::error_code fileEc;
  if (build.traits.requiresFileIfNoShape && build.shape.empty() &&
      !std::filesystem::is_regular_file(build.file, fileEc)) {
    build.why = "there is no such file";
    return;
  }
  fn(build);
}

bool layer_made(Rebuild& rebuild, LayerBuild& build) {
  const DocShownLayer& made = build.made;
  // Keep cel layers at an empty/cross frame so later drawings still appear.
  if (made.celMove && !made.drawn) {
    if (made.cel >= 0) {
      build.d.error = build.why + ": the picture " +
                      std::filesystem::path(build.file)
                          .filename()
                          .generic_string();
      rebuild.all = false;
    }
  } else if (build.traits.kind == core::LayerKind::Text && build.why.empty() &&
             !made.drawn &&
             (made.wordsMove ||
              doc_core_prop(build.d, build.layer, "text") != nullptr)) {
    // Explicit/scripted empty text stays alive on stage until non-empty.
  } else if (!made.video && !made.drawn && !made.solid && !made.shape &&
             !made.camera && !made.environment && made.light.isNull()) {
    if (build.why == "there is no such file") {
      if (build.d.opening) {
        build.d.missing_files[build.layer] = build.file;
      } else if (auto it = build.d.missing_files.find(build.layer);
                 it != build.d.missing_files.end() && it->second == build.file) {
        return false;
      }
    }
    build.d.error = build_refusal_error(build);
    rebuild.all = false;
    return false;
  }
  build.d.missing_files.erase(build.layer);
  return true;
}

void layer_shadows(LayerBuild& build) {
  DocShownLayer& placed = build.d.on_stage.shown[build.layer];
  if ((!placed.solid && !placed.shape) || placed.grains) return;
  const std::string shading = build.word("shading");
  const bool cast = shading != "shadow_catcher" && shading != "holdout";
  const bool recv = shading != "holdout";
  const int group =
      std::clamp((int)std::lround(build.number("light_group", 0)), 0, 7);
  doc_entities(build.s, placed, [&](utils::Entity e) {
    stage_entity_set_shadows(build.s, e, cast, recv);
    stage_entity_set_contact_shadows(build.s, e, recv);
    for (unsigned ch = 1; ch <= 7; ++ch)
      stage_entity_set_light_channel(build.s, e, ch, (int)ch == group);
  });
}

void build_layer(Rebuild& rebuild, int layer, const std::string& of) {
  LayerBuild build{rebuild.d, rebuild.s, layer, DocShownLayer{of}};
  {
    DocBuildTrackScope track(rebuild.d.build_track, layer, &build.made.deps,
                             &build.made.used);
    layer_words(build);
    // Canonical stage units at z=0 (45mm lens at z=6 -> height 3.2) avoid camera-zoom baking.
    constexpr double kStageUnitHigh = 2.0 * 6.0 * (12.0 / 45.0);
    build.up = {0.0, 2.0 / kStageUnitHigh, 0.0, 1.0};
    build.units = std::max(1.0, doc_comp_high(build.d)) / kStageUnitHigh;
    if (build.traits.canFill) match_fill(build);
    if (build.traits.canStroke) match_stroke(build);
    if (build.traits.canFlatLook)
      match_flat_look(build);
    else if (build.traits.canSolidFx)
      build.fxOk =
          doc_fx(build.d, build.layer, build.s.now, true, build.fx, build.why);
    else
      build.fxOk = true;
    if (!build.fxOk && doc_fx_files(doc_fx_steps(build.d, layer))) {
      build.d.error = build_refusal_error(build);
      rebuild.all = false;
      return;
    }
    build.made.units = build.units;
    if (build.traits.hasSpace) {
      const std::string space = build.word("space");
      build.made.space = space == "2d"   ? 2
                         : space == "3d" ? 3
                         : space == "2.5d"
                             ? 25
                             : (build.traits.defaultSpace3D ? 3 : 25);
    }
    build_by_kind(build);
  }
  if (!layer_made(rebuild, build)) return;
  rebuild.d.on_stage.shown[layer] = std::move(build.made);
  DocShownLayer& placed = rebuild.d.on_stage.shown[layer];
  DocBuildTrackScope track(rebuild.d.build_track, layer, &placed.deps,
                           &placed.used);
  layer_shadows(build);
}

}  // namespace

bool doc_deps_stale(Doc& d, int layer, const DocShownLayer& shown, double now) {
  if (shown.drawn) {
    if (doc_extruded(d, layer, now) != shown.drawn->fx.thick) return true;
    if ((doc_bevel(d, layer, now) > 0) != shown.drawn->fx.bevel) return true;
  }
  for (const auto& [name, was] : shown.deps.nums)
    if (std::fabs(doc_number(d, layer, name.c_str(), now, was) - was) > 1e-9)
      return true;
  for (const auto& [name, was] : shown.deps.words) {
    if (name == "shape") {
      std::string base;
      if (!shape_morph_base(d, layer, now, base))
        base = doc_word_at(d, layer, "shape", now);
      if (base != was) return true;
      continue;
    }
    if (doc_word_at(d, layer, name.c_str(), now) != was) return true;
  }
  return false;
}

void match_tear_down_changed(Rebuild& rebuild) {
  Doc& d = rebuild.d;
  Stage& s = rebuild.s;
  const double now = doc_stage_now(d);
  for (auto it = d.on_stage.shown.begin(); it != d.on_stage.shown.end();) {
    const auto still = rebuild.told.find(it->first);
    if (still != rebuild.told.end() && still->second == it->second.of &&
        !doc_deps_stale(d, it->first, it->second, now) &&
        !(it->second.drawn && it->second.drawn->outgrown)) {
      ++it;
      continue;
    }
    take_layer_off(d, s, it);
    it = d.on_stage.shown.erase(it);
  }
}

void match_build_layers(Rebuild& rebuild) {
  Doc& d = rebuild.d;
  // Pre-warm GStreamer probes in parallel before opening pipelines sequentially.
  std::vector<std::string> video_files;
  for (const auto& [layer, of] : rebuild.told) {
    if (d.on_stage.shown.count(layer) || doc_word(d, layer, "kind") != "video")
      continue;
    const std::string moshed = doc_mosh(d, layer);
    const std::string file =
        moshed.empty() ? doc_resolve_file(d, doc_word(d, layer, "file"))
                       : moshed;
    if (!file.empty()) video_files.push_back(file);
  }
  if (video_files.size() >= 2) video_prewarm_probes(video_files);
  for (auto it = d.missing_files.begin(); it != d.missing_files.end();)
    it = rebuild.told.count(it->first) ? std::next(it)
                                       : d.missing_files.erase(it);
  for (const auto& [layer, of] : rebuild.told)
    if (!d.on_stage.shown.count(layer)) build_layer(rebuild, layer, of);
}

void doc_teardown(Doc& d) {
  if (!d.stage || !d.stage->engine) return;
  Stage& s = *d.stage;
  s.aim.clear(), s.before.clear(), s.after.clear(), s.once.clear();
  s.over = nullptr, s.vizOver = nullptr, s.vizLastly = nullptr;
  s.dawnCompose = nullptr, s.dawnOverlay = nullptr;
  // Remove layers while layerFx scenes remain alive so take_layer_off can detach entities.
  for (auto it = d.on_stage.shown.begin(); it != d.on_stage.shown.end();) {
    take_layer_off(d, s, it);
    it = d.on_stage.shown.erase(it);
  }
  d.on_stage.cuts.clear();
  // Detach nested layerFx entities from group views before destroying any view's Scene.
  for (auto& [id, e] : d.effects.layerFx) thing_fx_into(s, e, s.scene);
  for (auto& [id, e] : d.effects.layerFx) thing_fx_off(s, e);
  d.effects.layerFx.clear(), d.effects.beforeOf.clear();
  screen_stack_off(s, d.effects.screen);
  bool anyReadTex = false;
  for (auto& [id, r] : d.effects.reads) {
    stage_destroy_rt(s, r.into);
    if (r.seen) stage_destroy_texture(s, r.seen), anyReadTex = true;
    stage_destroy_texture(s, r.deep);
  }
  if (anyReadTex) filament_sync_submit(s);
  for (auto& [id, r] : d.effects.reads)
    release_wgpu_texture(s.dawn.get(), r.seenWgpu);
  d.effects.reads.clear();
  if (d.look.backdrop) {
    if (s.backdropMesh == d.look.backdrop->sheet) s.backdropMesh = nullptr;
    canvas_off(s, d.look.backdrop);
    d.look.backdrop = nullptr;
  }
  if (d.look.backdropMesh) {
    if (s.backdropMesh == d.look.backdropMesh) s.backdropMesh = nullptr;
    take_off(s, d.look.backdropMesh);
    delete d.look.backdropMesh;
    d.look.backdropMesh = nullptr, d.look.backdropLook = nullptr,
    d.look.backdropAspect = 0.f;
  }
  stage_scene_set_skybox_raw(s.scene, nullptr);
  for (auto& [k, hr] : d.look.hdrRooms) {
    if (stage_scene_get_ibl(s.scene) == hr.light)
      stage_scene_set_ibl(s.scene, nullptr);
    hdr_room_off(s, hr);
  }
  d.look.hdrRooms.clear();
  for (int i = 0; i < (int)s.mattes.size(); ++i) release_matte(s, i);
  // Release leftover non-default MaterialInstances before Engine::destroy frees mMaterials.
  std::vector<filament::MaterialInstance*> extras;
  for (const Stage::Renderable& r : s.renderables) {
    stage_entity_for_each_material(
        s, r.thing, [&](filament::MaterialInstance* mi) {
          if (mi && !stage_mi_is_default(mi) &&
              std::find(extras.begin(), extras.end(), mi) == extras.end())
            extras.push_back(mi);
        });
    stage_scene_remove(s.scene, r.thing);
    stage_destroy_entity(s, r.thing);
    if (r.many) stage_destroy_instance_buffer(s, r.many);
  }
  s.renderables.clear(), s.cuts.clear();
  for (filament::MaterialInstance* mi : extras)
    stage_destroy_material_instance(s, mi);
}

}  // namespace motolii
