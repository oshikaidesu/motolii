// Converts ISF effect files into WGSL effect files. ISF is Vidvox's Interactive
// Shader Format: a GLSL fragment shader with a JSON header that describes its
// parameters. A converted file in an effects folder works like a .wgsl file.
//
// The GLSL is compiled to SPIR-V with glslang and converted to WGSL with Tint,
// both already part of the Filament build. The JSON header is read with
// rapidjson. The shader's own lines are kept. ISF built-ins (IMG_NORM_PIXEL,
// IMG_THIS_PIXEL, isf_FragNormCoord, TIME, RENDERSIZE, ...) are defined as
// plain GLSL macros. Each image is split into a texture and a sampler. The
// parameters are gathered into one uniform struct and declared in the output
// header as "// --track@..." lines, and the passes as "// --pass@..." lines.
// engine/community/quickjs/script.h reads them.
//
// The result is cached in ~/Library/Caches/Motolii/isf/<hash>.wgsl, named by a
// hash of the file's path, modification time and size. Extra image inputs are
// bound to the images of other layers (see engine/stage/effects/screen_fx.h),
// and audio inputs to the sound of other layers. A custom vertex shader is
// evaluated at each pixel.
#include "community/isf/isf.h"

#include <sys/stat.h>

#include <algorithm>
#include <atomic>
#include <cctype>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <mutex>
#include <sstream>

#include "base/cache_folder.h"
#include "base/file_read.h"
#include "base/hash.h"
#include "community/hydra/hydra_isf.h"
#include "community/isf/isf_translate.h"
#include "community/quickjs/tgpu_compile.h"
#include "community/sites/site_adapter.h"
#include "community/three/three_isf.h"
#include "sca/builtinResource.h"
#include "shelf/shelf_folders.h"

