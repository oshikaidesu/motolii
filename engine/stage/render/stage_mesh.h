#ifndef MOTOLII_STAGE_RENDER_STAGE_MESH_H_
#define MOTOLII_STAGE_RENDER_STAGE_MESH_H_
// Mesh geometry buffers, sketch descriptors, and GPU mesh upload helpers.

#include <math/mat4.h>

#include <cstdint>
#include <string>
#include <utility>
#include <vector>

#include "base/math_util.h"

namespace filament {
class BufferObject;
class IndexBuffer;
class Material;
class MaterialInstance;
class Texture;
class VertexBuffer;
}  // namespace filament

namespace motolii {

struct Stage;

inline constexpr double TAU = kTau;

struct SketchShape {
  std::vector<filament::math::float3> pos, nrm;
  std::vector<filament::math::float2> uv;
  std::vector<uint32_t> idx, edges;
};
struct SketchTold {
  std::string name, type;
  int count = 1, size = 1;
};
struct SketchPaint {
  filament::Material* material = nullptr;
  std::vector<SketchTold> told;
  int size = 0;
  std::vector<filament::MaterialInstance*> looks;
};
enum MeshUploadFlags : uint32_t {
  kMeshPos = 1u << 0,
  kMeshQuat = 1u << 1,
  kMeshUv = 1u << 2,
  kMeshIdx = 1u << 3,
  kMeshColor = 1u << 4,
  kMeshUv1 = 1u << 5,
  kMeshAll = 0x3Fu,
};

struct Mesh {
  std::vector<filament::math::float3> pos, nrm;
  std::vector<filament::math::float2> uv;
  std::vector<uint32_t> idx;
  std::vector<filament::math::quatf> quat;
  std::vector<filament::math::float4> color;
  std::vector<filament::math::float2> uv1;
  filament::VertexBuffer* vb = nullptr;
  filament::IndexBuffer* ib = nullptr;
  uint32_t vbRoom = 0, ibRoom = 0;
  std::vector<uint32_t> lastEnds;
  // Separate BufferObjects for GPU compute writes (layer_points.cpp).
  bool objects = false;
  filament::BufferObject* object[3] = {nullptr, nullptr, nullptr};
  std::vector<filament::Texture*> ownedTextures;
  uint64_t revision = 0;
};

void sheet_deep(Mesh* m, float deep);
Mesh* sketch_mesh();
void reshape(Stage& s, Mesh* m, const std::vector<uint32_t>& ends,
             uint32_t flags = kMeshAll);
void destroy_mesh_gpu(Stage& s, Mesh* m);
std::pair<filament::math::float3, filament::math::float3> pos_bounds(
    const std::vector<filament::math::float3>& pos);

}  // namespace motolii

#endif  // MOTOLII_STAGE_RENDER_STAGE_MESH_H_
