#include "document/evaluate/evaluate_materials.h"

#include <math/vec2.h>
#include <math/vec3.h>
#include <math/vec4.h>

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdlib>
#include <limits>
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
#include "media/video_layer.h"
#include "stage/canvas/canvas_cache.h"
#include "stage/canvas/canvas_edge.h"
#include "stage/layer_effects/layer_fx.h"
#include "stage/render/gltf_model.h"
#include "stage/render/render_stage.h"

namespace motolii {

using filament::MaterialInstance;
using filament::math::float2;
using filament::math::float3;
using filament::math::float4;

// When the 3D box opens or shuts, update the deep parameter and the depth
// settings of the layer's material and of its copies' materials.
void evaluate_box(Doc& d, DocShownLayer& t, bool open, bool solid) {
  Stage& s = *d.stage;
  if (t.drawn && t.drawn->boxed.z > 0.f && open != t.drawn->open) {
    t.drawn->open = open;
    // Cut vector meshes extrude in geometry (deep.z == 0, deep.w == 2); raster
    // sheets raymarch deep.glsl (deep.z == boxed.z, deep.w == 1).
    const float4 box = t.drawn->cut
                           ? float4{0.f, 0.f, 0.f, open ? 2.f : 0.f}
                           : float4{t.drawn->boxed, open ? 1.f : 0.f};
    stage_param_float4(t.drawn->look, "deep", box);
    stage_mi_set_depth(t.drawn->look, solid, solid);
    if (t.drawn->edgeLook) {
      stage_param_float4(t.drawn->edgeLook, "deep", box);
      stage_mi_set_depth(t.drawn->edgeLook, solid, solid);
    }
    for (const Stage::Renderable& made : s.renderables)
      if (const auto own = d.copy_materials.looks.find(made.thing.getId());
          made.of == t.drawn->sheet && own != d.copy_materials.looks.end()) {
        stage_param_float4(own->second, "deep", box);
        stage_mi_set_depth(own->second, solid, solid);
      }
  }
}

// Bevel, in the box's units and as far across the face as it is deep in the
// world. The default depth of 12 points has no outside source. The After
// Effects default of 2 is hardly visible on a title.
void evaluate_bevel(Doc& d, int layer, DocShownLayer& t, double now) {
  Stage& s = *d.stage;
  if (t.drawn && t.drawn->edge[2]) {
    Canvas2D& drawn = *t.drawn;
    const float told = (float)(doc_number(d, layer, "bevel_depth", now, 12) /
                               t.units),
                z = (float)doc_literal(d, layer, "scale_z", now, 1);
    const float wide = (float)doc_literal(d, layer, "scale_x", now, 1),
                through = z != 0.f ? told * wide / std::fabs(z) : 0.f;
    // The Step bevel on text with strokes has one stair per stroke band, each
    // as wide as the band. Bevel Depth is the height.
    const bool banded = doc_bevel(d, layer) == 5 && drawn.bands.w > 0.f;
    const int bandIdx = std::clamp((int)drawn.bands.w - 1, 0, 2);
    const float rawMost = banded ? drawn.bands[bandIdx] : 1.f;
    const float most = rawMost > 1e-6f ? rawMost : 1.f;
    const float across =
        banded ? most * 2.f * drawn.boxed.x / (float)drawn.edgeW : told;
    const float4 cut{across, std::min(through, drawn.boxed.z),
                     told > 0.f ? (float)doc_bevel(d, layer) : 0.f,
                     wide != 0.f ? std::fabs(z / wide) : 1.f};
    const float4 stairs =
        banded ? float4{drawn.bands.x / most, drawn.bands.y / most,
                        drawn.bands.z / most, drawn.bands.w}
               : float4{0.f};
    stage_param_float4(drawn.look, "deepBevel", cut);
    stage_param_float4(drawn.look, "deepSteps", stairs);
    for (const Stage::Renderable& made : s.renderables)
      if (const auto own = d.copy_materials.looks.find(made.thing.getId());
          made.of == drawn.sheet && own != d.copy_materials.looks.end()) {
        stage_param_float4(own->second, "deepBevel", cut);
        stage_param_float4(own->second, "deepSteps", stairs);
      }
    const int reach =
        (int)std::ceil(across * (float)drawn.edgeW / (2.f * drawn.boxed.x));
    if (drawn.stale || reach > drawn.edgeReach)
      drawn.edgeReach = std::max(reach, drawn.edgeReach),
      edge_ask(s, &drawn, drawn.edgeReach);
  }
}

// Surface values of a lit solid or sheet, evaluated per-frame so PBR keys live-update.
void evaluate_lit_surface(Doc& d, int layer, DocShownLayer& t, double now) {
  Stage& s = *d.stage;
  if (t.drawn && t.drawn->inLight) {
    const float3 surface{(float)doc_number(d, layer, "metallic", now, 0.0),
                         (float)doc_number(d, layer, "roughness", now, 0.35),
                         (float)doc_number(d, layer, "reflectance", now, 0.5)};
    stage_param_float3(t.drawn->look, "surface", surface);
    if (t.drawn->edgeLook)
      stage_param_float3(t.drawn->edgeLook, "surface", surface);
    for (const Stage::Renderable& made : s.renderables)
      if (const auto own = d.copy_materials.looks.find(made.thing.getId());
          made.of == t.drawn->sheet && own != d.copy_materials.looks.end())
        stage_param_float3(own->second, "surface", surface);
  }
  if (!t.drawn && !t.video && (t.look || t.solid)) {
    // Preserve native glTF ubershader parameters (e.g. per-primitive IOR /
    // reflectance) unless the user explicitly sets or keys that property.
    const bool preserveGltf = t.solid != nullptr && t.look == nullptr;
    const auto at = [&](const char* name, double usual) {
      return (float)doc_number(d, layer, name, now, usual);
    };
    const auto apply = [&](MaterialInstance* look) {
      const auto* mat = stage_mi_material(look);
      const auto set_if = [&](const char* param, const char* prop, double def) {
        if (!stage_mat_has_param(mat, param)) return;
        if (preserveGltf) {
          const double v = doc_number(d, layer, prop, now,
                                      std::numeric_limits<double>::quiet_NaN());
          if (!std::isfinite(v)) return;
          stage_param_float(look, param, (float)v);
          return;
        }
        stage_param_float(look, param, at(prop, def));
      };
      set_if("metallic", "metallic", 0.0);
      set_if("metal", "metallic", 0.0);
      if (stage_mat_has_param(mat, "metalOff")) {
        if (!preserveGltf ||
            std::isfinite(doc_number(d, layer, "metallic", now,
                                     std::numeric_limits<double>::quiet_NaN())))
          stage_param_float(look, "metalOff", at("metallic", 0.0) - 0.08f);
      }
      set_if("roughness", "roughness", 0.35);
      set_if("reflectance", "reflectance", 0.5);
      if (stage_mat_has_param(mat, "reflectanceOff")) {
        if (!preserveGltf ||
            std::isfinite(doc_number(d, layer, "reflectance", now,
                                     std::numeric_limits<double>::quiet_NaN())))
          stage_param_float(look, "reflectanceOff",
                            at("reflectance", 0.5) - 0.5f);
      }
      set_if("clearCoat", "clear_coat", 0.0);
      set_if("clearCoatRoughness", "clear_coat_roughness", 0.0);
      set_if("sheen", "sheen", 0.0);
      set_if("anisotropy", "anisotropy", 0.0);
      set_if("thickness", "thickness", 0.5);
      set_if("ior", "ior", 1.5);
      set_if("split", "dispersion", 0.1);
      set_if("swim", "swim", 0.5);
      set_if("dark", "dark", 4.0);
      set_if("vivid", "vivid", 1.3);
      set_if("opacity", "opacity", 1.0);
      if (!t.customMatFile.empty()) {
        if (stage_mat_has_param(mat, "time"))
          stage_param_float(look, "time", (float)now);
        if (DocScript* sc = doc_script_of(d, t.customMatFile, false)) {
          for (size_t i = 0; i < sc->parameters.size() && i < sc->names.size();
               ++i) {
            const ScriptParameter& p = sc->parameters[i];
            if (!stage_mat_has_param(mat, p.name.c_str())) continue;
            const float val = (float)doc_number(d, layer, sc->names[i].c_str(),
                                                now, p.usual);
            stage_param_float(look, p.name.c_str(), val);
          }
        }
      }
    };
    doc_material_instances(s, t, apply);
  }
  // Drive glTF morph target (BlendShape) weights from morph_1..morph_8
  // whenever any weight is active or keyed on a glTF solid layer.
  if (t.solid && t.solid->asset) {
    std::vector<float> weights(8, 0.f);
    bool anyMorph = false;
    for (int i = 0; i < 8; ++i) {
      const std::string key = "morph_" + std::to_string(i + 1);
      const float v = (float)doc_number(d, layer, key.c_str(), now, 0.0);
      weights[(size_t)i] = v;
      if (v != 0.f || !doc_keys_of(d, layer, key.c_str()).at.empty())
        anyMorph = true;
    }
    if (anyMorph) {
      const size_t instCount = stage_solid_instance_count(t.solid);
      for (size_t nth = 0; nth < instCount; ++nth)
        solid_morph(s, t.solid, weights, nth);
    }
  }
}

// The material the layer's sheet is given, with its parameters as they are
// now; see flat.mat and doc_sheet_material.
void evaluate_sheet_material(Doc& d, int layer, DocShownLayer& t, double now) {
  Stage& s = *d.stage;
  if (const std::string material =
          t.drawn || t.video ? doc_sheet_material(d, layer) : "";
      !material.empty()) {
    const auto at = [&](const char* name, double usual) {
      return (float)doc_number(d, layer, name, now, usual);
    };
    const float vivid = at("vivid", 1.3);
    const float4 coat{material == "glass" ? vivid : at("clear_coat", 0),
                      at("clear_coat_roughness", 0), at("sheen", 0),
                      at("anisotropy", 0)};
    const float4 glass{at("ior", 1.5), at("thickness", 0.5),
                       at("dispersion", 0.1), at("swim", 0.5)};
    const float dark = material == "bubble" ? vivid : at("dark", 4);
    const float3 surface{at("metallic", 0.0), at("roughness", 0.35),
                         at("reflectance", 0.5)};
    doc_entities(s, t, [&](utils::Entity e) {
      stage_entity_for_each_material(s, e, [&](MaterialInstance* look) {
        if (stage_mi_has_param(look, "wearGlass")) {
          stage_param_float4(look, "wear", coat);
          stage_param_float4(look, "wearGlass", glass);
          stage_param_float(look, "wearDark", dark);
          // For a video layer the surface values are set here, as for a
          // drawn sheet above.
          if (t.video) stage_param_float3(look, "surface", surface);
        }
      });
    });
  }
}

// After Effects' Bevel, Side and Back colors and their Metal. A part with
// no value looks like the front.
void evaluate_part_colours(Doc& d, int layer, DocShownLayer& t, double now) {
  Stage& s = *d.stage;
  if (t.drawn && t.drawn->boxed.z > 0.f) {
    float4 colour[3], surface[3];
    const float3 front{(float)doc_number(d, layer, "metallic", now, 0.0),
                       (float)doc_number(d, layer, "roughness", now, 0.35),
                       (float)doc_number(d, layer, "reflectance", now, 0.5)};
    for (int p = 0; p < 3; ++p) {
      const std::string part = p == 0   ? "bevel_"
                               : p == 1 ? "side_"
                                        : "back_",
                        word = doc_word(d, layer, (part + "color").c_str());
      const long hex =
          word.size() == 6 ? std::strtol(word.c_str(), nullptr, 16) : 0;
      colour[p] = float4{
          (float)((hex >> 16) & 255) / 255.f, (float)((hex >> 8) & 255) / 255.f,
          (float)(hex & 255) / 255.f, word.size() == 6 ? 1.f : 0.f};
      surface[p] =
          float4{(float)doc_number(d, layer, (part + "metallic").c_str(), now,
                                   front.x),
                 (float)doc_number(d, layer, (part + "roughness").c_str(), now,
                                   front.y),
                 front.z, 0.f};
    }
    stage_param_float4s(t.drawn->look, "partColour", colour, 3);
    stage_param_float4s(t.drawn->look, "partSurface", surface, 3);
    if (t.drawn->edgeLook) {
      stage_param_float4s(t.drawn->edgeLook, "partColour", colour, 3);
      stage_param_float4s(t.drawn->edgeLook, "partSurface", surface, 3);
    }
    for (const Stage::Renderable& made : s.renderables)
      if (const auto own = d.copy_materials.looks.find(made.thing.getId());
          made.of == t.drawn->sheet && own != d.copy_materials.looks.end()) {
        stage_param_float4s(own->second, "partColour", colour, 3);
        stage_param_float4s(own->second, "partSurface", surface, 3);
      }
  }
}

void evaluate_splat(Doc& d, int layer, DocShownLayer& t, double now) {
  Stage& s = *d.stage;
  if (t.grains && t.look) {
    stage_param_float(t.look, "dissolve",
                      (float)doc_number(d, layer, "dissolve", now, 0));
    stage_param_float(t.look, "grain",
                      (float)doc_number(d, layer, "grain", now, 1));
  }
  // The effect of a splat layer: its uniforms are evaluated at the layer's
  // own time. The parameters come from the document, then the effect's own
  // updateEffect runs.
  if (t.grains && t.look && t.splatFx) {
    const double dt = s.frames > 0.0 ? 1.0 / s.frames : 1.0 / 60.0;
    const auto said = t.splatFx->uniforms(
        std::max(0.0, now - doc_number(d, layer, "start", 0, 0)), dt,
        [&](const std::string& parameter, double usual) {
          return doc_number(
              d, layer, doc_screen_parameter(t.splatFxFile, parameter).c_str(),
              now, usual);
        });
    for (const auto& [n, f] : said) {
      if (f.size() == 1)
        stage_param_float(t.look, n.c_str(), f[0]);
      else if (f.size() == 2)
        stage_param_float2(t.look, n.c_str(), float2{f[0], f[1]});
      else if (f.size() == 3)
        stage_param_float3(t.look, n.c_str(), float3{f[0], f[1], f[2]});
      else if (f.size() >= 4)
        stage_param_float4(t.look, n.c_str(), float4{f[0], f[1], f[2], f[3]});
    }
    // When the effect finishes, switch to the plain material, as PlayCanvas
    // takes the shader off. If time goes back before the end, switch back to
    // the effect's material.
    if (t.splatPlain && t.splatFx->finished() != t.splatDone) {
      t.splatDone = t.splatFx->finished();
      doc_entities(s, t, [&](utils::Entity e) {
        stage_entity_set_material_at(s, e, 0,
                                     t.splatDone ? t.splatPlain : t.look);
      });
    }
  }
}

// The opacity includes AbsentMotion's Pulse Opacity and the opacity of the
// groups the layer is in.
LayerOpacity evaluate_opacity(Doc& d, int layer, DocShownLayer& t, double now) {
  const double groupFactor =
      doc_absent_opacity(d, layer, now) * doc_group_opacity(d, layer, now);
  const double onion = (d.working_camera.on && t.space == 2)
                           ? (d.working_camera.show_2d_overlay ? 0.28 : 0.0)
                           : 1.0;
  const double whole =
      doc_number(d, layer, "opacity", now, 1) * groupFactor * onion;
  const auto fxOf = d.effects.layerFx.find(layer);
  const bool sheetClear =
      fxOf != d.effects.layerFx.end() &&
      stage_mi_has_param(fxOf->second.look, "opacity");
  if (sheetClear) stage_param_float(fxOf->second.look, "opacity", (float)whole);
  const double ownClear = sheetClear ? 1.0 : whole;
  if (MaterialInstance* look = t.video   ? t.video->look
                               : t.drawn ? t.drawn->look
                                         : nullptr)
    stage_param_float(look, "opacity", (float)ownClear);
  if (t.drawn && t.drawn->edgeLook)
    stage_param_float(t.drawn->edgeLook, "opacity", (float)ownClear);
  if (t.solid) {
    Stage& s = *d.stage;
    doc_material_instances(s, t, [ownClear](MaterialInstance* look) {
      if (stage_mi_has_param(look, "opacity"))
        stage_param_float(look, "opacity", (float)ownClear);
    });
  }
  return {sheetClear, ownClear, groupFactor};
}

// How much the layer lights itself now: its emissive, which the stage's bloom
// picks up when it is past 1. This applies to a flat layer's sheet and a
// solid's own faces.
void evaluate_glow(Doc& d, int layer, DocShownLayer& t, double now) {
  Stage& s = *d.stage;
  bool has_glow = false;
  doc_material_instances(s, t, [&](MaterialInstance* look) {
    if (stage_mi_has_param(look, "glowing")) has_glow = true;
  });
  if (!has_glow) return;
  const float shine = (float)doc_number(d, layer, "emissive", now, 0);
  doc_material_instances(s, t, [&](MaterialInstance* look) {
    if (stage_mi_has_param(look, "glowing"))
      stage_param_float(look, "glowing", shine);
  });
}

}  // namespace motolii
