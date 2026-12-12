#include "media/video_layer.h"

#include <filament/TextureSampler.h>
#include <gst/pbutils/pbutils.h>

#include <cmath>
#include <cstdio>
#include <cstring>
#include <algorithm>
#include <filesystem>
#include <future>
#include <mutex>
#include <set>
#include <unordered_map>

#include "media/gstreamer_file_source.h"
#include "stage/render/render_layers.h"

namespace motolii {

using filament::Engine;
using filament::Texture;
using filament::TextureSampler;
using filament::math::float2;
using filament::math::float3;
using filament::math::float4;
using filament::math::mat4f;

const char* video_trouble = "";
long video_late = 0;

namespace {

// Returns the time at which a frame is due, in seconds of running time,
// including repeats. This is the frame's own timestamp.
double video_due(GstSample* sample) {
  const GstClockTime at = gst_segment_to_running_time(
      gst_sample_get_segment(sample), GST_FORMAT_TIME,
      GST_BUFFER_PTS(gst_sample_get_buffer(sample)));
  return GST_CLOCK_TIME_IS_VALID(at) ? (double)at / (double)GST_SECOND : 0.0;
}

// Seeks the reader to `seconds` of the video as shown (into its cut, at its
// speed). Playback continues from there and loops without a gap at the end of
// the cut. This uses a GStreamer segment seek with a rate. At the end of the
// segment it posts a segment-done message on the bus instead of ending the
// stream. Played backwards, the segment runs from its end down to its start.
// With `afresh` the pipeline is flushed and the seek is accurate.
bool video_from(Video* v, float seconds, bool afresh) {
  // How far into the cut, in seconds of the file. speed == 0 freezes at v->from.
  const double rate = v->speed == 0.f ? 1.0 : (double)v->speed;
  const double clamped = std::max(0.0, (double)seconds);
  const double at = clamped * std::fabs((double)v->speed);
  const double start = rate > 0.0 ? (double)v->from + at : (double)v->from,
               stop = rate > 0.0 ? (double)v->to : (double)v->to - at;
  if (start < 0.0 || stop < start) return false;
  return gst_element_seek(
             v->reader, rate, GST_FORMAT_TIME,
             (GstSeekFlags)((afresh
                                 ? GST_SEEK_FLAG_FLUSH | GST_SEEK_FLAG_ACCURATE
                                 : 0) |
                            GST_SEEK_FLAG_SEGMENT),
             GST_SEEK_TYPE_SET, (gint64)(start * (double)GST_SECOND),
             GST_SEEK_TYPE_SET, (gint64)(stop * (double)GST_SECOND)) != FALSE;
}

// Pad probe that records the end of the cut. The segment-done event arrives
// down the frame stream. GStreamer also posts it on the bus, but only after
// every stream of the file has ended, and when played backwards the audio
// stream never ends.
GstPadProbeReturn video_ending(GstPad*, GstPadProbeInfo* info, gpointer film) {
  if (GST_EVENT_TYPE(GST_PAD_PROBE_INFO_EVENT(info)) == GST_EVENT_SEGMENT_DONE)
    ((Video*)film)->ended = true;
  return GST_PAD_PROBE_OK;
}

// Chooses which streams of the file the reader reads. GStreamer calls this once
// per stream. Normally only the video stream is read and the audio stream is
// not. Reading the audio and dropping it made 51 decoders do the work, and an
// HEVC video that played slower than it was shot then produced no frame at all.
// So GStreamer alone, 1.28.8, with only the wanted stream taken, is used. An
// audio-only file takes its audio stream instead.
gint video_wanted(GstElement*, GstStreamCollection*, GstStream* stream,
                  gpointer film) {
  // Record that the file has audio, which is played when the project is
  // exported (see render.h).
  if (gst_stream_get_stream_type(stream) & GST_STREAM_TYPE_AUDIO)
    ((Video*)film)->sound = true;
  return (gst_stream_get_stream_type(stream) &
          (((Video*)film)->heard ? GST_STREAM_TYPE_AUDIO
                                 : GST_STREAM_TYPE_VIDEO))
             ? 1
             : 0;
}

// Links the stream that the reader found in the file to the element that
// receives the frames.
void video_found(GstElement*, GstPad* stream, gpointer film) {
  auto* v = (Video*)film;
  if (GstCaps* caps = gst_pad_get_current_caps(stream);
      caps || (caps = gst_pad_query_caps(stream, nullptr))) {
    if (const GstStructure* s = gst_caps_get_structure(caps, 0)) {
      if (const gchar* name = gst_structure_get_name(s);
          name && std::strncmp(name, "audio/", 6) == 0) {
        v->sound = true;
      }
    }
    gst_caps_unref(caps);
  }
  GstPad* to = gst_element_get_static_pad(v->into, "sink");
  if (!gst_pad_is_linked(to)) gst_pad_link(stream, to);
  gst_object_unref(to);
}

struct VideoProbe {
  bool heard = false;
  bool hasSound = false;
  bool hasAlpha = false;
  gint64 duration = 0;
};

struct VideoProbeKey {
  std::filesystem::file_time_type mtime{};
  uintmax_t size = 0;
  bool valid = false;
};

std::mutex& video_probe_lock() {
  static std::mutex lock;
  return lock;
}

std::unordered_map<std::string, std::pair<VideoProbeKey, VideoProbe>>&
video_probe_cache() {
  static std::unordered_map<std::string, std::pair<VideoProbeKey, VideoProbe>>
      cache;
  return cache;
}

VideoProbeKey video_probe_key(const char* file) {
  std::error_code wrong;
  const auto mtime = std::filesystem::last_write_time(file, wrong);
  if (wrong) return {};
  const auto size = std::filesystem::file_size(file, wrong);
  if (wrong) return {};
  return {mtime, size, true};
}

void video_ensure_gst() { ensure_gst_init(); }

// Runs GStreamer's discoverer once per (file, mtime, size) to capture both
// audio-only detection and fallback duration without re-probing repeated clips.
VideoProbe video_probe(const char* file) {
  video_ensure_gst();
  const VideoProbeKey key = video_probe_key(file);
  if (key.valid) {
    std::lock_guard<std::mutex> hold(video_probe_lock());
    const auto& cache = video_probe_cache();
    if (auto it = cache.find(file); it != cache.end() &&
                                    it->second.first.valid &&
                                    it->second.first.mtime == key.mtime &&
                                    it->second.first.size == key.size)
      return it->second.second;
  }
  VideoProbe result;
  bool discoveredOk = false;
  GstDiscoverer* looks = gst_discoverer_new(5 * GST_SECOND, nullptr);
  std::error_code absErr;
  const auto absPath = std::filesystem::absolute(file, absErr);
  const std::string pathStr =
      absErr ? std::string(file) : absPath.generic_string();
  gchar* uri = gst_filename_to_uri(pathStr.c_str(), nullptr);
  if (GstDiscovererInfo* info =
          looks && uri ? gst_discoverer_discover_uri(looks, uri, nullptr)
                       : nullptr) {
    discoveredOk =
        gst_discoverer_info_get_result(info) == GST_DISCOVERER_OK;
    GList *videoStreams = gst_discoverer_info_get_video_streams(info),
          *sounds = gst_discoverer_info_get_audio_streams(info);
    bool moving = false;
    bool hasAlpha = false;
    for (GList* p = videoStreams; p; p = p->next) {
      auto* vi = (GstDiscovererVideoInfo*)p->data;
      moving = moving || !gst_discoverer_video_info_is_image(vi);
      if (gst_discoverer_video_info_get_depth(vi) >= 32) hasAlpha = true;
      if (GstCaps* caps =
              gst_discoverer_stream_info_get_caps((GstDiscovererStreamInfo*)vi)) {
        if (gchar* str = gst_caps_to_string(caps)) {
          const std::string cs(str);
          if (cs.find("4444") != std::string::npos ||
              cs.find("depth=(int)32") != std::string::npos ||
              cs.find("ap4h") != std::string::npos ||
              cs.find("ap4x") != std::string::npos ||
              cs.find("alpha") != std::string::npos ||
              cs.find("RGBA") != std::string::npos ||
              cs.find("BGRA") != std::string::npos ||
              cs.find("ARGB") != std::string::npos ||
              cs.find("AYUV") != std::string::npos ||
              cs.find("YUVA") != std::string::npos ||
              cs.find("image/png") != std::string::npos ||
              cs.find("video/x-rle") != std::string::npos)
            hasAlpha = true;
          g_free(str);
        }
        gst_caps_unref(caps);
      }
    }
    result.heard = sounds && !moving;
    result.hasSound = sounds != nullptr;
    result.hasAlpha = hasAlpha;
    result.duration = (gint64)gst_discoverer_info_get_duration(info);
    gst_discoverer_stream_info_list_free(videoStreams);
    gst_discoverer_stream_info_list_free(sounds);
    g_object_unref(info);
  }
  g_free(uri);
  if (looks) g_object_unref(looks);
  if (key.valid && discoveredOk) {
    std::lock_guard<std::mutex> hold(video_probe_lock());
    video_probe_cache()[file] = {key, result};
  }
  return result;
}

// Returns the length of a file in nanoseconds as reported by GStreamer's
// discoverer, reusing the cached probe result.
gint64 video_discovered(const char* file) { return video_probe(file).duration; }

}  // namespace

double video_probe_duration(const char* file) {
  if (!file || !*file || !std::filesystem::is_regular_file(file)) return 0.0;
  const gint64 ns = video_discovered(file);
  if (ns <= 0) return 0.0;
  const double sec = (double)ns / (double)GST_SECOND;
  return std::isfinite(sec) && sec > 0.0 ? sec : 0.0;
}

void video_prewarm_probes(const std::vector<std::string>& files) {
  std::vector<std::string> todo;
  std::set<std::string> seen;
  for (const std::string& f : files) {
    if (f.empty() || !seen.insert(f).second) continue;
    const VideoProbeKey key = video_probe_key(f.c_str());
    if (!key.valid) continue;
    std::lock_guard<std::mutex> hold(video_probe_lock());
    const auto& cache = video_probe_cache();
    if (auto it = cache.find(f); it != cache.end() && it->second.first.valid &&
                                 it->second.first.mtime == key.mtime &&
                                 it->second.first.size == key.size)
      continue;
    todo.push_back(f);
  }
  if (todo.size() < 2) return;
  video_ensure_gst();
  const size_t workers = std::min<size_t>(4, todo.size());
  std::atomic<size_t> next{0};
  std::vector<std::future<void>> tasks;
  tasks.reserve(workers);
  for (size_t i = 0; i < workers; ++i) {
    tasks.push_back(std::async(std::launch::async, [&] {
      for (;;) {
        const size_t idx = next.fetch_add(1);
        if (idx >= todo.size()) break;
        video_probe(todo[idx].c_str());
      }
    }));
  }
  for (auto& t : tasks) t.get();
}

Video* video(Stage& s, const char* file, const mat4f& place, float high,
             float from, float to, float speed, const char* lay, bool lit,
             const std::string& wear) {
  // Another backend is in use.
  if (!s.dawn_device())
    return video_trouble = "not the WebGPU backend", nullptr;
  video_ensure_gst();
  Video* v = new Video;
  // Detect audio-only and alpha-channel video files via the cached probe.
  const VideoProbe probed = video_probe(file);
  v->heard = probed.heard;
  v->sound = probed.hasSound;
  v->hasAlpha = probed.hasAlpha;
  // Try hardware NV12 first for opaque video; use CPU RGBA path for alpha
  // video (ProRes 4444, WebM alpha, PNG/RLE MOV) or when hardware is full.
  for (int cpu = v->hasAlpha ? 1 : 0; cpu < 2; ++cpu) {
    if (v->reader)
      gst_element_set_state(v->reader, GST_STATE_NULL),
          gst_object_unref(v->reader), v->reader = nullptr;
    v->reader = gst_pipeline_new(nullptr);
    GstElement* opens = gst_element_factory_make("filesrc", nullptr);
    // Chooses the demuxers and decoders for whatever the file is.
    GstElement* reads =
        gst_element_factory_make(cpu ? "decodebin" : "decodebin3", nullptr);
    GstElement* turn = cpu && !v->heard
                           ? gst_element_factory_make("videoconvert", nullptr)
                           : nullptr;
    v->out = GST_APP_SINK(gst_element_factory_make("appsink", nullptr));
    if (!opens || !reads || !v->out || (cpu && !v->heard && !turn)) {
      if (opens) gst_object_unref(opens);
      if (reads) gst_object_unref(reads);
      if (turn) gst_object_unref(turn);
      if (v->out) gst_object_unref(v->out);
      gst_object_unref(v->reader);
      delete v;
      return video_trouble =
                 "GStreamer lacks a part (filesrc, decodebin3, decodebin, "
                 "videoconvert or appsink)",
             nullptr;
    }
    // Preserve native alpha as RGBA8 when the video stream has alpha; otherwise
    // use biplanar NV12 for zero-copy GPU sharing.
    GstCaps* wanted = gst_caps_from_string(
        v->hasAlpha ? "video/x-raw,format=RGBA" : "video/x-raw,format=NV12");
    g_object_set(opens, "location", file, nullptr);
    // Queue 8 decoded frames so hardware VideoToolbox / B-frame decoding never starves the render thread.
    g_object_set(v->out, "sync", FALSE, "max-buffers", 8, "caps", wanted,
                 nullptr);
    gst_caps_unref(wanted);
    gst_bin_add_many(GST_BIN(v->reader), opens, reads, GST_ELEMENT(v->out),
                     nullptr);
    gst_element_link(opens, reads);
    if (turn)
      gst_bin_add(GST_BIN(v->reader), turn),
          gst_element_link(turn, GST_ELEMENT(v->out));
    v->into = turn ? turn : GST_ELEMENT(v->out);
    if (v->heard) {
      // Draw the audio as a wave: audioconvert ! wavescope ! a 1280 by 720
      // frame ! videoconvert, into `out`.
      GstElement *a = gst_element_factory_make("audioconvert", nullptr),
                 *scope = gst_element_factory_make("wavescope", nullptr),
                 *size = gst_element_factory_make("capsfilter", nullptr),
                 *c = gst_element_factory_make("videoconvert", nullptr);
      if (!a || !scope || !size || !c) {
        if (a) gst_object_unref(a);
        if (scope) gst_object_unref(scope);
        if (size) gst_object_unref(size);
        if (c) gst_object_unref(c);
        gst_element_set_state(v->reader, GST_STATE_NULL);
        gst_object_unref(v->reader);
        delete v;
        return video_trouble =
                   "GStreamer lacks a part (audioconvert, wavescope, "
                   "capsfilter or videoconvert)",
               nullptr;
      }
      GstCaps* big = gst_caps_from_string(
          "video/x-raw,width=1280,height=720,framerate=30/1");
      g_object_set(size, "caps", big, nullptr), gst_caps_unref(big);
      gst_bin_add_many(GST_BIN(v->reader), a, scope, size, c, nullptr);
      gst_element_link_many(a, scope, size, c, GST_ELEMENT(v->out), nullptr);
      v->into = a;
      v->sound = true;
    }
    if (cpu)
      g_signal_connect(reads, "autoplug-select",
                       G_CALLBACK(+[](GstElement*, GstPad*, GstCaps*,
                                      GstElementFactory* part, gpointer) {
                         // Hardware decoders (vtdechw on a Mac, d3d11 / va / nv
                         // on other systems) carry "Hardware" in their klass;
                         // the CPU path wants the software ones.
                         return gst_element_factory_list_is_type(
                                    part, GST_ELEMENT_FACTORY_TYPE_HARDWARE)
                                    ? 2 /* GST_AUTOPLUG_SELECT_SKIP */
                                    : 0 /* TRY */;
                       }),
                       nullptr);
    else
      g_signal_connect(reads, "select-stream", G_CALLBACK(video_wanted), v);
    g_signal_connect(reads, "pad-added", G_CALLBACK(video_found), v);
    GstPad* in = gst_element_get_static_pad(GST_ELEMENT(v->out), "sink");
    gst_pad_add_probe(in, GST_PAD_PROBE_TYPE_EVENT_DOWNSTREAM, video_ending, v,
                      nullptr);
    gst_object_unref(in);
    gst_element_set_state(v->reader, GST_STATE_PAUSED);
    // Wait until the file is open and its first frame is there.
    if (gst_element_get_state(v->reader, nullptr, nullptr, 5 * GST_SECOND) ==
        GST_STATE_CHANGE_FAILURE)
      continue;
    gint64 length = 0;
    // An .mp3 reports no length: its parser estimates one from the frames it
    // has seen, and the appsink stopped it after the first. The discoverer is
    // used instead.
    if (!gst_element_query_duration(v->reader, GST_FORMAT_TIME, &length) ||
        length <= 0)
      length = video_discovered(file);
    auto bail = [&](const char* why) -> Video* {
      if (v->held) gst_sample_unref(v->held), v->held = nullptr;
      if (v->reader) {
        gst_element_set_state(v->reader, GST_STATE_NULL);
        gst_object_unref(v->reader);
        v->reader = nullptr;
      }
      delete v;
      video_trouble = why;
      return nullptr;
    };
    if (length <= 0)
      return bail("the file does not open as a film (no length)");
    v->from = std::max(0.f, from);
    v->to = to < 0.f
                ? (float)((double)length / (double)GST_SECOND)
                : std::min(to, (float)((double)length / (double)GST_SECOND));
    v->speed = speed;
    v->seconds = speed == 0.f ? std::max(0.001f, v->to - v->from)
                              : (v->to - v->from) / std::fabs(v->speed);
    if (v->seconds <= 0.f) return bail("the cut is empty");
    video_from(v, 0.f, true);
    gst_element_set_state(v->reader, GST_STATE_PLAYING);
    // The first frame tells how large the video is.
    if ((v->held =
             gst_app_sink_try_pull_sample(v->out, (cpu ? 5 : 2) * GST_SECOND)))
      break;
  }
  if (!v->held) {
    if (v->reader) {
      gst_element_set_state(v->reader, GST_STATE_NULL);
      gst_object_unref(v->reader);
    }
    delete v;
    return video_trouble = "no frame came within 5 seconds", nullptr;
  }
  const GstStructure* said =
      gst_caps_get_structure(gst_sample_get_caps(v->held), 0);
  if (!gst_structure_get_int(said, "width", &v->w) ||
      !gst_structure_get_int(said, "height", &v->h)) {
    gst_sample_unref(v->held);
    if (v->reader) {
      gst_element_set_state(v->reader, GST_STATE_NULL);
      gst_object_unref(v->reader);
    }
    delete v;
    return video_trouble = "the frame does not say its size", nullptr;
  }
  // Build the video's own color conversion, as GStreamer read it from the file.
  // It consists of the two luma weights (Kr, Kb) of BT.601, BT.709 or BT.2020,
  // and the positions of black, white and zero chroma in its sample values,
  // which depend on the narrow or full range.
  GstVideoInfo told;
  gdouble kr = 0.2126, kb = 0.0722;
  gint zero[GST_VIDEO_MAX_COMPONENTS] = {16, 128, 128},
       span[GST_VIDEO_MAX_COMPONENTS] = {219, 224, 224};
  if (gst_video_info_from_caps(&told, gst_sample_get_caps(v->held))) {
    gst_video_color_matrix_get_Kr_Kb(told.colorimetry.matrix, &kr, &kb);
    // The range is read from the pixel buffer itself where possible. The macOS
    // decoder delivers the narrow range whatever the file used, and the caps
    // keep naming the file's.
#ifdef __APPLE__
    CVPixelBufferRef first = video_surface(v->held);
    const GstVideoColorRange range =
        !first ? told.colorimetry.range
        : CVPixelBufferGetPixelFormatType(first) ==
                kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            ? GST_VIDEO_COLOR_RANGE_0_255
            : GST_VIDEO_COLOR_RANGE_16_235;
#else
    const GstVideoColorRange range = told.colorimetry.range;
#endif
    gst_video_color_range_offsets(range, told.finfo, zero, span);
  }
  const float kg = 1.f - (float)kr - (float)kb, red = 2.f * (1.f - (float)kr),
              blue = 2.f * (1.f - (float)kb);
  const float3 gain{255.f / (float)span[0], 255.f / (float)span[1],
                    255.f / (float)span[2]},
      base{-(float)zero[0] / (float)span[0], -(float)zero[1] / (float)span[1],
           -(float)zero[2] / (float)span[2]};
  // What the two chroma values add to red, green and blue.
  const float3 byBlue{0.f, -blue * (float)kb / kg, blue},
      byRed{red, -red * (float)kr / kg, 0.f};
  const mat4f rule(
      float4{float3{gain.x}, 0.f}, float4{gain.y * byBlue, 0.f},
      float4{gain.z * byRed, 0.f},
      float4{float3{base.x} + base.y * byBlue + base.z * byRed, 1.f});
  GstBus* bus = gst_element_get_bus(v->reader);
  // A video shot in portrait carries a tag that says which way to rotate it.
  while (GstMessage* said = gst_bus_pop_filtered(bus, GST_MESSAGE_TAG)) {
    GstTagList* tags = nullptr;
    GstVideoOrientationMethod way = GST_VIDEO_ORIENTATION_IDENTITY;
    gst_message_parse_tag(said, &tags);
    if (gst_video_orientation_from_tag(tags, &way))
      v->turned = way == GST_VIDEO_ORIENTATION_90R   ? 1
                  : way == GST_VIDEO_ORIENTATION_180 ? 2
                  : way == GST_VIDEO_ORIENTATION_90L ? 3
                                                     : 0;
    gst_tag_list_unref(tags);
    gst_message_unref(said);
  }
  // Nothing more is read from the bus. Later messages are dropped instead of
  // queued.
  gst_bus_set_flushing(bus, TRUE);
  gst_object_unref(bus);
  // Aspect ratio as shown, after the rotation.
  const float wide =
      v->turned % 2 ? (float)v->h / (float)v->w : (float)v->w / (float)v->h;
  v->sheet = new Mesh;
  for (float2 c :
       {float2{-1, -1}, float2{1, -1}, float2{1, 1}, float2{-1, 1}}) {
    v->sheet->pos.push_back({0.5f * high * wide * c.x, 0.5f * high * c.y, 0.f});
    v->sheet->nrm.push_back({0, 0, 1});
    // The point of the video at this corner: the corner rotated back the other
    // way.
    const float2 of = v->turned == 1   ? float2{-c.y, c.x}
                      : v->turned == 2 ? float2{-c.x, -c.y}
                      : v->turned == 3 ? float2{c.y, -c.x}
                                       : c;
    // The first row of a video is its top. Filament flips v for a quad itself.
    v->sheet->uv.push_back(of * 0.5f + 0.5f);
  }
  v->sheet->idx = {0, 1, 2, 0, 2, 3};
  v->look =
      add(s, v->sheet, flat_laid(lay, lit, wear).c_str(), {place}, 1, lit);
  if (!v->look) {
    gst_element_set_state(v->reader, GST_STATE_NULL);
    if (v->held) gst_sample_unref(v->held);
    gst_object_unref(v->reader);
    delete v->sheet;
    delete v;
    return video_trouble = "flat.filamat", nullptr;
  }
  // A solid's default surface color.
  if (lit) v->look->setParameter("surface", float3{0.f, 0.35f, 0.5f});
  v->look->setParameter("filmed", v->hasAlpha ? 0.f : 1.f);
  v->look->setParameter("filmRule", rule);
  v->rule = rule;
  // Until the first frame is shared, show a white that is keyed out completely,
  // so the quad is not visible.
  v->look->setParameter("picture", white_point(s), TextureSampler());
  v->look->setParameter("key", float4{1.f, 0.5f, 1.f, 9.f});
  v->look->setParameter("keySoft", float2{1.f, 1.f});
  v->heldAt = video_due(v->held);
  v->recent.push_back({v->heldAt, gst_sample_ref(v->held)});
  video_put(s, v);
  // The video advances by itself as the stage time does.
  s.playing[v] = [&s, v](double now) {
    video_at(s, v, (float)now + v->starts);
  };
  if (v->sound)
    s.sounding[v] = [v, name = std::string(file)] {
      return Stage::Sound{name, v->from, v->to, v->speed, v->starts, 0.0, -1.0};
    };
  return v;
}

void video_off(Stage& s, Video* v) {
  s.playing.erase(v);
  s.sounding.erase(v);
  take_off(s, v->sheet);
  delete v->sheet;
  v->sheet = nullptr;
  if (v->cpuLight || v->cpuColour) {
    if (v->cpuLight) stage_destroy_texture(s, v->cpuLight);
    if (v->cpuColour) stage_destroy_texture(s, v->cpuColour);
  }
  if (v->stagingPool) v->stagingPool->close();
  // Wait for GPU frames using this quad, then release Dawn/IOSurface shares
  // before releasing CVPixelBuffers and shutting down GStreamer.
  s.engine->flushAndWait();
  std::vector<Video::Planes*> release;
  release.reserve(v->seen.size());
  for (auto& [surface, planes] : v->seen) {
    bool any = planes.shared || planes.lent || planes.light || planes.colour;
#ifdef __APPLE__
    any = any || planes.ioSurface != nullptr;
#endif
    if (any) release.push_back(&planes);
  }
  video_give_back_batch(s, release);
  v->seen.clear();
#ifdef __APPLE__
  if (v->shownPixbuf) CVPixelBufferRelease(v->shownPixbuf), v->shownPixbuf = nullptr;
  if (v->prevPixbuf) CVPixelBufferRelease(v->prevPixbuf), v->prevPixbuf = nullptr;
  v->prevShown = 0;
#endif
  v->shown = 0;
  for (auto& e : v->recent)
    if (e.sample) gst_sample_unref(e.sample);
  v->recent.clear();
  gst_element_set_state(v->reader, GST_STATE_NULL);
  if (v->next) gst_sample_unref(v->next);
  if (v->held && v->held != v->on) gst_sample_unref(v->held);
  if (v->on) gst_sample_unref(v->on);
  gst_object_unref(v->reader);
  // video_give_back_batch already flushed synchronously when needed.
  s.engine->flush();
  delete v;
}

void key_own(Video* v, bool always) {
  v->own = always ? 2 : 1;
  // The first frame is not on the quad yet. The key is computed when it
  // arrives.
  if (!v->on) return;
  video_own_key(v, v->on);
  v->look->setParameter("key", v->key);
  v->look->setParameter("keySoft", v->keySoft);
}

void video_at(Stage& s, Video* v, float seconds) {
  // Freeze-frame when speed == 0: keep the decoded frame at v->from without
  // advancing the GStreamer pipeline.
  if (v->speed == 0.f) {
    video_put(s, v);
    return;
  }
  const auto clear_recent = [v] {
    for (auto& e : v->recent)
      if (e.sample) gst_sample_unref(e.sample);
    v->recent.clear();
    v->recentTrimmed = false;
  };
  const auto push_recent = [v](double at, GstSample* sample) {
    if (!sample) return;
    if (!v->recent.empty() && v->recent.back().sample == sample) {
      v->recent.back().at = at;
      return;
    }
    if (v->recent.size() >= Video::kMaxRecent) {
      if (v->recent.front().sample) gst_sample_unref(v->recent.front().sample);
      v->recent.erase(v->recent.begin());
      v->recentTrimmed = true;
    }
    v->recent.push_back({at, gst_sample_ref(sample)});
  };
  // Assigns `v->held` from a ring sample while preserving the shared-ref
  // invariant between `v->held` and `v->on`.
  const auto hold_borrowed = [v](GstSample* target, double at) {
    v->heldAt = at;
    if (v->held == target) return;
    if (v->held && v->held != v->on) gst_sample_unref(v->held);
    v->held = target == v->on ? target : gst_sample_ref(target);
  };
  // Restarts the reader at `to`. This must be called on this thread. When it
  // was tried from another thread, it dropped as many frames and the videos
  // took longer to settle.
  const auto back = [v, &clear_recent](float to) {
    float wrapped = 0.f;
    if (v->seconds > 0.f) {
      wrapped = std::fmod(to, v->seconds);
      if (wrapped < 0.f) wrapped += v->seconds;
    }
    clear_recent();
    const bool ok = video_from(v, wrapped, true);
    v->origin = to;
    v->heldAt = 0.0;
    v->ended = false;
    v->seeking = ok;
    if (v->next) {
      gst_sample_unref(v->next);
      v->next = nullptr;
    }
  };
  // Prefetch the next loop segment as soon as SEGMENT_DONE arrives on appsink,
  // before the queue drains empty, so looping wraps without starvation.
  const auto loop_again = [v] {
    if (v->seeking || !v->ended.exchange(false)) return false;
    // Pass seek parameters by value so video_off() deleting `v` cannot UAF.
    struct LoopSeek {
      double from, to, speed;
    };
    auto* req = new LoopSeek{v->from, v->to, v->speed};
    gst_element_call_async(
        v->reader,
        [](GstElement* el, gpointer data) {
          auto* r = static_cast<LoopSeek*>(data);
          const gint64 start = (gint64)(r->from * GST_SECOND);
          const gint64 stop =
              r->to > r->from ? (gint64)(r->to * GST_SECOND)
                              : GST_CLOCK_TIME_NONE;
          gst_element_seek(
              el, r->speed, GST_FORMAT_TIME,
              (GstSeekFlags)(GST_SEEK_FLAG_ACCURATE | GST_SEEK_FLAG_SEGMENT),
              GST_SEEK_TYPE_SET, start,
              stop == (gint64)GST_CLOCK_TIME_NONE ? GST_SEEK_TYPE_NONE
                                                  : GST_SEEK_TYPE_SET,
              stop);
        },
        req, [](gpointer data) { delete static_cast<LoopSeek*>(data); });
    return true;
  };
  // While a seek is in flight, only the latest requested time is kept, as
  // Pitivi keeps its next seek until ASYNC_DONE. Only seek when stepping
  // outside the cached recent window or jumping >1.5s forward.
  if (v->seeking) {
    v->want = seconds;
  } else {
    const double rel = (double)seconds - v->origin;
    const double floorAt =
        v->recentTrimmed && !v->recent.empty() ? v->recent.front().at : 0.0;
    const double ceilAt = !v->recent.empty() ? v->recent.back().at : v->heldAt;
    const bool coveredByNext = v->next && rel < v->nextAt;
    if (rel < floorAt - 1e-6 ||
        (!coveredByNext && (seconds - v->last > 1.5f || rel - ceilAt > 1.5)))
      back(seconds);
  }
  v->last = seconds;
  const double now = (double)seconds - v->origin;
  loop_again();
  // True once it is known that the held frame is the one for the current time.
  bool sure = false;
  if (!v->seeking && !v->recent.empty()) {
    const double ceilAt = v->recent.back().at;
    if (now < ceilAt - 1e-6) {
      const Video::RecentFrame* best = &v->recent.front();
      for (const auto& e : v->recent) {
        if (e.at <= now + 1e-6) best = &e;
      }
      hold_borrowed(best->sample, best->at);
      sure = true;
    } else if (v->held != v->recent.back().sample) {
      hold_borrowed(v->recent.back().sample, v->recent.back().at);
    }
  }
  if (!sure) {
    // A stage played in real time does not wait for a video. A video that is
    // not ready keeps its frame for that frame and catches up at the next. When
    // rendering frame by frame, every frame is waited for, up to half a second.
    // A seek in flight is not waited for: the held frame is shown until the
    // first frame of the seek arrives.
    const gint64 until =
        g_get_monotonic_time() + (s.by_clock || v->seeking ? 0 : 500000);
    while (true) {
      loop_again();
      if (!v->next &&
          (v->next = gst_app_sink_try_pull_sample(
               v->out, s.by_clock || v->seeking ? 0 : 2 * GST_MSECOND)))
        v->nextAt = video_due(v->next);
      // The first frame of a seek has arrived. Only re-seek for backward steps
      // or >1.5s jumps; small forward scrub steps fall through to sample pull.
      if (v->next && v->seeking) {
        if (v->held && v->held != v->on) gst_sample_unref(v->held);
        v->held = v->next;
        v->heldAt = v->nextAt;
        v->next = nullptr;
        v->seeking = false;
        push_recent(v->heldAt, v->held);
        if (v->want >= 0.f && v->want != (float)v->origin) {
          const float to = v->want;
          v->want = -1.f;
          if (to < (float)v->origin || to - (float)v->origin > 1.5f) {
            back(to);
            break;
          }
          continue;
        }
        v->want = -1.f;
        sure = true;
        break;
      }
      if (v->next) {
        if (v->nextAt > now) {
          sure = true;
          break;
        }
        // The next frame is due, so it becomes the current frame.
        if (v->held && v->held != v->on) gst_sample_unref(v->held);
        v->held = v->next;
        v->heldAt = v->nextAt;
        v->next = nullptr;
        push_recent(v->heldAt, v->held);
        continue;
      }
      if (loop_again()) continue;
      if (g_get_monotonic_time() >= until) break;
    }
  }
  video_late += !sure;
  video_put(s, v);
}

}  // namespace motolii
