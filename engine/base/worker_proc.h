#ifndef MOTOLII_BASE_WORKER_PROC_H_
#define MOTOLII_BASE_WORKER_PROC_H_
// Sandboxed worker subprocess adapter over motolii::Subprocess with timed
// newline and binary pipe I/O.

#include <cstddef>
#include <cstdint>
#include <map>
#include <string>
#include <vector>

#include "base/subprocess.h"

namespace motolii {

struct WorkerLaunchPolicy {
  bool sandbox = true;        // Enforce OS-level sandbox (Seatbelt/bwrap/Job).
  bool clean_env = true;      // Strip parent env and build sanitized defaults.
  bool allow_network = false; // Deny all sockets/DNS when false.
  bool allow_gpu = true;      // macOS: allow IOKit + POSIX shm for GPU workers.
  // macOS: allow read of arbitrary user files (e.g. .mod2) while denying home
  // credential directories and all non-/dev/null writes.
  bool allow_read_all_except_secrets = false;
  bool check_exe_exists = false; // Verify argv[0] exists on disk before spawn.
  std::string cwd;               // Safe working directory for the child process.
  std::vector<std::string> allow_read;      // Additional readable dirs/files.
  std::vector<std::string> allow_write;     // Additional writable dirs/files (never executable).
  std::vector<std::string> allow_exec;      // Additional executable literals/subpaths.
  std::vector<std::string> allow_dylib;     // Additional dirs for file-map-executable.
  std::vector<std::string> allow_issue_ext; // macOS sandbox extension targets (e.g. Metal cache).
  std::map<std::string, std::string> env;   // Explicit environment variables.
};

class WorkerProc {
 public:
  WorkerProc() = default;
  ~WorkerProc();
  WorkerProc(const WorkerProc&) = delete;
  WorkerProc& operator=(const WorkerProc&) = delete;

  // Starts `argv[0]` with `argv` (including argv[0]) and binary stdin/stdout
  // pipes, optionally under an OS-level sandbox and sanitized environment.
  bool start(const std::vector<std::string>& argv,
             const WorkerLaunchPolicy* policy = nullptr);
  bool alive() const { return proc_.alive(); }
  int pid() const { return proc_.pid(); }

  // Sends `line` + '\n' within `timeout_ms`.
  bool write_line(const std::string& line, int timeout_ms) {
    return proc_.write_line(line, timeout_ms);
  }
  // Reads one '\n'-terminated line (without trailing '\r'/'\n') within
  // `timeout_ms`.
  bool read_line(std::string& out, int timeout_ms) {
    return proc_.read_line(out, timeout_ms);
  }

  // Writes/reads exactly `len` bytes within `timeout_ms`.
  bool write_all(const uint8_t* data, size_t len, int timeout_ms) {
    return proc_.write_all(data, len, timeout_ms);
  }
  bool read_all(uint8_t* data, size_t len, int timeout_ms) {
    return proc_.read_all(data, len, timeout_ms);
  }

  // Closes stdin, reads stdout until EOF within `timeout_ms`, and captures
  // `exit_code`. Kills the child on timeout and returns false.
  bool read_until_eof(std::string& out, int timeout_ms, int& exit_code);

  void stop(int grace_ms = 150);

 private:
  Subprocess proc_;
#ifdef _WIN32
  void* win_job_ = nullptr;
  void close_win32_job();
#endif
};

}  // namespace motolii

#endif  // MOTOLII_BASE_WORKER_PROC_H_
