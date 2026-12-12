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

#include "base/color.h"
#include "base/text_util.h"
#include "community/quickjs/script.h"
#include "core/layer_traits.h"
#include "document/card_table.h"
#include "document/document.h"
#include "document/evaluate/shown.h"
#include "document/scripts/script_reads.h"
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
  d.value_cache.signal_pipes.clear();
  d.value_cache.held_signals_layer = 0;
  d.value_cache.held_signals_raw.clear();
  d.value_cache.held_signals_entry = {};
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
  d.value_cache.signal_pipes.erase(layer);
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
               scene_end = doc_number(d, el, "element_length", 0, 0.0);
  const double lasts =
      doc_number(d, el, "duration", 0, core::kDefaultLayerDuration),
               layer_end = lasts > 0.0 ? lasts : scene_end;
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

// Applies `doc_element_clock` from outermost to innermost ancestor element
// (`element_length > 0`) so nested elements compose their retiming cleanly.
double doc_element_now(Doc& d, int layer, double at) {
  if (!layer) return at;
  int chain[64];
  int depth = 0;
  for (int p = layer, n = 0; p && n < 64; ++n) {
    const core::Property* up = doc_prop_of(d, p, "parent");
    p = (up && up->hasNumeric) ? (int)up->key_value(0) : 0;
    if (const core::Property* was =
            p ? doc_prop_of(d, p, "element_length") : nullptr;
        was && was->hasNumeric && was->key_value(0) > 0.0) {
      chain[depth++] = p;
    }
  }
  double cur = at;
  for (int i = depth - 1; i >= 0; --i) {
    cur = doc_element_clock(d, chain[i], cur);
    if (cur <= -1e8) return cur;
  }
  return cur;
}

double doc_stepped(Doc& d, int layer, const DocKeys& k, double at) {
  return doc_stepped_count(d, layer, k.at.size(), at);
}

