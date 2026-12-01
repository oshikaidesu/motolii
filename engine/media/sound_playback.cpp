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

namespace motolii {

namespace {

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
  if (!h.bin) return;
  gst_element_set_state(h.bin, GST_STATE_NULL);
  gst_object_unref(h.bin);
  h.bin = nullptr;
}

std::map<const void*, Stage::Sound> heard_told(Stage& s) {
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
      static std::once_flag gstInitOnce;
      std::call_once(gstInitOnce, [] { gst_init(nullptr, nullptr); });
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
        } else if (err) {
          g_error_free(err);
        }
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
    h.wanted = on ? at : -1.0;
    if (!on) {
      if (h.on) gst_element_set_state(h.bin, GST_STATE_PAUSED), h.on = false;
      continue;
    }
    gint64 is = -1;
    const bool where = gst_element_query_position(h.bin, GST_FORMAT_TIME, &is);
    // Seek when playback has just begun or has strayed more than 0.1 s from the
    // wanted position.
    if (!h.on || !where || std::fabs((double)is / GST_SECOND - at) > 0.1) {
      // The first time, wait up to 200 ms for the player to become ready to be
      // sought.
      if (!h.on)
        gst_element_get_state(h.bin, nullptr, nullptr, 200 * GST_MSECOND);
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
    }
    // playbin's own volume, where 1 is unchanged. It follows the layer's
    // volume.
    g_object_set(h.bin, "volume", std::clamp(heard_loud(a, now), 0.0, 10.0),
                 nullptr);
    if (!h.on) gst_element_set_state(h.bin, GST_STATE_PLAYING), h.on = true;
  }
}

}  // namespace motolii
