#ifndef MOTOLII_DOCUMENT_EVALUATE_VALUE_AT_H_
#define MOTOLII_DOCUMENT_EVALUATE_VALUE_AT_H_
// Reads a property's value at a time: its keyframes and easings, plus the
// clocks of a nested element and of a script.

#include <algorithm>
#include <array>
#include <cstddef>
#include <functional>
#include <map>
#include <memory>
#include <string>
#include <string_view>
#include <unordered_map>
#include <utility>
#include <vector>

#include "core/document.h"
#include "motion/easing_curves.h"

struct sqlite3_stmt;

namespace motolii {

struct Doc;

using core::Transition;

inline const char* transition_name(Transition t) {
  switch (t) {
    case Transition::Step: return "step";
    case Transition::Crossfade: return "crossfade";
    case Transition::Morph: return "morph";
    case Transition::Lag: return "lag";
    case Transition::Scramble: return "scramble";
    case Transition::Quantum: return "quantum";
    case Transition::Ising: return "ising";
    case Transition::Cell: return "cell";
    case Transition::Ortho: return "ortho";
    case Transition::Lift: return "lift";
    case Transition::Causal: return "causal";
    case Transition::Auto:
    default: return "auto";
  }
}

// Unified evaluation context: time (1D), element index (text split / copies),
// and spatial coordinates (field falloff).
struct EvalCtx {
  double time = 0.0;
  int index = 0;
  int count = 1;
  double x = 0.0;
  double y = 0.0;
  double z = 0.0;
};

// Unified sample of ANY property (numeric or discrete/word) as two endpoints
// `a -> b` and progress `u` in [0, 1] with an explicit transition mode.
// Static constants return `a == b, u == 0` so consumers pay zero dual-eval cost.
struct DocSample {
  bool is_word = false;
  double a_num = 0.0;
  double b_num = 0.0;
  std::string a_word;
  std::string b_word;
  double u = 0.0;
  Transition how = Transition::Auto;

