#ifndef MOTOLII_COMMUNITY_CSS_TEXT_H_
#define MOTOLII_COMMUNITY_CSS_TEXT_H_

// C ABI to the Rust typography engine (Blitz/Parley/HarfRust/skrifa in text.rs).

#include <stdint.h>

extern "C" {

struct MotoliiText;

// Optional extended typography settings for `motolii_text_new_ex`.
// Zero-initialized fields match the defaults of `motolii_text_new`.
struct MotoliiTextExtras {
  int32_t hyphens;         // 0 = off, 1 = auto hyphenation + soft-hyphen
  int32_t palette;         // CPAL color-font palette index (0 = default)
  const char* tabStops;    // e.g. "6R:. 12L 16D:-" (positions in em)
  const char* boxShape;    // "" / "rect" / "circle" / "diamond" / "arch" / SVG "M..."
  const char* avoidShape;  // "" / "circle" / "left" / "right" / SVG "M..."
  float avoidPad;          // exclusion padding around avoidShape in em
  int32_t autoFit;         // 0 = off, 1 = shrink font size to fit wrap/box height
  const char* locale;      // "" / "auto" / "ja" / "zh-Hans" / "zh-Hant" / "ko" / "en"
};

MotoliiText* motolii_text_new(const char* words, const char* styles,
                              const char* fonts, float size, float line,
                              float tracking, float slant, float wrap,
                              int32_t breakMode, float align, int32_t vertical,
                              const char* kinsoku, int32_t hanging,
                              const char* features);

MotoliiText* motolii_text_new_ex(const char* words, const char* styles,
                                 const char* fonts, float size, float line,
                                 float tracking, float slant, float wrap,
                                 int32_t breakMode, float align,
                                 int32_t vertical, const char* kinsoku,
                                 int32_t hanging, const char* features,
                                 const MotoliiTextExtras* extras);

int32_t motolii_font_meta_read(const char* fontFile, char* out, int32_t cap);
int32_t motolii_font_alternates_read(const char* fontFile, const char* words,
                                     char* out, int32_t cap);
int32_t motolii_font_glyphs_read(const char* fontFile, int32_t offset,
                                 int32_t limit, int32_t unencodedOnly,
                                 char* out, int32_t cap);
int32_t motolii_font_lacks_read(const char* fontFile, const char* words,
                                char* out, int32_t cap);
int32_t motolii_font_tags_read(const char* fontFile, char* out, int32_t cap);
int32_t motolii_text_classes_read(const char* words, char* out, int32_t cap);

// Outlines in px (y down); verbs: 0 move(1pt), 1 line(1), 2 cubic(3), 3 close(0).
void motolii_text_path(const MotoliiText* text, const uint8_t** verbs,
                       int32_t* verbCount, const float** points,
                       int32_t* pointCount);
int32_t motolii_text_clean_words(const MotoliiText* text, char* out,
                                 int32_t cap);
float motolii_text_effective_size(const MotoliiText* text);
// Lines: 5 floats each (baseline, ascent, descent, start x, advance).
int32_t motolii_text_lines(const MotoliiText* text, float* out);
// Letters: 5 floats each (x, advance, inkStart, inkEnd, lineIdx); ys: 4 floats.
int32_t motolii_text_letters(const MotoliiText* text, float* out);
int32_t motolii_text_letter_ys(const MotoliiText* text, float* out);
int32_t motolii_text_colors(const MotoliiText* text, float* out);
int32_t motolii_text_color_layer_count(const MotoliiText* text);
int32_t motolii_text_color_layer_get(const MotoliiText* text, int32_t index,
                                     const uint8_t** verbs, int32_t* verbCount,
                                     const float** points, int32_t* pointCount,
                                     float* rgba4, int32_t* paintKind,
                                     float* gradCoords6, int32_t* extend,
                                     const float** stops5, int32_t* stopCount);
int32_t motolii_text_svg_glyph_count(const MotoliiText* text);
int32_t motolii_text_svg_glyph_get(const MotoliiText* text, int32_t index,
                                   const uint8_t** xml, int32_t* xmlLen,
                                   float* x, float* y, float* size,
                                   float* upem);
void motolii_text_font(const MotoliiText* text, float* ascent, float* descent);
void motolii_text_free(MotoliiText* text);

}  // extern "C"

#endif  // MOTOLII_COMMUNITY_CSS_TEXT_H_
