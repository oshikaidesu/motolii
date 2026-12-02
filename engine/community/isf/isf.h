#ifndef MOTOLII_COMMUNITY_ISF_ISF_H_
#define MOTOLII_COMMUNITY_ISF_ISF_H_

// Reads ISF effect files (.fs) as .wgsl effect files. The conversion is done in
// isf.cpp and cached on disk, so each file is converted only once per change.
#include <cstdint>
#include <functional>
#include <string>
#include <vector>

namespace motolii {

// Uniform field layout extracted by Dawn's Tint WGSL parser/semantic analyzer.
struct WgslFieldInfo {
  std::string name;
  uint32_t offset = 0;
  uint32_t count = 0;
  bool isInt = false;
};

struct WgslReflection {
  bool isCompute = false;
  bool hasStepEntry = false;
  bool hasStorage = false;
  bool computeStateReadOnly = false;
  uint32_t wgX = 8, wgY = 8, stepWgX = 64;
  uint32_t computeStateStride = 16;
  int computeOutBinding = -1;
  int computeOutAccess = 0;  // 0 = WriteOnly, 1 = ReadWrite
  int computeOutFormat = 0;  // 0 = RGBA8Unorm, 1 = RGBA16Float, 2 = RGBA32Float, 3 = BGRA8Unorm
  int computeUniformBinding = -1;
  int computeStateBinding = -1;
  int computeInTexBinding = -1;
  int computeInSamplerBinding = -1;
  std::string computeMainEntry = "main";
  std::string uniformVar;
  std::string uniformStruct;
  uint32_t uniformBytes = 0;
  std::vector<WgslFieldInfo> fields;
};

// Reflects WGSL entry points, compute workgroup sizes, storage usage, and exact
// spec-compliant uniform struct field offsets via Dawn's Tint parser.
bool wgsl_reflect(const std::string& wgsl, WgslReflection& out,
                  std::string& why);

// True when `file` is a GLSL/ISF fragment shader (.fs, .glsl, .frag, .fsh).
bool isf_is(const std::string& file);

// Returns the .wgsl file to read for an effect file. A file that is not ISF is
// returned as it is. For a GLSL/ISF file, returns the converted .wgsl, or "" if
// the conversion failed.
std::string isf_file(const std::string& file);

// Returns why the current content of the file could not be converted to WGSL.
// Returns "" if it was converted, or if isf_file has not been called for it
// yet. Meanwhile isf_file keeps returning the last successful conversion.
std::string isf_trouble(const std::string& file);

// Per-frame sidechain input passed to a plugin's live default parameter hook.
struct LiveParamInput {
  double time = 0.0;
  const float* fft = nullptr;
  size_t fftCount = 0;
};
// Plugin-provided live parameter default evaluator for a given frame; returns
// true and writes `out` when the plugin computes a live default for `name`
// (automatically overridden if the user automated/keyframed the parameter).
using LiveParamFn = std::function<bool(const std::string& name,
                                       const LiveParamInput& in, double& out)>;
LiveParamFn isf_live_param(const std::string& file);

// Metadata of an ISF (.fs) effect parsed from its JSON header without compiling
// the shader through glslang/Tint, so shelf listing stays fast on a cold cache.
struct IsfMeta {
  bool ok = false;
  std::string label, about, tags;
};

IsfMeta isf_meta(const std::string& file);

// Returns tags describing what an ISF effect does, read from the file itself so
// that nobody has to label it by hand. Shadertoy also flags its shaders from
// what they define and filters by it. The tags are separated by spaces and come
// from: transition, generator, sound, multipass, feedback, time, image. Returns
// "" if there are none or if the file is not ISF.
std::string isf_tags(const std::string& file);

// Returns the file that a duplicated effect is a copy of. Duplicating an effect
// card (doc_fx_duplicate) names the copy like "Glow~2.fs" beside "Glow.fs". The
// copy is read from the original file, while its parameter values stay its own
// because a parameter's name comes from its file (doc_screen_parameter). Any
// other file is returned as it is.
std::string fx_source(const std::string& f);

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_ISF_ISF_H_
