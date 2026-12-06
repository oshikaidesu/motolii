#ifndef MOTOLII_COMMUNITY_AFTER_EFFECTS_PLUGIN_AE_WORKER_PROC_H_
#define MOTOLII_COMMUNITY_AFTER_EFFECTS_PLUGIN_AE_WORKER_PROC_H_
// Thin adapter over motolii::Subprocess for motolii_ae_worker binary pipe I/O.

#include <cstddef>
#include <cstdint>
#include <string>

#include "base/subprocess.h"

namespace motolii {

class AeWorkerProc {
 public:
  AeWorkerProc() = default;
  ~AeWorkerProc() { stop(); }
  AeWorkerProc(const AeWorkerProc&) = delete;
  AeWorkerProc& operator=(const AeWorkerProc&) = delete;

  // Starts `<exe> <mode> <arg>` with binary stdin/stdout pipes and stderr
  // discarded.
  bool start(const std::string& exe, const std::string& mode,
             const std::string& arg) {
    SubprocessOptions opts;
    opts.check_exe_exists = true;
    return proc_.start(exe, {mode, arg}, opts);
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
  void stop() { proc_.stop(/*grace_ms=*/0); }

 private:
  Subprocess proc_;
};

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_AFTER_EFFECTS_PLUGIN_AE_WORKER_PROC_H_
