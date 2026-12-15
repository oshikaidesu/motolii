// External expression worker host: loads runners.json from shelves/runners/,
// runs persistent subprocesses with mmap RGBA(+Depth) + SharedImage GPU surfaces.
#include "community/worker/worker_fx.h"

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

namespace motolii {
namespace {

constexpr int kStartTimeoutMs = 15000;
constexpr int kRenderTimeoutMs = 5000;

using JsonWriter = rapidjson::Writer<rapidjson::StringBuffer>;

bool env_nonneg_long(const char* name, long& out) {
  const char* env = std::getenv(name);
  if (!env || !*env) return false;
  char* end = nullptr;
  const long v = std::strtol(env, &end, 10);
  if (end == env || v < 0) return false;
  out = v;
  return true;
}

int worker_render_timeout_ms(bool exporting, const std::string& spec_id = "") {
  if (long v = 0; env_nonneg_long("MOTOLII_WORKER_TIMEOUT_MS", v))
    return v == 0 ? 3600000 : (int)v;
  if (spec_id == "blender") return exporting ? 120000 : 30000;
  return exporting ? 60000 : kRenderTimeoutMs;
}

bool parse_json_obj(const std::string& s, rapidjson::Document& d) {
  return !d.Parse(s.c_str()).HasParseError() && d.IsObject();
}

bool json_bool(const rapidjson::Value& v, const char* k, bool def = false) {
  return (v.IsObject() && v.HasMember(k) && v[k].IsBool()) ? v[k].GetBool() : def;
}

std::string json_str(const rapidjson::Value& v, const char* k, const char* def = "") {
  return (v.IsObject() && v.HasMember(k) && v[k].IsString()) ? v[k].GetString() : def;
}

double json_num(const rapidjson::Value& v, const char* k, double def = 0.0) {
  return (v.IsObject() && v.HasMember(k) && v[k].IsNumber()) ? v[k].GetDouble() : def;
}

uint64_t json_u64(const rapidjson::Value& v, const char* k, uint64_t def = 0) {
  return (v.IsObject() && v.HasMember(k) && v[k].IsUint64()) ? v[k].GetUint64() : def;
}

std::vector<std::string> json_str_vec(const rapidjson::Value& v, const char* k,
                                      bool lower = false) {
  std::vector<std::string> out;
  if (!v.IsObject() || !v.HasMember(k) || !v[k].IsArray()) return out;
  for (const auto& e : v[k].GetArray())
    if (e.IsString()) out.push_back(lower ? ascii_lower(e.GetString()) : e.GetString());
  return out;
}

std::string json_error(const rapidjson::Value& v, const std::string& fallback) {
  return (v.IsObject() && v.HasMember("error") && v["error"].IsString())
             ? std::string(v["error"].GetString())
             : fallback;
}

void write_kv_finite(JsonWriter& wr, const char* k, double v, double def = 0.0) {
  wr.Key(k), wr.Double(std::isfinite(v) ? v : def);
}

template <typename T>
void write_num_array(JsonWriter& wr, const char* k, const T* ptr, size_t n) {
  wr.Key(k), wr.StartArray();
  for (size_t i = 0; i < n; ++i)
    wr.Double(std::isfinite((double)ptr[i]) ? (double)ptr[i] : 0.0);
  wr.EndArray();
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

std::filesystem::path canonical_or_raw(const std::filesystem::path& p) {
  std::error_code ec;
  const auto canon = std::filesystem::weakly_canonical(p, ec);
  return (!ec && !canon.empty()) ? canon : p;
}

const std::vector<WorkerSpec>& load_runners() {
  static std::mutex mu;
  static int seen = -1;
  static std::vector<WorkerSpec> specs;
  std::lock_guard<std::mutex> hold(mu);
  if (!doc_folder_moved(seen)) return specs;
  specs.clear();

  std::map<std::string, WorkerSpec> by_id;
  // Load runners.json strictly from Motolii's bundled shelves/runners/ so projects cannot hijack commands.
  const auto folders = doc_folders("runners");
  if (!folders.empty()) {
    const auto& folder = folders.front();
    const auto cfg = folder / "runners.json";
    std::error_code ec;
    if (std::filesystem::is_regular_file(cfg, ec)) {
      rapidjson::Document d;
      if (parse_json_obj(read_text(cfg), d) && d.HasMember("runners") && d["runners"].IsArray()) {
        for (const auto& item : d["runners"].GetArray()) {
          if (!item.IsObject()) continue;
          WorkerSpec sp;
          sp.id = json_str(item, "id");
          if (const std::string sc = json_str(item, "script"); !sc.empty()) {
            std::filesystem::path p(sc);
            if (p.is_relative()) p = folder / p;
            sp.script = p.generic_string();
          }
          sp.env_var = json_str(item, "env");
          sp.extensions = json_str_vec(item, "extensions", true);
          sp.commands = json_str_vec(item, "commands");
          sp.args = json_str_vec(item, "args");
          sp.multiplex = json_bool(item, "multiplex", sp.multiplex);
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
  const std::string lower = ascii_lower(worker_source_path(file));
  for (const auto& sp : load_runners()) {
    for (const auto& ext : sp.extensions) {
      if (lower.size() > ext.size() &&
          lower.compare(lower.size() - ext.size(), ext.size(), ext) == 0)
        return out = sp, true;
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
  if (const auto out_dir = doc_engine("out"); !out_dir.empty())
    dirs.push_back(out_dir.generic_string());
  if (const char* env_path = std::getenv("PATH"); env_path && *env_path) {
#ifdef _WIN32
    const char sep = ';';
#else
    const char sep = ':';
#endif
    std::stringstream ss(env_path);
    for (std::string dir; std::getline(ss, dir, sep);)
      if (!dir.empty()) dirs.push_back(dir);
  }
#ifndef _WIN32
  dirs.insert(dirs.end(), {"/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"});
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
    // Bypass /usr/bin/python3 xcrun shim so Seatbelt (fork denied) runs framework python3 directly.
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
  {
    std::lock_guard<std::mutex> lk(runtime_override_mu());
    if (const auto it = runtime_overrides().find(spec.id);
        it != runtime_overrides().end() && !it->second.empty()) {
      if (const std::string found = find_in_path(it->second); !found.empty())
        return resolve_mac_python_shim(found);
    }
  }
  if (!spec.env_var.empty()) {
    if (const char* env = std::getenv(spec.env_var.c_str()); env && *env) {
      if (const std::string found = find_in_path(env); !found.empty())
        return resolve_mac_python_shim(found);
    }
  }
  for (const auto& cmd : spec.commands) {
    if (const std::string found = find_in_path(cmd); !found.empty())
      return resolve_mac_python_shim(found);
  }
  return "";
}

void push_unique_paths(std::vector<std::string>& out, const std::filesystem::path& p) {
  if (p.empty()) return;
  auto add = [&](const std::string& s) {
    if (!s.empty() && std::find(out.begin(), out.end(), s) == out.end()) out.push_back(s);
  };
  add(p.generic_string());
  add(canonical_or_raw(p).generic_string());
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
  argv.insert(argv.end(), spec.args.begin(), spec.args.end());

#ifdef __APPLE__
  if (spec.id == "python") {
    // macOS Python.framework launchers exec Resources/Python.app/Contents/MacOS/Python.
    const std::string s = canonical_or_raw(exe).generic_string();
    if (const size_t pos = s.find(".framework"); pos != std::string::npos)
      push_unique_paths(policy.allow_exec, s.substr(0, pos + 10));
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
      if (!fw_ec && canon_out.filename() == "out" && engine_dir.filename() == "engine" &&
          res_dir.filename() == "Resources" && contents_dir.filename() == "Contents" &&
          contents_dir.parent_path().extension() == ".app") {
        const auto expected_fw = contents_dir / "Frameworks";
        const auto bundle_fw = std::filesystem::weakly_canonical(expected_fw, fw_ec);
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
    for (const auto& r : policy.allow_read) argv.push_back("--allow-fs-read=" + r);
    for (const auto& w : policy.allow_write) {
      argv.push_back("--allow-fs-read=" + w);
      argv.push_back("--allow-fs-write=" + w);
    }
  }

  if (spec.id == "blender") {
    // Allow Blender to read/map its bundle dylibs while confining writes to shm_dir.
    const std::filesystem::path exePath = canonical_or_raw(exe);
    std::filesystem::path bundleRoot = exePath.parent_path();
#ifdef __APPLE__
    for (auto p = exePath; !p.empty() && p != p.parent_path(); p = p.parent_path()) {
      if (p.extension() == ".app") {
        bundleRoot = p;
        break;
      }
    }
#endif
    push_unique_paths(policy.allow_read, bundleRoot);
    push_unique_paths(policy.allow_dylib, bundleRoot);
#ifdef __APPLE__
    // MTLCompilerService needs sandbox extensions for Blender's bundle and cache dir.
    push_unique_paths(policy.allow_issue_ext, bundleRoot);
    char cache_buf[PATH_MAX];
    const size_t n = ::confstr(_CS_DARWIN_USER_CACHE_DIR, cache_buf, sizeof(cache_buf));
    if (n > 0 && n < sizeof(cache_buf)) {
      std::error_code ec;
      const auto metal_cache =
          std::filesystem::path(cache_buf) / "org.blenderfoundation.blender";
      std::filesystem::create_directories(metal_cache, ec);
      push_unique_paths(policy.allow_write, metal_cache);
      push_unique_paths(policy.allow_issue_ext, metal_cache);
    }
#endif
    if (!shm_dir.empty()) {
      const std::string shm = canonical_or_raw(shm_dir).generic_string();
      policy.env["HOME"] = policy.env["TMPDIR"] = policy.env["BLENDER_USER_CONFIG"] =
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
  if (!parse_json_obj(json_line, d)) return desc.error = "invalid describe JSON", desc;
  if (!json_bool(d, "ok")) return desc.error = json_error(d, "describe failed"), desc;
  desc.ok = true;
  const std::string title = json_str(d, "title");
  desc.title = title.empty() ? fallback_title : title;

  struct BoolFlag {
    const char* key;
    bool WorkerDescribe::* field;
  };
  static constexpr BoolFlag kFlags[] = {
      {"needsInput", &WorkerDescribe::needs_input},
      {"needsDepth", &WorkerDescribe::needs_depth},
      {"outputsDepth", &WorkerDescribe::outputs_depth},
      {"needsCamera", &WorkerDescribe::needs_camera},
      {"needsMesh", &WorkerDescribe::needs_mesh},
      {"needsAudio", &WorkerDescribe::needs_audio},
      {"needsScene", &WorkerDescribe::needs_scene},
      {"needsFeedback", &WorkerDescribe::needs_feedback},
      {"supportsAnalyze", &WorkerDescribe::supports_analyze},
      {"supportsGpuSurface", &WorkerDescribe::supports_gpu_surface},
  };
  for (const auto& f : kFlags)
    desc.*(f.field) = json_bool(d, f.key, desc.*(f.field));
  if (d.HasMember("feedbackWindow") && d["feedbackWindow"].IsNumber())
    desc.feedback_window = std::max(0, (int)std::llround(d["feedbackWindow"].GetDouble()));

  if (d.HasMember("params") && d["params"].IsArray()) {
    for (const auto& item : d["params"].GetArray()) {
      if (!item.IsObject() || !item.HasMember("name") || !item["name"].IsString()) continue;
      ScriptParameter p;
      p.kind = json_str(item, "kind", "track");
      p.name = item["name"].GetString();
      p.label = json_str(item, "label", p.name.c_str());
      if (p.kind == "track" || p.kind == "number") {
        p.kind = "track";
        p.low = json_num(item, "min", 0.0);
        p.high = json_num(item, "max", 1.0);
        p.usual = json_num(item, "default", p.low);
        p.step = json_num(item, "step", 0.0);
      } else if (p.kind == "check" || p.kind == "bool") {
        p.kind = "check", p.low = 0.0, p.high = 1.0;
        if (item.HasMember("default") && item["default"].IsBool())
          p.usual = item["default"].GetBool() ? 1.0 : 0.0;
        else if (item.HasMember("default") && item["default"].IsNumber())
          p.usual = item["default"].GetDouble() != 0.0 ? 1.0 : 0.0;
        else
          p.usual = 0.0;
      } else if (p.kind == "color") {
        std::string hex = json_str(item, "default", "ffffff");
        if (!hex.empty() && hex[0] == '#') hex.erase(0, 1);
        const unsigned rgb =
            hex.size() == 6 ? (unsigned)std::strtoul(hex.c_str(), nullptr, 16) : 0xffffffu;
        static constexpr const char* kSuf[3] = {"_r", "_g", "_b"};
        static constexpr const char* kLbl[3] = {" R", " G", " B"};
        for (int i = 0; i < 3; ++i) {
          ScriptParameter c;
          c.kind = "track";
          c.name = p.name + kSuf[i];
          c.label = p.label + kLbl[i];
          c.low = 0.0, c.high = 255.0, c.step = 1.0;
          c.usual = (double)((rgb >> (16 - 8 * i)) & 255);
          desc.params.push_back(std::move(c));
        }
        continue;
      } else if (p.kind == "select") {
        std::string words;
        int count = 0;
        for (std::string tok : json_str_vec(item, "choices")) {
          for (char& c : tok)
            if (std::isspace((unsigned char)c)) c = '_';
          if (tok.empty()) continue;
          if (!words.empty()) words.push_back(' ');
          words += tok;
          ++count;
        }
        p.low = 0.0, p.high = (double)std::max(0, count - 1);
        p.usual = json_num(item, "default", 0.0);
        p.words = std::move(words);
      }
      desc.params.push_back(std::move(p));
    }
  }
  if (desc.outputs_depth &&
      std::none_of(desc.params.begin(), desc.params.end(),
                   [](const ScriptParameter& p) { return p.name == "z_merge"; })) {
    ScriptParameter zm;
    zm.kind = "check", zm.name = "z_merge", zm.label = "Z-Merge Depth";
    zm.low = 0.0, zm.high = 1.0, zm.usual = 1.0;
    desc.params.push_back(std::move(zm));
  }
  return desc;
}

bool start_and_handshake(WorkerProc& proc, const WorkerSpec& spec,
                         const std::string& script_path, const std::string& shm_dir,
                         std::string& error) {
  std::vector<std::string> argv;
  WorkerLaunchPolicy policy;
  if (!build_launch(spec, script_path, shm_dir, argv, policy))
    return error = "runtime not found for worker '" + spec.id + "'", false;
  if (!proc.start(argv, &policy))
    return error = "failed to start worker '" + spec.id + "'", false;
  std::string banner;
  if (!proc.read_line(banner, kStartTimeoutMs))
    return proc.stop(), error = "worker '" + spec.id + "' did not send ready banner", false;
  rapidjson::Document d;
  if (!parse_json_obj(banner, d) || !json_bool(d, "ok"))
    return proc.stop(), error = "worker '" + spec.id + "' failed startup: " + banner, false;
  return true;
}

int64_t steady_now_ns() {
  return std::chrono::steady_clock::now().time_since_epoch().count();
}

// Per-(runner, canonical script directory) persistent sandboxed daemon; proc I/O serialized by io_mu.
struct WorkerDaemon {
  std::string key;
  std::string shm_dir;
  WorkerProc proc;
  std::mutex io_mu;
  std::atomic<int> refs{0};
  std::atomic<int64_t> last_used_ns{steady_now_ns()};
  std::atomic<bool> cached_alive{false};
  std::atomic<int> cached_pid{-1};

  bool is_alive() const { return cached_alive.load(std::memory_order_acquire); }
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
  JsonWriter wr(sb);
  wr.StartObject();
  wr.Key("op"), wr.String(op);
  if (!instance_id.empty()) wr.Key("instance"), wr.String(instance_id.c_str());
  if (!script_path.empty()) wr.Key("script"), wr.String(script_path.c_str());
  wr.EndObject();
  return sb.GetString();
}

std::string daemon_scope_key(const WorkerSpec& spec, const std::string& script_path) {
  return spec.id + "|" +
         canonical_or_raw(std::filesystem::path(script_path).parent_path()).generic_string();
}

std::string runner_id_from_key(const std::string& key) {
  const size_t sep = key.find('|');
  return sep == std::string::npos ? key : key.substr(0, sep);
}

struct WorkerDaemonPool {
  std::mutex mu;
  std::map<std::string, std::shared_ptr<WorkerDaemon>> daemons;

  ~WorkerDaemonPool() {
    std::map<std::string, std::shared_ptr<WorkerDaemon>> doomed;
    std::lock_guard<std::mutex> lk(mu);
    doomed.swap(daemons);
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
          it->second->last_used_ns.store(steady_now_ns(), std::memory_order_relaxed);
          return it->second;
        }
        evicted.push_back(std::move(it->second));
        daemons.erase(it);
      }
      constexpr size_t kMaxDaemons = 8;
      while (daemons.size() >= kMaxDaemons) {
        auto oldest = daemons.end();
        for (auto it = daemons.begin(); it != daemons.end(); ++it) {
          if (it->second->refs.load() == 0 &&
              (oldest == daemons.end() ||
               it->second->last_used_ns.load(std::memory_order_relaxed) <
                   oldest->second->last_used_ns.load(std::memory_order_relaxed)))
            oldest = it;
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
  reg.runs.erase(std::remove_if(reg.runs.begin(), reg.runs.end(),
                                [](const auto& w) { return w.expired(); }),
                 reg.runs.end());
  reg.runs.push_back(r);
}

std::vector<std::shared_ptr<WorkerFxRun>> snapshot_live_runs(
    const std::string& runner_id = "") {
  std::vector<std::shared_ptr<WorkerFxRun>> out;
  auto& reg = active_runs();
  std::lock_guard<std::mutex> lk(reg.mu);
  for (auto it = reg.runs.begin(); it != reg.runs.end();) {
    if (auto sp = it->lock()) {
      if (runner_id.empty() || sp->spec.id == runner_id) out.push_back(std::move(sp));
      ++it;
    } else {
      it = reg.runs.erase(it);
    }
  }
  return out;
}

void evict_and_stop_daemon(const std::shared_ptr<WorkerDaemon>& d) {
  if (!d) return;
  {
    auto& pool = daemon_pool();
    std::lock_guard<std::mutex> lk(pool.mu);
    if (auto it = pool.daemons.find(d->key); it != pool.daemons.end() && it->second == d)
      pool.daemons.erase(it);
  }
  std::lock_guard<std::mutex> io_lk(d->io_mu);
  d->stop_locked();
}

bool daemon_rpc(const std::shared_ptr<WorkerDaemon>& d, const std::string& req,
                std::string& resp, int timeout_ms) {
  if (!d) return false;
  std::lock_guard<std::mutex> lk(d->io_mu);
  if (!d->proc.alive()) return d->sync_proc_state_locked(), false;
  d->last_used_ns.store(steady_now_ns(), std::memory_order_relaxed);
  if (!d->proc.write_line(req, timeout_ms) || !d->proc.read_line(resp, timeout_ms))
    return d->stop_locked(), false;
  return true;
}

bool worker_rpc(WorkerFxRun& r, const std::string& req, std::string& resp, int timeout_ms) {
  if (r.spec.multiplex) {
    if (!daemon_rpc(std::static_pointer_cast<WorkerDaemon>(r.daemon), req, resp, timeout_ms))
      return r.daemon_ready = false, false;
    return true;
  }
  if (!r.proc.write_line(req, timeout_ms) || !r.proc.read_line(resp, timeout_ms))
    return r.proc.stop(), false;
  return true;
}

// Stops and detaches worker after protocol corruption so queued replies cannot desync future frames.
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

void reset_run_caches(WorkerFxRun& r, int fc, long long st) {
  r.seen = fc;
  r.stamp = st;
  r.stuck.reset();
  r.cached_sig.clear();
  r.cached_color_wgpu = nullptr;
  worker_fx_clear_feedback_cache(r);
}

bool ensure_worker_ready(WorkerFxRun& r, std::string& error) {
  const int fc = files_changed().load();
  const long long st = file_mtime_ns(r.file);
  const std::string fallback = std::filesystem::path(r.file).stem().generic_string();
  auto op_req = [&](const char* op) {
    return r.spec.multiplex ? json_simple_op(op, r.multiplex_inst_id, r.file)
                            : json_simple_op(op, "");
  };

  auto cur_d = r.spec.multiplex ? std::static_pointer_cast<WorkerDaemon>(r.daemon) : nullptr;
  const bool alive =
      r.spec.multiplex ? (cur_d && cur_d->is_alive() && r.daemon_ready) : r.proc.alive();

  if (!alive) {
    if (r.spec.multiplex) {
      if (cur_d) cur_d->refs.fetch_sub(1), r.daemon.reset(), cur_d.reset();
      auto next_d = daemon_pool().acquire(r.spec, r.file, error);
      if (!next_d) return false;
      next_d->refs.fetch_add(1);
      r.daemon = next_d;
      if (r.multiplex_inst_id.empty()) r.multiplex_inst_id = next_multiplex_id();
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
      if (!start_and_handshake(r.proc, r.spec, r.file, r.shm_dir, error)) return false;
      r.last_worker_pid = r.proc.pid();
    }

    std::string line;
    if (!worker_rpc(r, op_req("describe"), line, kStartTimeoutMs))
      return error = "worker describe timed out", false;
    rapidjson::Document probe;
    const bool bad_json = !parse_json_obj(line, probe);
    r.desc = parse_describe_json(line, fallback);
    if (!r.desc.ok) {
      if (bad_json) discard_worker(r);
      else if (!r.spec.multiplex) r.proc.stop();
      return error = r.desc.error, false;
    }
    if (r.spec.multiplex) r.daemon_ready = true;
    reset_run_caches(r, fc, st);
    return true;
  }

  if (r.seen != fc && st != r.stamp) {
    ++r.reload_gen;
    reset_run_caches(r, fc, st);
    std::string line;
    if (!worker_rpc(r, op_req("reload"), line, kStartTimeoutMs))
      return ensure_worker_ready(r, error);
    rapidjson::Document probe;
    if (!parse_json_obj(line, probe)) {
      discard_worker(r);
      return ensure_worker_ready(r, error);
    }
    if (WorkerDescribe next = parse_describe_json(line, fallback); next.ok)
      r.desc = std::move(next);
  }
  return true;
}

void ensure_wgpu_texture(DawnHost& dawn, WGPUTexture& tex, uint32_t& tw, uint32_t& th,
                         uint32_t w, uint32_t h, WGPUTextureFormat fmt,
                         WGPUTextureUsage usage, const char* label) {
  if (tex && tw == w && th == h) return;
  dawn.release_texture(tex);
  tex = dawn.create_texture(w, h, fmt, usage, label);
  tw = w;
  th = h;
}

void upload_wgpu_texture(Stage& s, WGPUTexture tex, const void* data, size_t bytes,
                         uint32_t bytes_per_row, uint32_t w, uint32_t h) {
  WGPUTexelCopyTextureInfo dst{};
  dst.texture = tex;
  WGPUTexelCopyBufferLayout layout{};
  layout.bytesPerRow = bytes_per_row;
  layout.rowsPerImage = h;
  const WGPUExtent3D ext{w, h, 1};
  wgpuQueueWriteTexture(s.dawn_queue(), &dst, data, bytes, &layout, &ext);
}

DawnPass* ensure_worker_pass(Stage& s, const char* cache_key, const char* name,
                             const char* wgsl, int textures,
                             const DawnPassOptions& opts = {}) {
  auto& slot = screen_cache(s).workerScreens[cache_key];
  if (!slot) {
    std::string why;
    slot = DawnPass::create(*s.dawn, name, wgsl, textures, 16, opts, &why);
    if (!slot) std::fprintf(stderr, "%s shader failed: %s\n", name, why.c_str());
  }
  return slot.get();
}

bool read_texture_to_shm(Stage& s, WorkerFxRun& r, WGPUTexture srcW, uint32_t w,
                         uint32_t h, uint8_t* dst, size_t dst_bytes) {
  if (!srcW || !s.dawn || !w || !h || dst_bytes < (size_t)w * h * 4) return false;
  DawnPass* copy = screen_shared_copy(s);
  if (!copy) return false;
  ensure_wgpu_texture(*s.dawn, r.read_wgpu, r.read_w, r.read_h, w, h,
                      WGPUTextureFormat_RGBA8Unorm,
                      WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_CopySrc,
                      "worker_read");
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

// Packs Filament reversed-Z depth (`near / viewZ`) into BGRA8: R=linear(0..10m), G/B=revZ, A=hit.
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
  // Read pre-desk_lay projection (`s.desk.was`) when Stage pan/zoom is active.
  auto* cam = s.camera ? s.camera : s.film;
  if (!cam) return out;
  const filament::math::mat4 view = stage_cam_view(cam);
  const filament::math::mat4 proj = s.desk.active ? s.desk.was : stage_cam_proj(cam);
  for (int c = 0; c < 4; ++c)
    for (int r = 0; r < 4; ++r)
      out.view[c * 4 + r] = view[c][r], out.proj[c * 4 + r] = proj[c][r];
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
  out.near_plane = stage_cam_near(cam);
  out.far_plane = stage_cam_far(cam);
  out.orthographic =
      std::fabs(proj[2][3]) < 1e-6 && std::fabs(proj[3][3] - 1.0) < 1e-4;
  out.shift[0] = out.orthographic ? -proj[3][0] : -proj[2][0];
  out.shift[1] = out.orthographic ? -proj[3][1] : -proj[2][1];
  const double fy = std::fabs(proj[1][1]), fx = std::fabs(proj[0][0]);
  if (fy > 1e-6) {
    if (out.orthographic) out.ortho_height = 2.0 / fy;
    else out.fov_deg = 2.0 * std::atan(1.0 / fy) * (180.0 / 3.14159265358979323846);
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

void destroy_shared_slot(WorkerFxRun::SharedSlot& slot) {
  slot.image.reset();
  slot.ext_id = 0;
  slot.ext_name.clear();
}

bool allocate_shared_slot(Stage& s, WorkerFxRun::SharedSlot& slot, uint32_t w, uint32_t h) {
  if (!s.dawn || w == 0 || h == 0) return false;
  if (slot.valid() && slot.image->width() == w && slot.image->height() == h &&
      slot.image->begin_dawn(true) != nullptr)
    return true;
  destroy_shared_slot(slot);
  auto img = SharedImage::create(*s.dawn, w, h, SharedImageFormat::BGRA8);
  if (!img || !img->begin_dawn(true)) return false;
  slot.ext_id = img->external_id();
  slot.ext_name = img->external_name();
  slot.image = std::move(img);
  return true;
}

bool import_shared_slot(Stage& s, WorkerFxRun::SharedSlot& slot, const std::string& kind,
                        uint64_t id, const std::string& name) {
  if (!s.dawn) return false;
  if (kind == "iosurface") {
    if (!id) return false;
    if (slot.valid() && slot.ext_id == id) return slot.image->begin_dawn(true) != nullptr;
  } else if (kind == "dxgi") {
    if (name.empty()) return false;
    if (slot.valid() && slot.ext_name == name)
      return slot.image->begin_dawn(true) != nullptr;
  } else {
    return false;
  }
  destroy_shared_slot(slot);
  auto img = kind == "dxgi" ? SharedImage::import_external(*s.dawn, name)
                            : SharedImage::import_external(*s.dawn, id);
  if (!img || !img->begin_dawn(true)) return false;
  slot.image = std::move(img);
  slot.ext_id = id;
  slot.ext_name = name;
  return true;
}

void write_gpu_surface_json(JsonWriter& wr, const char* key, const SharedImage& img,
                            bool premultiplied) {
  wr.Key(key), wr.StartObject();
  wr.Key("kind"), wr.String(img.external_kind());
  if (img.external_id() != 0) wr.Key("id"), wr.Uint64(img.external_id());
  if (!img.external_name().empty()) wr.Key("name"), wr.String(img.external_name().c_str());
  wr.Key("width"), wr.Uint(img.width());
  wr.Key("height"), wr.Uint(img.height());
  wr.Key("bytesPerRow"), wr.Uint(img.bytes_per_row());
  wr.Key("format"),
      wr.String(img.format() == SharedImageFormat::RGBA16F ? "rgba16f" : "bgra8");
  wr.Key("premultiplied"), wr.Bool(premultiplied);
  wr.EndObject();
}

bool has_external_surface(const SharedImage* img) {
  return img && (img->external_id() != 0 || !img->external_name().empty());
}

// Releases Dawn SharedTextureMemory across worker IPC and re-acquires on every exit path.
struct ExternalGpuHandoff {
  std::vector<SharedImage*> images;

  void release_for_ipc(SharedImage* img) {
    if (!has_external_surface(img)) return;
    if (std::find(images.begin(), images.end(), img) != images.end()) return;
    img->end_dawn();
    images.push_back(img);
  }
  void reacquire_all() {
    for (SharedImage* img : images) img->begin_dawn(true);
    images.clear();
  }
  ~ExternalGpuHandoff() { reacquire_all(); }
};

struct RenderReqArgs {
  uint32_t w = 0, h = 0;
  double time_sec = 0.0, duration_sec = 0.0;
  int frame = 0;
  double fps = 60.0;
  std::string shm_path;
  size_t shm_size = 0, in_offset = 0, out_offset = 0;
  int64_t depth_out_offset = -1;
  bool has_input = false;
  const WorkerCamera* cam = nullptr;
  const std::map<std::string, double>* params = nullptr;
  const SharedImage* gpu_in = nullptr;
  const SharedImage* gpu_out = nullptr;
  const SharedImage* gpu_depth_in = nullptr;
  const WorkerMeshWire* mesh = nullptr;
  std::string instance_id, script_path;
  const SharedImage* gpu_prev = nullptr;
  bool feedback_reset = false;
  const WorkerAudioInput* audio = nullptr;
  const std::vector<Stage::SceneBody>* scene_bodies = nullptr;
};

std::string build_render_request(const RenderReqArgs& a) {
  rapidjson::StringBuffer sb;
  JsonWriter wr(sb);
  wr.StartObject();
  wr.Key("op"), wr.String("render");
  if (!a.instance_id.empty()) wr.Key("instance"), wr.String(a.instance_id.c_str());
  if (!a.script_path.empty()) wr.Key("script"), wr.String(a.script_path.c_str());
  wr.Key("width"), wr.Uint(a.w);
  wr.Key("height"), wr.Uint(a.h);
  wr.Key("time"), wr.Double(a.time_sec);
  wr.Key("duration"), wr.Double(a.duration_sec);
  wr.Key("frame"), wr.Int(a.frame);
  wr.Key("fps"), wr.Double(a.fps);
  wr.Key("shmPath"), wr.String(a.shm_path.c_str());
  wr.Key("shmSize"), wr.Uint64((uint64_t)a.shm_size);
  wr.Key("inOffset"), wr.Uint64((uint64_t)a.in_offset);
  wr.Key("outOffset"), wr.Uint64((uint64_t)a.out_offset);
  wr.Key("depthOutOffset"), wr.Int64(a.depth_out_offset);
  wr.Key("hasInput"), wr.Bool(a.has_input);
  if (has_external_surface(a.gpu_in)) write_gpu_surface_json(wr, "gpuIn", *a.gpu_in, true);
  if (has_external_surface(a.gpu_depth_in))
    write_gpu_surface_json(wr, "gpuDepthIn", *a.gpu_depth_in, false);
  if (has_external_surface(a.gpu_prev))
    write_gpu_surface_json(wr, "gpuPrev", *a.gpu_prev, false);
  if (a.feedback_reset) wr.Key("feedbackReset"), wr.Bool(true);
  if (has_external_surface(a.gpu_out)) write_gpu_surface_json(wr, "gpuOut", *a.gpu_out, true);
  if (a.mesh && a.mesh->vertex_count > 0 && !a.mesh->shm_path.empty()) {
    wr.Key("mesh"), wr.StartObject();
    wr.Key("shmPath"), wr.String(a.mesh->shm_path.c_str());
    wr.Key("version"), wr.Uint64(a.mesh->version);
    wr.Key("vertexCount"), wr.Uint(a.mesh->vertex_count);
    wr.Key("indexCount"), wr.Uint(a.mesh->index_count);
    write_num_array(wr, "model", a.mesh->model, 16);
    wr.EndObject();
  }
  if (a.cam && a.cam->valid) {
    const WorkerCamera& c = *a.cam;
    wr.Key("camera"), wr.StartObject();
    wr.Key("near"), wr.Double(c.near_plane);
    wr.Key("far"), wr.Double(c.far_plane);
    wr.Key("fov"), wr.Double(c.fov_deg);
    wr.Key("aspect"), wr.Double(c.aspect);
    wr.Key("orthographic"), wr.Bool(c.orthographic);
    wr.Key("orthoHeight"), wr.Double(c.ortho_height);
    write_num_array(wr, "shift", c.shift, 2);
    write_num_array(wr, "position", c.position, 3);
    write_num_array(wr, "right", c.right, 3);
    write_num_array(wr, "up", c.up, 3);
    write_num_array(wr, "forward", c.forward, 3);
    write_num_array(wr, "view", c.view, 16);
    write_num_array(wr, "proj", c.proj, 16);
    wr.EndObject();
  }
  if (a.audio && a.audio->valid) {
    wr.Key("audio"), wr.StartObject();
    write_num_array(wr, "fft", a.audio->fft, 4);
    write_kv_finite(wr, "level", a.audio->level);
    wr.EndObject();
  }
  if (a.scene_bodies) {
    wr.Key("scene"), wr.StartObject();
    wr.Key("bodies"), wr.StartArray();
    for (const Stage::SceneBody& b : *a.scene_bodies) {
      wr.StartObject();
      wr.Key("id"), wr.Int(b.layerId);
      wr.Key("copy"), wr.Int(b.copy);
      wr.Key("name"), wr.String(b.name.c_str());
      wr.Key("kind"), wr.String(b.kind.c_str());
      wr.Key("shape"), wr.String(b.shape.c_str());
      write_kv_finite(wr, "x", b.x), write_kv_finite(wr, "y", b.y), write_kv_finite(wr, "z", b.z);
      write_kv_finite(wr, "rx", b.rx), write_kv_finite(wr, "ry", b.ry), write_kv_finite(wr, "rz", b.rz);
      write_kv_finite(wr, "hx", b.hx, 0.5), write_kv_finite(wr, "hy", b.hy, 0.5);
      write_kv_finite(wr, "hz", b.hz, 0.5);
      write_kv_finite(wr, "vx", b.vx), write_kv_finite(wr, "vy", b.vy), write_kv_finite(wr, "vz", b.vz);
      write_kv_finite(wr, "impact", b.impact);
      wr.Key("color"), wr.StartArray();
      wr.Double(b.color[0]), wr.Double(b.color[1]), wr.Double(b.color[2]);
      wr.EndArray();
      wr.Key("opacity"), wr.Double(b.opacity);
      wr.Key("mass"), wr.Double(b.mass);
      wr.EndObject();
    }
    wr.EndArray();
    wr.EndObject();
  }
  wr.Key("params"), wr.StartObject();
  if (a.params)
    for (const auto& [k, v] : *a.params) write_kv_finite(wr, k.c_str(), v);
  wr.EndObject();
  wr.EndObject();
  return sb.GetString();
}

size_t feedback_cache_budget_bytes() {
  if (long mb = 0; env_nonneg_long("MOTOLII_FEEDBACK_CACHE_MB", mb))
    return (size_t)mb * 1024ull * 1024ull;
  return 512ull * 1024ull * 1024ull;
}

uint64_t feedback_rev_for(const Stage& s, const WorkerFxRun& r) {
  // Pure generators survive unrelated edits; scene/input-coupled effects track docFeedbackRev.
  const bool scene_coupled = r.desc.needs_input || r.desc.needs_scene ||
                             r.desc.needs_depth || r.desc.needs_mesh;
  return scene_coupled ? s.docFeedbackRev : 0ull;
}

void clear_feedback_entries(WorkerFxRun& r) {
  const DawnHost* dawn = r.stage ? r.stage->dawn.get() : nullptr;
  for (auto& [_, entry] : r.feedback_cache) release_wgpu_texture(dawn, entry.wgpu);
  r.feedback_cache.clear();
  r.feedback_cache_bytes = 0;
}

std::string build_render_signature(const Stage& s, const WorkerFxRun& r,
                                   uint32_t rw, uint32_t rh, const WorkerCamera& cam,
                                   const ScreenNumbers& numbers,
                                   const WorkerAudioInput* audio_in,
                                   std::map<std::string, double>& params) {
  const std::string key = r.numbers_key();
  std::ostringstream sig;
  sig << rw << 'x' << rh << '@' << s.now << '#' << r.reload_gen << ':';
  for (const auto& p : r.desc.params) {
    const double v = numbers ? numbers(key, p.name, p.usual) : p.usual;
    params[p.name] = v;
    sig << p.name << '=' << v << ',';
  }
  if (cam.valid) {
    sig << "|cam:";
    for (double v : cam.view) sig << v << ',';
    for (double v : cam.proj) sig << v << ',';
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
          << b.hx << ',' << b.hy << ',' << b.hz << ',' << b.opacity << ',' << b.impact;
  }
  return sig.str();
}

const WorkerMeshWire* pack_mesh_to_shm(WorkerFxRun& r, const WorkerMeshInput* mesh_in,
                                       WorkerMeshWire& out) {
  if (!r.desc.needs_mesh || !mesh_in || !mesh_in->pos || mesh_in->pos->empty())
    return nullptr;
  const uint32_t vcount = (uint32_t)mesh_in->pos->size();
  const uint32_t icount = mesh_in->idx ? (uint32_t)mesh_in->idx->size() : 0u;
  const size_t pos_bytes = (size_t)vcount * 3 * sizeof(float);
  const size_t nrm_bytes = (size_t)vcount * 3 * sizeof(float);
  const size_t uv_bytes = (size_t)vcount * 2 * sizeof(float);
  const size_t idx_bytes = (size_t)icount * sizeof(uint32_t);
  if (!r.mesh_shm.ensure(pos_bytes + nrm_bytes + uv_bytes + idx_bytes)) return nullptr;
  const uint64_t ver = mesh_in->version ? mesh_in->version : 1ull;
  if (r.last_mesh_version != ver) {
    uint8_t* dst = r.mesh_shm.data();
    std::memcpy(dst, mesh_in->pos->data(), pos_bytes);
    dst += pos_bytes;
    if (mesh_in->nrm && mesh_in->nrm->size() == vcount) {
      std::memcpy(dst, mesh_in->nrm->data(), nrm_bytes);
    } else {
      auto* n = reinterpret_cast<float*>(dst);
      for (uint32_t i = 0; i < vcount; ++i)
        n[i * 3] = 0.f, n[i * 3 + 1] = 0.f, n[i * 3 + 2] = 1.f;
    }
    dst += nrm_bytes;
    if (mesh_in->uv && mesh_in->uv->size() == vcount)
      std::memcpy(dst, mesh_in->uv->data(), uv_bytes);
    else
      std::memset(dst, 0, uv_bytes);
    dst += uv_bytes;
    if (icount > 0) std::memcpy(dst, mesh_in->idx->data(), idx_bytes);
    r.last_mesh_version = ver;
  }
  out.shm_path = r.mesh_shm.path();
  out.version = ver;
  out.vertex_count = vcount;
  out.index_count = icount;
  std::copy(mesh_in->model, mesh_in->model + 16, out.model);
  return &out;
}

void store_feedback_frame(Stage& s, WorkerFxRun& r, int cur_frame, uint32_t rw, uint32_t rh,
                          WGPUTexture color_wgpu, bool needs_premul, bool bottom_up,
                          const std::string& feedback_sig, uint64_t cur_feedback_rev) {
  const size_t budget = feedback_cache_budget_bytes();
  const size_t frame_bytes = (size_t)rw * rh * 4u;
  if (!s.dawn || budget < frame_bytes) return;
  DawnPass* copy = screen_shared_copy(s);
  if (!copy) return;
  if (!r.feedback_cache.empty() &&
      r.feedback_cache.begin()->second.doc_rev != cur_feedback_rev)
    clear_feedback_entries(r);

  WorkerFxRun::FeedbackFrame recycled;
  if (auto it = r.feedback_cache.find(cur_frame); it != r.feedback_cache.end()) {
    if (it->second.w == rw && it->second.h == rh && it->second.wgpu) {
      recycled = std::move(it->second);
      r.feedback_cache_bytes -= frame_bytes;
    } else {
      s.dawn->release_texture(it->second.wgpu);
      r.feedback_cache_bytes -= (size_t)it->second.w * it->second.h * 4u;
    }
    r.feedback_cache.erase(it);
  }
  // Recycle oldest LRU texture of matching dimensions to avoid texture churn.
  while (!recycled.wgpu && r.feedback_cache_bytes + frame_bytes > budget &&
         !r.feedback_cache.empty()) {
    auto victim = std::min_element(
        r.feedback_cache.begin(), r.feedback_cache.end(),
        [](const auto& a, const auto& b) { return a.second.lru_tick < b.second.lru_tick; });
    const size_t vbytes = (size_t)victim->second.w * victim->second.h * 4u;
    if (victim->second.w == rw && victim->second.h == rh && victim->second.wgpu)
      recycled = std::move(victim->second);
    else
      s.dawn->release_texture(victim->second.wgpu);
    r.feedback_cache_bytes =
        r.feedback_cache_bytes >= vbytes ? r.feedback_cache_bytes - vbytes : 0;
    r.feedback_cache.erase(victim);
  }
  if (!recycled.wgpu) {
    recycled.wgpu = s.dawn->create_texture(
        rw, rh, WGPUTextureFormat_RGBA8Unorm,
        WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding,
        "worker_feedback_cache");
  }
  if (!recycled.wgpu) return;
  copy->draw(*s.dawn, &color_wgpu, 1, recycled.wgpu);
  recycled.w = rw, recycled.h = rh;
  recycled.premul = needs_premul, recycled.bottom_up = bottom_up;
  recycled.causal_sig = feedback_sig;
  recycled.doc_rev = cur_feedback_rev;
  recycled.lru_tick = ++r.feedback_lru_clock;
  r.feedback_cache[cur_frame] = std::move(recycled);
  r.feedback_cache_bytes += frame_bytes;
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
  for (auto* slot : {&gpu_in, &gpu_depth_in, &gpu_out[0], &gpu_out[1], &gpu_ext})
    destroy_shared_slot(*slot);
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
  const std::string fallback = std::filesystem::path(path).stem().generic_string();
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
      if (daemon_rpc(d, json_simple_op("describe", probe_id, path), line, kStartTimeoutMs)) {
        rapidjson::Document probe;
        if (!parse_json_obj(line, probe)) {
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
        if (proc.read_line(line, kStartTimeoutMs)) desc = parse_describe_json(line, fallback);
        else desc.error = "describe timed out";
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
  return d.title.empty() ? std::filesystem::path(worker_source_path(file)).stem().generic_string()
                         : d.title;
}

std::vector<ScriptParameter> worker_fx_parameters(const std::string& file) {
  return worker_fx_describe(file).params;
}

std::shared_ptr<WorkerFxRun> worker_fx_open(Stage& s, const std::string& entry) {
  auto r = std::make_shared<WorkerFxRun>();
  r->stage = &s;
  r->instance_id = fx_entry_id(entry);
  r->file = worker_source_path(entry);
  if (find_spec_for(r->file, r->spec)) {
    // Eagerly populate cached describe metadata so temporal contracts are known before frame 0.
    if (WorkerDescribe d = worker_fx_describe(r->file); d.ok) r->desc = std::move(d);
    register_active_run(r);
  }
  return r;
}

void worker_fx_clear_feedback_cache(WorkerFxRun& r) {
  clear_feedback_entries(r);
  r.last_feedback_frame = -1;
  r.last_feedback_w = r.last_feedback_h = 0;
  r.last_feedback_rev = 0;
  r.last_feedback_time = -1.0;
  r.gpu_out_ready[0] = r.gpu_out_ready[1] = false;
}

bool worker_fx_has_cached_frame(const Stage& s, const WorkerFxRun& r, int frame) {
  if (!r.desc.needs_feedback) return false;
  const auto it = r.feedback_cache.find(frame);
  return it != r.feedback_cache.end() && it->second.wgpu &&
         it->second.doc_rev == feedback_rev_for(s, r);
}

int worker_fx_last_feedback_frame(const Stage& s, const WorkerFxRun& r) {
  if (!r.desc.needs_feedback || r.last_feedback_frame < 0 ||
      r.last_feedback_rev != feedback_rev_for(s, r))
    return -1;
  return r.last_feedback_frame;
}

bool worker_fx_render_buffer(WorkerFxRun& r, const uint8_t* in_rgba, uint32_t w, uint32_t h,
                             double time_sec, double duration_sec, int frame, double fps,
                             const std::map<std::string, double>& params,
                             std::vector<uint8_t>& out_rgba, std::string& error,
                             int timeout_ms, std::vector<float>* out_depth,
                             const WorkerAudioInput* audio_in) {
  if (!w || !h) return error = "invalid dimensions", false;
  if (r.spec.id.empty() && !find_spec_for(r.file, r.spec))
    return error = "no runner for file: " + r.file, false;
  if (!ensure_worker_ready(r, error)) return false;

  const size_t px_bytes = (size_t)w * h * 4;
  const bool want_depth = r.desc.outputs_depth || out_depth != nullptr;
  if (!r.shm.ensure(px_bytes * (want_depth ? 3 : 2)))
    return error = "failed to map shared memory", false;

  const bool has_input = r.desc.needs_input && in_rgba != nullptr;
  if (has_input) std::memcpy(r.shm.data(), in_rgba, px_bytes);

  const WorkerCamera cam;
  RenderReqArgs args;
  args.w = w, args.h = h;
  args.time_sec = time_sec, args.duration_sec = duration_sec;
  args.frame = frame, args.fps = fps;
  args.shm_path = r.shm.path(), args.shm_size = r.shm.size();
  args.out_offset = px_bytes;
  args.depth_out_offset = want_depth ? (int64_t)(px_bytes * 2) : -1;
  args.has_input = has_input;
  args.cam = &cam;
  args.params = &params;
  if (r.spec.multiplex) args.instance_id = r.multiplex_inst_id, args.script_path = r.file;
  args.audio = audio_in;

  std::string resp;
  if (!worker_rpc(r, build_render_request(args), resp, timeout_ms))
    return error = "worker render timed out or exited", false;
  rapidjson::Document d;
  if (!parse_json_obj(resp, d))
    return discard_worker(r), error = "worker render protocol error: " + resp, false;
  if (!json_bool(d, "ok"))
    return error = json_error(d, "worker render error: " + resp), false;

  out_rgba.resize(px_bytes);
  std::memcpy(out_rgba.data(), r.shm.data() + px_bytes, px_bytes);
  if (out_depth) {
    if (json_bool(d, "hasDepth") && want_depth) {
      out_depth->resize((size_t)w * h);
      std::memcpy(out_depth->data(), r.shm.data() + px_bytes * 2, px_bytes);
    } else {
      out_depth->clear();
    }
  }
  return true;
}

namespace {

void mark_shared_output_ready(SharedImage* output_shared) {
  if (!output_shared) return;
  output_shared->set_origin(SharedImageOrigin::TopLeft);
  output_shared->set_cleared(true);
}

void passthrough_worker_frame(Stage& s, WGPUTexture fromW, WGPUTexture toW,
                              SharedImage* output_shared) {
  if (!fromW || !toW || !s.dawn) return;
  if (DawnPass* copy = screen_shared_copy(s)) {
    copy->draw(*s.dawn, &fromW, 1, toW);
    mark_shared_output_ready(output_shared);
  }
}

void composite_worker_output(Stage& s, WorkerFxRun& r,
                             const WorkerCamera& cam,
                             const std::map<std::string, double>& params,
                             WGPUTexture colorW, WGPUTexture toW,
                             SharedImage* output_shared, bool needs_premul,
                             bool bottom_up, bool has_depth) {
  if (!s.dawn || !colorW || !toW) return;
  const auto zIt = params.find("z_merge");
  const bool zmerge_on = has_depth && r.out_depth_wgpu != nullptr &&
                         s.behindDepthWgpu != nullptr &&
                         (zIt == params.end() || zIt->second != 0.0);
  if (zmerge_on) {
    DawnPassOptions opts{};
    opts.depth_mask = (1u << 2);
    if (DawnPass* zp = ensure_worker_pass(
            s, "__worker_zmerge", "worker_zmerge", kZMergeWgsl, 3, opts)) {
      const float zparams[4] = {(float)cam.near_plane,
                                needs_premul ? 1.f : 0.f,
                                bottom_up ? 1.f : 0.f, 0.f};
      WGPUTexture texs[3] = {colorW, r.out_depth_wgpu, s.behindDepthWgpu};
      zp->draw(*s.dawn, texs, 3, toW, zparams, sizeof(zparams));
      return mark_shared_output_ready(output_shared);
    }
  }
  if (needs_premul || bottom_up) {
    if (DawnPass* pp = ensure_worker_pass(s, "__worker_premul", "worker_premul",
                                          kPremulWgsl, 1)) {
      const float pparams[4] = {needs_premul ? 1.f : 0.f,
                                bottom_up ? 1.f : 0.f, 0.f, 0.f};
      pp->draw(*s.dawn, &colorW, 1, toW, pparams, sizeof(pparams));
      return mark_shared_output_ready(output_shared);
    }
  }
  if (DawnPass* copy = screen_shared_copy(s)) {
    copy->draw(*s.dawn, &colorW, 1, toW);
    mark_shared_output_ready(output_shared);
  }
}

bool try_hit_worker_caches(Stage& s, WorkerFxRun& r, const WorkerCamera& cam,
                           const std::map<std::string, double>& params,
                           WGPUTexture toW, SharedImage* output_shared,
                           uint32_t rw, uint32_t rh, int cur_frame,
                           bool cacheable_generator, bool use_feedback_cache,
                           const std::string& cur_sig,
                           const std::string& feedback_sig,
                           uint64_t cur_feedback_rev) {
  if (cacheable_generator && !r.cached_sig.empty() && r.cached_sig == cur_sig &&
      r.cached_color_wgpu) {
    composite_worker_output(s, r, cam, params, r.cached_color_wgpu, toW,
                            output_shared, r.cached_premul, r.cached_bottom_up,
                            r.cached_has_depth);
    ++r.cache_hits;
    return true;
  }
  r.cached_sig.clear();
  r.cached_color_wgpu = nullptr;
  if (!use_feedback_cache) return false;
  if (auto it = r.feedback_cache.find(cur_frame);
      it != r.feedback_cache.end() && it->second.wgpu && it->second.w == rw &&
      it->second.h == rh && it->second.doc_rev == cur_feedback_rev &&
      it->second.causal_sig == feedback_sig) {
    it->second.lru_tick = ++r.feedback_lru_clock;
    ++r.cache_hits;
    ++r.feedback_cache_hits;
    composite_worker_output(s, r, cam, params, it->second.wgpu, toW,
                            output_shared, it->second.premul,
                            it->second.bottom_up, false);
    return true;
  }
  ++r.feedback_cache_misses;
  return false;
}

struct WorkerGpuStepSlots {
  SharedImage* gpu_in = nullptr;
  SharedImage* gpu_depth_in = nullptr;
  SharedImage* gpu_prev = nullptr;
  WorkerFxRun::SharedSlot* gpu_out_slot = nullptr;
  bool feedback_reset = false;
};

WorkerGpuStepSlots prepare_worker_gpu_slots(
    Stage& s, WorkerFxRun& r, const WorkerCamera& cam, WGPUTexture fromW,
    WGPUTexture depth_in, uint32_t rw, uint32_t rh, int cur_frame,
    uint64_t cur_feedback_rev, bool want_gpu, bool has_input) {
  WorkerGpuStepSlots out;
  if (r.desc.needs_feedback) {
    if (r.last_feedback_w != 0 &&
        (r.last_feedback_w != rw || r.last_feedback_h != rh))
      worker_fx_clear_feedback_cache(r);
    const bool step_ok =
        s.frames > 0.0
            ? (r.last_feedback_frame == cur_frame - 1)
            : (r.last_feedback_frame >= 0 && s.now > r.last_feedback_time + 1e-6);
    if (!(step_ok && r.last_feedback_w == rw && r.last_feedback_h == rh &&
          r.last_feedback_rev == cur_feedback_rev))
      out.feedback_reset = true;
  }
  if (!want_gpu) return out;
  WorkerFxRun::SharedSlot& slot = r.gpu_out[r.gpu_out_idx];
  const bool resized =
      !slot.valid() || slot.image->width() != rw || slot.image->height() != rh;
  if (!allocate_shared_slot(s, slot, rw, rh)) return out;
  if (resized) r.gpu_out_ready[r.gpu_out_idx] = false;
  out.gpu_out_slot = &slot;
  if (r.desc.needs_feedback) {
    const int prev_idx = 1 - r.gpu_out_idx;
    if (!out.feedback_reset && r.gpu_out_ready[prev_idx] &&
        r.gpu_out[prev_idx].valid() &&
        r.gpu_out[prev_idx].image->width() == rw &&
        r.gpu_out[prev_idx].image->height() == rh)
      out.gpu_prev = r.gpu_out[prev_idx].image.get();
    else
      out.feedback_reset = true;
  }
  bool need_flush = false;
  if (has_input) {
    WGPUTexture dstW = allocate_shared_slot(s, r.gpu_in, rw, rh)
                           ? r.gpu_in.image->begin_dawn(true)
                           : nullptr;
    if (DawnPass* copy = screen_shared_copy(s); copy && dstW) {
      copy->draw(*s.dawn, &fromW, 1, dstW);
      out.gpu_in = r.gpu_in.image.get();
      need_flush = true;
    } else {
      out.gpu_out_slot = nullptr;
    }
  }
  if (out.gpu_out_slot && r.desc.needs_depth && depth_in && s.dawn &&
      allocate_shared_slot(s, r.gpu_depth_in, rw, rh)) {
    DawnPassOptions opts{};
    opts.depth_mask = (1u << 0);
    DawnPass* pack = ensure_worker_pass(
        s, "__worker_depth_pack", "worker_depth_pack", kDepthPackWgsl, 1, opts);
    WGPUTexture dstW = r.gpu_depth_in.image->begin_dawn(true);
    if (pack && dstW) {
      const float dparams[4] = {(float)cam.near_plane, 10.f, 0.f, 0.f};
      pack->draw(*s.dawn, &depth_in, 1, dstW, dparams, sizeof(dparams));
      out.gpu_depth_in = r.gpu_depth_in.image.get();
      need_flush = true;
    }
  }
  if (need_flush && s.dawn) s.dawn->wait_idle();
  return out;
}

WGPUTexture resolve_worker_color_output(Stage& s, WorkerFxRun& r,
                                        const rapidjson::Document& d,
                                        WorkerFxRun::SharedSlot* gpu_out_slot,
                                        bool need_shm, size_t px_bytes,
                                        uint32_t rw, uint32_t rh,
                                        bool& needs_premul) {
  WGPUTexture color_wgpu = nullptr;
  needs_premul = false;
  r.last_used_gpu = false;
  // 1. Worker-owned external GPU surface (Syphon / Metal / Spout2 / vork).
  if (d.HasMember("gpuOut") && d["gpuOut"].IsObject()) {
    const auto& go = d["gpuOut"];
    if (import_shared_slot(s, r.gpu_ext, json_str(go, "kind"),
                           json_u64(go, "id"), json_str(go, "name"))) {
      color_wgpu = r.gpu_ext.image->dawn_texture();
      needs_premul = !json_bool(go, "premultiplied", true);
      r.last_used_gpu = true;
    }
  }
  // 2. Host-allocated zero-copy GPU surface filled by the worker.
  if (!color_wgpu && gpu_out_slot && json_bool(d, "usedGpuOut")) {
    if (WGPUTexture outW = gpu_out_slot->image->begin_dawn(true)) {
      color_wgpu = outW;
      needs_premul = !json_bool(d, "premultiplied", true);
      r.gpu_out_ready[r.gpu_out_idx] = true;
      r.last_feedback_time = s.now;
      r.gpu_out_idx = 1 - r.gpu_out_idx;
      r.last_used_gpu = true;
    }
  }
  // 3. SHM fallback when the worker does not use GPU surfaces.
  if (!color_wgpu) {
    if (!need_shm || !s.dawn || r.shm.size() < px_bytes * 2) return nullptr;
    std::vector<uint8_t> upload(px_bytes);
    std::memcpy(upload.data(), r.shm.data() + px_bytes, px_bytes);
    premultiply_rgba8(upload.data(), upload.size());
    ensure_wgpu_texture(*s.dawn, r.out_wgpu, r.out_w, r.out_h, rw, rh,
                        WGPUTextureFormat_RGBA8Unorm,
                        WGPUTextureUsage_TextureBinding |
                            WGPUTextureUsage_CopyDst,
                        "worker_out");
    upload_wgpu_texture(s, r.out_wgpu, upload.data(), upload.size(), rw * 4u,
                        rw, rh);
    color_wgpu = r.out_wgpu;
  }
  return color_wgpu;
}

void upload_worker_depth_if_needed(Stage& s, WorkerFxRun& r,
                                   const std::map<std::string, double>& params,
                                   bool has_depth, size_t px_bytes,
                                   uint32_t rw, uint32_t rh) {
  const auto zIt = params.find("z_merge");
  const bool zmerge_on = has_depth && s.behindDepthWgpu != nullptr && s.dawn &&
                         (zIt == params.end() || zIt->second != 0.0);
  if (!zmerge_on) return;
  const size_t count = (size_t)rw * rh;
  std::vector<filament::math::half> half_depth(count);
  const auto* src_f =
      reinterpret_cast<const float*>(r.shm.data() + px_bytes * 2);
  for (size_t i = 0; i < count; ++i)
    half_depth[i] = filament::math::half(
        std::isfinite(src_f[i]) ? std::max(0.f, src_f[i]) : 0.f);
  ensure_wgpu_texture(
      *s.dawn, r.out_depth_wgpu, r.out_depth_w, r.out_depth_h, rw, rh,
      WGPUTextureFormat_R16Float,
      WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst,
      "worker_out_depth");
  upload_wgpu_texture(s, r.out_depth_wgpu, half_depth.data(),
                      half_depth.size() * sizeof(filament::math::half),
                      rw * (uint32_t)sizeof(filament::math::half), rw, rh);
}

}  // namespace

void worker_fx_draw_step(Stage& s, WorkerFxRun& r, WGPUTexture from,
                         WGPUTexture to, const ScreenNumbers& numbers,
                         uint32_t w, uint32_t h, WGPUTexture depth_in,
                         const WorkerMeshInput* mesh_in,
                         const WorkerAudioInput* audio_in,
                         SharedImage* input_shared,
                         SharedImage* output_shared) {
  WGPUTexture fromW = input_shared ? input_shared->begin_dawn(true) : from;
  WGPUTexture toW = output_shared ? output_shared->begin_dawn(false) : to;
  auto passthrough = [&]() {
    passthrough_worker_frame(s, fromW, toW, output_shared);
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
  std::map<std::string, double> params;
  const std::string cur_sig =
      build_render_signature(s, r, rw, rh, cam, numbers, audio_in, params);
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
  const bool want_gpu = r.desc.supports_gpu_surface &&
                        SharedImage::supports_external_sharing() &&
                        s.dawn_device() != nullptr;
  const bool has_input = r.desc.needs_input && fromW != nullptr;
  const bool cacheable_generator =
      !has_input && !r.desc.needs_depth && !r.desc.needs_mesh &&
      !r.desc.needs_feedback;
  const bool use_feedback_cache =
      r.desc.needs_feedback && !want_depth &&
      (!has_input || s.docFeedbackRev != 0ull);

  if (try_hit_worker_caches(s, r, cam, params, toW, output_shared, rw, rh,
                            cur_frame, cacheable_generator, use_feedback_cache,
                            cur_sig, feedback_sig, cur_feedback_rev))
    return;

  const WorkerGpuStepSlots gpu = prepare_worker_gpu_slots(
      s, r, cam, fromW, depth_in, rw, rh, cur_frame, cur_feedback_rev, want_gpu,
      has_input);
  WorkerMeshWire mesh_wire;
  const WorkerMeshWire* mesh_wire_ptr = pack_mesh_to_shm(r, mesh_in, mesh_wire);

  const bool need_shm = !gpu.gpu_out_slot || want_depth;
  if (need_shm && !r.shm.ensure(px_bytes * (want_depth ? 3 : 2)))
    return passthrough();
  if (has_input && !gpu.gpu_in &&
      !read_texture_to_shm(s, r, fromW, rw, rh, r.shm.data(), px_bytes))
    return passthrough();

  RenderReqArgs args;
  args.w = rw, args.h = rh;
  args.time_sec = s.now, args.duration_sec = s.duration;
  args.frame = cur_frame, args.fps = fps;
  args.shm_path = need_shm ? r.shm.path() : "";
  args.shm_size = need_shm ? r.shm.size() : 0;
  args.out_offset = px_bytes;
  args.depth_out_offset = want_depth ? (int64_t)(px_bytes * 2) : -1;
  args.has_input = has_input;
  args.cam = &cam;
  args.params = &params;
  args.gpu_in = gpu.gpu_in;
  args.gpu_out = gpu.gpu_out_slot ? gpu.gpu_out_slot->image.get() : nullptr;
  args.gpu_depth_in = gpu.gpu_depth_in;
  args.mesh = mesh_wire_ptr;
  if (r.spec.multiplex)
    args.instance_id = r.multiplex_inst_id, args.script_path = r.file;
  args.gpu_prev = gpu.gpu_prev;
  args.feedback_reset = gpu.feedback_reset;
  args.audio =
      (r.desc.needs_audio && audio_in && audio_in->valid) ? audio_in : nullptr;
  args.scene_bodies = r.desc.needs_scene ? &s.sceneBodies : nullptr;

  ExternalGpuHandoff gpu_handoff;
  gpu_handoff.release_for_ipc(gpu.gpu_in);
  gpu_handoff.release_for_ipc(gpu.gpu_depth_in);
  gpu_handoff.release_for_ipc(gpu.gpu_prev);
  if (gpu.gpu_out_slot)
    gpu_handoff.release_for_ipc(gpu.gpu_out_slot->image.get());
  if (r.gpu_ext.valid()) gpu_handoff.release_for_ipc(r.gpu_ext.image.get());

  auto fail_step = [&](const std::string& detail) {
    r.stuck = cur_sig;
    if (!r.reported) {
      report_runtime_error("worker", "worker fx " + r.file + detail);
      r.reported = true;
    }
    passthrough();
  };

  std::string resp;
  const bool rpc_ok =
      worker_rpc(r, build_render_request(args), resp, timeout_ms);
  gpu_handoff.reacquire_all();
  if (!rpc_ok) return fail_step(" timed out");
  rapidjson::Document d;
  if (!parse_json_obj(resp, d))
    return discard_worker(r), fail_step(" protocol error: " + resp);
  if (!json_bool(d, "ok")) return fail_step(": " + json_error(d, resp));
  r.stuck.reset();
  r.reported = false;

  bool needs_premul = false;
  const bool bottom_up = json_bool(d, "bottomUp");
  WGPUTexture color_wgpu = resolve_worker_color_output(
      s, r, d, gpu.gpu_out_slot, need_shm, px_bytes, rw, rh, needs_premul);
  if (!color_wgpu) return passthrough();

  const bool has_depth = want_depth && need_shm && json_bool(d, "hasDepth");
  upload_worker_depth_if_needed(s, r, params, has_depth, px_bytes, rw, rh);
  if (cacheable_generator) {
    r.cached_sig = cur_sig;
    r.cached_color_wgpu = color_wgpu;
    r.cached_premul = needs_premul;
    r.cached_bottom_up = bottom_up;
    r.cached_has_depth = has_depth;
  }
  if (r.desc.needs_feedback) {
    r.last_feedback_frame = cur_frame;
    r.last_feedback_w = rw, r.last_feedback_h = rh;
    r.last_feedback_rev = cur_feedback_rev;
    r.last_feedback_time = s.now;
    if (use_feedback_cache)
      store_feedback_frame(s, r, cur_frame, rw, rh, color_wgpu, needs_premul,
                           bottom_up, feedback_sig, cur_feedback_rev);
  }
  composite_worker_output(s, r, cam, params, color_wgpu, toW, output_shared,
                          needs_premul, bottom_up, has_depth);
}

bool worker_fx_analyze(const std::string& file, const std::string& payload_json,
                       std::string& result_json, std::string& error, int timeout_ms) {
  const std::string path = worker_source_path(file);
  WorkerSpec spec;
  if (!find_spec_for(path, spec)) return error = "no runner for file: " + path, false;

  rapidjson::Document payload_doc;
  const std::string raw_payload = payload_json.empty() ? "{}" : payload_json;
  if (payload_doc.Parse(raw_payload.c_str()).HasParseError())
    return error = "invalid analyze payload JSON", false;
  rapidjson::StringBuffer req_sb;
  JsonWriter req_wr(req_sb);
  req_wr.StartObject();
  req_wr.Key("op"), req_wr.String("analyze");
  req_wr.Key("payload"), payload_doc.Accept(req_wr);
  req_wr.EndObject();

  WorkerProc proc;
  // Analyze runs under the strict sandbox with zero writable paths.
  if (!start_and_handshake(proc, spec, path, "", error)) return false;
  if (!proc.write_line(req_sb.GetString(), timeout_ms))
    return proc.stop(), error = "failed writing analyze request", false;
  std::string resp;
  if (!proc.read_line(resp, timeout_ms)) return proc.stop(), error = "analyze timed out", false;
  proc.write_line("{\"op\":\"quit\"}", 200);
  proc.stop();

  rapidjson::Document d;
  if (!parse_json_obj(resp, d) || !json_bool(d, "ok"))
    return error = json_error(d, "analyze failed: " + resp), false;
  if (d.HasMember("result")) {
    rapidjson::StringBuffer sb;
    JsonWriter wr(sb);
    d["result"].Accept(wr);
    result_json = sb.GetString();
  } else {
    result_json = "null";
  }
  return true;
}

std::string worker_fx_extensions() {
  std::set<std::string> exts;
  for (const auto& sp : load_runners()) {
    for (const auto& e : sp.extensions) {
      if (const size_t dot = e.rfind('.'); dot != std::string::npos && dot + 1 < e.size())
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
  // Snapshot daemons without holding pool.mu across io_mu or racing with daemon_rpc.
  std::vector<std::pair<std::string, std::shared_ptr<WorkerDaemon>>> snapshot;
  {
    auto& pool = daemon_pool();
    std::lock_guard<std::mutex> lk(pool.mu);
    snapshot.assign(pool.daemons.begin(), pool.daemons.end());
  }
  std::map<std::string, std::vector<int>> pids_by_id;
  std::vector<std::pair<std::string, std::shared_ptr<WorkerDaemon>>> dead;
  for (const auto& [key, d] : snapshot) {
    if (!d) {
      dead.emplace_back(key, d);
      continue;
    }
    if (std::unique_lock<std::mutex> dlk(d->io_mu, std::try_to_lock); dlk.owns_lock())
      d->sync_proc_state_locked();
    if (!d->is_alive()) {
      dead.emplace_back(key, d);
      continue;
    }
    pids_by_id[runner_id_from_key(key)].push_back(d->pid());
  }
  if (!dead.empty()) {
    auto& pool = daemon_pool();
    std::lock_guard<std::mutex> lk(pool.mu);
    for (const auto& [key, d] : dead) {
      if (auto it = pool.daemons.find(key); it != pool.daemons.end() && it->second == d)
        pool.daemons.erase(it);
    }
  }
  for (const auto& r : snapshot_live_runs()) {
    if (!r->spec.multiplex && r->proc.alive() && !r->spec.id.empty())
      pids_by_id[r->spec.id].push_back(r->proc.pid());
  }
  std::map<std::string, std::string> overrides_copy;
  {
    std::lock_guard<std::mutex> lk(runtime_override_mu());
    overrides_copy = runtime_overrides();
  }
  rapidjson::StringBuffer sb;
  JsonWriter wr(sb);
  wr.StartArray();
  for (const auto& sp : specs) {
    const std::string exe = resolve_runtime_exe(sp);
    const auto pit = pids_by_id.find(sp.id);
    const int active = pit == pids_by_id.end() ? 0 : (int)pit->second.size();
    const char* state = active > 0 ? "running" : !exe.empty() ? "ready" : "missing";
    wr.StartObject();
    wr.Key("id"), wr.String(sp.id.c_str());
    wr.Key("state"), wr.String(state);
    wr.Key("executable"), wr.String(exe.c_str());
    wr.Key("env"), wr.String(sp.env_var.c_str());
    wr.Key("override"),
        wr.String(overrides_copy.count(sp.id) ? overrides_copy[sp.id].c_str() : "");
    wr.Key("multiplex"), wr.Bool(sp.multiplex);
    wr.Key("activeCount"), wr.Int(active);
    wr.Key("pids"), wr.StartArray();
    if (pit != pids_by_id.end())
      for (int p : pit->second) wr.Int(p);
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
      if (runner_id.empty() || runner_id_from_key(it->first) == runner_id) {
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
  for (const auto& r : snapshot_live_runs(runner_id)) {
    if (!r->spec.multiplex && r->proc.alive()) r->proc.stop(), ++stopped;
  }
  return stopped;
}

void worker_fx_set_override(const std::string& runner_id, const std::string& exe_path) {
  if (runner_id.empty()) return;
  {
    std::lock_guard<std::mutex> lk(runtime_override_mu());
    if (exe_path.empty()) runtime_overrides().erase(runner_id);
    else runtime_overrides()[runner_id] = exe_path;
  }
  worker_fx_stop(runner_id);
  ++files_changed();
}

}  // namespace motolii
