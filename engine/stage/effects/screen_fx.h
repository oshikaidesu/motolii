#ifndef MOTOLII_STAGE_EFFECTS_SCREEN_FX_H_
#define MOTOLII_STAGE_EFFECTS_SCREEN_FX_H_
// Whole-screen and per-layer WGSL/ISF effect definitions and stack execution.
#include <array>
#include <cstdint>
#include <filesystem>
#include <functional>
#include <map>
#include <memory>
#include <string>
#include <vector>

#include "shelf/fx_entry.h"
#include "gpu/dawn_pass.h"
#include "stage/effects/fx_plugin.h"
#include "stage/render/render_stage.h"

namespace filament {
class RenderTarget;
class Texture;
class View;
}  // namespace filament

namespace motolii {

struct WgslAnalysis;

inline constexpr uint64_t kMaxComputeStateBytes = 256ull * 1024ull * 1024ull;

struct ScreenFx {
  std::string file, instance_id, trouble;
  mutable std::string cachedNumbersKey;
  const std::string& numbers_key() const {
    if (!cachedNumbersKey.empty()) return cachedNumbersKey;
    if (instance_id.empty()) return file;
    cachedNumbersKey = instance_id + ":" + file;
    return cachedNumbersKey;
  }
  std::vector<ScriptParameter> parameters;
  enum class FieldKind : uint8_t {
    Param = 0, Time, ClipTime, FrameRect, PassRect, Aspect, Resolution, Screen,
    Duration, Layer, Width, Height, Frame, PassIndex, HistoryHead, HistoryCount,
    CameraNear, CameraFar, CameraFov, CameraPos, CameraForward,
  };
  struct Field {
    std::string name;
    uint32_t at = 0, floats = 1;
    bool whole = false;  // i32 or u32
    FieldKind kind = FieldKind::Param;
    double usual[4] = {0, 0, 0, 0};
    std::string paramNames[4];
    std::string docParamKeys[4];
    float paramVal[4] = {0.f, 0.f, 0.f, 0.f};
    bool useCachedVal = false;
    bool hasDynamicKey = false;
  };
  std::vector<Field> fields;
  uint32_t bytes = 0;
  bool hasFrameRect = false;
  bool pointwise = false;
  bool pointwiseSksl = false;
  bool preservesZeroAlpha = false;
  // Output alpha == input alpha; toLinear zeroes RGB where alpha == 0.
  bool preservesAlpha = false;
  // Paints opaque alpha across transparent areas; effect_mask=auto clips it.
  bool fillsAlpha = false;
  bool usesTime = true;
  // O(1) mask of time/frame uniform slots skipped by static cache hashing.
  bool hasTimeFields = false;
  uint64_t timeSkipBits = 0;
  std::vector<uint8_t> timeSkipMask;
  // Unbounded falls back to full stage corners (doc_fx_sides).
  enum class SpillKind : uint8_t { Unbounded = 0, Zero, FixedPx, ParamPx };
  SpillKind spillKind = SpillKind::Unbounded;
  int spillField = -1;
  float spillScale = 1.f;
  float spillBase = 0.f;
  float spillCap = 0.f;
  std::string padSpec, bypassParam;
  int bypassField = -1;
  float bypassBelow = 0.f;
  // Neutral strength field for zero-ghost serial cascade & sandwich homotopy.
  int strengthField = -1;
  float strengthNeutral = 0.f;
  float strengthScale = 1.f;
  std::string wgsl, uniformStruct, uniformVar, sampleExpr;
  std::vector<float> paramBuf;
  uint64_t paramValsFrame = 0;
  uint64_t paramBufFrame = 0;
  uint32_t paramBufW = 0, paramBufH = 0;
  int paramBufPass = -1;
  struct SharedScreen* shared = nullptr;
  DawnPass* gpuPass = nullptr;
  bool isCompute = false;
  bool hasStepEntry = false;
  bool computeStateReadOnly = false;
  uint32_t computeStateCount = 0;
  uint32_t computeStateStride = 16;
  uint32_t computeWgX = 8, computeWgY = 8, stepWgX = 64;
  int computeOutBinding = 0;
  int computeOutAccess = 0;  // 0 = WriteOnly, 1 = ReadWrite
  int computeOutFormat = 0;  // 0 = RGBA8Unorm, 1 = RGBA16Float, 2 = RGBA32Float, 3 = BGRA8Unorm
  int computeUniformBinding = -1;
  int computeStateBinding = -1;
  int computeInTexBinding = -1;
  int computeInSamplerBinding = -1;
  std::string computeMainEntry = "main";
  std::shared_ptr<struct ComputeProgram> computeProg;
  std::shared_ptr<struct ComputeInstance> computeInst;
  int textureCount = 1;
  bool spill = false;
  bool alpha = false;
  bool linearSpace = false;
  int sampler = 0;
  struct Target {
    std::string name;
    bool persistent = false, fine = false;
    double share[2] = {1, 1};
    int points[2] = {0, 0};
    WGPUTexture wgpu[2] = {nullptr, nullptr};
    int front = 0;
    uint32_t w = 0, h = 0;
  };
  std::vector<Target> targets;
  std::vector<int> passes;  // -1 = output
  unsigned layered = 0;
  unsigned depthMask = 0;
  int historyFrames = 0, head = -1;
  int feedbackWindow = 0;
  double historyShare = 1;
  WGPUTexture history = nullptr;
  std::vector<std::string> others;
  std::vector<WGPUTexture> othersWgpu;  // nullptr = effect's own input
  std::vector<std::string> images;
  std::vector<WGPUTexture> imagesBuilt;
  bool source = false;
  // {left, top, width, height} as shares.
  double frame[4] = {0, 0, 1, 1}, pass[4] = {0, 0, 1, 1};
  struct Sound {
    bool is = false, fft = false, audioLink = false;
    int wide = 0;
    std::string cacheKey;
  };
  std::vector<Sound> sounds;
  uint32_t hw = 0, hh = 0;
  double lastNow = -1e9;
  std::filesystem::file_time_type stamp{};
  int seen = -1;
};
std::filesystem::file_time_type screen_stamp(const std::string& file);

// Image k at binding 2k, sampler at 2k+1, params after.
bool screen_read(ScreenFx& fx, std::string& code,
                 WgslAnalysis* analysisOut = nullptr,
                 bool* analysisValid = nullptr);

// Spec-compliant WGSL uniform struct field layout for GPU compute shaders.
struct ScreenUniformField {
  std::string name;
  uint32_t offset = 0;
  uint32_t count = 1;
  bool isInt = false;
};
bool screen_reflect_uniform(const std::string& wgsl,
                            std::vector<ScreenUniformField>& fields,
                            uint32_t& bytes);

struct StepComposite {
  enum MaskMode : uint8_t { MaskNone = 0, MaskSelf = 1, MaskExternal = 2 };
  enum OutputMode : uint8_t {
    OutputEffect = 0, OutputLumaMask = 1, OutputAlphaMask = 2, OutputKeyBlack = 3
  };
  enum BlendMode : uint8_t {
    BlendNormal = 0, BlendAdd = 1, BlendScreen = 2, BlendMultiply = 3, BlendOverlay = 4
  };
  MaskMode maskMode = MaskNone;
  bool maskAuto = true;
  bool maskInvert = false;
  OutputMode outputMode = OutputEffect;
  bool outputInvert = false;
  float bgColor[3] = {0.f, 0.f, 0.f};
  float bgOpacity = 0.f;
  BlendMode blendMode = BlendNormal;
  float opacity = 1.f;
  uint8_t maskEdgeMode = 0;  // 0=smooth, 1=solid
  WGPUTexture externalMaskWgpu = nullptr;
  const Canvas2D* externalMaskCanvas = nullptr;
  const ScreenStack* externalMaskStack = nullptr;
  const Mesh* externalMaskMesh = nullptr;
  filament::math::mat4f externalMaskPlace{};
  // Inverse 3x3 (3x4 packed): effect NDC -> external mask local plane.
  float maskHomography[12] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0};

