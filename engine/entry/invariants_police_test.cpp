// Exhaustive Dynamic GPU & Evaluator Invariant Police for Motolii.
// Driven directly by `doc_values[]` (engine/document/kinds.h) so any new
// property added to Motolii is automatically policed.
//
// Patrols 5 invariants across all layer kinds (shape, text, image, solid,
// camera, light) and spaces (2d, 2.5d, 3d):
//   1A. Zero-boundary continuity: p=0 -> p=+/-eps never pops lighting/pipeline.
//   1B. Keyframed-zero parity: keyframed 0->0 matches static 0 (catches doc_on).
//   1C. Live-drag parity: doc_hold/doc_carry matches committed doc_set.
//   2.  No silent clipping: path ops + stroke_align + gradient + bevel + scale_z.
//   3.  Space & view invariance: 2.5D = camera-facing Billboard even in Edit View;
//       3D = world-fixed; 2D = camera-rig pinned.
//   4.  No silent feature drop & zero runtime errors across combinations.

#include <gtest/gtest.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <map>
#include <memory>
#include <set>
#include <sstream>
#include <string>
#include <utility>
#include <vector>

#include "base/runtime_errors.h"
#include "document/document.h"
#include "document/edit/arrange.h"
#include "document/edit/easings_put.h"
#include "document/edit/hold.h"
#include "document/edit/keys_put.h"
#include "document/edit/layer_edit.h"
#include "document/edit/paths.h"
#include "document/edit/time_edit.h"
#include "document/evaluate/camera.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/place.h"
#include "document/evaluate/shown.h"
#include "document/kinds.h"
#include "document/match.h"
#include "document/scripts/import_adapter.h"
#include "entry/calls/calls_later_internal.h"
#include "entry/motolii_handle.h"
#include "stage/live.h"
#include "stage/render/render_layers.h"
#include "stage/render/render_stage.h"

namespace motolii {
namespace {

namespace fs = std::filesystem;
namespace math = filament::math;

struct PoliceCwdGuard {
  fs::path prev;
  PoliceCwdGuard() : prev(fs::current_path()) {
    fs::path p = prev;
    for (int i = 0; i < 6; ++i) {
      if (fs::exists(p / "out/filament_webgpu/flat.filamat")) {
        fs::current_path(p / "out/filament_webgpu");
        return;
      }
      if (fs::exists(p / "engine/out/filament_webgpu/flat.filamat")) {
        fs::current_path(p / "engine/out/filament_webgpu");
        return;
      }
      if (!p.has_parent_path()) break;
      p = p.parent_path();
    }
  }
  ~PoliceCwdGuard() {
    std::error_code ec;
    fs::current_path(prev, ec);
  }
};

// Minimal self-contained uncompressed RGBA PNG writer for image-layer tests.
std::string ensure_test_png() {
  static std::string cached;
  if (!cached.empty() && fs::exists(cached)) return cached;
  const fs::path path =
      fs::temp_directory_path() / "motolii_police_fixture_32x32.png";
  constexpr uint32_t W = 32, H = 32;
  std::vector<uint8_t> raw;
  raw.reserve((size_t)H * (1u + (size_t)W * 4u));
  for (uint32_t y = 0; y < H; ++y) {
    raw.push_back(0);  // filter type None
    for (uint32_t x = 0; x < W; ++x) {
      const bool hi = ((x / 8u) + (y / 8u)) % 2u == 0u;
      raw.push_back(hi ? 210 : 50);
      raw.push_back(hi ? 85 : 140);
      raw.push_back(hi ? 70 : 210);
      raw.push_back(255);
    }
  }
  auto be32 = [](std::vector<uint8_t>& out, uint32_t v) {
    out.push_back((uint8_t)(v >> 24));
    out.push_back((uint8_t)(v >> 16));
    out.push_back((uint8_t)(v >> 8));
    out.push_back((uint8_t)v);
  };
  auto crc32 = [](const uint8_t* data, size_t n) {
    uint32_t c = 0xffffffffu;
    for (size_t i = 0; i < n; ++i) {
      c ^= data[i];
      for (int b = 0; b < 8; ++b)
        c = (c & 1u) ? (0xedb88320u ^ (c >> 1)) : (c >> 1);
    }
    return c ^ 0xffffffffu;
  };
  auto adler32 = [](const uint8_t* data, size_t n) {
    uint32_t s1 = 1, s2 = 0;
    for (size_t i = 0; i < n; ++i) {
      s1 = (s1 + data[i]) % 65521u;
      s2 = (s2 + s1) % 65521u;
    }
    return (s2 << 16) | s1;
  };
  auto push_chunk = [&](std::vector<uint8_t>& png, const char tag[4],
                        const std::vector<uint8_t>& body) {
    be32(png, (uint32_t)body.size());
    const size_t start = png.size();
    png.insert(png.end(), tag, tag + 4);
    png.insert(png.end(), body.begin(), body.end());
    be32(png, crc32(png.data() + start, png.size() - start));
  };
  std::vector<uint8_t> png = {137, 80, 78, 71, 13, 10, 26, 10};
  std::vector<uint8_t> ihdr;
  be32(ihdr, W);
  be32(ihdr, H);
  ihdr.insert(ihdr.end(), {8, 6, 0, 0, 0});  // 8-bit RGBA
  push_chunk(png, "IHDR", ihdr);
  std::vector<uint8_t> zlib = {0x78, 0x01};
  const uint16_t len = (uint16_t)raw.size();
  const uint16_t nlen = (uint16_t)(~len);
  zlib.push_back(0x01);  // final uncompressed block
  zlib.push_back((uint8_t)(len & 0xff));
  zlib.push_back((uint8_t)(len >> 8));
  zlib.push_back((uint8_t)(nlen & 0xff));
  zlib.push_back((uint8_t)(nlen >> 8));
  zlib.insert(zlib.end(), raw.begin(), raw.end());
  be32(zlib, adler32(raw.data(), raw.size()));
  push_chunk(png, "IDAT", zlib);
  push_chunk(png, "IEND", {});
  std::ofstream f(path, std::ios::binary);
  f.write((const char*)png.data(), (std::streamsize)png.size());
  cached = path.string();
  return cached;
}

std::string find_repo(const char* rel, const fs::path& start = fs::current_path()) {
  fs::path p = start;
  for (int i = 0; i < 6; ++i) {
    const fs::path cand = p / rel;
    if (fs::is_regular_file(cand)) return cand.generic_string();
    if (!p.has_parent_path()) break;
    p = p.parent_path();
  }
  return "";
}

std::string find_test_font() {
  const char* candidates[] = {
      "/System/Library/Fonts/Helvetica.ttc",
      "/System/Library/Fonts/Supplemental/Arial.ttf",
      "/System/Library/Fonts/Supplemental/Arial Unicode.ttf",
      "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
  };
  for (const char* p : candidates) {
    if (fs::exists(p)) return p;
  }
  for (const char* rel : {
           "engine/third_party/filament_src/assets/fonts/Roboto-Medium.ttf",
           "third_party/filament_src/assets/fonts/Roboto-Medium.ttf",
       }) {
    const std::string bundled = find_repo(rel);
    if (!bundled.empty()) return bundled;
  }
  return "";
}

bool kind_in_list(const char* kinds, const char* want) {
  if (!kinds || !want) return false;
  const size_t wlen = std::strlen(want);
  const char* p = kinds;
  while (*p) {
    while (*p == ' ') ++p;
    const char* s = p;
    while (*p && *p != ' ') ++p;
    if ((size_t)(p - s) == wlen && std::strncmp(s, want, wlen) == 0)
      return true;
  }
  return false;
}

struct FrameDiff {
  double meanAbs = 0.0;
  double p99Abs = 0.0;
  int maxAbs = 0;
  int changedPixels = 0;
  int maxR0 = 0, maxG0 = 0, maxB0 = 0;
  int maxR1 = 0, maxG1 = 0, maxB1 = 0;
};

struct Silhouette {
  int minX = 1000000, minY = 1000000, maxX = -1, maxY = -1;
  int pixelCount = 0;
  int width() const { return maxX >= minX ? (maxX - minX + 1) : 0; }
  int height() const { return maxY >= minY ? (maxY - minY + 1) : 0; }
};

// Resolution-keyed GPU Stage pool so sub-cases reuse Dawn/Metal/Filament/Skia
// contexts instead of recreating them dozens of times, with clean teardown in
// TearDownTestSuite.
struct StagePool {
  struct Entry {
    std::unique_ptr<Stage> stage;
    Live* live = nullptr;
  };
  std::map<std::pair<int, int>, Entry> entries;

  static void reset(Stage& s) {
    s.desk = StageDeskState{};
    s.now = 0.0;
    s.transparentStage = false;
    s.behindRead = false;
    s.backdropRead = false;
    s.viewerShadowOverride = false;
    s.viewerDofOverride = false;
    s.toneKeep = 0.f;
    s.aim.clear();
    s.before.clear();
    s.after.clear();
    s.once.clear();
    s.over = nullptr;
    s.vizOver = nullptr;
    s.vizLastly = nullptr;
    s.dawnCompose = nullptr;
    s.dawnOverlay = nullptr;
    s.hasOverlay = false;
    s.continuousVectors.clear();
    s.continuousRasterize = nullptr;
    s.beforeFilament.clear();
    s.sounding.clear();
    s.playing.clear();
    s.scissors.clear();
    s.sceneBodies.clear();
    ++s.docFeedbackRev;
  }

  Entry& ensure(int w, int h) {
    Entry& e = entries[{w, h}];
    if (!e.stage) e.stage = std::make_unique<Stage>(open_stage(w, h));
    reset(*e.stage);
    return e;
  }

  Stage& acquire(int w, int h) { return *ensure(w, h).stage; }

  std::pair<Stage*, Live*> acquire_rig(int w, int h) {
    Entry& e = ensure(w, h);
    if (!e.live) e.live = live_open(*e.stage, (uint32_t)w, (uint32_t)h);
    return {e.stage.get(), e.live};
  }

  void clear() {
    for (auto& [key, e] : entries) {
      if (e.stage) {
        if (e.live) {
          live_close(*e.stage, e.live);
          e.live = nullptr;
        }
        close_stage(*e.stage);
      }
    }
    entries.clear();
  }
};

StagePool& stage_pool() {
  static StagePool pool;
  return pool;
}

class InvariantPolice : public ::testing::Test {
 protected:
  std::unique_ptr<PoliceCwdGuard> cwd_;

  void SetUp() override { cwd_ = std::make_unique<PoliceCwdGuard>(); }
  void TearDown() override {
    stage_pool().clear();
    cwd_.reset();
  }
};

struct PoliceRig {
  static constexpr int kW = 320;
  static constexpr int kH = 180;
  Stage& stage;
  Doc* doc = nullptr;
  Live* live = nullptr;

  PoliceRig() : stage(*stage_pool().acquire_rig(kW, kH).first) {
    live = stage_pool().entries[{kW, kH}].live;
    ResetDoc();
  }

  ~PoliceRig() {
    CloseDoc();
    StagePool::reset(stage);
  }

  void CloseDoc() {
    if (doc) {
      doc_teardown(*doc);
      doc_close_file(*doc);
      delete doc;
      doc = nullptr;
    }
  }

  void ResetDoc() {
    CloseDoc();
    StagePool::reset(stage);
    doc = doc_open(stage, ":memory:");
    doc_say(*doc, 0, "behind", "colour");
    doc_say(*doc, 0, "background", "f8fafc");
  }

