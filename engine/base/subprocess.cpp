// Cross-platform subprocess with timed pipe I/O and process-group teardown.
#include "base/subprocess.h"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <csignal>
#include <cstring>
#include <filesystem>
#include <mutex>
#include <system_error>
#include <thread>

#include "base/text_util.h"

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
#ifdef __APPLE__
#include <crt_externs.h>
#else
extern char** environ;
#endif
#endif

namespace motolii {

namespace {

using Clock = std::chrono::steady_clock;
constexpr size_t kMaxLineBytes = 4u * 1024u * 1024u;

int remaining_ms(Clock::time_point deadline) {
  const auto now = Clock::now();
  if (now >= deadline) return 0;
  return static_cast<int>(
      std::chrono::duration_cast<std::chrono::milliseconds>(deadline - now)
          .count());
}

#ifdef _WIN32
// Quotes one argument per CommandLineToArgvW rules.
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

// Creates an overlapped named pipe pair: `parent` is non-inheritable and
// supports timed OVERLAPPED I/O; `child` is inheritable for STARTUPINFOEXW.
bool make_overlapped_pipe(bool parent_writes, HANDLE& parent, HANDLE& child) {
  static std::atomic<uint64_t> seq{0};
  const uint64_t id = ++seq;
  const std::wstring name = L"\\\\.\\pipe\\motolii_sub_" +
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

enum class ReadResult { Data, Eof, Error };

ReadResult read_some(void* handle, uint8_t* buf, size_t cap,
                     Clock::time_point deadline, size_t& got) {
  got = 0;
  const int rem = remaining_ms(deadline);
  if (rem <= 0) return ReadResult::Error;
  const DWORD chunk = static_cast<DWORD>(std::min<size_t>(cap, 1 << 20));
  DWORD n = 0;
  bool eof = false;
  const bool ok = overlapped_io(static_cast<HANDLE>(handle), false, buf, chunk,
                                rem, n, eof);
  if (ok && n > 0) {
    got = static_cast<size_t>(n);
    return ReadResult::Data;
  }
  return (eof || (ok && n == 0)) ? ReadResult::Eof : ReadResult::Error;
}
#else
enum class ReadResult { Data, Eof, Error };

ReadResult read_some(int fd, uint8_t* buf, size_t cap,
                     Clock::time_point deadline, size_t& got) {
  got = 0;
  for (;;) {
    const int rem = remaining_ms(deadline);
    if (rem <= 0) return ReadResult::Error;
    struct pollfd pfd{fd, POLLIN, 0};
    const int r = ::poll(&pfd, 1, rem);
    if (r < 0) {
      if (errno == EINTR) continue;
      return ReadResult::Error;
    }
    if (r == 0) return ReadResult::Error;
    const ssize_t n = ::read(fd, buf, cap);
    if (n > 0) {
      got = static_cast<size_t>(n);
      return ReadResult::Data;
    }
    if (n == 0) return ReadResult::Eof;
    if (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK) continue;
    return ReadResult::Error;
  }
}
#endif

}  // namespace

Subprocess::~Subprocess() { stop(); }

bool Subprocess::alive() const {
#ifdef _WIN32
  return proc_ != nullptr && from_child_ != nullptr;
#else
  return pid_ > 0 && from_child_ >= 0;
#endif
}

bool Subprocess::start(const std::vector<std::string>& argv,
                       const SubprocessOptions& opts) {
  if (argv.empty() || argv[0].empty()) {
    stop();
    return false;
  }
  std::vector<std::string> args(argv.begin() + 1, argv.end());
  return start(argv[0], args, opts);
}

bool Subprocess::start(const std::string& exe,
                       const std::vector<std::string>& args,
                       const SubprocessOptions& opts) {
  stop();
  if (exe.empty()) return false;

  if (opts.check_exe_exists) {
    std::error_code ec;
#ifdef _WIN32
    if (!std::filesystem::exists(std::filesystem::path(utf8_to_wide(exe)), ec))
      return false;
#else
    if (!std::filesystem::exists(exe, ec)) return false;
#endif
  }

#ifdef _WIN32
  HANDLE p_in = nullptr, c_in = nullptr;
  HANDLE p_out = nullptr, c_out = nullptr;
  if (!make_overlapped_pipe(true, p_in, c_in)) return false;
  if (!make_overlapped_pipe(false, p_out, c_out)) {
    CloseHandle(p_in);
    CloseHandle(c_in);
    return false;
  }
  HANDLE c_err = INVALID_HANDLE_VALUE;
  if (!opts.merge_stderr) {
    SECURITY_ATTRIBUTES sa{};
    sa.nLength = sizeof(sa);
    sa.bInheritHandle = TRUE;
    c_err = CreateFileW(L"NUL", GENERIC_WRITE,
                        FILE_SHARE_READ | FILE_SHARE_WRITE, &sa, OPEN_EXISTING,
                        FILE_ATTRIBUTE_NORMAL, nullptr);
  }

  HANDLE inherit_handles[3] = {c_in, c_out, c_err};
  const DWORD inherit_count =
      (!opts.merge_stderr && c_err != INVALID_HANDLE_VALUE) ? 3u : 2u;

  STARTUPINFOEXW siex{};
  siex.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
  siex.StartupInfo.hStdInput = c_in;
  siex.StartupInfo.hStdOutput = c_out;
  siex.StartupInfo.hStdError =
      opts.merge_stderr ? c_out
                        : (c_err != INVALID_HANDLE_VALUE ? c_err : c_out);

  // Restrict inheritance to the child's stdio handles so unrelated parent
  // handles never leak across CreateProcessW.
  SIZE_T attr_bytes = 0;
  InitializeProcThreadAttributeList(nullptr, 1, 0, &attr_bytes);
  std::vector<uint8_t> attr_buf(attr_bytes);
  bool has_attr_list = false;
  if (attr_bytes > 0) {
    siex.lpAttributeList =
        reinterpret_cast<LPPROC_THREAD_ATTRIBUTE_LIST>(attr_buf.data());
    if (InitializeProcThreadAttributeList(siex.lpAttributeList, 1, 0,
                                          &attr_bytes)) {
      has_attr_list = true;
      if (!UpdateProcThreadAttribute(
              siex.lpAttributeList, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST,
              inherit_handles, inherit_count * sizeof(HANDLE), nullptr,
              nullptr)) {
        DeleteProcThreadAttributeList(siex.lpAttributeList);
        siex.lpAttributeList = nullptr;
        has_attr_list = false;
      }
    } else {
      siex.lpAttributeList = nullptr;
    }
  }
  siex.StartupInfo.cb =
      has_attr_list ? sizeof(STARTUPINFOEXW) : sizeof(STARTUPINFOW);

  std::wstring cmd = quote_win_arg(utf8_to_wide(exe));
  for (const std::string& a : args) {
    cmd.push_back(L' ');
    cmd += quote_win_arg(utf8_to_wide(a));
  }
  std::vector<wchar_t> cmd_buf(cmd.begin(), cmd.end());
  cmd_buf.push_back(L'\0');

  std::wstring cwd_w;
  const wchar_t* cwd_ptr = nullptr;
  if (!opts.cwd.empty()) {
    cwd_w = utf8_to_wide(opts.cwd);
    cwd_ptr = cwd_w.c_str();
  }

  // Keep parent runtime paths on Windows (no OS sandbox here yet) and apply
  // requested environment overrides in case-insensitive sorted order.
  const bool has_env_block = opts.clean_env || !opts.env.empty();
  std::wstring env_block;
  if (has_env_block) {
    struct NoCase {
      bool operator()(const std::wstring& a, const std::wstring& b) const {
        return _wcsicmp(a.c_str(), b.c_str()) < 0;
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
    for (const auto& [k, v] : opts.env)
      env_map[utf8_to_wide(k)] = utf8_to_wide(v);
    for (const auto& [k, v] : env_map) env_block += k + L"=" + v + L'\0';
    env_block.push_back(L'\0');
  }

  PROCESS_INFORMATION pi{};
  const DWORD flags = CREATE_NO_WINDOW |
                      (has_attr_list ? EXTENDED_STARTUPINFO_PRESENT : 0) |
                      (has_env_block ? CREATE_UNICODE_ENVIRONMENT : 0);
  const BOOL ok = CreateProcessW(
      nullptr, cmd_buf.data(), nullptr, nullptr, TRUE, flags,
      has_env_block ? env_block.data() : nullptr, cwd_ptr, &siex.StartupInfo,
      &pi);
  if (has_attr_list) DeleteProcThreadAttributeList(siex.lpAttributeList);
  CloseHandle(c_in);
  CloseHandle(c_out);
  if (c_err != INVALID_HANDLE_VALUE) CloseHandle(c_err);
  if (!ok) {
    CloseHandle(p_in);
    CloseHandle(p_out);
    return false;
  }
  CloseHandle(pi.hThread);
  if (opts.close_stdin_after_start) {
    CloseHandle(p_in);
    p_in = nullptr;
  }
  proc_ = pi.hProcess;
  win_pid_ = static_cast<int>(pi.dwProcessId);
  to_child_ = p_in;
  from_child_ = p_out;
  return true;
#else
  static std::once_flag sigpipe_once;
  std::call_once(sigpipe_once, [] { std::signal(SIGPIPE, SIG_IGN); });

  // Prepare argv and envp BEFORE fork() so the child calls only
  // async-signal-safe syscalls.
  std::vector<char*> cargv;
  cargv.reserve(args.size() + 2);
  cargv.push_back(const_cast<char*>(exe.c_str()));
  for (const std::string& a : args) cargv.push_back(const_cast<char*>(a.c_str()));
  cargv.push_back(nullptr);

  std::vector<std::string> env_storage;
  std::vector<char*> cenvp;
  const bool use_custom_env = opts.clean_env || !opts.env.empty();
  if (use_custom_env) {
    std::map<std::string, std::string> env_map;
    if (!opts.clean_env) {
#ifdef __APPLE__
      char** raw_env = *_NSGetEnviron();
#else
      char** raw_env = environ;
#endif
      if (raw_env) {
        for (char** ep = raw_env; *ep; ++ep) {
          const char* eq = std::strchr(*ep, '=');
          if (eq && eq != *ep) {
            env_map[std::string(*ep, static_cast<size_t>(eq - *ep))] =
                std::string(eq + 1);
          }
        }
      }
    }
    for (const auto& [k, v] : opts.env) env_map[k] = v;
    env_storage.reserve(env_map.size());
    for (const auto& [k, v] : env_map) env_storage.push_back(k + "=" + v);
    cenvp.reserve(env_storage.size() + 1);
    for (const std::string& e : env_storage)
      cenvp.push_back(const_cast<char*>(e.c_str()));
    cenvp.push_back(nullptr);
  }
  const char* child_cwd = opts.cwd.empty() ? nullptr : opts.cwd.c_str();

  int in_pipe[2] = {-1, -1};
  int out_pipe[2] = {-1, -1};
  if (::pipe(in_pipe) != 0) return false;
  if (::pipe(out_pipe) != 0) {
    ::close(in_pipe[0]), ::close(in_pipe[1]);
    return false;
  }
  for (int fd : {in_pipe[0], in_pipe[1], out_pipe[0], out_pipe[1]}) {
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
    if (opts.merge_stderr) {
      ::dup2(out_pipe[1], STDERR_FILENO);
    } else {
      const int devnull = ::open("/dev/null", O_WRONLY);
      if (devnull >= 0) ::dup2(devnull, STDERR_FILENO);
    }
    long max_fd = ::sysconf(_SC_OPEN_MAX);
    if (max_fd < 0 || max_fd > 4096) max_fd = 4096;
    for (int fd = 3; fd < static_cast<int>(max_fd); ++fd) ::close(fd);
    if (child_cwd) (void)::chdir(child_cwd);
    if (use_custom_env)
      ::execve(cargv[0], cargv.data(), cenvp.data());
    else if (opts.search_path)
      ::execvp(cargv[0], cargv.data());
    else
      ::execv(cargv[0], cargv.data());
    ::_exit(127);
  }

  ::setpgid(pid, pid);
  ::close(in_pipe[0]);
  ::close(out_pipe[1]);
  for (int fd : {in_pipe[1], out_pipe[0]}) {
    const int fl = ::fcntl(fd, F_GETFL, 0);
    if (fl >= 0) ::fcntl(fd, F_SETFL, fl | O_NONBLOCK);
  }
#ifdef F_SETNOSIGPIPE
  ::fcntl(in_pipe[1], F_SETNOSIGPIPE, 1);
#endif
  if (opts.close_stdin_after_start) {
    ::close(in_pipe[1]);
    in_pipe[1] = -1;
  }
  pid_ = static_cast<int>(pid);
  to_child_ = in_pipe[1];
  from_child_ = out_pipe[0];
  return true;
#endif
}

bool Subprocess::write_all(const uint8_t* data, size_t len, int timeout_ms) {
  if (!alive()) return false;
#ifdef _WIN32
  if (!to_child_) return false;
#else
  if (to_child_ < 0) return false;
#endif
  if (len == 0) return true;
  const auto deadline = Clock::now() + std::chrono::milliseconds(timeout_ms);
  size_t off = 0;
  while (off < len) {
    const int rem = remaining_ms(deadline);
    if (rem <= 0) return false;
#ifdef _WIN32
    const DWORD chunk = static_cast<DWORD>(std::min<size_t>(len - off, 1 << 20));
    DWORD wrote = 0;
    bool eof = false;
    if (!overlapped_io(static_cast<HANDLE>(to_child_), true,
                       const_cast<uint8_t*>(data + off), chunk, rem, wrote,
                       eof) ||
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
    const ssize_t n = ::write(to_child_, data + off, len - off);
    if (n < 0) {
      if (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK) continue;
      return false;
    }
    if (n == 0) return false;
    off += static_cast<size_t>(n);
#endif
  }
  return true;
}

bool Subprocess::read_all(uint8_t* data, size_t len, int timeout_ms) {
  if (!alive() && read_buf_.empty()) return false;
  if (len == 0) return true;
  size_t off = 0;
  if (!read_buf_.empty()) {
    const size_t take = std::min(len, read_buf_.size());
    std::memcpy(data, read_buf_.data(), take);
    read_buf_.erase(0, take);
    off += take;
  }
  if (off == len) return true;
  if (!alive()) return false;

  const auto deadline = Clock::now() + std::chrono::milliseconds(timeout_ms);
  while (off < len) {
    size_t got = 0;
    if (read_some(from_child_, data + off, len - off, deadline, got) !=
        ReadResult::Data)
      return false;
    off += got;
  }
  return true;
}

bool Subprocess::write_line(const std::string& line, int timeout_ms) {
  std::string payload = line;
  payload.push_back('\n');
  return write_all(reinterpret_cast<const uint8_t*>(payload.data()),
                   payload.size(), timeout_ms);
}

bool Subprocess::read_line(std::string& out, int timeout_ms) {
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
    uint8_t tmp[4096];
    size_t got = 0;
    if (read_some(from_child_, tmp, sizeof(tmp), deadline, got) !=
        ReadResult::Data)
      return false;
    read_buf_.append(reinterpret_cast<const char*>(tmp), got);
    if (read_buf_.size() > kMaxLineBytes) {
      read_buf_.clear();
      return false;
    }
  }
}

bool Subprocess::read_until_eof(std::string& out, int timeout_ms,
                                int& exit_code) {
  exit_code = -1;
  out.clear();
  if (!read_buf_.empty()) out.swap(read_buf_);
  if (!alive()) return false;

  const auto deadline = Clock::now() + std::chrono::milliseconds(timeout_ms);
  close_stdin();

  uint8_t buf[4096];
  for (;;) {
    size_t got = 0;
    const ReadResult rr =
        read_some(from_child_, buf, sizeof(buf), deadline, got);
    if (rr == ReadResult::Data) {
      out.append(reinterpret_cast<const char*>(buf), got);
    } else if (rr == ReadResult::Eof) {
      break;
    } else {
      stop(0);
      return false;
    }
  }

#ifdef _WIN32
  const int rem = std::max(1, remaining_ms(deadline));
  if (WaitForSingleObject(static_cast<HANDLE>(proc_), static_cast<DWORD>(rem)) !=
      WAIT_OBJECT_0) {
    stop(0);
    return false;
  }
  DWORD code = 1;
  GetExitCodeProcess(static_cast<HANDLE>(proc_), &code);
  exit_code = static_cast<int>(code);
  CloseHandle(static_cast<HANDLE>(from_child_)), from_child_ = nullptr;
  CloseHandle(static_cast<HANDLE>(proc_)), proc_ = nullptr;
  win_pid_ = -1;
  return true;
#else
  ::close(from_child_), from_child_ = -1;
  int status = 0;
  while (true) {
    const pid_t w = ::waitpid(static_cast<pid_t>(pid_), &status, WNOHANG);
    if (w == static_cast<pid_t>(pid_)) {
      pid_ = -1;
      exit_code = WIFEXITED(status) ? WEXITSTATUS(status) : -1;
      return true;
    }
    if (w < 0 && errno != EINTR) {
      pid_ = -1;
      return false;
    }
    if (remaining_ms(deadline) <= 0) {
      stop(0);
      return false;
    }
    std::this_thread::sleep_for(std::chrono::milliseconds(5));
  }
#endif
}

void Subprocess::close_stdin() {
#ifdef _WIN32
  if (to_child_) CloseHandle(static_cast<HANDLE>(to_child_)), to_child_ = nullptr;
#else
  if (to_child_ >= 0) ::close(to_child_), to_child_ = -1;
#endif
}

void Subprocess::stop(int grace_ms) {
  read_buf_.clear();
  close_stdin();
#ifdef _WIN32
  if (from_child_)
    CloseHandle(static_cast<HANDLE>(from_child_)), from_child_ = nullptr;
  if (proc_) {
    const HANDLE h = static_cast<HANDLE>(proc_);
    const bool exited =
        grace_ms > 0 &&
        WaitForSingleObject(h, static_cast<DWORD>(grace_ms)) == WAIT_OBJECT_0;
    if (!exited) {
      TerminateProcess(h, 1);
      WaitForSingleObject(h, 500);
    }
    CloseHandle(h);
    proc_ = nullptr;
    win_pid_ = -1;
  }
#else
  if (from_child_ >= 0) ::close(from_child_), from_child_ = -1;
  if (pid_ > 0) {
    int status = 0;
    bool reaped = false;
    if (grace_ms > 0) {
      const auto deadline =
          Clock::now() + std::chrono::milliseconds(grace_ms);
      for (;;) {
        const pid_t w = ::waitpid(static_cast<pid_t>(pid_), &status, WNOHANG);
        if (w == static_cast<pid_t>(pid_) || (w < 0 && errno != EINTR)) {
          reaped = true;
          break;
        }
        if (remaining_ms(deadline) <= 0) break;
        std::this_thread::sleep_for(std::chrono::milliseconds(10));
      }
    }
    if (!reaped) {
      ::kill(-static_cast<pid_t>(pid_), SIGKILL);
      ::kill(static_cast<pid_t>(pid_), SIGKILL);
      while (::waitpid(static_cast<pid_t>(pid_), &status, 0) < 0 &&
             errno == EINTR) {
      }
    }
    pid_ = -1;
  }
#endif
}

}  // namespace motolii
