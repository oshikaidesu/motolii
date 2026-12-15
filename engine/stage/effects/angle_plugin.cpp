// Thin FxPlugin running standard ISF 2.0, Shadertoy, and raw GLSL directly on
// Google ANGLE over SharedImages with zero bridges, zero copies, and GPU fences.
#include "stage/effects/angle_plugin.h"

#include <algorithm>
#include <cmath>
#include <ctime>
#include <filesystem>
#include <mutex>
#include <system_error>
#include <unordered_map>

#include "base/file_read.h"
#include "base/math_expr.h"
#include "base/posix.h"
#include "community/isf/isf.h"
#include "shelf/shelf_folders.h"
#include "stage/effects/screen_fx.h"
#include "stage/effects/screen_pool.h"

namespace motolii {
namespace {

std::mutex g_angle_trouble_mu;
std::map<std::string, std::string> g_angle_trouble;

struct AngleStampCache {
  int seen = -1;
  std::filesystem::file_time_type fs_stamp{};
  std::filesystem::file_time_type vs_stamp{};
};
std::mutex g_angle_stamp_mu;
std::unordered_map<std::string, AngleStampCache> g_angle_stamps;

void set_trouble(const std::string& disk, const std::string& err) {
  std::lock_guard<std::mutex> lock(g_angle_trouble_mu);
  if (err.empty())
    g_angle_trouble.erase(disk);
  else
    g_angle_trouble[disk] = err;
}

AngleUniformValue u_f(const std::string& n, float v) {
  AngleUniformValue u;
  u.name = n;
  u.count = 1;
  u.f[0] = v;
  return u;
}
AngleUniformValue u_v2(const std::string& n, float x, float y) {
  AngleUniformValue u;
  u.name = n;
  u.count = 2;
  u.f[0] = x;
  u.f[1] = y;
  return u;
}
AngleUniformValue u_v3(const std::string& n, float x, float y, float z) {
  AngleUniformValue u;
  u.name = n;
  u.count = 3;
  u.f[0] = x;
  u.f[1] = y;
  u.f[2] = z;
  return u;
}
AngleUniformValue u_v4(const std::string& n, float x, float y, float z,
                       float w) {
  AngleUniformValue u;
  u.name = n;
  u.count = 4;
  u.f[0] = x;
  u.f[1] = y;
  u.f[2] = z;
  u.f[3] = w;
  return u;
}
AngleUniformValue u_i(const std::string& n, int v) {
  AngleUniformValue u;
  u.name = n;
  u.is_int = true;
  u.i = v;
  return u;
}

bool compile_run(AngleHost& angle, AnglePluginRun& run) {
  const std::string raw_fs = read_text(run.disk_path);
  if (raw_fs.empty()) {
    run.last_error = "cannot read shader: " + run.disk_path;
    set_trouble(run.disk_path, run.last_error);
    return false;
  }
  const std::string raw_vs =
      run.vs_path.empty() ? std::string() : read_text(run.vs_path);

  AnglePreparedGlsl prep;
  std::string err;
  if (!angle_prepare_glsl(raw_fs, prep, &err, raw_vs)) {
    run.last_error = err;
    set_trouble(run.disk_path, err);
    return false;
  }
  const char* vs_cstr =
      prep.vertex_source.empty() ? nullptr : prep.vertex_source.c_str();
  auto prog = angle.compile_program(vs_cstr, prep.source.c_str(), &err);
  if (!prog) {
    run.last_error = err;
    set_trouble(run.disk_path, err);
    return false;
  }

  run.prep = std::move(prep);
  run.program = std::move(prog);
  run.last_error.clear();
  set_trouble(run.disk_path, "");

  run.has_image_inputs = false;
  run.reads_behind = false;
  run.reads_backdrop = false;
  run.has_end_image = false;
  run.has_persistent = false;
  run.has_audio = false;
  for (const auto& inp : run.prep.inputs) {
    if (inp.type == "image") {
      run.has_image_inputs = true;
      if (inp.name == "backdrop") run.reads_behind = run.reads_backdrop = true;
      if (inp.name == "endImage") run.reads_behind = run.has_end_image = true;
    } else if (inp.type == "audio" || inp.type == "audioFFT") {
      run.has_audio = true;
    }
  }
  if (run.prep.is_shadertoy &&
      run.prep.source.find("iChannel0") != std::string::npos) {
    run.has_image_inputs = true;
  }

  run.pass_slots.clear();
  for (const auto& p : run.prep.passes) {
    AnglePassSlot ps;
    ps.target = p.target;
    ps.width_expr = p.width_expr;
    ps.height_expr = p.height_expr;
    ps.persistent = p.persistent;
    ps.float_target = p.float_target;
    if (p.persistent) run.has_persistent = true;
    run.pass_slots.push_back(std::move(ps));
  }
  run.loaded = true;
  return true;
}

// Evaluates official ISF 2.0 PASSES WIDTH/HEIGHT expressions via shared
// `eval_math_expr` ($WIDTH, $HEIGHT, arithmetic, floor/ceil/max/min).
uint32_t eval_isf_dim(const std::string& expr, uint32_t fallback, uint32_t w,
                      uint32_t h) {
  if (expr.empty()) return fallback;
  double v = 0.0;
  const bool ok = eval_math_expr(
      expr.c_str(), v, [w, h](const std::string& name, double& out) {
        if (name == "$WIDTH") {
          out = (double)w;
        } else if (name == "$HEIGHT") {
          out = (double)h;
        } else {
          out = 1.0;
        }
        return true;
      });
  if (!ok || !std::isfinite(v) || v < 1.0) return fallback;
  return (uint32_t)std::clamp<long long>(std::llround(v), 1, 8192);
}

}  // namespace

std::shared_ptr<AnglePluginRun> angle_plugin_open(Stage& s,
                                                  const std::string& entry) {
  auto run = std::make_shared<AnglePluginRun>();
  run->entry = entry;
  run->id = fx_entry_id(entry);
  run->file = fx_entry_path(entry);
  run->disk_path = fx_source(run->file);

  std::error_code ec;
  auto vs = std::filesystem::path(run->disk_path).replace_extension(".vs");
  if (std::filesystem::is_regular_file(vs, ec)) run->vs_path = vs.string();
  const int gen = files_changed().load(std::memory_order_acquire);
  run->fs_stamp = std::filesystem::last_write_time(run->disk_path, ec);
  if (!run->vs_path.empty())
    run->vs_stamp = std::filesystem::last_write_time(run->vs_path, ec);
  {
    std::lock_guard<std::mutex> lock(g_angle_stamp_mu);
    g_angle_stamps[run->disk_path] = {gen, run->fs_stamp, run->vs_stamp};
  }

  if (AngleHost* angle = s.ensure_angle()) compile_run(*angle, *run);
  return run;
}

void angle_plugin_refresh(Stage& s, AnglePluginRun& run) {
  const int gen = files_changed().load(std::memory_order_acquire);
  std::filesystem::file_time_type fs_now{};
  std::filesystem::file_time_type vs_now{};
  bool have_stamps = false;
  {
    std::lock_guard<std::mutex> lock(g_angle_stamp_mu);
    if (auto it = g_angle_stamps.find(run.disk_path);
        it != g_angle_stamps.end() && it->second.seen == gen) {
      if (run.loaded && it->second.fs_stamp == run.fs_stamp &&
          it->second.vs_stamp == run.vs_stamp) {
        return;
      }
      fs_now = it->second.fs_stamp;
      vs_now = it->second.vs_stamp;
      have_stamps = true;
    }
  }
  if (!have_stamps) {
    std::error_code ec;
    fs_now = std::filesystem::last_write_time(run.disk_path, ec);
    vs_now = run.vs_path.empty()
                 ? std::filesystem::file_time_type{}
                 : std::filesystem::last_write_time(run.vs_path, ec);
    std::lock_guard<std::mutex> lock(g_angle_stamp_mu);
    g_angle_stamps[run.disk_path] = {gen, fs_now, vs_now};
  }
  if (run.loaded && fs_now == run.fs_stamp && vs_now == run.vs_stamp) return;
  run.fs_stamp = fs_now;
  run.vs_stamp = vs_now;
  if (AngleHost* angle = s.ensure_angle()) compile_run(*angle, run);
}

void angle_plugin_draw(const FxProcessContext& ctx, AnglePluginRun& run) {
  Stage& s = ctx.stage;
  if (!run.program || !ctx.outputShared || !ctx.width || !ctx.height) {
    if (ctx.inputShared && ctx.outputShared)
      screen_copy_shared(s, *ctx.inputShared, *ctx.outputShared);
    return;
  }
  AngleHost* angle = s.ensure_angle();
  if (!angle) return;

  const uint32_t w = ctx.width, h = ctx.height;
  const std::string nkey = run.numbers_key();

  // If the upstream SharedImage arrived TopLeft (e.g. after a Dawn WGSL step),
  // orient it BottomLeft once via DawnPass vertex UV; after ToSrgb it is already
  // BottomLeft so zero extra passes run in the common case.
  PooledLayerSlot* oriented_in = nullptr;
  SharedImage* primary_in = ctx.inputShared;
  if (primary_in && primary_in->origin() == SharedImageOrigin::TopLeft &&
      run.has_image_inputs) {
    oriented_in = screen_pool_acquire_wgpu_slot(
        s, w, h, primary_in->format() == SharedImageFormat::RGBA16F);
    if (oriented_in && oriented_in->shared &&
        screen_copy_shared(s, *primary_in, *oriented_in->shared,
                           SharedImageOrigin::BottomLeft)) {
      primary_in = oriented_in->shared.get();
    }
  }

  std::vector<PooledLayerSlot*> temp_slots;
  std::vector<AngleSamplerBinding> base_bindings;
  if (run.prep.is_isf) {
    for (const auto& inp : run.prep.inputs) {
      if (inp.type != "image") continue;
      SharedImage* img = primary_in;
      if (inp.name != "inputImage" && inp.name != "startImage") {
        WGPUTexture wtex = ctx.textures ? ctx.textures(nkey, inp.name) : nullptr;
        if (!wtex && (inp.name == "endImage" || inp.name == "backdrop"))
          wtex = ctx.stack.backdropSrgbWgpu
                     ? ctx.stack.backdropSrgbWgpu
                     : screen_clear_wgpu(s, ctx.stack);
        if (wtex) {
          if (SharedImage* found = screen_pool_find_shared(s, wtex)) {
            if (found->origin() == SharedImageOrigin::BottomLeft) {
              img = found;
            } else if (PooledLayerSlot* slot = screen_pool_acquire_wgpu_slot(
                           s, w, h,
                           found->format() == SharedImageFormat::RGBA16F)) {
              temp_slots.push_back(slot);
              if (slot->shared &&
                  screen_copy_shared(s, *found, *slot->shared,
                                     SharedImageOrigin::BottomLeft))
                img = slot->shared.get();
            }
          } else if (PooledLayerSlot* slot =
                         screen_pool_acquire_wgpu_slot(s, w, h, false)) {
            temp_slots.push_back(slot);
            if (slot->shared) {
              if (WGPUTexture dstTex = slot->shared->begin_dawn(true)) {
                if (screen_place_texture(s, wtex, dstTex, 0.f, 0.f, (float)w,
                                         (float)h, true, /*flipY=*/true)) {
                  slot->shared->set_origin(SharedImageOrigin::BottomLeft);
                  slot->shared->set_cleared(true);
                  img = slot->shared.get();
                }
                slot->shared->end_dawn();
              }
            }
          }
        }
      }
      if (img) base_bindings.push_back({inp.name, img, nullptr, nullptr});
    }
  } else if (run.prep.is_shadertoy && primary_in) {
    base_bindings.push_back({"iChannel0", primary_in, nullptr, nullptr});
  }

  if (run.has_audio) {
    for (const auto& inp : run.prep.inputs) {
      if (inp.type != "audio" && inp.type != "audioFFT") continue;
      const int bins = std::clamp(
          (int)std::round(inp.max_val[0] > 1.0 ? inp.max_val[0] : 256.0), 16,
          1024);
      std::vector<float> samples =
          ctx.stack.sounds
              ? ctx.stack.sounds(run.file, inp.name, inp.type == "audioFFT",
                                 bins)
              : std::vector<float>((size_t)bins, 0.f);
      if (samples.empty()) samples.assign((size_t)bins, 0.f);
      std::vector<uint8_t> rgba(samples.size() * 4u, 255);
      for (size_t i = 0; i < samples.size(); ++i) {
        const uint8_t c = (uint8_t)std::lround(std::clamp(samples[i], 0.f, 1.f) *
                                               255.f);
        rgba[i * 4] = rgba[i * 4 + 1] = rgba[i * 4 + 2] = c;
      }
      auto& atex = run.audio_textures[inp.name];
      if (!atex) atex = angle->create_texture();
      if (atex && atex->upload_rgba8((uint32_t)samples.size(), 1, rgba.data()))
        base_bindings.push_back({inp.name, nullptr, nullptr, atex.get()});
    }
  }

  const double now = s.now;
  const double fps = screen_rate(s);
  const float dt = (float)(1.0 / fps);
  const int frame_idx = (int)std::llround(now * fps);
  const double duration =
      ctx.numbers ? ctx.numbers(nkey, "clip_length", 1.0) : 1.0;
  const std::time_t tt = std::time(nullptr);
  std::tm lt{};
  localtime_r(&tt, &lt);
  const float sod = (float)(lt.tm_hour * 3600 + lt.tm_min * 60 + lt.tm_sec);

  std::vector<AngleUniformValue> uniforms;
  uniforms.push_back(u_v2("RENDERSIZE", (float)w, (float)h));
  uniforms.push_back(u_f("TIME", (float)now));
  uniforms.push_back(u_f("TIMEDELTA", dt));
  uniforms.push_back(u_i("FRAMEINDEX", frame_idx));
  uniforms.push_back(u_v4("DATE", (float)(lt.tm_year + 1900),
                          (float)(lt.tm_mon + 1), (float)lt.tm_mday, sod));
  uniforms.push_back(u_f("DURATION", (float)duration));
  if (run.prep.is_shadertoy) {
    uniforms.push_back(u_v3("iResolution", (float)w, (float)h, 1.f));
    uniforms.push_back(u_f("iTime", (float)now));
    uniforms.push_back(u_f("iTimeDelta", dt));
    uniforms.push_back(u_f("iFrameRate", (float)fps));
    uniforms.push_back(u_i("iFrame", frame_idx));
    uniforms.push_back(u_v4("iDate", (float)(lt.tm_year + 1900),
                            (float)(lt.tm_mon + 1), (float)lt.tm_mday, sod));
    uniforms.push_back(u_v4("iMouse", 0.f, 0.f, 0.f, 0.f));
    uniforms.push_back(u_f("iSampleRate", 44100.f));
  } else if (!run.prep.is_isf) {
    // Raw GLSL ES 1.00 / 3.00 (GLSL Sandbox, Book of Shaders, Bonzomatic, twigl):
    // bind standard host uniforms via glGetUniformLocation without modifying source.
    uniforms.push_back(u_f("time", (float)now));
    uniforms.push_back(u_f("u_time", (float)now));
    uniforms.push_back(u_f("fGlobalTime", (float)now));
    uniforms.push_back(u_f("t", (float)now));
    uniforms.push_back(u_v2("resolution", (float)w, (float)h));
    uniforms.push_back(u_v2("u_resolution", (float)w, (float)h));
    uniforms.push_back(u_v2("v2Resolution", (float)w, (float)h));
    uniforms.push_back(u_v2("r", (float)w, (float)h));
    uniforms.push_back(u_v2("mouse", 0.5f, 0.5f));
    uniforms.push_back(u_v2("u_mouse", 0.f, 0.f));
    uniforms.push_back(u_v2("m", 0.5f, 0.5f));
  }

  const auto read_num = [&](const std::string& name, double def) {
    return ctx.numbers ? ctx.numbers(nkey, name, def) : def;
  };
  for (const auto& inp : run.prep.inputs) {
    if (inp.type == "image" || inp.type == "audio" || inp.type == "audioFFT")
      continue;
    if (inp.type == "bool" || inp.type == "event") {
      uniforms.push_back(
          u_i(inp.name, read_num(inp.name, inp.def_val[0]) > 0.5 ? 1 : 0));
    } else if (inp.type == "long" || inp.type == "int") {
      uniforms.push_back(
          u_i(inp.name, (int)std::llround(read_num(inp.name, inp.def_val[0]))));
    } else if (inp.type == "point2D") {
      uniforms.push_back(u_v2(inp.name,
                              (float)read_num(inp.name + ".x", inp.def_val[0]),
                              (float)read_num(inp.name + ".y", inp.def_val[1])));
    } else if (inp.type == "color") {
      uniforms.push_back(u_v4(inp.name,
                              (float)read_num(inp.name + ".r", inp.def_val[0]),
                              (float)read_num(inp.name + ".g", inp.def_val[1]),
                              (float)read_num(inp.name + ".b", inp.def_val[2]),
                              (float)read_num(inp.name + ".a", inp.def_val[3])));
    } else {
      uniforms.push_back(
          u_f(inp.name, (float)read_num(inp.name, inp.def_val[0])));
    }
  }

  const bool same_time = run.has_persistent && run.last_time >= 0.0 &&
                         std::fabs(now - run.last_time) < 1e-6;
  const bool seek_reset = run.has_persistent && run.last_time >= 0.0 &&
                          (now < run.last_time - 1e-4 ||
                           now - run.last_time > 0.25);
  run.last_time = now;
  for (auto& ps : run.pass_slots) {
    if (ps.target.empty()) continue;
    const uint32_t pw = eval_isf_dim(ps.width_expr, w, w, h);
    const uint32_t ph = eval_isf_dim(ps.height_expr, h, w, h);
    const int nbuf = ps.persistent ? 2 : 1;
    bool pass_reset = seek_reset;
    for (int k = 0; k < nbuf; ++k) {
      if (!ps.buf[k] || ps.buf[k]->width() != pw || ps.buf[k]->height() != ph) {
        ps.buf[k] = angle->create_render_target(pw, ph, ps.float_target);
        pass_reset = true;
      } else if (seek_reset) {
        ps.buf[k]->clear();
      }
    }
    // Re-evaluate persistent pass from the prior frame's buffer on same-time redraws.
    if (ps.persistent && same_time && !pass_reset)
      ps.read_idx = 1 - ps.read_idx;
  }

  const size_t n_passes = std::max<size_t>(1, run.pass_slots.size());
  const size_t pass_slot_idx = uniforms.size();
  uniforms.push_back(u_i("PASSINDEX", 0));

  for (size_t pi = 0; pi < n_passes; ++pi) {
    uniforms[pass_slot_idx].i = (int)pi;
    const bool is_last = (pi + 1 == n_passes);
    std::vector<AngleSamplerBinding> bindings = base_bindings;
    for (size_t pj = 0; pj < run.pass_slots.size(); ++pj) {
      const auto& ps = run.pass_slots[pj];
      if (ps.target.empty() || (!ps.persistent && pj == pi)) continue;
      AngleRenderTarget* rt =
          ps.persistent ? ps.buf[ps.read_idx].get() : ps.buf[0].get();
      if (rt) bindings.push_back({ps.target, nullptr, rt, nullptr});
    }

    if (is_last &&
        (run.pass_slots.empty() || run.pass_slots[pi].target.empty() ||
         !run.pass_slots[pi].persistent)) {
      uniforms[0].f[0] = (float)w;
      uniforms[0].f[1] = (float)h;
      angle->draw_pass(*run.program, ctx.outputShared, nullptr, uniforms,
                       bindings);
    } else {
      auto& ps = run.pass_slots[pi];
      const int write_idx = ps.persistent ? (1 - ps.read_idx) : 0;
      AngleRenderTarget* dst = ps.buf[write_idx].get();
      if (dst) {
        uniforms[0].f[0] = (float)dst->width();
        uniforms[0].f[1] = (float)dst->height();
        angle->draw_pass(*run.program, nullptr, dst, uniforms, bindings);
        if (ps.persistent) ps.read_idx = write_idx;
        if (is_last) {
          if (const AngleProgram* cp = angle->passthrough_program())
            angle->draw_pass(*cp, ctx.outputShared, nullptr, {},
                             {{"src", nullptr, dst, nullptr}});
        }
      }
    }
  }

  for (PooledLayerSlot* slot : temp_slots) screen_pool_release_layer(s, slot);
  if (oriented_in) screen_pool_release_layer(s, oriented_in);
}

std::vector<ScriptParameter> angle_plugin_parameters(const std::string& path) {
  std::vector<ScriptParameter> out;
  const std::string raw = read_text(fx_source(path));
  AnglePreparedGlsl prep;
  if (raw.empty() || !angle_prepare_glsl(raw, prep) || !prep.is_isf) return out;
  for (const auto& inp : prep.inputs) {
    if (inp.name.empty()) continue;
    std::string label = inp.label.empty() ? inp.name : inp.label;
    std::replace(label.begin(), label.end(), ',', ' ');
    if (inp.type == "image") {
      if (inp.name == "inputImage" || inp.name == "startImage") continue;
      out.push_back({inp.name, label, "picture"});
    } else if (inp.type == "audio" || inp.type == "audioFFT") {
      ScriptParameter p{inp.name, label, "sound"};
      const int bins = std::clamp(
          (int)std::round(inp.max_val[0] > 1.0 ? inp.max_val[0] : 256.0), 16,
          1024);
      p.words = (inp.type == "audio" ? "wave " : "fft ") + std::to_string(bins);
      out.push_back(std::move(p));
    } else if (inp.type == "bool" || inp.type == "event") {
      out.push_back({inp.name, label, "check", 0, 1,
                     inp.def_val[0] > 0.5 ? 1.0 : 0.0, 1.0});
    } else if (inp.type == "float" || inp.type == "long" || inp.type == "int") {
      out.push_back({inp.name, label, "track", inp.min_val[0], inp.max_val[0],
                     inp.def_val[0], inp.type == "float" ? 0.001 : 1.0});
    } else if (inp.type == "point2D" || inp.type == "color") {
      const int n = (inp.type == "point2D") ? 2 : 4;
      const char* comp = (inp.type == "point2D") ? "xy" : "rgba";
      for (int i = 0; i < n; ++i) {
        out.push_back({inp.name + "." + comp[i], label + " " + comp[i], "track",
                       inp.min_val[i], inp.max_val[i], inp.def_val[i], 0.001});
      }
    }
  }
  return out;
}

std::string angle_plugin_trouble(const std::string& path) {
  std::lock_guard<std::mutex> lock(g_angle_trouble_mu);
  auto it = g_angle_trouble.find(fx_source(path));
  return it != g_angle_trouble.end() ? it->second : "";
}

}  // namespace motolii
