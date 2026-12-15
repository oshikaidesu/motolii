//! Typography engine for text layers (text.h):
//! - Horizontal typesetting via Blitz + Stylo + Parley (HarfRust + ICU4X) with
//!   OpenType features (`font-feature-settings`), auto-detected script locale,
//!   Unicode line-breaking (`line-break`), and hanging punctuation.
//! - Vertical-rl typesetting via HarfRust (`Direction::TopToBottom` with OpenType
//!   `vert`/`vrt2`, `vpal`/`vhal`, and `vmtx`/`vorg`), UAX #50 `VerticalOrientation`,
//!   and ICU4X `LineSegmenter` kinsoku & hanging punctuation.
//! - Font metadata (variable axes `fvar`, OpenType `GSUB`/`GPOS` tags + UI names)
//!   read directly via `skrifa`, and Unicode script/class detection via `icu_properties`.

use std::borrow::Cow;
use std::cell::RefCell;
use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::ffi::{CStr, c_char};
use std::str::FromStr;
use std::sync::{Arc, Mutex, OnceLock};
use std::time::SystemTime;

use blitz_dom::DocumentConfig;
use blitz_html::HtmlDocument;
use blitz_traits::shell::{ColorScheme, Viewport};
use harfrust::{
    Direction, Feature, Language, ShapeOptions, ShaperData, ShaperInstance, Tag as HbTag,
    UnicodeBuffer, Variation,
};
use icu_properties::props::{
    ExtendedPictographic, GeneralCategory, GeneralCategoryGroup, Script, VerticalOrientation,
};
use icu_properties::{
    CodePointMapData, CodePointMapDataBorrowed, CodePointSetData, CodePointSetDataBorrowed,
    PropertyNamesLong, PropertyParser, PropertyParserBorrowed,
};
use icu_segmenter::LineSegmenter;
use icu_segmenter::options::{LineBreakOptions, LineBreakStrictness, LineBreakWordOption};
use parley::fontique::{Blob, Collection, CollectionOptions, FontInfoOverride, SourceCache};
use parley::{
    AlignmentOptions, BaseDirection, FontContext, Layout, LayoutContext, PositionedLayoutItem,
    TextStyle,
};
use regex::{Regex, RegexBuilder};
use skrifa::instance::{LocationRef, Size};
use skrifa::outline::{DrawSettings, OutlinePen};
use skrifa::raw::TableProvider;
use skrifa::raw::tables::layout::FeatureParams;
use skrifa::raw::types::{F2Dot14, GlyphId};
use skrifa::{FontRef, MetadataProvider, Tag};

use crate::text_flow::{
    RubySpan, TabStop, band_intervals, build_shape_polygons, emphasis_char, extract_inline_ruby,
    insert_hyphen_opportunities, is_active_shape, parse_tab_stops, resolve_line_tabs,
};
use crate::text_glyphs::{
    ColorLayer, SvgGlyph, extract_color_glyph, font_alternates, font_color_meta, font_glyphs,
};
use crate::text_transform::{
    GlyphTransform, apply_glyph_transform, is_non_blitz_decl, resolve_transforms,
};

#[cfg(test)]
#[path = "text_tests.rs"]
mod tests;
#[path = "text_ffi.rs"]
mod text_ffi;
#[path = "text_horizontal.rs"]
mod text_horizontal;
#[path = "text_style.rs"]
mod text_style;
#[path = "text_vertical.rs"]
mod text_vertical;

pub use text_ffi::*;
use text_horizontal::*;
pub(crate) use text_style::RangeStyle;
pub use text_style::detect_text_classes;
use text_style::*;
use text_vertical::*;

pub struct Text {
    verbs: Vec<u8>,
    points: Vec<f32>,
    lines: Vec<[f32; 5]>,
    pub(crate) letters: Vec<[f32; 5]>,
    pub(crate) letter_ys: Vec<[f32; 4]>,
    pub(crate) colors: Vec<[f32; 8]>,
    color_layers: Vec<ColorLayer>,
    svg_glyphs: Vec<SvgGlyph>,
    /// The layer's font's ascent above the baseline and descent below it, at the size.
    font: [f32; 2],
    /// Text with inline ruby markup (`漢字《かんじ》`) stripped to match `letters` / `letter_ys`.
    clean_words: String,
    /// Effective font size in px after `auto_fit` shrinking (equals requested `size` otherwise).
    effective_size: f32,
}

