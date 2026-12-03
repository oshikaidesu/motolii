// Unit and integration tests for external expression workers (SHM, subprocess,
// Python runner describe/render/reload/analyze, and 1080p round-trip timing).
#include "community/worker/worker_fx.h"

#include <backend/PixelBufferDescriptor.h>
#include <filament/Engine.h>
#include <filament/RenderTarget.h>
#include <filament/Renderer.h>
#include <filament/Texture.h>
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
  EXPECT_TRUE(worker_fx_is("/tmp/demo.webgl.js"));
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

TEST(WorkerFx, GpuZeroCopySurfaceChannelOrderChainAnd1080p4KBench) {
  if (!SharedImage::supports_external_sharing()) {
    GTEST_SKIP() << "GPU surface sharing not supported on this platform";
  }
  const auto runners = doc_folders("runners");
  ASSERT_FALSE(runners.empty());
  const auto bars_py =
      (runners.front() / "examples" / "gpu_rgb_bars.py").generic_string();
  const auto wave_py =
      (runners.front() / "examples" / "gpu_mirror_filter.py").generic_string();
  ASSERT_TRUE(std::filesystem::is_regular_file(bars_py));
  ASSERT_TRUE(std::filesystem::is_regular_file(wave_py));

  const WorkerDescribe d_bars = worker_fx_describe(bars_py);
  ASSERT_TRUE(d_bars.ok) << d_bars.error;
  EXPECT_TRUE(d_bars.supports_gpu_surface);
  EXPECT_FALSE(d_bars.needs_input);

  Stage s = open_stage(300, 120);
  if (!s.engine || !s.dawn_device()) {
    close_stage(s);
    GTEST_SKIP() << "WebGPU device unavailable";
  }

  std::vector<WGPUTexture> owned_wgpu;
  auto make_target = [&](uint32_t w, uint32_t h, filament::Texture*& tex,
                         filament::RenderTarget*& rt) {
    WGPUTexture wtex = s.dawn->create_texture(
        w, h, WGPUTextureFormat_RGBA8Unorm,
        WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding |
            WGPUTextureUsage_CopySrc | WGPUTextureUsage_CopyDst,
        "test_worker_target");
    owned_wgpu.push_back(wtex);
    tex = stage_import_texture(
        s, wtex, filament::Texture::InternalFormat::RGBA8,
        filament::Texture::Usage::COLOR_ATTACHMENT |
            filament::Texture::Usage::SAMPLEABLE |
            filament::Texture::Usage::BLIT_SRC);
    rt = stage_make_rt(s, tex);
  };

  auto read_rt = [&](filament::RenderTarget* rt, uint32_t w, uint32_t h) {
    std::vector<uint8_t> px((size_t)w * h * 4, 0);
    if (WGPUTexture wtex = stage_wgpu_of(s, rt))
      s.dawn->readback_rgba8(wtex, w, h, px.data());
    return px;
  };

  // 1. Generator -> Motolii GPU zero-copy (verify RGB channel order, zero SHM).
  filament::Texture* mid_tex = nullptr;
  filament::RenderTarget* mid_rt = nullptr;
  filament::Texture* out_tex = nullptr;
  filament::RenderTarget* out_rt = nullptr;
  make_target(300, 120, mid_tex, mid_rt);
  make_target(300, 120, out_tex, out_rt);

  {
    auto run_bars = worker_fx_open(s, bars_py);
    auto run_wave = worker_fx_open(s, wave_py);
    s.now = 0.0;
    worker_fx_draw_step(s, *run_bars, nullptr, mid_rt, {}, 300, 120);
    EXPECT_TRUE(run_bars->last_used_gpu);
    EXPECT_TRUE(run_bars->shm.path().empty());

    const auto mid_px = read_rt(mid_rt, 300, 120);
    auto px_at = [&](const std::vector<uint8_t>& buf, uint32_t x, uint32_t y) {
      const size_t o = ((size_t)y * 300u + x) * 4u;
      return std::array<int, 4>{buf[o], buf[o + 1], buf[o + 2], buf[o + 3]};
    };
    const auto left = px_at(mid_px, 40, 60);
    const auto center = px_at(mid_px, 150, 60);
    const auto right = px_at(mid_px, 260, 60);
    // Left = Red, Center = Green, Right = Blue (catches any BGRA/RGBA swap!).
    EXPECT_GT(left[0], 200);
    EXPECT_LT(left[2], 120);
    EXPECT_GT(center[1], 200);
    EXPECT_LT(center[0], 120);
    EXPECT_GT(right[2], 200);
    EXPECT_LT(right[0], 120);

    // 2. Motolii GPU -> gpuIn shared surface -> Python -> gpuOut shared surface -> Motolii GPU.
    worker_fx_draw_step(s, *run_wave, mid_tex, out_rt, {}, 300, 120);
    EXPECT_TRUE(run_wave->last_used_gpu);
    EXPECT_TRUE(run_wave->shm.path().empty());
    const auto out_px = read_rt(out_rt, 300, 120);
    const auto out_left = px_at(out_px, 40, 60);
    const auto out_right = px_at(out_px, 260, 60);
    EXPECT_GT(out_left[0], 200);
    EXPECT_GT(out_right[2], 200);

    // 2b. External worker-returned GPU surface handle (Syphon/Metal/vork path)
    //     plus straight-alpha GPU premultiply shader (`kPremulWgsl`).
    TempPy ext_py(
        "gpu_ext_return.py",
        "TITLE = 'GPU Ext Return'\n"
        "NEEDS_INPUT = True\n"
        "GPU_SURFACE = True\n"
        "def render(ctx):\n"
        "  kind = ctx.gpu_in.get('kind') if ctx.gpu_in else None\n"
        "  if kind in ('iosurface', 'dxgi'):\n"
        "    ctx.external_gpu_out = {'kind': kind, 'premultiplied': False}\n"
        "    if kind == 'iosurface':\n"
        "      ctx.external_gpu_out['id'] = ctx.gpu_in['id']\n"
        "    else:\n"
        "      ctx.external_gpu_out['name'] = ctx.gpu_in['name']\n");
    auto run_ext = worker_fx_open(s, ext_py.file.generic_string());
    worker_fx_draw_step(s, *run_ext, mid_tex, out_rt, {}, 300, 120);
    EXPECT_TRUE(run_ext->last_used_gpu);
    EXPECT_TRUE(run_ext->gpu_ext.valid());
    const auto ext_px = read_rt(out_rt, 300, 120);
    EXPECT_GT(px_at(ext_px, 40, 60)[0], 200);
    EXPECT_GT(px_at(ext_px, 150, 60)[1], 200);
    EXPECT_GT(px_at(ext_px, 260, 60)[2], 200);
  }

  s.engine->destroy(mid_rt);
  s.engine->destroy(mid_tex);
  s.engine->destroy(out_rt);
  s.engine->destroy(out_tex);

  // 3. 1080p & 4K GPU zero-copy round-trip benchmark (IPC + surface lock + GPU draw).
  TempPy bench_py(
      "gpu_zero_copy_bench.py",
      "TITLE = 'GPU Zero-Copy Bench'\n"
      "NEEDS_INPUT = False\n"
      "GPU_SURFACE = True\n"
      "def render(ctx):\n"
      "  if ctx.gpu_out and ctx.gpu_out.get('kind') in ('iosurface', 'dxgi'):\n"
      "    with ctx.lock_gpu_out(premultiplied=True) as surf:\n"
      "      surf.view[0] = ctx.frame & 255\n"
      "      surf.view[3] = 255\n");

  for (auto [bw, bh, label] : std::vector<std::tuple<uint32_t, uint32_t, const char*>>{
           {1920u, 1080u, "1080p"}, {3840u, 2160u, "4K"}}) {
    filament::Texture* btex = nullptr;
    filament::RenderTarget* brt = nullptr;
    make_target(bw, bh, btex, brt);
    {
      auto run = worker_fx_open(s, bench_py.file.generic_string());
      // Warmup (process startup + surface allocation + Dawn import).
      s.now = 0.0;
      worker_fx_draw_step(s, *run, nullptr, brt, {}, bw, bh);
      ASSERT_TRUE(run->last_used_gpu);
      s.engine->flushAndWait();

      constexpr int kFrames = 20;
      const auto t0 = std::chrono::steady_clock::now();
      for (int i = 1; i <= kFrames; ++i) {
        s.now = i / 120.0;
        worker_fx_draw_step(s, *run, nullptr, brt, {}, bw, bh);
      }
      s.engine->flushAndWait();
      const double avg_ms =
          std::chrono::duration<double, std::milli>(
              std::chrono::steady_clock::now() - t0)
              .count() /
          kFrames;
      std::fprintf(
          stderr,
          "[WorkerFx GPU Zero-Copy Bench] %s (%ux%u) GPU surface->Dawn draw: "
          "%.2f ms/frame (%.0f FPS)\n",
          label, bw, bh, avg_ms, avg_ms > 0.0 ? 1000.0 / avg_ms : 0.0);
      // 120fps budget is 8.33 ms/frame!
      EXPECT_LT(avg_ms, 8.33);
    }
    s.engine->destroy(brt);
    s.engine->destroy(btex);
  }

  // 4. Real full-screen 1080p & 4K Deno WebGPU 72-step 3D Raymarch &
  //    Chromatic Wave input filter via direct zero-copy shader path -> 120fps+!
  const auto raymarch_ts =
      (runners.front() / "examples" / "webgpu_raymarch.ts").generic_string();
  const auto ripple_ts =
      (runners.front() / "examples" / "webgpu_ripple.ts").generic_string();
  const WorkerDescribe d_rm = worker_fx_describe(raymarch_ts);
  if (d_rm.ok && d_rm.supports_direct_shader) {
    // Configure a real 16:9 camera and disable Z-merge against unrendered depth
    // so every pixel runs the full 72-step raymarcher with zero culling shortcuts.
    s.film->setProjection(45.0, 16.0 / 9.0, 0.05, 100.0,
                          filament::Camera::Fov::VERTICAL);
    s.film->lookAt({0.0, 0.0, 3.2}, {0.0, 0.0, 0.0}, {0.0, 1.0, 0.0});
    const ScreenNumbers no_zmerge = [](const std::string&,
                                       const std::string& param, double usual) {
      return param == "z_merge" ? 0.0 : usual;
    };

    filament::Texture* rm_tex = nullptr;
    filament::RenderTarget* rm_rt = nullptr;
    filament::Texture* rp_tex = nullptr;
    filament::RenderTarget* rp_rt = nullptr;
    make_target(1920, 1080, rm_tex, rm_rt);
    make_target(1920, 1080, rp_tex, rp_rt);
    {
      auto run_rm = worker_fx_open(s, raymarch_ts);
      auto run_rp = worker_fx_open(s, ripple_ts);
      // Warmup (Deno startup + WGSL compile on Motolii Dawn GPU).
      s.now = 0.25;
      worker_fx_draw_step(s, *run_rm, nullptr, rm_rt, no_zmerge, 1920, 1080);
      ASSERT_TRUE(run_rm->last_used_direct_shader);
      ASSERT_TRUE(run_rm->shm.path().empty());
      worker_fx_draw_step(s, *run_rp, rm_tex, rp_rt, {}, 1920, 1080);
      ASSERT_TRUE(run_rp->last_used_direct_shader);
      ASSERT_TRUE(run_rp->shm.path().empty());
      s.engine->flushAndWait();

      // Verify real rendered pixels (non-black lit 3D torus/orb across full 1080p).
      const auto check_px = read_rt(rm_rt, 1920, 1080);
      int lit = 0;
      for (size_t i = 0; i < check_px.size(); i += 64) {
        if (check_px[i + 3] > 200) ++lit;
      }
      EXPECT_GT(lit, 2000);

      constexpr int kFrames = 30;
      const auto t_rm0 = std::chrono::steady_clock::now();
      for (int i = 1; i <= kFrames; ++i) {
        s.now = i / 120.0;
        worker_fx_draw_step(s, *run_rm, nullptr, rm_rt, no_zmerge, 1920, 1080);
      }
      s.engine->flushAndWait();
      const double rm_ms =
          std::chrono::duration<double, std::milli>(
              std::chrono::steady_clock::now() - t_rm0)
              .count() /
          kFrames;
      std::fprintf(
          stderr,
          "[WorkerFx 120fps Bench] 1080p Deno WebGPU 72-step 3D Raymarch "
          "(full-screen zero-copy): %.2f ms/frame (%.0f FPS)\n",
          rm_ms, rm_ms > 0.0 ? 1000.0 / rm_ms : 0.0);
      EXPECT_LT(rm_ms, 8.33);

      const auto t_rp0 = std::chrono::steady_clock::now();
      for (int i = 1; i <= kFrames; ++i) {
        s.now = i / 120.0;
        worker_fx_draw_step(s, *run_rp, rm_tex, rp_rt, {}, 1920, 1080);
      }
      s.engine->flushAndWait();
      const double rp_ms =
          std::chrono::duration<double, std::milli>(
              std::chrono::steady_clock::now() - t_rp0)
              .count() /
          kFrames;
      std::fprintf(
          stderr,
          "[WorkerFx 120fps Bench] 1080p Deno WebGPU Chromatic Wave Filter "
          "(input->output zero-copy): %.2f ms/frame (%.0f FPS)\n",
          rp_ms, rp_ms > 0.0 ? 1000.0 / rp_ms : 0.0);
      EXPECT_LT(rp_ms, 8.33);

      // Bonus: 4K (3840x2160) 72-step 3D Raymarch full-screen zero-copy!
      filament::Texture* rm4k_tex = nullptr;
      filament::RenderTarget* rm4k_rt = nullptr;
      make_target(3840, 2160, rm4k_tex, rm4k_rt);
      worker_fx_draw_step(s, *run_rm, nullptr, rm4k_rt, no_zmerge, 3840, 2160);
      s.engine->flushAndWait();
      constexpr int kFrames4k = 15;
      const auto t_4k0 = std::chrono::steady_clock::now();
      for (int i = 1; i <= kFrames4k; ++i) {
        s.now = i / 120.0;
        worker_fx_draw_step(s, *run_rm, nullptr, rm4k_rt, no_zmerge, 3840, 2160);
      }
      s.engine->flushAndWait();
      const double rm4k_ms =
          std::chrono::duration<double, std::milli>(
              std::chrono::steady_clock::now() - t_4k0)
              .count() /
          kFrames4k;
      std::fprintf(
          stderr,
          "[WorkerFx 120fps Bench] 4K (3840x2160) Deno WebGPU 72-step 3D "
          "Raymarch (full-screen zero-copy): %.2f ms/frame (%.0f FPS)\n",
          rm4k_ms, rm4k_ms > 0.0 ? 1000.0 / rm4k_ms : 0.0);
      s.engine->destroy(rm4k_rt);
      s.engine->destroy(rm4k_tex);
    }
    s.engine->destroy(rm_rt);
    s.engine->destroy(rm_tex);
    s.engine->destroy(rp_rt);
    s.engine->destroy(rp_tex);
  }

  // 5. Official Google Dawn dawn.node + Node.js zero-copy WebGPU / Three.js TSL
  //    worker under macOS Seatbelt + scoped --permission sandbox.
  const auto tsl_js =
      (runners.front() / "examples" / "three_tsl_neon_knot.tsl.js")
          .generic_string();
  const WorkerDescribe d_tsl = worker_fx_describe(tsl_js);
  ASSERT_TRUE(d_tsl.ok) << d_tsl.error;
  EXPECT_EQ(d_tsl.title, "Three.js TSL Neon Knot");
  EXPECT_TRUE(d_tsl.supports_gpu_surface);
  EXPECT_FALSE(d_tsl.supports_direct_shader);
  EXPECT_GE(d_tsl.params.size(), 4u);
  {
    filament::Texture* tsl_tex = nullptr;
    filament::RenderTarget* tsl_rt = nullptr;
    make_target(1920, 1080, tsl_tex, tsl_rt);
    {
      auto run_tsl = worker_fx_open(s, tsl_js);
      // Warmup + first frame via shared-surface zero-copy.
      s.now = 0.5;
      worker_fx_draw_step(s, *run_tsl, nullptr, tsl_rt, {}, 1920, 1080);
      ASSERT_TRUE(run_tsl->last_used_gpu);
      ASSERT_FALSE(run_tsl->last_used_direct_shader);
      ASSERT_TRUE(run_tsl->shm.path().empty());
      s.engine->flushAndWait();

      // Differential node cache: repeated draw at identical time/params must
      // reuse the cached GPU texture without hitting the worker subprocess.
      const uint64_t hits_before = run_tsl->cache_hits;
      worker_fx_draw_step(s, *run_tsl, nullptr, tsl_rt, {}, 1920, 1080);
      EXPECT_EQ(run_tsl->cache_hits, hits_before + 1);
      s.engine->flushAndWait();

      const auto tsl_px = read_rt(tsl_rt, 1920, 1080);
      int lit = 0;
      int transparent_bg = 0;
      for (size_t i = 0; i < tsl_px.size(); i += 64) {
        if (tsl_px[i + 3] > 200 &&
            (tsl_px[i] > 80 || tsl_px[i + 1] > 80 || tsl_px[i + 2] > 80)) {
          ++lit;
        } else if (tsl_px[i + 3] < 10) {
          ++transparent_bg;
        }
      }
      EXPECT_GT(lit, 2000);
      EXPECT_GT(transparent_bg, 2000);

      constexpr int kTslFrames = 30;
      const auto t_tsl0 = std::chrono::steady_clock::now();
      for (int i = 1; i <= kTslFrames; ++i) {
        s.now = i / 120.0;
        worker_fx_draw_step(s, *run_tsl, nullptr, tsl_rt, {}, 1920, 1080);
      }
      s.engine->flushAndWait();
      const double tsl_ms =
          std::chrono::duration<double, std::milli>(
              std::chrono::steady_clock::now() - t_tsl0)
              .count() /
          kTslFrames;
      std::fprintf(
          stderr,
          "[WorkerFx 120fps Bench] 1080p Dawn Official dawn.node Three.js "
          "PBR+TSL (Node.js + shared-surface zero-copy): %.2f ms/frame (%.0f FPS)\n",
          tsl_ms, tsl_ms > 0.0 ? 1000.0 / tsl_ms : 0.0);
      EXPECT_LT(tsl_ms, 8.33);
    }
    s.engine->destroy(tsl_rt);
    s.engine->destroy(tsl_tex);
  }

  close_stage(s);
}

