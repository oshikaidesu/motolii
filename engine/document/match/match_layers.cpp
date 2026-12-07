#include "document/match/match_layers.h"

#include <filament/Camera.h>
#include <filament/Engine.h>
#include <filament/LightManager.h>
#include <filament/Material.h>
#include <filament/MaterialInstance.h>
#include <filament/RenderableManager.h>
#include <filament/Scene.h>
#include <utils/Entity.h>
#include <utils/EntityManager.h>

#include <cmath>
#include <algorithm>
#include <filesystem>
#include <map>
#include <string>

#include "document/card_table.h"
#include "document/document.h"
#include "document/edit/keys_put.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/fx_list.h"
#include "document/evaluate/material.h"
#include "document/evaluate/place.h"
#include "document/evaluate/relations.h"
#include "document/evaluate/value_at.h"
#include "document/kinds.h"
#include "document/match/match_image.h"
#include "document/match/match_light.h"
#include "document/match/match_look.h"
#include "document/match/match_models.h"
#include "document/match/match_shape.h"
#include "document/match/match_text.h"
#include "document/match/match_video.h"
#include "document/match/rebuild.h"
#include "media/video_layer.h"
#include "stage/canvas/canvas_cache.h"
#include "stage/canvas/canvas_flat.h"
#include "stage/layer_effects/layer_fx.h"
#include "stage/render/gltf_model.h"
#include "stage/render/render_layers.h"
#include "stage/render/render_stage.h"

