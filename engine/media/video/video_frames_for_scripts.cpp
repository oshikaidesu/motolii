#include "media/video/video_frames_for_scripts.h"

#include <gst/app/gstappsink.h>
#include <gst/gst.h>
#include <gst/video/video.h>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <string>

#include "media/gstreamer_file_source.h"

namespace motolii {

namespace {

bool copy_sample(GstSample* one, int& w, int& h, std::vector<uint8_t>& last) {
  if (!one) return false;
  GstCaps* caps = gst_sample_get_caps(one);
  GstBuffer* b = gst_sample_get_buffer(one);
  GstVideoInfo info;
  bool copied = false;
  if (caps && b && gst_video_info_from_caps(&info, caps) && info.width > 0 &&
      info.height > 0) {
    GstVideoFrame vf;
    if (gst_video_frame_map(&vf, &info, b, GST_MAP_READ)) {
      const int fw = GST_VIDEO_FRAME_WIDTH(&vf);
      const int fh = GST_VIDEO_FRAME_HEIGHT(&vf);
      const int stride = GST_VIDEO_FRAME_PLANE_STRIDE(&vf, 0);
      const auto* src =
          static_cast<const uint8_t*>(GST_VIDEO_FRAME_PLANE_DATA(&vf, 0));
      const size_t want = 4u * (size_t)fw;
      if (fw > 0 && fh > 0 && src && stride >= (int)want) {
        w = fw;
        h = fh;
        last.resize(want * (size_t)fh);
        for (int y = 0; y < fh; ++y)
          std::memcpy(last.data() + want * (size_t)y,
                      src + (size_t)stride * (size_t)y, want);
        copied = true;
      }
      gst_video_frame_unmap(&vf);
    }
  }
  return copied;
}

}  // namespace

void film_read_close_impl(FilmRead* fr) {
  if (!fr) return;
  if (fr->reader) {
    gst_element_set_state(fr->reader, GST_STATE_NULL);
    gst_object_unref(fr->reader);
    fr->reader = nullptr;
  }
  if (fr->out) {
    gst_object_unref(fr->out);
    fr->out = nullptr;
  }
}

FilmRead::~FilmRead() { film_read_close_impl(this); }

bool FilmRead::open(const std::string& file, int wide) {
  ensure_gst_init();
  film_read_close_impl(this);
  w = h = 0;
  frame = -1;
  duration = -1.0;
  last.clear();
  // Scale in native YUV before converting to RGBA when downscaling.
  const std::string scaleConvert =
      wide > 0 ? "videoscale ! videoconvert" : "videoconvert ! videoscale";
  const std::string line =
      "filesrc name=in ! decodebin ! " + scaleConvert +
      " ! videorate ! video/x-raw,format=RGBA" +
      (wide > 0 ? ",width=" + std::to_string(wide) : std::string()) +
      ",pixel-aspect-ratio=1/1,framerate=60/1 ! appsink name=out sync=false "
      "max-buffers=8";
  reader = gst_parse_launch(line.c_str(), nullptr);
  if (!reader) return false;
  GstElement* in = gst_bin_get_by_name(GST_BIN(reader), "in");
  if (!in) {
    gst_object_unref(reader);
    reader = nullptr;
    return false;
  }
  g_object_set(in, "location", file.c_str(), nullptr);
  gst_object_unref(in);
  GstElement* sink = gst_bin_get_by_name(GST_BIN(reader), "out");
  if (!sink) {
    gst_object_unref(reader);
    reader = nullptr;
    return false;
  }
  out = GST_APP_SINK(sink);
  gst_element_set_state(reader, GST_STATE_PLAYING);
  const bool ok = next();
  gint64 dur = 0;
  if (ok && gst_element_query_duration(reader, GST_FORMAT_TIME, &dur) &&
      dur > 0)
    duration = (double)dur / (double)GST_SECOND;
  return ok;
}

bool FilmRead::next() {
  if (!out) return false;
  GstSample* one = gst_app_sink_try_pull_sample(out, 5 * GST_SECOND);
  if (!one) return !last.empty();
  const bool copied = copy_sample(one, w, h, last);
  gst_sample_unref(one);
  if (!copied) return !last.empty();
  ++frame;
  return true;
}

bool FilmRead::at(double seconds) {
  if (!reader) return false;
  if (!std::isfinite(seconds) || seconds < 0.0) seconds = 0.0;
  seconds = std::min(seconds, 1e7);
  if (duration > 0.0)
    seconds = std::min(seconds, std::max(0.0, duration - 1.0 / 60.0));
  const long want = std::max(0L, (long)std::floor(seconds * 60.0 + 1e-6));
  if (want == frame) return !last.empty();
  if (want < frame || want > frame + 60) {
    if (!gst_element_seek_simple(
            reader, GST_FORMAT_TIME,
            (GstSeekFlags)(GST_SEEK_FLAG_FLUSH | GST_SEEK_FLAG_ACCURATE),
            (gint64)want * GST_SECOND / 60))
      return false;
    frame = want - 1;
    // The frame held is from another time: it must not answer for this one.
    if (!next() || frame != want) {
      if (out && gst_app_sink_is_eos(out) && want > 0 &&
          gst_element_seek_simple(
              reader, GST_FORMAT_TIME,
              (GstSeekFlags)(GST_SEEK_FLAG_FLUSH | GST_SEEK_FLAG_KEY_UNIT),
              (gint64)std::max(0L, want - 2) * GST_SECOND / 60)) {
        frame = std::max(0L, want - 2) - 1;
        if (next()) return frame = want, true;
      }
      return frame = -1, false;
    }
    return true;
  }
  // Skip intermediate samples without mapping/copying; only map the target
  // frame (or the last sample before EOS).
  if (!out) return !last.empty();
  GstSample* kept = nullptr;
  long keptFrame = frame;
  while (keptFrame < want) {
    GstSample* one = gst_app_sink_try_pull_sample(out, 5 * GST_SECOND);
    if (!one) break;
    if (kept) gst_sample_unref(kept);
    kept = one;
    ++keptFrame;
  }
  if (kept) {
    const bool copied = copy_sample(kept, w, h, last);
    gst_sample_unref(kept);
    if (copied) frame = keptFrame;
  }
  return !last.empty();
}

}  // namespace motolii
