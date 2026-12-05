#ifndef MOTOLII_COMMUNITY_WORKER_WORKER_PROC_H_
#define MOTOLII_COMMUNITY_WORKER_WORKER_PROC_H_
// Cross-platform (POSIX + Windows) persistent subprocess with timed newline
// JSON pipe I/O and hard-kill teardown for external expression workers.

#include <map>
#include <string>
#include <vector>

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
  bool alive() const;
  int pid() const {
#ifdef _WIN32
    return proc_ ? win_pid_ : -1;
#else
    return pid_;
#endif
  }

  // Sends `line` + '\n' within `timeout_ms`.
  bool write_line(const std::string& line, int timeout_ms);
  // Reads one '\n'-terminated line (without trailing '\r'/'\n') within
  // `timeout_ms`.
  bool read_line(std::string& out, int timeout_ms);

  void stop();

 private:
  std::string read_buf_;
#ifdef _WIN32
  void* proc_ = nullptr;
  void* to_child_ = nullptr;
  void* from_child_ = nullptr;
  int win_pid_ = -1;
#else
  int pid_ = -1;
  int to_child_ = -1;
  int from_child_ = -1;
#endif
};

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_WORKER_WORKER_PROC_H_
