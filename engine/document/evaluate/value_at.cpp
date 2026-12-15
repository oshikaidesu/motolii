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
#include <initializer_list>
#include <set>
#include <sstream>
#include <string>
#include <string_view>
#include <tuple>
#include <type_traits>
#include <unordered_map>
#include <utility>
#include <vector>

#include "base/color.h"
#include "base/color_morph.h"
#include "base/text_util.h"
#include "community/quickjs/script.h"
#include "core/layer_traits.h"
#include "document/card_table.h"
#include "document/document.h"
#include "document/evaluate/shown.h"
#include "document/scripts/scripts.h"
#include "document/signals/signals_eval.h"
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
    std::erase_if(d.place_cache.scripted, [&](const auto& kv) {
      if (drop.count(kv.first)) return true;
      for (const std::string& f : script_files(kv.second.from))
        if (DocScript* sc = doc_script_of(d, f); sc && sc->run && sc->run->asks())
          return true;
      return false;
    });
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

bool is_one_of(std::string_view s,
               std::initializer_list<std::string_view> vals) {
  for (std::string_view v : vals)
    if (s == v) return true;
  return false;
}

struct BoolGuard {
  bool& flag;
  explicit BoolGuard(bool& f) : flag(f) { flag = true; }
  ~BoolGuard() { flag = false; }
};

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
  ~EasingJsVm() { shutdown(); }

  void shutdown() {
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

  static bool read_cstr(JSContext* cx, JSValueConst val, std::string& out) {
    const char* raw = JS_ToCString(cx, val);
    if (!raw) return false;
    out.assign(raw);
    JS_FreeCString(cx, raw);
    return true;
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
    std::string spec;
    if (!read_cstr(cx, argv[0], spec)) return JS_EXCEPTION;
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
    std::string spec;
    if (JS_ToFloat64(cx, &uu, argv[1]) || !read_cstr(cx, argv[0], spec))
      return JS_EXCEPTION;
    static const std::string bundle =
        (doc_engine("third_party/anime") / "anime.umd.min.js").generic_string();
    std::string err;
    const double went = anime_ease(bundle, spec, uu, &err);
    return err.empty() ? JS_NewFloat64(cx, went)
                       : JS_ThrowInternalError(cx, "%s", err.c_str());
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
      shutdown();
      return false;
    }
    JS_SetContextOpaque(cx, this);
    JSValue global = JS_GetGlobalObject(cx);
    for (const auto& [name, fn, argc] : std::array<std::tuple<const char*, JSCFunction*, int>, 4>{{
             {"bezier", &js_bezier, 5},
             {"way", &js_way, 2},
             {"easing", &js_way, 2},
             {"anime", &js_anime, 2},
         }}) {
      JS_SetPropertyStr(cx, global, name, JS_NewCFunction(cx, fn, name, argc));
    }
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
      shutdown();
      return false;
    }
    JS_FreeValue(cx, res);
    return true;
  }

  std::string take_exception() {
    JSValue exc = JS_GetException(cx);
    std::string msg = timed_out ? "easing expression timed out" : "";
    if (msg.empty() && !read_cstr(cx, exc, msg)) msg = "easing expression error";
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

const char* find_named_way(std::string_view name) {
  for (const auto& one : named_ways)
    if (name == one.name) return one.goes;
  return nullptr;
}

}  // namespace

bool doc_easing_has_named(Doc& d, const std::string& name) {
  doc_core_refresh(d);
  return d.core.find_easing(name) != nullptr || find_named_way(name) != nullptr;
}

