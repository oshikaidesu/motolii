#ifndef MOTOLII_COMMUNITY_CSS_TEXT_H_
#define MOTOLII_COMMUNITY_CSS_TEXT_H_

// A text layer's letters set as a web page sets them (text.rs, in Rust): Blitz
// reads the CSS, Parley/HarfRust lay the letters out (horizontal & vertical
// OpenType typesetting, Japanese kinsoku, hanging punctuation,
// metrics/features) and skrifa extracts the outlines and font metadata.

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

// Sets `words`.
// `styles` holds one range per line: "start count declarations".
// `fonts` lists font files, one per line (layer font first, fallbacks after).
// `size`: font size in px; `line`: CSS line-height multiplier;
// `tracking`: thousandths of an em; `slant`: oblique degrees;
// `wrap`: line/column measure in px (0 = unwrapped);
// `breakMode`: 0 normal (UAX #14), 1 break-all (character), 2 keep-all (word/eojeol);
// `align`: 0 start, 0.5 center, 1 end;
// `vertical`: non-zero for vertical-rl OpenType typesetting (vert/vrt2/vmtx);
// `kinsoku`: "normal", "strict", "loose", or "none" (CSS line-break);
// `hanging`: non-zero to hang trailing punctuation (、。，．) past the end;
// `features`: OpenType feature tags (e.g. "\"palt\" 1, \"kern\" 1" or "palt
// tnum").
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

// Reads variable-font axes (fvar), OpenType feature tags + UI names
// (GSUB/GPOS), and CPAL/COLR/SVG color-font info from `fontFile` via skrifa.
int32_t motolii_font_meta_read(const char* fontFile, char* out, int32_t cap);

// Enumerates OpenType GSUB alternate glyphs for `words` in `fontFile`.
// Writes `<tag>\t<index>\t<gid>\t<svg_path>` lines into `out`.
int32_t motolii_font_alternates_read(const char* fontFile, const char* words,
                                     char* out, int32_t cap);

// Enumerates glyphs in `fontFile` (optionally unencoded-only) with pagination.
// Line 0: `total\t<N>\tunencoded\t<U>`; lines 1..: `<gid>\t<hex_or_empty>\t<svg_path>`.
int32_t motolii_font_glyphs_read(const char* fontFile, int32_t offset,
                                 int32_t limit, int32_t unencodedOnly,
                                 char* out, int32_t cap);

// Returns the deduplicated UTF-8 characters of `words` that `fontFile` has no
// cmap glyph for (ignoring control/format codepoints), via skrifa.
int32_t motolii_font_lacks_read(const char* fontFile, const char* words,
                                char* out, int32_t cap);

// Reads space-separated font classification & script coverage tags
// (serif/sans/ornaments/script/symbols/mono/bold/light/italic + japanese/...)
// directly from OpenType OS/2, post and cmap tables via skrifa.
int32_t motolii_font_tags_read(const char* fontFile, char* out, int32_t cap);

// Detects Unicode character classes present in `words` via ICU4X
// (`icu_properties`), writing one tab-separated line per class
// (`id\tlabel\tname`) into `out`.
int32_t motolii_text_classes_read(const char* words, char* out, int32_t cap);

// The outlines of all the letters, in pixels, y down, the first line's top at
// 0: `verbs` are 0 move (1 point), 1 line (1), 2 cubic (3), 3 close (0).
void motolii_text_path(const MotoliiText* text, const uint8_t** verbs,
                       int32_t* verbCount, const float** points,
                       int32_t* pointCount);
// Returns the ruby-stripped UTF-8 text matching `letters`/`letter_ys` indices.
int32_t motolii_text_clean_words(const MotoliiText* text, char* out,
                                 int32_t cap);
// Returns the effective layout font size in px (after any `auto_fit` shrink).
float motolii_text_effective_size(const MotoliiText* text);
// How many lines (or vertical columns). With `out`, 5 numbers each: baseline,
// ascent, descent, start x, advance width.
int32_t motolii_text_lines(const MotoliiText* text, float* out);
// How many characters. With `out`, 5 numbers each: x, advance, ink start,
// ink end, line index.
int32_t motolii_text_letters(const MotoliiText* text, float* out);
// How many characters. With `out`, 4 numbers each: y start, y advance,
// ink top (min y), ink bottom (max y).
int32_t motolii_text_letter_ys(const MotoliiText* text, float* out);
// How many coloured pieces. With `out`, 8 numbers each: x y w h r g b a.
int32_t motolii_text_colors(const MotoliiText* text, float* out);
// Number of COLRv0/v1 vector color layers extracted from color-font glyphs.
int32_t motolii_text_color_layer_count(const MotoliiText* text);
// Reads one COLR vector layer: outline verbs/points, RGBA, paint kind
// (0=solid, 1=linear, 2=radial), 6 gradient coords, extend (0=pad,1=rep,2=ref),
// and gradient stops (5 floats each: offset, r, g, b, a).
int32_t motolii_text_color_layer_get(const MotoliiText* text, int32_t index,
                                     const uint8_t** verbs, int32_t* verbCount,
                                     const float** points, int32_t* pointCount,
                                     float* rgba4, int32_t* paintKind,
                                     float* gradCoords6, int32_t* extend,
                                     const float** stops5, int32_t* stopCount);
// Number of OpenType `SVG ` table glyphs extracted from color-font glyphs.
int32_t motolii_text_svg_glyph_count(const MotoliiText* text);
// Reads one OpenType `SVG ` glyph XML slice and its placement (x, y, size, upem).
int32_t motolii_text_svg_glyph_get(const MotoliiText* text, int32_t index,
                                   const uint8_t** xml, int32_t* xmlLen,
                                   float* x, float* y, float* size,
                                   float* upem);
// The layer's font's ascent above the baseline and descent below it, at `size`.
void motolii_text_font(const MotoliiText* text, float* ascent, float* descent);
void motolii_text_free(MotoliiText* text);

}  // extern "C"

#endif  // MOTOLII_COMMUNITY_CSS_TEXT_H_
