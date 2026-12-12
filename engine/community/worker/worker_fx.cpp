// External expression worker host: loads runners.json from shelves/runners/,
// runs persistent subprocesses with mmap RGBA(+Depth) buffers, and exposes
// parameters directly as Motolii ScriptParameters.
#include "community/worker/worker_fx.h"

#include <backend/PixelBufferDescriptor.h>
#include <filament/Camera.h>
#include <filament/Engine.h>
#include <filament/RenderTarget.h>
#include <filament/Renderer.h>
#include <filament/Texture.h>
#include <math/half.h>
#include <math/mat4.h>

#include <algorithm>
#include <atomic>
#include <cctype>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <mutex>
#include <set>
#include <sstream>
#include <system_error>
#ifdef __APPLE__
#include <climits>
#include <unistd.h>
#endif

#include "base/file_read.h"
#include "base/json.h"
#include "base/pixel_alpha.h"
#include "base/runtime_errors.h"
#include "base/text_util.h"
#include "community/isf/isf.h"
#include "shelf/shelf_folders.h"
#include "stage/effects/screen_pool.h"
#include "stage/render/render_layers.h"

namespace motolii {

using filament::RenderTarget;
using filament::Texture;
namespace backend = filament::backend;

namespace {

constexpr int kStartTimeoutMs = 15000;
constexpr int kRenderTimeoutMs = 5000;

int worker_render_timeout_ms(bool exporting, const std::string& spec_id = "") {
  if (const char* env = std::getenv("MOTOLII_WORKER_TIMEOUT_MS"); env && *env) {
    char* end = nullptr;
    const long v = std::strtol(env, &end, 10);
    if (end != env && v >= 0) return v == 0 ? 3600000 : (int)v;
  }
  if (spec_id == "blender") return exporting ? 120000 : 30000;
  return exporting ? 60000 : kRenderTimeoutMs;
}

std::mutex& runtime_override_mu() {
  static std::mutex mu;
  return mu;
}

std::map<std::string, std::string>& runtime_overrides() {
  static std::map<std::string, std::string> m;
  return m;
}

std::string worker_source_path(const std::string& entry) {
  return fx_source(fx_entry_path(entry));
}

long long file_mtime_ns(const std::string& path) {
  std::error_code ec;
  const auto st = std::filesystem::last_write_time(path, ec);
  return ec ? -1ll : (long long)st.time_since_epoch().count();
}

const std::vector<WorkerSpec>& load_runners() {
  static std::mutex mu;
  static int seen = -1;
  static std::vector<WorkerSpec> specs;
  std::lock_guard<std::mutex> hold(mu);
  if (!doc_folder_moved(seen)) return specs;
  specs.clear();

  std::map<std::string, WorkerSpec> by_id;
  // Load runners.json strictly from Motolii's own bundled shelves/runners/
  // (never user-writable folders) so untrusted projects cannot hijack commands.
  const auto folders = doc_folders("runners");
  if (!folders.empty()) {
    const auto& folder = folders.front();
    const auto cfg = folder / "runners.json";
    std::error_code ec;
    if (std::filesystem::is_regular_file(cfg, ec)) {
      const std::string text = read_text(cfg);
      rapidjson::Document d;
      if (!d.Parse(text.c_str()).HasParseError() && d.IsObject() &&
          d.HasMember("runners") && d["runners"].IsArray()) {
        for (const auto& item : d["runners"].GetArray()) {
          if (!item.IsObject()) continue;
          WorkerSpec sp;
          if (item.HasMember("id") && item["id"].IsString())
            sp.id = item["id"].GetString();
          if (item.HasMember("script") && item["script"].IsString()) {
            std::filesystem::path p(item["script"].GetString());
            if (p.is_relative()) p = folder / p;
            sp.script = p.generic_string();
          }
          if (item.HasMember("env") && item["env"].IsString())
            sp.env_var = item["env"].GetString();
          if (item.HasMember("extensions") && item["extensions"].IsArray()) {
            for (const auto& e : item["extensions"].GetArray())
              if (e.IsString()) sp.extensions.push_back(ascii_lower(e.GetString()));
          }
          if (item.HasMember("commands") && item["commands"].IsArray()) {
            for (const auto& c : item["commands"].GetArray())
              if (c.IsString()) sp.commands.push_back(c.GetString());
          }
          if (item.HasMember("args") && item["args"].IsArray()) {
            for (const auto& a : item["args"].GetArray())
              if (a.IsString()) sp.args.push_back(a.GetString());
          }
          if (item.HasMember("multiplex") && item["multiplex"].IsBool())
            sp.multiplex = item["multiplex"].GetBool();
          if (!sp.id.empty() && (!sp.script.empty() || !sp.commands.empty()) &&
              !sp.extensions.empty())
            by_id[sp.id] = std::move(sp);
        }
      }
    }
  }
  for (auto& [_, sp] : by_id) specs.push_back(std::move(sp));
  return specs;
}

bool find_spec_for(const std::string& file, WorkerSpec& out) {
  const std::string path = worker_source_path(file);
  const std::string lower = ascii_lower(path);
  const auto& specs = load_runners();
  for (const auto& sp : specs) {
    for (const auto& ext : sp.extensions) {
      if (lower.size() > ext.size() &&
          lower.compare(lower.size() - ext.size(), ext.size(), ext) == 0) {
        out = sp;
        return true;
      }
    }
  }
  return false;
}

bool is_executable_file(const std::filesystem::path& p) {
  std::error_code ec;
  return std::filesystem::is_regular_file(p, ec);
}

std::string find_in_path(const std::string& cmd) {
  if (cmd.find('/') != std::string::npos || cmd.find('\\') != std::string::npos)
    return is_executable_file(cmd) ? cmd : "";
  std::vector<std::string> dirs;
  // Prefer binaries bundled in Motolii's own engine/out directory first.
  if (const auto out_dir = doc_engine("out"); !out_dir.empty())
    dirs.push_back(out_dir.generic_string());
  if (const char* env_path = std::getenv("PATH"); env_path && *env_path) {
#ifdef _WIN32
    const char sep = ';';
#else
    const char sep = ':';
#endif
    std::stringstream ss(env_path);
    std::string dir;
    while (std::getline(ss, dir, sep))
      if (!dir.empty()) dirs.push_back(dir);
  }
#ifndef _WIN32
  dirs.push_back("/opt/homebrew/bin");
  dirs.push_back("/usr/local/bin");
  dirs.push_back("/usr/bin");
#endif
  for (const auto& d : dirs) {
    std::filesystem::path candidate = std::filesystem::path(d) / cmd;
    if (is_executable_file(candidate)) return candidate.generic_string();
#ifdef _WIN32
    if (candidate.extension().empty()) {
      candidate.replace_extension(".exe");
      if (is_executable_file(candidate)) return candidate.generic_string();
    }
#endif
  }
  return "";
}

std::string resolve_runtime_exe(const WorkerSpec& spec) {
  auto resolve_mac_python_shim = [&](const std::string& p) -> std::string {
#ifdef __APPLE__
    // /usr/bin/python3 is an xcrun shim that tries to spawn xcodebuild and
    // write an xcrun_db cache; invoke the real framework python3 directly so
    // it runs cleanly under Seatbelt with process-fork denied.
    if (spec.id == "python" && p == "/usr/bin/python3") {
      for (const char* real : {
               "/Library/Developer/CommandLineTools/usr/bin/python3",
               "/Applications/Xcode.app/Contents/Developer/usr/bin/python3",
           }) {
        if (is_executable_file(real)) return real;
      }
    }
#endif
    return p;
  };
  // 1. User override from Settings > Workers.
  {
    std::lock_guard<std::mutex> lk(runtime_override_mu());
    if (const auto it = runtime_overrides().find(spec.id);
        it != runtime_overrides().end() && !it->second.empty()) {
      const std::string found = find_in_path(it->second);
      if (!found.empty()) return resolve_mac_python_shim(found);
    }
  }
  // 2. Explicit environment override (e.g. MOTOLII_PYTHON / MOTOLII_NODE / MOTOLII_BLENDER).
  if (!spec.env_var.empty()) {
    if (const char* env = std::getenv(spec.env_var.c_str()); env && *env) {
      const std::string found = find_in_path(env);
      if (!found.empty()) return resolve_mac_python_shim(found);
    }
  }
  // 2. Configured command list on PATH (never auto-exec untrusted .venv).
  for (const auto& cmd : spec.commands) {
    const std::string found = find_in_path(cmd);
    if (!found.empty()) return resolve_mac_python_shim(found);
  }
  return "";
}

void push_unique_paths(std::vector<std::string>& out,
                       const std::filesystem::path& p) {
  if (p.empty()) return;
  auto add = [&](const std::string& s) {
    if (!s.empty() && std::find(out.begin(), out.end(), s) == out.end())
      out.push_back(s);
  };
  add(p.generic_string());
  std::error_code ec;
  const auto canon = std::filesystem::weakly_canonical(p, ec);
  if (!ec && !canon.empty()) add(canon.generic_string());
}

bool build_launch(const WorkerSpec& spec, const std::string& script_path,
                  const std::string& shm_dir, std::vector<std::string>& argv,
                  WorkerLaunchPolicy& policy) {
  argv.clear();
  policy = WorkerLaunchPolicy{};
  const std::string exe = resolve_runtime_exe(spec);
  if (exe.empty()) return false;

  const auto runners_dir = std::filesystem::path(spec.script).parent_path();
  const auto script_dir = std::filesystem::path(script_path).parent_path();

  policy.sandbox = true;
  policy.allow_network = false;
  policy.cwd = runners_dir.generic_string();
  push_unique_paths(policy.allow_read, runners_dir);
  push_unique_paths(policy.allow_read, script_dir);
  if (!shm_dir.empty()) push_unique_paths(policy.allow_write, shm_dir);

  argv.push_back(exe);
  for (const auto& a : spec.args) argv.push_back(a);

#ifdef __APPLE__
  if (spec.id == "python") {
    // macOS Python.framework launchers exec Resources/Python.app/Contents/MacOS/Python.
    std::error_code ec;
    const auto canon = std::filesystem::weakly_canonical(exe, ec);
    const std::string s = (!ec && !canon.empty()) ? canon.generic_string() : exe;
    const size_t pos = s.find(".framework");
    if (pos != std::string::npos) {
      push_unique_paths(policy.allow_exec, s.substr(0, pos + 10));
    }
  }
#endif

  if (spec.id == "dawn_webgpu") {
    const auto engine_out = doc_engine("out");
    const auto three_dir = doc_engine("third_party/js/three");
    const auto angle_dir = doc_engine("third_party/angle");
    push_unique_paths(policy.allow_read, engine_out);
    push_unique_paths(policy.allow_read, three_dir);
    push_unique_paths(policy.allow_read, angle_dir);
    push_unique_paths(policy.allow_dylib, engine_out);
    push_unique_paths(policy.allow_dylib, angle_dir);
#ifdef __APPLE__
    // In standalone .app bundles, angle.node links relocated libEGL/libGLESv2 in Contents/Frameworks.
    if (!engine_out.empty()) {
      std::error_code fw_ec;
      const auto canon_out = std::filesystem::weakly_canonical(engine_out, fw_ec);
      const auto engine_dir = canon_out.parent_path();
      const auto res_dir = engine_dir.parent_path();
      const auto contents_dir = res_dir.parent_path();
      const auto app_dir = contents_dir.parent_path();
      if (!fw_ec && canon_out.filename() == "out" &&
          engine_dir.filename() == "engine" &&
          res_dir.filename() == "Resources" &&
          contents_dir.filename() == "Contents" &&
          app_dir.extension() == ".app") {
        const auto expected_fw = contents_dir / "Frameworks";
        const auto bundle_fw =
            std::filesystem::weakly_canonical(expected_fw, fw_ec);
        if (!fw_ec && bundle_fw == expected_fw &&
            std::filesystem::is_directory(bundle_fw, fw_ec)) {
          push_unique_paths(policy.allow_read, bundle_fw);
          push_unique_paths(policy.allow_dylib, bundle_fw);
        }
      }
    }
#endif
    policy.env["MOTOLII_THREE_DIR"] = three_dir.generic_string();
    policy.env["MOTOLII_DAWN_NODE"] = (engine_out / "dawn.node").generic_string();
    policy.env["MOTOLII_ANGLE_NODE"] = (engine_out / "angle.node").generic_string();
    for (const auto& r : policy.allow_read)
      argv.push_back("--allow-fs-read=" + r);
    for (const auto& w : policy.allow_write) {
      argv.push_back("--allow-fs-read=" + w);
      argv.push_back("--allow-fs-write=" + w);
    }
  }

  if (spec.id == "blender") {
    // Allow Blender to read its own application bundle and map its embedded
    // Python / Cycles / OpenColorIO / Metal dylibs under Seatbelt while keeping
    // writes strictly confined to shm_dir.
    std::error_code ec;
    const auto canon = std::filesystem::weakly_canonical(exe, ec);
    const std::filesystem::path exePath =
        (!ec && !canon.empty()) ? canon : std::filesystem::path(exe);
    std::filesystem::path bundleRoot = exePath.parent_path();
#ifdef __APPLE__
    for (std::filesystem::path p = exePath; !p.empty() && p != p.parent_path();
         p = p.parent_path()) {
      if (p.extension() == ".app") {
        bundleRoot = p;
        break;
      }
    }
#endif
    push_unique_paths(policy.allow_read, bundleRoot);
    push_unique_paths(policy.allow_dylib, bundleRoot);
#ifdef __APPLE__
    // Metal's shader compiler (MTLCompilerService) requires sandbox extensions
    // for Blender's bundle and its non-executable DARWIN_USER_CACHE_DIR subdir.
    push_unique_paths(policy.allow_issue_ext, bundleRoot);
    char cache_buf[PATH_MAX];
    const size_t n = ::confstr(_CS_DARWIN_USER_CACHE_DIR, cache_buf, sizeof(cache_buf));
    if (n > 0 && n < sizeof(cache_buf)) {
      const auto metal_cache =
          std::filesystem::path(cache_buf) / "org.blenderfoundation.blender";
      std::filesystem::create_directories(metal_cache, ec);
      push_unique_paths(policy.allow_write, metal_cache);
      push_unique_paths(policy.allow_issue_ext, metal_cache);
    }
#endif
    if (!shm_dir.empty()) {
      const auto canon_shm = std::filesystem::weakly_canonical(shm_dir, ec);
      const std::string shm =
          (!ec && !canon_shm.empty()) ? canon_shm.generic_string() : shm_dir;
      policy.env["HOME"] = shm;
      policy.env["TMPDIR"] = shm;
      policy.env["BLENDER_USER_CONFIG"] = shm;
      policy.env["BLENDER_USER_CACHE"] = shm;
    }
  }

  if (!spec.script.empty()) argv.push_back(spec.script);
  if (spec.id == "blender") argv.push_back("--");
  argv.push_back(script_path);
  return true;
}

WorkerDescribe parse_describe_json(const std::string& json_line,
                                   const std::string& fallback_title) {
  WorkerDescribe desc;
  rapidjson::Document d;
  if (d.Parse(json_line.c_str()).HasParseError() || !d.IsObject()) {
    desc.error = "invalid describe JSON";
    return desc;
  }
  if (!d.HasMember("ok") || !d["ok"].IsBool() || !d["ok"].GetBool()) {
    desc.error = (d.HasMember("error") && d["error"].IsString())
                     ? d["error"].GetString()
                     : "describe failed";
    return desc;
  }
  desc.ok = true;
  desc.title = (d.HasMember("title") && d["title"].IsString() &&
                std::strlen(d["title"].GetString()) > 0)
                   ? d["title"].GetString()
                   : fallback_title;
  if (d.HasMember("needsInput") && d["needsInput"].IsBool())
    desc.needs_input = d["needsInput"].GetBool();
  if (d.HasMember("needsDepth") && d["needsDepth"].IsBool())
    desc.needs_depth = d["needsDepth"].GetBool();
  if (d.HasMember("outputsDepth") && d["outputsDepth"].IsBool())
    desc.outputs_depth = d["outputsDepth"].GetBool();
  if (d.HasMember("needsCamera") && d["needsCamera"].IsBool())
    desc.needs_camera = d["needsCamera"].GetBool();
  if (d.HasMember("needsMesh") && d["needsMesh"].IsBool())
    desc.needs_mesh = d["needsMesh"].GetBool();
  if (d.HasMember("needsAudio") && d["needsAudio"].IsBool())
    desc.needs_audio = d["needsAudio"].GetBool();
  if (d.HasMember("needsScene") && d["needsScene"].IsBool())
    desc.needs_scene = d["needsScene"].GetBool();
  if (d.HasMember("needsFeedback") && d["needsFeedback"].IsBool())
    desc.needs_feedback = d["needsFeedback"].GetBool();
  if (d.HasMember("feedbackWindow") && d["feedbackWindow"].IsNumber())
    desc.feedback_window = std::max(0, (int)std::llround(d["feedbackWindow"].GetDouble()));
  if (d.HasMember("supportsAnalyze") && d["supportsAnalyze"].IsBool())
    desc.supports_analyze = d["supportsAnalyze"].GetBool();
  if (d.HasMember("supportsGpuSurface") && d["supportsGpuSurface"].IsBool())
    desc.supports_gpu_surface = d["supportsGpuSurface"].GetBool();

  if (d.HasMember("params") && d["params"].IsArray()) {
    for (const auto& item : d["params"].GetArray()) {
      if (!item.IsObject()) continue;
      if (!item.HasMember("name") || !item["name"].IsString()) continue;
      ScriptParameter p;
      p.kind = (item.HasMember("kind") && item["kind"].IsString())
                   ? item["kind"].GetString()
                   : "track";
      p.name = item["name"].GetString();
      p.label = (item.HasMember("label") && item["label"].IsString())
                    ? item["label"].GetString()
                    : p.name;
      if (p.kind == "track" || p.kind == "number") {
        p.kind = "track";
        p.low = (item.HasMember("min") && item["min"].IsNumber())
                    ? item["min"].GetDouble()
                    : 0.0;
        p.high = (item.HasMember("max") && item["max"].IsNumber())
                     ? item["max"].GetDouble()
                     : 1.0;
        p.usual = (item.HasMember("default") && item["default"].IsNumber())
                      ? item["default"].GetDouble()
                      : p.low;
        p.step = (item.HasMember("step") && item["step"].IsNumber())
                     ? item["step"].GetDouble()
                     : 0.0;
      } else if (p.kind == "check" || p.kind == "bool") {
        p.kind = "check";
        p.low = 0.0;
        p.high = 1.0;
        if (item.HasMember("default") && item["default"].IsBool())
          p.usual = item["default"].GetBool() ? 1.0 : 0.0;
        else if (item.HasMember("default") && item["default"].IsNumber())
          p.usual = item["default"].GetDouble() != 0.0 ? 1.0 : 0.0;
        else
          p.usual = 0.0;
      } else if (p.kind == "color") {
        // Expose RGB channels as three 0..255 tracks matching AviUtl/ISF style.
        std::string hex =
            (item.HasMember("default") && item["default"].IsString())
                ? item["default"].GetString()
                : "ffffff";
        if (!hex.empty() && hex[0] == '#') hex.erase(0, 1);
        unsigned rgb = 0xffffffu;
        if (hex.size() == 6) {
          char* end = nullptr;
          rgb = (unsigned)std::strtoul(hex.c_str(), &end, 16);
        }
        const int ch[3] = {(int)((rgb >> 16) & 255), (int)((rgb >> 8) & 255),
                           (int)(rgb & 255)};
        const char* suffix[3] = {"_r", "_g", "_b"};
        const char* clabel[3] = {" R", " G", " B"};
        for (int i = 0; i < 3; ++i) {
          ScriptParameter c;
          c.kind = "track";
          c.name = p.name + suffix[i];
          c.label = p.label + clabel[i];
          c.low = 0.0;
          c.high = 255.0;
          c.usual = (double)ch[i];
          c.step = 1.0;
          desc.params.push_back(std::move(c));
        }
        continue;
      } else if (p.kind == "select") {
        std::string words;
        int count = 0;
        if (item.HasMember("choices") && item["choices"].IsArray()) {
          for (const auto& ch : item["choices"].GetArray()) {
            if (!ch.IsString()) continue;
            std::string tok = ch.GetString();
            for (char& c : tok) {
              if (std::isspace((unsigned char)c)) c = '_';
            }
            if (tok.empty()) continue;
            if (!words.empty()) words.push_back(' ');
            words += tok;
            ++count;
          }
        }
        p.low = 0.0;
        p.high = (double)std::max(0, count - 1);
        p.usual = (item.HasMember("default") && item["default"].IsNumber())
                      ? item["default"].GetDouble()
                      : 0.0;
        p.words = std::move(words);
      }
      desc.params.push_back(std::move(p));
    }
  }
  if (desc.outputs_depth) {
    const bool has_zmerge = std::any_of(
        desc.params.begin(), desc.params.end(),
        [](const ScriptParameter& p) { return p.name == "z_merge"; });
    if (!has_zmerge) {
      ScriptParameter zm;
      zm.kind = "check";
      zm.name = "z_merge";
      zm.label = "Z-Merge Depth";
      zm.low = 0.0;
      zm.high = 1.0;
      zm.usual = 1.0;
      desc.params.push_back(std::move(zm));
    }
  }
  return desc;
}

bool start_and_handshake(WorkerProc& proc, const WorkerSpec& spec,
                         const std::string& script_path,
                         const std::string& shm_dir, std::string& error) {
  std::vector<std::string> argv;
  WorkerLaunchPolicy policy;
  if (!build_launch(spec, script_path, shm_dir, argv, policy)) {
    error = "runtime not found for worker '" + spec.id + "'";
    return false;
  }
  if (!proc.start(argv, &policy)) {
    error = "failed to start worker '" + spec.id + "'";
    return false;
  }
  std::string banner;
  if (!proc.read_line(banner, kStartTimeoutMs)) {
    error = "worker '" + spec.id + "' did not send ready banner";
    proc.stop();
    return false;
  }
  rapidjson::Document d;
  if (d.Parse(banner.c_str()).HasParseError() || !d.IsObject() ||
      !d.HasMember("ok") || !d["ok"].IsBool() || !d["ok"].GetBool()) {
    error = "worker '" + spec.id + "' failed startup: " + banner;
    proc.stop();
    return false;
  }
  return true;
}

int64_t steady_now_ns() {
  return std::chrono::steady_clock::now().time_since_epoch().count();
}

// Per-(runner, canonical script directory) persistent sandboxed daemon so
// multiple layers in the same folder share one V8/Dawn device without weakening
// sandbox boundaries. All proc access is serialized by io_mu.
struct WorkerDaemon {
  std::string key;
  std::string shm_dir;
  WorkerProc proc;
  std::mutex io_mu;
  std::atomic<int> refs{0};
  std::atomic<int64_t> last_used_ns{steady_now_ns()};
  std::atomic<bool> cached_alive{false};
  std::atomic<int> cached_pid{-1};