/// Optional extended layout controls shared across horizontal and vertical paths.
#[derive(Clone, Copy, Default)]
pub struct TextExtras<'a> {
    pub hyphens: bool,
    pub palette: u16,
    pub tab_stops: &'a str,
    pub box_shape: &'a str,
    pub avoid_shape: &'a str,
    pub avoid_pad: f32,
    pub auto_fit: bool,
    pub locale: &'a str,
}

#[repr(C)]
pub struct MotoliiTextExtras {
    pub hyphens: i32,
    pub palette: i32,
    pub tab_stops: *const c_char,
    pub box_shape: *const c_char,
    pub avoid_shape: *const c_char,
    pub avoid_pad: f32,
    pub auto_fit: i32,
    pub locale: *const c_char,
}

/// The div's own color, which no range is expected to set: letters drawn in it take the layer's fill.
const UNSET: &str = "rgb(1 2 3 / 0.0039)";

type FontKey = (String, Option<SystemTime>, u64);

const FONT_BYTES_MAX_ENTRIES: usize = 32;
const FONT_BYTES_MAX_TOTAL: usize = 64 * 1024 * 1024;
const FONT_CTX_MAX_ENTRIES: usize = 16;

struct FontByteEntry {
    mtime: Option<SystemTime>,
    len: u64,
    bytes: Arc<Vec<u8>>,
    last_used: u64,
}

struct FontByteCache {
    entries: HashMap<String, FontByteEntry>,
    total_bytes: usize,
    tick: u64,
}

/// Process-wide bounded LRU font byte cache keyed by path + (mtime, size) so large CJK fonts
/// are not re-read from disk and fallback scans cannot leak unbounded memory.
fn load_font_with_key(path: &str) -> Option<(FontKey, Arc<Vec<u8>>)> {
    if path.is_empty() {
        return None;
    }
    static CACHE: OnceLock<Mutex<FontByteCache>> = OnceLock::new();
    let meta = std::fs::metadata(path).ok()?;
    let mtime = meta.modified().ok();
    let len = meta.len();
    let cache = CACHE.get_or_init(|| {
        Mutex::new(FontByteCache {
            entries: HashMap::new(),
            total_bytes: 0,
            tick: 0,
        })
    });
    if let Ok(mut guard) = cache.lock() {
        let next_tick = guard.tick.wrapping_add(1);
        if let Some(entry) = guard.entries.get_mut(path)
            && entry.mtime == mtime
            && entry.len == len
        {
            entry.last_used = next_tick;
            let bytes = Arc::clone(&entry.bytes);
            guard.tick = next_tick;
            return Some(((path.to_owned(), mtime, len), bytes));
        }
    }
    let bytes = Arc::new(std::fs::read(path).ok()?);
    let byte_len = bytes.len();
    if let Ok(mut guard) = cache.lock() {
        if let Some(old) = guard.entries.remove(path) {
            guard.total_bytes = guard.total_bytes.saturating_sub(old.bytes.len());
        }
        if byte_len <= FONT_BYTES_MAX_TOTAL {
            while guard.entries.len() >= FONT_BYTES_MAX_ENTRIES
                || guard.total_bytes + byte_len > FONT_BYTES_MAX_TOTAL
            {
                let Some(evict_key) = guard
                    .entries
                    .iter()
                    .min_by_key(|(_, e)| e.last_used)
                    .map(|(k, _)| k.clone())
                else {
                    break;
                };
                if let Some(old) = guard.entries.remove(&evict_key) {
                    guard.total_bytes = guard.total_bytes.saturating_sub(old.bytes.len());
                }
            }
            guard.tick = guard.tick.wrapping_add(1);
            let tick = guard.tick;
            guard.entries.insert(
                path.to_owned(),
                FontByteEntry {
                    mtime,
                    len,
                    bytes: Arc::clone(&bytes),
                    last_used: tick,
                },
            );
            guard.total_bytes += byte_len;
        }
    }
    Some(((path.to_owned(), mtime, len), bytes))
}

fn load_font_bytes(path: &str) -> Option<Arc<Vec<u8>>> {
    load_font_with_key(path).map(|(_, b)| b)
}

type FontCtxKey = Vec<(String, FontKey)>;

