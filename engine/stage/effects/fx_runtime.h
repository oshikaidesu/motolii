#ifndef MOTOLII_STAGE_EFFECTS_FX_RUNTIME_H_
#define MOTOLII_STAGE_EFFECTS_FX_RUNTIME_H_

// Plugin registry contract decoupling stage/layer_effects from community
// effect runtimes (Worker, Vision, AE Plugin, AviUtl2, Three.js Solid).

#include <cstdint>
#include <filesystem>
#include <map>
#include <memory>
#include <string>
#include <vector>

#include "community/quickjs/script.h"
#include "stage/effects/fx_plugin.h"

namespace motolii {

enum class FxKind {
  None,
  Wgsl,          // .wgsl pixel or compute screen shader
  Isf,           // .fs, .glsl, .frag, .fsh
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

// Triangle mesh produced by a 3D solid generator runtime.
//   pos, nrm: 3 floats per vertex; uv: 2 floats per vertex (v pointing up).
//   idx: 3 vertex indices per triangle. repeat: tiles image across mesh.
struct SolidMesh {
  std::vector<float> pos, nrm, uv;
  std::vector<uint32_t> idx;
  bool repeat = false;
};

// Priority boundary separating external runtimes checked before TypeGPU/ISF
// (Worker/Vision/AePlugin/AviUtl >= 50) from post-shader runtimes (Solid < 50).
inline constexpr int kFxRuntimePreShaderPriority = 50;

struct FxRuntimeProvider {
  virtual ~FxRuntimeProvider() = default;

  virtual FxKind kind() const = 0;

  // True when this runtime executes as an external effect step on layers or
  // the stage (Worker/Vision/AePlugin/AviUtl = true; Solid generator = false).
  virtual bool isExternalStep() const { return true; }

  // Higher priority is matched first during path classification.
  // Built-in order: Worker(100) > Vision(90) > AePlugin(80) > AviUtl(70)
  // > [TypeGpu/Isf boundary at 50] > Solid(40).
  virtual int priority() const = 0;

  // True when `path` (without instance-ID prefix) belongs to this runtime.
  virtual bool matches(const std::string& path) const = 0;

  // Resolves the on-disk path for timestamp and existence checks.
  virtual std::string diskPath(const std::string& path) const;

  // True when the effect's backing file or bundle exists on disk.
  virtual bool exists(const std::string& path) const;

  // Human-readable display title, or empty to fall back to header/filename.
  virtual std::string title(const std::string& /*path*/) const { return ""; }

  // Extracts declared parameters; returns true when handled by this runtime.
  virtual bool parameters(const std::string& /*path*/,
                          std::vector<ScriptParameter>& /*out*/) const {
    return false;
  }

  // Latest human-readable load/compile/adapter error for `path`, or empty.
  virtual std::string troubleMessage(const std::string& /*path*/) const {
    return "";
  }

  // Returns newline-separated shelf entries
  // ("name\tpath\tlabel\timage\thome\tsame\tabout\ttags") for runtimes with
  // dedicated shelf folders, or empty when discovered from shared effects/.
  virtual std::string discoverShelfEntries() const { return ""; }

  // Lookup key used to reuse an existing FxPlugin across rack rebuilds.
  virtual std::string reuseKey(const std::string& entry,
                               const std::string& /*path*/) const {
    return entry;
  }

  // Creates one FxPlugin slot for `entry` (`id:path` or `path`).
  virtual std::shared_ptr<FxPlugin> createPlugin(
      Stage& /*s*/, const std::string& /*entry*/, const std::string& /*id*/,
      const std::string& /*path*/,
      const std::vector<std::shared_ptr<FxPlugin>>& /*prevRack*/,
      const std::vector<std::shared_ptr<FxPlugin>>& /*currentRack*/) const {
    return nullptr;
  }

  // Optional post-pass over a rebuilt rack (e.g. shared chain metadata).
  virtual void finalizeRack(
      const std::vector<std::string>& /*entries*/,
      const std::vector<std::shared_ptr<FxPlugin>>& /*rack*/) const {}

  // Generates a 3D solid mesh (implemented by the Solid runtime).
  virtual bool buildSolid(
      const std::string& /*file*/,
      const std::map<std::string, double>& /*numbers*/,
      const std::map<std::string, std::string>& /*words*/, double /*wide*/,
      double /*high*/, const std::vector<uint8_t>& /*cover*/, int /*coverW*/,
      int /*coverH*/, SolidMesh& /*out*/, std::string& /*why*/,
      const std::vector<std::vector<float>>* /*contours*/) const {
    return false;
  }
};

// Registers a one-shot lazy initializer invoked on first runtime lookup.
void set_fx_runtime_lazy_init(void (*fn)());

// Thread-safe, idempotent provider registration (replaces existing same-kind).
void register_fx_runtime(const FxRuntimeProvider* provider);

// Removes a previously registered provider (for isolated tests).
void unregister_fx_runtime(const FxRuntimeProvider* provider);

// Finds the highest-priority registered provider matching `path`.
const FxRuntimeProvider* find_fx_runtime(const std::string& path);

// Finds the highest-priority matching provider with priority in [minPriority,
// maxPriority].
const FxRuntimeProvider* find_fx_runtime(const std::string& path,
                                         int minPriority, int maxPriority);

// Finds the registered provider for `kind`, or nullptr if none is registered.
const FxRuntimeProvider* find_fx_runtime(FxKind kind);

// Returns a snapshot of registered providers sorted by descending priority.
std::vector<const FxRuntimeProvider*> all_fx_runtimes();

// Formats the "\timage\thome\tsame" tile cache fields for a shelf entry.
std::string fx_shelf_tile_fields(const std::string& ref,
                                 const std::filesystem::path& beside);

// Collects newline-separated shelf entries from all registered runtimes.
std::string fx_discover_shelf_entries();

}  // namespace motolii

#endif  // MOTOLII_STAGE_EFFECTS_FX_RUNTIME_H_