bool doc_easing_eval(Doc& d, const std::string& expression, double u, double t,
                     double length, double a, double b, const double* p,
                     double& out, std::string* error) {
  auto fail = [&](const std::string& msg) {
    if (error) *error = msg;
    d.error = msg;
    return false;
  };
  EasingJsVm& vm = easing_js_vm();
  if (!vm.ensure_init()) return fail("failed to initialize easing JS runtime");
  struct Guard {
    EasingJsVm& vm;
    Doc* prev_doc;
    double prev_u;
    Guard(EasingJsVm& v, Doc* doc, double u_val)
        : vm(v), prev_doc(v.active_doc), prev_u(v.current_u) {
      ++vm.depth, vm.active_doc = doc, vm.current_u = u_val;
    }
    ~Guard() { vm.active_doc = prev_doc, vm.current_u = prev_u, --vm.depth; }
  } guard{vm, &d, u};
  if (vm.depth > 16) return out = a, true;
  if (vm.depth == 1) {
    vm.ticks = 0;
    vm.timed_out = false;
    JS_UpdateStackTop(vm.rt);
  }
  std::string err;
  JSValue fn = vm.compile(expression, err);
  if (JS_IsException(fn)) return fail(err);
  const double raw_args[9] = {u,           t,           length,
                              a,           b,           p ? p[0] : 0.0,
                              p ? p[1] : 0.0, p ? p[2] : 0.0, p ? p[3] : 0.0};
  JSValue args[9];
  for (int i = 0; i < 9; ++i) args[i] = JS_NewFloat64(vm.cx, raw_args[i]);
  JSValue res = JS_Call(vm.cx, fn, JS_UNDEFINED, 9, args);
  JS_FreeValue(vm.cx, fn);
  if (JS_IsException(res)) return fail(vm.take_exception());
  double val = 0.0;
  const bool nullish = JS_IsNull(res) || JS_IsUndefined(res);
  const bool conv_err = !nullish && JS_ToFloat64(vm.cx, &val, res) != 0;
  JS_FreeValue(vm.cx, res);
  if (conv_err) return fail(vm.take_exception());
  if (nullish || !std::isfinite(val))
    return fail("easing expression returned non-finite value");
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
  if (const char* goes = find_named_way(easing)) {
    double f = 0.0;
    return doc_easing_eval(d, goes, u, t, length, 0.0, 1.0, p, f)
               ? a + (b - a) * f
               : a;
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

struct KeySpan {
  size_t a = 0;
  size_t b = 0;
  double at = 0.0;
  double offset = 0.0;
  bool exact = true;
};

KeySpan resolve_key_span(const core::Property& p, double at,
                         bool allow_offset) {
  const auto& kfs = p.keyframes;
  if (!std::isfinite(at) || kfs.size() == 1 || at <= kfs.front().time)
    return {0, 0, at, 0.0, true};
  double offset = 0.0;
  if (at > kfs.back().time &&
      (p.loop == "cycle" || p.loop == "pingpong" ||
       (allow_offset && p.loop == "offset"))) {
    const double span = kfs.back().time - kfs.front().time;
    if (span > 1e-9) {
      const double rounds = std::floor((at - kfs.front().time) / span);
      const double left = at - kfs.front().time - rounds * span;
      at = p.loop == "pingpong" && std::fmod(rounds, 2.0) != 0.0
               ? kfs.back().time - left
               : kfs.front().time + left;
      if (allow_offset && p.loop == "offset")
        offset = rounds * (kfs.back().value - kfs.front().value);
    }
  }
  if (!std::isfinite(at) || at <= kfs.front().time)
    return {0, 0, at, offset, true};
  if (at >= kfs.back().time)
    return {kfs.size() - 1, kfs.size() - 1, at, offset, true};
  const auto upper = std::upper_bound(
      kfs.begin(), kfs.end(), at,
      [](double t, const core::Keyframe& kf) { return t < kf.time; });
  if (upper == kfs.begin()) return {0, 0, at, offset, true};
  if (upper == kfs.end())
    return {kfs.size() - 1, kfs.size() - 1, at, offset, true};
  const size_t i = static_cast<size_t>(upper - kfs.begin()) - 1;
  return {i, i + 1, at, offset, false};
}

double doc_prop_at(Doc& d, const core::Property& p, double at,
                   double otherwise) {
  if (!p.hasNumeric) return otherwise;
  if (p.keyframes.empty()) return p.number;
  const KeySpan seg = resolve_key_span(p, at, /*allow_offset=*/true);
  if (seg.exact) return p.keyframes[seg.a].value + seg.offset;
  const core::Keyframe& a = p.keyframes[seg.a];
  const core::Keyframe& b = p.keyframes[seg.b];
  const double span = b.time - a.time;
  const double u = span > 0.0 ? (seg.at - a.time) / span : 0.0;
  const double v =
      a.ownEasing.empty()
          ? a.value + (b.value - a.value) * interp_ease(doc_core_key_interp(a), u)
          : doc_went_by(d, a.ownEasing, u, seg.at - a.time, span, a.value,
                        b.value);
  return v + seg.offset;
}

double doc_stepped_count(Doc& d, int layer, size_t keyCount, double at) {
  if (keyCount < 2 || !layer) return at;
  return doc_layer_time(d, layer, at);
}

// Retimes nested element clock (intro/middle/outro; returns -1e9 if blank).
// Freeze holds the center of the last frame; adapted from AbsentMotion NestedScenes.kt (Apache-2.0).
double doc_element_clock(Doc& d, int el, double at) {
  const auto propAt0 = [&](const char* prop, double def) {
    const core::Property* p = doc_prop_of(d, el, prop);
    return p ? doc_prop_at(d, *p, 0.0, def) : def;
  };
  const double origin = doc_number(d, el, "start", 0, 0),
               scene_end = doc_number(d, el, "element_length", 0, 0.0);
  const double lasts =
      doc_number(d, el, "duration", 0, core::kDefaultLayerDuration);
  const double layer_end = lasts > 0.0 ? lasts : scene_end;
  const std::string method = doc_word(d, el, "retime");
  const double local = at - origin;
  if (method == "blank") return local < scene_end ? at : -1e9;
  const double intro = std::clamp(propAt0("retime_in", 0.0), 0.0, scene_end),
               out = propAt0("retime_out", 0.0);
  const double outro = out > 0.0 ? std::clamp(out, intro, scene_end) : scene_end;
  const double outro_start = layer_end - (scene_end - outro),
               room = outro_start - intro, span = outro - intro;
  double mapped = local;
  if (local >= outro_start) {
    mapped = outro + local - outro_start;
  } else if (local >= intro) {
    const double into = local - intro;
    if (method == "stretch" && room > 0.0) {
      mapped = intro + into * span / room;
    } else if (method == "loop") {
      mapped = intro + (span > 0.0 ? std::fmod(into, span) : 0.0);
    } else if (method == "loop_stretch" && span > 0.0 && room > 0.0) {
      const double each = room / std::max(1.0, std::round(room / span));
      mapped = intro + std::fmod(into, each) * span / each;
    } else {
      const double fps = d.stage ? screen_rate(*d.stage) : 60.0,
                   held = (std::ceil(outro * fps - 1e-9) - 0.5) / fps;
      mapped = into < span ? intro + into : std::max(intro, held);
    }
  }
  return origin + mapped;
}
}  // namespace

// Composes retiming from outermost to innermost ancestor element (`element_length > 0`).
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

double doc_layer_time(Doc& d, int layer, double at) {
  if (layer <= 0) return at;
  at = doc_element_now(d, layer, at);
  int rateLayer = 0;
  double r = 0.0;
  for (int cur = layer, depth = 0; cur > 0 && depth < 64; ++depth) {
    if (const core::Property* rate = doc_prop_of(d, cur, "frame_rate");
        rate && rate->hasNumeric && rate->key_value(0) > 0.0) {
      r = rate->key_value(0);
      rateLayer = cur;
      break;
    }
    const core::Property* up = doc_prop_of(d, cur, "parent");
    cur = (up && up->hasNumeric) ? (int)up->key_value(0) : 0;
  }
  if (!(r > 0.0)) return at;
  const core::Property* from = doc_prop_of(d, rateLayer, "start");
  const double start = (from && from->hasNumeric) ? from->key_value(0) : 0.0;
  return at <= start ? at : start + std::floor((at - start) * r + 1e-9) / r;
}

double doc_stepped(Doc& d, int layer, const DocKeys& k, double at) {
  return doc_stepped_count(d, layer, k.at.size(), at);
}

namespace {

const std::string* held_said(const Doc& d, int layer, const char* name) {
  if (const auto* sd = d.held.said_for(layer))
    if (const auto it = sd->find(name); it != sd->end()) return &it->second;
  return nullptr;
}

const double* held_tried(const Doc& d, int layer, const char* name) {
  if (const auto* tr = d.held.tried_for(layer))
    if (const auto it = tr->find(name); it != tr->end()) return &it->second;
  return nullptr;
}

// Evaluates a Property's base keyframe curve into a DocSample before signal pipes.
DocSample doc_prop_sample(Doc& d, const core::Property& p, double at,
                          double otherwise) {
  DocSample out;
  if (p.hasWord && !p.hasNumeric) {
    out.is_word = true;
    if (p.keyframes.empty()) {
      out.a_word = out.b_word = p.word;
      return out;
    }
    const KeySpan seg = resolve_key_span(p, at, /*allow_offset=*/false);
    if (seg.exact) {
      out.a_word = out.b_word = p.keyframes[seg.a].word;
      return out;
    }
    const core::Keyframe& a = p.keyframes[seg.a];
    const core::Keyframe& b = p.keyframes[seg.b];
    const double span = b.time - a.time;
    const double raw_u = span > 0.0 ? (seg.at - a.time) / span : 0.0;
    const double eased =
        a.ownEasing.empty()
            ? interp_ease(doc_core_key_interp(a), raw_u)
            : doc_went_by(d, a.ownEasing, raw_u, seg.at - a.time, span, 0.0,
                          1.0);
    out.a_word = a.word;
    out.b_word = b.word;
    out.u = std::isfinite(eased) ? std::clamp(eased, 0.0, 1.0) : 0.0;
    out.how = a.transition;
    return out;
  }
  out.a_num = out.b_num =
      p.hasNumeric ? doc_prop_at(d, p, at, otherwise) : otherwise;
  return out;
}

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
    for (const DocScript* sc : doc_scripts_on(d, layer))
      for (const DocValue& one : sc->values)
        if (!std::strcmp(one.name, check)) return one.words != nullptr;
  }
  return false;
}

