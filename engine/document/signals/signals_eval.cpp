// Signal pipe parser, cache lookup, and normalized source evaluator.
#include "document/signals/signals_eval.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <initializer_list>
#include <sstream>
#include <string>
#include <string_view>
#include <unordered_map>
#include <utility>
#include <vector>

#include "base/file_read.h"
#include "base/text_util.h"
#include "core/layer_traits.h"
#include "document/document.h"
#include "document/scripts/script_reads.h"
#include "media/midi/live_input.h"
#include "media/midi/midi_notes.h"
#include "media/audio/sound_level.h"
#include "media/audio/sound_lipsync.h"
#include "motion/easing_curves.h"
#include "motion/easing_names.h"
#include "shelf/shelf_folders.h"

namespace motolii {

namespace {

using SignalPipe = DocValueCache::SignalPipe;

bool is_one_of(std::string_view s, std::initializer_list<std::string_view> xs) {
  for (std::string_view x : xs)
    if (s == x) return true;
  return false;
}

const std::string* held_said(const Doc& d, int layer, const char* name) {
  if (const auto* sd = d.held.said_for(layer))
    if (const auto it = sd->find(name); it != sd->end()) return &it->second;
  return nullptr;
}

constexpr std::array<const char*,
                     static_cast<size_t>(SignalPipe::Source::Count)>
    kSignalSourceNames = {
        "wave",  "audio", "midi",  "osc",    "lipsync", "ref",
        "index", "field", "beat",  "solved", "vision",
};

void parse_sig_field(std::istringstream& in, SignalPipe& p) {
  p.sub = "radial";
  p.a = 0.0;
  std::string first;
  if (!(in >> first)) return;
  auto take_layer_ref = [&](const std::string& tok) {
    if (tok.rfind("layer:", 0) != 0 || tok.size() <= 6) return false;
    p.ref = std::atoi(tok.c_str() + 6);
    return true;
  };
  if (is_one_of(first, {"linear_x", "linear_y", "linear_z", "radial",
                        "sphere"})) {
    p.sub = first;
    const bool is_rad = first == "radial" || first == "sphere";
    std::string next;
    if (!(in >> next)) return;
    if (take_layer_ref(next)) {
      std::vector<double> nums;
      for (double v = 0.0; in >> v;) nums.push_back(v);
      if (is_rad && nums.size() == 1) {
        p.c = nums[0];
      } else {
        if (nums.size() >= 1) p.a = nums[0];
        if (nums.size() >= 2) p.b = nums[1];
        if (is_rad && nums.size() >= 3) p.c = nums[2];
      }
    } else {
      p.a = std::strtod(next.c_str(), nullptr);
      if (is_rad)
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

void parse_signal_source_args(std::istringstream& in, SignalPipe& p) {
  using S = SignalPipe::Source;
  switch (p.source) {
    case S::Wave:
    case S::Beat:
      p.sub = p.source == S::Wave ? "sine" : "pulse";
      p.c = p.source == S::Wave ? 0.0 : 4.0;
      in >> p.sub >> p.a >> p.b >> p.c;
      return;
    case S::Audio: {
      p.sub = "rms";
      p.a = 1.5;
      p.b = 0.05;
      std::string first;
      if (!(in >> first)) return;
      if (is_one_of(first, {"rms", "bass", "low_mid", "high_mid", "treble",
                            "energy", "onset"})) {
        p.sub = first;
        in >> p.ref >> p.a >> p.b;
      } else {
        p.ref = std::atoi(first.c_str());
        in >> p.a >> p.b;
      }
      return;
    }
    case S::Midi: {
      p.sub = "vel";
      p.ref = -1;
      in >> p.sub >> p.ref;
      std::string rest;
      std::getline(in, rest);
      p.path = trim_ascii(rest);
      return;
    }
    case S::Osc:
      p.path = "/slider/1";
      p.a = 0.0;
      p.b = 1.0;
      in >> p.path >> p.a >> p.b;
      return;
    case S::Lipsync:
      p.sub = "open";
      p.a = 1.5;
      in >> p.ref >> p.sub >> p.a;
      return;
    case S::Index:
      p.sub = "linear";
      p.a = 0.1;
      p.b = 1.0;
      in >> p.sub >> p.a >> p.b;
      return;
    case S::Ref:
    case S::Solved:
    case S::Vision:
      p.sub = p.source == S::Ref      ? "rotate"
              : p.source == S::Solved ? "speed"
                                      : "face_x";
      p.a = 0.0;
      p.b = 1.0;
      in >> p.ref >> p.sub >> p.a >> p.b;
      return;
    case S::Field:
      parse_sig_field(in, p);
      return;
    case S::Count:
      return;
  }
}

bool parse_pipe_op(std::istringstream& in, std::string opTok,
                   SignalPipe& pipe) {
  if (!opTok.empty() && opTok[0] == '!') {
    pipe.muted = true;
    opTok.erase(0, 1);
  }
  if (opTok == "+") {
    pipe.op = SignalPipe::Op::Add;
    return true;
  }
  if (opTok == "*") {
    pipe.op = SignalPipe::Op::Multiply;
    return true;
  }
  if (opTok == "=") {
    pipe.op = SignalPipe::Op::Replace;
    return true;
  }
  if (opTok == "~") {
    pipe.op = SignalPipe::Op::Morph;
    std::string howTok;
    if (!(in >> howTok >> pipe.to_word)) return false;
    pipe.how = core::parse_transition(howTok);
    return true;
  }
  if (opTok == "@") {
    pipe.op = SignalPipe::Op::Switch;
    std::string listTok;
    if (!(in >> listTok) || listTok.empty()) return false;
    std::stringstream ss(listTok);
    for (std::string item; std::getline(ss, item, '|');)
      pipe.switch_words.push_back(item);
    return !pipe.switch_words.empty();
  }
  return false;
}

bool parse_signal_modifier(const std::string& tok, SignalPipe& pipe) {
  if (tok.starts_with("min=") && tok.size() > 4) {
    pipe.min_prop = tok.substr(4);
    return true;
  }
  if (tok.starts_with("amt=") && tok.size() > 4) {
    pipe.amt_prop = tok.substr(4);
    return true;
  }
  if (tok.starts_with("phase=") && tok.size() > 6) {
    pipe.phase_prop = tok.substr(6);
    return true;
  }
  if (tok.starts_with("ease=") && tok.size() > 5) {
    pipe.ease = tok.substr(5);
    return true;
  }
  if (tok.starts_with("pulse=") && tok.size() > 6) {
    char* end = nullptr;
    const double v = std::strtod(tok.c_str() + 6, &end);
    if (end && *end == '\0' && std::isfinite(v)) {
      pipe.pulse_threshold = std::clamp(v, 0.0, 1.0);
      return true;
    }
  }
  return false;
}

bool parse_signal_line(const std::string& line, std::string& prop,
                       SignalPipe& pipe) {
  std::string cleaned;
  std::istringstream tokIn(line);
  for (std::string tok; tokIn >> tok;) {
    if (!parse_signal_modifier(tok, pipe)) {
      if (!cleaned.empty()) cleaned.push_back(' ');
      cleaned += tok;
    }
  }
  std::istringstream in(cleaned);
  std::string opTok;
  if (!(in >> prop >> opTok) || prop.empty() || prop[0] == '#' ||
      prop == "signals")
    return false;
  if (!parse_pipe_op(in, std::move(opTok), pipe)) return false;
  std::string kind;
  if (!(in >> pipe.lo >> pipe.hi >> kind)) return false;
  const auto srcIt =
      std::find(kSignalSourceNames.begin(), kSignalSourceNames.end(), kind);
  if (srcIt == kSignalSourceNames.end()) return false;
  pipe.source =
      static_cast<SignalPipe::Source>(srcIt - kSignalSourceNames.begin());
  parse_signal_source_args(in, pipe);
  return std::isfinite(pipe.lo) && std::isfinite(pipe.hi) &&
         std::isfinite(pipe.a) && std::isfinite(pipe.b) &&
         std::isfinite(pipe.c);
}

// Parses `<prop> [!]<+|*|=|~ how to_word|@ w0|w1> <lo> <hi> <source> [args...]`.
DocValueCache::LayerPipesEntry parse_signals_word(const std::string& raw) {
  DocValueCache::LayerPipesEntry entry;
  if (raw.empty()) return entry;
  std::unordered_map<std::string, std::shared_ptr<std::vector<SignalPipe>>,
                     TransparentStringHash, std::equal_to<>>
      building;
  std::istringstream lines(raw);
  for (std::string line; std::getline(lines, line);) {
    std::string prop;
    SignalPipe pipe;
    if (!parse_signal_line(line, prop, pipe)) continue;
    if (!pipe.muted) entry.has_active = true;
    auto& dst = building[std::move(prop)];
    if (!dst) dst = std::make_shared<std::vector<SignalPipe>>();
    if (dst->size() < 32) dst->push_back(std::move(pipe));
  }
  entry.pipes.reserve(building.size());
  for (auto& [k, v] : building) entry.pipes.emplace(k, std::move(v));
  return entry;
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

const SoundRead* open_audio_layer(Doc& d, int src_layer, double at,
                                  double& sampleAt, double& vol) {
  const std::string file = doc_word(d, src_layer, "file");
  if (file.empty()) return nullptr;
  const SoundRead* read = sound_of(file);
  if (!read || !doc_audio_sample_time(d, src_layer, at, &sampleAt, &vol) ||
      vol <= 0.0)
    return nullptr;
  return read;
}

template <typename Fn>
double eval_audio_max(Doc& d, int ref_layer, double gain, Fn&& per_layer) {
  double val = 0.0;
  if (ref_layer > 0) {
    val = per_layer(ref_layer);
  } else {
    for (const int t : doc_laid(d))
      if (core::is_audio_kind(doc_word(d, t, "kind")))
        val = std::max(val, per_layer(t));
  }
  return std::clamp(val * std::max(0.0, gain), 0.0, 1.0);
}

template <typename T, typename M, size_t N>
double pick_field(const T& obj, std::string_view key,
                  const std::pair<const char*, M T::*> (&fields)[N],
                  double fallback) {
  for (const auto& [name, field] : fields)
    if (key == name) return static_cast<double>(obj.*field);
  return fallback;
}

double eval_audio_layer_metric(Doc& d, int src_layer, const std::string& band,
                               double at, double smooth) {
  double sampleAt = 0.0, vol = 0.0;
  const SoundRead* read = open_audio_layer(d, src_layer, at, sampleAt, vol);
  if (!read) return 0.0;
  if (!band.empty() && band != "rms") {
    const SoundAudioBands nowB = sound_audio_bands(read, sampleAt);
    double v = 0.0;
    if (band == "onset") {
      const SoundAudioBands prevB =
          sound_audio_bands(read, std::max(0.0, sampleAt - 0.04));
      v = std::clamp(((double)nowB.energy - (double)prevB.energy) * 5.0, 0.0,
                     1.0);
    } else {
      constexpr std::pair<const char*, float SoundAudioBands::*> kBands[] = {
          {"bass", &SoundAudioBands::bass},
          {"low_mid", &SoundAudioBands::low_mid},
          {"high_mid", &SoundAudioBands::high_mid},
          {"treble", &SoundAudioBands::treble},
          {"energy", &SoundAudioBands::energy},
      };
      v = pick_field(nowB, band, kBands, 0.0);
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

double eval_lipsync_layer(Doc& d, int src_layer, const std::string& vowel,
                          double at) {
  double sampleAt = 0.0, vol = 0.0;
  const SoundRead* read = open_audio_layer(d, src_layer, at, sampleAt, vol);
  if (!read) return 0.0;
  const LipSyncState st = sound_lipsync(read, sampleAt);
  if (vowel == "index") {
    if (st.open < 0.08) return 0.0;
    const double vs[5] = {st.a, st.i, st.u, st.e, st.o};
    int best = 0;
    for (int k = 1; k < 5; ++k)
      if (vs[k] > vs[best]) best = k;
    return (double)(best + 1) / 6.0;
  }
  constexpr std::pair<const char*, double LipSyncState::*> kVowels[] = {
      {"a", &LipSyncState::a},           {"i", &LipSyncState::i},
      {"u", &LipSyncState::u},           {"e", &LipSyncState::e},
      {"o", &LipSyncState::o},           {"energy", &LipSyncState::energy},
  };
  return pick_field(st, vowel, kVowels, st.open) * vol;
}

double eval_midi_signal(Doc& d, int layer, const std::string& mode, int channel,
                        const std::string& path, double at) {
  if (path == "live") {
    live_midi_ensure_started();
    const LiveMidiSnapshot st = live_midi_read(channel);
    if (mode == "gate") return st.gate;
    if (mode == "pitch") {
      return st.gate > 0.0
                 ? std::clamp(((double)st.pitch - 24.0) / 84.0, 0.0, 1.0)
                 : 0.0;
    }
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

struct LayerDepthStack {
  std::array<int, 8> ids{};
  int depth = 0;

  bool contains(int id) const {
    for (int i = 0; i < depth; ++i)
      if (ids[(size_t)i] == id) return true;
    return false;
  }

  struct Guard {
    LayerDepthStack& s;
    bool entered = false;
    Guard(LayerDepthStack& stack, int id) : s(stack) {
      if (s.depth < (int)s.ids.size() && !s.contains(id)) {
        s.ids[(size_t)s.depth++] = id;
        entered = true;
      }
    }
    ~Guard() {
      if (entered) --s.depth;
    }
  };
};

double vec3_len(const filament::math::double3& v) {
  return std::sqrt(v.x * v.x + v.y * v.y + v.z * v.z);
}

void resolve_member_copy(Doc& d, int target, const EvalCtx& ctx,
                         bool check_text_split, int& copyIdx, bool& isMember) {
  copyIdx = 0;
  isMember = false;
  if (ctx.count <= 1 || ctx.index < 0) return;
  const int nCopies = std::max(
      1, (int)std::lround(doc_number(d, target, "copies", ctx.time, 1.0)));
  if (nCopies > 1) {
    isMember = true;
    copyIdx = std::clamp(ctx.index, 0, nCopies - 1);
  } else if (check_text_split && doc_word_ref(d, target, "kind") == "text") {
    const std::string& sp = doc_word_ref(d, target, "split");
    if (!sp.empty() && sp != "none") {
      isMember = true;
      copyIdx = ctx.index;
    }
  }
}

template <typename Fn>
double eval_normalized(double lo, double hi, Fn&& fn) {
  const double span = hi - lo;
  if (!std::isfinite(span) || std::fabs(span) < 1e-12) return 0.0;
  return (fn() - lo) / span;
}

bool is_post_solver_metric(std::string_view m) {
  return is_one_of(m, {"world_x", "world_y", "world_z", "box_x", "box_y",
                       "box_w", "box_h", "box_right", "box_top", "vx", "vy",
                       "vz", "speed", "accel", "angle", "impact", "omega"});
}

filament::math::double3 sample_layer_pos(
    Doc& d, const DocEvalHost& host, int target, double t, int copyIdx,
    bool isMember, filament::math::double2* out_scale = nullptr) {
  if (host.place) {
    const filament::math::mat4 m =
        host.place(d, target, t, 0, copyIdx, isMember);
    if (out_scale) *out_scale = {vec3_len(m[0].xyz), vec3_len(m[1].xyz)};
    return m[3].xyz;
  }
  if (out_scale) {
    *out_scale = {std::fabs(doc_number(d, target, "scale_x", t, 1.0)),
                  std::fabs(doc_number(d, target, "scale_y", t, 1.0))};
  }
  return {doc_number(d, target, "x", t, 0.0),
          doc_number(d, target, "y", t, 0.0),
          doc_number(d, target, "z", t, 0.0)};
}

double eval_box_metric(Doc& d, const DocEvalHost& host, int target,
                       const std::string& metric, const DocEvalBodyTelemetry& tb,
                       const filament::math::double3& sampledPos,
                       const filament::math::double2& sc) {
  const auto pos =
      tb.valid ? filament::math::double3{tb.x, tb.y, tb.z} : sampledPos;
  filament::math::float2 half{0.5f, 0.5f};
  if (host.half) host.half(d, target, &half, nullptr);
  const double bw = 2.0 * (double)half.x * sc.x;
  const double bh = 2.0 * (double)half.y * sc.y;
  if (metric == "box_w") return bw;
  if (metric == "box_h") return bh;
  if (metric == "box_x") return pos.x - 0.5 * bw;
  if (metric == "box_y") return pos.y - 0.5 * bh;
  return metric == "box_right" ? pos.x + 0.5 * bw : pos.y + 0.5 * bh;
}

double eval_velocity_metric(const std::string& metric,
                            const filament::math::double3& v,
                            bool fromBody) {
  if (metric == "vx") return v.x;
  if (metric == "vy") return v.y;
  if (metric == "vz") return v.z;
  const double spd = vec3_len(v);
  if (metric == "speed") return spd;
  return (fromBody || spd > 1e-6) ? std::atan2(v.y, v.x) * 180.0 / M_PI : 0.0;
}

// Evaluates resolved world pose, bounds, and finite-difference/Jolt kinematics.
double eval_post_solver_metric(Doc& d, int target, const std::string& metric,
                               const EvalCtx& ctx) {
  static thread_local LayerDepthStack active;
  LayerDepthStack::Guard guard(active, target);
  if (!guard.entered) return 0.0;

  const DocEvalHost& host = doc_eval_host();
  int copyIdx = 0;
  bool isMember = false;
  resolve_member_copy(d, target, ctx, /*check_text_split=*/true, copyIdx,
                      isMember);
  auto sample_pos = [&](double t, filament::math::double2* sc = nullptr) {
    return sample_layer_pos(d, host, target, t, copyIdx, isMember, sc);
  };

  DocEvalBodyTelemetry tb{};
  if (host.body_telemetry) tb = host.body_telemetry(d, target, copyIdx, ctx.time);
  if (metric == "impact") return tb.valid ? tb.impact : 0.0;
  if (metric == "omega") return tb.valid ? tb.omega : 0.0;

  if (is_one_of(metric, {"world_x", "world_y", "world_z"})) {
    const auto pos = tb.valid ? filament::math::double3{tb.x, tb.y, tb.z}
                              : sample_pos(ctx.time);
    return metric == "world_x" ? pos.x : metric == "world_y" ? pos.y : pos.z;
  }

  if (is_one_of(metric,
                {"box_w", "box_h", "box_x", "box_y", "box_right", "box_top"})) {
    filament::math::double2 sc{1.0};
    const auto pos = sample_pos(ctx.time, &sc);
    return eval_box_metric(d, host, target, metric, tb, pos, sc);
  }

  constexpr double kDt = 1.0 / 120.0;
  const double t0 = std::max(0.0, ctx.time - kDt);
  const double t1 = ctx.time + kDt;
  const double span = std::max(1e-6, t1 - t0);

  if (is_one_of(metric, {"vx", "vy", "vz", "speed", "angle"})) {
    const auto v = tb.valid ? filament::math::double3{tb.vx, tb.vy, tb.vz}
                            : (sample_pos(t1) - sample_pos(t0)) / span;
    return eval_velocity_metric(metric, v, tb.valid);
  }

  if (metric == "accel") {
    if (tb.valid && host.body_telemetry) {
      const DocEvalBodyTelemetry tbA =
          host.body_telemetry(d, target, copyIdx, t0);
      const DocEvalBodyTelemetry tbB =
          host.body_telemetry(d, target, copyIdx, t1);
      return (tbA.valid && tbB.valid)
                 ? (vec3_len({tbB.vx, tbB.vy, tbB.vz}) -
                    vec3_len({tbA.vx, tbA.vy, tbA.vz})) /
                       span
                 : 0.0;
    }
    const auto pos = sample_pos(ctx.time);
    if (ctx.time < kDt) {
      const auto pMid = sample_pos(ctx.time + kDt);
      const auto pNext = sample_pos(ctx.time + 2.0 * kDt);
      return (vec3_len((pNext - pMid) / kDt) - vec3_len((pMid - pos) / kDt)) /
             kDt;
    }
    const double dtA = std::max(1e-6, ctx.time - t0);
    const double dtB = std::max(1e-6, t1 - ctx.time);
    return (vec3_len((sample_pos(t1) - pos) / dtB) -
            vec3_len((pos - sample_pos(t0)) / dtA)) /
           (0.5 * (dtA + dtB));
  }
  return 0.0;
}

double eval_field_signal(Doc& d, const SignalPipe& p, const EvalCtx& ctx) {
  filament::math::double3 orig{0.0};
  if (p.ref > 0) {
    static thread_local LayerDepthStack fieldStack;
    if (LayerDepthStack::Guard guard(fieldStack, p.ref); guard.entered) {
      const DocEvalHost& host = doc_eval_host();
      int copyIdx = 0;
      bool isMember = false;
      resolve_member_copy(d, p.ref, ctx, /*check_text_split=*/false, copyIdx,
                          isMember);
      DocEvalBodyTelemetry tb{};
      if (host.body_telemetry)
        tb = host.body_telemetry(d, p.ref, copyIdx, ctx.time);
      orig = tb.valid
                 ? filament::math::double3{tb.x, tb.y, tb.z}
                 : sample_layer_pos(d, host, p.ref, ctx.time, copyIdx, isMember);
    }
  }
  if (is_one_of(p.sub, {"linear_x", "linear_y", "linear_z"})) {
    const double coord = p.sub == "linear_x"   ? (ctx.x - orig.x)
                         : p.sub == "linear_y" ? (ctx.y - orig.y)
                                               : (ctx.z - orig.z);
    return eval_normalized(p.a, p.b, [&] { return coord; });
  }
  const double rawR =
      (p.ref > 0 && p.c <= 0.0) ? doc_number(d, p.ref, "size", ctx.time, 1.0)
                                : p.c;
  const double r = std::max(1e-6, rawR);
  const double dx = ctx.x - (orig.x + p.a);
  const double dy = ctx.y - (orig.y + p.b);
  const double dz = ctx.z - orig.z;
  const double dist =
      p.sub == "sphere" ? vec3_len({dx, dy, dz}) : std::hypot(dx, dy);
  return 1.0 - dist / r;
}

double eval_beat_signal(Doc& d, const SignalPipe& p, const EvalCtx& ctx) {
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

// Evaluates one normalized 0..1 signal source under `ctx`, cycle-/DoS-guarded.
double eval_signal_source(Doc& d, int layer, const char* owner_prop,
                          const SignalPipe& p, const EvalCtx& ctx) {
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

  using S = SignalPipe::Source;
  double raw = 0.0;
  switch (p.source) {
    case S::Wave: {
      const double phaseOff =
          p.phase_prop.empty()
              ? 0.0
              : doc_number(d, layer, p.phase_prop.c_str(), ctx.time, 0.0);
      const double seedIdx =
          (ctx.count <= 1 && p.sub == "noise") ? (double)layer
                                               : (double)ctx.index;
      raw = eval_wave_signal(p.sub, p.a, p.b + phaseOff + seedIdx * p.c,
                             ctx.time);
      break;
    }
    case S::Audio:
      raw = eval_audio_max(d, p.ref, p.a, [&](int lid) {
        return eval_audio_layer_metric(d, lid, p.sub, ctx.time, p.b);
      });
      break;
    case S::Midi:
      raw = eval_midi_signal(d, layer, p.sub, p.ref, p.path, ctx.time);
      break;
    case S::Osc:
      osc_ensure_started();
      raw = eval_normalized(p.a, p.b, [&] { return osc_get(p.path, p.a); });
      break;
    case S::Lipsync:
      raw = eval_audio_max(d, p.ref, p.a, [&](int lid) {
        return eval_lipsync_layer(d, lid, p.sub, ctx.time);
      });
      break;
    case S::Ref:
    case S::Solved: {
      const int target = p.ref > 0 ? p.ref : layer;
      if (target > 0 && !p.sub.empty() && !st.contains(target, p.sub)) {
        raw = eval_normalized(p.a, p.b, [&] {
          return (p.source == S::Solved || is_post_solver_metric(p.sub))
                     ? eval_post_solver_metric(d, target, p.sub, ctx)
                     : doc_number(d, target, p.sub.c_str(), ctx, p.a);
        });
      }
      break;
    }
    case S::Index:
      raw = p.sub == "stagger"
                ? (ctx.time - (double)ctx.index * p.a) / std::max(1e-6, p.b)
                : (ctx.count <= 1 ? 0.0
                                  : (double)ctx.index / (double)(ctx.count - 1));
      break;
    case S::Field:
      raw = eval_field_signal(d, p, ctx);
      break;
    case S::Beat:
      raw = eval_beat_signal(d, p, ctx);
      break;
    case S::Vision: {
      const int target = p.ref > 0 ? p.ref : layer;
      if (target > 0 && !p.sub.empty()) {
        raw = eval_normalized(p.a, p.b, [&] {
          return doc_vision_metric(d, target, p.sub, ctx.time);
        });
      }
      break;
    }
    case S::Count:
      return 0.0;
  }
  return std::isfinite(raw) ? std::clamp(raw, 0.0, 1.0) : 0.0;
}

std::string resolve_signal_ease_alias(const std::string& spec) {
  if (spec == "outBack") return "Overshoot";
  if (spec == "elastic") return "SpringOut";
  if (spec == "smallElastic") return "SmallSpringOut";
  if (spec == "bounce") return "BounceOut";
  if (spec == "outCubic") return "SlowOut";
  if (spec == "inCubic") return "SlowIn";
  if (spec == "inOutCubic") return "SlowInSlowOut";
  return spec;
}

bool read_way_expression(const std::string& spec, std::string& exprOut) {
  auto load = [&](const std::string& path) -> bool {
    const std::string raw = read_text(path);
    if (raw.empty()) return false;
    std::istringstream in(raw);
    std::string body;
    for (std::string line; std::getline(in, line);) {
      const std::string t = trim_ascii(line);
      if (t.empty() || t.starts_with("//")) continue;
      if (!body.empty()) body.push_back(' ');
      body += t;
    }
    if (body.empty()) return false;
    exprOut = std::move(body);
    return true;
  };
  if (load(spec)) return true;
  for (const auto& dir : doc_folders("ease")) {
    const std::string stem = spec.ends_with(".way") ? spec : spec + ".way";
    if (load((dir / stem).generic_string())) return true;
  }
  return false;
}

// Evaluates `ease=<spec>` without clamping overshoot so Back/Elastic bounce past [0, 1].
double eval_signal_ease(Doc& d, const std::string& spec, double sig) {
  if (spec.empty() || spec == "linear" || spec == "Linear") return sig;
  const std::string resolved = resolve_signal_ease_alias(spec);
  if (doc_easing_has_named(d, resolved)) {
    const double v = doc_went_by(d, resolved, sig, sig, 1.0, 0.0, 1.0);
    return std::isfinite(v) ? v : sig;
  }
  Interp interp;
  if (interp_said(resolved, &interp) == 1) {
    const double v = interp_ease(interp, sig);
    return std::isfinite(v) ? v : sig;
  }
  std::string wayExpr;
  if (read_way_expression(spec, wayExpr)) {
    double out = sig;
    if (doc_easing_eval(d, wayExpr, sig, sig, 1.0, 0.0, 1.0, nullptr, out) &&
        std::isfinite(out))
      return out;
  }
  return sig;
}

double eval_signal_shaped(Doc& d, int layer, const char* owner_prop,
                          const SignalPipe& pipe, const EvalCtx& ctx) {
  double sig = eval_signal_source(d, layer, owner_prop, pipe, ctx);
  if (pipe.pulse_threshold >= 0.0) {
    const double fps = std::max(1.0, doc_number(d, 0, "frame_rate", 0.0, 60.0));
    EvalCtx prevCtx = ctx;
    prevCtx.time = ctx.time - (1.0 / fps);
    const double prev = eval_signal_source(d, layer, owner_prop, pipe, prevCtx);
    sig = (sig >= pipe.pulse_threshold && prev < pipe.pulse_threshold) ? 1.0
                                                                       : 0.0;
  }
  if (!pipe.ease.empty()) sig = eval_signal_ease(d, pipe.ease, sig);
  return std::isfinite(sig) ? sig : 0.0;
}

double map_pipe_value(Doc& d, int layer, const SignalPipe& pipe, double sig,
                      double time) {
  if (!pipe.min_prop.empty() && !pipe.amt_prop.empty()) {
    const double lo = doc_number(d, layer, pipe.min_prop.c_str(), time, 0.0);
    const double hi = doc_number(d, layer, pipe.amt_prop.c_str(), time, 0.0);
    return lo + (hi - lo) * sig;
  }
  double mapped = pipe.lo + (pipe.hi - pipe.lo) * sig;
  if (!pipe.amt_prop.empty())
    mapped *= doc_number(d, layer, pipe.amt_prop.c_str(), time, 1.0);
  return mapped;
}

}  // namespace

const DocValueCache::LayerPipesEntry& doc_layer_pipes_entry(
    Doc& d, int layer, const core::Layer* knownLayer) {
  static const DocValueCache::LayerPipesEntry kEmpty;
  if (layer < 0) return kEmpty;
  if (const std::string* raw = held_said(d, layer, "signals")) {
    if (d.value_cache.held_signals_layer != layer ||
        d.value_cache.held_signals_raw != *raw) {
      d.value_cache.held_signals_layer = layer;
      d.value_cache.held_signals_raw = *raw;
      d.value_cache.held_signals_entry = parse_signals_word(*raw);
    }
    return d.value_cache.held_signals_entry;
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
  if (const auto it = d.value_cache.signal_pipes.find(layer);
      it != d.value_cache.signal_pipes.end())
    return it->second;
  return d.value_cache.signal_pipes
      .emplace(layer, parse_signals_word(sit->second.word))
      .first->second;
}

DocValueCache::SignalPipeList doc_pipes_ref(Doc& d, int layer, const char* name,
                                            const core::Layer* knownLayer) {
  if (layer < 0 || !name || !*name || !std::strcmp(name, "signals"))
    return nullptr;
  const auto& entry = doc_layer_pipes_entry(d, layer, knownLayer);
  if (entry.pipes.empty()) return nullptr;
  const auto found = entry.pipes.find(std::string_view(name));
  return found == entry.pipes.end() ? nullptr : found->second;
}

void apply_pipes_to_sample(Doc& d, int layer, const char* prop_name,
                           const std::vector<SignalPipe>& pipes,
                           const EvalCtx& ctx, DocSample& s) {
  using Op = SignalPipe::Op;
  for (const auto& pipe : pipes) {
    if (pipe.muted) continue;
    const double sig = eval_signal_shaped(d, layer, prop_name, pipe, ctx);
    const double mapped = map_pipe_value(d, layer, pipe, sig, ctx.time);
    if (!std::isfinite(mapped)) continue;
    if (pipe.op == Op::Switch) {
      if (!pipe.switch_words.empty()) {
        const size_t k = pipe.switch_words.size();
        const size_t idx = std::min(
            k - 1, (size_t)std::floor(std::clamp(mapped, 0.0, 1.0) * (double)k));
        s.is_word = true;
        s.a_word = s.b_word = pipe.switch_words[idx];
        s.how = Transition::Step;
        s.u = 0.0;
      }
      continue;
    }
    if (pipe.op == Op::Morph) {
      if (s.is_word || !pipe.to_word.empty()) {
        s.is_word = true;
        s.a_word = s.word();
        s.b_word = pipe.to_word;
      }
      s.how = pipe.how;
      s.u = std::clamp(mapped, 0.0, 1.0);
      continue;
    }
    if (s.is_word) {
      const double next = pipe.op == Op::Add        ? s.u + mapped
                          : pipe.op == Op::Multiply ? s.u * mapped
                                                    : mapped;
      s.u = std::clamp(next, 0.0, 1.0);
    } else {
      double cur = s.number();
      if (pipe.op == Op::Add)
        cur += mapped;
      else if (pipe.op == Op::Multiply)
        cur *= mapped;
      else
        cur = mapped;
      if (std::isfinite(cur)) {
        s.a_num = s.b_num = cur;
        s.u = 0.0;
      }
    }
  }
}

double apply_pipes_num(Doc& d, int layer, const char* name,
                       const std::vector<SignalPipe>& pipes, const EvalCtx& ctx,
                       double val) {
  DocSample s;
  s.a_num = s.b_num = val;
  apply_pipes_to_sample(d, layer, name, pipes, ctx, s);
  return s.number();
}

bool has_active_num_pipe(const DocValueCache::SignalPipeList& pipes) {
  if (!pipes) return false;
  using Op = SignalPipe::Op;
  for (const auto& p : *pipes)
    if (!p.muted &&
        (p.op == Op::Add || p.op == Op::Multiply || p.op == Op::Replace))
      return true;
  return false;
}

std::vector<const char*> doc_signal_schema_sources() {
  return {kSignalSourceNames.begin(), kSignalSourceNames.end()};
}

std::vector<const char*> doc_signal_schema_ops() {
  return {"+", "*", "=", "~", "@"};
}

std::vector<const char*> doc_signal_schema_audio_bands() {
  return {"rms", "bass", "low_mid", "high_mid", "treble", "energy", "onset"};
}

std::vector<const char*> doc_signal_schema_easings() {
  std::vector<const char*> out = {
      "linear", "outBack", "elastic", "bounce", "outCubic", "inCubic",
      "inOutCubic",
  };
  for (const auto& w : named_ways) out.push_back(w.name);
  return out;
}

}  // namespace motolii