  std::vector<uint8_t> Render(double at = 0.0, bool doMatch = true) {
    stage.now = at;
    if (doMatch) {
      EXPECT_TRUE(doc_match(*doc)) << doc->error;
    }
    doc_evaluate(*doc, at);
    live_draw(stage, live);
    live_draw(stage, live);
    stage.dawn->wait_idle();
    const int slot = (live->next + Live::N - 1) % Live::N;
    std::vector<uint8_t> rgba((size_t)kW * (size_t)kH * 4u, 0);
    EXPECT_TRUE(stage.dawn->readback_rgba8(live->shared[slot], kW, kH,
                                           rgba.data()));
    return rgba;
  }
};

FrameDiff compare_frames(const std::vector<uint8_t>& a,
                         const std::vector<uint8_t>& b) {
  FrameDiff out;
  const size_t nPix = std::min(a.size(), b.size()) / 4u;
  if (nPix == 0) return out;
  std::vector<int> perPix;
  perPix.reserve(nPix);
  double sum = 0.0;
  for (size_t i = 0; i < nPix; ++i) {
    const int dr = std::abs((int)a[4 * i + 0] - (int)b[4 * i + 0]);
    const int dg = std::abs((int)a[4 * i + 1] - (int)b[4 * i + 1]);
    const int db = std::abs((int)a[4 * i + 2] - (int)b[4 * i + 2]);
    const int d = std::max({dr, dg, db});
    sum += (double)d;
    if (d > out.maxAbs) {
      out.maxAbs = d;
      out.maxR0 = a[4 * i + 0], out.maxG0 = a[4 * i + 1], out.maxB0 = a[4 * i + 2];
      out.maxR1 = b[4 * i + 0], out.maxG1 = b[4 * i + 1], out.maxB1 = b[4 * i + 2];
    }
    if (d > 3) ++out.changedPixels;
    perPix.push_back(d);
  }
  out.meanAbs = sum / (double)nPix;
  std::sort(perPix.begin(), perPix.end());
  out.p99Abs = (double)perPix[(size_t)(0.99 * (double)(nPix - 1))];
  return out;
}

Silhouette measure_silhouette(const std::vector<uint8_t>& rgba, int w, int h,
                              uint8_t bgR = 0xf8, uint8_t bgG = 0xfa,
                              uint8_t bgB = 0xfc) {
  Silhouette s;
  for (int y = 0; y < h; ++y) {
    for (int x = 0; x < w; ++x) {
      const size_t idx = ((size_t)y * (size_t)w + (size_t)x) * 4u;
      const int dr = std::abs((int)rgba[idx + 0] - (int)bgR);
      const int dg = std::abs((int)rgba[idx + 1] - (int)bgG);
      const int db = std::abs((int)rgba[idx + 2] - (int)bgB);
      if (std::max({dr, dg, db}) > 12) {
        s.minX = std::min(s.minX, x);
        s.minY = std::min(s.minY, y);
        s.maxX = std::max(s.maxX, x);
        s.maxY = std::max(s.maxY, y);
        ++s.pixelCount;
      }
    }
  }
  return s;
}

double mat3_diff(const math::mat3& a, const math::mat3& b) {
  double m = 0.0;
  for (int c = 0; c < 3; ++c)
    for (int r = 0; r < 3; ++r)
      m = std::max(m, std::abs(a[c][r] - b[c][r]));
  return m;
}

double mat4_diff(const math::mat4& a, const math::mat4& b) {
  double m = 0.0;
  for (int c = 0; c < 4; ++c)
    for (int r = 0; r < 4; ++r)
      m = std::max(m, std::abs(a[c][r] - b[c][r]));
  return m;
}

// Properties whose 0 value is intentionally structural/discrete or non-visual
// (e.g. opacity=0 hides the layer, scale_x=0 collapses width, time/ID/index).
const std::set<std::string>& non_continuity_params() {
  static const std::set<std::string> kSkip = {
      // Visibility / degenerate zero scale / layout-wrapping collapse
      "opacity", "scale_x", "scale_y", "size", "wide", "tall", "visible",
      "wrap_at", "line_spacing", "align",
      // Time / playback / sequence / IDs / counts
      "start", "duration", "begin", "speed", "time_remap", "frame_rate",
      "data_row", "cel", "order", "parent", "target", "copies", "stagger",
      "copy_on", "copy_on_offset", "connect", "connect_to", "connect_reach",
      "boolean_with", "morph_to", "morph_steps", "trail", "trail_length",
      "resample", "rough_seed", "rough_detail", "voxel", "zigzag_ridges",
      "zigzag_smooth", "dash", "dash_gap", "dash_offset", "head_size",
      "effect_mask_layer", "effect_opacity", "effect_background_opacity",
      "retime_in", "retime_out", "element_length", "element_at", "element_part",
      "parent_rotate", "parent_size", "roll_radius", "use_scene_lights",
      "copy_opacity_end", "avoid_pad", "text_bg_pad_x", "text_bg_pad_y",
      "text_bg_radius", "gradient_angle", "gradient_scale",
      "environment", "environment_rotate", "background_angle",
      "bevel_depth", "bevel_metallic", "bevel_roughness",
      "side_metallic", "side_roughness", "back_metallic", "back_roughness",
      "clear_coat_roughness", "anisotropy", "thickness", "sheen",
      "reflectance", "roughness", "ior", "dispersion", "swim", "dark", "vivid",
      "dissolve", "grain", "morph_1", "morph_2", "morph_3", "morph_4",
      "morph_5", "morph_6", "morph_7", "morph_8",
      // Camera / light params tested with dedicated ranges below
      "distance", "focal_length", "focus", "blur_level", "cone", "falloff",
      "sun_size", "sun_halo",
  };
  return kSkip;
}

bool is_non_continuity_param(const std::string& name) {
  return non_continuity_params().count(name) != 0;
}

double epsilon_for_param(const DocValue& v) {
  const std::string n = v.name;
  if (n == "stroke_width" || n == "clip_feather" || n == "dash" ||
      n == "letter_spacing")
    return 0.5;
  if (n == "perspective" || n == "depth_blur" || n == "aperture") return 0.5;
  if (n == "rotate" || n == "rotate_x" || n == "rotate_y" || n == "italic")
    return 0.5;
  if (n == "x" || n == "y" || n == "z") return 0.005;
  return 0.01;
}

// ============================================================================
// POLICE 1A: Schema-Driven Zero-to-Epsilon Continuity Across ALL Layer Kinds
// ============================================================================

TEST_F(InvariantPolice, SchemaSweep_ZeroToEpsilon_Shape) {
  PoliceRig rig;
  struct Setup {
    const char* label;
    const char* space;
    bool withLight;
    const char* strokeAlign;
  };
  const Setup setups[] = {
      {"shape_2d_nolight", "2d", false, "center"},
      {"shape_2d_light", "2d", true, "center"},
      {"shape_25d_nolight_center", "2.5d", false, "center"},
      {"shape_25d_nolight_outside", "2.5d", false, "outside"},
      {"shape_25d_light_center", "2.5d", true, "center"},
      {"shape_3d_nolight", "3d", false, "center"},
  };

  for (const Setup& st : setups) {
    for (const DocValue& v : doc_values) {
      if (v.words != nullptr || !v.moves) continue;
      if (!kind_in_list(v.kinds, "shape")) continue;
      if (v.low > 0.0 || v.high <= 0.0) continue;
      if (is_non_continuity_param(v.name)) continue;

      const double eps = epsilon_for_param(v);
      const std::string tag = std::string(st.label) + "/" + v.name;
      SCOPED_TRACE(tag);

      rig.ResetDoc();
      Doc& d = *rig.doc;
      if (st.withLight) {
        const int light = doc_add(d, "light", "sun");
        ASSERT_GT(light, 0);
        doc_set(d, light, "intensity", 2.0);
      }
      const int shape = doc_add(d, "shape", "rect");
      ASSERT_GT(shape, 0);
      doc_say(d, shape, "space", st.space);
      doc_say(d, shape, "fill", "a14e4f");
      doc_say(d, shape, "stroke", "56c8e8");
      doc_say(d, shape, "stroke_align", st.strokeAlign);
      doc_set(d, shape, "stroke_width", 12.0);
      doc_set(d, shape, "size", 0.75);
      // For clip_feather, attach an actual clip matte layer underneath.
      if (std::strcmp(v.name, "clip_feather") == 0) {
        const int matte = doc_add(d, "shape", "circle");
        doc_say(d, matte, "space", st.space);
        doc_say(d, matte, "fill", "ffffff");
        doc_set(d, matte, "size", 0.9);
        doc_set(d, matte, "order", 0.0);
        doc_set(d, shape, "order", 1.0);
        doc_set(d, shape, "clip", 1.0);
      }

      doc_set(d, shape, v.name, 0.0);
      const auto f0 = rig.Render(0.0);

      doc_set(d, shape, v.name, eps);
      const auto fPos = rig.Render(0.0);
      const FrameDiff dPos = compare_frames(f0, fPos);
      EXPECT_LT(dPos.p99Abs, 12.0)
          << tag << " (0 -> +" << eps << "): DISCONTINUOUS POP! mean="
          << dPos.meanAbs << " p99=" << dPos.p99Abs << " max=" << dPos.maxAbs
          << " changed=" << dPos.changedPixels
          << " sample=(" << dPos.maxR0 << "," << dPos.maxG0 << "," << dPos.maxB0
          << ")->(" << dPos.maxR1 << "," << dPos.maxG1 << "," << dPos.maxB1 << ")";

      if (v.low < 0.0 && std::strcmp(v.name, "scale_z") == 0) {
        doc_set(d, shape, v.name, -eps);
        const auto fNeg = rig.Render(0.0);
        const FrameDiff dNeg = compare_frames(f0, fNeg);
        EXPECT_LT(dNeg.p99Abs, 12.0)
            << tag << " (0 -> -" << eps << "): DISCONTINUOUS POP! mean="
            << dNeg.meanAbs << " p99=" << dNeg.p99Abs << " max=" << dNeg.maxAbs
            << " changed=" << dNeg.changedPixels;
      }
    }
  }
}

TEST_F(InvariantPolice, SchemaSweep_ZeroToEpsilon_ImageTextCameraLight) {
  PoliceRig rig;
  const std::string png = ensure_test_png();
  const std::string font = find_test_font();

  // 1) Image layer: stroke_width, round, scale_z, metallic, emissive, crop_*,
  //    clip_feather across 2d / 2.5d.
  for (const char* sp : {"2d", "2.5d"}) {
    for (const DocValue& v : doc_values) {
      if (v.words != nullptr || !v.moves) continue;
      if (!kind_in_list(v.kinds, "image")) continue;
      if (v.low > 0.0 || v.high <= 0.0) continue;
      if (is_non_continuity_param(v.name)) continue;

      const double eps = epsilon_for_param(v);
      const std::string tag = std::string("image_") + sp + "/" + v.name;
      SCOPED_TRACE(tag);
      rig.ResetDoc();
      Doc& d = *rig.doc;
      const int img = doc_add(d, "image", png.c_str());
      ASSERT_GT(img, 0);
      doc_say(d, img, "space", sp);
      doc_say(d, img, "stroke", "56c8e8");
      doc_set(d, img, "size", 0.75);
      if (std::strcmp(v.name, "clip_feather") == 0) {
        const int matte = doc_add(d, "shape", "circle");
        doc_say(d, matte, "space", sp);
        doc_say(d, matte, "fill", "ffffff");
        doc_set(d, matte, "order", 0.0);
        doc_set(d, img, "order", 1.0);
        doc_set(d, img, "clip", 1.0);
      }
      doc_set(d, img, v.name, 0.0);
      const auto f0 = rig.Render(0.0);
      doc_set(d, img, v.name, eps);
      const auto f1 = rig.Render(0.0);
      const FrameDiff diff = compare_frames(f0, f1);
      EXPECT_LT(diff.p99Abs, 12.0)
          << tag << " (0 -> " << eps << "): DISCONTINUOUS POP! mean="
          << diff.meanAbs << " p99=" << diff.p99Abs << " max=" << diff.maxAbs
          << " changed=" << diff.changedPixels;
    }
  }

  // 2) Text layer: scale_z, metallic, emissive, stroke_width, round, bloat,
  //    offset, italic across 2d / 2.5d.
  if (!font.empty()) {
    for (const char* sp : {"2d", "2.5d"}) {
      for (const char* param :
           {"scale_z", "metallic", "emissive", "stroke_width", "italic"}) {
        const std::string tag = std::string("text_") + sp + "/" + param;
        SCOPED_TRACE(tag);
        rig.ResetDoc();
        Doc& d = *rig.doc;
        const int txt = doc_add(d, "text", font.c_str());
        ASSERT_GT(txt, 0);
        doc_say(d, txt, "space", sp);
        doc_say(d, txt, "text", "AB");
        doc_say(d, txt, "fill", "a14e4f");
        doc_say(d, txt, "stroke", "56c8e8");
        doc_set(d, txt, "size", 0.6);
        const double eps =
            (std::strcmp(param, "stroke_width") == 0 ||
             std::strcmp(param, "italic") == 0)
                ? 0.5
                : 0.01;
        doc_set(d, txt, param, 0.0);
        const auto f0 = rig.Render(0.0);
        doc_set(d, txt, param, eps);
        const auto f1 = rig.Render(0.0);
        const FrameDiff diff = compare_frames(f0, f1);
        EXPECT_LT(diff.p99Abs, 12.0)
            << tag << " (0 -> " << eps << "): DISCONTINUOUS POP! mean="
            << diff.meanAbs << " p99=" << diff.p99Abs << " max=" << diff.maxAbs
            << " changed=" << diff.changedPixels;
      }
    }
  }

  // 3) Camera layer: perspective (0 -> 0.5 and 99.5 -> 100), depth_blur (0 -> 0.5),
  //    aperture (0 -> 0.5), shift_x/y (0 -> 0.005).
  struct CamCheck {
    const char* label;
    const char* param;
    double a;
    double b;
  };
  const CamCheck camChecks[] = {
      {"cam_perspective_low", "perspective", 0.0, 0.5},
      {"cam_perspective_high", "perspective", 99.5, 100.0},
      {"cam_depth_blur", "depth_blur", 0.0, 0.5},
      {"cam_aperture", "aperture", 0.0, 0.5},
      {"cam_shift_x", "shift_x", 0.0, 0.005},
      {"cam_shift_y", "shift_y", 0.0, 0.005},
  };
  for (const CamCheck& cc : camChecks) {
    SCOPED_TRACE(cc.label);
    rig.ResetDoc();
    Doc& d = *rig.doc;
    const int cam = doc_add(d, "camera", "camera");
    const int shape = doc_add(d, "shape", "rect");
    ASSERT_GT(cam, 0);
    ASSERT_GT(shape, 0);
    doc_say(d, shape, "space", "3d");
    doc_say(d, shape, "fill", "a14e4f");
    doc_set(d, shape, "size", 0.7);
    doc_set(d, shape, "z", -0.5);
    doc_set(d, cam, cc.param, cc.a);
    const auto fA = rig.Render(0.0);
    doc_set(d, cam, cc.param, cc.b);
    const auto fB = rig.Render(0.0);
    const FrameDiff diff = compare_frames(fA, fB);
    EXPECT_LT(diff.p99Abs, 12.0)
        << cc.label << " (" << cc.a << " -> " << cc.b
        << "): DISCONTINUOUS POP! mean=" << diff.meanAbs
        << " p99=" << diff.p99Abs << " max=" << diff.maxAbs
        << " changed=" << diff.changedPixels;
  }

  // 4) Light layer: intensity 0 -> 0.01 on lit 2.5d shape.
  {
    SCOPED_TRACE("light_intensity_0_to_eps");
    rig.ResetDoc();
    Doc& d = *rig.doc;
    const int light = doc_add(d, "light", "sun");
    const int shape = doc_add(d, "shape", "rect");
    doc_say(d, shape, "space", "2.5d");
    doc_say(d, shape, "fill", "a14e4f");
    doc_set(d, shape, "size", 0.75);
    doc_set(d, light, "intensity", 0.0);
    const auto f0 = rig.Render(0.0);
    doc_set(d, light, "intensity", 0.01);
    const auto f1 = rig.Render(0.0);
    const FrameDiff diff = compare_frames(f0, f1);
    EXPECT_LT(diff.p99Abs, 12.0)
        << "light intensity 0 -> 0.01 pop! mean=" << diff.meanAbs
        << " p99=" << diff.p99Abs << " max=" << diff.maxAbs;
  }
}

// ============================================================================
// POLICE 1B: Keyframed Zero Must Match Static Zero Across ALL Schema Params
// ============================================================================

TEST_F(InvariantPolice, SchemaSweep_KeyframedZeroMatchesStaticZero) {
  PoliceRig rig;
  struct KSetup {
    const char* label;
    const char* space;
    bool withLight;
  };
  const KSetup setups[] = {
      {"2d_light", "2d", true},
      {"25d_nolight", "2.5d", false},
      {"3d_nolight", "3d", false},
  };
  for (const KSetup& st : setups) {
    for (const DocValue& v : doc_values) {
      if (v.words != nullptr || !v.moves) continue;
      if (!kind_in_list(v.kinds, "shape")) continue;
      if (v.low > 0.0 || v.high <= 0.0) continue;
      if (is_non_continuity_param(v.name)) continue;

      const std::string tag = std::string(st.label) + "/" + v.name;
      SCOPED_TRACE(tag);
      rig.ResetDoc();
      Doc& d = *rig.doc;
      if (st.withLight) {
        const int light = doc_add(d, "light", "sun");
        ASSERT_GT(light, 0);
      }
      const int shape = doc_add(d, "shape", "rect");
      ASSERT_GT(shape, 0);
      doc_say(d, shape, "space", st.space);
      doc_say(d, shape, "fill", "a14e4f");
      doc_say(d, shape, "stroke", "56c8e8");
      doc_set(d, shape, "stroke_width", 12.0);
      doc_set(d, shape, "size", 0.75);
      doc_set(d, shape, v.name, 0.0);
      const auto fStatic = rig.Render(0.0);

      ASSERT_TRUE(doc_key(d, shape, v.name, 0.0, 0.0));
      ASSERT_TRUE(doc_key(d, shape, v.name, 1.0, 0.0));
      const auto fKeyed = rig.Render(0.0);

      const FrameDiff diff = compare_frames(fStatic, fKeyed);
      EXPECT_LE(diff.maxAbs, 2)
          << tag << ": keyframed 0 != static 0! mean=" << diff.meanAbs
          << " p99=" << diff.p99Abs << " max=" << diff.maxAbs
          << " changed=" << diff.changedPixels;
    }
  }

  // Animated scale_z (0.0 at t=0 -> 2.0 at t=1) must match static scale_z=0.0 at t=0.
  {
    SCOPED_TRACE("animated_scale_z_zero_matches_static_zero");
    rig.ResetDoc();
    Doc& d = *rig.doc;
    const int shape = doc_add(d, "shape", "circle");
    ASSERT_GT(shape, 0);
    doc_say(d, shape, "space", "2.5d");
    doc_say(d, shape, "fill", "3b82f6");
    doc_say(d, shape, "stroke", "ef4444");
    doc_set(d, shape, "stroke_width", 14.0);
    doc_set(d, shape, "size", 0.8);
    doc_set(d, shape, "scale_z", 0.0);
    const auto fStatic = rig.Render(0.0);

    ASSERT_TRUE(doc_key(d, shape, "scale_z", 0.0, 0.0));
    ASSERT_TRUE(doc_key(d, shape, "scale_z", 1.0, 2.0));
    const auto fAnimZero = rig.Render(0.0);
    const FrameDiff diff = compare_frames(fStatic, fAnimZero);
    EXPECT_LE(diff.maxAbs, 2)
        << "Animated scale_z (0->2) at t=0 diverged from static 0! max=" << diff.maxAbs;
  }
}

// ============================================================================
// POLICE 1C: Live Drag (doc_hold + doc_carry) Must Match Committed (doc_set)
// ============================================================================

TEST_F(InvariantPolice, LiveDragMatchesCommitted_AllCoreControls) {
  PoliceRig rig;
  struct DragCase {
    const char* space;
    const char* param;
    double target;
  };
  const DragCase cases[] = {
      {"2.5d", "scale_z", -3.0},
      {"2.5d", "scale_z", 2.0},
      {"2d", "scale_z", 2.0},
      {"2.5d", "metallic", 0.8},
      {"2.5d", "emissive", 1.5},
      {"2.5d", "bloat", 1.2},
      {"2.5d", "offset", 0.25},
      {"2.5d", "round", 0.25},
      {"2.5d", "stroke_width", 20.0},
      {"2.5d", "rotate_x", 35.0},
      {"2.5d", "rotate_y", 35.0},
      {"2.5d", "rotate", 45.0},
      {"2.5d", "opacity", 0.5},
      {"2.5d", "crop_left", 0.3},
  };
  for (const DragCase& c : cases) {
    const std::string tag = std::string(c.space) + "/" + c.param;
    SCOPED_TRACE(tag);
    rig.ResetDoc();
    Doc& d = *rig.doc;
    const int shape = doc_add(d, "shape", "rect");
    ASSERT_GT(shape, 0);
    doc_say(d, shape, "space", c.space);
    doc_say(d, shape, "fill", "a14e4f");
    doc_say(d, shape, "stroke", "56c8e8");
    doc_set(d, shape, "stroke_width", 8.0);
    doc_set(d, shape, "size", 0.75);
    doc_set(d, shape, "rotate_x", 20.0);
    doc_set(d, shape, "rotate_y", 20.0);
    rig.Render(0.0);

    ASSERT_TRUE(doc_hold(d, shape));
    ASSERT_TRUE(doc_carry(d, c.param, c.target, 0.0));
    const auto fLive = rig.Render(0.0, /*doMatch=*/false);
    ASSERT_TRUE(doc_let_go(d, false));

    ASSERT_TRUE(doc_set(d, shape, c.param, c.target));
    const auto fCommitted = rig.Render(0.0, /*doMatch=*/true);

    const FrameDiff diff = compare_frames(fLive, fCommitted);
    EXPECT_LE(diff.maxAbs, 2)
        << tag << ": live drag != committed! mean=" << diff.meanAbs
        << " max=" << diff.maxAbs << " changed=" << diff.changedPixels;
  }
}

// ============================================================================
// POLICE 2: Exhaustive No-Silent-Clipping Matrix (Path Ops + Stroke + Grad +
//           Bevel + Extrusion + Text)
// ============================================================================

TEST_F(InvariantPolice, NoSilentClipping_ExhaustiveMatrix) {
  PoliceRig rig;
  struct ClipCase {
    const char* label;
    const char* form;
    const char* fill;
    const char* strokeAlign;
    const char* pathOp;
    const char* opParam;
    double opVal;
    double scaleZ;
    const char* bevel;
  };
  const ClipCase cases[] = {
      {"rect_bloat_outside_neg", "rect", "a14e4f", "outside", "bloat", "bloat",
       1.4, -5.5, ""},
      {"rect_bloat_outside_pos", "rect", "a14e4f", "outside", "bloat", "bloat",
       1.4, 2.0, ""},
      {"rect_bloat_center_pos", "rect", "a14e4f", "center", "bloat", "bloat",
       1.4, 2.0, ""},
      {"rect_bloat_inside_pos", "rect", "a14e4f", "inside", "bloat", "bloat",
       1.4, 2.0, ""},
      {"rect_offset_outside_pos", "rect", "a14e4f", "outside", "offset",
       "offset", 0.35, 2.0, ""},
      {"rect_zigzag_outside_pos", "rect", "a14e4f", "outside", "zigzag",
       "zigzag", 0.25, 2.0, ""},
      {"rect_bloat_bevel_convex", "rect", "a14e4f", "center", "bloat", "bloat",
       1.4, 2.0, "convex"},
      {"rect_bloat_bevel_angular", "rect", "a14e4f", "outside", "bloat",
       "bloat", 1.4, 2.0, "angular"},
      {"rect_bloat_gradient_scalez", "rect", "ff3366,3366ff", "center", "bloat",
       "bloat", 1.4, 2.0, ""},
      {"star_bloat_outside_scalez", "star", "a14e4f", "outside", "bloat",
       "bloat", 1.2, 2.0, ""},
      {"circle_offset_outside_scalez", "circle", "a14e4f", "outside", "offset",
       "offset", 0.3, 2.0, ""},
  };

  for (const ClipCase& c : cases) {
    SCOPED_TRACE(c.label);
    rig.ResetDoc();
    Doc& d = *rig.doc;
    const int shape = doc_add(d, "shape", c.form);
    ASSERT_GT(shape, 0);
    doc_say(d, shape, "space", "2.5d");
    doc_say(d, shape, "fill", c.fill);
    doc_say(d, shape, "stroke", "56c8e8");
    doc_say(d, shape, "stroke_align", c.strokeAlign);
    doc_set(d, shape, "stroke_width", 22.0);
    if (std::strcmp(c.form, "rect") == 0) {
      doc_set(d, shape, "points", 4.2);
      doc_set(d, shape, "inner", 0.0);
    }
    doc_say(d, shape, "path_ops", c.pathOp);
    doc_set(d, shape, c.opParam, c.opVal);
    if (std::strcmp(c.opParam, "zigzag") == 0) {
      doc_set(d, shape, "zigzag_ridges", 6.0);
    }
    if (c.bevel[0] != '\0') doc_say(d, shape, "bevel", c.bevel);
    doc_set(d, shape, "size", 0.32);

    doc_set(d, shape, "scale_z", 0.0);
    const auto fFlat = rig.Render(0.0);
    const Silhouette sFlat =
        measure_silhouette(fFlat, PoliceRig::kW, PoliceRig::kH);
    ASSERT_GT(sFlat.pixelCount, 80) << c.label << ": reference invisible";
    ASSERT_GT(sFlat.minX, 4) << c.label << ": ref touches left edge";
    ASSERT_LT(sFlat.maxX, PoliceRig::kW - 5) << c.label << ": ref right edge";
    ASSERT_GT(sFlat.minY, 4) << c.label << ": ref top edge";
    ASSERT_LT(sFlat.maxY, PoliceRig::kH - 5) << c.label << ": ref bottom edge";

    doc_set(d, shape, "scale_z", c.scaleZ);
    const auto fThick = rig.Render(0.0);
    const Silhouette sThick =
        measure_silhouette(fThick, PoliceRig::kW, PoliceRig::kH);

    EXPECT_GE(sThick.width(), sFlat.width() - 4)
        << c.label << ": SILENT H-CLIP! flatW=" << sFlat.width()
        << " thickW=" << sThick.width() << " flatPx=" << sFlat.pixelCount
        << " thickPx=" << sThick.pixelCount;
    EXPECT_GE(sThick.height(), sFlat.height() - 4)
        << c.label << ": SILENT V-CLIP! flatH=" << sFlat.height()
        << " thickH=" << sThick.height() << " flatPx=" << sFlat.pixelCount
        << " thickPx=" << sThick.pixelCount;
    EXPECT_GE(sThick.pixelCount, (int)(0.85 * sFlat.pixelCount))
        << c.label << ": SILENT AREA LOSS! flatPx=" << sFlat.pixelCount
        << " thickPx=" << sThick.pixelCount;
  }

  // Also check Text with outside stroke + scale_z != 0!
  const std::string font = find_test_font();
  if (!font.empty()) {
    SCOPED_TRACE("text_outside_stroke_scalez");
    rig.ResetDoc();
    Doc& d = *rig.doc;
    const int txt = doc_add(d, "text", font.c_str());
    ASSERT_GT(txt, 0);
    doc_say(d, txt, "space", "2.5d");
    doc_say(d, txt, "text", "M");
    doc_say(d, txt, "fill", "a14e4f");
    doc_say(d, txt, "stroke", "56c8e8");
    doc_say(d, txt, "stroke_align", "outside");
    doc_set(d, txt, "stroke_width", 28.0);
    doc_set(d, txt, "size", 0.35);

    doc_set(d, txt, "scale_z", 0.0);
    const auto fFlat = rig.Render(0.0);
    const Silhouette sFlat =
        measure_silhouette(fFlat, PoliceRig::kW, PoliceRig::kH);
    ASSERT_GT(sFlat.pixelCount, 50);

    doc_set(d, txt, "scale_z", 2.0);
    const auto fThick = rig.Render(0.0);
    const Silhouette sThick =
        measure_silhouette(fThick, PoliceRig::kW, PoliceRig::kH);
    EXPECT_GE(sThick.width(), sFlat.width() - 4)
        << "text_outside_stroke_scalez: SILENT H-CLIP! flatW=" << sFlat.width()
        << " thickW=" << sThick.width();
    EXPECT_GE(sThick.height(), sFlat.height() - 4)
        << "text_outside_stroke_scalez: SILENT V-CLIP! flatH=" << sFlat.height()
        << " thickH=" << sThick.height();
  }
}

// ============================================================================
// POLICE 3: Space Semantics & View Invariance (2D / 2.5D Billboard / 3D)
// ============================================================================

TEST_F(InvariantPolice, SpaceSemanticsAndEditViewInvariance) {
  PoliceRig rig;
  Doc& d = *rig.doc;

  const int cam = doc_add(d, "camera", "camera");
  ASSERT_GT(cam, 0);
  doc_set(d, cam, "rotate_x", 20.0);
  doc_set(d, cam, "rotate_y", 45.0);

  const int layer25 = doc_add(d, "shape", "rect");
  const int layer3d = doc_add(d, "shape", "rect");
  const int layer2d = doc_add(d, "shape", "rect");
  ASSERT_GT(layer25, 0);
  ASSERT_GT(layer3d, 0);
  ASSERT_GT(layer2d, 0);

  doc_say(d, layer25, "space", "2.5d");
  doc_set(d, layer25, "scale_z", -2.5);
  doc_set(d, layer25, "rotate_x", 15.0);
  doc_set(d, layer25, "rotate_y", 25.0);
  doc_say(d, layer25, "fill", "a14e4f");

  doc_say(d, layer3d, "space", "3d");
  doc_set(d, layer3d, "scale_z", -2.5);
  doc_set(d, layer3d, "rotate_x", 15.0);
  doc_set(d, layer3d, "rotate_y", 25.0);
  doc_say(d, layer3d, "fill", "3b82f6");
  doc_set(d, layer3d, "x", 1.2);

  doc_say(d, layer2d, "space", "2d");
  doc_say(d, layer2d, "fill", "10b981");
  doc_set(d, layer2d, "x", -1.2);

  // Camera View only (working_camera OFF).
  d.working_camera.asked = false;
  rig.Render(0.0);
  const math::mat3 filmRot = stage_cam_model(rig.stage.film).upperLeft();
  const math::mat3 facingCamView = d.camera.facing.upperLeft();
  const math::mat4 place25CamView = doc_place(d, layer25, 0.0);
  const math::mat4 place3dCamView = doc_place(d, layer3d, 0.0);

  double frame2dCamA[8] = {};
  ASSERT_TRUE(doc_frame(d, layer2d, 0.0, frame2dCamA));

  EXPECT_LT(mat3_diff(facingCamView, filmRot), 1e-4)
      << "2.5D camera.facing must match film camera orientation";
  EXPECT_GT(mat4_diff(place25CamView, place3dCamView), 0.1)
      << "2.5D Billboard must orient with rotated camera";

  // Rotate camera further: 2D stays pinned to same screen pixel; 3D stays
  // world-fixed; 2.5D rotates with camera.
  doc_set(d, cam, "rotate_y", 75.0);
  rig.Render(0.0);
  double frame2dCamB[8] = {};
  ASSERT_TRUE(doc_frame(d, layer2d, 0.0, frame2dCamB));
  EXPECT_NEAR(frame2dCamA[0], frame2dCamB[0], 1.5)
      << "2D layer must stay pinned to Camera View X when camera rotates";
  EXPECT_NEAR(frame2dCamA[1], frame2dCamB[1], 1.5)
      << "2D layer must stay pinned to Camera View Y when camera rotates";
  EXPECT_LT(mat4_diff(doc_place(d, layer3d, 0.0), place3dCamView), 1e-4)
      << "3D layer must stay world-fixed when camera rotates";
  EXPECT_GT(mat4_diff(doc_place(d, layer25, 0.0), place25CamView), 0.1)
      << "2.5D Billboard must track camera rotation";

  // Restore rotate_y=45, then turn ON Edit View / Two Views.
  doc_set(d, cam, "rotate_y", 45.0);
  d.working_camera.asked = true;
  rig.Render(0.0);
  const math::mat3 facingEditView = d.camera.facing.upperLeft();
  const math::mat4 place25EditView = doc_place(d, layer25, 0.0);
  const math::mat4 place3dEditView = doc_place(d, layer3d, 0.0);

  EXPECT_LT(mat3_diff(facingEditView, filmRot), 1e-4)
      << "SILENT 2.5D SUPPRESSION IN EDIT VIEW: d.camera.facing was wiped!";
  EXPECT_LT(mat4_diff(place25EditView, place25CamView), 1e-4)
      << "SILENT 2.5D -> 3D FALLBACK IN EDIT VIEW: 2.5D transform changed!";
  EXPECT_LT(mat4_diff(place3dEditView, place3dCamView), 1e-4)
      << "3D layer transform must not change when Edit View is opened";
}

// ============================================================================
// POLICE 4: No Silent Feature Drop Across Combinations + Zero Runtime Errors
// ============================================================================

TEST_F(InvariantPolice, NoSilentFeatureDrop_ExtrudedFeaturesStayActive) {
  PoliceRig rig;
  const uint64_t errBefore = runtime_error_count();

  // 1) stroke_align (inside vs center vs outside) must visibly differ even
  //    when scale_z != 0!
  {
    SCOPED_TRACE("stroke_align_distinct_under_scale_z");
    rig.ResetDoc();
    Doc& d = *rig.doc;
    const int shape = doc_add(d, "shape", "rect");
    doc_say(d, shape, "space", "2.5d");
    doc_say(d, shape, "fill", "a14e4f");
    doc_say(d, shape, "stroke", "56c8e8");
    doc_set(d, shape, "stroke_width", 40.0);
    doc_set(d, shape, "size", 0.5);
    doc_set(d, shape, "scale_z", 2.0);

    doc_say(d, shape, "stroke_align", "inside");
    const auto fIn = rig.Render(0.0);
    doc_say(d, shape, "stroke_align", "center");
    const auto fMid = rig.Render(0.0);
    doc_say(d, shape, "stroke_align", "outside");
    const auto fOut = rig.Render(0.0);

    const Silhouette sIn = measure_silhouette(fIn, PoliceRig::kW, PoliceRig::kH);
    const Silhouette sMid =
        measure_silhouette(fMid, PoliceRig::kW, PoliceRig::kH);
    const Silhouette sOut =
        measure_silhouette(fOut, PoliceRig::kW, PoliceRig::kH);
    EXPECT_GT(compare_frames(fIn, fMid).changedPixels, 20)
        << "stroke_align=inside silently collapsed to center under scale_z!=0";
    EXPECT_GT(compare_frames(fMid, fOut).changedPixels, 20)
        << "stroke_align=outside silently collapsed to center under scale_z!=0";
    EXPECT_GE(sOut.width(), sMid.width())
        << "outside stroke silhouette shrank smaller than center under scale_z!=0! "
        << "inW=" << sIn.width() << " midW=" << sMid.width()
        << " outW=" << sOut.width();
  }

  // 2) Gradient fill must remain visibly multi-colored under scale_z != 0.
  {
    SCOPED_TRACE("gradient_preserved_under_scale_z");
    rig.ResetDoc();
    Doc& d = *rig.doc;
    const int shape = doc_add(d, "shape", "rect");
    doc_say(d, shape, "space", "2.5d");
    doc_say(d, shape, "fill", "ff0000,0000ff");
    doc_say(d, shape, "stroke", "");
    doc_set(d, shape, "size", 0.7);
    doc_set(d, shape, "scale_z", 2.0);
    const auto fGrad = rig.Render(0.0);

    doc_say(d, shape, "fill", "ff0000");
    const auto fSolid = rig.Render(0.0);
    EXPECT_GT(compare_frames(fGrad, fSolid).changedPixels, 100)
        << "gradient fill was silently dropped under scale_z != 0";
  }

  // 3) 2.5D + 3D extrusion + 3D rotation + 3D lighting must all remain active
  //    simultaneously without silent fallback.
  {
    SCOPED_TRACE("25d_allows_3d_extrude_rotate_light");
    rig.ResetDoc();
    Doc& d = *rig.doc;
    const int light = doc_add(d, "light", "sun");
    doc_set(d, light, "intensity", 3.0);
    doc_set(d, light, "rotate_x", -40.0);
    doc_set(d, light, "rotate_y", 30.0);

    const int shape = doc_add(d, "shape", "rect");
    doc_say(d, shape, "space", "2.5d");
    doc_say(d, shape, "fill", "ffffff");
    doc_set(d, shape, "size", 0.6);
    doc_set(d, shape, "rotate_x", 30.0);
    doc_set(d, shape, "rotate_y", 35.0);
    doc_set(d, shape, "scale_z", 0.0);
    const auto fFlat = rig.Render(0.0);

    doc_set(d, shape, "scale_z", 3.0);
    const auto fExtruded = rig.Render(0.0);
    EXPECT_GT(compare_frames(fFlat, fExtruded).changedPixels, 100)
        << "2.5D must preserve 3D extrusion when scale_z != 0";
  }

  // 4) fill_media on shape must render non-empty texture via Graphite
  //    ImageProvider (never silently drop drawImageRect).
  {
    SCOPED_TRACE("shape_fill_media_renders_via_graphite");
    rig.ResetDoc();
    Doc& d = *rig.doc;
    const std::string png = ensure_test_png();
    const int shape = doc_add(d, "shape", "rect");
    doc_say(d, shape, "space", "2.5d");
    doc_say(d, shape, "fill", "ffffff");
    doc_say(d, shape, "fill_media", png.c_str());
    doc_say(d, shape, "stroke", "");
    doc_set(d, shape, "size", 0.7);
    const auto fMedia = rig.Render(0.0);
    const Silhouette sMedia =
        measure_silhouette(fMedia, PoliceRig::kW, PoliceRig::kH);
    EXPECT_GT(sMedia.pixelCount, 400)
        << "shape fill_media was silently dropped by Skia Graphite!";
  }

  // 5) 3D solid (cube) continuity across metallic/emissive/clear_coat 0 -> eps
  //    and keyframed 0 == static 0.
  {
    SCOPED_TRACE("solid_cube_continuity_and_keyframed_zero");
    for (const char* param : {"metallic", "emissive", "clear_coat"}) {
      SCOPED_TRACE(param);
      rig.ResetDoc();
      Doc& d = *rig.doc;
      const int light = doc_add(d, "light", "sun");
      doc_set(d, light, "intensity", 2.0);
      const int cube = doc_add(d, "solid", "cube");
      doc_say(d, cube, "space", "3d");
      doc_say(d, cube, "fill", "a14e4f");
      doc_set(d, cube, "size", 0.6);
      doc_set(d, cube, param, 0.0);
      const auto f0 = rig.Render(0.0);
      doc_set(d, cube, param, 0.01);
      const auto fEps = rig.Render(0.0);
      const FrameDiff dEps = compare_frames(f0, fEps);
      EXPECT_LT(dEps.p99Abs, 12.0)
          << "solid cube " << param << " 0 -> 0.01 pop! p99=" << dEps.p99Abs
          << " max=" << dEps.maxAbs;

      doc_key(d, cube, param, 0.0, 0.0);
      doc_key(d, cube, param, 1.0, 0.0);
      const auto fKey0 = rig.Render(0.0);
      EXPECT_LE(compare_frames(f0, fKey0).maxAbs, 2)
          << "solid cube keyframed 0 != static 0 for " << param;
    }
  }

  EXPECT_EQ(runtime_error_count(), errBefore)
      << last_runtime_error().runtime << ": " << last_runtime_error().message;
}

TEST_F(InvariantPolice, MetaPolice_ExemptionListMatchesSchema) {
  std::set<std::string> schemaNames;
  for (const DocValue& v : doc_values) schemaNames.insert(v.name);
  for (const std::string& name : non_continuity_params()) {
    EXPECT_TRUE(schemaNames.count(name) != 0)
        << "Stale exemption in is_non_continuity_param: '" << name
        << "' does not exist in doc_values[]";
  }
}

// ============================================================================
// INVARIANT 5: Stage (Desk / Edit View / Two Views) vs Camera View vs Export
//   A) Rendering the same composition at different output heights (preview vs
//      export) must preserve identical stroke-to-fill ratios (no s.h leak into
//      comp-pixel units).
//   B) Rendering a 2.5D/3D stroked shape + text in Stage (live->desk, zoomed,
//      working_camera / Two Views, alongside a 3D extruded shape + active
//      Camera) must preserve the same stroke-to-fill ratio as Camera View /
//      Export — no 3x-5x stroke inflation or swallowed fills in Stage.
// ============================================================================
TEST_F(InvariantPolice, StageVsCameraViewAndExportParity) {
  const uint64_t errBefore = runtime_error_count();

  // Helper: count red-stroke vs light-blue-fill pixels (flower) in an RGBA frame.
  struct StrokeFillRatio {
    int strokePx = 0;
    int fillPx = 0;
    double ratio() const {
      return fillPx > 0 ? (double)strokePx / (double)fillPx : -1.0;
    }
  };
  auto measure_flower = [](const std::vector<uint8_t>& rgba, int w, int h) {
    StrokeFillRatio out;
    for (int i = 0; i < w * h; ++i) {
      const int r = rgba[(size_t)i * 4 + 0];
      const int g = rgba[(size_t)i * 4 + 1];
      const int b = rgba[(size_t)i * 4 + 2];
      const int a = rgba[(size_t)i * 4 + 3];
      if (a < 200) continue;
      // Red stroke #e84545 -> high R, low G/B
      if (r > 180 && g < 120 && b < 120) ++out.strokePx;
      // Blue-grey fill #cbd5e1 (distinct from white #f8fafc and grey veil)
      else if (b > r + 10 && b > 170 && r < 225 && g > 175)
        ++out.fillPx;
    }
    return out;
  };

  auto build_scene = [](Doc& d, bool withCameraAndExtrude) {
    doc_say(d, 0, "behind", "colour");
    doc_say(d, 0, "background", "f8fafc");
    doc_set(d, 0, "wide", 1920.0);
    doc_set(d, 0, "high", 1080.0);
    if (withCameraAndExtrude) {
      const int gear = doc_add(d, "shape", "rect");
      doc_say(d, gear, "space", "3d");
      doc_say(d, gear, "fill", "04060d");
      doc_say(d, gear, "stroke", "808080");
      doc_say(d, gear, "stroke_align", "center");
      doc_set(d, gear, "stroke_width", 14.57);
      doc_set(d, gear, "scale_z", -5.527);
      doc_set(d, gear, "size", 1.58);
      doc_set(d, gear, "wide", 1.21);
      doc_set(d, gear, "x", -5.84);
      doc_set(d, gear, "y", 1.34);
      doc_set(d, gear, "rotate", -1277.0);
      doc_set(d, gear, "rotate_x", 171.8);
      doc_set(d, gear, "rotate_y", 552.8);

      const int cam = doc_add(d, "camera", "camera");
      doc_set(d, cam, "focus", 2.62);
      doc_set(d, cam, "x", -3.3);
      doc_set(d, cam, "y", 0.9);
      doc_set(d, cam, "z", 0.95);
      doc_set(d, cam, "rotate_x", 12.0);
      doc_set(d, cam, "rotate_y", 198.0);
    }

    const int flower = doc_add(d, "shape", "rect");
    doc_say(d, flower, "space", "2.5d");
    doc_say(d, flower, "fill", "cbd5e1");
    doc_say(d, flower, "stroke", "e84545");
    doc_say(d, flower, "stroke_align", "outside");
    doc_say(d, flower, "path_ops", "bloat");
    doc_set(d, flower, "stroke_width", 29.14);
    doc_set(d, flower, "bloat", 1.4214);
    doc_set(d, flower, "points", 4.2168);
    doc_set(d, flower, "wide", 1.2121);
    doc_set(d, flower, "size", 1.5825);
    doc_set(d, flower, "scale_x", 0.6137);
    doc_set(d, flower, "scale_y", 0.6137);
    doc_set(d, flower, "scale_z", 0.0);
    if (withCameraAndExtrude) {
      doc_set(d, flower, "x", -1.96);
      doc_set(d, flower, "y", -0.47);
      doc_set(d, flower, "rotate", -1417.8);
      doc_set(d, flower, "rotate_x", 196.87);
      doc_set(d, flower, "rotate_y", 582.11);
    }
    return flower;
  };

  // --- A) Resolution independence: 320x180 vs 640x360 vs 1280x720 ---
  {
    SCOPED_TRACE("resolution_independence_preview_vs_export");
    auto render_at_res = [&](int w, int h) -> StrokeFillRatio {
      Stage& s = stage_pool().acquire(w, h);
      EXPECT_NE(s.dawn, nullptr);
      Doc* d = doc_open(s, ":memory:");
      build_scene(*d, false);
      s.now = 0.0;
      EXPECT_TRUE(doc_match(*d)) << d->error;
      doc_evaluate(*d, 0.0);
      std::vector<uint8_t> rgba((size_t)w * (size_t)h * 4u, 0);
      EXPECT_TRUE(draw(s, &rgba, true));
      const auto r = measure_flower(rgba, w, h);
      doc_teardown(*d);
      doc_close_file(*d);
      delete d;
      StagePool::reset(s);
      return r;
    };
    const auto rLow = render_at_res(320, 180);
    const auto rMid = render_at_res(640, 360);
    const auto rHi = render_at_res(1280, 720);
    ASSERT_GT(rLow.fillPx, 50) << "low-res flower fill missing";
    ASSERT_GT(rMid.fillPx, 200) << "mid-res flower fill missing";
    ASSERT_GT(rHi.fillPx, 800) << "hi-res flower fill missing";
    EXPECT_NEAR(rLow.ratio(), rHi.ratio(), 0.25 * std::max(0.2, rHi.ratio()))
        << "Stroke/fill ratio diverged across resolutions! low(320x180)="
        << rLow.ratio() << " (s=" << rLow.strokePx << " f=" << rLow.fillPx
        << ") mid(640x360)=" << rMid.ratio() << " (s=" << rMid.strokePx
        << " f=" << rMid.fillPx << ") hi(1280x720)=" << rHi.ratio()
        << " (s=" << rHi.strokePx << " f=" << rHi.fillPx << ")";
  }

  // --- B) Two Views: Stage (live->desk, workingView, zoomed 0.22x) vs Camera View ---
  {
    SCOPED_TRACE("stage_desk_working_view_vs_camera_view");
    const int compW = 960, compH = 540;
    const int deskW = 720, deskH = 600;
    Stage& s = stage_pool().acquire(compW, compH);
    ASSERT_NE(s.dawn, nullptr);
    Doc* d = doc_open(s, ":memory:");
    build_scene(*d, true);

    Live* live = live_open(s, (uint32_t)compW, (uint32_t)compH);
    ASSERT_NE(live, nullptr);
    live->desk = live_open(s, (uint32_t)deskW, (uint32_t)deskH);
    ASSERT_NE(live->desk, nullptr);

    // 1) Render Stage (desk + workingView + zoomed out like 22% in Two Views).
    d->working_camera.asked = true;
    d->working_camera.position[0] = 0.0;
    d->working_camera.position[1] = 0.0;
    d->working_camera.position[2] = 1.0;
    d->working_camera.focus[0] = -2.0;
    d->working_camera.focus[1] = 0.0;
    d->working_camera.focus[2] = 0.0;
    s.desk.w = (uint32_t)deskW;
    s.desk.h = (uint32_t)deskH;
    s.desk.scale = 0.44;  // matches 22% of 1920 at compW=960
    s.desk.x = 0.5 * (deskW - compW * s.desk.scale);
    s.desk.y = 0.5 * (deskH - compH * s.desk.scale);
    s.desk.point = 1.0;
    s.desk.workingView = true;

    s.now = 0.0;
    ASSERT_TRUE(doc_match(*d)) << d->error;
    doc_evaluate(*d, 0.0);
    live_draw(s, live);
    s.dawn->wait_idle();
    const int deskSlot = (live->desk->next + Live::N - 1) % Live::N;
    std::vector<uint8_t> rgbaDesk((size_t)deskW * (size_t)deskH * 4u, 0);
    ASSERT_TRUE(s.dawn->readback_rgba8(live->desk->shared[deskSlot], deskW,
                                       deskH, rgbaDesk.data()));
    const auto rDesk = measure_flower(rgbaDesk, deskW, deskH);

    // 2) Render Camera View (workingView OFF, desk OFF — exact live_camera sequence).
    d->working_camera.asked = false;
    s.desk.workingView = false;
    s.desk.w = 0;
    doc_evaluate(*d, 0.0);
    live_draw(s, live);
    s.dawn->wait_idle();
    const int camSlot = (live->next + Live::N - 1) % Live::N;
    std::vector<uint8_t> rgbaCam((size_t)compW * (size_t)compH * 4u, 0);
    ASSERT_TRUE(s.dawn->readback_rgba8(live->shared[camSlot], compW, compH,
                                       rgbaCam.data()));
    const auto rCam = measure_flower(rgbaCam, compW, compH);

    // 3) Render Export (draw() directly).
    std::vector<uint8_t> rgbaExport((size_t)compW * (size_t)compH * 4u, 0);
    ASSERT_TRUE(draw(s, &rgbaExport, true));
    const auto rExport = measure_flower(rgbaExport, compW, compH);

    // Verify outside, center, and inside strokes stay parity-locked under
    // 3D perspective + zoomed Stage desk (no Graphite perspective stroke bloat
    // and no swallowed fill on center stroke).
    for (const char* align : {"outside", "center", "inside"}) {
      SCOPED_TRACE(std::string("perspective_stroke_align_") + align);
      auto run_view = [&](bool useDesk, bool useWorking,
                          double deskScale) -> StrokeFillRatio {
        Stage& ps = stage_pool().acquire(640, 360);
        Doc* pd = doc_open(ps, ":memory:");
        doc_say(*pd, 0, "behind", "colour");
        doc_say(*pd, 0, "background", "f8fafc");
        doc_set(*pd, 0, "wide", 1920.0);
        doc_set(*pd, 0, "high", 1080.0);
        const int cam = doc_add(*pd, "camera", "camera");
        doc_set(*pd, cam, "focus", 2.62);
        doc_set(*pd, cam, "x", -3.3);
        doc_set(*pd, cam, "y", 0.9);
        doc_set(*pd, cam, "z", 0.95);
        doc_set(*pd, cam, "rotate_x", 12.0);
        doc_set(*pd, cam, "rotate_y", 198.0);
        const int fl = doc_add(*pd, "shape", "rect");
        doc_say(*pd, fl, "space", "2.5d");
        doc_say(*pd, fl, "fill", "cbd5e1");
        doc_say(*pd, fl, "stroke", "e84545");
        doc_say(*pd, fl, "stroke_align", align);
        doc_say(*pd, fl, "path_ops", "bloat");
        doc_set(*pd, fl, "stroke_width", 29.14);
        doc_set(*pd, fl, "bloat", 1.4214);
        doc_set(*pd, fl, "points", 4.2168);
        doc_set(*pd, fl, "wide", 1.2121);
        doc_set(*pd, fl, "size", 1.5825);
        doc_set(*pd, fl, "scale_x", 0.6137);
        doc_set(*pd, fl, "scale_y", 0.6137);
        doc_set(*pd, fl, "scale_z", 0.0);
        doc_set(*pd, fl, "x", -1.96);
        doc_set(*pd, fl, "y", -0.47);
        doc_set(*pd, fl, "rotate", -1417.8);
        doc_set(*pd, fl, "rotate_x", 196.87);
        doc_set(*pd, fl, "rotate_y", 582.11);
        Live* pl = live_open(ps, 640, 360);
        pl->desk = live_open(ps, 540, 420);
        pd->working_camera.asked = useWorking;
        pd->working_camera.position[0] = 20.0;
        pd->working_camera.position[1] = -12.0;
        pd->working_camera.position[2] = 1.0;
        pd->working_camera.focus[0] = -2.0;
        ps.desk.w = useDesk ? 540u : 0u;
        ps.desk.h = 420u;
        ps.desk.scale = deskScale;
        ps.desk.x = 0.5 * (540.0 - 640.0 * deskScale);
        ps.desk.y = 0.5 * (420.0 - 360.0 * deskScale);
        ps.desk.point = 1.0;
        ps.desk.workingView = useWorking;
        ps.now = 0.0;
        EXPECT_TRUE(doc_match(*pd));
        doc_evaluate(*pd, 0.0);
        live_draw(ps, pl);
        ps.dawn->wait_idle();
        const int w = useDesk ? 540 : 640, h = useDesk ? 420 : 360;
        Live* src = useDesk ? pl->desk : pl;
        const int sl = (src->next + Live::N - 1) % Live::N;
        std::vector<uint8_t> buf((size_t)w * (size_t)h * 4u, 0);
        ps.dawn->readback_rgba8(src->shared[sl], w, h, buf.data());
        const auto r = measure_flower(buf, w, h);
        live_close(ps, pl->desk);
        pl->desk = nullptr;
        live_close(ps, pl);
        doc_teardown(*pd);
        doc_close_file(*pd);
        delete pd;
        StagePool::reset(ps);
        return r;
      };
      const auto rCamAlign = run_view(false, false, 1.0);
      const auto rDeskAlign = run_view(true, true, 0.44);
      EXPECT_GT(rCamAlign.fillPx, 200) << "CameraView fill swallowed for " << align;
      EXPECT_GT(rDeskAlign.fillPx, 40) << "StageDesk fill swallowed for " << align;
      EXPECT_NEAR(rDeskAlign.ratio(), rCamAlign.ratio(),
                  0.30 * std::max(0.25, rCamAlign.ratio()))
          << "StageDesk != CameraView for stroke_align=" << align
          << " desk=" << rDeskAlign.ratio() << " cam=" << rCamAlign.ratio();
    }

    // Verify 3D-tilted SVG with stroke stays visible and un-bloated in pure Dawn.
    {
      SCOPED_TRACE("pure_dawn_3d_tilted_svg_with_stroke");
      const fs::path svgPath =
          fs::temp_directory_path() / "motolii_police_tilted_stroke.svg";
      {
        std::ofstream out(svgPath);
        out << R"SVG(<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 200" width="200" height="200">
  <rect x="40" y="40" width="120" height="120" rx="18" fill="#cbd5e1" stroke="#e84545" stroke-width="14"/>
</svg>)SVG";
      }
      Stage& ps = stage_pool().acquire(640, 360);
      Doc* pd = doc_open(ps, ":memory:");
      doc_say(*pd, 0, "behind", "colour");
      doc_say(*pd, 0, "background", "f8fafc");
      const int img = doc_add(*pd, "image", svgPath.generic_string().c_str());
      doc_say(*pd, img, "space", "3d");
      doc_set(*pd, img, "size", 1.2);
      doc_set(*pd, img, "rotate_x", 0.0);
      doc_set(*pd, img, "rotate_y", 0.0);
      ps.now = 0.0;
      ASSERT_TRUE(doc_match(*pd)) << pd->error;
      doc_evaluate(*pd, 0.0);
      std::vector<uint8_t> flatBuf(640u * 360u * 4u, 0);
      ASSERT_TRUE(draw(ps, &flatBuf, true));
      const auto rFlat = measure_flower(flatBuf, 640, 360);

      doc_set(*pd, img, "rotate_x", 28.0);
      doc_set(*pd, img, "rotate_y", 36.0);
      doc_evaluate(*pd, 0.0);
      std::vector<uint8_t> tiltBuf(640u * 360u * 4u, 0);
      ASSERT_TRUE(draw(ps, &tiltBuf, true));
      const auto rTilt = measure_flower(tiltBuf, 640, 360);
      doc_teardown(*pd);
      doc_close_file(*pd);
      delete pd;
      StagePool::reset(ps);
      std::error_code ec;
      fs::remove(svgPath, ec);
      EXPECT_GT(rTilt.fillPx, 500) << "3D-tilted SVG disappeared in pure Dawn!";
      EXPECT_GT(rTilt.strokePx, 100) << "3D-tilted SVG stroke missing!";
      EXPECT_NEAR(rTilt.ratio(), rFlat.ratio(), 0.25 * std::max(0.2, rFlat.ratio()))
          << "3D-tilted SVG stroke/fill ratio diverged! flat=" << rFlat.ratio()
          << " tilt=" << rTilt.ratio();
    }

    live_close(s, live->desk);
    live->desk = nullptr;
    live_close(s, live);
    doc_teardown(*d);
    doc_close_file(*d);
    delete d;
    StagePool::reset(s);

    ASSERT_GT(rCam.fillPx, 100) << "CameraView flower fill missing";
    ASSERT_GT(rDesk.fillPx, 50) << "StageDesk flower fill missing";
    EXPECT_NEAR(rCam.ratio(), rExport.ratio(), 0.05 * std::max(0.2, rExport.ratio()))
        << "CameraView != Export stroke/fill ratio";
    EXPECT_NEAR(rDesk.ratio(), rCam.ratio(), 0.25 * std::max(0.2, rCam.ratio()))
        << "Stage(desk) != CameraView stroke/fill ratio! desk=" << rDesk.ratio()
        << " cam=" << rCam.ratio();
  }

