// Cross-platform persistent subprocess with timed line-based pipe I/O.
#include "community/worker/worker_proc.h"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <csignal>
#include <cstdint>
#include <filesystem>
#include <set>
#include <sstream>
#include <system_error>
#include <thread>

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#else
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <sys/wait.h>
#include <unistd.h>
#endif

namespace motolii {

namespace {

using Clock = std::chrono::steady_clock;
constexpr size_t kMaxLineBytes = 4u * 1024u * 1024u;

#ifdef __APPLE__
bool sbpl_escape(const std::string& raw, std::string& out) {
  out.clear();
  out.reserve(raw.size() + 8);
  for (unsigned char c : raw) {
    if (c < 0x20 || c == 0x7f) return false;
    if (c == '\\' || c == '"') out.push_back('\\');
    out.push_back((char)c);
  }
  return !out.empty();
}

void collect_path_variants(const std::string& raw,
                           std::set<std::string>& out) {
  if (raw.empty()) return;
  out.insert(raw);
  std::error_code ec;
  const auto canon = std::filesystem::weakly_canonical(raw, ec);
  if (!ec && !canon.empty()) out.insert(canon.generic_string());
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

// Builds a strict macOS Seatbelt profile: deny-default, no network, no fork,
// read only system/runtime/Motolii/target-script paths, write only to explicit
// non-executable SHM directories.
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

  // Metal / Dawn / IOSurface GPU access requires IOKit + Mach compiler lookup.
  sb << "(allow iokit-open)\n"
     << "(allow mach-lookup)\n"
     << "(allow ipc-posix-shm*)\n"
     << "(allow file-read-metadata)\n";
  if (!policy.allow_issue_ext.empty()) {
    std::set<std::string> ext_paths;
    for (const auto& p : policy.allow_issue_ext) collect_path_variants(p, ext_paths);
    emit_path_rules(sb, "allow file-issue-extension", ext_paths, false);
  }

  std::set<std::string> dylib_dirs = {
      "/System",
      "/usr",
      "/Library",
      "/Applications/Xcode.app",
      "/opt/homebrew",
      "/usr/local",
  };
  {
    std::error_code ec;
    const auto exe_real = std::filesystem::weakly_canonical(exe, ec);
    const auto parent =
        (!ec && !exe_real.empty()) ? exe_real.parent_path()
                                   : std::filesystem::path(exe).parent_path();
    if (!parent.empty()) collect_path_variants(parent.generic_string(), dylib_dirs);
  }
  for (const auto& p : policy.allow_dylib) collect_path_variants(p, dylib_dirs);
  emit_path_rules(sb, "allow file-map-executable", dylib_dirs, false);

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
  for (const auto& p : policy.allow_read) collect_path_variants(p, read_paths);
  for (const auto& p : policy.allow_write) collect_path_variants(p, read_paths);
  emit_path_rules(sb, "allow file-read*", read_paths, false);

  std::set<std::string> write_paths;
  for (const auto& p : policy.allow_write) collect_path_variants(p, write_paths);
  // Never allow dlopen/mmap-exec from any writable path (blocks drop-and-load).
  emit_path_rules(sb, "deny file-map-executable", write_paths, false);

  sb << "(allow file-write* (literal \"/dev/null\") (literal \"/dev/dtracehelper\"))\n";
  emit_path_rules(sb, "allow file-write*", write_paths, false);
  return sb.str();
}
#endif

int remaining_ms(Clock::time_point deadline) {
  const auto now = Clock::now();
  if (now >= deadline) return 0;
  return (int)std::chrono::duration_cast<std::chrono::milliseconds>(deadline -
                                                                    now)
      .count();
}

#ifdef _WIN32
std::wstring utf8_to_wide(const std::string& s) {
  if (s.empty()) return {};
  const int need = MultiByteToWideChar(CP_UTF8, 0, s.data(), (int)s.size(),
                                       nullptr, 0);
  if (need <= 0) return {};
  std::wstring out((size_t)need, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, s.data(), (int)s.size(), out.data(), need);
  return out;
}

std::wstring quote_win_arg(const std::wstring& arg) {
  if (!arg.empty() && arg.find_first_of(L" \t\n\v\"") == std::wstring::npos)
    return arg;
  std::wstring out = L"\"";
  size_t slashes = 0;
  for (wchar_t c : arg) {
    if (c == L'\\') {
      ++slashes;
    } else if (c == L'"') {
      out.append(slashes * 2 + 1, L'\\');
      out.push_back(L'"');
      slashes = 0;
    } else {
      out.append(slashes, L'\\');
      out.push_back(c);
      slashes = 0;
    }
  }
  out.append(slashes * 2, L'\\');
  out.push_back(L'"');
  return out;
}

bool make_overlapped_pipe(bool parent_writes, HANDLE& parent, HANDLE& child) {
  static std::atomic<uint64_t> seq{0};
  const uint64_t id = ++seq;
  const std::wstring name = L"\\\\.\\pipe\\motolii_wrk_" +
                            std::to_wstring(GetCurrentProcessId()) + L"_" +
                            std::to_wstring(id);
  const DWORD open_mode =
      (parent_writes ? PIPE_ACCESS_OUTBOUND : PIPE_ACCESS_INBOUND) |
      FILE_FLAG_OVERLAPPED | FILE_FLAG_FIRST_PIPE_INSTANCE;
  parent = CreateNamedPipeW(name.c_str(), open_mode,
                            PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT, 1,
                            65536, 65536, 0, nullptr);
  if (parent == INVALID_HANDLE_VALUE) {
    parent = nullptr;
    return false;
  }
  SECURITY_ATTRIBUTES sa{};
  sa.nLength = sizeof(sa);
  sa.bInheritHandle = TRUE;
  child = CreateFileW(name.c_str(),
                      parent_writes ? GENERIC_READ : GENERIC_WRITE, 0, &sa,
                      OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (child == INVALID_HANDLE_VALUE) {
    CloseHandle(parent);
    parent = nullptr;
    child = nullptr;
    return false;
  }
  return true;
}

bool overlapped_io(HANDLE h, bool is_write, uint8_t* buf, DWORD len,
                   int timeout_ms, DWORD& done, bool& eof) {
  done = 0;
  eof = false;
  HANDLE ev = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  if (!ev) return false;
  OVERLAPPED ov{};
  ov.hEvent = ev;
  BOOL ok = is_write ? WriteFile(h, buf, len, &done, &ov)
                     : ReadFile(h, buf, len, &done, &ov);
  if (!ok) {
    const DWORD err = GetLastError();
    if (err == ERROR_IO_PENDING) {
      const DWORD w = WaitForSingleObject(ev, (DWORD)std::max(1, timeout_ms));
      if (w == WAIT_OBJECT_0) {
        ok = GetOverlappedResult(h, &ov, &done, FALSE);
        if (!ok) {
          const DWORD rerr = GetLastError();
          if (rerr == ERROR_BROKEN_PIPE || rerr == ERROR_PIPE_NOT_CONNECTED)
            eof = true;
        }
      } else {
        CancelIoEx(h, &ov);
        GetOverlappedResult(h, &ov, &done, TRUE);
        ok = FALSE;
      }
    } else if (err == ERROR_BROKEN_PIPE || err == ERROR_PIPE_NOT_CONNECTED) {
      eof = true;
    }
  }
  CloseHandle(ev);
  return ok != FALSE;
}
#endif

}  // namespace

WorkerProc::~WorkerProc() { stop(); }

bool WorkerProc::alive() const {
#ifdef _WIN32
  return proc_ != nullptr && to_child_ != nullptr && from_child_ != nullptr;
#else
  return pid_ > 0 && to_child_ >= 0 && from_child_ >= 0;
#endif
}

bool WorkerProc::start(const std::vector<std::string>& argv,
                       const WorkerLaunchPolicy* policy) {
  stop();
  if (argv.empty() || argv[0].empty()) return false;

#ifdef _WIN32
  HANDLE p_in = nullptr, c_in = nullptr;
  HANDLE p_out = nullptr, c_out = nullptr;
  if (!make_overlapped_pipe(true, p_in, c_in)) return false;
  if (!make_overlapped_pipe(false, p_out, c_out)) {
    CloseHandle(p_in);
    CloseHandle(c_in);
    return false;
  }
  SECURITY_ATTRIBUTES sa{};
  sa.nLength = sizeof(sa);
  sa.bInheritHandle = TRUE;
  HANDLE nul = CreateFileW(L"NUL", GENERIC_WRITE, FILE_SHARE_WRITE, &sa,
                           OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);

  std::wstring cmd;
  for (size_t i = 0; i < argv.size(); ++i) {
    if (i) cmd.push_back(L' ');
    cmd += quote_win_arg(utf8_to_wide(argv[i]));
  }
  std::vector<wchar_t> cmd_buf(cmd.begin(), cmd.end());
  cmd_buf.push_back(L'\0');

  std::wstring cwd_w;
  const wchar_t* cwd_ptr = nullptr;
  if (policy && !policy->cwd.empty()) {
    cwd_w = utf8_to_wide(policy->cwd);
    cwd_ptr = cwd_w.c_str();
  }

  STARTUPINFOW si{};
  si.cb = sizeof(si);
  si.dwFlags = STARTF_USESTDHANDLES;
  si.hStdInput = c_in;
  si.hStdOutput = c_out;
  si.hStdError = nul != INVALID_HANDLE_VALUE ? nul : GetStdHandle(STD_ERROR_HANDLE);

  // No OS sandbox exists here yet, so keep the user's runtime paths and let policy override individual variables.
  std::wstring env_block;
  if (policy) {
    struct NoCase {
      bool operator()(const std::wstring& a, const std::wstring& b) const {
        return _wcsicmp(a.c_str(), b.c_str()) < 0;   // (CreateProcess wants the block sorted by name, ignoring case)
      }
    };
    std::map<std::wstring, std::wstring, NoCase> env_map;
    if (LPWCH parent_env = GetEnvironmentStringsW()) {
      for (const wchar_t* p = parent_env; *p;) {
        const std::wstring entry(p);
        p += entry.size() + 1;
        if (entry.empty() || entry[0] == L'=') continue;
        const size_t eq = entry.find(L'=');
        if (eq != std::wstring::npos && eq > 0)
          env_map[entry.substr(0, eq)] = entry.substr(eq + 1);
      }
      FreeEnvironmentStringsW(parent_env);
    }
    wchar_t sys_root[MAX_PATH] = L"C:\\Windows";
    GetEnvironmentVariableW(L"SystemRoot", sys_root, MAX_PATH);
    if (!env_map.count(L"SystemRoot")) env_map[L"SystemRoot"] = sys_root;
    if (!env_map.count(L"windir")) env_map[L"windir"] = sys_root;
    if (!env_map.count(L"PATH"))
      env_map[L"PATH"] = std::wstring(sys_root) + L"\\System32;" + sys_root;
    for (const auto& [k, v] : policy->env) env_map[utf8_to_wide(k)] = utf8_to_wide(v);
    for (const auto& [k, v] : env_map) env_block += k + L"=" + v + L'\0';
    env_block.push_back(L'\0');
  }

  PROCESS_INFORMATION pi{};
  const BOOL ok = CreateProcessW(
      nullptr, cmd_buf.data(), nullptr, nullptr, TRUE,
      CREATE_NO_WINDOW | (policy ? CREATE_UNICODE_ENVIRONMENT : 0),
      policy ? env_block.data() : nullptr, cwd_ptr, &si, &pi);
  CloseHandle(c_in);
  CloseHandle(c_out);
  if (nul != INVALID_HANDLE_VALUE) CloseHandle(nul);
  if (!ok) {
    CloseHandle(p_in);
    CloseHandle(p_out);
    return false;
  }
  CloseHandle(pi.hThread);
  proc_ = pi.hProcess;
  win_pid_ = (int)pi.dwProcessId;
  to_child_ = p_in;
  from_child_ = p_out;
  return true;
#else
  // Prepare final argv, clean environment, and Seatbelt profile BEFORE fork()
  // so the child performs only async-signal-safe syscalls.
  std::vector<std::string> exec_args;
#ifdef __APPLE__
  const bool use_seatbelt = policy && policy->sandbox;
  if (use_seatbelt) {
    exec_args.reserve(argv.size() + 4);
    exec_args.push_back("/usr/bin/sandbox-exec");
    exec_args.push_back("-p");
    exec_args.push_back(build_seatbelt_profile(argv[0], *policy));
    exec_args.push_back("--");
    for (const auto& a : argv) exec_args.push_back(a);
  } else {
    exec_args = argv;
  }
#else
  exec_args = argv;
#endif
  std::vector<char*> cargv;
  cargv.reserve(exec_args.size() + 1);
  for (const std::string& a : exec_args)
    cargv.push_back(const_cast<char*>(a.c_str()));
  cargv.push_back(nullptr);

  std::vector<std::string> env_storage;
  std::vector<char*> cenvp;
  const bool use_clean_env = (policy != nullptr);
  if (use_clean_env) {
    std::map<std::string, std::string> env_map = {
        {"PATH", "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin"},
        {"LANG", "C.UTF-8"},
        {"LC_ALL", "C.UTF-8"},
        {"HOME", "/nonexistent"},
    };
    for (const auto& [k, v] : policy->env) env_map[k] = v;
    env_storage.reserve(env_map.size());
    for (const auto& [k, v] : env_map) env_storage.push_back(k + "=" + v);
    cenvp.reserve(env_storage.size() + 1);
    for (const std::string& e : env_storage)
      cenvp.push_back(const_cast<char*>(e.c_str()));
    cenvp.push_back(nullptr);
  }
  const char* child_cwd =
      (policy && !policy->cwd.empty()) ? policy->cwd.c_str() : nullptr;

  int in_pipe[2] = {-1, -1};
  int out_pipe[2] = {-1, -1};
  if (::pipe(in_pipe) != 0) return false;
  if (::pipe(out_pipe) != 0) {
    ::close(in_pipe[0]), ::close(in_pipe[1]);
    return false;
  }
  for (int fd : {in_pipe[1], out_pipe[0]}) {
    const int flags = ::fcntl(fd, F_GETFD, 0);
    if (flags >= 0) ::fcntl(fd, F_SETFD, flags | FD_CLOEXEC);
  }
  const pid_t pid = ::fork();
  if (pid < 0) {
    ::close(in_pipe[0]), ::close(in_pipe[1]);
    ::close(out_pipe[0]), ::close(out_pipe[1]);
    return false;
  }
  if (pid == 0) {
    ::setpgid(0, 0);
    ::dup2(in_pipe[0], STDIN_FILENO);
    ::dup2(out_pipe[1], STDOUT_FILENO);
    const int devnull = ::open("/dev/null", O_WRONLY);
    if (devnull >= 0) {
      ::dup2(devnull, STDERR_FILENO);
    }
    long max_fd = ::sysconf(_SC_OPEN_MAX);
    if (max_fd < 0 || max_fd > 4096) max_fd = 4096;
    for (int fd = 3; fd < (int)max_fd; ++fd) ::close(fd);
    if (child_cwd) (void)::chdir(child_cwd);
    if (use_clean_env)
      ::execve(cargv[0], cargv.data(), cenvp.data());
    else
      ::execvp(cargv[0], cargv.data());
    ::_exit(127);
  }
  ::setpgid(pid, pid);
  ::close(in_pipe[0]);
  ::close(out_pipe[1]);
  for (int fd : {in_pipe[1], out_pipe[0]}) {
    const int fl = ::fcntl(fd, F_GETFL, 0);
    if (fl >= 0) ::fcntl(fd, F_SETFL, fl | O_NONBLOCK);
  }
  pid_ = pid;
  to_child_ = in_pipe[1];
  from_child_ = out_pipe[0];
  return true;
#endif
}

bool WorkerProc::write_line(const std::string& line, int timeout_ms) {
  if (!alive()) return false;
  std::string payload = line;
  payload.push_back('\n');
  const auto deadline = Clock::now() + std::chrono::milliseconds(timeout_ms);
  size_t off = 0;
  while (off < payload.size()) {
    const int rem = remaining_ms(deadline);
    if (rem <= 0) return false;
#ifdef _WIN32
    DWORD wrote = 0;
    bool eof = false;
    const DWORD chunk = (DWORD)std::min<size_t>(payload.size() - off, 1 << 20);
    if (!overlapped_io(to_child_, true,
                       reinterpret_cast<uint8_t*>(payload.data() + off), chunk,
                       rem, wrote, eof) ||
        wrote == 0)
      return false;
    off += wrote;
#else
    struct pollfd pfd{to_child_, POLLOUT, 0};
    const int r = ::poll(&pfd, 1, rem);
    if (r < 0) {
      if (errno == EINTR) continue;
      return false;
    }
    if (r == 0 || (pfd.revents & (POLLERR | POLLHUP | POLLNVAL))) return false;
    const ssize_t n = ::write(to_child_, payload.data() + off, payload.size() - off);
    if (n < 0) {
      if (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK) continue;
      return false;
    }
    if (n == 0) return false;
    off += (size_t)n;
#endif
  }
  return true;
}

bool WorkerProc::read_line(std::string& out, int timeout_ms) {
  out.clear();
  if (!alive() && read_buf_.empty()) return false;
  const auto deadline = Clock::now() + std::chrono::milliseconds(timeout_ms);
  for (;;) {
    const size_t nl = read_buf_.find('\n');
    if (nl != std::string::npos) {
      out = read_buf_.substr(0, nl);
      if (!out.empty() && out.back() == '\r') out.pop_back();
      read_buf_.erase(0, nl + 1);
      return true;
    }
    if (!alive()) return false;
    const int rem = remaining_ms(deadline);
    if (rem <= 0) return false;
    uint8_t tmp[4096];
#ifdef _WIN32
    DWORD got = 0;
    bool eof = false;
    if (!overlapped_io(from_child_, false, tmp, sizeof(tmp), rem, got, eof) ||
        got == 0)
      return false;
    read_buf_.append(reinterpret_cast<const char*>(tmp), got);
#else
    struct pollfd pfd{from_child_, POLLIN, 0};
    const int r = ::poll(&pfd, 1, rem);
    if (r < 0) {
      if (errno == EINTR) continue;
      return false;
    }
    if (r == 0) return false;
    const ssize_t n = ::read(from_child_, tmp, sizeof(tmp));
    if (n < 0) {
      if (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK) continue;
      return false;
    }
    if (n == 0) return false;
    read_buf_.append(reinterpret_cast<const char*>(tmp), (size_t)n);
#endif
    if (read_buf_.size() > kMaxLineBytes) {
      read_buf_.clear();
      return false;
    }
  }
}

void WorkerProc::stop() {
  read_buf_.clear();
#ifdef _WIN32
  if (to_child_) CloseHandle(to_child_), to_child_ = nullptr;
  if (from_child_) CloseHandle(from_child_), from_child_ = nullptr;
  if (proc_) {
    if (WaitForSingleObject(proc_, 150) != WAIT_OBJECT_0) {
      TerminateProcess(proc_, 1);
      WaitForSingleObject(proc_, 500);
    }
    CloseHandle(proc_), proc_ = nullptr;
  }
#else
  if (to_child_ >= 0) ::close(to_child_), to_child_ = -1;
  if (from_child_ >= 0) ::close(from_child_), from_child_ = -1;
  if (pid_ > 0) {
    int status = 0;
    bool reaped = false;
    for (int i = 0; i < 15; ++i) {
      const pid_t w = ::waitpid(pid_, &status, WNOHANG);
      if (w == pid_ || w < 0) {
        reaped = true;
        break;
      }
      std::this_thread::sleep_for(std::chrono::milliseconds(10));
    }
    if (!reaped) {
      ::kill(-pid_, SIGKILL);
      ::kill(pid_, SIGKILL);
      ::waitpid(pid_, &status, 0);
    }
    pid_ = -1;
  }
#endif
}

}  // namespace motolii
