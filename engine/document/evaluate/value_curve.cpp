// Layer clock (retime + frame-rate quantization), QuickJS easing VM, and
// keyframe / live-held curve interpolation.
#include "document/evaluate/value_at_internal.h"

#include <quickjs.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <sstream>
#include <string>
#include <string_view>
#include <tuple>
#include <unordered_map>
#include <utility>
#include <vector>

#include "base/text_util.h"
#include "community/quickjs/script.h"
#include "core/layer_traits.h"
#include "document/document.h"
#include "document/evaluate/relations.h"
#include "motion/easing_curves.h"
#include "motion/easing_names.h"
#include "shelf/shelf_folders.h"
#include "stage/effects/screen_fx.h"

namespace motolii {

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
  at -= doc_each_group_delay(d, layer, at);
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

const DocHeld::KeyMove* find_nearest_key_move(
    const std::vector<DocHeld::KeyMove>& moves, const char* name, double curT,
    double tol) {
  double best_d = tol;
  const DocHeld::KeyMove* best = nullptr;
  for (const auto& mv : moves) {
    if (!mv.property.empty() && mv.property != name) continue;
    if (const double dist = std::fabs(curT - mv.from); dist <= best_d) {
      best_d = dist;
      best = &mv;
    }
  }
  return best;
}

bool build_shifted_held_property(Doc& d, int layer, const char* name,
                                 const core::Property& p, bool is_word,
                                 core::Property& shifted) {
  const size_t n = p.key_count();
  if (d.held.key_moves.empty() || n == 0) return false;
  const auto it = d.held.key_moves.find(layer);
  if (it == d.held.key_moves.end() || it->second.empty()) return false;
  const double fps = std::max(1.0, doc_number(d, 0, "frame_rate", 0, 60.0));
  const double tol = 0.5001 / fps;
  std::vector<double> next_at(n);
  bool any = false;
  for (size_t i = 0; i < n; ++i) {
    const double curT = p.key_time(i);
    if (const DocHeld::KeyMove* best =
            find_nearest_key_move(it->second, name, curT, tol)) {
      next_at[i] = best->to;
      any = true;
    } else {
      next_at[i] = curT;
    }
  }
  if (!any) return false;
  std::vector<size_t> idx(n);
  for (size_t i = 0; i < n; ++i) idx[i] = i;
  std::stable_sort(idx.begin(), idx.end(),
                   [&](size_t a, size_t b) { return next_at[a] < next_at[b]; });
  shifted = core::Property{};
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
  return true;
}

template <typename EvalFn>
auto eval_held_curve(Doc& d, int layer, const char* name,
                     const core::Property& p, double at, bool is_word,
                     EvalFn&& eval_fn) {
  const size_t n = p.key_count();
  const double stepped = doc_stepped_count(d, layer, n, at);
  if (d.held.bar_from_start.empty() && d.held.key_moves.empty())
    return eval_fn(p, stepped);
  if (d.held.bar_shift != 0.0 && d.held.bar_from_start.count(layer) != 0 &&
      !value_is_one_of(name, {"start", "duration", "order", "parent"})) {
    const bool animated =
        p.keyframes.size() > 1 ||
        (p.keyframes.size() == 1 && p.keyframes[0].time != 0.0);
    if (animated) return eval_fn(p, stepped - d.held.bar_shift);
  }
  core::Property shifted;
  if (build_shifted_held_property(d, layer, name, p, is_word, shifted))
    return eval_fn(shifted, stepped);
  return eval_fn(p, stepped);
}

double eval_step_held_int(const core::Property& p, double at) {
  const size_t n = p.key_count();
  double held = p.key_value(0);
  for (size_t i = 0; i < n && p.key_time(i) <= at + 1e-9; ++i)
    held = p.key_value(i);
  return (double)std::llround(held);
}

}  // namespace

double doc_eval_held_prop(Doc& d, int layer, const char* name,
                          const core::Property* p, double at,
                          double otherwise) {
  if (!p || !p->hasNumeric) return otherwise;
  return eval_held_curve(d, layer, name, *p, at, /*is_word=*/false,
                         [&](const core::Property& prop, double t) {
                           return doc_prop_at(d, prop, t, otherwise);
                         });
}

DocSample doc_eval_held_word_sample(Doc& d, int layer, const char* name,
                                    const core::Property& p, double at,
                                    double otherwise) {
  return eval_held_curve(d, layer, name, p, at, /*is_word=*/true,
                         [&](const core::Property& prop, double t) {
                           return doc_prop_sample(d, prop, t, otherwise);
                         });
}

double doc_eval_held_target(Doc& d, int layer, const core::Property* p, double at,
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

double doc_stage_now(const Doc& d) { return d.stage ? d.stage->now : 0.0; }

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

}  // namespace motolii
