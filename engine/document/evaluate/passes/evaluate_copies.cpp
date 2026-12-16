// Copy placement, distance-sorted blend order, and per-copy material evaluation.
#include "document/evaluate/passes/evaluate_copies.h"

#include <math/mat4.h>
#include <math/vec2.h>
#include <math/vec3.h>
#include <math/vec4.h>

#include <algorithm>
#include <cstddef>
#include <cstdint>
#include <cstdlib>
#include <sstream>
#include <string>
#include <vector>

#include "base/color.h"
#include "community/absent_motion/absent_motion.h"
#include "shelf/fx_entry.h"
#include "document/card_table.h"
#include "document/document.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/passes/evaluate_materials.h"
#include "document/evaluate/material.h"
#include "document/evaluate/place.h"
#include "document/evaluate/relations.h"
#include "document/evaluate/shown.h"
#include "document/evaluate/value_at.h"
#include "document/kinds.h"
#include "media/video/video_layer.h"
#include "stage/canvas/canvas_cache.h"
#include "stage/render/gltf_model.h"
#include "stage/render/render_draw.h"
#include "stage/render/render_stage.h"

namespace motolii {

namespace math = filament::math;
using filament::MaterialInstance;
using filament::math::float2;
using filament::math::float3;
using filament::math::float4;
using filament::math::mat4f;

namespace {

float3 srgb_to_linear3(float r, float g, float b) {
  return {srgb_to_linear_channel(r), srgb_to_linear_channel(g),
          srgb_to_linear_channel(b)};
}

float4 hex_to_linear_wash(double colour) {
  const long hex = (long)colour;
  return {srgb_to_linear3((float)((hex >> 16) & 255) / 255.f,
                          (float)((hex >> 8) & 255) / 255.f,
                          (float)(hex & 255) / 255.f),
          1.f};
}

template <class Pool>
MaterialInstance* ensure_copy_mi(Stage& s, Pool& pool, utils::Entity ent,
                                 size_t prim, MaterialInstance* proto) {
  MaterialInstance*& mi = pool[ent.getId()];
  if (!mi) {
    mi = stage_mi_duplicate(proto);
    stage_entity_set_material_at(s, ent, prim, mi);
  }
  return mi;
}

void copies_ordered_by_distance(Stage& s, const DocShownLayer& t, const Mesh* m,
                                const std::vector<float>& far) {
  std::vector<size_t> order(far.size());
  for (size_t k = 0; k < order.size(); ++k) order[k] = k;
  std::stable_sort(order.begin(), order.end(),
                   [&](size_t a, size_t b) { return far[a] > far[b]; });
  const uint16_t stride = std::max<uint16_t>(1, t.blendStride);
  const uint16_t subMax = (uint16_t)(stride - 1);
  std::vector<uint16_t> place_of(far.size());
  for (size_t k = 0; k < order.size(); ++k)
    place_of[order[k]] =
        (uint16_t)(k * subMax / std::max<size_t>(1, order.size() - 1));
  for (const Stage::Renderable& made : s.renderables) {
    if (made.of != m || made.nth < 0 || (size_t)made.nth >= place_of.size())
      continue;
    const uint16_t ord = (uint16_t)std::min<size_t>(
        32767, (size_t)t.lies * stride + place_of[(size_t)made.nth]);
    for (size_t part = 0, parts = stage_entity_prim_count(s, made.thing);
         part < parts; ++part)
      stage_entity_set_blend_order(s, made.thing, part, ord);
  }
}

std::vector<float3> copy_fill_ramp(Doc& d, int layer, double now) {
  std::vector<float3> ramp;
  std::istringstream said(doc_word_at(d, layer, "copy_fill", now));
  for (std::string one; said >> one;) {
    if (one == "none") break;
    float rgba[4];
    if (!parse_hex_rgba(one, rgba)) rgba[0] = rgba[1] = rgba[2] = 0.f;
    ramp.push_back(srgb_to_linear3(rgba[0], rgba[1], rgba[2]));
  }
  // A single colour fills every copy uniformly via the 2+ stop ramp path.
  if (ramp.size() == 1) ramp.push_back(ramp[0]);
  return ramp;
}

struct CopyLooks {
  Doc& d;
  const int layer;
  const DocShownLayer& t;
  const double now;
  const std::vector<float3>& ramp;
  const int n;
  const double fadeTo;
  const bool clearLate;
  const bool sheetClear;
  const double ownClear;
  const double groupFactor;
  const bool fillCycle;
  const bool hasSignals;
};

void copy_filled(const CopyLooks& looks, const Stage::Renderable& made,
                 MaterialInstance* own) {
  const std::vector<float3>& ramp = looks.ramp;
  const float4 defaultWash = looks.t.drawn ? looks.t.drawn->wash : float4{0.f};
  if (made.many) {
    float4 colours[8] = {};
    for (size_t k = 0; k < ramp.size() && k < 8; ++k) colours[k] = float4{ramp[k], 1.f};
    stage_param_float4s(own, "ramp", colours, 8);
    stage_param_float4(
        own, "rampOf",
        ramp.size() >= 2
            ? float4{(float)made.nth, (float)looks.n,
                     (float)std::min<size_t>(ramp.size(), 8),
                     looks.fillCycle ? 1.f : 0.f}
            : float4{0.f});
    if (ramp.size() < 2) stage_param_float4(own, "wash", defaultWash);
    stage_param_float4(own, "copyFade",
                       float4{(float)looks.fadeTo, (float)looks.n, (float)made.nth,
                              looks.fadeTo != 1 ? 1.f : 0.f});
  } else if (ramp.size() >= 2 && looks.fillCycle) {
    stage_param_float4(own, "wash", float4{ramp[(size_t)made.nth % ramp.size()], 1.f});
  } else if (ramp.size() >= 2) {
    const double pick = looks.n > 1 ? (double)made.nth / (double)(looks.n - 1) : 0.0;
    const float along = (float)pick * (float)(ramp.size() - 1);
    const size_t i = std::min((size_t)along, ramp.size() - 2);
    stage_param_float4(own, "wash",
                       float4{mix(ramp[i], ramp[i + 1], along - (float)i), 1.f});
  } else if (looks.hasSignals) {
    // Signal-driven per-copy `fill` (e.g. index/field/wave OKLab morph).
    const std::string fw = doc_word_at(looks.d, looks.layer, "fill", looks.now);
    const size_t sp = fw.find(' ');
    const std::string_view tok = sp == std::string::npos
                                     ? std::string_view(fw)
                                     : std::string_view(fw).substr(0, sp);
    float rgba[4];
    stage_param_float4(
        own, "wash",
        parse_hex_rgba(tok, rgba, /*allow_alpha=*/true, /*allow_hash=*/true)
            ? float4{srgb_to_linear3(rgba[0], rgba[1], rgba[2]), 1.f}
            : defaultWash);
  } else {
    stage_param_float4(own, "wash", defaultWash);
  }
}

double copy_opacity(const CopyLooks& looks, const Stage::Renderable& made) {
  if (looks.sheetClear) return 1.0;
  if (looks.clearLate || looks.hasSignals) {
    const double at = looks.clearLate
                          ? looks.now - doc_delay(looks.d, looks.layer, made.nth)
                          : looks.now;
    return looks.groupFactor *
           std::clamp(doc_number(looks.d, looks.layer, "opacity", at, 1.0), 0.0, 1.0);
  }
  return looks.ownClear;
}

void copy_edge_looked(const CopyLooks& looks, const Stage::Renderable& made,
                      MaterialInstance* own, double opacity, double clear,
                      const mat4f* clipEye) {
  Stage& s = *looks.d.stage;
  if (!looks.t.drawn || !looks.t.drawn->edgeLook || made.many ||
      stage_entity_prim_count(s, made.thing) <= 1)
    return;
  MaterialInstance* edge = ensure_copy_mi(
      s, looks.d.copy_materials.edges, made.thing, 1, looks.t.drawn->edgeLook);
  if (looks.t.drawn->hollow && looks.ramp.size() >= 2)
    stage_param_float4(edge, "wash", stage_param_get_float4(own, "wash"));
  stage_param_float(edge, "opacity", (float)(opacity * std::clamp(clear, 0.0, 1.0)));
  if (clipEye) stage_param_mat4(edge, "matteEye3", *clipEye);
  stage_param_float4(edge, "matteUse", stage_param_get_float4(own, "matteUse"));
}

}  // namespace

CopyPlaces evaluate_copy_places(Doc& d, int layer, double now) {
  CopyPlaces places;
  places.place = mat4f(doc_place(d, layer, now));
  places.staggered = doc_staggered(d, layer, now);
  places.joins = doc_number(d, layer, "connect", 0, 0) != 0.0
                     ? doc_joins(d, layer, now)
                     : std::vector<math::mat4>{};
  return places;
}

void evaluate_copies_placed(Doc& d, int layer, DocShownLayer& t, const Mesh* m,
                            double now, bool solid, const CopyPlaces& places) {
  Stage& s = *d.stage;
  if (t.solid) {
    for (size_t nth = 0; nth < stage_solid_instance_count(t.solid); ++nth)
      solid_to(s, t.solid,
               nth || places.staggered
                   ? mat4f(doc_place(d, layer, now, 0, (int)nth, places.staggered))
                   : places.place,
               nth);
  } else if (doc_number(d, layer, "connect", 0, 0) != 0.0) {
    move(s, m, [&](int nth, const mat4f&) {
      return (size_t)nth < places.joins.size() ? mat4f(places.joins[(size_t)nth])
                                               : mat4f::scaling(float3{0.f});
    });
  } else {
    std::vector<float> far;
    float minZ = 1e30f, maxZ = -1e30f;
    const mat4f eye = mat4f(stage_cam_view(s.camera));
    const std::string fills = doc_word_at(d, layer, "copy_fill", now);
    // Ramp-coloured copies draw in copy order rather than depth order.
    const bool flatLayer = !solid && (fills.empty() || fills == "none");
    move(
        s, m,
        [&](int nth, const mat4f&) {
          const mat4f at =
              nth || places.staggered
                  ? mat4f(doc_place(d, layer, now, 0, nth, places.staggered))
                  : places.place;
          const float z = -(eye * at[3]).z;
          if ((size_t)nth >= far.size()) far.resize((size_t)nth + 1, 0.f);
          far[(size_t)nth] = z;
          minZ = std::min(minZ, z), maxZ = std::max(maxZ, z);
          return at;
        },
        flatLayer ? &eye : nullptr);
    if (far.size() > 1 && !solid && t.lies >= 0 && (maxZ - minZ) >= 1e-5f)
      copies_ordered_by_distance(s, t, m, far);
  }
}

void evaluate_scripted_copy_colours(Doc& d, int layer, DocShownLayer& t,
                                    const Mesh* m) {
  const auto told = d.place_cache.scripted.find(layer);
  if (told == d.place_cache.scripted.end() || !t.look || t.drawn || t.video) return;
  Stage& s = *d.stage;
  for (const Stage::Renderable& made : s.renderables) {
    if (made.of != m || made.matte || made.nth < 0 ||
        (size_t)made.nth >= told->second.copies.size() ||
        told->second.copies[(size_t)made.nth].colour < 0.0)
      continue;
    MaterialInstance* own =
        ensure_copy_mi(s, d.copy_materials.looks, made.thing, 0, t.look);
    stage_param_float4(own, "color",
                       hex_to_linear_wash(told->second.copies[(size_t)made.nth].colour));
  }
}

void evaluate_copy_looks(Doc& d, int layer, DocShownLayer& t, const Mesh* m,
                         double now, const LayerOpacity& layer_opacity) {
  MaterialInstance* main =
      t.video ? t.video->look : t.drawn ? t.drawn->look : nullptr;
  if (!main) return;
  Stage& s = *d.stage;
  const std::vector<float3> ramp = copy_fill_ramp(d, layer, now);
  const std::vector<float2>& letters =
      t.drawn ? t.drawn->letters : std::vector<float2>{};
  const auto scripted = d.place_cache.scripted.find(layer);
  const bool hasScripted = scripted != d.place_cache.scripted.end();
  const std::vector<AbsentCopy>& absent = doc_absent_copies(d, layer, now);
  const bool scriptedColour =
      hasScripted &&
      std::any_of(scripted->second.copies.begin(), scripted->second.copies.end(),
                  [](const ScriptCopy& c) { return c.colour >= 0.0; });
  const bool clears =
      (hasScripted &&
       std::any_of(scripted->second.copies.begin(), scripted->second.copies.end(),
                   [](const ScriptCopy& c) { return c.opacity != 1.0; })) ||
      std::any_of(absent.begin(), absent.end(),
                  [](const AbsentCopy& c) { return c.alpha < 0.999; });
  const double fadeTo =
      std::clamp(doc_number(d, layer, "copy_opacity_end", now, 1), 0.0, 1.0);
  const bool clearLate =
      !layer_opacity.sheetClear && doc_number(d, layer, "stagger", now, 0) > 0.0 &&
      (doc_key_times(d, layer, "opacity").size() > 1 || doc_has_signals(d, layer));
  const bool hasSignals = doc_has_signals(d, layer) && doc_members(d, layer) > 1;
  const std::string clipMode =
      t.drawn ? doc_word(d, layer, "text_clip") : std::string{};
  const bool hasTextClip =
      !letters.empty() && (clipMode == "line" || clipMode == "letter");
  if (ramp.size() < 2 && letters.empty() && !clears && !scriptedColour &&
      fadeTo == 1 && !clearLate && !hasSignals && !hasTextClip) {
    doc_copy_looks_off(d, m, main);
    return;
  }
  float2 clipHalf{0.5f};
  if (hasTextClip) doc_half(d, layer, &clipHalf);
  const int n = doc_members(d, layer);
  const bool fillCycle =
      ramp.size() >= 2 && doc_word_at(d, layer, "copy_fill_way", now) == "cycle";
  const float glowing = (float)doc_number(d, layer, "emissive", now, 0);
  const CopyLooks looks{d,
                        layer,
                        t,
                        now,
                        ramp,
                        n,
                        fadeTo,
                        clearLate,
                        layer_opacity.sheetClear,
                        layer_opacity.ownClear,
                        layer_opacity.groupFactor,
                        fillCycle,
                        hasSignals};
  struct CopyCtxGuard {
    DocCopyContext& slot;
    DocCopyContext prev;
    CopyCtxGuard(DocCopyContext& slot_, int idx, int cnt, const math::double3& p)
        : slot(slot_), prev(slot_) {
      slot = {idx, cnt, true, p};
    }
    ~CopyCtxGuard() { slot = prev; }
  };
  for (const Stage::Renderable& made : s.renderables) {
    if (made.of != m || made.matte) continue;
    CopyCtxGuard ctxGuard(
        d.copy_context, std::max(0, made.nth), n,
        math::double3{made.place[3].x, made.place[3].y, made.place[3].z});
    MaterialInstance* own =
        ensure_copy_mi(s, d.copy_materials.looks, made.thing, 0, main);
    copy_filled(looks, made, own);
    if (hasScripted && made.nth >= 0 &&
        (size_t)made.nth < scripted->second.copies.size() &&
        scripted->second.copies[(size_t)made.nth].colour >= 0.0)
      stage_param_float4(
          own, "wash",
          hex_to_linear_wash(scripted->second.copies[(size_t)made.nth].colour));
    mat4f clipEye{};
    bool setClipEye = false;
    if ((size_t)made.nth < letters.size()) {
      stage_param_float4(
          own, "window",
          float4{letters[(size_t)made.nth].x, letters[(size_t)made.nth].y,
                 t.drawn->lettersDown ? 2.f : 1.f, 0.f});
      const float4 mainUse = stage_param_get_float4(main, "matteUse");
      float4 mUse = stage_param_get_float4(own, "matteUse");
      if (hasTextClip) {
        const float2 l = letters[(size_t)made.nth];
        double x0 = -clipHalf.x, x1 = clipHalf.x;
        double y0 = -clipHalf.y, y1 = clipHalf.y;
        if (clipMode == "letter") {
          if (t.drawn->lettersDown) {
            y0 = (0.5 - (double)l.y) * 2.0 * clipHalf.y;
            y1 = (0.5 - (double)l.x) * 2.0 * clipHalf.y;
          } else {
            x0 = ((double)l.x - 0.5) * 2.0 * clipHalf.x;
            x1 = ((double)l.y - 0.5) * 2.0 * clipHalf.x;
          }
        } else if (t.drawn->lettersDown) {
          y0 = (0.5 - (double)l.y) * 2.0 * clipHalf.y;
          y1 = (0.5 - (double)l.x) * 2.0 * clipHalf.y;
        }
        const double cx = 0.5 * (x0 + x1), cy = 0.5 * (y0 + y1);
        const double hx = std::max(1e-5, 0.5 * (x1 - x0)),
                     hy = std::max(1e-5, 0.5 * (y1 - y0));
        const math::mat4 boxFromLocal =
            math::mat4::scaling(math::double3{1.0 / hx, 1.0 / hy, 1.0}) *
            math::mat4::translation(math::double3{-cx, -cy, 0.0});
        const math::mat4 rest = doc_place_rest(d, layer, now, made.nth);
        const double det =
            dot(rest[0].xyz, cross(rest[1].xyz, rest[2].xyz));
        if (std::isfinite(det) && std::fabs(det) > 1e-12) {
          clipEye = mat4f(boxFromLocal * inverse(rest));
          setClipEye = true;
          stage_param_mat4(own, "matteEye3", clipEye);
          mUse.w = 1.f;
        } else {
          mUse.w = mainUse.w;
        }
      } else {
        mUse.w = mainUse.w;
      }
      stage_param_float4(own, "matteUse", mUse);
    }
    const double clear =
        (hasScripted && (size_t)made.nth < scripted->second.copies.size()
             ? scripted->second.copies[(size_t)made.nth].opacity
             : 1.0) *
        ((size_t)made.nth < absent.size() ? absent[(size_t)made.nth].alpha : 1.0);
    const double opacity = copy_opacity(looks, made);
    const double fade =
        n > 1 ? 1 + (fadeTo - 1) * (double)made.nth / (double)(n - 1) : 1.0;
    stage_param_float(own, "opacity",
                      (float)(opacity * std::clamp(clear, 0.0, 1.0) * fade));
    copy_edge_looked(looks, made, own, opacity, clear,
                     setClipEye ? &clipEye : nullptr);
    stage_param_float(own, "glowing",
                      hasSignals ? (float)doc_number(d, layer, "emissive", now, 0)
                                 : glowing);
  }
}

}  // namespace motolii
