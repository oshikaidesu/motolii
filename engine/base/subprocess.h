#ifndef MOTOLII_BASE_SUBPROCESS_H_
#define MOTOLII_BASE_SUBPROCESS_H_
// Cross-platform (POSIX + Windows) subprocess with timed binary/line pipe I/O,
// explicit handle inheritance control, and process-group teardown.

#include <cstddef>
#include <cstdint>
#include <map>
#include <string>
#include <vector>

namespace motolii {

struct SubprocessOptions {
  std::string cwd;                         // Optional child working directory.
  bool clean_env = false;                  // POSIX: replace parent env with `env` only.
  std::map<std::string, std::string> env;  // Env entries (full map if clean_env on POSIX, else overrides).
  bool search_path = false;                // POSIX: allow PATH lookup (execvp) when inheriting env.
  bool merge_stderr = false;               // Redirect child stderr into stdout pipe instead of /dev/null (NUL).
  bool close_stdin_after_start = false;    // Close parent's stdin write end immediately after spawn.
  bool check_exe_exists = false;           // Verify executable exists on disk before spawning.
};

class Subprocess {
 public:
  Subprocess() = default;
  ~Subprocess();
  Subprocess(const Subprocess&) = delete;
  Subprocess& operator=(const Subprocess&) = delete;

  // Starts `exe` with argument list `args` (excluding argv[0]).
  bool start(const std::string& exe, const std::vector<std::string>& args,
             const SubprocessOptions& opts = {});
  // Convenience overload taking full `argv` (argv[0] is the executable).
  bool start(const std::vector<std::string>& argv,
             const SubprocessOptions& opts = {});

  bool alive() const;
  int pid() const {
#ifdef _WIN32
    return proc_ ? win_pid_ : -1;
#else
    return pid_;
#endif
  }

  // Writes/reads exactly `len` bytes within `timeout_ms`.
  bool write_all(const uint8_t* data, size_t len, int timeout_ms);
  bool read_all(uint8_t* data, size_t len, int timeout_ms);

  // Sends `line` + '\n' within `timeout_ms`.
  bool write_line(const std::string& line, int timeout_ms);
  // Reads one '\n'-terminated line (without trailing '\r'/'\n') within
  // `timeout_ms`.
  bool read_line(std::string& out, int timeout_ms);

  // Closes stdin, reads all stdout until EOF within `timeout_ms`, waits for
  // exit, and writes the exit code into `exit_code`. Kills the child on
  // timeout and returns false.
  bool read_until_eof(std::string& out, int timeout_ms, int& exit_code);

  void close_stdin();

  // Closes pipes, waits up to `grace_ms` for clean exit, then hard-kills the
  // child (and its process group on POSIX).
  void stop(int grace_ms = 150);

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

#endif  // MOTOLII_BASE_SUBPROCESS_H_