  MaskMode resolvedMask(bool autoSelf) const {
    if (maskAuto) return autoSelf ? MaskSelf : MaskNone;
    if (maskMode == MaskExternal && !externalMaskWgpu && !externalMaskCanvas &&
        !externalMaskStack && !externalMaskMesh)
      return MaskNone;
    return maskMode;
  }
  bool active(bool autoSelf) const {
    return resolvedMask(autoSelf) != MaskNone || outputMode != OutputEffect ||
           bgOpacity > 1e-4f || blendMode != BlendNormal ||
           opacity < 1.f - 1e-4f;
  }
};

struct ScreenStack {
  std::string files;
  std::vector<ScreenFx*> fx;
  bool readsBehind = false;
  // True if an effect samples backdrop in screen space (prevents local-space pass).
  bool readsBackdropDirect = false;
  bool hasEndImage = false;
  // Adjustment layers (shape == "null") skip auto-clipping generators.
  bool isAdjustmentLayer = false;
  WGPUTexture backdropWgpu = nullptr;
  WGPUTexture backdropSrgbWgpu = nullptr;
  bool hasBackdropHomography = false;
  float backdropHomography[12] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0};
  bool wide = false;
  bool allPointwiseTight = false;
  // >= 0 bounded spill margin in px; < 0 unbounded (full stage sides).
  double boundPadPx = -1.0;
  // Needs 128px bake margin so RENDERSIZE stays invariant.
  bool anyHasFrameRect = false;
  double thingSeen[4] = {0, 0, 0, 0};
  double layerRectPx[4] = {0, 0, 0, 0};
  bool hasLayerRectPx = false;
  std::vector<std::array<float, 4>> splitPieces;
  std::string layerText;
  double own[4] = {0, 0, 1, 1};
  double frame[4] = {0, 0, 1, 1};
  double box[4] = {0, 0, 0, 0};
  int ground = -1;
  uint32_t compH = 0;
  std::map<std::string, ScreenFx*> built;
  filament::Texture* shot = nullptr;
  filament::Texture* depth = nullptr;
  filament::Texture* depthColor = nullptr;
  filament::RenderTarget* depthTarget = nullptr;
  filament::View* depthView = nullptr;
  WGPUTexture clearWgpu = nullptr;
  filament::RenderTarget* target = nullptr;
  filament::Texture* between[2] = {nullptr, nullptr};
  filament::RenderTarget* betweenTarget[2] = {nullptr, nullptr};
  struct PooledLayerSlot* shotSlot = nullptr;
  struct PooledLayerSlot* outSlot = nullptr;
  std::vector<std::shared_ptr<FxPlugin>> rack;
  std::vector<std::string> stepIds;
  std::vector<StepComposite> stepComposites;
  // Per-slot cascade weight in [0, 1] (empty = all 1.0).
  std::vector<float> stepWeights;
  bool dualActive = false;
  size_t dualSplit = 0;
  float dualU = 0.f;
  bool anyCap(bool FxCaps::*field, bool want = true) const {
    for (const auto& p : rack)
      if (p && (p->caps().*field) == want) return true;
    return false;
  }
  bool hasExternalSteps() const { return anyCap(&FxCaps::gpuShader, false); }
  bool externalStepsWorldEligible() const {
    bool sawExternal = false;
    for (const auto& p : rack) {
      if (!p) continue;
      const FxCaps c = p->caps();
      if (c.gpuShader) continue;
      sawExternal = true;
      if (!c.opaqueGenerator || c.wide || c.readsBehind ||
          c.readsBackdropDirect || c.needsDepth || c.needsMesh || c.needsScene)
        return false;
    }
    return sawExternal;
  }
  bool needsDepth() const { return anyCap(&FxCaps::needsDepth); }
  bool needsMesh() const { return anyCap(&FxCaps::needsMesh); }
  bool allExternalCacheable() const {
    for (const auto& p : rack) {
      if (!p) continue;
      const FxCaps c = p->caps();
      if (!c.gpuShader && !c.cacheable) return false;
    }
    return true;
  }
  filament::Texture* seen = nullptr;
  WGPUTexture seenWgpu = nullptr;
  std::function<std::vector<float>(const std::string& file,
                                   const std::string& name, bool fft, int wide)>
      sounds;
  std::function<std::string(const std::string& file, const std::string& name,
                            const std::string& def)>
      words;
};
WGPUTexture screen_clear_wgpu(Stage& s, ScreenStack& st);
inline double screen_rate(const Stage& s) {
  return s.frames > 0.0 ? s.frames : 60.0;
}
void screen_place_wgpu(Stage& s, WGPUTexture from, WGPUTexture to,
                       uint32_t h = 0, const int* at = nullptr);