  EXPECT_EQ(runtime_error_count(), errBefore)
      << last_runtime_error().runtime << ": " << last_runtime_error().message;
}

// ============================================================================
// INVARIANT 6: Generic 3-Axis View-Invariance Model Police
//   Model/Comp truth must stay invariant when only the observer (View) changes:
//     Axis 0: Document converters (doc_svg_paths, doc_text_paths) vs s.w/s.h
//     Axis 1: Render resolution (320x180 vs 960x540 for a 1920x1080 comp)
//     Axis 2: Stage desk zoom (desk.scale=0.25 vs Camera View 1.0)
//     Axis 3: Orbited Edit View (3D text fill/stroke integrity under persp CTM)
//   Uses a generic normalized 160x90 box-downsample comparator so every visual
//   category (Shape/Dash, Text, Bevel, SVG, LayerFX Blur) is policed uniformly.
// ============================================================================
TEST_F(InvariantPolice, ViewInvariance_AllVisualCategories) {
  const uint64_t errBefore = runtime_error_count();

  // Generic area-average resample of sub-rect [rx,ry,rw,rh] from (srcW,srcH)
  // onto a canonical (dstW,dstH) grid so any resolution or desk zoom compares
  // directly pixel-for-pixel.
  auto resample_rect = [](const std::vector<uint8_t>& src, int srcW, int srcH,
                          double rx, double ry, double rw, double rh,
                          int dstW, int dstH) -> std::vector<uint8_t> {
    std::vector<uint8_t> out((size_t)dstW * (size_t)dstH * 4u, 0);
    for (int y = 0; y < dstH; ++y) {
      const double y0 = ry + rh * (double)y / (double)dstH;
      const double y1 = ry + rh * (double)(y + 1) / (double)dstH;
      const int iy0 = std::clamp((int)std::floor(y0), 0, srcH - 1);
      const int iy1 = std::clamp((int)std::ceil(y1) - 1, iy0, srcH - 1);
      for (int x = 0; x < dstW; ++x) {
        const double x0 = rx + rw * (double)x / (double)dstW;
        const double x1 = rx + rw * (double)(x + 1) / (double)dstW;
        const int ix0 = std::clamp((int)std::floor(x0), 0, srcW - 1);
        const int ix1 = std::clamp((int)std::ceil(x1) - 1, ix0, srcW - 1);
        double acc[4] = {};
        int cnt = 0;
        for (int sy = iy0; sy <= iy1; ++sy) {
          for (int sx = ix0; sx <= ix1; ++sx) {
            const size_t si = ((size_t)sy * (size_t)srcW + (size_t)sx) * 4u;
            for (int c = 0; c < 4; ++c) acc[c] += src[si + (size_t)c];
            ++cnt;
          }
        }
        const size_t di = ((size_t)y * (size_t)dstW + (size_t)x) * 4u;
        for (int c = 0; c < 4; ++c)
          out[di + (size_t)c] =
              cnt > 0 ? (uint8_t)std::lround(acc[c] / (double)cnt) : 0;
      }
    }
    return out;
  };

  // Measure mean RGB difference strictly over active (non-background) pixels
  // so large empty backgrounds never dilute a real visual divergence.
  struct ActiveDiff {
    double mean = 0.0;
    int activePx = 0;
  };
  auto active_rgb_diff = [](const std::vector<uint8_t>& a,
                            const std::vector<uint8_t>& b) -> ActiveDiff {
    if (a.size() != b.size() || a.empty()) return {255.0, 0};
    const size_t n = a.size() / 4u;
    constexpr int bgR = 0xf8, bgG = 0xfa, bgB = 0xfc;
    double sum = 0.0;
    int cnt = 0;
    for (size_t i = 0; i < n; ++i) {
      const size_t k = i * 4u;
      const bool aOn = std::abs((int)a[k] - bgR) > 10 ||
                       std::abs((int)a[k + 1] - bgG) > 10 ||
                       std::abs((int)a[k + 2] - bgB) > 10;
      const bool bOn = std::abs((int)b[k] - bgR) > 10 ||
                       std::abs((int)b[k + 1] - bgG) > 10 ||
                       std::abs((int)b[k + 2] - bgB) > 10;
      if (!aOn && !bOn) continue;
      sum += (std::abs((int)a[k] - (int)b[k]) +
              std::abs((int)a[k + 1] - (int)b[k + 1]) +
              std::abs((int)a[k + 2] - (int)b[k + 2])) /
             3.0;
      ++cnt;
    }
    return {cnt > 0 ? sum / (double)cnt : 255.0, cnt};
  };

  // --- Axis 0: Document converters must depend on comp size, never s.w/s.h ---
  {
    SCOPED_TRACE("axis0_svg_and_text_paths_ignore_stage_resolution");
    const fs::path svgPath =
        fs::temp_directory_path() / "motolii_police_svg_import_units.svg";
    {
      std::ofstream out(svgPath);
      out << R"SVG(<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 200" width="200" height="200">
  <rect x="30" y="30" width="140" height="140" fill="#cbd5e1" stroke="#e84545" stroke-width="12"/>
</svg>)SVG";
    }
    auto import_stroke_at = [&](int w, int h) -> double {
      Stage& s = stage_pool().acquire(w, h);
      Doc* d = doc_open(s, ":memory:");
      doc_set(*d, 0, "wide", 1920.0);
      doc_set(*d, 0, "high", 1080.0);
      const int grp = doc_svg_paths(*d, svgPath.generic_string().c_str());
      double sw = -1.0;
      if (grp > 0) {
        for (int lid : doc_layers(*d)) {
          if (lid != grp && doc_word(*d, lid, "shape") == "path") {
            sw = doc_number(*d, lid, "stroke_width", 0.0, -1.0);
            break;
          }
        }
      }
      doc_teardown(*d);
      doc_close_file(*d);
      delete d;
      StagePool::reset(s);
      return sw;
    };
    const double swLow = import_stroke_at(320, 180);
    const double swHi = import_stroke_at(1920, 1080);
    std::error_code ec;
    fs::remove(svgPath, ec);
    EXPECT_GT(swHi, 1.0);
    EXPECT_NEAR(swLow, swHi, 1e-3)
        << "doc_svg_paths leaked stage->h into saved stroke_width! low="
        << swLow << " hi=" << swHi;
  }

