#include "stage/canvas/canvas_vector.h"

#include <filament/Camera.h>
#include <filament/Engine.h>
#include <filament/MaterialInstance.h>
#include <filament/RenderableManager.h>
#include <filament/Renderer.h>
#include <filament/TransformManager.h>
#include <gtest/gtest.h>
#include <math/mat4.h>
#include <math/vec3.h>
#include <math/vec4.h>
#include <webgpu/webgpu.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <string>
#include <vector>

#include "stage/canvas/canvas_cache.h"
#include "stage/canvas/canvas_flat.h"
#include "stage/canvas/canvas_renderables.h"
#include "stage/render/render_draw.h"
#include "stage/render/render_layers.h"
#include "stage/render/render_stage.h"

namespace motolii {
namespace {

namespace fs = std::filesystem;
using filament::math::float3;
using filament::math::float4;
using filament::math::mat4f;

// Ensure tests locate compiled .filamat materials from engine/ regardless of cwd.
struct EngineCwdGuard {
  fs::path prev;
  EngineCwdGuard() : prev(fs::current_path()) {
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
  ~EngineCwdGuard() {
    std::error_code ec;
    fs::current_path(prev, ec);
  }
};

std::string find_roboto_font() {
  fs::path p = fs::current_path();
  for (int i = 0; i < 6; ++i) {
    const fs::path cand =
        p / "third_party/filament_src/assets/fonts/Roboto-Medium.ttf";
    if (fs::is_regular_file(cand)) return cand.generic_string();
    const fs::path cand2 =
        p / "engine/third_party/filament_src/assets/fonts/Roboto-Medium.ttf";
    if (fs::is_regular_file(cand2)) return cand2.generic_string();
    if (!p.has_parent_path()) break;
    p = p.parent_path();
  }
  return "";
}

bool save_verify_enabled() {
  const char* v = std::getenv("MOTOLII_SAVE_VECTOR_VERIFY");
  return v && v[0] == '1';
}

void maybe_shoot(Stage& s, const char* name) {
  if (!save_verify_enabled()) return;
  const fs::path dir = fs::path("../../../docs/internal/verify_continuous");
  std::error_code ec;
  fs::create_directories(dir, ec);
  shoot(s, (dir / name).generic_string().c_str());
}

void setup_camera(Stage& s) {
  s.camera->setProjection(30.0, (double)s.w / (double)s.h, 0.05, 100.0,
                          filament::Camera::Fov::VERTICAL);
  s.camera->lookAt({0.0, 0.0, 6.0}, {0.0, 0.0, 0.0}, {0.0, 1.0, 0.0});
  filament::Renderer::ClearOptions clear{};
  clear.clearColor = {0.05f, 0.06f, 0.09f, 1.0f};
  clear.clear = true;
  s.renderer->setClearOptions(clear);
}

std::vector<uint8_t> render_rgba(Stage& s) {
  std::vector<uint8_t> pic((size_t)s.w * (size_t)s.h * 4u, 0u);
  for (int i = 0; i < 2; ++i) draw(s, i == 1 ? &pic : nullptr, true);
  return pic;
}

// Measures maximum single-pixel luminance jump along the middle scanline or
// column to verify crisp edge sharpness (vs blurry upscaled fixed bitmap).
int max_edge_step(const std::vector<uint8_t>& pic, int w, int h) {
  auto lum = [&](int x, int y) {
    const size_t idx = ((size_t)y * (size_t)w + (size_t)x) * 4u;
    return (int)pic[idx] * 299 + (int)pic[idx + 1] * 587 +
           (int)pic[idx + 2] * 114;
  };
  int best = 0;
  for (int y = 2; y + 2 < h; y += 2) {
    for (int x = 1; x + 1 < w; ++x) {
      best = std::max(best, std::abs(lum(x, y) - lum(x - 1, y)) / 1000);
    }
  }
  return best;
}

int count_bright_pixels(const std::vector<uint8_t>& pic, int x0, int y0, int x1,
                        int y1, int w) {
  int n = 0;
  for (int y = y0; y < y1; ++y) {
    for (int x = x0; x < x1; ++x) {
      const size_t idx = ((size_t)y * (size_t)w + (size_t)x) * 4u;
      if (pic[idx] > 40 || pic[idx + 1] > 40 || pic[idx + 2] > 40) ++n;
    }
  }
  return n;
}

TEST(VectorContinuous, ShapeZoom15xAnd3DTiltStaysRazorSharpWithinViewport) {
  EngineCwdGuard cwd;
  Stage s = open_stage(640, 360);
  ASSERT_NE(s.engine, nullptr);
  ASSERT_NE(s.dawn_device(), nullptr);
  setup_camera(s);

  Canvas2DFx fx;
  fx.ramp = {float4{1.f, 0.2f, 0.35f, 1.f}, float4{0.15f, 0.75f, 1.f, 1.f}};
  fx.rampAngle = 45.f;
  fx.edgeAlign = 1;  // outside stroke
  Canvas2DFx::Rim rim;
  rim.color = float4{1.f, 0.92f, 0.25f, 0.03f};
  rim.align = 1;
  fx.rims.push_back(rim);

  Canvas2D* d = flat(s, "star", 1.f, mat4f{}, 1.f, float3{1.f}, nullptr,
                     float4{1.f, 1.f, 1.f, 0.04f}, fx, 5.f, 0.45f, 0.05f);
  ASSERT_NE(d, nullptr);
  ASSERT_NE(d->vector, nullptr);

  // 1x render
  const auto p1 = render_rgba(s);
  EXPECT_GT(count_bright_pixels(p1, 0, 0, s.w, s.h, s.w), 2000);
  maybe_shoot(s, "01_shape_1x.png");

  // 15x zoom + 3D perspective tilt shifted so the curved star rim crosses the
  // viewport center.
  const mat4f zoomed =
      mat4f::translation(float3{-3.5f, -1.5f, 0.f}) *
      mat4f::rotation(0.45f, float3{0.f, 1.f, 0.f}) *
      mat4f::rotation(-0.25f, float3{1.f, 0.f, 0.f}) *
      mat4f::scaling(float3{15.f, 15.f, 1.f});
  move(s, d->sheet, [&](int, const mat4f&) { return zoomed; });

  const auto p15 = render_rgba(s);
  ASSERT_NE(d->target, nullptr);
  EXPECT_LE(wgpuTextureGetWidth(d->target), (uint32_t)s.w);
  EXPECT_LE(wgpuTextureGetHeight(d->target), (uint32_t)s.h);
  EXPECT_GT(count_bright_pixels(p15, 0, 0, s.w, s.h, s.w), 5000);
  // Crisp AA edge at 15x zoom has steep pixel-to-pixel contrast (>= 45 luma).
  EXPECT_GE(max_edge_step(p15, s.w, s.h), 45);
  maybe_shoot(s, "02_shape_15x_3dtilt.png");

  // Live bend_at + trim_at + stroke_at must update cleanly without crash.
  bend_at(s, d, 0.1f, 0.25f, 0.f, 5.f, 0.f, 0.f);
  trim_at(s, d, 0.2f, 0.05f, 0.1f);
  stroke_at(s, d, 0.06f, {0.04f});
  const auto pBent = render_rgba(s);
  EXPECT_GT(count_bright_pixels(pBent, 0, 0, s.w, s.h, s.w), 1000);

  canvas_off(s, d);
  EXPECT_TRUE(s.continuousVectors.empty());
  close_stage(s);
}

TEST(VectorContinuous, TextZoom15xGradientAndSplitLettersAllBright) {
  EngineCwdGuard cwd;
  const std::string font = find_roboto_font();
  ASSERT_FALSE(font.empty());

  Stage s = open_stage(640, 360);
  ASSERT_NE(s.engine, nullptr);
  setup_camera(s);

  // 1) Gradient + outside rim text zoomed 15x
  {
    Canvas2DFx fx;
    fx.ramp = {float4{1.f, 0.45f, 0.1f, 1.f}, float4{0.95f, 0.15f, 0.65f, 1.f}};
    fx.edgeAlign = 1;
    Canvas2D* t = type(s, "Aa", font.c_str(), "", mat4f{}, 1.f, float3{1.f},
                       nullptr, float4{1.f, 1.f, 1.f, 0.05f}, 0.f, fx);
    ASSERT_NE(t, nullptr);
    ASSERT_NE(t->vector, nullptr);

    const mat4f zoomed = mat4f::translation(float3{0.f, -0.5f, 0.f}) *
                         mat4f::scaling(float3{15.f, 15.f, 1.f});
    move(s, t->sheet, [&](int, const mat4f&) { return zoomed; });
    const auto pic = render_rgba(s);
    EXPECT_LE(wgpuTextureGetWidth(t->target), (uint32_t)s.w);
    EXPECT_LE(wgpuTextureGetHeight(t->target), (uint32_t)s.h);
    EXPECT_GE(max_edge_step(pic, s.w, s.h), 50);
    maybe_shoot(s, "03_text_15x_gradient.png");

    // Live words_at update
    EXPECT_TRUE(words_at(s, t, "Bb"));
    const auto pic2 = render_rgba(s);
    EXPECT_GT(count_bright_pixels(pic2, 0, 0, s.w, s.h, s.w), 2000);
    canvas_off(s, t);
  }

  // 2) Split text ("VECTOR") — every single letter must render brightly!
  {
    Canvas2DFx fx;
    fx.split = true;
    fx.ramp = {float4{0.95f, 0.95f, 1.f, 1.f}, float4{0.4f, 0.85f, 1.f, 1.f}};
    Canvas2D* t = type(s, "VECTOR", font.c_str(), "", mat4f{}, 0.8f,
                       float3{1.f}, nullptr, float4{0.f}, 0.f, fx);
    ASSERT_NE(t, nullptr);
    ASSERT_NE(t->vector, nullptr);
    ASSERT_EQ(t->letters.size(), 6u);

    auto& rm = s.engine->getRenderableManager();
    for (const Stage::Renderable& r : s.renderables) {
      if (r.of != t->sheet || r.nth < 0 || r.nth >= (int)t->letters.size())
        continue;
      if (auto ri = rm.getInstance(r.thing)) {
        if (auto* baseMi = rm.getMaterialInstanceAt(ri, 0)) {
          auto* ownMi =
              r.nth == 0 ? baseMi : filament::MaterialInstance::duplicate(baseMi);
          ownMi->setParameter(
              "window",
              float4{t->letters[(size_t)r.nth].x, t->letters[(size_t)r.nth].y,
                     1.f, 0.f});
          if (r.nth > 0) rm.setMaterialInstanceAt(ri, 0, ownMi);
        }
      }
    }
    const auto pic = render_rgba(s);
    maybe_shoot(s, "04_text_split_vector.png");

    // Verify bright ink exists across left, middle, and right thirds of the word.
    const int leftInk = count_bright_pixels(pic, 120, 100, 260, 260, s.w);
    const int midInk = count_bright_pixels(pic, 260, 100, 390, 260, s.w);
    const int rightInk = count_bright_pixels(pic, 390, 100, 520, 260, s.w);
    EXPECT_GT(leftInk, 400);
    EXPECT_GT(midInk, 400);
    EXPECT_GT(rightInk, 400);
    canvas_off(s, t);
  }

  // 3) Contour split ("i=O"): pairs O's hole into 1 part while splitting
  // vertically stacked contours (i's dot + stem, ='s two bars) into 5 parts.
  {
    Canvas2DFx plainFx;
    Canvas2D* plain = type(s, "i=O", font.c_str(), "", mat4f{}, 0.8f,
                           float3{1.f}, nullptr, float4{0.f}, 0.f, plainFx);
    ASSERT_NE(plain, nullptr);
    const filament::math::float2 plainHalf = plain->ownHalf;
    const auto plainPic = render_rgba(s);
    const int plainInk = count_bright_pixels(plainPic, 0, 0, s.w, s.h, s.w);
    canvas_off(s, plain);

    Canvas2DFx cfx;
    cfx.split = true;
    cfx.splitContours = true;
    Canvas2D* t = type(s, "i=O", font.c_str(), "", mat4f{}, 0.8f, float3{1.f},
                       nullptr, float4{0.f}, 0.f, cfx);
    ASSERT_NE(t, nullptr);
    ASSERT_NE(t->vector, nullptr);
    EXPECT_EQ(t->letters.size(), 5u);
    EXPECT_EQ(t->contourOffsets.size(), t->letters.size());
    EXPECT_EQ(t->contourYBounds.size(), t->letters.size());
    EXPECT_GT(t->layoutWideBy, 0.f);
    EXPECT_NEAR(t->ownHalf.x, plainHalf.x, 1e-4f);
    EXPECT_NEAR(t->ownHalf.y, plainHalf.y, 1e-4f);
    for (size_t k = 0; k < t->letters.size(); ++k) {
      EXPECT_LT(t->letters[k].x, t->letters[k].y);
      if (k > 0) EXPECT_LE(t->letters[k - 1].y, t->letters[k].x + 1e-5f);
    }

    auto& rm = s.engine->getRenderableManager();
    std::vector<mat4f> places(t->letters.size(), mat4f{});
    for (size_t k = 0; k < t->letters.size(); ++k) {
      places[k] = mat4f::translation(float3{
          t->contourOffsets[k].x * t->sheetHigh,
          t->contourOffsets[k].y * t->sheetHigh, 0.f});
    }
    for (const Stage::Renderable& r : s.renderables) {
      if (r.of != t->sheet || r.nth < 0 || r.nth >= (int)t->letters.size())
        continue;
      if (auto ri = rm.getInstance(r.thing)) {
        if (auto* baseMi = rm.getMaterialInstanceAt(ri, 0)) {
          auto* ownMi =
              r.nth == 0 ? baseMi : filament::MaterialInstance::duplicate(baseMi);
          ownMi->setParameter(
              "window",
              float4{t->letters[(size_t)r.nth].x, t->letters[(size_t)r.nth].y,
                     1.f, 0.f});
          if (r.nth > 0) rm.setMaterialInstanceAt(ri, 0, ownMi);
        }
      }
    }
    move(s, t->sheet, [&](int nth, const mat4f&) {
      return nth >= 0 && (size_t)nth < places.size() ? places[(size_t)nth]
                                                     : mat4f{};
    });
    const auto contourPic = render_rgba(s);
    const int contourInk = count_bright_pixels(contourPic, 0, 0, s.w, s.h, s.w);
    EXPECT_GT(contourInk, 400);
    EXPECT_NEAR((double)contourInk, (double)plainInk,
                std::max(100.0, 0.15 * (double)plainInk));
    canvas_off(s, t);
  }

  close_stage(s);
}

TEST(VectorContinuous, SvgOfficialSkSvgDomZoom15xCrisp) {
  EngineCwdGuard cwd;
  const fs::path svgFile =
      fs::temp_directory_path() / "motolii_continuous_svg_test.svg";
  {
    std::ofstream out(svgFile);
    out << R"SVG(<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 100" width="200" height="100">
  <defs>
    <linearGradient id="g" x1="0%" y1="0%" x2="100%" y2="100%">
      <stop offset="0%" stop-color="#ff4d6d"/>
      <stop offset="100%" stop-color="#00bbf9"/>
    </linearGradient>
  </defs>
  <rect x="8" y="8" width="184" height="84" rx="20" fill="url(#g)" stroke="#ffffff" stroke-width="5"/>
  <circle cx="65" cy="50" r="26" fill="#fee440"/>
  <path d="M135 22 L143 44 L166 44 L147 57 L154 79 L135 66 L116 79 L123 57 L104 44 L127 44 Z" fill="#ffffff"/>
</svg>)SVG";
  }