// Applies active in-memory DocHeld time overlays (bar shift or keyframe slide)
// with a zero-copy fast path when no time overlay is active.
template <typename EvalFn>
auto eval_held_curve(Doc& d, int layer, const char* name,
                     const core::Property& p, double at, bool is_word,
                     EvalFn&& eval_fn) {
  const size_t n = p.key_count();
  const double stepped = doc_stepped_count(d, layer, n, at);
  if (d.held.bar_from_start.empty() && d.held.key_moves.empty())
    return eval_fn(p, stepped);
  if (d.held.bar_shift != 0.0 && d.held.bar_from_start.count(layer) != 0 &&
      !is_one_of(name, {"start", "duration", "order", "parent"})) {
    const bool animated =
        p.keyframes.size() > 1 ||
        (p.keyframes.size() == 1 && p.keyframes[0].time != 0.0);
    if (animated) return eval_fn(p, stepped - d.held.bar_shift);
  }
  if (!d.held.key_moves.empty() && n > 0) {
    if (const auto it = d.held.key_moves.find(layer);
        it != d.held.key_moves.end() && !it->second.empty()) {
      const double fps = std::max(1.0, doc_number(d, 0, "frame_rate", 0, 60.0));
      const double tol = 0.5001 / fps;
      bool any = false;
      for (const auto& mv : it->second) {
        if (!mv.property.empty() && mv.property != name) continue;
        for (size_t i = 0; i < n && !any; ++i)
          any = std::fabs(p.key_time(i) - mv.from) <= tol;
        if (any) break;
      }
      if (any) {
        std::vector<double> next_at(n);
        for (size_t i = 0; i < n; ++i) {
          const double curT = p.key_time(i);
          next_at[i] = curT;
          double best_d = tol;
          const DocHeld::KeyMove* best = nullptr;
          for (const auto& mv : it->second) {
            if (!mv.property.empty() && mv.property != name) continue;
            if (const double dist = std::fabs(curT - mv.from); dist <= best_d) {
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
        shifted.hasWord = is_word;
        shifted.isWord = is_word;
        shifted.hasNumeric = !is_word;
        if (is_word) shifted.word = p.word;
        shifted.loop = p.loop;
        shifted.keyframes.reserve(n);
        for (size_t pos = 0; pos < n; ++pos) {
          const size_t j = idx[pos];
          core::Keyframe kf =
              p.keyframes.empty() ? core::Keyframe{} : p.keyframes[j];
          if (is_word) {
            kf.isWord = true;
            if (p.keyframes.empty()) kf.word = p.word;
          } else if (p.keyframes.empty()) {
            kf.value = p.number;
          }
          kf.time = next_at[j];
          // When keys cross during a reverse stretch, mirror the reversed span's
          // easing onto the new leading key so live preview matches committed result.
          if (pos + 1 < n && j > idx[pos + 1] && !p.keyframes.empty()) {
            doc_apply_key_easing(
                kf, interp_reverse_easing(doc_core_easing_word(p, idx[pos + 1])));
          }
          shifted.keyframes.push_back(std::move(kf));
        }
        return eval_fn(shifted, stepped);
      }
    }
  }
  return eval_fn(p, stepped);
}

double doc_eval_held_prop(Doc& d, int layer, const char* name,
                          const core::Property* p, double at,
                          double otherwise) {
  if (!p || !p->hasNumeric) return otherwise;
  return eval_held_curve(d, layer, name, *p, at, /*is_word=*/false,
                         [&](const core::Property& prop, double t) {
                           return doc_prop_at(d, prop, t, otherwise);
                         });
}

DocSample doc_eval_held_sample(Doc& d, int layer, const char* name,
                               const core::Property* p, double at,
                               double otherwise) {
  DocSample s;
  if (!p) {
    if (is_schema_word_prop(d, layer, name)) {
      s.is_word = true;
      s.a_word = s.b_word = doc_script_default_word(d, layer, name);
    } else {
      s.a_num = s.b_num = otherwise;
    }
    return s;
  }
  if (!p->hasWord || p->hasNumeric) {
    s.a_num = s.b_num = doc_eval_held_prop(d, layer, name, p, at, otherwise);
    return s;
  }
  return eval_held_curve(d, layer, name, *p, at, /*is_word=*/true,
                         [&](const core::Property& prop, double t) {
                           return doc_prop_sample(d, prop, t, otherwise);
                         });
}

bool lookup_held_bar_num(const Doc& d, int layer, const char* name,
                         double& out) {
  if (!name || !*name) return false;
  if (!d.held.bar_spans.empty()) {
    if (const auto it = d.held.bar_spans.find(layer);
        it != d.held.bar_spans.end()) {
      if (!std::strcmp(name, "start")) return out = it->second.start, true;
      if (!std::strcmp(name, "duration"))
        return out = it->second.duration, true;
      if (it->second.hasBegin && !std::strcmp(name, "begin"))
        return out = it->second.begin, true;
      if (it->second.updateElementLength &&
          !std::strcmp(name, "element_length"))
        return out = it->second.duration, true;
    }
  }
  if (!d.held.bar_from_start.empty() && !std::strcmp(name, "start")) {
    if (const auto it = d.held.bar_from_start.find(layer);
        it != d.held.bar_from_start.end()) {
      out = std::max(0.0, it->second + d.held.bar_shift);
      return true;
    }
  }
  return false;
}

const core::Property* doc_committed_prop(Doc& d, int layer, const char* name,
                                         const core::Layer*& coreLayer) {
  doc_core_refresh(d);
  if (d.solver.reading) d.solver.reading->insert(layer);
  coreLayer = (name && *name) ? d.core.committed_layer(layer) : nullptr;
  if (!coreLayer) return nullptr;
  const auto pit = coreLayer->properties.find(std::string_view(name));
  return pit != coreLayer->properties.end() ? &pit->second : nullptr;
}

template <typename T>
const T& record_dep(Doc& d, int layer, const char* name, const T& val) {
  if (d.build_track.deps && d.build_track.pause == 0 && name && *name) {
    if (layer == d.build_track.layer) {
      if constexpr (std::is_same_v<T, double>)
        d.build_track.deps->nums.try_emplace(name, val);
      else
        d.build_track.deps->words.try_emplace(name, val);
    } else {
      d.build_track.deps->cross[layer].insert(name);
    }
  }
  return val;
}

double eval_step_held_int(const core::Property& p, double at) {
  const size_t n = p.key_count();
  double held = p.key_value(0);
  for (size_t i = 0; i < n && p.key_time(i) <= at + 1e-9; ++i)
    held = p.key_value(i);
  return (double)std::llround(held);
}

}  // namespace

bool doc_has_signals(Doc& d, int layer) {
  return doc_layer_pipes_entry(d, layer).has_active;
}

double eval_held_target(Doc& d, int layer, const core::Property* p, double at,
                        double otherwise) {
  if (!p || !p->hasNumeric) return otherwise;
  const size_t n = p->key_count();
  const double stepped = doc_stepped_count(d, layer, n, at);
  const bool shifted = d.held.bar_from_start.count(layer) != 0 &&
                       std::fabs(d.held.bar_shift) > 1e-12;
  const auto mvIt = d.held.key_moves.find(layer);
  const bool hasMoves =
      mvIt != d.held.key_moves.end() &&
      std::any_of(mvIt->second.begin(), mvIt->second.end(), [](const auto& m) {
        return m.property.empty() || m.property == "target";
      });
  if (!shifted && !hasMoves) return eval_step_held_int(*p, stepped);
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
    if (kv.first > stepped + 1e-9) break;
    held = kv.second;
  }
  return (double)std::llround(held);
}

double doc_base_number(Doc& d, int layer, const char* name, double at,
                       double otherwise) {
  if (layer < 0 || !name || !*name) return otherwise;
  if (double barVal = 0.0; lookup_held_bar_num(d, layer, name, barVal))
    return barVal;
  if (const double* tried = held_tried(d, layer, name)) return *tried;
  const core::Property* p = doc_prop_of(d, layer, name);
  if (!std::strcmp(name, "target"))
    return eval_held_target(d, layer, p, at, otherwise);
  return doc_eval_held_prop(d, layer, name, p, at, otherwise);
}

bool doc_signal_base(Doc& d, int layer, const char* name, double at,
                     double otherwise, double* base_out) {
  if (!base_out || layer < 0 || !name || !*name) return false;
  if (!has_active_num_pipe(doc_pipes_ref(d, layer, name))) return false;
  *base_out = doc_base_number(d, layer, name, at, otherwise);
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
  if (double barVal = 0.0; lookup_held_bar_num(d, layer, name, barVal)) {
    s.a_num = s.b_num = barVal;
    return s;
  }
  const core::Layer* coreLayer = nullptr;
  if (const std::string* said = held_said(d, layer, name)) {
    s.is_word = true;
    s.a_word = s.b_word = *said;
  } else if (const double* tried = held_tried(d, layer, name)) {
    s.a_num = s.b_num = *tried;
  } else {
    const core::Property* p = doc_committed_prop(d, layer, name, coreLayer);
    s = doc_eval_held_sample(d, layer, name, p, ctx.time, otherwise);
  }
  if (const auto pipes = doc_pipes_ref(d, layer, name, coreLayer)) {
    EvalCtx pipeCtx = ctx;
    pipeCtx.time = doc_layer_time(d, layer, ctx.time);
    apply_pipes_to_sample(d, layer, name, *pipes, pipeCtx, s);
  }
  // Delegate to ancestor group's published slot when exposed and overridden.
  static thread_local bool in_exposed_sample = false;
  if (!in_exposed_sample && s.is_word && layer > 0 &&
      std::strncmp(name, "pub_", 4) != 0 &&
      !is_one_of(name, {"exposed", "parent", "kind"})) {
    int expGroup = 0;
    std::string expSlot;
    if (doc_exposed_source(d, layer, name, &expGroup, &expSlot)) {
      const bool groupHasWord =
          !doc_word_ref(d, expGroup, expSlot.c_str()).empty() ||
          doc_prop_of(d, expGroup, expSlot.c_str()) != nullptr ||
          doc_pipes_ref(d, expGroup, expSlot.c_str()) != nullptr;
      if (groupHasWord) {
        BoolGuard guard(in_exposed_sample);
        s = doc_sample(d, expGroup, expSlot.c_str(), ctx, otherwise);
      }
    }
  }
  // Propagate Each-group word morphs (~ / @) to member discrete properties.
  static thread_local bool in_each_word_pass = false;
  if (!in_each_word_pass && s.is_word && layer > 0 &&
      doc_has_any_each_groups(d) &&
      !is_one_of(name, {"kind", "name", "signals", "group_apply",
                        "group_links", "fx", "fx_off"})) {
    const auto& gms = doc_each_group_members_ref(d, layer);
    if (!gms.empty()) {
      BoolGuard guard(in_each_word_pass);
      for (const EachGroupMember& gm : gms) {
        if (const auto gpipes = doc_pipes_ref(d, gm.group, name)) {
          const EvalCtx gctx = doc_each_eval_ctx(d, gm.group, layer, ctx.time);
          apply_pipes_to_sample(d, gm.group, name, *gpipes, gctx, s);
        }
      }
    }
  }
  return s;
}

double doc_stage_now(const Doc& d) { return d.stage ? d.stage->now : 0.0; }

namespace {

std::string resolve_sample_word(const char* name, const DocSample& s) {
  if (!s.blending()) return s.word();
  if (s.how == Transition::Scramble)
    return scramble_words(s.a_word, s.b_word, s.u);
  if (s.how != Transition::Step) {
    std::string hex;
    if (morph_color_ramp(s.a_word, s.b_word, s.u, hex)) return hex;
    if (name && is_one_of(name, {"box_shape", "avoid_shape"}) &&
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
  if (s.is_word)
    return record_dep(d, layer, name, resolve_sample_word(name, s));
  return doc_word(d, layer, name);
}

double doc_number(Doc& d, int layer, const char* name, const EvalCtx& ctx,
                  double otherwise) {
  const double at = ctx.time;
  doc_note_used(d.build_track, layer, name);
  const auto record = [&](double v) { return record_dep(d, layer, name, v); };
  if (double barVal = 0.0; lookup_held_bar_num(d, layer, name, barVal))
    return record(barVal);
  double val = otherwise;
  if (const double* tried = held_tried(d, layer, name)) {
    val = *tried;
    if (const auto pipes = doc_pipes_ref(d, layer, name)) {
      EvalCtx pipeCtx = ctx;
      pipeCtx.time = doc_layer_time(d, layer, ctx.time);
      val = apply_pipes_num(d, layer, name, *pipes, pipeCtx, val);
    }
  } else {
    const core::Layer* coreLayer = nullptr;
    const core::Property* p = doc_committed_prop(d, layer, name, coreLayer);
    if (name && !std::strcmp(name, "target"))
      return record(eval_held_target(d, layer, p, at, otherwise));
    val = doc_eval_held_prop(d, layer, name, p, at, otherwise);
    if (const auto pipes = doc_pipes_ref(d, layer, name, coreLayer)) {
      EvalCtx pipeCtx = ctx;
      pipeCtx.time = doc_layer_time(d, layer, ctx.time);
      val = apply_pipes_num(d, layer, name, *pipes, pipeCtx, val);
    }
  }
  // Let an ancestor group's published control drive this child before Each-group modulation.
  static thread_local bool in_exposed_num = false;
  if (!in_exposed_num && layer > 0 && name && *name &&
      std::strncmp(name, "pub_", 4) != 0 &&
      !is_one_of(name, {"parent", "start", "duration", "order"})) {
    int expGroup = 0;
    std::string expSlot;
    if (doc_exposed_source(d, layer, name, &expGroup, &expSlot)) {
      const core::Property* gp = doc_prop_of(d, expGroup, expSlot.c_str());
      if (held_tried(d, expGroup, expSlot.c_str()) != nullptr ||
          (gp && gp->hasNumeric) ||
          doc_pipes_ref(d, expGroup, expSlot.c_str()) != nullptr) {
        BoolGuard guard(in_exposed_num);
        val = doc_number(d, expGroup, expSlot.c_str(), ctx, val);
      }
    }
  }
  // Each-group signal passthrough for member properties (transform/opacity run in place.cpp).
  static thread_local bool in_each_prop_pass = false;
  if (!in_each_prop_pass && layer > 0 && name && *name &&
      doc_has_any_each_groups(d)) {
    const std::string_view sv(name);
    const bool skip =
        is_one_of(sv, {"x", "y", "z", "size", "scale_x", "scale_y", "scale_z",
                       "rotate", "rotate_x", "rotate_y", "opacity", "parent",
                       "start", "end", "order", "visible", "solo", "lock",
                       "target"}) ||
        (sv.size() > 11 && sv.ends_with("_mod_amount")) ||
        (sv.size() > 8 && sv.ends_with("_mod_min")) ||
        (sv.size() > 10 && sv.ends_with("_mod_phase"));
    if (!skip) {
      const auto& gms = doc_each_group_members_ref(d, layer);
      if (!gms.empty()) {
        const bool hasColon = std::strchr(name, ':') != nullptr;
        BoolGuard guard(in_each_prop_pass);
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
            val = apply_pipes_num(d, gm.group, matchProp, *gpipes, gctx, val);
          }
        }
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
  if (!has_active_num_pipe(pipes)) return shown;
  // Numeric `+` / `*` pipe stacks are affine in Base: evaluate at 0 and 1 to invert.
  const EvalCtx ctx = doc_default_ctx(d, at);
  const double offset = apply_pipes_num(d, layer, name, *pipes, ctx, 0.0);
  const double slope = apply_pipes_num(d, layer, name, *pipes, ctx, 1.0) - offset;
  if (!std::isfinite(offset) || !std::isfinite(slope) || std::abs(slope) < 1e-6)
    return shown;
  const double base = (shown - offset) / slope;
  return std::isfinite(base) ? base : shown;
}

double doc_cel(Doc& d, int layer, double at) {
  const core::Property* p = doc_prop_of(d, layer, "cel");
  return (p && p->hasNumeric) ? eval_step_held_int(*p, at) : 1.0;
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
    out.at.reserve(n), out.value.reserve(n);
    out.interp.reserve(n), out.own.reserve(n);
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
    return record_dep(d, layer, name, w);
  };
  if (!name || !*name) return kEmpty;
  // Layer 0 is the stage; its properties apply to the whole image.
  if (layer == 0 && !std::strcmp(name, "kind")) return kStage;
  static thread_local bool in_exposed_word = false;
  if (!in_exposed_word && layer > 0 && std::strncmp(name, "pub_", 4) != 0 &&
      !is_one_of(name, {"exposed", "parent", "kind", "group_apply",
                        "group_links"})) {
    const std::string* exposed = nullptr;
    {
      BoolGuard guard(in_exposed_word);
      int expGroup = 0;
      std::string expSlot;
      if (doc_exposed_source(d, layer, name, &expGroup, &expSlot)) {
        const std::string& gw = doc_word_ref(d, expGroup, expSlot.c_str());
        if (!gw.empty()) exposed = &gw;
      }
    }
    if (exposed) return record(*exposed);
  }
  if (const std::string* said = held_said(d, layer, name)) return record(*said);
  const auto num_word = [&](double v) -> const std::string& {
    static thread_local std::string numText;
    char buf[64];
    std::snprintf(buf, sizeof(buf), "%.17g", v);
    return record(numText = buf);
  };
  if (const double* tried = held_tried(d, layer, name)) return num_word(*tried);
  if (const core::Property* p =
          doc_core_prop(d, layer, std::string_view(name))) {
    if (p->hasWord) return record(p->word);
    if (p->hasNumeric)
      return num_word(p->keyframes.empty() ? p->number
                                           : p->keyframes.back().value);
  }
  return record(kEmpty);
}

std::string doc_word(Doc& d, int layer, const char* name) {
  return doc_word_ref(d, layer, name);
}

bool doc_needs_match_for(Doc& d, int layer, const std::string& name) {
  if (layer <= 0) return true;
  if (d.on_stage.shown.find(layer) == d.on_stage.shown.end()) return true;
  for (const auto& [id, shown] : d.on_stage.shown)
    if (shown.deps.touches(id, layer, name)) return true;
  return false;
}

}  // namespace motolii
