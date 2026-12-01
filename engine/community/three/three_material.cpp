// Compiles three.js ShaderMaterial GLSL into a Filament material source
// through ANGLE's own preprocessor, normalization, name mangling and
// reflection.
#include "community/three/three_material.h"

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdio>
#include <map>
#include <set>
#include <sstream>
#include <string>
#include <utility>
#include <vector>

#include "angle_gl.h"
#include "base/file_read.h"
#include "base/json.h"
#include "community/glsl/angle_translate.h"
#include "shelf/shelf_folders.h"

namespace motolii {
namespace {

// The GLSL pieces three.js concatenates for #include <name>, copied unmodified
// from the MIT-licensed r186 sources into third_party/js/three.
const std::map<std::string, std::string>& three_chunks() {
  static const std::map<std::string, std::string> chunks = [] {
    std::map<std::string, std::string> out;
    rapidjson::Document d;
    const std::string text =
        read_text(doc_engine("third_party/js/three/shader_chunks.json"));
    if (text.empty() || d.Parse(text.c_str()).HasParseError() ||
        !d.HasMember("chunks") || !d["chunks"].IsObject())
      return out;
    for (const auto& one : d["chunks"].GetObject())
      if (one.value.IsString())
        out[one.name.GetString()] = one.value.GetString();
    return out;
  }();
  return chunks;
}

bool expand_three_includes(const std::string& source, int depth,
                           std::string& out, std::string& why) {
  if (depth > 16) {
    why = "three.js shader chunks include each other too deeply";
    return false;
  }
  std::istringstream lines(source);
  std::string line;
  out.clear();
  while (std::getline(lines, line)) {
    if (!line.empty() && line.back() == '\r') line.pop_back();
    const size_t at = line.find_first_not_of(" \t");
    if (at != std::string::npos && line.compare(at, 8, "#include") == 0) {
      size_t word = at + 8;
      while (word < line.size() && std::isspace((unsigned char)line[word]))
        ++word;
      if (word < line.size() && line[word] == '<') {
        const size_t end = line.find('>', word + 1);
        if (end != std::string::npos) {
          const std::string name = line.substr(word + 1, end - word - 1);
          const auto found = three_chunks().find(name);
          if (found == three_chunks().end()) {
            why = "three.js shader chunk is unknown: " + name;
            return false;
          }
          std::string nested;
          if (!expand_three_includes(found->second, depth + 1, nested, why))
            return false;
          out += nested;
          if (out.empty() || out.back() != '\n') out += '\n';
          continue;
        }
      }
    }
    out += line;
    out += '\n';
  }
  return true;
}

struct VersionedShader {
  std::string version;
  std::string body;
};

VersionedShader split_version(const std::string& source) {
  VersionedShader out;
  std::istringstream lines(source);
  std::string line;
  bool first = true;
  bool tookVersion = false;
  while (std::getline(lines, line)) {
    if (!line.empty() && line.back() == '\r') line.pop_back();
    if (first) {
      const size_t at = line.find_first_not_of(" \t");
      if (at == std::string::npos) continue;
      first = false;
      if (line.compare(at, 8, "#version") == 0) {
        out.version = line.substr(at);
        tookVersion = true;
        continue;
      }
    }
    out.body += line;
    out.body += '\n';
  }
  if (!tookVersion) out.body = source;
  return out;
}

bool webgl2_version(const VersionedShader& shader) {
  return shader.version.find("300") != std::string::npos &&
         shader.version.find("es") != std::string::npos;
}

std::string define_number(double v) {
  if (v == std::floor(v) && std::fabs(v) < 9007199254740992.0)
    return std::to_string((long long)v);
  char out[64];
  std::snprintf(out, sizeof out, "%.15g", v);
  return out;
}

std::string number_text(double v) {
  char out[64];
  std::snprintf(out, sizeof out, "%.12g", v);
  return out;
}

bool macro_name(const std::string& name) {
  if (name.empty() || !(std::isalpha((unsigned char)name[0]) || name[0] == '_'))
    return false;
  for (const char c : name)
    if (!std::isalnum((unsigned char)c) && c != '_') return false;
  return true;
}

bool append_defines(const std::string& json, std::string& out,
                    std::string& why) {
  if (json.empty() || json == "{}") return true;
  rapidjson::Document d;
  if (d.Parse(json.c_str()).HasParseError() || !d.IsObject()) {
    why = "definesJson is not a JSON object";
    return false;
  }
  for (const auto& one : d.GetObject()) {
    const std::string name = one.name.GetString();
    if (!macro_name(name)) {
      why = "define is not a GLSL macro name: " + name;
      return false;
    }
    std::string text;
    if (one.value.IsString())
      text = one.value.GetString();
    else if (one.value.IsNumber())
      text = define_number(one.value.GetDouble());
    else if (one.value.IsBool())
      text = one.value.GetBool() ? "1" : "0";
    else if (!one.value.IsNull()) {
      why = "define is not a string, number or boolean: " + name;
      return false;
    }
    out += "#define " + name + (text.empty() ? "" : " " + text) + "\n";
  }
  return true;
}

std::string vertex_builtins(bool webgl2) {
  const std::string in = webgl2 ? "in" : "attribute";
  return "uniform mat4 modelMatrix;\n"
         "uniform mat4 modelViewMatrix;\n"
         "uniform mat4 projectionMatrix;\n"
         "uniform mat4 viewMatrix;\n"
         "uniform mat3 normalMatrix;\n"
         "uniform vec3 cameraPosition;\n" +
         in + " vec3 position;\n" + in + " vec3 normal;\n" + in +
         " vec2 uv;\n" + in + " vec2 uv1;\n" + in + " vec2 uv2;\n" + in +
         " vec2 uv3;\n" + in + " vec4 color;\n";
}

std::string fragment_builtins() {
  return "uniform mat4 viewMatrix;\n"
         "uniform vec3 cameraPosition;\n";
}

std::string helper_definition(const std::string& name) {
  if (name == "linearToOutputTexel")
    return "vec4 linearToOutputTexel(vec4 value) {\n"
           "  vec3 corrected = pow(max(value.rgb, vec3(0.0)), vec3(0.41666)) * "
           "1.055 - vec3(0.055);\n"
           "  return vec4(mix(value.rgb * 12.92, corrected, "
           "step(vec3(0.0031308), value.rgb)), value.a);\n"
           "}\n";
  if (name == "luminance")
    return "float luminance(vec3 rgb) { return dot(vec3(0.2126, 0.7152, "
           "0.0722), rgb); }\n";
  if (name == "toneMapping")
    return "vec3 toneMapping(vec3 color) { return color; }\n";
  return "";
}

struct PreparedShader {
  VersionedShader versioned;
  bool webgl2 = false;
  std::string defines;
};

PreparedShader prepare_shader(const std::string& source,
                              const std::string& defines) {
  PreparedShader out;
  out.versioned = split_version(source);
  out.webgl2 = webgl2_version(out.versioned);
  out.defines = defines;
  return out;
}

std::string shader_source(const PreparedShader& prepared, AngleStage stage,
                          bool isRaw, const std::string& helpers,
                          bool legacyOut) {
  std::string out;
  if (prepared.webgl2) out += prepared.versioned.version + "\n";
  out += "precision highp float;\nprecision highp int;\n" + prepared.defines;
  if (!isRaw) {
    out += stage == AngleStage::Vertex ? vertex_builtins(prepared.webgl2)
                                       : fragment_builtins();
  }
  if (prepared.webgl2) {
    if (stage == AngleStage::Vertex)
      out += "#define attribute in\n#define varying out\n";
    else
      out += "#define varying in\n";
    out +=
        "#define gl_FragDepthEXT gl_FragDepth\n"
        "#define texture2D texture\n"
        "#define textureCube texture\n"
        "#define texture2DProj textureProj\n"
        "#define texture2DLodEXT textureLod\n"
        "#define texture2DProjLodEXT textureProjLod\n"
        "#define textureCubeLodEXT textureLod\n"
        "#define texture2DGradEXT textureGrad\n"
        "#define texture2DProjGradEXT textureProjGrad\n"
        "#define textureCubeGradEXT textureGrad\n";
    if (stage == AngleStage::Fragment && legacyOut)
      out +=
          "layout(location = 0) out highp vec4 pc_fragColor;\n"
          "#define gl_FragColor pc_fragColor\n";
  }
  out += helpers;
  out += prepared.versioned.body;
  return out;
}

bool translate_vertex(const PreparedShader& prepared, bool isRaw,
                      AngleGlslTranslation& out, std::string& why) {
  const AngleSpec spec =
      prepared.webgl2 ? AngleSpec::WebGL2 : AngleSpec::WebGL1;
  return angle_translate_glsl(
      shader_source(prepared, AngleStage::Vertex, isRaw, "", false),
      AngleStage::Vertex, spec, out, why);
}

// WebGLProgram.js prepends output helpers after the user's shader text is
// known. Compile without them first so a shader's own definition always wins.
bool translate_fragment(const PreparedShader& prepared, bool isRaw,
                        AngleGlslTranslation& out, std::string& why) {
  static const char* const helperNames[] = {"linearToOutputTexel", "luminance",
                                            "toneMapping"};
  const AngleSpec spec =
      prepared.webgl2 ? AngleSpec::WebGL2 : AngleSpec::WebGL1;
  std::set<std::string> helpers;
  bool legacyOut = false;
  bool compiled = false;
  std::string compileWhy;
  for (int attempt = 0; attempt < 5 && !compiled; ++attempt) {
    std::string helperSource;
    for (const std::string& name : helpers)
      helperSource += helper_definition(name);
    compileWhy.clear();
    compiled =
        angle_translate_glsl(shader_source(prepared, AngleStage::Fragment,
                                           isRaw, helperSource, legacyOut),
                             AngleStage::Fragment, spec, out, compileWhy);
    if (compiled) break;
    bool added = false;
    for (const char* name : helperNames) {
      if (!helpers.count(name) && compileWhy.find(name) != std::string::npos) {
        helpers.insert(name);
        added = true;
      }
    }
    if (prepared.webgl2 && !legacyOut &&
        compileWhy.find("gl_FragColor") != std::string::npos) {
      legacyOut = true;
      added = true;
    }
    if (!added) break;
  }
  why = compileWhy;
  return compiled;
}

bool interface_word(const std::string& word) {
  return word == "uniform" || word == "in" || word == "out" ||
         word == "attribute" || word == "varying";
}

bool storage_declaration_line(const std::string& line) {
  const size_t at = line.find_first_not_of(" \t\r");
  if (at == std::string::npos) return false;
  const std::string trimmed = line.substr(at);
  if (trimmed.rfind("#version", 0) == 0 ||
      trimmed.rfind("#extension", 0) == 0 || trimmed.rfind("precision", 0) == 0)
    return true;
  if (trimmed.back() != ';') return false;
  std::istringstream words(trimmed);
  std::string first;
  words >> first;
  if (interface_word(first)) return true;
  if (first == "flat" || first == "smooth" || first == "centroid" ||
      first == "invariant") {
    words >> first;
    return first == "in" || first == "out";
  }
  if (first.rfind("layout(", 0) == 0) {
    const size_t close = trimmed.find(')');
    if (close != std::string::npos) {
      std::istringstream rest(trimmed.substr(close + 1));
      rest >> first;
      return first == "in" || first == "out";
    }
  }
  return false;
}

// ANGLE emits every interface declaration as one top-level line. Removing those
// lines leaves user structs, globals and functions untouched.
std::string angle_body(const std::string& glsl) {
  std::istringstream lines(glsl);
  std::string out;
  for (std::string line; std::getline(lines, line);)
    if (!storage_declaration_line(line)) out += line + "\n";
  return out;
}

void define(const std::string& name, const std::string& value,
            std::string& says, std::string& done) {
  says += "#define " + name + " " + value + "\n";
  done += "#undef " + name + "\n";
}

struct BuiltinUniform {
  uint32_t type;
  const char* expression;
};

const BuiltinUniform* builtin_uniform(const std::string& name) {
  static const std::map<std::string, BuiltinUniform> kBuiltins = {
      {"modelMatrix", {GL_FLOAT_MAT4, "getWorldFromModelMatrix()"}},
      {"modelViewMatrix",
       {GL_FLOAT_MAT4,
        "(getViewFromWorldMatrix() * getWorldFromModelMatrix())"}},
      {"projectionMatrix", {GL_FLOAT_MAT4, "getClipFromViewMatrix()"}},
      {"viewMatrix", {GL_FLOAT_MAT4, "getViewFromWorldMatrix()"}},
      {"normalMatrix",
       {GL_FLOAT_MAT3,
        "(mat3(getViewFromWorldMatrix()) * getWorldFromModelNormalMatrix())"}},
      {"cameraPosition", {GL_FLOAT_VEC3, "getWorldCameraPosition()"}},
  };
  const auto it = kBuiltins.find(name);
  return it == kBuiltins.end() ? nullptr : &it->second;
}

struct UniformInfo {
  std::string name;
  std::string mappedName;
  uint32_t type = 0;
};

bool scalar_uniform(uint32_t type) {
  return type == GL_FLOAT || type == GL_INT || type == GL_UNSIGNED_INT ||
         type == GL_BOOL;
}

int float_vector_width(uint32_t type) {
  if (type == GL_FLOAT_VEC2) return 2;
  if (type == GL_FLOAT_VEC3) return 3;
  if (type == GL_FLOAT_VEC4) return 4;
  return 0;
}

const UniformInfo* find_uniform(const std::vector<UniformInfo>& uniforms,
                                const std::string& name) {
  for (const UniformInfo& u : uniforms)
    if (u.name == name) return &u;
  return nullptr;
}

bool collect_uniform(const AngleVariable& var,
                     std::vector<UniformInfo>& uniforms, std::string& why) {
  if (!var.active) return true;
  if (const BuiltinUniform* builtin = builtin_uniform(var.name)) {
    if (var.type != builtin->type) {
      why = "three.js built-in uniform has the wrong type: " + var.name;
      return false;
    }
    return true;
  }
  if (!var.arraySizes.empty()) {
    why = "a uniform array cannot be driven by a custom .mat parameter: " +
          var.name;
    return false;
  }
  if (var.opaque) {
    why = "texture uniforms are not bound by Motolii's custom .mat host: " +
          var.name;
    return false;
  }
  if (!scalar_uniform(var.type) && !float_vector_width(var.type)) {
    why =
        "a uniform of a kind a custom .mat parameter cannot carry: " + var.name;
    return false;
  }
  if (const UniformInfo* old = find_uniform(uniforms, var.name)) {
    if (old->type != var.type) {
      why = "uniform type mismatch between shader stages: " + var.name;
      return false;
    }
    return true;
  }
  uniforms.push_back(UniformInfo{var.name, var.mappedName, var.type});
  return true;
}

std::string uniform_expression(const UniformInfo& u) {
  if (u.type == GL_FLOAT) return "materialParams." + u.name;
  if (u.type == GL_INT) return "int(materialParams." + u.name + ")";
  if (u.type == GL_UNSIGNED_INT) return "uint(materialParams." + u.name + ")";
  if (u.type == GL_BOOL) return "(materialParams." + u.name + " > 0.5)";
  const int width = float_vector_width(u.type);
  const char* type = angle_glsl_type_name(u.type);
  std::string out = std::string(type ? type : "vec4") + "(";
  static const char* const xyzw = "xyzw";
  for (int i = 0; i < width; ++i) {
    if (i) out += ", ";
    out += "materialParams." + u.name + "_" + xyzw[i];
  }
  return out + ")";
}

void define_uniforms(const AngleReflection& reflection,
                     const std::vector<UniformInfo>& uniforms,
                     std::string& says, std::string& done) {
  for (const AngleVariable& u : reflection.uniforms) {
    if (!u.active || u.mappedName.empty()) continue;
    if (const BuiltinUniform* builtin = builtin_uniform(u.name)) {
      define(u.mappedName, builtin->expression, says, done);
      continue;
    }
    if (const UniformInfo* info = find_uniform(uniforms, u.name))
      define(u.mappedName, uniform_expression(*info), says, done);
  }
}

const rapidjson::Value* uniform_value(const rapidjson::Value& uniforms,
                                      const std::string& n) {
  if (!uniforms.IsObject() || !uniforms.HasMember(n.c_str())) return nullptr;
  const rapidjson::Value* v = &uniforms[n.c_str()];
  if (v->IsObject() && v->HasMember("value") && !v->HasMember("x") &&
      !v->HasMember("r"))
    v = &(*v)["value"];
  return v;
}

double uniform_component(const rapidjson::Value& uniforms, const std::string& n,
                         int component) {
  static const char* const xyzw = "xyzw";
  static const char* const rgba = "rgba";
  const rapidjson::Value* v = uniform_value(uniforms, n);
  if (!v) return 0;
  if (v->IsNumber()) return component == 0 ? v->GetDouble() : 0;
  if (v->IsBool()) return component == 0 ? (double)v->GetBool() : 0;
  if (v->IsArray()) {
    if (component < (int)v->Size() &&
        (*v)[(rapidjson::SizeType)component].IsNumber())
      return (*v)[(rapidjson::SizeType)component].GetDouble();
    return 0;
  }
  if (v->IsObject()) {
    const char* fields = xyzw;
    if (!v->HasMember("x") && v->HasMember("r")) fields = rgba;
    const char key[2] = {fields[component], 0};
    if (v->HasMember(key) && (*v)[key].IsNumber()) return (*v)[key].GetDouble();
  }
  return 0;
}

bool colour_value(const rapidjson::Value& uniforms, const std::string& n) {
  const rapidjson::Value* v = uniform_value(uniforms, n);
  return v && v->IsObject() && v->HasMember("r");
}

std::string clean_label(std::string label) {
  if (label.empty()) return label;
  std::replace(label.begin(), label.end(), ',', ' ');
  std::replace(label.begin(), label.end(), '\n', ' ');
  std::replace(label.begin(), label.end(), '\r', ' ');
  return label;
}

std::string track_line(const std::string& name, const std::string& label,
                       double low, double high, double usual, double step) {
  return "// --track@" + name + ":" + clean_label(label) + "," +
         number_text(low) + "," + number_text(high) + "," + number_text(usual) +
         "," + number_text(step) + "\n";
}

void scalar_range(double v, double& low, double& high) {
  low = v < 0 ? 4 * v : 0;
  high = std::max(1.0, 4 * std::fabs(v));
}

struct ParameterOut {
  std::string declarations;
  std::string tracks;
  std::set<std::string> names;
};

bool add_parameter(ParameterOut& out, const std::string& name,
                   const std::string& label, double low, double high,
                   double usual, double step, bool tracked, std::string& why) {
  if (!out.names.insert(name).second) {
    why = "two custom .mat parameters have the same name: " + name;
    return false;
  }
  if (!out.declarations.empty()) out.declarations += ",\n";
  out.declarations += "        { type : float, name : " + name + " }";
  if (tracked) out.tracks += track_line(name, label, low, high, usual, step);
  return true;
}

bool append_uniform_parameters(const std::vector<UniformInfo>& uniforms,
                               const rapidjson::Value& initial,
                               ParameterOut& out, std::string& why) {
  static const char* const xyzw = "xyzw";
  static const char* const rgba = "rgba";
  for (const UniformInfo& u : uniforms) {
    const bool automaticTime = u.name == "time";
    if (scalar_uniform(u.type)) {
      const double v = uniform_component(initial, u.name, 0);
      double low = 0, high = 1;
      if (u.type == GL_BOOL) {
        low = 0, high = 1;
      } else {
        scalar_range(v, low, high);
      }
      const double step = u.type == GL_FLOAT ? 0.001 : 1.0;
      if (!add_parameter(out, u.name, u.name, low, high, v, step,
                         !automaticTime, why))
        return false;
      continue;
    }
    const int width = float_vector_width(u.type);
    const bool colour = colour_value(initial, u.name);
    for (int i = 0; i < width; ++i) {
      const double v = uniform_component(initial, u.name, i);
      double low, high;
      if (colour) {
        low = 0, high = 1;
      } else {
        scalar_range(v, low, high);
      }
      const std::string parameter = u.name + "_" + xyzw[i];
      const std::string label =
          u.name + " " +
          (colour ? std::string(1, rgba[i]) : std::string(1, xyzw[i]));
      if (!add_parameter(out, parameter, label, low, high, v, 0.001, true, why))
        return false;
    }
  }
  return true;
}

struct AttributeUse {
  bool position = false;
  bool normal = false;
  bool uv = false;
  bool uv1 = false;
  bool color = false;
};

struct BuiltinAttribute {
  uint32_t type;
  const char* temporary;
  bool supported;
};

const BuiltinAttribute* builtin_attribute(const std::string& name) {
  static const std::map<std::string, BuiltinAttribute> kAttributes = {
      {"position", {GL_FLOAT_VEC3, "t3_position", true}},
      {"normal", {GL_FLOAT_VEC3, "t3_normal", true}},
      {"uv", {GL_FLOAT_VEC2, "t3_uv", true}},
      {"uv1", {GL_FLOAT_VEC2, "t3_uv1", true}},
      {"uv2", {GL_FLOAT_VEC2, "t3_uv2", false}},
      {"uv3", {GL_FLOAT_VEC2, "t3_uv3", false}},
      {"color", {GL_FLOAT_VEC4, "t3_color", true}},
  };
  const auto it = kAttributes.find(name);
  return it == kAttributes.end() ? nullptr : &it->second;
}

bool collect_attributes(const AngleReflection& reflection, AttributeUse& use,
                        std::string& why) {
  for (const AngleVariable& attr : reflection.attributes) {
    if (!attr.active) continue;
    const BuiltinAttribute* builtin = builtin_attribute(attr.name);
    if (!builtin) {
      why = "mesh attribute is not one of three.js's built-ins: " + attr.name;
      return false;
    }
    if (attr.type != builtin->type) {
      why = "three.js built-in attribute has the wrong type: " + attr.name;
      return false;
    }
    if (!builtin->supported) {
      why = "Filament exposes uv0 and uv1, not three.js mesh attribute " +
            attr.name;
      return false;
    }
    if (attr.name == "position")
      use.position = true;
    else if (attr.name == "normal")
      use.normal = true;
    else if (attr.name == "uv")
      use.uv = true;
    else if (attr.name == "uv1")
      use.uv1 = true;
    else if (attr.name == "color")
      use.color = true;
  }
  return true;
}

void define_attributes(const AngleReflection& reflection, std::string& says,
                       std::string& done) {
  for (const AngleVariable& attr : reflection.attributes) {
    if (!attr.active || attr.mappedName.empty()) continue;
    if (const BuiltinAttribute* builtin = builtin_attribute(attr.name))
      if (builtin->supported)
        define(attr.mappedName, builtin->temporary, says, done);
  }
}

struct Varying {
  std::string name;
  std::string type;
  std::string vertexMapped;
  std::string fragmentMapped;
};

const char* swizzle_for_type(const std::string& type) {
  if (type == "float") return "x";
  if (type == "vec2") return "xy";
  if (type == "vec3") return "xyz";
  return "xyzw";
}

std::string pad_to_vec4(const std::string& name, const std::string& type) {
  if (type == "float") return "vec4(" + name + ", 0.0, 0.0, 0.0)";
  if (type == "vec2") return "vec4(" + name + ", 0.0, 0.0)";
  if (type == "vec3") return "vec4(" + name + ", 0.0)";
  return name;
}

bool varying_type_ok(const std::string& type) {
  return type == "float" || type == "vec2" || type == "vec3" || type == "vec4";
}

bool add_varying(const AngleVariable& var, bool vertex,
                 std::vector<Varying>& varyings,
                 std::map<std::string, size_t>& indices, std::string& why) {
  if (var.builtIn || var.name.rfind("gl_", 0) == 0) return true;
  const char* type = angle_glsl_type_name(var.type);
  if (!type || !varying_type_ok(type) || !var.arraySizes.empty()) {
    why = "unsupported varying " + var.name;
    return false;
  }
  auto [it, inserted] = indices.try_emplace(var.name, varyings.size());
  if (inserted) varyings.push_back(Varying{var.name, type, "", ""});
  Varying& varying = varyings[it->second];
  if (varying.type != type) {
    why = "varying type mismatch: " + var.name;
    return false;
  }
  (vertex ? varying.vertexMapped : varying.fragmentMapped) = var.mappedName;
  return true;
}

bool collect_varyings(const AngleGlslTranslation& vert,
                      const AngleGlslTranslation& frag,
                      std::vector<Varying>& varyings, std::string& why) {
  std::map<std::string, size_t> indices;
  for (const AngleVariable& var : frag.reflection.inputVaryings)
    if (!add_varying(var, false, varyings, indices, why)) return false;
  for (const AngleVariable& var : vert.reflection.outputVaryings)
    if (!add_varying(var, true, varyings, indices, why)) return false;
  if (varyings.size() > 4) {
    why = "Filament custom variables carry at most four varyings";
    return false;
  }
  return true;
}

bool fragment_output(const AngleGlslTranslation& frag, AngleVariable& output) {
  bool found = false;
  for (const AngleVariable& var : frag.reflection.outputVariables) {
    if (var.builtIn && var.name != "gl_FragColor" && var.name != "gl_FragData")
      continue;
    if (found) return false;
    output = var;
    found = true;
  }
  return true;
}

int array_count(const AngleVariable& var) {
  int count = 1;
  for (const uint32_t n : var.arraySizes) count *= (int)n;
  return count;
}

std::string material_name(const std::string& name) {
  std::string out;
  for (const char c : name)
    out += std::isalnum((unsigned char)c) || c == '_' ? c : '_';
  if (out.empty() || std::isdigit((unsigned char)out[0]))
    out = "ThreeShader" + out;
  return out.empty() ? "ThreeShader" : out;
}

}  // namespace

bool three_build_filament_material(const ThreeMaterialSpec& spec,
                                   std::string& matText, std::string& why) {
  matText.clear();
  why.clear();

  std::string defines;
  if (!append_defines(spec.definesJson, defines, why)) return false;

  rapidjson::Document initialDoc;
  if (spec.uniformsJson.empty() || spec.uniformsJson == "{}") {
    initialDoc.SetObject();
  } else if (initialDoc.Parse(spec.uniformsJson.c_str()).HasParseError() ||
             !initialDoc.IsObject()) {
    why = "uniformsJson is not a JSON object";
    return false;
  }
  const rapidjson::Value& initial = initialDoc;

  std::string vertExpanded, fragExpanded;
  if (!expand_three_includes(spec.vertSrc, 0, vertExpanded, why)) return false;
  if (!expand_three_includes(spec.fragSrc, 0, fragExpanded, why)) return false;

  const PreparedShader vertPrepared = prepare_shader(vertExpanded, defines);
  const PreparedShader fragPrepared = prepare_shader(fragExpanded, defines);
  if (vertPrepared.webgl2 != fragPrepared.webgl2) {
    why = "vertex and fragment shaders use different GLSL versions";
    return false;
  }

  AngleGlslTranslation vert, frag;
  if (!translate_vertex(vertPrepared, spec.isRaw, vert, why)) {
    why = "three.js vertex shader: " + why;
    return false;
  }
  if (!translate_fragment(fragPrepared, spec.isRaw, frag, why)) {
    why = "three.js fragment shader: " + why;
    return false;
  }

  std::vector<UniformInfo> uniforms;
  for (const AngleVariable& u : vert.reflection.uniforms)
    if (!collect_uniform(u, uniforms, why)) return false;
  for (const AngleVariable& u : frag.reflection.uniforms)
    if (!collect_uniform(u, uniforms, why)) return false;

  AttributeUse attributes;
  if (!collect_attributes(vert.reflection, attributes, why)) return false;

  std::vector<Varying> varyings;
  if (!collect_varyings(vert, frag, varyings, why)) return false;

  AngleVariable output;
  if (!fragment_output(frag, output)) {
    why =
        "three.js fragment shader: multiple fragment outputs are not supported";
    return false;
  }
  if (!output.name.empty() && output.type != GL_FLOAT_VEC4) {
    why = "three.js fragment shader: fragment output is not vec4";
    return false;
  }
  const bool usesFragData = output.name == "gl_FragData";

  std::string vertSays, vertDone, fragSays, fragDone;
  define_uniforms(vert.reflection, uniforms, vertSays, vertDone);
  define_uniforms(frag.reflection, uniforms, fragSays, fragDone);
  define("gl_Position", "t3_position_clip", vertSays, vertDone);
  define("gl_PointSize", "t3_point_size", vertSays, vertDone);
  define("main", "t3_user_main", vertSays, vertDone);
  define("main", "t3_user_main", fragSays, fragDone);
  if (output.name == "gl_FragColor")
    define("webgl_FragColor", "t3_out", fragSays, fragDone);
  else if (usesFragData)
    define("webgl_FragData", "t3_fragData", fragSays, fragDone);
  else if (!output.mappedName.empty())
    define(output.mappedName, "t3_out", fragSays, fragDone);
  define_attributes(vert.reflection, vertSays, vertDone);

  std::string vertGlobals =
      "vec4 t3_position_clip = vec4(0.0); float t3_point_size;\n";
  if (attributes.position) vertGlobals += "vec3 t3_position;\n";
  if (attributes.normal) vertGlobals += "vec3 t3_normal;\n";
  if (attributes.uv) vertGlobals += "vec2 t3_uv;\n";
  if (attributes.uv1) vertGlobals += "vec2 t3_uv1;\n";
  if (attributes.color) vertGlobals += "vec4 t3_color;\n";
  for (const Varying& varying : varyings) {
    vertGlobals += varying.type + " t3_var_" + varying.name + ";\n";
    if (!varying.vertexMapped.empty())
      define(varying.vertexMapped, "t3_var_" + varying.name, vertSays,
             vertDone);
    if (!varying.fragmentMapped.empty())
      define(varying.fragmentMapped,
             "variable_" + varying.name + "." + swizzle_for_type(varying.type),
             fragSays, fragDone);
  }
  vertSays += vertGlobals;

  ParameterOut parameters;
  if (!append_uniform_parameters(uniforms, initial, parameters, why))
    return false;

  std::string varsList;
  for (size_t i = 0; i < varyings.size(); ++i) {
    if (i) varsList += ", ";
    varsList += varyings[i].name;
  }

  std::string vertexInit;
  if (attributes.position)
    vertexInit += "        t3_position = getPosition().xyz;\n";
  if (attributes.normal)
    vertexInit += "        toTangentFrame(mesh_tangents, t3_normal);\n";
  if (attributes.uv)
    vertexInit += "        t3_uv = vec2(mesh_uv0.x, 1.0 - mesh_uv0.y);\n";
  if (attributes.uv1)
    vertexInit += "        t3_uv1 = vec2(mesh_uv1.x, 1.0 - mesh_uv1.y);\n";
  if (attributes.color) vertexInit += "        t3_color = mesh_color;\n";

  std::string vertOutAssign;
  for (const Varying& varying : varyings)
    vertOutAssign += "        material." + varying.name + " = " +
                     pad_to_vec4("t3_var_" + varying.name, varying.type) +
                     ";\n";

  const std::string fragOut = usesFragData ? "t3_fragData[0]" : "t3_out";
  const std::string fragGlobals =
      "vec4 t3_out = vec4(1.0);\n" +
      std::string(usesFragData
                      ? "vec4 t3_fragData[" +
                            std::to_string(array_count(output)) + "];\n"
                      : "");

  std::string requiresList = "uv0, color, tangents";
  if (attributes.uv1) requiresList = "uv0, uv1, color, tangents";
  const std::string blending = spec.transparent ? "transparent" : "opaque";
  const std::string culling = spec.side == 2   ? "none"
                              : spec.side == 1 ? "front"
                                               : "back";
  const std::string name = material_name(spec.name);

  matText =
      "// " + name +
      ": three.js ShaderMaterial as a Filament material (ANGLE)\n" +
      parameters.tracks +
      "material {\n"
      "    name : " +
      name +
      ",\n"
      "    shadingModel : unlit,\n"
      "    requires : [" +
      requiresList +
      "],\n"
      "    blending : " +
      blending +
      ",\n"
      "    culling : " +
      culling +
      ",\n"
      "    flipUV : false,\n"
      "    depthWrite : true,\n"
      "    parameters : " +
      (parameters.declarations.empty()
           ? std::string("[]")
           : std::string("[\n") + parameters.declarations + "\n    ]") +
      ",\n"
      "    variables : " +
      (varsList.empty() ? std::string("[]")
                        : std::string("[ ") + varsList + " ]") +
      "\n"
      "}\n\n"
      "vertex {\n" +
      vertSays + angle_body(vert.glsl) + vertDone +
      "\n    void materialVertex(inout MaterialVertexInputs material) {\n" +
      vertexInit +
      "        t3_user_main();\n"
      "        vec4 wp = getWorldFromClipMatrix() * t3_position_clip;\n"
      "        float wsign = wp.w < 0.0 ? -1.0 : 1.0;\n"
      "        material.worldPosition = vec4(wp.xyz / (max(abs(wp.w), 1e-6) * "
      "wsign), 1.0);\n" +
      vertOutAssign +
      "    }\n"
      "}\n\n"
      "fragment {\n" +
      fragSays + fragGlobals + angle_body(frag.glsl) + fragDone +
      "\n    void material(inout MaterialInputs material) {\n"
      "        prepareMaterial(material);\n"
      "        t3_user_main();\n"
      "        vec3 c = clamp(" +
      fragOut +
      ".rgb, 0.0, 1.0);\n"
      "        vec3 linearRgb = mix(c / 12.92, pow((c + 0.055) / 1.055, "
      "vec3(2.4)), step(0.04045, c));\n"
      "        float a = clamp(" +
      fragOut +
      ".a, 0.0, 1.0);\n"
      "        material.baseColor = " +
      (spec.transparent ? std::string("vec4(linearRgb * a, a);")
                        : std::string("vec4(linearRgb, 1.0);")) +
      "\n"
      "    }\n"
      "}\n";
  return true;
}

}  // namespace motolii
