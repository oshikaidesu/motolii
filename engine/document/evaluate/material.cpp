#include "document/evaluate/material.h"

#include <utils/Entity.h>

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <functional>
#include <string>

#include "document/card_table.h"
#include "document/document.h"
#include "document/edit/keys_put.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/place.h"
#include "document/evaluate/relations.h"
#include "document/evaluate/value_at.h"
#include "media/video_layer.h"
#include "stage/canvas/canvas_cache.h"
#include "stage/render/gltf_model.h"
#include "stage/render/render_stage.h"

namespace motolii {

using filament::MaterialInstance;
using filament::RenderableManager;

std::string doc_material(Doc& d, int layer) {
  return doc_word(d, layer, "shading");
}

std::string doc_sheet_material(Doc& d, int layer) {
  if (!doc_among("video image text shape", doc_word(d, layer, "kind")))
    return "";
  const std::string m = doc_material(d, layer);
  return m == "lit"                                        ? "wear"
         : m == "glass" || m == "filament_glass"           ? "glass"
         : doc_among("cloth subsurface lacquer bubble", m) ? m
                                                           : "";
}

int doc_blend_way(const std::string& word) {
  static const char* const ways[] = {
      "darken",     "lighten",      "overlay",       "soft_light",
      "hard_light", "color_dodge",  "color_burn",    "difference",
      "exclusion",  "hue",          "saturation",    "color",
      "luminosity", "linear_burn",  "linear_light",  "vivid_light",
      "pin_light",  "darker_color", "lighter_color", "subtract",
      "divide"};
  for (int i = 0; i < 21; ++i)
    if (word == ways[i]) return i + 1;
  return 0;
}

int doc_blend_way_all(const std::string& word) {
  if (const int w = doc_blend_way(word)) return w;
  if (word == "multiply") return 22;
  if (word == "screen") return 23;
  if (word == "add") return 24;
  return 0;
}

float doc_blend_way_sample(Doc& d, int layer, double now) {
  const DocSample s = doc_sample(d, layer, "blend", EvalCtx{now}, 0.0);
  if (!s.is_word) return 0.f;
  const bool dynamic = doc_keys(d, layer, "blend") > 1 || doc_has_signals(d, layer);
  if (s.blending() && s.how != Transition::Step) {
    const int kA = doc_blend_way_all(s.a_word);
    const int kB = doc_blend_way_all(s.b_word);
    if (kA != kB) {
      const int uQ = std::clamp((int)std::lround(s.u * 255.0), 1, 254);
      return (float)(kA | (kB << 5) | (uQ << 10));
    }
    return (float)(dynamic ? kA : doc_blend_way(s.a_word));
  }
  return (float)(dynamic ? doc_blend_way_all(s.word())
                         : doc_blend_way(s.word()));
}

void doc_material_instances(
    Stage& s, const DocShownLayer& t,
    const std::function<void(MaterialInstance*)>& each) {
  if (t.video) each(t.video->look);
  if (t.drawn) each(t.drawn->look);
  for (const Stage::Renderable& made : s.renderables)
    if (t.shape && made.of == t.shape)
      stage_entity_for_each_material(s, made.thing, each);
  if (t.solid)
    for (const utils::Entity e : t.solid->parts)
      stage_entity_for_each_material(s, e, each);
}

void doc_entities(Stage& s, const DocShownLayer& t,
                  const std::function<void(utils::Entity)>& each) {
  const Mesh* m = t.video ? t.video->sheet : t.drawn ? t.drawn->sheet : t.shape;
  for (const Stage::Renderable& made : s.renderables)
    if (m && made.of == m && !made.matte) each(made.thing);
  if (t.solid)
    for (const utils::Entity e : t.solid->parts) each(e);
}

void doc_parts(Stage& s, const DocShownLayer& t,
               const std::function<void(RenderableManager&,
                                        RenderableManager::Instance)>& each) {
  auto& faces = s.engine->getRenderableManager();
  doc_entities(s, t,
               [&](utils::Entity e) { each(faces, faces.getInstance(e)); });
}

void doc_bind_texture(MaterialInstance* look, const char* name,
                      filament::Texture* tex, bool linear, int wrapS,
                      int wrapT) {
  stage_bind_texture_wrap(look, name, tex, linear, wrapS, wrapT);
}

void doc_set_entity_transform(Stage& s, utils::Entity e,
                              const filament::math::mat4f& place) {
  stage_entity_set_transform(s, e, place);
}

filament::math::mat4f doc_entity_world_transform(Stage& s, utils::Entity e) {
  return stage_entity_world_transform(s, e);
}

void doc_unshape(Stage& s,
                 const std::function<bool(const Stage::Renderable&)>& which) {
  for (size_t i = s.renderables.size(); i-- > 0;) {
    if (!s.renderables[i].matte || !which(s.renderables[i])) continue;
    const utils::Entity e = s.renderables[i].thing;
    MaterialInstance* look = stage_entity_material_at(s, e, 0);
    for (Stage::Matte& mt : s.mattes)
      if (mt.scene) mt.scene->remove(e);
    stage_destroy_entity(s, e);
    stage_destroy_material_instance(s, look);
    s.renderables.erase(s.renderables.begin() + (long)i);
  }
}

void doc_copy_looks_off(Doc& d, const Mesh* m, MaterialInstance* main) {
  Stage& s = *d.stage;
  for (const Stage::Renderable& made : s.renderables) {
    if (made.of != m) continue;
    const auto found = d.copy_materials.looks.find(made.thing.getId());
    if (found == d.copy_materials.looks.end()) continue;
    if (main) stage_entity_set_material_at(s, made.thing, 0, main);
    stage_destroy_material_instance(s, found->second);
    d.copy_materials.looks.erase(found);
    if (const auto edge = d.copy_materials.edges.find(made.thing.getId());
        edge != d.copy_materials.edges.end()) {
      const DocShownLayer* t = nullptr;
      for (const auto& [id, one] : d.on_stage.shown)
        if (one.drawn && one.drawn->sheet == m) t = &one;
      if (t && t->drawn->edgeLook)
        stage_entity_set_material_at(s, made.thing, 1, t->drawn->edgeLook);
      stage_destroy_material_instance(s, edge->second);
      d.copy_materials.edges.erase(edge);
    }
  }
}

}  // namespace motolii
