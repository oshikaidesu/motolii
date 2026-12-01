#ifndef MOTOLII_COMMUNITY_WORKER_WORKER_SHM_H_
#define MOTOLII_COMMUNITY_WORKER_WORKER_SHM_H_
// Cross-platform memory-mapped frame buffer shared with external worker
// processes (Python, Deno WebGPU, vork, etc.). Backed by an un-fsynced temp
// file so any language can mmap it with zero OS-specific shm_open quirks.

#include <cstddef>
#include <cstdint>
#include <string>

namespace motolii {

class WorkerShm {
 public:
  WorkerShm() = default;
  ~WorkerShm();
  WorkerShm(const WorkerShm&) = delete;
  WorkerShm& operator=(const WorkerShm&) = delete;

  // Ensures at least `bytes` are mapped. Reuses the existing mapping when
  // already large enough, otherwise creates/remaps cleanly.
  bool ensure(size_t bytes);
  void close();

  uint8_t* data() const { return data_; }
  size_t size() const { return size_; }
  const std::string& path() const { return path_; }

 private:
  uint8_t* data_ = nullptr;
  size_t size_ = 0;
  std::string path_;
#ifdef _WIN32
  void* file_ = nullptr;
  void* mapping_ = nullptr;
#else
  int fd_ = -1;
#endif
};

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_WORKER_WORKER_SHM_H_