  EXPECT_NEAR(vector_svg_aspect(svgFile.generic_string().c_str()), 2.f, 1e-3f);

  Stage s = open_stage(640, 360);
  ASSERT_NE(s.engine, nullptr);
  setup_camera(s);
  Canvas2DFx fx;
  Canvas2D* d = image_canvas(s, svgFile.generic_string().c_str(), mat4f{}, 1.2f,
                             float3{-1.f}, true, nullptr, fx, "");
  ASSERT_NE(d, nullptr);
  ASSERT_NE(d->vector, nullptr);
  EXPECT_EQ(d->canvas, nullptr);  // Rendered by Skia Graphite, not ThorVG!

  const auto p1 = render_rgba(s);
  EXPECT_GT(count_bright_pixels(p1, 0, 0, s.w, s.h, s.w), 5000);
  maybe_shoot(s, "05_svg_1x.png");

  // 15x zoom focused on the yellow circle & white star boundary
  const mat4f zoomed = mat4f::translation(float3{3.0f, 0.f, 0.f}) *
                       mat4f::scaling(float3{15.f, 15.f, 1.f});
  move(s, d->sheet, [&](int, const mat4f&) { return zoomed; });
  const auto p15 = render_rgba(s);
  EXPECT_LE(wgpuTextureGetWidth(d->target), (uint32_t)s.w);
  EXPECT_LE(wgpuTextureGetHeight(d->target), (uint32_t)s.h);
  EXPECT_GE(max_edge_step(p15, s.w, s.h), 50);
  maybe_shoot(s, "06_svg_15x.png");

