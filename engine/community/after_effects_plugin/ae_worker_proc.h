#ifndef MOTOLII_COMMUNITY_AFTER_EFFECTS_PLUGIN_AE_WORKER_PROC_H_
#define MOTOLII_COMMUNITY_AFTER_EFFECTS_PLUGIN_AE_WORKER_PROC_H_
// Sandboxed adapter over motolii::Subprocess for motolii_ae_worker binary pipe I/O.

#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <map>
#include <mutex>
#include <set>
#include <sstream>
#include <string>
#include <system_error>
#include <vector>

#include "base/subprocess.h"
#include "base/text_util.h"

#ifdef _WIN32
#include <cwchar>
#elif defined(__linux__)
#include <sys/resource.h>
#include <unistd.h>
#endif

namespace motolii {

namespace ae_worker_detail {

inline bool sandbox_enabled() {
  const char* opt_out = std::getenv("MOTOLII_UNSANDBOXED_AE");
  return !(opt_out && opt_out[0] != '\0' && std::strcmp(opt_out, "0") != 0);
}

inline void collect_path_variants(const std::string& raw,
                                  std::set<std::string>& out) {
  if (raw.empty()) return;
  out.insert(raw);
  std::error_code ec;
  const auto canon = std::filesystem::weakly_canonical(raw, ec);
  if (!ec && !canon.empty()) out.insert(canon.generic_string());
}

inline void collect_parent_variants(const std::string& raw,
                                    std::set<std::string>& out) {
  if (raw.empty()) return;
  std::error_code ec;
  const auto canon = std::filesystem::weakly_canonical(raw, ec);
  const auto parent = (!ec && !canon.empty())
                          ? canon.parent_path()
                          : std::filesystem::path(raw).parent_path();
  if (!parent.empty()) collect_path_variants(parent.generic_string(), out);
}

#ifdef __APPLE__
inline bool sbpl_escape(const std::string& raw, std::string& out) {
  out.clear();
  out.reserve(raw.size() + 8);
  for (unsigned char c : raw) {
    if (c < 0x20 || c == 0x7f) return false;
    if (c == '\\' || c == '"') out.push_back('\\');
    out.push_back(static_cast<char>(c));
  }
  return !out.empty();
}

inline void emit_path_rules(std::ostringstream& sb, const char* op,
                            const std::set<std::string>& paths,
                            bool is_literal) {
  if (paths.empty()) return;
  sb << "(" << op;
  const char* pred = is_literal ? "literal" : "subpath";
  std::string esc;
  for (const auto& p : paths) {
    if (sbpl_escape(p, esc)) sb << " (" << pred << " \"" << esc << "\")";
  }
  sb << ")\n";
}

inline std::string build_ae_seatbelt_profile(const std::string& exe,
                                             const std::string& plugin_path) {
  std::ostringstream sb;
  sb << "(version 1)\n"
     << "(deny default)\n"
     << "(import \"system.sb\")\n"
     << "(deny network*)\n"
     << "(deny process-fork)\n";

  std::set<std::string> exec_literals;
  collect_path_variants(exe, exec_literals);
  emit_path_rules(sb, "allow process-exec", exec_literals, true);

  sb << "(allow iokit-open)\n"
     << "(allow mach-lookup)\n"
     << "(allow ipc-posix-shm*)\n"
     << "(allow file-read-metadata)\n";

  std::set<std::string> dylib_dirs = {
      "/System", "/usr", "/Library", "/opt/homebrew", "/usr/local",
  };
  collect_parent_variants(exe, dylib_dirs);
  collect_path_variants(plugin_path, dylib_dirs);
  collect_parent_variants(plugin_path, dylib_dirs);
  emit_path_rules(sb, "allow file-map-executable", dylib_dirs, false);

  std::set<std::string> read_paths = {
      "/System",       "/usr",       "/Library",        "/opt/homebrew",
      "/usr/local",    "/private/etc", "/private/var/db", "/dev",
  };
  collect_parent_variants(exe, read_paths);
  collect_path_variants(plugin_path, read_paths);
  collect_parent_variants(plugin_path, read_paths);
  emit_path_rules(sb, "allow file-read*", read_paths, false);

  sb << "(allow file-write* (literal \"/dev/null\") (literal \"/dev/dtracehelper\"))\n";
  return sb.str();
}
#elif defined(_WIN32)
inline std::string wide_to_utf8(const std::wstring& w) {
  if (w.empty()) return {};
  const int need = WideCharToMultiByte(
      CP_UTF8, 0, w.data(), static_cast<int>(w.size()), nullptr, 0, nullptr,
      nullptr);
  if (need <= 0) return {};
  std::string out(static_cast<size_t>(need), '\0');
  WideCharToMultiByte(CP_UTF8, 0, w.data(), static_cast<int>(w.size()),
                      out.data(), need, nullptr, nullptr);
  return out;
}

inline bool is_win32_allowed_env(const std::wstring& name) {
  static constexpr const wchar_t* kAllowed[] = {
      L"SystemRoot", L"WINDIR", L"PATH", L"PATHEXT",
      L"TEMP",       L"TMP",    L"ComSpec",
  };
  for (const wchar_t* a : kAllowed) {
    if (_wcsicmp(name.c_str(), a) == 0) return true;
  }
  return false;
}

inline void build_win32_clean_env(std::map<std::string, std::string>& env_out) {
  if (LPWCH parent_env = GetEnvironmentStringsW()) {
    for (const wchar_t* p = parent_env; *p;) {
      const std::wstring entry(p);
      p += entry.size() + 1;
      if (entry.empty() || entry[0] == L'=') continue;
      const size_t eq = entry.find(L'=');
      if (eq == std::wstring::npos || eq == 0) continue;
      const std::wstring key = entry.substr(0, eq);
      if (!is_win32_allowed_env(key)) {
        const std::string utf8_key = wide_to_utf8(key);
        if (!utf8_key.empty()) env_out[utf8_key] = "";
      }
    }
    FreeEnvironmentStringsW(parent_env);
  }
  wchar_t sys_root[MAX_PATH] = L"C:\\Windows";
  GetEnvironmentVariableW(L"SystemRoot", sys_root, MAX_PATH);
  const std::string sys_root_u8 = wide_to_utf8(sys_root);
  auto ensure_default = [&](const wchar_t* wname, const char* name,
                            const std::string& fallback) {
    if (GetEnvironmentVariableW(wname, nullptr, 0) == 0)
      env_out[name] = fallback;
  };
  ensure_default(L"SystemRoot", "SystemRoot", sys_root_u8);
  ensure_default(L"WINDIR", "WINDIR", sys_root_u8);
  ensure_default(L"PATH", "PATH", sys_root_u8 + "\\System32;" + sys_root_u8);
  ensure_default(L"ComSpec", "ComSpec", sys_root_u8 + "\\System32\\cmd.exe");
}

inline void* attach_win32_sandbox_job(int pid) {
  if (pid <= 0) return nullptr;
  HANDLE job = CreateJobObjectW(nullptr, nullptr);
  if (!job) return nullptr;

  JOBOBJECT_EXTENDED_LIMIT_INFORMATION ext{};
  ext.BasicLimitInformation.LimitFlags =
      JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE |
      JOB_OBJECT_LIMIT_DIE_ON_UNHANDLED_EXCEPTION |
      JOB_OBJECT_LIMIT_ACTIVE_PROCESS;
  ext.BasicLimitInformation.ActiveProcessLimit = 8;
  if (!SetInformationJobObject(job, JobObjectExtendedLimitInformation, &ext,
                               sizeof(ext))) {
    ext.BasicLimitInformation.LimitFlags =
        JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE |
        JOB_OBJECT_LIMIT_DIE_ON_UNHANDLED_EXCEPTION;
    ext.BasicLimitInformation.ActiveProcessLimit = 0;
    SetInformationJobObject(job, JobObjectExtendedLimitInformation, &ext,
                            sizeof(ext));
  }

  JOBOBJECT_BASIC_UI_RESTRICTIONS ui{};
  ui.UIRestrictionsClass =
      JOB_OBJECT_UILIMIT_DESKTOP | JOB_OBJECT_UILIMIT_DISPLAYSETTINGS |
      JOB_OBJECT_UILIMIT_EXITWINDOWS | JOB_OBJECT_UILIMIT_GLOBALATOMS |
      JOB_OBJECT_UILIMIT_HANDLES | JOB_OBJECT_UILIMIT_READCLIPBOARD |
      JOB_OBJECT_UILIMIT_SYSTEMPARAMETERS | JOB_OBJECT_UILIMIT_WRITECLIPBOARD;
  SetInformationJobObject(job, JobObjectBasicUIRestrictions, &ui, sizeof(ui));

  HANDLE h_proc = OpenProcess(PROCESS_SET_QUOTA | PROCESS_TERMINATE, FALSE,
                              static_cast<DWORD>(pid));
  if (!h_proc || !AssignProcessToJobObject(job, h_proc)) {
    if (h_proc) CloseHandle(h_proc);
    CloseHandle(job);
    return nullptr;
  }
  CloseHandle(h_proc);
  return job;
}
#elif defined(__linux__)
inline std::string find_linux_exe(const char* name,
                                  const std::vector<const char*>& defaults) {
  for (const char* p : defaults) {
    if (p && ::access(p, X_OK) == 0) return p;
  }
  const char* path_env = std::getenv("PATH");
  if (!path_env) return {};
  std::stringstream ss(path_env);
  std::string dir;
  while (std::getline(ss, dir, ':')) {
    if (dir.empty()) continue;
    const std::string cand = dir + "/" + name;
    if (::access(cand.c_str(), X_OK) == 0) return cand;
  }
  return {};
}

inline bool is_bwrap_base_mount(const std::string& p) {
  return p == "/" || p == "/usr" || p == "/lib" || p == "/lib64" ||
         p == "/bin" || p == "/etc" || p == "/dev" || p == "/proc" ||
         p == "/tmp";
}

inline void cap_linux_rlimit(pid_t pid, int resource, rlim_t cap) {
  struct rlimit cur{};
  if (::prlimit(pid, resource, nullptr, &cur) != 0) return;
  struct rlimit next = cur;
  if (next.rlim_max == RLIM_INFINITY || next.rlim_max > cap)
    next.rlim_max = cap;
  if (next.rlim_cur == RLIM_INFINITY || next.rlim_cur > next.rlim_max)
    next.rlim_cur = next.rlim_max;
  (void)::prlimit(pid, resource, &next, nullptr);
}

inline void apply_linux_rlimits(int pid) {
  if (pid <= 0) return;
  const pid_t p = static_cast<pid_t>(pid);
  cap_linux_rlimit(p, RLIMIT_CORE, 0);
  cap_linux_rlimit(p, RLIMIT_AS, static_cast<rlim_t>(16ULL * 1024 * 1024 * 1024));
  cap_linux_rlimit(p, RLIMIT_NPROC, 1024);
}
#endif

}  // namespace ae_worker_detail

class AeWorkerProc {
 public:
  AeWorkerProc() = default;
  ~AeWorkerProc() { stop(); }
  AeWorkerProc(const AeWorkerProc&) = delete;
  AeWorkerProc& operator=(const AeWorkerProc&) = delete;