  bool is_alive() const {
    return cached_alive.load(std::memory_order_acquire);
  }
  int pid() const { return cached_pid.load(std::memory_order_acquire); }
  void sync_proc_state_locked() {
    const bool a = proc.alive();
    cached_alive.store(a, std::memory_order_release);
    cached_pid.store(a ? proc.pid() : -1, std::memory_order_release);
  }
  void stop_locked() {
    proc.stop();
    cached_alive.store(false, std::memory_order_release);
    cached_pid.store(-1, std::memory_order_release);
  }

  ~WorkerDaemon() {
    proc.stop();
    worker_shm_remove_dir(shm_dir);
  }
};

std::string json_simple_op(const char* op, const std::string& instance_id,
                           const std::string& script_path = "") {
  rapidjson::StringBuffer sb;
  rapidjson::Writer<rapidjson::StringBuffer> wr(sb);
  wr.StartObject();
  wr.Key("op"), wr.String(op);
  if (!instance_id.empty()) wr.Key("instance"), wr.String(instance_id.c_str());
  if (!script_path.empty()) wr.Key("script"), wr.String(script_path.c_str());
  wr.EndObject();
  return sb.GetString();
}

std::string daemon_scope_key(const WorkerSpec& spec,
                             const std::string& script_path) {
  std::error_code ec;
  const auto dir = std::filesystem::path(script_path).parent_path();
  const auto canon = std::filesystem::weakly_canonical(dir, ec);
  return spec.id + "|" +
         ((!ec && !canon.empty()) ? canon.generic_string()
                                  : dir.generic_string());
}

struct WorkerDaemonPool {
  std::mutex mu;
  std::map<std::string, std::shared_ptr<WorkerDaemon>> daemons;