namespace {

struct SignalEvalStack;

using SignalParseFn = void (*)(std::istringstream&, DocValueCache::SignalPipe&);
using SignalEvalFn = double (*)(Doc&, int, const DocValueCache::SignalPipe&,
                                const EvalCtx&, const SignalEvalStack&);

void parse_sig_wave(std::istringstream& in, DocValueCache::SignalPipe& p) {
  p.sub = "sine";
  p.a = 1.0;
  p.b = 0.0;
  p.c = 0.0;
  in >> p.sub >> p.a >> p.b >> p.c;
}

void parse_sig_audio(std::istringstream& in, DocValueCache::SignalPipe& p) {
  p.sub = "rms";
  p.ref = 0;
  p.a = 1.5;
  p.b = 0.05;
  std::string first;
  if (!(in >> first)) return;
  if (first == "rms" || first == "bass" || first == "low_mid" ||
      first == "high_mid" || first == "treble" || first == "energy" ||
      first == "onset") {
    p.sub = first;
    in >> p.ref >> p.a >> p.b;
  } else {
    p.ref = std::atoi(first.c_str());
    in >> p.a >> p.b;
  }
}

void parse_sig_midi(std::istringstream& in, DocValueCache::SignalPipe& p) {
  p.sub = "vel";
  p.ref = -1;
  in >> p.sub >> p.ref;
  std::string rest;
  std::getline(in, rest);
  const size_t first = rest.find_first_not_of(" \t\r");
  const size_t last = rest.find_last_not_of(" \t\r");
  if (first != std::string::npos && last != std::string::npos && last >= first)
    p.path = rest.substr(first, last - first + 1);
}

void parse_sig_osc(std::istringstream& in, DocValueCache::SignalPipe& p) {
  p.path = "/slider/1";
  p.a = 0.0;
  p.b = 1.0;
  in >> p.path >> p.a >> p.b;
}

void parse_sig_lipsync(std::istringstream& in, DocValueCache::SignalPipe& p) {
  p.ref = 0;
  p.sub = "open";
  p.a = 1.5;
  in >> p.ref >> p.sub >> p.a;
}

void parse_sig_ref(std::istringstream& in, DocValueCache::SignalPipe& p) {
  p.ref = 0;
  p.sub = "rotate";
  p.a = 0.0;
  p.b = 1.0;
  in >> p.ref >> p.sub >> p.a >> p.b;
}

void parse_sig_index(std::istringstream& in, DocValueCache::SignalPipe& p) {
  p.sub = "linear";
  p.a = 0.1;
  p.b = 1.0;
  in >> p.sub >> p.a >> p.b;
}

void parse_sig_field(std::istringstream& in, DocValueCache::SignalPipe& p) {
  p.sub = "radial";
  p.ref = 0;
  p.a = 0.0;
  p.b = 0.0;
  p.c = 1.0;
  std::string first;
  if (!(in >> first)) return;
  auto take_layer_ref = [&](std::string& tok) -> bool {
    if (tok.rfind("layer:", 0) == 0 && tok.size() > 6) {
      p.ref = std::atoi(tok.c_str() + 6);
      return true;
    }
    return false;
  };
  if (first == "linear_x" || first == "linear_y" || first == "linear_z" ||
      first == "radial" || first == "sphere") {
    p.sub = first;
    std::string next;
    if (!(in >> next)) return;
    if (take_layer_ref(next)) {
      std::vector<double> nums;
      double v = 0.0;
      while (in >> v) nums.push_back(v);
      if (first == "radial" || first == "sphere") {
        if (nums.size() == 1) {
          p.c = nums[0];
        } else if (nums.size() >= 3) {
          p.a = nums[0];
          p.b = nums[1];
          p.c = nums[2];
        } else if (nums.size() == 2) {
          p.a = nums[0];
          p.b = nums[1];
        }
      } else {
        if (nums.size() >= 1) p.a = nums[0];
        if (nums.size() >= 2) p.b = nums[1];
      }
    } else {
      p.a = std::strtod(next.c_str(), nullptr);
      if (first == "radial" || first == "sphere")
        in >> p.b >> p.c;
      else
        in >> p.b;
    }
  } else if (take_layer_ref(first)) {
    double v = 0.0;
    if (in >> v) p.c = v;
  } else {
    p.a = std::strtod(first.c_str(), nullptr);
    in >> p.b >> p.c;
  }
}

void parse_sig_beat(std::istringstream& in, DocValueCache::SignalPipe& p) {
  p.sub = "pulse";
  p.a = 1.0;
  p.b = 0.0;
  p.c = 4.0;
  in >> p.sub >> p.a >> p.b >> p.c;
}

void parse_sig_solved(std::istringstream& in, DocValueCache::SignalPipe& p) {
  p.ref = 0;
  p.sub = "speed";
  p.a = 0.0;
  p.b = 1.0;
  in >> p.ref >> p.sub >> p.a >> p.b;
}

void parse_sig_vision(std::istringstream& in, DocValueCache::SignalPipe& p) {
  p.ref = 0;
  p.sub = "face_x";
  p.a = 0.0;
  p.b = 1.0;
  in >> p.ref >> p.sub >> p.a >> p.b;
}

struct SignalSourceParserDesc {
  DocValueCache::SignalPipe::Source source;
  const char* name;
  SignalParseFn parse;
};

constexpr std::array<SignalSourceParserDesc,
                     static_cast<size_t>(DocValueCache::SignalPipe::Source::Count)>
    kSignalSourceParsers = {{
        {DocValueCache::SignalPipe::Source::Wave, "wave", &parse_sig_wave},
        {DocValueCache::SignalPipe::Source::Audio, "audio", &parse_sig_audio},
        {DocValueCache::SignalPipe::Source::Midi, "midi", &parse_sig_midi},
        {DocValueCache::SignalPipe::Source::Osc, "osc", &parse_sig_osc},
        {DocValueCache::SignalPipe::Source::Lipsync, "lipsync", &parse_sig_lipsync},
        {DocValueCache::SignalPipe::Source::Ref, "ref", &parse_sig_ref},
        {DocValueCache::SignalPipe::Source::Index, "index", &parse_sig_index},
        {DocValueCache::SignalPipe::Source::Field, "field", &parse_sig_field},
        {DocValueCache::SignalPipe::Source::Beat, "beat", &parse_sig_beat},
        {DocValueCache::SignalPipe::Source::Solved, "solved", &parse_sig_solved},
        {DocValueCache::SignalPipe::Source::Vision, "vision", &parse_sig_vision},
    }};

// Parses a layer's `signals` word property once per cache revision:
//   <prop> [!]<+|*|=> <lo> <hi> <source> [args...]
//   <prop> [!]~ <how> <to_word> <lo> <hi> <source> [args...]
DocValueCache::LayerPipesEntry parse_signals_word(const std::string& raw) {
  DocValueCache::LayerPipesEntry entry;
  if (raw.empty()) return entry;
  std::unordered_map<std::string, std::shared_ptr<std::vector<DocValueCache::SignalPipe>>,
                     TransparentStringHash, std::equal_to<>>
      building;
  std::istringstream lines(raw);
  for (std::string line; std::getline(lines, line);) {
    DocValueCache::SignalPipe pipe;
    std::string cleaned;
    {
      std::istringstream tokIn(line);
      std::string tok;
      while (tokIn >> tok) {
        if (tok.rfind("min=", 0) == 0 && tok.size() > 4) {
          pipe.min_prop = tok.substr(4);
        } else if (tok.rfind("amt=", 0) == 0 && tok.size() > 4) {
          pipe.amt_prop = tok.substr(4);
        } else if (tok.rfind("phase=", 0) == 0 && tok.size() > 6) {
          pipe.phase_prop = tok.substr(6);
        } else {
          if (!cleaned.empty()) cleaned.push_back(' ');
          cleaned += tok;
        }
      }
    }
    std::istringstream in(cleaned);
    std::string prop, opTok;
    if (!(in >> prop >> opTok) || prop.empty() || prop[0] == '#' ||
        prop == "signals")
      continue;
    if (!opTok.empty() && opTok[0] == '!') {
      pipe.muted = true;
      opTok.erase(0, 1);
    }
    if (opTok == "+") pipe.op = DocValueCache::SignalPipe::Op::Add;
    else if (opTok == "*") pipe.op = DocValueCache::SignalPipe::Op::Multiply;
    else if (opTok == "=") pipe.op = DocValueCache::SignalPipe::Op::Replace;
    else if (opTok == "~") {
      pipe.op = DocValueCache::SignalPipe::Op::Morph;
      std::string howTok;
      if (!(in >> howTok >> pipe.to_word)) continue;
      pipe.how = core::parse_transition(howTok);
    } else if (opTok == "@") {
      pipe.op = DocValueCache::SignalPipe::Op::Switch;
      std::string listTok;
      if (!(in >> listTok) || listTok.empty()) continue;
      std::stringstream ss(listTok);
      for (std::string item; std::getline(ss, item, '|');)
        pipe.switch_words.push_back(item);
      if (pipe.switch_words.empty()) continue;
    } else {
      continue;
    }
    std::string kind;
    if (!(in >> pipe.lo >> pipe.hi >> kind)) continue;
    bool matched = false;
    for (const auto& desc : kSignalSourceParsers) {
      if (kind == desc.name) {
        pipe.source = desc.source;
        desc.parse(in, pipe);
        matched = true;
        break;
      }
    }
    if (!matched) continue;
    if (!std::isfinite(pipe.lo) || !std::isfinite(pipe.hi) ||
        !std::isfinite(pipe.a) || !std::isfinite(pipe.b) ||
        !std::isfinite(pipe.c))
      continue;
    if (!pipe.muted) entry.has_active = true;
    auto& dst = building[std::move(prop)];
    if (!dst) dst = std::make_shared<std::vector<DocValueCache::SignalPipe>>();
    if (dst->size() < 32) dst->push_back(std::move(pipe));
  }
  entry.pipes.reserve(building.size());
  for (auto& [k, v] : building)
    entry.pipes.emplace(k, std::move(v));
  return entry;
}

const DocValueCache::LayerPipesEntry& doc_layer_pipes_entry(
    Doc& d, int layer, const core::Layer* knownLayer = nullptr) {
  static const DocValueCache::LayerPipesEntry kEmpty;
  if (layer < 0) return kEmpty;
  if (const auto* sd = d.held.said_for(layer)) {
    if (const auto sit = sd->find("signals"); sit != sd->end()) {
      if (d.value_cache.held_signals_layer != layer ||
          d.value_cache.held_signals_raw != sit->second) {
        d.value_cache.held_signals_layer = layer;
        d.value_cache.held_signals_raw = sit->second;
        d.value_cache.held_signals_entry = parse_signals_word(sit->second);
      }
      return d.value_cache.held_signals_entry;
    }
  }
  const core::Layer* l = knownLayer;
  if (!l) {
    doc_core_refresh(d);
    l = d.core.committed_layer(layer);
  }
  if (!l) return kEmpty;
  const auto sit = l->properties.find("signals");
  if (sit == l->properties.end() || !sit->second.hasWord ||
      sit->second.word.empty())
    return kEmpty;
  auto it = d.value_cache.signal_pipes.find(layer);
  if (it != d.value_cache.signal_pipes.end()) return it->second;
  DocValueCache::LayerPipesEntry parsed = parse_signals_word(sit->second.word);
  it = d.value_cache.signal_pipes.emplace(layer, std::move(parsed)).first;
  return it->second;
}

// Returns a shared_ptr to the immutable pipe list for `(layer, name)` with zero
// vector/string copies while remaining safe across recursive evaluations.
DocValueCache::SignalPipeList doc_pipes_ref(
    Doc& d, int layer, const char* name,
    const core::Layer* knownLayer = nullptr) {
  if (layer < 0 || !name || !*name || !std::strcmp(name, "signals"))
    return nullptr;
  const auto& entry = doc_layer_pipes_entry(d, layer, knownLayer);
  if (entry.pipes.empty()) return nullptr;
  const auto found = entry.pipes.find(std::string_view(name));
  return found == entry.pipes.end() ? nullptr : found->second;
}

double signal_hash01(int64_t n) {
  uint64_t x = (uint64_t)n * 0x9e3779b97f4a7c15ULL;
  x = (x ^ (x >> 30)) * 0xbf58476d1ce4e5b9ULL;
  x = (x ^ (x >> 27)) * 0x94d049bb133111ebULL;
  x = x ^ (x >> 31);
  return (double)(x >> 11) * (1.0 / (double)(1ULL << 53));
}

double eval_wave_signal(const std::string& shape, double hz, double phase,
                        double at) {
  const double t = at * hz + phase;
  if (!std::isfinite(t)) return 0.0;
  const double fl = std::floor(t);
  const double f = t - fl;
  if (shape == "tri") return 1.0 - std::fabs(2.0 * f - 1.0);
  if (shape == "saw") return f;
  if (shape == "square") return f < 0.5 ? 1.0 : 0.0;
  if (shape == "noise") {
    constexpr double kWrap = 4294967296.0;
    const double wrapped = std::fmod(fl, kWrap);
    const int64_t i = (int64_t)(wrapped < 0.0 ? wrapped + kWrap : wrapped);
    const double u = f * f * (3.0 - 2.0 * f);
    return signal_hash01(i) * (1.0 - u) + signal_hash01(i + 1) * u;
  }
  constexpr double kTwoPi = 6.28318530717958647692;
  return 0.5 + 0.5 * std::sin(kTwoPi * f);
}

double eval_audio_layer_metric(Doc& d, int src_layer, const std::string& band,
                               double at, double smooth) {
  const std::string file = doc_word(d, src_layer, "file");
  if (file.empty()) return 0.0;
  const SoundRead* read = sound_of(file);
  if (!read) return 0.0;
  double sampleAt = 0.0, vol = 0.0;
  if (!doc_audio_sample_time(d, src_layer, at, &sampleAt, &vol) || vol <= 0.0)
    return 0.0;
  if (!band.empty() && band != "rms") {
    const SoundAudioBands nowB = sound_audio_bands(read, sampleAt);
    double v = 0.0;
    if (band == "bass") v = nowB.bass;
    else if (band == "low_mid") v = nowB.low_mid;
    else if (band == "high_mid") v = nowB.high_mid;
    else if (band == "treble") v = nowB.treble;
    else if (band == "energy") v = nowB.energy;
    else if (band == "onset") {
      const SoundAudioBands prevB =
          sound_audio_bands(read, std::max(0.0, sampleAt - 0.04));
      v = std::clamp(((double)nowB.energy - (double)prevB.energy) * 5.0, 0.0,
                     1.0);
    }
    return v * vol;
  }
  const double safe_smooth =
      std::clamp(std::isfinite(smooth) ? smooth : 0.05, 0.02, 1.0);
  const int n =
      std::clamp((int)std::lround(safe_smooth * sound_rate), 512, 16384);
  std::vector<float> wave((size_t)n, 0.f);
  sound_wave(read, sampleAt, wave.data(), n);
  double sq = 0.0;
  for (float s : wave) sq += (double)s * (double)s;
  return std::sqrt(sq / (double)n) * 2.5 * vol;
}

double eval_audio_signal(Doc& d, int ref_layer, const std::string& band,
                         double gain, double smooth, double at) {
  double level = 0.0;
  if (ref_layer > 0) {
    level = eval_audio_layer_metric(d, ref_layer, band, at, smooth);
  } else {
    for (const int t : doc_laid(d)) {
      if (!core::is_audio_kind(doc_word(d, t, "kind"))) continue;
      level =
          std::max(level, eval_audio_layer_metric(d, t, band, at, smooth));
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
  double sampleAt = 0.0, vol = 0.0;
  if (!doc_audio_sample_time(d, src_layer, at, &sampleAt, &vol) || vol <= 0.0)
    return 0.0;
  const LipSyncState st = sound_lipsync(read, sampleAt);
  if (vowel == "index") {
    if (st.open < 0.08) return 0.0;
    const double vs[5] = {st.a, st.i, st.u, st.e, st.o};
    int best = 0;
    for (int k = 1; k < 5; ++k)
      if (vs[k] > vs[best]) best = k;
    return (double)(best + 1) / 6.0;
  }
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
      if (!core::is_audio_kind(doc_word(d, t, "kind"))) continue;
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
  const MidiNote* latest = nullptr;
  int latestIdx = -1;
  for (size_t i = 0; i < notes.size(); ++i) {
    const auto& note = notes[i];
    if (note.on > at) break;
    latest = &note;
    latestIdx = (int)i;
    if (at < note.off) active = &note;
  }
  if (mode == "toggle")
    return latestIdx >= 0 ? ((latestIdx & 1) ? 1.0 : 0.0) : 0.0;
  if (mode == "trigger" || mode == "age") {
    if (!latest) return 0.0;
    const double dur = std::max(1e-4, latest->off - latest->on);
    const double frac = std::clamp((at - latest->on) / dur, 0.0, 1.0);
    return mode == "age" ? frac : std::pow(1.0 - frac, 2.5);
  }
  if (mode == "count")
    return latestIdx >= 0 ? (double)(latestIdx % 8) / 7.0 : 0.0;
  if (!active) return 0.0;
  if (mode == "gate") return 1.0;
  if (mode == "pitch")
    return std::clamp(((double)active->pitch - 24.0) / 84.0, 0.0, 1.0);
  return std::clamp((double)active->velocity / 127.0, 0.0, 1.0);
}

struct SignalEvalStack {
  static constexpr int kMaxDepth = 8;
  static constexpr int kMaxCalls = 256;
  struct Frame {
    int layer = 0;
    std::string prop;
  };
  std::array<Frame, kMaxDepth> frames{};
  int depth = 0;
  int calls = 0;

  bool contains(int layer, std::string_view prop) const {
    for (int i = 0; i < depth; ++i)
      if (frames[(size_t)i].layer == layer && frames[(size_t)i].prop == prop)
        return true;
    return false;
  }
};

// Returns true if `metric` names a Post-Solver Read quantity (world position,
// bounding box, resolved velocity/speed/accel/angle, or physics impact/omega).
bool is_post_solver_metric(std::string_view m) {
  return m == "world_x" || m == "world_y" || m == "world_z" ||
         m == "box_x" || m == "box_y" || m == "box_w" || m == "box_h" ||
         m == "box_right" || m == "box_top" || m == "vx" || m == "vy" ||
         m == "vz" || m == "speed" || m == "accel" || m == "angle" ||
         m == "impact" || m == "omega";
}

// Evaluates resolved post-layout / post-parent / post-physics world pose,
// bounding box, and finite-difference (or Jolt) velocity for `target`.
double eval_post_solver_metric(Doc& d, int target, const std::string& metric,
                               const EvalCtx& ctx) {
  static thread_local std::array<int, 8> activeLayers{};
  static thread_local int activeDepth = 0;
  for (int i = 0; i < activeDepth; ++i)
    if (activeLayers[(size_t)i] == target) return 0.0;
  if (activeDepth >= (int)activeLayers.size()) return 0.0;
  struct ActiveGuard {
    int& depth;
    ActiveGuard(int& dep, int lid) : depth(dep) {
      activeLayers[(size_t)depth++] = lid;
    }
    ~ActiveGuard() { --depth; }
  } guard(activeDepth, target);

  const DocEvalHost& host = doc_eval_host();
  bool isMember = false;
  int copyIdx = 0;
  if (ctx.count > 1 && ctx.index >= 0) {
    const int nCopies = std::max(
        1, (int)std::lround(doc_number(d, target, "copies", ctx.time, 1.0)));
    if (nCopies > 1) {
      isMember = true;
      copyIdx = std::clamp(ctx.index, 0, nCopies - 1);
    } else if (doc_word_ref(d, target, "kind") == "text") {
      const std::string& sp = doc_word_ref(d, target, "split");
      if (!sp.empty() && sp != "none") {
        isMember = true;
        copyIdx = ctx.index;
      }
    }
  }
  const auto sample_pos = [&](double t, filament::math::double3& pos,
                              filament::math::double2& scale) {
    if (host.place) {
      const filament::math::mat4 m =
          host.place(d, target, t, 0, copyIdx, isMember);
      pos = m[3].xyz;
      scale = {std::sqrt(m[0].x * m[0].x + m[0].y * m[0].y + m[0].z * m[0].z),
               std::sqrt(m[1].x * m[1].x + m[1].y * m[1].y + m[1].z * m[1].z)};
      return;
    }
    pos = {doc_number(d, target, "x", t, 0.0),
           doc_number(d, target, "y", t, 0.0),
           doc_number(d, target, "z", t, 0.0)};
    scale = {std::fabs(doc_number(d, target, "scale_x", t, 1.0)),
             std::fabs(doc_number(d, target, "scale_y", t, 1.0))};
  };

  DocEvalBodyTelemetry tb{};
  if (host.body_telemetry) tb = host.body_telemetry(d, target, copyIdx, ctx.time);
  if (metric == "impact") return tb.valid ? tb.impact : 0.0;
  if (metric == "omega") return tb.valid ? tb.omega : 0.0;

  filament::math::double3 pos{0.0};
  filament::math::double2 sc{1.0};
  if (tb.valid && (metric == "world_x" || metric == "world_y" ||
                   metric == "world_z" || metric == "vx" || metric == "vy" ||
                   metric == "vz" || metric == "speed" || metric == "angle")) {
    pos = {tb.x, tb.y, tb.z};
    if (metric == "world_x") return pos.x;
    if (metric == "world_y") return pos.y;
    if (metric == "world_z") return pos.z;
    if (metric == "vx") return tb.vx;
    if (metric == "vy") return tb.vy;
    if (metric == "vz") return tb.vz;
    if (metric == "speed")
      return std::sqrt(tb.vx * tb.vx + tb.vy * tb.vy + tb.vz * tb.vz);
    if (metric == "angle") return std::atan2(tb.vy, tb.vx) * 180.0 / M_PI;
  }

  sample_pos(ctx.time, pos, sc);
  if (tb.valid) pos = {tb.x, tb.y, tb.z};
  if (metric == "world_x") return pos.x;
  if (metric == "world_y") return pos.y;
  if (metric == "world_z") return pos.z;

  if (metric == "box_w" || metric == "box_h" || metric == "box_x" ||
      metric == "box_y" || metric == "box_right" || metric == "box_top") {
    filament::math::float2 half{0.5f, 0.5f};
    if (host.half) host.half(d, target, &half, nullptr);
    const double bw = 2.0 * (double)half.x * sc.x;
    const double bh = 2.0 * (double)half.y * sc.y;
    if (metric == "box_w") return bw;
    if (metric == "box_h") return bh;
    if (metric == "box_x") return pos.x - 0.5 * bw;
    if (metric == "box_y") return pos.y - 0.5 * bh;
    if (metric == "box_right") return pos.x + 0.5 * bw;
    return pos.y + 0.5 * bh;
  }

  // Scrub-deterministic central-difference velocity and acceleration.
  constexpr double kDt = 1.0 / 120.0;
  const double t0 = std::max(0.0, ctx.time - kDt);
  const double t1 = ctx.time + kDt;
  const double span = std::max(1e-6, t1 - t0);
  filament::math::double3 p0{0.0}, p1{0.0};
  filament::math::double2 dummy{1.0};
  sample_pos(t0, p0, dummy);
  sample_pos(t1, p1, dummy);
  const filament::math::double3 v = (p1 - p0) / span;
  if (metric == "vx") return v.x;
  if (metric == "vy") return v.y;
  if (metric == "vz") return v.z;
  const double spd = std::sqrt(v.x * v.x + v.y * v.y + v.z * v.z);
  if (metric == "speed") return spd;
  if (metric == "angle")
    return spd > 1e-6 ? std::atan2(v.y, v.x) * 180.0 / M_PI : 0.0;
  if (metric == "accel") {
    constexpr double kAccDt = 1.0 / 120.0;
    if (tb.valid && host.body_telemetry) {
      const double tA = std::max(0.0, ctx.time - kAccDt);
      const double tB = ctx.time + kAccDt;
      const double spanAcc = std::max(1e-6, tB - tA);
      const DocEvalBodyTelemetry tbA =
          host.body_telemetry(d, target, copyIdx, tA);
      const DocEvalBodyTelemetry tbB =
          host.body_telemetry(d, target, copyIdx, tB);
      if (tbA.valid && tbB.valid) {
        const double sA = std::sqrt(tbA.vx * tbA.vx + tbA.vy * tbA.vy +
                                    tbA.vz * tbA.vz);
        const double sB = std::sqrt(tbB.vx * tbB.vx + tbB.vy * tbB.vy +
                                    tbB.vz * tbB.vz);
        return (sB - sA) / spanAcc;
      }
      return 0.0;
    }
    if (ctx.time < kAccDt) {
      filament::math::double3 pMid{0.0}, pNext{0.0};
      filament::math::double2 d2{1.0};
      sample_pos(ctx.time + kAccDt, pMid, d2);
      sample_pos(ctx.time + 2.0 * kAccDt, pNext, d2);
      const filament::math::double3 v0 = (pMid - pos) / kAccDt;
      const filament::math::double3 v1 = (pNext - pMid) / kAccDt;
      const double s0 = std::sqrt(v0.x * v0.x + v0.y * v0.y + v0.z * v0.z);
      const double s1 = std::sqrt(v1.x * v1.x + v1.y * v1.y + v1.z * v1.z);
      return (s1 - s0) / kAccDt;
    }
    const double dtA = std::max(1e-6, ctx.time - t0);
    const double dtB = std::max(1e-6, t1 - ctx.time);
    const filament::math::double3 vPrev = (pos - p0) / dtA;
    const filament::math::double3 vNext = (p1 - pos) / dtB;
    const double sPrev =
        std::sqrt(vPrev.x * vPrev.x + vPrev.y * vPrev.y + vPrev.z * vPrev.z);
    const double sNext =
        std::sqrt(vNext.x * vNext.x + vNext.y * vNext.y + vNext.z * vNext.z);
    return (sNext - sPrev) / (0.5 * (dtA + dtB));
  }
  return 0.0;
}

double eval_sig_wave(Doc& d, int layer, const DocValueCache::SignalPipe& p,
                     const EvalCtx& ctx, const SignalEvalStack&) {
  const double phaseOff =
      p.phase_prop.empty()
          ? 0.0
          : doc_number(d, layer, p.phase_prop.c_str(), ctx.time, 0.0);
  const double seedIdx =
      (ctx.count <= 1 && p.sub == "noise") ? (double)layer : (double)ctx.index;
  return eval_wave_signal(p.sub, p.a, p.b + phaseOff + seedIdx * p.c, ctx.time);
}

double eval_sig_audio(Doc& d, int, const DocValueCache::SignalPipe& p,
                      const EvalCtx& ctx, const SignalEvalStack&) {
  return eval_audio_signal(d, p.ref, p.sub, p.a, p.b, ctx.time);
}

double eval_sig_midi(Doc& d, int layer, const DocValueCache::SignalPipe& p,
                     const EvalCtx& ctx, const SignalEvalStack&) {
  return eval_midi_signal(d, layer, p.sub, p.ref, p.path, ctx.time);
}

double eval_sig_osc(Doc&, int, const DocValueCache::SignalPipe& p,
                    const EvalCtx&, const SignalEvalStack&) {
  osc_ensure_started();
  const double span = p.b - p.a;
  if (!std::isfinite(span) || std::fabs(span) < 1e-12) return 0.0;
  return (osc_get(p.path, p.a) - p.a) / span;
}

double eval_sig_lipsync(Doc& d, int, const DocValueCache::SignalPipe& p,
                        const EvalCtx& ctx, const SignalEvalStack&) {
  return eval_lipsync_signal(d, p.ref, p.sub, p.a, ctx.time);
}

double eval_sig_ref(Doc& d, int layer, const DocValueCache::SignalPipe& p,
                    const EvalCtx& ctx, const SignalEvalStack& st) {
  if (p.sub.empty()) return 0.0;
  const int target = p.ref > 0 ? p.ref : layer;
  if (target <= 0 || st.contains(target, p.sub)) return 0.0;
  const double span = p.b - p.a;
  if (!std::isfinite(span) || std::fabs(span) < 1e-12) return 0.0;
  const double v = is_post_solver_metric(p.sub)
                       ? eval_post_solver_metric(d, target, p.sub, ctx)
                       : doc_number(d, target, p.sub.c_str(), ctx, p.a);
  return (v - p.a) / span;
}

double eval_sig_index(Doc&, int, const DocValueCache::SignalPipe& p,
                      const EvalCtx& ctx, const SignalEvalStack&) {
  if (p.sub == "stagger") {
    const double dur = std::max(1e-6, p.b);
    return (ctx.time - (double)ctx.index * p.a) / dur;
  }
  if (ctx.count <= 1) return 0.0;
  return (double)ctx.index / (double)(ctx.count - 1);
}

double eval_sig_field(Doc& d, int, const DocValueCache::SignalPipe& p,
                      const EvalCtx& ctx, const SignalEvalStack&) {
  double ox = 0.0, oy = 0.0, oz = 0.0;
  if (p.ref > 0) {
    // Evaluate effector world position once (clamping copyIdx to target's copies).
    static thread_local std::array<int, 8> fieldLayers{};
    static thread_local int fieldDepth = 0;
    bool recursing = fieldDepth >= 8;
    for (int i = 0; i < fieldDepth && !recursing; ++i)
      if (fieldLayers[(size_t)i] == p.ref) recursing = true;
    if (!recursing) {
      fieldLayers[(size_t)fieldDepth++] = p.ref;
      const DocEvalHost& host = doc_eval_host();
      bool isMember = false;
      int copyIdx = 0;
      if (ctx.count > 1 && ctx.index >= 0) {
        const int nCopies = std::max(
            1, (int)std::lround(doc_number(d, p.ref, "copies", ctx.time, 1.0)));
        if (nCopies > 1) {
          isMember = true;
          copyIdx = std::clamp(ctx.index, 0, nCopies - 1);
        }
      }
      DocEvalBodyTelemetry tb{};
      if (host.body_telemetry)
        tb = host.body_telemetry(d, p.ref, copyIdx, ctx.time);
      if (tb.valid) {
        ox = tb.x, oy = tb.y, oz = tb.z;
      } else if (host.place) {
        const filament::math::mat4 m =
            host.place(d, p.ref, ctx.time, 0, copyIdx, isMember);
        ox = m[3].x, oy = m[3].y, oz = m[3].z;
      } else {
        ox = doc_number(d, p.ref, "x", ctx.time, 0.0);
        oy = doc_number(d, p.ref, "y", ctx.time, 0.0);
        oz = doc_number(d, p.ref, "z", ctx.time, 0.0);
      }
      --fieldDepth;
    }
  }
  if (p.sub == "linear_x" || p.sub == "linear_y" || p.sub == "linear_z") {
    const double span = p.b - p.a;
    if (!std::isfinite(span) || std::fabs(span) < 1e-12) return 0.0;
    const double coord = p.sub == "linear_x"   ? (ctx.x - ox)
                         : p.sub == "linear_y" ? (ctx.y - oy)
                                               : (ctx.z - oz);
    return (coord - p.a) / span;
  }
  const double rawR =
      (p.ref > 0 && p.c <= 0.0) ? doc_number(d, p.ref, "size", ctx.time, 1.0)
                                : p.c;
  const double r = std::max(1e-6, rawR);
  const double cx = ox + p.a, cy = oy + p.b, cz = oz;
  const double dist = p.sub == "sphere"
                          ? std::sqrt((ctx.x - cx) * (ctx.x - cx) +
                                      (ctx.y - cy) * (ctx.y - cy) +
                                      (ctx.z - cz) * (ctx.z - cz))
                          : std::hypot(ctx.x - cx, ctx.y - cy);
  return 1.0 - dist / r;
}

double eval_sig_beat(Doc& d, int, const DocValueCache::SignalPipe& p,
                     const EvalCtx& ctx, const SignalEvalStack&) {
  const double bpm =
      std::clamp(doc_number(d, 0, "bpm", ctx.time, 120.0), 1.0, 960.0);
  const double origin = doc_number(d, 0, "bpm_from", 0.0, 0.0);
  const double div = std::clamp(p.a, 1e-4, 1e6);
  const double phaseOff = std::clamp(p.b, -1e9, 1e9);
  const double beats = (ctx.time - origin) * (bpm / 60.0) * div + phaseOff;
  if (!std::isfinite(beats)) return 0.0;
  const double fl = std::floor(beats);
  const double frac = beats - fl;
  const double wrapped = std::fmod(fl, 1e12);
  const int64_t bi = std::isfinite(wrapped) ? (int64_t)wrapped : 0;
  if (p.sub == "phase" || p.sub == "trigger") return frac;
  if (p.sub == "toggle") return ((bi & 1LL) != 0) ? 1.0 : 0.0;
  if (p.sub == "hash") return signal_hash01(bi);
  if (p.sub == "step" || p.sub == "count") {
    const int64_t n = (int64_t)std::llround(std::clamp(p.c, 2.0, 1e6));
    const int64_t m = ((bi % n) + n) % n;
    return (double)m / (double)(n - 1);
  }
  return std::pow(1.0 - frac, 3.0);
}

double eval_sig_solved(Doc& d, int layer, const DocValueCache::SignalPipe& p,
                       const EvalCtx& ctx, const SignalEvalStack& st) {
  if (p.sub.empty()) return 0.0;
  const int target = p.ref > 0 ? p.ref : layer;
  if (target <= 0 || st.contains(target, p.sub)) return 0.0;
  const double span = p.b - p.a;
  if (!std::isfinite(span) || std::fabs(span) < 1e-12) return 0.0;
  const double v = eval_post_solver_metric(d, target, p.sub, ctx);
  return (v - p.a) / span;
}

double eval_sig_vision(Doc& d, int layer, const DocValueCache::SignalPipe& p,
                       const EvalCtx& ctx, const SignalEvalStack&) {
  const int target = p.ref > 0 ? p.ref : layer;
  if (target <= 0 || p.sub.empty()) return 0.0;
  const double span = p.b - p.a;
  if (!std::isfinite(span) || std::fabs(span) < 1e-12) return 0.0;
  const double v = doc_vision_metric(d, target, p.sub, ctx.time);
  return (v - p.a) / span;
}

constexpr std::array<SignalEvalFn,
                     static_cast<size_t>(DocValueCache::SignalPipe::Source::Count)>
    kSignalSourceEvals = {
        &eval_sig_wave,    // Wave
        &eval_sig_audio,   // Audio
        &eval_sig_midi,    // Midi
        &eval_sig_osc,     // Osc
        &eval_sig_lipsync, // Lipsync
        &eval_sig_ref,     // Ref
        &eval_sig_index,   // Index
        &eval_sig_field,   // Field
        &eval_sig_beat,    // Beat
        &eval_sig_solved,  // Solved
        &eval_sig_vision,  // Vision
};

// Evaluates one normalized 0..1 signal source under `ctx`, cycle- and DoS-guarded.
double eval_signal_source(Doc& d, int layer, const char* owner_prop,
                          const DocValueCache::SignalPipe& p,
                          const EvalCtx& ctx) {
  static thread_local SignalEvalStack st;
  if (st.depth >= SignalEvalStack::kMaxDepth ||
      st.calls >= SignalEvalStack::kMaxCalls)
    return 0.0;
  const std::string_view owner = owner_prop ? std::string_view(owner_prop) : "";
  if (!owner.empty() && st.contains(layer, owner)) return 0.0;
  struct Guard {
    SignalEvalStack& s;
    const bool root;
    Guard(SignalEvalStack& stack, int lid, std::string_view prop)
        : s(stack), root(stack.depth == 0) {
      if (root) s.calls = 0;
      ++s.calls;
      s.frames[(size_t)s.depth].layer = lid;
      s.frames[(size_t)s.depth].prop.assign(prop.data(), prop.size());
      ++s.depth;
    }
    ~Guard() {
      --s.depth;
      if (root) s.calls = 0;
    }
  } guard(st, layer, owner);

  const auto idx = static_cast<size_t>(p.source);
  if (idx >= kSignalSourceEvals.size() || !kSignalSourceEvals[idx]) return 0.0;
  const double raw = kSignalSourceEvals[idx](d, layer, p, ctx, st);
  return std::isfinite(raw) ? std::clamp(raw, 0.0, 1.0) : 0.0;
}

// Evaluates a Property's base keyframe curve (numeric or word) into a unified
// DocSample before signal pipes are applied.
DocSample doc_prop_sample(Doc& d, const core::Property& p, double at,
                          double otherwise) {
  DocSample out;
  if (p.hasWord && !p.hasNumeric) {
    out.is_word = true;
    if (p.keyframes.empty()) {
      out.a_word = out.b_word = p.word;
      return out;
    }
    const auto& kfs = p.keyframes;
    if (!std::isfinite(at) || kfs.size() == 1 || at <= kfs.front().time) {
      out.a_word = out.b_word = kfs.front().word;
      return out;
    }
    if (at > kfs.back().time &&
        (p.loop == "cycle" || p.loop == "pingpong")) {
      const double span = kfs.back().time - kfs.front().time;
      if (span > 1e-9) {
        const double rounds = std::floor((at - kfs.front().time) / span),
                     left = at - kfs.front().time - rounds * span;
        at = p.loop == "pingpong" && std::fmod(rounds, 2.0) != 0.0
                 ? kfs.back().time - left
                 : kfs.front().time + left;
      }
    }
    if (!std::isfinite(at) || at <= kfs.front().time) {
      out.a_word = out.b_word = kfs.front().word;
      return out;
    }
    if (at >= kfs.back().time) {
      out.a_word = out.b_word = kfs.back().word;
      return out;
    }
    const auto upper = std::upper_bound(
        kfs.begin(), kfs.end(), at,
        [](double t, const core::Keyframe& kf) { return t < kf.time; });
    if (upper == kfs.begin()) {
      out.a_word = out.b_word = kfs.front().word;
      return out;
    }
    if (upper == kfs.end()) {
      out.a_word = out.b_word = kfs.back().word;
      return out;
    }
    const size_t i = (size_t)(upper - kfs.begin()) - 1;
    const core::Keyframe& a = kfs[i];
    const core::Keyframe& b = kfs[i + 1];
    const double span = b.time - a.time;
    const double raw_u = span > 0.0 ? (at - a.time) / span : 0.0;
    const double eased =
        a.ownEasing.empty()
            ? interp_ease(doc_core_key_interp(a), raw_u)
            : doc_went_by(d, a.ownEasing, raw_u, at - a.time, span, 0.0, 1.0);
    out.a_word = a.word;
    out.b_word = b.word;
    out.u = std::isfinite(eased) ? std::clamp(eased, 0.0, 1.0) : 0.0;
    out.how = a.transition;
    return out;
  }
  if (!p.hasNumeric) {
    out.a_num = out.b_num = otherwise;
    return out;
  }
  const double v = doc_prop_at(d, p, at, otherwise);
  out.a_num = out.b_num = v;
  return out;
}

double doc_eval_held_prop(Doc& d, int layer, const char* name,
                          const core::Property* p, double at, double otherwise);

bool is_schema_word_prop(Doc& d, int layer, const char* name, int depth = 0) {
  if (!name || !*name || depth >= 8) return false;
  if (!std::strncmp(name, "pub_", 4) && layer > 0) {
    for (const DocExposedSlot& slot : doc_exposed_slots(d, layer)) {
      if (slot.slot_key == name)
        return is_schema_word_prop(d, slot.child_layer,
                                   slot.child_prop.c_str(), depth + 1);
    }
    return false;
  }
  const std::string base = fx_entry_path(name);
  const char* check = base.empty() ? name : base.c_str();
  const std::string kind =
      layer == 0 ? std::string("stage")
                 : (!std::strcmp(check, "kind") ? std::string()
                                                : doc_word_ref(d, layer, "kind"));
  for (const DocValue& one : doc_values) {
    if (!std::strcmp(one.name, check) &&
        (kind.empty() || doc_among(one.kinds, kind))) {
      return one.words != nullptr;
    }
  }
  if (!std::strncmp(check, "js_", 3)) {
    for (const DocScript* sc : doc_scripts_on(d, layer)) {
      for (const DocValue& one : sc->values) {
        if (!std::strcmp(one.name, check)) return one.words != nullptr;
      }
    }
  }
  return false;
}

DocSample doc_eval_held_sample(Doc& d, int layer, const char* name,
                               const core::Property* p, double at,
                               double otherwise) {
  if (!p) {
    DocSample s;
    if (is_schema_word_prop(d, layer, name)) {
      s.is_word = true;
      s.a_word = s.b_word = doc_script_default_word(d, layer, name);
    } else {
      s.a_num = s.b_num = otherwise;
    }
    return s;
  }
  if (!p->hasWord || p->hasNumeric) {
    DocSample s;
    s.a_num = s.b_num = doc_eval_held_prop(d, layer, name, p, at, otherwise);
    return s;
  }
  const size_t n = p->key_count();
  if (d.held.bar_from_start.empty() && d.held.key_moves.empty())
    return doc_prop_sample(d, *p, doc_stepped_count(d, layer, n, at), otherwise);
  if (d.held.bar_shift != 0.0 && d.held.bar_from_start.count(layer) != 0 &&
      strcmp(name, "start") && strcmp(name, "duration") &&
      strcmp(name, "order") && strcmp(name, "parent")) {
    const bool animated =
        p->keyframes.size() > 1 ||
        (p->keyframes.size() == 1 && p->keyframes[0].time != 0.0);
    if (animated)
      return doc_prop_sample(
          d, *p, doc_stepped_count(d, layer, n, at) - d.held.bar_shift,
          otherwise);
  }
  if (!d.held.key_moves.empty() && n > 0) {
    if (const auto it = d.held.key_moves.find(layer);
        it != d.held.key_moves.end() && !it->second.empty()) {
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
        shifted.hasWord = true;
        shifted.isWord = true;
        shifted.word = p->word;
        shifted.loop = p->loop;
        shifted.keyframes.reserve(n);
        for (const size_t j : idx) {
          core::Keyframe kf = p->keyframes.empty() ? core::Keyframe{} : p->keyframes[j];
          kf.isWord = true;
          if (p->keyframes.empty()) kf.word = p->word;
          kf.time = next_at[j];
          shifted.keyframes.push_back(std::move(kf));
        }
        return doc_prop_sample(d, shifted, doc_stepped_count(d, layer, n, at),
                               otherwise);
      }
    }
  }
  return doc_prop_sample(d, *p, doc_stepped_count(d, layer, n, at), otherwise);
}

void apply_pipes_to_sample(Doc& d, int layer, const char* prop_name,
                           const std::vector<DocValueCache::SignalPipe>& pipes,
                           const EvalCtx& ctx, DocSample& s) {
  for (const auto& pipe : pipes) {
    if (pipe.muted) continue;
    const double sig = eval_signal_source(d, layer, prop_name, pipe, ctx);
    double mapped;
    if (!pipe.min_prop.empty() && !pipe.amt_prop.empty()) {
      const double lo =
          doc_number(d, layer, pipe.min_prop.c_str(), ctx.time, 0.0);
      const double hi =
          doc_number(d, layer, pipe.amt_prop.c_str(), ctx.time, 0.0);
      mapped = lo + (hi - lo) * sig;
    } else {
      mapped = pipe.lo + (pipe.hi - pipe.lo) * sig;
      if (!pipe.amt_prop.empty()) {
        mapped *= doc_number(d, layer, pipe.amt_prop.c_str(), ctx.time, 1.0);
      }
    }
    if (!std::isfinite(mapped)) continue;
    if (pipe.op == DocValueCache::SignalPipe::Op::Switch) {
      if (!pipe.switch_words.empty()) {
        const double t01 = std::clamp(mapped, 0.0, 1.0);
        const size_t k = pipe.switch_words.size();
        const size_t idx =
            std::min(k - 1, (size_t)std::floor(t01 * (double)k));
        s.is_word = true;
        s.a_word = s.b_word = pipe.switch_words[idx];
        s.how = Transition::Step;
        s.u = 0.0;
      }
      continue;
    }
    if (s.is_word) {
      switch (pipe.op) {
        case DocValueCache::SignalPipe::Op::Add:
          s.u = std::clamp(s.u + mapped, 0.0, 1.0);
          break;
        case DocValueCache::SignalPipe::Op::Multiply:
          s.u = std::clamp(s.u * mapped, 0.0, 1.0);
          break;
        case DocValueCache::SignalPipe::Op::Replace:
          s.u = std::clamp(mapped, 0.0, 1.0);
          break;
        case DocValueCache::SignalPipe::Op::Morph:
          s.a_word = s.word();
          s.b_word = pipe.to_word;
          s.how = pipe.how;
          s.u = std::clamp(mapped, 0.0, 1.0);
          break;
        case DocValueCache::SignalPipe::Op::Switch:
          break;
      }
    } else {
      double cur = s.number();
      switch (pipe.op) {
        case DocValueCache::SignalPipe::Op::Add:
          cur += mapped;
          break;
        case DocValueCache::SignalPipe::Op::Multiply:
          cur *= mapped;
          break;
        case DocValueCache::SignalPipe::Op::Replace:
          cur = mapped;
          break;
        case DocValueCache::SignalPipe::Op::Morph:
          if (!pipe.to_word.empty()) {
            s.is_word = true;
            s.a_word = s.word();
            s.b_word = pipe.to_word;
          }
          s.how = pipe.how;
          s.u = std::clamp(mapped, 0.0, 1.0);
          continue;
        case DocValueCache::SignalPipe::Op::Switch:
          continue;
      }
      if (std::isfinite(cur)) {
        s.a_num = s.b_num = cur;
        s.u = 0.0;
      }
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

bool doc_has_signals(Doc& d, int layer) {
  return doc_layer_pipes_entry(d, layer).has_active;
}

bool doc_signal_base(Doc& d, int layer, const char* name, double at,
                     double otherwise, double* base_out) {
  if (!base_out || layer < 0 || !name || !*name) return false;
  const auto pipes = doc_pipes_ref(d, layer, name);
  if (!pipes) return false;
  bool has_active_num = false;
  for (const auto& p : *pipes) {
    if (!p.muted && (p.op == DocValueCache::SignalPipe::Op::Add ||
                     p.op == DocValueCache::SignalPipe::Op::Multiply ||
                     p.op == DocValueCache::SignalPipe::Op::Replace)) {
      has_active_num = true;
      break;
    }
  }
  if (!has_active_num) return false;
  if (const auto* tr = d.held.tried_for(layer)) {
    if (const auto tried = tr->find(name); tried != tr->end()) {
      *base_out = tried->second;
      return true;
    }
  }
  const core::Property* p = doc_prop_of(d, layer, name);
  *base_out = doc_eval_held_prop(d, layer, name, p, at, otherwise);
  return true;
}

DocSample doc_sample(Doc& d, int layer, const char* name, const EvalCtx& ctx,
                     double otherwise) {
  doc_note_used(d.build_track, layer, name);
  DocSample s;
  if (!name || !*name) {
    s.a_num = s.b_num = otherwise;
    return s;
  }
  if (!d.held.bar_spans.empty()) {
    if (const auto it = d.held.bar_spans.find(layer);
        it != d.held.bar_spans.end()) {
      if (!strcmp(name, "start")) {
        s.a_num = s.b_num = it->second.start;
        return s;
      }
      if (!strcmp(name, "duration")) {
        s.a_num = s.b_num = it->second.duration;
        return s;
      }
      if (it->second.hasBegin && !strcmp(name, "begin")) {
        s.a_num = s.b_num = it->second.begin;
        return s;
      }
      if (it->second.updateElementLength && !strcmp(name, "element_length")) {
        s.a_num = s.b_num = it->second.duration;
        return s;
      }
    }
  }
  if (!d.held.bar_from_start.empty() && !strcmp(name, "start")) {
    if (const auto it = d.held.bar_from_start.find(layer);
        it != d.held.bar_from_start.end()) {
      s.a_num = s.b_num = std::max(0.0, it->second + d.held.bar_shift);
      return s;
    }
  }
  if (const auto* sd = d.held.said_for(layer)) {
    if (const auto said = sd->find(name); said != sd->end()) {
      s.is_word = true;
      s.a_word = s.b_word = said->second;
      if (const auto pipes = doc_pipes_ref(d, layer, name))
        apply_pipes_to_sample(d, layer, name, *pipes, ctx, s);
      return s;
    }
  }
  if (const auto* tr = d.held.tried_for(layer)) {
    if (const auto tried = tr->find(name); tried != tr->end()) {
      s.a_num = s.b_num = tried->second;
      if (const auto pipes = doc_pipes_ref(d, layer, name))
        apply_pipes_to_sample(d, layer, name, *pipes, ctx, s);
      return s;
    }
  }
  doc_core_refresh(d);
  if (d.solver.reading) d.solver.reading->insert(layer);
  const core::Layer* coreLayer = d.core.committed_layer(layer);
  const core::Property* p = nullptr;
  if (coreLayer) {
    const auto pit = coreLayer->properties.find(std::string_view(name));
    if (pit != coreLayer->properties.end()) p = &pit->second;
  }
  s = doc_eval_held_sample(d, layer, name, p, ctx.time, otherwise);
  if (const auto pipes = doc_pipes_ref(d, layer, name, coreLayer))
    apply_pipes_to_sample(d, layer, name, *pipes, ctx, s);
  // If an ancestor group exposes this discrete/word property and overrides the
  // published slot, delegate evaluation to the group's slot (supports keyframes & signals).
  static thread_local bool in_exposed_sample = false;
  if (!in_exposed_sample && s.is_word && layer > 0 && name && *name &&
      std::strncmp(name, "pub_", 4) != 0 && std::strcmp(name, "exposed") != 0 &&
      std::strcmp(name, "parent") != 0 && std::strcmp(name, "kind") != 0) {
    int expGroup = 0;
    std::string expSlot;
    if (doc_exposed_source(d, layer, name, &expGroup, &expSlot)) {
      const bool groupHasWord =
          !doc_word_ref(d, expGroup, expSlot.c_str()).empty() ||
          doc_prop_of(d, expGroup, expSlot.c_str()) != nullptr ||
          doc_pipes_ref(d, expGroup, expSlot.c_str()) != nullptr;
      if (groupHasWord) {
        in_exposed_sample = true;
        s = doc_sample(d, expGroup, expSlot.c_str(), ctx, otherwise);
        in_exposed_sample = false;
      }
    }
  }
  // Propagate Each-group word morphs (~ / @) to member discrete properties
  // (fill, stroke, shape, blend, text, etc.).
  static thread_local bool in_each_word_pass = false;
  if (!in_each_word_pass && s.is_word && layer > 0 && name && *name &&
      doc_has_any_each_groups(d)) {
    const std::string_view sv(name);
    if (sv != "kind" && sv != "name" && sv != "signals" &&
        sv != "group_apply" && sv != "group_links" && sv != "fx" &&
        sv != "fx_off") {
      const auto& gms = doc_each_group_members_ref(d, layer);
      if (!gms.empty()) {
        in_each_word_pass = true;
        for (const EachGroupMember& gm : gms) {
          if (const auto gpipes = doc_pipes_ref(d, gm.group, name)) {
            const EvalCtx gctx = doc_each_eval_ctx(d, gm.group, layer, ctx.time);
            apply_pipes_to_sample(d, gm.group, name, *gpipes, gctx, s);
          }
        }
        in_each_word_pass = false;
      }
    }
  }
  return s;
}

double doc_stage_now(const Doc& d) { return d.stage ? d.stage->now : 0.0; }

namespace {

bool parse_hex_color(const std::string& raw, bool& has_hash, bool& has_alpha,
                     double rgba[4]) {
  return parse_hex_rgba(trim_ascii(raw), rgba, /*allow_alpha=*/true,
                        /*allow_hash=*/true, &has_alpha, &has_hash);
}

double srgb_to_linear(double c) {
  return c <= 0.04045 ? c / 12.92 : std::pow((c + 0.055) / 1.055, 2.4);
}
double linear_to_srgb(double c) {
  c = std::clamp(c, 0.0, 1.0);
  return c <= 0.0031308 ? 12.92 * c : 1.055 * std::pow(c, 1.0 / 2.4) - 0.055;
}

void rgb_to_oklab(const double rgb[3], double lab[3]) {
  const double r = srgb_to_linear(rgb[0]), g = srgb_to_linear(rgb[1]),
               b = srgb_to_linear(rgb[2]);
  const double l = std::cbrt(0.4122214708 * r + 0.5363325363 * g +
                             0.0514459929 * b);
  const double m = std::cbrt(0.2119034982 * r + 0.6806995451 * g +
                             0.1073969566 * b);
  const double s = std::cbrt(0.0883024619 * r + 0.2817188376 * g +
                             0.6299787005 * b);
  lab[0] = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s;
  lab[1] = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s;
  lab[2] = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s;
}

void oklab_to_rgb(const double lab[3], double rgb[3]) {
  const double l_ = lab[0] + 0.3963377774 * lab[1] + 0.2158037573 * lab[2];
  const double m_ = lab[0] - 0.1055613458 * lab[1] - 0.0638541728 * lab[2];
  const double s_ = lab[0] - 0.0894841775 * lab[1] - 1.2914855480 * lab[2];
  const double l = l_ * l_ * l_, m = m_ * m_ * m_, s = s_ * s_ * s_;
  rgb[0] = linear_to_srgb(+4.0767416621 * l - 3.3077115913 * m +
                          0.2309699292 * s);
  rgb[1] = linear_to_srgb(-1.2684380046 * l + 2.6097574011 * m -
                          0.3413193965 * s);
  rgb[2] = linear_to_srgb(-0.0041960863 * l - 0.7034186147 * m +
                          1.7076147010 * s);
}

bool morph_hex_color(const std::string& a, const std::string& b, double u,
                     std::string& out) {
  bool hashA = false, hashB = false, alphaA = false, alphaB = false;
  double cA[4], cB[4];
  if (!parse_hex_color(a, hashA, alphaA, cA) ||
      !parse_hex_color(b, hashB, alphaB, cB))
    return false;
  double labA[3], labB[3], labM[3], rgbM[3];
  rgb_to_oklab(cA, labA);
  rgb_to_oklab(cB, labB);
  for (int i = 0; i < 3; ++i) labM[i] = labA[i] + (labB[i] - labA[i]) * u;
  oklab_to_rgb(labM, rgbM);
  const double alpha = std::clamp(cA[3] + (cB[3] - cA[3]) * u, 0.0, 1.0);
  auto to_u8 = [](double v) -> unsigned {
    return (unsigned)std::clamp((int)std::lround(v * 255.0), 0, 255);
  };
  char buf[16];
  const char* pfx = (hashA || hashB) ? "#" : "";
  if (alphaA || alphaB)
    std::snprintf(buf, sizeof(buf), "%s%02x%02x%02x%02x", pfx, to_u8(rgbM[0]),
                  to_u8(rgbM[1]), to_u8(rgbM[2]), to_u8(alpha));
  else
    std::snprintf(buf, sizeof(buf), "%s%02x%02x%02x", pfx, to_u8(rgbM[0]),
                  to_u8(rgbM[1]), to_u8(rgbM[2]));
  out = buf;
  return true;
}

std::vector<std::string> split_utf8_chars(const std::string& s) {
  std::vector<std::string> out;
  for (size_t i = 0; i < s.size();) {
    const unsigned char c = (unsigned char)s[i];
    size_t len = (c < 0x80) ? 1 : (c < 0xE0) ? 2 : (c < 0xF0) ? 3 : 4;
    if (i + len > s.size()) len = s.size() - i;
    out.push_back(s.substr(i, len));
    i += len;
  }
  return out;
}

std::string scramble_words(const std::string& a, const std::string& b,
                           double u) {
  const auto ca = split_utf8_chars(a);
  const auto cb = split_utf8_chars(b);
  const size_t n =
      (size_t)std::lround((double)ca.size() +
                          ((double)cb.size() - (double)ca.size()) * u);
  const size_t split = (size_t)std::lround((double)n * u);
  std::string out;
  for (size_t i = 0; i < n; ++i) {
    if (i < split) {
      if (i < cb.size()) out += cb[i];
    } else if (i < ca.size()) {
      out += ca[i];
    } else if (i < cb.size()) {
      out += cb[i];
    }
  }
  return out;
}

struct RampStop {
  double pos = -1.0;
  double lab[3] = {0.0, 0.0, 0.0};
  double alpha = 1.0;
  bool has_hash = false;
  bool has_alpha = false;
};

bool parse_color_ramp(const std::string& raw, std::vector<RampStop>& out) {
  out.clear();
  std::istringstream in(raw);
  std::string tok;
  while (in >> tok) {
    const size_t at = tok.find('@');
    const std::string col = (at == std::string::npos) ? tok : tok.substr(0, at);
    RampStop st;
    double rgba[4];
    if (!parse_hex_color(col, st.has_hash, st.has_alpha, rgba)) return false;
    rgb_to_oklab(rgba, st.lab);
    st.alpha = rgba[3];
    if (at != std::string::npos) {
      char* end = nullptr;
      const double p = std::strtod(tok.c_str() + at + 1, &end);
      if (end && end != tok.c_str() + at + 1 && std::isfinite(p))
        st.pos = std::clamp(p, 0.0, 1.0);
    }
    out.push_back(st);
  }
  if (out.empty()) return false;
  if (out.size() == 1) {
    out[0].pos = 0.0;
    return true;
  }
  for (size_t i = 0; i < out.size(); ++i) {
    if (out[i].pos < 0.0) out[i].pos = (double)i / (double)(out.size() - 1);
    if (i > 0) out[i].pos = std::max(out[i].pos, out[i - 1].pos);
  }
  return true;
}

void sample_ramp_oklab(const std::vector<RampStop>& stops, double pos,
                       double lab[3], double& alpha) {
  if (stops.size() == 1 || pos <= stops.front().pos) {
    for (int i = 0; i < 3; ++i) lab[i] = stops.front().lab[i];
    alpha = stops.front().alpha;
    return;
  }
  if (pos >= stops.back().pos) {
    for (int i = 0; i < 3; ++i) lab[i] = stops.back().lab[i];
    alpha = stops.back().alpha;
    return;
  }
  size_t i = 0;
  while (i + 1 < stops.size() && stops[i + 1].pos < pos) ++i;
  const double span = stops[i + 1].pos - stops[i].pos;
  const double f = span > 1e-9 ? std::clamp((pos - stops[i].pos) / span, 0.0, 1.0) : 0.0;
  for (int k = 0; k < 3; ++k)
    lab[k] = stops[i].lab[k] + (stops[i + 1].lab[k] - stops[i].lab[k]) * f;
  alpha = stops[i].alpha + (stops[i + 1].alpha - stops[i].alpha) * f;
}

bool morph_color_ramp(const std::string& a, const std::string& b, double u,
                      std::string& out) {
  std::vector<RampStop> ra, rb;
  if (!parse_color_ramp(a, ra) || !parse_color_ramp(b, rb)) return false;
  if (ra.size() == 1 && rb.size() == 1) return morph_hex_color(a, b, u, out);
  const size_t n = std::clamp<size_t>(std::max(ra.size(), rb.size()), 2, 8);
  bool any_hash = false, any_alpha = false;
  for (const auto& s : ra) any_hash |= s.has_hash, any_alpha |= s.has_alpha;
  for (const auto& s : rb) any_hash |= s.has_hash, any_alpha |= s.has_alpha;
  auto to_u8 = [](double v) -> unsigned {
    return (unsigned)std::clamp((int)std::lround(v * 255.0), 0, 255);
  };
  const char* pfx = any_hash ? "#" : "";
  out.clear();
  for (size_t i = 0; i < n; ++i) {
    const double pos = (double)i / (double)(n - 1);
    double labA[3], labB[3], labM[3], rgbM[3], alphaA = 1.0, alphaB = 1.0;
    sample_ramp_oklab(ra, pos, labA, alphaA);
    sample_ramp_oklab(rb, pos, labB, alphaB);
    for (int k = 0; k < 3; ++k) labM[k] = labA[k] + (labB[k] - labA[k]) * u;
    oklab_to_rgb(labM, rgbM);
    const double alpha = std::clamp(alphaA + (alphaB - alphaA) * u, 0.0, 1.0);
    char buf[32];
    if (any_alpha)
      std::snprintf(buf, sizeof(buf), "%s%02x%02x%02x%02x", pfx, to_u8(rgbM[0]),
                    to_u8(rgbM[1]), to_u8(rgbM[2]), to_u8(alpha));
    else
      std::snprintf(buf, sizeof(buf), "%s%02x%02x%02x", pfx, to_u8(rgbM[0]),
                    to_u8(rgbM[1]), to_u8(rgbM[2]));
    if (i > 0) out += ' ';
    out += buf;
  }
  return true;
}

std::string resolve_sample_word(const char* name, const DocSample& s) {
  if (!s.blending()) return s.word();
  if (s.how == Transition::Scramble)
    return scramble_words(s.a_word, s.b_word, s.u);
  if (s.how != Transition::Step) {
    std::string hex;
    if (morph_color_ramp(s.a_word, s.b_word, s.u, hex)) return hex;
    if (name && (!std::strcmp(name, "box_shape") ||
                 !std::strcmp(name, "avoid_shape")) &&
        (s.how == Transition::Morph || s.how == Transition::Auto)) {
      char buf[32];
      std::snprintf(buf, sizeof(buf), "%.4f", s.u);
      return "morph|" + s.a_word + "|" + s.b_word + "|" + buf;
    }
  }
  return s.word();
}

EvalCtx doc_default_ctx(const Doc& d, double at) {
  EvalCtx ctx;
  ctx.time = at;
  if (d.copy_context.n > 1) {
    ctx.index = d.copy_context.copy;
    ctx.count = d.copy_context.n;
  }
  if (d.copy_context.has_at) {
    ctx.x = d.copy_context.at.x;
    ctx.y = d.copy_context.at.y;
    ctx.z = d.copy_context.at.z;
  }
  return ctx;
}

}  // namespace

std::string doc_word_at(Doc& d, int layer, const char* name, double at) {
  const DocSample s = doc_sample(d, layer, name, doc_default_ctx(d, at), 0.0);
  if (s.is_word) {
    const std::string w = resolve_sample_word(name, s);
    if (d.build_track.deps && d.build_track.pause == 0 && name && *name) {
      if (layer == d.build_track.layer)
        d.build_track.deps->words.try_emplace(name, w);
      else
        d.build_track.deps->cross[layer].insert(name);
    }
    return w;
  }
  return doc_word(d, layer, name);
}

double doc_number(Doc& d, int layer, const char* name, const EvalCtx& ctx,
                  double otherwise) {
  const double at = ctx.time;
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
  if (!d.held.bar_spans.empty()) {
    if (const auto it = d.held.bar_spans.find(layer);
        it != d.held.bar_spans.end()) {
      if (!strcmp(name, "start")) return record(it->second.start);
      if (!strcmp(name, "duration")) return record(it->second.duration);
      if (it->second.hasBegin && !strcmp(name, "begin"))
        return record(it->second.begin);
      if (it->second.updateElementLength && !strcmp(name, "element_length"))
        return record(it->second.duration);
    }
  }
  if (!d.held.bar_from_start.empty() && !strcmp(name, "start")) {
    if (const auto it = d.held.bar_from_start.find(layer);
        it != d.held.bar_from_start.end())
      return record(std::max(0.0, it->second + d.held.bar_shift));
  }
  if (const auto* tr = d.held.tried_for(layer)) {
    if (const auto tried = tr->find(name); tried != tr->end()) {
      double v = tried->second;
      if (const auto pipes = doc_pipes_ref(d, layer, name)) {
        DocSample s;
        s.a_num = s.b_num = v;
        apply_pipes_to_sample(d, layer, name, *pipes, ctx, s);
        v = s.number();
      }
      return record(v);
    }
  }
  doc_core_refresh(d);
  if (d.solver.reading) d.solver.reading->insert(layer);
  const core::Layer* coreLayer =
      (name && *name) ? d.core.committed_layer(layer) : nullptr;
  const core::Property* p = nullptr;
  if (coreLayer) {
    const auto pit = coreLayer->properties.find(std::string_view(name));
    if (pit != coreLayer->properties.end()) p = &pit->second;
  }
  if (!strcmp(name, "target")) {
    if (!p || !p->hasNumeric) return record(otherwise);
    const size_t n = p->key_count();
    const double stepped = doc_stepped_count(d, layer, n, at);
    const bool shifted = d.held.bar_from_start.count(layer) != 0 &&
                         std::fabs(d.held.bar_shift) > 1e-12;
    const auto mvIt = d.held.key_moves.find(layer);
    bool hasMoves = false;
    if (mvIt != d.held.key_moves.end()) {
      for (const auto& m : mvIt->second) {
        if (m.property.empty() || m.property == "target") {
          hasMoves = true;
          break;
        }
      }
    }
    if (!shifted && !hasMoves) {
      double held = p->key_value(0);
      for (size_t i = 0; i < n && p->key_time(i) <= stepped + 1e-9; ++i)
        held = p->key_value(i);
      return record((double)std::llround(held));
    }
    std::vector<std::pair<double, double>> kvs;
    kvs.reserve(n);
    for (size_t i = 0; i < n; ++i) {
      double t = p->key_time(i);
      if (shifted) t = std::max(0.0, t + d.held.bar_shift);
      kvs.emplace_back(t, p->key_value(i));
    }
    if (hasMoves) {
      for (const auto& m : mvIt->second) {
        if (!m.property.empty() && m.property != "target") continue;
        for (auto& kv : kvs) {
          if (std::fabs(kv.first - m.from) <= 1e-4) {
            kv.first = std::max(0.0, m.to);
            break;
          }
        }
      }
    }
    std::stable_sort(
        kvs.begin(), kvs.end(),
        [](const auto& a, const auto& b) { return a.first < b.first; });
    double held = kvs.front().second;
    for (const auto& kv : kvs) {
      if (kv.first <= stepped + 1e-9)
        held = kv.second;
      else
        break;
    }
    return record((double)std::llround(held));
  }
  double val = doc_eval_held_prop(d, layer, name, p, at, otherwise);
  if (const auto pipes = doc_pipes_ref(d, layer, name, coreLayer)) {
    DocSample s;
    s.a_num = s.b_num = val;
    apply_pipes_to_sample(d, layer, name, *pipes, ctx, s);
    val = s.number();
  }
  // If an ancestor group publishes this numeric property (`exposed`) and holds a
  // value, keyframe, drag overlay, or signal for the published slot, let the
  // group's control drive this child's base value before Each-group modulation.
  static thread_local bool in_exposed_num = false;
  if (!in_exposed_num && layer > 0 && name && *name &&
      std::strncmp(name, "pub_", 4) != 0 && std::strcmp(name, "parent") != 0 &&
      std::strcmp(name, "start") != 0 && std::strcmp(name, "duration") != 0 &&
      std::strcmp(name, "order") != 0) {
    int expGroup = 0;
    std::string expSlot;
    if (doc_exposed_source(d, layer, name, &expGroup, &expSlot)) {
      const auto* gtr = d.held.tried_for(expGroup);
      const bool groupTried = gtr && gtr->find(expSlot) != gtr->end();
      const core::Property* gp = doc_prop_of(d, expGroup, expSlot.c_str());
      const bool groupHasNum =
          groupTried || (gp && gp->hasNumeric) ||
          doc_pipes_ref(d, expGroup, expSlot.c_str()) != nullptr;
      if (groupHasNum) {
        in_exposed_num = true;
        val = doc_number(d, expGroup, expSlot.c_str(), ctx, val);
        in_exposed_num = false;
      }
    }
  }
  // Universal Each-group signal passthrough for member-owned properties (e.g. shape `round`,
  // text `letter_spacing`, member effects) dropped onto a Group card.
  // Transform & opacity are already applied per-member in `place.cpp` and `doc_group_opacity`.
  static thread_local bool in_each_prop_pass = false;
  if (!in_each_prop_pass && layer > 0 && name && *name &&
      doc_has_any_each_groups(d)) {
    const std::string_view sv(name);
    const bool skip =
        sv == "x" || sv == "y" || sv == "z" || sv == "size" ||
        sv == "scale_x" || sv == "scale_y" || sv == "scale_z" ||
        sv == "rotate" || sv == "rotate_x" || sv == "rotate_y" ||
        sv == "opacity" || sv == "parent" || sv == "start" || sv == "end" ||
        sv == "order" || sv == "visible" || sv == "solo" || sv == "lock" ||
        sv == "target" ||
        (sv.size() > 11 && sv.substr(sv.size() - 11) == "_mod_amount") ||
        (sv.size() > 8 && sv.substr(sv.size() - 8) == "_mod_min") ||
        (sv.size() > 10 && sv.substr(sv.size() - 10) == "_mod_phase");
    if (!skip) {
      const auto& gms = doc_each_group_members_ref(d, layer);
      if (!gms.empty()) {
        const bool hasColon = std::strchr(name, ':') != nullptr;
        in_each_prop_pass = true;
        for (const EachGroupMember& gm : gms) {
          auto gpipes = doc_pipes_ref(d, gm.group, name);
          const char* matchProp = name;
          std::string stripped;
          if (!gpipes && hasColon) {
            stripped = fx_entry_path(name);
            if (!stripped.empty() && stripped != name) {
              gpipes = doc_pipes_ref(d, gm.group, stripped.c_str());
              matchProp = stripped.c_str();
            }
          }
          if (gpipes) {
            const EvalCtx gctx =
                doc_each_eval_ctx(d, gm.group, layer, ctx.time);
            DocSample s;
            s.a_num = s.b_num = val;
            apply_pipes_to_sample(d, gm.group, matchProp, *gpipes, gctx, s);
            val = s.number();
          }
        }
        in_each_prop_pass = false;
      }
    }
  }
  return record(val);
}

bool doc_audio_sample_time(Doc& d, int layer, double at, double* out_sec,
                           double* out_vol) {
  if (layer <= 0 || !out_sec) return false;
  if (!doc_layer_active_at(d, layer, at)) return false;
  const double vol = std::max(0.0, doc_number(d, layer, "volume", at, 1.0));
  if (out_vol) *out_vol = vol;
  const double localAt = doc_element_now(d, layer, at);
  const double start = doc_number(d, layer, "start", 0, 0.0);
  const double lasts = doc_lasts(d, layer);
  const double begin = doc_number(d, layer, "begin", 0, 0.0);
  const double speed = doc_number(d, layer, "speed", localAt, 1.0);
  double own = speed < 0.0 ? begin + (start + lasts - localAt) * (-speed)
                           : begin + (localAt - start) * speed;
  if (doc_prop_of(d, layer, "time_remap") != nullptr ||
      doc_pipes_ref(d, layer, "time_remap") != nullptr) {
    own = std::max(0.0, doc_number(d, layer, "time_remap", localAt, own));
  }
  if (!std::isfinite(own) || own < 0.0) return false;
  *out_sec = own;
  return true;
}

double doc_number(Doc& d, int layer, const char* name, double at,
                  double otherwise) {
  return doc_number(d, layer, name, doc_default_ctx(d, at), otherwise);
}

double doc_signal_own(Doc& d, int layer, const char* name, double at,
                      double shown) {
  if (layer < 0 || !name || !*name) return shown;
  const auto pipes = doc_pipes_ref(d, layer, name);
  if (!pipes) return shown;
  bool has_active_num = false;
  for (const auto& p : *pipes) {
    if (!p.muted && (p.op == DocValueCache::SignalPipe::Op::Add ||
                     p.op == DocValueCache::SignalPipe::Op::Multiply ||
                     p.op == DocValueCache::SignalPipe::Op::Replace)) {
      has_active_num = true;
      break;
    }
  }
  if (!has_active_num) return shown;
  // Numeric `+` / `*` pipe stacks are affine in Base: evaluate at 0 and 1 to invert exactly.
  const EvalCtx ctx = doc_default_ctx(d, at);
  DocSample s0;
  s0.a_num = s0.b_num = 0.0;
  apply_pipes_to_sample(d, layer, name, *pipes, ctx, s0);
  DocSample s1;
  s1.a_num = s1.b_num = 1.0;
  apply_pipes_to_sample(d, layer, name, *pipes, ctx, s1);
  const double offset = s0.number();
  const double slope = s1.number() - offset;
  if (!std::isfinite(offset) || !std::isfinite(slope) || std::abs(slope) < 1e-6)
    return shown;
  const double base = (shown - offset) / slope;
  return std::isfinite(base) ? base : shown;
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
  static thread_local bool in_exposed_word = false;
  if (!in_exposed_word && layer > 0 && std::strncmp(name, "pub_", 4) != 0 &&
      std::strcmp(name, "exposed") != 0 && std::strcmp(name, "parent") != 0 &&
      std::strcmp(name, "kind") != 0 && std::strcmp(name, "group_apply") != 0 &&
      std::strcmp(name, "group_links") != 0) {
    in_exposed_word = true;
    int expGroup = 0;
    std::string expSlot;
    if (doc_exposed_source(d, layer, name, &expGroup, &expSlot)) {
      const std::string& gw = doc_word_ref(d, expGroup, expSlot.c_str());
      in_exposed_word = false;
      if (!gw.empty()) return record(gw);
    } else {
      in_exposed_word = false;
    }
  }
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

std::vector<DocExposedSlot> doc_exposed_slots(Doc& d, int group) {
  std::vector<DocExposedSlot> out;
  if (group <= 0) return out;
  const std::string& raw = doc_word_ref(d, group, "exposed");
  if (raw.empty()) return out;
  std::istringstream lines(raw);
  std::string line;
  while (std::getline(lines, line)) {
    std::istringstream in(line);
    DocExposedSlot s;
    if (!(in >> s.slot_key >> s.child_layer >> s.child_prop)) continue;
    if (s.slot_key.rfind("pub_", 0) != 0 || s.child_layer <= 0 ||
        s.child_layer == group || s.child_prop.empty())
      continue;
    std::getline(in, s.label);
    const size_t first = s.label.find_first_not_of(" \t\r\n");
    if (first == std::string::npos)
      s.label = s.child_prop;
    else {
      const size_t last = s.label.find_last_not_of(" \t\r\n");
      s.label = s.label.substr(first, last - first + 1);
    }
    out.push_back(std::move(s));
  }
  return out;
}

bool doc_exposed_source(Doc& d, int child, const char* prop, int* out_group,
                        std::string* out_slot_key) {
  if (child <= 0 || !prop || !*prop) return false;
  doc_core_refresh(d);
  int cur = child;
  for (int depth = 0; depth < 16; ++depth) {
    const core::Layer* cl = d.core.committed_layer(cur);
    if (!cl) break;
    const auto pit = cl->properties.find(std::string_view("parent"));
    if (pit == cl->properties.end() || !pit->second.hasNumeric) break;
    const int p = (int)std::lround(pit->second.key_value(0));
    if (p <= 0 || p == cur || p == child) break;
    cur = p;
    const std::string& raw = doc_word_ref(d, p, "exposed");
    if (raw.empty()) continue;
    for (const DocExposedSlot& slot : doc_exposed_slots(d, p)) {
      if (slot.child_layer == child && slot.child_prop == prop) {
        if (out_group) *out_group = p;
        if (out_slot_key) *out_slot_key = slot.slot_key;
        return true;
      }
    }
  }
  return false;
}

}  // namespace motolii