  canvas_off(s, d);
  close_stage(s);
  fs::remove(svgFile);
}

TEST(VectorContinuous, LottieThorVgContinuousZoomAndAnimation) {
  EngineCwdGuard cwd;
  const fs::path lotFile =
      fs::temp_directory_path() / "motolii_continuous_lottie_test.json";
  {
    std::ofstream out(lotFile);
    out << R"JSON({
      "v": "5.7.4", "fr": 30, "ip": 0, "op": 30, "w": 200, "h": 200,
      "nm": "CircleSlide", "ddd": 0, "assets": [],
      "layers": [{
        "ddd": 0, "ind": 1, "ty": 4, "nm": "Dot", "sr": 1,
        "ks": {
          "o": {"a": 0, "k": 100},
          "r": {"a": 0, "k": 0},
          "p": {"a": 1, "k": [
            {"t": 0, "s": [60, 100, 0], "e": [140, 100, 0]},
            {"t": 30, "s": [140, 100, 0]}
          ]},
          "a": {"a": 0, "k": [0, 0, 0]},
          "s": {"a": 0, "k": [100, 100, 100]}
        },
        "ao": 0,
        "shapes": [{
          "ty": "gr", "nm": "G",
          "it": [
            {"ty": "el", "p": {"a": 0, "k": [0, 0]}, "s": {"a": 0, "k": [70, 70]}, "nm": "E"},
            {"ty": "fl", "c": {"a": 0, "k": [0.1, 0.95, 0.55, 1]}, "o": {"a": 0, "k": 100}, "nm": "F"},
            {"ty": "tr", "p": {"a": 0, "k": [0, 0]}, "a": {"a": 0, "k": [0, 0]}, "s": {"a": 0, "k": [100, 100]}, "r": {"a": 0, "k": 0}, "o": {"a": 0, "k": 100}}
          ]
        }],
        "ip": 0, "op": 30, "st": 0
      }]
    })JSON";
  }