  ~WorkerDaemonPool() {
    std::map<std::string, std::shared_ptr<WorkerDaemon>> doomed;
    {
      std::lock_guard<std::mutex> lk(mu);
      doomed.swap(daemons);
    }
  }

  std::shared_ptr<WorkerDaemon> acquire(const WorkerSpec& spec,
                                        const std::string& script_path,
                                        std::string& error) {
    const std::string key = daemon_scope_key(spec, script_path);
    std::vector<std::shared_ptr<WorkerDaemon>> evicted;
    std::shared_ptr<WorkerDaemon> result;
    {
      std::lock_guard<std::mutex> lk(mu);
      if (auto it = daemons.find(key); it != daemons.end()) {
        if (it->second && it->second->is_alive()) {
          it->second->last_used_ns.store(steady_now_ns(),
                                         std::memory_order_relaxed);
          return it->second;
        }
        evicted.push_back(std::move(it->second));
        daemons.erase(it);
      }
      // Evict oldest idle daemon when pool exceeds cap.
      constexpr size_t kMaxDaemons = 8;
      while (daemons.size() >= kMaxDaemons) {
        auto oldest = daemons.end();
        for (auto it = daemons.begin(); it != daemons.end(); ++it) {
          if (it->second->refs.load() == 0 &&
              (oldest == daemons.end() ||
               it->second->last_used_ns.load(std::memory_order_relaxed) <
                   oldest->second->last_used_ns.load(
                       std::memory_order_relaxed))) {
            oldest = it;
          }
        }
        if (oldest == daemons.end()) break;
        evicted.push_back(std::move(oldest->second));
        daemons.erase(oldest);
      }
      auto d = std::make_shared<WorkerDaemon>();
      d->key = key;
      d->shm_dir = worker_shm_make_dir();
      if (start_and_handshake(d->proc, spec, script_path, d->shm_dir, error)) {
        d->sync_proc_state_locked();
        d->last_used_ns.store(steady_now_ns(), std::memory_order_relaxed);
        daemons[key] = d;
        result = std::move(d);
      }
    }
    return result;
  }
};

WorkerDaemonPool& daemon_pool() {
  static WorkerDaemonPool pool;
  return pool;
}

// Tracks live non-multiplex WorkerFxRun instances so status & stop cover them.
struct ActiveRunRegistry {
  std::mutex mu;
  std::vector<std::weak_ptr<WorkerFxRun>> runs;
};

ActiveRunRegistry& active_runs() {
  static ActiveRunRegistry reg;
  return reg;
}

void register_active_run(const std::shared_ptr<WorkerFxRun>& r) {
  if (!r || r->spec.multiplex) return;
  auto& reg = active_runs();
  std::lock_guard<std::mutex> lk(reg.mu);
  reg.runs.erase(
      std::remove_if(reg.runs.begin(), reg.runs.end(),
                     [](const std::weak_ptr<WorkerFxRun>& w) {
                       return w.expired();
                     }),
      reg.runs.end());
  reg.runs.push_back(r);
}

void evict_and_stop_daemon(const std::shared_ptr<WorkerDaemon>& d) {
  if (!d) return;
  {
    auto& pool = daemon_pool();
    std::lock_guard<std::mutex> lk(pool.mu);
    if (auto it = pool.daemons.find(d->key);
        it != pool.daemons.end() && it->second == d) {
      pool.daemons.erase(it);
    }
  }
  std::lock_guard<std::mutex> io_lk(d->io_mu);
  d->stop_locked();
}

bool daemon_rpc(const std::shared_ptr<WorkerDaemon>& d, const std::string& req,
                std::string& resp, int timeout_ms) {
  if (!d) return false;
  std::lock_guard<std::mutex> lk(d->io_mu);
  if (!d->proc.alive()) {
    d->sync_proc_state_locked();
    return false;
  }
  d->last_used_ns.store(steady_now_ns(), std::memory_order_relaxed);
  if (!d->proc.write_line(req, timeout_ms) ||
      !d->proc.read_line(resp, timeout_ms)) {
    d->stop_locked();
    return false;
  }
  return true;
}

bool worker_rpc(WorkerFxRun& r, const std::string& req, std::string& resp,
                int timeout_ms) {
  if (r.spec.multiplex) {
    auto d = std::static_pointer_cast<WorkerDaemon>(r.daemon);
    if (!daemon_rpc(d, req, resp, timeout_ms)) {
      r.daemon_ready = false;
      return false;
    }
    return true;
  }
  if (!r.proc.write_line(req, timeout_ms) ||
      !r.proc.read_line(resp, timeout_ms)) {
    r.proc.stop();
    return false;
  }
  return true;
}

// Stops and detaches the worker after protocol corruption so subsequent frames
// cannot read stale queued replies out of sync.
void discard_worker(WorkerFxRun& r) {
  if (r.spec.multiplex) {
    if (auto d = std::static_pointer_cast<WorkerDaemon>(r.daemon)) {
      evict_and_stop_daemon(d);
      d->refs.fetch_sub(1);
      r.daemon.reset();
    }
    r.daemon_ready = false;
  } else {
    r.proc.stop();
  }
}

std::string next_multiplex_id() {
  static std::atomic<uint64_t> seq{0};
  return "inst_" + std::to_string(++seq);
}

bool ensure_worker_ready(WorkerFxRun& r, std::string& error) {
  const int fc = files_changed().load();
  const long long st = file_mtime_ns(r.file);
  const std::string fallback =
      std::filesystem::path(r.file).stem().generic_string();
  auto op_req = [&](const char* op) {
    return r.spec.multiplex ? json_simple_op(op, r.multiplex_inst_id, r.file)
                            : json_simple_op(op, "");
  };

  auto cur_d = r.spec.multiplex
                   ? std::static_pointer_cast<WorkerDaemon>(r.daemon)
                   : nullptr;
  const bool alive =
      r.spec.multiplex ? (cur_d && cur_d->is_alive() && r.daemon_ready)
                       : r.proc.alive();
  const bool need_reload = alive && (r.seen != fc) && (st != r.stamp);

  if (!alive) {
    if (r.spec.multiplex) {
      if (cur_d) {
        cur_d->refs.fetch_sub(1);
        r.daemon.reset();
        cur_d.reset();
      }
      auto next_d = daemon_pool().acquire(r.spec, r.file, error);
      if (!next_d) return false;
      next_d->refs.fetch_add(1);
      r.daemon = next_d;
      if (r.multiplex_inst_id.empty())
        r.multiplex_inst_id = next_multiplex_id();
      r.shm.close();
      r.mesh_shm.close();
      r.last_mesh_version = 0;
      r.shm.set_directory(next_d->shm_dir);
      r.mesh_shm.set_directory(next_d->shm_dir);
      r.last_worker_pid = next_d->pid();
    } else {
      if (r.shm_dir.empty()) {
        r.shm_dir = worker_shm_make_dir();
        r.shm.set_directory(r.shm_dir);
        r.mesh_shm.set_directory(r.shm_dir);
      }
      if (!start_and_handshake(r.proc, r.spec, r.file, r.shm_dir, error))
        return false;
      r.last_worker_pid = r.proc.pid();
    }

    std::string line;
    if (!worker_rpc(r, op_req("describe"), line, kStartTimeoutMs)) {
      error = "worker describe timed out";
      return false;
    }
    rapidjson::Document probe;
    const bool bad_json =
        probe.Parse(line.c_str()).HasParseError() || !probe.IsObject();
    r.desc = parse_describe_json(line, fallback);
    if (!r.desc.ok) {
      if (bad_json)
        discard_worker(r);
      else if (!r.spec.multiplex)
        r.proc.stop();
      error = r.desc.error;
      return false;
    }
    if (r.spec.multiplex) r.daemon_ready = true;
    r.seen = fc;
    r.stamp = st;
    r.stuck.reset();
    r.cached_sig.clear();
    r.cached_color_tex = nullptr;
    worker_fx_clear_feedback_cache(r);
    return true;
  }

  if (need_reload) {
    r.seen = fc;
    r.stamp = st;
    r.stuck.reset();
    ++r.reload_gen;
    r.cached_sig.clear();
    r.cached_color_tex = nullptr;
    worker_fx_clear_feedback_cache(r);
    std::string line;
    if (!worker_rpc(r, op_req("reload"), line, kStartTimeoutMs)) {
      return ensure_worker_ready(r, error);
    }
    rapidjson::Document probe;
    if (probe.Parse(line.c_str()).HasParseError() || !probe.IsObject()) {
      discard_worker(r);
      return ensure_worker_ready(r, error);
    }
    WorkerDescribe next = parse_describe_json(line, fallback);
    if (next.ok) r.desc = std::move(next);
  }
  return true;
}

bool read_texture_to_shm(Stage& s, WorkerFxRun& r, Texture* src, uint32_t w,
                         uint32_t h, uint8_t* dst, size_t dst_bytes) {
  if (!src || !s.dawn || !w || !h || dst_bytes < (size_t)w * h * 4) return false;
  WGPUTexture srcW = stage_wgpu_of(s, src);
  DawnPass* copy = screen_shared_copy(s);
  if (!srcW || !copy) return false;
  if (!r.read_wgpu || r.read_w != w || r.read_h != h) {
    s.dawn->release_texture(r.read_wgpu);
    r.read_wgpu = s.dawn->create_texture(
        w, h, WGPUTextureFormat_RGBA8Unorm,
        WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_CopySrc,
        "worker_read");
    r.read_w = w;
    r.read_h = h;
  }
  copy->draw(*s.dawn, &srcW, 1, r.read_wgpu);
  if (!s.dawn->readback_rgba8(r.read_wgpu, w, h, dst)) return false;
  unpremultiply_rgba8(dst, (size_t)w * h * 4);
  return true;
}

constexpr const char* kZMergeWgsl = R"(
struct Params {
  cameraNear: f32,
  premul: f32,
  flipY: f32,
  pad2: f32,
};
@group(0) @binding(0) var srcColor: texture_2d<f32>;
@group(0) @binding(1) var srcSamp: sampler;
@group(0) @binding(2) var srcDepth: texture_2d<f32>;
@group(0) @binding(3) var depthDataSamp: sampler;
@group(0) @binding(4) var sceneDepth: texture_depth_2d;
@group(0) @binding(5) var sceneDepthSamp: sampler_comparison;
@group(0) @binding(6) var<uniform> p: Params;

@fragment
fn main(@builtin(position) frag: vec4f, @location(0) uv: vec2f) -> @location(0) vec4f {
  let suv = select(uv, vec2f(uv.x, 1.0 - uv.y), p.flipY > 0.5);
  var col = textureSampleLevel(srcColor, srcSamp, suv, 0.0);
  if (col.a <= 1e-4) { return vec4f(0.0); }
  if (p.premul > 0.5) { col = vec4f(col.rgb * col.a, col.a); }
  let wz = textureSampleLevel(srcDepth, depthDataSamp, suv, 0.0).r;
  if (wz <= 0.0) { return vec4f(0.0); }
  let dims = vec2f(textureDimensions(sceneDepth));
  let xy = clamp(vec2i(uv * dims), vec2i(0), vec2i(dims) - vec2i(1));
  let raw = textureLoad(sceneDepth, xy, 0);
  if (raw > 1e-6) {
    let sceneZ = p.cameraNear / raw;
    if (wz >= sceneZ) { return vec4f(0.0); }
  }
  return col;
}
)";

constexpr const char* kPremulWgsl = R"(
struct PremulParams {
  premul: f32,
  flipY: f32,
  pad0: f32,
  pad1: f32,
};
@group(0) @binding(0) var srcColor: texture_2d<f32>;
@group(0) @binding(1) var srcSamp: sampler;
@group(0) @binding(2) var<uniform> p: PremulParams;

@fragment
fn main(@builtin(position) frag: vec4f, @location(0) uv: vec2f) -> @location(0) vec4f {
  let suv = select(uv, vec2f(uv.x, 1.0 - uv.y), p.flipY > 0.5);
  let col = textureSampleLevel(srcColor, srcSamp, suv, 0.0);
  if (p.premul > 0.5) { return vec4f(col.rgb * col.a, col.a); }
  return col;
}
)";

