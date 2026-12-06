#ifndef MOTOLII_BASE_PIXEL_ALPHA_H_
#define MOTOLII_BASE_PIXEL_ALPHA_H_

// Shared in-place premultiply/unpremultiply helpers for straight<->premultiplied
// RGBA8 and RGBA32F pixel buffers (export, AE plugins, workers, vision).

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdint>

namespace motolii {

// Converts premultiplied RGBA8 pixels to straight alpha in place.
// Zeroes RGB when alpha == 0 to avoid stale/undefined color garbage.
inline void unpremultiply_rgba8(uint8_t* p, size_t byte_count) {
  for (size_t i = 0; i + 3 < byte_count; i += 4) {
    const uint8_t a = p[i + 3];
    if (a == 0) {
      p[i] = p[i + 1] = p[i + 2] = 0;
    } else if (a < 255) {
      p[i + 0] = (uint8_t)std::min(255, ((int)p[i + 0] * 255 + a / 2) / a);
      p[i + 1] = (uint8_t)std::min(255, ((int)p[i + 1] * 255 + a / 2) / a);
      p[i + 2] = (uint8_t)std::min(255, ((int)p[i + 2] * 255 + a / 2) / a);
    }
  }
}

// Converts straight-alpha RGBA8 pixels to premultiplied alpha in place.
inline void premultiply_rgba8(uint8_t* p, size_t byte_count) {
  for (size_t i = 0; i + 3 < byte_count; i += 4) {
    const uint8_t a = p[i + 3];
    if (a == 0) {
      p[i] = p[i + 1] = p[i + 2] = 0;
    } else if (a < 255) {
      p[i + 0] = (uint8_t)(((int)p[i + 0] * a + 127) / 255);
      p[i + 1] = (uint8_t)(((int)p[i + 1] * a + 127) / 255);
      p[i + 2] = (uint8_t)(((int)p[i + 2] * a + 127) / 255);
    }
  }
}

// Converts premultiplied RGBA32F pixels (`byte_count` bytes) to straight alpha.
inline void unpremultiply_rgba32f(void* bytes, size_t byte_count) {
  auto* f = static_cast<float*>(bytes);
  const size_t n = byte_count / sizeof(float);
  for (size_t i = 0; i + 3 < n; i += 4) {
    const float a =
        std::isfinite(f[i + 3]) ? std::clamp(f[i + 3], 0.f, 1.f) : 0.f;
    f[i + 3] = a;
    if (a <= 1e-6f) {
      f[i] = f[i + 1] = f[i + 2] = 0.f;
    } else if (a < 1.f) {
      const float inv = 1.f / a;
      for (int c = 0; c < 3; ++c)
        f[i + c] = std::isfinite(f[i + c]) ? f[i + c] * inv : 0.f;
    }
  }
}

// Converts straight-alpha RGBA32F pixels (`byte_count` bytes) to premultiplied.
inline void premultiply_rgba32f(void* bytes, size_t byte_count) {
  auto* f = static_cast<float*>(bytes);
  const size_t n = byte_count / sizeof(float);
  for (size_t i = 0; i + 3 < n; i += 4) {
    const float a =
        std::isfinite(f[i + 3]) ? std::clamp(f[i + 3], 0.f, 1.f) : 0.f;
    f[i + 3] = a;
    for (int c = 0; c < 3; ++c)
      f[i + c] = std::isfinite(f[i + c]) ? f[i + c] * a : 0.f;
  }
}

}  // namespace motolii

#endif  // MOTOLII_BASE_PIXEL_ALPHA_H_