  Stage s = open_stage(640, 360);
  ASSERT_NE(s.engine, nullptr);
  setup_camera(s);
  Canvas2DFx fx;
  Canvas2D* d = image_canvas(s, lotFile.generic_string().c_str(), mat4f{}, 1.4f,
                             float3{-1.f}, true, nullptr, fx, "");
  ASSERT_NE(d, nullptr);
  ASSERT_NE(d->lottie, nullptr);  // Official ThorVG Lottie runtime!
  ASSERT_NE(d->vector, nullptr);  // Viewport-bounded continuous rasterization!

  canvas_at(s, d, 0.f);
  const auto f0 = render_rgba(s);
  maybe_shoot(s, "07_lottie_f0.png");

  // Advance to mid-animation + zoom 8x shifted slightly so the curved circle
  // boundary cuts cleanly across the viewport center.
  canvas_at(s, d, 0.5f);
  const mat4f zoomed = mat4f::translation(float3{-1.6f, 0.f, 0.f}) *
                       mat4f::scaling(float3{8.f, 8.f, 1.f});
  move(s, d->sheet, [&](int, const mat4f&) { return zoomed; });
  const auto f15 = render_rgba(s);
  EXPECT_LE(wgpuTextureGetWidth(d->target), (uint32_t)s.w);
  EXPECT_LE(wgpuTextureGetHeight(d->target), (uint32_t)s.h);
  EXPECT_GT(count_bright_pixels(f15, 0, 0, s.w, s.h, s.w), 5000);
  EXPECT_GE(max_edge_step(f15, s.w, s.h), 45);
  EXPECT_NE(f0, f15);
  maybe_shoot(s, "08_lottie_f15_8x.png");

