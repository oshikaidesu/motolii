// Native host callbacks for QuickJS/expression reads, CV/vision metrics, and track baking.
#include "document/scripts/script_reads.h"

#include <math/mat4.h>
#include <math/vec2.h>
#include <math/vec4.h>
#include <thorvg.h>

#include <algorithm>
#include <array>
#include <cctype>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <limits>
#include <map>
#include <memory>
#include <mutex>
#include <set>
#include <string>
#include <tuple>
#include <vector>

#include "shelf/fx_entry.h"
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
#include "media/midi/midi_notes.h"
#include "media/audio/sound_level.h"
#include "media/audio/sound_lipsync.h"
#include "media/video/video_cv.h"
#include "media/video/video_frames_for_scripts.h"
#include "media/video/video_layer.h"
#include "shelf/shelf_folders.h"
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

constexpr double kRadToDeg = 180.0 / 3.14159265358979323846;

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

std::vector<int> ordered_layers(Doc& d) {
  std::vector<int> list = doc_laid(d);
  return list.empty() ? host_layers(d) : list;
}

template <typename Set, typename Key>
struct ScopeErase {
  Set& set;
  Key key;
  ~ScopeErase() { set.erase(key); }
};

template <typename Key, typename Val, size_t MaxEntries>
struct BoundedCache {
  std::mutex mu;
  std::map<Key, Val> entries;

  bool get(const Key& k, Val& out) {
    std::lock_guard<std::mutex> hold(mu);
    if (const auto it = entries.find(k); it != entries.end())
      return out = it->second, true;
    return false;
  }
  void put(const Key& k, const Val& v) {
    std::lock_guard<std::mutex> hold(mu);
    if (entries.size() > MaxEntries) entries.clear();
    entries[k] = v;
  }
};

struct Film {
  bool tried = false, open = false;
  FilmRead read;
  ImagePixels now;
  long held = -2;
};

int pix_w(const ImagePixels& p) { return p.bufW > 0 ? p.bufW : p.w; }
int pix_h(const ImagePixels& p) { return p.bufH > 0 ? p.bufH : p.h; }

// Normalizes labels for case/punctuation-insensitive lookup (matches script_parameters.cpp).
std::string norm_key(const std::string& s) {
  std::string out;
  out.reserve(s.size());
  for (unsigned char c : s) {
    if (std::isalnum(c)) out.push_back((char)std::tolower(c));
    else if (out.empty() || out.back() != '_') out.push_back('_');
  }
  while (!out.empty() && out.back() == '_') out.pop_back();
  return out;
}

bool audio_second(Doc& d, int layer, double t, double* second) {
  if (!core::is_audio_kind(doc_word(d, layer, "kind"))) return false;
  double vol = 0.0;
  return doc_audio_sample_time(d, layer, t, second, &vol) && vol > 0.0;
}

const SoundRead* audio_sound_at(Doc& d, int id, double t, double& sec,
                                bool raw = true) {
  if (!audio_second(d, id, t, &sec)) return nullptr;
  const std::string file = doc_word(d, id, "file");
  return file.empty() ? nullptr : sound_of(file, raw);
}

bool file_second(Doc& d, int layer, double t, double* second) {
  if (doc_word(d, layer, "kind") != "video") return false;
  const auto shown = d.on_stage.shown.find(layer);
  const Video* v = shown == d.on_stage.shown.end() ? nullptr : shown->second.video;
  if (v && v->seconds > 0.f) {
    const double since = doc_element_now(d, layer, t) - doc_number(d, layer, "start", 0, 0);
    const double in = std::fmod(std::max(0.0, since), (double)v->seconds) *
                      std::fabs((double)v->speed);
    *second = v->speed > 0.f ? (double)v->from + in : (double)v->to - in;
    return true;
  }
  return doc_audio_sample_time(d, layer, t, second);
}

struct LayerPath {
  std::vector<tvg::PathCommand> cmds;
  std::vector<tvg::Point> pts;
  double pathW = 0, pathH = 0, sheetH = 0;
  math::mat4 place;
};

bool layer_path_at(Doc& d, int layer, double t, int copy, LayerPath& out,
                   bool withPlace = false) {
  const auto found = d.on_stage.shown.find(layer);
  if (found == d.on_stage.shown.end() || !found->second.drawn) return false;
  const auto deform_fn = doc_eval_host().path_deform;
  const PathDeform deform = deform_fn ? deform_fn(d, layer, t, nullptr) : PathDeform{};
  if (!canvas_path_at(found->second.drawn, deform, copy, out.cmds, out.pts,
                      &out.pathW, &out.pathH, &out.sheetH))
    return false;
  if (withPlace)
    out.place = copy >= 0 ? host_place(d, layer, t, 1, copy, true)
                          : host_place(d, layer, t, 1);
  return true;
}

