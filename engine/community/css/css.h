#ifndef MOTOLII_COMMUNITY_CSS_CSS_H_
#define MOTOLII_COMMUNITY_CSS_CSS_H_

// C FFI to Blitz/Stylo CSS animations for split text letters and Flexbox/Grid layer groups.

#include <stdint.h>

extern "C" {

typedef void (*MotoliiCssErrorFn)(const char* runtime, const char* message);
void motolii_css_set_error_reporter(MotoliiCssErrorFn fn);

struct MotoliiCss;
MotoliiCss* motolii_css_new(const char* css, const char* html,
                            const char* words, int32_t nth, int32_t by_words,
                            uint32_t width, uint32_t height, float font);
int32_t motolii_css_letters(const MotoliiCss* page);
// Writes 17 doubles per letter: opacity + column-major 4x4 matrix (CSS px, y-down).
int32_t motolii_css_at(MotoliiCss* page, double t, const float* boxes,
                       int32_t n, double* out);
void motolii_css_free(MotoliiCss* page);

struct MotoliiCssGroup;
MotoliiCssGroup* motolii_css_group_new(const char* css, const char* html,
                                       uint32_t width, uint32_t height);
// Writes 19 doubles per child: opacity, scale_x, scale_y, + column-major 4x4 matrix.
int32_t motolii_css_group_at(MotoliiCssGroup* group, double t,
                             const float* sizes, const char* const* names,
                             int32_t n, double* out);
void motolii_css_group_free(MotoliiCssGroup* group);

}  // extern "C"

#endif  // MOTOLII_COMMUNITY_CSS_CSS_H_