namespace motolii {

using filament::RenderableManager;

namespace {

// Takes one layer off the stage: out of its scene, with its copies' materials,
// its matte shape, and whatever was made for its kind.
void take_layer_off(Doc& d, Stage& s,
                    std::map<int, DocShownLayer>::iterator it) {
  // Purge any matte/scissor references to material instances owned by this
  // layer before those instances are destroyed below.
  doc_material_instances(s, it->second, [&](filament::MaterialInstance* look) {
    if (!look) return;
    std::erase_if(s.cuts, [look](const Stage::Cut& c) { return c.look == look; });
    std::erase_if(s.scissors,
                  [look](const Stage::Scissor& sc) { return sc.look == look; });
  });
  // If this layer was cut by a matte, drop its matte shapes and free that
  // matte's slot so s.mattes does not grow and s.cuts keeps no dangling look.
  if (const auto cut = d.on_stage.cuts.find(it->first);
      cut != d.on_stage.cuts.end()) {
    if (cut->second.look) {
      std::erase_if(s.cuts, [look = cut->second.look](const Stage::Cut& c) {
        return c.look == look;
      });
    }
    if (cut->second.matte >= 0) {
      if ((size_t)cut->second.matte < s.mattes.size()) {
        if (filament::Scene* sc = s.mattes[(size_t)cut->second.matte].scene) {
          doc_unshape(s, [sc](const Stage::Renderable& made) {
            return sc->hasEntity(made.thing);
          });
        }
      }
      release_matte(s, cut->second.matte);
    }
    d.on_stage.cuts.erase(cut);
  }
  // Remove it from the scene of its run first, because the removal code below
  // takes layers only out of the stage's own scene.
  if (it->second.scene && it->second.scene != s.scene)
    doc_entities(s, it->second,
                 [&](utils::Entity e) { it->second.scene->remove(e); });
  if (const auto fxIt = d.effects.layerFx.find(it->first);
      fxIt != d.effects.layerFx.end() && fxIt->second.view &&
      fxIt->second.view->getScene() &&
      fxIt->second.view->getScene() != it->second.scene)
    doc_entities(s, it->second, [&](utils::Entity e) {
      fxIt->second.view->getScene()->remove(e);
    });
  // Give the copies back their own materials first, while the copies are
  // still known.
  if (const Mesh* m = it->second.video   ? it->second.video->sheet
                      : it->second.drawn ? it->second.drawn->sheet
                                         : it->second.shape)
    doc_copy_looks_off(d, m,
                       it->second.video   ? it->second.video->look
                       : it->second.drawn ? it->second.drawn->look
                                          : it->second.look);
  // Then remove the shape it uses to cut a matte.
  if (const Mesh* m = it->second.video   ? it->second.video->sheet
                      : it->second.drawn ? it->second.drawn->sheet
                                         : it->second.shape)
    doc_unshape(s, [m](const Stage::Renderable& made) { return made.of == m; });
  if (it->second.video) video_off(s, it->second.video);
  if (it->second.drawn) canvas_off(s, it->second.drawn);
  for (const auto& deep : it->second.deep) canvas_off(s, deep.sheet);
  if (it->second.solid) solid_off(s, it->second.solid);
  // Remove the light from the main scene and every offscreen effect scene
  // before destroying its component and entity.
  if (!it->second.light.isNull()) {
    s.scene->remove(it->second.light);
    for (const auto& [fxLayer, fx] : d.effects.layerFx) {
      if (fx.view && fx.view->getScene())
        fx.view->getScene()->remove(it->second.light);
    }
    s.engine->getLightManager().destroy(it->second.light),
        utils::EntityManager::get().destroy(it->second.light);
  }
  // The sorting of a point cloud is dropped with it.
  points_fx_free(it->second.pointsFx);
  if (it->second.shape) {
    // Restore `look` on primitives holding `splatPlain` or `sketchPaints`
    // instances so `take_off` destroys only `look` once without double-freeing.
    if (it->second.look &&
        (it->second.splatDone || !it->second.sketchPaints.empty())) {
      auto& rm = s.engine->getRenderableManager();
      for (const Stage::Renderable& r : s.renderables) {
        if (r.of != it->second.shape) continue;
        if (const auto ri = rm.getInstance(r.thing)) {
          const size_t prims = rm.getPrimitiveCount(ri);
          if (it->second.splatDone && prims > 0)
            rm.setMaterialInstanceAt(ri, 0, it->second.look);
          if (!it->second.sketchPaints.empty()) {
            for (size_t k = 1; k < prims; ++k)
              rm.setMaterialInstanceAt(ri, k, it->second.look);
          }
        }
      }
    }
    s.playing.erase(it->second.shape);
    take_off(s, it->second.shape);
    delete it->second.shape;
    it->second.shape = nullptr;
    it->second.look = nullptr;
  }
  for (Canvas2D* pic : it->second.sketchPics)
    if (pic) canvas_off(s, pic);
  it->second.sketchPics.clear();
  for (SketchPaint& paint : it->second.sketchPaints) {
    for (filament::MaterialInstance* mi : paint.looks)
      if (mi) s.engine->destroy(mi);
    paint.looks.clear();
    if (paint.material)
      s.engine->destroy(paint.material), paint.material = nullptr;
  }
  it->second.sketchPaints.clear();
  if (it->second.splatPlain) {
    s.engine->destroy(it->second.splatPlain);
    it->second.splatPlain = nullptr;
  }
}

// Reads what the layer is: its kind, file, blend mode and built-in shape, and
// the blend mode the GPU is given.
void layer_words(LayerBuild& build) {
  Doc& d = build.d;
  const int layer = build.layer;
  const double now = doc_stage_now(d);
  build.kind = build.word("kind");
  build.file = build.word("file");
  {
    // When `shape` is continuously morphing, build the base mesh from `a_word`
    // and let `evaluate_cut_shape` morph toward `b_word` in-place every frame.
    const DocSample shSample = doc_sample(d, layer, "shape", EvalCtx{now}, 0.0);
    if (shSample.is_word && shSample.blending() &&
        shSample.how != Transition::Step) {
      build.shape = shSample.a_word;
      if (build.d.build_track.deps && build.d.build_track.pause == 0)
        build.d.build_track.deps->words["shape"] = shSample.a_word;
    } else {
      build.shape = build.word("shape");
    }
  }
  if (!doc_among("video image text solid shape", build.kind)) return;
  build.laid = build.word("blend");
  const std::string& laid = build.laid;
  const bool blendMoves =
      doc_keys(d, layer, "blend") > 1 || doc_has_signals(d, layer);
  // A layer with effect files of its own is drawn alone as normal. Its blend
  // mode is applied once the effects are on (screen_fx.h).
  const bool effected = doc_fx_any_screen(d, layer);
  // lay is the blend mode for the GPU, or null when the layer is drawn as
  // normal. That is the case with effects, with no blend mode, with a mode
  // that reads the pixels underneath, or when blend is animated/signaled so
  // blend_way.glsl can morph smoothly between any pair of modes without rebuilds.
  build.lay = effected || blendMoves || laid.empty() || laid == "normal" ||
                      doc_blend_way(laid)
                  ? nullptr
                  : laid.c_str();
  // Switching or morphing blend modes via blend_way.glsl needs no rebuild.
  if ((blendMoves || doc_blend_way(laid)) && build.d.build_track.deps)
    build.d.build_track.deps->words.erase("blend");
}

// Returns true when the layer has an effect file that cannot be built. Such a
// layer is not made: d.error then holds the reason.
bool effect_file_refuses(Rebuild& rebuild, LayerBuild& build) {
  Doc& d = build.d;
  const int layer = build.layer;
  const bool fxOk = build.fxOk;
  const std::string& why = build.why;
  const std::string &kind = build.kind, &file = build.file,
                    &shape = build.shape;
  bool& all = rebuild.all;
  // An effect file that cannot be built refuses the layer of any kind, as an
  // image's own file is refused.
  if (!fxOk && doc_fx_files(doc_fx_steps(d, layer))) {
    d.error = why + ": the " + kind + " " +
              std::filesystem::path(file + shape).filename().generic_string() +
              " could not be made";
    all = false;
    return true;
  }
  return false;
}

// Keeps the units the layer is made in, and for a flat layer how it is placed.
void layer_units_and_space(LayerBuild& build) {
  const std::string& kind = build.kind;
  DocShownLayer& made = build.made;
  const double units = build.units;
  made.units = units;
  // Every visible layer chooses its space, a sheet and a solid alike, so the
  // camera reveals or flattens it. Unset falls to 2.5d (25): a billboard in the
  // world facing the viewer, not stuck to the screen. doc_add writes 2.5d on a
  // new layer; a layer saved before this read none here and falls to the same.
  if (doc_among("video image text solid shape", kind)) {
    const std::string space = build.word("space");
    made.space = space == "2d" ? 2 : space == "3d" ? 3 : 25;
  }
}

// Builds what the layer is on the stage, as its kind says. When nothing can be
// built, `why` of the layer says why.
void build_by_kind(LayerBuild& build) {
  const std::string &kind = build.kind, &file = build.file,
                    &shape = build.shape;
  DocShownLayer& made = build.made;
  std::string& why = build.why;
  // A behaviour and a camera draw nothing. A behaviour changes how the values
  // of other layers move. A camera is the viewpoint of the rest.
  if (kind == "behaviour")
    made.behaviour = true;
  else if (kind == "camera")
    made.camera = true;
  else if (kind == "environment")
    made.environment = true;
  else if (kind == "light")
    match_light(build);
  else if (shape.empty() && !std::filesystem::is_regular_file(file))
    why = "there is no such file";
  else if (kind == "video")
    match_video(build);
  else if (kind == "image")
    match_image(build);
  else if (kind == "text")
    match_text(build);
  else if (kind == "shape")
    match_shape(build);
  else if (kind == "solid")
    match_model(build);
  else
    why = std::string("its kind is one of: ") + doc_kinds;
}

// Returns false when nothing was made of the layer: d.error then holds the
// reason and the layer is left out.
bool layer_made(Rebuild& rebuild, LayerBuild& build) {
  Doc& d = build.d;
  const DocShownLayer& made = build.made;
  const std::string& why = build.why;
  const std::string &kind = build.kind, &file = build.file,
                    &shape = build.shape;
  bool& all = rebuild.all;
  // A level at a cross, or at a drawing it lacks, shows nothing but is kept
  // so that its next drawing is seen.
  if (made.celMove && !made.drawn) {
    if (made.cel >= 0)
      d.error = why + ": the picture " +
                std::filesystem::path(file).filename().generic_string(),
      all = false;
  } else if (!made.video && !made.drawn && !made.solid && !made.shape &&
             !made.camera && !made.environment && made.light.isNull() &&
             kind != "behaviour") {
    d.error = why + ": the " + kind + " " +
              std::filesystem::path(file + shape).filename().generic_string() +
              " could not be made";
    all = false;
    return false;
  }
  return true;
}

// Makes a layer that is now on the stage cast and receive shadows, if it is a
// solid.
void layer_shadows(LayerBuild& build) {
  Doc& d = build.d;
  Stage& s = build.s;
  const int layer = build.layer;
  const DocShownLayer& made = build.made;
  // A solid layer casts shadows from lights that throw them, and receives
  // them. The grains of a point cloud are their own light.
  if ((made.solid || made.shape) && !made.grains) {
    const int group = (int)build.number("light_group", 0);
    doc_parts(
        s, d.on_stage.shown[layer],
        [group](RenderableManager& faces, RenderableManager::Instance one) {
          // Filament draws contact shadows only where the light asks for them
          // as well.
          faces.setCastShadows(one, true), faces.setReceiveShadows(one, true),
              faces.setScreenSpaceContactShadows(one, true);
          if (group > 0) faces.setLightChannel(one, (unsigned)group, true);
        });
  }
}

// Builds one layer and puts it on the stage.
void build_layer(Rebuild& rebuild, int layer, const std::string& of) {
  LayerBuild build{rebuild.d, rebuild.s, layer, DocShownLayer{of}};
  {
    DocBuildTrackScope track(rebuild.d.build_track, layer, &build.made.deps,
                             &build.made.used);
    layer_words(build);
    // Compute stage units once for every layer (previously done in match_stroke).
    build.up = build.s.camera->getProjectionMatrix() *
               build.s.camera->getViewMatrix() *
               filament::math::double4{0, 1, 0, 1};
    build.units = 0.5 * build.s.h * build.up.y / build.up.w;
    const bool is_null = build.kind == "shape" && build.shape == "null";
    const std::string ext =
        std::filesystem::path(build.file).extension().generic_string();
    const bool is_photo =
        build.kind == "image" &&
        doc_among(".jpg .jpeg .png .webp .bmp .JPG .JPEG .PNG", ext);
    if (build.kind == "text" || (build.kind == "shape" && !is_null) ||
        build.kind == "solid" || build.kind == "light")
      match_fill(build);
    if (build.kind == "text" || (build.kind == "shape" && !is_null) || is_photo)
      match_stroke(build);
    if (build.kind == "video" || build.kind == "image" ||
        build.kind == "text" || (build.kind == "shape" && !is_null))
      match_flat_look(build);
    else if (build.kind == "solid")
      build.fxOk =
          doc_fx(build.d, build.layer, build.s.now, true, build.fx, build.why);
    else
      build.fxOk = true;
    if (effect_file_refuses(rebuild, build)) return;
    layer_units_and_space(build);
    build_by_kind(build);
  }
  if (!layer_made(rebuild, build)) return;
  rebuild.d.on_stage.shown[layer] = std::move(build.made);
  {
    DocShownLayer& placed = rebuild.d.on_stage.shown[layer];
    DocBuildTrackScope track(rebuild.d.build_track, layer, &placed.deps,
                             &placed.used);
    layer_shadows(build);
  }
}

}  // namespace

// True when any property recorded during build_layer has changed from the
// value it had when the layer was built (including keyframes, `signals` pipes,
// and in-memory drag overrides).
bool doc_deps_stale(Doc& d, int layer, const DocShownLayer& shown, double now) {
  for (const auto& [name, was] : shown.deps.nums) {
    const double cur = doc_number(d, layer, name.c_str(), now, was);
    if (std::fabs(cur - was) > 1e-9) return true;
  }
  for (const auto& [name, was] : shown.deps.words) {
    if (name == "shape") {
      const DocSample shSample = doc_sample(d, layer, "shape", EvalCtx{now}, 0.0);
      const std::string base =
          (shSample.is_word && shSample.blending() &&
           shSample.how != Transition::Step)
              ? shSample.a_word
              : doc_word_at(d, layer, "shape", now);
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
  const std::map<int, std::string>& told = rebuild.told;
  for (auto it = d.on_stage.shown.begin(); it != d.on_stage.shown.end();) {
    const auto still = told.find(it->first);
    // A text whose words came out wider than its image is always rebuilt.
    if (still != told.end() && still->second == it->second.of &&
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
  // Pre-warm GStreamer discoverer probes in parallel before opening video
  // pipelines sequentially on the stage thread.
  std::vector<std::string> video_files;
  for (const auto& [layer, of] : rebuild.told) {
    if (d.on_stage.shown.count(layer)) continue;
    if (doc_word(d, layer, "kind") != "video") continue;
    const std::string moshed = doc_mosh(d, layer);
    const std::string file =
        moshed.empty() ? doc_word(d, layer, "file") : moshed;
    if (!file.empty()) video_files.push_back(file);
  }
  if (video_files.size() >= 2) video_prewarm_probes(video_files);
  for (const auto& [layer, of] : rebuild.told) {
    if (d.on_stage.shown.count(layer)) continue;
    build_layer(rebuild, layer, of);
  }
}

void doc_teardown(Doc& d) {
  if (!d.stage || !d.stage->engine) return;
  Stage& s = *d.stage;
  s.aim.clear();
  s.before.clear();
  s.after.clear();
  s.once.clear();
  s.over = nullptr;
  s.vizOver = nullptr;
  s.vizLastly = nullptr;
  // Remove layers while their effect scenes (d.effects.layerFx) are still
  // alive, since take_layer_off detaches entities from it->second.scene.
  for (auto it = d.on_stage.shown.begin(); it != d.on_stage.shown.end();) {
    take_layer_off(d, s, it);
    it = d.on_stage.shown.erase(it);
  }
  d.on_stage.cuts.clear();
  // Detach nested layerFx sheets/solids from group views before any view's Scene is destroyed.
  for (auto& [id, e] : d.effects.layerFx) thing_fx_into(s, e, s.scene);
  for (auto& [id, e] : d.effects.layerFx) thing_fx_off(s, e);
  d.effects.layerFx.clear();
  d.effects.beforeOf.clear();
  screen_stack_off(s, d.effects.screen);
  for (auto& [id, r] : d.effects.reads) {
    stage_destroy_rt(s, r.into);
    stage_destroy_texture(s, r.seen);
    if (s.dawn)
      s.dawn->release_texture(r.seenWgpu);
    else if (r.seenWgpu)
      wgpuTextureRelease(r.seenWgpu), r.seenWgpu = nullptr;
    if (r.deep) s.engine->destroy(r.deep);
  }
  d.effects.reads.clear();
  if (d.look.backdrop) {
    canvas_off(s, d.look.backdrop);
    d.look.backdrop = nullptr;
  }
  if (d.look.backdropMesh) {
    take_off(s, d.look.backdropMesh);
    delete d.look.backdropMesh;
    d.look.backdropMesh = nullptr;
    d.look.backdropLook = nullptr;
    d.look.backdropAspect = 0.f;
  }
  s.scene->setSkybox(nullptr);
  for (auto& [k, hr] : d.look.hdrRooms) {
    if (s.scene->getIndirectLight() == hr.light)
      s.scene->setIndirectLight(nullptr);
    hdr_room_off(s, hr);
  }
  d.look.hdrRooms.clear();
  for (int i = 0; i < (int)s.mattes.size(); ++i) release_matte(s, i);
  // Release any remaining non-default MaterialInstances before Engine::destroy,
  // since FEngine::shutdown destroys mMaterials before leftover instances.
  auto& rm = s.engine->getRenderableManager();
  std::vector<filament::MaterialInstance*> extras;
  for (const Stage::Renderable& r : s.renderables) {
    if (const auto ri = rm.getInstance(r.thing)) {
      const size_t n = rm.getPrimitiveCount(ri);
      for (size_t k = 0; k < n; ++k) {
        filament::MaterialInstance* mi = rm.getMaterialInstanceAt(ri, k);
        if (!mi || mi == mi->getMaterial()->getDefaultInstance()) continue;
        if (std::find(extras.begin(), extras.end(), mi) == extras.end())
          extras.push_back(mi);
      }
    }
    s.scene->remove(r.thing);
    s.engine->destroy(r.thing);
    if (r.many) s.engine->destroy(r.many);
  }
  s.renderables.clear();
  s.cuts.clear();
  for (filament::MaterialInstance* mi : extras) s.engine->destroy(mi);
}

}  // namespace motolii
