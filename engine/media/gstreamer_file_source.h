#ifndef MOTOLII_MEDIA_GSTREAMER_FILE_SOURCE_H_
#define MOTOLII_MEDIA_GSTREAMER_FILE_SOURCE_H_

// Helper that points a GStreamer pipeline's source element at a file.

#include <gst/gst.h>

#include <mutex>

namespace motolii {

// Thread-safe one-time GStreamer initialization shared across all media modules.
inline void ensure_gst_init() {
  static std::once_flag once;
  std::call_once(once, [] { gst_init(nullptr, nullptr); });
}

// Sets the "location" property of the filesrc element named "in" in `pipeline`
// to `file`. The path is set with g_object_set, as in the GStreamer tutorials,
// instead of being written into the pipeline description. A path with non-ASCII
// characters would otherwise come back escaped and the file would not be found.
inline void gst_read_from(GstElement* pipeline, const char* file) {
  if (GstElement* in = gst_bin_get_by_name(GST_BIN(pipeline), "in"))
    g_object_set(in, "location", file, nullptr), gst_object_unref(in);
}

}  // namespace motolii

#endif  // MOTOLII_MEDIA_GSTREAMER_FILE_SOURCE_H_
