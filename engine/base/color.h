#ifndef MOTOLII_BASE_COLOR_H_
#define MOTOLII_BASE_COLOR_H_
// Shared 6/8-digit hex color validation and sRGB [0, 1] parsing helpers.

#include <cmath>
#include <cstddef>
#include <cstdint>
#include <string_view>

namespace motolii {

inline bool is_hex_digit(char c) {
  return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') ||
         (c >= 'A' && c <= 'F');
}

inline int hex_digit_value(char c) {
  if (c >= '0' && c <= '9') return c - '0';
  if (c >= 'a' && c <= 'f') return 10 + (c - 'a');
  return 10 + (c - 'A');
}

inline int hex_byte_at(std::string_view s, size_t off) {
  return hex_digit_value(s[off]) * 16 + hex_digit_value(s[off + 1]);
}

inline bool is_hex_color(std::string_view s, bool allow_alpha = true,
                         bool allow_hash = false) {
  if (allow_hash && !s.empty() && s.front() == '#') s.remove_prefix(1);
  if (s.size() != 6 && !(allow_alpha && s.size() == 8)) return false;
  for (char c : s) {
    if (!is_hex_digit(c)) return false;
  }
  return true;
}

inline bool parse_hex_rgba(std::string_view s, float out[4],
                           bool allow_alpha = true, bool allow_hash = false,
                           bool* has_alpha_out = nullptr,
                           bool* has_hash_out = nullptr) {
  const bool has_hash = allow_hash && !s.empty() && s.front() == '#';
  if (has_hash) s.remove_prefix(1);
  if (!is_hex_color(s, allow_alpha, false)) return false;
  const bool has_alpha = s.size() == 8;
  out[0] = static_cast<float>(hex_byte_at(s, 0)) / 255.f;
  out[1] = static_cast<float>(hex_byte_at(s, 2)) / 255.f;
  out[2] = static_cast<float>(hex_byte_at(s, 4)) / 255.f;
  out[3] = has_alpha ? static_cast<float>(hex_byte_at(s, 6)) / 255.f : 1.f;
  if (has_alpha_out) *has_alpha_out = has_alpha;
  if (has_hash_out) *has_hash_out = has_hash;
  return true;
}

inline bool parse_hex_rgba(std::string_view s, double out[4],
                           bool allow_alpha = true, bool allow_hash = false,
                           bool* has_alpha_out = nullptr,
                           bool* has_hash_out = nullptr) {
  const bool has_hash = allow_hash && !s.empty() && s.front() == '#';
  if (has_hash) s.remove_prefix(1);
  if (!is_hex_color(s, allow_alpha, false)) return false;
  const bool has_alpha = s.size() == 8;
  out[0] = static_cast<double>(hex_byte_at(s, 0)) / 255.0;
  out[1] = static_cast<double>(hex_byte_at(s, 2)) / 255.0;
  out[2] = static_cast<double>(hex_byte_at(s, 4)) / 255.0;
  out[3] = has_alpha ? static_cast<double>(hex_byte_at(s, 6)) / 255.0 : 1.0;
  if (has_alpha_out) *has_alpha_out = has_alpha;
  if (has_hash_out) *has_hash_out = has_hash;
  return true;
}

inline bool parse_hex_rgb24(std::string_view s, long& rgb,
                            float* alpha_out = nullptr,
                            bool allow_alpha = true, bool allow_hash = false) {
  if (allow_hash && !s.empty() && s.front() == '#') s.remove_prefix(1);
  if (!is_hex_color(s, allow_alpha, false)) return false;
  rgb = (static_cast<long>(hex_byte_at(s, 0)) << 16) |
        (static_cast<long>(hex_byte_at(s, 2)) << 8) |
        static_cast<long>(hex_byte_at(s, 4));
  if (alpha_out) {
    *alpha_out =
        s.size() == 8 ? static_cast<float>(hex_byte_at(s, 6)) / 255.f : 1.f;
  }
  return true;
}

inline float srgb_to_linear_channel(float c) {
  if (c <= 0.f) return 0.f;
  return c <= 0.04045f ? c / 12.92f : std::pow((c + 0.055f) / 1.055f, 2.4f);
}

inline double srgb_to_linear_channel(double c) {
  if (c <= 0.0) return 0.0;
  return c <= 0.04045 ? c / 12.92 : std::pow((c + 0.055) / 1.055, 2.4);
}

inline float linear_to_srgb_channel(float c) {
  if (c <= 0.f) return 0.f;
  return c <= 0.0031308f ? c * 12.92f
                         : 1.055f * std::pow(c, 1.f / 2.4f) - 0.055f;
}

inline double linear_to_srgb_channel(double c) {
  if (c <= 0.0) return 0.0;
  return c <= 0.0031308 ? c * 12.92
                        : 1.055 * std::pow(c, 1.0 / 2.4) - 0.055;
}

}  // namespace motolii

#endif  // MOTOLII_BASE_COLOR_H_