namespace motolii {

std::string fx_source(const std::string& f) {
  std::error_code wrong;
  if (std::filesystem::exists(f, wrong)) return f;
  // Strip duplicate suffix `~<digits>` before extension (e.g. `Glow~2.fs`).
  std::string base = f;
  const size_t slash = f.find_last_of("/\\");
  const size_t dot = f.rfind('.');
  if (dot != std::string::npos && (slash == std::string::npos || dot > slash)) {
    const size_t tilde = f.rfind('~', dot);
    if (tilde != std::string::npos && tilde + 1 < dot &&
        (slash == std::string::npos || tilde > slash) &&
        std::all_of(f.begin() + (long)tilde + 1, f.begin() + (long)dot,
                    [](unsigned char c) { return std::isdigit(c); })) {
      base = f.substr(0, tilde) + f.substr(dot);
    }
  }
  return resolve_shelf_path(base);
}

namespace {

std::string isf_tags_of(const IsfHead& head) {
  const rapidjson::Value& passes = *head.passes;
  const bool sound = head.sound, transition = head.transition;
  const std::vector<std::string>& imageNames = head.images;
  // A pass kept from frame to frame: PERSISTENT in ISF_Spec, called Feedback by
  // Vidvox.
  bool feedback = false;
  for (const auto& p : passes.GetArray())
    feedback = feedback || (p.IsObject() && p.HasMember("PERSISTENT") &&
                            (p["PERSISTENT"].IsBool()
                                 ? p["PERSISTENT"].GetBool()
                                 : p["PERSISTENT"].IsNumber() &&
                                       p["PERSISTENT"].GetDouble() != 0));
  const std::string& body = head.body;
  auto hasClockWord = [&] {
    for (const char* w : {"TIME", "TIMEDELTA", "FRAMEINDEX", "DATE"}) {
      const size_t len = std::strlen(w);
      for (size_t p = 0; (p = body.find(w, p)) != std::string::npos; p += len) {
        const bool leftOk =
            p == 0 || !(std::isalnum((unsigned char)body[p - 1]) ||
                        body[p - 1] == '_');
        const bool rightOk =
            p + len >= body.size() ||
            !(std::isalnum((unsigned char)body[p + len]) ||
              body[p + len] == '_');
        if (leftOk && rightOk) return true;
      }
    }
    return false;
  };
  std::string tags;
  const auto tag = [&](bool on, const char* word) {
    if (on) tags += (tags.empty() ? "" : " ") + std::string(word);
  };
  tag(transition, "transition");
  tag(imageNames.empty(), "generator");
  tag(sound, "sound");
  tag(passes.Size() > 1, "multipass");
  tag(feedback, "feedback");
  tag(hasClockWord(), "time");
  // Another layer's image as input besides its own, like Shadertoy's Webcam, an
  // image from outside.
  tag(!transition && imageNames.size() > 1, "image");
  return tags;
}

}  // namespace

IsfMeta isf_meta(const std::string& file) {
  IsfMeta m;
  const std::string text = adapter_isf(read_text(file));
  IsfHead head;
  if (!isf_read_head(text, head)) return m;
  m.ok = true;
  if (const auto shelf = isf_shelf(head)) m.label = *shelf;
  m.about = isf_str(head.json, "DESCRIPTION");
  std::replace(m.about.begin(), m.about.end(), '\n', ' ');
  std::replace(m.about.begin(), m.about.end(), '\r', ' ');
  m.tags = isf_tags_of(head);
  return m;
}

// Returns the tags of an ISF file, read from its header and body. See isf.h.
std::string isf_tags(const std::string& file) {
  const std::string text = adapter_isf(read_text(file));
  IsfHead head;
  if (!isf_read_head(text, head)) return "";
  return isf_tags_of(head);
}

namespace {

// The last WGSL made for each file, and why the file as it is now was not
// converted. A half-typed effect keeps drawing as it did before, as a
// half-typed script keeps what last ran in doc_script_of, and the effect card
// shows the reason through isf_trouble.
std::mutex isf_lock;
std::map<std::string, std::string> isf_good, isf_why;
// Records why the conversion failed and returns the last good output for the
// file, or "" if there is none.
std::string isf_fallback(const std::string& file, const std::string& why) {
  isf_why[file] =
      why.empty() ? std::string("it could not be turned into WGSL") : why;
  const auto good = isf_good.find(file);
  return good == isf_good.end() ? "" : good->second;
}
// Records a successful conversion, forgets any earlier failure, and returns
// `out`.
std::string isf_built(const std::string& file, const std::string& out) {
  isf_good[file] = out, isf_why.erase(file);
  return out;
}

}  // namespace

// See isf.h.
std::string isf_trouble(const std::string& asked) {
  std::lock_guard<std::mutex> hold(isf_lock);
  const auto why = isf_why.find(fx_source(asked));
  return why == isf_why.end() ? "" : why->second;
}

LiveParamFn isf_live_param(const std::string& asked) {
  const std::string file = fx_source(asked);
  std::string ext = std::filesystem::path(file).extension().generic_string();
  for (char& c : ext) c = (char)std::tolower((unsigned char)c);
  if (ext != ".hydra" && ext != ".js") return {};
  std::error_code missing;
  const auto when = std::filesystem::last_write_time(file, missing);
  const auto size = std::filesystem::file_size(file, missing);
  if (missing) return {};
  const std::string text = read_text(file);
  if (ext == ".js" && adapter_form(text) != "hydra") return {};
  const std::string key =
      file + "|" +
      std::to_string((long long)when.time_since_epoch().count()) + "|" +
      std::to_string(size);
  static std::mutex liveLock;
  static std::map<std::string, std::shared_ptr<HydraLive>> liveCache;
  std::shared_ptr<HydraLive> live;
  {
    std::lock_guard<std::mutex> hold(liveLock);
    if (auto it = liveCache.find(key); it != liveCache.end()) {
      live = it->second;
    } else {
      const auto dirs = doc_folders("extensions/hydra");
      const std::string hydraDir =
          dirs.empty() ? "" : dirs.back().generic_string();
      std::string why;
      live = hydra_live_open(hydraDir, text, why);
      liveCache[key] = live;
    }
  }
  if (!live) return {};
  return [live](const std::string& name, const LiveParamInput& in,
                double& out) {
    return hydra_live_eval(*live, name, in.time, in.fft, in.fftCount, out);
  };
}
bool isf_is(const std::string& asked) {
  const std::string file = fx_source(asked);
  std::string ext = std::filesystem::path(file).extension().generic_string();
  for (char& c : ext) c = (char)std::tolower((unsigned char)c);
  if (ext == ".fs" || ext == ".glsl" || ext == ".frag" || ext == ".fsh" ||
      ext == ".hydra")
    return true;
  if (ext == ".js" && adapter_form(read_text(file)) == "hydra") return true;
  return false;
}
// See isf.h. Conversions are cached by the file's path, modification time and
// size.
std::string isf_file(const std::string& asked) {
  // A duplicated effect such as Glow~2.fs reads the content of Glow.fs
  // (engine/community/quickjs/ script.h).
  const std::string file = fx_source(asked);
  const bool isTgpu = tgpu_is(file);
  // A three.js effect is converted to ISF first (three_isf.cpp); a TypeGPU
  // `.tgpu.js` module compiles directly to WGSL via QuickJS (tgpu_compile.cpp).
  if (!isf_is(file) && !three_is(file) && !isTgpu) return file;
  std::error_code missing;
  const auto when = std::filesystem::last_write_time(file, missing);
  const auto size = std::filesystem::file_size(file, missing);
  if (missing) return "";
  std::string vsStamp;
  const auto vsPath = std::filesystem::path(file).replace_extension(".vs");
  std::error_code vsErr;
  if (std::filesystem::exists(vsPath, vsErr)) {
    const auto vsWhen = std::filesystem::last_write_time(vsPath, vsErr);
    const auto vsSize = std::filesystem::file_size(vsPath, vsErr);
    if (!vsErr)
      vsStamp = "|vs:" +
                std::to_string((long long)vsWhen.time_since_epoch().count()) +
                ":" + std::to_string(vsSize);
  }
  const std::string key =
      "isf 20|" + file + "|" +
      std::to_string((long long)when.time_since_epoch().count()) + "|" +
      std::to_string(size) + vsStamp;
  // What each file, as it is now, became: its last good output, or "" if it
  // could not be made.
  static std::map<std::string, std::string> built;
  std::lock_guard<std::mutex> hold(isf_lock);
  if (auto m = built.find(key); m != built.end()) return m->second;
  const uint64_t hash = fnv1a64(key);
  const std::filesystem::path dir = cache_folder("isf");
  char name[40];
  std::snprintf(name, sizeof name, "%016llx.wgsl", (unsigned long long)hash);
  const std::string out = (dir / name).generic_string();
  std::error_code e;
  if (std::filesystem::exists(out, e)) return built[key] = isf_built(file, out);
  static std::atomic<uint64_t> partSeq{0};
  const auto writeCached = [&](const std::string& wgsl) -> bool {
    std::error_code ec;
    std::filesystem::create_directories(dir, ec);
    const std::string part =
        out + "." +
        std::to_string(
            (uint64_t)std::chrono::steady_clock::now().time_since_epoch().count()) +
        "." + std::to_string(++partSeq) + ".part";
    {
      std::ofstream f(part, std::ios::binary | std::ios::trunc);
      f.write(wgsl.data(), (std::streamsize)wgsl.size());
      f.flush();
      if (!f.good()) {
        std::filesystem::remove(part, ec);
        return false;
      }
    }
    std::filesystem::rename(part, out, ec);
    if (ec) {
      std::filesystem::remove(part, ec);
      if (!std::filesystem::exists(out, ec)) return false;
    }
    return true;
  };
  std::string why;
  if (isTgpu) {
    const std::string wgsl = tgpu_compile_wgsl(file, why);
    if (wgsl.empty()) {
      std::fprintf(stderr, "the TypeGPU effect %s is not taken: %s\n",
                   file.c_str(), why.substr(0, 600).c_str());
      return built[key] = isf_fallback(file, why);
    }
    if (!writeCached(wgsl))
      return isf_fallback(file, "could not write shader cache");
    return built[key] = isf_built(file, out);
  }
  std::string text = read_text(file);
  std::string lowerExt =
      std::filesystem::path(file).extension().generic_string();
  for (char& c : lowerExt) c = (char)std::tolower((unsigned char)c);
  if (lowerExt == ".hydra" ||
      (lowerExt == ".js" && adapter_form(text) == "hydra")) {
    const auto dirs = doc_folders("extensions/hydra");
    const std::string hydraDir =
        dirs.empty() ? "" : dirs.back().generic_string();
    std::string hydraOut;
    std::vector<HydraParameter> hydraParams;
    if (!hydra_isf(hydraDir, text, 10.0, hydraOut, hydraParams, why)) {
      std::fprintf(stderr, "the Hydra effect %s is not taken: %s\n",
                   file.c_str(), why.substr(0, 600).c_str());
      return built[key] = isf_fallback(file, why);
    }
    text = std::move(hydraOut);
  } else if (lowerExt == ".js") {
    const std::string isf = three_isf(file, why);
    if (isf.empty()) {
      std::fprintf(stderr, "the three.js effect %s is not taken: %s\n",
                   file.c_str(), why.substr(0, 600).c_str());
      return built[key] = isf_fallback(file, why);
    }
    text = isf;
  }
  const std::string stem = std::filesystem::path(file).stem().generic_string();
  // The file's own vertex shader, if there is one beside it.
  const std::string vertex =
      read_text(std::filesystem::path(file).replace_extension(".vs"));
  // Shadertoy and GLSL Sandbox shaders are accepted as they come (adapter.h).
  const std::string wgsl = isf_wgsl(adapter_isf(text), stem, why, vertex);
  if (wgsl.empty()) {
    std::fprintf(stderr, "the ISF effect %s is not taken: %s\n", file.c_str(),
                 why.substr(0, 600).c_str());
    return built[key] = isf_fallback(file, why);
  }
  if (!writeCached(wgsl))
    return isf_fallback(file, "could not write shader cache");
  return built[key] = isf_built(file, out);
}

}  // namespace motolii