struct FontCtxEntry {
    ctx: FontContext,
    families: Vec<String>,
    last_used: u64,
}

struct FontCtxCache {
    entries: HashMap<FontCtxKey, FontCtxEntry>,
    tick: u64,
}

/// Returns a `FontContext` (shared-store clone from a bounded 16-entry LRU when file keys are known)
/// together with the registered family names (`motolii-font-0`, ...).
fn acquire_font_context(
    font_keys: Option<&[FontKey]>,
    fonts: &[Arc<Vec<u8>>],
    range_files: &[String],
) -> (FontContext, Vec<String>) {
    if let Some(keys) = font_keys
        && keys.len() == fonts.len()
    {
        let mut range_loaded: Vec<(FontKey, Arc<Vec<u8>>)> = Vec::with_capacity(range_files.len());
        for file in range_files {
            if let Some(loaded) = load_font_with_key(file) {
                range_loaded.push(loaded);
            }
        }
        let mut cache_key: FontCtxKey = Vec::with_capacity(keys.len() + range_loaded.len());
        for (i, k) in keys.iter().enumerate() {
            cache_key.push((format!("motolii-font-{i}"), k.clone()));
        }
        for (rk, _) in &range_loaded {
            cache_key.push((rk.0.clone(), rk.clone()));
        }

        static CTX_CACHE: OnceLock<Mutex<FontCtxCache>> = OnceLock::new();
        let cache = CTX_CACHE.get_or_init(|| {
            Mutex::new(FontCtxCache {
                entries: HashMap::new(),
                tick: 0,
            })
        });
        if let Ok(mut guard) = cache.lock() {
            let next_tick = guard.tick.wrapping_add(1);
            if let Some(entry) = guard.entries.get_mut(&cache_key) {
                entry.last_used = next_tick;
                let res = (entry.ctx.clone(), entry.families.clone());
                guard.tick = next_tick;
                return res;
            }
        }

        let mut ctx = FontContext {
            collection: Collection::new(CollectionOptions {
                system_fonts: false,
                shared: true,
            }),
            source_cache: SourceCache::new_shared(),
        };
        let mut families = Vec::with_capacity(fonts.len());
        for (i, bytes) in fonts.iter().enumerate() {
            let name = format!("motolii-font-{i}");
            let info = FontInfoOverride {
                family_name: Some(&name),
                ..Default::default()
            };
            let cloned: Arc<Vec<u8>> = Arc::clone(bytes);
            if !ctx
                .collection
                .register_fonts(Blob::new(cloned), Some(info))
                .is_empty()
            {
                families.push(name);
            }
        }
        for (rk, bytes) in &range_loaded {
            let info = FontInfoOverride {
                family_name: Some(&rk.0),
                ..Default::default()
            };
            let cloned: Arc<Vec<u8>> = Arc::clone(bytes);
            ctx.collection.register_fonts(Blob::new(cloned), Some(info));
        }

        if let Ok(mut guard) = cache.lock() {
            if guard.entries.len() >= FONT_CTX_MAX_ENTRIES
                && let Some(evict_key) = guard
                    .entries
                    .iter()
                    .min_by_key(|(_, e)| e.last_used)
                    .map(|(k, _)| k.clone())
            {
                guard.entries.remove(&evict_key);
            }
            guard.tick = guard.tick.wrapping_add(1);
            let tick = guard.tick;
            guard.entries.insert(
                cache_key,
                FontCtxEntry {
                    ctx: ctx.clone(),
                    families: families.clone(),
                    last_used: tick,
                },
            );
        }
        return (ctx, families);
    }

    // Raw-bytes path (used by Rust unit tests without filesystem paths).
    let mut ctx = FontContext {
        collection: Collection::new(CollectionOptions {
            system_fonts: false,
            shared: false,
        }),
        source_cache: SourceCache::default(),
    };
    let mut families = Vec::with_capacity(fonts.len());
    for (i, bytes) in fonts.iter().enumerate() {
        let name = format!("motolii-font-{i}");
        let info = FontInfoOverride {
            family_name: Some(&name),
            ..Default::default()
        };
        let cloned: Arc<Vec<u8>> = Arc::clone(bytes);
        if !ctx
            .collection
            .register_fonts(Blob::new(cloned), Some(info))
            .is_empty()
        {
            families.push(name);
        }
    }
    for file in range_files {
        if let Some(bytes) = load_font_bytes(file) {
            let info = FontInfoOverride {
                family_name: Some(file),
                ..Default::default()
            };
            ctx.collection.register_fonts(Blob::new(bytes), Some(info));
        }
    }
    (ctx, families)
}

