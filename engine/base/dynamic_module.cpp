#include "base/dynamic_module.h"

#include <cctype>
#include <cstdlib>
#include <filesystem>
#include <mutex>
#include <string_view>
#include <unordered_map>
#include <vector>

#if defined(_WIN32)
#include <windows.h>
#else
#include <dlfcn.h>
#endif

namespace motolii {
namespace {

std::filesystem::path self_library_path() {
#if defined(_WIN32)
  HMODULE hm = nullptr;
  if (!GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS |
                              GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                          reinterpret_cast<LPCWSTR>(&self_library_path), &hm))
    return {};
  std::wstring buf(MAX_PATH, L'\0');
  for (;;) {
    DWORD n = GetModuleFileNameW(hm, buf.data(), static_cast<DWORD>(buf.size()));
    if (n == 0) return {};
    if (n < buf.size()) {
      buf.resize(n);
      return std::filesystem::path(buf);
    }
    if (buf.size() >= 32768) return {};
    buf.resize(buf.size() * 2);
  }
#else
  Dl_info info{};
  if (dladdr(reinterpret_cast<const void*>(&self_library_path), &info) &&
      info.dli_fname) {
    return std::filesystem::path(info.dli_fname);
  }
  return {};
#endif
}

bool valid_module_name(std::string_view name) {
  if (name.empty() || name.size() > 64) return false;
  for (unsigned char c : name) {
    if (!(std::isalnum(c) || c == '_' || c == '-')) return false;
  }
  return true;
}

const char* module_ext() {
#if defined(_WIN32)
  return ".dll";
#elif defined(__APPLE__)
  return ".dylib";
#else
  return ".so";
#endif
}

bool resolve_contained_file(const std::filesystem::path& file,
                            const std::filesystem::path& dir,
                            std::filesystem::path& out_canonical) {
  std::error_code ec;
  const auto cdir = std::filesystem::weakly_canonical(dir, ec);
  if (ec || cdir.empty()) return false;
  const auto cfile = std::filesystem::canonical(file, ec);
  if (ec || !std::filesystem::is_regular_file(cfile, ec)) return false;
  auto di = cdir.begin(), fi = cfile.begin();
  for (; di != cdir.end(); ++di, ++fi) {
    if (fi == cfile.end() || *di != *fi) return false;
  }
  out_canonical = cfile;
  return true;
}

void* open_module_handle(const char* name, std::string* error) {
  if (!valid_module_name(name)) {
    if (error) *error = "invalid module name";
    return nullptr;
  }
  const std::string fname = std::string("mod_") + name + module_ext();
  std::vector<std::filesystem::path> dirs;
#ifdef MOTOLII_ENABLE_MODULES_DIR_ENV
  if (const char* env = std::getenv("MOTOLII_MODULES_DIR"); env && *env)
    dirs.emplace_back(env);
#endif
  const auto self_file = self_library_path();
  if (!self_file.empty()) {
    const auto self = self_file.parent_path();
    dirs.push_back(self / "modules");
    dirs.push_back(self);
    // Flutter dev _liveCopy loads engine/out/live/libmotolii-<ts>.dylib.
    dirs.push_back(self.parent_path() / "modules");
    // Bundled macOS .app places libmotolii in Contents/Frameworks/ and modules in Contents/Resources/engine/out/modules/.
    dirs.push_back(self.parent_path() / "Resources" / "engine" / "out" / "modules");
#if !defined(_WIN32)
    // Promote the currently running libmotolii image to global scope in-place
    // so dynamic modules bind directly to it without loading a second copy.
    dlopen(self_file.c_str(), RTLD_LAZY | RTLD_GLOBAL | RTLD_NOLOAD);
#endif
  }
  std::string last_err;
  for (const auto& dir : dirs) {
    std::filesystem::path cfile;
    if (!resolve_contained_file(dir / fname, dir, cfile)) continue;
#if defined(_WIN32)
    if (HMODULE h = LoadLibraryW(cfile.c_str())) return h;
    last_err = "LoadLibraryW failed (" + std::to_string(GetLastError()) + ")";
#else
    if (void* h = dlopen(cfile.c_str(), RTLD_NOW | RTLD_LOCAL)) return h;
    const char* e = dlerror();
    last_err = e ? e : "dlopen failed";
#endif
  }
  if (error) *error = last_err.empty() ? ("module not found: " + fname) : last_err;
  return nullptr;
}

}  // namespace

void* load_dynamic_module_symbol(const char* name, const char* symbol,
                                 std::string* error) {
  if (!name || !*name || !symbol || !*symbol) return nullptr;
  static std::recursive_mutex mu;
  static std::unordered_map<std::string, void*> handles;
  void* handle = nullptr;
  {
    std::lock_guard<std::recursive_mutex> lk(mu);
    auto it = handles.find(name);
    if (it != handles.end()) {
      handle = it->second;
    } else {
      handle = open_module_handle(name, error);
      if (handle) handles.emplace(name, handle);
    }
  }
  if (!handle) return nullptr;
#if defined(_WIN32)
  void* sym = reinterpret_cast<void*>(
      GetProcAddress(static_cast<HMODULE>(handle), symbol));
  if (!sym && error)
    *error = "GetProcAddress failed (" + std::to_string(GetLastError()) + ")";
  return sym;
#else
  dlerror();
  void* sym = dlsym(handle, symbol);
  if (!sym && error) {
    const char* e = dlerror();
    *error = e ? e : "dlsym failed";
  }
  return sym;
#endif
}

}  // namespace motolii
