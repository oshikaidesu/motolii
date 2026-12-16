// Per-frame material parameter evaluation (extrusion, bevel, PBR, splat, opacity, glow).
#include "document/evaluate/passes/evaluate_materials.h"

#include <math/vec2.h>
#include <math/vec3.h>
#include <math/vec4.h>

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdlib>
#include <limits>
#include <optional>
#include <string>

#include "community/playcanvas/splatfx.h"
#include "document/document.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/material.h"
#include "document/evaluate/moment_fx.h"
#include "document/evaluate/relations.h"
#include "document/evaluate/value_at.h"
#include "document/match.h"
#include "document/scripts/scripts.h"
#include "media/video/video_layer.h"
#include "stage/canvas/canvas_cache.h"
#include "stage/canvas/canvas_edge.h"
#include "stage/render/gltf_model.h"
#include "stage/render/render_stage.h"

namespace motolii {

using filament::MaterialInstance;
using filament::math::float2;
using filament::math::float3;
using filament::math::float4;

namespace {

template <class Fn>
void for_drawn_looks(Doc& d, const Canvas2D& drawn, bool includeEdge, Fn&& fn) {
  fn(drawn.look);
  if (includeEdge && drawn.edgeLook) fn(drawn.edgeLook);
  for (const Stage::Renderable& made : d.stage->renderables)
    if (made.of == drawn.sheet)
      if (const auto own = d.copy_materials.looks.find(made.thing.getId());
          own != d.copy_materials.looks.end())
        fn(own->second);
}

}  // namespace

void evaluate_box(Doc& d, DocShownLayer& t, bool open, bool solid) {
  if (!t.drawn || t.drawn->boxed.z <= 0.f || open == t.drawn->open) return;
  t.drawn->open = open;
  // Cut vector meshes extrude in geometry (deep.w == 2); raster sheets raymarch deep.glsl (deep.w == 1).
  const float4 box = t.drawn->cut ? float4{0.f, 0.f, 0.f, open ? 2.f : 0.f}
                                  : float4{t.drawn->boxed, open ? 1.f : 0.f};
  for_drawn_looks(d, *t.drawn, /*includeEdge=*/true, [&](MaterialInstance* mi) {
    stage_param_float4(mi, "deep", box);
    stage_mi_set_depth(mi, solid, solid);
  });
}

// Bevel depth defaults to 12pt so title bevels are visible without manual tuning.
void evaluate_bevel(Doc& d, int layer, DocShownLayer& t, double now) {
  if (!t.drawn || !t.drawn->edge[2]) return;
  Canvas2D& drawn = *t.drawn;
  const float told = (float)(doc_number(d, layer, "bevel_depth", now, 12) / t.units),
              z = (float)doc_literal(d, layer, "scale_z", now, 1),
              wide = (float)doc_literal(d, layer, "scale_x", now, 1),
              through = z != 0.f ? told * wide / std::fabs(z) : 0.f;
  // Step bevel on stroked text uses one stair per stroke band.
  const int bevelWay = doc_bevel(d, layer, now);
  const bool banded = bevelWay == 5 && drawn.bands.w > 0.f;
  const float rawMost = banded ? drawn.bands[std::clamp((int)drawn.bands.w - 1, 0, 2)] : 1.f;
  const float most = rawMost > 1e-6f ? rawMost : 1.f;
  const float across = banded ? most * 2.f * drawn.boxed.x / (float)drawn.edgeW : told;
  const float4 cut{across, std::min(through, drawn.boxed.z),
                   told > 0.f ? (float)bevelWay : 0.f,
                   wide != 0.f ? std::fabs(z / wide) : 1.f};
  const float4 stairs =
      banded ? float4{drawn.bands.x / most, drawn.bands.y / most,
                      drawn.bands.z / most, drawn.bands.w}
             : float4{0.f};
  for_drawn_looks(d, drawn, /*includeEdge=*/false, [&](MaterialInstance* mi) {
    stage_param_float4(mi, "deepBevel", cut);
    stage_param_float4(mi, "deepSteps", stairs);
  });
  const int reach = (int)std::ceil(across * (float)drawn.edgeW / (2.f * drawn.boxed.x));
  if (drawn.stale || reach > drawn.edgeReach) {
    drawn.edgeReach = drawn.stale ? reach : std::max(reach, drawn.edgeReach);
    edge_ask(*d.stage, &drawn, drawn.edgeReach);
  }
}

void evaluate_lit_surface(Doc& d, int layer, DocShownLayer& t, double now) {
  Stage& s = *d.stage;
  if (t.drawn && t.drawn->inLight) {
    const bool lacquer = doc_material(d, layer) == "lacquer";
    const float3 surface{(float)doc_number(d, layer, "metallic", now, 0.0),
                         (float)doc_number(d, layer, "roughness", now,
                                           lacquer ? 0.22 : 0.35),
                         (float)doc_number(d, layer, "reflectance", now,
                                           lacquer ? 0.6 : 0.5)};
    for_drawn_looks(d, *t.drawn, /*includeEdge=*/true, [&](MaterialInstance* mi) {
      stage_param_float3(mi, "surface", surface);
    });
  }
  if (!t.drawn && !t.video && (t.look || t.solid)) {
    // Preserve native glTF ubershader values unless the user explicitly sets or keys them.
    const bool preserveGltf = t.solid != nullptr && t.look == nullptr;
    static constexpr struct {
      const char* param;
      const char* prop;
      double def;
      float bias;
    } kPbr[] = {
        {"metallic", "metallic", 0.0, 0.f},
        {"metal", "metallic", 0.0, 0.f},
        {"metalOff", "metallic", 0.0, -0.08f},
        {"roughness", "roughness", 0.35, 0.f},
        {"reflectance", "reflectance", 0.5, 0.f},
        {"reflectanceOff", "reflectance", 0.5, -0.5f},
        {"clearCoat", "clear_coat", 0.0, 0.f},
        {"clearCoatRoughness", "clear_coat_roughness", 0.0, 0.f},
        {"sheen", "sheen", 0.0, 0.f},
        {"anisotropy", "anisotropy", 0.0, 0.f},
        {"thickness", "thickness", 0.5, 0.f},
        {"ior", "ior", 1.5, 0.f},
        {"split", "dispersion", 0.1, 0.f},
        {"swim", "swim", 0.5, 0.f},
        {"dark", "dark", 4.0, 0.f},
        {"vivid", "vivid", 1.3, 0.f},
        {"opacity", "opacity", 1.0, 0.f},
    };
    doc_material_instances(s, t, [&](MaterialInstance* look) {
      const auto* mat = stage_mi_material(look);
      for (const auto& [param, prop, def, bias] : kPbr) {
        if (!stage_mat_has_param(mat, param)) continue;
        const double v = doc_number(
            d, layer, prop, now,
            preserveGltf ? std::numeric_limits<double>::quiet_NaN() : def);
        if (preserveGltf && !std::isfinite(v)) continue;
        stage_param_float(look, param, (float)v + bias);
      }
      if (!t.customMatFile.empty()) {
        if (stage_mat_has_param(mat, "time")) stage_param_float(look, "time", (float)now);
        if (DocScript* sc = doc_script_of(d, t.customMatFile, false))
          for (size_t i = 0; i < sc->parameters.size() && i < sc->names.size(); ++i) {
            const ScriptParameter& p = sc->parameters[i];
            if (!stage_mat_has_param(mat, p.name.c_str())) continue;
            stage_param_float(
                look, p.name.c_str(),
                (float)doc_number(d, layer, sc->names[i].c_str(), now, p.usual));
          }
      }
    });
  }
  if (t.solid && t.solid->asset) {
    std::vector<float> weights(8, 0.f);
    bool anyMorph = false;
    for (int i = 0; i < 8; ++i) {
      const std::string key = "morph_" + std::to_string(i + 1);
      const float v = (float)doc_number(d, layer, key.c_str(), now, 0.0);
      weights[(size_t)i] = v;
      if (v != 0.f || !doc_keys_of(d, layer, key.c_str()).at.empty()) anyMorph = true;
    }
    if (anyMorph)
      for (size_t nth = 0, n = stage_solid_instance_count(t.solid); nth < n; ++nth)
        solid_morph(s, t.solid, weights, nth);
  }
}

void evaluate_sheet_material(Doc& d, int layer, DocShownLayer& t, double now) {
  const std::string material = (t.drawn || t.video) ? doc_sheet_material(d, layer) : "";
  if (material.empty()) return;
  Stage& s = *d.stage;
  const auto at = [&](const char* name, double usual) {
    return (float)doc_number(d, layer, name, now, usual);
  };
  const bool lacquer = doc_material(d, layer) == "lacquer";
  const float vivid = at("vivid", 1.3);
  const float4 coat{material == "glass" ? vivid
                                        : at("clear_coat", lacquer ? 1.0 : 0.0),
                    at("clear_coat_roughness", lacquer ? 0.04 : 0.0),
                    at("sheen", 0),
                    at("anisotropy", 0)};
  const float4 glass{material == "glass" ? std::max(1.f, at("ior", 1.5)) : 0.f,
                     at("thickness", 0.5),
                     at("dispersion", 0.1), at("swim", 0.5)};
  const float dark = material == "bubble" ? vivid : at("dark", 4);
  const float3 surface{at("metallic", 0.0),
                       at("roughness", lacquer ? 0.22 : 0.35),
                       at("reflectance", lacquer ? 0.6 : 0.5)};
  doc_entities(s, t, [&](utils::Entity e) {
    stage_entity_for_each_material(s, e, [&](MaterialInstance* look) {
      if (!stage_mi_has_param(look, "wearGlass")) return;
      stage_param_float4(look, "wear", coat);
      stage_param_float4(look, "wearGlass", glass);
      stage_param_float(look, "wearDark", dark);
      if (t.video) stage_param_float3(look, "surface", surface);
    });
  });
}

void evaluate_part_colours(Doc& d, int layer, DocShownLayer& t, double now) {
  if (!t.drawn || t.drawn->boxed.z <= 0.f) return;
  float4 colour[3], surface[3];
  const bool lacquer = doc_material(d, layer) == "lacquer";
  const float3 front{(float)doc_number(d, layer, "metallic", now, 0.0),
                     (float)doc_number(d, layer, "roughness", now,
                                       lacquer ? 0.22 : 0.35),
                     (float)doc_number(d, layer, "reflectance", now,
                                       lacquer ? 0.6 : 0.5)};
  static constexpr const char* kParts[3] = {"bevel_", "side_", "back_"};
  for (int p = 0; p < 3; ++p) {
    const std::string part = kParts[p];
    const std::string word = doc_word(d, layer, (part + "color").c_str());
    const long hex = word.size() == 6 ? std::strtol(word.c_str(), nullptr, 16) : 0;
    colour[p] = {(float)((hex >> 16) & 255) / 255.f, (float)((hex >> 8) & 255) / 255.f,
                 (float)(hex & 255) / 255.f, word.size() == 6 ? 1.f : 0.f};
    surface[p] = {(float)doc_number(d, layer, (part + "metallic").c_str(), now, front.x),
                  (float)doc_number(d, layer, (part + "roughness").c_str(), now, front.y),
                  front.z, 0.f};
  }
  for_drawn_looks(d, *t.drawn, /*includeEdge=*/true, [&](MaterialInstance* mi) {
    stage_param_float4s(mi, "partColour", colour, 3);
    stage_param_float4s(mi, "partSurface", surface, 3);
  });
}

void evaluate_splat(Doc& d, int layer, DocShownLayer& t, double now) {
  if (!t.grains || !t.look) return;
  Stage& s = *d.stage;
  stage_param_float(t.look, "dissolve", (float)doc_number(d, layer, "dissolve", now, 0));
  stage_param_float(t.look, "grain", (float)doc_number(d, layer, "grain", now, 1));
  if (!t.splatFx) return;
  const double dt = s.frames > 0.0 ? 1.0 / s.frames : 1.0 / 60.0;
  const auto said = t.splatFx->uniforms(
      std::max(0.0, now - doc_number(d, layer, "start", 0, 0)), dt,
      [&](const std::string& parameter, double usual) {
        return doc_number(d, layer,
                          doc_screen_parameter(t.splatFxFile, parameter).c_str(), now, usual);
      });
  for (const auto& [n, f] : said) {
    if (f.size() == 1) stage_param_float(t.look, n.c_str(), f[0]);
    else if (f.size() == 2) stage_param_float2(t.look, n.c_str(), float2{f[0], f[1]});
    else if (f.size() == 3) stage_param_float3(t.look, n.c_str(), float3{f[0], f[1], f[2]});
    else if (f.size() >= 4) stage_param_float4(t.look, n.c_str(), float4{f[0], f[1], f[2], f[3]});
  }
  // Swap to plain material once the PlayCanvas splat shader finishes, and back when scrubbing.
  if (t.splatPlain && t.splatFx->finished() != t.splatDone) {
    t.splatDone = t.splatFx->finished();
    doc_entities(s, t, [&](utils::Entity e) {
      stage_entity_set_material_at(s, e, 0, t.splatDone ? t.splatPlain : t.look);
    });
  }
}

LayerOpacity evaluate_opacity(Doc& d, int layer, DocShownLayer& t, double now) {
  const double groupFactor =
      doc_absent_opacity(d, layer, now) * doc_group_opacity(d, layer, now);
  const double onion = d.working_camera.onion_opacity(t.space);
  const double whole = doc_number(d, layer, "opacity", now, 1) * groupFactor * onion;
  const auto fxOf = d.effects.layerFx.find(layer);
  const bool sheetClear =
      fxOf != d.effects.layerFx.end() && stage_mi_has_param(fxOf->second.look, "opacity");
  if (sheetClear) stage_param_float(fxOf->second.look, "opacity", (float)whole);
  const double ownClear = sheetClear ? 1.0 : whole;
  if (MaterialInstance* look = t.video ? t.video->look : t.drawn ? t.drawn->look : nullptr)
    stage_param_float(look, "opacity", (float)ownClear);
  if (t.drawn && t.drawn->edgeLook)
    stage_param_float(t.drawn->edgeLook, "opacity", (float)ownClear);
  if (t.solid)
    doc_material_instances(*d.stage, t, [ownClear](MaterialInstance* look) {
      if (stage_mi_has_param(look, "opacity"))
        stage_param_float(look, "opacity", (float)ownClear);
    });
  return {sheetClear, ownClear, groupFactor};
}

void evaluate_glow(Doc& d, int layer, DocShownLayer& t, double now) {
  std::optional<float> shine;
  doc_material_instances(*d.stage, t, [&](MaterialInstance* look) {
    if (!stage_mi_has_param(look, "glowing")) return;
    if (!shine) shine = (float)doc_number(d, layer, "emissive", now, 0);
    stage_param_float(look, "glowing", *shine);
  });
}

}  // namespace motolii
