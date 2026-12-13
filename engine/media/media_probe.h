#ifndef MOTOLII_MEDIA_MEDIA_PROBE_H_
#define MOTOLII_MEDIA_MEDIA_PROBE_H_
// GStreamer thumbnail extraction and media metadata probing without a project.

#include <string>

namespace motolii {

// Writes a frame of `video` as a PNG of width `wide` at `seconds` (> 0) or
// `fraction` (0..0.98) of duration. Returns nonzero on success.
int thumbnail_at(const char* video, const char* png, int wide, double fraction,
                 double seconds);

// Probes `file` via GStreamer discoverer and returns
// "wide high rate seconds format", or "" if unreadable.
std::string media_probe_info(const char* file);

}  // namespace motolii

#endif  // MOTOLII_MEDIA_MEDIA_PROBE_H_
