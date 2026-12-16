// External expression worker host: loads runners.json from shelves/runners/,
// runs persistent subprocesses with mmap RGBA(+Depth) + SharedImage GPU surfaces.
#include "community/worker/worker_fx.h"
#include "community/worker/worker_fx_internal.h"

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
#include "base/text_util.h"
#include "community/isf/isf.h"
#include "shelf/shelf_folders.h"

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

}  // namespace


bool worker_fx_env_nonneg_long(const char* name, long& out) {
  return env_nonneg_long(name, out);
}
int worker_fx_render_timeout_ms(bool exporting, const std::string& spec_id) {
  return worker_render_timeout_ms(exporting, spec_id);
}
bool worker_fx_parse_json_obj(const std::string& s, rapidjson::Document& d) {
  return parse_json_obj(s, d);
}
bool worker_fx_json_bool(const rapidjson::Value& v, const char* k, bool def) {
  return json_bool(v, k, def);
}
std::string worker_fx_json_str(const rapidjson::Value& v, const char* k,
                               const char* def) {
  return json_str(v, k, def);
}
uint64_t worker_fx_json_u64(const rapidjson::Value& v, const char* k,
                            uint64_t def) {
  return json_u64(v, k, def);
}
std::string worker_fx_json_error(const rapidjson::Value& v,
                                 const std::string& fallback) {
  return json_error(v, fallback);
}
bool worker_fx_find_spec(const std::string& file, WorkerSpec& out) {
  return find_spec_for(file, out);
}
bool worker_fx_ensure_ready(WorkerFxRun& r, std::string& error) {
  return ensure_worker_ready(r, error);
}
bool worker_fx_rpc(WorkerFxRun& r, const std::string& req, std::string& resp,
                   int timeout_ms) {
  return worker_rpc(r, req, resp, timeout_ms);
}
void worker_fx_discard(WorkerFxRun& r) { discard_worker(r); }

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
    worker_fx_destroy_shared_slot(*slot);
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
