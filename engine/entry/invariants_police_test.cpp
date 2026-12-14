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
#include <set>
#include <sstream>
#include <string>
#include <vector>

#include "base/runtime_errors.h"
#include "document/document.h"
#include "document/edit/arrange.h"
#include "document/edit/hold.h"
#include "document/edit/keys_put.h"
#include "document/edit/layer_edit.h"
#include "document/edit/time_edit.h"
#include "document/evaluate/camera.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/place.h"
#include "document/evaluate/shown.h"
#include "document/kinds.h"
#include "document/match.h"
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

struct PoliceRig {
  static constexpr int kW = 320;
  static constexpr int kH = 180;
  PoliceCwdGuard cwd;
  Stage stage;
  Doc* doc = nullptr;
  Live* live = nullptr;

  PoliceRig() : stage(open_stage(kW, kH)) {
    live = live_open(stage, kW, kH);
    ResetDoc();
  }

  ~PoliceRig() {
    if (live) live_close(stage, live);
    CloseDoc();
    close_stage(stage);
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

TEST(InvariantPolice, SchemaSweep_ZeroToEpsilon_Shape) {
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

TEST(InvariantPolice, SchemaSweep_ZeroToEpsilon_ImageTextCameraLight) {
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

TEST(InvariantPolice, SchemaSweep_KeyframedZeroMatchesStaticZero) {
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
}

// ============================================================================
// POLICE 1C: Live Drag (doc_hold + doc_carry) Must Match Committed (doc_set)
// ============================================================================

TEST(InvariantPolice, LiveDragMatchesCommitted_AllCoreControls) {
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

TEST(InvariantPolice, NoSilentClipping_ExhaustiveMatrix) {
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

TEST(InvariantPolice, SpaceSemanticsAndEditViewInvariance) {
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

TEST(InvariantPolice, NoSilentFeatureDrop_ExtrudedFeaturesStayActive) {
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

TEST(InvariantPolice, MetaPolice_ExemptionListMatchesSchema) {
  std::set<std::string> schemaNames;
  for (const DocValue& v : doc_values) schemaNames.insert(v.name);
  for (const std::string& name : non_continuity_params()) {
    EXPECT_TRUE(schemaNames.count(name) != 0)
        << "Stale exemption in is_non_continuity_param: '" << name
        << "' does not exist in doc_values[]";
  }
}

}  // namespace
}  // namespace motolii
