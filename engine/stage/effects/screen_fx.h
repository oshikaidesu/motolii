#ifndef MOTOLII_STAGE_EFFECTS_SCREEN_FX_H_
#define MOTOLII_STAGE_EFFECTS_SCREEN_FX_H_
// Whole-screen WGSL effects. Parameters are declared in leading comment lines
// (see script.h). Built-in struct members: time, frame, aspect, resolution,
// width, height. Stage draws into a texture, effects chain through it via
// Filament's driver (gpu/screen_interop.h).
#include <filament/RenderTarget.h>
#include <filament/Texture.h>

#include <array>
#include <cstdint>
#include <filesystem>
#include <functional>
#include <map>
#include <memory>
#include <string>
#include <vector>

#include "community/isf/isf.h"
#include "community/quickjs/script.h"
#include "gpu/dawn_pass.h"
#include "stage/effects/fx_plugin.h"
#include "stage/render/render_stage.h"

namespace motolii {

struct WgslAnalysis;

// Upper cap on per-effect compute storage buffer size (also clamped by device limit).
inline constexpr uint64_t kMaxComputeStateBytes = 256ull * 1024ull * 1024ull;

// One loaded effect: source, parameters, uniform layout, GPU objects, per-frame
// state. `trouble` is the last error text, empty when none.
struct ScreenFx {
  std::string file, instance_id, trouble;
  mutable std::string cachedNumbersKey;
  // With an instance ID, keys as "id:file" so parameters are per-instance.
  const std::string& numbers_key() const {
    if (!cachedNumbersKey.empty()) return cachedNumbersKey;
    if (instance_id.empty()) return file;
    cachedNumbersKey = instance_id + ":" + file;
    return cachedNumbersKey;
  }
  std::vector<ScriptParameter> parameters;
  // Pre-resolved uniform field kind so screen_parameters avoids per-frame
  // string comparisons and linear scans.
  enum class FieldKind : uint8_t {
    Param = 0,
    Time,
    ClipTime,
    FrameRect,
    PassRect,
    IsfOther,
    Aspect,
    Resolution,
    Screen,
    Duration,
    Layer,
    Width,
    Height,
    Frame,
    IsfRate,
    PassIndex,
    HistoryHead,
    HistoryCount,
    CameraNear,
    CameraFar,
    CameraFov,
    CameraPos,
    CameraForward,
  };
  // A uniform struct member. whole = i32 or u32, stored as integer.
  struct Field {
    std::string name;
    uint32_t at = 0, floats = 1;
    bool whole = false;
    FieldKind kind = FieldKind::Param;
    int otherIdx = -1;
    double usual[4] = {0, 0, 0, 0};
    std::string paramNames[4];
    // Precomputed document parameter key ("js_<stem>_<param>" with optional
    // instance prefix) and per-frame batch-evaluated values.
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
  // True when output alpha equals input alpha (may emit non-zero RGB where
  // alpha == 0, which `toLinear` zeroes out at the end of a pure pointwise
  // chain).
  bool preservesAlpha = false;
  // True when the shader paints opaque alpha across transparent areas (e.g.
  // generators or filters writing constant alpha = 1.0), so `effect_mask=auto`
  // clips it to the object's shape on regular layers.
  bool fillsAlpha = false;
  bool alphaProbeDone = false;
  bool usesTime = true;
  // Precomputed mask of uniform float slots holding Time/ClipTime/Frame so
  // static cache-key hashing skips them in O(1) without scanning `fields`.
  bool hasTimeFields = false;
  uint64_t timeSkipBits = 0;
  std::vector<uint8_t> timeSkipMask;
  // Bounded spill classification for tight offscreen texture sizing.
  // Unbounded falls back to full stage corners (doc_fx_sides).
  enum class SpillKind : uint8_t {
    Unbounded = 0,
    Zero,
    FixedPx,
    ParamPx,
  };
  SpillKind spillKind = SpillKind::Unbounded;
  int spillField = -1;
  float spillScale = 1.f;
  float spillBase = 0.f;
  float spillCap = 0.f;
  // Optional author directives (`// --pad:...`, `// --bypass:<param>`).
  std::string padSpec, bypassParam;
  // Field index whose value <= `bypassBelow` makes this effect a no-op.
  int bypassField = -1;
  float bypassBelow = 0.f;
  // Auto-detected primary physical strength field & identity (neutral) value
  // for zero-ghost serial cascade (`src | A(1-u) | B(u)`) & sandwich homotopy.
  int strengthField = -1;
  float strengthNeutral = 0.f;
  float strengthScale = 1.f;
  // Transient per-draw Compiler Spatial Lifting state (set by layer_fx.cpp).
  WGPUTexture liftFieldWgpu = nullptr;
  float liftU = 0.f;
  float liftDir = 1.f;
  std::string wgsl, uniformStruct, uniformVar, sampleExpr;
  std::vector<float> paramBuf;
  uint64_t paramValsFrame = 0;
  uint64_t paramBufFrame = 0;
  uint32_t paramBufW = 0, paramBufH = 0;
  int paramBufPass = -1;
  struct SharedScreen* shared = nullptr;
  DawnPass* gpuPass = nullptr;
  // General-purpose WebGPU compute pass (`@compute` + `texture_storage_2d`).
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
  // Image count: stage image + one per ISF pass target.
  int textureCount = 1;
  // `// --spill`: effect adds light beyond the layer's shape (rays, trails).
  bool spill = false;
  // `// --alpha`: the effect's own alpha replaces the layer's shape.
  bool alpha = false;
  // `// --linear`: operate directly in RGBA16F linear space (skip sRGB round-trip).
  bool linearSpace = false;
  // `// --sampler:nearest|repeat|mirror`: sampler mode passed to interop::draw.
  int sampler = 0;
  // ISF pass targets. Double-buffered; persistent ones keep their image across
  // frames. `fine` = 16-bit float. Size is either a share of stage or fixed
  // points.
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
  // -1 = output.
  std::vector<int> passes;
  // `// --history@frames:share`. texture_2d_array; newest at `head`.
  // Bitmask of textures that are the history array or depth textures.
  unsigned layered = 0;
  unsigned depthMask = 0;
  int historyFrames = 0, head = -1;
  // Share of stage size for kept frames.
  double historyShare = 1;
  WGPUTexture history = nullptr;
  // `// --picture@name` inputs. Read last, after targets and history.
  std::vector<std::string> others;
  // nullptr = effect's own input.
  std::vector<filament::Texture*> othersNow;
  std::vector<WGPUTexture> othersWgpu;
  std::vector<bool> othersOwn;
  // `// --image@name:file` (ISF IMPORTED). Empty = not an image file.
  std::vector<std::string> images;
  std::vector<WGPUTexture> imagesBuilt;
  // ISF generator.
  bool source = false;
  // {left, top, width, height} as shares. `pass` for a fixed-size target
  // covers its whole side.
  double frame[4] = {0, 0, 1, 1}, pass[4] = {0, 0, 1, 1};
  // `// --sound@name`. Half-float row of `wide` values. `fft` = spectrum.
  // `audioLink` = stage-shared 128x8 AudioLink bus texture.
  struct Sound {
    bool is = false, fft = false, audioLink = false;
    int wide = 0;
    std::string cacheKey;
  };
  std::vector<Sound> sounds;
  uint32_t hw = 0, hh = 0;
  // Rebuilt when the file's mtime changes.
  std::filesystem::file_time_type stamp{};
  int seen = -1;
};
// Returns the effect file's last write time, or the minimum when unreadable.
std::filesystem::file_time_type screen_stamp(const std::string& file);

// Reads and compiles the effect. Image k at binding 2k, sampler at 2k+1,
// params after. Returns false and sets fx.trouble on failure. When
// `analysisOut` is non-null, reuses the single Tint parse for static analysis.
bool screen_read(ScreenFx& fx, std::string& code,
                 WgslAnalysis* analysisOut = nullptr,
                 bool* analysisValid = nullptr);

// Per-step compositing & masking controls applied after an effect step.
// When `active()` is false the step runs with zero extra pass and stays
// eligible for single-pass pointwise fusion.
struct StepComposite {
  enum MaskMode : uint8_t {
    MaskNone = 0,
    MaskSelf = 1,
    MaskExternal = 2,
  };
  enum OutputMode : uint8_t {
    OutputEffect = 0,
    OutputLumaMask = 1,
    OutputAlphaMask = 2,
    OutputKeyBlack = 3,
  };
  enum BlendMode : uint8_t {
    BlendNormal = 0,
    BlendAdd = 1,
    BlendScreen = 2,
    BlendMultiply = 3,
    BlendOverlay = 4,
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
  // Non-additive solid subtraction / orthogonal multiplication operator:
  // 0 = linear mix, 1 = quantum STBN collapse, 2 = critical Ising spinodal,
  // 3 = Voronoi fault-line subtraction, 4 = orthogonal structure x chroma.
  uint8_t collapseMode = 0;
  float collapseScale = 1.f;
  // External/self mask edge operator: 0=smooth, 1=solid, 2=quantum, 3=ising, 4=cell.
  uint8_t maskEdgeMode = 0;
  // When true, external mask drives Dawn Tint AST spatial lifting instead of output alpha mask.
  bool maskLift = false;
  // Optional stage-shared deposited Field name (or "depth") when effect_mask == "field".
  std::string maskFieldName;
  filament::Texture* externalMask = nullptr;
  // Triangulated vector/text mesh fallback when the mask layer has no Canvas2D
  // texture (`Canvas2D::cut`), rendered directly into `e.camera` space.
  const Mesh* externalMaskMesh = nullptr;
  filament::math::mat4f externalMaskPlace{};
  // Inverse 3x3 homography packed into 3 rows of 4 floats (xyz used), mapping
  // effect NDC (x, y, 1) to external mask local plane coordinates (lx, ly, w).
  float maskHomography[12] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0};