// Packs Filament reversed-Z depth (`near / viewZ`) into a BGRA8 GPU surface:
// R = linear view depth (0..10m), G/B = 16-bit reversed-Z, A = 1 on geometry.
constexpr const char* kDepthPackWgsl = R"(
struct DepthPackParams {
  cameraNear: f32,
  maxDepth: f32,
  pad0: f32,
  pad1: f32,
};
@group(0) @binding(0) var srcDepth: texture_depth_2d;
@group(0) @binding(1) var srcDepthSamp: sampler_comparison;
@group(0) @binding(2) var<uniform> p: DepthPackParams;

@fragment
fn main(@builtin(position) frag: vec4f, @location(0) uv: vec2f) -> @location(0) vec4f {
  let dims = vec2f(textureDimensions(srcDepth));
  let xy = clamp(vec2i(uv * dims), vec2i(0), vec2i(dims) - vec2i(1));
  let raw = textureLoad(srcDepth, xy, 0);
  if (raw <= 1e-6) { return vec4f(1.0, 0.0, 0.0, 0.0); }
  let viewZ = p.cameraNear / raw;
  let lin = clamp(viewZ / max(p.maxDepth, 0.01), 0.0, 1.0);
  let hi = clamp(raw, 0.0, 1.0);
  let lo = fract(hi * 255.0);
  return vec4f(lin, hi, lo, 1.0);
}
)";

struct WorkerCamera {
  bool valid = false;
  double view[16] = {};
  double proj[16] = {};
  double position[3] = {};
  double right[3] = {1.0, 0.0, 0.0};
  double up[3] = {0.0, 1.0, 0.0};
  double forward[3] = {0.0, 0.0, -1.0};
  double near_plane = 0.05;
  double far_plane = 100.0;
  double fov_deg = 45.0;
  double aspect = 1.0;
  double shift[2] = {0.0, 0.0};
  bool orthographic = false;
  double ortho_height = 2.0;
};

WorkerCamera camera_of(Stage& s) {
  WorkerCamera out;
  // Use active render camera (s.camera tracks s.god in 3D View and s.film otherwise)
  // and read the pre-desk_lay projection (`s.desk.was`) when Stage pan/zoom is
  // active so viewport pan/zoom never corrupts worker FOV/aspect or busts cache.
  filament::Camera* cam = s.camera ? s.camera : s.film;
  if (!cam) return out;
  const filament::math::mat4 view = cam->getViewMatrix();
  const filament::math::mat4 proj =
      s.desk.active ? s.desk.was : cam->getProjectionMatrix();
  for (int c = 0; c < 4; ++c) {
    for (int r = 0; r < 4; ++r) {
      out.view[c * 4 + r] = view[c][r];
      out.proj[c * 4 + r] = proj[c][r];
    }
  }
  const double rx = out.view[0], ry = out.view[4], rz = out.view[8];
  const double ux = out.view[1], uy = out.view[5], uz = out.view[9];
  const double bx = out.view[2], by = out.view[6], bz = out.view[10];
  const double tx = out.view[12], ty = out.view[13], tz = out.view[14];
  out.right[0] = rx, out.right[1] = ry, out.right[2] = rz;
  out.up[0] = ux, out.up[1] = uy, out.up[2] = uz;
  out.forward[0] = -bx, out.forward[1] = -by, out.forward[2] = -bz;
  out.position[0] = -(rx * tx + ux * ty + bx * tz);
  out.position[1] = -(ry * tx + uy * ty + by * tz);
  out.position[2] = -(rz * tx + uz * ty + bz * tz);
  out.near_plane = (double)cam->getNear();
  out.far_plane = (double)cam->getCullingFar();
  out.orthographic =
      std::fabs(proj[2][3]) < 1e-6 && std::fabs(proj[3][3] - 1.0) < 1e-4;
  out.shift[0] = out.orthographic ? -proj[3][0] : -proj[2][0];
  out.shift[1] = out.orthographic ? -proj[3][1] : -proj[2][1];
  const double fy = std::fabs(proj[1][1]);
  const double fx = std::fabs(proj[0][0]);
  if (fy > 1e-6) {
    if (out.orthographic) {
      out.ortho_height = 2.0 / fy;
    } else {
      out.fov_deg =
          2.0 * std::atan(1.0 / fy) * (180.0 / 3.14159265358979323846);
    }
    if (fx > 1e-6) out.aspect = fy / fx;
  }
  out.valid = true;
  return out;
}

struct WorkerMeshWire {
  std::string shm_path;
  uint64_t version = 0;
  uint32_t vertex_count = 0;
  uint32_t index_count = 0;
  float model[16] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1};
};

void destroy_shared_slot(Stage* stage, WorkerFxRun::SharedSlot& slot) {
  if (stage && stage->engine && (slot.render_target || slot.texture)) {
    stage_destroy_rt(*stage, slot.render_target);
    stage_destroy_texture(*stage, slot.texture);
    // Teardown/resize only: ensure Filament finishes any open command encoder
    // referencing this texture before releasing its SharedTextureMemory.
    stage->engine->flushAndWait();
  }
  slot.render_target = nullptr;
  slot.texture = nullptr;
  slot.image.reset();
  slot.as_render_target = false;
  slot.ext_id = 0;
  slot.ext_name.clear();
}

bool allocate_shared_slot(Stage& s, WorkerFxRun::SharedSlot& slot, uint32_t w,
                          uint32_t h, bool as_rt) {
  if (!s.dawn || !s.engine || w == 0 || h == 0) return false;
  if (slot.valid() && slot.image->width() == w && slot.image->height() == h &&
      slot.as_render_target == as_rt && slot.image->begin_dawn(true) != nullptr)
    return true;
  destroy_shared_slot(&s, slot);
  auto img = SharedImage::create(*s.dawn, w, h, SharedImageFormat::BGRA8);
  if (!img) return false;
  WGPUTexture wtex = img->begin_dawn(true);
  if (!wtex) return false;
  Texture* tex = stage_import_texture(
      s, wtex, Texture::InternalFormat::RGBA8,
      Texture::Usage::COLOR_ATTACHMENT | Texture::Usage::SAMPLEABLE);
  if (!tex) return false;
  RenderTarget* rt = nullptr;
  if (as_rt) {
    rt = stage_make_rt(s, tex);
    if (!rt) {
      stage_destroy_texture(s, tex);
      return false;
    }
  }
  slot.image = std::move(img);
  slot.texture = tex;
  slot.render_target = rt;
  slot.as_render_target = as_rt;
  slot.ext_id = slot.image->external_id();
  slot.ext_name = slot.image->external_name();
  return true;
}

bool import_shared_slot(Stage& s, WorkerFxRun::SharedSlot& slot,
                        const std::string& kind, uint64_t id,
                        const std::string& name) {
  if (!s.dawn || !s.engine) return false;
  if (kind == "iosurface") {
    if (!id) return false;
    if (slot.valid() && slot.ext_id == id)
      return slot.image->begin_dawn(true) != nullptr;
  } else if (kind == "dxgi") {
    if (name.empty()) return false;
    if (slot.valid() && slot.ext_name == name)
      return slot.image->begin_dawn(true) != nullptr;
  } else {
    return false;
  }
  destroy_shared_slot(&s, slot);
  auto img = kind == "dxgi"
                 ? SharedImage::import_external(*s.dawn, name)
                 : SharedImage::import_external(*s.dawn, id);
  if (!img) return false;
  WGPUTexture wtex = img->begin_dawn(true);
  if (!wtex) return false;
  Texture* tex = stage_import_texture(
      s, wtex, Texture::InternalFormat::RGBA8,
      Texture::Usage::COLOR_ATTACHMENT | Texture::Usage::SAMPLEABLE);
  if (!tex) return false;
  slot.image = std::move(img);
  slot.texture = tex;
  slot.ext_id = id;
  slot.ext_name = name;
  return true;
}

void write_gpu_surface_json(rapidjson::Writer<rapidjson::StringBuffer>& wr,
                            const char* key, const SharedImage& img,
                            bool premultiplied) {
  wr.Key(key), wr.StartObject();
  wr.Key("kind"), wr.String(img.external_kind());
  if (img.external_id() != 0) wr.Key("id"), wr.Uint64(img.external_id());
  if (!img.external_name().empty())
    wr.Key("name"), wr.String(img.external_name().c_str());
  wr.Key("width"), wr.Uint(img.width());
  wr.Key("height"), wr.Uint(img.height());
  wr.Key("bytesPerRow"), wr.Uint(img.bytes_per_row());
  wr.Key("format"),
      wr.String(img.format() == SharedImageFormat::RGBA16F ? "rgba16f"
                                                           : "bgra8");
  wr.Key("premultiplied"), wr.Bool(premultiplied);
  wr.EndObject();
}

bool has_external_surface(const SharedImage* img) {
  return img && (img->external_id() != 0 || !img->external_name().empty());
}

// Releases Dawn SharedTextureMemory access across external worker IPC and
// guarantees balanced begin_dawn(true) re-acquisition on every exit path.
struct ExternalGpuHandoff {
  std::vector<SharedImage*> images;

  void release_for_ipc(SharedImage* img) {
    if (!img) return;
    for (SharedImage* existing : images)
      if (existing == img) return;
    img->end_dawn();
    images.push_back(img);
  }

  void reacquire_all() {
    for (SharedImage* img : images) img->begin_dawn(true);
    images.clear();
  }

  ~ExternalGpuHandoff() { reacquire_all(); }
};

