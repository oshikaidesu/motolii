#include "entry/calls_sound.h"

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <map>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

#include "core/layer_traits.h"
#include "document/document.h"
#include "document/edit/keys_put.h"
#include "document/edit/layer_edit.h"
#include "document/evaluate/shown.h"
#include "document/evaluate/value_at.h"
#include "document/marks.h"
#include "document/undo.h"
#include "entry/motolii.h"
#include "entry/motolii_handle.h"
#include "entry/on_render_thread.h"
#include "entry/window.h"
#include "media/sound_level.h"

using namespace motolii;

namespace motolii {

namespace {

// Returns the loudness in dB of a file's sound, sampled 100 times per second of
// the file's own time. The file is decoded once, as fast as it decodes, and the
// result is cached for the life of the process. If read_it is false and the
// file has not been read yet, returns nullptr instead of reading it. Safe to
// call from any thread.
const std::vector<float>* loudness_of(const std::string& file,
                                      bool read_it = true) {
  static std::map<std::string, std::vector<float>> read;
  static std::mutex one;
  {
    std::lock_guard<std::mutex> hold(one);
    auto found = read.find(file);
    if (found != read.end()) return &found->second;
    if (!read_it) return nullptr;
  }
  // Decode outside `one` so render thread / non-blocking callers never stall.
  std::vector<float> decoded = sound_loudness(file.c_str(), 100.0);
  std::lock_guard<std::mutex> hold(one);
  auto [it, _] = read.emplace(file, std::move(decoded));
  return &it->second;
}

}  // namespace

}  // namespace motolii

// The file of a video or audio layer, or "" otherwise.
static std::string video_file(Motolii* m, int layer) {
  return by_look(m, [=] {
    if (!doc_knows(doc(m), layer)) return std::string();
    return core::is_audio_kind(doc_word(*m->d, layer, "kind"))
               ? doc_word(*m->d, layer, "file")
               : std::string();
  });
}

// When a video layer comes on, where in the video it starts playing, how fast
// it plays, and how long it lasts (-1 for to the end): the numbers that map
// the video's own time to project time.
struct VideoClock {
  double start, begin, speed, lasts;
};
static VideoClock video_clock(Doc& d, int layer) {
  return {doc_number(d, layer, "start", 0, 0),
          doc_number(d, layer, "begin", 0, 0),
          doc_number(d, layer, "speed", 0, 1), doc_lasts(d, layer)};
}

// Copies the loudness of a video layer's sound, in dB, to db: 100 samples per
// second of the video's own time, at most room of them. Returns how many
// samples the sound has, which can exceed room, or 0 if the layer is not a
// video or has no sound. Reads the file on first use.
int motolii_loudness(Motolii* m, int layer, float* db, int room) {
  const std::string file = video_file(m, layer);
  if (file.empty()) return 0;
  const std::vector<float>& all = *loudness_of(file);
  for (int i = 0; i < room && i < (int)all.size(); ++i) db[i] = all[(size_t)i];
  return (int)all.size();
}
// Fills db with the loudness in dB of a video layer's sound at n evenly spaced
// project times from `from` up to but not including `to`. A sample is -100
// where the layer is silent or not shown. Returns n, -1 if the sound has not
// been read yet (motolii_loudness reads it), or 0 if the layer has no sound.
int motolii_loudness_over(Motolii* m, int layer, double from, double to, int n,
                          float* db) {
  if (!m || !db || n <= 0) return 0;
  int target = layer;
  std::string file;
  by_look(m, [&] {
    Doc& d = *m->d;
    if (target <= 0) {
      for (const int id : doc_layers(d)) {
        if (core::is_audio_kind(doc_word(d, id, "kind")) &&
            !doc_word(d, id, "file").empty()) {
          target = id;
          break;
        }
      }
    }
    if (target > 0 && doc_knows(d, target) &&
        core::is_audio_kind(doc_word(d, target, "kind"))) {
      file = doc_word(d, target, "file");
    }
    return 0;
  });
  if (file.empty()) return 0;
  const std::vector<float>* all = loudness_of(file, false);
  if (!all) return -1;
  if (all->empty()) return 0;
  return by_look(m, [&] {
    Doc& d = *m->d;
    const auto clk = video_clock(d, target);
    for (int i = 0; i < n; ++i) {
      const double s = from + (to - from) * i / n;
      if (s < clk.start || (clk.lasts >= 0.0 && s >= clk.start + clk.lasts)) {
        db[i] = -100.f;
        continue;
      }
      const double own =
          clk.speed < 0.0
              ? clk.begin + (clk.start + clk.lasts - s) * (-clk.speed)
              : clk.begin + (s - clk.start) * clk.speed;
      const long k = std::lround(own * 100.0);
      db[i] = k < 0 || k >= (long)all->size() ? -100.f : (*all)[(size_t)k];
    }
    return n;
  });
}