  // Starts `<exe> <mode> <arg>` under OS sandbox + clean env (opt-out via
  // MOTOLII_UNSANDBOXED_AE=1) with binary stdin/stdout pipes and stderr discarded.
  bool start(const std::string& exe, const std::string& mode,
             const std::string& arg) {
    stop();
    if (exe.empty()) return false;
    {
      std::error_code ec;
#ifdef _WIN32
      if (!std::filesystem::exists(std::filesystem::path(utf8_to_wide(exe)), ec))
        return false;
#else
      if (!std::filesystem::exists(exe, ec)) return false;
#endif
    }

    const bool sandbox = ae_worker_detail::sandbox_enabled();
    std::vector<std::string> argv = {exe, mode, arg};
    std::vector<std::string> exec_args;

    if (sandbox) {
#ifdef __APPLE__
      exec_args = {
          "/usr/bin/sandbox-exec",
          "-p",
          ae_worker_detail::build_ae_seatbelt_profile(exe, arg),
          "--",
          exe,
          mode,
          arg,
      };
#elif defined(__linux__)
      const std::string bwrap = ae_worker_detail::find_linux_exe(
          "bwrap", {"/usr/bin/bwrap", "/bin/bwrap", "/usr/local/bin/bwrap"});
      if (!bwrap.empty()) {
        exec_args = {
            bwrap,           "--die-with-parent", "--new-session",
            "--ro-bind",     "/usr",              "/usr",
            "--ro-bind-try", "/lib",              "/lib",
            "--ro-bind-try", "/lib64",            "/lib64",
            "--ro-bind-try", "/bin",              "/bin",
            "--ro-bind-try", "/etc",              "/etc",
            "--dev",         "/dev",              "--proc",
            "/proc",         "--tmpfs",           "/tmp",
        };
        std::set<std::string> ro_paths;
        ae_worker_detail::collect_parent_variants(exe, ro_paths);
        ae_worker_detail::collect_path_variants(arg, ro_paths);
        ae_worker_detail::collect_parent_variants(arg, ro_paths);
        for (const auto& p : ro_paths) {
          if (ae_worker_detail::is_bwrap_base_mount(p)) continue;
          exec_args.push_back("--ro-bind-try");
          exec_args.push_back(p);
          exec_args.push_back(p);
        }
        exec_args.push_back("--unshare-net");
        exec_args.push_back("--");
        for (const auto& a : argv) exec_args.push_back(a);
      } else {
        static std::once_flag warn_once;
        std::call_once(warn_once, [] {
          std::fprintf(
              stderr,
              "[motolii] ae worker sandbox: bwrap unavailable on PATH; using "
              "no-new-privs + prlimit fallback\n");
        });
        const std::string setpriv = ae_worker_detail::find_linux_exe(
            "setpriv", {"/usr/bin/setpriv", "/bin/setpriv"});
        if (!setpriv.empty()) {
          exec_args = {setpriv, "--no-new-privs", "--", exe, mode, arg};
        } else {
          exec_args = argv;
        }
      }
#else
      exec_args = argv;
#endif
    } else {
      exec_args = argv;
    }

    SubprocessOptions opts;
    if (sandbox) {
      opts.clean_env = true;
#ifdef _WIN32
      ae_worker_detail::build_win32_clean_env(opts.env);
#else
      opts.env = {
          {"PATH", "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin"},
          {"LANG", "C.UTF-8"},
          {"LC_ALL", "C.UTF-8"},
          {"HOME", "/nonexistent"},
      };
#endif
    }

    if (!proc_.start(exec_args, opts)) return false;

    if (sandbox) {
#ifdef _WIN32
      job_ = ae_worker_detail::attach_win32_sandbox_job(proc_.pid());
#elif defined(__linux__)
      ae_worker_detail::apply_linux_rlimits(proc_.pid());
#endif
    }
    return true;
  }

  bool alive() const { return proc_.alive(); }

  // Writes/reads exactly `len` bytes within `timeout_ms`.
  bool write_all(const uint8_t* data, size_t len, int timeout_ms) {
    return proc_.write_all(data, len, timeout_ms);
  }
  bool read_all(uint8_t* data, size_t len, int timeout_ms) {
    return proc_.read_all(data, len, timeout_ms);
  }

  // Closes stdin, reads all stdout until EOF within `timeout_ms`, waits for
  // exit, and writes the process exit code into `exit_code`. Kills the child on
  // timeout and returns false.
  bool read_until_eof(std::string& out, int timeout_ms, int& exit_code) {
    return proc_.read_until_eof(out, timeout_ms, exit_code);
  }

  // Forcefully terminates the child (if running) and closes all handles.
  void stop() {
    proc_.stop(/*grace_ms=*/0);
#ifdef _WIN32
    if (job_) {
      CloseHandle(static_cast<HANDLE>(job_));
      job_ = nullptr;
    }
#endif
  }

 private:
  Subprocess proc_;
#ifdef _WIN32
  void* job_ = nullptr;
#endif
};

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_AFTER_EFFECTS_PLUGIN_AE_WORKER_PROC_H_