// Rasterizes a shape/text layer path on CPU with ThorVG so sampleImage/CV work on vectors.
std::shared_ptr<const ImagePixels> vector_layer_pixels(Doc& d, int layer, double t) {
  LayerPath lp;
  if (!layer_path_at(d, layer, t, -1, lp) || lp.pathW <= 0.0 || lp.pathH <= 0.0)
    return nullptr;
  const uint32_t cmdsCnt = (uint32_t)lp.cmds.size(), ptsCnt = (uint32_t)lp.pts.size();
  const std::string fill = doc_word(d, layer, "fill");
  const long hex = fill.size() == 6 ? std::strtol(fill.c_str(), nullptr, 16) : 0xffffff;
  const uint32_t mid = ptsCnt / 2;
  const uint64_t key =
      (uint64_t)reinterpret_cast<uintptr_t>(&d) ^ ((uint64_t)layer << 32) ^
      ((uint64_t)ptsCnt << 16) ^ ((uint64_t)cmdsCnt << 8) ^ (uint64_t)(hex & 0xffffff) ^
      (ptsCnt ? ((uint64_t)std::llround(lp.pts[0].x * 100.0) * 1315423911ull ^
                 (uint64_t)std::llround(lp.pts[0].y * 100.0) * 2654435761ull ^
                 (uint64_t)std::llround(lp.pts[mid].x * 100.0) * 97531ull ^
                 (uint64_t)std::llround(lp.pts[mid].y * 100.0) * 31337ull)
              : 0ull);
  static std::mutex lock;
  static std::map<int, std::pair<uint64_t, std::shared_ptr<const ImagePixels>>> cache;
  {
    std::lock_guard<std::mutex> hold(lock);
    if (const auto it = cache.find(layer); it != cache.end() && it->second.first == key)
      return it->second.second;
  }
  const int bw = std::clamp((int)std::round(lp.pathW), 1, 512);
  const int bh = std::clamp((int)std::round(lp.pathH), 1, 512);
  static std::once_flag tvgOnce;
  std::call_once(tvgOnce, [] { tvg::Initializer::init(0); });
  tvg::Shape* sh = tvg::Shape::gen();
  sh->appendPath(lp.cmds.data(), cmdsCnt, lp.pts.data(), ptsCnt);
  sh->fill((uint8_t)((hex >> 16) & 255), (uint8_t)((hex >> 8) & 255), (uint8_t)(hex & 255), 255);
  sh->scale(std::min((float)bw / (float)lp.pathW, (float)bh / (float)lp.pathH));
  std::vector<uint32_t> pix((size_t)bw * (size_t)bh, 0);
  tvg::SwCanvas* cv = tvg::SwCanvas::gen();
  const bool added = cv->target(pix.data(), (uint32_t)bw, (uint32_t)bw, (uint32_t)bh,
                                tvg::ColorSpace::ABGR8888S) == tvg::Result::Success &&
                     cv->add(sh) == tvg::Result::Success;
  if (!added) tvg::Paint::rel(sh);
  const bool ok = added && cv->draw(true) == tvg::Result::Success &&
                  cv->sync() == tvg::Result::Success;
  delete cv;
  if (!ok) return nullptr;
  auto img = std::make_shared<ImagePixels>();
  img->w = (int)std::max(1.0, std::round(lp.pathW));
  img->h = (int)std::max(1.0, std::round(lp.pathH));
  img->bufW = bw, img->bufH = bh;
  img->rgba.resize(pix.size() * 4);
  std::memcpy(img->rgba.data(), pix.data(), img->rgba.size());
  std::lock_guard<std::mutex> hold(lock);
  return cache[layer] = {key, img}, img;
}

// Rasterizes a 2D p5.js sketch layer on CPU so script queries work on live sketches.
std::shared_ptr<const ImagePixels> sketch_layer_pixels(Doc& d, int layer,
                                                       const std::string& file,
                                                       double t) {
  static thread_local std::set<int> active;
  if (!active.insert(layer).second) return nullptr;
  ScopeErase guard{active, layer};

  Canvas2D* drawn = nullptr;
  Script* run = nullptr;
  const double layerFps = doc_number(d, layer, "frame_rate", 0, 0);
  const double fps =
      std::max(1.0, layerFps > 0.0 ? layerFps : doc_number(d, 0, "frame_rate", 0, 60.0));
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
          file, (doc_engine("third_party/js/p5") / "p5.min.js").generic_string(), "");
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

  const double since = t - doc_number(d, layer, "start", 0, 0);
  if (since < 0.0) return nullptr;
  const double ownSec = std::fmod(std::max(0.0, doc_own_time(d, layer, t, since)), seconds);
  const int at = (int)(std::min((float)(ownSec / seconds * frames), (float)frames - 1.f) + 1e-3f);

  using Key = std::tuple<uintptr_t, int, uint64_t>;
  static BoundedCache<Key, std::shared_ptr<const ImagePixels>, 32> cache;
  const Key key{reinterpret_cast<uintptr_t>(run), at, live ? stamp : 0ull};
  std::shared_ptr<const ImagePixels> hit;
  if (cache.get(key, hit)) return hit;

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
  if (img) cache.put(key, img);
  return img;
}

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
    f.now.w = f.read.w, f.now.h = f.read.h, f.now.rgba = f.read.last, f.held = f.read.frame;
  keeps = std::make_shared<ImagePixels>(f.now);
  return keeps.get();
}

struct FramePair {
  std::vector<uint8_t> a;
  std::shared_ptr<const ImagePixels> keepB;
  const ImagePixels* b = nullptr;
  int w = 0, h = 0;
};

bool fetch_frame_pair(Doc& d, int layer, double tA, double tB, FramePair& out) {
  std::shared_ptr<const ImagePixels> keepA;
  const ImagePixels* pixA = layer_pixels(d, layer, tA, keepA);
  if (!pixA || pixA->rgba.empty()) return false;
  const int aw = pix_w(*pixA), ah = pix_h(*pixA);
  out.a = pixA->rgba;
  out.b = layer_pixels(d, layer, tB, out.keepB);
  if (!out.b || out.b->rgba.empty()) return false;
  out.w = pix_w(*out.b);
  out.h = pix_h(*out.b);
  return aw == out.w && ah == out.h;
}

