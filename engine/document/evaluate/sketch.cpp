#include "document/evaluate/sketch.h"

#include <filament/Engine.h>
#include <filament/Material.h>
#include <filament/MaterialInstance.h>
#include <filament/RenderableManager.h>
#include <filament/TextureSampler.h>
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
#include <sstream>
#include <string>
#include <utility>
#include <vector>

#include "base/file_read.h"
#include "base/posix.h"
#include "community/script_runner/script_runner.h"
#include "document/document.h"
#include "document/evaluate/evaluate.h"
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
using filament::Material;
using filament::MaterialInstance;
using filament::RenderableManager;
using filament::TextureSampler;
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

// Returns shape number `i` of the sketch, fetching shapes from the script up to
// that number the first time they are needed. Fetched shapes are kept in
// `shapes`. The script returns a float array: the point, face and edge counts
// and whether the points have colors, then the positions, normals, texture
// coordinates and colors of the points, then the face indices and the edge
// indices. A shape whose array is too short is left empty.
const SketchShape* doc_sketch_shape(std::vector<SketchShape>& shapes,
                                    Script& run, size_t i) {
  constexpr size_t kMaxShapes = 65536;
  if (i >= kMaxShapes) return nullptr;
  while (shapes.size() <= i) {
    const std::vector<uint8_t> raw =
        run.bytes("__mesh_shape(" + std::to_string(shapes.size()) + ")");
    SketchShape one;
    const size_t totalFloats = raw.size() / sizeof(float);
    if (totalFloats >= 4) {
      const float* f = (const float*)raw.data();
      size_t points = 0, faces = 0, edges = 0;
      const bool okCounts = valid_count(f[0], totalFloats, points) &&
                            valid_count(f[1], totalFloats, faces) &&
                            valid_count(f[2], totalFloats, edges);
      if (okCounts && points <= (totalFloats - 4) / 12 &&
          faces <= (totalFloats - 4 - points * 12) / 3 &&
          edges <= (totalFloats - 4 - points * 12 - faces * 3) / 2) {
        const float *p = f + 4, *n = p + points * 3, *u = n + points * 3,
                    *c = u + points * 2, *a = c + points * 4,
                    *e = a + faces * 3;
        one.pos.assign((const float3*)p, (const float3*)n),
            one.nrm.assign((const float3*)n, (const float3*)u),
            one.uv.assign((const float2*)u, (const float2*)c);
        if (f[3] > 0.5f) one.color.assign((const float4*)c, (const float4*)a);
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
// Builds a Filament material from a sketch shader. `text` is the material
// source that __shader_text in p5_mesh.h made from the sketch's shader. `names`
// lists the shader's uniforms, each as a name, a type, a count and a size. The
// source is compiled with Filament's own matc, as the render shaders are
// (materials/build.sh). A real shader takes about a third of a second. The
// result is cached on disk under a hash of the source, so each distinct source
// is compiled once. If compiling fails, the error is printed and the returned
// paint has no material, so the shader draws nothing.
SketchPaint doc_sketch_paint(Stage& s, const std::string& text,
                             const std::string& names) {
  SketchPaint paint;
  std::istringstream lines(names);
  for (SketchTold one; lines >> one.name >> one.type >> one.count >> one.size;) {
    if (one.count <= 0 || one.size <= 0 || one.count > 1024 || one.size > 16)
      continue;
    paint.told.push_back(one), paint.size += one.count * one.size;
  }
  const std::filesystem::path made =
      std::filesystem::temp_directory_path() / "motolii_paints";
  std::error_code ec;
  std::filesystem::create_directories(made, ec);
  const std::string stem =
      (made / std::to_string(std::hash<std::string>{}(text))).generic_string();
  if (!std::filesystem::exists(stem + ".filamat", ec)) {
    static std::atomic<uint64_t> serial{0};
    const std::string tmp =
        stem + ".tmp." + std::to_string(serial.fetch_add(1));
    std::ofstream(tmp + ".mat") << text;
    const std::string matc =
        (doc_engine("third_party/filament_src/out/wgpu_install/bin") / "matc")
            .generic_string();
    const int rc = shell(shell_quoted(matc) + " -a webgpu -a metal -p desktop -o " +
                         shell_quoted(tmp + ".filamat") + " " +
                         shell_quoted(tmp + ".mat") + " > " +
                         shell_quoted(tmp + ".log") + " 2>&1");
    std::filesystem::remove(tmp + ".mat", ec);
    if (rc != 0) {
      std::ifstream log(tmp + ".log");
      std::fprintf(
          stderr, "a sketch's shader did not compile: %s\n",
          std::string(std::istreambuf_iterator<char>(log), {}).c_str());
      std::filesystem::remove(tmp + ".log", ec);
      std::filesystem::remove(tmp + ".filamat", ec);
      return paint;
    }
    std::filesystem::remove(tmp + ".log", ec);
    std::filesystem::rename(tmp + ".filamat", stem + ".filamat", ec);
    if (ec) std::filesystem::remove(tmp + ".filamat", ec);
  }
  const std::vector<uint8_t> bytes = read_bytes(stem + ".filamat");
  if (!bytes.empty())
    paint.material = Material::Builder()
                         .package(bytes.data(), bytes.size())
                         .build(*s.engine);
  return paint;
}
// Sets the shader uniform described by `one` on `look` from the floats at `v`.
// `one.count` is the array length of the uniform. Sampler uniforms are not set
// here.
void doc_sketch_told(MaterialInstance* look, const SketchTold& one,
                     const float* v) {
  if (one.count <= 0) return;
  const char* name = one.name.c_str();
  if (one.type == "int" || one.type == "bool") {
    std::vector<int32_t> whole(v, v + one.count);
    if (one.type == "bool")
      look->setParameter(name, (bool)whole[0]);
    else
      look->setParameter(name, whole.data(), (size_t)one.count);
  } else if (one.type == "float")
    look->setParameter(name, v, (size_t)one.count);
  else if (one.type == "vec2")
    look->setParameter(name, (const float2*)v, (size_t)one.count);
  else if (one.type == "vec3")
    look->setParameter(name, (const float3*)v, (size_t)one.count);
  else if (one.type == "vec4")
    look->setParameter(name, (const float4*)v, (size_t)one.count);
  else if (one.type == "mat3" && one.size >= 9)
    look->setParameter(name,
                       mat3f{float3{v[0], v[1], v[2]}, float3{v[3], v[4], v[5]},
                             float3{v[6], v[7], v[8]}});
  else if (one.type == "mat4" && one.size >= 16) {
    mat4f m;
    std::memcpy(&m, v, sizeof m);
    look->setParameter(name, m);
  }
}

}  // namespace

void doc_sketch_probe(Doc& d, int layer, DocShownLayer& t, double now) {
  if (t.sketchAlone) return;
  DocScript* sc = doc_script_of(d, doc_literal_word(d, layer, "script"));
  if (!sc || !sc->run || !sc->run->ok()) return;
  const double raw_fps = doc_number(d, 0, "frame_rate", 0, 60.0),
               fps = raw_fps > 0.0 ? raw_fps : 60.0;
  const double gone = doc_literal(d, layer, "begin", 0, 0),
               begins = doc_literal(d, layer, "start", 0, 0) - gone;
  const int frame =
      (int)std::lround(doc_own_time(d, layer, now, now - begins) * fps);
  t.sketchAlone = sc->run->said("__mesh_blended(" + std::to_string(frame) +
                                ")") == "1";
}

void doc_sketch_mesh(Doc& d, int layer, DocShownLayer& t, double now) {
  // Layout of the float array returned by __mesh_at(frame) in p5_mesh.js:
  // - Header, HEAD floats: the number of draws, of triangle corners and of line
  // segments; the
  //   scale U from sketch units to world units; the sketch's width and height;
  //   the background color (4 floats); the number of images; the number of rows
  //   of the light table; the number of shader uses; the number of floats of
  //   shader-use data; the number of shaders.
  // - Draws, RET floats each: the shape number; a 4x4 matrix (16 floats); the
  // fill color (4); the
  //   fill mode, where -1 means no fill and 1000 or more selects a shader use;
  //   a line number; the stroke color (4); the stroke weight; the image number;
  //   the blend mode; the submission order.
  // - Triangle corners, TRI floats each: position (3); normal (3); color (4);
  //   fill mode; line number; image coordinates (2); image number; the blend
  //   mode; the submission order.
  // - Line segments, SEG floats each: the two end points (6); color (4);
  //   weight; line number; the blend mode; the submission order.
  // - The light table, 4 floats per row, passed to sketch.mat as the parameter
  // `told`.
  // - The shader uses: the shader number, 4 floats for s_scale, then the values
  // of that shader's
  //   uniforms.
  // Limits: past MOST vertices the rest are dropped. Past PICTURES images the
  // rest draw as white. Past WAYS shader uses the rest are drawn flat. Record
  // sizes in floats, and the limits named above.
  constexpr size_t HEAD = 15, RET = 31, TRI = 17, SEG = 14, TOLD = 720,
                   MOST = 3000000, PICTURES = 9, WAYS = 4096;
  Stage& s = *d.stage;
  DocScript* sc = doc_script_of(d, doc_literal_word(d, layer, "script"));
  if (!sc || !sc->run || !sc->run->ok()) return;
  // The sketch's own frame number, counted at the project's frame rate.
  const double raw_fps = doc_number(d, 0, "frame_rate", 0, 60.0),
               fps = raw_fps > 0.0 ? raw_fps : 60.0;
  const double gone = doc_literal(d, layer, "begin", 0, 0),
               begins = doc_literal(d, layer, "start", 0, 0) - gone;
  const int frame =
      (int)std::lround(doc_own_time(d, layer, now, now - begins) * fps);
  const auto shown = doc_shown_at(d, layer, now);
  // Lighting is computed where the layer stands now, so give the material the
  // camera position in the layer's space and the layer's rotation.
  const math::double4 from =
      inverse(shown) * math::double4{s.camera->getPosition(), 1.0};
  const float3 eye = float3{(float)(from.x / from.w), (float)(from.y / from.w),
                            (float)(from.z / from.w)};
  const auto everyLook = [&](const std::function<void(MaterialInstance*)>& put) {
    put(t.look);
    for (MaterialInstance* mi : t.sketchBlendLooks)
      if (mi) put(mi);
  };
  everyLook([&](MaterialInstance* look) {
    look->setParameter("eye", eye),
        look->setParameter("fromSketch", math::mat3f(shown.upperLeft()));
  });
  // Strength of each line group, from the parameters named line_N, where N is
  // the line number. A group without a parameter has strength 1.
  std::map<int, float> strong;
  for (size_t i = 0; i < sc->parameters.size(); ++i)
    if (const std::string& k = sc->parameters[i].name; k.rfind("line_", 0) == 0)
      strong[std::atoi(k.c_str() + 5)] = (float)doc_number(
          d, layer, sc->names[i].c_str(), now, sc->parameters[i].usual);
  // Nothing to rebuild if the frame, the scripts, the camera position and the
  // strengths are all unchanged.
  if (t.sketchFrame == frame && t.sketchMade == doc_scripts_made(d) &&
      length(t.sketchEye - eye) < 1e-4f && t.sketchStrong == strong)
    return;
  // If the scripts were reloaded, destroy and drop everything cached from old ones.
  if (t.sketchMade != doc_scripts_made(d)) {
    t.sketchShapes.clear();
    for (Canvas2D* pic : t.sketchPics)
      if (pic) canvas_off(s, pic);
    t.sketchPics.clear();
    for (SketchPaint& paint : t.sketchPaints) {
      for (MaterialInstance* mi : paint.looks)
        if (mi) s.engine->destroy(mi);
      paint.looks.clear();
      if (paint.material)
        s.engine->destroy(paint.material), paint.material = nullptr;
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
  // Give up if the array is shorter than its own counts say (overflow-safe).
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
  // Pointers to the sections of the array: background color, draws, light table
  // and shader uses.
  const float *back = f + 6, *all = f + HEAD,
              *table = all + draws * RET + tris * TRI + segs * SEG,
              *way = table + told * 4, *const wayEnd = way + said;
  // p5's blend modes are inside the sketch's canvas, not ways of laying the
  // layer itself on what is under it. Once one is used the sketch is drawn in
  // its own pass (doc_own_fx); there is no way back because the pass is
  // equivalent for BLEND and removing it would only cost another scene move.
  for (size_t i = 0; i < draws && !t.sketchAlone; ++i)
    t.sketchAlone = all[i * RET + 29] > 0.5f;
  for (size_t i = 0; i < tris && !t.sketchAlone; ++i)
    t.sketchAlone = all[draws * RET + i * TRI + 15] > 0.5f;
  for (size_t i = 0; i < segs && !t.sketchAlone; ++i)
    t.sketchAlone = all[draws * RET + tris * TRI + i * SEG + 12] > 0.5f;
  if (told)
    everyLook([&](MaterialInstance* look) {
      look->setParameter("told", (const float4*)table, std::min(told, TOLD));
    });
  // Compile the shaders that the sketch has added since the last frame.
  for (size_t i = t.sketchPaints.size(); i < shaders; ++i)
    t.sketchPaints.push_back(doc_sketch_paint(
        s, sc->run->said("__mesh_shader(" + std::to_string(i) + ")"),
        sc->run->said("__mesh_shader_names(" + std::to_string(i) + ")")));
  // Load the images the sketch draws with, up to PICTURES. Each has a width, a
  // height and wrap modes for S and T as in p5's textureWrap: 0 clamp, 1
  // repeat, 2 mirror. These are loaded before shader uniforms are set below so
  // that a sampler uniform can bind a texture of this same frame.
  constexpr TextureSampler::WrapMode wraps[] = {
      TextureSampler::WrapMode::CLAMP_TO_EDGE, TextureSampler::WrapMode::REPEAT,
      TextureSampler::WrapMode::MIRRORED_REPEAT};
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
    TextureSampler read(TextureSampler::MinFilter::LINEAR,
                        TextureSampler::MagFilter::LINEAR);
    const int ws = std::clamp((int)p[2], 0, 2), wt = std::clamp((int)p[3], 0, 2);
    read.setWrapModeS(wraps[ws]), read.setWrapModeT(wraps[wt]);
    everyLook([&](MaterialInstance* look) {
      look->setParameter(("picture" + std::to_string(i)).c_str(), pic->texture,
                         read);
    });
  }
  // Draw each image for this frame's time.
  for (Canvas2D* pic : t.sketchPics)
    if (pic) canvas_at(s, pic, (float)frame / 60.f);
  // The sampler of each loaded image, read again here because a layer keeps no
  // copy of it. The script's wrap numbers do not change once an image is
  // registered.
  std::vector<TextureSampler> samplers;
  for (size_t i = 0; i < t.sketchPics.size(); ++i) {
    TextureSampler read(TextureSampler::MinFilter::LINEAR,
                        TextureSampler::MagFilter::LINEAR);
    const std::vector<uint8_t> said =
        sc->run->bytes("__mesh_pic(" + std::to_string(i) + ")");
    if (said.size() >= 4 * sizeof(float)) {
      const float* p = (const float*)said.data();
      const int x = std::clamp((int)p[2], 0, 2), y = std::clamp((int)p[3], 0, 2);
      read.setWrapModeS(wraps[x]), read.setWrapModeT(wraps[y]);
    }
    samplers.push_back(read);
  }
  // The material instance for each shader use, or null if it has none.
  std::vector<MaterialInstance*> worn(std::min(ways, WAYS), nullptr);
  std::map<size_t, size_t> used;
  // For each shader use: find its shader, give it a material instance, then set
  // s_scale and the uniform values. The cursor `way` then moves on to the next
  // use.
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
      // `n` is the number of uses of this shader so far this frame. Each use
      // gets its own material instance because the uniform values differ.
      // Instances are kept and reused across frames.
      size_t& n = used[paintIdx];
      if (paint.looks.size() <= n) {
        paint.looks.push_back(paint.material->createInstance());
        // Image uniforms start as a white texture.
        for (const SketchTold& one : paint.told)
          if (one.type == "sampler2D")
            paint.looks.back()->setParameter(one.name.c_str(), white_point(s),
                                             TextureSampler());
      }
      worn[i] = paint.looks[n++];
      worn[i]->setParameter("s_scale", float4{way[1], way[2], way[3], way[4]});
      if (paint.material->hasParameter("toneKeep"))
        worn[i]->setParameter("toneKeep", t.scene ? 0.f : s.toneKeep);
      const float* v = way + 5;
      for (const SketchTold& one : paint.told) {
        if (one.type == "sampler2D") {
          const int texId = (int)std::lround(v[0]);
          if (texId >= 1 && (size_t)texId <= t.sketchPics.size() &&
              t.sketchPics[texId - 1] && t.sketchPics[texId - 1]->texture)
            worn[i]->setParameter(one.name.c_str(),
                                  t.sketchPics[texId - 1]->texture,
                                  samplers[texId - 1]);
          else
            worn[i]->setParameter(one.name.c_str(), white_point(s),
                                  TextureSampler());
        } else
          doc_sketch_told(worn[i], one, v);
        v += one.count * one.size;
      }
    }
    way += 5 + paint.size;
  }
  // Start the mesh again from empty.
  Mesh& m = *t.shape;
  m.pos.clear(), m.nrm.clear(), m.uv.clear(), m.uv1.clear(), m.color.clear(),
      m.idx.clear();
  // One index list for each uninterrupted run drawn with the same material and
  // blend mode. Piece 0 is always the base material, even when it stays empty,
  // because the layer owns that instance.
  struct Piece {
    std::vector<uint32_t> idx;
    int blend = 0, shader = -1;
  };
  std::vector<Piece> pieces(1);
  // Returns the shader use of a fill mode, or -1 for sketch.mat. A use without
  // a material falls back to sketch.mat.
  const auto shaderOf = [&](float flatly) {
    if (!std::isfinite(flatly) || flatly < 1000.f ||
        (double)(flatly - 1000.f) >= (double)worn.size())
      return -1;
    const size_t i = (size_t)(flatly - 1000.f);
    return i < worn.size() && worn[i] ? (int)i : -1;
  };
  const auto pieceFor = [&](float flatly, float blendf) -> std::vector<uint32_t>& {
    const int shader = shaderOf(flatly);
    const int blend = std::isfinite(blendf) ? std::clamp((int)blendf, 0, 6) : 0;
    if (pieces.back().shader != shader || pieces.back().blend != blend)
      pieces.push_back({});
    pieces.back().shader = shader, pieces.back().blend = blend;
    return pieces.back().idx;
  };
  // Strength of a line group, 1 if none was set.
  const auto power = [&](int line) {
    const auto k = strong.find(line);
    return k == strong.end() ? 1.f : k->second;
  };
  // Appends a vertex. The texture coordinate `uv` carries the fill mode and the
  // image number, and `uv1` carries the image coordinates.
  const auto point = [&](float3 p, float3 n, float4 c, float flatly,
                         float2 at = {}, float pic = 0.f) {
    m.pos.push_back(p), m.nrm.push_back(n), m.uv.push_back(float2{flatly, pic}),
        m.uv1.push_back(at), m.color.push_back(c);
  };
  // Appends a line from `a` to `b` of width `w` as a band made of two triangles
  // that faces the camera. If the two ends coincide the band is a small square,
  // which is how a point is drawn.
  const auto band = [&](std::vector<uint32_t>& into, float3 a, float3 b,
                        float4 c, float w) {
    if (m.pos.size() + 4 > MOST) return;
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
    into.insert(into.end(), {o, o + 1, o + 2, o, o + 2, o + 3});
  };
  // If the sketch clears with a background color, draw it as a wall at z = -40,
  // near the far end of what the world's camera sees. The camera is 6 units
  // back and the far plane is 60 units on from there (evaluate.h). The wall is
  // scaled to be as wide from that camera as the sketch is.
  if (back[3] > 0.f) {
    const float z = -40.f, grow = (6.f - z) / 12.f, x = grow * U * wide,
                y = grow * U * high;
    const float4 c{back[0], back[1], back[2], back[3]};
    const uint32_t o = (uint32_t)m.pos.size();
    const float3 n{0.f, 0.f, 1.f};
    point(float3{-x, -y, z}, n, c, 1.f), point(float3{x, -y, z}, n, c, 1.f),
        point(float3{x, y, z}, n, c, 1.f), point(float3{-x, y, z}, n, c, 1.f);
    pieces[0].idx.insert(pieces[0].idx.end(),
                         {o, o + 1, o + 2, o, o + 2, o + 3});
  }
  // Draws, free triangles and free lines are in three sections of the array.
  // Their order numbers put them back into the sketch's submission order.
  struct Op {
    float order;
    size_t at;
    int type;
  };
  std::vector<Op> ops;
  for (size_t i = 0; i < draws; ++i)
    ops.push_back({std::isfinite(all[i * RET + 30]) ? all[i * RET + 30] : 0.f, i, 0});
  for (size_t i = 0; i + 2 < tris; i += 3)
    ops.push_back({std::isfinite(all[draws * RET + i * TRI + 16]) ? all[draws * RET + i * TRI + 16] : 0.f, i, 1});
  for (size_t i = 0; i < segs; ++i)
    ops.push_back({std::isfinite(all[draws * RET + tris * TRI + i * SEG + 13]) ? all[draws * RET + tris * TRI + i * SEG + 13] : 0.f, i, 2});
  std::stable_sort(ops.begin(), ops.end(), [](const Op& a, const Op& b) {
    return a.order < b.order;
  });
  // p5's y axis points down and the world's points up. The triangle order is
  // reversed too, so that each face keeps facing the same way.
  const float3 flip{U, -U, U};
  for (const Op& op : ops) {
    if (op.type == 0) {
      const float* r = all + op.at * RET;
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
      // Maps a point of the shape to the world by the draw's matrix, as __w in
      // p5_mesh.h does after its __view step.
      const auto seen = [&](float3 p) {
        const float4 q = e * float4{p, 1.f};
        return q.xyz / std::max(q.w, 0.1f) * flip;
      };
      // Fill the shape's faces unless it has no fill or the mesh is full.
      if (r[21] >= 0.f && m.pos.size() + shape->pos.size() <= MOST) {
        const uint32_t o = (uint32_t)m.pos.size();
        std::vector<uint32_t>& into = pieceFor(r[21], r[29]);
        const float4 c{r[17], r[18], r[19], r[20]};
        const bool painted = r[28] < 0.5f && shape->color.size() == shape->pos.size();
        for (size_t v = 0; v < shape->pos.size(); ++v) {
          const float3 n = v < shape->nrm.size() ? turn * shape->nrm[v]
                                                 : float3{0.f, 0.f, 1.f};
          point(seen(shape->pos[v]),
                length(n) > 1e-6f ? normalize(n * float3{1.f, -1.f, 1.f})
                                  : float3{0.f, 0.f, 1.f},
                painted ? shape->color[v] : c, r[21] >= 1000.f ? 1.f : r[21],
                v < shape->uv.size() ? shape->uv[v] : float2{}, r[28]);
        }
        for (size_t v = 0; v + 2 < shape->idx.size(); v += 3)
          into.insert(into.end(), {o + shape->idx[v], o + shape->idx[v + 2],
                                   o + shape->idx[v + 1]});
      }
      // Stroke the shape's edges as bands.
      if (r[27] > 0.f) {
        std::vector<uint32_t>& into = pieceFor(1.f, r[29]);
        for (size_t v = 0; v + 1 < shape->edges.size(); v += 2)
          band(into, seen(shape->pos[shape->edges[v]]),
               seen(shape->pos[shape->edges[v + 1]]),
               float4{r[23], r[24], r[25], r[26]}, r[27] * U);
      }
    } else if (op.type == 1) {
      // Free triangles. The corners are taken in the order i, i + 2, i + 1 to
      // reverse the winding after the flip.
      const size_t i = op.at;
      if (m.pos.size() + 3 > MOST) continue;
      const float* first = all + draws * RET + i * TRI;
      const uint32_t o = (uint32_t)m.pos.size();
      for (const size_t v : {i, i + 2, i + 1}) {
        const float* r = all + draws * RET + v * TRI;
        const float3 n =
            normalize(float3{r[3], -r[4], r[5]} + float3{0.f, 0.f, 1e-6f});
        point(float3{r[0], r[1], r[2]} * flip, n,
              float4{r[6], r[7], r[8], r[9] * power((int)r[11])},
              r[10] >= 1000.f ? 1.f : r[10], float2{r[12], r[13]}, r[14]);
      }
      std::vector<uint32_t>& into = pieceFor(first[10], first[15]);
      into.insert(into.end(), {o, o + 1, o + 2});
    } else {
      // Free line segments.
      const float* r = all + draws * RET + tris * TRI + op.at * SEG;
      std::vector<uint32_t>& into = pieceFor(1.f, r[12]);
      band(into, float3{r[0], r[1], r[2]} * flip,
           float3{r[3], r[4], r[5]} * flip,
           float4{r[6], r[7], r[8], r[9] * power((int)r[11])}, r[10] * U);
    }
  }
  // A mesh cannot be empty, so draw one invisible degenerate triangle.
  if (m.pos.empty())
    point(float3{0.f}, float3{0.f, 0.f, 1.f}, float4{0.f}, 1.f),
        point(float3{0.f}, float3{0.f, 0.f, 1.f}, float4{0.f}, 1.f),
        point(float3{0.f}, float3{0.f, 0.f, 1.f}, float4{0.f}, 1.f),
        pieces[0].idx = {0, 1, 2};
  // Join the index lists. `ends` holds where each piece ends.
  std::vector<uint32_t> ends;
  for (const Piece& one : pieces)
    m.idx.insert(m.idx.end(), one.idx.begin(), one.idx.end()),
        ends.push_back((uint32_t)m.idx.size());
  // If there are more pieces than the renderable has primitives, add primitives,
  // with half as many again to spare.
  if (ends.size() > t.sketchParts)
    more_parts(s, &m, t.sketchParts = ends.size() + ends.size() / 2, t.look);
  // Upload the new geometry.
  reshape(s, &m, ends);
  // The material instance of a blend mode.
  const auto blendLook = [&](int blend) -> MaterialInstance* {
    if (blend < 1 || blend > 6) return t.look;
    const size_t i = (size_t)blend - 1;
    return i < t.sketchBlendLooks.size() && t.sketchBlendLooks[i]
               ? t.sketchBlendLooks[i]
               : t.look;
  };
  // Give each renderable of this mesh the material instance and submission
  // order of its pieces, and empty the primitives it no longer uses.
  auto& faces = s.engine->getRenderableManager();
  for (const Stage::Renderable& made : s.renderables) {
    if (made.of != &m) continue;
    const auto at = faces.getInstance(made.thing);
    const bool global = faces.isGlobalBlendOrderEnabledAt(at, 0);
    const size_t stride = std::max<uint16_t>(1, t.blendStride);
    const size_t base = global ? (size_t)t.lies * stride : 0;
    for (size_t i = 0; i < pieces.size(); ++i) {
      MaterialInstance* look = pieces[i].shader >= 0
                                   ? worn[(size_t)pieces[i].shader]
                                   : blendLook(pieces[i].blend);
      if (look) faces.setMaterialInstanceAt(at, i, look);
      const size_t sub = global ? std::min(i, stride - 1) : i;
      faces.setBlendOrderAt(
          at, i,
          (uint16_t)std::min<size_t>(32767, base + sub));
    }
    for (size_t k = ends.size(); k < t.sketchParts; ++k)
      faces.setGeometryAt(at, k, RenderableManager::PrimitiveType::TRIANGLES,
                          m.vb, m.ib, 0, 0);
  }
}

}  // namespace motolii