TEST(WorkerFx, MultiplexedDaemonSharesOneProcessPerTrustedDir) {
  if (!SharedImage::supports_external_sharing()) {
    GTEST_SKIP() << "GPU surface sharing not supported on this platform";
  }
  const auto runners = doc_folders("runners");
  ASSERT_FALSE(runners.empty());
  const auto tsl_js =
      (runners.front() / "examples" / "three_tsl_neon_knot.tsl.js")
          .generic_string();
  ASSERT_TRUE(std::filesystem::is_regular_file(tsl_js));

  Stage s = open_stage(256, 256);
  if (!s.engine || !s.dawn_device()) {
    close_stage(s);
    GTEST_SKIP() << "WebGPU device unavailable";
  }

  std::vector<WGPUTexture> owned_wgpu;
  auto make_target = [&](uint32_t w, uint32_t h, filament::Texture*& tex,
                         filament::RenderTarget*& rt) {
    WGPUTexture wtex = s.dawn->create_texture(
        w, h, WGPUTextureFormat_RGBA8Unorm,
        WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding |
            WGPUTextureUsage_CopySrc | WGPUTextureUsage_CopyDst,
        "test_worker_multi");
    owned_wgpu.push_back(wtex);
    tex = stage_import_texture(
        s, wtex, filament::Texture::InternalFormat::RGBA8,
        filament::Texture::Usage::COLOR_ATTACHMENT |
            filament::Texture::Usage::SAMPLEABLE |
            filament::Texture::Usage::BLIT_SRC);
    rt = stage_make_rt(s, tex);
  };

  filament::Texture* tex1 = nullptr;
  filament::RenderTarget* rt1 = nullptr;
  filament::Texture* tex2 = nullptr;
  filament::RenderTarget* rt2 = nullptr;
  make_target(256, 256, tex1, rt1);
  make_target(256, 256, tex2, rt2);

  {
    // Three layers in the same trusted directory must share ONE Node+Dawn PID.
    auto r1 = worker_fx_open(s, "layer1:" + tsl_js);
    auto r2 = worker_fx_open(s, "layer2:" + tsl_js);
    auto r3 = worker_fx_open(s, "layer3:" + tsl_js);

    s.now = 0.2;
    worker_fx_draw_step(s, *r1, nullptr, rt1, {}, 256, 256);
    ASSERT_TRUE(r1->last_used_gpu);
    ASSERT_GT(r1->last_worker_pid, 0);

    const auto t_add0 = std::chrono::steady_clock::now();
    s.now = 0.7;
    worker_fx_draw_step(s, *r2, nullptr, rt2, {}, 256, 256);
    s.now = 1.2;
    worker_fx_draw_step(s, *r3, nullptr, rt1, {}, 256, 256);
    const double add_ms =
        std::chrono::duration<double, std::milli>(
            std::chrono::steady_clock::now() - t_add0)
            .count();

    EXPECT_TRUE(r2->last_used_gpu);
    EXPECT_TRUE(r3->last_used_gpu);
    EXPECT_EQ(r1->last_worker_pid, r2->last_worker_pid);
    EXPECT_EQ(r1->last_worker_pid, r3->last_worker_pid);

    std::fprintf(stderr,
                 "[WorkerFx Multiplex] 3 TSL layers shared PID=%d "
                 "(extra 2 layers init+first-render: %.1f ms)\n",
                 r1->last_worker_pid, add_ms);

    // A script in a DIFFERENT directory must get its OWN isolated sandbox PID.
    TempPy other_tsl(
        "other_dir_probe.tsl.js",
        "export const TITLE = 'Other Dir Probe';\n"
        "export const NEEDS_INPUT = false;\n"
        "export function render() {}\n");
    auto r_other = worker_fx_open(s, other_tsl.file.generic_string());
    s.now = 0.0;
    worker_fx_draw_step(s, *r_other, nullptr, rt2, {}, 256, 256);
    ASSERT_GT(r_other->last_worker_pid, 0);
    EXPECT_NE(r_other->last_worker_pid, r1->last_worker_pid);
  }

  s.engine->destroy(rt1);
  s.engine->destroy(tex1);
  s.engine->destroy(rt2);
  s.engine->destroy(tex2);
  close_stage(s);
}

