// Reading an effect's file: the ISF or WGSL source is turned into the form
// Filament's driver takes, and the layout of its parameters, passes and
// targets is filled into the ScreenFx.

#include <cctype>
#include <cerrno>
#include <sstream>
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <map>
#include <string>
#include <system_error>
#include <vector>

#include "base/file_read.h"
#include "community/isf/isf.h"
#include "community/isf/wgsl_frontend.h"
#include "shelf/fx_entry.h"
#include "shelf/wgsl_attributes.h"
#include "shelf/shelf_folders.h"
#include "stage/effects/screen_compute.h"
#include "stage/effects/screen_fx.h"

namespace motolii {

namespace {

// Parses leading-comment directives shared by compute and fragment shaders.
bool parse_common_directive(ScreenFx& fx, const std::string& line) {
  bool matched = false;
  if (line.find("--alpha") != std::string::npos) fx.alpha = true, matched = true;
  if (line.find("--linear") != std::string::npos)
    fx.linearSpace = true, matched = true;
  if (line.find("--spill") != std::string::npos) fx.spill = true, matched = true;
  if (const size_t sp = line.find("--sampler:"); sp != std::string::npos) {
    std::string mode = line.substr(sp + 10);
    while (!mode.empty() && std::isspace((unsigned char)mode.back()))
      mode.pop_back();
    fx.sampler = mode == "nearest"  ? 1
                 : mode == "repeat" ? 2
                 : mode == "mirror" ? 3
                                    : 0;
    matched = true;
  }
  if (const size_t pad = line.find("--pad:"); pad != std::string::npos) {
    fx.padSpec = line.substr(pad + 6);
    while (!fx.padSpec.empty() &&
           std::isspace((unsigned char)fx.padSpec.back()))
      fx.padSpec.pop_back();
    matched = true;
  }
  if (const size_t bp = line.find("--bypass:"); bp != std::string::npos) {
    fx.bypassParam = line.substr(bp + 9);
    while (!fx.bypassParam.empty() &&
           std::isspace((unsigned char)fx.bypassParam.back()))
      fx.bypassParam.pop_back();
    matched = true;
  }
  return matched;
}

// Returns the position right after a leading `// --feedback` directive, or npos.
size_t match_feedback_directive(const std::string& line) {
  if (line.rfind("//", 0) != 0) return std::string::npos;
  size_t i = 2;
  while (i < line.size() && std::isspace((unsigned char)line[i])) ++i;
  if (line.compare(i, 10, "--feedback") != 0) return std::string::npos;
  const size_t after = i + 10;
  if (after < line.size() && line[after] != ':' &&
      !std::isspace((unsigned char)line[after]))
    return std::string::npos;
  return after;
}

bool has_feedback_directive(const std::string& code) {
  std::istringstream lines(code);
  for (std::string line;
       std::getline(lines, line) && line.rfind("//", 0) == 0;)
    if (match_feedback_directive(line) != std::string::npos) return true;
  return false;
}

// Sugar for a persistent full-res RGBA16F previous-frame buffer (`// --feedback[:N]`).
bool parse_feedback_directive(ScreenFx& fx, const std::string& line) {
  const size_t after = match_feedback_directive(line);
  if (after == std::string::npos) return false;
  if (after < line.size() && line[after] == ':') {
    const int win = std::atoi(line.c_str() + after + 1);
    if (win > 0) fx.feedbackWindow = win;
  }
  int target = -1;
  for (size_t k = 0; k < fx.targets.size(); ++k)
    if (fx.targets[k].name == "prev") target = (int)k;
  if (target < 0) {
    ScreenFx::Target t;
    t.name = "prev", t.persistent = true, t.fine = true;
    t.share[0] = 1.0, t.share[1] = 1.0;
    fx.targets.push_back(t);
    target = (int)fx.targets.size() - 1;
  }
  fx.passes.push_back(target);
  return true;
}

bool parse_fragment_header_directive(ScreenFx& fx, const std::string& line) {
  // `// --history@frames:share`
  if (const size_t h = line.find("--history@"); h != std::string::npos) {
    fx.historyFrames = std::max(2, std::atoi(line.c_str() + h + 10));
    if (const size_t c = line.find(':', h); c != std::string::npos)
      fx.historyShare = std::clamp(std::atof(line.c_str() + c + 1), 0.05, 1.0);
    return true;
  }
  return parse_feedback_directive(fx, line) || parse_common_directive(fx, line);
}

void maybe_frame_wrap(std::string& code) {
  if (code.find("layerRect") == std::string::npos &&
      code.find("frameRect") == std::string::npos)
    wgsl_frame_wrap(code, has_feedback_directive(code) ? 3u : 1u);
}

bool validate_fragment_bindings(ScreenFx& fx, const WgslBindingLayout& layout) {
  if (layout.textureCount < 0 || layout.samplerCount > layout.textureCount ||
      layout.uniformCount > 1) {
    fx.trouble =
        "an effect reads zero or more textures, a sampler for each at most, "
        "and one struct of parameters at most";
    return false;
  }
  fx.textureCount = layout.textureCount;
  if (layout.textureCount == 0) fx.source = true;
  return true;
}

}  // namespace

std::filesystem::file_time_type screen_stamp(const std::string& file) {
  std::error_code wrong;
  return std::filesystem::last_write_time(fx_source(file), wrong);
}

bool screen_read(ScreenFx& fx, std::string& code, WgslAnalysis* analysisOut,
                 bool* analysisValid) {
  if (analysisValid) *analysisValid = false;
  // An ISF effect is converted to WGSL first.
  const std::string file = isf_file(fx.file);
  fx.source =
      isf_tags(fx_source(fx.file)).find("generator") != std::string::npos;
  if (file.empty()) {
    const std::string detail = isf_trouble(fx.file);
    return fx.trouble =
               detail.empty()
                   ? "the ISF effect could not be turned into WGSL: " + fx.file
                   : detail,
           false;
  }
  if (!std::filesystem::exists(file))
    return fx.trouble = "there is no such file: " + fx.file, false;
  const std::string raw_code = read_text(file);
  code = wgsl_strip_ui_attributes(raw_code);
  std::string out, parametersType;
  std::vector<ScriptParameter> declared;
  if (screen_compute_is_code(code)) {
    fx.isCompute = true;
    fx.source = true;
    fx.computeStateCount = 0;
    fx.computeWgX = 8;
    fx.computeWgY = 8;
    fx.stepWgX = 64;
    std::istringstream lines(code);
    for (std::string line;
         std::getline(lines, line) && line.rfind("//", 0) == 0;) {
      if (const size_t c = line.find("--compute"); c != std::string::npos) {
        const size_t colon = line.find(':', c);
        if (colon != std::string::npos) {
          const char* p = line.c_str() + colon + 1;
          while (*p && std::isspace((unsigned char)*p)) ++p;
          if (*p == '-') {
            fx.computeStateCount = 1u;
          } else {
            char* end = nullptr;
            errno = 0;
            const unsigned long long parsed = std::strtoull(p, &end, 10);
            if (errno == ERANGE || parsed > UINT32_MAX)
              return fx.trouble = "compute state count exceeds limit", false;
            fx.computeStateCount =
                end == p ? 1u
                         : (uint32_t)std::max<unsigned long long>(1ull, parsed);
          }
        }
      }
      parse_common_directive(fx, line);
    }
    std::istringstream header(raw_code);
    declared = script_header_parameters(header);
    auto attrParams = wgsl_attribute_parameters(raw_code);
    declared.insert(declared.end(), attrParams.begin(), attrParams.end());
    out = code;
  } else {
  maybe_frame_wrap(code);
  WgslBindingLayout layout;
  std::string bindErr;
  if (!wgsl_rebind_and_normalize(code, layout, out, bindErr))
    return fx.trouble = bindErr, false;
  fx.layered = layout.layeredMask;
  fx.depthMask = layout.depthMask;
  parametersType = layout.parametersType;
  if (!validate_fragment_bindings(fx, layout)) return false;
  const int textureCount = fx.textureCount;
  // The passes, as declared in the leading comments: `//
  // --pass@target:persistent,fine,width,height`.
  std::istringstream lines(code);
  for (std::string line;
       std::getline(lines, line) && line.rfind("//", 0) == 0;) {
    if (parse_fragment_header_directive(fx, line)) continue;
    const size_t p = line.find("--pass@"), colon = line.find(':', p);
    if (p == std::string::npos || colon == std::string::npos) continue;
    const std::string name = line.substr(p + 7, colon - p - 7);
    std::vector<std::string> said;
    std::stringstream rest(line.substr(colon + 1));
    for (std::string one; std::getline(rest, one, ',');) said.push_back(one);
    if (said.size() < 4)
      return fx.trouble = "a pass said wrong: " + line, false;
    int target = -1;
    if (!name.empty()) {
      for (size_t k = 0; k < fx.targets.size(); ++k)
        if (fx.targets[k].name == name) target = (int)k;
      if (target < 0) {
        ScreenFx::Target t;
        t.name = name, t.persistent = said[0] == "1", t.fine = said[1] == "1";
        for (int side = 0; side < 2; ++side) {
          const std::string& w = said[(size_t)side + 2];
          if (!w.empty() && w[0] == 'a')
            t.points[side] = std::max(1, std::atoi(w.c_str() + 1)),
            t.share[side] = 0;
          else
            t.share[side] = w.size() > 1 ? std::atof(w.c_str() + 1) : 1.0;
        }
        fx.targets.push_back(t);
        target = (int)fx.targets.size() - 1;
      }
    }
    fx.passes.push_back(target);
  }
  fx.others.clear();
  fx.sounds.clear();
  // `file` is WGSL here (isf_file gave it), so its parameters are its header
  // lines plus any WESL-style struct attributes.
  std::istringstream header(raw_code);
  declared = script_header_parameters(header);
  if (std::filesystem::path(file).extension() == ".wgsl") {
    auto attrParams = wgsl_attribute_parameters(raw_code);
    declared.insert(declared.end(), attrParams.begin(), attrParams.end());
  }
  for (const ScriptParameter& k : declared)
    if (k.kind == "picture" || k.kind == "sound") {
      fx.others.push_back(k.name), fx.sounds.push_back({});
      if (k.kind == "sound") {
        const bool isLink = k.words.rfind("audiolink", 0) == 0;
        const bool isFft = k.words.rfind("fft", 0) == 0;
        const size_t sp = k.words.find(' ');
        const int wide = sp != std::string::npos
                             ? std::atoi(k.words.c_str() + sp + 1)
                             : (isLink ? 128 : 0);
        fx.sounds.back() = {
            true,
            isFft,
            isLink,
            wide,
            isLink ? std::string()
                   : (k.name + "|" + (isFft ? "f|" : "w|") +
                      std::to_string(wide))};
      }
    }
  fx.images.assign(fx.others.size(), "");
  std::istringstream head(code);
  for (std::string line;
       std::getline(head, line) && line.rfind("//", 0) == 0;) {
    const size_t h = line.find("--image@"), colon = line.find(':', h);
    if (h != std::string::npos && colon != std::string::npos) {
      fx.others.push_back(line.substr(h + 8, colon - h - 8)),
          fx.sounds.push_back({});
      fx.images.push_back(
          (std::filesystem::path(file).parent_path() / line.substr(colon + 1))
              .generic_string());
      continue;
    }
    if (const size_t f = line.find("--field@"); f != std::string::npos) {
      std::string fname = line.substr(f + 8);
      while (!fname.empty() && std::isspace((unsigned char)fname.back()))
        fname.pop_back();
      if (!fname.empty()) {
        fx.others.push_back("field:" + fname);
        fx.sounds.push_back({});
        fx.images.push_back("");
      }
      continue;
    }
    if (line.find("--depth") != std::string::npos) {
      fx.others.push_back("depth");
      fx.sounds.push_back({});
      fx.images.push_back("");
    } else if (line.find("--sdf") != std::string::npos) {
      fx.others.push_back("sdf");
      fx.sounds.push_back({});
      fx.images.push_back("");
    }
  }
  if ((!fx.targets.empty() || !fx.others.empty()) &&
      (int)fx.targets.size() + 1 + (int)__builtin_popcount(fx.layered) +
              (int)fx.others.size() !=
          textureCount)
    return fx.trouble =
               "its passes' textures, its other images and the textures it "
               "reads do not agree",
           false;
  if (fx.layered && !fx.historyFrames)
    return fx.trouble =
               "it reads an array of past frames and its head does not ask for "
               "them (--history@frames:share)",
           false;
  }  // end non-compute fragment path
  code = out;
  // Extract spec-compliant uniform struct offsets, workgroup sizes, storage
  // usage, and (when requested) static pointwise/alpha analysis in one Tint parse.
  WgslReflection refl;
  std::string reflErr;
  const bool wantAnalysis = (analysisOut != nullptr && !fx.isCompute);
  const bool reflOk =
      wantAnalysis
          ? wgsl_reflect_and_analyze(code, refl, reflErr, fx.source, fx.spill,
                                     fx.alpha, (int)fx.passes.size(), fx.others,
                                     analysisOut)
          : wgsl_reflect(code, refl, reflErr);
  if (reflOk) {
    if (wantAnalysis && analysisValid) *analysisValid = true;
    if (fx.isCompute) {
      fx.hasStepEntry = refl.hasStepEntry;
      fx.computeStateReadOnly = refl.computeStateReadOnly;
      fx.computeStateStride = std::max(4u, refl.computeStateStride);
      fx.computeWgX = refl.wgX;
      fx.computeWgY = refl.wgY;
      fx.stepWgX = refl.stepWgX;
      fx.computeOutBinding = refl.computeOutBinding >= 0 ? refl.computeOutBinding : 0;
      fx.computeOutAccess = refl.computeOutAccess;
      fx.computeOutFormat = refl.computeOutFormat;
      fx.computeUniformBinding = refl.computeUniformBinding;
      fx.computeStateBinding = refl.computeStateBinding;
      fx.computeInTexBinding = refl.computeInTexBinding;
      fx.computeInSamplerBinding = refl.computeInSamplerBinding;
      fx.computeMainEntry = refl.computeMainEntry.empty() ? "main" : refl.computeMainEntry;
      // Compute shaders that declare a sampled input texture act as layer
      // filters (`source = false`); shaders without one are generators.
      fx.source = refl.computeInTexBinding < 0;
      if (fx.computeStateCount == 0 && refl.hasStorage)
        fx.computeStateCount = 65536u;
      if (fx.computeStateCount > 0 && fx.computeStateBinding >= 0) {
        const uint64_t stateBytes =
            uint64_t(fx.computeStateCount) *
            std::max<uint64_t>(4u, fx.computeStateStride);
        if (stateBytes > kMaxComputeStateBytes)
          return fx.trouble = "compute state buffer size (" +
                              std::to_string(stateBytes) +
                              " bytes) exceeds limit (" +
                              std::to_string(kMaxComputeStateBytes) + " bytes)",
                 false;
      }
    }
    fx.bytes = refl.uniformBytes;
    fx.uniformVar = refl.uniformVar;
    fx.uniformStruct = refl.uniformStruct;
    for (const WgslFieldInfo& fi : refl.fields)
      fx.fields.push_back({fi.name, fi.offset, fi.count, fi.isInt});
  } else if (!reflErr.empty() &&
             reflErr.find("a parameter of a kind an effect cannot be given:") !=
                 std::string::npos) {
    return fx.trouble = reflErr, false;
  } else if (!parametersType.empty()) {
    return fx.trouble = reflErr.empty() ? ("no struct " + parametersType)
                                        : reflErr,
           false;
  }
  fx.parameters = declared;
  // Fill in the default values where the file's own declarations give none; see
  // shelves/effects/sources/fx_first.sh.
  script_first(fx.file, fx.parameters);
  // Pre-resolve every uniform field's kind, default values, and parameter keys
  // once at compile time so per-frame uniform packing does zero string scans.
  fx.hasFrameRect = std::any_of(
      fx.fields.begin(), fx.fields.end(),
      [](const ScreenFx::Field& f) { return f.name == "frameRect"; });
  const bool hasResolution = std::any_of(
      fx.fields.begin(), fx.fields.end(),
      [](const ScreenFx::Field& f) { return f.name == "resolution"; });
  for (ScreenFx::Field& f : fx.fields) {
    using K = ScreenFx::FieldKind;
    if (f.name == "time")
      f.kind = K::Time;
    else if (f.name == "clip_time")
      f.kind = K::ClipTime;
    else if (f.name == "frameRect")
      f.kind = K::FrameRect;
    else if (f.name == "passRect")
      f.kind = K::PassRect;
    else if (f.name == "aspect")
      f.kind = K::Aspect;
    else if (f.name == "resolution")
      f.kind = K::Resolution;
    else if (f.name == "screen" && f.floats >= 4)
      f.kind = K::Screen;
    else if (((f.name == "layer" && f.floats == 2) ||
              (f.name == "duration" && f.floats == 1)) &&
             std::none_of(fx.parameters.begin(), fx.parameters.end(),
                          [&](const ScriptParameter& one) {
                            return one.name.rfind(f.name, 0) == 0;
                          }))
      f.kind = f.name == "duration" ? K::Duration : K::Layer;
    else if ((f.name == "width" || f.name == "height") && !hasResolution)
      f.kind = f.name == "width" ? K::Width : K::Height;
    else if (f.name == "frame")
      f.kind = K::Frame;
    else if (f.name == "passindex")
      f.kind = K::PassIndex;
    else if (f.name == "history_head")
      f.kind = K::HistoryHead;
    else if (f.name == "history_count")
      f.kind = K::HistoryCount;
    else if (f.name == "cameraNear")
      f.kind = K::CameraNear;
    else if (f.name == "cameraFar")
      f.kind = K::CameraFar;
    else if (f.name == "cameraFov")
      f.kind = K::CameraFov;
    else if (f.name == "cameraPos")
      f.kind = K::CameraPos;
    else if (f.name == "cameraForward")
      f.kind = K::CameraForward;
    else {
      f.kind = K::Param;
      f.hasDynamicKey = false;
      for (uint32_t i = 0; i < f.floats && i < 4; ++i) {
        f.paramNames[i] = f.floats == 1 ? f.name : f.name + "_" + "xyzw"[i];
        const std::string& pn = f.paramNames[i];
        if (pn == "clip_time" || pn == "clip_length" || pn == "origin_x" ||
            pn == "origin_y" || pn == "turn" || pn == "extent" ||
            pn.rfind("layerRect_", 0) == 0 ||
            pn.rfind("backdropBox_", 0) == 0 || pn.rfind("aviutl.", 0) == 0)
          f.hasDynamicKey = true;
        f.usual[i] = 0.0;
        for (const ScriptParameter& one : fx.parameters)
          if (one.name == f.paramNames[i]) f.usual[i] = one.usual;
      }
    }
  }
  fx.hasTimeFields = false;
  fx.timeSkipBits = 0;
  fx.timeSkipMask.clear();
  const size_t nFloats = fx.bytes / 4;
  for (const ScreenFx::Field& f : fx.fields) {
    if (f.kind != ScreenFx::FieldKind::Time &&
        f.kind != ScreenFx::FieldKind::ClipTime &&
        f.kind != ScreenFx::FieldKind::Frame)
      continue;
    fx.hasTimeFields = true;
    const size_t base = f.at / 4;
    for (uint32_t i = 0; i < f.floats; ++i) {
      const size_t fi = base + i;
      if (fi >= nFloats) break;
      if (fi < 64) {
        fx.timeSkipBits |= (1ull << fi);
      } else {
        if (fx.timeSkipMask.size() < nFloats)
          fx.timeSkipMask.assign(nFloats, 0);
        fx.timeSkipMask[fi] = 1;
      }
    }
  }
  return true;
}

bool screen_reflect_uniform(const std::string& wgsl,
                            std::vector<ScreenUniformField>& fields,
                            uint32_t& bytes) {
  fields.clear();
  bytes = 0;
  WgslReflection refl;
  std::string err;
  if (!wgsl_reflect(wgsl, refl, err) || refl.uniformBytes == 0) return false;
  bytes = refl.uniformBytes;
  fields.reserve(refl.fields.size());
  for (const WgslFieldInfo& fi : refl.fields)
    fields.push_back({fi.name, fi.offset, fi.count, fi.isInt});
  return true;
}

bool validate_fragment_bindings(ScreenFx& fx, const WgslBindingLayout& layout) {
  if (layout.textureCount < 0 || layout.samplerCount > layout.textureCount ||
      layout.uniformCount > 1) {
    fx.trouble =
        "an effect reads zero or more textures, a sampler for each at most, "
        "and one struct of parameters at most";
    return false;
  }
  fx.textureCount = layout.textureCount;
  if (layout.textureCount == 0) fx.source = true;
  return true;
}

}  // namespace motolii
