// Thread-safe plugin registry for external community effect runtimes.
#include "stage/effects/fx_runtime.h"

#include <algorithm>
#include <filesystem>
#include <limits>
#include <mutex>
#include <system_error>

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

}  // namespace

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
  auto& reg = fx_runtime_registry();
  std::lock_guard<std::mutex> lock(reg.mu);
  for (const FxRuntimeProvider* provider : reg.providers) {
    if (provider && provider->kind() == kind) return provider;
  }
  return nullptr;
}

std::vector<const FxRuntimeProvider*> all_fx_runtimes() {
  auto& reg = fx_runtime_registry();
  std::lock_guard<std::mutex> lock(reg.mu);
  return reg.providers;
}

}  // namespace motolii