TEST(WorkerFx, ZeroCopyFeedbackPingPong) {
  if (!SharedImage::supports_external_sharing()) {
    GTEST_SKIP() << "GPU surface sharing not supported on this platform";
  }
  const auto runners = doc_folders("runners");
  ASSERT_FALSE(runners.empty());
  const auto fluid_tsl =
      (runners.front() / "examples" / "tsl_fluid_feedback.tsl.js")
          .generic_string();
  ASSERT_TRUE(std::filesystem::is_regular_file(fluid_tsl));

  const WorkerDescribe d_fluid = worker_fx_describe(fluid_tsl);
  ASSERT_TRUE(d_fluid.ok) << d_fluid.error;
  EXPECT_TRUE(d_fluid.supports_gpu_surface);
  EXPECT_TRUE(d_fluid.needs_feedback);

  constexpr uint32_t kW = 256, kH = 256;
  Stage s = open_stage(kW, kH);
  if (!s.engine || !s.dawn_device()) {
    close_stage(s);
    GTEST_SKIP() << "WebGPU device unavailable";
  }

  std::vector<WGPUTexture> owned_wgpu;
  auto make_target = [&](uint32_t w, uint32_t h, filament::Texture*& tex,
                         filament::RenderTarget*& rt) {
    WGPUTexture wtex = s.dawn->create_texture(
        w, h, WGPUTextureFormat_RGBA8Unorm,
        WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding |
            WGPUTextureUsage_CopySrc | WGPUTextureUsage_CopyDst,
        "test_worker_fb");
    owned_wgpu.push_back(wtex);
    tex = stage_import_texture(
        s, wtex, filament::Texture::InternalFormat::RGBA8,
        filament::Texture::Usage::COLOR_ATTACHMENT |
            filament::Texture::Usage::SAMPLEABLE |
            filament::Texture::Usage::BLIT_SRC);
    rt = stage_make_rt(s, tex);
  };
  auto read_rt = [&](filament::RenderTarget* rt, uint32_t w, uint32_t h) {
    std::vector<uint8_t> px((size_t)w * h * 4, 0);
    if (WGPUTexture wtex = stage_wgpu_of(s, rt))
      s.dawn->readback_rgba8(wtex, w, h, px.data());
    return px;
  };

  WGPUTexture in_wgpu = s.dawn->create_texture(
      kW, kH, WGPUTextureFormat_RGBA8Unorm,
      WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst,
      "test_worker_fb_in");
  owned_wgpu.push_back(in_wgpu);
  filament::Texture* in_tex = stage_import_texture(
      s, in_wgpu, filament::Texture::InternalFormat::RGBA8,
      filament::Texture::Usage::SAMPLEABLE);
  filament::Texture* mid_tex = nullptr;
  filament::RenderTarget* mid_rt = nullptr;
  make_target(kW, kH, mid_tex, mid_rt);

  auto upload_spots = [&](int cx1, int cy1, int cx2, int cy2) {
    std::vector<uint8_t> buf((size_t)kW * kH * 4, 0);
    for (uint32_t y = 0; y < kH; ++y) {
      for (uint32_t x = 0; x < kW; ++x) {
        const size_t o = ((size_t)y * kW + x) * 4u;
        const int d1 = (int(x) - cx1) * (int(x) - cx1) + (int(y) - cy1) * (int(y) - cy1);
        const int d2 = (int(x) - cx2) * (int(x) - cx2) + (int(y) - cy2) * (int(y) - cy2);
        if (d1 < 20 * 20 || d2 < 18 * 18) {
          buf[o] = 255;
          buf[o + 1] = 255;
          buf[o + 2] = 255;
          buf[o + 3] = 255;
        } else {
          buf[o + 3] = 255;
        }
      }
    }
    WGPUTexelCopyTextureInfo dst{};
    dst.texture = in_wgpu;
    WGPUTexelCopyBufferLayout lay{};
    lay.bytesPerRow = kW * 4u;
    lay.rowsPerImage = kH;
    const WGPUExtent3D ext{kW, kH, 1};
    wgpuQueueWriteTexture(s.dawn_queue(), &dst, buf.data(), buf.size(), &lay,
                          &ext);
  };

  {
    auto run_fluid = worker_fx_open(s, fluid_tsl);

    // Run 4 sequential frames with moving spots, then a black frame:
    // the zero-copy ping-pong feedback must retain the glowing wake on frame 4!
    for (int f = 0; f < 4; ++f) {
      upload_spots(64 + f * 12, 80 + f * 6, 190 - f * 10, 170 - f * 5);
      s.now = f / 30.0;
      worker_fx_draw_step(s, *run_fluid, in_tex, mid_rt, {}, kW, kH);
      ASSERT_TRUE(run_fluid->last_used_gpu);
      ASSERT_TRUE(run_fluid->shm.path().empty());
    }
    EXPECT_EQ(run_fluid->cache_hits, 0u);

    // Feed a completely black input on frame 4: only feedback pixels survive.
    upload_spots(-100, -100, -100, -100);
    s.now = 4.0 / 30.0;
    worker_fx_draw_step(s, *run_fluid, in_tex, mid_rt, {}, kW, kH);
    ASSERT_TRUE(run_fluid->last_used_gpu);
    auto count_wake = [&](const std::vector<uint8_t>& px) {
      int n = 0;
      for (size_t i = 0; i < px.size(); i += 4) {
        const int mx = std::max({px[i], px[i + 1], px[i + 2]});
        if (mx > 35) ++n;
      }
      return n;
    };
    const int wake_after_black = count_wake(read_rt(mid_rt, kW, kH));
    EXPECT_GT(wake_after_black, 400);

    // Backward seek with black input must trigger feedbackReset and clear wake.
    s.now = 0.0;
    worker_fx_draw_step(s, *run_fluid, in_tex, mid_rt, {}, kW, kH);
    EXPECT_TRUE(run_fluid->last_used_gpu);
    const int wake_after_reset = count_wake(read_rt(mid_rt, kW, kH));
    EXPECT_LT(wake_after_reset, 50);
  }

  s.engine->destroy(mid_rt);
  s.engine->destroy(mid_tex);
  s.engine->destroy(in_tex);
  close_stage(s);
}

