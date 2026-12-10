#ifndef MOTOLII_BASE_TEXT_UTIL_H_
#define MOTOLII_BASE_TEXT_UTIL_H_
// Shared ASCII case/trim/split/identifier helpers, lowercase path extension,
// and Windows UTF-8 <-> UTF-16 conversion.

#include <cctype>
#include <filesystem>
#include <string>
#include <string_view>
#include <vector>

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

inline std::string trim_ascii(std::string_view s) {
  size_t a = 0;
  while (a < s.size() &&
         std::isspace(static_cast<unsigned char>(s[a])) != 0)
    ++a;
  size_t b = s.size();
  while (b > a &&
         std::isspace(static_cast<unsigned char>(s[b - 1])) != 0)
    --b;
  return std::string(s.substr(a, b - a));
}

inline std::vector<std::string> split_char(std::string_view s, char delim,
                                           bool skip_empty = false) {
  std::vector<std::string> out;
  size_t pos = 0;
  while (true) {
    const size_t hit = s.find(delim, pos);
    const std::string_view part =
        hit == std::string_view::npos ? s.substr(pos) : s.substr(pos, hit - pos);
    if (!skip_empty || !part.empty()) out.emplace_back(part);
    if (hit == std::string_view::npos) break;
    pos = hit + 1;
  }
  return out;
}

inline bool is_ident_start(char c) {
  const auto u = static_cast<unsigned char>(c);
  return std::isalpha(u) != 0 || u == '_';
}

inline bool is_ident_char(char c) {
  const auto u = static_cast<unsigned char>(c);
  return std::isalnum(u) != 0 || u == '_';
}

inline bool has_ident_word(std::string_view src, std::string_view word) {
  if (word.empty()) return false;
  size_t pos = 0;
  while ((pos = src.find(word, pos)) != std::string_view::npos) {
    const bool before_ok = pos == 0 || !is_ident_char(src[pos - 1]);
    const size_t end = pos + word.size();
    const bool after_ok = end == src.size() || !is_ident_char(src[end]);
    if (before_ok && after_ok) return true;
    pos = end;
  }
  return false;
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

inline std::string wide_to_utf8(const std::wstring& w) {
  if (w.empty()) return {};
  const int need = WideCharToMultiByte(
      CP_UTF8, 0, w.data(), static_cast<int>(w.size()), nullptr, 0, nullptr,
      nullptr);
  if (need <= 0) return {};
  std::string out(static_cast<size_t>(need), '\0');
  WideCharToMultiByte(CP_UTF8, 0, w.data(), static_cast<int>(w.size()),
                      out.data(), need, nullptr, nullptr);
  return out;
}
#endif

}  // namespace motolii

#endif  // MOTOLII_BASE_TEXT_UTIL_H_