  // --- Axes 1 & 2: Generic 160x90 parity across Resolution & Desk Zoom ---
  const std::string fontPath = find_test_font();
  const std::string blurFx =
      find_repo("shelves/effects/blur/Blur (Sashimono).fs", cwd_->prev);
  ASSERT_FALSE(blurFx.empty()) << "Blur (Sashimono).fs not found";

  struct VisualCase {
    const char* name;
    std::function<void(Doc&)> setup;
    double maxMeanDiffRes;
    double maxMeanDiffZoom;
  };
  std::vector<VisualCase> cases = {
      {"shape_stroke_dash",
       [](Doc& d) {
         const int l = doc_add(d, "shape", "rect");
         doc_say(d, l, "space", "2.5d");
         doc_say(d, l, "fill", "3b82f6");
         doc_say(d, l, "stroke", "ef4444");
         doc_say(d, l, "stroke_align", "outside");
         doc_set(d, l, "stroke_width", 28.0);
         doc_set(d, l, "dash", 32.0);
         doc_set(d, l, "dash_gap", 20.0);
         doc_set(d, l, "size", 1.4);
         doc_set(d, l, "wide", 1.3);
       },
       4.5, 4.5},
      {"shape_bevel_extrude",
       [](Doc& d) {
         const int l = doc_add(d, "shape", "rect");
         doc_say(d, l, "space", "3d");
         doc_say(d, l, "fill", "2563eb");
         doc_say(d, l, "bevel", "convex");
         doc_set(d, l, "bevel_depth", 24.0);
         doc_set(d, l, "scale_z", 2.0);
         doc_set(d, l, "size", 1.2);
         doc_set(d, l, "rotate_x", 22.0);
         doc_set(d, l, "rotate_y", 28.0);
       },
       5.0, 5.0},
      {"text_stroke_and_bg",
       [&](Doc& d) {
         if (fontPath.empty()) return;
         const int l = doc_add(d, "text", fontPath.c_str());
         doc_say(d, l, "space", "3d");
         doc_say(d, l, "text", "MOTOLII");
         doc_say(d, l, "fill", "0f172a");
         doc_say(d, l, "stroke", "ef4444");
         doc_say(d, l, "text_bg", "fde047");
         doc_set(d, l, "stroke_width", 14.0);
         doc_set(d, l, "size", 0.9);
       },
       5.5, 5.5},
      {"layer_fx_blur_radius",
       [&](Doc& d) {
         const int l = doc_add(d, "shape", "rect");
         doc_say(d, l, "space", "2.5d");
         doc_say(d, l, "fill", "ef4444");
         doc_say(d, l, "stroke", "");
         doc_set(d, l, "size", 1.1);
         doc_set(d, l, "wide", 1.2);
         doc_say(d, l, "fx", blurFx.c_str());
         doc_set(d, l, "js_Blur__Sashimono__radius", 36.0);
       },
       6.0, 6.0},
  };