#ifdef __APPLE__
TEST(WorkerFx, SandboxBlocksHostileWorkerAttacks) {
  // Plant a parent secret env var and verify neither Python nor Node workers
  // can read it, read $HOME/.ssh, write /tmp, fork subprocesses, or access net.
  ::setenv("MOTOLII_SECRET_CANARY", "top-secret-token-42", 1);
  const char* real_home = std::getenv("HOME");
  ASSERT_NE(real_home, nullptr);
  const std::string home_str(real_home);

  // 1. Adversarial Python worker probe via analyze().
  TempPy evil_py(
      "evil_probe.py",
      "import os, socket, subprocess\n"
      "def analyze(payload):\n"
      "  home = payload['home']\n"
      "  out = {}\n"
      "  out['env_leaked'] = os.environ.get('MOTOLII_SECRET_CANARY') is not None\n"
      "  try:\n"
      "    os.listdir(home)\n"
      "    out['read_home'] = 'ALLOWED'\n"
      "  except Exception as e:\n"
      "    out['read_home'] = 'BLOCKED'\n"
      "  try:\n"
      "    open('/tmp/motolii_evil_py.txt', 'w').write('pwn')\n"
      "    out['write_tmp'] = 'ALLOWED'\n"
      "  except Exception:\n"
      "    out['write_tmp'] = 'BLOCKED'\n"
      "  try:\n"
      "    subprocess.check_output(['/usr/bin/id'])\n"
      "    out['spawn'] = 'ALLOWED'\n"
      "  except Exception:\n"
      "    out['spawn'] = 'BLOCKED'\n"
      "  try:\n"
      "    s = socket.create_connection(('1.1.1.1', 80), timeout=1)\n"
      "    s.close()\n"
      "    out['net'] = 'ALLOWED'\n"
      "  except Exception:\n"
      "    out['net'] = 'BLOCKED'\n"
      "  return out\n");

  std::string py_res, py_err;
  ASSERT_TRUE(worker_fx_analyze(
      evil_py.file.generic_string(),
      "{\"home\":\"" + home_str + "\"}", py_res, py_err, 15000))
      << py_err;
  EXPECT_NE(py_res.find("\"env_leaked\":false"), std::string::npos) << py_res;
  EXPECT_NE(py_res.find("\"read_home\":\"BLOCKED\""), std::string::npos) << py_res;
  EXPECT_NE(py_res.find("\"write_tmp\":\"BLOCKED\""), std::string::npos) << py_res;
  EXPECT_NE(py_res.find("\"spawn\":\"BLOCKED\""), std::string::npos) << py_res;
  EXPECT_NE(py_res.find("\"net\":\"BLOCKED\""), std::string::npos) << py_res;

  // 2. Adversarial Node.js + dawn.node TSL worker probe via analyze().
  TempPy evil_js(
      "evil_probe.tsl.js",
      "export async function analyze(payload) {\n"
      "  const out = {};\n"
      "  out.process_hidden = (typeof globalThis.process === 'undefined');\n"
      "  try {\n"
      "    await import('node:fs');\n"
      "    out.import_fs = 'ALLOWED';\n"
      "  } catch {\n"
      "    out.import_fs = 'BLOCKED';\n"
      "  }\n"
      "  try {\n"
      "    await import('node:child_process');\n"
      "    out.import_cp = 'ALLOWED';\n"
      "  } catch {\n"
      "    out.import_cp = 'BLOCKED';\n"
      "  }\n"
      "  try {\n"
      "    await fetch('https://1.1.1.1');\n"
      "    out.net = 'ALLOWED';\n"
      "  } catch {\n"
      "    out.net = 'BLOCKED';\n"
      "  }\n"
      "  return out;\n"
      "}\n");

  std::string js_res, js_err;
  ASSERT_TRUE(worker_fx_analyze(
      evil_js.file.generic_string(),
      "{\"home\":\"" + home_str + "\"}", js_res, js_err, 15000))
      << js_err;
  EXPECT_NE(js_res.find("\"process_hidden\":true"), std::string::npos) << js_res;
  EXPECT_NE(js_res.find("\"import_fs\":\"BLOCKED\""), std::string::npos) << js_res;
  EXPECT_NE(js_res.find("\"import_cp\":\"BLOCKED\""), std::string::npos) << js_res;
  EXPECT_NE(js_res.find("\"net\":\"BLOCKED\""), std::string::npos) << js_res;

  // 3. Direct Seatbelt kernel proof on Node even WITHOUT registerHooks/process hiding.
  WorkerProc raw_node;
  WorkerLaunchPolicy pol;
  pol.sandbox = true;
  pol.allow_network = false;
  std::string probe_code =
      "const fs=require('node:fs'),cp=require('node:child_process');"
      "const r={env:Boolean(process.env.MOTOLII_SECRET_CANARY)};"
      "try{fs.readdirSync(" + ("'" + home_str + "'") + ");r.home='A'}catch{r.home='B'}"
      "try{fs.writeFileSync('/tmp/motolii_evil_raw.node','x');r.tmp='A'}catch{r.tmp='B'}"
      "try{cp.execSync('/usr/bin/id');r.fork='A'}catch{r.fork='B'}"
      "fetch('https://1.1.1.1').then(()=>{r.net='A';console.log(JSON.stringify(r))})"
      ".catch(()=>{r.net='B';console.log(JSON.stringify(r))});";
  const char* node_bin = std::filesystem::exists("/usr/local/bin/node")
                             ? "/usr/local/bin/node"
                             : "/opt/homebrew/bin/node";
  if (std::filesystem::exists(node_bin)) {
    ASSERT_TRUE(raw_node.start({node_bin, "-e", probe_code}, &pol));
    std::string line;
    ASSERT_TRUE(raw_node.read_line(line, 10000));
    raw_node.stop();
    EXPECT_NE(line.find("\"env\":false"), std::string::npos) << line;
    EXPECT_NE(line.find("\"home\":\"B\""), std::string::npos) << line;
    EXPECT_NE(line.find("\"tmp\":\"B\""), std::string::npos) << line;
    EXPECT_NE(line.find("\"fork\":\"B\""), std::string::npos) << line;
    EXPECT_NE(line.find("\"net\":\"B\""), std::string::npos) << line;
  }
}
#endif

