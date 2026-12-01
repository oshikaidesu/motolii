// Unit and integration tests for external expression workers (SHM, subprocess,
// Python runner describe/render/reload/analyze, and 1080p round-trip timing).
#include "community/worker/worker_fx.h"

#include <gtest/gtest.h>

#include <chrono>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <map>
#include <string>
#include <vector>

#include "shelf/shelf_folders.h"

namespace motolii {
namespace {

struct TempPy {
  std::filesystem::path dir;
  std::filesystem::path file;

  explicit TempPy(const std::string& name, const std::string& body) {
    static int seq = 0;
    dir = std::filesystem::temp_directory_path() /
          ("motolii_worker_test_" + std::to_string(++seq) + "_" +
           std::to_string(
               std::chrono::steady_clock::now().time_since_epoch().count()));
    std::filesystem::create_directories(dir);
    file = dir / name;
    write(body);
  }

  void write(const std::string& body) {
    std::ofstream out(file, std::ios::binary | std::ios::trunc);
    out << body;
    out.close();
  }

  ~TempPy() {
    std::error_code ec;
    std::filesystem::remove_all(dir, ec);
  }
};

TEST(WorkerFx, ShmEnsureResizeAndCleanup) {
  WorkerShm shm;
  ASSERT_TRUE(shm.ensure(4096));
  const std::string p1 = shm.path();
  ASSERT_FALSE(p1.empty());
  EXPECT_TRUE(std::filesystem::exists(p1));
  shm.data()[0] = 0xAB;
  shm.data()[4095] = 0xCD;

  // Smaller request reuses the existing mapping.
  ASSERT_TRUE(shm.ensure(1024));
  EXPECT_EQ(shm.path(), p1);
  EXPECT_EQ(shm.data()[0], 0xAB);

  // Larger request remaps and cleans up the old backing file.
  ASSERT_TRUE(shm.ensure(65536));
  EXPECT_NE(shm.path(), p1);
  EXPECT_FALSE(std::filesystem::exists(p1));
  const std::string p2 = shm.path();
  shm.close();
  EXPECT_FALSE(std::filesystem::exists(p2));
}

TEST(WorkerFx, ExtensionRecognitionFromRunnersJson) {
  EXPECT_TRUE(worker_fx_is("/tmp/demo.py"));
  EXPECT_TRUE(worker_fx_is("a1b2c3:/tmp/wave_ripple.PY"));
  EXPECT_TRUE(worker_fx_is("/tmp/raymarch.ts"));
  EXPECT_TRUE(worker_fx_is("/tmp/demo.tsl.js"));
  EXPECT_TRUE(worker_fx_is("/tmp/demo.webgpu.js"));
  EXPECT_FALSE(worker_fx_is("/tmp/blur.wgsl"));
  EXPECT_FALSE(worker_fx_is("/tmp/glow.fs"));
  EXPECT_FALSE(worker_fx_is("/tmp/script.anm2"));
}

TEST(WorkerFx, PythonDescribeRenderFilterReloadAndAnalyze) {
  TempPy script(
      "invert_tint.py",
      "# Invert Tint: Flips input RGB and scales by gain\n"
      "# --track@gain:Gain,0,2,1,0.01\n"
      "# --check@invert:Invert,1\n"
      "PARAMS = {'bias': {'kind': 'track', 'label': 'Bias', 'min': 0, 'max': "
      "50, 'default': 10}}\n"
      "NEEDS_INPUT = True\n"
      "def render(ctx):\n"
      "  gain = float(ctx.params.get('gain', 1.0))\n"
      "  inv = float(ctx.params.get('invert', 1.0)) != 0.0\n"
      "  bias = int(round(float(ctx.params.get('bias', 0.0))))\n"
      "  src, dst = ctx.input, ctx.output\n"
      "  for i in range(0, len(src), 4):\n"
      "    r, g, b, a = src[i], src[i+1], src[i+2], src[i+3]\n"
      "    if inv:\n"
      "      r, g, b = 255 - r, 255 - g, 255 - b\n"
      "    dst[i] = max(0, min(255, int(r * gain) + bias))\n"
      "    dst[i+1] = max(0, min(255, int(g * gain) + bias))\n"
      "    dst[i+2] = max(0, min(255, int(b * gain) + bias))\n"
      "    dst[i+3] = a\n"
      "def analyze(payload):\n"
      "  return {'ops': [{'op': 'add', 'kind': 'text', 'text': "
      "payload.get('tag', 'ok')}]}\n");

  const WorkerDescribe desc = worker_fx_describe(script.file.generic_string());
  ASSERT_TRUE(desc.ok) << desc.error;
  EXPECT_EQ(desc.title, "Invert Tint");
  EXPECT_TRUE(desc.needs_input);
  EXPECT_TRUE(desc.supports_analyze);
  ASSERT_EQ(desc.params.size(), 3u);
  EXPECT_EQ(desc.params[0].name, "gain");
  EXPECT_EQ(desc.params[1].name, "invert");
  EXPECT_EQ(desc.params[2].name, "bias");

  // Persistent worker render with real RGBA input -> output.
  WorkerFxRun run;
  run.file = script.file.generic_string();
  const uint32_t w = 8, h = 4;
  std::vector<uint8_t> in_px(w * h * 4);
  for (size_t i = 0; i < in_px.size(); i += 4) {
    in_px[i] = 100;
    in_px[i + 1] = 150;
    in_px[i + 2] = 200;
    in_px[i + 3] = 255;
  }
  std::vector<uint8_t> out_px;
  std::string err;
  ASSERT_TRUE(worker_fx_render_buffer(
      run, in_px.data(), w, h, 0.5, 2.0, 30, 60.0,
      {{"gain", 1.0}, {"invert", 1.0}, {"bias", 5.0}}, out_px, err))
      << err;
  ASSERT_EQ(out_px.size(), in_px.size());
  EXPECT_EQ(out_px[0], 160);  // (255 - 100) + 5
  EXPECT_EQ(out_px[1], 110);  // (255 - 150) + 5
  EXPECT_EQ(out_px[2], 60);   // (255 - 200) + 5
  EXPECT_EQ(out_px[3], 255);

  // Hot-reload: modify the script file, bump files_changed(), re-render.
  script.write(
      "# Hot Reloaded: Constant color\n"
      "NEEDS_INPUT = False\n"
      "def render(ctx):\n"
      "  ctx.output[:] = bytes([12, 34, 56, 255]) * (ctx.width * ctx.height)\n");
  // Ensure mtime differs even on coarse filesystems.
  std::filesystem::last_write_time(
      script.file,
      std::filesystem::last_write_time(script.file) + std::chrono::seconds(2));
  files_changed().fetch_add(1);

  ASSERT_TRUE(worker_fx_render_buffer(run, nullptr, w, h, 1.0, 2.0, 60, 60.0,
                                      {}, out_px, err))
      << err;
  EXPECT_EQ(out_px[0], 12);
  EXPECT_EQ(out_px[1], 34);
  EXPECT_EQ(out_px[2], 56);
  EXPECT_EQ(out_px[3], 255);

  // One-shot analyze returns JSON result.
  TempPy analyzer(
      "lyric_probe.py",
      "def analyze(payload):\n"
      "  return {'lines': [{'at': 0.0, 'text': payload.get('word', '')}]}\n");
  std::string res_json;
  ASSERT_TRUE(worker_fx_analyze(analyzer.file.generic_string(),
                                "{\"word\":\"hello\"}", res_json, err))
      << err;
  EXPECT_NE(res_json.find("\"hello\""), std::string::npos);
}

TEST(WorkerFx, Benchmark1080pSharedMemoryRoundTrip) {
  TempPy passthrough(
      "copy_1080p.py",
      "# Fast Copy: Zero-copy SHM benchmark\n"
      "NEEDS_INPUT = True\n"
      "def render(ctx):\n"
      "  ctx.output[:] = ctx.input\n");
  WorkerFxRun run;
  run.file = passthrough.file.generic_string();
  const uint32_t w = 1920, h = 1080;
  std::vector<uint8_t> in_px((size_t)w * h * 4, 0x7F);
  std::vector<uint8_t> out_px;
  std::string err;

  // Warmup (process startup + mmap).
  ASSERT_TRUE(worker_fx_render_buffer(run, in_px.data(), w, h, 0.0, 1.0, 0,
                                      60.0, {}, out_px, err))
      << err;

  constexpr int kFrames = 10;
  const auto t0 = std::chrono::steady_clock::now();
  for (int i = 0; i < kFrames; ++i) {
    ASSERT_TRUE(worker_fx_render_buffer(run, in_px.data(), w, h, i / 60.0, 1.0,
                                        i, 60.0, {}, out_px, err))
        << err;
  }
  const double avg_ms =
      std::chrono::duration<double, std::milli>(
          std::chrono::steady_clock::now() - t0)
          .count() /
      kFrames;
  std::fprintf(stderr,
               "[WorkerFx Bench] 1080p RGBA SHM in+out round-trip: %.2f ms/frame\n",
               avg_ms);
  EXPECT_EQ(out_px.front(), 0x7F);
  EXPECT_EQ(out_px.back(), 0x7F);
  EXPECT_LT(avg_ms, 50.0);
}

TEST(WorkerFx, DenoWebGpuGuiHookRaymarchDepthAnd1080pBench) {
  const auto runners = doc_folders("runners");
  ASSERT_FALSE(runners.empty());
  const auto raymarch =
      (runners.front() / "examples" / "webgpu_raymarch.ts").generic_string();
  const auto ripple =
      (runners.front() / "examples" / "webgpu_ripple.ts").generic_string();
  ASSERT_TRUE(std::filesystem::is_regular_file(raymarch));
  ASSERT_TRUE(std::filesystem::is_regular_file(ripple));

  // 1. Verify lil-gui hook + auto z_merge parameter exposure via describe.
  const WorkerDescribe desc = worker_fx_describe(raymarch);
  if (!desc.ok && desc.error.find("runtime not found") != std::string::npos) {
    GTEST_SKIP() << "deno not installed on this machine";
  }
  ASSERT_TRUE(desc.ok) << desc.error;
  EXPECT_EQ(desc.title, "WebGPU Raymarch 3D");
  EXPECT_FALSE(desc.needs_input);
  EXPECT_TRUE(desc.outputs_depth);
  EXPECT_TRUE(desc.needs_camera);
  // speed, radius, thickness, zOffset, tint_r/g/b, z_merge => 8 params.
  EXPECT_GE(desc.params.size(), 8u);
  bool saw_speed = false, saw_zmerge = false;
  for (const auto& p : desc.params) {
    if (p.name == "speed") saw_speed = true;
    if (p.name == "z_merge") saw_zmerge = true;
  }
  EXPECT_TRUE(saw_speed);
  EXPECT_TRUE(saw_zmerge);

  // 2. Render 3D SDF raymarcher on GPU and confirm RGBA + linear depth output.
  WorkerFxRun rm;
  rm.file = raymarch;
  std::vector<uint8_t> out_px;
  std::vector<float> out_depth;
  std::string err;
  ASSERT_TRUE(worker_fx_render_buffer(rm, nullptr, 160, 90, 0.4, 2.0, 24, 60.0,
                                      {{"speed", 1.2}, {"radius", 0.72}},
                                      out_px, err, 15000, &out_depth))
      << err;
  ASSERT_EQ(out_px.size(), 160u * 90u * 4u);
  ASSERT_EQ(out_depth.size(), 160u * 90u);
  int lit_pixels = 0, depth_pixels = 0;
  for (size_t i = 0; i < 160u * 90u; ++i) {
    if (out_px[i * 4 + 3] > 200) ++lit_pixels;
    if (out_depth[i] > 0.5f && out_depth[i] < 15.0f) ++depth_pixels;
  }
  EXPECT_GT(lit_pixels, 400);
  EXPECT_GT(depth_pixels, 400);

  // 3. Chain into WebGPU input-texture filter (webgpu_ripple.ts).
  WorkerFxRun rp;
  rp.file = ripple;
  std::vector<uint8_t> filtered;
  ASSERT_TRUE(worker_fx_render_buffer(rp, out_px.data(), 160, 90, 0.4, 2.0, 24,
                                      60.0, {{"amount", 0.04}, {"chroma", 0.02}},
                                      filtered, err, 15000))
      << err;
  ASSERT_EQ(filtered.size(), out_px.size());
  int diff_px = 0;
  for (size_t i = 0; i < out_px.size(); i += 4)
    if (filtered[i] != out_px[i]) ++diff_px;
  EXPECT_GT(diff_px, 100);

  // 4. 1080p WebGPU GPU shader + readback benchmark.
  const uint32_t bw = 1920, bh = 1080;
  ASSERT_TRUE(worker_fx_render_buffer(rm, nullptr, bw, bh, 0.0, 2.0, 0, 60.0,
                                      {}, out_px, err, 15000, &out_depth))
      << err;
  constexpr int kFrames = 5;
  const auto t0 = std::chrono::steady_clock::now();
  for (int i = 0; i < kFrames; ++i) {
    ASSERT_TRUE(worker_fx_render_buffer(rm, nullptr, bw, bh, i / 60.0, 2.0, i,
                                        60.0, {}, out_px, err, 15000,
                                        &out_depth))
        << err;
  }
  const double avg_ms =
      std::chrono::duration<double, std::milli>(
          std::chrono::steady_clock::now() - t0)
          .count() /
      kFrames;
  std::fprintf(
      stderr,
      "[WorkerFx Bench] 1080p Deno WebGPU 3D raymarch (RGBA+Depth): %.2f ms/frame\n",
      avg_ms);
  EXPECT_LT(avg_ms, 100.0);
}

}  // namespace
}  // namespace motolii
