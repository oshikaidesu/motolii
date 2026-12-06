#ifndef MOTOLII_COMMUNITY_WORKER_WORKER_PROC_H_
#define MOTOLII_COMMUNITY_WORKER_WORKER_PROC_H_
// Sandboxed worker subprocess adapter over motolii::Subprocess with timed
// newline JSON pipe I/O.

#include <map>
#include <string>
#include <vector>

#include "base/subprocess.h"

namespace motolii {

struct WorkerLaunchPolicy {
  bool sandbox = true;        // Enforce OS-level sandbox (Seatbelt on macOS).
  bool allow_network = false; // Deny all sockets/DNS when false.
  std::string cwd;            // Safe working directory for the child process.
  std::vector<std::string> allow_read;   // Additional readable dirs/files.
  std::vector<std::string> allow_write;  // Additional writable dirs/files (never executable).
  std::vector<std::string> allow_exec;   // Additional executable literals/subpaths.
  std::vector<std::string> allow_dylib;  // Additional dirs for file-map-executable.
  std::vector<std::string> allow_issue_ext;  // macOS sandbox extension targets (e.g. Metal shader cache).
  std::map<std::string, std::string> env; // Explicit clean environment variables.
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

  void stop() { proc_.stop(); }

 private:
  Subprocess proc_;
};

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_WORKER_WORKER_PROC_H_