/// Collects one glyph's outline, moved to where it is set, slanted or rotated 90° clockwise for Latin in vertical text.
struct Pen<'a> {
    verbs: &'a mut Vec<u8>,
    points: &'a mut Vec<f32>,
    at: (f32, f32),
    italic: f32,
    rotate_cw: bool,
    ink: (f32, f32),
    ink_y: (f32, f32),
}

impl Pen<'_> {
    fn map(&self, x: f32, y: f32) -> (f32, f32) {
        if self.rotate_cw {
            // Rotate glyph 90° clockwise around baseline origin (y-up -> screen y-down):
            // (x_up, y_up) -> screen (+y_up, +x_up)
            (self.at.0 + y, self.at.1 + x)
        } else {
            // skrifa's y goes up from the baseline; the page's goes down.
            (self.at.0 + x + self.italic * y, self.at.1 - y)
        }
    }

    fn put(&mut self, x: f32, y: f32) {
        let (px, py) = self.map(x, y);
        self.ink = (self.ink.0.min(px), self.ink.1.max(px));
        self.ink_y = (self.ink_y.0.min(py), self.ink_y.1.max(py));
        self.points.extend([px, py]);
    }
}

fn draw_outline(
    out: &mut Text,
    o: &skrifa::outline::OutlineGlyph<'_>,
    settings: DrawSettings<'_>,
    at: (f32, f32),
    italic: f32,
    rotate_cw: bool,
    ink: &mut (f32, f32),
    ink_y: &mut (f32, f32),
) {
    let mut pen = Pen {
        verbs: &mut out.verbs,
        points: &mut out.points,
        at,
        italic,
        rotate_cw,
        ink: *ink,
        ink_y: *ink_y,
    };
    let _ = o.draw(settings, &mut pen);
    *ink = pen.ink;
    *ink_y = pen.ink_y;
}

fn draw_outline_plain(
    out: &mut Text,
    o: &skrifa::outline::OutlineGlyph<'_>,
    settings: DrawSettings<'_>,
    at: (f32, f32),
    italic: f32,
) {
    let (mut ink, mut ink_y) = (
        (f32::INFINITY, f32::NEG_INFINITY),
        (f32::INFINITY, f32::NEG_INFINITY),
    );
    draw_outline(out, o, settings, at, italic, false, &mut ink, &mut ink_y);
}

impl OutlinePen for Pen<'_> {
    fn move_to(&mut self, x: f32, y: f32) {
        self.verbs.push(0);
        self.put(x, y);
    }
    fn line_to(&mut self, x: f32, y: f32) {
        self.verbs.push(1);
        self.put(x, y);
    }
    fn quad_to(&mut self, cx: f32, cy: f32, x: f32, y: f32) {
        if self.points.len() < 2 {
            self.move_to(x, y);
            return;
        }
        let n = self.points.len();
        let (sx, sy) = (self.points[n - 2], self.points[n - 1]);
        let (qx, qy) = self.map(cx, cy);
        let (ex, ey) = self.map(x, y);
        self.verbs.push(2);
        self.points
            .extend([sx + 2.0 / 3.0 * (qx - sx), sy + 2.0 / 3.0 * (qy - sy)]);
        self.points
            .extend([ex + 2.0 / 3.0 * (qx - ex), ey + 2.0 / 3.0 * (qy - ey)]);
        self.put(x, y);
    }
    fn curve_to(&mut self, cx0: f32, cy0: f32, cx1: f32, cy1: f32, x: f32, y: f32) {
        self.verbs.push(2);
        self.put(cx0, cy0);
        self.put(cx1, cy1);
        self.put(x, y);
    }
    fn close(&mut self) {
        self.verbs.push(3);
    }
}

