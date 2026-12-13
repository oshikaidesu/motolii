// Thread-safe plugin registry for external community effect runtimes.
#include "stage/effects/fx_runtime.h"

#include <algorithm>
#include <atomic>
#include <cstdio>
#include <filesystem>
#include <limits>
#include <mutex>
#include <system_error>

#include "base/cache_folder.h"
#include "base/hash.h"
#include "community/isf/isf.h"

namespace motolii {

namespace {

struct FxRuntimeRegistry {
  std::mutex mu;
  std::vector<const FxRuntimeProvider*> providers;
};

FxRuntimeRegistry& fx_runtime_registry() {
  static FxRuntimeRegistry reg;
  return reg;
}

struct FxRuntimeLazyInit {
  std::atomic<bool> done{false};
  std::atomic<void (*)()> fn{nullptr};
  std::mutex mu;
};

FxRuntimeLazyInit& fx_runtime_lazy_init() {
  static FxRuntimeLazyInit init;
  return init;
}

void ensure_fx_runtimes_initialized() {
  auto& init = fx_runtime_lazy_init();
  if (init.done.load(std::memory_order_acquire)) return;
  if (!init.fn.load(std::memory_order_acquire)) return;
  thread_local bool in_init = false;
  if (in_init) return;
  std::lock_guard<std::mutex> lock(init.mu);
  if (init.done.load(std::memory_order_relaxed)) return;
  void (*fn)() = init.fn.load(std::memory_order_acquire);
  if (!fn) return;
  in_init = true;
  struct Reset {
    bool& flag;
    ~Reset() { flag = false; }
  } reset{in_init};
  fn();
  init.done.store(true, std::memory_order_release);
}

}  // namespace

void set_fx_runtime_lazy_init(void (*fn)()) {
  auto& init = fx_runtime_lazy_init();
  init.fn.store(fn, std::memory_order_release);
  init.done.store(false, std::memory_order_release);
}

std::string FxRuntimeProvider::diskPath(const std::string& path) const {
  return fx_source(path);
}

bool FxRuntimeProvider::exists(const std::string& path) const {
  const std::string dp = diskPath(path);
  if (dp.empty()) return false;
  std::error_code ec;
  return std::filesystem::is_regular_file(dp, ec);
}

void register_fx_runtime(const FxRuntimeProvider* provider) {
  if (!provider) return;
  auto& reg = fx_runtime_registry();
  std::lock_guard<std::mutex> lock(reg.mu);
  for (const FxRuntimeProvider*& existing : reg.providers) {
    if (existing == provider) return;
    if (existing->kind() == provider->kind()) {
      existing = provider;
      std::stable_sort(reg.providers.begin(), reg.providers.end(),
                       [](const FxRuntimeProvider* a,
                          const FxRuntimeProvider* b) {
                         return a->priority() > b->priority();
                       });
      return;
    }
  }
  reg.providers.push_back(provider);
  std::stable_sort(reg.providers.begin(), reg.providers.end(),
                   [](const FxRuntimeProvider* a, const FxRuntimeProvider* b) {
                     return a->priority() > b->priority();
                   });
}

void unregister_fx_runtime(const FxRuntimeProvider* provider) {
  if (!provider) return;
  auto& reg = fx_runtime_registry();
  std::lock_guard<std::mutex> lock(reg.mu);
  reg.providers.erase(
      std::remove(reg.providers.begin(), reg.providers.end(), provider),
      reg.providers.end());
}

const FxRuntimeProvider* find_fx_runtime(const std::string& path,
                                         int minPriority, int maxPriority) {
  ensure_fx_runtimes_initialized();
  // Snapshot outside the lock so provider->matches() never runs under mu.
  const std::vector<const FxRuntimeProvider*> snapshot = all_fx_runtimes();
  for (const FxRuntimeProvider* provider : snapshot) {
    if (!provider) continue;
    const int prio = provider->priority();
    if (prio < minPriority || prio > maxPriority) continue;
    if (provider->matches(path)) return provider;
  }
  return nullptr;
}

const FxRuntimeProvider* find_fx_runtime(const std::string& path) {
  return find_fx_runtime(path, std::numeric_limits<int>::min(),
                         std::numeric_limits<int>::max());
}

const FxRuntimeProvider* find_fx_runtime(FxKind kind) {
  ensure_fx_runtimes_initialized();
  auto& reg = fx_runtime_registry();
  std::lock_guard<std::mutex> lock(reg.mu);
  for (const FxRuntimeProvider* provider : reg.providers) {
    if (provider && provider->kind() == kind) return provider;
  }
  return nullptr;
}

std::vector<const FxRuntimeProvider*> all_fx_runtimes() {
  ensure_fx_runtimes_initialized();
  auto& reg = fx_runtime_registry();
  std::lock_guard<std::mutex> lock(reg.mu);
  return reg.providers;
}

std::string fx_shelf_tile_fields(const std::string& ref,
                                 const std::filesystem::path& beside) {
  std::error_code wrong;
  const std::string file = ref.substr(0, ref.find('#'));
  std::string key = ref;
  if (auto at = std::filesystem::last_write_time(file, wrong); !wrong)
    key += "|" + std::to_string((long long)at.time_since_epoch().count());
  if (auto at = std::filesystem::last_write_time(
          std::filesystem::path(file).parent_path() / "first.tsv", wrong);
      !wrong)
    key += "|first " + std::to_string((long long)at.time_since_epoch().count());
  wrong.clear();
  // Single source of truth for tile drawing cache version (matches effect_tiles.dart).
  key += "|tiles 3";
  const uint64_t hash = fnv1a64(key);
  char name[24];
  std::snprintf(name, sizeof name, "%016llx.png", (unsigned long long)hash);
  const std::string drawn = (cache_folder("tiles") / name).generic_string();
  const std::string picture =
      std::filesystem::exists(drawn, wrong) ? drawn
      : !beside.empty() && std::filesystem::exists(beside, wrong)
          ? beside.generic_string()
          : "";
  return "\t" + picture + "\t" + drawn + "\t" +
         (std::filesystem::exists(drawn + ".same", wrong) ? "same" : "");
}

std::string fx_discover_shelf_entries() {
  ensure_fx_runtimes_initialized();
  std::string out;
  for (const FxRuntimeProvider* provider : all_fx_runtimes()) {
    if (!provider) continue;
    const std::string more = provider->discoverShelfEntries();
    if (!more.empty()) out += (out.empty() ? "" : "\n") + more;
  }
  return out;
}

}  // namespace motolii