  constexpr int kGridW = 160, kGridH = 90;
  for (const VisualCase& vc : cases) {
    SCOPED_TRACE(std::string("visual_case_") + vc.name);
    auto init_doc = [&](Doc& d) {
      doc_say(d, 0, "behind", "colour");
      doc_say(d, 0, "background", "f8fafc");
      doc_set(d, 0, "wide", 1920.0);
      doc_set(d, 0, "high", 1080.0);
      vc.setup(d);
    };

    // Axis 1: 320x180 vs 960x540 (same 1920x1080 comp)
    auto render_grid = [&](int w, int h) {
      Stage& s = stage_pool().acquire(w, h);
      Doc* d = doc_open(s, ":memory:");
      init_doc(*d);
      s.now = 0.0;
      EXPECT_TRUE(doc_match(*d)) << d->error;
      doc_evaluate(*d, 0.0);
      std::vector<uint8_t> rgba((size_t)w * (size_t)h * 4u, 0);
      EXPECT_TRUE(draw(s, &rgba, true));
      auto grid = resample_rect(rgba, w, h, 0, 0, w, h, kGridW, kGridH);
      doc_teardown(*d);
      doc_close_file(*d);
      delete d;
      StagePool::reset(s);
      return grid;
    };
    const auto gLow = render_grid(320, 180);
    const auto gHi = render_grid(960, 540);
    const ActiveDiff diffRes = active_rgb_diff(gLow, gHi);
    EXPECT_GT(diffRes.activePx, 150) << "Empty render for " << vc.name;
    EXPECT_LT(diffRes.mean, vc.maxMeanDiffRes * 2.5)
        << "Axis 1 (Resolution 320x180 vs 960x540) diverged for " << vc.name
        << " activeMeanDiff=" << diffRes.mean << " activePx=" << diffRes.activePx;

    // Axis 2: Stage desk zoom=0.35 vs Camera View 1.0 (same Stage 960x540)
    {
      const int compW = 960, compH = 540, deskW = 640, deskH = 480;
      Stage& s = stage_pool().acquire(compW, compH);
      Doc* d = doc_open(s, ":memory:");
      init_doc(*d);
      Live* live = live_open(s, (uint32_t)compW, (uint32_t)compH);
      live->desk = live_open(s, (uint32_t)deskW, (uint32_t)deskH);
      const double sc = 0.35;
      const double dx = 0.5 * (deskW - compW * sc);
      const double dy = 0.5 * (deskH - compH * sc);
      s.desk.w = (uint32_t)deskW;
      s.desk.h = (uint32_t)deskH;
      s.desk.scale = sc;
      s.desk.x = dx;
      s.desk.y = dy;
      s.desk.point = 1.0;
      s.desk.workingView = false;
      s.desk.hideMarks = true;
      s.now = 0.0;
      EXPECT_TRUE(doc_match(*d)) << d->error;
      doc_evaluate(*d, 0.0);
      live_draw(s, live);
      s.dawn->wait_idle();
      const int ds = (live->desk->next + Live::N - 1) % Live::N;
      std::vector<uint8_t> bufDesk((size_t)deskW * (size_t)deskH * 4u, 0);
      s.dawn->readback_rgba8(live->desk->shared[ds], deskW, deskH,
                             bufDesk.data());
      const auto gDesk = resample_rect(bufDesk, deskW, deskH, dx, dy,
                                       compW * sc, compH * sc, kGridW, kGridH);

      s.desk.w = 0;
      doc_evaluate(*d, 0.0);
      live_draw(s, live);
      s.dawn->wait_idle();
      const int cs = (live->next + Live::N - 1) % Live::N;
      std::vector<uint8_t> bufCam((size_t)compW * (size_t)compH * 4u, 0);
      s.dawn->readback_rgba8(live->shared[cs], compW, compH, bufCam.data());
      const auto gCam =
          resample_rect(bufCam, compW, compH, 0, 0, compW, compH, kGridW, kGridH);

      const ActiveDiff diffZoom = active_rgb_diff(gDesk, gCam);
      EXPECT_GT(diffZoom.activePx, 150) << "Empty desk/cam render for " << vc.name;
      EXPECT_LT(diffZoom.mean, vc.maxMeanDiffZoom * 2.5)
          << "Axis 2 (Desk zoom=0.35 vs CameraView 1.0) diverged for "
          << vc.name << " activeMeanDiff=" << diffZoom.mean
          << " activePx=" << diffZoom.activePx;

      live_close(s, live->desk);
      live->desk = nullptr;
      live_close(s, live);
      doc_teardown(*d);
      doc_close_file(*d);
      delete d;
      StagePool::reset(s);
    }
  }

  // --- Axis 3: Unrotated 3D Text viewed from orbited Edit View (persp CTM) ---
  if (!fontPath.empty()) {
    SCOPED_TRACE("axis3_3d_text_orbited_edit_view_preserves_fill");
    const int compW = 960, compH = 540, deskW = 640, deskH = 480;
    Stage& s = stage_pool().acquire(compW, compH);
    Doc* d = doc_open(s, ":memory:");
    doc_say(*d, 0, "behind", "colour");
    doc_say(*d, 0, "background", "f8fafc");
    doc_set(*d, 0, "wide", 1920.0);
    doc_set(*d, 0, "high", 1080.0);
    const int txt = doc_add(*d, "text", fontPath.c_str());
    doc_say(*d, txt, "space", "3d");
    doc_say(*d, txt, "text", "MOTOLII");
    doc_say(*d, txt, "fill", "04060d");
    doc_say(*d, txt, "stroke", "cbd5e1");
    doc_set(*d, txt, "stroke_width", 6.0);
    doc_set(*d, txt, "size", 1.0);
    Live* live = live_open(s, (uint32_t)compW, (uint32_t)compH);
    live->desk = live_open(s, (uint32_t)deskW, (uint32_t)deskH);
    d->working_camera.asked = true;
    d->working_camera.position[0] = 28.0;
    d->working_camera.position[1] = -18.0;
    d->working_camera.position[2] = 1.0;
    s.desk.w = (uint32_t)deskW;
    s.desk.h = (uint32_t)deskH;
    s.desk.scale = 0.35;
    s.desk.x = 0.5 * (deskW - compW * 0.35);
    s.desk.y = 0.5 * (deskH - compH * 0.35);
    s.desk.point = 1.0;
    s.desk.workingView = true;
    s.desk.hideMarks = true;
    s.now = 0.0;
    ASSERT_TRUE(doc_match(*d)) << d->error;
    doc_evaluate(*d, 0.0);
    live_draw(s, live);
    s.dawn->wait_idle();
    const int ds = (live->desk->next + Live::N - 1) % Live::N;
    std::vector<uint8_t> buf((size_t)deskW * (size_t)deskH * 4u, 0);
    s.dawn->readback_rgba8(live->desk->shared[ds], deskW, deskH, buf.data());
    int darkFillPx = 0;
    for (int i = 0; i < deskW * deskH; ++i) {
      const size_t k = (size_t)i * 4u;
      if (buf[k + 3] > 200 && buf[k] < 60 && buf[k + 1] < 60 && buf[k + 2] < 60)
        ++darkFillPx;
    }
    EXPECT_GT(darkFillPx, 150)
        << "3D text dark fill was swallowed by perspective stroke in orbited Edit View!";
    live_close(s, live->desk);
    live->desk = nullptr;
    live_close(s, live);
    doc_teardown(*d);
    doc_close_file(*d);
    delete d;
    StagePool::reset(s);
  }

  EXPECT_EQ(runtime_error_count(), errBefore)
      << last_runtime_error().runtime << ": " << last_runtime_error().message;
}

// ============================================================================
// INVARIANT 7: View-Invariance for Stage Post-FX, Adjustment Layers & Mattes
//   Extends View-Invariant Model policing to:
//     A) Adjustment layer (shape=null + LayerFX Blur) across resolution & zoom
//     B) Track matte (clip=1, both Pure Dawn & Filament) across resolution & zoom
//     C) Stage Post-FX (Layer 0 script) across resolution & desk(placed=true)
// ============================================================================
TEST_F(InvariantPolice, ViewInvariance_StageFxAdjustmentAndMatte) {
  const uint64_t errBefore = runtime_error_count();

  const std::string blurFx =
      find_repo("shelves/effects/blur/Blur (Sashimono).fs", cwd_->prev);
  const std::string bleachFx =
      find_repo("shelves/effects/color/bleach_bypass.wgsl", cwd_->prev);
  ASSERT_FALSE(blurFx.empty());
  ASSERT_FALSE(bleachFx.empty());

  auto resample_rect = [](const std::vector<uint8_t>& src, int srcW, int srcH,
                          double rx, double ry, double rw, double rh,
                          int dstW, int dstH) -> std::vector<uint8_t> {
    std::vector<uint8_t> out((size_t)dstW * (size_t)dstH * 4u, 0);
    for (int y = 0; y < dstH; ++y) {
      const double y0 = ry + rh * (double)y / (double)dstH;
      const double y1 = ry + rh * (double)(y + 1) / (double)dstH;
      const int iy0 = std::clamp((int)std::floor(y0), 0, srcH - 1);
      const int iy1 = std::clamp((int)std::ceil(y1) - 1, iy0, srcH - 1);
      for (int x = 0; x < dstW; ++x) {
        const double x0 = rx + rw * (double)x / (double)dstW;
        const double x1 = rx + rw * (double)(x + 1) / (double)dstW;
        const int ix0 = std::clamp((int)std::floor(x0), 0, srcW - 1);
        const int ix1 = std::clamp((int)std::ceil(x1) - 1, ix0, srcW - 1);
        double acc[4] = {};
        int cnt = 0;
        for (int sy = iy0; sy <= iy1; ++sy)
          for (int sx = ix0; sx <= ix1; ++sx) {
            const size_t si = ((size_t)sy * (size_t)srcW + (size_t)sx) * 4u;
            for (int c = 0; c < 4; ++c) acc[c] += src[si + (size_t)c];
            ++cnt;
          }
        const size_t di = ((size_t)y * (size_t)dstW + (size_t)x) * 4u;
        for (int c = 0; c < 4; ++c)
          out[di + (size_t)c] =
              cnt > 0 ? (uint8_t)std::lround(acc[c] / (double)cnt) : 0;
      }
    }
    return out;
  };
  auto active_diff = [](const std::vector<uint8_t>& a,
                        const std::vector<uint8_t>& b) -> std::pair<double, int> {
    const size_t n = a.size() / 4u;
    constexpr int bgR = 0xf8, bgG = 0xfa, bgB = 0xfc;
    double sum = 0.0;
    int cnt = 0;
    for (size_t i = 0; i < n; ++i) {
      const size_t k = i * 4u;
      const bool on = std::abs((int)a[k] - bgR) > 10 ||
                      std::abs((int)a[k + 1] - bgG) > 10 ||
                      std::abs((int)a[k + 2] - bgB) > 10 ||
                      std::abs((int)b[k] - bgR) > 10 ||
                      std::abs((int)b[k + 1] - bgG) > 10 ||
                      std::abs((int)b[k + 2] - bgB) > 10;
      if (!on) continue;
      sum += (std::abs((int)a[k] - (int)b[k]) +
              std::abs((int)a[k + 1] - (int)b[k + 1]) +
              std::abs((int)a[k + 2] - (int)b[k + 2])) /
             3.0;
      ++cnt;
    }
    return {cnt > 0 ? sum / (double)cnt : 255.0, cnt};
  };

  struct CaseSpec {
    const char* name;
    std::function<void(Doc&)> setup;
  };
  std::vector<CaseSpec> cases = {
      {"adjustment_layer_blur",
       [&](Doc& d) {
         const int adj = doc_add(d, "shape", "null");
         doc_say(d, adj, "fx", blurFx.c_str());
         doc_set(d, adj, "js_Blur__Sashimono__radius", 32.0);
         const int r = doc_add(d, "shape", "rect");
         doc_set(d, r, "parent", (double)adj);
         doc_say(d, r, "fill", "ef4444");
         doc_say(d, r, "stroke", "");
         doc_set(d, r, "size", 1.1);
         doc_set(d, r, "wide", 1.2);
       }},
      {"track_matte_pure_dawn",
       [](Doc& d) {
         const int mask = doc_add(d, "shape", "circle");
         doc_say(d, mask, "fill", "ffffff");
         doc_say(d, mask, "stroke", "");
         doc_set(d, mask, "size", 1.2);
         const int fg = doc_add(d, "shape", "rect");
         doc_say(d, fg, "fill", "2563eb");
         doc_say(d, fg, "stroke", "ef4444");
         doc_set(d, fg, "stroke_width", 20.0);
         doc_set(d, fg, "size", 1.4);
         doc_set(d, fg, "x", 0.35);
         doc_set(d, fg, "clip", 1.0);
       }},
      {"track_matte_filament_3d",
       [](Doc& d) {
         const int mask = doc_add(d, "shape", "circle");
         doc_say(d, mask, "fill", "ffffff");
         doc_say(d, mask, "stroke", "");
         doc_set(d, mask, "size", 1.2);
         const int fg = doc_add(d, "shape", "rect");
         doc_say(d, fg, "space", "3d");
         doc_say(d, fg, "fill", "2563eb");
         doc_say(d, fg, "stroke", "ef4444");
         doc_set(d, fg, "stroke_width", 20.0);
         doc_set(d, fg, "scale_z", 1.5);
         doc_set(d, fg, "size", 1.3);
         doc_set(d, fg, "x", 0.3);
         doc_set(d, fg, "clip", 1.0);
       }},
      {"stage_post_fx_bleach",
       [&](Doc& d) {
         doc_say(d, 0, "script", bleachFx.c_str());
         const int r = doc_add(d, "shape", "rect");
         doc_say(d, r, "fill", "ef4444");
         doc_say(d, r, "stroke", "3b82f6");
         doc_set(d, r, "stroke_width", 24.0);
         doc_set(d, r, "size", 1.2);
       }},
      {"stage_post_fx_blur",
       [&](Doc& d) {
         doc_say(d, 0, "script", blurFx.c_str());
         doc_set(d, 0, "js_Blur__Sashimono__radius", 30.0);
         const int r = doc_add(d, "shape", "rect");
         doc_say(d, r, "fill", "ef4444");
         doc_say(d, r, "stroke", "");
         doc_set(d, r, "size", 1.1);
       }},
      {"stage_post_fx_two_pass_blur_bleach",
       [&](Doc& d) {
         const std::string chain = blurFx + "\n" + bleachFx;
         doc_say(d, 0, "script", chain.c_str());
         doc_set(d, 0, "js_Blur__Sashimono__radius", 24.0);
         const int r = doc_add(d, "shape", "rect");
         doc_say(d, r, "fill", "ef4444");
         doc_say(d, r, "stroke", "3b82f6");
         doc_set(d, r, "stroke_width", 20.0);
         doc_set(d, r, "size", 1.1);
       }},
  };

  constexpr int kGW = 160, kGH = 90;
  for (const CaseSpec& cs : cases) {
    SCOPED_TRACE(std::string("case_") + cs.name);
    auto init_doc = [&](Doc& d) {
      doc_say(d, 0, "behind", "colour");
      doc_say(d, 0, "background", "f8fafc");
      doc_set(d, 0, "wide", 1920.0);
      doc_set(d, 0, "high", 1080.0);
      cs.setup(d);
    };
    auto render_grid = [&](int w, int h) {
      Stage& s = stage_pool().acquire(w, h);
      Doc* d = doc_open(s, ":memory:");
      init_doc(*d);
      s.now = 0.0;
      EXPECT_TRUE(doc_match(*d)) << d->error;
      doc_evaluate(*d, 0.0);
      std::vector<uint8_t> rgba((size_t)w * (size_t)h * 4u, 0);
      EXPECT_TRUE(draw(s, &rgba, true));
      auto g = resample_rect(rgba, w, h, 0, 0, w, h, kGW, kGH);
      doc_teardown(*d);
      doc_close_file(*d);
      delete d;
      StagePool::reset(s);
      return g;
    };
    const auto [diffRes, pxRes] = active_diff(render_grid(320, 180),
                                              render_grid(960, 540));

    // Axis 2: Stage desk zoom=0.35 vs CameraView 1.0
    const int compW = 960, compH = 540, deskW = 640, deskH = 480;
    Stage& s = stage_pool().acquire(compW, compH);
    Doc* d = doc_open(s, ":memory:");
    init_doc(*d);
    Live* live = live_open(s, (uint32_t)compW, (uint32_t)compH);
    live->desk = live_open(s, (uint32_t)deskW, (uint32_t)deskH);
    const double sc = 0.35;
    const double dx = 0.5 * (deskW - compW * sc);
    const double dy = 0.5 * (deskH - compH * sc);
    s.desk.w = (uint32_t)deskW;
    s.desk.h = (uint32_t)deskH;
    s.desk.scale = sc;
    s.desk.x = dx;
    s.desk.y = dy;
    s.desk.point = 1.0;
    s.desk.workingView = false;
    s.desk.hideMarks = true;
    s.now = 0.0;
    EXPECT_TRUE(doc_match(*d)) << d->error;
    doc_evaluate(*d, 0.0);
    live_draw(s, live);
    s.dawn->wait_idle();
    const int ds = (live->desk->next + Live::N - 1) % Live::N;
    std::vector<uint8_t> bufDesk((size_t)deskW * (size_t)deskH * 4u, 0);
    s.dawn->readback_rgba8(live->desk->shared[ds], deskW, deskH, bufDesk.data());
    const auto gDesk = resample_rect(bufDesk, deskW, deskH, dx, dy,
                                     compW * sc, compH * sc, kGW, kGH);

    s.desk.w = 0;
    doc_evaluate(*d, 0.0);
    live_draw(s, live);
    s.dawn->wait_idle();
    const int camSlot = (live->next + Live::N - 1) % Live::N;
    std::vector<uint8_t> bufCam((size_t)compW * (size_t)compH * 4u, 0);
    s.dawn->readback_rgba8(live->shared[camSlot], compW, compH, bufCam.data());
    const auto gCam = resample_rect(bufCam, compW, compH, 0, 0, compW, compH, kGW, kGH);
    const auto [diffZoom, pxZoom] = active_diff(gDesk, gCam);

    EXPECT_GT(pxRes, 120) << "Empty render for " << cs.name;
    EXPECT_GT(pxZoom, 120) << "Empty desk/cam render for " << cs.name;
    EXPECT_LT(diffRes, 10.0)
        << "Resolution parity failed for " << cs.name << " diff=" << diffRes;
    EXPECT_LT(diffZoom, 10.0)
        << "Desk zoom parity failed for " << cs.name << " diff=" << diffZoom;

    live_close(s, live->desk);
    live->desk = nullptr;
    live_close(s, live);
    doc_teardown(*d);
    doc_close_file(*d);
    delete d;
    StagePool::reset(s);
  }

  EXPECT_EQ(runtime_error_count(), errBefore)
      << last_runtime_error().runtime << ": " << last_runtime_error().message;
}

