// Converts a three.js screen effect into ISF effect text via glslang's real
// preprocessor (#include <...> via shader_chunks.json) and AST reflection.
#include "community/three/three_isf.h"

#include <quickjs.h>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <filesystem>
#include <map>
#include <set>
#include <string>

#include "base/file_read.h"
#include "base/json.h"
#include "community/glsl/glsl_frontend.h"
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

}  // namespace

// See three_isf.h. The result is a JSON header comment (CREDIT, ISFVSN,
// INPUTS), followed by #define lines and the adapted shader body.
std::string three_isf(const std::string& file, std::string& why) {
  const std::string said = three_said(file, why);
  rapidjson::Document d;
  if (said.empty() || d.Parse(said.c_str()).HasParseError() ||
      !d.HasMember("frag") || !d["frag"].IsString())
    return why.empty() ? why = "its export does not read" : why, "";

  // Module defines are passed straight into glslang's real preprocessor.
  std::string moduleDefines;
  if (d.HasMember("d") && d["d"].IsObject())
    for (auto& one : d["d"].GetObject()) {
      const std::string name = one.name.GetString();
      const std::string text =
          one.value.IsString()   ? std::string(one.value.GetString())
          : one.value.IsNumber() ? define_number(one.value.GetDouble())
          : one.value.IsBool()   ? std::string(one.value.GetBool() ? "1" : "0")
                                 : std::string();
      moduleDefines += "#define " + name + " " + text + "\n";
    }

  // Forward declarations for helpers three.js WebGLProgram prepends so real
  // glslang parsing succeeds even when the shader relies on them implicitly.
  static const std::string kThreeBuiltins =
      "vec4 linearToOutputTexel(vec4 value);\n"
      "float luminance(vec3 rgb);\n"
      "vec3 toneMapping(vec3 color);\n";

  GlslReflection refl;
  if (!glsl_reflect(d["frag"].GetString(), /*isVertex=*/false, moduleDefines,
                    kThreeBuiltins, &three_chunks(), refl, why))
    return "";

  const rapidjson::Value none(rapidjson::kObjectType);
  const rapidjson::Value& u =
      d.HasMember("u") && d["u"].IsObject() ? d["u"] : none;
  const auto value = [&](const std::string& n, const char* field, int i,
                         double otherwise) {
    const std::string k =
        n.size() > 6 && n.compare(n.size() - 6, 6, "_three") == 0
            ? n.substr(0, n.size() - 6)
            : n;
    if (!u.HasMember(k.c_str())) return otherwise;
    const rapidjson::Value& v = u[k.c_str()];
    if (v.IsNumber()) return i == 0 ? v.GetDouble() : otherwise;
    if (v.IsBool()) return (double)v.GetBool();
    if (v.IsObject() && v.HasMember(field) && v[field].IsNumber())
      return v[field].GetDouble();
    return otherwise;
  };

  rapidjson::StringBuffer head;
  rapidjson::Writer<rapidjson::StringBuffer> w(head);
  w.StartObject();
  w.Key("CREDIT"),
      w.String(("three.js (MIT, github.com/mrdoob/three.js): " +
                std::filesystem::path(file).filename().generic_string())
                   .c_str());
  w.Key("ISFVSN"), w.String("2");
  w.Key("INPUTS"), w.StartArray();

  std::string defines;
  bool first = true;
  for (const GlslVar& var : refl.uniforms) {
    const std::string& type = var.type;
    const std::string& own = var.name;
    // Rename uniforms that collide with built-in ISF parameter names.
    const bool taken =
        own == "resolution" || own == "frame" || own == "passindex";
    const std::string n = taken ? own + "_three" : own;
    if (taken) defines += "#define " + own + " " + n + "\n";
    const auto range = [&](double v) {
      w.Key("MIN"), w.Double(v < 0 ? 4 * v : 0), w.Key("MAX"),
          w.Double(std::max(1.0, 4 * std::fabs(v)));
    };
    if (n == "time" && type == "float") {
      defines += "#define time TIME\n";
      continue;
    }
    if ((n == "width" || n == "height") && type == "float") {
      defines +=
          "#define " + n + " RENDERSIZE." + (n == "width" ? "x" : "y") + "\n";
      continue;
    }
    if (type != "vec3") w.StartObject();
    if (type == "sampler2D") {
      const std::string as = first ? "inputImage" : n;
      if (as != n) defines += "#define " + n + " " + as + "\n";
      w.Key("NAME"), w.String(as.c_str()), w.Key("TYPE"), w.String("image");
      first = false;
    } else if (type == "float" || type == "int") {
      const double v = value(n, "", 0, 0);
      w.Key("NAME"), w.String(n.c_str()), w.Key("TYPE"),
          w.String(type == "int" ? "long" : "float"), w.Key("DEFAULT"),
          w.Double(v), range(v);
    } else if (type == "bool") {
      w.Key("NAME"), w.String(n.c_str()), w.Key("TYPE"), w.String("bool"),
          w.Key("DEFAULT"), w.Bool(value(n, "", 0, 0) != 0);
    } else if (type == "vec2") {
      const double x = value(n, "x", 0, 0), y = value(n, "y", 1, 0);
      w.Key("NAME"), w.String(n.c_str()), w.Key("TYPE"), w.String("point2D"),
          w.Key("DEFAULT"), w.StartArray(), w.Double(x), w.Double(y),
          w.EndArray();
      w.Key("MIN"), w.StartArray(), w.Double(std::min(0.0, 4 * x)),
          w.Double(std::min(0.0, 4 * y)), w.EndArray();
      w.Key("MAX"), w.StartArray(), w.Double(std::max(1.0, 4 * std::fabs(x))),
          w.Double(std::max(1.0, 4 * std::fabs(y))), w.EndArray();
    } else if (type == "vec4") {
      w.Key("NAME"), w.String(n.c_str()), w.Key("TYPE"), w.String("color"),
          w.Key("DEFAULT"), w.StartArray();
      for (const char* f : {"x", "y", "z", "w"}) w.Double(value(n, f, 1, 0));
      w.EndArray();
    } else if (type == "vec3") {
      const bool colour = u.HasMember(n.c_str()) && u[n.c_str()].IsObject() &&
                          u[n.c_str()].HasMember("r");
      const char* const fields[] = {colour ? "r" : "x", colour ? "g" : "y",
                                    colour ? "b" : "z"};
      for (int i = 0; i < 3; ++i) {
        const double v = value(n, fields[i], i, 0);
        w.StartObject(), w.Key("NAME"), w.String((n + "_" + fields[i]).c_str()),
            w.Key("TYPE"), w.String("float"), w.Key("DEFAULT"), w.Double(v);
        if (colour)
          w.Key("MIN"), w.Double(0), w.Key("MAX"), w.Double(1);
        else
          range(v);
        if (i < 2) w.EndObject();
      }
      defines += "#define " + n + " vec3(" + n + "_" + fields[0] + ", " + n +
                 "_" + fields[1] + ", " + n + "_" + fields[2] + ")\n";
    } else {
      w.EndObject(), w.EndArray(), w.EndObject();
      return why = "a uniform of a kind ISF has no parameter for: " + type +
                   " " + n,
             "";
    }
    w.EndObject();
  }
  if (first) return why = "it reads no image: not an effect", "";
  w.EndArray(), w.EndObject();

  // Map the first reflected vec2 varying/in (e.g. vUv) to isf_FragNormCoord.
  for (const GlslVar& in : refl.inputs) {
    if (in.type == "vec2") {
      defines += "#define " + in.name + " isf_FragNormCoord\n";
      break;
    }
  }
  // Map a GLSL ES 300 fragment output variable (if any) to gl_FragColor.
  if (!refl.outputs.empty()) {
    defines += "#define " + refl.outputs[0].name + " gl_FragColor\n";
  }

  const std::string body = glsl_strip_decls(
      refl.preprocessed, /*stripUniforms=*/true, /*stripVaryings=*/true,
      /*stripOutputs=*/!refl.outputs.empty());

  const std::set<std::string> definedFns(refl.userDecls.begin(),
                                         refl.userDecls.end());
  if (body.find("linearToOutputTexel(") != std::string::npos &&
      !definedFns.count("linearToOutputTexel"))
    defines +=
        "vec4 linearToOutputTexel(vec4 value) { return vec4(mix(pow("
        "value.rgb, vec3(0.41666)) * 1.055 - vec3(0.055), value.rgb * 12.92, "
        "vec3(lessThanEqual(value.rgb, vec3(0.0031308)))), value.a); }\n";
  if (body.find("luminance(") != std::string::npos &&
      !definedFns.count("luminance"))
    defines +=
        "float luminance(vec3 rgb) { return dot(vec3(0.2126, 0.7152, 0.0722), "
        "rgb); }\n";
  if (body.find("toneMapping(") != std::string::npos &&
      !definedFns.count("toneMapping"))
    defines += "vec3 toneMapping(vec3 color) { return color; }\n";

  return "/*" + std::string(head.GetString()) + "*/\n" + defines + body;
}

}  // namespace motolii