fn parse_hex_color(s: &str) -> Option<[f32; 4]> {
    let hex = s.trim().strip_prefix('#')?;
    if (hex.len() != 6 && hex.len() != 8) || !hex.is_ascii() {
        return None;
    }
    let r = u8::from_str_radix(&hex[0..2], 16).ok()? as f32 / 255.0;
    let g = u8::from_str_radix(&hex[2..4], 16).ok()? as f32 / 255.0;
    let b = u8::from_str_radix(&hex[4..6], 16).ok()? as f32 / 255.0;
    let a = if hex.len() == 8 {
        u8::from_str_radix(&hex[6..8], 16).ok()? as f32 / 255.0
    } else {
        1.0
    };
    Some([r, g, b, a])
}

fn parse_variations(css: &str) -> Vec<Variation> {
    let mut out = Vec::new();
    for part in css.split(',') {
        let mut it = part.trim().split_whitespace();
        let Some(tag_s) = it.next() else { continue };
        let Some(val_s) = it.next() else { continue };
        let clean = tag_s.trim_matches(['\'', '"']);
        if clean.len() == 4 && clean.is_ascii() {
            if let (Ok(tag), Ok(value)) = (HbTag::from_str(clean), val_s.parse::<f32>()) {
                out.push(Variation { tag, value });
            }
        }
    }
    out
}

#[allow(clippy::too_many_arguments)]
pub fn set(
    words: &str,
    styles: &str,
    fonts: &[Vec<u8>],
    size: f32,
    line: f32,
    tracking: f32,
    slant: f32,
    wrap: f32,
    break_all: bool,
    align: f32,
    vertical: bool,
    kinsoku: &str,
    hanging: bool,
    features: &str,
) -> Option<Text> {
    set_ex(
        words,
        styles,
        fonts,
        size,
        line,
        tracking,
        slant,
        wrap,
        break_all,
        align,
        vertical,
        kinsoku,
        hanging,
        features,
        TextExtras::default(),
    )
}

#[allow(clippy::too_many_arguments)]
pub fn set_ex(
    words: &str,
    styles: &str,
    fonts: &[Vec<u8>],
    size: f32,
    line: f32,
    tracking: f32,
    slant: f32,
    wrap: f32,
    break_all: bool,
    align: f32,
    vertical: bool,
    kinsoku: &str,
    hanging: bool,
    features: &str,
    extras: TextExtras<'_>,
) -> Option<Text> {
    let shared: Vec<Arc<Vec<u8>>> = fonts.iter().map(|b| Arc::new(b.clone())).collect();
    set_shared(
        words,
        styles,
        &shared,
        None,
        size,
        line,
        tracking,
        slant,
        wrap,
        if break_all { 1 } else { 0 },
        align,
        vertical,
        kinsoku,
        hanging,
        features,
        extras,
    )
}

/// Remaps positional `start count` lines in `styles` after inline ruby delimiters were stripped.
fn remap_styles_for_inline_ruby(styles: &str, orig_to_clean: &[Option<usize>]) -> String {
    if styles.trim().is_empty() {
        return String::new();
    }
    let mut out = Vec::new();
    for line in styles.lines() {
        if let Some(ParsedRule::Pos(start, count, decls)) = parse_rule_line(line) {
            if count == 0 {
                continue;
            }
            let end_orig = start.saturating_add(count).min(orig_to_clean.len());
            let mut min_c = usize::MAX;
            let mut max_c = 0usize;
            for idx in start.min(orig_to_clean.len())..end_orig {
                if let Some(ci) = orig_to_clean[idx] {
                    min_c = min_c.min(ci);
                    max_c = max_c.max(ci + 1);
                }
            }
            if min_c < max_c {
                out.push(format!("{min_c} {} {decls}", max_c - min_c));
            }
            continue;
        }
        out.push(line.to_string());
    }
    out.join("\n")
}

