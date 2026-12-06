// Validates and inspects ISF 2.0 / Shadertoy / GLSL ES effect files natively
// through Google ANGLE (zero WGSL translation or disk cache), while keeping
// TypeGPU `.tgpu.js` compilation to cached WGSL.
#include "community/isf/isf.h"

#include <algorithm>
#include <atomic>
#include <cctype>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <map>
#include <mutex>
#include <string>
#include <system_error>
#include <unordered_map>

#include "base/cache_folder.h"
#include "base/file_read.h"
#include "base/hash.h"
#include "community/quickjs/tgpu_compile.h"
#include "gpu/angle_host.h"
#include "gpu/angle_prelude.h"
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

bool has_ident_word(const std::string& body, const char* w) {
  const size_t len = std::strlen(w);
  for (size_t p = 0; (p = body.find(w, p)) != std::string::npos; p += len) {
    const bool leftOk = p == 0 || !(std::isalnum((unsigned char)body[p - 1]) ||
                                    body[p - 1] == '_');
    const bool rightOk =
        p + len >= body.size() ||
        !(std::isalnum((unsigned char)body[p + len]) || body[p + len] == '_');
    if (leftOk && rightOk) return true;
  }
  return false;
}

bool is_transition_prep(const AnglePreparedGlsl& prep) {
  bool hasStart = false, hasEnd = false, hasProg = false;
  for (const auto& inp : prep.inputs) {
    if (inp.type == "image" && inp.name == "startImage") hasStart = true;
    if (inp.type == "image" && inp.name == "endImage") hasEnd = true;
    if (inp.name == "progress") hasProg = true;
  }
  return hasStart && hasEnd && hasProg;
}

std::string shelf_label_of(const AnglePreparedGlsl& prep, bool transition) {
  if (prep.categories.empty()) return "";
  std::string all, shelf = prep.categories[0];
  for (const auto& c : prep.categories) all += c + " ";
  for (const char* own :
       {"Glitch", "Distort", "Color", "Film", "Light", "Time", "Stylize"}) {
    if (all.find(own) != std::string::npos) {
      shelf = own;
      break;
    }
  }
  const size_t lo = shelf.find_first_not_of(" \t");
  if (lo == std::string::npos) return transition ? "Transition" : "";
  shelf.erase(0, lo);
  shelf.erase(shelf.find_last_not_of(" \t") + 1);
  for (const std::string tail : {" Effect", " Adjustment"}) {
    if (shelf.size() > tail.size() &&
        shelf.compare(shelf.size() - tail.size(), tail.size(), tail) == 0)
      shelf.resize(shelf.size() - tail.size());
  }
  if (transition) shelf = "Transition";
  return shelf;
}

std::string tags_of(const AnglePreparedGlsl& prep) {
  const bool transition = is_transition_prep(prep);
  int imageCount = 0;
  bool sound = false;
  for (const auto& inp : prep.inputs) {
    if (inp.type == "image") ++imageCount;
    if (inp.type == "audio" || inp.type == "audioFFT") sound = true;
  }
  if (prep.is_shadertoy && has_ident_word(prep.raw_body, "iChannel0"))
    ++imageCount;
  bool feedback = false;
  for (const auto& p : prep.passes)
    if (p.persistent) feedback = true;
  bool hasClock = false;
  for (const char* w :
       {"TIME", "TIMEDELTA", "FRAMEINDEX", "DATE", "iTime", "iFrame"}) {
    if (has_ident_word(prep.raw_body, w)) {
      hasClock = true;
      break;
    }
  }
  std::string tags;
  const auto tag = [&](bool on, const char* word) {
    if (on) tags += (tags.empty() ? "" : " ") + std::string(word);
  };
  tag(transition, "transition");
  tag(imageCount == 0, "generator");
  tag(sound, "sound");
  tag(prep.passes.size() > 1, "multipass");
  tag(feedback, "feedback");
  tag(hasClock, "time");
  tag(!transition && imageCount > 1, "image");
  return tags;
}

AngleHost* validator_angle() {
  thread_local bool attempted = false;
  thread_local std::shared_ptr<AngleHost> host;
  if (!attempted) {
    attempted = true;
    host = AngleHost::create();
  }
  return host.get();
}

std::mutex isf_lock;
std::map<std::string, std::string> isf_good, isf_why;

std::string isf_fallback(const std::string& file, const std::string& why) {
  isf_why[file] = why.empty() ? std::string("shader compile failed") : why;
  const auto good = isf_good.find(file);
  return good == isf_good.end() ? "" : good->second;
}

std::string isf_built(const std::string& file, const std::string& out) {
  isf_good[file] = out;
  isf_why.erase(file);
  return out;
}

}  // namespace

IsfMeta isf_meta(const std::string& file) {
  IsfMeta m;
  const std::string text = read_text(file);
  AnglePreparedGlsl prep;
  if (text.empty() || !angle_prepare_glsl(text, prep) || !prep.is_isf) return m;
  m.ok = true;
  m.label = shelf_label_of(prep, is_transition_prep(prep));
  m.about = prep.description;
  std::replace(m.about.begin(), m.about.end(), '\n', ' ');
  std::replace(m.about.begin(), m.about.end(), '\r', ' ');
  m.tags = tags_of(prep);
  return m;
}

