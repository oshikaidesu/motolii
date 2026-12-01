// Converts a three.js screen effect directly into WGSL through ANGLE and Tint.
#include "community/three/three_isf.h"

#include <quickjs.h>

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdio>
#include <filesystem>
#include <map>
#include <set>
#include <sstream>
#include <string>
#include <vector>

#include "angle_gl.h"
#include "base/file_read.h"
#include "base/json.h"
#include "community/glsl/angle_translate.h"
#include "shelf/shelf_folders.h"

namespace motolii {

namespace {

// Stand-in for the 'three' module (Vector/Color/Matrix) a shader module
// imports, in three_stand_ins.js beside this file. Read once.
const std::string& three_stand_ins() {
  static const std::string text =
      read_text(doc_engine("community/three/three_stand_ins.js"));
  return text;
}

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

// Preprocessor comparisons are integer expressions, so a whole number is
// written without the trailing zeroes of std::to_string(double).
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

// QuickJS module loader. Compiles the stand-in source for the name "three" and
// the file at `name` for any other module, without running it. Returns null if
// the module does not compile.
JSModuleDef* three_load(JSContext* cx, const char* name, void*) {
  const std::string src =
      std::string(name) == "three" ? three_stand_ins() : read_text(name);
  JSValue built = JS_Eval(cx, src.c_str(), src.size(), name,
                          JS_EVAL_TYPE_MODULE | JS_EVAL_FLAG_COMPILE_ONLY);
  if (JS_IsException(built)) return nullptr;
  auto* m = (JSModuleDef*)JS_VALUE_GET_PTR(built);
  JS_FreeValue(cx, built);
  return m;
}

}  // namespace

// See three_isf.h. A three.js scene that includes a ShaderMaterial also writes
// "fragmentShader", so require a module export and exclude WebGLRenderer scenes.
bool three_is(const std::string& file) {
  if (std::filesystem::path(file).extension() != ".js") return false;
  const std::string text = read_text(file);
  return text.find("fragmentShader") != std::string::npos &&
         text.find("export") != std::string::npos &&
         text.find("WebGLRenderer") == std::string::npos;
}

namespace {

// Runs the module `file` and returns the export that has a fragmentShader as
// JSON: {"frag": shader, "d": {defines}, "u": {uniform name: value}}.
std::string three_said(const std::string& file, std::string& why) {
  JSRuntime* rt = JS_NewRuntime();
  JSContext* cx = JS_NewContext(rt);
  JS_SetModuleLoaderFunc(rt, nullptr, three_load, nullptr);
  const std::string wrap =
      "import * as m from '" +
      std::filesystem::absolute(file).generic_string() +
      "';\n"
      "const S = Object.values(m).find(v => v && typeof v === 'object' && "
      "typeof v.fragmentShader === 'string');\n"
      "globalThis.__said = S ? JSON.stringify({ frag: S.fragmentShader, d: "
      "S.defines || {}, u: Object.fromEntries(Object.entries(S.uniforms || "
      "{}).map(([k, v]) => [k, v ? v.value : null])) }) : '';\n";
  std::string out;
  JSValue ran = JS_Eval(cx, wrap.c_str(), wrap.size(), "<three effect>",
                        JS_EVAL_TYPE_MODULE);
  if (JS_IsException(ran)) {
    JSValue e = JS_GetException(cx);
    const char* s = JS_ToCString(cx, e);
    why = std::string("the three.js module: ") + (s ? s : "?");
    JS_FreeCString(cx, s), JS_FreeValue(cx, e);
  } else {
    for (JSContext* job; JS_ExecutePendingJob(rt, &job) > 0;) {
    }
    JSValue g = JS_GetGlobalObject(cx), s = JS_GetPropertyStr(cx, g, "__said");
    if (const char* c = JS_ToCString(cx, s)) out = c, JS_FreeCString(cx, c);
    JS_FreeValue(cx, s), JS_FreeValue(cx, g);
    if (out.empty()) why = "no export says a fragmentShader";
  }
  JS_FreeValue(cx, ran);
  JS_FreeContext(cx), JS_FreeRuntime(rt);
  return out;
}

// Expands three.js's #include <chunk> lines. Chunks can include other chunks;
// WebGLProgram.js resolves them recursively and circular includes do not occur
// in the published chunk set, so depth 16 is an error rather than recursion.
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

// A #version must remain the first directive. Only the first nonblank line is
// considered: a later #version is left for ANGLE to diagnose as GLSL does.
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

std::string module_defines(const rapidjson::Document& d) {
  std::string out;
  if (d.HasMember("d") && d["d"].IsObject())
    for (auto& one : d["d"].GetObject()) {
      const std::string name = one.name.GetString();
      const std::string text =
          one.value.IsString()   ? std::string(one.value.GetString())
          : one.value.IsNumber() ? define_number(one.value.GetDouble())
          : one.value.IsBool()   ? std::string(one.value.GetBool() ? "1" : "0")
                                 : std::string();
      out += "#define " + name + " " + text + "\n";
    }
  return out;
}

// Small stand-ins for the helpers WebGLProgram.js prepends. They are added only
// after ANGLE reports them missing, so a shader's own definition always wins.
std::string helper_definition(const std::string& name) {
  if (name == "linearToOutputTexel")
    return "vec4 linearToOutputTexel(vec4 value) {\n"
           "  vec3 corrected = pow(max(value.rgb, vec3(0.0)), vec3(0.41666)) * 1.055 - vec3(0.055);\n"
           "  return vec4(mix(value.rgb * 12.92, corrected, step(vec3(0.0031308), value.rgb)), value.a);\n"
           "}\n";
  if (name == "luminance")
    return "float luminance(vec3 rgb) { return dot(vec3(0.2126, 0.7152, 0.0722), rgb); }\n";
  if (name == "toneMapping")
    return "vec3 toneMapping(vec3 color) { return color; }\n";
  return "";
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
         number_text(low) + "," + number_text(high) + "," +
         number_text(usual) + "," + number_text(step) + "\n";
}

void scalar_range(double v, double& low, double& high) {
  low = v < 0 ? 4 * v : 0;
  high = std::max(1.0, 4 * std::fabs(v));
}

double uniform_component(const rapidjson::Value& uniforms, const std::string& n,
                         int component) {
  static const char* const xyzw = "xyzw";
  static const char* const rgba = "rgba";
  if (!uniforms.IsObject() || !uniforms.HasMember(n.c_str())) return 0;
  const rapidjson::Value& v = uniforms[n.c_str()];
  if (v.IsNumber()) return component == 0 ? v.GetDouble() : 0;
  if (v.IsBool()) return component == 0 ? (double)v.GetBool() : 0;
  if (v.IsArray()) {
    if (component < (int)v.Size() && v[(rapidjson::SizeType)component].IsNumber())
      return v[(rapidjson::SizeType)component].GetDouble();
    return 0;
  }
  if (v.IsObject()) {
    const char* fields = xyzw;
    if (!v.HasMember("x") && v.HasMember("r")) fields = rgba;
    const char key[2] = {fields[component], 0};
    if (v.HasMember(key) && v[key].IsNumber()) return v[key].GetDouble();
  }
  return 0;
}

bool colour_value(const rapidjson::Value& uniforms, const std::string& n) {
  return uniforms.IsObject() && uniforms.HasMember(n.c_str()) &&
         uniforms[n.c_str()].IsObject() && uniforms[n.c_str()].HasMember("r");
}

bool runtime_builtin(const std::string& name, uint32_t type,
                     bool hasResolution) {
  if (name == "time" && type == GL_FLOAT) return true;
  if (name == "resolution" &&
      (type == GL_FLOAT_VEC2 || type == GL_FLOAT_VEC3 || type == GL_FLOAT_VEC4))
    return true;
  if ((name == "width" || name == "height") && type == GL_FLOAT &&
      !hasResolution)
    return true;
  if (name == "frame" &&
      (type == GL_FLOAT || type == GL_INT || type == GL_UNSIGNED_INT))
    return true;
  return false;
}

int vector_width(uint32_t type) {
  if (type == GL_FLOAT_VEC2 || type == GL_INT_VEC2 || type == GL_UNSIGNED_INT_VEC2)
    return 2;
  if (type == GL_FLOAT_VEC3 || type == GL_INT_VEC3 || type == GL_UNSIGNED_INT_VEC3)
    return 3;
  if (type == GL_FLOAT_VEC4 || type == GL_INT_VEC4 || type == GL_UNSIGNED_INT_VEC4)
    return 4;
  return 0;
}

bool supported_float_vector(uint32_t type) {
  return type == GL_FLOAT_VEC2 || type == GL_FLOAT_VEC3 || type == GL_FLOAT_VEC4;
}

bool supported_int_vector(uint32_t type) {
  return type == GL_INT_VEC2 || type == GL_INT_VEC3 || type == GL_INT_VEC4 ||
         type == GL_UNSIGNED_INT_VEC2 || type == GL_UNSIGNED_INT_VEC3 ||
         type == GL_UNSIGNED_INT_VEC4;
}

}  // namespace

// See three_isf.h.
std::string three_wgsl(const std::string& file, std::string& why) {
  const std::string said = three_said(file, why);
  rapidjson::Document d;
  if (said.empty() || d.Parse(said.c_str()).HasParseError() ||
      !d.HasMember("frag") || !d["frag"].IsString())
    return why.empty() ? why = "its export does not read" : why, "";

  std::string expanded;
  if (!expand_three_includes(d["frag"].GetString(), 0, expanded, why))
    return "";

  const VersionedShader versioned = split_version(expanded);
  const bool webgl2 = versioned.version.find("300") != std::string::npos &&
                      versioned.version.find("es") != std::string::npos;
  const AngleSpec spec = webgl2 ? AngleSpec::WebGL2 : AngleSpec::WebGL1;

  const std::string defines = module_defines(d);
  const auto source = [&](const std::string& helpers, bool legacyOut) {
    std::string out;
    if (webgl2) out += versioned.version + "\n";
    out += "precision highp float;\n" + defines;
    if (webgl2) {
      out +=
          "#define varying in\n"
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
      if (legacyOut)
        out += "layout(location = 0) out highp vec4 pc_fragColor;\n"
               "#define gl_FragColor pc_fragColor\n";
    }
    out += helpers;
    out += versioned.body;
    return out;
  };

  // Compile first with no helper definitions. If ANGLE names a missing helper,
  // prepend only that helper and compile again. A shader that defines its own
  // helper compiles on the first pass and never sees a duplicate.
  static const char* const helperNames[] = {"linearToOutputTexel", "luminance",
                                            "toneMapping"};
  std::set<std::string> helpers;
  bool legacyOut = false;
  AngleTranslation tr;
  std::string compileWhy;
  bool compiled = false;
  for (int attempt = 0; attempt < 5 && !compiled; ++attempt) {
    std::string helperSource;
    for (const std::string& name : helpers) helperSource += helper_definition(name);
    compileWhy.clear();
    compiled = angle_translate(source(helperSource, legacyOut),
                               AngleStage::Fragment, spec, tr, compileWhy);
    if (compiled) break;
    bool added = false;
    for (const char* name : helperNames) {
      if (!helpers.count(name) && compileWhy.find(name) != std::string::npos) {
        helpers.insert(name);
        added = true;
      }
    }
    if (webgl2 && !legacyOut &&
        compileWhy.find("gl_FragColor") != std::string::npos) {
      legacyOut = true;
      added = true;
    }
    if (!added) break;
  }
  if (!compiled) {
    why = compileWhy;
    return "";
  }

  if (tr.reflection.driverUniformsActive) {
    why = "gl_FragCoord or a derivative makes ANGLE require its driver uniforms; an effect has only one uniform struct";
    return "";
  }

  const rapidjson::Value none(rapidjson::kObjectType);
  const rapidjson::Value& uniforms =
      d.HasMember("u") && d["u"].IsObject() ? d["u"] : none;

  bool hasResolution = false;
  for (const AngleVariable& var : tr.reflection.uniforms)
    if (var.active && var.name == "resolution") hasResolution = true;

  std::string head = "// " + std::filesystem::path(file).stem().generic_string() +
                     ": three.js shader, made WGSL in Motolii (ANGLE, Tint)\n";
  bool firstImage = true;
  int imageCount = 0;
  for (const AngleVariable& var : tr.reflection.uniforms) {
    if (!var.active) continue;
    const std::string& n = var.name;
    if (!var.arraySizes.empty())
      return why = "a uniform array is not an effect parameter: " + n, "";
    if (var.opaque) {
      if (var.type != GL_SAMPLER_2D)
        return why = "a texture of a kind an effect cannot be given: " + n, "";
      ++imageCount;
      if (firstImage) {
        firstImage = false;
      } else {
        head += "// --picture@" + n + ":" + clean_label(n) + "\n";
      }
      continue;
    }
    if (runtime_builtin(n, var.type, hasResolution)) continue;
    if (var.type == GL_FLOAT || var.type == GL_INT || var.type == GL_UNSIGNED_INT) {
      double v = uniform_component(uniforms, n, 0);
      if (n == "toneMappingExposure" && !uniforms.HasMember(n.c_str())) v = 1.0;
      double low, high;
      scalar_range(v, low, high);
      head += track_line(n, n, low, high, v,
                         var.type == GL_FLOAT ? 0.001 : 1.0);
    } else if (var.type == GL_BOOL) {
      head += "// --check@" + n + ":" + clean_label(n) + "," +
              (uniform_component(uniforms, n, 0) != 0 ? "1" : "0") + "\n";
    } else if (supported_float_vector(var.type) || supported_int_vector(var.type)) {
      const int width = vector_width(var.type);
      const bool colour = colour_value(uniforms, n);
      static const char* const names = "xyzw";
      static const char* const colourNames = "rgba";
      for (int i = 0; i < width; ++i) {
        const double v = uniform_component(uniforms, n, i);
        double low, high;
        if (colour) {
          low = 0, high = 1;
        } else {
          scalar_range(v, low, high);
        }
        head += track_line(n + "_" + names[i],
                           n + " " + (colour ? std::string(1, colourNames[i])
                                             : std::string(1, names[i])),
                           low, high, v,
                           supported_int_vector(var.type) ? 1.0 : 0.001);
      }
    } else {
      return why = "a uniform of a kind an effect cannot be given: " + n, "";
    }
  }
  if (!imageCount) return why = "it reads no image: not an effect", "";
  return head + tr.wgsl;
}

}  // namespace motolii
