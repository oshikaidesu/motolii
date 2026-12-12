#include "document/scripts/script_reads.h"

#include <math/mat4.h>
#include <math/vec2.h>
#include <math/vec4.h>

#include <cstring>
#include <tuple>
#include <algorithm>
#include <array>
#include <cctype>
#include <cmath>
#include <cstdlib>
#include <filesystem>
#include <limits>
#include <map>
#include <memory>
#include <mutex>
#include <set>
#include <string>
#include <vector>

#include "community/quickjs/script.h"
#include "community/script_runner/script_runner.h"
#include "community/vision/speech_run.h"
#include "community/vision/vision_run.h"
#include "core/layer_traits.h"
#include "document/document.h"
#include "document/edit/keys_put.h"
#include "document/edit/layer_edit.h"
#include "document/evaluate/shown.h"
#include "document/evaluate/value_at.h"
#include "document/marks.h"
#include "document/scripts/data_bind.h"
#include "document/scripts/scripts.h"
#include "media/midi_notes.h"
#include "media/sound_level.h"
#include "media/sound_lipsync.h"
#include "media/video_cv.h"
#include "media/video_frames_for_scripts.h"
#include "media/video_layer.h"
#include "shelf/shelf_folders.h"
#include <thorvg.h>

#include "stage/canvas/canvas_extrude.h"
#include "stage/canvas/canvas_sketch.h"
#include "stage/canvas/image_pixels.h"
#include "stage/canvas/path_operations.h"
#include "stage/render/gltf_model.h"
#include "stage/render/render_stage.h"

