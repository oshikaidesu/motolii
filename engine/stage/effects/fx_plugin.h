#ifndef MOTOLII_STAGE_EFFECTS_FX_PLUGIN_H_
#define MOTOLII_STAGE_EFFECTS_FX_PLUGIN_H_

// Uniform VST-style effect plugin contract shared by GPU shaders (WGSL/ISF/
// Three/TypeGPU) and external runtimes (Workers, AviUtl2, Vision/ONNX,
// After Effects plugins) across per-layer tracks and the Layer 0 master stage.

#include <math/mat4.h>

#include <cstdint>
#include <functional>
#include <string>

#include "gpu/shared_image.h"
#include "stage/render/render_stage.h"

namespace filament {
class RenderTarget;
class Texture;
}  // namespace filament

namespace motolii {

struct ScreenFx;
struct ScreenStack;

// Returns a parameter's current value. The file is part of the key because
// two effects may share a parameter name.
using ScreenNumbers = std::function<double(
    const std::string& file, const std::string& parameter, double usual)>;
// Returns another layer's image that an effect reads as an input.
using ScreenTextures = std::function<filament::Texture*(
    const std::string& file, const std::string& name)>;

// Static/structural capabilities declared by one plugin instance in a rack.
struct FxCaps {
  bool gpuShader = false;
  bool readsBehind = false;
  bool readsBackdropDirect = false;
  bool hasEndImage = false;
  bool wide = false;
  bool needsDepth = false;
  bool needsMesh = false;
  bool opaqueGenerator = false;
  bool cacheable = false;
  bool wantsBottomLeft = false;  // True for OpenGL/ANGLE plugins
  // Explicit temporal dependency contract (declared by the effect, never guessed).
  // feedbackWindow == 0 means full causal history from layer start; N > 0 means
  // finite N-frame lookback window (e.g. 24-frame slit-scan ring buffer).
  bool needsFeedback = false;
  int feedbackWindow = 0;
};

// Uniform per-frame execution context passed to every plugin in a rack.
struct FxProcessContext {
  Stage& stage;
  ScreenStack& stack;
  filament::Texture* inputColor = nullptr;
  filament::Texture* inputDepth = nullptr;
  filament::RenderTarget* outputTarget = nullptr;
  uint32_t width = 0;
  uint32_t height = 0;
  const ScreenNumbers& numbers;
  const ScreenTextures& textures;
  const Mesh* mesh = nullptr;
  filament::math::mat4 meshModel{};
  bool isStage = false;
  // Unified Dawn SharedImage handles backing inputColor / outputTarget (zero-copy).
  SharedImage* inputShared = nullptr;
  SharedImage* outputShared = nullptr;
};

// Single polymorphic slot in ScreenStack::rack. Host code (layer tracks,
// Layer 0 stage, caching, depth/mesh routing) speaks only this interface.
struct FxPlugin {
  virtual ~FxPlugin() = default;
  // Cache/reuse identity (typically the raw `id:path` entry string).
  virtual std::string key() const = 0;
  // Document instance ID prefix (empty when unprefixed).
  virtual std::string instanceId() const = 0;
  virtual FxCaps caps() const = 0;
  // Non-null only for GPU-shader plugins eligible for pointwise WGSL fusion.
  virtual ScreenFx* gpuFx() const { return nullptr; }
  // Hot-reloads compiled resources/probes at the start of a frame.
  virtual void refresh(Stage& /*s*/) {}
  // Mixes plugin-owned fingerprint data (timestamps, params) into `hash`.
  virtual void mixCacheKey(Stage& /*s*/, const ScreenNumbers& /*numbers*/,
                           uint64_t& /*hash*/) const {}
  // Temporal causal feedback state (only meaningful when caps().needsFeedback).
  virtual bool hasCachedFrame(const Stage& /*s*/, int /*frame*/) const {
    return false;
  }
  virtual int lastFeedbackFrame(const Stage& /*s*/) const { return -1; }
  // Runs one frame of this plugin from `ctx.inputColor` into `ctx.outputTarget`.
  // External plugins writing `ctx.outputShared` directly must emit `TopLeft`
  // pixels and call `set_cleared(true)` so Dawn reads them without zero-clearing.
  virtual void process(const FxProcessContext& ctx) = 0;
};

}  // namespace motolii

#endif  // MOTOLII_STAGE_EFFECTS_FX_PLUGIN_H_
