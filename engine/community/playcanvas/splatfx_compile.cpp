// Compiles Filament .mat sources (PlayCanvas splat effects and custom .mat files) via matp + filamat.
#include "community/playcanvas/splatfx.h"

#include <filamat/MaterialBuilder.h>
#include <filament-matp/MaterialParser.h>

#include <cstdint>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <system_error>
#include <vector>

#include "base/cache_folder.h"
#include "base/file_read.h"
#include "base/hash.h"
#include "community/glsl/glsl_frontend.h"

namespace motolii {
namespace {

struct SplatConfig : matp::Config {
  SplatConfig() {
    mTargetApi = TargetApi::WEBGPU | TargetApi::METAL;
    mPlatform = Platform::DESKTOP;
  }
  Output* getOutput() const noexcept override { return nullptr; }
  Input* getInput() const noexcept override { return nullptr; }
  std::string toString() const noexcept override { return "splat effect"; }
  std::string toPIISafeString() const noexcept override {
    return "splat effect";
  }
};

std::vector<uint8_t> compile_filamat_cached(const std::string& text,
                                            const std::filesystem::path& dir,
                                            const std::filesystem::path& cached,
                                            utils::JobSystem& jobs,
                                            const std::string& parsePrefix,
                                            const std::string& buildErr,
                                            std::string& why) {
  static std::mutex one;
  std::lock_guard<std::mutex> hold(one);
  static bool ready = (filamat::MaterialBuilder::init(), true);
  (void)ready;
  SplatConfig config;
  matp::MaterialParser parser;
  filamat::MaterialBuilder builder;
  ssize_t size = (ssize_t)text.size();
  std::unique_ptr<const char[]> buffer(new char[text.size()]);
  std::memcpy(const_cast<char*>(buffer.get()), text.data(), text.size());
  if (const utils::Status s = parser.parse(builder, config, size, buffer);
      !s.isOk())
    return why = parsePrefix + std::string(s.getMessage()),
           std::vector<uint8_t>{};
  const filamat::Package package = builder.build(jobs);
  if (!package.isValid()) return why = buildErr, std::vector<uint8_t>{};
  std::vector<uint8_t> bytes(
      (const uint8_t*)package.getData(),
      (const uint8_t*)package.getData() + package.getSize());
  std::error_code e;
  std::filesystem::create_directories(dir, e);
  const std::filesystem::path tmp = cached.string() + ".tmp";
  {
    std::ofstream f(tmp, std::ios::binary | std::ios::trunc);
    f.write((const char*)bytes.data(), (std::streamsize)bytes.size());
    f.flush();
    if (f.good()) std::filesystem::rename(tmp, cached, e);
    if (e) std::filesystem::remove(tmp, e);
  }
  return bytes;
}

std::string filament_param_type(const std::string& glslType) {
  if (glslType == "vec2") return "float2";
  if (glslType == "vec3") return "float3";
  if (glslType == "vec4") return "float4";
  if (glslType == "ivec2") return "int2";
  if (glslType == "ivec3") return "int3";
  if (glslType == "ivec4") return "int4";
  if (glslType == "uvec2") return "uint2";
  if (glslType == "uvec3") return "uint3";
  if (glslType == "uvec4") return "uint4";
  if (glslType == "bvec2") return "bool2";
  if (glslType == "bvec3") return "bool3";
  if (glslType == "bvec4") return "bool4";
  return glslType;
}

}  // namespace

std::vector<uint8_t> splat_effect_look(const std::string& mat,
                                       const std::string& glsl,
                                       utils::JobSystem& jobs,
                                       std::string& why) {
  const uint64_t hash = fnv1a64("splatfx 2\x01" + mat + "\x01" + glsl);
  const std::filesystem::path dir = cache_folder("splatfx");
  char name[40];
  std::snprintf(name, sizeof name, "%016llx.filamat", (unsigned long long)hash);
  const std::filesystem::path cached = dir / name;
  if (std::error_code wrong; std::filesystem::exists(cached, wrong))
    return read_bytes(cached);
  static const std::string kSplatBuiltins =
      "void gsplatMakeSpherical(inout vec3 scale, float size);\n"
      "float gsplatGetSizeFromScale(vec3 scale);\n";
  GlslReflection refl;
  if (!glsl_reflect(glsl, kSplatBuiltins, refl, why)) return {};
  std::string params;
  std::map<std::string, std::string> renames;
  for (const auto& u : refl.uniforms) {
    std::string type = filament_param_type(u.type);
    if (u.arraySize > 1) type += "[" + std::to_string(u.arraySize) + "]";
    params += "        { type : " + type + ", name : " + u.name + " },\n";
    renames[u.name] = "materialParams." + u.name;
  }
  const std::string stripped = glsl_strip_uniform_decls(refl.preprocessed);
  const std::string code = glsl_rename_idents(stripped, renames);
  std::string text = mat;
  const size_t list = text.find("parameters : [");
  const size_t at = text.find("//@effect");
  if (list == std::string::npos || at == std::string::npos)
    return why = "points.mat has no place for an effect",
           std::vector<uint8_t>{};
  text.insert(at, "#define SPLAT_EFFECT\n" + code + "\n");
  text.insert(list + 14, "\n" + params);
  return compile_filamat_cached(
      text, dir, cached, jobs, "the effect's look: ",
      "the effect's look could not be built (its GLSL as Filament takes it)",
      why);
}

std::vector<uint8_t> custom_material_compile(const std::string& matFile,
                                             utils::JobSystem& jobs,
                                             std::string& why) {
  const std::string text = read_text(matFile);
  if (text.empty()) {
    why = "custom material not found or empty: " + matFile;
    return {};
  }
  const uint64_t hash = fnv1a64(text);
  const std::filesystem::path dir = cache_folder("materials");
  char name[40];
  std::snprintf(name, sizeof name, "%016llx.filamat", (unsigned long long)hash);
  const std::filesystem::path cached = dir / name;
  if (std::error_code wrong; std::filesystem::exists(cached, wrong))
    return read_bytes(cached);
  return compile_filamat_cached(
      text, dir, cached, jobs, "custom .mat parse error: ",
      "custom .mat build failed: " + matFile, why);
}

}  // namespace motolii
