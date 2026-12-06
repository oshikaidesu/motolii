#include "document/evaluate/value_at.h"

#include <quickjs.h>
#include <sqlite3.h>

#include <cstdio>
#include <cstdlib>
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <functional>
#include <set>
#include <sstream>
#include <string>
#include <string_view>
#include <unordered_map>
#include <utility>
#include <vector>

#include "community/quickjs/script.h"
#include "document/document.h"
#include "document/scripts/scripts.h"
#include "media/live_input.h"
#include "media/midi_notes.h"
#include "media/sound_level.h"
#include "media/sound_lipsync.h"
#include "motion/easing_curves.h"
#include "motion/easing_names.h"
#include "shelf/shelf_folders.h"
#include "stage/effects/screen_fx.h"

namespace motolii {

bool doc_rows(Doc& d, char* ask,
              const std::function<void(sqlite3_stmt*)>& each) {
  sqlite3_stmt* rows = nullptr;
  bool ok = sqlite3_prepare_v2(d.file, ask, -1, &rows, nullptr) == SQLITE_OK;
  while (ok && sqlite3_step(rows) == SQLITE_ROW)
    if (each) each(rows);
  sqlite3_finalize(rows);
  sqlite3_free(ask);
  return ok;
}

void doc_clear_derived_caches(Doc& d, bool include_place_layout) {
  d.place_cache.scripted.clear();
  d.place_cache.tracks.clear();
  d.value_cache.macro_maps.clear();
  d.value_cache.macro_sources.clear();
  d.relations.drivers.clear();
  d.relations.connects.clear();
  d.relations.relationsOf.clear();
  d.look.jsonHoldersValid = false;
  if (include_place_layout) {
    d.place_cache.halves.clear();
    d.place_cache.talls.clear();
    d.place_cache.placing.clear();
  }
}

void doc_forget(Doc& d) {
  doc_core_invalidate(d);
  doc_clear_derived_caches(d, /*include_place_layout=*/true);
}

void doc_forget_keys(Doc& d, int layer) {
  doc_core_reload_layer(d, layer);
  d.value_cache.macro_maps.erase(layer);
  d.value_cache.macro_sources.erase(layer);
  // Invalidate scripted caches only for `layer`, its ancestor chain (so parent
  // CSS/flex layouts reflow live), and layers whose scripts read other layers.
  if (!d.place_cache.scripted.empty()) {
    std::set<int> drop{layer};
    int up = (int)doc_number(d, layer, "parent", 0, 0);
    for (int hop = 0; up > 0 && hop < 64 && drop.insert(up).second; ++hop)
      up = (int)doc_number(d, up, "parent", 0, 0);
    for (auto it = d.place_cache.scripted.begin();
         it != d.place_cache.scripted.end();) {
      const bool cross = [&] {
        if (drop.count(it->first)) return true;
        for (const std::string& f : script_files(it->second.from))
          if (DocScript* sc = doc_script_of(d, f); sc && sc->run && sc->run->asks())
            return true;
        return false;
      }();
      it = cross ? d.place_cache.scripted.erase(it) : std::next(it);
    }
  }
  if (!d.place_cache.tracks.empty()) {
    std::erase_if(d.place_cache.tracks, [layer](const auto& kv) {
      return std::get<0>(kv.first) == layer;
    });
  }
}

const std::vector<int>& doc_laid(Doc& d) {
  doc_core_refresh(d);
  return d.core.layer_order();
}

namespace {

// Thread-local QuickJS runtime caching compiled easing expression functions.
struct EasingJsVm {
  JSRuntime* rt = nullptr;
  JSContext* cx = nullptr;
  std::unordered_map<std::string, JSValue> compiled;
  Doc* active_doc = nullptr;
  int depth = 0;
  double current_u = 0.0;
  uint32_t ticks = 0;
  bool timed_out = false;

  EasingJsVm() = default;
  EasingJsVm(const EasingJsVm&) = delete;
  EasingJsVm& operator=(const EasingJsVm&) = delete;

  ~EasingJsVm() {
    if (cx) {
      for (auto& [_, fn] : compiled) JS_FreeValue(cx, fn);
      compiled.clear();
      JS_FreeContext(cx);
      cx = nullptr;
    }
    if (rt) {
      JS_FreeRuntime(rt);
      rt = nullptr;
    }
  }

  static int on_interrupt(JSRuntime*, void* opaque) {
    auto* vm = static_cast<EasingJsVm*>(opaque);
    if (++vm->ticks > 200u) {
      vm->timed_out = true;
      return 1;
    }
    return 0;
  }

  static JSValue js_bezier(JSContext* cx, JSValueConst, int argc,
                           JSValueConst* argv) {
    if (argc != 5) return JS_ThrowTypeError(cx, "bezier() expects 5 arguments");
    double v[5];
    for (int i = 0; i < 5; ++i)
      if (JS_ToFloat64(cx, &v[i], argv[i])) return JS_EXCEPTION;
    return JS_NewFloat64(
        cx, interp_bezier(interp_clamp(v[1], 0.0, 1.0), v[2],
                          interp_clamp(v[3], 0.0, 1.0), v[4], v[0]));
  }