  double number() const { return a_num + (b_num - a_num) * u; }
  const std::string& word() const {
    if (how == Transition::Step) return u >= 1.0 ? b_word : a_word;
    return u >= 0.5 ? b_word : a_word;
  }
  bool blending() const {
    return u > 1e-6 && u < 1.0 - 1e-6 &&
           (is_word ? (a_word != b_word) : (a_num != b_num));
  }
};

// The keyframes of one value. at, value and interp: the time, value and
// easing of each keyframe. own: an easing defined in the project, used where
// the segment is not one of the nine built-in kinds. loop: how the keys are
// gone through again past the last.
struct DocKeys {
  std::vector<double> at, value;
  std::vector<Interp> interp;
  std::vector<std::string> own;
  std::string loop;
  bool has_explicit_easing = false;
};

// Lightweight derived cache of per-layer signal pipes parsed from the `signals`
// word property. Primary layer/property/keyframe/easing reads live in
// CoreDocument (`d.core`) and auto-refresh on SQLite generation changes.
struct DocValueCache {
  struct NameHash {
    using is_transparent = void;
    size_t operator()(std::string_view n) const {
      return std::hash<std::string_view>{}(n);
    }
  };
  // One stage in a property's Unix signal pipe:
  //   `<prop> [!]<+|*|=|~ [how to_word]|@ w0|w1|...> <lo> <hi> <source> [args...]`
  struct SignalPipe {
    enum class Op : uint8_t { Add, Multiply, Replace, Morph, Switch } op =
        Op::Add;
    enum class Source : uint8_t {
      Wave,
      Audio,
      Midi,
      Osc,
      Lipsync,
      Ref,
      Index,
      Field,
      Beat,
      Solved
    } source = Source::Wave;
    bool muted = false;
    Transition how = Transition::Auto;
    std::string to_word;
    std::vector<std::string> switch_words;
    double lo = 0.0;
    double hi = 1.0;
    std::string sub;   // wave shape, midi/beat mode, vowel, ref prop, or index mode
    std::string path;  // midi file path ("live") or OSC address
    int ref = 0;       // source layer id (0 = same layer for Ref, auto for Audio)
    double a = 1.0;    // hz / gain / in_min / stagger / field_cx / beat_div
    double b = 0.0;    // phase / smooth / in_max / duration / field_cy / beat_phase
    double c = 1.0;    // field_radius / beat_cycle
    std::string min_prop;    // optional keyframeable lower bound (paired with amt_prop as upper bound)
    std::string amt_prop;    // optional keyframeable property scaling the mapped range (or upper bound with min_prop)
    std::string phase_prop;  // optional keyframeable property offsetting wave phase (Evolution)
  };
  using SignalPipeList = std::shared_ptr<const std::vector<SignalPipe>>;
  using LayerPipes =
      std::unordered_map<std::string, SignalPipeList, NameHash,
                         std::equal_to<>>;
  struct LayerPipesEntry {
    LayerPipes pipes;
    bool has_active = false;
  };
  std::unordered_map<int, LayerPipesEntry> signal_pipes;
  // Single-entry cache for live hover-preview `held.said["signals"]`.
  int held_signals_layer = 0;
  std::string held_signals_raw;
  LayerPipesEntry held_signals_entry;
};

// Single source of truth for whether a property track is keyframed (>1 key,
// any key at t != 0, or an explicit easing).
inline bool doc_is_keyed_track(const DocKeys& k) {
  return k.at.size() > 1 || (!k.at.empty() && k.at.back() != 0.0) ||
         k.has_explicit_easing;
}

// Returns the easing word for keyframe index `idx`, defaulting to "Linear".
inline std::string doc_key_easing_word(const DocKeys& k, size_t idx) {
  if (idx < k.own.size() && !k.own[idx].empty()) return k.own[idx];
  if (idx < k.interp.size()) return interp_words(k.interp[idx]);
  return "Linear";
}

// Runs the query `ask` on the project database and calls `each` once per result
// row. Takes ownership of `ask`, which must come from sqlite3_mprintf, and
// frees it. Returns false if SQLite rejects the query.
bool doc_rows(Doc& d, char* ask,
              const std::function<void(sqlite3_stmt*)>& each = nullptr);
// Drops every cached read of the document. Call it after the document changes.
void doc_forget(Doc& d);
// Drops only the keyframe cache of one layer. Call it after keyframe times
// changed on that layer without any structural change to the document.
void doc_forget_keys(Doc& d, int layer);
// Returns the layers in stacking order, rearmost first. Layers with an `order`
// property are sorted by it; the others keep their creation order. The result
// is cached until doc_forget.
const std::vector<int>& doc_laid(Doc& d);
// Returns true if `name` is defined in the project's easing table or built-in
// named_ways (served from CoreDocument with zero SQLite queries).
bool doc_easing_has_named(Doc& d, const std::string& name);
// Evaluates a custom JS easing expression via a cached QuickJS function.
// Supports variables u, t, d, a, b, p1..p4, math globals, pi/pi(), clamp(),
// bezier(), way()/easing(), and anime(). Returns false on syntax/eval error.
bool doc_easing_eval(Doc& d, const std::string& expression, double u, double t,
                     double length, double a, double b, const double* p,
                     double& out, std::string* error = nullptr);
// Evaluates a keyframe segment that uses an easing defined in the project.
// `own` is the easing name followed by up to four numeric parameters. `u` is
// progress through the segment, `t` is seconds into it, `length` is its
// duration in seconds, and `a` and `b` are the keyframe values at its ends.
// Returns `a` if no such easing exists.
double doc_went_by(Doc& d, const std::string& own, double u, double t,
                   double length, double a, double b);
// Returns the value of keyframes `k` at time `at`, or `otherwise` if there are
// no keyframes. Before the first keyframe and after the last, the end values
// are held. Between two keyframes the segment's easing applies; Linear when
// none is set. This is the calculation behind doc_number.
double doc_keys_at(Doc& d, const DocKeys& k, double at, double otherwise);
// Returns the keyframes of one property of a layer. They are read from the
// database once and cached until the document changes.
const DocKeys& doc_keys_of(Doc& d, int layer, const char* name);
// Returns the text value of a property, or an empty string if it is not set.
// A value being dragged by the user overrides the stored one.
std::string doc_word(Doc& d, int layer, const char* name);
// Zero-copy reference to the property's text value in the in-memory store (or
// active drag overlay). Valid until the next store refresh or drag mutation.
const std::string& doc_word_ref(Doc& d, int layer, const char* name);
// Returns the time `layer` sees at stage time `at`. If the layer is inside a
// nested element, the element's clock applies; otherwise the stage time is
// returned unchanged.
double doc_element_now(Doc& d, int layer, double at);
// Applies time quantization. A
// layer with a frame_rate is sampled only at its own frames, counted from its
// start, so an animated value is read at the frame that contains `at`. Without
// a frame_rate the time is as smooth as the stage. Inside a nested element the
// time is first mapped by doc_element_now. Returns the time to read the
// keyframes `k` at.
double doc_stepped(Doc& d, int layer, const DocKeys& k, double at);
// Evaluates ANY property (numeric or discrete/word) under context `ctx`
// (time, element index, spatial position), applying keyframes + signal pipes.
DocSample doc_sample(Doc& d, int layer, const char* name, const EvalCtx& ctx,
                     double otherwise = 0.0);
inline DocSample doc_sample(Doc& d, int layer, const char* name, double at,
                            double otherwise = 0.0) {
  return doc_sample(d, layer, name, EvalCtx{at}, otherwise);
}
// Returns the discrete/word value of `name` at time `at` (step fallback at 0.5).
std::string doc_word_at(Doc& d, int layer, const char* name, double at);
// Returns the stage's current evaluation time, or 0.0 when no stage is bound.
double doc_stage_now(const Doc& d);
// Returns true when `layer` has at least one active signal pipe.
bool doc_has_signals(Doc& d, int layer);
// When `(layer, name)` has at least one active numeric signal pipe, writes the
// pre-pipe Base(t) value into `base_out` and returns true.
bool doc_signal_base(Doc& d, int layer, const char* name, double at,
                     double otherwise, double* base_out);
// Inverts active additive/multiplicative signal pipes so dragging a modulated
// display value edits its underlying Base(t) without double-applying the signal.
double doc_signal_own(Doc& d, int layer, const char* name, double at,
                      double shown);
// Returns the numeric property `name` of `layer` under `ctx` (or `at`), or
// `otherwise` if it is not set. A value being dragged overrides the stored one.
double doc_number(Doc& d, int layer, const char* name, const EvalCtx& ctx,
                  double otherwise);
double doc_number(Doc& d, int layer, const char* name, double at,
                  double otherwise);
// Returns the script's own time in seconds at stage time `at`. `by` is the time
// the script has reached on its own and is used when no time_remap is set. A
// script runs once, in order, and its frames are cached, so the keyed time only
// selects which cached frame is shown. Nothing is rewritten or rerun, and every
// easing between keys works. This matches After Effects' Time Remap, whose
// value is the layer's own time.
inline double doc_own_time(Doc& d, int layer, double at, double by) {
  return std::max(0.0, doc_number(d, layer, "time_remap", at, by));
}
// Returns the drawing number of a level at time `at`: the value of the last
// keyframe at or before `at`, held until the next one regardless of easing.
// Like the cells of a timesheet, a drawing is never between two numbers (see
// OpenToonz's xdtsio.cpp). Returns 1 if there are no keyframes.
double doc_cel(Doc& d, int layer, double at);

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_EVALUATE_VALUE_AT_H_