std::string isf_tags(const std::string& file) {
  const std::string text = read_text(file);
  AnglePreparedGlsl prep;
  if (text.empty() || !angle_prepare_glsl(text, prep)) return "";
  if (!prep.is_isf && !prep.is_shadertoy) return "";
  return tags_of(prep);
}

std::string isf_trouble(const std::string& asked) {
  std::lock_guard<std::mutex> hold(isf_lock);
  const auto why = isf_why.find(fx_source(asked));
  return why == isf_why.end() ? "" : why->second;
}

bool isf_is(const std::string& asked) {
  const std::string file = fx_source(asked);
  std::string ext = std::filesystem::path(file).extension().generic_string();
  for (char& c : ext) c = (char)std::tolower((unsigned char)c);
  return ext == ".fs" || ext == ".glsl" || ext == ".frag" || ext == ".fsh";
}

std::string isf_file(const std::string& asked) {
  const int gen = files_changed().load(std::memory_order_acquire);
  static std::unordered_map<std::string, std::pair<int, std::string>> seen_file;
  {
    std::lock_guard<std::mutex> hold(isf_lock);
    if (auto it = seen_file.find(asked);
        it != seen_file.end() && it->second.first == gen) {
      return it->second.second;
    }
  }

  const std::string file = fx_source(asked);
  const bool isTgpu = tgpu_is(file);
  if (!isf_is(file) && !isTgpu) {
    if (!file.empty()) {
      std::lock_guard<std::mutex> hold(isf_lock);
      seen_file[asked] = {gen, file};
    }
    return file;
  }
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
      "angle|" + file + "|" +
      std::to_string((long long)when.time_since_epoch().count()) + "|" +
      std::to_string(size) + vsStamp;

  static std::map<std::string, std::string> validated;
  {
    std::lock_guard<std::mutex> hold(isf_lock);
    if (auto m = validated.find(key); m != validated.end()) {
      seen_file[asked] = {gen, m->second};
      return m->second;
    }
  }

  auto finish = [&](const std::string& result) -> std::string {
    seen_file[asked] = {gen, result};
    return validated[key] = result;
  };

  if (isTgpu) {
    const uint64_t hash = fnv1a64(key);
    const std::filesystem::path dir = cache_folder("isf");
    char name[40];
    std::snprintf(name, sizeof name, "%016llx.wgsl", (unsigned long long)hash);
    const std::string out = (dir / name).generic_string();
    std::error_code e;
    if (std::filesystem::exists(out, e)) {
      std::lock_guard<std::mutex> hold(isf_lock);
      return finish(isf_built(file, out));
    }
    std::string why;
    const std::string wgsl = tgpu_compile_wgsl(file, why);
    if (wgsl.empty()) {
      std::fprintf(stderr, "the TypeGPU effect %s is not taken: %s\n",
                   file.c_str(), why.substr(0, 600).c_str());
      std::lock_guard<std::mutex> hold(isf_lock);
      return finish(isf_fallback(file, why));
    }
    static std::atomic<uint64_t> partSeq{0};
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
        std::lock_guard<std::mutex> hold(isf_lock);
        return isf_fallback(file, "could not write shader cache");
      }
    }
    std::filesystem::rename(part, out, ec);
    if (ec) {
      std::filesystem::remove(part, ec);
      if (!std::filesystem::exists(out, ec)) {
        std::lock_guard<std::mutex> hold(isf_lock);
        return isf_fallback(file, "could not write shader cache");
      }
    }
    std::lock_guard<std::mutex> hold(isf_lock);
    return finish(isf_built(file, out));
  }

  // Native Google ANGLE validation: zero WGSL translation, zero disk cache.
  const std::string raw = read_text(file);
  const std::string rawVs =
      std::filesystem::exists(vsPath, vsErr) ? read_text(vsPath) : std::string();
  AnglePreparedGlsl prep;
  std::string why;
  if (!angle_prepare_glsl(raw, prep, &why, rawVs)) {
    std::lock_guard<std::mutex> hold(isf_lock);
    return finish(isf_fallback(file, why));
  }
  if (AngleHost* angle = validator_angle()) {
    const char* vsPtr =
        prep.vertex_source.empty() ? nullptr : prep.vertex_source.c_str();
    if (!angle->compile_program(vsPtr, prep.source.c_str(), &why)) {
      std::fprintf(stderr, "the GLSL/ISF effect %s is not taken: %s\n",
                   file.c_str(), why.substr(0, 600).c_str());
      std::lock_guard<std::mutex> hold(isf_lock);
      return finish(isf_fallback(file, why));
    }
  }
  std::lock_guard<std::mutex> hold(isf_lock);
  return finish(isf_built(file, file));
}

}  // namespace motolii
