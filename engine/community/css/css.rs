//! CSS animations for text layers via Blitz (Stylo/Taffy) with Splitting.js markup.
//! 詳細: docs/design/next_expressions.md

pub mod svg;
pub mod sys_load;
pub mod text;
pub mod text_flow;
pub mod text_glyphs;
pub mod text_transform;

use std::collections::HashMap;
use std::ffi::{CStr, c_char};

use blitz_dom::{DocumentConfig, NodeId, QualName, local_name, ns};
use blitz_html::HtmlDocument;
use blitz_traits::shell::{ColorScheme, Viewport};
use euclid::default::{Point2D, Rect, Size2D, Transform3D};
use style::properties::ComputedValues;
use style::properties::longhands::animation_direction::computed_value::single_value::T as AnimationDirection;
use style::properties::longhands::animation_play_state::computed_value::single_value::T as AnimationPlayState;
use style::values::animated::{Animate, Procedure};
use style::values::computed::transform::{Matrix3D, Transform, TransformOperation};
use style::values::computed::{CSSPixelLength as Length, LengthPercentage, LineHeight, Rotate};
use style::values::generics::transform::{GenericTransform, Scale, Translate};
use style::values::specified::box_::{DisplayInside, DisplayOutside};

/// How many device pixels the page has to the CSS pixel (Played::open).
const FINE: f32 = 32.0;

struct AnimSpec {
    delay: f64,
    duration: f64,
    /// `None` for `infinite`, `Some(n)` for finite iteration count.
    iterations: Option<f64>,
    alternating: bool,
    paused: bool,
}

impl AnimSpec {
    /// Effective `animation-delay` for a document started at timeline time `origin`,
    /// so document time `dt >= 0` evaluates identically to timeline time `origin + dt`.
    fn shifted_delay(&self, origin: f64) -> f64 {
        if self.paused || self.duration <= 0.0 || origin <= 0.0 {
            return self.delay;
        }
        match self.iterations {
            None => {
                // Reduce modulo full cycle period so CSS f32 Time stays precise at large `origin`.
                let period = if self.alternating { 2.0 * self.duration } else { self.duration };
                let elapsed = origin - self.delay;
                if elapsed > period {
                    self.delay - (origin - (elapsed / period).floor() * period)
                } else {
                    self.delay - origin
                }
            }
            Some(iters) => {
                let total = iters * self.duration;
                let elapsed = origin - self.delay;
                if elapsed > total + 1.0 {
                    -(total + 1.0)
                } else {
                    self.delay - origin
                }
            }
        }
    }
}

struct AnimNode {
    id: NodeId,
    base_style: String,
    anims: Vec<AnimSpec>,
}

/// A page Blitz plays: its document as at `now` seconds.
pub(crate) struct Played {
    page: String,
    size: (u32, u32),
    pub doc: HtmlDocument,
    /// Timeline offset baked into the current document's `animation-delay` overrides.
    origin: f64,
    now: f64,
    /// Elements carrying CSS animations in `page`, collected once at `t = 0`.
    animated: Vec<AnimNode>,
}

impl Played {
    pub fn new(page: String, size: (u32, u32)) -> Played {
        let doc = Played::open_at(&page, size, &[], 0.0);
        let animated = Played::collect_animated(&doc);
        Played { page, size, doc, origin: 0.0, now: 0.0, animated }
    }

    fn collect_animated(doc: &HtmlDocument) -> Vec<AnimNode> {
        let mut animated = Vec::new();
        doc.visit(|id, node| {
            if !node.is_element() { return; }
            let Some(styles) = node.primary_styles() else { return };
            let ui = styles.get_ui();
            let mut has_real_anim = false;
            let mut anims = Vec::new();
            for (i, name) in ui.animation_name_iter().enumerate() {
                let duration = ui.animation_duration_mod(i).seconds() as f64;
                let delay = ui.animation_delay_mod(i).seconds() as f64;
                let iter = ui.animation_iteration_count_mod(i).0;
                let iterations = if iter.is_infinite() { None } else { Some(iter as f64) };
                let alternating = matches!(
                    ui.animation_direction_mod(i),
                    AnimationDirection::Alternate | AnimationDirection::AlternateReverse
                );
                let paused = matches!(ui.animation_play_state_mod(i), AnimationPlayState::Paused);
                if name.as_atom().is_some() && duration > 0.0 {
                    has_real_anim = true;
                }
                anims.push(AnimSpec { delay, duration, iterations, alternating, paused });
            }
            if has_real_anim {
                let base_style = node.attr(local_name!("style")).unwrap_or("").to_string();
                animated.push(AnimNode { id, base_style, anims });
            }
        });
        animated
    }

    fn open_at(page: &str, (w, h): (u32, u32), animated: &[AnimNode], origin: f64) -> HtmlDocument {
        // Blitz rounds the width of a run of inline boxes up to a whole device pixel (layout/inline.rs, `width.ceil()`),
        // half a CSS pixel a letter on average: so the page is shown at 32 device pixels to the CSS pixel (FINE). A power
        // of two, so that Blitz's own multiplying and dividing by it are exact; no more than Stylo's 60 app units to
        // the pixel, or Stylo divides by none of them (values/specified/border.rs, app_units_per_device_pixel).
        let vw = w.max(1).saturating_mul(FINE as u32);
        let vh = h.max(1).saturating_mul(FINE as u32);
        let config = DocumentConfig { viewport: Some(Viewport::new(vw, vh, FINE, ColorScheme::Light)), ..Default::default() };
        let mut doc = HtmlDocument::from_html(page, config);
        if origin > 0.0 && !animated.is_empty() {
            let style_attr = QualName::new(None, ns!(), local_name!("style"));
            let mut mutator = doc.mutate();
            for node in animated {
                let mut delays = String::new();
                for (i, a) in node.anims.iter().enumerate() {
                    if i > 0 { delays.push_str(", "); }
                    use std::fmt::Write;
                    let _ = write!(delays, "{:.7}s", a.shifted_delay(origin));
                }
                let sep = if node.base_style.is_empty() || node.base_style.trim_end().ends_with(';') { "" } else { ";" };
                let style_val = format!("{}{sep} animation-delay: {delays} !important;", node.base_style);
                mutator.set_attribute(node.id, style_attr.clone(), &style_val);
            }
            drop(mutator);
            doc.resolve(0.0);
            // Second pass at 0.0 transitions Pending -> Running/Finished and applies boundary iteration tolerance.
            doc.resolve(0.0);
        } else {
            doc.resolve(0.0);
        }
        doc
    }

    /// Plays to `t` seconds in O(1) on backward scrubs or large jumps (via negative `animation-delay` fast-forward
    /// through Stylo's `iterate_by`), and in-place 1/60 s steps for small forward playback increments.
    pub fn to(&mut self, t: f64) {
        if !t.is_finite() { return; }
        let t = t.clamp(0.0, 3600.0);
        if (t - self.now).abs() <= 1e-9 { return; }
        if self.animated.is_empty() {
            self.now = t;
            return;
        }
        if t < self.now || t - self.now > 0.5 {
            self.doc = Played::open_at(&self.page, self.size, &self.animated, t);
            self.origin = t;
            self.now = t;
            return;
        }
        let mut doc_now = self.now - self.origin;
        let doc_target = t - self.origin;
        while doc_now + 1.0 / 60.0 < doc_target {
            doc_now += 1.0 / 60.0;
            self.doc.resolve(doc_now);
        }
        if doc_target != doc_now {
            self.doc.resolve(doc_target);
        }
        self.now = t;
    }
}