// Layer images are linear (PP off); effects expect sRGB (unpremul -> convert -> premul).
void screen_tone_wgpu(Stage& s, WGPUTexture from, WGPUTexture to, bool toSrgb);
void screen_upscale_wgpu(Stage& s, WGPUTexture from, WGPUTexture to, uint32_t w,
                         uint32_t h, float sharpness = 0.2f);
void screen_draw_wgpu(Stage& s, ScreenStack& st, ScreenFx& fx, WGPUTexture from,
                      WGPUTexture to, const ScreenNumbers& numbers,
                      uint32_t w = 0, uint32_t h = 0, bool over = false);
void screen_fresh(Stage& s, ScreenFx& fx);
bool screen_moved(const ScreenStack& st);
// Failed files stay cached (null pass) to avoid retrying every frame.
ScreenFx* screen_built(Stage& s, ScreenStack& st, const std::string& file);

void screen_sounds(Stage& s, ScreenStack& st, ScreenFx& fx);
void screen_fill_parameters(Stage& s, ScreenFx& fx,
                            const ScreenNumbers& numbers, float* out,
                            int pass = 0, double pw = 0, double ph = 0);
int screen_parameters(Stage& s, ScreenFx& fx, const ScreenNumbers& numbers,
                      int pass = 0, double pw = 0, double ph = 0);
// Non-persistent targets borrow from StageFxCache; drop=true destroys only.
void screen_targets(Stage& s, ScreenFx& fx, bool drop = false, uint32_t pw = 0,
                    uint32_t ph = 0);
void screen_stack_off(Stage& s, ScreenStack& st);

}  // namespace motolii

#endif  // MOTOLII_STAGE_EFFECTS_SCREEN_FX_H_