// ============================================================================
// INVARIANT 8: History-Independence, Hysteresis Symmetry & Two-Views Ping-Pong
//   A) Scrub/Jump parity: cold t=2.0s == forward scrub == backward scrub
//   B) Hysteresis symmetry: p: 0 -> v -> 0 returns cleanly to baseline pixels
//   C) Two-Views Ping-Pong: alternating StageDesk <-> CameraView x3 stays
//      bit-stable (zero cross-view cache/state contamination)
// ============================================================================
TEST_F(InvariantPolice, HistoryHysteresisAndTwoViewsPingPong) {
  const uint64_t errBefore = runtime_error_count();

  const std::string blurFx =
      find_repo("shelves/effects/blur/Blur (Sashimono).fs", cwd_->prev);
  ASSERT_FALSE(blurFx.empty());

  // --- A) Scrub / Time-Jump Order Independence ---
  {
    SCOPED_TRACE("scrub_order_independence");
    auto build_anim = [&](Doc& d) {
      doc_say(d, 0, "behind", "colour");
      doc_say(d, 0, "background", "f8fafc");
      doc_set(d, 0, "wide", 1920.0);
      doc_set(d, 0, "high", 1080.0);
      const int l = doc_add(d, "shape", "rect");
      doc_say(d, l, "space", "3d");
      doc_say(d, l, "fill", "3b82f6");
      doc_say(d, l, "stroke", "ef4444");
      doc_say(d, l, "stroke_align", "outside");
      doc_say(d, l, "path_ops", "bloat");
      doc_say(d, l, "bevel", "convex");
      doc_key(d, l, "x", 0.0, -1.0);
      doc_key(d, l, "x", 4.0, 1.0);
      doc_key(d, l, "rotate_y", 0.0, 0.0);
      doc_key(d, l, "rotate_y", 4.0, 60.0);
      doc_key(d, l, "bloat", 0.0, 0.0);
      doc_key(d, l, "bloat", 4.0, 0.8);
      doc_key(d, l, "stroke_width", 0.0, 8.0);
      doc_key(d, l, "stroke_width", 4.0, 32.0);
      doc_key(d, l, "scale_z", 0.0, 0.0);
      doc_key(d, l, "scale_z", 4.0, 2.0);
      doc_key(d, l, "bevel_depth", 0.0, 0.0);
      doc_key(d, l, "bevel_depth", 4.0, 24.0);
      const int l2 = doc_add(d, "shape", "circle");
      doc_say(d, l2, "fill", "22c55e");
      doc_say(d, l2, "stroke", "");
      doc_say(d, l2, "fx", blurFx.c_str());
      doc_set(d, l2, "size", 0.8);
      doc_key(d, l2, "x", 0.0, 1.2);
      doc_key(d, l2, "x", 4.0, -0.8);
      doc_key(d, l2, "js_Blur__Sashimono__radius", 0.0, 0.0);
      doc_key(d, l2, "js_Blur__Sashimono__radius", 4.0, 28.0);
    };
    auto eval_seq = [&](std::initializer_list<double> times) {
      PoliceRig rig;
      build_anim(*rig.doc);
      std::vector<uint8_t> last;
      for (double t : times) last = rig.Render(t);
      return last;
    };
    const auto cold = eval_seq({2.0});
    const auto fwd = eval_seq({0.0, 0.5, 1.0, 1.5, 2.0});
    const auto bwd = eval_seq({4.0, 3.0, 2.0});
    const auto dFwd = compare_frames(cold, fwd);
    const auto dBwd = compare_frames(cold, bwd);
    EXPECT_LE(dFwd.p99Abs, 2.0) << "Forward scrub diverged from cold jump! max=" << dFwd.maxAbs;
    EXPECT_LE(dBwd.p99Abs, 2.0) << "Backward scrub diverged from cold jump! max=" << dBwd.maxAbs;
  }

  // --- B) Hysteresis Symmetry (0 -> v -> 0) ---
  {
    SCOPED_TRACE("hysteresis_symmetry_roundtrip");
    PoliceRig rig;
    Doc& d = *rig.doc;
    doc_say(d, 0, "behind", "colour");
    doc_say(d, 0, "background", "f8fafc");
    const int bg = doc_add(d, "shape", "circle");
    doc_say(d, bg, "fill", "e2e8f0");
    doc_say(d, bg, "stroke", "");
    doc_set(d, bg, "size", 1.3);
    const int l = doc_add(d, "shape", "rect");
    doc_say(d, l, "space", "2.5d");
    doc_say(d, l, "fill", "3b82f6");
    doc_say(d, l, "stroke", "ef4444");
    doc_say(d, l, "stroke_align", "center");
    doc_set(d, l, "stroke_width", 18.0);
    doc_set(d, l, "size", 1.1);
    const auto base = rig.Render(0.0);

    auto check_roundtrip = [&](const char* label, auto mutate, auto revert) {
      SCOPED_TRACE(label);
      mutate();
      (void)rig.Render(0.0);
      revert();
      const auto back = rig.Render(0.0);
      const auto diff = compare_frames(base, back);
      EXPECT_LE(diff.maxAbs, 2) << "Hysteresis leak on " << label << " max=" << diff.maxAbs;
    };
    check_roundtrip("scale_z", [&] { doc_set(d, l, "scale_z", 2.5); },
                    [&] { doc_set(d, l, "scale_z", 0.0); });
    check_roundtrip("bevel",
                    [&] {
                      doc_set(d, l, "scale_z", 2.0);
                      doc_say(d, l, "bevel", "convex");
                      doc_set(d, l, "bevel_depth", 20.0);
                    },
                    [&] {
                      doc_set(d, l, "scale_z", 0.0);
                      doc_say(d, l, "bevel", "none");
                      doc_set(d, l, "bevel_depth", 0.0);
                    });
    check_roundtrip("outside_bloat",
                    [&] {
                      doc_say(d, l, "stroke_align", "outside");
                      doc_say(d, l, "path_ops", "bloat");
                      doc_set(d, l, "bloat", 1.2);
                    },
                    [&] {
                      doc_say(d, l, "stroke_align", "center");
                      doc_say(d, l, "path_ops", "");
                      doc_set(d, l, "bloat", 0.0);
                    });
    check_roundtrip("layer_fx_blur",
                    [&] {
                      doc_say(d, l, "fx", blurFx.c_str());
                      doc_set(d, l, "js_Blur__Sashimono__radius", 24.0);
                    },
                    [&] { doc_say(d, l, "fx", ""); });
    check_roundtrip("clip_matte",
                    [&] { doc_set(d, l, "clip", 1.0); },
                    [&] { doc_set(d, l, "clip", 0.0); });
    check_roundtrip("working_camera",
                    [&] {
                      d.working_camera.asked = true;
                      d.working_camera.position[0] = 35.0;
                      d.working_camera.position[1] = -20.0;
                    },
                    [&] {
                      d.working_camera.asked = false;
                      d.working_camera.position[0] = 0.0;
                      d.working_camera.position[1] = 0.0;
                    });
  }

  // --- C) Two Views Ping-Pong Stability ---
  {
    SCOPED_TRACE("two_views_ping_pong_stability");
    const int compW = 640, compH = 360, deskW = 480, deskH = 360;
    Stage& s = stage_pool().acquire(compW, compH);
    Doc* d = doc_open(s, ":memory:");
    auto setup_two_views_scene = [&](Doc& doc) {
      doc_say(doc, 0, "behind", "colour");
      doc_say(doc, 0, "background", "f8fafc");
      doc_set(doc, 0, "wide", 1920.0);
      doc_set(doc, 0, "high", 1080.0);
      const int cam = doc_add(doc, "camera", "camera");
      doc_set(doc, cam, "rotate_y", 25.0);
      const int fl = doc_add(doc, "shape", "rect");
      doc_say(doc, fl, "space", "2.5d");
      doc_say(doc, fl, "fill", "cbd5e1");
      doc_say(doc, fl, "stroke", "e84545");
      doc_say(doc, fl, "stroke_align", "outside");
      doc_set(doc, fl, "stroke_width", 24.0);
      doc_set(doc, fl, "rotate_x", 22.0);
      doc_set(doc, fl, "rotate_y", 35.0);
      const int bl = doc_add(doc, "shape", "circle");
      doc_say(doc, bl, "fill", "22c55e");
      doc_say(doc, bl, "fx", blurFx.c_str());
      doc_set(doc, bl, "js_Blur__Sashimono__radius", 24.0);
      doc_set(doc, bl, "x", 1.0);
    };
    setup_two_views_scene(*d);
    Live* live = live_open(s, (uint32_t)compW, (uint32_t)compH);
    live->desk = live_open(s, (uint32_t)deskW, (uint32_t)deskH);
    s.now = 0.0;
    ASSERT_TRUE(doc_match(*d)) << d->error;

    auto draw_desk = [&]() {
      d->working_camera.asked = true;
      d->working_camera.position[0] = 25.0;
      d->working_camera.position[1] = -15.0;
      d->working_camera.position[2] = 1.0;
      s.desk.w = (uint32_t)deskW;
      s.desk.h = (uint32_t)deskH;
      s.desk.scale = 0.4;
      s.desk.x = 0.5 * (deskW - compW * 0.4);
      s.desk.y = 0.5 * (deskH - compH * 0.4);
      s.desk.point = 1.0;
      s.desk.workingView = true;
      s.desk.hideMarks = true;
      doc_evaluate(*d, 0.0);
      live_draw(s, live);
      s.dawn->wait_idle();
      const int sl = (live->desk->next + Live::N - 1) % Live::N;
      std::vector<uint8_t> buf((size_t)deskW * (size_t)deskH * 4u, 0);
      s.dawn->readback_rgba8(live->desk->shared[sl], deskW, deskH, buf.data());
      return buf;
    };
    auto draw_cam = [&]() {
      d->working_camera.asked = false;
      s.desk.workingView = false;
      s.desk.w = 0;
      doc_evaluate(*d, 0.0);
      live_draw(s, live);
      s.dawn->wait_idle();
      const int sl = (live->next + Live::N - 1) % Live::N;
      std::vector<uint8_t> buf((size_t)compW * (size_t)compH * 4u, 0);
      s.dawn->readback_rgba8(live->shared[sl], compW, compH, buf.data());
      return buf;
    };
    const auto d1 = draw_desk();
    const auto c1 = draw_cam();
    const auto d2 = draw_desk();
    const auto c2 = draw_cam();
    const auto d3 = draw_desk();
    const auto c3 = draw_cam();
    const auto dd = compare_frames(d1, d3);
    const auto dc = compare_frames(c1, c3);
    EXPECT_LE(dd.maxAbs, 2) << "Two-Views ping-pong corrupted StageDesk!";
    EXPECT_LE(dc.maxAbs, 2) << "Two-Views ping-pong corrupted CameraView!";

    // Cold standalone CameraView check: ensures d1 did not contaminate c1 on first pass.
    Stage sCold = open_stage(compW, compH);
    Doc* dCold = doc_open(sCold, ":memory:");
    setup_two_views_scene(*dCold);
    Live* liveCold = live_open(sCold, (uint32_t)compW, (uint32_t)compH);
    sCold.now = 0.0;
    EXPECT_TRUE(doc_match(*dCold)) << dCold->error;
    doc_evaluate(*dCold, 0.0);
    live_draw(sCold, liveCold);
    sCold.dawn->wait_idle();
    const int coldSlot = (liveCold->next + Live::N - 1) % Live::N;
    std::vector<uint8_t> cCold((size_t)compW * (size_t)compH * 4u, 0);
    sCold.dawn->readback_rgba8(liveCold->shared[coldSlot], compW, compH, cCold.data());
    const auto dColdCam = compare_frames(cCold, c1);
    EXPECT_LE(dColdCam.maxAbs, 2)
        << "Initial StageDesk render contaminated CameraView! max=" << dColdCam.maxAbs;
    live_close(sCold, liveCold);
    doc_teardown(*dCold);
    doc_close_file(*dCold);
    delete dCold;
    close_stage(sCold);

    live_close(s, live->desk);
    live->desk = nullptr;
    live_close(s, live);
    doc_teardown(*d);
    doc_close_file(*d);
    delete d;
    StagePool::reset(s);
  }

  EXPECT_EQ(runtime_error_count(), errBefore)
      << last_runtime_error().runtime << ": " << last_runtime_error().message;
}

