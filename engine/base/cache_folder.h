#ifndef MOTOLII_BASE_CACHE_FOLDER_H_
#define MOTOLII_BASE_CACHE_FOLDER_H_

// Per-platform Motolii cache directory (<cache>/<name>).
#include <cstdlib>
#include <filesystem>
#include <string>
#include <string_view>

namespace motolii {

inline std::filesystem::path cache_folder(std::string_view name) {
#if defined(_WIN32)
  const char* base = std::getenv("LOCALAPPDATA");
  if (!base || !*base) base = std::getenv("APPDATA");
  const std::filesystem::path root =
      (base && *base) ? std::filesystem::path(base)
                      : std::filesystem::temp_directory_path();
  return root / "Motolii" / "Cache" / std::string(name);
#elif defined(__APPLE__)
  const char* home = std::getenv("HOME");
  return std::filesystem::path(home && *home ? home : "/tmp") /
         "Library/Caches/Motolii" / std::string(name);
#else
  if (const char* xdg = std::getenv("XDG_CACHE_HOME"); xdg && *xdg)
    return std::filesystem::path(xdg) / "motolii" / std::string(name);
  if (const char* home = std::getenv("HOME"); home && *home)
    return std::filesystem::path(home) / ".cache" / "motolii" /
           std::string(name);
  return std::filesystem::temp_directory_path() / "motolii" / std::string(name);
#endif
}

}  // namespace motolii

#endif  // MOTOLII_BASE_CACHE_FOLDER_H_
