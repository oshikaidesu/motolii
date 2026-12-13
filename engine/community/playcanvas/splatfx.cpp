// Implementation of SplatEffect (QuickJS runtime). Filament .mat compilation lives in splatfx_compile.cpp.
#include "community/playcanvas/splatfx.h"

#include <quickjs.h>

#include <algorithm>
#include <cctype>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <mutex>
#include <sstream>

#include "base/file_read.h"
#include "shelf/shelf_folders.h"

namespace motolii {

namespace {

// Stand-ins for the parts of the 'playcanvas' module and for
// gsplat-shader-effect.mjs that an effect imports, in splatfx_playcanvas.js
// and splatfx_base.js beside this file. Read once each; the text never
// changes at runtime.
const std::string& splatfx_stub(const char* name) {
  static std::mutex lock;
  static std::map<std::string, std::string> cache;
  std::lock_guard<std::mutex> hold(lock);
  if (auto it = cache.find(name); it != cache.end()) return it->second;
  return cache[name] = read_text(
             doc_engine((std::string("community/playcanvas/") + name).c_str()));
}

std::string js_escape_single(const std::string& s) {
  std::string out;
  out.reserve(s.size());
  for (char c : s) {
    if (c == '\\' || c == '\'') out.push_back('\\');
    out.push_back(c);
  }
  return out;
}

}  // namespace

// Private state of a SplatEffect: the QuickJS runtime, the effect object and
// its parameters.
struct SplatEffect::Own {
  JSRuntime* rt = nullptr;
  JSContext* cx = nullptr;
  JSValue effect = JS_UNDEFINED;
  std::string trouble, glsl, file;
  std::vector<ScriptParameter> parameters;
  // Each attribute name with its kind: 1 for a number, 3 for a Color, -3 for a
  // Vec3.
  std::vector<std::pair<std::string, int>> fields;
  bool finished = false;
};

namespace {

// QuickJS module loader. Serves the stand-ins for 'playcanvas' and for the
// gsplat shader effect base module, and reads any other module from the file
// system. Returns null on a compile error.
JSModuleDef* splatfx_load(JSContext* cx, const char* name, void*) {
  const std::string n = name;
  std::string src;
  if (n == "playcanvas")
    src = splatfx_stub("splatfx_playcanvas.js");
  else if (std::filesystem::path(n).filename() == "gsplat-shader-effect.mjs")
    src = splatfx_stub("splatfx_base.js");
  else
    src = read_text(n);
  JSValue built = JS_Eval(cx, src.c_str(), src.size(), name,
                          JS_EVAL_TYPE_MODULE | JS_EVAL_FLAG_COMPILE_ONLY);
  if (JS_IsException(built)) return nullptr;
  auto* m = (JSModuleDef*)JS_VALUE_GET_PTR(built);
  JS_FreeValue(cx, built);
  return m;
}

// Takes the pending QuickJS exception and returns its text.
std::string splatfx_said(JSContext* cx) {
  JSValue e = JS_GetException(cx);
  const char* s = JS_ToCString(cx, e);
  std::string out = s ? s : "?";
  JS_FreeCString(cx, s), JS_FreeValue(cx, e);
  return out;
}

}  // namespace

SplatEffect::SplatEffect(const std::string& file) : own(new Own) {
  own->file = file;
  own->rt = JS_NewRuntime();
  own->cx = JS_NewContext(own->rt);
  JS_SetModuleLoaderFunc(own->rt, nullptr, splatfx_load, nullptr);
  JSContext* cx = own->cx;
  // Instantiate the module's one class that has getShaderGLSL, as PlayCanvas
  // creates a script.
  const std::string wrap =
      "import * as m from '" +
      js_escape_single(std::filesystem::absolute(file).generic_string()) +
      "';\n"
      "const C = Object.values(m).find(v => typeof v === 'function' && "
      "v.prototype && v.prototype.getShaderGLSL);\n"
      "globalThis.__effect = C ? new C() : null;\n";
  JSValue ran = JS_Eval(cx, wrap.c_str(), wrap.size(), "<splat effect>",
                        JS_EVAL_TYPE_MODULE);
  if (JS_IsException(ran)) {
    own->trouble = "the splat effect " + file + ": " + splatfx_said(cx);
    return;
  }
  JS_FreeValue(cx, ran);
  JSContext* job = nullptr;
  for (int guard = 0; guard < 10000 && JS_ExecutePendingJob(own->rt, &job) > 0;
       ++guard) {
  }
  JSValue g = JS_GetGlobalObject(cx);
  own->effect = JS_GetPropertyStr(cx, g, "__effect");
  JS_FreeValue(cx, g);
  if (!JS_IsObject(own->effect)) {
    own->trouble =
        "the splat effect " + file + " has no class with getShaderGLSL()";
    return;
  }
  JSValue fn = JS_GetPropertyStr(cx, own->effect, "getShaderGLSL"),
          said = JS_Call(cx, fn, own->effect, 0, nullptr);
  if (const char* s = JS_ToCString(cx, said))
    own->glsl = s, JS_FreeCString(cx, s);
  JS_FreeValue(cx, said), JS_FreeValue(cx, fn);
  // Turn the effect's attributes into parameters. Numbers, Vec3s and Colors are
  // read with their initial values. Each takes its range from an @range comment
  // in the source, if there is one.
  const std::string text = read_text(file);
  JSPropertyEnum* props = nullptr;
  uint32_t count = 0;
  if (JS_GetOwnPropertyNames(cx, &props, &count, own->effect,
                             JS_GPN_STRING_MASK | JS_GPN_ENUM_ONLY) < 0) {
    props = nullptr;
    count = 0;
  }
  for (uint32_t i = 0; i < count; ++i) {
    const char* key = JS_AtomToCString(cx, props[i].atom);
    const std::string name = key ? key : "";
    JS_FreeCString(cx, key);
    if (name.empty() || name[0] == '_' || name == "effectTime" ||
        name == "enabled")
      continue;
    double low = 0, high = 1;
    // Matches `/** ... @range [a, b] ... */ name =` without regex.
    for (size_t pos = 0; (pos = text.find("@range", pos)) != std::string::npos;
         pos += 6) {
      size_t p = pos + 6;
      auto ws = [&] {
        while (p < text.size() && std::isspace((unsigned char)text[p])) ++p;
      };
      ws();
      if (p >= text.size() || text[p] != '[') continue;
      char* e1 = nullptr;
      const double a = std::strtod(text.c_str() + p + 1, &e1);
      if (!e1 || e1 == text.c_str() + p + 1) continue;
      p = (size_t)(e1 - text.c_str());
      ws();
      if (p >= text.size() || text[p] != ',') continue;
      char* e2 = nullptr;
      const double b = std::strtod(text.c_str() + p + 1, &e2);
      if (!e2 || e2 == text.c_str() + p + 1) continue;
      p = (size_t)(e2 - text.c_str());
      ws();
      if (p >= text.size() || text[p] != ']') continue;
      const size_t close = text.find("*/", p + 1);
      if (close == std::string::npos) continue;
      if (text.find('/', p + 1) < close) continue;
      p = close + 2;
      ws();
      if (text.compare(p, name.size(), name) != 0) continue;
      p += name.size();
      ws();
      if (p < text.size() && text[p] == '=') {
        low = a, high = b;
        break;
      }
    }
    JSValue v = JS_GetPropertyStr(cx, own->effect, name.c_str());
    const auto parameter = [&](const std::string& n, const std::string& label,
                               const std::string& group, double usual,
                               double lo, double hi) {
      ScriptParameter k;
      k.name = n, k.label = label, k.kind = "track", k.low = lo, k.high = hi,
      k.usual = usual, k.step = 0.001, k.group = group;
      own->parameters.push_back(k);
    };
    double one = 0;
    if (JS_IsNumber(v)) {
      JS_ToFloat64(cx, &one, v);
      parameter(name, name, "", one, std::min(low, one), std::max(high, one));
      own->fields.push_back({name, 1});
    } else if (JS_IsObject(v)) {
      const JSAtom rAtom = JS_NewAtom(cx, "r");
      const bool colour = JS_HasProperty(cx, v, rAtom);
      JS_FreeAtom(cx, rAtom);
      const char* parts = colour ? "rgb" : "xyz";
      for (int c = 0; c < 3; ++c) {
        JSValue p = JS_GetPropertyStr(cx, v, std::string(1, parts[c]).c_str());
        JS_ToFloat64(cx, &one, p);
        JS_FreeValue(cx, p);
        parameter(name + "_" + parts[c], std::string(1, parts[c]), name, one,
                  colour ? 0.0 : std::min(-10.0, one),
                  colour ? std::max(1.0, one) : std::max(10.0, one));
      }
      own->fields.push_back({name, colour ? 3 : -3});
    }
    JS_FreeValue(cx, v);
  }
  for (uint32_t i = 0; i < count; ++i) JS_FreeAtom(cx, props[i].atom);
  js_free(cx, props);
}

// Frees the QuickJS context and runtime.
SplatEffect::~SplatEffect() {
  if (!own->cx) return;
  JS_FreeValue(own->cx, own->effect);
  JS_FreeContext(own->cx), JS_FreeRuntime(own->rt);
}
bool SplatEffect::ok() const { return own->trouble.empty(); }
const std::string& SplatEffect::trouble() const { return own->trouble; }
const std::string& SplatEffect::glsl() const { return own->glsl; }
const std::vector<ScriptParameter>& SplatEffect::parameters() const {
  return own->parameters;
}
bool SplatEffect::finished() const { return own->finished; }
void SplatEffect::usual(const std::string& parameter, double is) {
  for (ScriptParameter& k : own->parameters)
    if (k.name == parameter)
      k.usual = is, k.low = std::min(k.low, is), k.high = std::max(k.high, is);
}

// See splatfx.h.
std::vector<std::pair<std::string, std::vector<float>>> SplatEffect::uniforms(
    double time, double dt,
    const std::function<double(const std::string&, double)>& value) {
  std::vector<std::pair<std::string, std::vector<float>>> out;
  if (!ok()) return out;
  JSContext* cx = own->cx;
  size_t k = 0;
  // Write the current parameter values into the effect's attributes.
  for (const auto& [name, n] : own->fields) {
    if (n == 1) {
      JS_SetPropertyStr(cx, own->effect, name.c_str(),
                        JS_NewFloat64(cx, value(own->parameters[k].name,
                                                own->parameters[k].usual)));
      ++k;
      continue;
    }
    JSValue v = JS_GetPropertyStr(cx, own->effect, name.c_str());
    const char* parts = n == 3 ? "rgb" : "xyz";
    for (int c = 0; c < 3; ++c, ++k)
      JS_SetPropertyStr(cx, v, std::string(1, parts[c]).c_str(),
                        JS_NewFloat64(cx, value(own->parameters[k].name,
                                                own->parameters[k].usual)));
    JS_FreeValue(cx, v);
  }
  JS_SetPropertyStr(cx, own->effect, "effectTime", JS_NewFloat64(cx, time));
  JS_SetPropertyStr(cx, own->effect, "enabled", JS_TRUE);
  // SplatEffect may be evaluated from a different thread than the one that built it.
  JS_UpdateStackTop(JS_GetRuntime(cx));
  JSValue fn = JS_GetPropertyStr(cx, own->effect, "updateEffect");
  JSValue args[2] = {JS_NewFloat64(cx, time), JS_NewFloat64(cx, dt)};
  JS_FreeValue(cx, JS_Call(cx, fn, own->effect, 2, args));
  JS_FreeValue(cx, fn);
  JSValue on = JS_GetPropertyStr(cx, own->effect, "enabled");
  own->finished = !JS_ToBool(cx, on);
  JS_FreeValue(cx, on);
  JSValue said = JS_GetPropertyStr(cx, own->effect, "__uniforms");
  JSPropertyEnum* props = nullptr;
  uint32_t count = 0;
  if (JS_GetOwnPropertyNames(cx, &props, &count, said,
                             JS_GPN_STRING_MASK | JS_GPN_ENUM_ONLY) == 0) {
    for (uint32_t i = 0; i < count; ++i) {
      const char* key = JS_AtomToCString(cx, props[i].atom);
      JSValue a = JS_GetProperty(cx, said, props[i].atom);
      int64_t len = 0;
      if (JS_GetLength(cx, a, &len) == 0 && len > 0) {
        len = std::min<int64_t>(len, 1024);
        std::vector<float> floats;
        floats.reserve((size_t)len);
        for (int64_t j = 0; j < len; ++j) {
          JSValue x = JS_GetPropertyUint32(cx, a, (uint32_t)j);
          double d = 0;
          JS_ToFloat64(cx, &d, x);
          floats.push_back((float)d);
          JS_FreeValue(cx, x);
        }
        out.push_back({key ? key : "", std::move(floats)});
      } else {
        out.push_back({key ? key : "", {}});
      }
      JS_FreeCString(cx, key), JS_FreeValue(cx, a);
    }
    for (uint32_t i = 0; i < count; ++i) JS_FreeAtom(cx, props[i].atom);
    js_free(cx, props);
  }
  JS_FreeValue(cx, said);
  return out;
}

}  // namespace motolii
