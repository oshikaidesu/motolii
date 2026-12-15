#ifndef MOTOLII_BASE_COLOR_MORPH_H_
#define MOTOLII_BASE_COLOR_MORPH_H_
// Oklab color-space interpolation, color-ramp morphing, and UTF-8 scramble
// helpers shared across property evaluation.

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <sstream>
#include <string>
#include <vector>

#include "base/color.h"
#include "base/text_util.h"

namespace motolii {

inline double srgb_to_linear(double c) {
  return c <= 0.04045 ? c / 12.92 : std::pow((c + 0.055) / 1.055, 2.4);
}

inline double linear_to_srgb(double c) {
  c = std::clamp(c, 0.0, 1.0);
  return c <= 0.0031308 ? 12.92 * c : 1.055 * std::pow(c, 1.0 / 2.4) - 0.055;
}

inline void rgb_to_oklab(const double rgb[3], double lab[3]) {
  const double r = srgb_to_linear(rgb[0]);
  const double g = srgb_to_linear(rgb[1]);
  const double b = srgb_to_linear(rgb[2]);
  const double l = std::cbrt(0.4122214708 * r + 0.5363325363 * g +
                             0.0514459929 * b);
  const double m = std::cbrt(0.2119034982 * r + 0.6806995451 * g +
                             0.1073969566 * b);
  const double s = std::cbrt(0.0883024619 * r + 0.2817188376 * g +
                             0.6299787005 * b);
  lab[0] = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s;
  lab[1] = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s;
  lab[2] = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s;
}

inline void oklab_to_rgb(const double lab[3], double rgb[3]) {
  const double l_ = lab[0] + 0.3963377774 * lab[1] + 0.2158037573 * lab[2];
  const double m_ = lab[0] - 0.1055613458 * lab[1] - 0.0638541728 * lab[2];
  const double s_ = lab[0] - 0.0894841775 * lab[1] - 1.2914855480 * lab[2];
  const double l = l_ * l_ * l_;
  const double m = m_ * m_ * m_;
  const double s = s_ * s_ * s_;
  rgb[0] = linear_to_srgb(+4.0767416621 * l - 3.3077115913 * m +
                          0.2309699292 * s);
  rgb[1] = linear_to_srgb(-1.2684380046 * l + 2.6097574011 * m -
                          0.3413193965 * s);
  rgb[2] = linear_to_srgb(-0.0041960863 * l - 0.7034186147 * m +
                          1.7076147010 * s);
}

inline std::string lerp_oklab_hex(const double labA[3], double alphaA,
                                  const double labB[3], double alphaB, double u,
                                  bool has_hash, bool has_alpha) {
  double labM[3], rgbM[3];
  for (int i = 0; i < 3; ++i) labM[i] = labA[i] + (labB[i] - labA[i]) * u;
  oklab_to_rgb(labM, rgbM);
  const double alpha = std::clamp(alphaA + (alphaB - alphaA) * u, 0.0, 1.0);
  auto to_u8 = [](double v) -> unsigned {
    return (unsigned)std::clamp((int)std::lround(v * 255.0), 0, 255);
  };
  char buf[16];
  const char* pfx = has_hash ? "#" : "";
  if (has_alpha) {
    std::snprintf(buf, sizeof(buf), "%s%02x%02x%02x%02x", pfx, to_u8(rgbM[0]),
                  to_u8(rgbM[1]), to_u8(rgbM[2]), to_u8(alpha));
  } else {
    std::snprintf(buf, sizeof(buf), "%s%02x%02x%02x", pfx, to_u8(rgbM[0]),
                  to_u8(rgbM[1]), to_u8(rgbM[2]));
  }
  return buf;
}

inline std::vector<std::string> split_utf8_chars(const std::string& s) {
  std::vector<std::string> out;
  for (size_t i = 0; i < s.size();) {
    const unsigned char c = (unsigned char)s[i];
    size_t len = (c < 0x80) ? 1 : (c < 0xE0) ? 2 : (c < 0xF0) ? 3 : 4;
    if (i + len > s.size()) len = s.size() - i;
    out.push_back(s.substr(i, len));
    i += len;
  }
  return out;
}

inline std::string scramble_words(const std::string& a, const std::string& b,
                                  double u) {
  const auto ca = split_utf8_chars(a);
  const auto cb = split_utf8_chars(b);
  const size_t n =
      (size_t)std::lround((double)ca.size() +
                          ((double)cb.size() - (double)ca.size()) * u);
  const size_t split = (size_t)std::lround((double)n * u);
  std::string out;
  for (size_t i = 0; i < n; ++i) {
    if (i < split) {
      if (i < cb.size()) out += cb[i];
    } else if (i < ca.size()) {
      out += ca[i];
    } else if (i < cb.size()) {
      out += cb[i];
    }
  }
  return out;
}

struct RampStop {
  double pos = -1.0;
  double lab[3] = {0.0, 0.0, 0.0};
  double alpha = 1.0;
  bool has_hash = false;
  bool has_alpha = false;
};

inline bool parse_color_ramp(const std::string& raw,
                             std::vector<RampStop>& out) {
  out.clear();
  std::istringstream in(raw);
  for (std::string tok; in >> tok;) {
    const size_t at = tok.find('@');
    const std::string col = (at == std::string::npos) ? tok : tok.substr(0, at);
    RampStop st;
    double rgba[4];
    if (!parse_hex_rgba(trim_ascii(col), rgba, /*allow_alpha=*/true,
                        /*allow_hash=*/true, &st.has_alpha, &st.has_hash))
      return false;
    rgb_to_oklab(rgba, st.lab);
    st.alpha = rgba[3];
    if (at != std::string::npos) {
      char* end = nullptr;
      const double p = std::strtod(tok.c_str() + at + 1, &end);
      if (end && end != tok.c_str() + at + 1 && std::isfinite(p))
        st.pos = std::clamp(p, 0.0, 1.0);
    }
    out.push_back(st);
  }
  if (out.empty()) return false;
  if (out.size() == 1) {
    out[0].pos = 0.0;
    return true;
  }
  for (size_t i = 0; i < out.size(); ++i) {
    if (out[i].pos < 0.0) out[i].pos = (double)i / (double)(out.size() - 1);
    if (i > 0) out[i].pos = std::max(out[i].pos, out[i - 1].pos);
  }
  return true;
}

inline void sample_ramp_oklab(const std::vector<RampStop>& stops, double pos,
                              double lab[3], double& alpha) {
  auto copy_stop = [&](const RampStop& st) {
    for (int i = 0; i < 3; ++i) lab[i] = st.lab[i];
    alpha = st.alpha;
  };
  if (stops.size() == 1 || pos <= stops.front().pos) {
    copy_stop(stops.front());
    return;
  }
  if (pos >= stops.back().pos) {
    copy_stop(stops.back());
    return;
  }
  size_t i = 0;
  while (i + 1 < stops.size() && stops[i + 1].pos < pos) ++i;
  const double span = stops[i + 1].pos - stops[i].pos;
  const double f =
      span > 1e-9 ? std::clamp((pos - stops[i].pos) / span, 0.0, 1.0) : 0.0;
  for (int k = 0; k < 3; ++k)
    lab[k] = stops[i].lab[k] + (stops[i + 1].lab[k] - stops[i].lab[k]) * f;
  alpha = stops[i].alpha + (stops[i + 1].alpha - stops[i].alpha) * f;
}

inline bool morph_color_ramp(const std::string& a, const std::string& b,
                             double u, std::string& out) {
  std::vector<RampStop> ra, rb;
  if (!parse_color_ramp(a, ra) || !parse_color_ramp(b, rb)) return false;
  bool any_hash = false, any_alpha = false;
  for (const auto& s : ra) {
    any_hash |= s.has_hash;
    any_alpha |= s.has_alpha;
  }
  for (const auto& s : rb) {
    any_hash |= s.has_hash;
    any_alpha |= s.has_alpha;
  }
  if (ra.size() == 1 && rb.size() == 1) {
    out = lerp_oklab_hex(ra[0].lab, ra[0].alpha, rb[0].lab, rb[0].alpha, u,
                         any_hash, any_alpha);
    return true;
  }
  const size_t n = std::clamp<size_t>(std::max(ra.size(), rb.size()), 2, 8);
  out.clear();
  for (size_t i = 0; i < n; ++i) {
    const double pos = (double)i / (double)(n - 1);
    double labA[3], labB[3], alphaA = 1.0, alphaB = 1.0;
    sample_ramp_oklab(ra, pos, labA, alphaA);
    sample_ramp_oklab(rb, pos, labB, alphaB);
    if (i > 0) out += ' ';
    out += lerp_oklab_hex(labA, alphaA, labB, alphaB, u, any_hash, any_alpha);
  }
  return true;
}

}  // namespace motolii

#endif  // MOTOLII_BASE_COLOR_MORPH_H_
