#ifndef MOTOLII_MEDIA_AUDIO_FX_H_
#define MOTOLII_MEDIA_AUDIO_FX_H_

// Translates portable audio DSP specs (or .af preset files) into both
// GStreamer audio-filter pipeline descriptions and ffmpeg -af filter chains.
// Raw escape hatches: prefix with "gst:" for GStreamer-only or "af:" for
// ffmpeg-only arbitrary filter graphs.

#include <string>

namespace motolii {

// Resolves a spec or .af preset file into a GStreamer audio-filter description.
// Returns empty string when no filter is active.
std::string audio_fx_gst(const std::string& spec);

// Resolves a spec or .af preset file into an ffmpeg -af filter chain (without
// leading or trailing commas). Returns empty string when no filter is active.
std::string audio_fx_ffmpeg(const std::string& spec);

}  // namespace motolii

#endif  // MOTOLII_MEDIA_AUDIO_FX_H_