std::string build_render_request(uint32_t w, uint32_t h, double time_sec,
                                 double duration_sec, int frame, double fps,
                                 const std::string& shm_path, size_t shm_size,
                                 size_t in_offset, size_t out_offset,
                                 int64_t depth_out_offset, bool has_input,
                                 const WorkerCamera& cam,
                                 const std::map<std::string, double>& params,
                                 const SharedImage* gpu_in = nullptr,
                                 const SharedImage* gpu_out = nullptr,
                                 const SharedImage* gpu_depth_in = nullptr,
                                 const WorkerMeshWire* mesh = nullptr,
                                 const std::string& instance_id = "",
                                 const std::string& script_path = "",
                                 const SharedImage* gpu_prev = nullptr,
                                 bool feedback_reset = false,
                                 const WorkerAudioInput* audio = nullptr,
                                 const std::vector<Stage::SceneBody>* scene_bodies = nullptr) {
  rapidjson::StringBuffer sb;
  rapidjson::Writer<rapidjson::StringBuffer> wr(sb);
  wr.StartObject();
  wr.Key("op"), wr.String("render");
  if (!instance_id.empty()) wr.Key("instance"), wr.String(instance_id.c_str());
  if (!script_path.empty()) wr.Key("script"), wr.String(script_path.c_str());
  wr.Key("width"), wr.Uint(w);
  wr.Key("height"), wr.Uint(h);
  wr.Key("time"), wr.Double(time_sec);
  wr.Key("duration"), wr.Double(duration_sec);
  wr.Key("frame"), wr.Int(frame);
  wr.Key("fps"), wr.Double(fps);
  wr.Key("shmPath"), wr.String(shm_path.c_str());
  wr.Key("shmSize"), wr.Uint64((uint64_t)shm_size);
  wr.Key("inOffset"), wr.Uint64((uint64_t)in_offset);
  wr.Key("outOffset"), wr.Uint64((uint64_t)out_offset);
  wr.Key("depthOutOffset"), wr.Int64(depth_out_offset);
  wr.Key("hasInput"), wr.Bool(has_input);
  if (has_external_surface(gpu_in))
    write_gpu_surface_json(wr, "gpuIn", *gpu_in, true);
  if (has_external_surface(gpu_depth_in))
    write_gpu_surface_json(wr, "gpuDepthIn", *gpu_depth_in, false);
  if (has_external_surface(gpu_prev))
    write_gpu_surface_json(wr, "gpuPrev", *gpu_prev, false);
  if (feedback_reset) wr.Key("feedbackReset"), wr.Bool(true);
  if (has_external_surface(gpu_out))
    write_gpu_surface_json(wr, "gpuOut", *gpu_out, true);
  if (mesh && mesh->vertex_count > 0 && !mesh->shm_path.empty()) {
    wr.Key("mesh"), wr.StartObject();
    wr.Key("shmPath"), wr.String(mesh->shm_path.c_str());
    wr.Key("version"), wr.Uint64(mesh->version);
    wr.Key("vertexCount"), wr.Uint(mesh->vertex_count);
    wr.Key("indexCount"), wr.Uint(mesh->index_count);
    wr.Key("model"), wr.StartArray();
    for (float mv : mesh->model) wr.Double(std::isfinite(mv) ? mv : 0.0);
    wr.EndArray();
    wr.EndObject();
  }
  if (cam.valid) {
    wr.Key("camera"), wr.StartObject();
    wr.Key("near"), wr.Double(cam.near_plane);
    wr.Key("far"), wr.Double(cam.far_plane);
    wr.Key("fov"), wr.Double(cam.fov_deg);
    wr.Key("aspect"), wr.Double(cam.aspect);
    wr.Key("orthographic"), wr.Bool(cam.orthographic);
    wr.Key("orthoHeight"), wr.Double(cam.ortho_height);
    wr.Key("shift"), wr.StartArray();
    wr.Double(std::isfinite(cam.shift[0]) ? cam.shift[0] : 0.0);
    wr.Double(std::isfinite(cam.shift[1]) ? cam.shift[1] : 0.0);
    wr.EndArray();
    auto write3 = [&](const char* k, const double v[3]) {
      wr.Key(k), wr.StartArray();
      for (int i = 0; i < 3; ++i) wr.Double(std::isfinite(v[i]) ? v[i] : 0.0);
      wr.EndArray();
    };
    write3("position", cam.position);
    write3("right", cam.right);
    write3("up", cam.up);
    write3("forward", cam.forward);
    wr.Key("view"), wr.StartArray();
    for (double v : cam.view) wr.Double(std::isfinite(v) ? v : 0.0);
    wr.EndArray();
    wr.Key("proj"), wr.StartArray();
    for (double v : cam.proj) wr.Double(std::isfinite(v) ? v : 0.0);
    wr.EndArray();
    wr.EndObject();
  }
  if (audio && audio->valid) {
    wr.Key("audio"), wr.StartObject();
    wr.Key("fft"), wr.StartArray();
    for (float b : audio->fft) wr.Double(std::isfinite(b) ? b : 0.0);
    wr.EndArray();
    wr.Key("level"), wr.Double(std::isfinite(audio->level) ? audio->level : 0.0);
    wr.EndObject();
  }
  if (scene_bodies) {
    auto write_bodies = [&]() {
      wr.StartArray();
      for (const Stage::SceneBody& b : *scene_bodies) {
        wr.StartObject();
        wr.Key("id"), wr.Int(b.layerId);
        wr.Key("copy"), wr.Int(b.copy);
        wr.Key("name"), wr.String(b.name.c_str());
        wr.Key("kind"), wr.String(b.kind.c_str());
        wr.Key("shape"), wr.String(b.shape.c_str());
        wr.Key("x"), wr.Double(std::isfinite(b.x) ? b.x : 0.0);
        wr.Key("y"), wr.Double(std::isfinite(b.y) ? b.y : 0.0);
        wr.Key("z"), wr.Double(std::isfinite(b.z) ? b.z : 0.0);
        wr.Key("rx"), wr.Double(std::isfinite(b.rx) ? b.rx : 0.0);
        wr.Key("ry"), wr.Double(std::isfinite(b.ry) ? b.ry : 0.0);
        wr.Key("rz"), wr.Double(std::isfinite(b.rz) ? b.rz : 0.0);
        wr.Key("hx"), wr.Double(std::isfinite(b.hx) ? b.hx : 0.5);
        wr.Key("hy"), wr.Double(std::isfinite(b.hy) ? b.hy : 0.5);
        wr.Key("hz"), wr.Double(std::isfinite(b.hz) ? b.hz : 0.5);
        wr.Key("vx"), wr.Double(std::isfinite(b.vx) ? b.vx : 0.0);
        wr.Key("vy"), wr.Double(std::isfinite(b.vy) ? b.vy : 0.0);
        wr.Key("vz"), wr.Double(std::isfinite(b.vz) ? b.vz : 0.0);
        wr.Key("impact"), wr.Double(std::isfinite(b.impact) ? b.impact : 0.0);
        wr.Key("color"), wr.StartArray();
        wr.Double(b.color[0]), wr.Double(b.color[1]), wr.Double(b.color[2]);
        wr.EndArray();
        wr.Key("opacity"), wr.Double(b.opacity);
        wr.Key("mass"), wr.Double(b.mass);
        wr.EndObject();
      }
      wr.EndArray();
    };
    wr.Key("scene"), wr.StartObject();
    wr.Key("bodies");
    write_bodies();
    wr.EndObject();
  }
  wr.Key("params"), wr.StartObject();
  for (const auto& [k, v] : params) {
    wr.Key(k.c_str());
    wr.Double(std::isfinite(v) ? v : 0.0);
  }
  wr.EndObject();
  wr.EndObject();
  return sb.GetString();
}

}  // namespace

WorkerFxRun::~WorkerFxRun() {
  if (auto d = std::static_pointer_cast<WorkerDaemon>(daemon)) {
    if (!multiplex_inst_id.empty() && d->is_alive()) {
      std::string ignored;
      daemon_rpc(d, json_simple_op("release", multiplex_inst_id), ignored, 500);
    }
    d->refs.fetch_sub(1);
    daemon.reset();
  }
  proc.stop();
  shm.close();
  mesh_shm.close();
  worker_shm_remove_dir(shm_dir);
  shm_dir.clear();
  worker_fx_clear_feedback_cache(*this);
  if (stage && stage->engine) {
    destroy_shared_slot(stage, gpu_in);
    destroy_shared_slot(stage, gpu_depth_in);
    destroy_shared_slot(stage, gpu_out[0]);
    destroy_shared_slot(stage, gpu_out[1]);
    destroy_shared_slot(stage, gpu_ext);
    if (out_tex) {
      stage_destroy_texture(*stage, out_tex);
      if (!stage->inFilamentFrame) stage->engine->flushAndWait();
    }
  }
  const DawnHost* dawn = stage ? stage->dawn.get() : nullptr;
  release_wgpu_texture(dawn, read_wgpu);
  release_wgpu_texture(dawn, out_wgpu);
  release_wgpu_texture(dawn, out_depth_wgpu);
}

bool worker_fx_is(const std::string& file) {
  WorkerSpec sp;
  return find_spec_for(file, sp);
}

WorkerDescribe worker_fx_describe(const std::string& file) {
  const std::string path = worker_source_path(file);
  const std::string fallback =
      std::filesystem::path(path).stem().generic_string();
  WorkerSpec spec;
  if (!find_spec_for(path, spec)) return {};

  struct Cached {
    long long mtime = -1;
    int seen = -1;
    WorkerDescribe desc;
  };
  static std::mutex mu;
  static std::map<std::string, Cached> cache;

  const long long st = file_mtime_ns(path);
  const int fc = files_changed().load();
  {
    std::lock_guard<std::mutex> hold(mu);
    if (const auto it = cache.find(path);
        it != cache.end() && it->second.mtime == st && it->second.seen == fc)
      return it->second.desc;
  }

  WorkerDescribe desc;
  std::string err;
  if (spec.multiplex) {
    if (auto d = daemon_pool().acquire(spec, path, err)) {
      const std::string probe_id = "__desc_" + next_multiplex_id();
      std::string line;
      if (daemon_rpc(d, json_simple_op("describe", probe_id, path), line,
                     kStartTimeoutMs)) {
        rapidjson::Document probe;
        if (probe.Parse(line.c_str()).HasParseError() || !probe.IsObject()) {
          evict_and_stop_daemon(d);
          desc.error = "invalid describe JSON";
        } else {
          desc = parse_describe_json(line, fallback);
          std::string ignored;
          daemon_rpc(d, json_simple_op("release", probe_id), ignored, 500);
        }
      } else {
        desc.error = "describe timed out";
      }
    } else {
      desc.error = err;
    }
  } else {
    WorkerProc proc;
    // Describe runs under the strict sandbox with zero writable paths.
    if (start_and_handshake(proc, spec, path, "", err)) {
      if (proc.write_line("{\"op\":\"describe\"}", kStartTimeoutMs)) {
        std::string line;
        if (proc.read_line(line, kStartTimeoutMs))
          desc = parse_describe_json(line, fallback);
        else
          desc.error = "describe timed out";
      }
      proc.write_line("{\"op\":\"quit\"}", 200);
      proc.stop();
    } else {
      desc.error = err;
    }
  }
  if (desc.title.empty()) desc.title = fallback;

  std::lock_guard<std::mutex> hold(mu);
  cache[path] = {st, fc, desc};
  return desc;
}

std::string worker_fx_title(const std::string& file) {
  const auto d = worker_fx_describe(file);
  if (!d.title.empty()) return d.title;
  return std::filesystem::path(worker_source_path(file)).stem().generic_string();
}

std::vector<ScriptParameter> worker_fx_parameters(const std::string& file) {
  return worker_fx_describe(file).params;
}

std::shared_ptr<WorkerFxRun> worker_fx_open(Stage& s,
                                            const std::string& entry) {
  auto r = std::make_shared<WorkerFxRun>();
  r->stage = &s;
  r->instance_id = fx_entry_id(entry);
  r->file = worker_source_path(entry);
  if (find_spec_for(r->file, r->spec)) {
    // Eagerly populate cached describe metadata so explicit temporal contracts
    // (NEEDS_FEEDBACK / FEEDBACK_WINDOW) are known before frame 0 renders.
    WorkerDescribe d = worker_fx_describe(r->file);
    if (d.ok) r->desc = std::move(d);
    register_active_run(r);
  }
  return r;
}

namespace {

size_t feedback_cache_budget_bytes() {
  if (const char* env = std::getenv("MOTOLII_FEEDBACK_CACHE_MB"); env && *env) {
    char* end = nullptr;
    const long mb = std::strtol(env, &end, 10);
    if (end != env && mb >= 0) return (size_t)mb * 1024ull * 1024ull;
  }
  return 512ull * 1024ull * 1024ull;
}

uint64_t feedback_rev_for(const Stage& s, const WorkerFxRun& r) {
  // Pure generators without scene/input/depth/mesh dependencies survive
  // unrelated document edits; input/scene-coupled effects track docFeedbackRev.
  const bool scene_coupled = r.desc.needs_input || r.desc.needs_scene ||
                             r.desc.needs_depth || r.desc.needs_mesh;
  return scene_coupled ? s.docFeedbackRev : 0ull;
}

}  // namespace

void worker_fx_clear_feedback_cache(WorkerFxRun& r) {
  const DawnHost* dawn = r.stage ? r.stage->dawn.get() : nullptr;
  for (auto& [frame, entry] : r.feedback_cache)
    release_wgpu_texture(dawn, entry.wgpu);
  r.feedback_cache.clear();
  r.feedback_cache_bytes = 0;
  r.last_feedback_frame = -1;
  r.last_feedback_w = 0;
  r.last_feedback_h = 0;
  r.last_feedback_rev = 0;
  r.last_feedback_time = -1.0;
  r.gpu_out_ready[0] = r.gpu_out_ready[1] = false;
}

bool worker_fx_has_cached_frame(const Stage& s, const WorkerFxRun& r,
                                int frame) {
  if (!r.desc.needs_feedback) return false;
  const auto it = r.feedback_cache.find(frame);
  if (it == r.feedback_cache.end() || !it->second.wgpu) return false;
  return it->second.doc_rev == feedback_rev_for(s, r);
}

int worker_fx_last_feedback_frame(const Stage& s, const WorkerFxRun& r) {
  if (!r.desc.needs_feedback || r.last_feedback_frame < 0) return -1;
  if (r.last_feedback_rev != feedback_rev_for(s, r)) return -1;
  return r.last_feedback_frame;
}