  MaskMode resolvedMask(bool autoSelf) const {
    if (maskAuto) return autoSelf ? MaskSelf : MaskNone;
    if (maskMode == MaskExternal && !externalMask && !externalMaskMesh &&
        maskFieldName.empty())
      return MaskNone;
    return maskMode;
  }
  bool active(bool autoSelf) const {
    return resolvedMask(autoSelf) != MaskNone || outputMode != OutputEffect ||
           bgOpacity > 1e-4f || blendMode != BlendNormal ||
           opacity < 1.f - 1e-4f;
  }
};

// The effect chain on the stage or a layer. Effects chain through two
// alternating intermediate images. Unbuildable effects are skipped (stderr).
struct ScreenStack {
  std::string files;
  std::vector<ScreenFx*> fx;
  // True if an effect reads the image behind the layer.
  bool readsBehind = false;
  // True when an effect samples `backdrop` directly in screen space (or an
  // AviUtl2 `behind` script), requiring a screen-aligned pass instead of a
  // standing local-space object pass.
  bool readsBackdropDirect = false;
  // True when the stack includes a transition (`endImage` input).
  bool hasEndImage = false;
  // True for adjustment layers (`shape == "null"`), which intentionally cover
  // the stage rather than auto-clipping generators to their own alpha.
  bool isAdjustmentLayer = false;
  // Linear backdrop behind this layer (rendered by `doc_layers_read`) and its
  // per-frame sRGB copy used as the default `endImage` for transitions.
  filament::Texture* backdropTex = nullptr;
  filament::Texture* backdropSrgb = nullptr;
  // Projects standing-layer local sheet NDC (x, y, 1) into stage backdrop clip
  // coordinates so transitions sample the exact pixels behind the object's box.
  bool hasBackdropHomography = false;
  float backdropHomography[12] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0};
  // True if an effect draws to the full stage (e.g. AviUtl2 obj.draw).
  bool wide = false;
  // True when every step is a zero-alpha-preserving pointwise GPU effect, so
  // the layer's offscreen texture needs no full-screen expansion padding.
  bool allPointwiseTight = false;
  // >= 0: total provably bounded spill margin in pixels across the stack
  // (0 for zero-alpha-preserving chains). < 0: unbounded (full stage sides).
  double boundPadPx = -1.0;
  // True when any active GPU effect reads `frameRect` (needs 128px bake margin
  // so RENDERSIZE stays invariant).
  bool anyHasFrameRect = false;
  double thingSeen[4] = {0, 0, 0, 0};
  // Tight layer rect {x, y, w, h} in pixels of the effect texture and optional
  // normalized [u0, v0, u1, v1] sub-rects for per-character/word/line effects.
  double layerRectPx[4] = {0, 0, 0, 0};
  bool hasLayerRectPx = false;
  std::vector<std::array<float, 4>> splitPieces;
  std::string layerText;
  // The layer's own rectangle on the image; a generator measures by this.
  double own[4] = {0, 0, 1, 1};
  // The share of the image that effects measure by (layer vs full image).
  double frame[4] = {0, 0, 1, 1};
  double box[4] = {0, 0, 0, 0};
  int ground = -1;
  // Kept because shader compilation can take several frames.
  std::map<std::string, ScreenFx*> built;
  filament::Texture* shot = nullptr;
  filament::Texture* depth = nullptr;
  filament::Texture* depthColor = nullptr;
  filament::RenderTarget* depthTarget = nullptr;
  filament::View* depthView = nullptr;
  // A transition's end image when none is chosen: transparent.
  filament::Texture* clear = nullptr;
  WGPUTexture clearWgpu = nullptr;
  filament::RenderTarget* target = nullptr;
  filament::Texture* between[2] = {nullptr, nullptr};
  filament::RenderTarget* betweenTarget[2] = {nullptr, nullptr};
  // StageFxCache pool slots backing `shot` and `between[0..1]`.
  struct PooledLayerSlot* shotSlot = nullptr;
  struct PooledLayerSlot* outSlot = nullptr;
  struct PooledLayerSlot* betweenSlot[2] = {nullptr, nullptr};
  // Ordered VST-style plugin rack (GPU shaders + external runtimes in one
  // polymorphic chain). Host code queries `caps()` and calls `process()`.
  std::vector<std::shared_ptr<FxPlugin>> rack;
  // Document instance ID per rack slot (empty when unprefixed) and its
  // per-frame compositing & masking controls.
  std::vector<std::string> stepIds;
  std::vector<StepComposite> stepComposites;
  // Per-slot cascade weight in [0, 1] (empty = all 1.0). Drives each shader's
  // physical strength parameter from neutral to full for zero-ghost morphs.
  std::vector<float> stepWeights;
  // Explicit parallel dual-state evaluation: `dualCollapseMode == 0` is linear
  // alpha crossfade; `1..4` are solid subtractive / orthogonal collapse modes
  // (Quantum STBN, Ising Spinodal, Voronoi Cell, Orthogonal Multiply).
  bool dualActive = false;
  size_t dualSplit = 0;
  float dualU = 0.f;
  uint8_t dualCollapseMode = 0;
  // Temporal Field (History / Feedback / Pixel Slit-Scan / Host Datamosh).
  // 0=none, 1=feedback, 2=slitscan (24-frame ring), 3=datamosh (GPU optical-flow advect).
  uint8_t temporalMode = 0;
  uint8_t temporalAllocMode = 0;
  float temporalAmount = 0.85f;
  uint8_t temporalSeek = 0;  // 0=reset on seek/jump, 1=keep
  filament::Texture* temporalFieldTex = nullptr;
  const Mesh* temporalFieldMesh = nullptr;
  filament::math::mat4f temporalFieldPlace{};
  float temporalFieldH[12] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0};
  WGPUTexture temporalRing = nullptr;
  WGPUTexture temporalPrevOut = nullptr;
  WGPUTexture temporalPrevSrc = nullptr;
  uint32_t temporalW = 0, temporalH = 0;
  int temporalHead = -1, temporalFilled = 0;
  double temporalLastTime = -1e9;
  // Shared Field Deposit bus target & semantics (0=display, 1=linear, 2=data).
  std::string depositField;
  uint8_t depositMode = 0;       // 0=add, 1=max, 2=replace, 3=alpha
  uint8_t depositSemantics = 0;  // 0=display, 1=linear, 2=data
  bool depositHide = false;
  bool hasExternalSteps() const {
    for (const auto& p : rack)
      if (p && !p->caps().gpuShader) return true;
    return false;
  }
  bool needsDepth() const {
    for (const auto& p : rack)
      if (p && p->caps().needsDepth) return true;
    return false;
  }
  bool needsMesh() const {
    for (const auto& p : rack)
      if (p && p->caps().needsMesh) return true;
    return false;
  }
  bool allExternalCacheable() const {
    for (const auto& p : rack)
      if (p && !p->caps().gpuShader && !p->caps().cacheable) return false;
    return true;
  }
  filament::Texture* seen = nullptr;
  // Audio input values at the current time. Empty/null = silent.
  std::function<std::vector<float>(const std::string& file,
                                   const std::string& name, bool fft, int wide)>
      sounds;
  // Free-text script parameter lookup (--text@/--string@/--font@).
  std::function<std::string(const std::string& file, const std::string& name,
                            const std::string& def)>
      words;
};
// Returns the stack's 1x1 transparent texture (creating it on first use).
filament::Texture* screen_clear_texture(Stage& s, ScreenStack& st);
// The frame rate effects see: the document's frame_rate, or 60 when none.
inline double screen_rate(const Stage& s) {
  return s.frames > 0.0 ? s.frames : 60.0;
}
// Copies `from` to `to` at rectangle `at`, clearing the rest.
void screen_place(Stage& s, filament::Texture* from, filament::RenderTarget* to,
                  uint32_t w, uint32_t h, const int* at);
