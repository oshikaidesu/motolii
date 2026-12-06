#ifndef MOTOLII_BASE_TEXT_UTIL_H_
#define MOTOLII_BASE_TEXT_UTIL_H_
// Shared ASCII case normalization, lowercase path extension, and Windows UTF-8
// to UTF-16 helpers.

#include <cctype>
#include <filesystem>
#include <string>

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#endif

namespace motolii {

inline std::string ascii_lower(std::string s) {
  for (char& c : s)
    c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
  return s;
}

inline std::string lower_ext(const std::string& path) {
  return ascii_lower(
      std::filesystem::path(path).extension().generic_string());
}

#ifdef _WIN32
inline std::wstring utf8_to_wide(const std::string& s) {
  if (s.empty()) return {};
  const int need = MultiByteToWideChar(CP_UTF8, 0, s.data(),
                                       static_cast<int>(s.size()), nullptr, 0);
  if (need <= 0) return {};
  std::wstring out(static_cast<size_t>(need), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()),
                      out.data(), need);
  return out;
}
#endif

}  // namespace motolii

#endif  // MOTOLII_BASE_TEXT_UTIL_H_