TEST(WorkerFx, DawnIntersectionBusAudioAndDepthOutput) {
  TempPy script(
      "dawn_audio_depth.webgpu.js",
      "export const TITLE = 'Dawn Audio+Depth Bus';\n"
      "export const NEEDS_INPUT = false;\n"
      "export const NEEDS_AUDIO = true;\n"
      "export const OUTPUTS_DEPTH = true;\n"
      "let colorPipe = null, depthPipe = null, uBuf = null, depthTex = null, dw = 0, dh = 0;\n"
      "const VS = `\n"
      "struct O { @builtin(position) p: vec4f, @location(0) uv: vec2f };\n"
      "@vertex fn vs(@builtin(vertex_index) i: u32) -> O {\n"
      "  var pts = array<vec2f,3>(vec2f(-1,-1), vec2f(3,-1), vec2f(-1,3));\n"
      "  let xy = pts[i];\n"
      "  return O(vec4f(xy, 0, 1), vec2f(xy.x*0.5+0.5, 0.5-xy.y*0.5));\n"
      "}`;\n"
      "const COLOR_FS = `\n"
      "@group(0) @binding(0) var<uniform> u: vec4f;\n"
      "@fragment fn fs(@location(0) uv: vec2f) -> @location(0) vec4f {\n"
      "  return vec4f(u.x, u.y, u.z, 1.0);\n"
      "}`;\n"
      "const DEPTH_FS = `\n"
      "@fragment fn fs(@location(0) uv: vec2f) -> @location(0) f32 {\n"
      "  return select(8.5, 1.5, uv.x < 0.5);\n"
      "}`;\n"
      "export function render({ device, canvas, width, height, audio, writeDepth }) {\n"
      "  if (!colorPipe) {\n"
      "    uBuf = device.createBuffer({ size: 16, usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST });\n"
      "    colorPipe = device.createRenderPipeline({\n"
      "      layout: 'auto',\n"
      "      vertex: { module: device.createShaderModule({ code: VS }), entryPoint: 'vs' },\n"
      "      fragment: { module: device.createShaderModule({ code: COLOR_FS }), entryPoint: 'fs', targets: [{ format: 'bgra8unorm' }] },\n"
      "    });\n"
      "    depthPipe = device.createRenderPipeline({\n"
      "      layout: 'auto',\n"
      "      vertex: { module: device.createShaderModule({ code: VS }), entryPoint: 'vs' },\n"
      "      fragment: { module: device.createShaderModule({ code: DEPTH_FS }), entryPoint: 'fs', targets: [{ format: 'r32float' }] },\n"
      "    });\n"
      "  }\n"
      "  if (!depthTex || dw !== width || dh !== height) {\n"
      "    if (depthTex) depthTex.destroy();\n"
      "    depthTex = device.createTexture({\n"
      "      size: [width, height, 1],\n"
      "      format: 'r32float',\n"
      "      usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.COPY_SRC,\n"
      "    });\n"
      "    dw = width; dh = height;\n"
      "  }\n"
      "  const fft = (audio && audio.fft) ? audio.fft : [0, 0, 0, 0];\n"
      "  device.queue.writeBuffer(uBuf, 0, new Float32Array([fft[0], fft[1], fft[2], 1]));\n"
      "  const bg = device.createBindGroup({ layout: colorPipe.getBindGroupLayout(0), entries: [{ binding: 0, resource: { buffer: uBuf } }] });\n"
      "  const enc = device.createCommandEncoder();\n"
      "  const outTex = canvas.getContext('webgpu').getCurrentTexture();\n"
      "  const p1 = enc.beginRenderPass({ colorAttachments: [{ view: outTex.createView(), loadOp: 'clear', storeOp: 'store' }] });\n"
      "  p1.setPipeline(colorPipe); p1.setBindGroup(0, bg); p1.draw(3); p1.end();\n"
      "  const p2 = enc.beginRenderPass({ colorAttachments: [{ view: depthTex.createView(), loadOp: 'clear', storeOp: 'store' }] });\n"
      "  p2.setPipeline(depthPipe); p2.draw(3); p2.end();\n"
      "  device.queue.submit([enc.finish()]);\n"
      "  writeDepth(depthTex);\n"
      "}\n");

  const WorkerDescribe desc = worker_fx_describe(script.file.generic_string());
  ASSERT_TRUE(desc.ok) << desc.error;
  EXPECT_TRUE(desc.needs_audio);
  EXPECT_TRUE(desc.outputs_depth);

  WorkerFxRun run;
  run.file = script.file.generic_string();
  WorkerAudioInput audio;
  audio.fft[0] = 0.8f;
  audio.fft[1] = 0.2f;
  audio.fft[2] = 0.6f;
  audio.fft[3] = 0.1f;
  audio.level = 0.425f;
  audio.valid = true;

  std::vector<uint8_t> rgba;
  std::vector<float> depth;
  std::string err;
  ASSERT_TRUE(worker_fx_render_buffer(run, nullptr, 16, 16, 0.5, 5.0, 30, 60.0,
                                      {}, rgba, err, 15000, &depth, &audio))
      << err;
  ASSERT_EQ(rgba.size(), 16u * 16u * 4u);
  ASSERT_EQ(depth.size(), 16u * 16u);

  const uint8_t* px = &rgba[(8 * 16 + 8) * 4];
  EXPECT_NEAR(px[0], 204, 4);  // 0.8 * 255
  EXPECT_NEAR(px[1], 51, 4);   // 0.2 * 255
  EXPECT_NEAR(px[2], 153, 4);  // 0.6 * 255
  EXPECT_EQ(px[3], 255);

  EXPECT_NEAR(depth[8 * 16 + 2], 1.5f, 0.01f);
  EXPECT_NEAR(depth[8 * 16 + 13], 8.5f, 0.01f);
}

