#ifndef MOTOLII_DOCUMENT_EVALUATE_VALUE_AT_H_
#define MOTOLII_DOCUMENT_EVALUATE_VALUE_AT_H_
// Property evaluation at time/index/space, keyframes, signal pipes, and exposed slots.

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

#include "base/hash.h"
#include "core/document.h"
#include "motion/easing_curves.h"

struct sqlite3_stmt;

namespace motolii {

struct Doc;

using core::Transition;
using core::transition_name;

struct EvalCtx {
  double time = 0.0;
  int index = 0;
  int count = 1;
  double x = 0.0;
  double y = 0.0;
  double z = 0.0;
};

// Static constants return a == b, u == 0 so consumers pay zero dual-eval cost.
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

struct DocKeys {
  std::vector<double> at, value;
  std::vector<Interp> interp;
  std::vector<std::string> own;
  std::string loop;
  bool has_explicit_easing = false;
};

struct DocValueCache {
  // `<prop> [!]<+|*|=|~ [how to_word]|@ w0|w1|...> <lo> <hi> <source> [args...]`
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
      Solved,
      Vision,
      Count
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
    std::string min_prop;
    std::string amt_prop;
    std::string phase_prop;
    std::string ease;
    double pulse_threshold = -1.0;
  };
  using SignalPipeList = std::shared_ptr<const std::vector<SignalPipe>>;
  using LayerPipes =
      std::unordered_map<std::string, SignalPipeList, TransparentStringHash,
                         std::equal_to<>>;
  struct LayerPipesEntry {
    LayerPipes pipes;
    bool has_active = false;
  };
  std::unordered_map<int, LayerPipesEntry> signal_pipes;
  int held_signals_layer = 0;
  std::string held_signals_raw;
  LayerPipesEntry held_signals_entry;
};

// Takes ownership of sqlite3_mprintf string `ask` and frees it.
bool doc_rows(Doc& d, char* ask,
              const std::function<void(sqlite3_stmt*)>& each = nullptr);
void doc_forget(Doc& d);
void doc_forget_keys(Doc& d, int layer);
// Stacking order (rearmost first), cached until doc_forget.
const std::vector<int>& doc_laid(Doc& d);
bool doc_easing_has_named(Doc& d, const std::string& name);
bool doc_easing_eval(Doc& d, const std::string& expression, double u, double t,
                     double length, double a, double b, const double* p,
                     double& out, std::string* error = nullptr);
double doc_went_by(Doc& d, const std::string& own, double u, double t,
                   double length, double a, double b);
const DocKeys& doc_keys_of(Doc& d, int layer, const char* name);
std::string doc_word(Doc& d, int layer, const char* name);
// Valid until the next store refresh or drag mutation.
const std::string& doc_word_ref(Doc& d, int layer, const char* name);
double doc_element_now(Doc& d, int layer, double at);
// Effective layer clock: nested element retime followed by layer/group frame_rate quantization.
double doc_layer_time(Doc& d, int layer, double at);
// Quantizes time to layer frame_rate (after nested element clock).
double doc_stepped(Doc& d, int layer, const DocKeys& k, double at);
DocSample doc_sample(Doc& d, int layer, const char* name, const EvalCtx& ctx,
                     double otherwise = 0.0);
inline DocSample doc_sample(Doc& d, int layer, const char* name, double at,
                            double otherwise = 0.0) {
  return doc_sample(d, layer, name, EvalCtx{at}, otherwise);
}
std::string doc_word_at(Doc& d, int layer, const char* name, double at);
double doc_stage_now(const Doc& d);
bool doc_has_signals(Doc& d, int layer);
bool doc_signal_base(Doc& d, int layer, const char* name, double at,
                     double otherwise, double* base_out);
// Layer's own un-signaled base value (excludes local/Each signals and group slots).
double doc_base_number(Doc& d, int layer, const char* name, double at,
                       double otherwise);
// Inverts active additive/multiplicative pipes so dragging edits Base(t).
double doc_signal_own(Doc& d, int layer, const char* name, double at,
                      double shown);
double doc_number(Doc& d, int layer, const char* name, const EvalCtx& ctx,
                  double otherwise);
double doc_number(Doc& d, int layer, const char* name, double at,
                  double otherwise);
inline double doc_own_time(Doc& d, int layer, double at, double by) {
  const double lt = doc_layer_time(d, layer, at);
  return std::max(0.0, doc_number(d, layer, "time_remap", lt, by + (lt - at)));
}
bool doc_audio_sample_time(Doc& d, int layer, double at, double* out_sec,
                           double* out_vol = nullptr);

// Step-held drawing index regardless of easing (1 if unkeyed).
double doc_cel(Doc& d, int layer, double at);

struct DocExposedSlot {
  std::string slot_key;
  int child_layer = 0;
  std::string child_prop;
  std::string label;
};
std::vector<DocExposedSlot> doc_exposed_slots(Doc& d, int group);
bool doc_exposed_source(Doc& d, int child, const char* prop, int* out_group,
                        std::string* out_slot_key);

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_EVALUATE_VALUE_AT_H_