/// What a page is made from (Page::new).
struct Source { css: String, html: String, text: String, nth: usize, by_words: bool, size: (u32, u32), font: f32 }

/// One pen's page, with one text layer's words in it.
pub struct Page {
    source: Source,
    played: Played,
    /// The element each of Motolii's letters (or words) is, in its order; None for a space.
    letters: Vec<Option<NodeId>>,
    /// The boxes that stand for each letter in the page's layout (`stand_in`), in the same order.
    stand_ins: Vec<Vec<NodeId>>,
    /// The [data-splitting] element the layer is, and the spaces between its words.
    text: Option<NodeId>,
    spaces: Vec<NodeId>,
    /// The letters' boxes the page was made with (none at first, when the page holds the letters themselves), and
    /// whether its spaces were made with no width.
    made_with: (Vec<[f32; 4]>, bool),
}

fn escape(s: &str) -> String {
    s.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;").replace('"', "&quot;")
}

/// A box of the size Motolii draws a letter at, standing in the page for the letter: Blitz has no font here, and the
/// letters are Motolii's to draw, so what the page lays out is their sizes.
/// It hangs from the top of its line, not on the baseline, so that a line of letters is as tall as the letters: on the
/// baseline, the line would also hold what a font keeps below it. Its size is a whole number of device pixels, so
/// that a row of them is exactly as wide as their sum, and the last does not fall to the next line by a rounding.
fn stand_in(w: f32, h: f32) -> String {
    let whole = |v: f32| (v.max(0.0) * FINE).round() / FINE;
    format!(r#"<motolii-letter style="display: inline-block; vertical-align: top; width: {}px; height: {}px;"></motolii-letter>"#, whole(w), whole(h))
}

/// Splitting.js's markup for `text`: words, each its letters, a space between (plugins/words.js, plugins/chars.js).
/// With `boxes` (Motolii's, x y w h, one per character or per word), each letter is a box of its size (`stand_in`), a
/// word's letters sharing the word's width, and a space is as wide as the gap between the boxes on its two sides, or
/// has no width if `no_spaces`.
fn split(text: &str, boxes: &[[f32; 4]], by_words: bool, no_spaces: bool) -> (String, usize, usize) {
    let words: Vec<&str> = text.split_whitespace().collect();
    let places: Vec<usize> = text.chars().enumerate().filter(|(_, c)| !c.is_whitespace()).map(|(i, _)| i).collect();
    // The box of letter `c` of the text, letter `j` of the `len` of word `w`.
    let piece = |c: usize, w: usize, j: usize, len: usize| -> Option<[f32; 4]> {
        if by_words { boxes.get(w).map(|b| [b[0] + b[2] * j as f32 / len as f32, b[1], b[2] / len as f32, b[3]]) }
        else { places.get(c).and_then(|&i| boxes.get(i)).copied() }
    };
    let (mut out, mut chars) = (String::new(), 0);
    if text.starts_with(' ') { out.push(' '); }
    for (w, word) in words.iter().enumerate() {
        let len = word.chars().count();
        if w > 0 {
            let before = words[w - 1].chars().count();
            let gap = piece(chars - 1, w - 1, before - 1, before).zip(piece(chars, w, 0, len))
                .map_or(" ".to_string(), |(a, b)| stand_in(if no_spaces { 0.0 } else { b[0] - a[0] - a[2] }, 0.0));
            out += &format!(r#"<span class="whitespace">{gap}</span>"#);
        }
        let inner: String = word.chars().enumerate().map(|(j, c)| {
            let c = escape(&c.to_string());
            let shown = piece(chars + j, w, j, len).map_or(c.clone(), |b| stand_in(b[2], b[3]));
            format!(r#"<span class="char" data-char="{c}" style="--char-index: {};">{shown}</span>"#, chars + j)
        }).collect();
        chars += len;
        out += &format!(r#"<span class="word" data-word="{}" style="--word-index: {w};">{inner}</span>"#, escape(word));
    }
    if text.ends_with(' ') && !words.is_empty() { out.push(' '); }
    (out, words.len(), chars)
}

/// Extracts and removes a quoted attribute (`name="..."` or `name='...'`) from a tag's raw attribute string.
fn take_attr(attrs: &mut String, attr_name: &str) -> String {
    let bytes = attrs.as_bytes();
    let needle = attr_name.as_bytes();
    let mut i = 0;
    while i + needle.len() < bytes.len() {
        let boundary = i == 0 || bytes[i - 1].is_ascii_whitespace();
        if boundary && bytes[i..i + needle.len()].eq_ignore_ascii_case(needle) {
            let mut p = i + needle.len();
            while p < bytes.len() && bytes[p].is_ascii_whitespace() { p += 1; }
            if p < bytes.len() && bytes[p] == b'=' {
                p += 1;
                while p < bytes.len() && bytes[p].is_ascii_whitespace() { p += 1; }
                if p < bytes.len() && (bytes[p] == b'"' || bytes[p] == b'\'') {
                    let quote = bytes[p];
                    let val_start = p + 1;
                    let val_end = attrs[val_start..].find(quote as char).map_or(attrs.len(), |e| val_start + e);
                    let val = attrs[val_start..val_end].to_string();
                    let rm_end = (val_end + 1).min(attrs.len());
                    attrs.replace_range(i..rm_end, "");
                    return val;
                }
            }
        }
        i += 1;
    }
    String::new()
}

/// Finds the matching `</name>` offset for an element opened at `open_end`, tracking nested `<name ...>` tags.
fn find_matching_close(html: &str, open_end: usize, name: &str) -> usize {
    let bytes = html.as_bytes();
    let nlen = name.len();
    let mut depth = 1usize;
    let mut i = open_end;
    while i < bytes.len() {
        if bytes[i] == b'<' {
            let is_close = i + 1 < bytes.len() && bytes[i + 1] == b'/';
            let tstart = i + if is_close { 2 } else { 1 };
            if tstart + nlen <= bytes.len()
                && bytes[tstart..tstart + nlen].eq_ignore_ascii_case(name.as_bytes())
            {
                let after = tstart + nlen;
                let term = after >= bytes.len()
                    || bytes[after].is_ascii_whitespace()
                    || bytes[after] == b'>'
                    || bytes[after] == b'/';
                if term {
                    if is_close {
                        depth -= 1;
                        if depth == 0 { return i; }
                    } else {
                        let tag_end = html[after..].find('>').map_or(bytes.len(), |e| after + e);
                        let self_closing = tag_end > after && bytes[tag_end - 1] == b'/';
                        if !self_closing { depth += 1; }
                        i = (tag_end + 1).min(bytes.len());
                        continue;
                    }
                }
            }
        }
        i += 1;
    }
    html.len()
}

/// The pen's HTML with the `nth` [data-splitting] element holding `text`, as Splitting.js leaves it: classes
/// "words chars splitting" and the totals as custom properties (core/splitting.js, utils/css-vars.js). A page with no
/// such element gets one, a div at the end. Merges existing class/style attributes (single or double quoted).
fn markup(html: &str, text: &str, nth: usize, font: f32, boxes: &[[f32; 4]], by_words: bool, no_spaces: bool) -> String {
    let in_tag = |at: usize| html[..at].rfind('<').map_or(false, |lt| html[..at].rfind('>').map_or(true, |gt| gt < lt));
    let Some(at) = html.match_indices("data-splitting").map(|(i, _)| i).filter(|&i| in_tag(i)).nth(nth) else {
        return markup(&format!("{html}<div data-splitting></div>"), text, 0, font, boxes, by_words, no_spaces);
    };
    let start = html[..at].rfind('<').unwrap();
    let name: String = html[start + 1..].chars().take_while(|c| c.is_alphanumeric() || *c == '-').collect();
    let open = start + html[start..].find('>').unwrap_or(html.len() - start);
    let raw_attrs = &html[start + 1 + name.len()..open];
    let self_closing = raw_attrs.trim_end().ends_with('/');
    let close = if self_closing {
        (open + 1).min(html.len())
    } else {
        find_matching_close(html, (open + 1).min(html.len()), &name)
    };
    let mut attrs = raw_attrs.trim_end().trim_end_matches('/').to_string();
    let existing_class = take_attr(&mut attrs, "class");
    let classes = if existing_class.trim().is_empty() { String::new() } else { format!("{} ", existing_class.trim()) };
    let existing_style = take_attr(&mut attrs, "style");
    let existing_style = existing_style.trim().trim_end_matches(';');
    let style_prefix = if existing_style.is_empty() { String::new() } else { format!("{existing_style}; ") };
    let (body, words, chars) = split(text, boxes, by_words, no_spaces);
    // The letters are drawn at the layer's size, so that is their font-size, and an em in the pen is as many pixels
    // as the drawn letters' em (css-values-4 §6.1.1: em is the element's computed font-size).
    let font = if font > 0.0 { format!(" font-size: {font}px;") } else { String::new() };
    let tail = if self_closing { format!("</{name}>{}", &html[close..]) } else { html[close..].to_string() };
    format!(
        r#"{}<{name}{attrs} data-motolii class="{classes}words chars splitting" style="{style_prefix}--word-total: {words}; --char-total: {chars};{font}">{body}{tail}"#,
        &html[..start])
}

/// Splitting.js 1.1.0's stylesheet, as released (engine/third_party/splitting/).
const SPLITTING: &str = include_str!("../../third_party/splitting/splitting.css");

impl Source {
    /// The page played from 0, with the letters' `boxes` in it (none: a page that holds the letters themselves).
    fn open(self, (boxes, no_spaces): (Vec<[f32; 4]>, bool)) -> Page {
        // Splitting's recommended styles come first, as the pens that use it load them (inline-block letters, which
        // can then be transformed); the pen's own rules, later, win.
        let page = format!(
            "<!doctype html><html><head><meta charset=\"utf-8\"><style>{SPLITTING}</style><style>{}</style></head><body>{}</body></html>",
            self.css, markup(&self.html, &self.text, self.nth, self.font, &boxes, self.by_words, no_spaces));
        let played = Played::new(page, self.size);
        let doc = &played.doc;
        let pick = |sel: &str| doc.query_selector_all(sel).map(|v| v.to_vec()).unwrap_or_default();
        let (chars, words) = (pick("[data-motolii] .char"), pick("[data-motolii] .word"));
        let inside = |e: NodeId| -> Vec<NodeId> {
            pick("[data-motolii] .char motolii-letter").into_iter().filter(|&b| {
                let mut up = doc.get_node(b).and_then(|n| n.parent);
                while let Some(id) = up { if id == e { return true; } up = doc.get_node(id).and_then(|n| n.parent); }
                false
            }).collect()
        };
        // Motolii's letters are every character of the line, spaces too; its words are what lies between spaces
        // (stage/canvas/canvas_type.cpp).
        let letters: Vec<Option<NodeId>> = if self.by_words {
            self.text.split_whitespace().enumerate().map(|(k, _)| words.get(k).copied()).collect()
        } else {
            let mut k = 0;
            self.text.chars().map(|c| if c.is_whitespace() { None } else { k += 1; chars.get(k - 1).copied() }).collect()
        };
        let stand_ins = letters.iter().map(|e| e.map_or(Vec::new(), inside)).collect();
        let (text, spaces) = (pick("[data-motolii]").first().copied(), pick("[data-motolii] .whitespace"));
        Page { source: self, played, letters, stand_ins, text, spaces, made_with: (boxes, no_spaces) }
    }
}

impl Page {
    /// `css` and `html` as posted (either may be empty); `text` the layer's words; `nth` which [data-splitting] element
    /// the layer is; `by_words` when the layer is split into words, not letters; `size` the page, the project's size;
    /// `font` the size the layer's letters are drawn at, in pixels of the page (0: the pen's own).
    pub fn new(css: &str, html: &str, text: &str, nth: usize, by_words: bool, size: (u32, u32), font: f32) -> Page {
        Source { css: css.into(), html: html.into(), text: text.into(), nth, by_words, size, font }.open((Vec::new(), false))
    }

    pub fn letters(&self) -> usize { self.letters.len() }

    /// Each letter's box made as tall as its line-height, its half-leading above and below the content area
    /// (CSS 2.1 §10.8.1), so its middle stays; `normal` keeps the content area (the font's line gap is not known).
    fn lines(&self, boxes: &[[f32; 4]]) -> Vec<[f32; 4]> {
        let doc = &self.played.doc;
        boxes.iter().zip(&self.letters).map(|(b, e)| {
            let Some(s) = e.and_then(|e| doc.get_node(e)).and_then(|n| n.primary_styles()) else { return *b };
            let f = s.get_font();
            let h = match &f.line_height {
                LineHeight::Normal => return *b,
                LineHeight::Number(n) => n.0 * f.font_size.computed_size().px(),
                LineHeight::Length(l) => l.0.px(),
            };
            [b[0], b[1] + 0.5 * (b[3] - h), b[2], h]
        }).collect()
    }

    /// Each letter's box where the page's own layout puts it, if the CSS lays the letters out: if the text, or an
    /// element in it above a letter (its word), is a flex or grid container. A container around the text, which a pen
    /// uses to centre it on its page, does not count: where the whole text stands is Motolii's. So the page arranges
    /// the letters among themselves, and the arrangement is set about the middle of the boxes as given.
    fn laid(&self, given: &[[f32; 4]]) -> Option<Vec<[f32; 4]>> {
        let doc = &self.played.doc;
        let lays_out = |e: NodeId| {
            let mut up = doc.get_node(e).and_then(|n| n.parent);
            while let Some(n) = up.and_then(|id| doc.get_node(id)) {
                let inside = n.primary_styles().map(|s| s.get_box().display.inside());
                if matches!(inside, Some(DisplayInside::Flex | DisplayInside::Grid)) { return true; }
                if Some(n.id) == self.text { break; }
                up = n.parent;
            }
            false
        };
        if !self.letters.iter().flatten().any(|&e| lays_out(e)) { return None; }
        // A box on the page, x0 y0 x1 y1: its place in its containing block, and that one's, up to the page (Taffy's
        // unrounded layout; Node::absolute_position sums the same, rounded to whole pixels).
        let on_page = |id: NodeId| -> Option<[f32; 4]> {
            let n = doc.get_node(id)?;
            let l = n.unrounded_layout();
            let (mut x, mut y) = (l.location.x, l.location.y);
            let mut up = n.containing_block();
            while let Some(p) = up.and_then(|id| doc.get_node(id)) {
                let (at, scroll) = (p.unrounded_layout().location, p.scroll_offset());
                (x, y) = (x + at.x - scroll.x as f32, y + at.y - scroll.y as f32);
                up = p.containing_block();
            }
            Some([x, y, x + l.size.width, y + l.size.height])
        };
        let around = |all: &mut [f32; 4], r: &[f32; 4]| *all = [all[0].min(r[0]), all[1].min(r[1]), all[2].max(r[2]), all[3].max(r[3])];
        let nothing = [f32::MAX, f32::MAX, f32::MIN, f32::MIN];
        let (mut page, mut ours) = (nothing, nothing);
        let spots: Vec<Option<[f32; 4]>> = self.stand_ins.iter().zip(given).map(|(ids, g)| {
            let mut r = nothing;
            for b in ids.iter().filter_map(|&id| on_page(id)) { around(&mut r, &b); }
            if r[0] > r[2] { return None; }
            around(&mut page, &r);
            around(&mut ours, &[g[0], g[1], g[0] + g[2], g[1] + g[3]]);
            Some(r)
        }).collect();
        let by = (0.5 * (ours[0] + ours[2] - page[0] - page[2]), 0.5 * (ours[1] + ours[3] - page[1] - page[3]));
        Some(spots.iter().zip(given).map(|(r, g)| r.map_or(*g, |r| {
            [0.5 * (r[0] + r[2]) + by.0 - 0.5 * g[2], 0.5 * (r[1] + r[3]) + by.1 - 0.5 * g[3], g[2], g[3]]
        })).collect())
    }

    /// For each letter, its opacity and a 4 x 4 matrix (column-major, CSS pixels, y down) that moves it about its
    /// box's middle, as the CSS at `t` seconds moves it with everything around it. `boxes` is each letter's box, x y w h
    /// on the page, as Motolii lays it out, up and down its font's content area (a space's is not read).
    pub fn at(&mut self, t: f64, boxes: &[[f32; 4]]) -> Vec<[f64; 17]> {
        self.played.to(t);
        let given = self.lines(boxes);
        // The page is made again with the letters' sizes in it once they are known, and when they change. A space that
        // is a flex or grid item has no width in a browser (its white space collapses: css-text-3 §4.1.2), and a box
        // standing for it would have: so the page is also made again when its spaces become items, or stop being.
        for _ in 0..2 {
            let doc = &self.played.doc;
            let no_spaces = self.spaces.iter().any(|&e| doc.get_node(e).and_then(|n| n.primary_styles())
                .is_some_and(|s| s.get_box().display.outside() != DisplayOutside::Inline));
            let (with, without) = &self.made_with;
            if *without == no_spaces && given.len() == with.len() && given.iter().zip(with).all(|(a, b)| (0..4).all(|k| (a[k] - b[k]).abs() <= 1e-3)) { break; }
            let source = std::mem::replace(&mut self.source, Source { css: String::new(), html: String::new(), text: String::new(), nth: 0, by_words: false, size: (0, 0), font: 0.0 });
            *self = source.open((given.clone(), no_spaces));
            self.played.to(t);
        }
        let boxes = self.laid(&given).unwrap_or_else(|| given.clone());
        let doc = &self.played.doc;
        // Each element's box: a letter's as given, any other's around the letters inside it.
        let mut around: HashMap<NodeId, [f32; 4]> = HashMap::new();
        for (i, e) in self.letters.iter().enumerate() {
            let (Some(e), Some(b)) = (e, boxes.get(i)) else { continue };
            let mut node = Some(*e);
            while let Some(id) = node {
                let r = around.entry(id).or_insert([f32::MAX, f32::MAX, f32::MIN, f32::MIN]);
                *r = [r[0].min(b[0]), r[1].min(b[1]), r[2].max(b[0] + b[2]), r[3].max(b[1] + b[3])];
                node = doc.get_node(id).and_then(|n| n.parent);
            }
        }
        self.letters.iter().enumerate().map(|(i, e)| {
            let mut out = [0.0; 17];
            let (mut opacity, mut total) = (1.0, Transform3D::<f64>::identity());
            let mut node = *e;
            while let Some(id) = node {
                let Some(n) = doc.get_node(id) else { break };
                if let (Some(styles), Some(r)) = (n.primary_styles(), around.get(&id)) {
                    if styles.get_box().display.is_none() || styles.get_inherited_box().visibility != style::computed_values::visibility::T::Visible {
                        opacity = 0.0;
                    } else {
                        opacity *= styles.get_effects().opacity as f64;
                    }
                    // A plain inline box is not a transformable element (drafts.csswg.org/css-transforms-1/
                    // #transformable-element): letters left inline, with no display set, do not move in a browser either.
                    if !styles.get_box().display.is_inline_flow() { total = total.then(&placed(&styles, r)); }
                }
                node = n.parent;
            }
            // From the middle of the box as given, by way of the box as the page lays it.
            let middle = |b: Option<&[f32; 4]>| b.map_or((0.0, 0.0), |b| ((b[0] + 0.5 * b[2]) as f64, (b[1] + 0.5 * b[3]) as f64));
            let (m, from) = (middle(boxes.get(i)), middle(given.get(i)));
            let about = Transform3D::translation(m.0, m.1, 0.0).then(&total).then(&Transform3D::translation(-from.0, -from.1, 0.0));
            out[0] = opacity;
            out[1..].copy_from_slice(&about.to_array());
            out
        }).collect()
    }
}

fn lp(px: f32) -> LengthPercentage { LengthPercentage::new_length(Length::new(px)) }

/// The element's current transformation matrix on the page, as CSS Transforms 2 §6 composes it: transform-origin,
/// translate, rotate, scale, transform, back by the origin (drafts.csswg.org/css-transforms-2/#ctm; Blitz's own
/// resolve_2d_transform does the same in 2D). `r` is its box, x0 y0 x1 y1 on the page.
pub(crate) fn placed(styles: &ComputedValues, r: &[f32; 4]) -> Transform3D<f64> {
    let b = styles.get_box();
    if matches!(b.translate, Translate::None) && matches!(b.rotate, Rotate::None) && matches!(b.scale, Scale::None)
        && b.transform.0.is_empty() { return Transform3D::identity(); }
    let (w, h) = (r[2] - r[0], r[3] - r[1]);
    let o = &b.transform_origin;
    let (ox, oy, oz) = (r[0] + o.horizontal.resolve(Length::new(w)).px(), r[1] + o.vertical.resolve(Length::new(h)).px(), o.depth.px());
    let mut ops = vec![TransformOperation::Translate3D(lp(ox), lp(oy), Length::new(oz))];
    if let Translate::Translate(x, y, z) = &b.translate { ops.push(TransformOperation::Translate3D(x.clone(), y.clone(), *z)); }
    match &b.rotate {
        Rotate::None => {}
        Rotate::Rotate(a) => ops.push(TransformOperation::Rotate(*a)),
        Rotate::Rotate3D(x, y, z, a) => ops.push(TransformOperation::Rotate3D(*x, *y, *z, *a)),
    }
    if let Scale::Scale(x, y, z) = &b.scale { ops.push(TransformOperation::Scale3D(*x, *y, *z)); }
    let size = Rect::new(Point2D::new(Length::new(0.), Length::new(0.)), Size2D::new(Length::new(w), Length::new(h)));
    ops.extend(resolved(&b.transform, &size));
    ops.push(TransformOperation::Translate3D(lp(-ox), lp(-oy), Length::new(-oz)));
    GenericTransform(ops.into()).to_transform_3d_matrix_f64(Some(&size)).map(|(m, _)| m).unwrap_or(Transform3D::identity())
}

/// A transform list with each InterpolateMatrix (keyframes that list different functions) resolved as Stylo's own TODO
/// says (values/generics/transform.rs, to_3d_matrix): each side made a matrix by the box, the two interpolated by Stylo's
/// Matrix3D::animate (decomposition, values/animated/transform.rs).
fn resolved(list: &Transform, size: &Rect<Length>) -> Vec<TransformOperation> {
    let matrix = |l: &Transform| {
        let m = GenericTransform(resolved(l, size).into()).to_transform_3d_matrix_f64(Some(size)).map(|(m, _)| m).unwrap_or(Transform3D::identity());
        Matrix3D::from(Transform3D::from_array(m.to_array().map(|v| v as f32)))
    };
    list.0.iter().map(|op| match op {
        TransformOperation::InterpolateMatrix { from_list, to_list, progress } => {
            let (a, b) = (matrix(from_list), matrix(to_list));
            TransformOperation::Matrix3D(a.animate(&b, Procedure::Interpolate { progress: progress.0 as f64 }).unwrap_or(a))
        }
        TransformOperation::AccumulateMatrix { from_list, to_list, count } => {
            let (a, b) = (matrix(from_list), matrix(to_list));
            TransformOperation::Matrix3D(a.animate(&b, Procedure::Accumulate { count: (*count).max(0) as u64 }).unwrap_or(b))
        }
        other => other.clone(),
    }).collect()
}

// The C side (css.h). A panic inside Blitz or Stylo is caught here and reported via the host error sink.

pub type CssErrorFn = extern "C" fn(*const c_char, *const c_char);
static ERROR_REPORTER: std::sync::atomic::AtomicPtr<()> =
    std::sync::atomic::AtomicPtr::new(std::ptr::null_mut());

#[unsafe(no_mangle)]
pub extern "C" fn motolii_css_set_error_reporter(cb: Option<CssErrorFn>) {
    let p = cb.map_or(std::ptr::null_mut(), |f| f as *mut ());
    ERROR_REPORTER.store(p, std::sync::atomic::Ordering::Release);
}

pub(crate) fn catch_stylo<T, F: FnOnce() -> T>(where_: &str, f: F) -> Option<T> {
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(f)) {
        Ok(v) => Some(v),
        Err(payload) => {
            let detail = if let Some(s) = payload.downcast_ref::<&str>() {
                *s
            } else if let Some(s) = payload.downcast_ref::<String>() {
                s.as_str()
            } else {
                "unknown panic"
            };
            let msg = format!("{where_} panicked: {detail}");
            let ptr = ERROR_REPORTER.load(std::sync::atomic::Ordering::Acquire);
            if !ptr.is_null() {
                let cb: CssErrorFn = unsafe { std::mem::transmute(ptr) };
                if let (Ok(rt), Ok(cm)) = (std::ffi::CString::new("stylo"), std::ffi::CString::new(msg.as_str())) {
                    cb(rt.as_ptr(), cm.as_ptr());
                    return None;
                }
            }
            eprintln!("[motolii:stylo] {msg}");
            None
        }
    }
}

unsafe fn text<'a>(p: *const c_char) -> &'a str {
    if p.is_null() { "" } else { unsafe { CStr::from_ptr(p) }.to_str().unwrap_or("") }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_css_new(css: *const c_char, html: *const c_char, words: *const c_char, nth: i32,
                                         by_words: i32, width: u32, height: u32, font: f32) -> *mut Page {
    let (css, html, words) = unsafe { (text(css), text(html), text(words)) };
    catch_stylo("motolii_css_new", || Page::new(css, html, words, nth.max(0) as usize, by_words != 0, (width, height), font))
        .map_or(std::ptr::null_mut(), |p| Box::into_raw(Box::new(p)))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_css_letters(page: *const Page) -> i32 {
    let Some(p) = (unsafe { page.as_ref() }) else { return 0 };
    catch_stylo("motolii_css_letters", || p.letters() as i32).unwrap_or(0)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_css_at(page: *mut Page, t: f64, boxes: *const f32, n: i32, out: *mut f64) -> i32 {
    let Some(p) = (unsafe { page.as_mut() }) else { return 0 };
    if n <= 0 || boxes.is_null() || out.is_null() { return 0; }
    let n = n as usize;
    let (Some(in_len), Some(out_len)) = (n.checked_mul(4), n.checked_mul(17)) else { return 0 };
    let boxes: Vec<[f32; 4]> = unsafe { std::slice::from_raw_parts(boxes, in_len) }.chunks(4).map(|c| [c[0], c[1], c[2], c[3]]).collect();
    let Some(all) = catch_stylo("motolii_css_at", || p.at(t, &boxes)) else { return 0 };
    let out = unsafe { std::slice::from_raw_parts_mut(out, out_len) };
    for (i, one) in all.iter().take(n).enumerate() { out[i * 17..i * 17 + 17].copy_from_slice(one); }
    all.len().min(n) as i32
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_css_free(page: *mut Page) {
    if !page.is_null() {
        let _ = catch_stylo("motolii_css_free", || {
            drop(unsafe { Box::from_raw(page) });
        });
    }
}

// ── Group Flexbox / Grid Layout (Blitz + Stylo + Taffy) ──────────────────────

/// Computes an element's unrounded page-space bounding box [x0, y0, x1, y1] from Taffy.
fn node_page_box(doc: &HtmlDocument, id: NodeId) -> Option<[f32; 4]> {
    let n = doc.get_node(id)?;
    let l = n.unrounded_layout();
    let (mut x, mut y) = (l.location.x, l.location.y);
    let mut up = n.containing_block();
    while let Some(p) = up.and_then(|pid| doc.get_node(pid)) {
        let (at, scroll) = (p.unrounded_layout().location, p.scroll_offset());
        (x, y) = (x + at.x - scroll.x as f32, y + at.y - scroll.y as f32);
        up = p.containing_block();
    }
    Some([x, y, x + l.size.width, y + l.size.height])
}

fn sanitize_css_id(raw: &str) -> String {
    let mut out = String::new();
    for ch in raw.chars() {
        if ch.is_ascii_alphanumeric() || ch == '_' || ch == '-' {
            out.push(ch);
        } else if ch.is_whitespace() && !out.ends_with('-') && !out.is_empty() {
            out.push('-');
        }
    }
    if out.chars().next().is_some_and(|c| c.is_ascii_alphabetic() || c == '_') {
        out
    } else {
        String::new()
    }
}

/// One CSS Flexbox/Grid layout page driving the direct children of a Motolii group.
pub struct GroupLayout {
    css: String,
    html: String,
    size: (u32, u32),
    played: Option<Played>,
    group_node: Option<NodeId>,
    items: Vec<Option<NodeId>>,
    made_sizes: Vec<[f32; 2]>,
    made_names: Vec<String>,
}

impl GroupLayout {
    pub fn new(css: &str, html: &str, size: (u32, u32)) -> GroupLayout {
        GroupLayout {
            css: css.into(),
            html: html.into(),
            size,
            played: None,
            group_node: None,
            items: Vec::new(),
            made_sizes: Vec::new(),
            made_names: Vec::new(),
        }
    }

    fn rebuild(&mut self, sizes: &[[f32; 2]], names: &[String]) {
        let n = sizes.len();
        let whole = |v: f32| (v.max(0.0) * FINE).round() / FINE;
        let mut base_css = String::from(
            "html, body { margin: 0; padding: 0; width: 100%; height: 100%; }\n\
             [data-motolii-group] { position: relative; box-sizing: border-box;\n\
               width: max-content; height: max-content; }\n\
             [data-motolii-item] { box-sizing: border-box; }\n",
        );
        let mut items_html = String::new();
        for (i, sz) in sizes.iter().enumerate() {
            let w = whole(sz[0]);
            let h = whole(sz[1]);
            base_css.push_str(&format!(
                "[data-motolii-item=\"{i}\"] {{ width: {w}px; height: {h}px; }}\n"
            ));
            let name = names.get(i).map(|s| s.as_str()).unwrap_or("");
            let id = sanitize_css_id(name);
            let id_attr = if id.is_empty() { String::new() } else { format!(" id=\"{id}\"") };
            items_html.push_str(&format!(
                "<div class=\"item\" data-motolii-item=\"{i}\" data-index=\"{i}\" data-name=\"{}\"{id_attr} style=\"--item-index: {i}; --item-total: {n};\"></div>",
                escape(name)
            ));
        }

        let body = if self.html.contains("data-motolii-group") {
            let at = self.html.find("data-motolii-group").unwrap();
            let open = at + self.html[at..].find('>').map_or(self.html.len() - at, |p| p + 1);
            format!("{}{items_html}{}", &self.html[..open], &self.html[open..])
        } else {
            format!(
                "{}<div class=\"group\" data-motolii-group style=\"--item-total: {n};\">{items_html}</div>",
                self.html
            )
        };

        let page = format!(
            "<!doctype html><html><head><meta charset=\"utf-8\"><style>{base_css}</style><style>{}</style></head><body>{body}</body></html>",
            self.css
        );
        let played = Played::new(page, self.size);
        let doc = &played.doc;
        let group_node = doc
            .query_selector_all("[data-motolii-group]")
            .ok()
            .and_then(|v| v.first().copied());
        let items = (0..n)
            .map(|i| {
                doc.query_selector_all(&format!("[data-motolii-item=\"{i}\"]"))
                    .ok()
                    .and_then(|v| v.first().copied())
            })
            .collect();
        self.played = Some(played);
        self.group_node = group_node;
        self.items = items;
        self.made_sizes = sizes.to_vec();
        self.made_names = names.to_vec();
    }

    pub fn at(&mut self, t: f64, sizes: &[[f32; 2]], names: &[String]) -> Vec<[f64; 19]> {
        let same_sizes = self.made_sizes.len() == sizes.len()
            && self.made_sizes.iter().zip(sizes).all(|(a, b)| {
                (a[0] - b[0]).abs() <= 1e-2 && (a[1] - b[1]).abs() <= 1e-2
            });
        let same_names = self.made_names == names;
        if self.played.is_none() || !same_sizes || !same_names {
            self.rebuild(sizes, names);
        }
        let Some(played) = self.played.as_mut() else {
            return Vec::new();
        };
        played.to(t);
        let doc = &played.doc;

        // Gather each item's Taffy-computed box and the union bounds.
        let mut item_boxes: Vec<Option<[f32; 4]>> = Vec::with_capacity(self.items.len());
        let mut union = [f32::MAX, f32::MAX, f32::MIN, f32::MIN];
        for id in &self.items {
            let b = id.and_then(|nid| node_page_box(doc, nid));
            if let Some(r) = b {
                union = [union[0].min(r[0]), union[1].min(r[1]), union[2].max(r[2]), union[3].max(r[3])];
            }
            item_boxes.push(b);
        }

        // Center the laid-out group on its container box (or children union if collapsed).
        let gbox = self
            .group_node
            .and_then(|gid| node_page_box(doc, gid))
            .filter(|r| (r[2] - r[0]) > 0.5 && (r[3] - r[1]) > 0.5)
            .unwrap_or_else(|| if union[0] <= union[2] { union } else { [0.0, 0.0, 0.0, 0.0] });
        let (gcx, gcy) = (0.5 * (gbox[0] + gbox[2]) as f64, 0.5 * (gbox[1] + gbox[3]) as f64);

        self.items
            .iter()
            .enumerate()
            .map(|(i, id)| {
                let mut out = [0.0f64; 19];
                out[0] = 1.0; // opacity
                out[1] = 1.0; // scale_x
                out[2] = 1.0; // scale_y
                out[3..].copy_from_slice(&Transform3D::<f64>::identity().to_array());

                let (Some(item_id), Some(r)) = (*id, item_boxes[i]) else {
                    return out;
                };
                let lw = (r[2] - r[0]).max(0.0);
                let lh = (r[3] - r[1]).max(0.0);
                let nat_w = sizes[i][0];
                let nat_h = sizes[i][1];
                let sx = if nat_w > 1e-2 && (lw - nat_w).abs() > 0.25 {
                    (lw / nat_w) as f64
                } else {
                    1.0
                };
                let sy = if nat_h > 1e-2 && (lh - nat_h).abs() > 0.25 {
                    (lh / nat_h) as f64
                } else {
                    1.0
                };

                let (mut opacity, mut total) = (1.0, Transform3D::<f64>::identity());
                let mut cur = Some(item_id);
                while let Some(nid) = cur {
                    let Some(n) = doc.get_node(nid) else { break };
                    if let (Some(styles), Some(nb)) = (n.primary_styles(), node_page_box(doc, nid)) {
                        if styles.get_box().display.is_none() || styles.get_inherited_box().visibility != style::computed_values::visibility::T::Visible {
                            opacity = 0.0;
                        } else {
                            opacity *= styles.get_effects().opacity as f64;
                        }
                        if !styles.get_box().display.is_inline_flow() {
                            total = total.then(&placed(&styles, &nb));
                        }
                    }
                    if Some(nid) == self.group_node {
                        break;
                    }
                    cur = n.parent;
                }

                let icx = 0.5 * (r[0] + r[2]) as f64;
                let icy = 0.5 * (r[1] + r[3]) as f64;
                let about = Transform3D::translation(icx, icy, 0.0)
                    .then(&total)
                    .then(&Transform3D::translation(-gcx, -gcy, 0.0));
                out[0] = opacity;
                out[1] = sx;
                out[2] = sy;
                out[3..].copy_from_slice(&about.to_array());
                out
            })
            .collect()
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_css_group_new(
    css: *const c_char,
    html: *const c_char,
    width: u32,
    height: u32,
) -> *mut GroupLayout {
    let (css, html) = unsafe { (text(css), text(html)) };
    catch_stylo("motolii_css_group_new", || GroupLayout::new(css, html, (width, height)))
        .map_or(std::ptr::null_mut(), |g| Box::into_raw(Box::new(g)))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_css_group_at(
    group: *mut GroupLayout,
    t: f64,
    sizes: *const f32,
    names: *const *const c_char,
    n: i32,
    out: *mut f64,
) -> i32 {
    let Some(g) = (unsafe { group.as_mut() }) else { return 0 };
    let n = n.max(0) as usize;
    if n == 0 || sizes.is_null() || out.is_null() {
        return 0;
    }
    let (Some(in_len), Some(out_len)) = (n.checked_mul(2), n.checked_mul(19)) else {
        return 0;
    };
    let sizes: Vec<[f32; 2]> = unsafe { std::slice::from_raw_parts(sizes, in_len) }
        .chunks(2)
        .map(|c| [c[0], c[1]])
        .collect();
    let names: Vec<String> = if names.is_null() {
        vec![String::new(); n]
    } else {
        unsafe { std::slice::from_raw_parts(names, n) }
            .iter()
            .map(|&p| unsafe { text(p) }.to_string())
            .collect()
    };
    let Some(all) = catch_stylo("motolii_css_group_at", || g.at(t, &sizes, &names))
    else {
        return 0;
    };
    let out = unsafe { std::slice::from_raw_parts_mut(out, out_len) };
    for (i, one) in all.iter().take(n).enumerate() {
        out[i * 19..i * 19 + 19].copy_from_slice(one);
    }
    all.len().min(n) as i32
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_css_group_free(group: *mut GroupLayout) {
    if !group.is_null() {
        drop(unsafe { Box::from_raw(group) });
    }
}

// Where a pen's CSS lays the letters out, against Chrome 2026-11-11 (headless, a page 1280 x 633): the size Chrome gave
// each letter of a 64 px Helvetica (a space 17.78 px), and each letter's middle as Chrome laid it out, from the middle
// of all of them. The letters are given in one row, as Motolii lays a text. How to run them: docs/TESTING.md.
#[cfg(test)]
mod tests {
    use super::Page;

    fn laid(css: &str, text: &str, widths: &[f32], chrome: &[(f64, f64)]) {
        let css = format!("[data-splitting] {{ font: 700 64px Helvetica, Arial, sans-serif; }} {css}");
        let (mut x, mut k) = (100.0, 0);
        let boxes: Vec<[f32; 4]> = text.chars().map(|c| {
            let w = if c == ' ' { 17.78125 } else { k += 1; widths[k - 1] };
            x += w; [x - w, 300.0, w, 74.0]
        }).collect();
        let out = Page::new(&css, "", text, 0, false, (1280, 633), 64.0).at(0.0, &boxes);
        let ours: Vec<(f64, f64)> = text.chars().enumerate().filter(|(_, c)| *c != ' ')
            .map(|(i, _)| ((boxes[i][0] + 0.5 * boxes[i][2]) as f64 + out[i][13], 337.0 + out[i][14])).collect();
        let mid = |k: usize| { let v: Vec<f64> = ours.iter().map(|p| if k == 0 { p.0 } else { p.1 }).collect();
            0.5 * (v.iter().cloned().fold(f64::MAX, f64::min) + v.iter().cloned().fold(f64::MIN, f64::max)) };
        for (i, (p, q)) in ours.iter().zip(chrome).enumerate() {
            let (dx, dy) = (p.0 - mid(0) - q.0, p.1 - mid(1) - q.1);
            assert!(dx.abs() < 0.5 && dy.abs() < 0.5, "letter {i} of '{text}' is {dx:.2} {dy:.2} px from where Chrome lays it");
        }
    }

    #[test]
    fn flex_spreads_the_letters_of_a_word_as_chrome_does() {
        laid("[data-splitting] .word { display: flex; justify-content: space-between; width: 800px; }", "FLEXBOX",
             &[39.0938, 39.0938, 42.6875, 42.6875, 46.2188, 49.7812, 42.6875],
             &[(-379.555, 0.0), (-257.508, 0.0), (-133.648, 0.0), (-8.008, 0.0), (119.398, 0.0), (250.367, 0.0), (379.555, 0.0)]);
    }

    #[test]
    fn grid_lays_the_letters_in_rows_as_chrome_does() {
        laid("[data-splitting] .word { display: grid; grid-template-columns: repeat(2, 120px); gap: 30px 10px; }", "GRIDWORK",
             &[49.7812, 46.2188, 17.7812, 46.2188, 60.4062, 49.7812, 46.2188, 46.2188],
             &[(-57.0, -156.0), (71.219, -156.0), (-73.0, -52.0), (71.219, -52.0), (-51.688, 52.0), (73.0, 52.0), (-58.781, 156.0), (71.219, 156.0)]);
    }

    #[test]
    fn flex_wraps_words_with_no_width_for_the_spaces_as_chrome_does() {
        laid("[data-splitting] { display: flex; flex-wrap: wrap; justify-content: center; gap: 10px 40px; width: 600px; }",
             "the quick brown fox jumps over",
             &[21.3125, 39.0938, 35.5938, 39.0938, 39.0938, 17.7812, 35.5938, 35.5938, 39.0938, 24.9062, 39.0938, 49.7812, 39.0938,
               21.3125, 39.0938, 35.5938, 17.7812, 39.0938, 56.9062, 39.0938, 35.5938, 39.0938, 35.5938, 35.5938, 24.9062],
             &[(-179.141, -84.0), (-148.938, -84.0), (-111.594, -84.0), (5.75, -84.0), (44.844, -84.0), (73.281, -84.0),
               (99.969, -84.0), (135.562, -84.0), (-182.656, 0.0), (-150.656, 0.0), (-118.656, 0.0), (-74.219, 0.0),
               (-29.781, 0.0), (80.422, 0.0), (110.625, 0.0), (147.969, 0.0), (-191.156, 84.0), (-162.719, 84.0),
               (-114.719, 84.0), (-66.719, 84.0), (-29.375, 84.0), (87.969, 84.0), (125.312, 84.0), (160.906, 84.0), (191.156, 84.0)]);
    }

    #[test]
    fn group_flexbox_reflows_when_child_resizes_and_bento_grid_stretches_cells() {
        use super::GroupLayout;

        // 1. Flexbox row with 3 children: 100px, 100px, 100px + 20px gap -> total 340px centered at 0.
        let mut flex = GroupLayout::new(
            ".group { display: flex; flex-direction: row; align-items: center; gap: 20px; }",
            "",
            (1920, 1080),
        );
        let names: Vec<String> = vec!["A".into(), "B".into(), "C".into()];
        let row1 = flex.at(0.0, &[[100.0, 80.0], [100.0, 80.0], [100.0, 80.0]], &names);
        assert!((row1[0][15] - (-120.0)).abs() < 0.5, "A x={}", row1[0][15]);
        assert!((row1[1][15] - 0.0).abs() < 0.5, "B x={}", row1[1][15]);
        assert!((row1[2][15] - 120.0).abs() < 0.5, "C x={}", row1[2][15]);
        assert!((row1[0][1] - 1.0).abs() < 1e-3);

        // Live reflow: grow A to 300px -> total 540px, centers at -120, +100, +220.
        let row2 = flex.at(0.0, &[[300.0, 80.0], [100.0, 80.0], [100.0, 80.0]], &names);
        assert!((row2[0][15] - (-120.0)).abs() < 0.5, "A2 x={}", row2[0][15]);
        assert!((row2[1][15] - 100.0).abs() < 0.5, "B2 x={}", row2[1][15]);
        assert!((row2[2][15] - 220.0).abs() < 0.5, "C2 x={}", row2[2][15]);

        // 2. CSS Bento Grid: 1000x500, 2 cols (600px + 1fr), 2 rows, gap 20px, item 1 spans 2 rows.
        let mut grid = GroupLayout::new(
            ".group { display: grid; width: 1000px; height: 500px; grid-template-columns: 600px 1fr; grid-template-rows: 1fr 1fr; gap: 20px; } \
             .item { width: auto; height: auto; } \
             .item:nth-child(1) { grid-row: span 2; }",
            "",
            (1920, 1080),
        );
        let g = grid.at(0.0, &[[100.0, 100.0], [100.0, 100.0], [100.0, 100.0]], &names);
        // Hero cell: 600x500 -> scale_x = 6.0, scale_y = 5.0, center x = 300 - 500 = -200, y = 0.
        assert!((g[0][1] - 6.0).abs() < 0.05, "hero sx={}", g[0][1]);
        assert!((g[0][2] - 5.0).abs() < 0.05, "hero sy={}", g[0][2]);
        assert!((g[0][15] - (-200.0)).abs() < 0.5, "hero x={}", g[0][15]);
        assert!((g[0][16] - 0.0).abs() < 0.5, "hero y={}", g[0][16]);
        // Top-right cell: 380x240 -> scale_x = 3.8, scale_y = 2.4, center x = 810 - 500 = +310, y = 120 - 250 = -130.
        assert!((g[1][1] - 3.8).abs() < 0.05, "tr sx={}", g[1][1]);
        assert!((g[1][2] - 2.4).abs() < 0.05, "tr sy={}", g[1][2]);
        // 3. Auto-fit backdrop plate (`position: absolute; inset: 0`) tracks padded flex container.
        let mut badge = GroupLayout::new(
            ".group { display: flex; flex-direction: row; align-items: center; gap: 16px; padding: 20px 32px; } \
             .item:first-child { position: absolute; inset: 0; width: auto; height: auto; }",
            "",
            (1920, 1080),
        );
        let b1 = badge.at(0.0, &[[100.0, 100.0], [120.0, 40.0], [80.0, 40.0]], &names);
        // Content = 120 + 16 + 80 = 216, padded = 216 + 64 = 280 x (40 + 40 = 80).
        assert!((b1[0][1] - 2.8).abs() < 0.05, "plate sx={}", b1[0][1]);
        assert!((b1[0][2] - 0.8).abs() < 0.05, "plate sy={}", b1[0][2]);
        assert!((b1[0][15] - 0.0).abs() < 0.5, "plate x={}", b1[0][15]);
        let b2 = badge.at(0.0, &[[100.0, 100.0], [320.0, 40.0], [80.0, 40.0]], &names);
        // Content grows +200 -> padded width = 480 -> plate sx = 4.8.
        assert!((b2[0][1] - 4.8).abs() < 0.05, "plate2 sx={}", b2[0][1]);
    }

    #[test]
    fn markup_merges_single_quoted_class_and_existing_style_and_nested_tags() {
        let html = "<div class='hero' style='color: red' data-splitting><div>nested</div></div><p>after</p>";
        let out = super::markup(html, "hi", 0, 24.0, &[], false, false);
        assert!(out.contains("class=\"hero words chars splitting\""), "{out}");
        assert!(out.contains("style=\"color: red; --word-total: 1; --char-total: 2; font-size: 24px;\""), "{out}");
        assert_eq!(out.matches("style=").count(), 4); // outer + 1 word + 2 chars, never duplicated on outer
        assert!(out.ends_with("</div><p>after</p>"), "{out}");
    }

    #[test]
    fn reverse_scrub_at_large_time_is_instant_and_matches_exact_animation_phase() {
        let css = "
            @keyframes slide { from { transform: translateX(0px); opacity: 0; } to { transform: translateX(100px); opacity: 1; } }
            [data-splitting] .char { display: inline-block; animation: slide 2s linear 0.25s infinite alternate; }
        ";
        let boxes = vec![[10.0, 20.0, 30.0, 40.0]];
        let mut page = Page::new(css, "", "A", 0, false, (640, 360), 32.0);

        let start = std::time::Instant::now();
        // Forward jump to 3600.0s, then backward scrub to 3599.5s, then forward step to 3599.75s.
        let at_3600 = page.at(3600.0, &boxes);
        let at_3599_5 = page.at(3599.5, &boxes);
        let at_3599_75 = page.at(3599.75, &boxes);
        let elapsed = start.elapsed();
        assert!(elapsed.as_millis() < 500, "reverse scrub at t=3600s took too long: {elapsed:?}");

        // Period is 2 * 2s = 4s with delay 0.25s:
        // t = 3600.0  -> elapsed = 3599.75 -> mod 4 = 3.75 -> Reverse iteration at 1.75/2.0 = 0.875 -> progress = 0.125 -> x = 12.5, opacity = 0.125
        assert!((at_3600[0][0] - 0.125).abs() < 1e-2, "opacity@3600={}", at_3600[0][0]);
        assert!((at_3600[0][13] - 12.5).abs() < 0.2, "tx@3600={}", at_3600[0][13]);

        // t = 3599.5  -> elapsed = 3599.25 -> mod 4 = 3.25 -> Reverse iteration at 1.25/2.0 = 0.625 -> progress = 0.375 -> x = 37.5, opacity = 0.375
        assert!((at_3599_5[0][0] - 0.375).abs() < 1e-2, "opacity@3599.5={}", at_3599_5[0][0]);
        assert!((at_3599_5[0][13] - 37.5).abs() < 0.2, "tx@3599.5={}", at_3599_5[0][13]);

        // t = 3599.75 -> small forward step (+0.25s from 3599.5) -> mod 4 = 3.5 -> Reverse at 0.75 -> progress = 0.25 -> x = 25.0
        assert!((at_3599_75[0][0] - 0.25).abs() < 1e-2, "opacity@3599.75={}", at_3599_75[0][0]);
        assert!((at_3599_75[0][13] - 25.0).abs() < 0.2, "tx@3599.75={}", at_3599_75[0][13]);
    }

    #[test]
    fn finite_animation_jump_matches_step_by_step_reference() {
        let css = "
            @keyframes fade { from { opacity: 0; transform: translateY(0px); } to { opacity: 1; transform: translateY(80px); } }
            [data-splitting] .char { display: inline-block; animation: fade 1s linear 0.5s 2 alternate forwards; }
        ";
        let boxes = vec![[10.0, 20.0, 30.0, 40.0]];

        // Step-by-step reference at 0.25s increments (always <= 0.5s so uses in-place stepping).
        let mut stepped = Page::new(css, "", "B", 0, false, (640, 360), 32.0);
        let mut ref_vals = Vec::new();
        for k in 0..=16 {
            let t = k as f64 * 0.25;
            let v = stepped.at(t, &boxes)[0];
            ref_vals.push((t, v[0], v[14]));
        }

        // Jump backwards from t=3600s to each sample time and verify exact match.
        let mut jumped = Page::new(css, "", "B", 0, false, (640, 360), 32.0);
        let _ = jumped.at(3600.0, &boxes);
        for &(t, ref_op, ref_ty) in ref_vals.iter().rev() {
            let v = jumped.at(t, &boxes)[0];
            assert!(
                (v[0] - ref_op).abs() < 1e-2 && (v[14] - ref_ty).abs() < 0.2,
                "mismatch at t={t}: got ({}, {}), expected ({ref_op}, {ref_ty})",
                v[0], v[14]
            );
        }
    }
}