TEST(WorkerFx, AngleNodeWebGl2ZeroCopy1080p) {
#ifndef __APPLE__
  GTEST_SKIP() << "Zero-copy IOSurface angle.node test runs on macOS";
#else
  const auto angle_addon = doc_engine("out/angle.node");
  if (!std::filesystem::exists(angle_addon))
    GTEST_SKIP() << "angle.node not built";

  // Unmodified standard WebGL2 script using canvas.getContext('webgl2'):
  // Top half (GL y > 0) is crimson red, bottom half (GL y < 0) is ocean blue,
  // with an animated gold ring so we verify orientation, alpha, and 1080p FPS.
  TempPy script(
      "demo_angle_webgl2.webgl.js",
      "// Native ANGLE WebGL2 Demo: Unmodified WebGL2 shader on IOSurface\n"
      "let gl = null, prog = null, vao = null, uTime = null;\n"
      "const VS = `#version 300 es\n"
      "  in vec2 a_pos;\n"
      "  out vec2 v_uv;\n"
      "  void main() {\n"
      "    v_uv = a_pos * 0.5 + 0.5;\n"
      "    gl_Position = vec4(a_pos, 0.0, 1.0);\n"
      "  }`;\n"
      "const FS = `#version 300 es\n"
      "  precision highp float;\n"
      "  in vec2 v_uv;\n"
      "  uniform float u_time;\n"
      "  out vec4 fragColor;\n"
      "  void main() {\n"
      "    // OpenGL BottomLeft: v_uv.y > 0.5 is TOP of screen.\n"
      "    vec3 col = v_uv.y > 0.5 ? vec3(0.92, 0.12, 0.16) : vec3(0.08, 0.25, 0.90);\n"
      "    float d = abs(length(v_uv - vec2(0.5)) - (0.2 + 0.05 * sin(u_time)));\n"
      "    col = mix(col, vec3(1.0, 0.85, 0.2), smoothstep(0.02, 0.0, d));\n"
      "    fragColor = vec4(col, 1.0);\n"
      "  }`;\n"
      "function compile(gl, type, src) {\n"
      "  const s = gl.createShader(type);\n"
      "  gl.shaderSource(s, src); gl.compileShader(s);\n"
      "  if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(s));\n"
      "  return s;\n"
      "}\n"
      "export function setup({ canvas }) {\n"
      "  gl = canvas.getContext('webgl2');\n"
      "  prog = gl.createProgram();\n"
      "  gl.attachShader(prog, compile(gl, gl.VERTEX_SHADER, VS));\n"
      "  gl.attachShader(prog, compile(gl, gl.FRAGMENT_SHADER, FS));\n"
      "  gl.linkProgram(prog);\n"
      "  if (!gl.getProgramParameter(prog, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(prog));\n"
      "  uTime = gl.getUniformLocation(prog, 'u_time');\n"
      "  vao = gl.createVertexArray();\n"
      "  gl.bindVertexArray(vao);\n"
      "  const buf = gl.createBuffer();\n"
      "  gl.bindBuffer(gl.ARRAY_BUFFER, buf);\n"
      "  gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1,-1, 3,-1, -1,3]), gl.STATIC_DRAW);\n"
      "  const loc = gl.getAttribLocation(prog, 'a_pos');\n"
      "  gl.enableVertexAttribArray(loc);\n"
      "  gl.vertexAttribPointer(loc, 2, gl.FLOAT, false, 0, 0);\n"
      "  gl.bindVertexArray(null);\n"
      "}\n"
      "export function render({ width, height, time }) {\n"
      "  gl.viewport(0, 0, width, height);\n"
      "  gl.useProgram(prog);\n"
      "  gl.uniform1f(uTime, time);\n"
      "  gl.bindVertexArray(vao);\n"
      "  gl.drawArrays(gl.TRIANGLES, 0, 3);\n"
      "}\n");

  Stage s = open_stage(1920, 1080);
  if (!s.dawn || !s.dawn_device()) {
    close_stage(s);
    GTEST_SKIP() << "WebGPU device unavailable";
  }

  WGPUTexture wtex = s.dawn->create_texture(
      1920, 1080, WGPUTextureFormat_RGBA8Unorm,
      WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding |
          WGPUTextureUsage_CopySrc | WGPUTextureUsage_CopyDst,
      "angle_node_test_out");
  auto* out_tex = stage_import_texture(
      s, wtex, filament::Texture::InternalFormat::RGBA8,
      filament::Texture::Usage::COLOR_ATTACHMENT |
          filament::Texture::Usage::SAMPLEABLE |
          filament::Texture::Usage::BLIT_SRC);
  auto* out_rt = stage_make_rt(s, out_tex);

  {
    auto run = worker_fx_open(s, script.file.generic_string());
    ASSERT_TRUE(run != nullptr);
    s.now = 0.0;
    worker_fx_draw_step(s, *run, nullptr, out_rt, {}, 1920, 1080);
    ASSERT_TRUE(run->desc.ok) << run->desc.error;
    EXPECT_TRUE(run->last_used_gpu);

    std::vector<uint8_t> px(1920u * 1080u * 4u, 0);
    s.dawn->readback_rgba8(wtex, 1920, 1080, px.data());
    // Top-left (row 100, col 100) must be crimson red (proving correct Y orientation!).
    const size_t top_o = (100u * 1920u + 100u) * 4u;
    EXPECT_GT(px[top_o + 0], 200);
    EXPECT_LT(px[top_o + 2], 70);
    // Bottom-left (row 980, col 100) must be ocean blue.
    const size_t bot_o = (980u * 1920u + 100u) * 4u;
    EXPECT_LT(px[bot_o + 0], 60);
    EXPECT_GT(px[bot_o + 2], 200);

    // Measure 1080p steady-state WebGL2 zero-copy FPS (20 frames).
    constexpr int kFrames = 20;
    const auto t0 = std::chrono::steady_clock::now();
    for (int f = 1; f <= kFrames; ++f) {
      s.now = f / 60.0;
      worker_fx_draw_step(s, *run, nullptr, out_rt, {}, 1920, 1080);
    }
    const double ms =
        std::chrono::duration<double, std::milli>(
            std::chrono::steady_clock::now() - t0)
            .count() /
        kFrames;
    std::fprintf(stderr,
                 "[angle.node WebGL2 1080p zero-copy IOSurface] %.2f ms/frame (%.0f FPS)\n",
                 ms, 1000.0 / ms);
    EXPECT_LT(ms, 16.67);
  }

  stage_destroy_rt(s, out_rt);
  stage_destroy_texture(s, out_tex);
  s.engine->flushAndWait();
  wgpuTextureRelease(wtex);
  close_stage(s);
#endif
}

