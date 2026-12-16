#include "media/audio/sound_level.h"

#include <gst/app/gstappsink.h>
#include <gst/fft/gstfftf32.h>
#include <gst/gst.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <filesystem>
#include <future>
#include <map>
#include <mutex>
#include <string>
#include <vector>

#include "base/runtime_errors.h"
#include "media/gstreamer_file_source.h"

namespace motolii {

namespace {

// Reads the sound of `file` once, decoding it at full speed: its wave, taken
// from appsink, whose gst_app_sink_pull_sample returns NULL at the end of the
// stream.
SoundRead sound_read(const std::string& file) {
  ensure_gst_init();
  SoundRead r;
  const std::string from =
      std::string(
          "filesrc name=in ! decodebin ! audioconvert ! audioresample ! "
          "audio/x-raw,format=F32LE,channels=2,rate=") +
      std::to_string(sound_rate);
  GstElement* reads = gst_parse_launch(
      (from + " ! appsink name=out sync=false").c_str(), nullptr);
  if (!reads) return r;
  gst_read_from(reads, file.c_str());
  GstElement* out = gst_bin_get_by_name(GST_BIN(reads), "out");
  GstBus* bus = gst_element_get_bus(reads);
  const bool pulling =
      out && gst_element_set_state(reads, GST_STATE_PLAYING) !=
                 GST_STATE_CHANGE_FAILURE;
  // Poll with timeout and inspect bus ERROR/EOS so audio-less or corrupt files
  // never block forever in gst_app_sink_pull_sample.
  auto idleSince = std::chrono::steady_clock::now();
  while (pulling) {
    GstSample* got =
        gst_app_sink_try_pull_sample(GST_APP_SINK(out), 200 * GST_MSECOND);
    if (!got) {
      if (gst_app_sink_is_eos(GST_APP_SINK(out))) break;
      if (bus) {
        GstMessage* msg = gst_bus_pop_filtered(
            bus, (GstMessageType)(GST_MESSAGE_ERROR | GST_MESSAGE_EOS));
        if (msg) {
          if (GST_MESSAGE_TYPE(msg) == GST_MESSAGE_ERROR) {
            GError* err = nullptr;
            gchar* dbg = nullptr;
            gst_message_parse_error(msg, &err, &dbg);
            report_runtime_error("gstreamer", err && err->message
                                                  ? err->message
                                                  : "sound_read pipeline error");
            if (err) g_error_free(err);
            if (dbg) g_free(dbg);
          }
          gst_message_unref(msg);
          break;
        }
      }
      if (std::chrono::steady_clock::now() - idleSince >
          std::chrono::seconds(15))
        break;
      continue;
    }
    idleSince = std::chrono::steady_clock::now();
    GstMapInfo map;
    if (GstBuffer* b = gst_sample_get_buffer(got);
        b && gst_buffer_map(b, &map, GST_MAP_READ)) {
      const float* f = (const float*)map.data;
      constexpr size_t kMaxFrames = 30u * 60u * 48000u;
      const size_t avail = map.size / (2 * sizeof(float));
      const size_t frames =
          r.wave.size() < kMaxFrames ? std::min(avail, kMaxFrames - r.wave.size()) : 0;
      try {
        r.wave.reserve(r.wave.size() + frames);
        r.left.reserve(r.left.size() + frames);
        r.right.reserve(r.right.size() + frames);
        for (size_t i = 0; i < frames; ++i) {
          const float l = f[2 * i], rt = f[2 * i + 1];
          r.left.push_back(l);
          r.right.push_back(rt);
          r.wave.push_back(0.5f * (l + rt));
        }
      } catch (const std::bad_alloc&) {
        gst_buffer_unmap(b, &map);
        gst_sample_unref(got);
        break;
      }
      gst_buffer_unmap(b, &map);
    }
    gst_sample_unref(got);
  }
  gst_element_set_state(reads, GST_STATE_NULL);
  if (bus) gst_object_unref(bus);
  if (out) gst_object_unref(out);
  gst_object_unref(reads);
  return r;
}

}  // namespace

std::vector<float> sound_loudness(const char* file, double rate) {
  ensure_gst_init();
  std::vector<float> db;
  const std::string said =
      std::string(
          "filesrc name=in ! decodebin ! audioconvert ! audio/x-raw ! level "
          "name=level post-messages=true interval=") +
      std::to_string((guint64)(1e9 / rate)) + " ! fakesink sync=false";
  GError* wrong = nullptr;
  GstElement* reads = gst_parse_launch(said.c_str(), &wrong);
  if (wrong) {
    report_runtime_error("gstreamer", wrong->message ? wrong->message
                                                     : "gst_parse_launch error");
    g_error_free(wrong);
  }
  if (!reads) return db;
  gst_read_from(reads, file);
  GstBus* bus = gst_element_get_bus(reads);
  gst_element_set_state(reads, GST_STATE_PLAYING);
  for (bool going = true; going;) {
    GstMessage* heard = gst_bus_timed_pop_filtered(
        bus, 10 * GST_SECOND,
        (GstMessageType)(GST_MESSAGE_ELEMENT | GST_MESSAGE_EOS |
                         GST_MESSAGE_ERROR));
    if (!heard) break;
    if (GST_MESSAGE_TYPE(heard) == GST_MESSAGE_ERROR) {
      GError* err = nullptr;
      gchar* dbg = nullptr;
      gst_message_parse_error(heard, &err, &dbg);
      report_runtime_error("gstreamer", err && err->message
                                            ? err->message
                                            : "sound_loudness pipeline error");
      if (err) g_error_free(err);
      if (dbg) g_free(dbg);
      going = false;
    } else if (GST_MESSAGE_TYPE(heard) != GST_MESSAGE_ELEMENT)
      going = false;
    else if (const GstStructure* s = gst_message_get_structure(heard);
             s && gst_structure_has_name(s, "level")) {
      const GValue* rms = gst_structure_get_value(s, "rms");
      float loudest = -100.f;
      G_GNUC_BEGIN_IGNORE_DEPRECATIONS
      if (rms && G_VALUE_HOLDS(rms, G_TYPE_VALUE_ARRAY)) {
        const GValueArray* each = (const GValueArray*)g_value_get_boxed(rms);
        for (guint c = 0; c < each->n_values; ++c)
          loudest =
              std::max(loudest, (float)g_value_get_double(g_value_array_get_nth(
                                    (GValueArray*)each, c)));
      }
      G_GNUC_END_IGNORE_DEPRECATIONS
      db.push_back(std::max(loudest, -100.f));
    }
    gst_message_unref(heard);
  }
  gst_element_set_state(reads, GST_STATE_NULL);
  gst_object_unref(bus);
  gst_object_unref(reads);
  return db;
}

std::vector<double> sound_strikes(const std::vector<float>& db, double rate,
                                  double rise, double minInterval,
                                  double windowSec, float minDb) {
  std::vector<double> at;
  const int near = std::max(1, (int)std::lround(windowSec * rate)),
            apart = std::max(1, (int)std::lround(minInterval * rate));
  int last = -apart;
  for (int i = 0; i < (int)db.size(); ++i) {
    if (i - last < apart || db[(size_t)i] < minDb) continue;
    // Before the file begins there is silence.
    float low = i < near ? -100.f : db[(size_t)i];
    for (int j = std::max(0, i - near); j < i; ++j)
      low = std::min(low, db[(size_t)j]);
    if (db[(size_t)i] - low >= rise) at.push_back(i / rate), last = i;
  }
  return at;
}

const SoundRead* sound_of(const std::string& file, bool wait) {
  struct Stamp {
    int64_t mtime = 0;
    uintmax_t size = 0;
    bool valid = false;
  };
  struct Entry {
    Stamp stamp;
    std::shared_future<SoundRead> fut;
  };
  static std::map<std::string, Entry> read;
  // Retain superseded futures so concurrent raw-pointer callers never UAF.
  static std::vector<std::shared_future<SoundRead>> retired;
  static std::mutex one;
  std::error_code ec;
  Stamp cur{};
  const auto sz = std::filesystem::file_size(file, ec);
  const auto mt = !ec ? std::filesystem::last_write_time(file, ec)
                      : std::filesystem::file_time_type{};
  if (!ec) cur = {(int64_t)mt.time_since_epoch().count(), sz, true};
  if (!cur.valid) return nullptr;
  std::shared_future<SoundRead> it;
  {
    std::lock_guard<std::mutex> hold(one);
    auto found = read.find(file);
    const bool stale =
        found == read.end() || found->second.stamp.mtime != cur.mtime ||
        found->second.stamp.size != cur.size;
    if (stale) {
      if (found != read.end()) retired.push_back(found->second.fut);
      found = read.insert_or_assign(
                      file, Entry{cur, std::async(std::launch::async, sound_read, file)
                                           .share()})
                  .first;
    }
    it = found->second.fut;
  }
  if (!wait && it.wait_for(std::chrono::seconds(0)) != std::future_status::ready)
    return nullptr;
  const SoundRead& res = it.get();
  if (res.wave.empty()) {
    std::lock_guard<std::mutex> hold(one);
    if (auto found = read.find(file);
        found != read.end() && found->second.stamp.mtime == cur.mtime &&
        found->second.stamp.size == cur.size) {
      read.erase(found);
    }
    return nullptr;
  }
  return &res;
}

void analyser_asked(const float* latest, int size, double tau, double* smooth) {
  if (size <= 0) return;
  // Per-thread transform and scratch buffers avoid cross-thread contention and
  // unsafe concurrent use of GstFFTF32's internal scratch state.
  struct Made {
    GstFFTF32* transform = nullptr;
    std::vector<float> window, in;
    std::vector<GstFFTF32Complex> out;
    Made() = default;
    ~Made() {
      if (transform) gst_fft_f32_free(transform);
    }
    Made(const Made&) = delete;
    Made& operator=(const Made&) = delete;
  };
  thread_local std::map<int, Made> made;
  Made& m = made.try_emplace(size).first->second;
  if (!m.transform) {
    m.transform = gst_fft_f32_new(size, FALSE);
    m.window.resize((size_t)size);
    m.in.resize((size_t)size);
    m.out.resize((size_t)size / 2 + 1);
    // The specification's Blackman window, alpha 0.16.
    for (int n = 0; n < size; ++n)
      m.window[(size_t)n] =
          (float)(0.42 - 0.5 * std::cos(2.0 * M_PI * n / size) +
                  0.08 * std::cos(4.0 * M_PI * n / size));
  }
  for (int n = 0; n < size; ++n)
    m.in[(size_t)n] = latest[n] * m.window[(size_t)n];
  gst_fft_f32_fft(m.transform, m.in.data(), m.out.data());
  const double invSize = 1.0 / (double)size;
  const double oneMinusTau = 1.0 - tau;
  for (int i = 0; i < size / 2; ++i) {
    const double re = (double)m.out[(size_t)i].r;
    const double im = (double)m.out[(size_t)i].i;
    const double x =
        tau * smooth[i] + oneMinusTau * std::sqrt(re * re + im * im) * invSize;
    smooth[i] = std::isfinite(x) ? x : 0.0;
  }
}

void sound_wave_channel(const SoundRead* r, int channel, double at, float* to,
                        int n) {
  const std::vector<float>* src =
      !r ? nullptr
      : (channel == 1 && !r->left.empty())  ? &r->left
      : (channel == 2 && !r->right.empty()) ? &r->right
                                            : &r->wave;
  const long end = src ? std::lround(at * sound_rate) : 0;
  for (int i = 0; i < n; ++i) {
    const long k = end - n + i;
    to[i] = src && k >= 0 && k < (long)src->size() ? (*src)[(size_t)k] : 0.f;
  }
}

void sound_wave(const SoundRead* r, double at, float* to, int n) {
  sound_wave_channel(r, 0, at, to, n);
}

std::vector<float> sound_raw(const SoundRead* r, bool fft, double at) {
  if (!r || at < 0) return {};
  if (!fft) {
    std::vector<float> wave((size_t)sound_size);
    sound_wave(r, at, wave.data(), sound_size);
    return wave;
  }
  const long step = sound_rate / sound_rows, row = std::lround(at * sound_rows);
  if (row * step > (long)r->wave.size()) return {};
  // Per-sound state so forward playback advances incrementally (1 FFT/frame)
  // and concurrent queries on different sounds never serialize on one lock.
  struct KeptSound {
    std::mutex lock;
    long held = -1;
    std::vector<double> smooth;
    std::vector<float> latest;
    std::vector<float> decibels;
  };
  static auto& kept = *new std::map<const SoundRead*, KeptSound>;
  static std::mutex mapLock;
  KeptSound* entry = nullptr;
  {
    std::lock_guard<std::mutex> hold(mapLock);
    entry = &kept.try_emplace(r).first->second;
  }
  std::lock_guard<std::mutex> entryHold(entry->lock);
  if (entry->decibels.empty() || entry->held != row) {
    // Advance incrementally when stepping forward within sound_history; on a
    // backward seek or large jump, recompute from sound_history back (0.8^64 < 1e-6).
    long startK = 0;
    if (!entry->decibels.empty() && entry->held >= 0 && row > entry->held &&
        row - entry->held < sound_history &&
        entry->smooth.size() == (size_t)sound_size / 2) {
      startK = entry->held + 1;
    } else {
      entry->smooth.assign((size_t)sound_size / 2, 0.0);
      startK = std::max(0L, row - sound_history);
    }
    if (entry->latest.size() != (size_t)sound_size)
      entry->latest.resize((size_t)sound_size);
    const long waveLen = (long)r->wave.size();
    for (long k = startK; k <= row; ++k) {
      const long end = k * step;
      const float* src = nullptr;
      if (end >= sound_size && end <= waveLen) {
        src = r->wave.data() + (end - sound_size);
      } else {
        for (int n = 0; n < sound_size; ++n) {
          const long i = end - sound_size + n;
          entry->latest[(size_t)n] =
              i >= 0 && i < waveLen ? r->wave[(size_t)i] : 0.f;
        }
        src = entry->latest.data();
      }
      analyser_asked(src, sound_size, 0.8, entry->smooth.data());
    }
    entry->decibels.resize(entry->smooth.size());
    for (size_t i = 0; i < entry->smooth.size(); ++i)
      entry->decibels[i] = (float)(20.0 * std::log10(entry->smooth[i]));
    entry->held = row;
  }
  return entry->decibels;
}

std::vector<float> sound_at(const SoundRead* r, bool fft, int wide, double at) {
  const int raw = fft ? sound_bands : 2 * sound_bands;
  std::vector<float> v((size_t)std::clamp(wide > 0 ? wide : raw, 1, raw),
                       fft ? 0.f : 0.5f);
  if (!r || at < 0) return v;
  std::vector<float> all((size_t)raw);
  if (fft) {
    // The lowest sound_bands pitches, from minDecibels to maxDecibels as 0 to
    // 1 (AnalyserOptions' defaults).
    const std::vector<float> decibels = sound_raw(r, true, at);
    if (decibels.empty()) return v;
    for (int i = 0; i < raw; ++i)
      all[(size_t)i] =
          std::clamp(((float)decibels[(size_t)i] + 100.f) / 70.f, 0.f, 1.f);
  } else {
    sound_wave(r, at, all.data(), raw);
    for (float& sample : all) sample = (sample * 4.f + 4.f) / 8.f;
  }
  const int per = std::max(1, (int)std::lround((float)raw / (float)v.size()));
  for (int c = 0; c < (int)v.size(); ++c) {
    const int first = (c + 1) * per >= raw ? raw - per : c * per;
    double sum = 0;
    for (int i = 0; i < per; ++i) sum += all[(size_t)(first + i)];
    v[(size_t)c] = (float)(sum / per);
  }
  return v;
}

SoundAudioBands sound_audio_bands(const SoundRead* r, double at) {
  SoundAudioBands out;
  if (!r || at < 0.0) return out;
  const std::vector<float> bins = sound_at(r, true, 128, at);
  if (bins.size() < 128) return out;
  auto avg = [&](int lo, int hi) {
    double sum = 0.0;
    const int n = std::max(1, hi - lo);
    for (int i = lo; i < hi; ++i) sum += bins[(size_t)i];
    return (float)std::clamp(sum / (double)n, 0.0, 1.0);
  };
  // 128 bins over 0..6kHz (48kHz / 2048 * 512 / 4 = 46.875 Hz/bin):
  // bass ~0-375Hz, low_mid ~375-1125Hz, high_mid ~1.1-3kHz, treble ~3-6kHz.
  out.bass = avg(0, 8);
  out.low_mid = avg(8, 24);
  out.high_mid = avg(24, 64);
  out.treble = avg(64, 128);
  out.energy = std::clamp(
      0.35f * out.bass + 0.30f * out.low_mid + 0.22f * out.high_mid +
          0.13f * out.treble,
      0.f, 1.f);
  return out;
}

}  // namespace motolii