// Writes `n` log-spaced 20Hz..12kHz FFT bands (0..1) at project time `at` into `out`.
// When `layer <= 0`, picks the first video/audio layer in the composition.
int motolii_sound_spectrum(Motolii* m, int layer, double at, float* out,
                           int n) {
  if (!m || !out || n <= 0) return 0;
  std::string file;
  VideoClock clk{0, 0, 1, -1};
  const bool found = by_look(m, [&] {
    Doc& d = *m->d;
    int target = layer;
    if (target <= 0) {
      for (const int id : doc_layers(d)) {
        if (core::is_audio_kind(doc_word(d, id, "kind")) &&
            !doc_word(d, id, "file").empty()) {
          target = id;
          break;
        }
      }
    }
    if (target <= 0 || !doc_knows(d, target)) return false;
    file = doc_word(d, target, "file");
    if (file.empty()) return false;
    clk = video_clock(d, target);
    return true;
  });
  if (!found || file.empty()) return 0;
  if (at < clk.start || (clk.lasts >= 0.0 && at >= clk.start + clk.lasts)) {
    return 0;
  }
  const double own =
      clk.speed < 0.0
          ? clk.begin + (clk.start + clk.lasts - at) * (-clk.speed)
          : clk.begin + (at - clk.start) * clk.speed;
  if (own < 0.0) return 0;
  const SoundRead* r = sound_of(file, false);
  if (!r) return 0;
  const std::vector<float> fft = sound_at(r, true, sound_bands, own);
  if (fft.empty()) return 0;

  // Map 20Hz..12kHz logarithmically across the 512 linear FFT bins (23.4375Hz/bin).
  const double apart = 12000.0 / (double)fft.size();
  const double ratio = 12000.0 / 20.0;
  for (int i = 0; i < n; ++i) {
    const double f0 = 20.0 * std::pow(ratio, (double)i / (double)n);
    const double f1 = 20.0 * std::pow(ratio, (double)(i + 1) / (double)n);
    const int b0 = std::clamp((int)std::floor(f0 / apart), 0, (int)fft.size() - 1);
    const int b1 = std::clamp((int)std::ceil(f1 / apart), b0, (int)fft.size() - 1);
    float sum = 0.0f;
    for (int b = b0; b <= b1; ++b) sum += fft[(size_t)b];
    out[i] = std::clamp(sum / (float)(b1 - b0 + 1), 0.0f, 1.0f);
  }
  return n;
}