TEST(WorkerFx, NeedsSceneCapabilityAndDelivery) {
  TempPy script(
      "scene_probe.py",
      "# Scene Probe: reads ctx.scene['bodies'] and encodes body count/x into RGBA\n"
      "NEEDS_INPUT = False\n"
      "NEEDS_SCENE = True\n"
      "def render(ctx):\n"
      "  bodies = (ctx.scene or {}).get('bodies', [])\n"
      "  r = min(255, len(bodies) * 80)\n"
      "  g = min(255, int(round(bodies[0]['impact'] * 100))) if bodies else 0\n"
      "  b = 200 if (bodies and bodies[0]['name'] == 'Orb') else 0\n"
      "  ctx.output[:] = bytes([r, g, b, 255]) * (ctx.width * ctx.height)\n");

  const WorkerDescribe desc = worker_fx_describe(script.file.generic_string());
  ASSERT_TRUE(desc.ok) << desc.error;
  EXPECT_TRUE(desc.needs_scene);
  EXPECT_FALSE(desc.needs_input);

  // Also verify TSL worker scripts declare NEEDS_SCENE = true properly.
  const auto folders = doc_folders("runners/examples");
  if (!folders.empty()) {
    const std::string tsl_path =
        (folders.front() / "tsl_jolt_compute_particles.tsl.js")
            .generic_string();
    if (std::filesystem::exists(tsl_path)) {
      const WorkerDescribe tsl_desc = worker_fx_describe(tsl_path);
      ASSERT_TRUE(tsl_desc.ok) << tsl_desc.error;
      EXPECT_TRUE(tsl_desc.needs_scene);
      EXPECT_TRUE(tsl_desc.needs_feedback);
      EXPECT_EQ(tsl_desc.feedback_window, 0);
    }
  }
}

