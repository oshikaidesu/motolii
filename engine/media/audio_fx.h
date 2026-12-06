#ifndef MOTOLII_MEDIA_AUDIO_FX_H_
#define MOTOLII_MEDIA_AUDIO_FX_H_

// Translates portable audio DSP specs (or .af preset files) into GStreamer
// audio-filter pipeline descriptions, with a "gst:" raw escape hatch.

#include <string>

namespace motolii {

// Resolves a spec or .af preset file into a GStreamer audio-filter description.
// Returns empty string when no filter is active.
std::string audio_fx_gst(const std::string& spec);

}  // namespace motolii

#endif  // MOTOLII_MEDIA_AUDIO_FX_H_