bool worker_fx_render_buffer(WorkerFxRun& r, const uint8_t* in_rgba,
                             uint32_t w, uint32_t h, double time_sec,
                             double duration_sec, int frame, double fps,
                             const std::map<std::string, double>& params,
                             std::vector<uint8_t>& out_rgba,
                             std::string& error, int timeout_ms,
                             std::vector<float>* out_depth,
                             const WorkerAudioInput* audio_in) {
  if (!w || !h) return error = "invalid dimensions", false;
  if (r.spec.id.empty() && !find_spec_for(r.file, r.spec))
    return error = "no runner for file: " + r.file, false;
  if (!ensure_worker_ready(r, error)) return false;

  const size_t px_bytes = (size_t)w * h * 4;
  const bool want_depth = r.desc.outputs_depth || out_depth != nullptr;
  const size_t total_shm = px_bytes * (want_depth ? 3 : 2);
  if (!r.shm.ensure(total_shm))
    return error = "failed to map shared memory", false;

  const bool has_input = r.desc.needs_input && in_rgba != nullptr;
  if (has_input) std::memcpy(r.shm.data(), in_rgba, px_bytes);

  const WorkerCamera cam;
  const std::string req = build_render_request(
      w, h, time_sec, duration_sec, frame, fps, r.shm.path(), r.shm.size(), 0,
      px_bytes, want_depth ? (int64_t)(px_bytes * 2) : -1, has_input, cam,
      params, nullptr, nullptr, nullptr, nullptr,
      r.spec.multiplex ? r.multiplex_inst_id : "",
      r.spec.multiplex ? r.file : "", nullptr, false, audio_in);
  std::string resp;
  if (!worker_rpc(r, req, resp, timeout_ms)) {
    error = "worker render timed out or exited";
    return false;
  }
  rapidjson::Document d;
  if (d.Parse(resp.c_str()).HasParseError() || !d.IsObject()) {
    discard_worker(r);
    error = "worker render protocol error: " + resp;
    return false;
  }
  if (!d.HasMember("ok") || !d["ok"].IsBool() || !d["ok"].GetBool()) {
    error = (d.HasMember("error") && d["error"].IsString())
                ? d["error"].GetString()
                : "worker render error: " + resp;
    return false;
  }
  out_rgba.resize(px_bytes);
  std::memcpy(out_rgba.data(), r.shm.data() + px_bytes, px_bytes);
  if (out_depth) {
    const bool has_depth =
        d.HasMember("hasDepth") && d["hasDepth"].IsBool() && d["hasDepth"].GetBool();
    if (has_depth && want_depth) {
      out_depth->resize((size_t)w * h);
      std::memcpy(out_depth->data(), r.shm.data() + px_bytes * 2, px_bytes);
    } else {
      out_depth->clear();
    }
  }
  return true;
}