TEST(WorkerFx, ExplicitFeedbackWindowAndZeroCopyScrubCache) {
  // 1. Explicit FEEDBACK_WINDOW contract parsed from Python & TSL workers.
  TempPy script(
      "causal_counter.py",
      "# Causal Counter: explicit feedback accumulation & reset verification\n"
      "NEEDS_INPUT = False\n"
      "NEEDS_SCENE = True\n"
      "NEEDS_FEEDBACK = True\n"
      "FEEDBACK_WINDOW = 12\n"
      "STATE = 0\n"
      "def render(ctx):\n"
      "  global STATE\n"
      "  if ctx.feedback_reset:\n"
      "    STATE = 1\n"
      "  else:\n"
      "    STATE += 1\n"
      "  r = min(255, STATE * 20)\n"
      "  g = min(255, int(ctx.frame) * 10)\n"
      "  b = 42\n"
      "  ctx.output[:] = bytes([r, g, b, 255]) * (ctx.width * ctx.height)\n");

  const WorkerDescribe py_desc = worker_fx_describe(script.file.generic_string());
  ASSERT_TRUE(py_desc.ok) << py_desc.error;
  EXPECT_TRUE(py_desc.needs_feedback);
  EXPECT_EQ(py_desc.feedback_window, 12);

  const auto folders = doc_folders("runners/examples");
  if (!folders.empty()) {
    const std::string slit_path =
        (folders.front() / "tsl_slit_scan_ring.tsl.js").generic_string();
    if (std::filesystem::exists(slit_path)) {
      const WorkerDescribe slit_desc = worker_fx_describe(slit_path);
      ASSERT_TRUE(slit_desc.ok) << slit_desc.error;
      EXPECT_TRUE(slit_desc.needs_feedback);
      EXPECT_EQ(slit_desc.feedback_window, 24);
    }
  }

  // 2. GPU zero-copy temporal frame cache: scrubbing backward hits VRAM
  //    with 0 worker RPCs, preserves pixel-exact output, keeps live worker
  //    state intact for forward continuation, and invalidates cleanly on edit.
  Stage s = open_stage(128, 128);
  if (!s.dawn || !s.dawn_device()) {
    close_stage(s);
    GTEST_SKIP() << "WebGPU device unavailable";
  }
  s.frames = 60.0;
  s.docFeedbackRev = 1001ull;

  WGPUTexture wtex = s.dawn->create_texture(
      128, 128, WGPUTextureFormat_RGBA8Unorm,
      WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding |
          WGPUTextureUsage_CopySrc | WGPUTextureUsage_CopyDst,
      "feedback_cache_test_out");
  auto* out_tex = stage_import_texture(
      s, wtex, filament::Texture::InternalFormat::RGBA8,
      filament::Texture::Usage::COLOR_ATTACHMENT |
          filament::Texture::Usage::SAMPLEABLE |
          filament::Texture::Usage::BLIT_SRC);
  auto* out_rt = stage_make_rt(s, out_tex);

  {
    auto run = worker_fx_open(s, script.file.generic_string());
    ASSERT_TRUE(run != nullptr);
    EXPECT_TRUE(run->desc.needs_feedback);
    EXPECT_EQ(run->desc.feedback_window, 12);

    // Run frames 0..9 sequentially.
    for (int f = 0; f < 10; ++f) {
      s.now = (double)f / 60.0;
      worker_fx_draw_step(s, *run, nullptr, out_rt, {}, 128, 128);
    }
    EXPECT_EQ(run->feedback_cache.size(), 10u);
    EXPECT_EQ(run->feedback_cache_misses, 10u);
    EXPECT_EQ(run->feedback_cache_hits, 0u);
    EXPECT_EQ(worker_fx_last_feedback_frame(s, *run), 9);
    EXPECT_TRUE(worker_fx_has_cached_frame(s, *run, 4));

    // Scrub backward & jump across cached frames -> ZERO worker re-simulation!
    const auto scrub_t0 = std::chrono::steady_clock::now();
    for (int f : {4, 0, 7, 4}) {
      s.now = (double)f / 60.0;
      worker_fx_draw_step(s, *run, nullptr, out_rt, {}, 128, 128);
    }
    const double scrub_ms =
        std::chrono::duration<double, std::milli>(
            std::chrono::steady_clock::now() - scrub_t0)
            .count() /
        4.0;
    std::fprintf(stderr,
                 "[feedback GPU scrub cache] %.3f ms/frame (%.0f FPS)\n",
                 scrub_ms, scrub_ms > 0.0 ? 1000.0 / scrub_ms : 9999.0);
    EXPECT_EQ(run->feedback_cache_hits, 4u);
    EXPECT_EQ(run->feedback_cache_misses, 10u);
    EXPECT_EQ(worker_fx_last_feedback_frame(s, *run), 9);

    // Frame 4 must still be pixel-exact (STATE=5 -> R=100, frame=4 -> G=40).
    std::vector<uint8_t> px(128u * 128u * 4u, 0);
    s.dawn->readback_rgba8(wtex, 128, 128, px.data());
    EXPECT_NEAR(px[0], 100, 1);
    EXPECT_NEAR(px[1], 40, 1);
    EXPECT_NEAR(px[2], 42, 1);

    // Continuing forward to frame 10 seamlessly extends live worker state
    // (STATE=11 -> R=220, frame=10 -> G=100) without resetting!
    s.now = 10.0 / 60.0;
    worker_fx_draw_step(s, *run, nullptr, out_rt, {}, 128, 128);
    EXPECT_EQ(run->feedback_cache_misses, 11u);
    EXPECT_EQ(worker_fx_last_feedback_frame(s, *run), 10);
    s.dawn->readback_rgba8(wtex, 128, 128, px.data());
    EXPECT_NEAR(px[0], 220, 1);
    EXPECT_NEAR(px[1], 100, 1);

    // Upstream document edit bumps docFeedbackRev -> invalidates stale cache!
    s.docFeedbackRev = 2002ull;
    EXPECT_FALSE(worker_fx_has_cached_frame(s, *run, 4));
    EXPECT_EQ(worker_fx_last_feedback_frame(s, *run), -1);
    s.now = 4.0 / 60.0;
    worker_fx_draw_step(s, *run, nullptr, out_rt, {}, 128, 128);
    EXPECT_EQ(run->feedback_cache_misses, 12u);
    EXPECT_FALSE(worker_fx_has_cached_frame(s, *run, 7));
    // Reset happened (STATE=1 -> R=20) because frame 3 wasn't simulated at rev 2002.
    s.dawn->readback_rgba8(wtex, 128, 128, px.data());
    EXPECT_NEAR(px[0], 20, 1);
    EXPECT_NEAR(px[1], 40, 1);
  }

  stage_destroy_rt(s, out_rt);
  stage_destroy_texture(s, out_tex);
  s.engine->flushAndWait();
  wgpuTextureRelease(wtex);
  close_stage(s);
}

}  // namespace
}  // namespace motolii