namespace motolii {

bool duck(Motolii* m, int layer) {
  Doc& d = *m->d;
  if (!doc_knows(d, layer) || !core::is_audio_kind(doc_word(d, layer, "kind")))
    return d.error = "a film or a sound is ducked", false;
  if (doc_keys(d, layer, "volume"))
    return d.error = "its volume has keys already", false;
  const double rate = 100.0, from = doc_number(d, layer, "start", 0, 0),
               lasts = doc_lasts(d, layer),
               to = from + lasts;
  std::vector<char> loud((size_t)std::max(0.0, std::ceil((to - from) * rate)),
                         0);
  bool any = false;
  for (const int t : doc_layers(d)) {
    if (t == layer) continue;
    if (!core::is_audio_kind(doc_word(d, t, "kind"))) continue;
    const std::string file = doc_word(d, t, "file");
    if (file.empty()) continue;
    const std::vector<float>* all = loudness_of(file, false);
    if (!all) return d.error = "the other sounds are not read yet", false;
    const auto [start, begin, speed, its] = video_clock(d, t);
    // Map project time to the video's own time as in motolii_loudness_over.
    for (size_t i = 0; i < loud.size(); ++i) {
      const double s = from + (double)i / rate;
      if (s < start || s >= start + its) continue;
      const double own = speed < 0.0 ? begin + (start + its - s) * (-speed)
                                     : begin + (s - start) * speed;
      const long k = std::lround(own * 100.0);
      if (k >= 0 && k < (long)all->size() && (*all)[(size_t)k] > -30.f)
        loud[i] = any = true;
    }
  }
  if (!any)
    return d.error = "no other sound is louder than -30 dB while it plays",
           false;
  std::vector<std::pair<double, double>> runs;
  for (size_t i = 0; i < loud.size();) {
    if (!loud[i]) {
      ++i;
      continue;
    }
    size_t j = i;
    while (j < loud.size() && loud[j]) ++j;
    const double a = from + (double)i / rate, b = from + (double)j / rate;
    // Merge with the previous loud stretch when the gap is under one second,
    // which is Audacity's Maximum Pause setting.
    if (!runs.empty() && a - runs.back().second < 1.0)
      runs.back().second = b;
    else
      runs.push_back({a, b});
    i = j;
  }
  const double was = doc_number(d, layer, "volume", 0, 1),
               low = was * std::pow(10.0, -12.0 / 20.0);
  doc_act(d);
  for (const auto& [a, b] : runs)
    if (!(doc_key(d, layer, "volume", std::max(from, a - 0.5), was) &&
          doc_key(d, layer, "volume", a, low) &&
          doc_key(d, layer, "volume", b, low) &&
          doc_key(d, layer, "volume", std::min(to, b + 0.5), was)))
      d.act.ok = false;
  return doc_acted(d);
}

}  // namespace motolii

// Finds the times where a video's sound grows louder by at least `rise` dB
// within 30 ms. If own is nonzero the times are in the video's own seconds.
// Otherwise they are mapped to project time, and times outside the part of the
// video that the layer shows are dropped. Writes at most room times to at and
// returns how many there are, which can exceed room, or 0 if the layer is not a
// video.
int motolii_strikes(Motolii* m, int layer, double rise, int own, double* at,
                    int room) {
  const std::string file = video_file(m, layer);
  if (file.empty()) return 0;
  const std::vector<double> struck =
      sound_strikes(*loudness_of(file), 100.0, rise);
  // The video's own seconds, as its loudness is counted.
  if (own) {
    for (int i = 0; i < room && i < (int)struck.size(); ++i)
      at[i] = struck[(size_t)i];
    return (int)struck.size();
  }
  // Map the video's own seconds to project time: the layer's start, plus the
  // time since the video's begin offset divided by the speed, while the layer
  // lasts.
  return by_look(m, [&] {
    Doc& d = *m->d;
    const auto [start, begin, speed, lasts] = video_clock(d, layer);
    int n = 0;
    for (const double t : struck) {
      const double when = speed == 0.0 ? -1.0
                          : speed < 0.0
                              ? start + lasts - (t - begin) / (-speed)
                              : start + (t - begin) / speed;
      if (when < start || (lasts >= 0.0 && when >= start + lasts)) continue;
      if (n < room) at[n] = when;
      ++n;
    }
    return n;
  });
}
