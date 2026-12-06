#include "media/sound_playback.h"

#include <gst/gst.h>

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <filesystem>
#include <map>
#include <mutex>
#include <string>

#include "media/audio_fx.h"
#include "media/gstreamer_file_source.h"

namespace motolii {

namespace {

thread_local bool g_heard_live = false;
thread_local double g_heard_live_now = 0.0;

// Computes the position in its file, in seconds, of a layer's sound at the time
// `now`, and stores it in `at`. The position follows the same rules as an
// exported video: the cut, the speed and the looping of the cut. Returns false
// if the sound is not heard at that time, before it comes on or after it ends.
bool heard_where(const Stage::Sound& a, double now, double* at) {
  const double t = now - a.on;
  if (t < 0.0 || (a.lasts >= 0.0 && t > a.lasts)) return false;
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
      *at = std::max(0.0, a.from + a.into - t * fast);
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

}  // namespace

void heard_off(Heard& h) {
  h.on = false;
  h.has_seeked = false;
  h.queried_at = {};
  h.last_volume = -1.0;
  h.wanted = -1.0;
  if (!h.bin) return;
  gst_element_set_state(h.bin, GST_STATE_NULL);
  gst_object_unref(h.bin);
  h.bin = nullptr;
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
           std::map<const void*, Heard>& all, double now, bool playing) {
  static const bool mute = std::getenv("MOTOLII_MUTE") != nullptr;
  // A layer that is gone, or no longer has sound, loses its player too.
  for (auto it = all.begin(); it != all.end();)
    if (!told.count(it->first))
      heard_off(it->second), it = all.erase(it);
    else
      ++it;
  for (const auto& [who, a] : told) {
    Heard& h = all[who];
    if (h.bin && (h.file != a.file || h.audio_fx != a.audio_fx)) heard_off(h);
    // Create the player once per layer. It starts paused and plays only the
    // sound.
    if (!h.bin) {
      ensure_gst_init();
      h.bin = gst_element_factory_make("playbin", nullptr);
      if (!h.bin) continue;
      std::error_code absErr;
      const auto absPath = std::filesystem::absolute(a.file, absErr);
      const std::string pathStr = absErr ? a.file : absPath.generic_string();
      gchar* uri = gst_filename_to_uri(pathStr.c_str(), nullptr);
      // 0x2 = GST_PLAY_FLAG_AUDIO, 0x10 = GST_PLAY_FLAG_SOFT_VOLUME (needed for macOS volume).
      g_object_set(h.bin, "uri", uri, "flags", 0x2 | 0x10, nullptr);
      if (const std::string desc = audio_fx_gst(a.audio_fx); !desc.empty()) {
        GError* err = nullptr;
        if (GstElement* filter =
                gst_parse_bin_from_description(desc.c_str(), TRUE, &err)) {
          g_object_set(h.bin, "audio-filter", filter, nullptr);
        }
        if (err) g_error_free(err);
      }
      // When muted, send the sound to a fakesink that is synced to the clock.
      // It runs as fast as with the speakers but nobody hears it. The sink on
      // the Mac takes no volume from playbin, so the sink has to be replaced.
      if (mute) {
        GstElement* none = gst_element_factory_make("fakesink", nullptr);
        g_object_set(none, "sync", TRUE, nullptr);
        g_object_set(h.bin, "audio-sink", none, nullptr);
      }
      g_free(uri);
      gst_element_set_state(h.bin, GST_STATE_PAUSED);
      // Set flushing after the pipeline has left the NULL state, because
      // leaving that state stops the bus from flushing. Nobody reads the bus,
      // so messages are dropped as they arrive instead of being kept.
      GstBus* bus = gst_element_get_bus(h.bin);
      gst_bus_set_flushing(bus, TRUE);
      gst_object_unref(bus);
      h.file = a.file, h.audio_fx = a.audio_fx, h.on = false;
    }
    double at = 0.0;
    const bool on = playing && heard_where(a, now, &at);
    const double prevWanted = h.wanted;
    h.wanted = on ? at : -1.0;
    if (!on) {
      if (h.on) gst_element_set_state(h.bin, GST_STATE_PAUSED), h.on = false;
      h.has_seeked = false;
      continue;
    }
    const auto clockNow = std::chrono::steady_clock::now();
    // Give GStreamer time to settle an async flushing seek before querying drift,
    // otherwise !where during flush re-triggers gst_element_seek every render beat.
    const bool settling =
        h.on && h.has_seeked &&
        (clockNow - h.seeked_at) < std::chrono::milliseconds(350);
    // Throttle position queries to ~100ms during steady playback; query
    // immediately on discontinuous jumps (loop wrap or timeline seek).
    const bool jumped = prevWanted >= 0.0 && std::fabs(at - prevWanted) > 0.25;
    const bool dueQuery =
        jumped || h.queried_at == std::chrono::steady_clock::time_point{} ||
        (clockNow - h.queried_at) >= std::chrono::milliseconds(100);
    bool needSeek = !h.on;
    if (!needSeek && !settling && dueQuery) {
      gint64 is = -1;
      const bool where =
          gst_element_query_position(h.bin, GST_FORMAT_TIME, &is);
      h.queried_at = clockNow;
      const double drift =
          where ? std::fabs((double)is / GST_SECOND - at) : 0.0;
      needSeek = !where || drift > 0.25;
    }
    if (needSeek) {
      if (!h.on) {
        // Poll preroll without blocking the render thread; retry on the next beat
        // until playbin reaches PAUSED so the initial seek lands cleanly.
        GstState curState = GST_STATE_VOID_PENDING;
        GstState pendingState = GST_STATE_VOID_PENDING;
        const GstStateChangeReturn st =
            gst_element_get_state(h.bin, &curState, &pendingState, 0);
        if (st == GST_STATE_CHANGE_FAILURE) continue;
        if (st == GST_STATE_CHANGE_ASYNC || curState < GST_STATE_PAUSED) {
          continue;
        }
      }
      const double rate =
          a.speed < 0.0 ? -std::max(1e-3, std::fabs(a.speed))
                        : std::max(1e-3, std::fabs(a.speed));
      if (rate < 0.0) {
        gst_element_seek(
            h.bin, rate, GST_FORMAT_TIME,
            (GstSeekFlags)(GST_SEEK_FLAG_FLUSH | GST_SEEK_FLAG_ACCURATE),
            GST_SEEK_TYPE_SET, (gint64)(std::max(0.0, a.from) * GST_SECOND),
            GST_SEEK_TYPE_SET, (gint64)(at * GST_SECOND));
      } else {
        gst_element_seek(
            h.bin, rate, GST_FORMAT_TIME,
            (GstSeekFlags)(GST_SEEK_FLAG_FLUSH | GST_SEEK_FLAG_ACCURATE),
            GST_SEEK_TYPE_SET, (gint64)(at * GST_SECOND), GST_SEEK_TYPE_NONE,
            -1);
      }
      h.has_seeked = true;
      h.seeked_at = clockNow;
      h.queried_at = clockNow;
    }
    // playbin's own volume, where 1 is unchanged. Only update GObject property
    // when volume changes materially to avoid per-frame GLib lock churn.
    const double vol = std::clamp(heard_loud(a, now), 0.0, 10.0);
    if (h.last_volume < 0.0 || std::fabs(vol - h.last_volume) > 1e-4) {
      g_object_set(h.bin, "volume", vol, nullptr);
      h.last_volume = vol;
    }
    if (!h.on) gst_element_set_state(h.bin, GST_STATE_PLAYING), h.on = true;
  }
}

}  // namespace motolii
