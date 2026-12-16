#include "document/match/match_video.h"

#include <math/mat4.h>

#include <algorithm>
#include <cmath>
#include <string>

#include "document/cards.h"
#include "document/document.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/relations.h"
#include "document/evaluate/shown.h"
#include "document/evaluate/value_at.h"
#include "document/marks.h"
#include "document/match/rebuild.h"
#include "media/audio/sound_playback.h"
#include "media/video/video_datamosh.h"
#include "media/video/video_layer.h"
#include "stage/canvas/canvas_cache.h"
#include "stage/render/render_stage.h"

namespace motolii {

using filament::math::mat4f;

namespace {

// Returns true if `layer` is audible under current Solo and Group Focus state,
// matching `evaluate_layer_states`'s visual isolation rules.
bool sound_allowed_by_solo_and_focus(Doc& d, int layer) {
  if (d.isolated_group > 0 && !d.video_export.writing) {
    bool inFocus = (layer == d.isolated_group);
    for (int up = (int)doc_number(d, layer, "parent", 0, 0), n = 0;
         !inFocus && up > 0 && n < 64;
         up = (int)doc_number(d, up, "parent", 0, 0), ++n) {
      if (up == d.isolated_group) inFocus = true;
    }
    if (!inFocus) return false;
  }
  bool anySolo = false;
  for (int id : doc_laid(d)) {
    if (doc_number(d, id, "solo", 0, 0) > 0.5) {
      anySolo = true;
      break;
    }
  }
  if (!anySolo) return true;
  for (int up = layer, n = 0; up > 0 && n < 64;
       up = (int)doc_number(d, up, "parent", 0, 0), ++n) {
    if (doc_number(d, up, "solo", 0, 0) > 0.5) return true;
  }
  return false;
}

// Returns the sound of a video layer: during live playback, reads only the
// instantaneous volume at `now` and skips full-duration export sampling.
Stage::Sound video_sound(Doc& d, int layer, Video* v, const std::string& file) {
  if (!sound_allowed_by_solo_and_focus(d, layer)) return Stage::Sound{};
  double liveNow = 0.0;
  const bool liveOnly = !d.video_export.writing && heard_live_query(&liveNow);
  const double ownStart = doc_number(d, layer, "start", 0, 0);
  double effStart = ownStart, effLasts = doc_lasts(d, layer);
  if (!doc_group_active_span(d, layer, effStart, effLasts))
    return Stage::Sound{};
  const double trimIn = std::max(0.0, effStart - ownStart);
  const double on = effStart - d.video_export.written_from,
               late = std::max(0.0, -on),
               remaining = effLasts - late;
  // Drop clips that already finished before `written_from` instead of clamping
  // to a phantom 10ms blip at t=0 of an exported work area.
  if (remaining <= 1e-6) return Stage::Sound{};
  Stage::Sound a{file,
                 v->from,
                 v->to,
                 v->speed,
                 trimIn + late,
                 std::max(0.0, on),
                 remaining,
                 doc_number(d, layer, "volume", liveOnly ? liveNow : 0.0, 1)};
  a.audio_fx = doc_word(d, layer, "audio_fx");
  const double probeAt = liveOnly ? liveNow : d.video_export.written_from + a.on;
  const bool hasTimeRemap =
      !doc_keys_of(d, layer, "time_remap").at.empty() ||
      (doc_has_signals(d, layer) &&
       doc_number(d, layer, "time_remap", probeAt, -1.0) >= 0.0);
  if (hasTimeRemap) {
    if (liveOnly) {
      // O(1) 2-point sample for live playback (avoids 60Hz full-duration allocation).
      const double at0 = liveNow;
      const double at1 = liveNow + 1.0 / 30.0;
      a.on = liveNow;
      a.lasts = std::max(0.1, effStart + effLasts - liveNow);
      a.time_remap = {
          (float)doc_own_time(d, layer, at0, std::max(0.0, at0 - ownStart)),
          (float)doc_own_time(d, layer, at1, std::max(0.0, at1 - ownStart)),
      };
    } else {
      for (double t = 0.0, end = a.lasts;
           t <= end + 1e-9 && a.time_remap.size() < 30 * 3600; t += 1.0 / 30.0) {
        const double atT = d.video_export.written_from + a.on + t;
        a.time_remap.push_back(
            (float)doc_own_time(d, layer, atT, std::max(0.0, atT - ownStart)));
      }
    }
  }
  if (!liveOnly) {
    // With keyframes, signals, exposed controls, or Each-group modulation on
    // volume, sample every 1/30 s as the document evaluates it.
    if (doc_keys_of(d, layer, "volume").at.size() > 1 ||
        doc_has_signals(d, layer) ||
        doc_exposed_source(d, layer, "volume", nullptr, nullptr) ||
        !doc_each_groups_for(d, layer).empty())
      for (double t = 0.0, end = a.lasts;
           t <= end + 1e-9 && a.loud.size() < 30 * 3600; t += 1.0 / 30.0)
        a.loud.push_back((float)doc_number(
            d, layer, "volume", d.video_export.written_from + a.on + t, 1));
  }
  return a;
}

}  // namespace

std::string doc_mosh(Doc& d, int layer) {
  if (!doc_on(d, layer, "mosh") || doc_word(d, layer, "kind") != "video")
    return "";
  const int with = (int)doc_number(d, layer, "mosh_with", 0, 0);
  const std::string file = doc_resolve_file(d, doc_word(d, layer, "file")),
                    other = with > 0 && with != layer
                                ? doc_resolve_file(d, doc_word(d, with, "file"))
                                : "";
  if (other.empty() || doc_word(d, with, "kind") != "video") return "";
  return mosh_file(file, doc_number(d, layer, "mosh_at", 0, 1), other);
}

void match_video(LayerBuild& build) {
  Doc& d = build.d;
  Stage& s = build.s;
  const int layer = build.layer;
  DocShownLayer& made = build.made;
  const std::string& file = build.file;
  const char* lay = build.lay;
  const Canvas2DFx& fx = build.fx;
  std::string& why = build.why;
  // The datamosh video, once rendered, plays in place of the video, from
  // its start.
  const std::string moshed = doc_mosh(d, layer);
  const double from = moshed.empty() ? build.number("begin", 0) : 0.0,
               length = doc_lasts(d, layer),
               speed = build.number("speed", 1);
  const bool hasTimeRemap =
      !doc_keys_of(d, layer, "time_remap").at.empty() ||
      (doc_has_signals(d, layer) &&
       doc_number(d, layer, "time_remap", s.now, -1.0) >= 0.0);
  const float openFrom = hasTimeRemap ? 0.f : (float)from;
  const float openTo =
      (hasTimeRemap || std::fabs(speed) < 1e-6)
          ? -1.f
          : (float)(from + length * std::fabs(speed));
  const float openSpeed = hasTimeRemap ? 1.f : (float)speed;
  made.video = video(s, (moshed.empty() ? file : moshed).c_str(), mat4f{}, 1.f,
                     openFrom, openTo, openSpeed, lay, fx.lit, fx.wear);
  if (!made.video) {
    const char* err = video_trouble.load(std::memory_order_relaxed);
    why = err ? err : "";
  } else {
    d.on_stage.file_seconds[layer] = made.video->seconds;
    // When not set, keying is on if the video has a background of its own.
    if (const double keyed = build.number("keyed", -1); keyed != 0.0)
      key_own(made.video, keyed > 0.5);
  }
  // The document sets its time and starts its sound; the video does not
  // advance by itself.
  if (made.video) s.playing.erase(made.video);
  // The start of the sound is counted from where the exported video begins.
  // A sound already playing at that point is heard from that far into it.
  if (made.video && made.video->sound)
    s.sounding[made.video] = [&d, layer, v = made.video, file] {
      return video_sound(d, layer, v, file);
    };
}

}  // namespace motolii
