// Runtime shim in libmotolii forwarding vision, speech, and likeness calls to mod_vision.
#include <atomic>
#include <mutex>
#include <string>
#include <vector>

#include "base/dynamic_module.h"
#include "base/runtime_errors.h"
#include "community/vision/vision_likeness.h"
#include "community/vision/vision_module_abi.h"
#include "gpu/dawn_host.h"

namespace motolii {

void register_vision_fx_runtime();

namespace {

using VisionOpsFn = const MotoliiVisionOps* (*)();

// Caches the resolved ops table once loaded; retries if mod_vision was not yet
// discoverable (e.g. before MOTOLII_MODULES_DIR is set).
const MotoliiVisionOps* load_vision_ops() {
  static std::atomic<const MotoliiVisionOps*> cached{nullptr};
  if (const MotoliiVisionOps* ops = cached.load(std::memory_order_acquire)) {
    return ops;
  }
  static std::mutex mu;
  std::lock_guard<std::mutex> lock(mu);
  if (const MotoliiVisionOps* ops = cached.load(std::memory_order_relaxed)) {
    return ops;
  }
  static std::string last_err;
  auto report_once = [&](const std::string& msg) {
    if (msg != last_err) {
      last_err = msg;
      report_runtime_error("module", msg);
    }
  };
  std::string err;
  void* sym =
      load_dynamic_module_symbol("vision", "motolii_mod_vision_ops", &err);
  if (!sym) {
    report_once(err.empty() ? "vision: missing motolii_mod_vision_ops" : err);
    return nullptr;
  }
  auto fn = reinterpret_cast<VisionOpsFn>(sym);
  const MotoliiVisionOps* ops = fn();
  if (!ops || ops->abi_version != kMotoliiVisionOpsAbiVersion ||
      ops->abi_size != sizeof(MotoliiVisionOps) || !ops->bind_dawn_procs ||
      !ops->register_fx || !ops->speech_transcribe_file ||
      !ops->vision_detect || !ops->vision_likeness) {
    report_once("vision: incompatible mod_vision ABI table");
    return nullptr;
  }
  ops->bind_dawn_procs(motolii_dawn_proc_table());
  cached.store(ops, std::memory_order_release);
  return ops;
}

}  // namespace

void register_vision_fx_runtime() {
  static std::atomic<bool> registered{false};
  if (registered.load(std::memory_order_acquire)) return;
  const MotoliiVisionOps* ops = load_vision_ops();
  if (!ops) return;
  ops->register_fx();
  registered.store(true, std::memory_order_release);
}

bool speech_transcribe_file(const std::string& file, const std::string& locale,
                            std::vector<SpeechWord>& out, std::string& why) {
  const MotoliiVisionOps* ops = load_vision_ops();
  if (!ops || !ops->speech_transcribe_file) {
    why = "mod_vision unavailable";
    return false;
  }
  return ops->speech_transcribe_file(file, locale, out, why);
}

bool vision_detect(const std::string& task, const uint8_t* rgba, int w, int h,
                   VisionDetections& out, std::string& why) {
  const MotoliiVisionOps* ops = load_vision_ops();
  if (!ops || !ops->vision_detect) {
    why = "mod_vision unavailable";
    return false;
  }
  return ops->vision_detect(task, rgba, w, h, out, why);
}

int vision_likeness(const char* model, const unsigned char* rgba, int n,
                    int dims, float* out) {
  const MotoliiVisionOps* ops = load_vision_ops();
  if (!ops || !ops->vision_likeness) return 0;
  return ops->vision_likeness(model, rgba, n, dims, out);
}

}  // namespace motolii
