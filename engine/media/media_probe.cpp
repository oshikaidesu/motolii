// GStreamer thumbnail extraction and discoverer probing (compiled into mod_media).
#include "media/media_probe.h"

#include <gst/app/gstappsink.h>
#include <gst/gst.h>
#include <gst/pbutils/pbutils.h>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <filesystem>
#include <string>

#include "media/gstreamer_file_source.h"

namespace motolii {
namespace {

gchar* path_to_uri(const char* path) {
  std::error_code ec;
  const auto abs = std::filesystem::absolute(path, ec);
  const std::string resolved = ec ? std::string(path) : abs.generic_string();
  return gst_filename_to_uri(resolved.c_str(), nullptr);
}

}  // namespace

int thumbnail_at(const char* video, const char* png, int wide, double fraction,
                 double seconds) {
  if (!video || !png || wide <= 0) return 0;
  ensure_gst_init();
  gchar* uri = path_to_uri(video);
  if (!uri) return 0;
  const std::string line =
      "uridecodebin name=in ! videoconvert ! videoscale ! "
      "video/x-raw,width=" +
      std::to_string(wide) +
      ",pixel-aspect-ratio=1/1 ! pngenc ! appsink name=out";
  GstElement* pipeline = gst_parse_launch(line.c_str(), nullptr);
  if (!pipeline) {
    g_free(uri);
    return 0;
  }
  GstElement* in = gst_bin_get_by_name(GST_BIN(pipeline), "in");
  if (!in) {
    g_free(uri);
    gst_object_unref(pipeline);
    return 0;
  }
  g_object_set(in, "uri", uri, nullptr);
  gst_object_unref(in);
  g_free(uri);
  GstElement* out = gst_bin_get_by_name(GST_BIN(pipeline), "out");
  if (!out) {
    gst_object_unref(pipeline);
    return 0;
  }
  if (gst_element_set_state(pipeline, GST_STATE_PAUSED) ==
      GST_STATE_CHANGE_FAILURE) {
    gst_element_set_state(pipeline, GST_STATE_NULL);
    gst_object_unref(out);
    gst_object_unref(pipeline);
    return 0;
  }
  GstSample* first =
      gst_app_sink_try_pull_preroll(GST_APP_SINK(out), 4 * GST_SECOND);
  const auto seek_preroll = [&](gint64 targetNs) {
    if (!gst_element_seek_simple(
            pipeline, GST_FORMAT_TIME,
            (GstSeekFlags)(GST_SEEK_FLAG_FLUSH | GST_SEEK_FLAG_ACCURATE),
            targetNs))
      return;
    if (GstSample* sought =
            gst_app_sink_try_pull_preroll(GST_APP_SINK(out), 4 * GST_SECOND)) {
      gst_sample_unref(first);
      first = sought;
    }
  };
  if (first && std::isfinite(seconds) && seconds > 0.0) {
    double targetNsD = std::min(seconds, 1e7) * (double)GST_SECOND;
    gint64 length = 0;
    if (gst_element_query_duration(pipeline, GST_FORMAT_TIME, &length) &&
        length > 0) {
      targetNsD = std::min(targetNsD, 0.98 * (double)length);
    }
    seek_preroll((gint64)std::clamp(targetNsD, 0.0, 9e18));
  } else if (first && std::isfinite(fraction) && fraction > 0.0) {
    gint64 length = 0;
    if (gst_element_query_duration(pipeline, GST_FORMAT_TIME, &length) &&
        length > 0) {
      const double targetNsD = std::clamp(
          std::clamp(fraction, 0.0, 0.98) * (double)length, 0.0, 9e18);
      seek_preroll((gint64)targetNsD);
    }
  }
  bool done = false;
  GstMapInfo bytes;
  GstBuffer* buf = first ? gst_sample_get_buffer(first) : nullptr;
  if (buf && gst_buffer_map(buf, &bytes, GST_MAP_READ)) {
    done = g_file_set_contents(png, (const gchar*)bytes.data,
                               (gssize)bytes.size, nullptr);
    gst_buffer_unmap(buf, &bytes);
  }
  if (first) gst_sample_unref(first);
  gst_element_set_state(pipeline, GST_STATE_NULL);
  gst_object_unref(out);
  gst_object_unref(pipeline);
  return done;
}

std::string media_probe_info(const char* file) {
  std::string out;
  if (!file || !*file) return out;
  ensure_gst_init();
  GstDiscoverer* discoverer = gst_discoverer_new(20 * GST_SECOND, nullptr);
  // Skip hardware decoders for still images so CI VMs without HW scalers succeed.
  if (discoverer) {
    g_signal_connect(
        discoverer, "source-setup",
        G_CALLBACK(+[](GstDiscoverer*, GstElement* source, gpointer) {
          if (GstObject* bin = gst_object_get_parent(GST_OBJECT(source))) {
            g_signal_connect(
                bin, "autoplug-select",
                G_CALLBACK(+[](GstElement*, GstPad*, GstCaps* caps,
                               GstElementFactory* f, gpointer) -> gint {
                  if (!caps || !f) return 0;
                  const GstStructure* st = gst_caps_get_size(caps) > 0
                                               ? gst_caps_get_structure(caps, 0)
                                               : nullptr;
                  const gchar* name = st ? gst_structure_get_name(st) : nullptr;
                  const bool still = name && g_str_has_prefix(name, "image/");
                  return still && gst_element_factory_list_is_type(
                                      f, GST_ELEMENT_FACTORY_TYPE_HARDWARE)
                             ? 2
                             : 0;
                }),
                nullptr);
            gst_object_unref(bin);
          }
        }),
        nullptr);
  }
  gchar* uri = path_to_uri(file);
  GstDiscovererInfo* info =
      discoverer && uri ? gst_discoverer_discover_uri(discoverer, uri, nullptr)
                        : nullptr;
  if (info && gst_discoverer_info_get_result(info) != GST_DISCOVERER_OK)
    g_object_unref(info), info = nullptr;
  if (info) {
    unsigned wide = 0, high = 0, num = 0, den = 1;
    bool isImage = false;
    GList* streams = gst_discoverer_info_get_video_streams(info);
    if (streams) {
      GstDiscovererVideoInfo* v = (GstDiscovererVideoInfo*)streams->data;
      wide = gst_discoverer_video_info_get_width(v);
      high = gst_discoverer_video_info_get_height(v);
      isImage = gst_discoverer_video_info_is_image(v) != 0;
      if (!isImage) {
        num = gst_discoverer_video_info_get_framerate_num(v);
        den = std::max(1u, gst_discoverer_video_info_get_framerate_denom(v));
      }
    }
    std::string kind;
    if (GstDiscovererStreamInfo* top =
            gst_discoverer_info_get_stream_info(info)) {
      if (GstCaps* caps = gst_discoverer_stream_info_get_caps(top)) {
        gchar* said = gst_pb_utils_get_codec_description(caps);
        if (said) kind = said, g_free(said);
        gst_caps_unref(caps);
      }
      gst_discoverer_stream_info_unref(top);
    }
    const GstClockTime dur = gst_discoverer_info_get_duration(info);
    const double secs = (!isImage && GST_CLOCK_TIME_IS_VALID(dur))
                            ? (double)dur / (double)GST_SECOND
                            : 0.0;
    char line[512];
    std::snprintf(line, sizeof line, "%u %u %g %g %s", wide, high,
                  (double)num / den, secs, kind.c_str());
    out = line;
    gst_discoverer_stream_info_list_free(streams);
    g_object_unref(info);
  }
  g_free(uri);
  if (discoverer) g_object_unref(discoverer);
  return out;
}

}  // namespace motolii
