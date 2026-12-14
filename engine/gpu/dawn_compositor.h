#ifndef MOTOLII_GPU_DAWN_COMPOSITOR_H_
#define MOTOLII_GPU_DAWN_COMPOSITOR_H_
// Pure Google Dawn 2D/2.5D layer compositor with crop, mattes, and blend modes.

#include <webgpu/webgpu.h>

#include <cstddef>
#include <cstdint>
#include <memory>

#include "gpu/dawn_host.h"
#include "gpu/dawn_pass.h"

namespace motolii {

enum class DawnMatteMode : int32_t {
  None = 0, Alpha = 1, AlphaInv = 2, Luma = 3, LumaInv = 4,
};

enum class DawnBlendMode : int32_t {
  Normal = 0, Multiply = 1, Screen = 2, Overlay = 3, Darken = 4, Lighten = 5,
  ColorDodge = 6, ColorBurn = 7, HardLight = 8, SoftLight = 9, Difference = 10,
  Exclusion = 11, Add = 12, Subtract = 13,
};

struct DawnLayerQuad {
  WGPUTexture color = nullptr;
  WGPUTexture matte = nullptr;
  WGPUTexture chroma = nullptr;
  float mvp[16] = {1.f, 0.f, 0.f, 0.f, 0.f, 1.f, 0.f, 0.f,
                   0.f, 0.f, 1.f, 0.f, 0.f, 0.f, 0.f, 1.f};
  float halfSize[2] = {1.f, 1.f};
  float uvRect[4] = {0.f, 0.f, 1.f, 1.f};
  float crop[4] = {0.f, 0.f, 0.f, 0.f};
  float tint[4] = {1.f, 1.f, 1.f, 1.f};
  float filmRule[16] = {1.f, 0.f, 0.f, 0.f, 0.f, 1.f, 0.f, 0.f,
                        0.f, 0.f, 1.f, 0.f, 0.f, 0.f, 0.f, 1.f};
  float chromaKey[4] = {0.f, 0.f, 0.f, 0.f};  // rgb=key, a=threshold (>0 enables chroma key)
  float keySoft[2] = {0.f, 0.f};              // [0]=edge softness, [1]=spill range
  DawnBlendMode blend = DawnBlendMode::Normal;
  DawnMatteMode matteMode = DawnMatteMode::None;
  uint8_t uvQuarterTurns = 0;                 // 0..3 clockwise 90deg turns (video_layer.cpp)
  bool linearFilter = true;
  bool flipY = false;
  bool straightAlpha = false;
  bool nv12 = false;                          // true: Y in color (plane0), UV in chroma (plane1)
  bool linearInput = false;
};

struct DawnComposePass {
  WGPUTexture target = nullptr;
  uint32_t width = 0;
  uint32_t height = 0;
  bool clear = true;
  float clearColor[4] = {0.f, 0.f, 0.f, 0.f};
  WGPUTexture background = nullptr;
  const DawnLayerQuad* layers = nullptr;
  size_t layerCount = 0;
};

class DawnCompositor {
 public:
  DawnCompositor() = default;
  ~DawnCompositor();
  DawnCompositor(const DawnCompositor&) = delete;
  DawnCompositor& operator=(const DawnCompositor&) = delete;

  bool compose(DawnHost& host, const DawnComposePass& pass);
  bool render_matte(DawnHost& host, WGPUTexture matteOut, uint32_t width,
                    uint32_t height, const DawnLayerQuad* sources,
                    size_t count);

 private:
  bool ensure_ready(const DawnHost& host);
  bool ensure_scratch(const DawnHost& host, uint32_t w, uint32_t h,
                      WGPUTextureFormat fmt);

  const DawnHost* host_ = nullptr;
  OwnedTexture white_tex_;
  OwnedTexture clear_tex_;
  OwnedTexture scratch_tex_;
  uint32_t scratch_w_ = 0;
  uint32_t scratch_h_ = 0;
  WGPUTextureFormat scratch_fmt_ = WGPUTextureFormat_Undefined;
  std::unique_ptr<DawnPass> bg_pass_;
  std::unique_ptr<DawnPass> layer_pass_;
};

}  // namespace motolii

#endif  // MOTOLII_GPU_DAWN_COMPOSITOR_H_