// ============================================================================
// INVARIANT 9: Cross-Pipeline Parity (Pure Dawn vs Filament Hybrid)
//   Adding a tiny far-corner 3D solid (which switches the scene from Pure Dawn
//   to Filament) MUST NOT shift colors, opacity, blend modes, strokes, crops,
//   track mattes, or LayerFX on existing layers in the central viewport.
// ============================================================================
TEST_F(InvariantPolice, CrossPipelineParity_PureDawnVsFilament) {
  const uint64_t errBefore = runtime_error_count();

  const std::string blurFx =
      find_repo("shelves/effects/blur/Blur (Sashimono).fs", cwd_->prev);
  const std::string fontPath = find_test_font();
  ASSERT_FALSE(blurFx.empty());

  auto compare_center = [](const std::vector<uint8_t>& a,
                           const std::vector<uint8_t>& b, int w, int h) {
    // Compare central 80% region (overall mean + non-edge interior p99).
    std::vector<int> interiorDiffs;
    double sumAll = 0.0, sumInt = 0.0;
    int countAll = 0;
    for (int y = h * 15 / 100; y < h * 85 / 100; ++y) {
      for (int x = w * 15 / 100; x < w * 85 / 100; ++x) {
        const size_t k = ((size_t)y * (size_t)w + (size_t)x) * 4u;
        const int d = std::max({std::abs((int)a[k] - (int)b[k]),
                                std::abs((int)a[k + 1] - (int)b[k + 1]),
                                std::abs((int)a[k + 2] - (int)b[k + 2])});
        sumAll += d;
        ++countAll;
        int localSpan = 0;
        for (int dy = -1; dy <= 1; ++dy) {
          for (int dx = -1; dx <= 1; ++dx) {
            const size_t nk = ((size_t)(y + dy) * (size_t)w + (size_t)(x + dx)) * 4u;
            localSpan = std::max({localSpan,
                                  std::abs((int)a[k] - (int)a[nk]),
                                  std::abs((int)a[k + 1] - (int)a[nk + 1]),
                                  std::abs((int)a[k + 2] - (int)a[nk + 2])});
          }
        }
        if (localSpan <= 16) {
          interiorDiffs.push_back(d);
          sumInt += d;
        }
      }
    }
    std::sort(interiorDiffs.begin(), interiorDiffs.end());
    const double meanAll = countAll > 0 ? sumAll / (double)countAll : 255.0;
    const double meanInt =
        interiorDiffs.empty() ? 255.0 : sumInt / (double)interiorDiffs.size();
    const double p99Int =
        interiorDiffs.empty()
            ? 255.0
            : (double)interiorDiffs[(interiorDiffs.size() * 99) / 100];
    return std::tuple<double, double, double>{meanAll, meanInt, p99Int};
  };

  struct ParityCase {
    const char* name;
    bool cubeBelow;  // true: 2D sits ABOVE 3D (0x04 dawnOverlay); false: below 3D (0x01)
    double maxMeanAll;
    double maxP99Int;
    std::function<void(Doc&)> setup;
  };
  std::vector<ParityCase> cases = {
      {"overlay_2d_opacity_gradient", true, 1.5, 4.0,
       [](Doc& d) {
         const int bg = doc_add(d, "shape", "rect");
         doc_say(d, bg, "space", "2d");
         doc_say(d, bg, "fill", "f59e0b");
         doc_say(d, bg, "stroke", "");
         doc_set(d, bg, "size", 1.2);
         const int fg = doc_add(d, "shape", "circle");
         doc_say(d, fg, "space", "2d");
         doc_say(d, fg, "fill", "3b82f6 ef4444");
         doc_say(d, fg, "stroke", "");
         doc_set(d, fg, "opacity", 0.6);
         doc_set(d, fg, "size", 1.1);
       }},
      {"overlay_2d_multiply_screen", true, 1.5, 4.0,
       [](Doc& d) {
         const int bg = doc_add(d, "shape", "rect");
         doc_say(d, bg, "space", "2d");
         doc_say(d, bg, "fill", "60a5fa");
         doc_say(d, bg, "stroke", "");
         doc_set(d, bg, "size", 1.3);
         const int m = doc_add(d, "shape", "circle");
         doc_say(d, m, "space", "2d");
         doc_say(d, m, "fill", "f97316");
         doc_say(d, m, "blend", "multiply");
         doc_set(d, m, "x", -0.35);
         const int sc = doc_add(d, "shape", "circle");
         doc_say(d, sc, "space", "2d");
         doc_say(d, sc, "fill", "a855f7");
         doc_say(d, sc, "blend", "screen");
         doc_set(d, sc, "x", 0.35);
       }},
      {"overlay_2d_layer_fx_blur", true, 1.5, 4.0,
       [&](Doc& d) {
         const int r = doc_add(d, "shape", "rect");
         doc_say(d, r, "space", "2d");
         doc_say(d, r, "fill", "ef4444");
         doc_say(d, r, "stroke", "");
         doc_say(d, r, "fx", blurFx.c_str());
         doc_set(d, r, "js_Blur__Sashimono__radius", 24.0);
         doc_set(d, r, "size", 1.1);
       }},
      {"overlay_2d_dark_on_pure_white", true, 1.5, 4.0,
       [](Doc& d) {
         doc_say(d, 0, "background", "ffffff");
         const int c = doc_add(d, "shape", "circle");
         doc_say(d, c, "space", "2d");
         doc_say(d, c, "fill", "000000");
         doc_say(d, c, "stroke", "");
         doc_set(d, c, "opacity", 0.8);
         doc_set(d, c, "size", 1.2);
       }},
      {"below_3d_tilted_stroked_shape", false, 3.0, 4.0,
       [](Doc& d) {
         const int l = doc_add(d, "shape", "rect");
         doc_say(d, l, "space", "2.5d");
         doc_say(d, l, "fill", "cbd5e1");
         doc_say(d, l, "stroke", "e84545");
         doc_say(d, l, "stroke_align", "outside");
         doc_say(d, l, "path_ops", "bloat");
         doc_set(d, l, "stroke_width", 26.0);
         doc_set(d, l, "bloat", 0.9);
         doc_set(d, l, "rotate_x", 24.0);
         doc_set(d, l, "rotate_y", 32.0);
         doc_set(d, l, "size", 1.2);
       }},
      {"below_3d_crop_and_track_matte", false, 3.0, 4.0,
       [](Doc& d) {
         const int mask = doc_add(d, "shape", "circle");
         doc_say(d, mask, "fill", "ffffff");
         doc_say(d, mask, "stroke", "");
         doc_set(d, mask, "size", 1.2);
         const int fg = doc_add(d, "shape", "rect");
         doc_say(d, fg, "fill", "10b981");
         doc_say(d, fg, "stroke", "1d4ed8");
         doc_set(d, fg, "stroke_width", 18.0);
         doc_set(d, fg, "crop_left", 0.2);
         doc_set(d, fg, "clip", 1.0);
       }},
      {"below_3d_shader_blend_overlay_diff", false, 3.0, 6.0,
       [](Doc& d) {
         const int bg = doc_add(d, "shape", "rect");
         doc_say(d, bg, "fill", "60a5fa");
         doc_say(d, bg, "stroke", "");
         doc_set(d, bg, "size", 1.3);
         const int ov = doc_add(d, "shape", "circle");
         doc_say(d, ov, "fill", "f97316");
         doc_say(d, ov, "blend", "overlay");
         doc_set(d, ov, "x", -0.3);
         const int df = doc_add(d, "shape", "circle");
         doc_say(d, df, "fill", "a855f7");
         doc_say(d, df, "blend", "difference");
         doc_set(d, df, "x", 0.3);
       }},
      {"below_3d_static_multiply_screen_add", false, 3.0, 6.0,
       [](Doc& d) {
         const int bg = doc_add(d, "shape", "rect");
         doc_say(d, bg, "fill", "60a5fa");
         doc_say(d, bg, "stroke", "");
         doc_set(d, bg, "size", 1.4);
         const int m = doc_add(d, "shape", "circle");
         doc_say(d, m, "fill", "f97316");
         doc_say(d, m, "stroke", "");
         doc_say(d, m, "blend", "multiply");
         doc_set(d, m, "size", 0.55);
         doc_set(d, m, "x", -0.45);
         const int sc = doc_add(d, "shape", "circle");
         doc_say(d, sc, "fill", "a855f7");
         doc_say(d, sc, "stroke", "");
         doc_say(d, sc, "blend", "screen");
         doc_set(d, sc, "size", 0.55);
         doc_set(d, sc, "x", 0.0);
         const int ad = doc_add(d, "shape", "circle");
         doc_say(d, ad, "fill", "22c55e");
         doc_say(d, ad, "stroke", "");
         doc_say(d, ad, "blend", "add");
         doc_set(d, ad, "opacity", 0.6);
         doc_set(d, ad, "size", 0.55);
         doc_set(d, ad, "x", 0.45);
       }},
      {"overlay_2d_semitransparent_luma_matte", true, 3.0, 6.0,
       [](Doc& d) {
         const int grp = doc_add(d, "shape", "null");
         doc_say(d, grp, "space", "2d");
         doc_say(d, grp, "group_mask", "mask");
         const int fg = doc_add(d, "shape", "rect");
         doc_set(d, fg, "parent", (double)grp);
         doc_say(d, fg, "space", "2d");
         doc_say(d, fg, "fill", "10b981");
         doc_say(d, fg, "stroke", "");
         doc_say(d, fg, "clip_matte", "luma");
         doc_set(d, fg, "size", 1.1);
         const int mask = doc_add(d, "shape", "circle");
         doc_set(d, mask, "parent", (double)grp);
         doc_say(d, mask, "space", "2d");
         doc_say(d, mask, "fill", "ffffff80 ffffff80");
         doc_say(d, mask, "stroke", "");
         doc_set(d, mask, "size", 1.2);
       }},
      {"below_3d_text_with_stroke_and_bg", false, 3.5, 4.0,
       [&](Doc& d) {
         ASSERT_FALSE(fontPath.empty()) << "Test font required for text parity";
         const int t = doc_add(d, "text", fontPath.c_str());
         doc_say(d, t, "text", "PARITY");
         doc_say(d, t, "fill", "0f172a");
         doc_say(d, t, "stroke", "ef4444");
         doc_say(d, t, "text_bg", "fde047");
         doc_set(d, t, "stroke_width", 12.0);
         doc_set(d, t, "size", 0.85);
       }},
  };

  PoliceRig rig;
  for (const ParityCase& pc : cases) {
    SCOPED_TRACE(std::string("dawn_vs_filament_") + pc.name);
    rig.ResetDoc();
    Doc& d = *rig.doc;
    doc_say(d, 0, "behind", "colour");
    doc_say(d, 0, "background", "f8fafc");
    doc_set(d, 0, "wide", 1920.0);
    doc_set(d, 0, "high", 1080.0);
    pc.setup(d);

    const uint64_t dawnBefore = rig.stage.dawnComposeCount;
    const uint64_t filBefore = rig.stage.filamentRenderCount;
    const auto fDawn = rig.Render(0.0);
    const bool usedPureDawn = (rig.stage.dawnComposeCount > dawnBefore &&
                               rig.stage.filamentRenderCount == filBefore);

    // Trigger Filament hybrid path with a tiny off-corner 3D solid cube.
    rig.ResetDoc();
    Doc& dFil = *rig.doc;
    doc_say(dFil, 0, "behind", "colour");
    doc_say(dFil, 0, "background", "f8fafc");
    doc_set(dFil, 0, "wide", 1920.0);
    doc_set(dFil, 0, "high", 1080.0);
    auto addCube = [](Doc& target) {
      const int trig = doc_add(target, "solid", "cube");
      doc_say(target, trig, "space", "3d");
      doc_say(target, trig, "fill", "808080");
      doc_set(target, trig, "size", 0.05);
      doc_set(target, trig, "x", -2.6);
      doc_set(target, trig, "y", -1.4);
    };
    if (pc.cubeBelow) addCube(dFil);
    pc.setup(dFil);
    if (!pc.cubeBelow) addCube(dFil);
    const uint64_t filBefore2 = rig.stage.filamentRenderCount;
    const auto fFil = rig.Render(0.0);
    const bool usedFilament = (rig.stage.filamentRenderCount > filBefore2);

    const auto [meanAll, meanInt, p99Int] =
        compare_center(fDawn, fFil, PoliceRig::kW, PoliceRig::kH);
    EXPECT_TRUE(usedPureDawn) << "Expected Pure Dawn for " << pc.name;
    EXPECT_TRUE(usedFilament) << "Expected Filament trigger for " << pc.name;
    EXPECT_LT(meanAll, pc.maxMeanAll) << "Pure Dawn != Filament mean diff for " << pc.name;
    EXPECT_LT(meanInt, 2.0) << "Pure Dawn != Filament interior mean diff for " << pc.name;
    EXPECT_LT(p99Int, pc.maxP99Int) << "Pure Dawn != Filament interior p99 diff for " << pc.name;
  }

  // Filament matte.mat luma guard: premultiplied semi-transparent white (#ffffff80)
  // must NOT double-apply alpha (a^2 * luma) — it must match both alpha-matte (#ffffff80)
  // and opaque 50%-luma gray (#808080), and opaque black over white in a group luma matte
  // must occlude the white beneath.
  {
    SCOPED_TRACE("filament_matte_luma_no_double_alpha_and_group_occlusion");
    auto renderFilamentMatte = [&](const char* maskFill, const char* clipMatte) {
      rig.ResetDoc();
      Doc& d = *rig.doc;
      doc_say(d, 0, "behind", "colour");
      doc_say(d, 0, "background", "1e293b");
      doc_set(d, 0, "wide", 1920.0);
      doc_set(d, 0, "high", 1080.0);
      const int grp = doc_add(d, "shape", "null");
      doc_say(d, grp, "group_mask", "mask");
      const int fg = doc_add(d, "shape", "rect");
      doc_set(d, fg, "parent", (double)grp);
      doc_say(d, fg, "fill", "10b981");
      doc_say(d, fg, "stroke", "");
      doc_say(d, fg, "clip_matte", clipMatte);
      doc_set(d, fg, "size", 1.1);
      const int mask = doc_add(d, "shape", "circle");
      doc_set(d, mask, "parent", (double)grp);
      doc_say(d, mask, "fill", maskFill);
      doc_say(d, mask, "stroke", "");
      doc_set(d, mask, "size", 1.2);
      const int cube = doc_add(d, "solid", "cube");
      doc_say(d, cube, "space", "3d");
      doc_set(d, cube, "size", 0.05);
      doc_set(d, cube, "x", -2.6);
      doc_set(d, cube, "y", -1.4);
      return rig.Render(0.0);
    };
    const auto semiLuma = renderFilamentMatte("ffffff80 ffffff80", "luma");
    const auto semiAlpha = renderFilamentMatte("ffffff80 ffffff80", "alpha");
    const auto grayLuma = renderFilamentMatte("808080", "luma");
    const auto dSemiVsAlpha = compare_frames(semiLuma, semiAlpha);
    const auto dSemiVsGray = compare_frames(semiLuma, grayLuma);
    EXPECT_LE(dSemiVsAlpha.maxAbs, 2)
        << "matte.mat double-multiplied alpha on semi-transparent luma matte vs alpha matte! max="
        << dSemiVsAlpha.maxAbs;
    EXPECT_LE(dSemiVsGray.maxAbs, 2)
        << "matte.mat semi-transparent white luma matte diverged from opaque #808080 luma matte! max="
        << dSemiVsGray.maxAbs;

    // Group luma matte: opaque black inner circle on top of opaque white outer circle
    // must occlude the white at center (src.a = p.a = 1.0, not c = 0.0).
    rig.ResetDoc();
    Doc& dg = *rig.doc;
    doc_say(dg, 0, "behind", "colour");
    doc_say(dg, 0, "background", "1e293b");
    doc_set(dg, 0, "wide", 1920.0);
    doc_set(dg, 0, "high", 1080.0);
    const int grp = doc_add(dg, "shape", "null");
    const int outer = doc_add(dg, "shape", "circle");
    doc_set(dg, outer, "parent", (double)grp);
    doc_say(dg, outer, "fill", "ffffff");
    doc_say(dg, outer, "stroke", "");
    doc_set(dg, outer, "size", 1.3);
    const int inner = doc_add(dg, "shape", "circle");
    doc_set(dg, inner, "parent", (double)grp);
    doc_say(dg, inner, "fill", "000000");
    doc_say(dg, inner, "stroke", "");
    doc_set(dg, inner, "size", 0.5);
    const int fg = doc_add(dg, "shape", "rect");
    doc_say(dg, fg, "fill", "10b981");
    doc_say(dg, fg, "stroke", "");
    doc_say(dg, fg, "clip_matte", "luma");
    doc_set(dg, fg, "size", 1.2);
    doc_set(dg, fg, "clip", 1.0);
    const int cube = doc_add(dg, "solid", "cube");
    doc_say(dg, cube, "space", "3d");
    doc_set(dg, cube, "size", 0.05);
    doc_set(dg, cube, "x", -2.6);
    doc_set(dg, cube, "y", -1.4);
    const auto grpFrame = rig.Render(0.0);
    const size_t ck = ((size_t)(PoliceRig::kH / 2) * PoliceRig::kW + PoliceRig::kW / 2) * 4u;
    // Center is under opaque black -> must show background #1e293b (30,41,59), not green (16,185,129).
    EXPECT_LT((int)grpFrame[ck + 1], 70)
        << "Group luma matte failed to occlude white with black top layer! centerG="
        << (int)grpFrame[ck + 1];
  }

  // Continuity guard: opacity 0.992 -> 0.994 -> 0.996 in Filament must be smooth (no threshold pop).
  {
    SCOPED_TRACE("filament_opacity_continuity_0994_vs_0996");
    rig.ResetDoc();
    Doc& d = *rig.doc;
    doc_say(d, 0, "behind", "colour");
    doc_say(d, 0, "background", "ffffff");
    const int c = doc_add(d, "shape", "circle");
    doc_say(d, c, "fill", "000000");
    doc_say(d, c, "stroke", "");
    doc_set(d, c, "size", 1.2);
    const int trig = doc_add(d, "solid", "cube");
    doc_say(d, trig, "space", "3d");
    doc_set(d, trig, "size", 0.05);
    doc_set(d, trig, "x", -2.6);
    doc_set(d, trig, "y", -1.4);
    doc_set(d, c, "opacity", 0.992);
    const auto f992 = rig.Render(0.0);
    doc_set(d, c, "opacity", 0.994);
    const auto f994 = rig.Render(0.0);
    doc_set(d, c, "opacity", 0.996);
    const auto f996 = rig.Render(0.0);
    const auto step1 = compare_frames(f992, f994);
    const auto step2 = compare_frames(f994, f996);
    EXPECT_LE(std::abs(step2.maxAbs - step1.maxAbs), 12)
        << "Opacity discontinuity pop on #ffffff at 0.994->0.996! step1=" << step1.maxAbs
        << " step2=" << step2.maxAbs;
    doc_say(d, 0, "background", "e2e8f0");
    doc_set(d, c, "opacity", 0.994);
    const auto gA = rig.Render(0.0);
    doc_set(d, c, "opacity", 0.996);
    const auto gB = rig.Render(0.0);
    const auto gDiff = compare_frames(gA, gB);
    EXPECT_LE(gDiff.maxAbs, 6)
        << "Opacity discontinuity pop on #e2e8f0 at 0.994->0.996! max=" << gDiff.maxAbs;
  }

  EXPECT_EQ(runtime_error_count(), errBefore)
      << last_runtime_error().runtime << ": " << last_runtime_error().message;
}

TEST_F(InvariantPolice, AuditWavesPolice_ClearExportTextAlignAndSlidePasteKeys) {
  PoliceRig rig;
  Doc& d = *rig.doc;
  const uint64_t errBefore = runtime_error_count();

  // 1. Clear export (`behind="clear"` + `transparentStage=true`) yields alpha==0 on background corners.
  doc_say(d, 0, "behind", "clear");
  rig.stage.transparentStage = true;
  const int dot = doc_add(d, "shape", "circle");
  doc_say(d, dot, "fill", "ef4444");
  doc_say(d, dot, "stroke", "");
  doc_set(d, dot, "size", 0.25);
  const auto clearFrame = rig.Render(0.0);
  EXPECT_EQ(clearFrame[3], 0u) << "Clear export corner must have alpha == 0";
  const size_t centerIdx =
      ((size_t)(PoliceRig::kH / 2) * PoliceRig::kW + PoliceRig::kW / 2) * 4u;
  EXPECT_GT(clearFrame[centerIdx + 3], 200u);
  rig.stage.transparentStage = false;
  doc_say(d, 0, "behind", "colour");
  doc_say(d, 0, "background", "ffffff");
  doc_set(d, dot, "visible", 0.0);

  // 2. Horizontal text `align=0` is left-aligned (continuous at 0 -> 0.001, no forced center jump).
  const std::string fontPath = find_test_font();
  if (!fontPath.empty()) {
    const int tx = doc_add(d, "text", fontPath.c_str());
    doc_say(d, tx, "text", "LEFT\nLONG LINE HERE");
    doc_say(d, tx, "fill", "111827");
    doc_set(d, tx, "size", 0.5);
    doc_set(d, tx, "align", 0.0);
    const auto a0 = rig.Render(0.0);
    doc_set(d, tx, "align", 0.001);
    const auto aEps = rig.Render(0.0);
    const auto diff = compare_frames(a0, aEps);
    EXPECT_LT(diff.meanAbs, 2.0)
        << "Horizontal text align=0 jumped to center! mean=" << diff.meanAbs;
    doc_set(d, tx, "visible", 0.0);
  }

  // 3. slide_keys & paste_keys preserve word keyframes, collision offsets, and clear Bezier on Linear paste.
  auto runAnimCmd = [&](const char* cmd, int layer, const std::string& word) {
    Motolii m{};
    m.d = &d;
    m.s = &rig.stage;
    std::string name, said;
    LaterContext ctx{&m, layer, name, word, 0.0, said};
    for (const LaterEntry& e : later_animation_handlers()) {
      if (e.cmd == cmd) return e.fn(ctx);
    }
    return 0;
  };
  const int l = doc_add(d, "shape", "rect");
  ASSERT_TRUE(doc_key_word(d, l, "fill", 0.0, "ff0000", "step"));
  ASSERT_TRUE(doc_key_word(d, l, "fill", 1.0, "00ff00", "step"));
  // Slide word keyframe at t=1.0 -> t=2.0.
  EXPECT_EQ(runAnimCmd("slide_keys", 0,
                       std::to_string(l) + "\tfill\t1\t2\t0\tstep"),
            1);
  EXPECT_EQ(doc_word_at(d, l, "fill", 2.0), "00ff00");
  // Paste word keyframes onto overlapping timestamps (0->2, 2->3): 2nd key must keep original value ("00ff00"), not overwritten "ff0000"!
  EXPECT_EQ(runAnimCmd("paste_keys", 0,
                       std::to_string(l) + "\tfill\t2\t0\tstep\t" +
                           std::to_string(l) + ":0\n" + std::to_string(l) +
                           "\tfill\t3\t0\tstep\t" + std::to_string(l) + ":2"),
            1);
  EXPECT_EQ(doc_word_at(d, l, "fill", 2.0), "ff0000");
  EXPECT_EQ(doc_word_at(d, l, "fill", 3.0), "00ff00");

  // Camera `target` doc_base_number stays step-held (never linearly interpolates layer IDs).
  const int cam = doc_add(d, "camera", "camera");
  const int tgtA = doc_add(d, "shape", "rect");
  const int tgtB = doc_add(d, "shape", "circle");
  ASSERT_GT(cam, 0);
  ASSERT_TRUE(doc_key(d, cam, "target", 0.0, (double)tgtA));
  ASSERT_TRUE(doc_key(d, cam, "target", 1.0, (double)tgtB));
  EXPECT_NEAR(doc_base_number(d, cam, "target", 0.5, 0.0), (double)tgtA, 1e-6);

  // Slide two numeric keys onto the same target t=2.0: collision offset (+1e-4) must preserve both!
  ASSERT_TRUE(doc_key(d, l, "x", 0.0, 0.1));
  ASSERT_TRUE(doc_key(d, l, "x", 1.0, 0.9));
  EXPECT_EQ(runAnimCmd("slide_keys", 0,
                       std::to_string(l) + "\tx\t0\t2.0\t0.1\t\n" +
                           std::to_string(l) + "\tx\t1\t2.0\t0.9\t"),
            1);
  const auto slid = doc_keys_of(d, l, "x");
  ASSERT_EQ(slid.at.size(), 2u);
  EXPECT_NEAR(slid.at[0], 2.0, 1e-6);
  EXPECT_NEAR(slid.at[1], 2.0001, 1e-6);

  // Paste Linear ("") over a Bezier keyframe must clear stale Bezier easing.
  ASSERT_TRUE(doc_easing(d, l, "x", 2.0, "bezier 0.2 0.8 0.4 0.9"));
  EXPECT_EQ(runAnimCmd("paste_keys", 0,
                       std::to_string(l) + "\tx\t2.0\t0.25\t"),
            1);
  const auto pasted = doc_keys_of(d, l, "x");
  ASSERT_FALSE(pasted.interp.empty());
  EXPECT_EQ(pasted.interp[0].kind, Interp::Linear);

  // 4. Pen 1st vertex outgoing Bezier handle is preserved as cubic C on 2nd click.
  const int pen = doc_pen(d, 0, 100.0, 100.0, 40.0, -30.0);
  ASSERT_GT(pen, 0);
  ASSERT_GT(doc_pen(d, pen, 300.0, 100.0, 0.0, 0.0), 0);
  const std::string pathWord = doc_word(d, pen, "path");
  EXPECT_NE(pathWord.find('C'), std::string::npos)
      << "First vertex outgoing handle was dropped: " << pathWord;

  EXPECT_EQ(runtime_error_count(), errBefore);
}