// Converts between linear light and sRGB (IEC 61966-2-1). Layer images are in
// linear (post-processing off); effects expect sRGB. Unpremultiplies, converts,
// premultiplies.
void screen_tone(Stage& s, filament::Texture* from, filament::RenderTarget* to,
                 uint32_t w, uint32_t h, bool toSrgb);
void screen_tone_wgpu(Stage& s, WGPUTexture from, WGPUTexture to, bool toSrgb);
// Upscales `from` into `to` (w x h) using AMD FidelityFX FSR 1.0 (EASU + RCAS,
// MIT). Falls back to screen_place when `from` is already at target size.
void screen_upscale(Stage& s, filament::Texture* from,
                    filament::RenderTarget* to, uint32_t w, uint32_t h,
                    float sharpness = 0.2f);
// Draws one effect through its passes. w,h default to stage size. over: blend
// the last pass over `to` instead of replacing it.
void screen_draw(Stage& s, ScreenStack& st, ScreenFx& fx,
                 filament::Texture* from, filament::RenderTarget* to,
                 const ScreenNumbers& numbers, uint32_t w = 0, uint32_t h = 0,
                 bool over = false);
void screen_draw_wgpu(Stage& s, ScreenStack& st, ScreenFx& fx, WGPUTexture from,
                      WGPUTexture to, const ScreenNumbers& numbers,
                      uint32_t w = 0, uint32_t h = 0, bool over = false);
