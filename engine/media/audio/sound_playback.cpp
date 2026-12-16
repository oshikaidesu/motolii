#include "media/audio/sound_playback.h"

#include <gst/app/gstappsink.h>
#include <gst/app/gstappsrc.h>
#include <gst/gst.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <limits>
#include <map>
#include <mutex>
#include <new>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

#include "base/runtime_errors.h"
#include "media/audio/audio_fx.h"
#include "media/gstreamer_file_source.h"

namespace motolii {

namespace {

thread_local bool g_heard_live = false;
thread_local double g_heard_live_now = 0.0;
std::atomic<bool> g_no_audio_device{false};

// Computes the position in its file, in seconds, of a layer's sound at the time
// `now`, and stores it in `at`. The position follows the same rules as an
// exported video: the cut, the speed and the looping of the cut. Returns false
// if the sound is not heard at that time, before it comes on or after it ends.
bool heard_where(const Stage::Sound& a, double now, double* at) {
  const double t = now - a.on;
  if (t < 0.0 || t >= a.lasts) return false;
  if (!a.time_remap.empty()) {
    const double s = t * 30.0;
    const size_t i = std::min((size_t)std::max(0.0, s), a.time_remap.size() - 1);
    const size_t j = std::min(i + 1, a.time_remap.size() - 1);
    const double f = std::clamp(s - (double)i, 0.0, 1.0);
    *at = std::max(0.0, a.time_remap[i] + (a.time_remap[j] - a.time_remap[i]) * f);
    return true;
  }
  if (std::fabs(a.speed) < 1e-4) return false;
  // Support reverse playback (negative speed) cleanly within the clip range.
  const double fast = std::fabs(a.speed),
               into = (a.into + t) * fast;
  const double cut = a.to - a.from;
  if (a.speed < 0.0) {
    if (cut > 0.0) {
      const double rem = std::fmod(into, cut);
      *at = std::max(a.from, a.to - rem);
    } else {
      *at = std::max(0.0, a.from - into);
    }
  } else {
    *at = a.from + (cut > 0.0 ? std::fmod(into, cut) : into);
  }
  return true;
}

// Returns the volume of a layer's sound at the time `now`. If the layer has
// volume keyframes (Stage::Sound::loud, sampled 30 times per second), the value
// is interpolated between the two nearest samples. Otherwise the layer's
// constant gain is returned.
double heard_loud(const Stage::Sound& a, double now) {
  if (a.loud.empty()) return a.gain;
  const double i =
      std::clamp((now - a.on) * 30.0, 0.0, (double)a.loud.size() - 1.0);
  const size_t k = (size_t)i, k1 = std::min(k + 1, a.loud.size() - 1);
  return a.loud[k] + (a.loud[k1] - a.loud[k]) * (i - (double)k);
}

// Builds a ghost-padded GStreamer audio-filter bin from `spec` shared by live
// preview (`playbin`) and offline export (`audio_render_wav`).
GstElement* make_audio_fx_bin(const std::string& spec) {
  const std::string desc = audio_fx_gst(spec);
  if (desc.empty()) return nullptr;
  // Raw `gst:` chains may omit boundary audioconvert elements; wrap when needed.
  std::string wrapped = desc;
  if (wrapped.rfind("audioconvert", 0) != 0)
    wrapped = "audioconvert ! " + wrapped;
  constexpr const char kSuffix[] = "audioconvert";
  constexpr size_t kSuffixLen = sizeof(kSuffix) - 1;
  if (wrapped.size() < kSuffixLen ||
      wrapped.compare(wrapped.size() - kSuffixLen, kSuffixLen, kSuffix) != 0)
    wrapped += " ! audioconvert";
  GError* err = nullptr;
  GstElement* bin =
      gst_parse_bin_from_description(wrapped.c_str(), TRUE, &err);
  if (err) g_error_free(err);
  return bin;
}

constexpr double kMaxRenderSeconds = 6.0 * 3600.0;

bool decode_audio_pcm(const std::string& file, int sampleRate,
                      size_t maxFrames, std::vector<float>& outPcm) {
  outPcm.clear();
  std::error_code ec;
  if (file.empty() || !std::filesystem::exists(file, ec)) return false;
  ensure_gst_init();
  const std::string desc =
      "filesrc name=in ! decodebin ! audioconvert ! audioresample ! "
      "audio/x-raw,format=F32LE,layout=interleaved,channels=2,rate=" +
      std::to_string(sampleRate) + " ! appsink name=out sync=false drop=false";
  GError* err = nullptr;
  GstElement* pipe = gst_parse_launch(desc.c_str(), &err);
  if (err) g_error_free(err);
  if (!pipe) return false;
  gst_read_from(pipe, file.c_str());
  GstElement* sink = gst_bin_get_by_name(GST_BIN(pipe), "out");
  GstBus* bus = gst_element_get_bus(pipe);
  const bool pulling =
      sink && gst_element_set_state(pipe, GST_STATE_PLAYING) !=
                  GST_STATE_CHANGE_FAILURE;
  const size_t maxFloats = maxFrames * 2;
  auto idleSince = std::chrono::steady_clock::now();
  while (pulling) {
    GstSample* sample =
        gst_app_sink_try_pull_sample(GST_APP_SINK(sink), 200 * GST_MSECOND);
    if (!sample) {
      if (gst_app_sink_is_eos(GST_APP_SINK(sink))) break;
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
                                                  : "audio decode error");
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
    if (GstBuffer* buf = gst_sample_get_buffer(sample);
        buf && gst_buffer_map(buf, &map, GST_MAP_READ)) {
      const float* data = (const float*)map.data;
      const size_t floats = (map.size / (2 * sizeof(float))) * 2;
      const size_t room =
          outPcm.size() < maxFloats ? maxFloats - outPcm.size() : 0;
      const size_t take = std::min(floats, room);
      if (take > 0) {
        try {
          outPcm.insert(outPcm.end(), data, data + take);
        } catch (const std::bad_alloc&) {
          gst_buffer_unmap(buf, &map);
          gst_sample_unref(sample);
          outPcm.clear();
          break;
        }
      }
      gst_buffer_unmap(buf, &map);
      if (outPcm.size() >= maxFloats) {
        gst_sample_unref(sample);
        break;
      }
    }
    gst_sample_unref(sample);
  }
  gst_element_set_state(pipe, GST_STATE_NULL);
  if (bus) gst_object_unref(bus);
  if (sink) gst_object_unref(sink);
  gst_object_unref(pipe);
  return !outPcm.empty();
}

bool apply_audio_fx_gst(const std::string& fxSpec, int sampleRate,
                        const std::vector<float>& inPcm,
                        std::vector<float>& outPcm) {
  outPcm.clear();
  if (inPcm.empty()) return false;
  ensure_gst_init();
  GstElement* fxBin = make_audio_fx_bin(fxSpec);
  if (!fxBin) return false;

  GstElement* pipe = gst_pipeline_new("motolii_audio_fx");
  GstElement* src = gst_element_factory_make("appsrc", "src");
  GstElement* conv = gst_element_factory_make("audioconvert", "conv");
  GstElement* resample = gst_element_factory_make("audioresample", "resample");
  GstElement* capsfilter = gst_element_factory_make("capsfilter", "outcaps");
  GstElement* sink = gst_element_factory_make("appsink", "sink");
  auto dropFloating = [](GstElement* e) {
    if (!e) return;
    gst_object_ref_sink(e);
    gst_object_unref(e);
  };
  if (!pipe || !src || !conv || !resample || !capsfilter || !sink) {
    dropFloating(pipe);
    dropFloating(src);
    dropFloating(fxBin);
    dropFloating(conv);
    dropFloating(resample);
    dropFloating(capsfilter);
    dropFloating(sink);
    return false;
  }

  const std::string capsStr =
      "audio/x-raw,format=F32LE,layout=interleaved,channels=2,rate=" +
      std::to_string(sampleRate);
  GstCaps* caps = gst_caps_from_string(capsStr.c_str());
  gst_app_src_set_caps(GST_APP_SRC(src), caps);
  g_object_set(capsfilter, "caps", caps, nullptr);
  gst_caps_unref(caps);

  g_object_set(src, "format", GST_FORMAT_TIME, "is-live", FALSE, "block", TRUE,
               "max-bytes", (guint64)(1024 * 1024), "stream-type",
               GST_APP_STREAM_TYPE_STREAM, nullptr);
  g_object_set(sink, "sync", FALSE, "drop", FALSE, nullptr);

  gst_bin_add_many(GST_BIN(pipe), src, fxBin, conv, resample, capsfilter, sink,
                   nullptr);
  if (!gst_element_link_many(src, fxBin, conv, resample, capsfilter, sink,
                             nullptr)) {
    gst_object_unref(pipe);
    return false;
  }

  try {
    outPcm.reserve(inPcm.size());
  } catch (const std::bad_alloc&) {
    gst_object_unref(pipe);
    return false;
  }

  GstBus* bus = gst_element_get_bus(pipe);
  if (gst_element_set_state(pipe, GST_STATE_PLAYING) ==
      GST_STATE_CHANGE_FAILURE) {
    gst_element_set_state(pipe, GST_STATE_NULL);
    if (bus) gst_object_unref(bus);
    gst_object_unref(pipe);
    return false;
  }

  std::atomic<bool> stopPush{false};
  const size_t totalFrames = inPcm.size() / 2;
  std::thread pusher([&, src]() {
    constexpr size_t kChunkFrames = 4096;
    for (size_t offset = 0;
         offset < totalFrames && !stopPush.load(std::memory_order_acquire);
         offset += kChunkFrames) {
      const size_t n = std::min(kChunkFrames, totalFrames - offset);
      const size_t bytes = n * 2 * sizeof(float);
      GstBuffer* buf = gst_buffer_new_allocate(nullptr, bytes, nullptr);
      if (!buf) break;
      gst_buffer_fill(buf, 0, inPcm.data() + offset * 2, bytes);
      GST_BUFFER_PTS(buf) =
          gst_util_uint64_scale(offset, GST_SECOND, (guint64)sampleRate);
      GST_BUFFER_DURATION(buf) =
          gst_util_uint64_scale(n, GST_SECOND, (guint64)sampleRate);
      if (gst_app_src_push_buffer(GST_APP_SRC(src), buf) != GST_FLOW_OK) break;
    }
    if (!stopPush.load(std::memory_order_acquire))
      gst_app_src_end_of_stream(GST_APP_SRC(src));
  });

  auto idleSince = std::chrono::steady_clock::now();
  while (!stopPush.load(std::memory_order_acquire)) {
    GstSample* sample =
        gst_app_sink_try_pull_sample(GST_APP_SINK(sink), 200 * GST_MSECOND);
    if (!sample) {
      if (gst_app_sink_is_eos(GST_APP_SINK(sink))) break;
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
                                                  : "audio decode error");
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
    if (GstBuffer* buf = gst_sample_get_buffer(sample);
        buf && gst_buffer_map(buf, &map, GST_MAP_READ)) {
      const float* data = (const float*)map.data;
      const size_t floats = (map.size / (2 * sizeof(float))) * 2;
      const size_t room =
          outPcm.size() < inPcm.size() ? inPcm.size() - outPcm.size() : 0;
      const size_t take = std::min(floats, room);
      if (take > 0) outPcm.insert(outPcm.end(), data, data + take);
      gst_buffer_unmap(buf, &map);
    }
    gst_sample_unref(sample);
  }

  // Stop pipeline before joining pusher so a blocked appsrc unblocks immediately.
  stopPush.store(true, std::memory_order_release);
  gst_element_set_state(pipe, GST_STATE_NULL);
  if (pusher.joinable()) pusher.join();
  if (bus) gst_object_unref(bus);
  gst_object_unref(pipe);

  if (outPcm.empty()) return false;
  if (outPcm.size() < inPcm.size()) outPcm.resize(inPcm.size(), 0.0f);
  return true;
}

float soft_limit(float x) {
  if (!std::isfinite(x)) return 0.0f;
  constexpr float kKnee = 0.95f;
  const float ax = std::fabs(x);
  if (ax <= kKnee) return x;
  constexpr float kHead = 1.0f - kKnee;
  const float y = kKnee + kHead * std::tanh((ax - kKnee) / kHead);
  return x < 0.0f ? -y : y;
}

void put_u16_le(uint8_t* p, uint16_t v) {
  p[0] = (uint8_t)(v & 0xFFu);
  p[1] = (uint8_t)((v >> 8) & 0xFFu);
}

void put_u32_le(uint8_t* p, uint32_t v) {
  p[0] = (uint8_t)(v & 0xFFu);
  p[1] = (uint8_t)((v >> 8) & 0xFFu);
  p[2] = (uint8_t)((v >> 16) & 0xFFu);
  p[3] = (uint8_t)((v >> 24) & 0xFFu);
}

bool write_wav_pcm16(const std::string& path, const std::vector<float>& mix,
                     int sampleRate) {
  const size_t totalFrames = mix.size() / 2;
  const uint64_t dataBytes64 = (uint64_t)totalFrames * 4u;
  if (totalFrames == 0 || dataBytes64 > 0xFFFFFF00ull) return false;
  const uint32_t dataBytes = (uint32_t)dataBytes64;
  uint8_t hdr[44] = {};
  hdr[0] = 'R'; hdr[1] = 'I'; hdr[2] = 'F'; hdr[3] = 'F';
  put_u32_le(hdr + 4, 36u + dataBytes);
  hdr[8] = 'W'; hdr[9] = 'A'; hdr[10] = 'V'; hdr[11] = 'E';
  hdr[12] = 'f'; hdr[13] = 'm'; hdr[14] = 't'; hdr[15] = ' ';
  put_u32_le(hdr + 16, 16u);
  put_u16_le(hdr + 20, 1u);
  put_u16_le(hdr + 22, 2u);
  put_u32_le(hdr + 24, (uint32_t)sampleRate);
  put_u32_le(hdr + 28, (uint32_t)sampleRate * 4u);
  put_u16_le(hdr + 32, 4u);
  put_u16_le(hdr + 34, 16u);
  hdr[36] = 'd'; hdr[37] = 'a'; hdr[38] = 't'; hdr[39] = 'a';
  put_u32_le(hdr + 40, dataBytes);

  std::ofstream out(path, std::ios::binary | std::ios::trunc);
  if (!out) return false;
  out.write((const char*)hdr, sizeof hdr);
  constexpr size_t kChunkSamples = 8192;
  uint8_t chunk[kChunkSamples * 2];
  for (size_t offset = 0; offset < mix.size(); offset += kChunkSamples) {
    const size_t n = std::min(kChunkSamples, mix.size() - offset);
    for (size_t i = 0; i < n; ++i) {
      const float s = soft_limit(mix[offset + i]);
      const int16_t pcm =
          (int16_t)std::clamp((int)std::lround(s * 32767.0f), -32768, 32767);
      put_u16_le(chunk + i * 2, (uint16_t)pcm);
    }
    out.write((const char*)chunk, (std::streamsize)(n * 2));
  }
  out.flush();
  if (!out.good()) {
    out.close();
    std::error_code ec;
    std::filesystem::remove(path, ec);
    return false;
  }
  return true;
}

}  // namespace

void heard_off(Heard& h) {
  h.on = false;
  h.started = false;
  h.has_seeked = false;
  h.eos = false;
  h.eos_at = -1.0;
  h.async_since = {};
  h.queried_at = {};
  h.last_volume = -1.0;
  h.last_now = -1.0;
  h.wanted = -1.0;
  if (!h.bin) return;
  gst_element_set_state(h.bin, GST_STATE_NULL);
  gst_object_unref(h.bin);
  h.bin = nullptr;
}

namespace {

void drain_heard_bus(Heard& h, bool* sawError, bool* sawEos,
                     bool* sawSinkError = nullptr) {
  if (!h.bin) return;
  GstBus* bus = gst_element_get_bus(h.bin);
  if (!bus) return;
  while (GstMessage* msg = gst_bus_pop(bus)) {
    const GstMessageType type = GST_MESSAGE_TYPE(msg);
    if (type == GST_MESSAGE_ERROR) {
      GError* err = nullptr;
      gchar* dbg = nullptr;
      gst_message_parse_error(msg, &err, &dbg);
      const char* srcName = GST_MESSAGE_SRC_NAME(msg);
      const std::string src = srcName ? srcName : "";
      const bool isSink =
          (err && err->domain == GST_RESOURCE_ERROR &&
           err->code == GST_RESOURCE_ERROR_OPEN_WRITE) ||
          src.find("audiosink") != std::string::npos ||
          src.find("osxaudio") != std::string::npos ||
          src.find("wasapi") != std::string::npos ||
          src.find("pulse") != std::string::npos ||
          src.find("alsa") != std::string::npos;
      if (isSink && sawSinkError) *sawSinkError = true;
      report_runtime_error("gstreamer", err && err->message
                                            ? err->message
                                            : "audio playback error");
      if (err) g_error_free(err);
      if (dbg) g_free(dbg);
      if (sawError) *sawError = true;
    } else if (type == GST_MESSAGE_EOS) {
      if (sawEos) *sawEos = true;
    }
    gst_message_unref(msg);
  }
  gst_object_unref(bus);
}

void schedule_heard_retry(Heard& h,
                          std::chrono::steady_clock::time_point clockNow) {
  heard_off(h);
  ++h.retries;
  const int shift = std::min(h.retries - 1, 4);
  h.retry_after =
      clockNow + std::chrono::milliseconds(std::min(4000, 250 * (1 << shift)));
}

bool seek_heard(GstElement* bin, const Stage::Sound& a, double at,
                double rate) {
  auto try_seek = [&](double r, GstSeekFlags flags) -> bool {
    if (r < 0.0) {
      return gst_element_seek(
                 bin, r, GST_FORMAT_TIME, flags, GST_SEEK_TYPE_SET,
                 (gint64)(std::max(0.0, a.from) * GST_SECOND),
                 GST_SEEK_TYPE_SET, (gint64)(at * GST_SECOND)) != FALSE;
    }
    return gst_element_seek(bin, r, GST_FORMAT_TIME, flags, GST_SEEK_TYPE_SET,
                            (gint64)(at * GST_SECOND), GST_SEEK_TYPE_NONE,
                            -1) != FALSE;
  };
  if (try_seek(rate,
               (GstSeekFlags)(GST_SEEK_FLAG_FLUSH | GST_SEEK_FLAG_ACCURATE))) {
    return true;
  }
  // Some parsers (VBR MP3/AAC/OGG) reject ACCURATE seeks; retry with KEY_UNIT.
  if (try_seek(rate,
               (GstSeekFlags)(GST_SEEK_FLAG_FLUSH | GST_SEEK_FLAG_KEY_UNIT))) {
    return true;
  }
  // Demuxers like wavparse reject negative rates; fall back to forward playback
  // from `at` rather than leaving the pipeline silent or stuck at EOS.
  if (rate < 0.0) {
    return try_seek(
        std::fabs(rate),
        (GstSeekFlags)(GST_SEEK_FLAG_FLUSH | GST_SEEK_FLAG_KEY_UNIT));
  }
  return false;
}

}  // namespace

void heard_pause(const Stage& s, std::map<const void*, Heard>& all) {
  for (auto it = all.begin(); it != all.end();) {
    if (!s.sounding.count(it->first)) {
      heard_off(it->second);
      it = all.erase(it);
      continue;
    }
    Heard& h = it->second;
    bool sawError = false;
    drain_heard_bus(h, &sawError, nullptr);
    if (sawError) {
      heard_off(h);
      h.retries = 0;
      h.retry_after = {};
      ++it;
      continue;
    }
    if (h.on && h.bin) gst_element_set_state(h.bin, GST_STATE_PAUSED);
    h.on = false;
    h.has_seeked = false;
    h.eos = false;
    h.eos_at = -1.0;
    h.async_since = {};
    h.last_now = -1.0;
    h.wanted = -1.0;
    ++it;
  }
}

bool heard_live_query(double* now) {
  if (!g_heard_live) return false;
  if (now) *now = g_heard_live_now;
  return true;
}

std::map<const void*, Stage::Sound> heard_told(Stage& s, double now) {
  struct LiveGuard {
    bool prevLive;
    double prevNow;
    ~LiveGuard() {
      g_heard_live = prevLive;
      g_heard_live_now = prevNow;
    }
  } guard{g_heard_live, g_heard_live_now};
  g_heard_live = true;
  g_heard_live_now = now >= 0.0 ? now : s.now;
  std::map<const void*, Stage::Sound> told;
  for (const auto& [who, tells] : s.sounding) told[who] = tells();
  return told;
}

void heard(const std::map<const void*, Stage::Sound>& told,
           std::map<const void*, Heard>& all, double now, bool playing,
           double playback_rate) {
  const bool mute = std::getenv("MOTOLII_MUTE") != nullptr;
  const double rateScale =
      std::isfinite(playback_rate) ? std::clamp(playback_rate, 0.1, 4.0) : 1.0;
  const auto clockNow = std::chrono::steady_clock::now();
  // A layer that is gone, or no longer has sound, loses its player too.
  for (auto it = all.begin(); it != all.end();)
    if (!told.count(it->first))
      heard_off(it->second), it = all.erase(it);
    else
      ++it;
  for (const auto& [who, a] : told) {
    Heard& h = all[who];
    if (h.bin && (h.file != a.file || h.audio_fx != a.audio_fx)) {
      heard_off(h);
      h.retries = 0;
      h.retry_after = {};
    }
    if (a.file.empty() || a.lasts <= 1e-6) {
      if (h.on && h.bin) gst_element_set_state(h.bin, GST_STATE_PAUSED);
      h.on = false;
      h.has_seeked = false;
      h.eos = false;
      h.eos_at = -1.0;
      h.async_since = {};
      h.last_now = -1.0;
      h.wanted = -1.0;
      continue;
    }
    if (h.bin) {
      bool sawError = false;
      bool sawEos = false;
      bool sawSinkError = false;
      drain_heard_bus(h, &sawError, &sawEos, &sawSinkError);
      if (sawError) {
        if (sawSinkError && !h.fake_sink && !h.started) {
          g_no_audio_device.store(true, std::memory_order_relaxed);
          h.fake_sink = true;
          heard_off(h);
          h.retry_after = {};
        } else {
          schedule_heard_retry(h, clockNow);
        }
      } else if (sawEos) {
        h.eos = true;
        if (h.eos_at < 0.0) h.eos_at = h.wanted >= 0.0 ? h.wanted : 0.0;
      }
    }
    double at = 0.0;
    const bool on = playing && heard_where(a, now, &at);
    // Pre-roll players up to 1.5s ahead of clip entry for instant onset while
    // releasing players far outside the active window so multi-clip timelines
    // never exhaust CoreAudio AudioUnits.
    const bool nearWindow =
        playing && now >= a.on - 1.5 && now < a.on + a.lasts;
    const bool farOutside =
        !playing || now < a.on - 3.0 || now > a.on + a.lasts + 3.0;
    const double prevWanted = h.wanted;
    h.wanted = on ? at : -1.0;
    if (!on) {
      if (h.on && h.bin) gst_element_set_state(h.bin, GST_STATE_PAUSED);
      h.on = false;
      h.has_seeked = false;
      h.eos = false;
      h.eos_at = -1.0;
      h.async_since = {};
      h.last_now = -1.0;
      if (farOutside && h.bin) {
        heard_off(h);
        continue;
      }
      if (!nearWindow || h.bin) continue;
    }
    if (!h.bin) {
      if (h.retry_after != std::chrono::steady_clock::time_point{} &&
          clockNow < h.retry_after) {
        continue;
      }
      ensure_gst_init();
      // Prefer playbin3 so audio-only playback skips video decoding completely
      // and prerolls ~10x faster than legacy playbin on MP4/MOV files.
      h.bin = gst_element_factory_make("playbin3", nullptr);
      if (!h.bin) h.bin = gst_element_factory_make("playbin", nullptr);
      if (!h.bin) continue;
      std::error_code absErr;
      const auto absPath = std::filesystem::absolute(a.file, absErr);
      const std::string pathStr = absErr ? a.file : absPath.generic_string();
      gchar* uri = gst_filename_to_uri(pathStr.c_str(), nullptr);
      if (!uri) {
        gst_object_unref(h.bin);
        h.bin = nullptr;
        continue;
      }
      // 0x2 = GST_PLAY_FLAG_AUDIO, 0x10 = GST_PLAY_FLAG_SOFT_VOLUME (needed for macOS volume).
      g_object_set(h.bin, "uri", uri, "flags", 0x2 | 0x10, nullptr);
      g_free(uri);
      // Prevent playbin from probing OpenGL video sinks on the render thread.
      if (GstElement* noVideo = gst_element_factory_make("fakesink", nullptr)) {
        g_object_set(h.bin, "video-sink", noVideo, nullptr);
      }
      if (!audio_fx_gst(a.audio_fx).empty()) {
        if (GstElement* filter = make_audio_fx_bin(a.audio_fx)) {
          g_object_set(h.bin, "audio-filter", filter, nullptr);
        } else {
          report_runtime_error("gstreamer",
                               "failed to build audio_fx filter: " + a.audio_fx);
        }
      }
      // When muted or headless (no audio output device), send to clock-synced fakesink.
      if (g_no_audio_device.load(std::memory_order_relaxed)) h.fake_sink = true;
      if (mute || h.fake_sink) {
        if (GstElement* none = gst_element_factory_make("fakesink", nullptr)) {
          g_object_set(none, "sync", TRUE, nullptr);
          g_object_set(h.bin, "audio-sink", none, nullptr);
        }
      }
      const GstStateChangeReturn initSt =
          gst_element_set_state(h.bin, GST_STATE_PAUSED);
      if (initSt == GST_STATE_CHANGE_FAILURE) {
        bool err = false;
        bool sinkErr = false;
        drain_heard_bus(h, &err, nullptr, &sinkErr);
        if (sinkErr && !h.fake_sink && !h.started) {
          g_no_audio_device.store(true, std::memory_order_relaxed);
          h.fake_sink = true;
          heard_off(h);
          h.retry_after = {};
          continue;
        }
        if (!err) {
          report_runtime_error("gstreamer",
                               "audio playback failed to open " + a.file);
        }
        schedule_heard_retry(h, clockNow);
        continue;
      }
      h.file = a.file;
      h.audio_fx = a.audio_fx;
      h.on = false;
      h.started = false;
      h.async_since = clockNow;
      if (!on) continue;
    }
    GstState curState = GST_STATE_VOID_PENDING;
    GstState pendingState = GST_STATE_VOID_PENDING;
    const GstStateChangeReturn st =
        gst_element_get_state(h.bin, &curState, &pendingState, 0);
    if (st == GST_STATE_CHANGE_FAILURE) {
      bool err = false;
      bool sinkErr = false;
      drain_heard_bus(h, &err, nullptr, &sinkErr);
      if (sinkErr && !h.fake_sink && !h.started) {
        g_no_audio_device.store(true, std::memory_order_relaxed);
        h.fake_sink = true;
        heard_off(h);
        h.retry_after = {};
        continue;
      }
      if (!err) {
        report_runtime_error("gstreamer",
                             "audio playback pipeline entered failure state");
      }
      schedule_heard_retry(h, clockNow);
      continue;
    }
    const bool asyncInFlight = (st == GST_STATE_CHANGE_ASYNC);
    if (asyncInFlight) {
      if (h.async_since == std::chrono::steady_clock::time_point{}) {
        h.async_since = clockNow;
      } else if (clockNow - h.async_since > std::chrono::seconds(3)) {
        // Recover if CoreAudio/GStreamer wedges indefinitely in ASYNC state.
        report_runtime_error("gstreamer",
                             "audio playback stalled during state change");
        schedule_heard_retry(h, clockNow);
        continue;
      }
    } else {
      h.async_since = {};
    }
    if (!h.on && (asyncInFlight || curState < GST_STATE_PAUSED)) {
      continue;
    }
    const double prevNow = h.last_now;
    h.last_now = now;
    const double deltaNow = prevNow >= 0.0 ? (now - prevNow) : 0.0;
    const bool timeJumped =
        prevNow >= 0.0 &&
        (deltaNow < -1e-4 || deltaNow > 0.30 * std::max(1.0, rateScale));
    double remappedSpeed = a.speed;
    if (!a.time_remap.empty()) {
      double atProbe = at;
      if (heard_where(a, now + 1.0 / 30.0, &atProbe))
        remappedSpeed = std::clamp((atProbe - at) * 30.0, -4.0, 4.0);
      else if (heard_where(a, now - 1.0 / 30.0, &atProbe))
        remappedSpeed = std::clamp((at - atProbe) * 30.0, -4.0, 4.0);
    }
    const double effSpeed = remappedSpeed * rateScale;
    const bool speedChanged =
        h.on && std::fabs(effSpeed - h.last_speed) > 1e-4;
    // Detect discontinuous seeks or loop wraps using timeline delta rather than
    // wall-clock frame time so GPU/video hitches never cause false audio flushes.
    const double expectedAt = prevWanted + deltaNow * remappedSpeed;
    const bool jumped =
        prevWanted >= 0.0 &&
        (timeJumped || std::fabs(at - expectedAt) > 0.08);
    // Once a clip's audio stream reaches EOS earlier than its visual duration,
    // stay quiet until the playhead wraps/seeks back inside the audio stream.
    if (h.eos && h.on && !jumped && !speedChanged) {
      const bool stillPastEos = remappedSpeed >= 0.0
                                    ? (at >= h.eos_at - 0.05)
                                    : (at <= h.eos_at + 0.05);
      if (stillPastEos) continue;
    }
    // Skip a redundant flushing seek when a freshly prerolled playbin is already
    // positioned at t=0 at 1x speed.
    const bool freshAtZero = !h.started && !h.eos && at <= 0.03 &&
                             std::fabs(effSpeed - 1.0) <= 1e-4;
    const bool settling =
        h.on && h.has_seeked &&
        (clockNow - h.seeked_at) < std::chrono::milliseconds(500);
    const bool dueQuery =
        h.queried_at == std::chrono::steady_clock::time_point{} ||
        (clockNow - h.queried_at) >= std::chrono::milliseconds(150);
    bool needSeek = (!h.on && !freshAtZero) || jumped || speedChanged;
    if (!needSeek && h.on && !settling && !asyncInFlight && dueQuery) {
      gint64 is = -1;
      const bool where =
          gst_element_query_position(h.bin, GST_FORMAT_TIME, &is);
      h.queried_at = clockNow;
      if (where) {
        const double drift = std::fabs((double)is / GST_SECOND - at);
        // Allow up to 250ms output/DSP latency (e.g. Bluetooth/AirPods) before
        // forcing a flushing re-seek.
        needSeek = drift > 0.25;
      }
    }
    if (needSeek) {
      const double rate =
          effSpeed < 0.0 ? -std::max(1e-3, std::fabs(effSpeed))
                         : std::max(1e-3, std::fabs(effSpeed));
      const bool seekOk = seek_heard(h.bin, a, at, rate);
      if (seekOk) {
        h.last_speed = effSpeed;
        h.has_seeked = true;
        h.eos = false;
        h.eos_at = -1.0;
        h.seeked_at = clockNow;
        h.queried_at = clockNow;
        h.async_since = clockNow;
      } else if (h.eos) {
        // Pipeline is stuck at EOS and refused to seek back; rebuild cleanly.
        schedule_heard_retry(h, clockNow);
        continue;
      } else if (!h.on) {
        continue;
      }
    }
    // playbin's own volume, where 1 is unchanged. Only update GObject property
    // when volume changes materially to avoid per-frame GLib lock churn.
    const double vol = std::clamp(heard_loud(a, now), 0.0, 10.0);
    if (h.last_volume < 0.0 || std::fabs(vol - h.last_volume) > 1e-4) {
      g_object_set(h.bin, "volume", vol, nullptr);
      h.last_volume = vol;
    }
    if (!h.on) {
      const GstStateChangeReturn playSt =
          gst_element_set_state(h.bin, GST_STATE_PLAYING);
      if (playSt == GST_STATE_CHANGE_FAILURE) {
        bool err = false;
        drain_heard_bus(h, &err, nullptr);
        if (!err) {
          report_runtime_error("gstreamer",
                               "audio playback failed to start");
        }
        schedule_heard_retry(h, clockNow);
        continue;
      }
      h.on = true;
      h.started = true;
      h.last_speed = effSpeed;
      h.retries = 0;
      h.retry_after = {};
    } else if (curState == GST_STATE_PLAYING && !asyncInFlight) {
      h.retries = 0;
    }
  }
}

bool audio_render_wav(const std::vector<Stage::Sound>& sounds,
                      double duration_seconds,
                      const std::string& out_wav_path, int sample_rate) {
  if (sounds.empty() || out_wav_path.empty() || sample_rate <= 0) return false;
  if (!std::isfinite(duration_seconds) || duration_seconds <= 0.0 ||
      duration_seconds > kMaxRenderSeconds)
    return false;
  const double rawFrames = duration_seconds * (double)sample_rate;
  const size_t maxFrames =
      (size_t)std::llround(kMaxRenderSeconds * (double)sample_rate);
  if (rawFrames < 1.0 || rawFrames > (double)maxFrames) return false;
  const size_t totalFrames = (size_t)std::llround(rawFrames);
  if (totalFrames == 0 ||
      totalFrames > std::numeric_limits<size_t>::max() / 2)
    return false;

  std::vector<float> mix;
  std::vector<float> layerPcm;
  std::vector<float> fxPcm;
  try {
    mix.assign(totalFrames * 2, 0.0f);
    layerPcm.resize(totalFrames * 2);
  } catch (const std::bad_alloc&) {
    return false;
  }

  std::unordered_map<std::string, std::vector<float>> decodedCache;
  int mixedLayers = 0;
  for (const Stage::Sound& a : sounds) {
    if ((a.time_remap.empty() && std::fabs(a.speed) < 1e-4) || a.file.empty())
      continue;
    auto it = decodedCache.find(a.file);
    if (it == decodedCache.end()) {
      std::vector<float> pcm;
      decode_audio_pcm(a.file, sample_rate, maxFrames, pcm);
      it = decodedCache.emplace(a.file, std::move(pcm)).first;
    }
    const std::vector<float>& srcPcm = it->second;
    const size_t srcFrames = srcPcm.size() / 2;
    if (srcFrames == 0) continue;

    std::fill(layerPcm.begin(), layerPcm.end(), 0.0f);
    bool layerActive = false;
    for (size_t f = 0; f < totalFrames; ++f) {
      double at = 0.0;
      if (!heard_where(a, (double)f / (double)sample_rate, &at)) continue;
      double pos = at * (double)sample_rate;
      if (a.speed < 0.0 && pos >= (double)srcFrames &&
          pos <= (double)srcFrames + 1e-6)
        pos = (double)(srcFrames - 1);
      if (pos < 0.0 || pos >= (double)srcFrames) continue;
      const size_t i0 = (size_t)pos;
      const size_t i1 = std::min(i0 + 1, srcFrames - 1);
      const float frac = (float)(pos - (double)i0);
      const float l0 = srcPcm[2 * i0], r0 = srcPcm[2 * i0 + 1];
      const float l1 = srcPcm[2 * i1], r1 = srcPcm[2 * i1 + 1];
      layerPcm[2 * f] = l0 + (l1 - l0) * frac;
      layerPcm[2 * f + 1] = r0 + (r1 - r0) * frac;
      layerActive = true;
    }
    if (!layerActive) continue;

    const std::vector<float>* processed = &layerPcm;
    if (!audio_fx_gst(a.audio_fx).empty() &&
        apply_audio_fx_gst(a.audio_fx, sample_rate, layerPcm, fxPcm)) {
      processed = &fxPcm;
    }
    for (size_t f = 0; f < totalFrames; ++f) {
      const float vol =
          (float)std::clamp(heard_loud(a, (double)f / (double)sample_rate),
                            0.0, 10.0);
      mix[2 * f] += (*processed)[2 * f] * vol;
      mix[2 * f + 1] += (*processed)[2 * f + 1] * vol;
    }
    ++mixedLayers;
  }

  if (mixedLayers == 0) return false;
  return write_wav_pcm16(out_wav_path, mix, sample_rate);
}

bool audio_encode_mp3(const std::string& wav_path,
                      const std::string& mp3_path) {
  ensure_gst_init();
  GstElement* pipe = gst_parse_launch(
      "filesrc name=src ! wavparse ! audioconvert ! lamemp3enc ! filesink "
      "name=dst",
      nullptr);
  if (!pipe) return false;
  GstElement* src = gst_bin_get_by_name(GST_BIN(pipe), "src");
  GstElement* dst = gst_bin_get_by_name(GST_BIN(pipe), "dst");
  if (!src || !dst) {
    if (src) gst_object_unref(src);
    if (dst) gst_object_unref(dst);
    gst_object_unref(pipe);
    return false;
  }
  g_object_set(src, "location", wav_path.c_str(), nullptr);
  g_object_set(dst, "location", mp3_path.c_str(), nullptr);
  gst_object_unref(src);
  gst_object_unref(dst);
  bool ok = false;
  if (gst_element_set_state(pipe, GST_STATE_PLAYING) !=
      GST_STATE_CHANGE_FAILURE) {
    GstBus* bus = gst_element_get_bus(pipe);
    if (bus) {
      GstMessage* msg = gst_bus_timed_pop_filtered(
          bus, 120 * GST_SECOND,
          (GstMessageType)(GST_MESSAGE_EOS | GST_MESSAGE_ERROR));
      if (msg) {
        ok = GST_MESSAGE_TYPE(msg) == GST_MESSAGE_EOS;
        gst_message_unref(msg);
      }
      gst_object_unref(bus);
    }
  }
  gst_element_set_state(pipe, GST_STATE_NULL);
  gst_object_unref(pipe);
  return ok;
}

}  // namespace motolii