namespace motolii {

namespace math = filament::math;
using filament::math::float2;

namespace {

DocEvalHost& eval_host_storage() {
  static DocEvalHost host{};
  return host;
}

math::mat4 host_place(Doc& d, int layer, double now, int deeper = 0,
                      int copy = 0, bool member = false) {
  const auto fn = doc_eval_host().place;
  return fn ? fn(d, layer, now, deeper, copy, member) : math::mat4{};
}

std::vector<int> host_layers(Doc& d) {
  const auto fn = doc_eval_host().layers;
  return fn ? fn(d) : doc_laid(d);
}

constexpr double kRadToDeg = 180.0 / 3.14159265358979323846;

// A video file read on the CPU for scripts, and the frame of it last asked for.
struct Film {
  bool tried = false, open = false;
  FilmRead read;
  ImagePixels now;
  long held = -2;  // which frame of `read` is in `now`
};

// Normalizes effect / parameter labels for case- and punctuation-insensitive
// lookup (matches script_parameters.cpp's snake_name).
std::string norm_key(const std::string& s) {
  std::string out;
  out.reserve(s.size());
  for (unsigned char c : s) {
    if (std::isalnum(c))
      out.push_back((char)std::tolower(c));
    else if (out.empty() || out.back() != '_')
      out.push_back('_');
  }
  while (!out.empty() && out.back() == '_') out.pop_back();
  return out;
}

// Gives the second of its file that a video/audio layer plays at `t`.
bool audio_second(Doc& d, int layer, double t, double* second) {
  if (!core::is_audio_kind(doc_word(d, layer, "kind"))) return false;
  double vol = 0.0;
  return doc_audio_sample_time(d, layer, t, second, &vol) && vol > 0.0;
}

// Returns the video file second (prefers live stage playback state, falls back
// to unified audio/clip clock when off-stage or not yet matched).
bool file_second(Doc& d, int layer, double t, double* second) {
  if (doc_word(d, layer, "kind") != "video") return false;
  const auto shown = d.on_stage.shown.find(layer);
  const Video* v =
      shown == d.on_stage.shown.end() ? nullptr : shown->second.video;
  if (v && v->seconds > 0.f) {
    const double since = doc_element_now(d, layer, t) -
                         doc_number(d, layer, "start", 0, 0),
                 in = std::fmod(std::max(0.0, since), (double)v->seconds) *
                      std::fabs((double)v->speed);
    *second = v->speed > 0.f ? (double)v->from + in : (double)v->to - in;
    return true;
  }
  return doc_audio_sample_time(d, layer, t, second);
}

// Extracts a shape or text layer's vector path at time `t` (with optional
// split-letter `copy >= 0`) via the shared `doc_path_deform` + `canvas_path_at`
// geometry path used by rendering and physics.
bool layer_path_at(Doc& d, int layer, double t, int copy,
                   std::vector<tvg::PathCommand>& outCmds,
                   std::vector<tvg::Point>& outPts, double* pathW,
                   double* pathH, double* sheetH) {
  const auto found = d.on_stage.shown.find(layer);
  if (found == d.on_stage.shown.end() || !found->second.drawn) return false;
  const Canvas2D* b = found->second.drawn;
  const auto deform_fn = doc_eval_host().path_deform;
  const PathDeform deform =
      deform_fn ? deform_fn(d, layer, t, nullptr) : PathDeform{};
  return canvas_path_at(b, deform, copy, outCmds, outPts, pathW, pathH, sheetH);
}

// Rasterizes a shape or text layer's vector path on CPU with ThorVG SwCanvas
// so sampleImage() works on shapes and text in addition to images and videos.
std::shared_ptr<const ImagePixels> vector_layer_pixels(Doc& d, int layer,
                                                       double t) {
  std::vector<tvg::PathCommand> cmds;
  std::vector<tvg::Point> pts;
  double pathW = 0, pathH = 0, sheetH = 0;
  if (!layer_path_at(d, layer, t, -1, cmds, pts, &pathW, &pathH, &sheetH) ||
      pathW <= 0.0 || pathH <= 0.0)
    return nullptr;
  const uint32_t cmdsCnt = (uint32_t)cmds.size(), ptsCnt = (uint32_t)pts.size();
  const std::string fill = doc_word(d, layer, "fill");
  const long hex = fill.size() == 6 ? std::strtol(fill.c_str(), nullptr, 16)
                                    : 0xffffff;
  const uint8_t r = (uint8_t)((hex >> 16) & 255);
  const uint8_t g = (uint8_t)((hex >> 8) & 255);
  const uint8_t b = (uint8_t)(hex & 255);
  const uint32_t mid = ptsCnt / 2;
  const uint64_t key =
      (uint64_t)reinterpret_cast<uintptr_t>(&d) ^ ((uint64_t)layer << 32) ^
      ((uint64_t)ptsCnt << 16) ^ ((uint64_t)cmdsCnt << 8) ^
      (uint64_t)(hex & 0xffffff) ^
      (ptsCnt ? ((uint64_t)std::llround(pts[0].x * 100.0) * 1315423911ull ^
                 (uint64_t)std::llround(pts[0].y * 100.0) * 2654435761ull ^
                 (uint64_t)std::llround(pts[mid].x * 100.0) * 97531ull ^
                 (uint64_t)std::llround(pts[mid].y * 100.0) * 31337ull)
              : 0ull);
  static std::mutex lock;
  static std::map<int, std::pair<uint64_t, std::shared_ptr<const ImagePixels>>>
      cache;
  {
    std::lock_guard<std::mutex> hold(lock);
    if (const auto it = cache.find(layer);
        it != cache.end() && it->second.first == key)
      return it->second.second;
  }
  const int bw = std::clamp((int)std::round(pathW), 1, 512);
  const int bh = std::clamp((int)std::round(pathH), 1, 512);
  const float scale =
      std::min((float)bw / (float)pathW, (float)bh / (float)pathH);
  static std::once_flag tvgOnce;
  std::call_once(tvgOnce, [] { tvg::Initializer::init(0); });
  tvg::Shape* sh = tvg::Shape::gen();
  sh->appendPath(cmds.data(), cmdsCnt, pts.data(), ptsCnt);
  sh->fill(r, g, b, 255);
  sh->scale(scale);
  std::vector<uint32_t> pix((size_t)bw * (size_t)bh, 0);
  tvg::SwCanvas* cv = tvg::SwCanvas::gen();
  const bool added =
      cv->target(pix.data(), (uint32_t)bw, (uint32_t)bw, (uint32_t)bh,
                 tvg::ColorSpace::ABGR8888S) == tvg::Result::Success &&
      cv->add(sh) == tvg::Result::Success;
  if (!added) tvg::Paint::rel(sh);
  const bool ok = added && cv->draw(true) == tvg::Result::Success &&
                  cv->sync() == tvg::Result::Success;
  delete cv;
  if (!ok) return nullptr;
  auto img = std::make_shared<ImagePixels>();
  img->w = (int)std::max(1.0, std::round(pathW));
  img->h = (int)std::max(1.0, std::round(pathH));
  img->bufW = bw;
  img->bufH = bh;
  img->rgba.resize(pix.size() * 4);
  std::memcpy(img->rgba.data(), pix.data(), img->rgba.size());
  {
    std::lock_guard<std::mutex> hold(lock);
    cache[layer] = {key, img};
  }
  return img;
}

// Rasterizes a 2D p5.js sketch layer at time `t` on CPU so script queries
// (sampleImage, traceContours, motionFlow, track) work on live sketches.
std::shared_ptr<const ImagePixels> sketch_layer_pixels(
    Doc& d, int layer, const std::string& file, double t) {
  static thread_local std::set<int> active;
  if (!active.insert(layer).second) return nullptr;
  struct Guard {
    int id;
    ~Guard() { active.erase(id); }
  } guard{layer};

  Canvas2D* drawn = nullptr;
  Script* run = nullptr;
  const double layerFps = doc_number(d, layer, "frame_rate", 0, 0);
  const double fps = std::max(
      1.0, layerFps > 0.0 ? layerFps : doc_number(d, 0, "frame_rate", 0, 60.0));
  double seconds = 600.0, frames = seconds * fps;
  bool live = false;
  uint64_t stamp = 0;
  if (const auto found = d.on_stage.shown.find(layer);
      found != d.on_stage.shown.end() && found->second.drawn &&
      found->second.drawn->sketch && found->second.drawn->sketchRun &&
      found->second.drawn->seconds > 0.f && found->second.drawn->frames > 0.f) {
    drawn = found->second.drawn;
    run = drawn->sketchRun.get();
    seconds = drawn->seconds;
    frames = drawn->frames;
    live = drawn->sketchLive;
    stamp = drawn->sketchLiveStamp;
  } else if (file.size() >= 3 && file.compare(file.size() - 3, 3, ".js") == 0) {
    DocSketch& sk = doc_scripts_kept(d).sketches[file];
    if (!sk.ready) {
      auto made = std::make_shared<Script>(
          file, (doc_engine("third_party/js/p5") / "p5.min.js").generic_string(),
          "");
      if (made->flat()) {
        doc_script_reads(d, *made);
        sk.ready = std::move(made);
      }
    }
    if (!sk.ready || !sk.ready->flat()) return nullptr;
    run = sk.ready.get();
    live = run->asks();
  } else {
    return nullptr;
  }

  const double start = doc_number(d, layer, "start", 0, 0);
  const double since = t - start;
  if (since < 0.0) return nullptr;
  const double ownSec =
      std::fmod(std::max(0.0, doc_own_time(d, layer, t, since)), seconds);
  const int at = (int)(std::min((float)(ownSec / seconds * frames),
                                (float)frames - 1.f) +
                       1e-3f);

  using Key = std::tuple<uintptr_t, int, uint64_t>;
  const Key key{reinterpret_cast<uintptr_t>(run), at, live ? stamp : 0ull};
  static std::mutex lock;
  static std::map<Key, std::shared_ptr<const ImagePixels>> cache;
  {
    std::lock_guard<std::mutex> hold(lock);
    if (const auto it = cache.find(key); it != cache.end()) return it->second;
  }

  std::vector<double> paints;
  if (drawn) {
    const double prevNow = drawn->sketchNow;
    drawn->sketchNow = t;
    paints = drawn->sketch(at, -1);
    drawn->sketchNow = prevNow;
  } else {
    paints = live ? run->paints_live(at, t) : run->paints(at, -1);
  }
  auto img = sketch_rasterize(drawn, run, paints, 512);
  if (!img) return nullptr;
  {
    std::lock_guard<std::mutex> hold(lock);
    if (cache.size() > 32) cache.clear();
    cache[key] = img;
  }
  return img;
}

// Returns the picture layer `layer` shows at second `t` as pixels, or null when
// it has none to read (images, sketches, videos, and vector shapes/text).
const ImagePixels* layer_pixels(Doc& d, int layer, double t,
                                std::shared_ptr<const ImagePixels>& keeps) {
  const std::string kind = doc_word(d, layer, "kind");
  const std::string file = doc_word(d, layer, "file");
  if (kind == "image") {
    if (auto pic = image_pixels(file)) return (keeps = std::move(pic)).get();
    return (keeps = sketch_layer_pixels(d, layer, file, t)).get();
  }
  if (kind == "shape" || kind == "text")
    return (keeps = vector_layer_pixels(d, layer, t)).get();
  double second = 0;
  if (!file_second(d, layer, t, &second)) return nullptr;
  static std::mutex filmsLock;
  static auto& films = *new std::map<std::string, Film>;
  std::lock_guard<std::mutex> hold(filmsLock);
  if (films.size() > 16 && !films.count(file)) films.clear();
  Film& f = films[file];
  if (!f.tried) f.tried = true, f.open = f.read.open(file, 0);
  if (!f.open || !f.read.at(second)) return nullptr;
  if (f.held != f.read.frame)
    f.now.w = f.read.w, f.now.h = f.read.h, f.now.rgba = f.read.last,
    f.held = f.read.frame;
  auto snap = std::make_shared<ImagePixels>(f.now);
  keeps = snap;
  return snap.get();
}

// Pixel dimensions of `layer` for fromWorld/toWorld: image/video dimensions
// when available, else composition-pixel dimensions from doc_half.
bool layer_pixel_size(Doc& d, int layer, double t, float2* half, double* w,
                      double* h) {
  if (!doc_eval_half(d, layer, half) || half->x <= 0.f || half->y <= 0.f)
    return false;
  // Fast-path: a shown p5.js sketch already knows its logical canvas pixel
  // dimensions without re-entering draw() or rasterizing a frame.
  if (const auto found = d.on_stage.shown.find(layer);
      found != d.on_stage.shown.end() && found->second.drawn &&
      found->second.drawn->sketchRun) {
    const int sw = found->second.drawn->sketchRun->width();
    const int sh = found->second.drawn->sketchRun->height();
    if (sw > 0 && sh > 0) {
      *w = sw;
      *h = sh;
      return true;
    }
  }
  std::shared_ptr<const ImagePixels> keeps;
  if (const ImagePixels* picture = layer_pixels(d, layer, t, keeps)) {
    *w = picture->w, *h = picture->h;
    return *w > 0 && *h > 0;
  }
  const double px = doc_eval_stage_pixel(d, layer, t);
  if (px <= 1e-9) return false;
  *w = 2.0 * (double)half->x / px;
  *h = 2.0 * (double)half->y / px;
  return *w > 0 && *h > 0;
}

std::vector<int> ordered_layers(Doc& d) {
  std::vector<int> list = doc_laid(d);
  return list.empty() ? host_layers(d) : list;
}

// Reads raw spectrum (dB) or waveform (-1..1) from one layer, or mixes all
// active audible video/sound layers when `layer <= 0`.
std::vector<float> read_sound_raw(Doc& d, int layer, bool spectrum, double t) {
  const auto one_layer = [&](int id) -> std::vector<float> {
    double second = 0;
    if (!audio_second(d, id, t, &second)) return {};
    const std::string file = doc_word(d, id, "file");
    if (file.empty()) return {};
    return sound_raw(sound_of(file, true), spectrum, second);
  };
  if (layer > 0) return one_layer(layer);
  std::vector<float> mix;
  for (const int id : ordered_layers(d)) {
    if (doc_number(d, id, "volume", t, 1) <= 0.0) continue;
    const std::vector<float> cur = one_layer(id);
    if (cur.empty()) continue;
    if (mix.empty()) {
      mix = cur;
    } else {
      for (size_t i = 0; i < mix.size() && i < cur.size(); ++i)
        mix[i] = spectrum ? std::max(mix[i], cur[i])
                          : std::clamp(mix[i] + cur[i], -1.f, 1.f);
    }
  }
  return mix;
}

// Cached MIDI events per file for channel-filtered reads.
const std::vector<MidiEvent>& cached_midi_events(const std::string& file) {
  static std::mutex mu;
  static auto& cache = *new std::map<std::string, std::vector<MidiEvent>>;
  std::lock_guard<std::mutex> lock(mu);
  auto it = cache.find(file);
  if (it == cache.end())
    it = cache.emplace(file, midi_events(file.c_str())).first;
  return it->second;
}

double cached_midi_bpm(const std::string& file) {
  static std::mutex mu;
  static auto& cache = *new std::map<std::string, double>;
  std::lock_guard<std::mutex> lock(mu);
  auto it = cache.find(file);
  if (it == cache.end()) it = cache.emplace(file, midi_bpm(file.c_str())).first;
  return it->second;
}

bool is_digits(const std::string& s) {
  return !s.empty() && std::all_of(s.begin(), s.end(), [](unsigned char c) {
    return std::isdigit(c) != 0;
  });
}

}  // namespace

void doc_set_eval_host(const DocEvalHost& host) { eval_host_storage() = host; }
const DocEvalHost& doc_eval_host() { return eval_host_storage(); }

void doc_script_reads(Doc& d, Script& run) {
  // The script runs on this thread inside the call that holds the project, so
  // reading is safe; the lock is taken as well, as the render callback does.
  // Cycle detection for cross-layer reads: breaks true dependency cycles while
  // allowing legitimate non-cyclic chains deeper than 4 hops.
  run.reads([&d](int layer, const std::string& name, double at,
                 double otherwise, int copy) {
    using ReadKey = std::tuple<int, std::string, int>;
    static thread_local std::set<ReadKey> active;
    if (layer < 0 || name.empty() || active.size() >= 32) return std::nan("");
    ReadKey key{layer, name, copy};
    if (!active.insert(key).second) return std::nan("");
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    struct Guard {
      std::set<ReadKey>& s;
      ReadKey k;
      ~Guard() { s.erase(k); }
    } guard{active, std::move(key)};
    // Live Jolt Physics telemetry (vx, vy, vz, speed, omega, impact,
    // contact_x, contact_y) and post-physics pose for rigid-body layers/copies.
    if (layer > 0) {
      const bool isPhysStat =
          name == "vx" || name == "vy" || name == "vz" || name == "speed" ||
          name == "omega" || name == "impact" || name == "contact_x" ||
          name == "contact_y";
      const bool isPose = name == "x" || name == "y" || name == "z" ||
                          name == "rotate" || name == "rotate_x" ||
                          name == "rotate_y";
      if (isPhysStat || (isPose && !d.solver.bodies.walking)) {
        const auto bt_fn = doc_eval_host().body_telemetry;
        const DocEvalBodyTelemetry tb =
            bt_fn ? bt_fn(d, layer, copy >= 0 ? copy : 0, at)
                  : DocEvalBodyTelemetry{};
        if (tb.valid) {
          if (name == "x") return tb.x;
          if (name == "y") return tb.y;
          if (name == "z") return tb.z;
          if (name == "rotate") return tb.rotate;
          if (name == "rotate_x") return tb.rotate_x;
          if (name == "rotate_y") return tb.rotate_y;
          if (name == "vx") return tb.vx;
          if (name == "vy") return tb.vy;
          if (name == "vz") return tb.vz;
          if (name == "speed")
            return std::sqrt(tb.vx * tb.vx + tb.vy * tb.vy + tb.vz * tb.vz);
          if (name == "omega") return tb.omega;
          if (name == "impact") return tb.impact;
          if (name == "contact_x") return tb.contact_x;
          if (name == "contact_y") return tb.contact_y;
        } else if (isPhysStat) {
          return otherwise;
        }
      }
    }
    const DocEvalHost& eval = doc_eval_host();
    for (size_t ri = 0; ri < eval.relate_name_count; ++ri) {
      const char* known = eval.relate_names[ri];
      if (name != known) continue;
      if (copy >= 0 && name.size() == 1 && name[0] >= 'x') {
        const double lx =
            eval.letter_middle ? eval.letter_middle(d, layer, copy) : 0.0;
        const double ly =
            eval.line_middle ? eval.line_middle(d, layer, copy) : 0.0;
        return (host_place(d, layer, at, 1, copy, true) *
                math::double4{lx, ly, 0, 1})[name[0] - 'x'];
      }
      return eval.literal ? eval.literal(d, layer, known, at, otherwise)
                          : doc_number(d, layer, known, at, otherwise);
    }
    return doc_number(d, layer, name.c_str(), at, otherwise);
  });
  run.reads_keys(
      [&d](int layer, const std::string& name) -> std::vector<double> {
        if (layer < 0 || name.empty()) return {};
        std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
        return doc_keys_of(d, layer, name.c_str()).at;
      },
      [&d](const std::string& name) {
        std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
        for (const int layer : host_layers(d))
          if (doc_word(d, layer, "name") == name) return layer;
        return 0;
      });
  run.reads_pictures(
      [&d](int layer, double x, double y, double rx, double ry, bool,
           double t) -> std::array<double, 4> {
        std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
        std::shared_ptr<const ImagePixels> keeps;
        const ImagePixels* picture = layer_pixels(d, layer, t, keeps);
        if (!picture) return {0, 0, 0, 0};
        return image_sample(*picture, x, y, rx, ry);
      },
      [&d](int layer, double x, double y, double z,
           double t) -> std::array<double, 2> {
        std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
        float2 half{0.f};
        double w = 0, h = 0;
        if (!layer_pixel_size(d, layer, t, &half, &w, &h))
          return {std::nan(""), std::nan("")};
        // The layer's own box runs from -half to +half, y up. Its pixels run
        // from the upper left, [0, 0] the centre of the first.
        const math::double4 in =
            inverse(host_place(d, layer, t, 1)) * math::double4{x, y, z, 1};
        return {(in.x / (double)half.x + 1.0) * 0.5 * w - 0.5,
                (1.0 - in.y / (double)half.y) * 0.5 * h - 0.5};
      });
  // Sound of a single video/sound layer (`layer > 0`) or the mixed stage audio
  // (`layer <= 0`).
  run.reads_sound([&d](int layer, bool spectrum, double t) {
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    return read_sound_raw(d, layer, spectrum, t);
  });

  Script::HostReads host;
  host.word = [&d](int layer, const std::string& name) -> std::string {
    if (layer < 0 || name.empty()) return "";
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    return doc_word(d, layer, name.c_str());
  };
  host.bounds = [&d](int layer, double t) -> std::array<double, 8> {
    constexpr double kNaN = std::numeric_limits<double>::quiet_NaN();
    if (layer <= 0) return {kNaN, kNaN, kNaN, kNaN, kNaN, kNaN, kNaN, kNaN};
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    float2 half{0.f};
    const bool has_half = doc_eval_half(d, layer, &half);
    const double px = doc_eval_stage_pixel(d, layer, t);
    double frame[8] = {};
    const auto frame_fn = doc_eval_host().frame;
    if (d.stage && d.stage->camera && frame_fn &&
        frame_fn(d, layer, t, frame)) {
      return {frame[0], frame[1], frame[2], frame[3],
              frame[4], half.x,   half.y,   px};
    }
    if (!has_half || px <= 1e-9)
      return {kNaN, kNaN, kNaN, kNaN, kNaN, kNaN, kNaN, kNaN};
    const double size = doc_number(d, layer, "size", t, 1),
                 sx = std::fabs(doc_number(d, layer, "scale_x", t, 1)),
                 sy = std::fabs(doc_number(d, layer, "scale_y", t, 1)),
                 W = doc_comp_wide(d), H = doc_comp_high(d);
    const double cx = W * 0.5 + doc_number(d, layer, "x", t, 0) / px,
                 cy = H * 0.5 - doc_number(d, layer, "y", t, 0) / px,
                 w = 2.0 * (double)half.x * size * sx / px,
                 h = 2.0 * (double)half.y * size * sy / px,
                 rot = -doc_number(d, layer, "rotate", t, 0);
    return {cx, cy, w, h, rot, half.x, half.y, px};
  };
  host.to_world = [&d](int layer, double x, double y, double z,
                       double t) -> std::array<double, 3> {
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    float2 half{0.f};
    double w = 0, h = 0;
    if (!layer_pixel_size(d, layer, t, &half, &w, &h))
      return {std::nan(""), std::nan(""), std::nan("")};
    const double px = doc_eval_stage_pixel(d, layer, t);
    const math::double4 local{((x + 0.5) / w * 2.0 - 1.0) * (double)half.x,
                              (1.0 - (y + 0.5) / h * 2.0) * (double)half.y,
                              z * px, 1.0};
    const math::double4 world = host_place(d, layer, t, 1) * local;
    return {world.x, world.y, world.z};
  };
  host.to_screen = [&d](double x, double y, double z,
                        double) -> std::array<double, 2> {
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    const auto seen_fn = doc_eval_host().seen;
    if (!d.stage || !d.stage->camera || !seen_fn)
      return {std::nan(""), std::nan("")};
    const math::double2 p = seen_fn(d, math::double3{x, y, z});
    return {p.x, p.y};
  };
  host.layers = [&d]() {
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    return ordered_layers(d);
  };
  host.children = [&d](int parent) {
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    std::vector<int> out;
    for (const int id : ordered_layers(d))
      if ((int)doc_number(d, id, "parent", 0, 0) == parent) out.push_back(id);
    return out;
  };
  host.camera = [&d](double t) -> std::array<double, 12> {
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    const DocEvalHost& eval = doc_eval_host();
    int cam = 0;
    for (const int id : ordered_layers(d)) {
      if (doc_word(d, id, "kind") != "camera") continue;
      const double start = doc_number(d, id, "start", 0, 0),
                   lasts = doc_number(d, id, "duration", 0,
                                      core::kDefaultLayerDuration);
      const bool vis = eval.visible ? eval.visible(d, id, 0.0)
                                    : doc_number(d, id, "visible", 0.0, 1.0) > 0.5;
      if (core::range_contains_sec(core::make_finite_range(start, lasts), t) &&
          vis)
        cam = id;
    }
    const DocEvalViewCamera v = eval.view_camera ? eval.view_camera(d, cam, t)
                                                 : DocEvalViewCamera{};
    return {v.eye.x,  v.eye.y,           v.eye.z, v.look.x,
            v.look.y, v.look.z,          v.up.x,  v.up.y,
            v.up.z,   v.fov * kRadToDeg, v.far,   (double)cam};
  };
  // AudioLink-compatible 4-band split (Bass, Low-Mid, High-Mid, Treble) + Energy,
  // delegated to the single shared `sound_audio_bands` DSP SSOT.
  host.audio_bands = [&d](int layer, double t) -> std::array<double, 5> {
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    std::array<double, 5> out{0.0, 0.0, 0.0, 0.0, 0.0};
    const auto accum = [&](int id) {
      if (!core::is_audio_kind(doc_word(d, id, "kind"))) return;
      double sec = 0.0, vol = 0.0;
      if (!doc_audio_sample_time(d, id, t, &sec, &vol) || vol <= 0.0) return;
      const std::string file = doc_word(d, id, "file");
      const SoundRead* read = file.empty() ? nullptr : sound_of(file);
      if (!read) return;
      const SoundAudioBands b = sound_audio_bands(read, sec);
      out[0] = std::max(out[0], std::clamp((double)b.bass * vol, 0.0, 1.0));
      out[1] = std::max(out[1], std::clamp((double)b.low_mid * vol, 0.0, 1.0));
      out[2] = std::max(out[2], std::clamp((double)b.high_mid * vol, 0.0, 1.0));
      out[3] = std::max(out[3], std::clamp((double)b.treble * vol, 0.0, 1.0));
      out[4] = std::max(out[4], std::clamp((double)b.energy * vol, 0.0, 1.0));
    };
    if (layer > 0) {
      accum(layer);
    } else {
      for (int id : host_layers(d)) accum(id);
    }
    return out;
  };
  host.audio_channel = [&d](int layer, int channel,
                            double t) -> std::vector<float> {
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    std::vector<int> targets;
    if (layer > 0)
      targets.push_back(layer);
    else
      for (int id : host_layers(d)) {
        const std::string k = doc_word(d, id, "kind");
        if (k == "video" || k == "sound") targets.push_back(id);
      }
    std::vector<float> mix((size_t)sound_size, 0.f);
    bool any = false;
    for (int id : targets) {
      double sec = 0;
      if (!audio_second(d, id, t, &sec)) continue;
      const std::string file = doc_word(d, id, "file");
      if (file.empty()) continue;
      if (const SoundRead* r = sound_of(file, true)) {
        std::vector<float> one((size_t)sound_size);
        sound_wave_channel(r, channel, sec, one.data(), sound_size);
        for (size_t i = 0; i < mix.size(); ++i) mix[i] += one[i];
        any = true;
      }
    }
    return any ? mix : std::vector<float>{};
  };
  const auto resolve_midi_file = [&d](int current_layer,
                                      const std::string& source) {
    const auto layer_mid = [&](int id) -> std::string {
      if (id <= 0) return {};
      for (const char* prop : {"script", "file"}) {
        const std::string p = doc_word(d, id, prop);
        if (std::filesystem::path(p).extension() == ".mid") return p;
      }
      return {};
    };
    std::string file;
    if (source.empty()) {
      file = layer_mid(current_layer);
      if (file.empty()) {
        for (const int id : host_layers(d)) {
          file = layer_mid(id);
          if (!file.empty()) break;
        }
      }
    } else if (is_digits(source)) {
      file = layer_mid(std::atoi(source.c_str()));
    } else {
      for (const int id : host_layers(d)) {
        if (doc_word(d, id, "name") == source) {
          file = layer_mid(id);
          break;
        }
      }
      if (file.empty()) file = source;
    }
    if (std::filesystem::path(file).extension() != ".mid") return std::string{};
    return file;
  };
  host.midi_state = [&d, resolve_midi_file](int current_layer,
                                            const std::string& source,
                                            int channel,
                                            double t) -> Script::HostReads::MidiState {
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    Script::HostReads::MidiState st;
    const std::string file = resolve_midi_file(current_layer, source);
    if (file.empty()) return st;
    const auto& evs = cached_midi_events(file);
    std::map<std::pair<int, int>, double> active;
    for (const auto& ev : evs) {
      if (ev.at > t) break;
      if (channel >= 0 && ev.channel != channel) continue;
      if (ev.type == 0) {
        const auto key = std::make_pair(ev.channel, ev.pitch);
        if (ev.on)
          active[key] = std::clamp((double)ev.velocity / 127.0, 0.0, 1.0);
        else
          active.erase(key);
      } else if (ev.type == 1) {
        st.cc[ev.pitch] = std::clamp((double)ev.velocity / 127.0, 0.0, 1.0);
      } else if (ev.type == 2) {
        st.bend = std::clamp(((double)ev.velocity - 8192.0) / 8192.0, -1.0, 1.0);
      }
    }
    for (const auto& [kp, vel] : active) st.notes.push_back({kp.second, vel});
    return st;
  };
  host.midi = [&d, resolve_midi_file](int current_layer,
                                      const std::string& source, int channel,
                                      double t) -> std::array<double, 4> {
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    const std::string file = resolve_midi_file(current_layer, source);
    if (file.empty()) return {0, 0, 0, 120};
    const double bpm = cached_midi_bpm(file);
    if (channel < 0) {
      const auto& notes = midi_of(file);
      const MidiNote* active = nullptr;
      for (const auto& note : notes) {
        if (note.on > t) break;
        if (t < note.off) active = &note;
      }
      if (!active) return {0, 0, 0, bpm};
      return {std::clamp((double)active->velocity / 127.0, 0.0, 1.0),
              (double)active->pitch, 1.0, bpm};
    }
    // Channel-filtered lookup using cached events.
    const auto& evs = cached_midi_events(file);
    int active_pitch = -1, active_vel = 0;
    for (const auto& ev : evs) {
      if (ev.at > t) break;
      if (ev.type != 0 || ev.channel != channel) continue;
      if (ev.on) {
        active_pitch = ev.pitch, active_vel = ev.velocity;
      } else if (ev.pitch == active_pitch) {
        active_pitch = -1, active_vel = 0;
      }
    }
    if (active_pitch < 0) return {0, 0, 0, bpm};
    return {std::clamp((double)active_vel / 127.0, 0.0, 1.0),
            (double)active_pitch, 1.0, bpm};
  };
  host.effect_param = [&d](int layer, const std::string& effect,
                           const std::string& param, double t) -> double {
    if (layer < 0 || effect.empty() || param.empty()) return std::nan("");
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    const std::string want_fx = norm_key(effect), want_p = norm_key(param);
    const auto match_script = [&](const std::string& entry, bool is_fx,
                                  double* out) -> bool {
      const std::string file = fx_entry_path(entry);
      if (file.empty()) return false;
      const std::string stem =
          norm_key(std::filesystem::path(file).stem().generic_string());
      const bool fx_exact = stem == want_fx;
      const bool fx_partial =
          !fx_exact && (stem.find(want_fx) != std::string::npos ||
                        want_fx.find(stem) != std::string::npos);
      if (!fx_exact && !fx_partial) return false;
      DocScript* sc = doc_script_of(d, file, false);
      if (!sc) return false;
      const DocEvalHost& eval = doc_eval_host();
      const std::string inst =
          (is_fx && eval.fx_values_id) ? eval.fx_values_id(d, entry) : "";
      for (size_t i = 0; i < sc->parameters.size(); ++i) {
        const ScriptParameter& p = sc->parameters[i];
        if (p.name == param || p.label == param || norm_key(p.name) == want_p ||
            norm_key(p.label) == want_p) {
          const std::string prop =
              inst.empty() ? sc->names[i]
                           : doc_screen_parameter(file, p.name, inst);
          *out = doc_number(d, layer, prop.c_str(), t, p.usual);
          return true;
        }
      }
      return false;
    };
    double found = std::nan("");
    if (const auto fx_entries_fn = doc_eval_host().fx_entries)
      for (const std::string& entry : fx_entries_fn(d, layer, false))
        if (match_script(entry, true, &found)) return found;
    if (const std::string sc = doc_word(d, layer, "script"); !sc.empty())
      if (match_script(sc, false, &found)) return found;
    // Direct fallback to js_<effect>_<param> or js_<param> if keyed manually.
    for (const std::string& candidate :
         {"js_" + want_fx + "_" + want_p, "js_" + want_fx, "js_" + want_p}) {
      if (!doc_keys_of(d, layer, candidate.c_str()).at.empty())
        return doc_number(d, layer, candidate.c_str(), t, std::nan(""));
    }
    return std::nan("");
  };
  host.vision_detect = [&d](int layer, const std::string& task,
                            double t) -> Script::HostReads::DetectResult {
    Script::HostReads::DetectResult out;
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    std::shared_ptr<const ImagePixels> keeps;
    const ImagePixels* pic = layer_pixels(d, layer, t, keeps);
    if (!pic || pic->w <= 0 || pic->h <= 0 || pic->rgba.empty()) return out;
    out.width = pic->w, out.height = pic->h;
    using CacheKey =
        std::tuple<uintptr_t, uint64_t, int, long long, std::string, int, int>;
    static std::mutex cacheLock;
    static std::map<CacheKey, Script::HostReads::DetectResult> cache;
    const CacheKey key{reinterpret_cast<uintptr_t>(&d), d.core.revision(),
                       layer, std::llround(t * 60.0), task, pic->w, pic->h};
    {
      std::lock_guard<std::mutex> guard(cacheLock);
      if (const auto it = cache.find(key); it != cache.end()) return it->second;
    }
    VisionDetections raw;
    std::string why;
    if (vision_detect(task, pic->rgba.data(), pic->w, pic->h, raw, why)) {
      for (const VisionPoint& p : raw.points)
        out.points.push_back({p.x, p.y, p.confidence, p.name});
      for (const VisionBox& b : raw.boxes)
        out.boxes.push_back({b.x, b.y, b.w, b.h, b.confidence, b.text});
    }
    {
      std::lock_guard<std::mutex> guard(cacheLock);
      if (cache.size() > 128) cache.clear();
      cache[key] = out;
    }
    return out;
  };
  host.path_sample = [&d](int layer, int count, double offset, double t,
                          int copy) -> std::vector<std::array<double, 4>> {
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    std::vector<tvg::PathCommand> cmds;
    std::vector<tvg::Point> pts;
    double pathW = 0, pathH = 0, sheetH = 0;
    if (!layer_path_at(d, layer, t, copy, cmds, pts, &pathW, &pathH, &sheetH))
      return {};
    const int n = std::clamp(count, 1, 4096);
    std::vector<float> raw;
    sk_along(cmds.data(), (uint32_t)cmds.size(), pts.data(),
             (uint32_t)pts.size(), n, (float)offset, raw);
    const math::mat4 place =
        copy >= 0 ? host_place(d, layer, t, 1, copy, true)
                  : host_place(d, layer, t, 1);
    std::vector<std::array<double, 4>> out;
    out.reserve(raw.size() / 3);
    for (size_t i = 0; i + 2 < raw.size(); i += 3) {
      const math::double4 w =
          place * math::double4{(raw[i] - 0.5 * pathW) / pathH * sheetH,
                                (0.5 * pathH - raw[i + 1]) / pathH * sheetH,
                                0.0, 1.0};
      const math::double3 dir =
          place.upperLeft() *
          math::double3{std::cos((double)raw[i + 2]),
                        -std::sin((double)raw[i + 2]), 0.0};
      out.push_back({w.x, w.y, w.z, std::atan2(dir.y, dir.x)});
    }
    return out;
  };
  host.path_distance = [&d](int layer, double x, double y, double t,
                            int copy) -> std::array<double, 2> {
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    std::vector<tvg::PathCommand> cmds;
    std::vector<tvg::Point> pts;
    double pathW = 0, pathH = 0, sheetH = 0;
    if (!layer_path_at(d, layer, t, copy, cmds, pts, &pathW, &pathH, &sheetH))
      return {std::nan(""), 0.0};
    const math::mat4 place =
        copy >= 0 ? host_place(d, layer, t, 1, copy, true)
                  : host_place(d, layer, t, 1);
    const math::double4 on = inverse(place) * math::double4{x, y, 0.0, 1.0};
    float far = 0.f;
    const bool inside =
        sk_inside(cmds.data(), (uint32_t)cmds.size(), pts.data(),
                  (uint32_t)pts.size(),
                  (float)(on.x / sheetH * pathH + 0.5 * pathW),
                  (float)(0.5 * pathH - on.y / sheetH * pathH), &far);
    const double scale =
        std::sqrt(length(place[0].xyz) * length(place[1].xyz));
    const double dist = (double)far / pathH * sheetH * scale;
    return {inside ? -dist : dist, inside ? 1.0 : 0.0};
  };
  host.gltf_nodes = [&d](int layer) -> std::vector<std::string> {
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    const auto it = d.on_stage.shown.find(layer);
    if (it == d.on_stage.shown.end() || !it->second.solid) return {};
    return solid_nodes(it->second.solid);
  };
  host.cv_track = [&d](int layer, double t,
                       double refTime) -> std::array<double, 6> {
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    std::shared_ptr<const ImagePixels> k1, k2;
    const ImagePixels* ref = layer_pixels(d, layer, refTime, k1);
    if (!ref || ref->rgba.empty()) return {0, 0, 1, 0, 0, 0};
    std::vector<uint8_t> refCopy = ref->rgba;
    const int rw = ref->bufW > 0 ? ref->bufW : ref->w;
    const int rh = ref->bufH > 0 ? ref->bufH : ref->h;
    const ImagePixels* cur = layer_pixels(d, layer, t, k2);
    if (!cur || cur->rgba.empty()) return {0, 0, 1, 0, 0, 0};
    const int cw = cur->bufW > 0 ? cur->bufW : cur->w;
    const int ch = cur->bufH > 0 ? cur->bufH : cur->h;
    if (rw != cw || rh != ch) return {0, 0, 1, 0, 0, 0};
    const CvTrackResult r =
        cv_track_frames(refCopy.data(), cur->rgba.data(), cw, ch);
    return {r.dx, r.dy, r.scale, r.rotation, r.confidence, (double)r.matches};
  };
  host.cv_trace = [&d](int layer, double threshold, double epsilon,
                       double t) -> Script::HostReads::TraceResult {
    Script::HostReads::TraceResult out;
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    std::shared_ptr<const ImagePixels> keeps;
    const ImagePixels* pic = layer_pixels(d, layer, t, keeps);
    if (!pic || pic->rgba.empty()) return out;
    const int pw = pic->bufW > 0 ? pic->bufW : pic->w;
    const int ph = pic->bufH > 0 ? pic->bufH : pic->h;
    using Key =
        std::tuple<uintptr_t, uint64_t, int, long long, int, int, int, int>;
    static std::mutex lock;
    static std::map<Key, Script::HostReads::TraceResult> cache;
    const Key key{reinterpret_cast<uintptr_t>(&d),
                  d.core.revision(),
                  layer,
                  std::llround(t * 60.0),
                  (int)std::lround(threshold * 1000.0),
                  (int)std::lround(epsilon * 10000.0),
                  pw,
                  ph};
    {
      std::lock_guard<std::mutex> guard(lock);
      if (const auto it = cache.find(key); it != cache.end()) return it->second;
    }
    const CvContoursResult r =
        cv_trace_contours(pic->rgba.data(), pw, ph, threshold, epsilon);
    out.contours = r.contours;
    out.svgPath = r.svgPath;
    {
      std::lock_guard<std::mutex> guard(lock);
      if (cache.size() > 64) cache.clear();
      cache[key] = out;
    }
    return out;
  };
  host.cv_flow = [&d](int layer, int cols, int rows,
                      double t) -> std::vector<std::pair<double, double>> {
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    const double fps = doc_number(d, 0, "frame_rate", 0, 60.0);
    const double dt = 1.0 / std::max(1.0, fps);
    using Key = std::tuple<uintptr_t, uint64_t, int, long long, int, int>;
    static std::mutex lock;
    static std::map<Key, std::vector<std::pair<double, double>>> cache;
    const Key key{reinterpret_cast<uintptr_t>(&d), d.core.revision(), layer,
                  std::llround(t * std::max(1.0, fps)), cols, rows};
    {
      std::lock_guard<std::mutex> guard(lock);
      if (const auto it = cache.find(key); it != cache.end()) return it->second;
    }
    std::shared_ptr<const ImagePixels> k1, k2;
    const ImagePixels* prev = layer_pixels(d, layer, std::max(0.0, t - dt), k1);
    if (!prev || prev->rgba.empty()) return {};
    std::vector<uint8_t> prevCopy = prev->rgba;
    const int pw = prev->bufW > 0 ? prev->bufW : prev->w;
    const int ph = prev->bufH > 0 ? prev->bufH : prev->h;
    const ImagePixels* cur = layer_pixels(d, layer, t, k2);
    if (!cur || cur->rgba.empty()) return {};
    const int cw = cur->bufW > 0 ? cur->bufW : cur->w;
    const int ch = cur->bufH > 0 ? cur->bufH : cur->h;
    if (pw != cw || ph != ch) return {};
    auto vecs =
        cv_motion_flow(prevCopy.data(), cur->rgba.data(), cw, ch, cols, rows)
            .vectors;
    {
      std::lock_guard<std::mutex> guard(lock);
      if (cache.size() > 64) cache.clear();
      cache[key] = vecs;
    }
    return vecs;
  };
  host.speech_transcribe =
      [&d](int layer, const std::string& locale)
      -> std::vector<Script::HostReads::SpeechWord> {
    std::string file;
    double start = 0.0, begin = 0.0, speed = 1.0, lasts = 0.0;
    {
      std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
      if (layer > 0) {
        file = doc_word(d, layer, "file");
        start = doc_number(d, layer, "start", 0, 0);
        begin = doc_number(d, layer, "begin", 0, 0);
        speed = doc_number(d, layer, "speed", doc_stage_now(d), 1);
        lasts = doc_lasts(d, layer);
      }
    }
    if (file.empty()) return {};
    std::vector<SpeechWord> raw;
    std::string why;
    if (!speech_transcribe_file(file, locale, raw, why)) return {};
    const double absSpeed = std::fabs(speed) > 1e-6 ? std::fabs(speed) : 1.0;
    std::vector<Script::HostReads::SpeechWord> out;
    out.reserve(raw.size());
    for (const auto& w : raw) {
      if (speed < 0.0) {
        out.push_back({w.text, start + lasts - (w.end - begin) / absSpeed,
                       start + lasts - (w.start - begin) / absSpeed,
                       w.confidence});
      } else {
        out.push_back({w.text, start + (w.start - begin) / absSpeed,
                       start + (w.end - begin) / absSpeed, w.confidence});
      }
    }
    return out;
  };
  host.lip_sync = [&d](int layer, double t) -> std::array<double, 7> {
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    const auto eval_one = [&](int id) -> LipSyncState {
      double sec = 0.0;
      if (!audio_second(d, id, t, &sec)) return {};
      const std::string file = doc_word(d, id, "file");
      if (file.empty()) return {};
      return sound_lipsync(sound_of(file, true), sec);
    };
    LipSyncState best;
    if (layer > 0) {
      best = eval_one(layer);
    } else {
      for (const int id : ordered_layers(d)) {
        if (doc_number(d, id, "volume", t, 1) <= 0.0) continue;
        const LipSyncState cur = eval_one(id);
        if (cur.energy > best.energy) best = cur;
      }
    }
    return {best.open, best.a, best.i, best.u, best.e, best.o, best.energy};
  };
  host.data_json = [&d](int layer, const std::string& file, int rowOverride,
                        double t) -> std::string {
    std::string target = file;
    int row = rowOverride;
    {
      std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
      if (target.empty()) target = doc_word(d, layer, "data_file");
      if (target.empty() && layer > 0) target = doc_word(d, 0, "data_file");
      if (row < 0)
        row = (int)std::lround(doc_number(d, layer, "data_row", t, 0.0));
    }
    return data_bind_json(target, row);
  };
  run.reads_host(std::move(host));
}

bool doc_eval_half(Doc& d, int layer, float2* half) {
  const auto fn = doc_eval_host().half;
  return fn && fn(d, layer, half, nullptr);
}

double doc_eval_stage_pixel(Doc& d, int layer, double at) {
  const auto fn = doc_eval_host().stage_pixel;
  return fn ? fn(d, layer, at) : 2.0 / std::max(1.0, doc_comp_high(d));
}

double doc_vision_metric(Doc& d, int target, const std::string& metric,
                         double at) {
  if (target <= 0 || metric.empty()) return 0.0;
  const double fps = std::max(1.0, doc_number(d, 0, "frame_rate", 0, 60.0));
  const long long frame = std::llround(at * fps);
  const uint64_t rev = d.core.revision();
  if (metric.rfind("track_", 0) == 0) {
    // Cache full CvTrackResult once per frame so reading track_dx/dy/scale/rot
    // runs optical flow once instead of 4x.
    using TrackKey = std::tuple<uintptr_t, uint64_t, int, long long>;
    static std::mutex trackLock;
    static std::map<TrackKey, CvTrackResult> trackCache;
    const TrackKey tkey{reinterpret_cast<uintptr_t>(&d), rev, target, frame};
    CvTrackResult tr{};
    bool hit = false;
    {
      std::lock_guard<std::mutex> guard(trackLock);
      if (const auto it = trackCache.find(tkey); it != trackCache.end()) {
        tr = it->second;
        hit = true;
      }
    }
    if (!hit) {
      std::shared_ptr<const ImagePixels> curKeep, refKeep;
      const ImagePixels* cur = layer_pixels(d, target, at, curKeep);
      if (!cur || cur->rgba.empty()) return 0.0;
      const double start = doc_number(d, target, "start", 0, 0.0);
      const ImagePixels* ref = layer_pixels(d, target, start, refKeep);
      if (!ref || ref->rgba.empty()) return 0.0;
      const int cw = cur->bufW > 0 ? cur->bufW : cur->w;
      const int ch = cur->bufH > 0 ? cur->bufH : cur->h;
      const int rw = ref->bufW > 0 ? ref->bufW : ref->w;
      const int rh = ref->bufH > 0 ? ref->bufH : ref->h;
      if (rw != cw || rh != ch) return 0.0;
      tr = cv_track_frames(ref->rgba.data(), cur->rgba.data(), cw, ch);
      std::lock_guard<std::mutex> guard(trackLock);
      if (trackCache.size() > 128) trackCache.clear();
      trackCache[tkey] = tr;
    }
    if (metric == "track_dx") return tr.dx;
    if (metric == "track_dy") return tr.dy;
    if (metric == "track_scale") return tr.scale;
    if (metric == "track_rot") return tr.rotation;
    return 0.0;
  }

  using Key = std::tuple<uintptr_t, uint64_t, int, std::string, long long>;
  static std::mutex lock;
  static std::map<Key, double> cache;
  const Key key{reinterpret_cast<uintptr_t>(&d), rev, target, metric, frame};
  {
    std::lock_guard<std::mutex> guard(lock);
    if (const auto it = cache.find(key); it != cache.end()) return it->second;
  }
  std::shared_ptr<const ImagePixels> curKeep;
  const ImagePixels* cur = layer_pixels(d, target, at, curKeep);
  // Never cache frame-read misses (e.g. footage not yet decoded/matched).
  if (!cur || cur->rgba.empty()) return 0.0;
  const int cw = cur->bufW > 0 ? cur->bufW : cur->w;
  const int ch = cur->bufH > 0 ? cur->bufH : cur->h;
  const std::string task =
      metric.rfind("hand_", 0) == 0       ? "hand"
      : metric.rfind("saliency_", 0) == 0 ? "saliency"
                                          : "face";
  double val = 0.0;
  VisionDetections det;
  std::string why;
  if (vision_detect(task, cur->rgba.data(), cw, ch, det, why)) {
    if (!det.boxes.empty()) {
      const auto& b = det.boxes.front();
      if (metric == "face_x" || metric == "saliency_x")
        val = b.x + b.w * 0.5;
      else if (metric == "face_y" || metric == "saliency_y")
        val = b.y + b.h * 0.5;
      else if (metric == "face_w")
        val = b.w;
    } else if (!det.points.empty()) {
      const auto& pt = det.points.front();
      if (metric == "hand_x" || metric == "face_x") val = pt.x;
      else if (metric == "hand_y" || metric == "face_y") val = pt.y;
    }
  }
  {
    std::lock_guard<std::mutex> guard(lock);
    if (cache.size() > 256) cache.clear();
    cache[key] = val;
  }
  return val;
}

int doc_track_bake(Doc& d, int source_layer, const std::string& mode,
                   double from_sec, double to_sec) {
  if (source_layer <= 0 || doc_word(d, source_layer, "kind").empty())
    return d.error = "select a footage layer to track", 0;
  const std::string m = mode.empty() ? "planar" : mode;
  double start = doc_number(d, source_layer, "start", 0, 0.0);
  double dur = doc_lasts(d, source_layer);
  if (to_sec <= from_sec) {
    if (!doc_group_active_span(d, source_layer, start, dur))
      return d.error = "footage layer is hidden or trimmed out", 0;
  }
  const double lo = (to_sec > from_sec) ? std::max(0.0, from_sec) : start;
  const double hi = (to_sec > from_sec) ? to_sec : (start + dur);
  if (hi <= lo) return d.error = "empty tracking range", 0;
  const double fps =
      std::clamp(doc_number(d, 0, "frame_rate", 0, 60.0), 1.0, 120.0);
  const double dt = 1.0 / fps;
  const int maxSteps = 18000;
  const int rawSteps = (int)std::ceil((hi - lo) / dt) + 1;
  const int steps = std::clamp(rawSteps, 2, maxSteps);
  const double compW = std::max(1.0, doc_comp_wide(d));
  const double compH = std::max(1.0, doc_comp_high(d));

  std::vector<double> ts, xs, ys, zs, rots, sxs, sys;
  ts.reserve((size_t)steps);
  std::shared_ptr<const ImagePixels> refKeep;
  std::vector<uint8_t> refRgba;
  int refW = 0, refH = 0;
  if (m == "planar") {
    const ImagePixels* ref = layer_pixels(d, source_layer, lo, refKeep);
    if (ref && !ref->rgba.empty()) {
      refW = ref->bufW > 0 ? ref->bufW : ref->w;
      refH = ref->bufH > 0 ? ref->bufH : ref->h;
      refRgba = ref->rgba;
    }
  }
  const auto layer_half = [&](int cw, int ch) -> float2 {
    float2 half{0.f, 0.f};
    if (doc_eval_half(d, source_layer, &half) && half.x > 0.f && half.y > 0.f)
      return half;
    const double aspect = ch > 0 ? (double)cw / (double)ch : (compW / compH);
    return float2{(float)aspect, 1.0f};
  };
  for (int i = 0; i < steps; ++i) {
    const double t =
        steps > 1 ? lo + (hi - lo) * ((double)i / (double)(steps - 1)) : lo;
    std::shared_ptr<const ImagePixels> curKeep;
    const ImagePixels* cur = layer_pixels(d, source_layer, t, curKeep);
    if (!cur || cur->rgba.empty()) continue;
    const int cw = cur->bufW > 0 ? cur->bufW : cur->w;
    const int ch = cur->bufH > 0 ? cur->bufH : cur->h;
    const float2 half = layer_half(cw, ch);
    const math::mat4 place = host_place(d, source_layer, t, 1);
    if (m == "planar") {
      if (refRgba.empty() || cw != refW || ch != refH) continue;
      const CvTrackResult tr =
          cv_track_frames(refRgba.data(), cur->rgba.data(), cw, ch);
      const math::double4 w =
          place * math::double4{(tr.dx / std::max(1, cw)) * 2.0 * half.x,
                                (-tr.dy / std::max(1, ch)) * 2.0 * half.y, 0.0,
                                1.0};
      const double layerTurn =
          std::atan2(place[0].y, place[0].x) * 180.0 / 3.14159265358979323846;
      ts.push_back(t);
      xs.push_back(w.x);
      ys.push_back(w.y);
      zs.push_back(w.z);
      rots.push_back(layerTurn - tr.rotation);
      const double sc = std::clamp(tr.scale, 0.05, 20.0);
      sxs.push_back(sc);
      sys.push_back(sc);
    } else {
      VisionDetections det;
      std::string why;
      if (!vision_detect(m, cur->rgba.data(), cw, ch, det, why)) continue;
      double nx = 0.5, ny = 0.5;
      bool found = false;
      if (!det.boxes.empty()) {
        nx = det.boxes.front().x + det.boxes.front().w * 0.5;
        ny = det.boxes.front().y + det.boxes.front().h * 0.5;
        found = true;
      } else if (!det.points.empty()) {
        nx = det.points.front().x;
        ny = det.points.front().y;
        found = true;
      }
      if (!found) continue;
      const math::double4 w =
          place * math::double4{(nx - 0.5) * 2.0 * half.x,
                                (0.5 - ny) * 2.0 * half.y, 0.0, 1.0};
      ts.push_back(t);
      xs.push_back(w.x);
      ys.push_back(w.y);
      zs.push_back(w.z);
      rots.push_back(0.0);
      sxs.push_back(1.0);
      sys.push_back(1.0);
    }
  }
  if (ts.empty()) return d.error = "no trackable frames in range", 0;

  doc_act(d);
  const int nullLayer = doc_add(d, "shape", "null");
  if (!nullLayer) return d.act.ok = false, doc_acted(d), 0;
  doc_say(d, nullLayer, "name", ("Track: " + m).c_str());
  doc_set(d, nullLayer, "start", lo);
  doc_set(d, nullLayer, "duration", std::max(dt, hi - lo));
  bool anyZ = false;
  for (double z : zs)
    if (std::fabs(z) > 1e-6) anyZ = true;
  for (size_t i = 0; i < ts.size(); ++i) {
    doc_key(d, nullLayer, "x", ts[i], xs[i]);
    doc_key(d, nullLayer, "y", ts[i], ys[i]);
    if (anyZ) doc_key(d, nullLayer, "z", ts[i], zs[i]);
    if (m == "planar") {
      doc_key(d, nullLayer, "rotate", ts[i], rots[i]);
      doc_key(d, nullLayer, "scale_x", ts[i], sxs[i]);
      doc_key(d, nullLayer, "scale_y", ts[i], sys[i]);
    }
  }
  return doc_acted(d) ? nullLayer : 0;
}

}  // namespace motolii
