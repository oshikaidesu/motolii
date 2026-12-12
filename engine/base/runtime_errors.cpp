#include "base/runtime_errors.h"

#include <atomic>
#include <cstdio>
#include <deque>
#include <mutex>

namespace motolii {

namespace {

constexpr size_t kMaxRetainedRuntimeErrors = 64;

struct RuntimeErrorLog {
  std::mutex mu;
  std::atomic<uint64_t> seq{0};
  std::deque<RuntimeErrorEntry> entries;
};

RuntimeErrorLog& error_log() {
  static RuntimeErrorLog log;
  return log;
}

}  // namespace

void report_runtime_error(const char* runtime, std::string_view message) {
  const char* rt = (runtime && *runtime) ? runtime : "runtime";
  std::string msg(message);
  while (!msg.empty() && (msg.back() == '\n' || msg.back() == '\r'))
    msg.pop_back();
  std::fprintf(stderr, "[motolii:%s] %s\n", rt, msg.c_str());
  auto& log = error_log();
  const uint64_t id = log.seq.fetch_add(1, std::memory_order_acq_rel) + 1;
  std::lock_guard<std::mutex> lock(log.mu);
  log.entries.push_back(RuntimeErrorEntry{id, rt, std::move(msg)});
  while (log.entries.size() > kMaxRetainedRuntimeErrors) {
    log.entries.pop_front();
  }
}

uint64_t runtime_error_count() {
  return error_log().seq.load(std::memory_order_acquire);
}

RuntimeErrorEntry last_runtime_error() {
  auto& log = error_log();
  std::lock_guard<std::mutex> lock(log.mu);
  if (log.entries.empty()) return {};
  return log.entries.back();
}

std::vector<RuntimeErrorEntry> runtime_errors_since(uint64_t after_seq) {
  auto& log = error_log();
  std::lock_guard<std::mutex> lock(log.mu);
  std::vector<RuntimeErrorEntry> out;
  for (const auto& e : log.entries) {
    if (e.seq > after_seq) out.push_back(e);
  }
  return out;
}

}  // namespace motolii

extern "C" void motolii_report_runtime_error(const char* runtime,
                                             const char* message) {
  motolii::report_runtime_error(runtime, message ? message : "");
}