bool layer_pixel_size(Doc& d, int layer, double t, float2* half, double* w,
                      double* h) {
  if (!doc_eval_half(d, layer, half) || half->x <= 0.f || half->y <= 0.f) return false;
  // Fast-path: a shown p5.js sketch knows its logical canvas size without rasterizing.
  if (const auto found = d.on_stage.shown.find(layer);
      found != d.on_stage.shown.end() && found->second.drawn &&
      found->second.drawn->sketchRun) {
    const int sw = found->second.drawn->sketchRun->width();
    const int sh = found->second.drawn->sketchRun->height();
    if (sw > 0 && sh > 0) return *w = sw, *h = sh, true;
  }
  std::shared_ptr<const ImagePixels> keeps;
  if (const ImagePixels* picture = layer_pixels(d, layer, t, keeps))
    return *w = picture->w, *h = picture->h, *w > 0 && *h > 0;
  const double px = doc_eval_stage_pixel(d, layer, t);
  if (px <= 1e-9) return false;
  *w = 2.0 * (double)half->x / px;
  *h = 2.0 * (double)half->y / px;
  return *w > 0 && *h > 0;
}

std::vector<float> read_sound_raw(Doc& d, int layer, bool spectrum, double t) {
  const auto one_layer = [&](int id) -> std::vector<float> {
    double sec = 0;
    const SoundRead* r = audio_sound_at(d, id, t, sec);
    return r ? sound_raw(r, spectrum, sec) : std::vector<float>{};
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

template <typename Val, typename Fn>
const Val& cached_file_value(const std::string& file, Fn compute) {
  static std::mutex mu;
  static auto& cache = *new std::map<std::string, Val>;
  std::lock_guard<std::mutex> lock(mu);
  auto it = cache.find(file);
  if (it == cache.end()) it = cache.emplace(file, compute(file.c_str())).first;
  return it->second;
}

const std::vector<MidiEvent>& cached_midi_events(const std::string& file) {
  return cached_file_value<std::vector<MidiEvent>>(file, midi_events);
}

double cached_midi_bpm(const std::string& file) {
  return cached_file_value<double>(file, midi_bpm);
}

bool is_digits(const std::string& s) {
  return !s.empty() && std::all_of(s.begin(), s.end(),
                                   [](unsigned char c) { return std::isdigit(c) != 0; });
}

bool lookup_body_telemetry(Doc& d, int layer, const std::string& name, double at,
                           double otherwise, int copy, double& out) {
  struct Field {
    const char* name;
    double DocEvalBodyTelemetry::* member;
    bool isPose;
  };
  static constexpr Field kFields[] = {
      {"x", &DocEvalBodyTelemetry::x, true},          {"y", &DocEvalBodyTelemetry::y, true},
      {"z", &DocEvalBodyTelemetry::z, true},          {"rotate", &DocEvalBodyTelemetry::rotate, true},
      {"rotate_x", &DocEvalBodyTelemetry::rotate_x, true},
      {"rotate_y", &DocEvalBodyTelemetry::rotate_y, true},
      {"vx", &DocEvalBodyTelemetry::vx, false},       {"vy", &DocEvalBodyTelemetry::vy, false},
      {"vz", &DocEvalBodyTelemetry::vz, false},       {"omega", &DocEvalBodyTelemetry::omega, false},
      {"impact", &DocEvalBodyTelemetry::impact, false},
      {"contact_x", &DocEvalBodyTelemetry::contact_x, false},
      {"contact_y", &DocEvalBodyTelemetry::contact_y, false},
  };
  const bool isSpeed = name == "speed";
  const Field* matched = nullptr;
  if (!isSpeed) {
    for (const auto& f : kFields) {
      if (name == f.name) {
        matched = &f;
        break;
      }
    }
    if (!matched) return false;
  }
  const bool isPhysStat = isSpeed || !matched->isPose;
  if (!isPhysStat && d.solver.bodies.walking) return false;
  const auto bt_fn = doc_eval_host().body_telemetry;
  const DocEvalBodyTelemetry tb =
      bt_fn ? bt_fn(d, layer, copy >= 0 ? copy : 0, at) : DocEvalBodyTelemetry{};
  if (tb.valid) {
    out = isSpeed ? std::sqrt(tb.vx * tb.vx + tb.vy * tb.vy + tb.vz * tb.vz)
                  : tb.*(matched->member);
    return true;
  }
  if (isPhysStat) return out = otherwise, true;
  return false;
}

bool detection_primary_xy(const VisionDetections& det, double& nx, double& ny) {
  if (!det.boxes.empty()) {
    nx = det.boxes.front().x + det.boxes.front().w * 0.5;
    ny = det.boxes.front().y + det.boxes.front().h * 0.5;
    return true;
  }
  if (!det.points.empty()) {
    nx = det.points.front().x;
    ny = det.points.front().y;
    return true;
  }
  return false;
}

}  // namespace

void doc_set_eval_host(const DocEvalHost& host) { eval_host_storage() = host; }
const DocEvalHost& doc_eval_host() { return eval_host_storage(); }

void doc_script_reads(Doc& d, Script& run) {
  using Lock = std::lock_guard<std::recursive_timed_mutex>;
  // Cycle detection breaks true cross-layer cycles while allowing non-cyclic chains > 4 hops.
  run.reads([&d](int layer, const std::string& name, double at,
                 double otherwise, int copy) {
    using ReadKey = std::tuple<int, std::string, int>;
    static thread_local std::set<ReadKey> active;
    if (layer < 0 || name.empty() || active.size() >= 32) return std::nan("");
    ReadKey key{layer, name, copy};
    if (!active.insert(key).second) return std::nan("");
    Lock hold(d.lock);
    ScopeErase guard{active, std::move(key)};
    if (double physVal = 0.0;
        layer > 0 && lookup_body_telemetry(d, layer, name, at, otherwise, copy, physVal))
      return physVal;
    const DocEvalHost& eval = doc_eval_host();
    for (size_t ri = 0; ri < eval.relate_name_count; ++ri) {
      const char* known = eval.relate_names[ri];
      if (name != known) continue;
      if (copy >= 0 && name.size() == 1 && name[0] >= 'x') {
        const double lx = eval.letter_middle ? eval.letter_middle(d, layer, copy) : 0.0;
        const double ly = eval.line_middle ? eval.line_middle(d, layer, copy) : 0.0;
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
        Lock hold(d.lock);
        return doc_keys_of(d, layer, name.c_str()).at;
      },
      [&d](const std::string& name) {
        Lock hold(d.lock);
        for (const int layer : host_layers(d))
          if (doc_word(d, layer, "name") == name) return layer;
        return 0;
      });
  run.reads_pictures(
      [&d](int layer, double x, double y, double rx, double ry, bool,
           double t) -> std::array<double, 4> {
        Lock hold(d.lock);
        std::shared_ptr<const ImagePixels> keeps;
        const ImagePixels* pic = layer_pixels(d, layer, t, keeps);
        return pic ? image_sample(*pic, x, y, rx, ry) : std::array<double, 4>{0, 0, 0, 0};
      },
      [&d](int layer, double x, double y, double z, double t) -> std::array<double, 2> {
        Lock hold(d.lock);
        float2 half{0.f};
        double w = 0, h = 0;
        if (!layer_pixel_size(d, layer, t, &half, &w, &h)) return {std::nan(""), std::nan("")};
        // Layer box runs -half..+half (y up); pixels run from upper-left [0, 0].
        const math::double4 in = inverse(host_place(d, layer, t, 1)) * math::double4{x, y, z, 1};
        return {(in.x / (double)half.x + 1.0) * 0.5 * w - 0.5,
                (1.0 - in.y / (double)half.y) * 0.5 * h - 0.5};
      });
  run.reads_sound([&d](int layer, bool spectrum, double t) {
    Lock hold(d.lock);
    return read_sound_raw(d, layer, spectrum, t);
  });

  Script::HostReads host;
  host.word = [&d](int layer, const std::string& name) -> std::string {
    if (layer < 0 || name.empty()) return "";
    Lock hold(d.lock);
    return doc_word(d, layer, name.c_str());
  };
  host.bounds = [&d](int layer, double t) -> std::array<double, 8> {
    constexpr double kNaN = std::numeric_limits<double>::quiet_NaN();
    const std::array<double, 8> kEmpty{kNaN, kNaN, kNaN, kNaN, kNaN, kNaN, kNaN, kNaN};
    if (layer <= 0) return kEmpty;
    Lock hold(d.lock);
    float2 half{0.f};
    const bool has_half = doc_eval_half(d, layer, &half);
    const double px = doc_eval_stage_pixel(d, layer, t);
    double frame[8] = {};
    if (const auto frame_fn = doc_eval_host().frame;
        d.stage && d.stage->camera && frame_fn && frame_fn(d, layer, t, frame))
      return {frame[0], frame[1], frame[2], frame[3], frame[4], half.x, half.y, px};
    if (!has_half || px <= 1e-9) return kEmpty;
    const double size = doc_number(d, layer, "size", t, 1),
                 sx = std::fabs(doc_number(d, layer, "scale_x", t, 1)),
                 sy = std::fabs(doc_number(d, layer, "scale_y", t, 1));
    return {doc_comp_wide(d) * 0.5 + doc_number(d, layer, "x", t, 0) / px,
            doc_comp_high(d) * 0.5 - doc_number(d, layer, "y", t, 0) / px,
            2.0 * (double)half.x * size * sx / px,
            2.0 * (double)half.y * size * sy / px,
            -doc_number(d, layer, "rotate", t, 0), half.x, half.y, px};
  };
  host.to_world = [&d](int layer, double x, double y, double z,
                       double t) -> std::array<double, 3> {
    Lock hold(d.lock);
    float2 half{0.f};
    double w = 0, h = 0;
    if (!layer_pixel_size(d, layer, t, &half, &w, &h))
      return {std::nan(""), std::nan(""), std::nan("")};
    const math::double4 local{((x + 0.5) / w * 2.0 - 1.0) * (double)half.x,
                              (1.0 - (y + 0.5) / h * 2.0) * (double)half.y,
                              z * doc_eval_stage_pixel(d, layer, t), 1.0};
    const math::double4 world = host_place(d, layer, t, 1) * local;
    return {world.x, world.y, world.z};
  };
  host.to_screen = [&d](double x, double y, double z, double) -> std::array<double, 2> {
    Lock hold(d.lock);
    const auto seen_fn = doc_eval_host().seen;
    if (!d.stage || !d.stage->camera || !seen_fn) return {std::nan(""), std::nan("")};
    const math::double2 p = seen_fn(d, math::double3{x, y, z});
    return {p.x, p.y};
  };
  host.layers = [&d]() {
    Lock hold(d.lock);
    return ordered_layers(d);
  };
  host.children = [&d](int parent) {
    Lock hold(d.lock);
    std::vector<int> out;
    for (const int id : ordered_layers(d))
      if ((int)doc_number(d, id, "parent", 0, 0) == parent) out.push_back(id);
    return out;
  };
  host.camera = [&d](double t) -> std::array<double, 12> {
    Lock hold(d.lock);
    const DocEvalHost& eval = doc_eval_host();
    int cam = 0;
    for (const int id : ordered_layers(d)) {
      if (doc_word(d, id, "kind") != "camera") continue;
      const double start = doc_number(d, id, "start", 0, 0),
                   lasts = doc_number(d, id, "duration", 0, core::kDefaultLayerDuration);
      const bool vis = eval.visible ? eval.visible(d, id, 0.0)
                                    : doc_number(d, id, "visible", 0.0, 1.0) > 0.5;
      if (core::range_contains_sec(core::make_finite_range(start, lasts), t) && vis) cam = id;
    }
    const DocEvalViewCamera v =
        eval.view_camera ? eval.view_camera(d, cam, t) : DocEvalViewCamera{};
    return {v.eye.x,  v.eye.y,  v.eye.z, v.look.x, v.look.y,          v.look.z,
            v.up.x,   v.up.y,   v.up.z,  v.fov * kRadToDeg, v.far,    (double)cam};
  };
  host.audio_bands = [&d](int layer, double t) -> std::array<double, 5> {
    Lock hold(d.lock);
    std::array<double, 5> out{0.0, 0.0, 0.0, 0.0, 0.0};
    const auto accum = [&](int id) {
      if (!core::is_audio_kind(doc_word(d, id, "kind"))) return;
      double sec = 0.0, vol = 0.0;
      if (!doc_audio_sample_time(d, id, t, &sec, &vol) || vol <= 0.0) return;
      const std::string file = doc_word(d, id, "file");
      const SoundRead* read = file.empty() ? nullptr : sound_of(file);
      if (!read) return;
      const SoundAudioBands b = sound_audio_bands(read, sec);
      const float vals[5] = {b.bass, b.low_mid, b.high_mid, b.treble, b.energy};
      for (size_t i = 0; i < 5; ++i)
        out[i] = std::max(out[i], std::clamp((double)vals[i] * vol, 0.0, 1.0));
    };
    if (layer > 0) accum(layer);
    else for (int id : host_layers(d)) accum(id);
    return out;
  };
  host.audio_channel = [&d](int layer, int channel, double t) -> std::vector<float> {
    Lock hold(d.lock);
    std::vector<int> targets;
    if (layer > 0) targets.push_back(layer);
    else
      for (int id : host_layers(d))
        if (const std::string k = doc_word(d, id, "kind"); k == "video" || k == "sound")
          targets.push_back(id);
    std::vector<float> mix((size_t)sound_size, 0.f);
    bool any = false;
    for (int id : targets) {
      double sec = 0;
      if (const SoundRead* r = audio_sound_at(d, id, t, sec)) {
        std::vector<float> one((size_t)sound_size);
        sound_wave_channel(r, channel, sec, one.data(), sound_size);
        for (size_t i = 0; i < mix.size(); ++i) mix[i] += one[i];
        any = true;
      }
    }
    return any ? mix : std::vector<float>{};
  };
  const auto resolve_midi_file = [&d](int current_layer, const std::string& source) {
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
      for (const int id : host_layers(d))
        if (file.empty()) file = layer_mid(id);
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
    return std::filesystem::path(file).extension() == ".mid" ? file : std::string{};
  };
  host.midi_state = [&d, resolve_midi_file](int current_layer, const std::string& source,
                                            int channel,
                                            double t) -> Script::HostReads::MidiState {
    Lock hold(d.lock);
    Script::HostReads::MidiState st;
    const std::string file = resolve_midi_file(current_layer, source);
    if (file.empty()) return st;
    std::map<std::pair<int, int>, double> active;
    for (const auto& ev : cached_midi_events(file)) {
      if (ev.at > t) break;
      if (channel >= 0 && ev.channel != channel) continue;
      if (ev.type == 0) {
        const auto key = std::make_pair(ev.channel, ev.pitch);
        if (ev.on) active[key] = std::clamp((double)ev.velocity / 127.0, 0.0, 1.0);
        else active.erase(key);
      } else if (ev.type == 1) {
        st.cc[ev.pitch] = std::clamp((double)ev.velocity / 127.0, 0.0, 1.0);
      } else if (ev.type == 2) {
        st.bend = std::clamp(((double)ev.velocity - 8192.0) / 8192.0, -1.0, 1.0);
      }
    }
    for (const auto& [kp, vel] : active) st.notes.push_back({kp.second, vel});
    return st;
  };
  host.midi = [&d, resolve_midi_file](int current_layer, const std::string& source,
                                      int channel, double t) -> std::array<double, 4> {
    Lock hold(d.lock);
    const std::string file = resolve_midi_file(current_layer, source);
    if (file.empty()) return {0, 0, 0, 120};
    const double bpm = cached_midi_bpm(file);
    int active_pitch = -1, active_vel = 0;
    if (channel < 0) {
      for (const auto& note : midi_of(file)) {
        if (note.on > t) break;
        if (t < note.off) active_pitch = note.pitch, active_vel = note.velocity;
      }
    } else {
      for (const auto& ev : cached_midi_events(file)) {
        if (ev.at > t) break;
        if (ev.type != 0 || ev.channel != channel) continue;
        if (ev.on) active_pitch = ev.pitch, active_vel = ev.velocity;
        else if (ev.pitch == active_pitch) active_pitch = -1, active_vel = 0;
      }
    }
    if (active_pitch < 0) return {0, 0, 0, bpm};
    return {std::clamp((double)active_vel / 127.0, 0.0, 1.0), (double)active_pitch, 1.0, bpm};
  };
  host.effect_param = [&d](int layer, const std::string& effect,
                           const std::string& param, double t) -> double {
    if (layer < 0 || effect.empty() || param.empty()) return std::nan("");
    Lock hold(d.lock);
    const std::string want_fx = norm_key(effect), want_p = norm_key(param);
    const auto match_script = [&](const std::string& entry, bool is_fx, double* out) {
      const std::string file = fx_entry_path(entry);
      if (file.empty()) return false;
      const std::string stem = norm_key(std::filesystem::path(file).stem().generic_string());
      if (stem != want_fx && stem.find(want_fx) == std::string::npos &&
          want_fx.find(stem) == std::string::npos)
        return false;
      DocScript* sc = doc_script_of(d, file, false);
      if (!sc) return false;
      const DocEvalHost& eval = doc_eval_host();
      const std::string inst = (is_fx && eval.fx_values_id) ? eval.fx_values_id(d, entry) : "";
      for (size_t i = 0; i < sc->parameters.size(); ++i) {
        const ScriptParameter& p = sc->parameters[i];
        if (p.name == param || p.label == param || norm_key(p.name) == want_p ||
            norm_key(p.label) == want_p) {
          const std::string prop =
              inst.empty() ? sc->names[i] : doc_screen_parameter(file, p.name, inst);
          return *out = doc_number(d, layer, prop.c_str(), t, p.usual), true;
        }
      }
      return false;
    };
    double found = std::nan("");
    if (const auto fx_entries_fn = doc_eval_host().fx_entries)
      for (const std::string& entry : fx_entries_fn(d, layer, false))
        if (match_script(entry, true, &found)) return found;
    if (const std::string sc = doc_word(d, layer, "script");
        !sc.empty() && match_script(sc, false, &found))
      return found;
    for (const std::string& cand :
         {"js_" + want_fx + "_" + want_p, "js_" + want_fx, "js_" + want_p})
      if (!doc_keys_of(d, layer, cand.c_str()).at.empty())
        return doc_number(d, layer, cand.c_str(), t, std::nan(""));
    return std::nan("");
  };
  host.vision_detect = [&d](int layer, const std::string& task,
                            double t) -> Script::HostReads::DetectResult {
    Script::HostReads::DetectResult out;
    Lock hold(d.lock);
    std::shared_ptr<const ImagePixels> keeps;
    const ImagePixels* pic = layer_pixels(d, layer, t, keeps);
    if (!pic || pic->w <= 0 || pic->h <= 0 || pic->rgba.empty()) return out;
    out.width = pic->w, out.height = pic->h;
    using Key = std::tuple<uintptr_t, uint64_t, int, long long, std::string, int, int>;
    static BoundedCache<Key, Script::HostReads::DetectResult, 128> cache;
    const Key key{reinterpret_cast<uintptr_t>(&d), d.core.revision(), layer,
                  std::llround(t * 60.0), task, pic->w, pic->h};
    if (cache.get(key, out)) return out;
    VisionDetections raw;
    std::string why;
    if (vision_detect(task, pic->rgba.data(), pic->w, pic->h, raw, why)) {
      for (const VisionPoint& p : raw.points)
        out.points.push_back({p.x, p.y, p.confidence, p.name});
      for (const VisionBox& b : raw.boxes)
        out.boxes.push_back({b.x, b.y, b.w, b.h, b.confidence, b.text});
    }
    return cache.put(key, out), out;
  };
  host.path_sample = [&d](int layer, int count, double offset, double t,
                          int copy) -> std::vector<std::array<double, 4>> {
    Lock hold(d.lock);
    LayerPath lp;
    if (!layer_path_at(d, layer, t, copy, lp, true)) return {};
    std::vector<float> raw;
    sk_along(lp.cmds.data(), (uint32_t)lp.cmds.size(), lp.pts.data(),
             (uint32_t)lp.pts.size(), std::clamp(count, 1, 4096), (float)offset, raw);
    std::vector<std::array<double, 4>> out;
    out.reserve(raw.size() / 3);
    for (size_t i = 0; i + 2 < raw.size(); i += 3) {
      const math::double4 w =
          lp.place * math::double4{(raw[i] - 0.5 * lp.pathW) / lp.pathH * lp.sheetH,
                                   (0.5 * lp.pathH - raw[i + 1]) / lp.pathH * lp.sheetH, 0.0, 1.0};
      const math::double3 dir =
          lp.place.upperLeft() *
          math::double3{std::cos((double)raw[i + 2]), -std::sin((double)raw[i + 2]), 0.0};
      out.push_back({w.x, w.y, w.z, std::atan2(dir.y, dir.x)});
    }
    return out;
  };
  host.path_distance = [&d](int layer, double x, double y, double t,
                            int copy) -> std::array<double, 2> {
    Lock hold(d.lock);
    LayerPath lp;
    if (!layer_path_at(d, layer, t, copy, lp, true)) return {std::nan(""), 0.0};
    const math::double4 on = inverse(lp.place) * math::double4{x, y, 0.0, 1.0};
    float far = 0.f;
    const bool inside =
        sk_inside(lp.cmds.data(), (uint32_t)lp.cmds.size(), lp.pts.data(),
                  (uint32_t)lp.pts.size(),
                  (float)(on.x / lp.sheetH * lp.pathH + 0.5 * lp.pathW),
                  (float)(0.5 * lp.pathH - on.y / lp.sheetH * lp.pathH), &far);
    const double dist = (double)far / lp.pathH * lp.sheetH *
                        std::sqrt(length(lp.place[0].xyz) * length(lp.place[1].xyz));
    return {inside ? -dist : dist, inside ? 1.0 : 0.0};
  };
  host.gltf_nodes = [&d](int layer) -> std::vector<std::string> {
    Lock hold(d.lock);
    const auto it = d.on_stage.shown.find(layer);
    return (it == d.on_stage.shown.end() || !it->second.solid)
               ? std::vector<std::string>{}
               : solid_nodes(it->second.solid);
  };
  host.cv_track = [&d](int layer, double t, double refTime) -> std::array<double, 6> {
    Lock hold(d.lock);
    FramePair fp;
    if (!fetch_frame_pair(d, layer, refTime, t, fp)) return {0, 0, 1, 0, 0, 0};
    const CvTrackResult r = cv_track_frames(fp.a.data(), fp.b->rgba.data(), fp.w, fp.h);
    return {r.dx, r.dy, r.scale, r.rotation, r.confidence, (double)r.matches};
  };
  host.cv_trace = [&d](int layer, double threshold, double epsilon,
                       double t) -> Script::HostReads::TraceResult {
    Script::HostReads::TraceResult out;
    Lock hold(d.lock);
    std::shared_ptr<const ImagePixels> keeps;
    const ImagePixels* pic = layer_pixels(d, layer, t, keeps);
    if (!pic || pic->rgba.empty()) return out;
    const int pw = pix_w(*pic), ph = pix_h(*pic);
    using Key = std::tuple<uintptr_t, uint64_t, int, long long, int, int, int, int>;
    static BoundedCache<Key, Script::HostReads::TraceResult, 64> cache;
    const Key key{reinterpret_cast<uintptr_t>(&d), d.core.revision(), layer,
                  std::llround(t * 60.0), (int)std::lround(threshold * 1000.0),
                  (int)std::lround(epsilon * 10000.0), pw, ph};
    if (cache.get(key, out)) return out;
    const CvContoursResult r =
        cv_trace_contours(pic->rgba.data(), pw, ph, threshold, epsilon);
    out.contours = r.contours, out.svgPath = r.svgPath;
    return cache.put(key, out), out;
  };
  host.cv_flow = [&d](int layer, int cols, int rows,
                      double t) -> std::vector<std::pair<double, double>> {
    Lock hold(d.lock);
    const double fps = std::max(1.0, doc_number(d, 0, "frame_rate", 0, 60.0));
    using Key = std::tuple<uintptr_t, uint64_t, int, long long, int, int>;
    static BoundedCache<Key, std::vector<std::pair<double, double>>, 64> cache;
    const Key key{reinterpret_cast<uintptr_t>(&d), d.core.revision(), layer,
                  std::llround(t * fps), cols, rows};
    std::vector<std::pair<double, double>> vecs;
    if (cache.get(key, vecs)) return vecs;
    FramePair fp;
    if (!fetch_frame_pair(d, layer, std::max(0.0, t - 1.0 / fps), t, fp)) return {};
    vecs = cv_motion_flow(fp.a.data(), fp.b->rgba.data(), fp.w, fp.h, cols, rows).vectors;
    return cache.put(key, vecs), vecs;
  };
  host.speech_transcribe =
      [&d](int layer, const std::string& locale) -> std::vector<Script::HostReads::SpeechWord> {
    std::string file;
    double start = 0.0, begin = 0.0, speed = 1.0, lasts = 0.0;
    {
      Lock hold(d.lock);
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
      const double a = speed < 0.0 ? start + lasts - (w.end - begin) / absSpeed
                                   : start + (w.start - begin) / absSpeed;
      const double b = speed < 0.0 ? start + lasts - (w.start - begin) / absSpeed
                                   : start + (w.end - begin) / absSpeed;
      out.push_back({w.text, a, b, w.confidence});
    }
    return out;
  };
  host.lip_sync = [&d](int layer, double t) -> std::array<double, 7> {
    Lock hold(d.lock);
    const auto eval_one = [&](int id) -> LipSyncState {
      double sec = 0.0;
      const SoundRead* r = audio_sound_at(d, id, t, sec);
      return r ? sound_lipsync(r, sec) : LipSyncState{};
    };
    LipSyncState best;
    if (layer > 0) best = eval_one(layer);
    else
      for (const int id : ordered_layers(d))
        if (doc_number(d, id, "volume", t, 1) > 0.0)
          if (const LipSyncState cur = eval_one(id); cur.energy > best.energy) best = cur;
    return {best.open, best.a, best.i, best.u, best.e, best.o, best.energy};
  };
  host.data_json = [&d](int layer, const std::string& file, int rowOverride,
                        double t) -> std::string {
    std::string target = file;
    int row = rowOverride;
    {
      Lock hold(d.lock);
      if (target.empty()) target = doc_word(d, layer, "data_file");
      if (target.empty() && layer > 0) target = doc_word(d, 0, "data_file");
      if (row < 0) row = (int)std::lround(doc_number(d, layer, "data_row", t, 0.0));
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

double doc_vision_metric(Doc& d, int target, const std::string& metric, double at) {
  if (target <= 0 || metric.empty()) return 0.0;
  const double fps = std::max(1.0, doc_number(d, 0, "frame_rate", 0, 60.0));
  const long long frame = std::llround(at * fps);
  const uint64_t rev = d.core.revision();
  if (metric.rfind("track_", 0) == 0) {
    // Cache full CvTrackResult once per frame so track_dx/dy/scale/rot share one flow pass.
    using TrackKey = std::tuple<uintptr_t, uint64_t, int, long long>;
    static BoundedCache<TrackKey, CvTrackResult, 128> trackCache;
    const TrackKey tkey{reinterpret_cast<uintptr_t>(&d), rev, target, frame};
    CvTrackResult tr{};
    if (!trackCache.get(tkey, tr)) {
      FramePair fp;
      if (!fetch_frame_pair(d, target, doc_number(d, target, "start", 0, 0.0), at, fp))
        return 0.0;
      tr = cv_track_frames(fp.a.data(), fp.b->rgba.data(), fp.w, fp.h);
      trackCache.put(tkey, tr);
    }
    if (metric == "track_dx") return tr.dx;
    if (metric == "track_dy") return tr.dy;
    if (metric == "track_scale") return tr.scale;
    if (metric == "track_rot") return tr.rotation;
    return 0.0;
  }

  using Key = std::tuple<uintptr_t, uint64_t, int, std::string, long long>;
  static BoundedCache<Key, double, 256> cache;
  const Key key{reinterpret_cast<uintptr_t>(&d), rev, target, metric, frame};
  double val = 0.0;
  if (cache.get(key, val)) return val;
  std::shared_ptr<const ImagePixels> curKeep;
  const ImagePixels* cur = layer_pixels(d, target, at, curKeep);
  // Never cache frame-read misses (e.g. footage not yet decoded/matched).
  if (!cur || cur->rgba.empty()) return 0.0;
  const std::string task = metric.rfind("hand_", 0) == 0       ? "hand"
                           : metric.rfind("saliency_", 0) == 0 ? "saliency"
                                                               : "face";
  VisionDetections det;
  std::string why;
  if (vision_detect(task, cur->rgba.data(), pix_w(*cur), pix_h(*cur), det, why)) {
    if (!det.boxes.empty()) {
      const auto& b = det.boxes.front();
      if (metric == "face_x" || metric == "saliency_x") val = b.x + b.w * 0.5;
      else if (metric == "face_y" || metric == "saliency_y") val = b.y + b.h * 0.5;
      else if (metric == "face_w") val = b.w;
    } else if (!det.points.empty()) {
      const auto& pt = det.points.front();
      if (metric == "hand_x" || metric == "face_x") val = pt.x;
      else if (metric == "hand_y" || metric == "face_y") val = pt.y;
    }
  }
  cache.put(key, val);
  return val;
}

int doc_track_bake(Doc& d, int source_layer, const std::string& mode,
                   double from_sec, double to_sec) {
  if (source_layer <= 0 || doc_word(d, source_layer, "kind").empty())
    return d.error = "select a footage layer to track", 0;
  const std::string m = mode.empty() ? "planar" : mode;
  double start = doc_number(d, source_layer, "start", 0, 0.0);
  double dur = doc_lasts(d, source_layer);
  if (to_sec <= from_sec && !doc_group_active_span(d, source_layer, start, dur))
    return d.error = "footage layer is hidden or trimmed out", 0;
  const double lo = (to_sec > from_sec) ? std::max(0.0, from_sec) : start;
  const double hi = (to_sec > from_sec) ? to_sec : (start + dur);
  if (hi <= lo) return d.error = "empty tracking range", 0;
  const double fps = std::clamp(doc_number(d, 0, "frame_rate", 0, 60.0), 1.0, 120.0);
  const double dt = 1.0 / fps;
  const int steps = std::clamp((int)std::ceil((hi - lo) / dt) + 1, 2, 18000);
  const double compW = std::max(1.0, doc_comp_wide(d));
  const double compH = std::max(1.0, doc_comp_high(d));

  struct BakeSample {
    double t, x, y, z, rot, sc;
  };
  std::vector<BakeSample> samples;
  samples.reserve((size_t)steps);
  std::vector<uint8_t> refRgba;
  int refW = 0, refH = 0;
  if (m == "planar") {
    std::shared_ptr<const ImagePixels> refKeep;
    if (const ImagePixels* ref = layer_pixels(d, source_layer, lo, refKeep);
        ref && !ref->rgba.empty())
      refW = pix_w(*ref), refH = pix_h(*ref), refRgba = ref->rgba;
  }
  const auto layer_half = [&](int cw, int ch) -> float2 {
    float2 half{0.f, 0.f};
    if (doc_eval_half(d, source_layer, &half) && half.x > 0.f && half.y > 0.f) return half;
    return float2{(float)(ch > 0 ? (double)cw / (double)ch : (compW / compH)), 1.0f};
  };
  for (int i = 0; i < steps; ++i) {
    const double t = steps > 1 ? lo + (hi - lo) * ((double)i / (double)(steps - 1)) : lo;
    std::shared_ptr<const ImagePixels> curKeep;
    const ImagePixels* cur = layer_pixels(d, source_layer, t, curKeep);
    if (!cur || cur->rgba.empty()) continue;
    const int cw = pix_w(*cur), ch = pix_h(*cur);
    const float2 half = layer_half(cw, ch);
    const math::mat4 place = host_place(d, source_layer, t, 1);
    math::double4 w{0.0};
    double rot = 0.0, sc = 1.0;
    if (m == "planar") {
      if (refRgba.empty() || cw != refW || ch != refH) continue;
      const CvTrackResult tr = cv_track_frames(refRgba.data(), cur->rgba.data(), cw, ch);
      w = place * math::double4{(tr.dx / std::max(1, cw)) * 2.0 * half.x,
                                (-tr.dy / std::max(1, ch)) * 2.0 * half.y, 0.0, 1.0};
      rot = std::atan2(place[0].y, place[0].x) * kRadToDeg - tr.rotation;
      sc = std::clamp(tr.scale, 0.05, 20.0);
    } else {
      VisionDetections det;
      std::string why;
      double nx = 0.5, ny = 0.5;
      if (!vision_detect(m, cur->rgba.data(), cw, ch, det, why) ||
          !detection_primary_xy(det, nx, ny))
        continue;
      w = place * math::double4{(nx - 0.5) * 2.0 * half.x, (0.5 - ny) * 2.0 * half.y, 0.0, 1.0};
    }
    samples.push_back({t, w.x, w.y, w.z, rot, sc});
  }
  if (samples.empty()) return d.error = "no trackable frames in range", 0;

  doc_act(d);
  const int nullLayer = doc_add(d, "shape", "null");
  if (!nullLayer) return d.act.ok = false, doc_acted(d), 0;
  doc_say(d, nullLayer, "name", ("Track: " + m).c_str());
  doc_set(d, nullLayer, "start", lo);
  doc_set(d, nullLayer, "duration", std::max(dt, hi - lo));
  const bool anyZ = std::any_of(samples.begin(), samples.end(),
                                [](const BakeSample& s) { return std::fabs(s.z) > 1e-6; });
  for (const auto& s : samples) {
    doc_key(d, nullLayer, "x", s.t, s.x);
    doc_key(d, nullLayer, "y", s.t, s.y);
    if (anyZ) doc_key(d, nullLayer, "z", s.t, s.z);
    if (m == "planar") {
      doc_key(d, nullLayer, "rotate", s.t, s.rot);
      doc_key(d, nullLayer, "scale_x", s.t, s.sc);
      doc_key(d, nullLayer, "scale_y", s.t, s.sc);
    }
  }
  return doc_acted(d) ? nullLayer : 0;
}

}  // namespace motolii
