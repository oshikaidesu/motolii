#include "document/evaluate/evaluate_clipping.h"

#include <filament/MaterialInstance.h>
#include <filament/Scene.h>
#include <filament/TransformManager.h>
#include <math/mat4.h>
#include <math/vec4.h>

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <map>
#include <string>
#include <vector>

#include "document/document.h"
#include "document/edit/arrange.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/material.h"
#include "document/evaluate/moment_fx.h"
#include "document/evaluate/place.h"
#include "document/evaluate/value_at.h"
#include "media/video_layer.h"
#include "stage/canvas/canvas_cache.h"
#include "stage/layer_effects/layer_fx.h"
#include "stage/render/render_layers.h"
#include "stage/render/render_stage.h"

namespace motolii {

using filament::MaterialInstance;
using filament::Scene;
using filament::math::float4;
using filament::math::mat4f;

namespace {

// Returns the top layer of each group made to mask, by the group's Null.
std::map<int, int> mask_group_tops(Doc& d, const std::vector<int>& lie) {
  std::map<int, int> tops;
  for (int layer : lie)
    if (const int g = (int)std::lround(doc_number(d, layer, "parent", 0, 0));
        g > 0)
      // The last layer laid in the group is its top.
      if (const std::string& how = doc_word(d, g, "group_mask");
          how == "mask" || how == "exclude")
        tops[g] = layer;
  return tops;
}

// Stops a material from being cut. With `there` true the material still
// exists, so it is also told to stop using its matte. A material that was
// made again is gone.
void unmatte(Stage& s, MaterialInstance* look, bool there) {
  if (!look) return;
  std::erase_if(s.cuts, [&](const Stage::Cut& c) { return c.look == look; });
  if (there) look->setParameter("matteUse", float4{0.f});
}

// Clears the shapes doc_unshape made that live in the matte's own scene, so a
// new matte can take its place. The matte index must be >= 0.
void drop_matte_shapes(Stage& s, int matte) {
  if (matte < 0 || matte >= (int)s.mattes.size()) return;
  Scene* sc = s.mattes[(size_t)matte].scene;
  if (!sc) return;
  doc_unshape(s, [sc](const Stage::Renderable& made) {
    return sc->hasEntity(made.thing);
  });
}

// Releases the matte of a layer that is no longer cut: clears the matte's own
// shapes, frees the matte slot (scene, view, offscreen texture, and any camera
// the matte made for itself), and leaves the cut record pointing at no slot.
// A later re-cut allocates a fresh slot, reusing the one just freed.
void matte_released(Stage& s, DocOnStage::Cut& cut, MaterialInstance* own) {
  std::erase_if(s.cuts,
                [&](const Stage::Cut& c) { return c.look == cut.look; });
  if (cut.look == own) cut.look->setParameter("matteUse", float4{0.f});
  drop_matte_shapes(s, cut.matte);
  release_matte(s, cut.matte);
  cut.look = nullptr, cut.from = 0, cut.by = nullptr, cut.matte = -1;
}

// Cuts a layer by the image of the layer `by` when that layer clips it and is a
// flat layer, and stops cutting it that way when not. Returns true when the
// layer is cut by that image, and false when a scissor rectangle is to clip it.
bool layer_matted(Doc& d, int layer, DocShownLayer& t, int by, bool clipped,
                  double invert, const std::string& matteMode, double now) {
  Stage& s = *d.stage;
  // When the clipping layer is a flat layer drawn by ThorVG, the layer is cut
  // by that layer's own image, like an After Effects alpha matte. Otherwise
  // it is cut by the upright box of what the clipping layer covers.
  const DocShownLayer* const a = clipped ? &d.on_stage.shown[by] : nullptr;
  const bool shaped =
      a && a->drawn && (t.drawn || t.video || t.look || t.solid);
  DocOnStage::Cut& cut = d.on_stage.cuts[layer];
  MaterialInstance* const base = t.video   ? t.video->look
                                 : t.drawn ? t.drawn->look
                                           : t.look;
  // With effects of its own, the sheet they made is cut after them, as After
  // Effects cuts a layer by its matte once its effects are applied.
  const auto fx = d.effects.layerFx.find(layer);
  MaterialInstance* const own =
      fx != d.effects.layerFx.end() && fx->second.look && !fx->second.solid
          ? fx->second.look
          : base;
  // A key describing how the layer is cut. It is set only for a layer that is
  // cut.
  const double feather = doc_number(d, layer, "clip_feather", now, 0);
  const std::string how =
      shaped
          ? matteMode + " " + std::to_string(invert) + " " +
                std::to_string(feather)
          : std::string();
  // The matte cuts by the post-effect image of the source layer when it has
  // effects, so that blurs, glows and other effects on the matte shape are
  // honoured. Without effects the base texture is used as before.
  const auto fx_by = d.effects.layerFx.find(by);
  // pic is only used when `shaped` is true (a && a->drawn), so guard here to
  // avoid dereferencing null a when clipped is false. thing_fx_seen can also
  // return null when the effect has not rendered yet, so fall back to the base
  // texture in that case.
  filament::Texture* const pic = [&]() -> filament::Texture* {
    if (!a || !a->drawn) return nullptr;
    if (fx_by != d.effects.layerFx.end()) {
      filament::Texture* t = thing_fx_seen(fx_by->second.st);
      return t ? t : (a->drawn->texture ? a->drawn->texture : white_point(s));
    }
    return a->drawn->texture ? a->drawn->texture : white_point(s);
  }();
  // When the clipping layer, the way of cutting, or the matte texture changed,
  // the matte takes the shape of that layer's image, at that layer's place.
  if (shaped && (cut.from != by || cut.by != a->drawn || cut.how != how ||
                 cut.tex != pic)) {
    // For solid, all material instances were matted; clear them all first.
    if (t.solid && cut.look) {
      doc_material_instances(
          s, t, [&](MaterialInstance* look) { unmatte(s, look, true); });
      cut.look = nullptr;
    }
    // Release what cut the material before.
    unmatte(s, cut.look, cut.look == base || cut.look == own);
    if (cut.matte >= 0) drop_matte_shapes(s, cut.matte);
    cut.matte = matte(s, a->drawn->sheet, {mat4f(doc_place(d, by, now))}, pic,
                      matteMode == "luma", 1.f, cut.matte);
    cut.from = by, cut.by = a->drawn, cut.tex = pic, cut.look = nullptr,
    cut.how = how;
  } else if (shaped && cut.matte >= 0 &&
             cut.matte < (int)s.mattes.size() && s.mattes[(size_t)cut.matte].scene) {
    // Keep animated mask/clipPath layers synchronized with the matte scene.
    Scene* sc = s.mattes[(size_t)cut.matte].scene;
    auto& tm = s.engine->getTransformManager();
    const mat4f placeBy = mat4f(doc_place(d, by, now));
    for (Stage::Renderable& r : s.renderables) {
      if (r.matte && sc->hasEntity(r.thing)) {
        r.place = placeBy;
        tm.setTransform(tm.getInstance(r.thing), placeBy);
      }
    }
  }
  if (shaped && cut.look != own && own && cut.matte >= 0) {
    // The material was made again, or its effects came or went. Release what
    // was cut before.
    unmatte(s, cut.look, false);
    unmatte(s, base, base && base != own),
        unmatte(s, t.drawn ? t.drawn->edgeLook : nullptr, own != base);
    matted(s, own, cut.matte, invert < 0.5, (float)feather),
        cut.look = own;
    // The edge material is cut too.
    if (own == base && t.drawn && t.drawn->edgeLook)
      matted(s, t.drawn->edgeLook, cut.matte, invert < 0.5, (float)feather);
  }
  if (shaped && t.solid && !own && cut.matte >= 0) {
    // Find the first material instance as a tracking sentinel.
    MaterialInstance* first = nullptr;
    doc_material_instances(s, t, [&](MaterialInstance* mi) {
      if (!first) first = mi;
    });
    if (cut.look != first) {
      // Solid was (re)created since the matte was last applied; re-apply to
      // all.
      doc_material_instances(
          s, t, [&](MaterialInstance* look) { unmatte(s, look, true); });
      doc_material_instances(s, t, [&](MaterialInstance* look) {
        matted(s, look, cut.matte, invert < 0.5, (float)feather);
      });
      cut.look = first;
    }
  }
  if (!shaped && cut.look) {
    if (t.solid && !own) {
      doc_material_instances(
          s, t, [&](MaterialInstance* look) { unmatte(s, look, true); });
      if (cut.matte >= 0) {
        drop_matte_shapes(s, cut.matte);
        release_matte(s, cut.matte);
      }
      cut.look = nullptr, cut.from = 0, cut.by = nullptr, cut.matte = -1;
    } else {
      if (t.solid) {
        doc_material_instances(
            s, t, [&](MaterialInstance* look) { unmatte(s, look, true); });
      }
      matte_released(s, cut, own);
    }
  }
  return shaped;
}

// Clips a layer to `box`, the upright rectangle its clipping layer covers, with
// Filament's scissor, or stops clipping it. A layer cut by an image (`shaped`)
// needs no scissor.
void layer_scissored(Stage& s, DocShownLayer& t, bool shaped, bool clipped,
                     const double* box) {
  const auto drop_scissor = [&](MaterialInstance* look) {
    std::erase_if(
        s.scissors,
        [look](const Stage::Scissor& sc) { return sc.look == look; });
    look->unsetScissor();
  };
  if (shaped) {
    if (t.clipped)
      doc_material_instances(s, t, drop_scissor), t.clipped = false;
  } else if (clipped || t.clipped) {
    doc_material_instances(s, t, [&](MaterialInstance* look) {
      if (clipped) {
        auto it = std::find_if(
            s.scissors.begin(), s.scissors.end(),
            [look](const Stage::Scissor& sc) { return sc.look == look; });
        if (it == s.scissors.end()) {
          Stage::Scissor sc;
          sc.look = look;
          for (int i = 0; i < 4; ++i) sc.box[i] = box[i];
          s.scissors.push_back(sc);
        } else {
          for (int i = 0; i < 4; ++i) it->box[i] = box[i];
        }
        apply_scissor(s, look, box, false);
      } else {
        drop_scissor(look);
      }
    });
    t.clipped = clipped;
  }
}

// Clips one layer by the top of its mask group, or by `before`, the layer
// shown before it.
void layer_clipped(Doc& d, int layer, DocShownLayer& t,
                   const std::map<int, int>& tops, int before, double now) {
  double box[4] = {0, 0, 0, 0};
  // Walk up the parent chain so nested groups inside a mask group are also
  // clipped by the mask group's top layer (without clipping the mask itself).
  int maskGroup = 0;
  int maskTop = 0;
  bool isMaskSelf = false;
  for (int cur = layer, depth = 0; cur > 0 && depth < 16; ++depth) {
    const int p = (int)std::lround(doc_number(d, cur, "parent", 0, 0));
    if (p <= 0 || p == cur) break;
    const auto it = tops.find(p);
    if (it != tops.end()) {
      if (it->second == cur) {
        isMaskSelf = (cur == layer);
        break;
      }
      maskGroup = p;
      maskTop = it->second;
      break;
    }
    cur = p;
  }
  const bool grouped = maskGroup > 0 && maskTop > 0 && !isMaskSelf;
  // The group's top is only a shape and is not seen
  if (isMaskSelf) {
    if (MaterialInstance* look = t.video   ? t.video->look
                                 : t.drawn ? t.drawn->look
                                           : nullptr)
      look->setParameter("opacity", 0.f);
    if (t.drawn && t.drawn->edgeLook)
      t.drawn->edgeLook->setParameter("opacity", 0.f);
  }
  const int by = grouped ? maskTop : before;
  const double invert =
      grouped ? (doc_word(d, maskGroup, "group_mask") == "exclude" ? 1.0 : 0.0)
              : doc_number(d, layer, "clip_invert", now, 0);
  const std::string ownMatte = doc_word(d, layer, "clip_matte");
  const std::string matteMode =
      !ownMatte.empty()
          ? ownMatte
          : (grouped ? doc_word(d, maskGroup, "clip_matte") : std::string());
  const bool clipped = t.in && by &&
                       (grouped || doc_number(d, layer, "clip", now, 0) > 0.5) &&
                       doc_covers(d, by, now, box);
  // Keep clip_feather available on the Blending card alongside clip/matte.
  if (t.in) doc_note_used(d.build_track, layer, "clip_feather");
  const bool shaped =
      layer_matted(d, layer, t, by, clipped, invert, matteMode, now);
  // Crop: cut the layer in from each side, as a share of its own upright box.
  // A photo bakes its crop into the rectangle its file fills (t.cropPath), so
  // it is not cut again here. When both clipped and cropped, intersect unless
  // an image/alpha matte (`shaped`) already handles the mask, in which case
  // keep the crop scissor intact.
  double crop[4];
  bool cropped = false;
  if (!t.cropPath) {
    const double cl = doc_number(d, layer, "crop_left", now, 0),
                 ct = doc_number(d, layer, "crop_top", now, 0),
                 cr = doc_number(d, layer, "crop_right", now, 0),
                 cb = doc_number(d, layer, "crop_bottom", now, 0);
    if (cl + ct + cr + cb > 0 && doc_covers(d, layer, now, crop)) {
      crop[0] += cl * crop[2];
      crop[1] += ct * crop[3];
      crop[2] = std::max(0.0, crop[2] * (1 - cl - cr));
      crop[3] = std::max(0.0, crop[3] * (1 - ct - cb));
      cropped = true;
    }
  }
  if (cropped && clipped && !shaped) {
    const double right = std::min(box[0] + box[2], crop[0] + crop[2]),
                 low = std::min(box[1] + box[3], crop[1] + crop[3]);
    box[0] = std::max(box[0], crop[0]);
    box[1] = std::max(box[1], crop[1]);
    box[2] = std::max(0.0, right - box[0]);
    box[3] = std::max(0.0, low - box[1]);
  } else if (cropped) {
    box[0] = crop[0], box[1] = crop[1], box[2] = crop[2], box[3] = crop[3];
  }
  layer_scissored(*d.stage, t, shaped && !cropped, clipped || cropped, box);
}

}  // namespace

// A clipped layer is seen only inside the frame of the layer before it. This
// uses Filament's scissor on the layer's materials, set to the rectangle that
// the previous layer covers now. When that layer is turned or leaning, the
// rectangle is the upright box around it.
// A group made to mask, through its Null's group_mask
// Group and Mask and Group and Exclude, works the same way. Its top layer is
// the shape and is not seen itself. The other layers in the group are seen
// inside it, or outside it to exclude.
void evaluate_clipping(const Evaluation& evaluation) {
  Doc& d = evaluation.d;
  const double now = evaluation.now;
  const std::vector<int>& lie = evaluation.lie;
  const std::map<int, int> tops = mask_group_tops(d, lie);
  int before = 0;
  for (int layer : lie) {
    const auto found = d.on_stage.shown.find(layer);
    if (found == d.on_stage.shown.end()) continue;
    DocShownLayer& t = found->second;
    if (t.camera || t.environment || !t.light.isNull()) continue;
    DocBuildTrackScope used_track(d.build_track, layer, nullptr, &t.used);
    layer_clipped(d, layer, t, tops, before, now);
    if (t.in) before = layer;
  }
}

}  // namespace motolii