void worker_fx_draw_step(Stage& s, WorkerFxRun& r, Texture* from,
                         RenderTarget* to, const ScreenNumbers& numbers,
                         uint32_t w, uint32_t h, Texture* depth_in,
                         const WorkerMeshInput* mesh_in,
                         const WorkerAudioInput* audio_in) {
  auto passthrough = [&]() {
    if (from) screen_place(s, from, to, w, h, nullptr);
  };
  if (!w || !h) return passthrough();

  const bool exporting = s.desk.w == 0;
  const uint32_t rw = (!exporting && r.use_half_preview && w >= 64) ? w / 2 : w;
  const uint32_t rh = (!exporting && r.use_half_preview && h >= 64) ? h / 2 : h;
  const int timeout_ms = worker_render_timeout_ms(exporting, r.spec.id);

  std::string err;
  if (!ensure_worker_ready(r, err)) {
    if (!r.reported) {
      std::fprintf(stderr, "worker fx %s skipped: %s\n", r.file.c_str(),
                   err.c_str());
      r.reported = true;
    }
    return passthrough();
  }

  const WorkerCamera cam = camera_of(s);
  const std::string key = r.numbers_key();
  std::map<std::string, double> params;
  std::ostringstream sig;
  sig << rw << 'x' << rh << '@' << s.now << '#' << r.reload_gen << ':';
  for (const auto& p : r.desc.params) {
    const double v = numbers ? numbers(key, p.name, p.usual) : p.usual;
    params[p.name] = v;
    sig << p.name << '=' << v << ',';
  }
  if (cam.valid) {
    sig << "|cam:";
    for (int i = 0; i < 16; ++i) sig << cam.view[i] << ',';
    for (int i = 0; i < 16; ++i) sig << cam.proj[i] << ',';
    sig << cam.near_plane;
  }
  if (r.desc.needs_audio && audio_in && audio_in->valid) {
    sig << "|aud:";
    for (float b : audio_in->fft) sig << b << ',';
    sig << audio_in->level;
  }
  if (r.desc.needs_scene) {
    sig << "|scn:" << s.sceneBodies.size();
    for (const Stage::SceneBody& b : s.sceneBodies)
      sig << ',' << b.x << ',' << b.y << ',' << b.z << ',' << b.rz << ','
          << b.hx << ',' << b.hy << ',' << b.hz << ',' << b.opacity << ','
          << b.impact;
  }
  const std::string cur_sig = sig.str();
  if (r.stuck && *r.stuck == cur_sig) return passthrough();

  const double fps = screen_rate(s);
  const int cur_frame = (int)std::llround(s.now * fps);
  const uint64_t cur_feedback_rev = feedback_rev_for(s, r);
  const std::string feedback_sig =
      r.desc.needs_feedback
          ? (cur_sig + "|rev:" + std::to_string(cur_feedback_rev))
          : std::string();

  const size_t px_bytes = (size_t)rw * rh * 4;
  const bool want_depth = r.desc.outputs_depth;
  const bool has_wgpu = s.dawn_device() != nullptr;
  const bool want_gpu = r.desc.supports_gpu_surface &&
                        SharedImage::supports_external_sharing() && has_wgpu;
  const bool has_input = r.desc.needs_input && from != nullptr;

  auto composite_output = [&](Texture* color_tex, bool needs_premul,
                              bool bottom_up, bool has_depth, uint32_t crw,
                              uint32_t crh,
                              WGPUTexture color_wgpu_override = nullptr) {
    WGPUTexture colorW =
        color_wgpu_override ? color_wgpu_override : stage_wgpu_of(s, color_tex);
    WGPUTexture toW = stage_wgpu_of(s, to);
    const bool zmerge_on =
        has_depth && r.out_depth_wgpu != nullptr &&
        s.behindDepthWgpu != nullptr && s.dawn && colorW && toW &&
        (!params.count("z_merge") || params["z_merge"] != 0.0);
    if (zmerge_on) {
      auto& zmerge_slot = screen_cache(s).workerScreens["__worker_zmerge"];
      if (!zmerge_slot) {
        std::string zwhy;
        DawnPassOptions opts{};
        opts.depth_mask = (1u << 2);
        zmerge_slot = DawnPass::create(*s.dawn, "worker_zmerge", kZMergeWgsl, 3,
                                       16, opts, &zwhy);
        if (!zmerge_slot)
          std::fprintf(stderr, "worker zmerge shader failed: %s\n",
                       zwhy.c_str());
      }
      if (zmerge_slot) {
        const float zparams[4] = {(float)cam.near_plane,
                                  needs_premul ? 1.f : 0.f,
                                  bottom_up ? 1.f : 0.f, 0.f};
        WGPUTexture texs[3] = {colorW, r.out_depth_wgpu, s.behindDepthWgpu};
        zmerge_slot->draw(*s.dawn, texs, 3, toW, zparams, sizeof(zparams));
        return;
      }
    }
    if ((needs_premul || bottom_up) && s.dawn && colorW && toW) {
      auto& premul_slot = screen_cache(s).workerScreens["__worker_premul"];
      if (!premul_slot) {
        std::string pwhy;
        premul_slot = DawnPass::create(*s.dawn, "worker_premul", kPremulWgsl, 1,
                                       16, {}, &pwhy);
        if (!premul_slot)
          std::fprintf(stderr, "worker premul shader failed: %s\n",
                       pwhy.c_str());
      }
      if (premul_slot) {
        const float pparams[4] = {needs_premul ? 1.f : 0.f,
                                  bottom_up ? 1.f : 0.f, 0.f, 0.f};
        premul_slot->draw(*s.dawn, &colorW, 1, toW, pparams, sizeof(pparams));
        return;
      }
    }
    if (!color_tex && s.dawn && colorW && toW) {
      if (DawnPass* copy = screen_shared_copy(s)) {
        copy->draw(*s.dawn, &colorW, 1, toW);
        return;
      }
    }
    if (crw < w || crh < h)
      screen_upscale(s, color_tex, to, w, h);
    else
      screen_place(s, color_tex, to, w, h, nullptr);
  };

  // Differential node cache hit: skip worker IPC & GPU re-render completely
  // when a stateless generator's inputs (resolution, time, params, camera,
  // scene) are unchanged.
  const bool cacheable_generator =
      !has_input && !r.desc.needs_depth && !r.desc.needs_mesh &&
      !r.desc.needs_feedback;
  if (cacheable_generator && !r.cached_sig.empty() && r.cached_sig == cur_sig &&
      r.cached_color_tex) {
    composite_output(r.cached_color_tex, r.cached_premul, r.cached_bottom_up,
                     r.cached_has_depth, r.cached_rw, r.cached_rh);
    ++r.cache_hits;
    return;
  }
  r.cached_sig.clear();
  r.cached_color_tex = nullptr;

  // Zero-copy GPU temporal frame history cache for NEEDS_FEEDBACK workers:
  // scrubbing back/forth across already-simulated frames hits VRAM directly
  // with zero worker IPC, zero wait_idle(), and zero re-simulation!
  // For input-consuming filters, require a managed document revision
  // (`s.docFeedbackRev != 0`) so raw standalone harnesses that mutate `from`
  // textures directly never read stale cached input frames.
  const bool use_feedback_cache =
      r.desc.needs_feedback && !want_depth &&
      (!has_input || s.docFeedbackRev != 0ull);
  if (use_feedback_cache) {
    if (auto it = r.feedback_cache.find(cur_frame);
        it != r.feedback_cache.end() && it->second.wgpu &&
        it->second.w == rw && it->second.h == rh &&
        it->second.doc_rev == cur_feedback_rev &&
        it->second.causal_sig == feedback_sig) {
      it->second.lru_tick = ++r.feedback_lru_clock;
      ++r.cache_hits;
      ++r.feedback_cache_hits;
      composite_output(nullptr, it->second.premul, it->second.bottom_up, false,
                       it->second.w, it->second.h, it->second.wgpu);
      return;
    }
    ++r.feedback_cache_misses;
  }

  SharedImage* gpu_in_ptr = nullptr;
  SharedImage* gpu_depth_in_ptr = nullptr;
  SharedImage* gpu_prev_ptr = nullptr;
  WorkerFxRun::SharedSlot* gpu_out_slot = nullptr;
  bool feedback_reset = false;
  if (r.desc.needs_feedback) {
    if (r.last_feedback_w != 0 &&
        (r.last_feedback_w != rw || r.last_feedback_h != rh)) {
      worker_fx_clear_feedback_cache(r);
    }
    // Frame-locked projects require exact `cur_frame == last_feedback_frame + 1`;
    // continuous/unspecified-rate stages accept any forward time step.
    const bool step_ok =
        s.frames > 0.0
            ? (r.last_feedback_frame == cur_frame - 1)
            : (r.last_feedback_frame >= 0 &&
               s.now > r.last_feedback_time + 1e-6);
    const bool sequential_ready =
        step_ok && r.last_feedback_w == rw && r.last_feedback_h == rh &&
        r.last_feedback_rev == cur_feedback_rev;
    if (!sequential_ready) feedback_reset = true;
  }
  if (want_gpu) {
    WorkerFxRun::SharedSlot& slot = r.gpu_out[r.gpu_out_idx];
    const bool resized =
        (!slot.valid() || slot.image->width() != rw || slot.image->height() != rh);
    if (allocate_shared_slot(s, slot, rw, rh, false)) {
      if (resized) r.gpu_out_ready[r.gpu_out_idx] = false;
      gpu_out_slot = &slot;
      if (r.desc.needs_feedback) {
        const int prev_idx = 1 - r.gpu_out_idx;
        if (!feedback_reset && r.gpu_out_ready[prev_idx] &&
            r.gpu_out[prev_idx].valid() &&
            r.gpu_out[prev_idx].image->width() == rw &&
            r.gpu_out[prev_idx].image->height() == rh) {
          gpu_prev_ptr = r.gpu_out[prev_idx].image.get();
        } else {
          feedback_reset = true;
        }
      }
      bool need_flush = false;
      if (has_input) {
        if (allocate_shared_slot(s, r.gpu_in, rw, rh, true)) {
          screen_place(s, from, r.gpu_in.render_target, rw, rh, nullptr);
          gpu_in_ptr = r.gpu_in.image.get();
          need_flush = true;
        } else {
          gpu_out_slot = nullptr;
        }
      }
      if (gpu_out_slot && r.desc.needs_depth && depth_in && s.dawn) {
        if (allocate_shared_slot(s, r.gpu_depth_in, rw, rh, true)) {
          auto& pack_slot = screen_cache(s).workerScreens["__worker_depth_pack"];
          if (!pack_slot) {
            std::string pwhy;
            DawnPassOptions opts{};
            opts.depth_mask = (1u << 0);
            pack_slot = DawnPass::create(*s.dawn, "worker_depth_pack",
                                         kDepthPackWgsl, 1, 16, opts, &pwhy);
            if (!pack_slot)
              std::fprintf(stderr, "worker depth pack shader failed: %s\n",
                           pwhy.c_str());
          }
          WGPUTexture depthW = stage_wgpu_of(s, depth_in);
          WGPUTexture dstW = stage_wgpu_of(s, r.gpu_depth_in.render_target);
          if (pack_slot && depthW && dstW) {
            const float dparams[4] = {(float)cam.near_plane, 10.f, 0.f, 0.f};
            pack_slot->draw(*s.dawn, &depthW, 1, dstW, dparams,
                            sizeof(dparams));
            gpu_depth_in_ptr = r.gpu_depth_in.image.get();
            need_flush = true;
          }
        }
      }
      if (need_flush && s.dawn) s.dawn->wait_idle();
    }
  }

  WorkerMeshWire mesh_wire;
  const WorkerMeshWire* mesh_wire_ptr = nullptr;
  if (r.desc.needs_mesh && mesh_in && mesh_in->pos && !mesh_in->pos->empty()) {
    const uint32_t vcount = (uint32_t)mesh_in->pos->size();
    const uint32_t icount =
        mesh_in->idx ? (uint32_t)mesh_in->idx->size() : 0u;
    const size_t pos_bytes = (size_t)vcount * 3 * sizeof(float);
    const size_t nrm_bytes = (size_t)vcount * 3 * sizeof(float);
    const size_t uv_bytes = (size_t)vcount * 2 * sizeof(float);
    const size_t idx_bytes = (size_t)icount * sizeof(uint32_t);
    const size_t total_bytes = pos_bytes + nrm_bytes + uv_bytes + idx_bytes;
    if (r.mesh_shm.ensure(total_bytes)) {
      const uint64_t ver = mesh_in->version ? mesh_in->version : 1ull;
      if (r.last_mesh_version != ver) {
        uint8_t* dst = r.mesh_shm.data();
        std::memcpy(dst, mesh_in->pos->data(), pos_bytes);
        dst += pos_bytes;
        if (mesh_in->nrm && mesh_in->nrm->size() == vcount) {
          std::memcpy(dst, mesh_in->nrm->data(), nrm_bytes);
        } else {
          auto* n = reinterpret_cast<float*>(dst);
          for (uint32_t i = 0; i < vcount; ++i) {
            n[i * 3 + 0] = 0.f;
            n[i * 3 + 1] = 0.f;
            n[i * 3 + 2] = 1.f;
          }
        }
        dst += nrm_bytes;
        if (mesh_in->uv && mesh_in->uv->size() == vcount) {
          std::memcpy(dst, mesh_in->uv->data(), uv_bytes);
        } else {
          std::memset(dst, 0, uv_bytes);
        }
        dst += uv_bytes;
        if (icount > 0) std::memcpy(dst, mesh_in->idx->data(), idx_bytes);
        r.last_mesh_version = ver;
      }
      mesh_wire.shm_path = r.mesh_shm.path();
      mesh_wire.version = ver;
      mesh_wire.vertex_count = vcount;
      mesh_wire.index_count = icount;
      std::copy(mesh_in->model, mesh_in->model + 16, mesh_wire.model);
      mesh_wire_ptr = &mesh_wire;
    }
  }

  const bool need_shm = !gpu_out_slot || want_depth;
  if (need_shm && !r.shm.ensure(px_bytes * (want_depth ? 3 : 2)))
    return passthrough();

  if (has_input && !gpu_in_ptr &&
      !read_texture_to_shm(s, r, from, rw, rh, r.shm.data(), px_bytes))
    return passthrough();

  const int frame = cur_frame;
  const std::string req = build_render_request(
      rw, rh, s.now, s.duration, frame, fps, need_shm ? r.shm.path() : "",
      need_shm ? r.shm.size() : 0, 0, px_bytes,
      want_depth ? (int64_t)(px_bytes * 2) : -1, has_input, cam, params,
      gpu_in_ptr, gpu_out_slot ? gpu_out_slot->image.get() : nullptr,
      gpu_depth_in_ptr, mesh_wire_ptr,
      r.spec.multiplex ? r.multiplex_inst_id : "",
      r.spec.multiplex ? r.file : "", gpu_prev_ptr, feedback_reset,
      (r.desc.needs_audio && audio_in && audio_in->valid) ? audio_in : nullptr,
      r.desc.needs_scene ? &s.sceneBodies : nullptr);
  ExternalGpuHandoff gpu_handoff;
  if (has_external_surface(gpu_in_ptr)) gpu_handoff.release_for_ipc(gpu_in_ptr);
  if (has_external_surface(gpu_depth_in_ptr))
    gpu_handoff.release_for_ipc(gpu_depth_in_ptr);
  if (has_external_surface(gpu_prev_ptr))
    gpu_handoff.release_for_ipc(gpu_prev_ptr);
  if (gpu_out_slot && has_external_surface(gpu_out_slot->image.get()))
    gpu_handoff.release_for_ipc(gpu_out_slot->image.get());
  if (r.gpu_ext.valid() && has_external_surface(r.gpu_ext.image.get()))
    gpu_handoff.release_for_ipc(r.gpu_ext.image.get());

  std::string resp;
  const bool rpc_ok = worker_rpc(r, req, resp, timeout_ms);
  gpu_handoff.reacquire_all();
  if (!rpc_ok) {
    r.stuck = cur_sig;
    if (!r.reported) {
      report_runtime_error("worker", "worker fx " + r.file + " timed out");
      r.reported = true;
    }
    return passthrough();
  }
  rapidjson::Document d;
  if (d.Parse(resp.c_str()).HasParseError() || !d.IsObject()) {
    discard_worker(r);
    r.stuck = cur_sig;
    if (!r.reported) {
      report_runtime_error("worker",
                           "worker fx " + r.file + " protocol error: " + resp);
      r.reported = true;
    }
    return passthrough();
  }
  if (!d.HasMember("ok") || !d["ok"].IsBool() || !d["ok"].GetBool()) {
    r.stuck = cur_sig;
    if (!r.reported) {
      const char* msg = (d.HasMember("error") && d["error"].IsString())
                            ? d["error"].GetString()
                            : resp.c_str();
      report_runtime_error("worker", "worker fx " + r.file + ": " + msg);
      r.reported = true;
    }
    return passthrough();
  }
  r.stuck.reset();
  r.reported = false;

  Texture* color_tex = nullptr;
  bool needs_premul = false;
  bool bottom_up = d.HasMember("bottomUp") && d["bottomUp"].IsBool() &&
                   d["bottomUp"].GetBool();
  r.last_used_gpu = false;

  // 1. Worker-owned external GPU surface (e.g. Syphon / Metal / Spout2 / vork).
  if (d.HasMember("gpuOut") && d["gpuOut"].IsObject()) {
    const auto& go = d["gpuOut"];
    const std::string kind =
        (go.HasMember("kind") && go["kind"].IsString()) ? go["kind"].GetString()
                                                        : "";
    const uint64_t id = (go.HasMember("id") && go["id"].IsUint64())
                            ? go["id"].GetUint64()
                            : 0;
    const std::string name = (go.HasMember("name") && go["name"].IsString())
                                 ? go["name"].GetString()
                                 : "";
    const bool is_premul =
        !(go.HasMember("premultiplied") && go["premultiplied"].IsBool() &&
          !go["premultiplied"].GetBool());
    if (import_shared_slot(s, r.gpu_ext, kind, id, name)) {
      color_tex = r.gpu_ext.texture;
      needs_premul = !is_premul;
      r.last_used_gpu = true;
    }
  }
  // 2. Host-allocated zero-copy GPU surface filled by the worker.
  if (!color_tex && gpu_out_slot && d.HasMember("usedGpuOut") &&
      d["usedGpuOut"].IsBool() && d["usedGpuOut"].GetBool() &&
      gpu_out_slot->image->begin_dawn(true) != nullptr) {
    const bool is_premul =
        !(d.HasMember("premultiplied") && d["premultiplied"].IsBool() &&
          !d["premultiplied"].GetBool());
    color_tex = gpu_out_slot->texture;
    needs_premul = !is_premul;
    r.gpu_out_ready[r.gpu_out_idx] = true;
    r.last_feedback_time = s.now;
    r.gpu_out_idx = 1 - r.gpu_out_idx;
    r.last_used_gpu = true;
  }
  // 3. SHM fallback when the worker does not use GPU surfaces.
  if (!color_tex) {
    if (!need_shm || !s.dawn || r.shm.size() < px_bytes * 2) return passthrough();
    std::vector<uint8_t> upload(px_bytes);
    std::memcpy(upload.data(), r.shm.data() + px_bytes, px_bytes);
    premultiply_rgba8(upload.data(), upload.size());

    if (!r.out_tex || !r.out_wgpu || r.out_w != rw || r.out_h != rh) {
      if (r.out_tex) {
        stage_destroy_texture(s, r.out_tex);
        if (s.engine && !s.inFilamentFrame) s.engine->flushAndWait();
      }
      s.dawn->release_texture(r.out_wgpu);
      r.out_wgpu = s.dawn->create_texture(
          rw, rh, WGPUTextureFormat_RGBA8Unorm,
          WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst,
          "worker_out");
      r.out_tex = stage_import_texture(s, r.out_wgpu,
                                       Texture::InternalFormat::RGBA8,
                                       Texture::Usage::SAMPLEABLE);
      r.out_w = rw;
      r.out_h = rh;
    }
    WGPUTexelCopyTextureInfo dst{};
    dst.texture = r.out_wgpu;
    WGPUTexelCopyBufferLayout layout{};
    layout.bytesPerRow = rw * 4u;
    layout.rowsPerImage = rh;
    const WGPUExtent3D ext{rw, rh, 1};
    wgpuQueueWriteTexture(s.dawn_queue(), &dst, upload.data(), upload.size(),
                          &layout, &ext);
    color_tex = r.out_tex;
  }

  const bool has_depth = want_depth && need_shm && d.HasMember("hasDepth") &&
                         d["hasDepth"].IsBool() && d["hasDepth"].GetBool();
  const bool zmerge_on =
      has_depth && s.behindDepthWgpu != nullptr && s.dawn &&
      (!params.count("z_merge") || params["z_merge"] != 0.0);
  if (zmerge_on) {
    const size_t count = (size_t)rw * rh;
    std::vector<filament::math::half> half_depth(count);
    const auto* src_f =
        reinterpret_cast<const float*>(r.shm.data() + px_bytes * 2);
    for (size_t i = 0; i < count; ++i) {
      const float v = std::isfinite(src_f[i]) ? std::max(0.f, src_f[i]) : 0.f;
      half_depth[i] = filament::math::half(v);
    }
    if (!r.out_depth_wgpu || r.out_depth_w != rw || r.out_depth_h != rh) {
      s.dawn->release_texture(r.out_depth_wgpu);
      r.out_depth_wgpu = s.dawn->create_texture(
          rw, rh, WGPUTextureFormat_R16Float,
          WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst,
          "worker_out_depth");
      r.out_depth_w = rw;
      r.out_depth_h = rh;
    }
    WGPUTexelCopyTextureInfo dst{};
    dst.texture = r.out_depth_wgpu;
    WGPUTexelCopyBufferLayout layout{};
    layout.bytesPerRow = rw * (uint32_t)sizeof(filament::math::half);
    layout.rowsPerImage = rh;
    const WGPUExtent3D ext{rw, rh, 1};
    wgpuQueueWriteTexture(s.dawn_queue(), &dst, half_depth.data(),
                          half_depth.size() * sizeof(filament::math::half),
                          &layout, &ext);
  }
  if (cacheable_generator && color_tex) {
    r.cached_sig = cur_sig;
    r.cached_color_tex = color_tex;
    r.cached_rw = rw;
    r.cached_rh = rh;
    r.cached_premul = needs_premul;
    r.cached_bottom_up = bottom_up;
    r.cached_has_depth = has_depth;
  }
  if (r.desc.needs_feedback && color_tex) {
    r.last_feedback_frame = cur_frame;
    r.last_feedback_w = rw;
    r.last_feedback_h = rh;
    r.last_feedback_rev = cur_feedback_rev;
    r.last_feedback_time = s.now;
    const size_t budget = feedback_cache_budget_bytes();
    const size_t frame_bytes = (size_t)rw * rh * 4u;
    if (use_feedback_cache && s.dawn && budget >= frame_bytes) {
      if (DawnPass* copy = screen_shared_copy(s);
          copy && stage_wgpu_of(s, color_tex)) {
        // Evict stale-revision entries first when the document changed.
        if (!r.feedback_cache.empty() &&
            r.feedback_cache.begin()->second.doc_rev != cur_feedback_rev) {
          // Clear stale cache entries cleanly without losing last_feedback_*
          const int lf = r.last_feedback_frame;
          const uint32_t lfw = r.last_feedback_w, lfh = r.last_feedback_h;
          const uint64_t lfr = r.last_feedback_rev;
          const double lft = r.last_feedback_time;
          const bool r0 = r.gpu_out_ready[0], r1 = r.gpu_out_ready[1];
          worker_fx_clear_feedback_cache(r);
          r.last_feedback_frame = lf;
          r.last_feedback_w = lfw;
          r.last_feedback_h = lfh;
          r.last_feedback_rev = lfr;
          r.last_feedback_time = lft;
          r.gpu_out_ready[0] = r0;
          r.gpu_out_ready[1] = r1;
        }
        WorkerFxRun::FeedbackFrame recycled;
        auto existing = r.feedback_cache.find(cur_frame);
        if (existing != r.feedback_cache.end()) {
          if (existing->second.w == rw && existing->second.h == rh &&
              existing->second.wgpu) {
            recycled = std::move(existing->second);
            r.feedback_cache_bytes -= frame_bytes;
          } else {
            s.dawn->release_texture(existing->second.wgpu);
            r.feedback_cache_bytes -=
                (size_t)existing->second.w * existing->second.h * 4u;
          }
          r.feedback_cache.erase(existing);
        }
        // Recycle the oldest LRU GPU texture of matching dimensions to avoid
        // texture churn during long playback.
        while (!recycled.wgpu && r.feedback_cache_bytes + frame_bytes > budget &&
               !r.feedback_cache.empty()) {
          auto victim = r.feedback_cache.begin();
          for (auto it = r.feedback_cache.begin(); it != r.feedback_cache.end();
               ++it) {
            if (it->second.lru_tick < victim->second.lru_tick) victim = it;
          }
          const size_t vbytes = (size_t)victim->second.w * victim->second.h * 4u;
          if (victim->second.w == rw && victim->second.h == rh &&
              victim->second.wgpu) {
            recycled = std::move(victim->second);
          } else {
            s.dawn->release_texture(victim->second.wgpu);
          }
          r.feedback_cache_bytes =
              r.feedback_cache_bytes >= vbytes ? r.feedback_cache_bytes - vbytes
                                               : 0;
          r.feedback_cache.erase(victim);
        }
        if (!recycled.wgpu) {
          recycled.wgpu = s.dawn->create_texture(
              rw, rh, WGPUTextureFormat_RGBA8Unorm,
              WGPUTextureUsage_RenderAttachment |
                  WGPUTextureUsage_TextureBinding,
              "worker_feedback_cache");
        }
        if (recycled.wgpu) {
          WGPUTexture srcW = stage_wgpu_of(s, color_tex);
          copy->draw(*s.dawn, &srcW, 1, recycled.wgpu);
          recycled.w = rw;
          recycled.h = rh;
          recycled.premul = needs_premul;
          recycled.bottom_up = bottom_up;
          recycled.causal_sig = feedback_sig;
          recycled.doc_rev = cur_feedback_rev;
          recycled.lru_tick = ++r.feedback_lru_clock;
          r.feedback_cache[cur_frame] = std::move(recycled);
          r.feedback_cache_bytes += frame_bytes;
        }
      }
    }
  }
  composite_output(color_tex, needs_premul, bottom_up, has_depth, rw, rh);
}