#[allow(clippy::too_many_arguments)]
fn set_shared(
    words: &str,
    styles: &str,
    fonts: &[Arc<Vec<u8>>],
    font_keys: Option<&[FontKey]>,
    size: f32,
    line: f32,
    tracking: f32,
    slant: f32,
    wrap: f32,
    break_mode: i32,
    align: f32,
    vertical: bool,
    kinsoku: &str,
    hanging: bool,
    features: &str,
    extras: TextExtras<'_>,
) -> Option<Text> {
    if !(size.is_finite() && size > 0.0) {
        return None;
    }
    let (clean_words, inline_rubies, orig_to_clean) = extract_inline_ruby(words);
    let words_ref = clean_words.as_str();
    let remapped_styles_owned = if !inline_rubies.is_empty() {
        remap_styles_for_inline_ruby(styles, &orig_to_clean)
    } else {
        String::new()
    };
    let styles_ref = if !inline_rubies.is_empty() {
        remapped_styles_owned.as_str()
    } else {
        styles
    };
    let (mut rubies, emphasis) = parse_annotations(words_ref, styles_ref);
    if !inline_rubies.is_empty() {
        rubies.extend(inline_rubies);
    }

    let layout_once = |sz: f32| -> Option<Text> {
        if vertical {
            return set_vertical(
                words_ref, styles_ref, fonts, sz, line, tracking, slant, wrap, kinsoku, hanging,
                align, features, extras,
            );
        }
        let first = FontRef::from_index(fonts.first()?.as_slice(), 0).ok()?;
        let m = first.metrics(Size::new(sz), LocationRef::default());
        let font_metrics = [m.ascent, -m.descent];
        let range_files = range_fonts(styles_ref);
        let (ctx, families) = acquire_font_context(font_keys, fonts, &range_files);
        let parsed_feats = parse_features(features);
        let glyph_id_overrides = parse_glyph_id_overrides(words_ref, styles_ref);
        let chars: Vec<char> = words_ref.chars().collect();
        let style_ranges = parse_range_styles(words_ref, styles_ref, &chars);
        let glyph_transforms = resolve_transforms(&style_ranges, chars.len(), false);
        let needs_blitz = style_ranges
            .iter()
            .any(|r| r.decls.iter().any(|(k, _)| !is_non_blitz_decl(k)));

        if !needs_blitz && !words_ref.contains('\r') {
            return Some(set_horizontal_direct(
                words_ref,
                ctx,
                &families,
                font_metrics,
                sz,
                size,
                line,
                tracking,
                slant,
                wrap,
                break_mode,
                align,
                kinsoku,
                hanging,
                &parsed_feats,
                extras,
                &glyph_id_overrides,
                &glyph_transforms,
            ));
        }
        set_horizontal_blitz(
            words_ref,
            styles_ref,
            ctx,
            &families,
            font_metrics,
            sz,
            size,
            line,
            tracking,
            slant,
            wrap,
            break_mode,
            align,
            kinsoku,
            hanging,
            &parsed_feats,
            extras,
            &glyph_id_overrides,
            &glyph_transforms,
        )
    };

    let mut final_size = size;
    let mut out = layout_once(size)?;
    let orig_font = out.font;

    // Auto-Fit (shrink-to-fit): binary-search font size downward when laid-out text exceeds the box height,
    // preserving original `out.font` metrics so C++ `tallBy` scales the shrunk glyphs accurately.
    let has_shapes = is_active_shape(extras.box_shape) || is_active_shape(extras.avoid_shape);
    if extras.auto_fit && !vertical && (wrap > 0.0 || has_shapes) && !out.lines.is_empty() {
        let target_h = if wrap > 0.0 { wrap } else { size * 12.0 };
        let measured_h = |t: &Text| -> f32 {
            if t.lines.is_empty() {
                return 0.0;
            }
            let top = t.lines[0][0] - t.lines[0][1];
            let bot = t.lines.last().unwrap()[0] + t.lines.last().unwrap()[2];
            (bot - top).max(0.0)
        };
        if measured_h(&out) > target_h + 1.0 {
            let mut lo = (size * 0.25).max(4.0).min(size);
            let mut hi = size;
            let mut best = out;
            let mut best_sz = size;
            for _ in 0..5 {
                let mid = 0.5 * (lo + hi);
                if let Some(cand) = layout_once(mid) {
                    if measured_h(&cand) <= target_h + 1.0 {
                        best = cand;
                        best_sz = mid;
                        lo = mid;
                    } else {
                        hi = mid;
                    }
                } else {
                    break;
                }
            }
            if best_sz == size
                && let Some(cand) = layout_once(lo)
            {
                best = cand;
                best_sz = lo;
            }
            out = best;
            out.font = orig_font;
            final_size = best_sz;
        }
    }

    stamp_ruby_and_emphasis(
        &mut out,
        &clean_words,
        fonts,
        final_size,
        slant,
        vertical,
        &rubies,
        &emphasis,
    );
    out.clean_words = clean_words;
    out.effective_size = final_size;
    Some(out)
}
