#ifndef MOTOLII_COMMUNITY_WORKER_WORKER_PROC_H_
#define MOTOLII_COMMUNITY_WORKER_WORKER_PROC_H_
// Cross-platform (POSIX + Windows) persistent subprocess with timed newline
// JSON pipe I/O and hard-kill teardown for external expression workers.

#include <string>
#include <vector>

namespace motolii {

class WorkerProc {
 public:
  WorkerProc() = default;
  ~WorkerProc();
  WorkerProc(const WorkerProc&) = delete;
  WorkerProc& operator=(const WorkerProc&) = delete;

  // Starts `argv[0]` with `argv` (including argv[0]) and binary stdin/stdout
  // pipes. Returns false if spawn fails.
  bool start(const std::vector<std::string>& argv);
  bool alive() const;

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
#else
  int pid_ = -1;
  int to_child_ = -1;
  int from_child_ = -1;
#endif
};

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_WORKER_WORKER_PROC_H_