TEST_F(InvariantPolice, WhiteBackgroundCompositionInvariants) {
  const uint64_t errBefore = runtime_error_count();
  PoliceRig rig;
  if (!rig.stage.dawn) GTEST_SKIP() << "Dawn WebGPU unavailable";

  auto pxAt = [](const std::vector<uint8_t>& buf, int x, int y) {
    const size_t o = ((size_t)y * PoliceRig::kW + (size_t)x) * 4u;
    return std::array<int, 4>{buf[o], buf[o + 1], buf[o + 2], buf[o + 3]};
  };
  const int cx = PoliceRig::kW / 2, cy = PoliceRig::kH / 2;

  auto setupWhiteBg = [&](Doc& d) {
    doc_say(d, 0, "behind", "colour");
    doc_say(d, 0, "background", "ffffff");
  };

  std::vector<std::string> createdFiles;
  auto trackFxFiles = [&](Doc& d, int layer) {
    std::istringstream ss(doc_word(d, layer, "fx"));
    for (std::string tok; ss >> tok;) {
      const size_t sep = tok.find(':');
      const std::string p =
          (sep != std::string::npos && sep <= 8) ? tok.substr(sep + 1) : tok;
      if (!p.empty()) createdFiles.push_back(p);
    }
  };

  const std::string rawGenWgsl =
      "@fragment fn fragMain(@location(0) uv: vec2f) -> @location(0) vec4f {\n"
      "  return vec4f(0.15, 0.55, 0.90, 1.0);\n"
      "}\n";
  const std::string rawPassthroughFilterWgsl =
      "@group(0) @binding(0) var src: texture_2d<f32>;\n"
      "@group(0) @binding(1) var smp: sampler;\n"
      "@fragment fn filterMain(@location(0) uv: vec2f) -> @location(0) vec4f {\n"
      "  return textureSampleLevel(src, smp, uv, 0.0);\n"
      "}\n";

  // 1. Single object + pasted 0-texture WGSL generator: masks to object, keeps white BG.
  {
    SCOPED_TRACE("single_object_pasted_0tex_wgsl_generator");
    rig.ResetDoc();
    Doc& d = *rig.doc;
    setupWhiteBg(d);
    const int circle = doc_add(d, "shape", "circle");
    ASSERT_GT(circle, 0);
    doc_say(d, circle, "fill", "ff0000");
    doc_say(d, circle, "stroke", "");
    doc_set(d, circle, "size", 0.55);
    const int applied = doc_door(d, rawGenWgsl, circle);
    ASSERT_EQ(applied, circle) << d.error;
    trackFxFiles(d, circle);
    const auto frame = rig.Render(0.0);
    const auto center = pxAt(frame, cx, cy);
    const auto corner = pxAt(frame, 8, 8);
    EXPECT_NEAR(center[0], 38, 12);
    EXPECT_NEAR(center[1], 140, 12);
    EXPECT_NEAR(center[2], 230, 12);
    EXPECT_GE(corner[0], 253);
    EXPECT_GE(corner[1], 253);
    EXPECT_GE(corner[2], 253);
  }

  // 2. Composite Group + opaque WGSL generator: clips to group silhouette, keeps white BG.
  {
    SCOPED_TRACE("composite_group_opaque_wgsl_keeps_white_bg");
    rig.ResetDoc();
    Doc& d = *rig.doc;
    setupWhiteBg(d);
    const int grp = doc_add(d, "shape", "null");
    ASSERT_GT(grp, 0);
    doc_say(d, grp, "group_apply", "composite");
    const int child = doc_add(d, "shape", "circle");
    ASSERT_GT(child, 0);
    doc_say(d, child, "fill", "ff0000");
    doc_say(d, child, "stroke", "");
    doc_set(d, child, "size", 0.5);
    doc_set(d, child, "parent", (double)grp);
    const int applied = doc_door(d, rawGenWgsl, grp);
    ASSERT_EQ(applied, grp) << d.error;
    trackFxFiles(d, grp);
    const auto frame = rig.Render(0.0);
    const auto center = pxAt(frame, cx, cy);
    const auto corner = pxAt(frame, 8, 8);
    EXPECT_NEAR(center[2], 230, 12);
    EXPECT_GE(corner[0], 253);
    EXPECT_GE(corner[1], 253);
    EXPECT_GE(corner[2], 253);
  }

  // 3. Copy Background (no FX & pasted whole-screen WGSL filter) preserves white BG and mid-gray.
  {
    SCOPED_TRACE("copy_background_tonekeep_and_whole_screen_wgsl");
    rig.ResetDoc();
    Doc& d = *rig.doc;
    setupWhiteBg(d);
    const int gray = doc_add(d, "shape", "rect");
    ASSERT_GT(gray, 0);
    doc_say(d, gray, "fill", "808080");
    doc_say(d, gray, "stroke", "");
    doc_set(d, gray, "size", 0.6);
    const auto base = rig.Render(0.0);
    const auto baseCenter = pxAt(base, cx, cy);
    const auto baseCorner = pxAt(base, 8, 8);
    EXPECT_NEAR(baseCenter[0], 128, 4);
    EXPECT_GE(baseCorner[0], 253);

    // 3a. Copy Background with NO FX must not double-apply toneKeep.
    const int adjPlain = doc_add(d, "shape", "rect");
    ASSERT_GT(adjPlain, 0);
    doc_fit(d, adjPlain, "stretch");
    doc_say(d, adjPlain, "fill", "behind");
    const auto plainFrame = rig.Render(0.0);
    const auto plainCenter = pxAt(plainFrame, cx, cy);
    const auto plainCorner = pxAt(plainFrame, 8, 8);
    EXPECT_NEAR(plainCenter[0], baseCenter[0], 5);
    EXPECT_NEAR(plainCenter[1], baseCenter[1], 5);
    EXPECT_NEAR(plainCenter[2], baseCenter[2], 5);
    EXPECT_GE(plainCorner[0], 253);
    EXPECT_GE(plainCorner[1], 253);
    EXPECT_GE(plainCorner[2], 253);

    // 3b. Unselected paste of filter WGSL auto-creates Copy Background (`fill="behind"`)
    //     and preserves both flat white BG and mid-gray without toneKeep washout.
    const int adjFx = doc_door(d, rawPassthroughFilterWgsl, 0);
    ASSERT_GT(adjFx, 0) << d.error;
    EXPECT_EQ(doc_word(d, adjFx, "fill"), "behind");
    trackFxFiles(d, adjFx);
    const auto fxFrame = rig.Render(0.0);
    const auto fxCenter = pxAt(fxFrame, cx, cy);
    const auto fxCorner = pxAt(fxFrame, 8, 8);
    EXPECT_NEAR(fxCenter[0], baseCenter[0], 5);
    EXPECT_NEAR(fxCenter[1], baseCenter[1], 5);
    EXPECT_NEAR(fxCenter[2], baseCenter[2], 5);
    EXPECT_GE(fxCorner[0], 253);
    EXPECT_GE(fxCorner[1], 253);
    EXPECT_GE(fxCorner[2], 253);
  }

  // 4. Partial opacity over flat #FFFFFF white backdrop uses perceptual sRGB over
  //    (no HDR 23.6 toneKeep washout at opacity 0.50 or 0.92).
  {
    SCOPED_TRACE("partial_opacity_over_white_backdrop_is_perceptual_srgb");
    rig.ResetDoc();
    Doc& d = *rig.doc;
    setupWhiteBg(d);
    const int dark = doc_add(d, "shape", "rect");
    ASSERT_GT(dark, 0);
    doc_say(d, dark, "fill", "000000");
    doc_say(d, dark, "stroke", "");
    doc_set(d, dark, "size", 0.6);

    doc_set(d, dark, "opacity", 0.5);
    const auto half = rig.Render(0.0);
    const auto halfCenter = pxAt(half, cx, cy);
    const auto halfCorner = pxAt(half, 8, 8);
    EXPECT_NEAR(halfCenter[0], 128, 10);
    EXPECT_NEAR(halfCenter[1], 128, 10);
    EXPECT_NEAR(halfCenter[2], 128, 10);
    EXPECT_GE(halfCorner[0], 253);

    doc_set(d, dark, "opacity", 0.92);
    const auto nearOpaque = rig.Render(0.0);
    const auto nearCenter = pxAt(nearOpaque, cx, cy);
    EXPECT_NEAR(nearCenter[0], 20, 10);
    EXPECT_NEAR(nearCenter[1], 20, 10);
    EXPECT_NEAR(nearCenter[2], 20, 10);
  }

  // 5. Pasted verbatim Three.js TSL scene moves directly via host `x` transform
  //    while keeping flat #FFFFFF white backdrop intact.
  {
    SCOPED_TRACE("pasted_verbatim_three_tsl_moves_via_host_transform");
    rig.ResetDoc();
    Doc& d = *rig.doc;
    setupWhiteBg(d);
    const std::string tslSrc =
        "import * as THREE from 'three/webgpu';\n"
        "import { color } from 'three/tsl';\n"
        "const camera = new THREE.PerspectiveCamera(45, 16/9, 0.1, 50);\n"
        "camera.position.set(0, 0, 4.0);\n"
        "const scene = new THREE.Scene();\n"
        "scene.background = new THREE.Color(0x0b1026);\n"
        "const mat = new THREE.MeshBasicNodeMaterial();\n"
        "mat.colorNode = color(0xe02424);\n"
        "scene.add(new THREE.Mesh(new THREE.BoxGeometry(1.4, 1.4, 1.4), mat));\n"
        "const renderer = new THREE.WebGPURenderer({ antialias: true });\n"
        "renderer.setSize(window.innerWidth, window.innerHeight);\n"
        "renderer.setAnimationLoop(() => renderer.render(scene, camera));\n";
    const int tslLayer = doc_door(d, tslSrc, 0);
    ASSERT_GT(tslLayer, 0) << d.error;
    trackFxFiles(d, tslLayer);

    // At x = 0: red cube sits in center, left side is white #FFFFFF.
    const auto centered = rig.Render(0.0);
    EXPECT_GT(pxAt(centered, cx, cy)[0], 180);
    EXPECT_LT(pxAt(centered, cx, cy)[2], 90);
    EXPECT_GE(pxAt(centered, 16, cy)[0], 250);
    EXPECT_GE(pxAt(centered, 16, cy)[2], 250);

    // Translate right via native host `x` (no lil-gui needed): center turns white, right side turns red.
    doc_set(d, tslLayer, "x", 1.8);
    const auto shifted = rig.Render(0.0);
    EXPECT_GE(pxAt(shifted, cx, cy)[0], 245);
    EXPECT_GE(pxAt(shifted, cx, cy)[1], 245);
    EXPECT_GE(pxAt(shifted, cx, cy)[2], 245);
    const int rightX = std::min(PoliceRig::kW - 16, cx + PoliceRig::kW / 3);
    EXPECT_GT(pxAt(shifted, rightX, cy)[0], 170);
    EXPECT_LT(pxAt(shifted, rightX, cy)[2], 100);
  }

  // 6. Pasted Shadertoy generator (no iChannel0 in user source) masks cleanly
  //    to its target shape and preserves flat #FFFFFF white corners.
  {
    SCOPED_TRACE("pasted_shadertoy_generator_masks_to_shape_and_keeps_white_bg");
    rig.ResetDoc();
    Doc& d = *rig.doc;
    setupWhiteBg(d);
    const int circle = doc_add(d, "shape", "circle");
    ASSERT_GT(circle, 0);
    doc_say(d, circle, "fill", "ffffff");
    doc_say(d, circle, "stroke", "");
    doc_set(d, circle, "size", 0.55);
    const std::string stSrc =
        "void mainImage(out vec4 fragColor, in vec2 fragCoord) {\n"
        "  fragColor = vec4(0.95, 0.25, 0.55, 1.0);\n"
        "}\n";
    const int applied = doc_door(d, stSrc, circle);
    ASSERT_EQ(applied, circle) << d.error;
    trackFxFiles(d, circle);
    const auto frame = rig.Render(0.0);
    const auto center = pxAt(frame, cx, cy);
    const auto corner = pxAt(frame, 8, 8);
    EXPECT_GT(center[0], 200);
    EXPECT_LT(center[1], 100);
    EXPECT_GE(corner[0], 253);
    EXPECT_GE(corner[1], 253);
    EXPECT_GE(corner[2], 253);
  }

  for (const std::string& p : createdFiles) {
    std::error_code ec;
    std::filesystem::remove(p, ec);
  }
  EXPECT_EQ(runtime_error_count(), errBefore);
}

TEST_F(InvariantPolice, ExtrudedOpacityAndMultiCopyMatteOnWhiteBackdrop) {
  PoliceRig rig;
  const int errBefore = runtime_error_count();
  const int cx = PoliceRig::kW / 2;
  const int cy = PoliceRig::kH / 2;

  auto setupWhiteBg = [](Doc& d) {
    doc_say(d, 0, "behind", "colour");
    doc_say(d, 0, "background", "ffffff");
  };
  auto pxAt = [](const std::vector<uint8_t>& rgba, int x, int y) {
    const size_t off =
        ((size_t)y * (size_t)PoliceRig::kW + (size_t)x) * 4u;
    return std::array<int, 3>{rgba[off], rgba[off + 1], rgba[off + 2]};
  };

  // 1. Concave 3D extruded star at partial opacity (0.55) over #FFFFFF must fade
  //    both front face and extruded side walls uniformly (no opaque dark overdraw).
  {
    SCOPED_TRACE("concave_3d_extruded_star_opacity_55_on_white");
    Doc& d = *rig.doc;
    setupWhiteBg(d);
    const int star = doc_add(d, "shape", "star");
    ASSERT_GT(star, 0);
    doc_say(d, star, "fill", "1e2430");
    doc_say(d, star, "stroke", "");
    doc_set(d, star, "size", 1.35);
    doc_set(d, star, "scale_z", 1.5);
    doc_set(d, star, "rotate_x", 24.0);
    doc_set(d, star, "rotate_y", 36.0);
    doc_set(d, star, "opacity", 0.55);

    const auto frame = rig.Render(0.0);
    const auto corner = pxAt(frame, 8, 8);
    EXPECT_GE(corner[0], 253);
    EXPECT_GE(corner[1], 253);
    EXPECT_GE(corner[2], 253);

    int shapePx = 0;
    int darkOverdrawPx = 0;
    for (int y = 0; y < PoliceRig::kH; ++y) {
      for (int x = 0; x < PoliceRig::kW; ++x) {
        const auto p = pxAt(frame, x, y);
        const int lum = (p[0] + p[1] + p[2]) / 3;
        if (lum < 230) {
          ++shapePx;
          if (lum < 85) ++darkOverdrawPx;
        }
      }
    }
    EXPECT_GT(shapePx, 1500) << "Extruded translucent star missing from frame";
    EXPECT_EQ(darkOverdrawPx, 0)
        << "Extruded side wall overdrew to dark opaque pixels instead of fading at opacity=0.55";

    // Negative Z-extrusion must also remain visible with handedness-aware back-face discard.
    doc_set(d, star, "scale_z", -1.5);
    doc_set(d, star, "opacity", 1.0);
    const auto negFrame = rig.Render(0.0);
    int negPx = 0;
    for (int y = 0; y < PoliceRig::kH; ++y) {
      for (int x = 0; x < PoliceRig::kW; ++x) {
        const auto p = pxAt(negFrame, x, y);
        if ((p[0] + p[1] + p[2]) / 3 < 200) ++negPx;
      }
    }
    EXPECT_GT(negPx, 1500) << "Negative scale_z extruded star vanished";
  }

  // 2. Multi-copy repeater mask (`copies > 1` + `copy_on`) in a Mask Group must
  //    reveal the clipped target across ALL copies and clean up shared matte MIs safely.
  {
    SCOPED_TRACE("multi_copy_repeater_mask_group_reveals_all_copies");
    rig.ResetDoc();
    Doc& d = *rig.doc;
    setupWhiteBg(d);

    const int guide = doc_add(d, "shape", "circle");
    ASSERT_GT(guide, 0);
    doc_set(d, guide, "size", 1.55);
    doc_set(d, guide, "opacity", 0.0);

    const int grp = doc_add(d, "shape", "null");
    ASSERT_GT(grp, 0);
    doc_say(d, grp, "group_mask", "mask");

    const int target = doc_add(d, "shape", "rect");
    ASSERT_GT(target, 0);
    doc_set(d, target, "parent", (double)grp);
    doc_say(d, target, "fill", "e02424");
    doc_say(d, target, "stroke", "");
    doc_set(d, target, "size", 2.4);
    doc_set(d, target, "scale_x", 1.8);

    const int dots = doc_add(d, "shape", "circle");
    ASSERT_GT(dots, 0);
    doc_set(d, dots, "parent", (double)grp);
    doc_say(d, dots, "fill", "111111");
    doc_say(d, dots, "stroke", "");
    doc_set(d, dots, "size", 0.55);
    doc_set(d, dots, "copies", 6.0);
    doc_set(d, dots, "copy_on", (double)guide);

    const auto frame = rig.Render(0.0);
    // Center hole and outer corners stay #FFFFFF while both left and right halves show red copies.
    EXPECT_GE(pxAt(frame, 8, 8)[0], 253);
    EXPECT_GE(pxAt(frame, 8, 8)[2], 253);
    EXPECT_GE(pxAt(frame, cx, cy)[0], 253);
    EXPECT_GE(pxAt(frame, cx, cy)[2], 253);

    int leftRed = 0, rightRed = 0;
    for (int y = 0; y < PoliceRig::kH; ++y) {
      for (int x = 0; x < PoliceRig::kW; ++x) {
        const auto p = pxAt(frame, x, y);
        if (p[0] > 180 && p[1] < 90 && p[2] < 90) {
          if (x < cx - 20) ++leftRed;
          if (x > cx + 20) ++rightRed;
        }
      }
    }
    EXPECT_GT(leftRed, 300) << "Repeater mask missed left-side copies";
    EXPECT_GT(rightRed, 300) << "Repeater mask missed right-side copies";

    // Changing copy count triggers `drop_matte_shapes` / `doc_unshape` on shared matte MI.
    doc_set(d, dots, "copies", 3.0);
    const auto rebuilt = rig.Render(0.0);
    EXPECT_GE(pxAt(rebuilt, 8, 8)[2], 253);
  }

  EXPECT_EQ(runtime_error_count(), errBefore);
}

}  // namespace
}  // namespace motolii