  canvas_off(s, d);
  close_stage(s);
  fs::remove(lotFile);
}

TEST(VectorContinuous, TrackMatteAnd3DDepthIntersection) {
  EngineCwdGuard cwd;
  Stage s = open_stage(640, 360);
  ASSERT_NE(s.engine, nullptr);
  setup_camera(s);

  // Foreground red-orange tilted vector plane intersecting a cyan-blue tilted
  // vector plane along the center vertical line in 3D space.
  Canvas2DFx fxA;
  fxA.ramp = {float4{1.f, 0.25f, 0.2f, 1.f}, float4{1.f, 0.7f, 0.1f, 1.f}};
  Canvas2D* a = flat(s, "rect", 1.8f, mat4f{}, 1.4f, float3{1.f}, nullptr,
                     float4{1.f, 1.f, 1.f, 0.03f}, fxA);
  ASSERT_NE(a, nullptr);
  move(s, a->sheet, [](int, const mat4f&) {
    return mat4f::rotation(0.55f, float3{0.f, 1.f, 0.f});
  });

  Canvas2DFx fxB;
  fxB.ramp = {float4{0.1f, 0.75f, 1.f, 1.f}, float4{0.25f, 0.2f, 1.f, 1.f}};
  Canvas2D* b = flat(s, "rect", 1.8f, mat4f{}, 1.4f, float3{1.f}, nullptr,
                     float4{1.f, 1.f, 1.f, 0.03f}, fxB);
  ASSERT_NE(b, nullptr);
  move(s, b->sheet, [](int, const mat4f&) {
    return mat4f::rotation(-0.55f, float3{0.f, 1.f, 0.f});
  });

  const auto pic = render_rgba(s);
  maybe_shoot(s, "09_3d_depth_intersection.png");

  // Left side of center should be dominated by plane B (blue > red) or A
  // depending on rotation sign, and the opposite side should flip!
  auto avg_rb_diff = [&](int x0, int x1) {
    long long diff = 0;
    int n = 0;
    for (int y = 140; y < 220; ++y) {
      for (int x = x0; x < x1; ++x) {
        const size_t idx = ((size_t)y * (size_t)s.w + (size_t)x) * 4u;
        diff += (int)pic[idx] - (int)pic[idx + 2];
        ++n;
      }
    }
    return (double)diff / std::max(1, n);
  };
  const double leftDiff = avg_rb_diff(220, 290);
  const double rightDiff = avg_rb_diff(350, 420);
  // Opposite signs prove true per-pixel 3D Z-buffer intersection!
  EXPECT_LT(leftDiff * rightDiff, -1000.0);

  canvas_off(s, a);
  canvas_off(s, b);
  close_stage(s);
}

