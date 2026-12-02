#ifndef MOTOLII_STAGE_LAYER_EFFECTS_FX_KIND_H_
#define MOTOLII_STAGE_LAYER_EFFECTS_FX_KIND_H_

// Single source of truth for classifying effect and script files across layer
// execution, stage execution, cards/titles, parameter extraction, and checks.

#include <string>
#include <vector>

#include "community/quickjs/script.h"

namespace motolii {

enum class FxKind {
  None,
  Wgsl,          // .wgsl pixel or compute screen shader
  Isf,           // .fs, .glsl, .frag, .fsh, .hydra, Hydra .js
  Three,         // three.js shader effect
  TypeGpu,       // .tgpu.js
  Worker,        // .tsl.js, .webgpu.js, .ts, .py
  AviUtl,        // .anm2, .obj2, .cam2, .scn2
  Vision,        // .vision, .onnx
  AePlugin,      // .plugin, .aex
  Solid,         // 3D solid generator script
  Points,        // GPU vertex-deformer .wgsl
  Splat,         // .mjs PlayCanvas splat effect
  AbsentMotion,  // .am
  Json,          // .json / .lot (Lottie or Filament viewer settings)
  Material,      // .mat custom Filament material
  Script,        // p5.js / expression / relation JS
};

// Classifies an effect or script entry (with or without `id:` prefix).
FxKind fx_kind(const std::string& entry);

// True for effects that compile to WGSL via `screen_built` / `isf_file`.
inline bool fx_is_gpu_shader(FxKind k) {
  return k == FxKind::Wgsl || k == FxKind::Isf || k == FxKind::Three ||
         k == FxKind::TypeGpu;
}

// True for effects run by an external runtime step (worker, AviUtl2, Vision,
// AE plugin) on either a layer or the full stage.
inline bool fx_is_external_step(FxKind k) {
  return k == FxKind::Worker || k == FxKind::AviUtl || k == FxKind::Vision ||
         k == FxKind::AePlugin;
}

// True for entries whose parameters come from an effect/asset declaration
// rather than being executed as a QuickJS expression/sketch script.
inline bool fx_is_screen_entry(FxKind k) {
  return fx_is_gpu_shader(k) || fx_is_external_step(k) || k == FxKind::Solid ||
         k == FxKind::Points || k == FxKind::Splat || k == FxKind::Material;
}

// Resolves the on-disk path for timestamp/existence checks.
std::string fx_disk_path(const std::string& entry);

// True when the effect's backing file (or macOS .plugin bundle) exists on disk.
bool fx_exists(const std::string& entry);

// Returns the human-readable title for runtime-backed effects (AE plugin,
// Vision, Worker), or empty string to fall back to header-comment / filename.
std::string fx_runtime_title(const std::string& entry);

// Returns parameters for runtime-backed effects (AE plugin, Vision, Worker),
// returning true when handled by a runtime rather than shader/script headers.
bool fx_runtime_parameters(const std::string& entry,
                           std::vector<ScriptParameter>& out);

// Returns the latest human-readable compile/adapter error for `entry`, if any.
std::string fx_trouble_message(const std::string& entry);

}  // namespace motolii

#endif  // MOTOLII_STAGE_LAYER_EFFECTS_FX_KIND_H_
