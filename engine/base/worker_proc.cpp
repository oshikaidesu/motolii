// WorkerLaunchPolicy translation (macOS Seatbelt, Linux bwrap/prlimit, Win32 Job + sanitized env).
#include "base/worker_proc.h"

#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <mutex>
#include <set>
#include <sstream>
#include <system_error>
#include <unordered_map>

#include "base/text_util.h"

#ifdef _WIN32
#include <cwchar>
#elif defined(__APPLE__)
#include <pwd.h>
#include <unistd.h>
#elif defined(__linux__)
#include <sys/resource.h>
#include <unistd.h>
#endif

namespace motolii {

namespace {

void collect_path_variants(const std::string& raw,
                           std::set<std::string>& out) {
  if (raw.empty()) return;
  out.insert(raw);
  std::error_code ec;
  const auto canon = std::filesystem::weakly_canonical(raw, ec);
  if (!ec && !canon.empty()) out.insert(canon.generic_string());
}

#if defined(__APPLE__) || defined(__linux__)
bool is_safe_runtime_prefix(const std::filesystem::path& raw) {
  if (raw.empty() || !raw.is_absolute()) return false;
  auto strip_trailing_slash = [](std::filesystem::path p) {
    p = p.lexically_normal();
    std::string s = p.generic_string();
    while (s.size() > 1 && s.back() == '/') s.pop_back();
    return std::filesystem::path(s);
  };
  auto check_one = [](const std::filesystem::path& p) {
    if (p.empty() || p == p.root_path()) return false;
    const std::string s = p.generic_string();
    if (s == "/" || s == "/usr" || s == "/Users" || s == "/home" ||
        s == "/root" || s == "/opt" || s == "/var" || s == "/tmp" ||
        s == "/private" || s == "/private/var" || s == "/private/tmp" ||
        s == "/etc" || s == "/private/etc") {
      return false;
    }
    const std::string par = p.parent_path().generic_string();
    return par != "/Users" && par != "/home";
  };
  const auto norm = strip_trailing_slash(raw);
  if (!check_one(norm)) return false;
  std::error_code ec;
  const auto canon_raw = std::filesystem::weakly_canonical(norm, ec);
  const auto canon = (!ec && !canon_raw.empty())
                         ? strip_trailing_slash(canon_raw)
                         : std::filesystem::path();
  if (!canon.empty() && !check_one(canon)) return false;
  if (const char* home = std::getenv("HOME"); home && *home) {
    const auto home_norm = strip_trailing_slash(std::filesystem::path(home));
    if (norm == home_norm || (!canon.empty() && canon == home_norm))
      return false;
    std::error_code hec;
    const auto home_canon_raw =
        std::filesystem::weakly_canonical(home_norm, hec);
    if (!hec && !home_canon_raw.empty()) {
      const auto home_canon = strip_trailing_slash(home_canon_raw);
      if (norm == home_canon || (!canon.empty() && canon == home_canon))
        return false;
    }
  }
  return true;
}

// Exposes a custom runtime prefix (<prefix>/bin -> <prefix> and <prefix>/lib)
// read-only so asdf/pyenv/conda/uv/mise/nvm runtimes can load their stdlib/libs.
void collect_runtime_paths(const std::string& exe,
                           std::set<std::string>* read_paths,
                           std::set<std::string>* dylib_dirs) {
  if (exe.empty()) return;
  std::set<std::filesystem::path> exe_variants;
  exe_variants.insert(std::filesystem::path(exe));
  std::error_code ec;
  const auto exe_real = std::filesystem::weakly_canonical(exe, ec);
  if (!ec && !exe_real.empty()) exe_variants.insert(exe_real);

  for (const auto& variant : exe_variants) {
    const auto parent = variant.parent_path();
    if (parent.empty()) continue;
    if (is_safe_runtime_prefix(parent)) {
      if (read_paths)
        collect_path_variants(parent.generic_string(), *read_paths);
      if (dylib_dirs)
        collect_path_variants(parent.generic_string(), *dylib_dirs);
    }
    if (parent.filename() == "bin") {
      const auto prefix = parent.parent_path();
      if (is_safe_runtime_prefix(prefix)) {
        if (read_paths)
          collect_path_variants(prefix.generic_string(), *read_paths);
        const auto lib_dir = prefix / "lib";
        std::error_code lec;
        const bool has_lib = std::filesystem::is_directory(lib_dir, lec);
        if (has_lib && read_paths)
          collect_path_variants(lib_dir.generic_string(), *read_paths);
        if (dylib_dirs) {
          collect_path_variants(prefix.generic_string(), *dylib_dirs);
          if (has_lib)
            collect_path_variants(lib_dir.generic_string(), *dylib_dirs);
        }
      }
    }
  }
}
#endif

#ifdef __APPLE__
bool sbpl_escape(const std::string& raw, std::string& out) {
  out.clear();
  out.reserve(raw.size() + 8);
  for (unsigned char c : raw) {
    if (c < 0x20 || c == 0x7f) return false;
    if (c == '\\' || c == '"') out.push_back('\\');
    out.push_back(static_cast<char>(c));
  }
  return !out.empty();
}

void emit_path_rules(std::ostringstream& sb, const char* op,
                     const std::set<std::string>& paths, bool is_literal) {
  if (paths.empty()) return;
  sb << "(" << op;
  const char* pred = is_literal ? "literal" : "subpath";
  std::string esc;
  for (const auto& p : paths) {
    if (sbpl_escape(p, esc)) sb << " (" << pred << " \"" << esc << "\")";
  }
  sb << ")\n";
}

std::string resolve_user_home() {
  if (const char* h = std::getenv("HOME"); h && h[0] == '/') return h;
  if (struct passwd* pw = getpwuid(getuid()); pw && pw->pw_dir && pw->pw_dir[0])
    return pw->pw_dir;
  return {};
}

// Builds a strict macOS Seatbelt profile: deny-default, no network (unless
// requested), no fork, and explicit read/write/dylib allowlists.
std::string build_seatbelt_profile(const std::string& exe,
                                   const WorkerLaunchPolicy& policy) {
  std::ostringstream sb;
  sb << "(version 1)\n"
     << "(deny default)\n"
     << "(import \"system.sb\")\n";
  if (!policy.allow_network) sb << "(deny network*)\n";
  sb << "(deny process-fork)\n";

  std::set<std::string> exec_literals;
  std::set<std::string> exec_subpaths;
  collect_path_variants(exe, exec_literals);
  for (const auto& p : policy.allow_exec) {
    std::error_code ec;
    if (std::filesystem::is_directory(p, ec))
      collect_path_variants(p, exec_subpaths);
    else
      collect_path_variants(p, exec_literals);
  }
  emit_path_rules(sb, "allow process-exec", exec_literals, true);
  emit_path_rules(sb, "allow process-exec", exec_subpaths, false);

  if (policy.allow_gpu) {
    // Metal / Dawn / IOSurface GPU access requires IOKit + Mach compiler lookup.
    sb << "(allow iokit-open)\n"
       << "(allow mach-lookup)\n"
       << "(allow ipc-posix-shm*)\n"
       << "(allow file-read-metadata)\n";
  } else {
    sb << "(allow mach-lookup)\n"
       << "(allow sysctl-read)\n"
       << "(allow file-read-metadata)\n";
  }
  if (!policy.allow_issue_ext.empty()) {
    std::set<std::string> ext_paths;
    for (const auto& p : policy.allow_issue_ext)
      collect_path_variants(p, ext_paths);
    emit_path_rules(sb, "allow file-issue-extension", ext_paths, false);
  }

  std::set<std::string> dylib_dirs =
      policy.allow_gpu
          ? std::set<std::string>{"/System", "/usr", "/Library",
                                  "/Applications/Xcode.app", "/opt/homebrew",
                                  "/usr/local"}
          : std::set<std::string>{"/System", "/usr", "/Library"};
  for (const auto& p : policy.allow_dylib) collect_path_variants(p, dylib_dirs);

  if (policy.allow_read_all_except_secrets) {
    collect_runtime_paths(exe, nullptr, &dylib_dirs);
    emit_path_rules(sb, "allow file-map-executable", dylib_dirs, false);
    sb << "(allow file-read* (subpath \"/\"))\n";
    if (const std::string home = resolve_user_home(); !home.empty()) {
      static constexpr const char* kSensitiveRel[] = {
          ".ssh",
          ".aws",
          ".gnupg",
          ".kube",
          ".netrc",
          ".config",
          ".docker",
          ".npmrc",
          ".pypirc",
          ".git-credentials",
          "Library/Keychains",
          "Library/Cookies",
      };
      std::set<std::string> denied_reads;
      for (const char* rel : kSensitiveRel)
        collect_path_variants(
            (std::filesystem::path(home) / rel).generic_string(), denied_reads);
      emit_path_rules(sb, "deny file-read*", denied_reads, false);
    }
  } else {
    std::set<std::string> read_paths = {
        "/System",
        "/usr",
        "/Library",
        "/Applications/Xcode.app",
        "/opt/homebrew",
        "/usr/local",
        "/private/etc",
        "/private/var/db",
        "/dev",
    };
    collect_runtime_paths(exe, &read_paths, &dylib_dirs);
    emit_path_rules(sb, "allow file-map-executable", dylib_dirs, false);

    for (const auto& p : policy.allow_read) collect_path_variants(p, read_paths);
    for (const auto& p : policy.allow_write) collect_path_variants(p, read_paths);
    emit_path_rules(sb, "allow file-read*", read_paths, false);
  }

  std::set<std::string> write_paths;
  for (const auto& p : policy.allow_write)
    collect_path_variants(p, write_paths);
  // Never allow dlopen/mmap-exec from any writable path (blocks drop-and-load).
  emit_path_rules(sb, "deny file-map-executable", write_paths, false);

  sb << "(allow file-write* (literal \"/dev/null\") (literal \"/dev/dtracehelper\"))\n";
  emit_path_rules(sb, "allow file-write*", write_paths, false);
  return sb.str();
}
#elif defined(_WIN32)
bool is_win32_allowed_env(const std::wstring& name) {
  static constexpr const wchar_t* kAllowed[] = {
      L"SystemRoot", L"WINDIR", L"PATH", L"PATHEXT",
      L"TEMP",       L"TMP",    L"ComSpec",
  };
  for (const wchar_t* a : kAllowed) {
    if (_wcsicmp(name.c_str(), a) == 0) return true;
  }
  return false;
}

// Subprocess::start copies parent env on Windows; blanking non-allowlisted keys
// strips secret values from the child environment block without breaking system paths.
void build_win32_clean_env(const WorkerLaunchPolicy& policy,
                           std::map<std::string, std::string>& env_out) {
  std::vector<std::wstring> explicit_keys;
  explicit_keys.reserve(policy.env.size());
  for (const auto& [k, _] : policy.env) explicit_keys.push_back(utf8_to_wide(k));

  auto has_explicit = [&](const std::wstring& name) {
    for (const auto& ek : explicit_keys) {
      if (_wcsicmp(name.c_str(), ek.c_str()) == 0) return true;
    }
    return false;
  };

  if (LPWCH parent_env = GetEnvironmentStringsW()) {
    for (const wchar_t* p = parent_env; *p;) {
      const std::wstring entry(p);
      p += entry.size() + 1;
      if (entry.empty() || entry[0] == L'=') continue;
      const size_t eq = entry.find(L'=');
      if (eq == std::wstring::npos || eq == 0) continue;
      const std::wstring key = entry.substr(0, eq);
      if (!is_win32_allowed_env(key) && !has_explicit(key)) {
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
    if (GetEnvironmentVariableW(wname, nullptr, 0) == 0 && !has_explicit(wname))
      env_out[name] = fallback;
  };
  ensure_default(L"SystemRoot", "SystemRoot", sys_root_u8);
  ensure_default(L"WINDIR", "WINDIR", sys_root_u8);
  ensure_default(L"PATH", "PATH", sys_root_u8 + "\\System32;" + sys_root_u8);
  ensure_default(L"ComSpec", "ComSpec", sys_root_u8 + "\\System32\\cmd.exe");

  for (const auto& [k, v] : policy.env) env_out[k] = v;
}

std::mutex& win32_jobs_mutex() {
  static std::mutex mu;
  return mu;
}

std::unordered_map<const WorkerProc*, HANDLE>& win32_jobs() {
  static std::unordered_map<const WorkerProc*, HANDLE> jobs;
  return jobs;
}

void close_win32_job(const WorkerProc* self) {
  HANDLE job = nullptr;
  {
    std::lock_guard<std::mutex> lock(win32_jobs_mutex());
    auto& jobs = win32_jobs();
    auto it = jobs.find(self);
    if (it != jobs.end()) {
      job = it->second;
      jobs.erase(it);
    }
  }
  if (job) CloseHandle(job);
}

void attach_win32_sandbox_job(const WorkerProc* self, int pid) {
  if (pid <= 0) return;
  HANDLE job = CreateJobObjectW(nullptr, nullptr);
  if (!job) return;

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
    static std::once_flag warn_once;
    std::call_once(warn_once, [] {
      std::fprintf(stderr,
                   "[motolii] worker sandbox: Win32 Job Object assignment failed\n");
    });
    return;
  }
  CloseHandle(h_proc);

  HANDLE prev = nullptr;
  {
    std::lock_guard<std::mutex> lock(win32_jobs_mutex());
    auto& jobs = win32_jobs();
    auto it = jobs.find(self);
    if (it != jobs.end()) prev = it->second;
    jobs[self] = job;
  }
  if (prev) CloseHandle(prev);
}
#elif defined(__linux__)
std::string find_linux_exe(const char* name,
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

bool is_bwrap_base_mount(const std::string& p) {
  return p == "/" || p == "/usr" || p == "/lib" || p == "/lib64" ||
         p == "/bin" || p == "/etc" || p == "/dev" || p == "/proc" ||
         p == "/tmp";
}

std::vector<std::string> wrap_linux_bwrap(const std::string& bwrap,
                                          const std::vector<std::string>& argv,
                                          const WorkerLaunchPolicy& policy) {
  std::vector<std::string> out = {
      bwrap,       "--die-with-parent", "--new-session",
      "--ro-bind", "/usr",              "/usr",
      "--ro-bind-try", "/lib",          "/lib",
      "--ro-bind-try", "/lib64",        "/lib64",
      "--ro-bind-try", "/bin",          "/bin",
      "--ro-bind-try", "/etc",          "/etc",
      "--dev",     "/dev",              "--proc",
      "/proc",     "--tmpfs",           "/tmp",
  };

  std::set<std::string> write_paths;
  for (const auto& p : policy.allow_write)
    collect_path_variants(p, write_paths);

  std::set<std::string> read_paths;
  collect_runtime_paths(argv[0], &read_paths, nullptr);
  if (!policy.cwd.empty()) collect_path_variants(policy.cwd, read_paths);
  for (const auto& p : policy.allow_read) collect_path_variants(p, read_paths);
  for (const auto& p : policy.allow_exec) collect_path_variants(p, read_paths);
  for (const auto& p : policy.allow_dylib) collect_path_variants(p, read_paths);

  for (const auto& p : read_paths) {
    if (is_bwrap_base_mount(p) || write_paths.count(p)) continue;
    out.push_back("--ro-bind-try");
    out.push_back(p);
    out.push_back(p);
  }
  for (const auto& p : write_paths) {
    if (is_bwrap_base_mount(p)) continue;
    out.push_back("--bind-try");
    out.push_back(p);
    out.push_back(p);
  }
  if (!policy.allow_network) out.push_back("--unshare-net");
  out.push_back("--");
  for (const auto& a : argv) out.push_back(a);
  return out;
}

void cap_linux_rlimit(pid_t pid, int resource, rlim_t cap) {
  struct rlimit cur{};
  if (::prlimit(pid, resource, nullptr, &cur) != 0) return;
  struct rlimit next = cur;
  if (next.rlim_max == RLIM_INFINITY || next.rlim_max > cap)
    next.rlim_max = cap;
  if (next.rlim_cur == RLIM_INFINITY || next.rlim_cur > next.rlim_max)
    next.rlim_cur = next.rlim_max;
  (void)::prlimit(pid, resource, &next, nullptr);
}

void apply_linux_rlimits(int pid) {
  if (pid <= 0) return;
  const pid_t p = static_cast<pid_t>(pid);
  cap_linux_rlimit(p, RLIMIT_CORE, 0);
  cap_linux_rlimit(p, RLIMIT_AS, static_cast<rlim_t>(16ULL * 1024 * 1024 * 1024));
  cap_linux_rlimit(p, RLIMIT_NPROC, 1024);
}
#endif

}  // namespace

WorkerProc::~WorkerProc() { stop(); }

void WorkerProc::stop(int grace_ms) {
  proc_.stop(grace_ms);
#ifdef _WIN32
  close_win32_job(this);
#endif
}

bool WorkerProc::start(const std::vector<std::string>& argv,
                       const WorkerLaunchPolicy* policy) {
  stop();
  if (argv.empty() || argv[0].empty()) return false;
  if (policy && policy->check_exe_exists) {
    std::error_code ec;
#ifdef _WIN32
    if (!std::filesystem::exists(std::filesystem::path(utf8_to_wide(argv[0])),
                                 ec))
      return false;
#else
    if (!std::filesystem::exists(argv[0], ec)) return false;
#endif
  }

  std::vector<std::string> exec_args;
#ifdef __APPLE__
  if (policy && policy->sandbox) {
    exec_args.reserve(argv.size() + 4);
    exec_args.push_back("/usr/bin/sandbox-exec");
    exec_args.push_back("-p");
    exec_args.push_back(build_seatbelt_profile(argv[0], *policy));
    exec_args.push_back("--");
    for (const auto& a : argv) exec_args.push_back(a);
  } else {
    exec_args = argv;
  }
#elif defined(__linux__)
  if (policy && policy->sandbox) {
    const std::string bwrap =
        policy->allow_read_all_except_secrets
            ? std::string{}
            : find_linux_exe("bwrap", {"/usr/bin/bwrap", "/bin/bwrap",
                                       "/usr/local/bin/bwrap"});
    if (!bwrap.empty()) {
      exec_args = wrap_linux_bwrap(bwrap, argv, *policy);
    } else {
      if (!policy->allow_read_all_except_secrets) {
        static std::once_flag warn_once;
        std::call_once(warn_once, [] {
          std::fprintf(
              stderr,
              "[motolii] worker sandbox: bwrap unavailable on PATH; using "
              "no-new-privs + prlimit fallback\n");
        });
      }
      const std::string setpriv =
          find_linux_exe("setpriv", {"/usr/bin/setpriv", "/bin/setpriv"});
      if (!setpriv.empty()) {
        exec_args.reserve(argv.size() + 3);
        exec_args.push_back(setpriv);
        exec_args.push_back("--no-new-privs");
        exec_args.push_back("--");
        for (const auto& a : argv) exec_args.push_back(a);
      } else {
        exec_args = argv;
      }
    }
  } else {
    exec_args = argv;
  }
#else
  exec_args = argv;
#endif

  SubprocessOptions opts;
  if (policy) {
    opts.cwd = policy->cwd;
    if (policy->clean_env) {
      opts.clean_env = true;
#ifdef _WIN32
      build_win32_clean_env(*policy, opts.env);
#else
      opts.env = {
          {"PATH", "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin"},
          {"LANG", "C.UTF-8"},
          {"LC_ALL", "C.UTF-8"},
          {"HOME", "/nonexistent"},
      };
      for (const auto& [k, v] : policy->env) opts.env[k] = v;
#endif
    } else {
      opts.env = policy->env;
    }
  } else {
    opts.search_path = true;
  }
  if (!proc_.start(exec_args, opts)) return false;

#ifdef _WIN32
  if (policy && policy->sandbox) attach_win32_sandbox_job(this, proc_.pid());
#elif defined(__linux__)
  if (policy && policy->sandbox) apply_linux_rlimits(proc_.pid());
#endif
  return true;
}

}  // namespace motolii
