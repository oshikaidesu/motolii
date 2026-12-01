// Cross-platform memory-mapped frame buffer for external workers.
#include "community/worker/worker_shm.h"

#include <atomic>
#include <filesystem>
#include <system_error>

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#else
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#endif

namespace motolii {

namespace {

std::string next_shm_path(const std::string& custom_dir) {
  static std::atomic<uint64_t> seq{0};
  const uint64_t id = ++seq;
  std::error_code ec;
  std::filesystem::path dir;
  if (!custom_dir.empty()) {
    dir = custom_dir;
  } else {
    dir = std::filesystem::temp_directory_path(ec);
    if (ec || dir.empty()) dir = "/tmp";
  }
#ifdef _WIN32
  const unsigned long pid = GetCurrentProcessId();
#else
  const unsigned long pid = (unsigned long)getpid();
#endif
  return (dir / ("motolii_wshm_" + std::to_string(pid) + "_" +
                 std::to_string(id) + ".bin"))
      .generic_string();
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
#endif

}  // namespace

WorkerShm::~WorkerShm() { close(); }

bool WorkerShm::ensure(size_t bytes) {
  if (bytes == 0) return false;
  if (data_ && size_ >= bytes) return true;
  close();

  const std::string p = next_shm_path(dir_);
#ifdef _WIN32
  const std::wstring wp = utf8_to_wide(p);
  HANDLE f = CreateFileW(
      wp.c_str(), GENERIC_READ | GENERIC_WRITE,
      FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr,
      CREATE_ALWAYS, FILE_ATTRIBUTE_TEMPORARY, nullptr);
  if (f == INVALID_HANDLE_VALUE) return false;
  LARGE_INTEGER li{};
  li.QuadPart = (LONGLONG)bytes;
  if (!SetFilePointerEx(f, li, nullptr, FILE_BEGIN) || !SetEndOfFile(f)) {
    CloseHandle(f);
    DeleteFileW(wp.c_str());
    return false;
  }
  const DWORD hi = (DWORD)((uint64_t)bytes >> 32);
  const DWORD lo = (DWORD)((uint64_t)bytes & 0xFFFFFFFFu);
  HANDLE m = CreateFileMappingW(f, nullptr, PAGE_READWRITE, hi, lo, nullptr);
  if (!m) {
    CloseHandle(f);
    DeleteFileW(wp.c_str());
    return false;
  }
  void* ptr = MapViewOfFile(m, FILE_MAP_ALL_ACCESS, 0, 0, bytes);
  if (!ptr) {
    CloseHandle(m);
    CloseHandle(f);
    DeleteFileW(wp.c_str());
    return false;
  }
  file_ = f;
  mapping_ = m;
  data_ = static_cast<uint8_t*>(ptr);
  size_ = bytes;
  path_ = p;
  return true;
#else
  const int fd = ::open(p.c_str(), O_RDWR | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
  if (fd < 0) return false;
  if (::ftruncate(fd, (off_t)bytes) != 0) {
    ::close(fd);
    ::unlink(p.c_str());
    return false;
  }
  void* ptr = ::mmap(nullptr, bytes, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
  if (ptr == MAP_FAILED) {
    ::close(fd);
    ::unlink(p.c_str());
    return false;
  }
  fd_ = fd;
  data_ = static_cast<uint8_t*>(ptr);
  size_ = bytes;
  path_ = p;
  return true;
#endif
}

void WorkerShm::close() {
#ifdef _WIN32
  if (data_) UnmapViewOfFile(data_), data_ = nullptr;
  if (mapping_) CloseHandle(mapping_), mapping_ = nullptr;
  if (file_) CloseHandle(file_), file_ = nullptr;
  if (!path_.empty()) {
    DeleteFileW(utf8_to_wide(path_).c_str());
    path_.clear();
  }
#else
  if (data_) ::munmap(data_, size_), data_ = nullptr;
  if (fd_ >= 0) ::close(fd_), fd_ = -1;
  if (!path_.empty()) {
    ::unlink(path_.c_str());
    path_.clear();
  }
#endif
  size_ = 0;
}

std::string worker_shm_make_dir() {
  static std::atomic<uint64_t> seq{0};
  const uint64_t id = ++seq;
  std::error_code ec;
  std::filesystem::path base = std::filesystem::temp_directory_path(ec);
  if (ec || base.empty()) base = "/tmp";
#ifdef _WIN32
  const unsigned long pid = GetCurrentProcessId();
#else
  const unsigned long pid = (unsigned long)getpid();
#endif
  const auto dir = base / ("motolii_wshm_dir_" + std::to_string(pid) + "_" +
                           std::to_string(id));
  std::filesystem::create_directories(dir, ec);
  if (ec) return "";
#ifndef _WIN32
  ::chmod(dir.c_str(), 0700);
#endif
  const auto canon = std::filesystem::weakly_canonical(dir, ec);
  return (!ec && !canon.empty()) ? canon.generic_string() : dir.generic_string();
}

void worker_shm_remove_dir(const std::string& dir) {
  if (dir.empty()) return;
  std::error_code ec;
  std::filesystem::remove_all(dir, ec);
}

}  // namespace motolii
