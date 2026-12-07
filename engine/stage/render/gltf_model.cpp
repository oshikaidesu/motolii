#include "stage/render/gltf_model.h"

#include <filament/Box.h>
#include <filament/Color.h>
#include <filament/Engine.h>
#include <filament/Material.h>
#include <filament/MaterialInstance.h>
#include <filament/RenderableManager.h>
#include <filament/Scene.h>
#include <filament/TransformManager.h>
#include <gltfio/Animator.h>
#include <gltfio/AssetLoader.h>
#include <gltfio/FilamentAsset.h>
#include <gltfio/FilamentInstance.h>
#include <gltfio/ResourceLoader.h>
#include <gltfio/TextureProvider.h>
#include <gltfio/materials/uberarchive.h>
#include <math/mat4.h>
#include <math/vec2.h>
#include <math/vec3.h>
#include <math/vec4.h>
#include <utils/Entity.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <filesystem>
#include <string>
#include <vector>
// cgltf is the glTF parser that gltfio is built on. It is already part of
// Filament's library.
#include <cgltf.h>

#include "base/file_read.h"
#include "stage/render/render_stage.h"

namespace motolii {

using filament::Aabb;
using filament::ACCURATE;
using filament::Color;
using filament::Material;
using filament::MaterialInstance;
using filament::sRGBColor;
using filament::math::float2;
using filament::math::float3;
using filament::math::float4;
using filament::math::mat4f;
namespace gltfio = filament::gltfio;

void solid_at(Solid* d, const std::string& name, double seconds, size_t nth) {
  gltfio::Animator* moves = d->asset->getAssetInstances()[nth]->getAnimator();
  if (!moves->getAnimationCount()) return;
  size_t which = 0;
  for (size_t i = 0; i < d->moves.size(); ++i)
    if (d->moves[i] == name) which = i;
  const float lasts = moves->getAnimationDuration(which);
  if (lasts <= 0.f) return;
  moves->applyAnimation(which,
                        (float)(seconds - lasts * std::floor(seconds / lasts)));
  moves->updateBoneMatrices();
}

namespace {
void solids_close(Stage& s) {
  if (s.solidMaterials) {
    auto* mats = static_cast<gltfio::MaterialProvider*>(s.solidMaterials);
    mats->destroyMaterials();
    delete mats;
    s.solidMaterials = nullptr;
  }
  if (s.solidTextures) {
    delete static_cast<gltfio::TextureProvider*>(s.solidTextures);
    s.solidTextures = nullptr;
  }
  if (s.solidKtx2) {
    delete static_cast<gltfio::TextureProvider*>(s.solidKtx2);
    s.solidKtx2 = nullptr;
  }
  if (s.solids) {
    auto* loader = static_cast<gltfio::AssetLoader*>(s.solids);
    gltfio::AssetLoader::destroy(&loader);
    s.solids = nullptr;
  }
}

// Returns the stage's gltfio AssetLoader, creating it with the default
// ubershader provider on first use.
gltfio::AssetLoader* solid_loader(Stage& s) {
  if (!s.solids) {
    gltfio::MaterialProvider* mats = gltfio::createUbershaderProvider(
        s.engine, UBERARCHIVE_DEFAULT_DATA, UBERARCHIVE_DEFAULT_SIZE);
    s.solidMaterials = mats;
    s.solids = gltfio::AssetLoader::create({s.engine, mats});
    s.solidsDrop = solids_close;
  }
  return (gltfio::AssetLoader*)s.solids;
}
}  // namespace

void solid_to(Stage& s, Solid* d, const mat4f& place, size_t nth) {
  auto& tm = s.engine->getTransformManager();
  tm.setTransform(tm.getInstance(d->asset->getAssetInstances()[nth]->getRoot()),
                  place * d->fit);
}

Solid* solid(Stage& s, const char* file, const mat4f& place, float high,
             int many) {
  const std::vector<uint8_t> bytes = read_bytes(file);
  Solid* d = new Solid;
  std::vector<gltfio::FilamentInstance*> ones((size_t)std::max(1, many));
  d->asset = bytes.empty() ? nullptr
                           : solid_loader(s)->createInstancedAsset(
                                 bytes.data(), (uint32_t)bytes.size(),
                                 ones.data(), ones.size());
  if (!d->asset) {
    delete d;
    return nullptr;
  }
  // Filament's gltf_viewer sets gltfPath so that the resources of a .gltf file
  // are found.
  gltfio::ResourceLoader resources(
      {.engine = s.engine, .gltfPath = file, .normalizeSkinningWeights = true});
  // The external resources of a .gltf, such as .bin files next to it. They are
  // read here and handed to gltfio, as it requires.
  std::vector<std::vector<uint8_t>> beside(d->asset->getResourceUriCount());
  for (size_t i = 0; i < beside.size(); ++i) {
    const char* part = d->asset->getResourceUris()[i];
    beside[i] = read_bytes(std::filesystem::path(file).parent_path() / part);
    resources.addResourceData(part, gltfio::ResourceLoader::BufferDescriptor(
                                        beside[i].data(), beside[i].size()));
  }
  if (!s.solidTextures) s.solidTextures = gltfio::createStbProvider(s.engine);
  if (!s.solidKtx2) s.solidKtx2 = gltfio::createKtx2Provider(s.engine);
  gltfio::TextureProvider* reader = (gltfio::TextureProvider*)s.solidTextures;
  resources.addTextureProvider("image/png", reader);
  resources.addTextureProvider("image/jpeg", reader);
  if (s.solidKtx2)
    resources.addTextureProvider("image/ktx2",
                                 (gltfio::TextureProvider*)s.solidKtx2);
  if (!resources.loadResources(d->asset)) {
    solid_loader(s)->destroyAsset(d->asset);
    delete d;
    return nullptr;
  }
  d->asset->releaseSourceData();
  const Aabb box = d->asset->getBoundingBox();
  d->fit = mat4f::scaling(high / std::max(box.max.y - box.min.y, 1e-6f)) *
           mat4f::translation(-0.5f * (box.min + box.max));
  solid_to(s, d, place);
  for (size_t i = 0; i < d->asset->getEntityCount(); ++i)
    if (s.engine->getRenderableManager().hasComponent(
            d->asset->getEntities()[i]))
      d->parts.push_back(d->asset->getEntities()[i]);
  s.scene->addEntities(d->parts.data(), d->parts.size());
  gltfio::Animator* moves = d->asset->getInstance()->getAnimator();
  // Name each animation. An unnamed one is called move<number>, and spaces
  // become underscores.
  for (size_t i = 0; i < moves->getAnimationCount(); ++i) {
    const char* name = moves->getAnimationName(i);
    std::string word = name && *name ? name : "move" + std::to_string(i + 1);
    std::replace(word.begin(), word.end(), ' ', '_');
    d->moves.push_back(word);
  }
  // Loop the first animation as the stage's time advances.
  if (moves->getAnimationCount()) {
    d->seconds = moves->getAnimationDuration(0);
    if (d->seconds > 0.f) {
      s.playing[d] = [d, moves](double now) {
        const float phase =
            (float)(now + d->starts -
                    d->seconds * std::floor((now + d->starts) / d->seconds));
        moves->applyAnimation(0, phase);
        moves->updateBoneMatrices();
      };
    }
  }
  return d;
}

Mesh* solid_mesh(const char* file) {
  cgltf_options how{};
  cgltf_data* read = nullptr;
  if (cgltf_parse_file(&how, file, &read) != cgltf_result_success)
    return nullptr;
  if (cgltf_load_buffers(&how, read, file) != cgltf_result_success)
    return cgltf_free(read), nullptr;
  Mesh* m = new Mesh;
  for (cgltf_size n = 0; n < read->nodes_count; ++n) {
    const cgltf_node& node = read->nodes[n];
    if (!node.mesh) continue;
    float to[16];
    cgltf_node_transform_world(&node, to);
    const mat4f world(float4{to[0], to[1], to[2], to[3]},
                      float4{to[4], to[5], to[6], to[7]},
                      float4{to[8], to[9], to[10], to[11]},
                      float4{to[12], to[13], to[14], to[15]});
    const filament::math::mat3f normalMat =
        transpose(inverse(world.upperLeft()));
    for (cgltf_size p = 0; p < node.mesh->primitives_count; ++p) {
      const cgltf_primitive& part = node.mesh->primitives[p];
      const cgltf_accessor* places = nullptr;
      const cgltf_accessor* ways = nullptr;
      const cgltf_accessor* uvs = nullptr;
      for (cgltf_size a = 0; a < part.attributes_count; ++a) {
        if (part.attributes[a].type == cgltf_attribute_type_position)
          places = part.attributes[a].data;
        if (part.attributes[a].type == cgltf_attribute_type_normal)
          ways = part.attributes[a].data;
        if (part.attributes[a].type == cgltf_attribute_type_texcoord &&
            part.attributes[a].index == 0)
          uvs = part.attributes[a].data;
      }
      if (part.type != cgltf_primitive_type_triangles || !places) continue;
      const uint32_t first = (uint32_t)m->pos.size();
      for (cgltf_size v = 0; v < places->count; ++v) {
        float at[3] = {0, 0, 0}, faces[3] = {0, 0, 1}, tc[2] = {0, 0};
        cgltf_accessor_read_float(places, v, at, 3);
        if (ways) cgltf_accessor_read_float(ways, v, faces, 3);
        if (uvs) cgltf_accessor_read_float(uvs, v, tc, 2);
        m->pos.push_back((world * float4{at[0], at[1], at[2], 1.f}).xyz);
        const float3 n = normalMat * float3{faces[0], faces[1], faces[2]};
        const float nl = length(n);
        m->nrm.push_back(nl > 1e-6f ? n / nl : float3{0.f, 0.f, 1.f});
        m->uv.push_back(float2{tc[0], tc[1]});
      }
      const cgltf_size corners =
          part.indices ? part.indices->count : places->count;
      const size_t idxStart = m->idx.size();
      for (cgltf_size i = 0; i < corners; ++i) {
        const cgltf_size local =
            part.indices ? cgltf_accessor_read_index(part.indices, i) : i;
        if (local >= places->count) continue;
        m->idx.push_back(first + (uint32_t)local);
      }
      // Trim trailing incomplete triangle if any out-of-range indices were skipped.
      const size_t added = m->idx.size() - idxStart;
      if (added % 3 != 0) m->idx.resize(idxStart + (added / 3) * 3);
      // The file has no normals, so each corner gets the flat normal of its
      // triangle.
      if (!ways)
        for (size_t i = idxStart; i + 2 < m->idx.size(); i += 3) {
          const float3 flat =
              normalize(cross(m->pos[m->idx[i + 1]] - m->pos[m->idx[i]],
                              m->pos[m->idx[i + 2]] - m->pos[m->idx[i]]));
          for (int k = 0; k < 3; ++k) m->nrm[m->idx[i + (size_t)k]] = flat;
        }
    }
  }
  cgltf_free(read);
  if (m->idx.empty()) return delete m, nullptr;
  const auto [low, high] = pos_bounds(m->pos);
  const float fit = 1.f / std::max(high.y - low.y, 1e-6f);
  for (float3& p : m->pos) p = (p - 0.5f * (low + high)) * fit;
  return m;
}

void plain(MaterialInstance* look, float3 colour, const Surface& is) {
  const auto put = [&](const char* name, float v) {
    if (look->getMaterial()->hasParameter(name)) look->setParameter(name, v);
  };
  if (look->getMaterial()->hasParameter("color"))
    look->setParameter("color",
                       float4{Color::toLinear<ACCURATE>(sRGBColor{colour}), 1.f});
  put("opacity", 1.f);
  put("roughness", is.roughness);
  put("metalOff", is.metallic - 0.08f);
  put("reflectanceOff", is.reflectance - 0.5f);
  put("clearCoat", is.coat);
  put("clearCoatRoughness", is.coatRoughness);
  put("glowing", is.glow);
  put("sheen", is.sheen);
  put("anisotropy", is.anisotropy);
  put("thickness", is.thickness);
}

void solid_fill(Stage& s, Solid* d, float3 colour, const Surface& is,
                const char* model) {
  Material* lit = material(s, model);
  if (!lit) return;
  MaterialInstance* look = lit->createInstance();
  d->fillLooks.push_back(look);
  plain(look, colour, is);
  auto& faces = s.engine->getRenderableManager();
  for (const utils::Entity part : d->parts) {
    const auto one = faces.getInstance(part);
    for (size_t part = 0; part < faces.getPrimitiveCount(one); ++part)
      faces.setMaterialInstanceAt(one, part, look);
  }
}

namespace {
// Adds the model to the scene or removes it, according to `in`.
void solid_seen(Stage& s, Solid* d, bool in) {
  if (in)
    s.scene->addEntities(d->parts.data(), d->parts.size());
  else
    s.scene->removeEntities(d->parts.data(), d->parts.size());
}
}  // namespace

void solid_off(Stage& s, Solid* d) {
  s.playing.erase(d);
  solid_seen(s, d, false);
  solid_loader(s)->destroyAsset(d->asset);
  for (MaterialInstance* look : d->fillLooks)
    if (look) s.engine->destroy(look);
  delete d;
}

void solid_morph(Stage& s, Solid* d, const std::vector<float>& weights,
                 size_t nth) {
  if (!d || !d->asset || weights.empty()) return;
  auto* instances = d->asset->getAssetInstances();
  if (!instances || nth >= d->asset->getAssetInstanceCount()) return;
  gltfio::FilamentInstance* inst = instances[nth];
  auto& faces = s.engine->getRenderableManager();
  const utils::Entity* ents = inst->getEntities();
  const size_t nEnts = inst->getEntityCount();
  for (size_t i = 0; i < nEnts; ++i) {
    const auto ri = faces.getInstance(ents[i]);
    if (!ri) continue;
    const size_t mc = faces.getMorphTargetCount(ri);
    if (mc == 0) continue;
    faces.setMorphWeights(ri, weights.data(), std::min(mc, weights.size()), 0);
  }
}

std::vector<std::string> solid_nodes(const Solid* d) {
  std::vector<std::string> out;
  if (!d || !d->asset) return out;
  const utils::Entity* ents = d->asset->getEntities();
  const size_t n = d->asset->getEntityCount();
  for (size_t i = 0; i < n; ++i) {
    if (const char* name = d->asset->getName(ents[i]); name && *name)
      out.emplace_back(name);
  }
  return out;
}

}  // namespace motolii