  static JSValue js_way(JSContext* cx, JSValueConst, int argc,
                        JSValueConst* argv) {
    if (argc != 2 || !JS_IsString(argv[0]))
      return JS_ThrowTypeError(cx, "way() expects (name, u)");
    auto* vm = static_cast<EasingJsVm*>(JS_GetContextOpaque(cx));
    double uu = 0.0;
    if (JS_ToFloat64(cx, &uu, argv[1])) return JS_EXCEPTION;
    if (!vm || vm->depth >= 16)
      return JS_NewFloat64(cx, vm ? vm->current_u : uu);
    if (!std::isfinite(uu) || uu <= 0.0 || uu >= 1.0)
      return JS_NewFloat64(cx, uu);
    const char* raw = JS_ToCString(cx, argv[0]);
    if (!raw) return JS_EXCEPTION;
    std::string spec(raw);
    JS_FreeCString(cx, raw);
    Interp kind;
    if (interp_said(spec, &kind) == 0)
      return JS_NewFloat64(cx, interp_ease(kind, uu));
    if (!vm->active_doc) return JS_NewFloat64(cx, uu);
    const double went =
        doc_went_by(*vm->active_doc, spec, uu, uu, 1.0, 0.0, 1.0);
    if (vm->timed_out)
      return JS_ThrowInternalError(cx, "easing expression timed out");
    return JS_NewFloat64(cx, went);
  }

  static JSValue js_anime(JSContext* cx, JSValueConst, int argc,
                          JSValueConst* argv) {
    if (argc != 2 || !JS_IsString(argv[0]))
      return JS_ThrowTypeError(cx, "anime() expects (spec, u)");
    double uu = 0.0;
    if (JS_ToFloat64(cx, &uu, argv[1])) return JS_EXCEPTION;
    const char* raw = JS_ToCString(cx, argv[0]);
    if (!raw) return JS_EXCEPTION;
    std::string spec(raw);
    JS_FreeCString(cx, raw);
    static const std::string bundle =
        (doc_engine("third_party/anime") / "anime.umd.min.js").generic_string();
    std::string err;
    const double went = anime_ease(bundle, spec, uu, &err);
    if (!err.empty()) return JS_ThrowInternalError(cx, "%s", err.c_str());
    return JS_NewFloat64(cx, went);
  }

  bool ensure_init() {
    if (cx) return true;
    rt = JS_NewRuntime();
    if (!rt) return false;
    JS_SetMemoryLimit(rt, 16u * 1024u * 1024u);
    JS_SetMaxStackSize(rt, 256u * 1024u);
    JS_SetInterruptHandler(rt, &on_interrupt, this);
    cx = JS_NewContext(rt);
    if (!cx) {
      JS_FreeRuntime(rt);
      rt = nullptr;
      return false;
    }
    JS_SetContextOpaque(cx, this);
    JSValue global = JS_GetGlobalObject(cx);
    JS_SetPropertyStr(cx, global, "bezier",
                      JS_NewCFunction(cx, &js_bezier, "bezier", 5));
    JS_SetPropertyStr(cx, global, "way",
                      JS_NewCFunction(cx, &js_way, "way", 2));
    JS_SetPropertyStr(cx, global, "easing",
                      JS_NewCFunction(cx, &js_way, "easing", 2));
    JS_SetPropertyStr(cx, global, "anime",
                      JS_NewCFunction(cx, &js_anime, "anime", 2));
    JS_FreeValue(cx, global);
    static constexpr const char kPrelude[] =
        "var pow = Math.pow, power = Math.pow, exp = Math.exp,"
        " cos = Math.cos, sin = Math.sin, tan = Math.tan,"
        " asin = Math.asin, acos = Math.acos, atan = Math.atan, atan2 = Math.atan2,"
        " sinh = Math.sinh, cosh = Math.cosh, tanh = Math.tanh,"
        " abs = Math.abs, sqrt = Math.sqrt, floor = Math.floor,"
        " ceil = Math.ceil, ceiling = Math.ceil, round = Math.round,"
        " min = Math.min, max = Math.max, log = Math.log, ln = Math.log,"
        " log10 = Math.log10, log2 = Math.log2, hypot = Math.hypot,"
        " sign = Math.sign, PI = Math.PI;"
        "function pi() { return Math.PI; }"
        "pi.valueOf = function() { return Math.PI; };"
        "function clamp(x, a, b) {"
        " var lo = a < b ? a : b, hi = a < b ? b : a;"
        " return Number.isFinite(x) ? (x < lo ? lo : x > hi ? hi : x) : lo;"
        "}"
        "function mod(a, b) { return b === 0 ? 0 : a % b; }";
    JSValue res = JS_Eval(cx, kPrelude, sizeof(kPrelude) - 1, "<easing>",
                          JS_EVAL_TYPE_GLOBAL);
    if (JS_IsException(res)) {
      JS_FreeValue(cx, JS_GetException(cx));
      JS_FreeValue(cx, res);
      JS_FreeContext(cx);
      JS_FreeRuntime(rt);
      cx = nullptr;
      rt = nullptr;
      return false;
    }
    JS_FreeValue(cx, res);
    return true;
  }

  std::string take_exception() {
    JSValue exc = JS_GetException(cx);
    std::string msg = timed_out ? "easing expression timed out" : "";
    if (msg.empty()) {
      const char* s = JS_ToCString(cx, exc);
      msg = s ? s : "easing expression error";
      if (s) JS_FreeCString(cx, s);
    }
    JS_FreeValue(cx, exc);
    return msg;
  }

