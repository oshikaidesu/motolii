// File-level entry points that run without an open project.
#include "entry/calls/calls_files.h"

#include <string>

#include "entry/motolii.h"
#include "media/media_probe.h"
#include "media/video/video_flash_check.h"

using namespace motolii;

int motolii_thumbnail_at(const char* video, const char* png, int wide,
                         double fraction) {
  return thumbnail_at(video, png, wide, fraction);
}

int motolii_thumbnail_seconds(const char* video, const char* png, int wide,
                              double seconds) {
  return thumbnail_at(video, png, wide, 0.0, seconds);
}

const char* motolii_media_info(const char* file) {
  static thread_local std::string out;
  out = media_probe_info(file);
  return out.c_str();
}

const char* motolii_flashes(const char* film, const char* folder) {
  return video_flash_check(film, folder);
}
