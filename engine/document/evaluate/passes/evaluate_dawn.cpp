// Pure Dawn 2D/2.5D compositor eligibility, matte batching, and quad emission.
#include "document/evaluate/passes/evaluate_dawn.h"

#include <math/mat4.h>
#include <math/vec3.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <functional>
#include <map>
#include <memory>
#include <sstream>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

#include "base/color.h"
#include "document/document.h"
#include "document/evaluate/camera.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/material.h"
#include "document/evaluate/moment_fx.h"
#include "document/evaluate/passes/evaluate_clipping.h"
#include "document/evaluate/place.h"
#include "document/evaluate/relations.h"
#include "document/evaluate/value_at.h"
#include "document/match/match_layers.h"
#include "gpu/dawn_compositor.h"
#include "media/video/video_layer.h"
#include "stage/canvas/canvas_cache.h"

namespace motolii {

namespace {

using filament::math::float3;
using filament::math::float4;
using filament::math::mat4f;

bool parse_dawn_blend_mode(const std::string& w, DawnBlendMode& out) {
  if (w.empty()) {
    out = DawnBlendMode::Normal;
    return true;
  }
  static constexpr std::pair<const char*, DawnBlendMode> kModes[] = {
      {"normal", DawnBlendMode::Normal},
      {"multiply", DawnBlendMode::Multiply},
      {"screen", DawnBlendMode::Screen},
      {"overlay", DawnBlendMode::Overlay},
      {"darken", DawnBlendMode::Darken},
      {"lighten", DawnBlendMode::Lighten},
      {"color_dodge", DawnBlendMode::ColorDodge},
      {"color_burn", DawnBlendMode::ColorBurn},
      {"hard_light", DawnBlendMode::HardLight},
      {"soft_light", DawnBlendMode::SoftLight},
      {"difference", DawnBlendMode::Difference},
      {"exclusion", DawnBlendMode::Exclusion},
      {"add", DawnBlendMode::Add},
      {"subtract", DawnBlendMode::Subtract},
  };
  for (const auto& [k, m] : kModes)
    if (w == k) {
      out = m;
      return true;
    }
  return false;
}

struct DawnMatteSrc {
  Canvas2D* drawn = nullptr;
  Video* video = nullptr;
  const Mesh* sheet = nullptr;
  mat4f world;
};

struct DawnLayerItem {
  Canvas2D* drawn = nullptr;
  Video* video = nullptr;
  ThingFx* layerFx = nullptr;
  const Mesh* sheet = nullptr;
  mat4f world;
  float opacity = 1.f;
  DawnBlendMode blend = DawnBlendMode::Normal;
  bool overlay = false, solid = false, usedAsMatte = false;
  std::array<float, 4> crop{0.f, 0.f, 0.f, 0.f};
  std::array<double, 4> scissorBox{0.0, 0.0, 0.0, 0.0};
  bool hasCrop = false;
  bool hasScissorBox = false;
  int matteBy = 0;
  DawnMatteMode matteMode = DawnMatteMode::None;
  std::vector<DawnMatteSrc> matteSources;
};

enum class DawnItemStatus { Skip, Eligible, FallbackFilament };

bool mesh_quad_bounds(const Mesh* sheet, float& cx, float& cy, float& hx,
                      float& hy) {
  if (!sheet || sheet->pos.size() < 4) return false;
  float minX = sheet->pos[0].x, maxX = minX;
  float minY = sheet->pos[0].y, maxY = minY;
  for (size_t k = 1; k < 4; ++k) {
    minX = std::min(minX, sheet->pos[k].x);
    maxX = std::max(maxX, sheet->pos[k].x);
    minY = std::min(minY, sheet->pos[k].y);
    maxY = std::max(maxY, sheet->pos[k].y);
  }
  cx = 0.5f * (minX + maxX);
  cy = 0.5f * (minY + maxY);
  hx = 0.5f * (maxX - minX);
  hy = 0.5f * (maxY - minY);
  return hx >= 1e-6f && hy >= 1e-6f;
}

bool build_dawn_quad(Canvas2D* drawn, const mat4f& world, const mat4f& viewProj,
                     bool usedAsMatte, DawnLayerQuad& out,
                     float4* outScreenBox = nullptr) {
  if (!drawn || !drawn->target || !drawn->sheet ||
      drawn->sheet->pos.size() < 4)
    return false;
  const float4 sb = (drawn->look && stage_mi_has_param(drawn->look, "screenBox"))
                        ? stage_param_get_float4(drawn->look, "screenBox")
                        : float4{0.f};
  if (sb.z > 1e-6f && sb.w > 1e-6f && std::isfinite(sb.x) &&
      std::isfinite(sb.y) && std::isfinite(sb.z) && std::isfinite(sb.w)) {
    const float hx = 1.f / sb.z, hy = 1.f / sb.w;
    if (!std::isfinite(hx) || !std::isfinite(hy)) return false;
    out.mvp[12] = 2.f * sb.x - 1.f + hx;
    out.mvp[13] = 1.f - 2.f * sb.y - hy;
    out.halfSize[0] = hx;
    out.halfSize[1] = hy;
    out.color = drawn->target;
    if (outScreenBox) *outScreenBox = sb;
    return true;
  }
  // Skip off-screen continuous vectors without dropping local-space fallback quads.
  if (drawn->vectorCulled && !usedAsMatte) return false;
  float cx, cy, hx, hy;
  if (!mesh_quad_bounds(drawn->sheet, cx, cy, hx, hy)) return false;
  const mat4f mvp = viewProj * world * mat4f::translation(float3{cx, cy, 0.f});
  std::memcpy(out.mvp, &mvp[0][0], sizeof(out.mvp));
  out.halfSize[0] = hx;
  out.halfSize[1] = hy;
  out.color = drawn->target;
  return true;
}

bool build_dawn_video_quad(Video* v, const mat4f& world, const mat4f& viewProj,
                           DawnLayerQuad& out) {
  WGPUTexture wtex = v ? video_current_wgpu(v) : nullptr;
  float cx, cy, hx, hy;
  if (!wtex || !mesh_quad_bounds(v->sheet, cx, cy, hx, hy)) return false;
  const mat4f mvp = viewProj * world * mat4f::translation(float3{cx, cy, 0.f});
  std::memcpy(out.mvp, &mvp[0][0], sizeof(out.mvp));
  out.halfSize[0] = hx;
  out.halfSize[1] = hy;
  out.color = wtex;
  out.chroma = wtex;
  out.nv12 = true;
  std::memcpy(out.filmRule, &v->rule[0][0], sizeof(out.filmRule));
  std::memcpy(out.chromaKey, &v->key.x, sizeof(out.chromaKey));
  out.keySoft[0] = v->keySoft.x;
  out.keySoft[1] = v->keySoft.y;
  out.uvQuarterTurns = static_cast<uint8_t>(v->turned & 3);
  return true;
}

bool is_common_layer_dawn_eligible(Doc& d, int layer, const DocShownLayer& t,
                                   double now) {
  return !(t.solid || t.shape || t.grains || t.sketch || t.pointsFx ||
           !t.deep.empty() || t.look != nullptr || doc_members(d, layer) != 1 ||
           !t.customMatFile.empty() || !doc_material(d, layer).empty() ||
           doc_word(d, layer, "fill") == "behind" ||
           doc_number(d, layer, "emissive", now, 0.0) > 1e-4 ||
           doc_number(d, layer, "connect", 0, 0) != 0.0);
}

bool is_layer_fx_dawn_eligible(Doc& d, Stage& s, filament::Scene* overlayScene,
                               int layer, const DocShownLayer& t,
                               const ThingFx& e, double now) {
  if (e.solid || e.shell || !e.solidFile.empty() || e.ownGrading || !e.sheet ||
      !e.view || e.st.rack.empty() || e.st.readsBehind || e.st.needsDepth() ||
      e.st.needsMesh() || doc_holds_fx(d, layer))
    return false;
  if (e.in && e.in != s.scene && e.in != overlayScene) return false;
  if (!is_common_layer_dawn_eligible(d, layer, t, now)) return false;
  if (t.drawn && (t.drawn->inLight || t.drawn->boxed.z > 0.f)) return false;
  if (t.video && t.video->inLight) return false;
  return true;
}

bool layer_has_overlay_renderable(Stage& s, Doc& d, int layer,
                                  const DocShownLayer& t) {
  if (const auto fxIt = d.effects.layerFx.find(layer);
      fxIt != d.effects.layerFx.end() && !fxIt->second.shell) {
    const ThingFx& e = fxIt->second;
    for (const Mesh* m : {e.sheet, e.solid}) {
      if (!m) continue;
      for (size_t ridx : stage_renderables_for(s, m)) {
        const Stage::Renderable& r = s.renderables[ridx];
        if (!r.matte && stage_entity_layer_mask(s, r.thing) == 0x04)
          return true;
      }
    }
    return false;
  }
  bool hasOv = false;
  doc_entities(s, t, [&](utils::Entity ent) {
    if (!hasOv && stage_entity_layer_mask(s, ent) == 0x04) hasOv = true;
  });
  return hasOv;
}

size_t count_layer_scissors(const Stage& s, const DocShownLayer& shown,
                            filament::MaterialInstance* fxLook,
                            std::array<double, 4>* outBox) {
  filament::MaterialInstance* const baseLook =
      shown.video ? shown.video->look : (shown.drawn ? shown.drawn->look : nullptr);
  size_t count = 0;
  for (const Stage::Scissor& sc : s.scissors) {
    if ((baseLook && sc.look == baseLook) || (fxLook && sc.look == fxLook)) {
      if (count == 0 && outBox)
        *outBox = {sc.box[0], sc.box[1], sc.box[2], sc.box[3]};
      ++count;
    }
  }
  return count;
}

bool populate_dawn_clip_sources(const Evaluation& evaluation,
                                const std::vector<DocClipSpec>& clips,
                                DawnLayerItem& entry) {
  const DocClipSpec& clip = clips.front();
  if (clips.size() > 1 || clip.feather > 0.001) return false;
  Doc& d = evaluation.d;
  const double now = evaluation.now;
  auto pushSrc = [&](int id) -> bool {
    if (d.effects.layerFx.count(id)) return false;
    const auto it = d.on_stage.shown.find(id);
    if (it == d.on_stage.shown.end() || !it->second.in) return true;
    const DocShownLayer& ms = it->second;
    if (doc_members(d, id) != 1 || !ms.drawn) return false;
    if (!ms.drawn->target || !ms.drawn->sheet ||
        ms.drawn->sheet->pos.size() < 4 || ms.drawn->cut ||
        ms.drawn->boxed.z > 0.f || ms.drawn->edgeLook != nullptr)
      return false;
    entry.matteSources.push_back(
        {ms.drawn, nullptr, ms.drawn->sheet, mat4f(doc_place(d, id, now))});
    return true;
  };
  if (!doc_is_null_group(d, clip.by)) {
    if (!pushSrc(clip.by)) return false;
  } else {
    for (int id : evaluation.lie)
      if (id != clip.by && !doc_is_null_group(d, id) &&
          doc_is_descendant_of(d, id, clip.by) && !pushSrc(id))
        return false;
  }
  if (entry.matteSources.empty()) return false;
  const bool luma = clip.matteMode == "luma", inv = clip.invert >= 0.5;
  entry.matteBy = clip.by;
  entry.matteMode = luma ? (inv ? DawnMatteMode::LumaInv : DawnMatteMode::Luma)
                         : (inv ? DawnMatteMode::AlphaInv : DawnMatteMode::Alpha);
  return true;
}

// Assigns the renderable source (layerFx, video, or Canvas2D) to `entry`.
// Returns 1 = ok, 0 = skip empty text layer, -1 = require Filament.
int assign_dawn_layer_source(Doc& d, Stage& s, filament::Scene* overlayScene,
                             const EvaluatedLayer& item, ThingFx* fx,
                             double now, DawnLayerItem& entry, bool& isVideo) {
  const int layer = item.layer;
  const DocShownLayer& t = *item.shown;
  isVideo = !fx && (t.video != nullptr);
  if (fx) {
    if (!is_layer_fx_dawn_eligible(d, s, overlayScene, layer, t, *fx, now))
      return -1;
    entry.layerFx = fx;
    entry.sheet = fx->sheet;
    entry.solid = item.solid && fx->world;
    return 1;
  }
  if (!is_common_layer_dawn_eligible(d, layer, t, now) ||
      (t.scene && t.scene != s.scene && t.scene != overlayScene))
    return -1;
  if (isVideo) {
    if (t.drawn || !t.video->sheet || t.video->sheet->pos.size() < 4 ||
        t.video->hasAlpha || t.video->inLight ||
        video_current_wgpu(t.video) == nullptr)
      return -1;
    entry.video = t.video;
    entry.sheet = t.video->sheet;
  } else {
    if (!t.drawn && !t.solid && !t.shape && doc_word(d, layer, "kind") == "text")
      return 0;
    if (!t.drawn || !t.drawn->target || !t.drawn->sheet ||
        t.drawn->sheet->pos.size() < 4)
      return -1;
    const Canvas2D& dr = *t.drawn;
    if (dr.cut || dr.boxed.z > 0.f || dr.inLight || dr.fx.bevel || dr.fx.thick ||
        dr.fx.split || !dr.letters.empty() || dr.edgeLook != nullptr ||
        dr.wash.w > 1e-4f)
      return -1;
    entry.drawn = t.drawn;
    entry.sheet = dr.sheet;
  }
  entry.solid = item.solid;
  return 1;
}

// Resolves crop parameters into `entry`. Returns 1 = ok, 0 = skip, -1 = fallback.
int resolve_dawn_layer_crop(Doc& d, Stage& s, int layer, const DocShownLayer& t,
                            filament::MaterialInstance* fxLook,
                            const filament::Camera* evalCam,
                            const mat4f& evalView, bool isVideo, double now,
                            DawnLayerItem& entry, size_t& coveredScissors) {
  const double clRaw = doc_number(d, layer, "crop_left", now, 0.0);
  const double ctRaw = doc_number(d, layer, "crop_top", now, 0.0);
  const double crRaw = doc_number(d, layer, "crop_right", now, 0.0);
  const double cbRaw = doc_number(d, layer, "crop_bottom", now, 0.0);
  if (t.cropPath || (clRaw + ctRaw + crRaw + cbRaw <= 0.0))
    return count_layer_scissors(s, t, fxLook, nullptr) > 0 ? -1 : 1;
  if (clRaw < 0.0 || ctRaw < 0.0 || crRaw < 0.0 || cbRaw < 0.0) return -1;
  const double cl = std::clamp(clRaw, 0.0, 1.0);
  const double ct = std::clamp(ctRaw, 0.0, 1.0);
  const double cr = std::clamp(crRaw, 0.0, 1.0);
  const double cb = std::clamp(cbRaw, 0.0, 1.0);
  std::array<double, 4> scBox{};
  const size_t layerScissors = count_layer_scissors(s, t, fxLook, &scBox);
  if (cl + cr >= 1.0 || ct + cb >= 1.0) {
    coveredScissors += layerScissors;
    return 0;
  }
  if (isVideo && (t.video->turned & 3) != 0) return -1;
  // Require view-aligned axes without flip so quad UV crop matches viewport AABB crop.
  const mat4f mv = evalCam ? (evalView * entry.world) : entry.world;
  if (mv[0].x <= 1e-6f || mv[1].y <= 1e-6f || std::fabs(mv[0].y) >= 1e-4f ||
      std::fabs(mv[1].x) >= 1e-4f || std::fabs(mv[0].z) >= 1e-4f ||
      std::fabs(mv[1].z) >= 1e-4f)
    return -1;
  entry.crop = {(float)cl, (float)ct, (float)cr, (float)cb};
  entry.hasCrop = true;
  if (layerScissors > 0) {
    entry.scissorBox = scBox;
    entry.hasScissorBox = true;
  }
  coveredScissors += layerScissors;
  return 1;
}

DawnItemStatus build_dawn_layer_item(
    const Evaluation& evaluation, const EvaluatedLayer& item,
    filament::Scene* overlayScene, const filament::Camera* evalCam,
    const mat4f& evalView, const std::map<int, int>& tops,
    const std::map<int, int>& beforeOf, size_t& coveredScissors,
    DawnLayerItem& entry) {
  Doc& d = evaluation.d;
  Stage& s = evaluation.s;
  const double now = evaluation.now;
  if (!item.shown) return DawnItemStatus::Skip;
  const int layer = item.layer;
  const DocShownLayer& t = *item.shown;
  const auto fxIt = d.effects.layerFx.find(layer);
  ThingFx* const fx = fxIt != d.effects.layerFx.end() ? &fxIt->second : nullptr;
  filament::MaterialInstance* const fxLook = fx ? fx->look : nullptr;
  if (!item.on) {
    coveredScissors += count_layer_scissors(s, t, fxLook, nullptr);
    return DawnItemStatus::Skip;
  }
  if (t.camera || t.environment) return DawnItemStatus::Skip;
  if (!t.light.isNull()) return DawnItemStatus::FallbackFilament;
  if (doc_is_null_group(d, layer))
    return fx ? DawnItemStatus::FallbackFilament : DawnItemStatus::Skip;

  entry = DawnLayerItem{};
  bool isVideo = false;
  const int srcStatus = assign_dawn_layer_source(
      d, s, overlayScene, item, fx, now, entry, isVideo);
  if (srcStatus <= 0)
    return srcStatus == 0 ? DawnItemStatus::Skip
                          : DawnItemStatus::FallbackFilament;

  const DocSample bSample = doc_sample(d, layer, "blend", EvalCtx{now}, 0.0);
  if ((bSample.is_word && bSample.blending() &&
       bSample.how != Transition::Step && bSample.a_word != bSample.b_word) ||
      !parse_dawn_blend_mode(bSample.is_word ? bSample.word() : std::string(),
                             entry.blend))
    return DawnItemStatus::FallbackFilament;

  const std::vector<DocClipSpec> clips =
      doc_resolve_clips(d, layer, tops, beforeOf, now);
  const DocClipSpec clip = clips.empty() ? DocClipSpec{} : clips.front();
  if (clip.isMaskSelf) {
    coveredScissors += count_layer_scissors(s, t, fxLook, nullptr);
    return DawnItemStatus::Skip;
  }
  entry.world = mat4f(doc_place(d, layer, now));
  if (clip.active && !populate_dawn_clip_sources(evaluation, clips, entry))
    return DawnItemStatus::FallbackFilament;

  const double groupFactor =
      doc_absent_opacity(d, layer, now) * doc_group_opacity(d, layer, now);
  const double onion = d.working_camera.onion_opacity(t.space);
  entry.opacity = (float)std::clamp(
      doc_number(d, layer, "opacity", now, 1.0) * groupFactor * onion, 0.0, 1.0);
  if (entry.opacity < 0.004f) {
    coveredScissors += count_layer_scissors(s, t, fxLook, nullptr);
    return DawnItemStatus::Skip;
  }

  const int cropStatus = resolve_dawn_layer_crop(
      d, s, layer, t, fxLook, evalCam, evalView, isVideo, now, entry,
      coveredScissors);
  if (cropStatus <= 0)
    return cropStatus == 0 ? DawnItemStatus::Skip
                           : DawnItemStatus::FallbackFilament;

  for (size_t ridx : stage_renderables_for(s, entry.sheet)) {
    const Stage::Renderable& r = s.renderables[ridx];
    if (r.matte)
      entry.usedAsMatte = true;
    else if (stage_entity_layer_mask(s, r.thing) == 0x04)
      entry.overlay = true;
  }
  return DawnItemStatus::Eligible;
}

DawnCompositor* ensure_dawn_compositor(Stage& s) {
  if (!s.compositor || s.compositorHost != s.dawn) {
    s.dawnMatteTex.reset();
    s.dawnMatteW = s.dawnMatteH = 0;
    s.compositor.reset();
    s.compositorHost = s.dawn;
    s.compositor = std::make_unique<DawnCompositor>();
  }
  return s.compositor.get();
}

void sort_dawn_solid_runs(const std::vector<DawnLayerItem>& items,
                          const mat4f& view, std::vector<size_t>& order) {
  order.resize(items.size());
  for (size_t i = 0; i < order.size(); ++i) order[i] = i;
  auto depthOf = [&](size_t idx) -> float {
    const float z = -(view * items[idx].world[3]).z;
    return std::isfinite(z) ? z : 0.f;
  };
  for (size_t a = 0; a < order.size();) {
    if (items[order[a]].overlay || !items[order[a]].solid) {
      ++a;
      continue;
    }
    size_t b = a + 1;
    while (b < order.size() && !items[order[b]].overlay && items[order[b]].solid)
      ++b;
    if (b - a > 1) {
      float minZ = 1e30f, maxZ = -1e30f;
      for (size_t k = a; k < b; ++k) {
        const float z = depthOf(order[k]);
        minZ = std::min(minZ, z);
        maxZ = std::max(maxZ, z);
      }
      if (maxZ - minZ > 1e-4f) {
        std::stable_sort(order.begin() + (long)a, order.begin() + (long)b,
                         [&](size_t l, size_t r) {
                           return depthOf(l) > depthOf(r);
                         });
      }
    }
    a = b;
  }
}

bool render_dawn_batch_matte(Stage& s, const DawnLayerItem& firstItem,
                             const mat4f& viewProj, uint32_t w, uint32_t h,
                             std::vector<DawnLayerQuad>& matteQuads,
                             WGPUTexture& outMatteTex) {
  outMatteTex = nullptr;
  if (firstItem.matteBy == 0) return true;
  if (!s.dawnMatteTex || s.dawnMatteW != w || s.dawnMatteH != h) {
    WGPUTexture mt = s.dawn->create_texture(
        w, h, WGPUTextureFormat_RGBA8Unorm,
        WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding |
            WGPUTextureUsage_CopySrc,
        "dawn_comp_matte");
    if (!mt) return false;
    s.dawnMatteTex.reset(mt, s.dawn.get());
    s.dawnMatteW = w;
    s.dawnMatteH = h;
  }
  matteQuads.clear();
  for (const DawnMatteSrc& ms : firstItem.matteSources) {
    DawnLayerQuad mq{};
    if (ms.video) {
      if (!build_dawn_video_quad(ms.video, ms.world, viewProj, mq)) return false;
      matteQuads.push_back(mq);
    } else if (build_dawn_quad(ms.drawn, ms.world, viewProj, true, mq)) {
      matteQuads.push_back(mq);
    }
  }
  if (!s.compositor->render_matte(*s.dawn, s.dawnMatteTex.get(), w, h,
                                  matteQuads.data(), matteQuads.size()))
    return false;
  outMatteTex = s.dawnMatteTex.get();
  return true;
}

// Maps stage-space scissor into quad UV [0, 1] crop. 1 = ok, 0 = clipped out, -1 = fail.
int apply_dawn_quad_crop(const Stage& s, const DawnLayerItem& it,
                         const float4& sb, uint32_t w, uint32_t h,
                         bool deskMode, DawnLayerQuad& q) {
  double uv[4];
  if (!it.hasScissorBox ||
      !stage_scissor_to_uv(s, it.scissorBox.data(), w, h, deskMode, uv))
    return -1;
  double qx = 0.0, qy = 0.0, invW = 0.0, invH = 0.0;
  if (sb.z > 1e-6f && sb.w > 1e-6f) {
    qx = sb.x;
    qy = sb.y;
    invW = sb.z;
    invH = sb.w;
  } else {
    const float hx = q.halfSize[0], hy = q.halfSize[1];
    const float* m = q.mvp;
    const double tlW = m[3] * -hx + m[7] * hy + m[15];
    const double brW = m[3] * hx + m[7] * -hy + m[15];
    if (tlW <= 1e-4 || brW <= 1e-4) return -1;
    const double qx0 = 0.5 * (m[0] * -hx + m[4] * hy + m[12]) / tlW + 0.5;
    const double qy0 = 0.5 - 0.5 * (m[1] * -hx + m[5] * hy + m[13]) / tlW;
    const double qx1 = 0.5 * (m[0] * hx + m[4] * -hy + m[12]) / brW + 0.5;
    const double qy1 = 0.5 - 0.5 * (m[1] * hx + m[5] * -hy + m[13]) / brW;
    if (qx1 - qx0 <= 1e-6 || qy1 - qy0 <= 1e-6) return -1;
    qx = qx0;
    qy = qy0;
    invW = 1.0 / (qx1 - qx0);
    invH = 1.0 / (qy1 - qy0);
  }
  const float u0 = (float)((uv[0] - qx) * invW);
  const float u1 = (float)((uv[2] - qx) * invW);
  const float v0 = (float)((uv[1] - qy) * invH);
  const float v1 = (float)((uv[3] - qy) * invH);
  if (u0 >= u1 || v0 >= v1 || u1 <= 0.f || u0 >= 1.f || v1 <= 0.f || v0 >= 1.f)
    return 0;
  q.crop[0] = std::clamp(u0, 0.f, 1.f);
  q.crop[1] = std::clamp(v0, 0.f, 1.f);
  q.crop[2] = std::clamp(1.f - u1, 0.f, 1.f);
  q.crop[3] = std::clamp(1.f - v1, 0.f, 1.f);
  return 1;
}

bool emit_dawn_batch_quad(const Stage& s, const DawnLayerItem& it,
                          const mat4f& viewProj, WGPUTexture matteTex,
                          uint32_t w, uint32_t h, bool deskMode,
                          std::vector<DawnLayerQuad>& batchQuads) {
  DawnLayerQuad q{};
  float4 sb{0.f};
  if (it.layerFx) {
    if (it.layerFx->culled) return true;
    if (deskMode && s.vizOver && !it.layerFx->world) return false;
    WGPUTexture fxTex =
        it.layerFx->st.outSlot ? it.layerFx->st.outSlot->wgpu() : nullptr;
    if (!fxTex) return false;
    q.color = fxTex;
    q.linearInput = true;
    q.halfSize[0] = 1.f;
    q.halfSize[1] = 1.f;
    if (it.layerFx->world) {
      const mat4f mvp = viewProj * it.layerFx->worldSheet;
      std::memcpy(q.mvp, &mvp[0][0], sizeof(q.mvp));
    } else {
      std::memcpy(q.mvp, &it.layerFx->clipPlace[0][0], sizeof(q.mvp));
    }
  } else if (it.video) {
    if (!build_dawn_video_quad(it.video, it.world, viewProj, q)) return false;
  } else if (!build_dawn_quad(it.drawn, it.world, viewProj, it.usedAsMatte, q,
                              &sb)) {
    return true;
  }
  if (it.hasCrop) {
    const int cs = apply_dawn_quad_crop(s, it, sb, w, h, deskMode, q);
    if (cs < 0) return false;
    if (cs == 0) return true;
  }
  q.tint[0] = q.tint[1] = q.tint[2] = q.tint[3] = it.opacity;
  q.blend = it.blend;
  q.matte = matteTex;
  q.matteMode = matteTex ? it.matteMode : DawnMatteMode::None;
  batchQuads.push_back(q);
  return true;
}

bool compose_dawn_frame(Stage& s, const std::vector<DawnLayerItem>& items,
                        bool clearBg, const std::array<float, 4>& bgClear,
                        bool hasSolidBg, WGPUTexture target, uint32_t w,
                        uint32_t h, bool deskMode) {
  const filament::Camera* cam = s.camera ? s.camera : s.film;
  if (!cam || !target || !w || !h || !s.dawn) return false;
  for (const DawnLayerItem& it : items) {
    if (stage_renderables_for(s, it.sheet).empty()) return false;
    for (const DawnMatteSrc& ms : it.matteSources)
      if (stage_renderables_for(s, ms.sheet).empty()) return false;
  }
  if (s.continuousRasterize) {
    const StageViewport vp{0, 0, w, h};
    if (s.scene) s.continuousRasterize(s, s.scene, *cam, vp);
    if (s.hasOverlay && s.view_overlay)
      if (filament::Scene* ovSc = stage_view_get_scene(s.view_overlay))
        s.continuousRasterize(s, ovSc, *cam, vp);
  }
  if (!ensure_dawn_compositor(s)) return false;

  const mat4f view(stage_cam_view(cam));
  const mat4f viewProj(stage_cam_proj(cam) * stage_cam_view(cam));
  std::vector<size_t> order;
  sort_dawn_solid_runs(items, view, order);

  float clearCol[4] = {};
  if (clearBg && hasSolidBg && !s.transparentStage)
    std::memcpy(clearCol, bgClear.data(), sizeof(clearCol));
  if (order.empty()) {
    if (!clearBg) return true;
    DawnComposePass pass{target, w, h, true};
    std::memcpy(pass.clearColor, clearCol, sizeof(clearCol));
    return s.compositor->compose(*s.dawn, pass);
  }

  bool needClear = clearBg;
  std::vector<DawnLayerQuad> batchQuads, matteQuads;
  for (size_t i = 0; i < order.size();) {
    const int matteKey = items[order[i]].matteBy;
    size_t j = i + 1;
    while (j < order.size() && items[order[j]].matteBy == matteKey) ++j;

    WGPUTexture matteTex = nullptr;
    if (!render_dawn_batch_matte(s, items[order[i]], viewProj, w, h, matteQuads,
                                 matteTex))
      return false;

    batchQuads.clear();
    for (size_t k = i; k < j; ++k) {
      if (!emit_dawn_batch_quad(s, items[order[k]], viewProj, matteTex, w, h,
                                deskMode, batchQuads))
        return false;
    }
    if (needClear || !batchQuads.empty()) {
      DawnComposePass pass{target, w, h, needClear};
      std::memcpy(pass.clearColor, clearCol, sizeof(clearCol));
      pass.layers = batchQuads.data();
      pass.layerCount = batchQuads.size();
      if (!s.compositor->compose(*s.dawn, pass)) return false;
      needClear = false;
    }
    i = j;
  }
  return true;
}

std::function<bool(WGPUTexture, uint32_t, uint32_t, bool)> make_dawn_compose_fn(
    Stage& s, std::vector<DawnLayerItem> items, bool clearBg,
    std::array<float, 4> bgClear, bool hasSolidBg) {
  return [&s, items = std::move(items), clearBg, bgClear, hasSolidBg](
             WGPUTexture target, uint32_t w, uint32_t h,
             bool deskMode) -> bool {
    return compose_dawn_frame(s, items, clearBg, bgClear, hasSolidBg, target, w,
                              h, deskMode);
  };
}

bool parse_dawn_solid_bg(Doc& d, const Stage& s, const std::string& behindMode,
                         double now, std::array<float, 4>& bgClear,
                         bool& hasSolidBg) {
  bgClear = {};
  hasSolidBg = false;
  if (s.transparentStage || behindMode == "none") return true;
  const std::string bgWord = doc_env_word(d, "background", now);
  if (bgWord.empty()) return true;
  std::istringstream tokens(bgWord);
  std::string tok, extra;
  if (!(tokens >> tok) || (tokens >> extra)) return false;
  const size_t mark = tok.find('@');
  const std::string_view hex =
      mark == std::string::npos ? std::string_view(tok)
                                : std::string_view(tok).substr(0, mark);
  float rgba[4] = {};
  if (!parse_hex_rgba(hex, rgba)) return false;
  bgClear = {rgba[0] * rgba[3], rgba[1] * rgba[3], rgba[2] * rgba[3], rgba[3]};
  hasSolidBg = true;
  return true;
}

bool try_prepare_full_dawn(const Evaluation& evaluation,
                           filament::Scene* overlayScene,
                           const filament::Camera* evalCam,
                           const mat4f& evalView,
                           const std::map<int, int>& tops,
                           const std::map<int, int>& beforeOf) {
  Doc& d = evaluation.d;
  Stage& s = evaluation.s;
  const double now = evaluation.now;
  if (d.camera.blurred || !s.once.empty() || s.over != nullptr ||
      !d.look.viewApplied.empty())
    return false;
  if (d.effects.layerFx.empty() && (!s.aim.empty() || !s.before.empty()))
    return false;
  for (const auto& [fxLayer, fx] : d.effects.layerFx) {
    const auto shIt = d.on_stage.shown.find(fxLayer);
    if (shIt == d.on_stage.shown.end()) return false;
    if (shIt->second.in &&
        !is_layer_fx_dawn_eligible(d, s, overlayScene, fxLayer, shIt->second,
                                   fx, now))
      return false;
  }
  const std::string tmWord = doc_env_word(d, "tone_mapping", now);
  if (!tmWord.empty() && tmWord != "pbr_neutral" && tmWord != "linear")
    return false;
  const std::string behindMode = doc_env_word(d, "behind", now);
  if (!behindMode.empty() && behindMode != "colour" && behindMode != "none")
    return false;

  std::array<float, 4> bgClear{};
  bool hasSolidBg = false;
  if (!parse_dawn_solid_bg(d, s, behindMode, now, bgClear, hasSolidBg))
    return false;

  size_t coveredScissors = 0;
  std::vector<DawnLayerItem> items;
  items.reserve(evaluation.lies.size());
  for (const EvaluatedLayer& item : evaluation.lies) {
    DawnLayerItem entry{};
    const DawnItemStatus st = build_dawn_layer_item(
        evaluation, item, overlayScene, evalCam, evalView, tops, beforeOf,
        coveredScissors, entry);
    if (st == DawnItemStatus::FallbackFilament) return false;
    if (st == DawnItemStatus::Eligible) items.push_back(std::move(entry));
  }
  if (coveredScissors != s.scissors.size()) return false;

  std::stable_partition(items.begin(), items.end(),
                        [](const DawnLayerItem& it) { return !it.overlay; });
  s.dawnCompose = make_dawn_compose_fn(s, std::move(items), /*clearBg=*/true,
                                       bgClear, hasSolidBg);
  return true;
}

void try_prepare_overlay_dawn(const Evaluation& evaluation,
                              filament::Scene* overlayScene,
                              const filament::Camera* evalCam,
                              const mat4f& evalView,
                              const std::map<int, int>& tops,
                              const std::map<int, int>& beforeOf) {
  Doc& d = evaluation.d;
  Stage& s = evaluation.s;
  if (!s.hasOverlay) return;
  std::vector<DawnLayerItem> overlayItems;
  size_t unusedScissors = 0;
  for (const EvaluatedLayer& item : evaluation.lies) {
    if (!item.shown || !item.on ||
        !layer_has_overlay_renderable(s, d, item.layer, *item.shown))
      continue;
    DawnLayerItem entry{};
    const DawnItemStatus st = build_dawn_layer_item(
        evaluation, item, overlayScene, evalCam, evalView, tops, beforeOf,
        unusedScissors, entry);
    if (st == DawnItemStatus::FallbackFilament) return;
    if (st == DawnItemStatus::Eligible) {
      if (entry.layerFx && !entry.layerFx->world && s.vizOver) return;
      overlayItems.push_back(std::move(entry));
    }
  }
  if (!overlayItems.empty()) {
    s.hasOverlay = false;
    s.dawnOverlay = make_dawn_compose_fn(s, std::move(overlayItems),
                                         /*clearBg=*/false, {}, false);
  }
}

}  // namespace

void prepare_dawn_compose(const Evaluation& evaluation) {
  Doc& d = evaluation.d;
  Stage& s = evaluation.s;
  const double now = evaluation.now;
  s.dawnCompose = nullptr;
  s.dawnOverlay = nullptr;
  if (!s.dawn || s.behindRead || s.backdropRead || s.view_through != nullptr ||
      !s.after.empty())
    return;

  const auto tops = doc_mask_group_tops(d, evaluation.lie);
  const auto beforeOf = doc_compute_before_map(d, evaluation.lie, now);
  filament::Scene* const overlayScene =
      s.view_overlay ? stage_view_get_scene(s.view_overlay) : nullptr;
  const filament::Camera* const evalCam = s.camera ? s.camera : s.film;
  const mat4f evalView = evalCam ? mat4f(stage_cam_view(evalCam)) : mat4f{};

  if (try_prepare_full_dawn(evaluation, overlayScene, evalCam, evalView, tops,
                            beforeOf))
    return;
  try_prepare_overlay_dawn(evaluation, overlayScene, evalCam, evalView, tops,
                           beforeOf);
}

bool doc_dawn_draw_single_layer(Stage& s, Canvas2D* drawn, Video* video,
                                const filament::math::mat4f& world,
                                const filament::Camera* cam,
                                filament::View* view, WGPUTexture target,
                                uint32_t w, uint32_t h) {
  if (!s.dawn || !cam || !target || !w || !h) return false;
  DawnCompositor* comp = ensure_dawn_compositor(s);
  if (!comp) return false;
  if (drawn && drawn->vector && s.continuousRasterize && view)
    if (filament::Scene* sc = stage_view_get_scene(view))
      stage_render_continuous_vectors(s, sc, *cam, view);
  const mat4f viewProj(stage_cam_proj(cam) * stage_cam_view(cam));
  DawnLayerQuad q{};
  bool hasQuad = false;
  if (video) {
    hasQuad = build_dawn_video_quad(video, world, viewProj, q);
    if (!hasQuad) return false;
  } else if (drawn && drawn->target && drawn->sheet &&
             drawn->sheet->pos.size() >= 4) {
    bool usedAsMatte = false;
    for (size_t ridx : stage_renderables_for(s, drawn->sheet))
      if (s.renderables[ridx].matte) {
        usedAsMatte = true;
        break;
      }
    hasQuad = build_dawn_quad(drawn, world, viewProj, usedAsMatte, q);
    if (!hasQuad && !(drawn->vector && !usedAsMatte && !drawn->lottie))
      return false;
  } else {
    return false;
  }
  DawnComposePass pass{target, w, h, /*clear=*/true};
  if (hasQuad) {
    pass.layers = &q;
    pass.layerCount = 1;
  }
  return comp->compose(*s.dawn, pass);
}

}  // namespace motolii