bool worker_fx_analyze(const std::string& file, const std::string& payload_json,
                       std::string& result_json, std::string& error,
                       int timeout_ms) {
  const std::string path = worker_source_path(file);
  WorkerSpec spec;
  if (!find_spec_for(path, spec))
    return error = "no runner for file: " + path, false;

  rapidjson::Document payload_doc;
  const std::string raw_payload = payload_json.empty() ? "{}" : payload_json;
  if (payload_doc.Parse(raw_payload.c_str()).HasParseError()) {
    error = "invalid analyze payload JSON";
    return false;
  }
  rapidjson::StringBuffer req_sb;
  rapidjson::Writer<rapidjson::StringBuffer> req_wr(req_sb);
  req_wr.StartObject();
  req_wr.Key("op"), req_wr.String("analyze");
  req_wr.Key("payload");
  payload_doc.Accept(req_wr);
  req_wr.EndObject();
  const std::string req = req_sb.GetString();

  WorkerProc proc;
  // Analyze runs under the strict sandbox with zero writable paths.
  if (!start_and_handshake(proc, spec, path, "", error)) return false;

  if (!proc.write_line(req, timeout_ms)) {
    error = "failed writing analyze request";
    proc.stop();
    return false;
  }
  std::string resp;
  if (!proc.read_line(resp, timeout_ms)) {
    error = "analyze timed out";
    proc.stop();
    return false;
  }
  proc.write_line("{\"op\":\"quit\"}", 200);
  proc.stop();

  rapidjson::Document d;
  if (d.Parse(resp.c_str()).HasParseError() || !d.IsObject() ||
      !d.HasMember("ok") || !d["ok"].IsBool() || !d["ok"].GetBool()) {
    error = (d.IsObject() && d.HasMember("error") && d["error"].IsString())
                ? d["error"].GetString()
                : "analyze failed: " + resp;
    return false;
  }
  if (d.HasMember("result")) {
    rapidjson::StringBuffer sb;
    rapidjson::Writer<rapidjson::StringBuffer> wr(sb);
    d["result"].Accept(wr);
    result_json = sb.GetString();
  } else {
    result_json = "null";
  }
  return true;
}

std::string worker_fx_extensions() {
  const auto& specs = load_runners();
  std::set<std::string> exts;
  for (const auto& sp : specs) {
    for (const auto& e : sp.extensions) {
      const size_t dot = e.rfind('.');
      if (dot != std::string::npos && dot + 1 < e.size())
        exts.insert(e.substr(dot));
    }
  }
  std::string out;
  for (const auto& e : exts) {
    if (!out.empty()) out.push_back(' ');
    out += e;
  }
  return out;
}

std::string worker_fx_status_json() {
  const auto& specs = load_runners();
  // Snapshot active pooled daemon counts & PIDs grouped by runner id without
  // holding pool.mu across io_mu or racing with daemon_rpc on WorkerProc.
  std::vector<std::pair<std::string, std::shared_ptr<WorkerDaemon>>> snapshot;
  {
    auto& pool = daemon_pool();
    std::lock_guard<std::mutex> lk(pool.mu);
    snapshot.reserve(pool.daemons.size());
    for (const auto& [key, d] : pool.daemons) snapshot.emplace_back(key, d);
  }
  std::map<std::string, std::vector<int>> pids_by_id;
  std::vector<std::pair<std::string, std::shared_ptr<WorkerDaemon>>> dead;
  for (const auto& [key, d] : snapshot) {
    if (!d) {
      dead.emplace_back(key, d);
      continue;
    }
    if (std::unique_lock<std::mutex> dlk(d->io_mu, std::try_to_lock);
        dlk.owns_lock()) {
      d->sync_proc_state_locked();
    }
    if (!d->is_alive()) {
      dead.emplace_back(key, d);
      continue;
    }
    const size_t sep = key.find('|');
    const std::string rid = sep == std::string::npos ? key : key.substr(0, sep);
    pids_by_id[rid].push_back(d->pid());
  }
  if (!dead.empty()) {
    auto& pool = daemon_pool();
    std::lock_guard<std::mutex> lk(pool.mu);
    for (const auto& [key, d] : dead) {
      if (auto it = pool.daemons.find(key);
          it != pool.daemons.end() && it->second == d) {
        pool.daemons.erase(it);
      }
    }
  }
  // Include live non-multiplex runners (e.g. python, blender).
  {
    std::vector<std::shared_ptr<WorkerFxRun>> liveRuns;
    {
      auto& reg = active_runs();
      std::lock_guard<std::mutex> lk(reg.mu);
      for (auto it = reg.runs.begin(); it != reg.runs.end();) {
        if (auto sp = it->lock()) {
          liveRuns.push_back(std::move(sp));
          ++it;
        } else {
          it = reg.runs.erase(it);
        }
      }
    }
    for (const auto& r : liveRuns) {
      if (!r->spec.multiplex && r->proc.alive() && !r->spec.id.empty()) {
        pids_by_id[r->spec.id].push_back(r->proc.pid());
      }
    }
  }
  std::map<std::string, std::string> overrides_copy;
  {
    std::lock_guard<std::mutex> lk(runtime_override_mu());
    overrides_copy = runtime_overrides();
  }
  rapidjson::StringBuffer sb;
  rapidjson::Writer<rapidjson::StringBuffer> wr(sb);
  wr.StartArray();
  for (const auto& sp : specs) {
    const std::string exe = resolve_runtime_exe(sp);
    const auto pit = pids_by_id.find(sp.id);
    const int active = pit == pids_by_id.end() ? 0 : (int)pit->second.size();
    const char* state = active > 0    ? "running"
                        : !exe.empty() ? "ready"
                                       : "missing";
    wr.StartObject();
    wr.Key("id"), wr.String(sp.id.c_str());
    wr.Key("state"), wr.String(state);
    wr.Key("executable"), wr.String(exe.c_str());
    wr.Key("env"), wr.String(sp.env_var.c_str());
    wr.Key("override"),
        wr.String(overrides_copy.count(sp.id) ? overrides_copy[sp.id].c_str()
                                              : "");
    wr.Key("multiplex"), wr.Bool(sp.multiplex);
    wr.Key("activeCount"), wr.Int(active);
    wr.Key("pids"), wr.StartArray();
    if (pit != pids_by_id.end()) {
      for (int p : pit->second) wr.Int(p);
    }
    wr.EndArray();
    wr.Key("extensions"), wr.StartArray();
    for (const auto& ext : sp.extensions) wr.String(ext.c_str());
    wr.EndArray();
    wr.EndObject();
  }
  wr.EndArray();
  return sb.GetString();
}

int worker_fx_stop(const std::string& runner_id) {
  std::vector<std::shared_ptr<WorkerDaemon>> to_stop;
  {
    auto& pool = daemon_pool();
    std::lock_guard<std::mutex> lk(pool.mu);
    for (auto it = pool.daemons.begin(); it != pool.daemons.end();) {
      const size_t sep = it->first.find('|');
      const std::string rid =
          sep == std::string::npos ? it->first : it->first.substr(0, sep);
      if (runner_id.empty() || rid == runner_id) {
        if (it->second) to_stop.push_back(std::move(it->second));
        it = pool.daemons.erase(it);
      } else {
        ++it;
      }
    }
  }
  for (const auto& d : to_stop) {
    std::lock_guard<std::mutex> io_lk(d->io_mu);
    d->stop_locked();
  }
  int stopped = (int)to_stop.size();
  // Also stop live non-multiplex worker runs matching runner_id.
  std::vector<std::shared_ptr<WorkerFxRun>> runs_to_stop;
  {
    auto& reg = active_runs();
    std::lock_guard<std::mutex> lk(reg.mu);
    for (auto it = reg.runs.begin(); it != reg.runs.end();) {
      if (auto sp = it->lock()) {
        if (runner_id.empty() || sp->spec.id == runner_id)
          runs_to_stop.push_back(std::move(sp));
        ++it;
      } else {
        it = reg.runs.erase(it);
      }
    }
  }
  for (const auto& r : runs_to_stop) {
    if (!r->spec.multiplex && r->proc.alive()) {
      r->proc.stop();
      ++stopped;
    }
  }
  return stopped;
}

void worker_fx_set_override(const std::string& runner_id,
                            const std::string& exe_path) {
  if (runner_id.empty()) return;
  {
    std::lock_guard<std::mutex> lk(runtime_override_mu());
    if (exe_path.empty())
      runtime_overrides().erase(runner_id);
    else
      runtime_overrides()[runner_id] = exe_path;
  }
  // Stop existing daemons for this runner so the new binary takes effect.
  worker_fx_stop(runner_id);
  ++files_changed();
}

}  // namespace motolii
