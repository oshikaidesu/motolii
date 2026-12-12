#ifndef MOTOLII_COMMUNITY_CSS_CSS_H_
#define MOTOLII_COMMUNITY_CSS_CSS_H_

// CSS animations, as posted on CodePen, moving the letters of a text layer
// (css.rs, in Rust: Blitz and Stylo run the page). The page is the pen's CSS
// and HTML, and the layer's words stand in its [data-splitting] element, cut
// into the markup Splitting.js makes. Motolii lays out the letters and gives
// their boxes; the page says how its CSS moves each one. Where the CSS makes
// the text, or a word in it, a flex or grid container, the page also lays the
// letters out: each goes where the page puts a box of its size, the whole
// staying about the middle of the boxes as given.

#include <stdint.h>

extern "C" {

typedef void (*MotoliiCssErrorFn)(const char* runtime, const char* message);
// Registers the host runtime error reporter so Blitz/Stylo panics surface cleanly.
void motolii_css_set_error_reporter(MotoliiCssErrorFn fn);

struct MotoliiCss;

// Opens a page. `css` and `html` are as posted (either may be null).
// `words` is the layer's text, `nth` which [data-splitting] element of the
// HTML it is, from 0. `by_words` is nonzero when the layer is split into
// words, not letters. The page is width x height pixels, the project's size.
// `font` is the size the letters are drawn at, in those pixels: the font-size
// of the split element, so that the pen's em is the drawn letters' em (0
// leaves the pen's own).
// Returns null if the page cannot be opened.
MotoliiCss* motolii_css_new(const char* css, const char* html,
                            const char* words, int32_t nth, int32_t by_words,
                            uint32_t width, uint32_t height, float font);
// How many letters (or words) the page moves: every character of the words,
// spaces too, as Motolii splits a text.
int32_t motolii_css_letters(const MotoliiCss* page);
// Plays the page to `t` seconds. `boxes` holds n boxes, x y w h in pixels on
// the page, y down, one per letter: across, the letter; up and down, its
// font's ascent to descent (the content area, which is made as tall as the
// pen's line-height about the same middle). For each letter, `out` receives 17
// numbers: its opacity, then a 4 x 4 matrix, column by column, that moves it
// about its box's middle in the same pixels. Returns how many were written.
int32_t motolii_css_at(MotoliiCss* page, double t, const float* boxes,
                       int32_t n, double* out);
void motolii_css_free(MotoliiCss* page);

// CSS Flexbox / Grid layout and animations over a group's direct child layers.
// Each child is given a `.item` box sized to its live Motolii width/height in
// CSS pixels (overridable by user CSS such as `flex: 1` or `width: auto`).
// `motolii_css_group_at` writes 19 doubles per child: opacity, scale_x,
// scale_y, then a 4x4 column-major matrix (CSS pixels, y down) whose
// translation column is the child's center relative to the group's center.
struct MotoliiCssGroup;
MotoliiCssGroup* motolii_css_group_new(const char* css, const char* html,
                                       uint32_t width, uint32_t height);
int32_t motolii_css_group_at(MotoliiCssGroup* group, double t,
                             const float* sizes, const char* const* names,
                             int32_t n, double* out);
void motolii_css_group_free(MotoliiCssGroup* group);

}  // extern "C"

#endif  // MOTOLII_COMMUNITY_CSS_CSS_H_