TEST(VectorContinuous, MidiRollZoom20xAndLiveNoteLit) {
  EngineCwdGuard cwd;
  Stage s = open_stage(640, 360);
  ASSERT_NE(s.engine, nullptr);
  setup_camera(s);

  // Build an ultra-wide 18000x688 piano roll (4.5x wider than the old 4096px
  // cap) with 600 notes spanning the full timeline, including a featured chord
  // centered at x = 9000 so 20x zoom lands cleanly on rounded pill corners.
  constexpr float kRollW = 18000.f;
  constexpr float kRollH = 688.f;
  std::vector<VectorMidiNote> notes;
  notes.reserve(600);
  for (int i = 0; i < 596; ++i) {
    const float nx = 40.f + (float)i * 30.f;
    const float ny = 40.f + (float)((i * 37) % 580);
    notes.push_back({nx, ny, 80.f, 16.f, 2.5f});
  }
  // Featured notes centered at (9000, 344).
  const size_t heroIdx = notes.size();
  notes.push_back({8910.f, 326.f, 180.f, 36.f, 4.f});
  notes.push_back({8960.f, 276.f, 150.f, 36.f, 4.f});
  notes.push_back({8860.f, 376.f, 160.f, 36.f, 4.f});
  notes.push_back({9040.f, 376.f, 140.f, 36.f, 4.f});

  Canvas2DFx fx;
  Canvas2D* d = vector_midi_roll(s, kRollW, kRollH, notes, mat4f{}, 1.4f,
                                 nullptr, fx);
  ASSERT_NE(d, nullptr);
  ASSERT_NE(d->vector, nullptr);
  ASSERT_EQ(d->film, nullptr);  // Pure Skia Graphite, zero ThorVG!

  // Zoom 20x onto the center of the 18000px roll.
  const mat4f zoom20 = mat4f::scaling(float3{20.f, 20.f, 1.f});
  move(s, d->sheet, [&](int, const mat4f&) { return zoom20; });

  const auto unlit = render_rgba(s);
  EXPECT_LE(wgpuTextureGetWidth(d->target), (uint32_t)s.w);
  EXPECT_LE(wgpuTextureGetHeight(d->target), (uint32_t)s.h);
  EXPECT_GE(max_edge_step(unlit, s.w, s.h), 45);
  maybe_shoot(s, "10_midi_roll_20x_unlit.png");

  auto center_sum = [&](const std::vector<uint8_t>& buf) {
    long long sum = 0;
    for (int y = 155; y < 205; ++y) {
      for (int x = 260; x < 380; ++x) {
        const size_t idx = ((size_t)y * (size_t)s.w + (size_t)x) * 4u;
        sum += buf[idx] + buf[idx + 1] + buf[idx + 2];
      }
    }
    return sum;
  };
  const long long beforeSum = center_sum(unlit);
  EXPECT_GT(beforeSum, 100000);

  // Light up hero note via lit_at() with live grow + dip transform.
  std::vector<float> lit(notes.size(), 0.f);
  std::vector<tvg::Matrix> moves(notes.size(),
                                 tvg::Matrix{1, 0, 0, 0, 1, 0, 0, 0, 1});
  lit[heroIdx] = 1.f;
  const float x0 = notes[heroIdx].x;
  const float y0 = notes[heroIdx].y + 0.5f * notes[heroIdx].h;
  const float grow = 1.06f;
  const float dip = 4.f;
  moves[heroIdx] = tvg::Matrix{grow, 0.f, x0 * (1.f - grow), 0.f, grow,
                               y0 * (1.f - grow) + dip, 0.f, 0.f, 1.f};
  lit_at(s, d, lit, moves, float3{0xed, 0x9e, 0x85} / 255.f);

  const auto litPx = render_rgba(s);
  const long long afterSum = center_sum(litPx);
  EXPECT_GT(afterSum, beforeSum + 50000);
  EXPECT_GE(max_edge_step(litPx, s.w, s.h), 45);
  maybe_shoot(s, "11_midi_roll_20x_lit.png");

  canvas_off(s, d);
  close_stage(s);
}