// Hot-reloads an effect from its file. Previous version stays on failure.
void screen_fresh(Stage& s, ScreenFx& fx);
// True if any effect file changed since it was built (wakes a sleeping stage).
bool screen_moved(const ScreenStack& st);
// Returns the built effect for `file`, building on first access. Failed files
// are remembered (null interop) so they are not retried.
ScreenFx* screen_built(Stage& s, ScreenStack& st, const std::string& file);

// Builds input textures for the current frame (images once, audio each frame).
void screen_sounds(Stage& s, ScreenStack& st, ScreenFx& fx);
// Fills `out` (at least `fx.bytes / 4` floats) with the uniform values for one
// pass without allocating or uploading.
void screen_fill_parameters(Stage& s, ScreenFx& fx,
                            const ScreenNumbers& numbers, float* out,
                            int pass = 0, double pw = 0, double ph = 0);
// Fills and uploads the parameter uniform for one pass using the shared
// per-frame uniform slot ring, returning the slot index to pass to `draw()`.
int screen_parameters(Stage& s, ScreenFx& fx, const ScreenNumbers& numbers,
                      int pass = 0, double pw = 0, double ph = 0);
// Creates or destroys persistent target textures. Non-persistent targets are
// borrowed per-draw from StageFxCache's transient pool. drop = destroy only.
void screen_targets(Stage& s, ScreenFx& fx, bool drop = false, uint32_t pw = 0,
                    uint32_t ph = 0);
// Releases all GPU objects and compiled effects owned by `st`.
void screen_stack_off(Stage& s, ScreenStack& st);

}  // namespace motolii

#endif  // MOTOLII_STAGE_EFFECTS_SCREEN_FX_H_
