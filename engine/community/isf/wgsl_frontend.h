#ifndef MOTOLII_COMMUNITY_ISF_WGSL_FRONTEND_H_
#define MOTOLII_COMMUNITY_ISF_WGSL_FRONTEND_H_

// Dawn Tint AST/semantic WGSL frontend for binding normalization, frameRect
// wrapping, shader fusion, and static pointwise/alpha analysis (zero regex).
#include <cstdint>
#include <string>
#include <vector>

namespace motolii {

struct WgslReflection;

struct WgslBindingLayout {
  int textureCount = 0;
  int samplerCount = 0;
  int uniformCount = 0;
  uint32_t layeredMask = 0;
  uint32_t depthMask = 0;
  std::string parametersType;
};

struct WgslAnalysis {
  bool usesTime = false;
  bool usesFrameRect = false;
  bool hasForbiddenTextureOp = false;
  int sampleCalls = 0;
  bool pointwise = false;
  bool pointwiseSksl = false;
  std::string sampleExpr;
  bool earlyZeroFilter = false;
  bool premulReturn = false;
  bool preservesAlpha = false;
  bool preservesZeroAlpha = false;
  bool fillsAlpha = false;
};

// Rewrites a WGSL fragment shader that does not declare `frameRect`/`layerRect`
// so UVs and selected 2D textures (bit k = k-th 2D texture by binding) go
// through `frameRect`.
void wgsl_frame_wrap(std::string& code, uint32_t wrapTexMask = 1u);

// Normalizes `@group/@binding` declarations to Motolii's packed layout (textures
// at 2k, samplers at 2k+1, uniform after them) and renames `fn fs_main` -> `main`.
bool wgsl_rebind_and_normalize(const std::string& code, WgslBindingLayout& out,
                               std::string& outCode, std::string& why);

// Emits a single pointwise WGSL node rewritten with `_n{k}_` prefix and a
// callable `fn _n{k}_run(_frag: vec4<f32>, _uv: vec2<f32>) -> vec4<f32>`.
bool wgsl_emit_fused_node(const std::string& wgsl, size_t k, bool pointwiseSksl,
                          const std::string& sampleExpr,
                          const std::string& uniformVar,
                          const std::string& uniformStruct,
                          uint32_t uniformBytes, std::string& outBody,
                          std::string& outStructType);

// Static Tint AST/Sem analysis for pointwise fusion, zero-alpha preservation,
// dead-time detection, and opaque-alpha fill detection.
bool wgsl_analyze_shader(const std::string& wgsl, bool isSource, bool hasSpill,
                         bool hasAlpha, int passesCount,
                         const std::vector<std::string>& others,
                         WgslAnalysis& out);

// Parses WGSL once via Dawn Tint and populates reflection metadata plus
// (when `analysisOut` is non-null) static pointwise/alpha analysis.
bool wgsl_reflect_and_analyze(const std::string& wgsl, WgslReflection& reflOut,
                              std::string& why, bool isSource, bool hasSpill,
                              bool hasAlpha, int passesCount,
                              const std::vector<std::string>& others,
                              WgslAnalysis* analysisOut);

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_ISF_WGSL_FRONTEND_H_