  JSValue compile(const std::string& expression, std::string& err) {
    if (depth == 1 && compiled.size() >= 1024) {
      for (auto& [_, fn] : compiled) JS_FreeValue(cx, fn);
      compiled.clear();
    }
    if (const auto it = compiled.find(expression); it != compiled.end())
      return JS_DupValue(cx, it->second);
    const std::string wrapped =
        "(function(u, t, d, a, b, p1, p2, p3, p4){\nreturn (\n" + expression +
        "\n);\n})";
    JSValue fn = JS_Eval(cx, wrapped.c_str(), wrapped.size(), "<easing>",
                         JS_EVAL_TYPE_GLOBAL);
    if (JS_IsException(fn)) {
      err = take_exception();
      return JS_EXCEPTION;
    }
    if (!JS_IsFunction(cx, fn)) {
      JS_FreeValue(cx, fn);
      err = "invalid easing expression";
      return JS_EXCEPTION;
    }
    compiled.emplace(expression, JS_DupValue(cx, fn));
    return fn;
  }
};

EasingJsVm& easing_js_vm() {
  static thread_local EasingJsVm vm;
  return vm;
}

}  // namespace

bool doc_easing_has_named(Doc& d, const std::string& name) {
  doc_core_refresh(d);
  if (d.core.find_easing(name) != nullptr) return true;
  for (const auto& one : named_ways)
    if (name == one.name) return true;
  return false;
}

bool doc_easing_eval(Doc& d, const std::string& expression, double u, double t,
                     double length, double a, double b, const double* p,
                     double& out, std::string* error) {
  EasingJsVm& vm = easing_js_vm();
  if (!vm.ensure_init()) {
    const std::string msg = "failed to initialize easing JS runtime";
    if (error) *error = msg;
    d.error = msg;
    return false;
  }
  struct Guard {
    EasingJsVm& vm;
    Doc* prev_doc;
    double prev_u;
    Guard(EasingJsVm& v, Doc* doc, double u_val)
        : vm(v), prev_doc(v.active_doc), prev_u(v.current_u) {
      ++vm.depth;
      vm.active_doc = doc;
      vm.current_u = u_val;
    }
    ~Guard() {
      vm.active_doc = prev_doc;
      vm.current_u = prev_u;
      --vm.depth;
    }
  } guard{vm, &d, u};
  if (vm.depth > 16) return out = a, true;
  if (vm.depth == 1) {
    vm.ticks = 0;
    vm.timed_out = false;
    JS_UpdateStackTop(vm.rt);
  }
  std::string err;
  JSValue fn = vm.compile(expression, err);
  if (JS_IsException(fn)) {
    if (error) *error = err;
    d.error = err;
    return false;
  }
  JSValue args[9] = {
      JS_NewFloat64(vm.cx, u),
      JS_NewFloat64(vm.cx, t),
      JS_NewFloat64(vm.cx, length),
      JS_NewFloat64(vm.cx, a),
      JS_NewFloat64(vm.cx, b),
      JS_NewFloat64(vm.cx, p ? p[0] : 0.0),
      JS_NewFloat64(vm.cx, p ? p[1] : 0.0),
      JS_NewFloat64(vm.cx, p ? p[2] : 0.0),
      JS_NewFloat64(vm.cx, p ? p[3] : 0.0),
  };
  JSValue res = JS_Call(vm.cx, fn, JS_UNDEFINED, 9, args);
  JS_FreeValue(vm.cx, fn);
  if (JS_IsException(res)) {
    const std::string msg = vm.take_exception();
    if (error) *error = msg;
    d.error = msg;
    return false;
  }
  double val = 0.0;
  const bool nullish = JS_IsNull(res) || JS_IsUndefined(res);
  const bool conv_err = !nullish && JS_ToFloat64(vm.cx, &val, res) != 0;
  JS_FreeValue(vm.cx, res);
  if (conv_err) {
    const std::string msg = vm.take_exception();
    if (error) *error = msg;
    d.error = msg;
    return false;
  }
  if (nullish || !std::isfinite(val)) {
    const std::string msg = "easing expression returned non-finite value";
    if (error) *error = msg;
    d.error = msg;
    return false;
  }
  out = val;
  return true;
}

double doc_went_by(Doc& d, const std::string& own, double u, double t,
                   double length, double a, double b) {
  std::istringstream said(own);
  std::string easing;
  double p[4] = {0, 0, 0, 0};
  said >> easing;
  for (double& one : p) said >> one;
  doc_core_refresh(d);
  if (const std::string* expr = d.core.find_easing(easing)) {
    double out = a;
    return doc_easing_eval(d, *expr, u, t, length, a, b, p, out) ? out : a;
  }
  for (const auto& one : named_ways) {
    if (easing == one.name) {
      double f = 0.0;
      return doc_easing_eval(d, one.goes, u, t, length, 0.0, 1.0, p, f)
                 ? a + (b - a) * f
                 : a;
    }
  }
  return a;
}

namespace {

const core::Property* doc_prop_of(Doc& d, int layer, const char* name) {
  doc_note_used(d.build_track, layer, name);
  if (d.solver.reading) d.solver.reading->insert(layer);
  if (!name || !*name) return nullptr;
  return doc_core_prop(d, layer, std::string_view(name));
}

double doc_prop_at(Doc& d, const core::Property& p, double at,
                   double otherwise) {
  if (!p.hasNumeric) return otherwise;
  if (p.keyframes.empty()) return p.number;
  const auto& kfs = p.keyframes;
  if (!std::isfinite(at) || kfs.size() == 1 || at <= kfs.front().time)
    return kfs.front().value;
  double on = 0.0;
  if (at > kfs.back().time &&
      (p.loop == "cycle" || p.loop == "pingpong" || p.loop == "offset")) {
    const double span = kfs.back().time - kfs.front().time;
    if (span > 1e-9) {
      const double rounds = std::floor((at - kfs.front().time) / span),
                   left = at - kfs.front().time - rounds * span;
      at = p.loop == "pingpong" && std::fmod(rounds, 2.0) != 0.0
               ? kfs.back().time - left
               : kfs.front().time + left;
      if (p.loop == "offset")
        on = rounds * (kfs.back().value - kfs.front().value);
    }
  }
  if (!std::isfinite(at) || at <= kfs.front().time)
    return kfs.front().value + on;
  if (at >= kfs.back().time) return kfs.back().value + on;
  const auto upper = std::upper_bound(
      kfs.begin(), kfs.end(), at,
      [](double t, const core::Keyframe& kf) { return t < kf.time; });
  if (upper == kfs.begin()) return kfs.front().value + on;
  if (upper == kfs.end()) return kfs.back().value + on;
  const size_t i = (size_t)(upper - kfs.begin()) - 1;
  const core::Keyframe& a = kfs[i];
  const core::Keyframe& b = kfs[i + 1];
  const double span = b.time - a.time;
  const double u = span > 0.0 ? (at - a.time) / span : 0.0;
  if (a.ownEasing.empty())
    return a.value +
           (b.value - a.value) * interp_ease(doc_core_key_interp(a), u) + on;
  return doc_went_by(d, a.ownEasing, u, at - a.time, span, a.value, b.value) +
         on;
}

double doc_stepped_count(Doc& d, int layer, size_t keyCount, double at) {
  if (keyCount < 2 || !layer) return at;
  at = doc_element_now(d, layer, at);
  const core::Property* rate = doc_prop_of(d, layer, "frame_rate");
  if (!rate || !rate->hasNumeric) return at;
  const double r = rate->key_value(0);
  if (!(r > 0.0)) return at;
  const core::Property* from = doc_prop_of(d, layer, "start");
  const double start = (from && from->hasNumeric) ? from->key_value(0) : 0.0;
  return at <= start ? at : start + std::floor((at - start) * r + 1e-9) / r;
}

// Returns the nearest ancestor of `layer` that is a nested element (see
// doc_element_add), or 0 if there is none.
int doc_element_above(Doc& d, int layer) {
  for (int p = layer, n = 0; p && n < 64; ++n) {
    const core::Property* up = doc_prop_of(d, p, "parent");
    p = (up && up->hasNumeric) ? (int)up->key_value(0) : 0;
    if (const core::Property* was =
            p ? doc_prop_of(d, p, "element_length") : nullptr;
        was && was->hasNumeric && was->key_value(0) > 0.0)
      return p;
  }
  return 0;
}
// Maps stage time `at` to the time inside nested element `el`, which may be
// shorter or longer than the element's original length. The intro and outro
// keep their original timing. The middle is held, stretched, looped, or looped
// and stretched, according to the `retime` property. After the end the clock is
// blank. Follows Alight Motion's Re-timing and the at() function of NestedClock
// in AbsentMotion's NestedScenes.kt (Apache-2.0, Copyright 2026 The
// AbsentMotion authors). Times are in seconds and are not rounded to frame
// centers. Freeze holds the center of the last frame
// middle() does, rather than the time just after the scene end. Returns -1e9
// when the element is not visible at `at` (the Blank method).
double doc_element_clock(Doc& d, int el, double at) {
  const auto propAt0 = [&](const char* prop, double def) {
    const core::Property* p = doc_prop_of(d, el, prop);
    return p ? doc_prop_at(d, *p, 0.0, def) : def;
  };
  const double origin = doc_number(d, el, "start", 0, 0),
               scene_end = propAt0("element_length", 0.0);
  const double lasts = propAt0("duration", -1.0),
               layer_end = lasts >= 0.0 ? lasts : scene_end;
  const std::string method = doc_word(d, el, "retime");
  const double local = at - origin;
  if (method == "blank") return local < scene_end ? at : -1e9;
  const double intro = std::clamp(propAt0("retime_in", 0.0), 0.0, scene_end),
               out = propAt0("retime_out", 0.0);
  const double outro =
                   out > 0.0 ? std::clamp(out, intro, scene_end) : scene_end,
               outro_start = layer_end - (scene_end - outro),
               room = outro_start - intro, span = outro - intro;
  double mapped = local;
  if (local >= outro_start)
    mapped = outro + local - outro_start;
  else if (local >= intro) {
    const double into = local - intro;
    if (method == "stretch" && room > 0.0)
      mapped = intro + into * span / room;
    else if (method == "loop")
      mapped = intro + (span > 0.0 ? std::fmod(into, span) : 0.0);
    else if (method == "loop_stretch" && span > 0.0 && room > 0.0) {
      const double each = room / std::max(1.0, std::round(room / span));
      mapped = intro + std::fmod(into, each) * span / each;
    } else {
      // Freeze, the default method for a new element.
      const double fps = d.stage ? screen_rate(*d.stage) : 60.0,
                   held = (std::ceil(outro * fps - 1e-9) - 0.5) / fps;
      mapped = into < span ? intro + into : std::max(intro, held);
    }
  }
  return origin + mapped;
}
}  // namespace

double doc_element_now(Doc& d, int layer, double at) {
  const int el = layer ? doc_element_above(d, layer) : 0;
  return el ? doc_element_clock(d, el, at) : at;
}

double doc_stepped(Doc& d, int layer, const DocKeys& k, double at) {
  return doc_stepped_count(d, layer, k.at.size(), at);
}

namespace {
// Returns the macro target driving `name` on `layer` from its `macro_map` word
// ("<slot> <prop> <lo> <hi>" per line), or nullptr when unmapped.
const DocValueCache::MacroTarget* doc_macro_target(Doc& d, int layer,
                                                   const char* name) {
  if (layer <= 0 || !name || std::strncmp(name, "macro_", 6) == 0)
    return nullptr;
  auto it = d.value_cache.macro_maps.find(layer);
  if (it == d.value_cache.macro_maps.end()) {
    std::unordered_map<std::string, DocValueCache::MacroTarget,
                       DocValueCache::NameHash, std::equal_to<>>
        parsed;
    const std::string raw = doc_word(d, layer, "macro_map");
    if (!raw.empty()) {
      std::istringstream lines(raw);
      for (std::string line; std::getline(lines, line);) {
        std::istringstream in(line);
        int slot = 0;
        std::string prop;
        double lo = 0.0, hi = 1.0;
        if ((in >> slot >> prop >> lo >> hi) && slot >= 1 && slot <= 8 &&
            !prop.empty() && prop.rfind("macro_", 0) != 0) {
          parsed[std::move(prop)] = {slot, lo, hi};
        }
      }
    }
    it = d.value_cache.macro_maps.emplace(layer, std::move(parsed)).first;
  }
  const auto found = it->second.find(std::string_view(name));
  return found == it->second.end() ? nullptr : &found->second;
}

// Parses `macro_sources` word property once per layer into 8 slot descriptors.
const DocValueCache::MacroSource& doc_macro_source(Doc& d, int layer,
                                                   int slot) {
  static const DocValueCache::MacroSource kDefault{};
  if (layer <= 0 || slot < 1 || slot > 8) return kDefault;
  auto it = d.value_cache.macro_sources.find(layer);
  if (it == d.value_cache.macro_sources.end()) {
    std::array<DocValueCache::MacroSource, 8> parsed{};
    const std::string raw = doc_word(d, layer, "macro_sources");
    if (!raw.empty()) {
      std::istringstream lines(raw);
      for (std::string line; std::getline(lines, line);) {
        std::istringstream in(line);
        int s = 0;
        std::string kind;
        if (!(in >> s >> kind) || s < 1 || s > 8) continue;
        DocValueCache::MacroSource src;
        if (kind == "wave") {
          src.kind = DocValueCache::MacroSource::kWave;
          src.sub = "sine";
          src.a = 1.0;
          src.b = 0.0;
          in >> src.sub >> src.a >> src.b;
        } else if (kind == "audio") {
          src.kind = DocValueCache::MacroSource::kAudio;
          src.ref = 0;
          src.a = 1.5;
          src.b = 0.05;
          in >> src.ref >> src.a >> src.b;
        } else if (kind == "midi") {
          src.kind = DocValueCache::MacroSource::kMidi;
          src.sub = "vel";
          src.ref = -1;
          in >> src.sub >> src.ref;
          std::string rest;
          std::getline(in, rest);
          const size_t first = rest.find_first_not_of(" \t\r");
          if (first != std::string::npos) src.path = rest.substr(first);
        } else if (kind == "layer") {
          src.kind = DocValueCache::MacroSource::kLayer;
          src.ref = 0;
          src.sub = "rotate";
          src.a = 0.0;
          src.b = 1.0;
          in >> src.ref >> src.sub >> src.a >> src.b;
        } else if (kind == "osc") {
          src.kind = DocValueCache::MacroSource::kOsc;
          src.path = "/slider/1";
          src.a = 0.0;
          src.b = 1.0;
          in >> src.path >> src.a >> src.b;
        } else if (kind == "lipsync") {
          src.kind = DocValueCache::MacroSource::kLipsync;
          src.ref = 0;
          src.sub = "open";
          src.a = 1.5;
          in >> src.ref >> src.sub >> src.a;
        } else {
          src.kind = DocValueCache::MacroSource::kKnob;
        }
        parsed[(size_t)(s - 1)] = std::move(src);
      }
    }
    it = d.value_cache.macro_sources.emplace(layer, std::move(parsed)).first;
  }
  return it->second[(size_t)(slot - 1)];
}

double macro_hash01(int64_t n) {
  uint64_t x = (uint64_t)n * 0x9e3779b97f4a7c15ULL;
  x = (x ^ (x >> 30)) * 0xbf58476d1ce4e5b9ULL;
  x = (x ^ (x >> 27)) * 0x94d049bb133111ebULL;
  x = x ^ (x >> 31);
  return (double)(x >> 11) * (1.0 / (double)(1ULL << 53));
}

double eval_wave_signal(const std::string& shape, double hz, double phase,
                        double at) {
  const double t = at * hz + phase;
  const double f = t - std::floor(t);
  if (shape == "tri") return 1.0 - std::fabs(2.0 * f - 1.0);
  if (shape == "saw") return f;
  if (shape == "square") return f < 0.5 ? 1.0 : 0.0;
  if (shape == "noise") {
    const int64_t i = (int64_t)std::floor(t);
    const double u = f * f * (3.0 - 2.0 * f);
    return macro_hash01(i) * (1.0 - u) + macro_hash01(i + 1) * u;
  }
  constexpr double kTwoPi = 6.28318530717958647692;
  return 0.5 + 0.5 * std::sin(kTwoPi * t);
}

double eval_audio_layer_rms(Doc& d, int src_layer, double at, double smooth) {
  const std::string file = doc_word(d, src_layer, "file");
  if (file.empty()) return 0.0;
  const SoundRead* read = sound_of(file);
  if (!read) return 0.0;
  const double start = doc_number(d, src_layer, "start", 0, 0),
               lasts = doc_number(d, src_layer, "duration", 0, -1);
  if (at < start || (lasts >= 0 && at >= start + lasts)) return 0.0;
  const double begin = doc_number(d, src_layer, "begin", 0, 0),
               speed = doc_number(d, src_layer, "speed", 0, 1),
               vol = std::max(0.0, doc_number(d, src_layer, "volume", at, 1));
  if (vol <= 0.0) return 0.0;
  const int n =
      std::clamp((int)std::lround(std::max(0.02, smooth) * sound_rate), 512,
                 16384);
  std::vector<float> wave((size_t)n, 0.f);
  sound_wave(read, begin + (at - start) * speed, wave.data(), n);
  double sq = 0.0;
  for (float s : wave) sq += (double)s * (double)s;
  return std::sqrt(sq / (double)n) * 2.5 * vol;
}

double eval_audio_signal(Doc& d, int ref_layer, double gain, double smooth,
                         double at) {
  double level = 0.0;
  if (ref_layer > 0) {
    level = eval_audio_layer_rms(d, ref_layer, at, smooth);
  } else {
    for (const int t : doc_laid(d)) {
      const std::string k = doc_word(d, t, "kind");
      if (k != "video" && k != "sound") continue;
      level = std::max(level, eval_audio_layer_rms(d, t, at, smooth));
    }
  }
  return std::clamp(level * std::max(0.0, gain), 0.0, 1.0);
}

double eval_lipsync_layer(Doc& d, int src_layer, const std::string& vowel,
                          double at) {
  const std::string file = doc_word(d, src_layer, "file");
  if (file.empty()) return 0.0;
  const SoundRead* read = sound_of(file);
  if (!read) return 0.0;
  const double start = doc_number(d, src_layer, "start", 0, 0),
               lasts = doc_number(d, src_layer, "duration", 0, -1);
  if (at < start || (lasts >= 0 && at >= start + lasts)) return 0.0;
  const double begin = doc_number(d, src_layer, "begin", 0, 0),
               speed = doc_number(d, src_layer, "speed", 0, 1),
               vol = std::max(0.0, doc_number(d, src_layer, "volume", at, 1));
  if (vol <= 0.0) return 0.0;
  const LipSyncState st = sound_lipsync(read, begin + (at - start) * speed);
  double v = st.open;
  if (vowel == "a") v = st.a;
  else if (vowel == "i") v = st.i;
  else if (vowel == "u") v = st.u;
  else if (vowel == "e") v = st.e;
  else if (vowel == "o") v = st.o;
  else if (vowel == "energy") v = st.energy;
  return v * vol;
}

double eval_lipsync_signal(Doc& d, int ref_layer, const std::string& vowel,
                           double gain, double at) {
  double val = 0.0;
  if (ref_layer > 0) {
    val = eval_lipsync_layer(d, ref_layer, vowel, at);
  } else {
    for (const int t : doc_laid(d)) {
      const std::string k = doc_word(d, t, "kind");
      if (k != "video" && k != "sound") continue;
      val = std::max(val, eval_lipsync_layer(d, t, vowel, at));
    }
  }
  return std::clamp(val * std::max(0.0, gain), 0.0, 1.0);
}

double eval_midi_signal(Doc& d, int layer, const std::string& mode, int channel,
                        const std::string& path, double at) {
  if (path == "live") {
    live_midi_ensure_started();
    const LiveMidiSnapshot st = live_midi_read(channel);
    if (mode == "gate") return st.gate;
    if (mode == "pitch")
      return st.gate > 0.0 ? std::clamp(((double)st.pitch - 24.0) / 84.0, 0.0, 1.0)
                           : 0.0;
    return std::clamp(st.velocity, 0.0, 1.0);
  }
  std::string file = path;
  if (file.empty()) {
    file = doc_word(d, layer, "script");
  } else if (file.rfind("layer:", 0) == 0) {
    const int src = std::atoi(file.c_str() + 6);
    file = src > 0 ? doc_word(d, src, "script") : "";
  }
  if (file.empty()) return 0.0;
  const auto& notes = midi_of(file);
  const MidiNote* active = nullptr;
  for (const auto& note : notes) {
    if (note.on > at) break;
    if (at < note.off) active = &note;
  }
  if (!active) return 0.0;
  if (mode == "gate") return 1.0;
  if (mode == "pitch")
    return std::clamp(((double)active->pitch - 24.0) / 84.0, 0.0, 1.0);
  return std::clamp((double)active->velocity / 127.0, 0.0, 1.0);
}

int macro_slot_of(const char* name) {
  if (!name || std::strncmp(name, "macro_", 6) != 0) return 0;
  if (name[6] >= '1' && name[6] <= '8' && name[7] == '\0')
    return name[6] - '0';
  return 0;
}

// Evaluates a macro slot's normalized 0..1 signal at time `at`.
// Cycle-guarded so cross-layer bindings cannot recurse infinitely.
// 詳細: docs/design/macros.md
double doc_macro_signal(Doc& d, int layer, int slot, double at) {
  thread_local int macro_depth = 0;
  if (macro_depth >= 8 || slot < 1 || slot > 8) return 0.0;
  struct Guard {
    int& depth;
    Guard(int& v) : depth(v) { ++depth; }
    ~Guard() { --depth; }
  } guard(macro_depth);

  const auto& src = doc_macro_source(d, layer, slot);
  switch (src.kind) {
    case DocValueCache::MacroSource::kWave:
      return std::clamp(eval_wave_signal(src.sub, src.a, src.b, at), 0.0, 1.0);
    case DocValueCache::MacroSource::kAudio:
      return eval_audio_signal(d, src.ref, src.a, src.b, at);
    case DocValueCache::MacroSource::kMidi:
      return eval_midi_signal(d, layer, src.sub, src.ref, src.path, at);
    case DocValueCache::MacroSource::kOsc: {
      osc_ensure_started();
      const double span = src.b - src.a;
      if (std::fabs(span) < 1e-12) return 0.0;
      const double v = osc_get(src.path, src.a);
      return std::clamp((v - src.a) / span, 0.0, 1.0);
    }
    case DocValueCache::MacroSource::kLipsync:
      return eval_lipsync_signal(d, src.ref, src.sub, src.a, at);
    case DocValueCache::MacroSource::kLayer: {
      if (src.ref <= 0 || src.sub.empty()) return 0.0;
      const double span = src.b - src.a;
      if (std::fabs(span) < 1e-12) return 0.0;
      const double v = doc_number(d, src.ref, src.sub.c_str(), at, src.a);
      return std::clamp((v - src.a) / span, 0.0, 1.0);
    }
    case DocValueCache::MacroSource::kKnob:
    default: {
      static constexpr const char* kMacros[8] = {"macro_1", "macro_2",
                                                 "macro_3", "macro_4",
                                                 "macro_5", "macro_6",
                                                 "macro_7", "macro_8"};
      const char* name = kMacros[slot - 1];
      if (const auto* tr = d.held.tried_for(layer))
        if (const auto tried = tr->find(name); tried != tr->end())
          return std::clamp(tried->second, 0.0, 1.0);
      const core::Property* p = doc_prop_of(d, layer, name);
      if (!p || !p->hasNumeric) return 0.0;
      return std::clamp(
          doc_prop_at(d, *p, doc_stepped_count(d, layer, p->key_count(), at),
                      0.0),
          0.0, 1.0);
    }
  }
}
// Evaluates a CoreDocument Property curve with any active in-memory DocHeld
// time overlay (bar shift or live keyframe slide/stretch). Zero-copy fast path
// when no time overlay is active.
double doc_eval_held_prop(Doc& d, int layer, const char* name,
                          const core::Property* p, double at,
                          double otherwise) {
  if (!p || !p->hasNumeric) return otherwise;
  const size_t n = p->key_count();
  if (d.held.bar_from_start.empty() && d.held.key_moves.empty())
    return doc_prop_at(d, *p, doc_stepped_count(d, layer, n, at), otherwise);
  // Bar time-shift: shift evaluation time for animated properties in O(1).
  if (d.held.bar_shift != 0.0 && d.held.bar_from_start.count(layer) != 0 &&
      strcmp(name, "start") && strcmp(name, "duration") &&
      strcmp(name, "order") && strcmp(name, "parent")) {
    const bool animated =
        p->keyframes.size() > 1 ||
        (p->keyframes.size() == 1 && p->keyframes[0].time != 0.0);
    if (animated)
      return doc_prop_at(
          d, *p, doc_stepped_count(d, layer, n, at) - d.held.bar_shift,
          otherwise);
  }
  // Keyframe slide/stretch: remap matched keyframe times on a tiny local copy.
  if (!d.held.key_moves.empty() && n > 0) {
    if (const auto it = d.held.key_moves.find(layer);
        it != d.held.key_moves.end()) {
      const double fps = std::max(1.0, doc_number(d, 0, "frame_rate", 0, 60.0));
      const double tol = 0.49 / fps;
      bool any = false;
      for (const auto& mv : it->second) {
        if (!mv.property.empty() && mv.property != name) continue;
        for (size_t i = 0; i < n; ++i) {
          if (std::fabs(p->key_time(i) - mv.from) <= tol) {
            any = true;
            break;
          }
        }
        if (any) break;
      }
      if (any) {
        std::vector<double> next_at(n);
        for (size_t i = 0; i < n; ++i) {
          const double curT = p->key_time(i);
          next_at[i] = curT;
          double best_d = tol;
          const DocHeld::KeyMove* best = nullptr;
          for (const auto& mv : it->second) {
            if (!mv.property.empty() && mv.property != name) continue;
            const double dist = std::fabs(curT - mv.from);
            if (dist <= best_d) {
              best_d = dist;
              best = &mv;
            }
          }
          if (best) next_at[i] = best->to;
        }
        std::vector<size_t> idx(n);
        for (size_t i = 0; i < n; ++i) idx[i] = i;
        std::stable_sort(idx.begin(), idx.end(),
                         [&](size_t a, size_t b) { return next_at[a] < next_at[b]; });
        core::Property shifted;
        shifted.hasNumeric = true;
        shifted.loop = p->loop;
        shifted.keyframes.reserve(n);
        for (const size_t j : idx) {
          if (p->keyframes.empty()) {
            core::Keyframe kf;
            kf.time = next_at[j];
            kf.value = p->number;
            shifted.keyframes.push_back(std::move(kf));
          } else {
            core::Keyframe kf = p->keyframes[j];
            kf.time = next_at[j];
            shifted.keyframes.push_back(std::move(kf));
          }
        }
        return doc_prop_at(d, shifted, doc_stepped_count(d, layer, n, at),
                           otherwise);
      }
    }
  }
  return doc_prop_at(d, *p, doc_stepped_count(d, layer, n, at), otherwise);
}

}  // namespace

double doc_number(Doc& d, int layer, const char* name, double at,
                  double otherwise) {
  doc_note_used(d.build_track, layer, name);
  const auto record = [&](double v) {
    if (d.build_track.deps && d.build_track.pause == 0 && name && *name) {
      if (layer == d.build_track.layer)
        d.build_track.deps->nums.try_emplace(name, v);
      else
        d.build_track.deps->cross[layer].insert(name);
    }
    return v;
  };
  if (!d.held.bar_from_start.empty() && !strcmp(name, "start")) {
    if (const auto it = d.held.bar_from_start.find(layer);
        it != d.held.bar_from_start.end())
      return record(std::max(0.0, it->second + d.held.bar_shift));
  }
  if (const auto* tr = d.held.tried_for(layer))
    if (const auto tried = tr->find(name); tried != tr->end())
      return record(tried->second);
  if (const int slot = macro_slot_of(name); slot > 0) {
    if (doc_macro_source(d, layer, slot).kind !=
        DocValueCache::MacroSource::kKnob)
      return record(doc_macro_signal(d, layer, slot, at));
  }
  if (const auto* target = doc_macro_target(d, layer, name)) {
    const double m = doc_macro_signal(d, layer, target->slot, at);
    return record(target->lo + (target->hi - target->lo) * m);
  }
  const core::Property* p = doc_prop_of(d, layer, name);
  if (!strcmp(name, "target")) {
    if (!p || !p->hasNumeric) return record(otherwise);
    const size_t n = p->key_count();
    const double stepped = doc_stepped_count(d, layer, n, at);
    double held = p->key_value(0);
    for (size_t i = 0; i < n && p->key_time(i) <= stepped + 1e-9; ++i)
      held = p->key_value(i);
    return record((double)std::llround(held));
  }
  return record(doc_eval_held_prop(d, layer, name, p, at, otherwise));
}

double doc_cel(Doc& d, int layer, double at) {
  const core::Property* p = doc_prop_of(d, layer, "cel");
  if (!p || !p->hasNumeric) return 1.0;
  const size_t n = p->key_count();
  double held = p->key_value(0);
  for (size_t i = 0; i < n && p->key_time(i) <= at + 1e-9; ++i)
    held = p->key_value(i);
  return (double)std::llround(held);
}

const DocKeys& doc_keys_of(Doc& d, int layer, const char* name) {
  static const DocKeys kEmpty{};
  const core::Property* p = doc_prop_of(d, layer, name);
  if (!p || !p->hasNumeric) return kEmpty;
  static thread_local DocKeys ring[4];
  static thread_local unsigned slot = 0;
  DocKeys& out = ring[(slot++) & 3u];
  out.at.clear();
  out.value.clear();
  out.interp.clear();
  out.own.clear();
  out.loop = p->loop;
  out.has_explicit_easing = p->hasExplicitEasing;
  if (p->keyframes.empty()) {
    out.at.push_back(0.0);
    out.value.push_back(p->number);
    out.interp.push_back(Interp{});
    out.own.emplace_back();
  } else {
    const size_t n = p->keyframes.size();
    out.at.reserve(n);
    out.value.reserve(n);
    out.interp.reserve(n);
    out.own.reserve(n);
    for (const core::Keyframe& kf : p->keyframes) {
      out.at.push_back(kf.time);
      out.value.push_back(kf.value);
      out.interp.push_back(doc_core_key_interp(kf));
      out.own.push_back(kf.ownEasing);
    }
  }
  return out;
}

double doc_keys_at(Doc& d, const DocKeys& k, double at, double otherwise) {
  if (k.at.empty()) return otherwise;
  if (!std::isfinite(at) || k.at.size() == 1 || at <= k.at.front())
    return k.value.front();
  // Past the last keyframe the keys can repeat
  // "cycle", "pingpong" or "offset", applied to all keys. With "offset" each
  // repeat starts where the previous one ended.
  double on = 0.0;
  if (at > k.at.back() &&
      (k.loop == "cycle" || k.loop == "pingpong" || k.loop == "offset")) {
    const double span = k.at.back() - k.at.front();
    if (span > 1e-9) {
      const double rounds = std::floor((at - k.at.front()) / span),
                   left = at - k.at.front() - rounds * span;
      at = k.loop == "pingpong" && std::fmod(rounds, 2.0) != 0.0
               ? k.at.back() - left
               : k.at.front() + left;
      if (k.loop == "offset") on = rounds * (k.value.back() - k.value.front());
    }
  }
  if (!std::isfinite(at) || at <= k.at.front()) return k.value.front() + on;
  if (at >= k.at.back()) return k.value.back() + on;
  // The segment containing `at` begins at keyframe i.
  const auto upper = std::upper_bound(k.at.begin(), k.at.end(), at);
  if (upper == k.at.begin()) return k.value.front() + on;
  if (upper == k.at.end()) return k.value.back() + on;
  const size_t i = (size_t)(upper - k.at.begin()) - 1;
  const double span = k.at[i + 1] - k.at[i];
  const double u = span > 0.0 ? (at - k.at[i]) / span : 0.0;
  if (k.own[i].empty())
    return k.value[i] +
           (k.value[i + 1] - k.value[i]) * interp_ease(k.interp[i], u) + on;
  return doc_went_by(d, k.own[i], u, at - k.at[i], k.at[i + 1] - k.at[i],
                     k.value[i], k.value[i + 1]) +
         on;
}

const std::string& doc_word_ref(Doc& d, int layer, const char* name) {
  static const std::string kEmpty;
  static const std::string kStage = "stage";
  doc_note_used(d.build_track, layer, name);
  const auto record = [&](const std::string& w) -> const std::string& {
    if (d.build_track.deps && d.build_track.pause == 0 && name && *name) {
      if (layer == d.build_track.layer)
        d.build_track.deps->words.try_emplace(name, w);
      else
        d.build_track.deps->cross[layer].insert(name);
    }
    return w;
  };
  if (!name || !*name) return kEmpty;
  // Layer 0 is the stage; its properties apply to the whole image.
  if (layer == 0 && !strcmp(name, "kind")) return kStage;
  if (const auto* sd = d.held.said_for(layer))
    if (const auto said = sd->find(name); said != sd->end())
      return record(said->second);
  if (const core::Property* p =
          doc_core_prop(d, layer, std::string_view(name))) {
    if (p->hasWord) return record(p->word);
    // Matches SQLite's sqlite3_column_text() fallback when a numeric keyframe
    // row is queried via doc_word (e.g. cards.cpp checking whether a property is set).
    if (p->hasNumeric) {
      static thread_local std::string numText;
      const double lastVal =
          p->keyframes.empty() ? p->number : p->keyframes.back().value;
      char buf[64];
      std::snprintf(buf, sizeof(buf), "%.17g", lastVal);
      numText = buf;
      return record(numText);
    }
  }
  return record(kEmpty);
}

std::string doc_word(Doc& d, int layer, const char* name) {
  return doc_word_ref(d, layer, name);
}

bool doc_needs_match_for(Doc& d, int layer, const std::string& name) {
  if (layer <= 0) return true;
  if (d.on_stage.shown.find(layer) == d.on_stage.shown.end()) return true;
  for (const auto& [id, shown] : d.on_stage.shown) {
    if (shown.deps.touches(id, layer, name)) return true;
  }
  return false;
}

}  // namespace motolii
