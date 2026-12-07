#include "document/match/match_models.h"

#include <filament/Engine.h>
#include <filament/Material.h>
#include <filament/MaterialInstance.h>
#include <filament/RenderableManager.h>
#include <filament/TextureSampler.h>
#include <math/mat4.h>
#include <math/vec3.h>

#include <algorithm>
#include <cstddef>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <map>
#include <mutex>
#include <string>
#include <system_error>
#include <unordered_map>
#include <vector>

#include "community/isf/isf.h"
#include "community/playcanvas/splatfx.h"
#include "community/three/solid_three.h"
#include "document/card_table.h"
#include "document/document.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/fx_list.h"
#include "document/evaluate/material.h"
#include "document/evaluate/value_at.h"
#include "document/match/rebuild.h"
#include "shelf/shelf_folders.h"
#include "stage/layer_effects/layer_fx.h"
#include "stage/render/gltf_model.h"
#include "stage/render/point_cloud.h"
#include "stage/render/render_layers.h"
#include "stage/render/render_stage.h"

namespace motolii {

using filament::Material;
using filament::MaterialInstance;
using filament::TextureSampler;
using filament::math::float3;
using filament::math::mat4f;

namespace {

// Builds the mesh of a built-in shape from its shelf file, with parameters
// that keep the sizes of the engine's older cube/torus/sphere/gem functions.
// Returns a new Mesh*. shape is one of "gem", "cube", "ball", "torus".
// Static prototype cache avoids re-invoking QuickJS on repeated builds.
Mesh* built_in_mesh(const std::string& shape) {
  struct BuiltInProto {
    std::vector<filament::math::float3> pos, nrm;
    std::vector<filament::math::float2> uv;
    std::vector<uint32_t> idx;
  };
  static std::mutex cacheLock;
  static std::unordered_map<std::string, BuiltInProto> cache;

  const std::string key =
      (shape == "gem" || shape == "cube" || shape == "ball") ? shape : "torus";
  auto cloneProto = [](const BuiltInProto& proto) {
    Mesh* m = new Mesh;
    // Separate buffer objects let GPU points modifiers deform built-in 3D
    // solids directly in-place without an offscreen Plane.js detour.
    m->objects = true;
    m->pos = proto.pos;
    m->nrm = proto.nrm;
    m->uv = proto.uv;
    m->idx = proto.idx;
    return m;
  };
  {
    std::lock_guard<std::mutex> hold(cacheLock);
    if (auto it = cache.find(key); it != cache.end())
      return cloneProto(it->second);
  }

  std::string file;
  std::map<std::string, double> numbers;
  if (key == "gem")
    // gem(0.5f): radius 0.5, as Icosahedron.js gives at size=1 and h=1.
    file = "Icosahedron.js", numbers["size"] = 1.0;
  else if (key == "cube")
    // cube(0.1f): a unit cube rounded by 0.1, as Cube.js gives at size=1,
    // smoothing=0.1.
    file = "Cube.js", numbers["size"] = 1.0, numbers["smoothing"] = 0.1;
  else if (key == "ball")
    // sphere(0.5f): a ball of radius 0.5, as Ellipsoid.js gives with its
    // defaults (width=height=depth=1, h=1).
    file = "Ellipsoid.js", numbers["width"] = 1.0, numbers["height"] = 1.0,
    numbers["depth"] = 1.0;
  else
    // torus(0.37f, 0.13f): a ring of major radius 0.37 and minor 0.13. Torus.js
    // computes r = radius * h / 2 and tube_radius = tube * r.
    file = "Torus.js", numbers["radius"] = 0.74, numbers["tube"] = 0.13 / 0.37;
  std::string full;
  for (const std::filesystem::path& folder : doc_folders("solids"))
    if (std::error_code wrong;
        std::filesystem::exists(folder / file, wrong))
      full = (folder / file).generic_string();
  if (full.empty()) return nullptr;
  SolidMesh built;
  std::string why;
  if (!solid_three(full, numbers, {}, 1.0, 1.0, {}, 0, 0, built, why) ||
      built.pos.empty() || built.idx.empty()) {
    std::fprintf(stderr, "the shape %s is not built: %s\n", shape.c_str(),
                 why.substr(0, 400).c_str());
    return nullptr;
  }
  const size_t verts = built.pos.size() / 3;
  if (verts == 0) return nullptr;
  BuiltInProto proto;
  proto.pos.resize(verts);
  proto.nrm.resize(verts, float3{0.f, 0.f, 1.f});
  proto.uv.resize(built.uv.size() / 2);
  std::memcpy(proto.pos.data(), built.pos.data(), verts * 3 * sizeof(float));
  const size_t nrmVerts = std::min(verts, built.nrm.size() / 3);
  if (nrmVerts > 0)
    std::memcpy(proto.nrm.data(), built.nrm.data(),
                nrmVerts * 3 * sizeof(float));
  if (!proto.uv.empty())
    std::memcpy(proto.uv.data(), built.uv.data(),
                proto.uv.size() * 2 * sizeof(float));
  proto.idx = std::move(built.idx);
  Mesh* m = cloneProto(proto);
  {
    std::lock_guard<std::mutex> hold(cacheLock);
    cache.emplace(key, std::move(proto));
  }
  return m;
}

// What the surface of a solid layer is made of, as the project says.
// material: the name of the material it wears. glass: that material is glass.
// coloured: its fill is a colour. surface: the parameters of Filament's lit
// surface. shading: the shading model, and model: the material file for it.
// own: the material is one of the built-in ones rather than Filament's lit
// surface. tone: the colour of the surface.
struct ModelSurface {
  std::string material;
  bool glass, coloured;
  Surface surface;
  std::string shading;
  const char* model;
  bool own;
  float3 tone;
};

// Reads what the surface of the layer is made of.
ModelSurface model_surface(LayerBuild& build) {
  Doc& d = build.d;
  const int layer = build.layer;
  const std::string& fill = build.fill;
  const float3 colour = build.colour;
  const std::string material = doc_material(d, layer);
  const bool glass = material == "glass",
             coloured = !fill.empty() && fill != "glass";
  const Surface surface{(float)build.number("metallic", 0.0),
                        (float)build.number("roughness", 0.35),
                        (float)build.number("reflectance", 0.5),
                        (float)build.number("clear_coat", 0),
                        (float)build.number("clear_coat_roughness", 0),
                        (float)build.number("emissive", 0),
                        (float)build.number("sheen", 0),
                        (float)build.number("anisotropy", 0),
                        (float)build.number("thickness", 0.5)};
  const std::string shading = build.word("shading");
  // With clip on, use the material variant that a matte can cut.
  const char* model =
      build.number("clip", 0) > 0.5 && (shading.empty() || shading == "lit")
          ? "floor_lit_matte.filamat"
          : surface_model(shading);
  // True when the material is one of the built-in ones rather than
  // Filament's lit surface. It is applied by solid_wear.
  const bool own = doc_among("filament_glass lacquer bubble", material);
  const float3 tone = coloured ? colour
                      : shading == "shadow_catcher"
                          ? float3{0.f}
                          : float3{0xd9, 0xd2, 0xc3} / 255.f;
  return ModelSurface{material, glass, coloured, surface,
                      shading,  model, own,      tone};
}

// Sets the glass material parameters from the document, with defaults
// when they are not set.
void glassy(Doc& d, int layer, MaterialInstance* look) {
  const double at = doc_stage_now(d);
  look->setParameter("ior", (float)doc_number(d, layer, "ior", at, 1.5)),
      look->setParameter("split",
                         (float)doc_number(d, layer, "dispersion", at, 0.1));
  look->setParameter("swim", (float)doc_number(d, layer, "swim", at, 0.5)),
      look->setParameter("dark", (float)doc_number(d, layer, "dark", at, 4));
  look->setParameter("vivid", (float)doc_number(d, layer, "vivid", at, 1.3));
}

// Puts the mesh on the stage in `copies` copies, wearing the built-in material
// of the layer.
MaterialInstance* with_material(LayerBuild& build, const ModelSurface& wear,
                                Mesh* m, int copies) {
  Doc& d = build.d;
  Stage& s = build.s;
  const int layer = build.layer;
  const double at = doc_stage_now(d);
  const std::string& material = wear.material;
  const bool coloured = wear.coloured;
  const float3 tone = wear.tone;
  return solid_wear(
      s, m, std::vector<mat4f>((size_t)std::max(1, copies), mat4f{}), material,
      material == "filament_glass" && !coloured ? float3{1.f} : tone,
      (float)doc_number(d, layer, "ior", at, 1.5),
      (float)doc_number(d, layer, "dispersion", at, 0.1),
      (float)doc_number(d, layer, "swim", at, 0.5),
      (float)doc_number(d, layer, "dark", at, 4),
      (float)doc_number(d, layer, "vivid", at, 1.3),
      (float)doc_number(d, layer, "metallic", at, 0.0));
}

// One of the built-in shapes: a gem, a cube, a ball, a ring, or the mesh a
// p5.js sketch draws.
void built_in_model(LayerBuild& build, const ModelSurface& wear) {
  Doc& d = build.d;
  Stage& s = build.s;
  const int layer = build.layer;
  DocShownLayer& made = build.made;
  const std::string& shape = build.shape;
  const float3 colour = build.colour;
  const bool glass = wear.glass, coloured = wear.coloured, own = wear.own;
  const Surface& surface = wear.surface;
  const char* model = wear.model;
  made.sketch = shape == "sketch";
  made.shape = made.sketch ? sketch_mesh() : built_in_mesh(shape);
  if (!made.shape) {
    build.why = "the shape " + shape + " is not built";
    return;
  }
  MaterialInstance* look =
      glass ? thick_glass(s, made.shape, {mat4f{}})
      : own && !made.sketch
          ? with_material(build, wear, made.shape,
                          (int)build.number("copies", 1))
          : add(s, made.shape, made.sketch ? "sketch.filamat" : model,
                std::vector<mat4f>(
                    (size_t)std::max(1, (int)build.number("copies", 1)),
                    mat4f{}));
  made.look = look;
  if (look && glass) glassy(d, layer, look);
  if (look && made.sketch)
    // Same as sketch.mat's picture samplers and sketch.cpp's PICTURES limit.
    for (int i = 0; i < 9; ++i)
      look->setParameter(("picture" + std::to_string(i)).c_str(),
                         white_point(s), TextureSampler());
  if (!look) {
    destroy_mesh_gpu(s, made.shape);
    delete made.shape;
    made.shape = nullptr;
  } else if (!glass && !(own && !made.sketch))
    plain(look, made.sketch && !coloured ? float3{1.f} : wear.tone, surface);
}

// A point cloud: its grains are drawn from one buffer (point_cloud.h).
void point_cloud(LayerBuild& build) {
  Doc& d = build.d;
  Stage& s = build.s;
  const int layer = build.layer;
  DocShownLayer& made = build.made;
  const std::string& file = build.file;
  std::string& why = build.why;
  // A PlayCanvas splat effect on the cloud. The look is built with it.
  for (const std::string& w : doc_fx_list(d, layer))
    if (std::filesystem::path(w).extension() == ".mjs") made.splatFxFile = w;
  std::string effectWhy;
  Material* with =
      made.splatFxFile.empty()
          ? nullptr
          : points_effect(s, made.splatFxFile, made.splatFx, effectWhy);
  if (!effectWhy.empty()) std::fprintf(stderr, "%s\n", effectWhy.c_str());
  float3 box[2];
  made.shape =
      points(s, file.c_str(), why, &made.look, with, &made.splatPlain, box);
  // The effect gets the bounding box of the cloud itself.
  if (made.splatFx)
    for (int c = 0; c < 3; ++c)
      made.splatFx->usual(std::string("aabbMin_") + "xyz"[c], box[0][c]),
          made.splatFx->usual(std::string("aabbMax_") + "xyz"[c], box[1][c]);
  made.grains = made.shape != nullptr;
}

// A file's shape as glass, or with a built-in material: only its triangles are
// used, because the glass draws a shape three times.
void file_model_with_material(LayerBuild& build, const ModelSurface& wear) {
  Doc& d = build.d;
  Stage& s = build.s;
  const int layer = build.layer;
  DocShownLayer& made = build.made;
  const std::string& file = build.file;
  const bool glass = wear.glass, own = wear.own;
  made.shape = solid_mesh(file.c_str());
  if (made.shape) made.shape->objects = true;
  const int copies = std::max(1, (int)build.number("copies", 1));
  MaterialInstance* look =
      !made.shape ? nullptr
      : glass     ? thick_glass(s, made.shape, {mat4f{}})
      : own       ? with_material(build, wear, made.shape, copies)
                  : add(s, made.shape, wear.model,
                        std::vector<mat4f>((size_t)copies, mat4f{}));
  made.look = look;
  if (!look) {
    if (made.shape) {
      destroy_mesh_gpu(s, made.shape);
      delete made.shape;
      made.shape = nullptr;
    }
  } else if (glass)
    glassy(d, layer, look);
  else if (!own)
    plain(look, wear.tone, wear.surface);
}

}  // namespace

void match_model(LayerBuild& build) {
  Stage& s = build.s;
  DocShownLayer& made = build.made;
  const std::string &file = build.file, &shape = build.shape;
  const long rgb = build.rgb;
  const std::vector<filament::math::float4>& ramp = build.ramp;
  const float3 colour = build.colour;
  std::string& why = build.why;
  // One of the built-in shapes, or a file. Its fill is its surface: a
  // colour, or the material glass. The material comes from the Material
  // group of the Create tab, or from a fill of glass as in older documents.
  const ModelSurface wear = model_surface(build);
  const bool glass = wear.glass, coloured = wear.coloured, own = wear.own;
  const Surface& surface = wear.surface;
  const std::string& shading = wear.shading;
  std::string customMatKey;
  for (const std::string& w : doc_fx_list(build.d, build.layer)) {
    const std::string src = fx_source(w);
    if (std::filesystem::path(src).extension() == ".mat") {
      std::error_code ec;
      const auto st = std::filesystem::last_write_time(src, ec);
      const long long stamp = ec ? 0ll : (long long)st.time_since_epoch().count();
      const std::string key = "mat:" + src + "@" + std::to_string(stamp);
      if (!s.materials.count(key)) {
        std::string matWhy;
        const std::vector<uint8_t> pkg =
            custom_material_compile(src, s.engine->getJobSystem(), matWhy);
        if (!pkg.empty()) {
          if (Material* mat = Material::Builder()
                                  .package(pkg.data(), pkg.size())
                                  .build(*s.engine)) {
            mat->compile(Material::CompilerPriorityQueue::HIGH);
            s.materials[key] = mat;
          }
        } else if (!matWhy.empty()) {
          std::fprintf(stderr, "custom .mat %s: %s\n", src.c_str(),
                       matWhy.c_str());
        }
      }
      if (s.materials.count(key) && s.materials[key]) {
        customMatKey = key;
        made.customMatFile = w;
        made.customMatStamp = stamp;
      }
    }
  }
  ModelSurface effectiveWear = wear;
  if (!customMatKey.empty()) effectiveWear.model = customMatKey.c_str();
  const char* model = effectiveWear.model;
  const bool has_points_fx = [&] {
    for (const std::string& w : doc_fx_list(build.d, build.layer))
      if (points_is(w)) return true;
    return false;
  }();
  if (coloured && rgb < 0 && ramp.empty())
    why = "a solid's fill is six digits, as ff3366, or glass";
  else if (!shape.empty())
    built_in_model(build, effectiveWear);
  else if (std::filesystem::path(file).extension() == ".ply")
    point_cloud(build);
  else if (glass || own || has_points_fx)
    file_model_with_material(build, effectiveWear);
  // Keep the file's own look unless a fill colour, a shading or a custom .mat
  // is given.
  else if ((made.solid = solid(s, file.c_str(), mat4f{}, 1.f,
                               (int)build.number("copies", 1))) &&
           (rgb >= 0 || !shading.empty() || !customMatKey.empty()))
    solid_fill(s, made.solid, wear.tone, surface, model);
  // Shadow catchers receive shadows without casting them; holdouts neither cast
  // nor receive shadows so invisible proxies never shadow the stage.
  if (shading == "shadow_catcher" || shading == "holdout") {
    const bool recv = shading == "shadow_catcher";
    doc_parts(s, made,
              [recv](filament::RenderableManager& rm,
                     filament::RenderableManager::Instance inst) {
                rm.setCastShadows(inst, false);
                rm.setReceiveShadows(inst, recv);
              });
  }
  // The document sets its time.
  if (made.solid) s.playing.erase(made.solid);
}

}  // namespace motolii
