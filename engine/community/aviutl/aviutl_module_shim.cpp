// Dynamic-module shim that loads mod_aviutl into libmotolii on registration.
#include <atomic>
#include <cstddef>
#include <cstdint>
#include <mutex>
#include <string>

#include "base/dynamic_module.h"
#include "base/runtime_errors.h"
#include "community/aviutl/aviutl.h"
#include "gpu/dawn_host.h"

namespace motolii {
namespace {

struct MotoliiAviutlOps {
  uint32_t abi_version;
  size_t abi_size;
  void (*bind_dawn_procs)(const void* proc_table);
  void (*register_fx)();
};

using AviutlOpsFn = const void* (*)();

}  // namespace

void register_aviutl_fx_runtime() {
  static std::atomic<bool> registered{false};
  if (registered.load(std::memory_order_acquire)) return;
  static std::mutex mu;
  std::lock_guard<std::mutex> lock(mu);
  if (registered.load(std::memory_order_relaxed)) return;

  static std::string last_err;
  auto report_once = [&](const std::string& msg) {
    if (msg != last_err) {
      last_err = msg;
      report_runtime_error("module", msg);
    }
  };

  std::string err;
  void* sym =
      load_dynamic_module_symbol("aviutl", "motolii_mod_aviutl_ops", &err);
  if (!sym) {
    report_once(err.empty() ? "aviutl: missing motolii_mod_aviutl_ops" : err);
    return;
  }
  const auto* ops = static_cast<const MotoliiAviutlOps*>(
      reinterpret_cast<AviutlOpsFn>(sym)());
  if (!ops || ops->abi_version != 1u ||
      ops->abi_size != sizeof(MotoliiAviutlOps) || !ops->bind_dawn_procs ||
      !ops->register_fx) {
    report_once("aviutl: incompatible mod_aviutl ABI table");
    return;
  }
  ops->bind_dawn_procs(motolii_dawn_proc_table());
  ops->register_fx();
  registered.store(true, std::memory_order_release);
}

}  // namespace motolii
