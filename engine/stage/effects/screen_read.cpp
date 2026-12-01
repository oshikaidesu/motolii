// Reading an effect's file: the ISF or WGSL source is turned into the form
// Filament's driver takes, and the layout of its parameters, passes and
// targets is filled into the ScreenFx.

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <map>
#include <regex>
#include <string>
#include <system_error>
#include <vector>

#include "base/file_read.h"
#include "community/isf/isf.h"
#include "community/quickjs/script.h"
#include "community/quickjs/wgsl_attributes.h"
#include "shelf/shelf_folders.h"
#include "stage/effects/screen_compute.h"
#include "stage/effects/screen_fx.h"

namespace motolii {

std::filesystem::file_time_type screen_stamp(const std::string& file) {
  std::error_code wrong;
  return std::filesystem::last_write_time(fx_source(file), wrong);
}

namespace {
// Rewrites the WGSL in `code` in place for a shader that does not know
// layerRect, so that it is told the layer's frame as an ISF effect is (see
// community/isf/isf.cpp): its uv and pixel coordinates are relative to the
// frame, and what it reads is read through the frame. The shader's own lines
// are kept and only names are changed, so a file written for a whole image
// works on a layer. Does nothing for a shader that reads a texture array or has
// no uniform struct or fragment entry point.
void screen_framed(std::string& code) {
  std::smatch parameters, way;
  if (code.find("texture_2d_array") != std::string::npos ||
      !std::regex_search(code, parameters,
                         std::regex(R"(var<uniform>\s+(\w+)\s*:\s*(\w+)\s*;)")))
    return;
  if (!std::regex_search(
          code, way,
          std::regex(
              R"(@fragment\s+fn\s+\w+\s*\([^)]*@location\(0u?\)\s+(\w+)\s*:\s*vec2(?:f|<f32>)[^)]*\)[^{]*\{)")))
    return;
  const std::string k = parameters[1], built = parameters[2], uv = way[1];
  std::string head = way.str();
  const bool pixel =
      std::regex_search(head, std::regex(R"(@builtin\(position\)\s+frag\s*:)"));
  head = std::regex_replace(
      std::regex_replace(head, std::regex("\\b" + uv + "(\\s*:)"),
                         uv + "_on$1"),
      std::regex(R"(\bfrag(\s*:))"), "frag_on$1");
  head += "\n    let " + uv + " = (" + uv + "_on - " + k + ".frameRect.xy) / " +
          k + ".frameRect.zw;\n";
  if (pixel)
    head += "    let frag = vec4f(" + uv + " * " + k +
            ".resolution, frag_on.zw);\n";
  const size_t at = (size_t)way.position(), end = at + (size_t)way.length();
  std::string out = code.substr(0, at) + head + code.substr(end);
  // Only rewrite sampling calls on the primary input texture (binding 0) so
  // secondary data textures (AudioLink, FFT, LUTs, pictures) keep [0, 1] UVs.
  std::smatch primaryTex;
  if (std::regex_search(
          out, primaryTex,
          std::regex(
              R"(@binding\(\s*0u?\s*\)\s*var\s+(\w+)\s*:\s*texture_2d<)"))) {
    const std::string t0 = primaryTex[1];
    out = std::regex_replace(
        std::regex_replace(
            out, std::regex(R"(\btextureSampleLevel\s*\(\s*)" + t0 + R"(\b)"),
            "frame_level(" + t0),
        std::regex(R"(\btextureSample\s*\(\s*)" + t0 + R"(\b)"),
        "frame_sample(" + t0);
  } else {
    out = std::regex_replace(
        std::regex_replace(out, std::regex(R"(\btextureSampleLevel\s*\()"),
                           "frame_level("),
        std::regex(R"(\btextureSample\s*\()"), "frame_sample(");
  }
  out = std::regex_replace(out, std::regex("struct\\s+" + built + "\\s*\\{"),
                           "struct " + built + " {\n    frameRect: vec4f,");
  std::smatch line;
  std::regex_search(out, line, std::regex(R"(var<uniform>[^;]*;)"));
  const std::string reads =
      "\nfn frame_level(t: texture_2d<f32>, s: sampler, c: vec2f, l: f32) -> "
      "vec4f { return textureSampleLevel(t, s, c * " +
      k + ".frameRect.zw + " + k +
      ".frameRect.xy, l); }\nfn frame_sample(t: texture_2d<f32>, s: sampler, "
      "c: vec2f) -> vec4f { return textureSample(t, s, c * " +
      k + ".frameRect.zw + " + k + ".frameRect.xy); }\n";
  code = out.substr(0, (size_t)line.position() + (size_t)line.length()) +
         reads + out.substr((size_t)line.position() + (size_t)line.length());
}
}  // namespace

bool screen_read(ScreenFx& fx, std::string& code) {
  // An ISF effect is converted to WGSL first.
  const std::string file = isf_file(fx.file);
  fx.source =
      isf_tags(fx_source(fx.file)).find("generator") != std::string::npos;
  if (file.empty())
    return fx.trouble =
               "the ISF effect could not be turned into WGSL: " + fx.file,
           false;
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
          fx.computeStateCount = (uint32_t)std::clamp(
              std::atoi(line.c_str() + colon + 1), 1, 4194304);
        }
      }
      if (line.find("--alpha") != std::string::npos) fx.alpha = true;
      if (line.find("--spill") != std::string::npos) fx.spill = true;
      if (const size_t sp = line.find("--sampler:"); sp != std::string::npos) {
        std::string mode = line.substr(sp + 10);
        while (!mode.empty() && std::isspace((unsigned char)mode.back()))
          mode.pop_back();
        fx.sampler = mode == "nearest"  ? 1
                     : mode == "repeat" ? 2
                     : mode == "mirror" ? 3
                                        : 0;
      }
      if (const size_t pad = line.find("--pad:"); pad != std::string::npos) {
        fx.padSpec = line.substr(pad + 6);
        while (!fx.padSpec.empty() &&
               std::isspace((unsigned char)fx.padSpec.back()))
          fx.padSpec.pop_back();
      }
      if (const size_t bp = line.find("--bypass:"); bp != std::string::npos) {
        fx.bypassParam = line.substr(bp + 9);
        while (!fx.bypassParam.empty() &&
               std::isspace((unsigned char)fx.bypassParam.back()))
          fx.bypassParam.pop_back();
      }
    }
    std::istringstream header(raw_code);
    declared = script_header_parameters(header);
    auto attrParams = wgsl_attribute_parameters(raw_code);
    declared.insert(declared.end(), attrParams.begin(), attrParams.end());
    out = code;
  } else {
  if (code.find("layerRect") == std::string::npos &&
      code.find("frameRect") == std::string::npos)
    screen_framed(code);
  const std::regex bound(
      R"(@group\(\s*\d+u?\s*\)\s*@binding\(\s*\d+u?\s*\)\s*var(<\s*uniform\s*>)?\s+(\w+)\s*:\s*([A-Za-z_][\w<>]*))");
  // Number of images read. Image k is bound at 2k, sampler k at 2k+1, and the
  // parameters after them all.
  int reads = 0;
  // The declarations sorted below by the binding number written in the source,
  // since Tint may emit them in any order.
  std::vector<std::smatch> said;
  // Counts texture_2d, texture_depth_2d, and texture_2d_array alike.
  for (std::sregex_iterator m(code.begin(), code.end(), bound), end; m != end;
       ++m)
    said.push_back(*m),
        reads += ((*m)[3].str().rfind("texture_2d", 0) == 0 ||
                  (*m)[3].str() == "texture_depth_2d");
  const auto number = [](const std::smatch& m) {
    const std::string all = m[0];
    return std::atoi(all.c_str() + all.find("@binding(") + 9);
  };
  std::vector<size_t> order(said.size());
  for (size_t i = 0; i < order.size(); ++i) order[i] = i;
  std::stable_sort(order.begin(), order.end(), [&](size_t a, size_t b) {
    return number(said[a]) < number(said[b]);
  });
  std::vector<int> given(said.size(), -1);
  int textureCount = 0, samplers = 0, uniforms = 0;
  for (size_t i : order) {
    const std::string type = said[i][3];
    int& binding = given[i];
    if (type.rfind("texture_2d_array", 0) == 0)
      fx.layered |= 1u << textureCount, binding = 2 * textureCount++;
    else if (type == "texture_depth_2d")
      fx.depthMask |= 1u << textureCount, binding = 2 * textureCount++;
    else if (type.rfind("texture_2d", 0) == 0)
      binding = 2 * textureCount++;
    else if (type == "sampler" || type == "sampler_comparison")
      binding = 2 * samplers++ + 1;
    else if (said[i][1].matched)
      binding = 2 * reads, ++uniforms, parametersType = type;
    if (binding < 0)
      return fx.trouble =
                 "the effect has a binding of a kind it cannot be given: " +
                 type,
             false;
  }
  auto at = code.cbegin();
  for (size_t i = 0; i < said.size(); ++i) {
    const std::smatch& m = said[i];
    const int binding = given[i];
    out.append(at, code.cbegin() + m.position());
    out += "@group(0) @binding(" + std::to_string(binding) + ") var" +
           (m[1].matched ? "<uniform>" : "") + " " + m[2].str() + ": " +
           m[3].str();
    at = code.cbegin() + m.position() + m.length();
  }
  out.append(at, code.cend());
  if (textureCount < 1 || samplers > textureCount || uniforms > 1)
    return fx.trouble =
               "an effect reads a texture or more, a sampler for each at most, "
               "and one struct of parameters at most",
           false;
  fx.textureCount = textureCount;
  // The passes, as declared in the leading comments: `//
  // --pass@target:persistent,fine,width,height`.
  std::istringstream lines(code);
  for (std::string line;
       std::getline(lines, line) && line.rfind("//", 0) == 0;) {
    // `// --history@frames:share`
    if (const size_t h = line.find("--history@"); h != std::string::npos) {
      fx.historyFrames = std::clamp(std::atoi(line.c_str() + h + 10), 2, 240);
      if (const size_t c = line.find(':', h); c != std::string::npos)
        fx.historyShare =
            std::clamp(std::atof(line.c_str() + c + 1), 0.05, 1.0);
      continue;
    }
    if (line.find("--spill") != std::string::npos) {
      fx.spill = true;
      continue;
    }
    if (line.find("--alpha") != std::string::npos) {
      fx.alpha = true;
      continue;
    }
    if (const size_t sp = line.find("--sampler:"); sp != std::string::npos) {
      std::string mode = line.substr(sp + 10);
      while (!mode.empty() && std::isspace((unsigned char)mode.back()))
        mode.pop_back();
      fx.sampler = mode == "nearest"  ? 1
                   : mode == "repeat" ? 2
                   : mode == "mirror" ? 3
                                      : 0;
      continue;
    }
    if (const size_t pad = line.find("--pad:"); pad != std::string::npos) {
      fx.padSpec = line.substr(pad + 6);
      while (!fx.padSpec.empty() &&
             std::isspace((unsigned char)fx.padSpec.back()))
        fx.padSpec.pop_back();
      continue;
    }
    if (const size_t bp = line.find("--bypass:"); bp != std::string::npos) {
      fx.bypassParam = line.substr(bp + 9);
      while (!fx.bypassParam.empty() &&
             std::isspace((unsigned char)fx.bypassParam.back()))
        fx.bypassParam.pop_back();
      continue;
    }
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
        fx.sounds.back() = {true, isFft, isLink, wide};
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
  code = fx.isCompute
             ? out
             : std::regex_replace(out, std::regex(R"(\bfn\s+fs_main\s*\()"),
                                  "fn main(");
  // Extract spec-compliant uniform struct offsets, workgroup sizes, and
  // storage usage via Dawn's Tint WGSL parser instead of regex scanning.
  WgslReflection refl;
  std::string reflErr;
  if (wgsl_reflect(code, refl, reflErr)) {
    if (fx.isCompute) {
      fx.hasStepEntry = refl.hasStepEntry;
      fx.computeWgX = refl.wgX;
      fx.computeWgY = refl.wgY;
      fx.stepWgX = refl.stepWgX;
      fx.computeOutBinding = refl.computeOutBinding >= 0 ? refl.computeOutBinding : 0;
      fx.computeUniformBinding = refl.computeUniformBinding;
      fx.computeStateBinding = refl.computeStateBinding;
      fx.computeInTexBinding = refl.computeInTexBinding;
      fx.computeInSamplerBinding = refl.computeInSamplerBinding;
      // Compute shaders that declare a sampled input texture act as layer
      // filters (`source = false`); shaders without one are generators.
      fx.source = refl.computeInTexBinding < 0;
      if (fx.computeStateCount == 0 && refl.hasStorage)
        fx.computeStateCount = 65536u;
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
  const bool isFs = fx.file.ends_with(".fs");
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
    else if (f.name.rfind("isf_other_", 0) == 0) {
      f.kind = K::IsfOther;
      const auto it =
          std::find(fx.others.begin(), fx.others.end(), f.name.substr(10));
      f.otherIdx = it == fx.others.end() ? -1 : (int)(it - fx.others.begin());
    } else if (f.name == "aspect")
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
    else if ((f.name == "width" || f.name == "height") && !hasResolution &&
             !(isFs && std::any_of(fx.parameters.begin(), fx.parameters.end(),
                                   [&](const ScriptParameter& one) {
                                     return one.name == f.name;
                                   })))
      f.kind = f.name == "width" ? K::Width : K::Height;
    else if (f.name == "frame")
      f.kind = K::Frame;
    else if (f.name == "isf_rate")
      f.kind = K::IsfRate;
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
  return true;
}

}  // namespace motolii