TEST(VectorContinuous, TwoDShapeParityArrowheadsRecolorAndHitTest) {
  EngineCwdGuard cwd;
  Stage s = open_stage(640, 360);
  ASSERT_NE(s.engine, nullptr);
  setup_camera(s);

  // 1. Open path with arrowheads at both ends + live stroke recolor.
  {
    Canvas2DFx fx;
    fx.hollow = true;
    fx.heads = 3;  // both ends
    fx.headShape = 0;
    fx.headStart = 5;  // Alight Motion "t-line"
    fx.headSize = 4.f;
    Canvas2D* d = flat(s, "M-0.4 0 L0.4 0", 1.f, mat4f{}, 1.2f, float3{1.f},
                       nullptr, float4{1.f, 0.2f, 0.2f, 0.04f}, fx);
    ASSERT_NE(d, nullptr);
    ASSERT_NE(d->vector, nullptr);
    const auto redPic = render_rgba(s);
    EXPECT_GT(count_bright_pixels(redPic, 0, 0, s.w, s.h, s.w), 800);

    // Live stroke recolor to bright blue without rebuilding entity.
    EXPECT_TRUE(flat_recolor(d, true, float3{0.1f, 0.4f, 1.f}));
    const auto bluePic = render_rgba(s);
    EXPECT_NE(redPic, bluePic);

    // Exact hit test on horizontal stroked path: hits center, misses far above.
    bool exact = false;
    float dist2 = 1e30f;
    ASSERT_TRUE(vector_hit_test(d, 0.f, 0.f, 0.f, exact, dist2));
    EXPECT_TRUE(exact);
    ASSERT_TRUE(vector_hit_test(d, 0.f, 0.4f, 0.f, exact, dist2));
    EXPECT_FALSE(exact);

    // Arrowhead hit testing (outside the line stroke [x in -0.48..0.48, y in -0.024..0.024]):
    // Right triangle arrowhead (headShape=0): tip reaches x = 0.576, wings reach y = +-0.0768.
    ASSERT_TRUE(vector_hit_test(d, 0.54f, 0.f, 0.f, exact, dist2));
    EXPECT_TRUE(exact);   // inside right arrowhead past line end
    ASSERT_TRUE(vector_hit_test(d, 0.408f, 0.048f, 0.f, exact, dist2));
    EXPECT_TRUE(exact);   // inside right arrowhead wing above stroke
    ASSERT_TRUE(vector_hit_test(d, 0.594f, 0.f, 0.f, exact, dist2));
    EXPECT_FALSE(exact);  // just past right arrowhead tip
    ASSERT_TRUE(vector_hit_test(d, 0.408f, 0.096f, 0.f, exact, dist2));
    EXPECT_FALSE(exact);  // above right arrowhead wing

    // Left start arrowhead (headStart=5, Alight Motion "t-line" bar at x = -0.48).
    ASSERT_TRUE(vector_hit_test(d, -0.48f, 0.06f, 0.f, exact, dist2));
    EXPECT_TRUE(exact);   // inside start t-line bar above stroke
    ASSERT_TRUE(vector_hit_test(d, -0.48f, 0.18f, 0.f, exact, dist2));
    EXPECT_FALSE(exact);  // above start t-line bar
    canvas_off(s, d);
  }

  // 2. Ring shape + stacked outside rim: exact hit-test misses center hole,
  //    hits ring band and stacked outer rim, misses outside outer rim; live
  //    fill and stroke recolor both succeed.
  {
    Canvas2DFx fx;
    fx.edgeAlign = 1;  // outside primary stroke
    Canvas2DFx::Rim rim;
    rim.color = float4{0.2f, 0.8f, 1.f, 0.05f};
    rim.align = 1;  // stacked outside primary stroke
    fx.rims.push_back(rim);
    Canvas2D* d = flat(s, "ring", 1.f, mat4f{}, 1.f, float3{0.9f, 0.2f, 0.2f},
                       nullptr, float4{1.f, 1.f, 1.f, 0.03f}, fx, 6.f, 0.5f);
    ASSERT_NE(d, nullptr);
    ASSERT_NE(d->vector, nullptr);
    bool exact = false;
    float dist2 = 1e30f;
    ASSERT_TRUE(vector_hit_test(d, 0.f, 0.f, 0.f, exact, dist2));
    EXPECT_FALSE(exact);  // center hole of ring
    ASSERT_TRUE(vector_hit_test(d, 0.37f, 0.f, 0.f, exact, dist2));
    EXPECT_TRUE(exact);   // solid ring band
    // Outer edge of ring path is at r = 0.50 (no stroke-width inset), primary
    // outside stroke covers [0.50, 0.53], stacked outside rim covers [0.53, 0.58].
    ASSERT_TRUE(vector_hit_test(d, 0.55f, 0.f, 0.f, exact, dist2));
    EXPECT_TRUE(exact);   // inside stacked outside rim
    ASSERT_TRUE(vector_hit_test(d, 0.60f, 0.f, 0.f, exact, dist2));
    EXPECT_FALSE(exact);  // outside stacked outer rim
    ASSERT_TRUE(vector_hit_test(d, 0.49f, 0.49f, 0.f, exact, dist2));
    EXPECT_FALSE(exact);  // outside corner of bounding quad

    EXPECT_TRUE(flat_recolor(d, false, float3{0.2f, 0.9f, 0.3f}));
    EXPECT_TRUE(flat_recolor(d, true, float3{0.2f, 0.3f, 1.f}));
    canvas_off(s, d);
  }

  close_stage(s);
}

