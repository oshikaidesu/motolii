#include "document/evaluate/sketch.h"

#include <math/mat3.h>
#include <math/mat4.h>
#include <math/vec2.h>
#include <math/vec3.h>
#include <math/vec4.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <functional>
#include <iterator>
#include <map>
#include <mutex>
#include <sstream>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>

#include "base/file_read.h"
#include "base/posix.h"
#include "community/script_runner/script_runner.h"
#include "document/document.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/material.h"
#include "document/evaluate/relations.h"
#include "document/evaluate/shown.h"
#include "document/evaluate/value_at.h"
#include "document/scripts/scripts.h"
#include "shelf/shelf_folders.h"
#include "stage/canvas/canvas_cache.h"
#include "stage/canvas/canvas_flat.h"
#include "stage/canvas/canvas_sketch.h"
#include "stage/render/render_stage.h"

namespace motolii {

namespace math = filament::math;
using filament::MaterialInstance;
using filament::math::float2;
using filament::math::float3;
using filament::math::float4;
using filament::math::mat3f;
using filament::math::mat4f;

namespace {

bool valid_count(float v, size_t max_val, size_t& out) {
  if (!std::isfinite(v) || v < 0.f || (double)v > (double)max_val) return false;
  out = (size_t)v;
  return true;
}

const SketchShape* doc_sketch_shape(std::vector<SketchShape>& shapes,
                                    Script& run, size_t i) {
  constexpr size_t kMaxShapes = 65536;
  if (i >= kMaxShapes) return nullptr;
  while (shapes.size() <= i) {
    const std::vector<uint8_t> raw =
        run.bytes("__mesh_shape(" + std::to_string(shapes.size()) + ")");
    SketchShape one;
    const size_t totalFloats = raw.size() / sizeof(float);
    if (totalFloats >= 3) {
      const float* f = (const float*)raw.data();
      size_t points = 0, faces = 0, edges = 0;
      const bool okCounts = valid_count(f[0], totalFloats, points) &&
                            valid_count(f[1], totalFloats, faces) &&
                            valid_count(f[2], totalFloats, edges);
      if (okCounts && points <= (totalFloats - 3) / 8 &&
          faces <= (totalFloats - 3 - points * 8) / 3 &&
          edges <= (totalFloats - 3 - points * 8 - faces * 3) / 2) {
        const float *p = f + 3, *n = p + points * 3, *u = n + points * 3,
                    *a = u + points * 2, *e = a + faces * 3;
        one.pos.assign((const float3*)p, (const float3*)n),
            one.nrm.assign((const float3*)n, (const float3*)u),
            one.uv.assign((const float2*)u, (const float2*)a);
        for (size_t k = 0; k + 2 < faces * 3; k += 3) {
          size_t i0 = 0, i1 = 0, i2 = 0;
          if (valid_count(a[k], points ? points - 1 : 0, i0) &&
              valid_count(a[k + 1], points ? points - 1 : 0, i1) &&
              valid_count(a[k + 2], points ? points - 1 : 0, i2) && points > 0) {
            one.idx.push_back((uint32_t)i0);
            one.idx.push_back((uint32_t)i1);
            one.idx.push_back((uint32_t)i2);
          }
        }
        for (size_t k = 0; k + 1 < edges * 2; k += 2) {
          size_t e0 = 0, e1 = 0;
          if (valid_count(e[k], points ? points - 1 : 0, e0) &&
              valid_count(e[k + 1], points ? points - 1 : 0, e1) && points > 0) {
            one.edges.push_back((uint32_t)e0);
            one.edges.push_back((uint32_t)e1);
          }
        }
      }
    }
    shapes.push_back(std::move(one));
  }
  return &shapes[i];
}
// Runtime matc compilation is disabled in shipped binaries; shaders fall back to flat fills.
SketchPaint doc_sketch_paint(Stage&, const std::string&,
                             const std::string& names) {
  SketchPaint paint;
  std::istringstream lines(names);
  for (SketchTold one; lines >> one.name >> one.type >> one.count >> one.size;) {
    if (one.count <= 0 || one.size <= 0 || one.count > 1024 || one.size > 16)
      continue;
    paint.told.push_back(one), paint.size += one.count * one.size;
  }
  return paint;
}
void doc_sketch_told(MaterialInstance* look, const SketchTold& one,
                     const float* v) {
  if (one.count <= 0) return;
  const char* name = one.name.c_str();
  if (one.type == "int" || one.type == "bool") {
    std::vector<int> whole(v, v + one.count);
    if (one.type == "bool")
      stage_param_bool(look, name, (bool)whole[0]);
    else
      stage_param_ints(look, name, whole.data(), (size_t)one.count);
  } else if (one.type == "float")
    stage_param_floats(look, name, v, (size_t)one.count);
  else if (one.type == "vec2")
    stage_param_float2s(look, name, (const float2*)v, (size_t)one.count);
  else if (one.type == "vec3")
    stage_param_float3s(look, name, (const float3*)v, (size_t)one.count);
  else if (one.type == "vec4")
    stage_param_float4s(look, name, (const float4*)v, (size_t)one.count);
  else if (one.type == "mat3" && one.size >= 9)
    stage_param_mat3(look, name,
                     mat3f{float3{v[0], v[1], v[2]}, float3{v[3], v[4], v[5]},
                           float3{v[6], v[7], v[8]}});
  else if (one.type == "mat4" && one.size >= 16) {
    mat4f m;
    std::memcpy(&m, v, sizeof m);
    stage_param_mat4(look, name, m);
  }
}

struct SketchMetaCache {
  bool hasBillboard = false;
  int made = -1;
  std::vector<std::pair<int, int>> wraps;
};

std::mutex& sketch_meta_mutex() {
  static std::mutex mu;
  return mu;
}

std::unordered_map<const Mesh*, SketchMetaCache>& sketch_meta_map() {
  static std::unordered_map<const Mesh*, SketchMetaCache> m;
  return m;
}

}  // namespace

void doc_sketch_mesh(Doc& d, int layer, DocShownLayer& t, double now) {
  // Unpacks __mesh_at(frame) float buffer (layout in p5_mesh.h).
  constexpr size_t HEAD = 15, RET = 29, TRI = 15, SEG = 12, TOLD = 720,
                   MOST = 3000000, PICTURES = 9, WAYS = 4096;
  Stage& s = *d.stage;
  DocScript* sc = doc_script_of(d, doc_literal_word(d, layer, "script"));
  if (!sc || !sc->run || !sc->run->ok()) return;
  const double raw_fps = doc_number(d, 0, "frame_rate", 0, 60.0),
               fps = raw_fps > 0.0 ? raw_fps : 60.0;
  const double gone = doc_literal(d, layer, "begin", 0, 0),
               begins = doc_literal(d, layer, "start", 0, 0) - gone;
  const int frame =
      (int)std::lround(doc_own_time(d, layer, now, now - begins) * fps);
  const auto shown = doc_shown_at(d, layer, now);
  const math::double4 from =
      inverse(shown) * math::double4{stage_cam_pos(s.camera), 1.0};
  const float3 eye = float3{(float)(from.x / from.w), (float)(from.y / from.w),
                            (float)(from.z / from.w)};
  stage_param_float3(t.look, "eye", eye);
  stage_param_mat3(t.look, "fromSketch", math::mat3f(shown.upperLeft()));
  std::map<int, float> strong;
  for (size_t i = 0; i < sc->parameters.size(); ++i)
    if (const std::string& k = sc->parameters[i].name; k.rfind("line_", 0) == 0)
      strong[std::atoi(k.c_str() + 5)] = (float)doc_number(
          d, layer, sc->names[i].c_str(), now, sc->parameters[i].usual);
  bool prevHasBillboard = true;
  if (t.sketchFrame == frame && t.sketchMade == doc_scripts_made(d) &&
      t.sketchStrong == strong) {
    {
      std::lock_guard<std::mutex> lock(sketch_meta_mutex());
      const auto& meta = sketch_meta_map();
      if (const auto it = meta.find(t.shape);
          it != meta.end() && it->second.made == t.sketchMade)
        prevHasBillboard = it->second.hasBillboard;
    }
    if (!prevHasBillboard || length(t.sketchEye - eye) < 1e-4f) return;
  }
  if (t.sketchMade != doc_scripts_made(d)) {
    {
      std::lock_guard<std::mutex> lock(sketch_meta_mutex());
      sketch_meta_map().erase(t.shape);
    }
    t.sketchShapes.clear();
    for (Canvas2D* pic : t.sketchPics)
      if (pic) canvas_off(s, pic);
    t.sketchPics.clear();
    for (SketchPaint& paint : t.sketchPaints) {
      for (MaterialInstance* mi : paint.looks)
        if (mi) stage_destroy_material_instance(s, mi);
      paint.looks.clear();
      if (paint.material)
        stage_destroy_material(s, paint.material), paint.material = nullptr;
    }
    t.sketchPaints.clear();
  }
  t.sketchFrame = frame, t.sketchMade = doc_scripts_made(d), t.sketchEye = eye,
  t.sketchStrong = strong;
  const std::vector<uint8_t> raw =
      sc->run->bytes("__mesh_at(" + std::to_string(frame) + ")");
  const size_t totalFloats = raw.size() / sizeof(float);
  if (totalFloats < HEAD) return;
  const float* f = (const float*)raw.data();
  size_t draws = 0, tris = 0, segs = 0, picCount = 0, told = 0, ways = 0,
         said = 0, shaders = 0;
  if (!valid_count(f[0], totalFloats, draws) ||
      !valid_count(f[1], totalFloats, tris) ||
      !valid_count(f[2], totalFloats, segs) ||
      !valid_count(f[10], PICTURES * 64, picCount) ||
      !valid_count(f[11], totalFloats, told) ||
      !valid_count(f[12], totalFloats, ways) ||
      !valid_count(f[13], totalFloats, said) ||
      !valid_count(f[14], WAYS, shaders))
    return;
  const float U = f[3], wide = f[4], high = f[5];
  size_t rem = totalFloats - HEAD;
  if (draws > rem / RET) return;
  rem -= draws * RET;
  if (tris > rem / TRI) return;
  rem -= tris * TRI;
  if (segs > rem / SEG) return;
  rem -= segs * SEG;
  if (told > rem / 4) return;
  rem -= told * 4;
  if (said > rem) return;
  const float *back = f + 6, *all = f + HEAD,
              *table = all + draws * RET + tris * TRI + segs * SEG,
              *way = table + told * 4, *const wayEnd = way + said;
  if (told)
    stage_param_float4s(t.look, "told", (const float4*)table,
                        std::min(told, TOLD));
  for (size_t i = t.sketchPaints.size(); i < shaders; ++i)
    t.sketchPaints.push_back(doc_sketch_paint(
        s, sc->run->said("__mesh_shader(" + std::to_string(i) + ")"),
        sc->run->said("__mesh_shader_names(" + std::to_string(i) + ")")));
  // Load sketch textures before binding shader sampler uniforms below.
  for (size_t i = t.sketchPics.size(); i < std::min(picCount, PICTURES); ++i) {
    const std::vector<uint8_t> said =
        sc->run->bytes("__mesh_pic(" + std::to_string(i) + ")");
    if (said.size() < 4 * sizeof(float)) break;
    const float* p = (const float*)said.data();
    Canvas2D* pic =
        sketch_texture(s, sc->run.get(),
                       (doc_engine("third_party/filament_src/assets/fonts") /
                        "Roboto-Medium.ttf")
                           .generic_string(),
                       (int)i, (int)p[0], (int)p[1]);
    t.sketchPics.push_back(pic);
    if (!pic) continue;
    doc_bind_texture(t.look, ("picture" + std::to_string(i)).c_str(),
                     pic->texture, true, std::clamp((int)p[2], 0, 2),
                     std::clamp((int)p[3], 0, 2));
  }
  for (Canvas2D* pic : t.sketchPics)
    if (pic) canvas_at(s, pic, (float)frame / 60.f);
  // Cache wrap modes per generation to avoid per-frame QuickJS queries.
  std::vector<std::pair<int, int>> picWraps;
  if (ways > 0 && !t.sketchPics.empty()) {
    {
      std::lock_guard<std::mutex> lock(sketch_meta_mutex());
      auto& entry = sketch_meta_map()[t.shape];
      if (entry.made != t.sketchMade ||
          entry.wraps.size() > t.sketchPics.size()) {
        entry.wraps.clear();
        entry.made = t.sketchMade;
      }
      picWraps = entry.wraps;
    }
    if (picWraps.size() < t.sketchPics.size()) {
      picWraps.reserve(t.sketchPics.size());
      for (size_t i = picWraps.size(); i < t.sketchPics.size(); ++i) {
        int ws = 0, wt = 0;
        const std::vector<uint8_t> said =
            sc->run->bytes("__mesh_pic(" + std::to_string(i) + ")");
        if (said.size() >= 4 * sizeof(float)) {
          const float* p = (const float*)said.data();
          ws = std::clamp((int)p[2], 0, 2), wt = std::clamp((int)p[3], 0, 2);
        }
        picWraps.emplace_back(ws, wt);
      }
      std::lock_guard<std::mutex> lock(sketch_meta_mutex());
      auto& entry = sketch_meta_map()[t.shape];
      entry.made = t.sketchMade;
      entry.wraps = picWraps;
    }
  }
  std::vector<MaterialInstance*> worn(std::min(ways, WAYS), nullptr);
  std::map<size_t, size_t> used;
  for (size_t i = 0; i < ways; ++i) {
    if (wayEnd - way < 5) break;
    size_t paintIdx = 0;
    if (!valid_count(way[0], t.sketchPaints.size() ? t.sketchPaints.size() - 1 : 0,
                     paintIdx) ||
        t.sketchPaints.empty())
      break;
    SketchPaint& paint = t.sketchPaints[paintIdx];
    if (paint.size < 0 || (size_t)(wayEnd - way) < 5 + (size_t)paint.size) break;
    if (i < WAYS && paint.material) {
      size_t& n = used[paintIdx];
      if (paint.looks.size() <= n) {
        paint.looks.push_back(stage_mat_create_instance(paint.material));
        for (const SketchTold& one : paint.told)
          if (one.type == "sampler2D")
            doc_bind_texture(paint.looks.back(), one.name.c_str(),
                             white_point(s));
      }
      worn[i] = paint.looks[n++];
      stage_param_float4(worn[i], "s_scale",
                         float4{way[1], way[2], way[3], way[4]});
      if (stage_mat_has_param(paint.material, "toneKeep"))
        stage_param_float(worn[i], "toneKeep", t.scene ? 0.f : s.toneKeep);
      const float* v = way + 5;
      for (const SketchTold& one : paint.told) {
        if (one.type == "sampler2D") {
          const int texId = (int)std::lround(v[0]);
          if (texId >= 1 && (size_t)texId <= t.sketchPics.size() &&
              t.sketchPics[texId - 1] && t.sketchPics[texId - 1]->texture)
            doc_bind_texture(worn[i], one.name.c_str(),
                             t.sketchPics[texId - 1]->texture, true,
                             picWraps[texId - 1].first,
                             picWraps[texId - 1].second);
          else
            doc_bind_texture(worn[i], one.name.c_str(), white_point(s));
        } else
          doc_sketch_told(worn[i], one, v);
        v += one.count * one.size;
      }
    }
    way += 5 + paint.size;
  }
  Mesh& m = *t.shape;
  m.pos.clear(), m.nrm.clear(), m.uv.clear(), m.uv1.clear(), m.color.clear(),
      m.idx.clear();
  {
    size_t estVerts = (back[3] > 0.f ? 4u : 0u) + tris + segs * 4u;
    for (size_t i = 0; i < draws; ++i) {
      const float* r = all + i * RET;
      size_t shapeIdx = 0;
      if (valid_count(r[0], 65535, shapeIdx) &&
          shapeIdx < t.sketchShapes.size()) {
        const SketchShape& sh = t.sketchShapes[shapeIdx];
        if (r[21] >= 0.f) estVerts += sh.pos.size();
        if (r[27] > 0.f) estVerts += sh.edges.size() * 2u;
      }
    }
    estVerts = std::min(estVerts, MOST);
    if (estVerts > m.pos.capacity()) {
      m.pos.reserve(estVerts);
      m.nrm.reserve(estVerts);
      m.uv.reserve(estVerts);
      m.uv1.reserve(estVerts);
      m.color.reserve(estVerts);
    }
  }
  std::vector<std::vector<uint32_t>> parts(worn.size() + 1);
  if (size_t estIdx = (back[3] > 0.f ? 6u : 0u) + tris + segs * 6u; estIdx > 0)
    parts[0].reserve(std::min(estIdx, MOST * 3u));
  bool hadBand = false;
  const auto part = [&](float flatly) -> std::vector<uint32_t>& {
    size_t i = worn.size();
    if (std::isfinite(flatly) && flatly >= 1000.f &&
        (double)(flatly - 1000.f) < (double)worn.size())
      i = (size_t)(flatly - 1000.f);
    return parts[i < worn.size() && worn[i] ? i + 1 : 0];
  };
  const auto power = [&](int line) {
    const auto k = strong.find(line);
    return k == strong.end() ? 1.f : k->second;
  };
  const auto point = [&](float3 p, float3 n, float4 c, float flatly,
                         float2 at = {}, float pic = 0.f) {
    m.pos.push_back(p), m.nrm.push_back(n), m.uv.push_back(float2{flatly, pic}),
        m.uv1.push_back(at), m.color.push_back(c);
  };
  const auto band = [&](float3 a, float3 b, float4 c, float w) {
    if (m.pos.size() + 4 > MOST) return;
    hadBand = true;
    const float3 way = b - a, look = eye - a;
    float3 side = cross(way, look);
    if (length(way) < 1e-6f) side = cross(float3{0.f, 1.f, 0.f}, look);
    side = side * (0.5f * w / std::max(length(side), 1e-6f));
    const float3 along = length(way) < 1e-6f
                             ? normalize(cross(look, side)) * (0.5f * w)
                             : float3{0.f};
    const uint32_t o = (uint32_t)m.pos.size();
    const float3 n = normalize(look);
    point(a - side - along, n, c, 1.f), point(a + side - along, n, c, 1.f),
        point(b + side + along, n, c, 1.f), point(b - side + along, n, c, 1.f);
    parts[0].insert(parts[0].end(), {o, o + 1, o + 2, o, o + 2, o + 3});
  };
  // Draw sketch clear color as a far wall at z=-40 scaled to the default camera.
  if (back[3] > 0.f) {
    const float z = -40.f, grow = (6.f - z) / 12.f, x = grow * U * wide,
                y = grow * U * high;
    const float4 c{back[0], back[1], back[2], back[3]};
    const uint32_t o = (uint32_t)m.pos.size();
    const float3 n{0.f, 0.f, 1.f};
    point(float3{-x, -y, z}, n, c, 1.f), point(float3{x, -y, z}, n, c, 1.f),
        point(float3{x, y, z}, n, c, 1.f), point(float3{-x, y, z}, n, c, 1.f);
    parts[0].insert(parts[0].end(), {o, o + 1, o + 2, o, o + 2, o + 3});
  }
  // Flip p5 y-down to world y-up and reverse triangle winding.
  const float3 flip{U, -U, U};
  for (size_t i = 0; i < draws; ++i) {
    const float* r = all + i * RET;
    size_t shapeIdx = 0;
    if (!valid_count(r[0], 65535, shapeIdx)) continue;
    const SketchShape* shape =
        doc_sketch_shape(t.sketchShapes, *sc->run, shapeIdx);
    if (!shape || shape->pos.empty()) continue;
    const float k = power((int)r[22]);
    if (k < 1e-4f) continue;
    mat4f e;
    std::memcpy(&e, r + 1, 16 * sizeof(float));
    e = e * mat4f::scaling(float3{k});
    const mat3f turn = transpose(inverse(e.upperLeft()));
    const auto seen = [&](float3 p) {
      const float4 q = e * float4{p, 1.f};
      return q.xyz / std::max(q.w, 0.1f) * flip;
    };
    if (r[21] >= 0.f && m.pos.size() + shape->pos.size() <= MOST) {
      const uint32_t o = (uint32_t)m.pos.size();
      std::vector<uint32_t>& into = part(r[21]);
      const float4 c{r[17], r[18], r[19], r[20]};
      for (size_t v = 0; v < shape->pos.size(); ++v) {
        const float3 n = v < shape->nrm.size() ? turn * shape->nrm[v]
                                               : float3{0.f, 0.f, 1.f};
        point(seen(shape->pos[v]),
              length(n) > 1e-6f ? normalize(n * float3{1.f, -1.f, 1.f})
                                : float3{0.f, 0.f, 1.f},
              c, r[21] >= 1000.f ? 1.f : r[21],
              v < shape->uv.size() ? shape->uv[v] : float2{}, r[28]);
      }
      for (size_t v = 0; v + 2 < shape->idx.size(); v += 3)
        into.insert(into.end(), {o + shape->idx[v], o + shape->idx[v + 2],
                                 o + shape->idx[v + 1]});
    }
    if (r[27] > 0.f)
      for (size_t v = 0; v + 1 < shape->edges.size(); v += 2)
        band(seen(shape->pos[shape->edges[v]]),
             seen(shape->pos[shape->edges[v + 1]]),
             float4{r[23], r[24], r[25], r[26]}, r[27] * U);
  }
  for (size_t i = 0; i + 2 < tris && m.pos.size() + 3 <= MOST; i += 3) {
    const uint32_t o = (uint32_t)m.pos.size();
    for (const size_t v : {i, i + 2, i + 1}) {
      const float* r = all + draws * RET + v * TRI;
      const float3 n =
          normalize(float3{r[3], -r[4], r[5]} + float3{0.f, 0.f, 1e-6f});
      point(float3{r[0], r[1], r[2]} * flip, n,
            float4{r[6], r[7], r[8], r[9] * power((int)r[11])},
            r[10] >= 1000.f ? 1.f : r[10], float2{r[12], r[13]}, r[14]);
    }
    std::vector<uint32_t>& into = part(all[draws * RET + i * TRI + 10]);
    into.insert(into.end(), {o, o + 1, o + 2});
  }
  for (size_t i = 0; i < segs; ++i) {
    const float* r = all + draws * RET + tris * TRI + i * SEG;
    band(float3{r[0], r[1], r[2]} * flip, float3{r[3], r[4], r[5]} * flip,
         float4{r[6], r[7], r[8], r[9] * power((int)r[11])}, r[10] * U);
  }
  // Filament rejects empty meshes; emit one degenerate triangle.
  if (m.pos.empty())
    point(float3{0.f}, float3{0.f, 0.f, 1.f}, float4{0.f}, 1.f),
        point(float3{0.f}, float3{0.f, 0.f, 1.f}, float4{0.f}, 1.f),
        point(float3{0.f}, float3{0.f, 0.f, 1.f}, float4{0.f}, 1.f),
        parts[0] = {0, 1, 2};
  size_t totalIdx = 0;
  for (const std::vector<uint32_t>& one : parts) totalIdx += one.size();
  m.idx.reserve(totalIdx);
  std::vector<uint32_t> ends;
  ends.reserve(parts.size());
  for (const std::vector<uint32_t>& one : parts)
    m.idx.insert(m.idx.end(), one.begin(), one.end()),
        ends.push_back((uint32_t)m.idx.size());
  {
    std::lock_guard<std::mutex> lock(sketch_meta_mutex());
    auto& entry = sketch_meta_map()[t.shape];
    entry.made = t.sketchMade;
    entry.hasBillboard = hadBand;
  }
  if (ends.size() > t.sketchParts)
    more_parts(s, &m, t.sketchParts = ends.size() + ends.size() / 2, t.look);
  reshape(s, &m, ends);
  for (const Stage::Renderable& made : s.renderables) {
    if (made.of != &m) continue;
    for (size_t i = 0; i < worn.size(); ++i)
      if (worn[i]) stage_entity_set_material_at(s, made.thing, i + 1, worn[i]);
    for (size_t k = ends.size(); k < t.sketchParts; ++k)
      stage_entity_set_geometry(s, made.thing, k, &m, 0, 0);
  }
}

}  // namespace motolii
