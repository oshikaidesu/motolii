// p5.js sketch setup and the Script methods that ask a running sketch.
// AGENTS.md principle 2: p5.js itself runs the sketch; the engine loads it.
#include "community/script_runner/run_p5.h"

#include <array>
#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <sstream>
#include <string>

#include "base/file_read.h"
#include "community/p5js/p5_material.h"
#include "community/quickjs/script.h"
#include "community/script_runner/script_natives.h"
#include "community/script_runner/script_runner.h"
#include "community/script_runner/script_runner_own.h"
#include "community/sites/site_adapter.h"
#include "shelf/shelf_folders.h"

namespace motolii {
namespace {

JSValue compile_p5_shader(JSContext* cx, JSValueConst, int argc,
                          JSValueConst* argv) {
  const char* v = argc > 0 ? JS_ToCString(cx, argv[0]) : nullptr;
  const char* f = argc > 1 ? JS_ToCString(cx, argv[1]) : nullptr;
  const std::string vert = v ? v : "";
  const std::string frag = f ? f : "";
  if (v) JS_FreeCString(cx, v);
  if (f) JS_FreeCString(cx, f);

  static const std::string kToneKeep =
      read_text(doc_engine("materials/tone_keep.glsl"));
  P5MaterialBuild built;
  std::string why;
  if (!p5_build_filament_material(vert, frag, kToneKeep, built, why))
    std::fprintf(stderr, "p5 shader compile failed: %s\n", why.c_str());

  JSValue res = JS_NewObject(cx);
  JSValue names = JS_NewArray(cx);
  for (size_t i = 0; i < built.uniforms.size(); ++i) {
    const auto& u = built.uniforms[i];
    JSValue item = JS_NewObject(cx);
    JS_SetPropertyStr(cx, item, "name",
                      JS_NewStringLen(cx, u.name.data(), u.name.size()));
    JS_SetPropertyStr(cx, item, "type",
                      JS_NewStringLen(cx, u.type.data(), u.type.size()));
    JS_SetPropertyStr(cx, item, "count", JS_NewInt32(cx, u.count));
    JS_SetPropertyStr(cx, item, "size", JS_NewInt32(cx, u.size));
    JS_SetPropertyUint32(cx, names, (uint32_t)i, item);
  }
  JS_SetPropertyStr(cx, res, "names", names);
  JS_SetPropertyStr(
      cx, res, "text",
      JS_NewStringLen(cx, built.materialText.data(), built.materialText.size()));
  return res;
}

}  // namespace

void setup_p5_sketch(JSContext* cx, const std::string& src,
                     const std::string& code, const std::string& form,
                     const std::string& file, const std::string& p5,
                     const std::string& film_path, FilmRead& film,
                     std::unique_ptr<Subtitles>& subtitles,
                     std::string& trouble) {
  const std::string p5js = read_text(p5);
  const std::filesystem::path p5Stand =
      std::filesystem::path(p5).parent_path() / "stand";
  // The stand-ins live beside p5.min.js: third_party/js/p5/stand/*.js. Each
  // was a C++ raw string in p5_stand.h / p5_mesh.h / p5_three.h; moved out so
  // engine holds no JavaScript it does not run.
  const auto eval = [&](const char* name) {
    const std::string js = read_text(p5Stand / (std::string(name) + ".js"));
    JS_FreeValue(cx,
                 JS_Eval(cx, js.c_str(), js.size(), name, JS_EVAL_TYPE_GLOBAL));
  };
  eval("p5_before");
  JS_FreeValue(cx, JS_Eval(cx, p5js.c_str(), p5js.size(), "p5.min.js",
                           JS_EVAL_TYPE_GLOBAL));
  // p5.sound itself, for a sketch that listens (script_natives.h).
  if (const std::string wrong = sketch_hears(cx, src, p5, &film_path);
      !wrong.empty())
    trouble = wrong;
  for (const char* stand : {"p5_after", "p5_three", "p5_mesh"}) eval(stand);
  if (const std::string needs = adapter_library(form); !needs.empty()) {
    const std::string lib = adapter_library_text(
        form, read_text(std::filesystem::path(p5).parent_path().parent_path() /
                        needs));
    JS_FreeValue(cx, JS_Eval(cx, lib.c_str(), lib.size(), needs.c_str(),
                             JS_EVAL_TYPE_GLOBAL));
  }
  if (script_pushes(src) && src.find("d3.") != std::string::npos)
    for (const char* lib :
         {"d3-binarytree", "d3-quadtree", "d3-octree",
          "d3-force-3d"}) {  // (a relation that pushes with d3's forces,
                             // third_party/js; the other two it says it needs
                             // only run forceSimulation, which the world does
                             // for it: document/evaluate/world.h)
      const std::string read_ =
          read_text(std::filesystem::path(p5).parent_path().parent_path() /
                    lib / (std::string(lib) + ".min.js"));
      JS_FreeValue(cx, JS_Eval(cx, read_.c_str(), read_.size(), lib,
                               JS_EVAL_TYPE_GLOBAL));
    }
  for (const std::string& needs :
       adapter_needs(code)) {  // (a library from the net: fetched by the
                               // adapter, it stands beside the sketch)
    const std::filesystem::path rel =
        std::filesystem::path(needs).relative_path().lexically_normal();
    bool escapes = rel.empty();
    for (const auto& part : rel)
      if (part == "..") escapes = true;
    if (escapes) continue;
    const std::string lib =
        read_text(std::filesystem::path(file).parent_path() /
                  std::filesystem::path(file).stem() / rel);
    JS_FreeValue(cx, JS_Eval(cx, lib.c_str(), lib.size(), needs.c_str(),
                             JS_EVAL_TYPE_GLOBAL));
  }
  if (!film_path.empty() && (src.find("createCapture") != std::string::npos ||
                             src.find("createVideo") != std::string::npos ||
                             src.find("loadImage") != std::string::npos ||
                             src.find("__film_at") != std::string::npos)) {
    // Allow full native resolution or explicit `// --video_width:N` directive.
    int videoWidth = 0;
    if (const size_t pos = code.find("--video_width:"); pos != std::string::npos)
      videoWidth = std::max(0, std::atoi(code.c_str() + pos + 14));
    film.open(film_path, videoWidth);
  }
  JSValue g = JS_GetGlobalObject(cx);
  JS_SetPropertyStr(cx, g, "__film_next",
                    JS_NewCFunction(cx, film_next, "__film_next", 0));
  JS_SetPropertyStr(cx, g, "__film_at",
                    JS_NewCFunction(cx, film_at, "__film_at", 1));
  JS_SetPropertyStr(cx, g, "__image_read",
                    JS_NewCFunction(cx, image_read, "__image_read", 1));
  JS_SetPropertyStr(cx, g, "__jobs",
                    JS_NewCFunction(cx, jobs_run, "__jobs", 0));
  JS_SetPropertyStr(
      cx, g, "__motolii_compile_p5_shader",
      JS_NewCFunction(cx, compile_p5_shader, "__motolii_compile_p5_shader", 2));
  {
    // User-configurable limits parsed from script header directives (`0` = unlimited).
    auto readInt = [&](const char* key, int fallback) {
      const size_t pos = code.find(key);
      return pos == std::string::npos ? fallback
                                      : std::max(0, std::atoi(code.c_str() + pos + std::strlen(key)));
    };
    const bool skipShaderMat =
        code.find("--shader_material:skip") != std::string::npos;
    JSValue lim = JS_NewObject(cx);
    JS_SetPropertyStr(cx, lim, "shaderMaterial",
                      JS_NewString(cx, skipShaderMat ? "skip" : "keep"));
    JS_SetPropertyStr(cx, lim, "maxParts",
                      JS_NewInt32(cx, readInt("--max_parts:", 48)));
    JS_SetPropertyStr(cx, lim, "maxPoints",
                      JS_NewInt32(cx, readInt("--max_points:", 20000)));
    const int histMb = readInt("--max_history_mb:", 400);
    JS_SetPropertyStr(cx, lim, "maxHistoryBytes",
                      JS_NewFloat64(cx, histMb <= 0 ? 0.0 : (double)histMb * 1e6));
    const int bmpMb = readInt("--max_bitmap_mb:", 300);
    JS_SetPropertyStr(cx, lim, "maxBitmapBytes",
                      JS_NewFloat64(cx, bmpMb <= 0 ? 0.0 : (double)bmpMb * 1e6));
    JS_SetPropertyStr(cx, g, "__motolii_limits", lim);
  }
  if (form == "subtitles") {
    subtitles = std::make_unique<Subtitles>(code);
    JSValue size = JS_NewArray(cx),
            them = JS_NewInt64(cx, (int64_t)(intptr_t)subtitles.get());
    JS_SetPropertyUint32(cx, size, 0, JS_NewInt32(cx, subtitles->width()));
    JS_SetPropertyUint32(cx, size, 1, JS_NewInt32(cx, subtitles->height()));
    JS_SetPropertyStr(cx, g, "__subtitles_size", size);
    JS_SetPropertyStr(cx, g, "__subtitles_frame",
                      JS_NewCFunctionData(cx, subtitles_frame, 2, 0, 1, &them));
    JS_FreeValue(cx, them);
  }
  JS_FreeValue(cx, g);
}

// ---------------------------------------------------------------------------
// Script methods that ask the running sketch.
// ---------------------------------------------------------------------------

// Guards a single QuickJS evaluation against infinite loops (`limitMs <= 0` disables).
struct SketchTimeout {
  JSRuntime* rt = nullptr;
  std::chrono::steady_clock::time_point deadline;
  template <typename Target>
  static int check(Target*, void* opaque) {
    auto* self = static_cast<SketchTimeout*>(opaque);
    return std::chrono::steady_clock::now() >= self->deadline ? 1 : 0;
  }
  SketchTimeout(JSRuntime* r, int limitMs) {
    if (limitMs > 0) {
      rt = r;
      deadline = std::chrono::steady_clock::now() +
                 std::chrono::milliseconds(limitMs);
      JS_SetInterruptHandler(
          rt, static_cast<JSInterruptHandler*>(&SketchTimeout::check), this);
    }
  }
  ~SketchTimeout() {
    if (rt) JS_SetInterruptHandler(rt, nullptr, nullptr);
  }
};

static std::string script_said(JSContext* cx, const char* js,
                               int timeoutMs = 2000) {
  JSRuntime* rt = JS_GetRuntime(cx);
  JS_UpdateStackTop(
      rt);  // (asked on whichever thread asks, as numbers() below: quickjs.h,
            // "should be called when changing thread")
  SketchTimeout guard(rt, timeoutMs);
  JSValue out = JS_Eval(cx, js, strlen(js), "sketch", JS_EVAL_TYPE_GLOBAL);
  if (JS_IsException(out)) {  // (its draw() has failed where it is asked: said
                              // here, and it goes on as far as it got)
    JSValue e = JS_GetException(cx), stack = JS_GetPropertyStr(cx, e, "stack");
    const char *m = JS_ToCString(cx, e),
               *where = JS_IsString(stack) ? JS_ToCString(cx, stack) : nullptr;
    std::fprintf(stderr, "the sketch, asked %.40s: %s\n%s\n", js, m ? m : "?",
                 where ? where : "");
    if (where) JS_FreeCString(cx, where);
    JS_FreeCString(cx, m), JS_FreeValue(cx, stack), JS_FreeValue(cx, e);
  }
  const char* s = JS_IsException(out) ? nullptr : JS_ToCString(cx, out);
  const std::string said = s ? s : "";
  if (s) JS_FreeCString(cx, s);
  JS_FreeValue(cx, out);
  return said;
}
std::string Script::said(const std::string& js) {
  return own->sketch && ok() ? script_said(own->cx, js.c_str(), own->timeoutMs)
                             : "";
}
std::string Script::answers(const std::string& js) {
  // Also once the script has failed: its context is still there, and what it
  // last did is what the Code tab asks of a failed expression.
  return own->cx ? script_said(own->cx, js.c_str(), own->timeoutMs) : "";
}
std::vector<uint8_t> Script::bytes(const std::string& js) {
  std::vector<uint8_t> out;
  if (!own->sketch || !ok()) return out;
  script_said(own->cx, js.c_str(), own->timeoutMs);
  JSValue g = JS_GetGlobalObject(own->cx),
          a = JS_GetPropertyStr(own->cx, g, "__bytes");
  size_t from = 0, bytes = 0, each = 0, size = 0;
  JSValue buffer = JS_GetTypedArrayBuffer(own->cx, a, &from, &bytes, &each);
  if (JS_IsException(buffer)) {
    JS_FreeValue(own->cx, JS_GetException(own->cx));
  } else {
    if (const uint8_t* p = JS_GetArrayBuffer(own->cx, &size, buffer);
        p && from <= size && bytes <= size - from)
      out.assign(p + from, p + from + bytes);
    JS_FreeValue(own->cx, buffer);
  }
  JS_FreeValue(own->cx, a), JS_FreeValue(own->cx, g);
  return out;
}
namespace {
std::vector<double> extract_f64_result(JSContext* cx, JSValue out,
                                       std::string& trouble,
                                       const std::string& file) {
  if (JS_IsException(out)) {
    JSValue e = JS_GetException(cx);
    if (trouble.empty()) {
      const char* s = JS_ToCString(cx, e);
      trouble = std::string("the sketch ") + file + ": " + (s ? s : "?");
      std::fprintf(stderr, "%s\n", trouble.c_str());
      JS_FreeCString(cx, s);
    }
    JS_FreeValue(cx, e);
    return {};
  }
  size_t at = 0, bytes = 0, unit = 0, size = 0;
  JSValue buffer = JS_GetTypedArrayBuffer(cx, out, &at, &bytes, &unit);
  std::vector<double> all;
  if (JS_IsException(buffer)) {
    JS_FreeValue(cx, JS_GetException(cx));
  } else {
    if (const uint8_t* data = JS_GetArrayBuffer(cx, &size, buffer);
        data && unit == sizeof(double) && at <= size && bytes <= size - at) {
      all.resize(bytes / sizeof(double));
      if (!all.empty())
        std::memcpy(all.data(), data + at, all.size() * sizeof(double));
    }
    JS_FreeValue(cx, buffer);
  }
  JS_FreeValue(cx, out);
  return all;
}

template <size_t N>
JSValue make_rows_array(JSContext* cx,
                        const std::vector<std::array<double, N>>& rows) {
  JSValue outer = JS_NewArray(cx);
  for (size_t i = 0; i < rows.size(); ++i) {
    JSValue inner = JS_NewArray(cx);
    for (size_t j = 0; j < N; ++j)
      JS_SetPropertyUint32(cx, inner, (uint32_t)j,
                           JS_NewFloat64(cx, rows[i][j]));
    JS_SetPropertyUint32(cx, outer, (uint32_t)i, inner);
  }
  return outer;
}

JSValue make_params_object(JSContext* cx,
                           const std::map<std::string, double>& nums,
                           const std::map<std::string, std::string>& words) {
  JSValue k = JS_NewObject(cx);
  for (const auto& [name, v] : nums)
    JS_SetPropertyStr(cx, k, name.c_str(), JS_NewFloat64(cx, v));
  for (const auto& [name, s] : words)
    JS_SetPropertyStr(cx, k, name.c_str(),
                      JS_NewStringLen(cx, s.data(), s.size()));
  return k;
}

std::vector<double> call_global_numbers(JSRuntime* rt, JSContext* cx,
                                        std::string& trouble,
                                        const std::string& file,
                                        const char* name, int argc,
                                        JSValue* argv, int timeoutMs = 2000) {
  JS_UpdateStackTop(rt);
  SketchTimeout guard(rt, timeoutMs);
  JSValue g = JS_GetGlobalObject(cx);
  JSValue fn = JS_GetPropertyStr(cx, g, name);
  JSValue out = JS_IsFunction(cx, fn) ? JS_Call(cx, fn, g, argc, argv)
                                      : JS_UNDEFINED;
  for (int i = 0; i < argc; ++i) JS_FreeValue(cx, argv[i]);
  JS_FreeValue(cx, fn), JS_FreeValue(cx, g);
  return extract_f64_result(cx, out, trouble, file);
}
}  // namespace

int Script::most() {
  if (!own->sketch || !ok()) return 0;
  JS_UpdateStackTop(own->rt);
  JSValue g = JS_GetGlobalObject(own->cx);
  JSValue fn = JS_GetPropertyStr(own->cx, g, "__most");
  JSValue v = JS_IsFunction(own->cx, fn) ? JS_Call(own->cx, fn, g, 0, nullptr)
                                         : JS_UNDEFINED;
  int32_t out = 0;
  if (JS_IsException(v))
    JS_FreeValue(own->cx, JS_GetException(own->cx));
  else
    JS_ToInt32(own->cx, &out, v);
  JS_FreeValue(own->cx, v), JS_FreeValue(own->cx, fn), JS_FreeValue(own->cx, g);
  return (int)out;
}
std::string Script::shape() {
  if (!own->sketch || !ok()) return "";
  JS_UpdateStackTop(own->rt);
  JSValue g = JS_GetGlobalObject(own->cx);
  JSValue fn = JS_GetPropertyStr(own->cx, g, "__shape");
  JSValue v = JS_IsFunction(own->cx, fn) ? JS_Call(own->cx, fn, g, 0, nullptr)
                                         : JS_UNDEFINED;
  std::string out;
  if (JS_IsException(v)) {
    JS_FreeValue(own->cx, JS_GetException(own->cx));
  } else if (!JS_IsUndefined(v)) {
    if (const char* s = JS_ToCString(own->cx, v))
      out = s, JS_FreeCString(own->cx, s);
  }
  JS_FreeValue(own->cx, v), JS_FreeValue(own->cx, fn), JS_FreeValue(own->cx, g);
  return out;
}
bool Script::flat() {
  if (!own->sketch || !ok()) return false;
  JS_UpdateStackTop(own->rt);
  JSValue g = JS_GetGlobalObject(own->cx);
  JSValue v = JS_GetPropertyStr(own->cx, g, "__2d");
  bool out = false;
  if (JS_IsException(v))
    JS_FreeValue(own->cx, JS_GetException(own->cx));
  else
    out = JS_ToBool(own->cx, v) > 0;
  JS_FreeValue(own->cx, v), JS_FreeValue(own->cx, g);
  return out;
}
float Script::density() {
  if (!own->sketch || !ok()) return 1.f;
  JS_UpdateStackTop(own->rt);
  JSValue g = JS_GetGlobalObject(own->cx);
  JSValue fn = JS_GetPropertyStr(own->cx, g, "pixelDensity");
  JSValue v = JS_IsFunction(own->cx, fn) ? JS_Call(own->cx, fn, g, 0, nullptr)
                                         : JS_UNDEFINED;
  double out = 1.0;
  if (JS_IsException(v))
    JS_FreeValue(own->cx, JS_GetException(own->cx));
  else
    JS_ToFloat64(own->cx, &out, v);
  JS_FreeValue(own->cx, v), JS_FreeValue(own->cx, fn), JS_FreeValue(own->cx, g);
  return std::isfinite(out) && out > 0.0 ? (float)out : 1.f;
}
int Script::width() {
  if (!own->sketch || !ok()) return 0;
  JS_UpdateStackTop(own->rt);
  JSValue g = JS_GetGlobalObject(own->cx);
  JSValue v = JS_GetPropertyStr(own->cx, g, "width");
  int32_t out = 0;
  if (JS_IsException(v))
    JS_FreeValue(own->cx, JS_GetException(own->cx));
  else
    JS_ToInt32(own->cx, &out, v);
  JS_FreeValue(own->cx, v), JS_FreeValue(own->cx, g);
  return (int)out;
}
int Script::height() {
  if (!own->sketch || !ok()) return 0;
  JS_UpdateStackTop(own->rt);
  JSValue g = JS_GetGlobalObject(own->cx);
  JSValue v = JS_GetPropertyStr(own->cx, g, "height");
  int32_t out = 0;
  if (JS_IsException(v))
    JS_FreeValue(own->cx, JS_GetException(own->cx));
  else
    JS_ToInt32(own->cx, &out, v);
  JS_FreeValue(own->cx, v), JS_FreeValue(own->cx, g);
  return (int)out;
}
std::vector<int> Script::lines() const {
  std::vector<int> all;
  for (const SketchLine& l : own->lines) all.push_back(l.line);
  return all;
}
std::vector<double> Script::paints(int frame, int had, int pic) {
  JSValue argv[3] = {JS_NewInt32(own->cx, frame), JS_NewInt32(own->cx, had),
                     JS_NewInt32(own->cx, pic)};
  // Scale timeout when seeking multiple frames so dense p5.js/Dwitter loops
  // don't trip the single-frame infinite-loop guard.
  const int steps = std::max(1, frame - (had >= 0 ? had : -1));
  const int budget =
      own->timeoutMs > 0
          ? std::min(30000, own->timeoutMs + (steps - 1) * 150)
          : 0;
  return call_global_numbers(own->rt, own->cx, own->trouble, own->file,
                             "__paints", 3, argv, budget);
}
void Script::set_host_context(int layerId, double timeSec, double startSec,
                              double fps, double wide, double high,
                              double duration, double px) {
  if (!own->cx) return;
  JS_UpdateStackTop(own->rt);
  JSValue g = JS_GetGlobalObject(own->cx);
  JSValue k = JS_NewObject(own->cx);
  JS_SetPropertyStr(own->cx, k, "id", JS_NewInt32(own->cx, layerId));
  JS_SetPropertyStr(own->cx, k, "time", JS_NewFloat64(own->cx, timeSec));
  JS_SetPropertyStr(own->cx, k, "start", JS_NewFloat64(own->cx, startSec));
  JS_SetPropertyStr(own->cx, k, "fps", JS_NewFloat64(own->cx, fps));
  JS_SetPropertyStr(own->cx, k, "wide", JS_NewFloat64(own->cx, wide));
  JS_SetPropertyStr(own->cx, k, "high", JS_NewFloat64(own->cx, high));
  JS_SetPropertyStr(own->cx, k, "round", JS_NewFloat64(own->cx, duration));
  JS_SetPropertyStr(own->cx, k, "px", JS_NewFloat64(own->cx, px));
  JS_SetPropertyStr(own->cx, g, "__hostK", k);
  JS_SetPropertyStr(own->cx, g, "__hostT", JS_NewFloat64(own->cx, timeSec));
  JS_FreeValue(own->cx, g);
}
void Script::set_host_params(
    const std::map<std::string, double>& numbers,
    const std::map<std::string, std::string>& words) {
  if (!own->cx) return;
  JS_UpdateStackTop(own->rt);
  JSValue g = JS_GetGlobalObject(own->cx);
  JSValue p = JS_NewObject(own->cx);
  const auto bind = [&](const std::string& name, JSValue val) {
    JS_SetPropertyStr(own->cx, p, name.c_str(), JS_DupValue(own->cx, val));
    JSAtom atom = JS_NewAtom(own->cx, name.c_str());
    if (own->hostParamKeys.count(name) || JS_HasProperty(own->cx, g, atom) == 0) {
      own->hostParamKeys.insert(name);
      JS_SetProperty(own->cx, g, atom, val);
    } else {
      JS_FreeValue(own->cx, val);
    }
    JS_FreeAtom(own->cx, atom);
  };
  for (const auto& [name, v] : numbers)
    bind(name, JS_NewFloat64(own->cx, v));
  for (const auto& [name, s] : words)
    bind(name, JS_NewStringLen(own->cx, s.data(), s.size()));
  JS_SetPropertyStr(own->cx, g, "params", p);
  JS_FreeValue(own->cx, g);
}
std::vector<double> Script::paints_live(int frame, double timeSec) {
  JSValue argv[2] = {JS_NewInt32(own->cx, frame),
                     JS_NewFloat64(own->cx, timeSec)};
  return call_global_numbers(own->rt, own->cx, own->trouble, own->file,
                             "__live_paints", 2, argv, own->timeoutMs);
}
int Script::relate_arity() {
  if (!own->cx || !ok()) return 0;
  JS_UpdateStackTop(own->rt);
  JSValue g = JS_GetGlobalObject(own->cx);
  JSValue fn = JS_GetPropertyStr(own->cx, g, "__relate");
  JSValue rel = JS_IsFunction(own->cx, fn) ? JS_Call(own->cx, fn, g, 0, nullptr)
                                           : JS_UNDEFINED;
  int32_t len = 0;
  if (JS_IsException(rel)) {
    JS_FreeValue(own->cx, JS_GetException(own->cx));
  } else if (!JS_IsUndefined(rel) && !JS_IsNull(rel)) {
    JSValue l = JS_GetPropertyStr(own->cx, rel, "length");
    if (JS_IsException(l))
      JS_FreeValue(own->cx, JS_GetException(own->cx));
    else
      JS_ToInt32(own->cx, &len, l);
    JS_FreeValue(own->cx, l);
  }
  JS_FreeValue(own->cx, rel), JS_FreeValue(own->cx, fn),
      JS_FreeValue(own->cx, g);
  return (int)len;
}
bool Script::has_force() {
  if (!own->cx || !ok()) return false;
  JS_UpdateStackTop(own->rt);
  JSValue g = JS_GetGlobalObject(own->cx);
  JSValue v = JS_GetPropertyStr(own->cx, g, "force");
  const bool yes = JS_IsFunction(own->cx, v);
  JS_FreeValue(own->cx, v), JS_FreeValue(own->cx, g);
  return yes;
}
std::vector<double> Script::call_relates(
    const std::vector<std::array<double, 14>>& rows, double t,
    const std::map<std::string, double>& nums,
    const std::map<std::string, std::string>& words, int rel, size_t frame,
    bool awake) {
  if (!own->cx || !ok()) return {};
  JS_UpdateStackTop(own->rt);
  JSValue argv[6] = {make_rows_array(own->cx, rows),
                     JS_NewFloat64(own->cx, t),
                     make_params_object(own->cx, nums, words),
                     JS_NewInt32(own->cx, rel),
                     JS_NewFloat64(own->cx, (double)frame),
                     JS_NewBool(own->cx, awake)};
  return call_global_numbers(own->rt, own->cx, own->trouble, own->file,
                             "__relates", 6, argv, own->timeoutMs);
}
std::vector<double> Script::call_forces(
    const std::vector<std::array<double, 18>>& rows, double t,
    const std::map<std::string, double>& nums,
    const std::map<std::string, std::string>& words, int rel, size_t frame,
    bool awake) {
  if (!own->cx || !ok()) return {};
  JS_UpdateStackTop(own->rt);
  JSValue argv[6] = {make_rows_array(own->cx, rows),
                     JS_NewFloat64(own->cx, t),
                     make_params_object(own->cx, nums, words),
                     JS_NewInt32(own->cx, rel),
                     JS_NewFloat64(own->cx, (double)frame),
                     JS_NewBool(own->cx, awake)};
  return call_global_numbers(own->rt, own->cx, own->trouble, own->file,
                             "__forces", 6, argv, own->timeoutMs);
}
void Script::call_asleep(int rel, size_t frame) {
  if (!own->cx || !ok()) return;
  JSValue argv[2] = {JS_NewInt32(own->cx, rel),
                     JS_NewFloat64(own->cx, (double)frame)};
  call_global_numbers(own->rt, own->cx, own->trouble, own->file, "__asleep", 2,
                      argv, own->timeoutMs);
}
std::vector<double> Script::numbers(const std::string& js) {
  JS_UpdateStackTop(
      own->rt);  // (asked on whichever thread asks: a question's isolate may
                 // work out a relation the hand's has not, as anime_ease below)
  SketchTimeout guard(own->rt, own->timeoutMs);
  JSValue out =
      JS_Eval(own->cx, js.c_str(), js.size(), "sketch", JS_EVAL_TYPE_GLOBAL);
  return extract_f64_result(own->cx, out, own->trouble, own->file);
}

// ---------------------------------------------------------------------------
// Script::ask(): calls each() for one copy, reading the result into a
// ScriptCopy.  Used by copies() for the per-copy path.
// ---------------------------------------------------------------------------

ScriptCopy Script::ask(
    int i, int n, double t,
    const ScriptCopy&
        at) {  // (each(), the parameters as last told; at: where this copy lies
               // so far, its fifth: one object, told again for each copy)
  ScriptCopy c;
  JSContext* cx = own->cx;
  if (!JS_IsFunction(cx, own->each)) return c;
  JS_UpdateStackTop(own->rt);
  if (own->said[0] == JS_ATOM_NULL)
    for (int k = 0; k < 27; ++k)
      own->said[k] = JS_NewAtom(cx, script_copy_names[k]);
  const double atVals[12] = {at.x,        at.y,       at.z,       at.size,
                             at.rotate,   at.rotate_x, at.rotate_y, at.colour,
                             at.opacity,  at.scale_x, at.scale_y, at.scale_z};
  for (int k = 0; k < 12; ++k)
    JS_SetProperty(cx, own->at, own->said[k], JS_NewFloat64(cx, atVals[k]));
  JSValue args[5] = {JS_NewInt32(cx, i), JS_NewInt32(cx, n),
                     JS_NewFloat64(cx, t), JS_DupValue(cx, own->parameters),
                     JS_DupValue(cx, own->at)};
  JSValue out = JS_Call(cx, own->each, JS_UNDEFINED, 5, args);
  JS_FreeValue(cx, args[3]), JS_FreeValue(cx, args[4]);
  if (JS_IsException(out)) {
    JSValue e = JS_GetException(cx);
    const char* s = JS_ToCString(cx, e);
    own->trouble = std::string("each() threw: ") + (s ? s : "?");
    JS_FreeCString(cx, s), JS_FreeValue(cx, e);
    return c;
  }
  if (!JS_IsObject(out)) {
    JS_FreeValue(cx, out);
    return c;
  }
  double* const to[16] = {
      &c.x,        &c.y,        &c.z,      &c.size,           &c.rotate,
      &c.rotate_x, &c.rotate_y, &c.colour, &c.opacity,        &c.scale_x,
      &c.scale_y,  &c.scale_z,  &c.mass,   &c.gravity_factor, &c.restitution,
      &c.friction};
  for (int k = 0; k < 16; ++k) {
    JSValue v = JS_GetProperty(cx, out, own->said[k]);
    if (JS_IsNumber(v)) JS_ToFloat64(cx, to[k], v);
    JS_FreeValue(cx, v);
  }
  const auto read_vec3 = [&](JSAtom prop, double& vx, double& vy, double& vz) {
    JSValue arr = JS_GetProperty(cx, out, prop);
    if (JS_IsNumber(arr)) {
      JS_ToFloat64(cx, &vz, arr);
    } else if (JS_IsObject(arr)) {
      double* const ptrs[3] = {&vx, &vy, &vz};
      for (uint32_t k = 0; k < 3; ++k) {
        JSValue v = JS_GetPropertyUint32(cx, arr, k);
        if (JS_IsNumber(v)) JS_ToFloat64(cx, ptrs[k], v);
        JS_FreeValue(cx, v);
      }
    }
    JS_FreeValue(cx, arr);
  };
  read_vec3(own->said[16], c.force_x, c.force_y, c.force_z);
  read_vec3(own->said[20], c.impulse_x, c.impulse_y, c.impulse_z);
  read_vec3(own->said[21], c.torque_x, c.torque_y, c.torque_z);
  read_vec3(own->said[22], c.vel_x, c.vel_y, c.vel_z);
  {
    JSValue ld = JS_GetProperty(cx, out, own->said[23]);
    if (JS_IsNumber(ld)) JS_ToFloat64(cx, &c.linear_damping, ld);
    JS_FreeValue(cx, ld);
    JSValue ad = JS_GetProperty(cx, out, own->said[24]);
    if (JS_IsNumber(ad)) JS_ToFloat64(cx, &c.angular_damping, ad);
    JS_FreeValue(cx, ad);
    JSValue sh = JS_GetProperty(cx, out, own->said[25]);
    if (JS_IsString(sh)) {
      if (const char* s = JS_ToCString(cx, sh)) {
        if (std::strcmp(s, "sphere") == 0 || std::strcmp(s, "ball") == 0)
          c.physics_shape = 1;
        else if (std::strcmp(s, "capsule") == 0)
          c.physics_shape = 2;
        else if (std::strcmp(s, "box") == 0)
          c.physics_shape = 3;
        else if (std::strcmp(s, "hull") == 0)
          c.physics_shape = 4;
        JS_FreeCString(cx, s);
      }
    }
    JS_FreeValue(cx, sh);
    JSValue p3 = JS_GetProperty(cx, out, own->said[26]);
    if (!JS_IsUndefined(p3) && !JS_IsNull(p3)) c.physics_3d = JS_ToBool(cx, p3) > 0;
    JS_FreeValue(cx, p3);
  }
  JSValue mat = JS_GetProperty(cx, out, own->said[17]);
  if (JS_IsObject(mat)) {
    for (uint32_t k = 0; k < 16; ++k) {
      JSValue v = JS_GetPropertyUint32(cx, mat, k);
      if (JS_IsNumber(v)) JS_ToFloat64(cx, &c.matrix[k], v);
      JS_FreeValue(cx, v);
    }
  }
  JS_FreeValue(cx, mat);
  double skewX = 0.0, skewY = 0.0;
  JSValue sx = JS_GetProperty(cx, out, own->said[18]);
  if (JS_IsNumber(sx)) JS_ToFloat64(cx, &skewX, sx);
  JS_FreeValue(cx, sx);
  JSValue sy = JS_GetProperty(cx, out, own->said[19]);
  if (JS_IsNumber(sy)) JS_ToFloat64(cx, &skewY, sy);
  JS_FreeValue(cx, sy);
  if ((skewX != 0.0 || skewY != 0.0) && std::isfinite(skewX) &&
      std::isfinite(skewY)) {
    constexpr double kDegToRad = 3.14159265358979323846 / 180.0;
    const double tx = std::tan(skewX * kDegToRad),
                 ty = std::tan(skewY * kDegToRad);
    if (std::isfinite(tx) && std::isfinite(ty)) {
      // Multiply c.matrix by 2D shear S(tx, ty) in column-major order.
      double m[16];
      std::copy(c.matrix, c.matrix + 16, m);
      for (int row = 0; row < 4; ++row) {
        c.matrix[0 * 4 + row] = m[0 * 4 + row] + m[1 * 4 + row] * ty;
        c.matrix[1 * 4 + row] = m[0 * 4 + row] * tx + m[1 * 4 + row];
      }
    }
  }
  JS_FreeValue(cx, out);
  return c;
}

}  // namespace motolii