TEST(VectorContinuous, TextUsedAsMatteDoesNotPanicAndCutsTarget) {
  EngineCwdGuard cwd;
  const std::string font = find_roboto_font();
  ASSERT_FALSE(font.empty()) << "No test font found";

  Stage s = open_stage(640, 360);
  ASSERT_NE(s.engine, nullptr);
  setup_camera(s);
  filament::Renderer::ClearOptions transparentClear{};
  transparentClear.clearColor = {0.f, 0.f, 0.f, 0.f};
  transparentClear.clear = true;
  s.renderer->setClearOptions(transparentClear);

  // Full-screen solid red layer (stands in for a video/image layer being masked).
  Canvas2DFx bgFx;
  Canvas2D* bg = flat(s, "box", 2.f, mat4f{}, 2.5f, float3{1.f, 0.1f, 0.1f},
                      nullptr, float4{0.f}, bgFx);
  ASSERT_NE(bg, nullptr);

  // Continuous-vector text layer initially rendered in screen-space mode.
  Canvas2DFx txFx;
  txFx.ramp = {float4{1.f, 1.f, 1.f, 1.f}, float4{0.9f, 0.95f, 1.f, 1.f}};
  Canvas2D* tx = type(s, "MASK", font.c_str(), "", mat4f{}, 0.8f, float3{1.f},
                      nullptr, float4{0.f}, 0.f, txFx);
  ASSERT_NE(tx, nullptr);
  ASSERT_NE(tx->vector, nullptr);
  const auto beforeMatte = render_rgba(s);
  EXPECT_GT(count_bright_pixels(beforeMatte, 0, 0, s.w, s.h, s.w), 5000);

  // Hide the source text layer and attach it as an alpha matte on `bg`.
  stage_param_float(tx->look, "opacity", 0.f);
  const int slot = matte(s, tx->sheet, {mat4f{}}, tx->texture, false, 1.f);
  ASSERT_GE(slot, 0);
  ASSERT_TRUE(matted(s, bg->look, slot, /*inside=*/true, 0.f));

  // Rendering must not panic ("screenBox" not found) and must cut `bg` to text.
  const auto afterMatte = render_rgba(s);
  EXPECT_EQ(count_bright_pixels(afterMatte, 0, 0, 80, 80, s.w), 0);
  EXPECT_GT(count_bright_pixels(afterMatte, 120, 90, 520, 270, s.w), 1500);

  unmatte_look(s, bg->look);
  release_matte(s, slot);
  canvas_off(s, tx);
  canvas_off(s, bg);
  close_stage(s);
}

TEST(VectorContinuous, MatteWorksOutsideBoxcamWhenViewedFromWorkingCamera) {
  EngineCwdGuard cwd;
  const std::string font = find_roboto_font();
  ASSERT_FALSE(font.empty()) << "No test font found";

  Stage s = open_stage(640, 360);
  ASSERT_NE(s.engine, nullptr);
  setup_camera(s);
  filament::Renderer::ClearOptions transparentClear{};
  transparentClear.clearColor = {0.f, 0.f, 0.f, 0.f};
  transparentClear.clear = true;
  s.renderer->setClearOptions(transparentClear);

  // Place both target and matte text at x = +3.5 (well outside s.film's view).
  const mat4f offStage = mat4f::translation(float3{3.5f, 0.f, 0.f});
  Canvas2DFx bgFx;
  Canvas2D* bg = flat(s, "box", 2.f, offStage, 1.8f, float3{1.f, 0.1f, 0.1f},
                      nullptr, float4{0.f}, bgFx);
  ASSERT_NE(bg, nullptr);
  Canvas2DFx txFx;
  txFx.ramp = {float4{1.f, 1.f, 1.f, 1.f}, float4{0.9f, 0.95f, 1.f, 1.f}};
  Canvas2D* tx = type(s, "OUT", font.c_str(), "", offStage, 0.9f, float3{1.f},
                      nullptr, float4{0.f}, 0.f, txFx);
  ASSERT_NE(tx, nullptr);
  stage_param_float(tx->look, "opacity", 0.f);
  const int slot = matte(s, tx->sheet, {offStage}, tx->texture, false, 1.f);
  ASSERT_GE(slot, 0);
  ASSERT_TRUE(matted(s, bg->look, slot, /*inside=*/true, 0.f));

  // Pull back the working camera (god_view) to frame x = +3.5 outside Boxcam.
  filament::Camera* god = god_view(s, true);
  ASSERT_NE(god, nullptr);
  stage_cam_set_perspective(god, 30.0, (double)s.w / (double)s.h, 0.05, 100.0);
  stage_cam_look_at(god, {3.5, 0.0, 6.0}, {3.5, 0.0, 0.0}, {0.0, 1.0, 0.0});

  const auto pic = render_rgba(s);
  EXPECT_EQ(count_bright_pixels(pic, 0, 0, 80, 80, s.w), 0);
  EXPECT_GT(count_bright_pixels(pic, 140, 80, 500, 280, s.w), 1000);

  unmatte_look(s, bg->look);
  release_matte(s, slot);
  canvas_off(s, tx);
  canvas_off(s, bg);
  close_stage(s);
}

}  // namespace
}  // namespace motolii
