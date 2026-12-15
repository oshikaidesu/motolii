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
use harfrust::{Direction, Feature, Language, ShapeOptions, ShaperData, ShaperInstance, Tag as HbTag, UnicodeBuffer, Variation};
use icu_properties::props::{ExtendedPictographic, GeneralCategory, GeneralCategoryGroup, Script, VerticalOrientation};
use icu_properties::{CodePointMapData, CodePointMapDataBorrowed, CodePointSetData, CodePointSetDataBorrowed, PropertyNamesLong, PropertyParser, PropertyParserBorrowed};
use icu_segmenter::options::{LineBreakOptions, LineBreakStrictness, LineBreakWordOption};
use icu_segmenter::LineSegmenter;
use parley::fontique::{Blob, Collection, CollectionOptions, FontInfoOverride, SourceCache};
use parley::{AlignmentOptions, BaseDirection, FontContext, Layout, LayoutContext, PositionedLayoutItem, TextStyle};
use regex::{Regex, RegexBuilder};
use skrifa::instance::{LocationRef, Size};
use skrifa::outline::{DrawSettings, OutlinePen};
use skrifa::raw::tables::layout::FeatureParams;
use skrifa::raw::TableProvider;
use skrifa::raw::types::{F2Dot14, GlyphId};
use skrifa::{FontRef, MetadataProvider, Tag};

use crate::text_flow::{
    RubySpan, TabStop, band_intervals, build_shape_polygons, emphasis_char, extract_inline_ruby,
    insert_hyphen_opportunities, is_active_shape, parse_tab_stops, resolve_line_tabs,
};
use crate::text_glyphs::{ColorLayer, SvgGlyph, extract_color_glyph, font_alternates, font_color_meta, font_glyphs};
use crate::text_transform::{GlyphTransform, apply_glyph_transform, is_non_blitz_decl, resolve_transforms};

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
        Mutex::new(FontByteCache { entries: HashMap::new(), total_bytes: 0, tick: 0 })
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
                FontByteEntry { mtime, len, bytes: Arc::clone(&bytes), last_used: tick },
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
        let cache = CTX_CACHE.get_or_init(|| Mutex::new(FontCtxCache { entries: HashMap::new(), tick: 0 }));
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
            collection: Collection::new(CollectionOptions { system_fonts: false, shared: true }),
            source_cache: SourceCache::new_shared(),
        };
        let mut families = Vec::with_capacity(fonts.len());
        for (i, bytes) in fonts.iter().enumerate() {
            let name = format!("motolii-font-{i}");
            let info = FontInfoOverride { family_name: Some(&name), ..Default::default() };
            let cloned: Arc<Vec<u8>> = Arc::clone(bytes);
            if !ctx.collection.register_fonts(Blob::new(cloned), Some(info)).is_empty() {
                families.push(name);
            }
        }
        for (rk, bytes) in &range_loaded {
            let info = FontInfoOverride { family_name: Some(&rk.0), ..Default::default() };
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
                FontCtxEntry { ctx: ctx.clone(), families: families.clone(), last_used: tick },
            );
        }
        return (ctx, families);
    }

    // Raw-bytes path (used by Rust unit tests without filesystem paths).
    let mut ctx = FontContext {
        collection: Collection::new(CollectionOptions { system_fonts: false, shared: false }),
        source_cache: SourceCache::default(),
    };
    let mut families = Vec::with_capacity(fonts.len());
    for (i, bytes) in fonts.iter().enumerate() {
        let name = format!("motolii-font-{i}");
        let info = FontInfoOverride { family_name: Some(&name), ..Default::default() };
        let cloned: Arc<Vec<u8>> = Arc::clone(bytes);
        if !ctx.collection.register_fonts(Blob::new(cloned), Some(info)).is_empty() {
            families.push(name);
        }
    }
    for file in range_files {
        if let Some(bytes) = load_font_bytes(file) {
            let info = FontInfoOverride { family_name: Some(file), ..Default::default() };
            ctx.collection.register_fonts(Blob::new(bytes), Some(info));
        }
    }
    (ctx, families)
}

fn escape(s: &str) -> String {
    s.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;").replace('"', "&quot;")
}

/// Stops and commas allowed to hang past the line/column end (CSS Text 4 `allow-end`).
fn is_hanging_punct(c: char) -> bool {
    matches!(
        c,
        '、' | '。' | '，' | '．' | '｡' | '､' | ',' | '.' | '\u{FE50}' | '\u{FE52}' | '\u{FE10}' | '\u{FE11}'
    )
}

/// True when the first strong directional character belongs to an RTL script (UAX #9 heuristic).
fn starts_rtl(words: &str) -> bool {
    let scripts = CodePointMapData::<Script>::new();
    for c in words.chars() {
        match scripts.get(c) {
            Script::Arabic | Script::Hebrew | Script::Syriac | Script::Thaana | Script::Nko => return true,
            Script::Common | Script::Inherited | Script::Unknown => continue,
            _ => return false,
        }
    }
    false
}

/// Detects the primary BCP-47 language tag and HarfRust script from Unicode script properties.
fn detect_locale(words: &str) -> (&'static str, harfrust::Script) {
    let scripts = CodePointMapData::<Script>::new();
    let (mut has_kana, mut has_hangul, mut has_han) = (false, false, false);
    let mut first_non_latin: Option<Script> = None;
    for c in words.chars() {
        match scripts.get(c) {
            Script::Hiragana | Script::Katakana => has_kana = true,
            Script::Hangul => has_hangul = true,
            Script::Han => has_han = true,
            Script::Common | Script::Inherited | Script::Unknown | Script::Latin => {}
            other => {
                if first_non_latin.is_none() {
                    first_non_latin = Some(other);
                }
            }
        }
    }
    if has_kana {
        return ("ja", harfrust::script::HAN);
    }
    if has_hangul {
        return ("ko", harfrust::script::HANGUL);
    }
    if has_han {
        return ("zh", harfrust::script::HAN);
    }
    match first_non_latin {
        Some(Script::Arabic) => ("ar", harfrust::script::ARABIC),
        Some(Script::Hebrew) => ("he", harfrust::script::HEBREW),
        Some(Script::Cyrillic) => ("ru", harfrust::script::CYRILLIC),
        Some(Script::Greek) => ("el", harfrust::script::GREEK),
        Some(Script::Thai) => ("th", harfrust::script::THAI),
        Some(Script::Devanagari) => ("hi", harfrust::script::DEVANAGARI),
        _ => ("en", harfrust::script::LATIN),
    }
}

/// Resolves explicit locale override (`ja`, `zh-Hans`, `zh-Hant`, `ko`, `en`) or falls back to script auto-detection.
fn resolve_locale(words: &str, override_locale: &str) -> (&'static str, harfrust::Script) {
    match override_locale.trim().to_ascii_lowercase().as_str() {
        "ja" | "jp" | "ja-jp" => ("ja", harfrust::script::HAN),
        "zh-hans" | "zh_hans" | "zh-cn" | "sc" => ("zh-Hans", harfrust::script::HAN),
        "zh-hant" | "zh_hant" | "zh-tw" | "tc" => ("zh-Hant", harfrust::script::HAN),
        "ko" | "kr" | "ko-kr" => ("ko", harfrust::script::HANGUL),
        "en" | "en-us" | "latin" => ("en", harfrust::script::LATIN),
        _ => detect_locale(words),
    }
}

/// Maps an ICU4X Unicode Script to the matching HarfRust Script for shaping.
fn harfrust_script_of(s: Script, fallback: harfrust::Script) -> harfrust::Script {
    match s {
        Script::Han => harfrust::script::HAN,
        Script::Hiragana => harfrust::script::HIRAGANA,
        Script::Katakana => harfrust::script::KATAKANA,
        Script::Hangul => harfrust::script::HANGUL,
        Script::Latin => harfrust::script::LATIN,
        Script::Cyrillic => harfrust::script::CYRILLIC,
        Script::Greek => harfrust::script::GREEK,
        Script::Arabic => harfrust::script::ARABIC,
        Script::Hebrew => harfrust::script::HEBREW,
        Script::Thai => harfrust::script::THAI,
        Script::Devanagari => harfrust::script::DEVANAGARI,
        _ => fallback,
    }
}

/// Parses OpenType feature strings from either CSS syntax (`"palt" 1, "kern" 0`)
/// or shorthand tag tokens (`palt -kern tnum`), deduplicating so later tags
/// cleanly override earlier ones (e.g. user `-kern` overrides `metrics` `kern`).
fn parse_features(raw: &str) -> Vec<([u8; 4], u32)> {
    let mut out: Vec<([u8; 4], u32)> = Vec::new();
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return out;
    }
    for part in trimmed.split([',', ';']) {
        let p = part.trim();
        if p.is_empty() {
            continue;
        }
        let tokens: Vec<&str> = p.split_whitespace().collect();
        let mut i = 0;
        while i < tokens.len() {
            let tok = tokens[i];
            let (neg, clean) = if let Some(rest) = tok.strip_prefix('-') {
                (true, rest)
            } else {
                (false, tok)
            };
            let (clean, eq_val) = match clean.split_once('=') {
                Some((t, v)) => (t, v.parse::<u32>().ok()),
                None => (clean, None),
            };
            let clean = clean.trim_matches(['"', '\'']);
            if clean.len() == 4 && clean.bytes().all(|b| b.is_ascii_alphanumeric() || b == b' ') {
                let mut tag = [0u8; 4];
                tag.copy_from_slice(clean.as_bytes());
                let mut val = eq_val.unwrap_or(if neg { 0u32 } else { 1u32 });
                if !neg && eq_val.is_none() && i + 1 < tokens.len() {
                    match tokens[i + 1] {
                        "on" => {
                            val = 1;
                            i += 1;
                        }
                        "off" => {
                            val = 0;
                            i += 1;
                        }
                        n if n.parse::<u32>().is_ok() => {
                            val = n.parse().unwrap_or(1);
                            i += 1;
                        }
                        _ => {}
                    }
                }
                if let Some(existing) = out.iter_mut().find(|(t, _)| *t == tag) {
                    existing.1 = val;
                } else {
                    out.push((tag, val));
                }
            }
            i += 1;
        }
    }
    out
}

fn format_css_features(feats: &[([u8; 4], u32)]) -> String {
    if feats.is_empty() {
        return String::new();
    }
    // Use single quotes because this embeds inside an HTML `style="..."` attribute.
    let items: Vec<String> = feats
        .iter()
        .map(|(tag, val)| format!("'{}' {val}", std::str::from_utf8(tag).unwrap_or("")))
        .collect();
    format!("font-feature-settings: {};", items.join(", "))
}

fn css_line_break(kinsoku: &str) -> &'static str {
    match kinsoku.trim() {
        "strict" => "strict",
        "loose" => "loose",
        "none" | "anywhere" => "anywhere",
        _ => "normal",
    }
}

/// Parses a regex rule line `@/<pattern>/<flags> <css-declarations>`, unescaping `\/` to `/`
/// and validating flags (`i`, `m`, `s`, `u`). Returns `(pattern, flags, declarations)`.
fn parse_regex_rule_line(line: &str) -> Option<(String, String, &str)> {
    let trimmed = line.trim();
    let rest = trimmed.strip_prefix("@/")?;
    let mut backslashes = 0usize;
    let mut close_idx = None;
    for (i, c) in rest.char_indices() {
        if c == '/' && backslashes % 2 == 0 {
            close_idx = Some(i);
            break;
        }
        if c == '\\' {
            backslashes += 1;
        } else {
            backslashes = 0;
        }
    }
    let close = close_idx?;
    let pat_raw = &rest[..close];
    if pat_raw.is_empty() {
        return None;
    }
    let after = &rest[close + 1..];
    let flag_end = after.find(|c: char| !c.is_ascii_alphabetic()).unwrap_or(after.len());
    let flags = &after[..flag_end];
    if !flags.bytes().all(|b| matches!(b, b'i' | b'm' | b's' | b'u')) {
        return None;
    }
    let tail = &after[flag_end..];
    if !tail.starts_with(char::is_whitespace) {
        return None;
    }
    let decls = tail.trim_start();
    if decls.is_empty() {
        return None;
    }
    let mut unescaped = String::with_capacity(pat_raw.len());
    let mut chars = pat_raw.chars().peekable();
    while let Some(c) = chars.next() {
        if c == '\\' {
            match chars.peek() {
                Some('/') => {
                    chars.next();
                    unescaped.push('/');
                }
                Some(&next) => {
                    chars.next();
                    unescaped.push('\\');
                    unescaped.push(next);
                }
                None => unescaped.push('\\'),
            }
        } else {
            unescaped.push(c);
        }
    }
    Some((unescaped, flags.to_string(), decls))
}

/// One parsed `text_styles` rule line before expanding character spans.
enum ParsedRule<'a> {
    Regex(String, String, &'a str),
    Class(&'a str, &'a str),
    Pos(usize, usize, &'a str),
}

/// Parses one `text_styles` rule line in a single pass so `;` / `:` inside
/// a regex pattern cannot be misread as CSS declarations.
fn parse_rule_line(line: &str) -> Option<ParsedRule<'_>> {
    let trimmed = line.trim();
    if trimmed.starts_with("@/") {
        let (pattern, flags, decls) = parse_regex_rule_line(trimmed)?;
        return Some(ParsedRule::Regex(pattern, flags, decls));
    }
    if let Some(rest) = trimmed.strip_prefix('@') {
        let mut it = rest.splitn(2, char::is_whitespace);
        let cls = it.next()?;
        if cls.is_empty() {
            return None;
        }
        let decls = it.next().map(str::trim).filter(|d| !d.is_empty())?;
        return Some(ParsedRule::Class(cls, decls));
    }
    let mut it = trimmed.splitn(3, char::is_whitespace);
    let (s_tok, c_tok) = (it.next()?, it.next()?);
    let start = s_tok.parse::<usize>().ok()?;
    let count = c_tok.parse::<usize>().ok()?;
    let decls = it.next().map(str::trim).filter(|d| !d.is_empty())?;
    Some(ParsedRule::Pos(start, count, decls))
}

/// Extracts the CSS declaration tail of one `text_styles` rule line.
fn split_rule_decls(line: &str) -> Option<&str> {
    match parse_rule_line(line)? {
        ParsedRule::Regex(_, _, decls) | ParsedRule::Class(_, decls) | ParsedRule::Pos(_, _, decls) => Some(decls),
    }
}

/// Compiles and caches a `text_styles` regular expression with bounded NFA/DFA limits.
fn compile_regex(pattern: &str, flags: &str) -> Option<Arc<Regex>> {
    static CACHE: OnceLock<Mutex<HashMap<(String, String), Option<Arc<Regex>>>>> = OnceLock::new();
    let key = (pattern.to_string(), flags.to_string());
    let map = CACHE.get_or_init(|| Mutex::new(HashMap::new()));
    if let Ok(guard) = map.lock()
        && let Some(cached) = guard.get(&key)
    {
        return cached.as_ref().map(Arc::clone);
    }
    let mut builder = RegexBuilder::new(pattern);
    builder.size_limit(1 << 20).dfa_size_limit(1 << 20);
    if flags.contains('i') {
        builder.case_insensitive(true);
    }
    if flags.contains('m') {
        builder.multi_line(true);
    }
    if flags.contains('s') {
        builder.dot_matches_new_line(true);
    }
    let compiled = builder.build().ok().map(Arc::new);
    if let Ok(mut guard) = map.lock() {
        if guard.len() >= 256 {
            guard.clear();
        }
        guard.insert(key, compiled.as_ref().map(Arc::clone));
    }
    compiled
}

/// The font files ranges name as their font-family, `font-family: '/path/font.ttf'`.
fn range_fonts(styles: &str) -> Vec<String> {
    if styles.trim().is_empty() {
        return Vec::new();
    }
    let mut files: Vec<String> = styles
        .lines()
        .filter_map(split_rule_decls)
        .flat_map(|decls| decls.split(';'))
        .filter_map(|d| d.trim().split_once(':').filter(|(k, _)| k.trim().ends_with("font-family")))
        .filter_map(|(_, v)| v.split(',').next())
        .map(|f| f.trim().trim_matches(['\'', '"']).to_string())
        .filter(|f| !f.is_empty())
        .collect();
    files.sort();
    files.dedup();
    files
}

enum CompiledClass {
    Kanji,
    Hiragana,
    Katakana,
    Hangul,
    Upper,
    Lower,
    Latin,
    Digit,
    Punct,
    Emoji,
    Script(Script),
    None,
}

struct CharClassifier {
    scripts: CodePointMapDataBorrowed<'static, Script>,
    gc: CodePointMapDataBorrowed<'static, GeneralCategory>,
    emoji: CodePointSetDataBorrowed<'static>,
    script_parser: PropertyParserBorrowed<'static, Script>,
}

impl CharClassifier {
    fn new() -> Self {
        Self {
            scripts: CodePointMapData::<Script>::new(),
            gc: CodePointMapData::<GeneralCategory>::new(),
            emoji: CodePointSetData::new::<ExtendedPictographic>(),
            script_parser: PropertyParser::<Script>::new(),
        }
    }

    fn compile_class(&self, cls: &str) -> CompiledClass {
        match cls {
            "kanji" | "han" => CompiledClass::Kanji,
            "hiragana" => CompiledClass::Hiragana,
            "katakana" => CompiledClass::Katakana,
            "hangul" => CompiledClass::Hangul,
            "upper" => CompiledClass::Upper,
            "lower" => CompiledClass::Lower,
            "latin" => CompiledClass::Latin,
            "digit" => CompiledClass::Digit,
            "punct" => CompiledClass::Punct,
            "emoji" => CompiledClass::Emoji,
            other => match self.script_parser.get_loose(other) {
                Some(want) if want != Script::Common && want != Script::Inherited => CompiledClass::Script(want),
                _ => CompiledClass::None,
            },
        }
    }

    /// Resolves JIS X 4051 script inheritance for `ー` (U+30FC): inherits Hiragana
    /// or Katakana from the nearest preceding non-whitespace character (skipping
    /// consecutive `ー`), otherwise falls back to `Script::Common` (punct).
    fn prolonged_script(&self, chars: &[char], idx: usize) -> Script {
        let mut k = idx;
        while k > 0 {
            k -= 1;
            let prev = chars[k];
            if prev.is_whitespace() || prev.is_control() || prev == 'ー' || prev == 'ｰ' {
                continue;
            }
            let s = self.scripts.get(prev);
            return if matches!(s, Script::Hiragana | Script::Katakana) {
                s
            } else {
                Script::Common
            };
        }
        Script::Common
    }

    fn matches_at(&self, chars: &[char], idx: usize, cls: &CompiledClass) -> bool {
        let c = chars[idx];
        if c == 'ー' || c == 'ｰ' {
            let resolved = self.prolonged_script(chars, idx);
            return match *cls {
                CompiledClass::Hiragana => resolved == Script::Hiragana,
                CompiledClass::Katakana => resolved == Script::Katakana,
                CompiledClass::Punct => !matches!(resolved, Script::Hiragana | Script::Katakana),
                CompiledClass::Script(want) => want == resolved,
                _ => false,
            };
        }
        self.matches(c, cls)
    }

    fn matches(&self, c: char, cls: &CompiledClass) -> bool {
        match *cls {
            CompiledClass::Kanji => self.scripts.get(c) == Script::Han || c == '々',
            CompiledClass::Hiragana => self.scripts.get(c) == Script::Hiragana,
            CompiledClass::Katakana => self.scripts.get(c) == Script::Katakana,
            CompiledClass::Hangul => self.scripts.get(c) == Script::Hangul,
            CompiledClass::Upper => {
                self.scripts.get(c) == Script::Latin && GeneralCategoryGroup::UppercaseLetter.contains(self.gc.get(c))
            }
            CompiledClass::Lower => {
                self.scripts.get(c) == Script::Latin && GeneralCategoryGroup::LowercaseLetter.contains(self.gc.get(c))
            }
            CompiledClass::Latin => self.scripts.get(c) == Script::Latin,
            CompiledClass::Digit => self.gc.get(c) == GeneralCategory::DecimalNumber,
            CompiledClass::Punct => {
                GeneralCategoryGroup::Punctuation.contains(self.gc.get(c)) || matches!(c, 'ー' | '〜' | '～')
            }
            CompiledClass::Emoji => self.emoji.contains(c),
            CompiledClass::Script(want) => self.scripts.get(c) == want,
            CompiledClass::None => false,
        }
    }
}

/// Matches Unicode character classes used by `@class` composite-font rules in `text_styles`
/// using ICU4X `Script`, `GeneralCategory`, and `ExtendedPictographic` (accepts any Unicode script name).
#[cfg_attr(not(test), allow(dead_code))]
fn char_matches_class(c: char, cls: &str) -> bool {
    let classifier = CharClassifier::new();
    let compiled = classifier.compile_class(cls);
    classifier.matches(c, &compiled)
}

/// Canonical class key for one character in context, or None for whitespace/control characters.
fn primary_class_at(
    chars: &[char],
    idx: usize,
    classifier: &CharClassifier,
    script_names: &icu_properties::PropertyNamesLongBorrowed<'static, Script>,
) -> Option<(String, String, String)> {
    let c = chars[idx];
    if c.is_whitespace() || c.is_control() {
        return None;
    }
    if c == 'ー' || c == 'ｰ' {
        return match classifier.prolonged_script(chars, idx) {
            Script::Hiragana => Some(("hiragana".into(), "かな".into(), "Hiragana".into())),
            Script::Katakana => Some(("katakana".into(), "カナ".into(), "Katakana".into())),
            _ => Some(("punct".into(), "、。".into(), "Punctuation".into())),
        };
    }
    let script = classifier.scripts.get(c);
    let gc = classifier.gc.get(c);
    if classifier.emoji.contains(c) {
        return Some(("emoji".into(), c.to_string(), "Emoji".into()));
    }
    if gc == GeneralCategory::DecimalNumber {
        return Some(("digit".into(), "123".into(), "Digits".into()));
    }
    if GeneralCategoryGroup::Punctuation.contains(gc) || matches!(c, '〜' | '～') {
        return Some(("punct".into(), "、。".into(), "Punctuation".into()));
    }
    if script == Script::Han || c == '々' {
        return Some(("kanji".into(), "漢字".into(), "Kanji (Han)".into()));
    }
    if script == Script::Hiragana {
        return Some(("hiragana".into(), "かな".into(), "Hiragana".into()));
    }
    if script == Script::Katakana {
        return Some(("katakana".into(), "カナ".into(), "Katakana".into()));
    }
    if script == Script::Hangul {
        return Some(("hangul".into(), "한글".into(), "Hangul".into()));
    }
    if script == Script::Latin {
        if GeneralCategoryGroup::UppercaseLetter.contains(gc) {
            return Some(("upper".into(), "ABC".into(), "Uppercase Latin".into()));
        }
        if GeneralCategoryGroup::LowercaseLetter.contains(gc) {
            return Some(("lower".into(), "abc".into(), "Lowercase Latin".into()));
        }
        return Some(("latin".into(), "Aa".into(), "Latin".into()));
    }
    if !matches!(script, Script::Common | Script::Inherited | Script::Unknown) {
        if let Some(long_name) = script_names.get(script) {
            let id = long_name.to_ascii_lowercase();
            let label = match script {
                Script::Cyrillic => "АБВ".into(),
                Script::Greek => "ΑΒΓ".into(),
                Script::Arabic => "عربي".into(),
                Script::Thai => "ไทย".into(),
                _ => c.to_string(),
            };
            return Some((id, label, long_name.replace('_', " ")));
        }
    }
    None
}

/// Detects Unicode character classes present in `words` (one `id\tlabel\tname` line per class).
pub fn detect_text_classes(words: &str) -> String {
    let classifier = CharClassifier::new();
    let script_names = PropertyNamesLong::<Script>::new();
    let chars: Vec<char> = words.chars().collect();
    let mut found: Vec<(String, String, String)> = Vec::new();
    for i in 0..chars.len() {
        let Some((id, label, name)) = primary_class_at(&chars, i, &classifier, &script_names) else { continue };
        if !found.iter().any(|(existing, _, _)| existing == &id) {
            found.push((id, label, name));
        }
    }
    found
        .into_iter()
        .map(|(id, label, name)| format!("{id}\t{label}\t{name}"))
        .collect::<Vec<_>>()
        .join("\n")
}

/// Parsed per-range declarations from `styles`, with `@class` composite rules expanded first
/// so explicit positional ranges (`start count ...`) always win when they overlap.
pub(crate) struct RangeStyle {
    pub(crate) start: usize,
    pub(crate) end: usize,
    pub(crate) decls: Vec<(String, String)>,
}

fn parse_decls(raw: &str) -> Vec<(String, String)> {
    let mut decls = Vec::new();
    for d in raw.split(';') {
        if let Some((k, v)) = d.trim().split_once(':') {
            let (k, v) = (k.trim(), v.trim());
            if !k.is_empty() && !v.is_empty() {
                decls.push((k.to_string(), v.to_string()));
            }
        }
    }
    decls
}

fn parse_range_styles(words: &str, styles: &str, chars: &[char]) -> Vec<RangeStyle> {
    if styles.trim().is_empty() {
        return Vec::new();
    }
    let n = chars.len();
    let mut class_ranges = Vec::new();
    let mut regex_ranges = Vec::new();
    let mut pos_ranges = Vec::new();
    let mut byte_to_char: Option<Vec<usize>> = None;
    let mut classifier: Option<CharClassifier> = None;
    for line in styles.lines() {
        let Some(rule) = parse_rule_line(line) else { continue };
        match rule {
            ParsedRule::Regex(pattern, flags, decl_raw) => {
                let decls = parse_decls(decl_raw);
                if decls.is_empty() {
                    continue;
                }
                let Some(re) = compile_regex(&pattern, &flags) else { continue };
                let b2c = byte_to_char.get_or_insert_with(|| {
                    let mut map = vec![usize::MAX; words.len() + 1];
                    for (ci, (bi, _)) in words.char_indices().enumerate() {
                        map[bi] = ci;
                    }
                    map[words.len()] = n;
                    map
                });
                for m in re.find_iter(words) {
                    if m.start() >= m.end() {
                        continue;
                    }
                    let s = b2c[m.start()];
                    let e = b2c[m.end()];
                    if s != usize::MAX && e != usize::MAX && s < e && e <= n {
                        regex_ranges.push(RangeStyle { start: s, end: e, decls: decls.clone() });
                    }
                }
            }
            ParsedRule::Class(cls, decl_raw) => {
                let decls = parse_decls(decl_raw);
                if decls.is_empty() {
                    continue;
                }
                let cl = classifier.get_or_insert_with(CharClassifier::new);
                let compiled = cl.compile_class(cls);
                if matches!(compiled, CompiledClass::None) {
                    continue;
                }
                let mut i = 0;
                while i < n {
                    if !cl.matches_at(&chars, i, &compiled) {
                        i += 1;
                        continue;
                    }
                    let start = i;
                    while i < n && cl.matches_at(&chars, i, &compiled) {
                        i += 1;
                    }
                    class_ranges.push(RangeStyle { start, end: i, decls: decls.clone() });
                }
            }
            ParsedRule::Pos(start, count, decl_raw) => {
                let decls = parse_decls(decl_raw);
                if decls.is_empty() {
                    continue;
                }
                let s = start.min(n);
                let e = start.saturating_add(count).min(n);
                if s < e {
                    pos_ranges.push(RangeStyle { start: s, end: e, decls });
                }
            }
        }
    }
    class_ranges.extend(regex_ranges);
    class_ranges.extend(pos_ranges);
    class_ranges
}

/// Extracts explicit `glyph-id: <u32>` overrides per character index from `styles`.
fn parse_glyph_id_overrides(words: &str, styles: &str) -> HashMap<usize, u32> {
    let mut out = HashMap::new();
    if styles.trim().is_empty() || !styles.contains("glyph-id") {
        return out;
    }
    let chars: Vec<char> = words.chars().collect();
    for r in parse_range_styles(words, styles, &chars) {
        for (k, v) in &r.decls {
            if k == "glyph-id"
                && let Ok(gid) = v.trim().parse::<u32>()
            {
                for idx in r.start..r.end {
                    out.insert(idx, gid);
                }
            }
        }
    }
    out
}

/// Extracts `ruby:` spans and `emphasis:` marks per character index from `styles`.
fn parse_annotations(words: &str, styles: &str) -> (Vec<RubySpan>, BTreeMap<usize, char>) {
    let mut rubies = Vec::new();
    let mut emphasis = BTreeMap::new();
    if styles.trim().is_empty() || (!styles.contains("ruby") && !styles.contains("emphasis")) {
        return (rubies, emphasis);
    }
    let chars: Vec<char> = words.chars().collect();
    for r in parse_range_styles(words, styles, &chars) {
        for (k, v) in &r.decls {
            if k == "ruby" {
                let reading = v.trim().trim_matches(['"', '\'']);
                if !reading.is_empty() {
                    rubies.push(RubySpan { start: r.start, end: r.end, reading: reading.to_string() });
                }
            } else if k == "emphasis" {
                if let Some(ch) = emphasis_char(v) {
                    for idx in r.start..r.end {
                        emphasis.insert(idx, ch);
                    }
                } else {
                    for idx in r.start..r.end {
                        emphasis.remove(&idx);
                    }
                }
            }
        }
    }
    (rubies, emphasis)
}

/// Stamps ruby (furigana) readings and emphasis marks (圏点/傍点) onto a laid-out `Text`
/// using the exact placed character boxes in `letters` & `letter_ys` (both horizontal and vertical).
#[allow(clippy::too_many_arguments)]
fn stamp_ruby_and_emphasis(
    out: &mut Text,
    clean_words: &str,
    fonts: &[Arc<Vec<u8>>],
    size: f32,
    slant: f32,
    vertical: bool,
    rubies: &[RubySpan],
    emphasis: &BTreeMap<usize, char>,
) {
    if rubies.is_empty() && emphasis.is_empty() {
        return;
    }
    let faces: Vec<FontRef<'_>> = fonts.iter().filter_map(|b| FontRef::from_index(b, 0).ok()).collect();
    if faces.is_empty() {
        return;
    }
    let chars: Vec<char> = clean_words.chars().collect();
    let shaper_datas: Vec<Option<ShaperData>> =
        if vertical { faces.iter().map(|f| Some(ShaperData::new(f))).collect() } else { Vec::new() };
    let slant_tan = slant.to_radians().tan();

    let find_glyph = |ch: char| -> Option<(usize, GlyphId)> {
        for (fi, f) in faces.iter().enumerate() {
            if let Some(g) = f.charmap().map(ch) {
                return Some((fi, g));
            }
        }
        None
    };

    let resolve_vert_glyph = |fi: usize, ch: char, base_gid: GlyphId| -> GlyphId {
        if !vertical {
            return base_gid;
        }
        let Some(Some(sd)) = shaper_datas.get(fi) else {
            return base_gid;
        };
        let shaper = sd.shaper(&faces[fi]).build();
        let mut buf = UnicodeBuffer::new();
        let mut s = [0u8; 4];
        buf.push_str(ch.encode_utf8(&mut s));
        buf.guess_segment_properties();
        buf.set_direction(Direction::TopToBottom);
        let feats = [Feature::new(HbTag::new(b"vert"), 1, ..), Feature::new(HbTag::new(b"vrt2"), 1, ..)];
        let shaped = shaper.shape(buf, ShapeOptions::new().features(&feats));
        shaped
            .glyph_infos()
            .first()
            .filter(|gi| gi.glyph_id != 0)
            .map(|gi| GlyphId::new(gi.glyph_id))
            .unwrap_or(base_gid)
    };

    // 1. Ruby (furigana) spans — split across line/column breaks so wrapped parents never smear.
    let ruby_size = (size * 0.48).max(4.0);
    for r in rubies {
        if r.start >= r.end || r.end > out.letters.len() || r.reading.is_empty() {
            continue;
        }
        let glyphs: Vec<(usize, GlyphId, f32)> = r
            .reading
            .chars()
            .filter_map(|ch| {
                let (fi, raw_gid) = find_glyph(ch)?;
                let gid = resolve_vert_glyph(fi, ch, raw_gid);
                let gm = faces[fi].glyph_metrics(Size::new(ruby_size), LocationRef::default());
                let adv = gm.advance_width(gid).unwrap_or(ruby_size);
                Some((fi, gid, adv))
            })
            .collect();
        if glyphs.is_empty() {
            continue;
        }
        let placed: Vec<usize> = (r.start..r.end)
            .filter(|&idx| out.letters[idx][1] > 0.0 || out.letter_ys[idx][1] > 0.0)
            .collect();
        if placed.is_empty() {
            continue;
        }
        // Group consecutive placed characters by line/column index (`letters[idx][4]`).
        let mut segments: Vec<Vec<usize>> = Vec::new();
        for idx in placed {
            let line_id = out.letters[idx][4].round() as i32;
            if let Some(last) = segments.last_mut()
                && out.letters[last[0]][4].round() as i32 == line_id
            {
                last.push(idx);
            } else {
                segments.push(vec![idx]);
            }
        }
        let total_parents = segments.iter().map(Vec::len).sum::<usize>().max(1);
        let mut g_cursor = 0usize;
        for (si, seg) in segments.iter().enumerate() {
            let g_end = if si + 1 == segments.len() {
                glyphs.len()
            } else {
                let share = (glyphs.len() * seg.len() + total_parents / 2) / total_parents;
                (g_cursor + share.max(1)).min(glyphs.len())
            };
            let slice = &glyphs[g_cursor..g_end];
            g_cursor = g_end;
            if slice.is_empty() {
                continue;
            }
            if !vertical {
                let x0 = seg.iter().map(|&idx| out.letters[idx][0]).fold(f32::INFINITY, f32::min);
                let x1 = seg
                    .iter()
                    .map(|&idx| out.letters[idx][0] + out.letters[idx][1])
                    .fold(f32::NEG_INFINITY, f32::max);
                let top_y = seg.iter().map(|&idx| out.letter_ys[idx][0]).fold(f32::INFINITY, f32::min);
                if !top_y.is_finite() || !x0.is_finite() || !x1.is_finite() {
                    continue;
                }
                let total_w: f32 = slice.iter().map(|g| g.2).sum();
                let span_w = (x1 - x0).max(ruby_size);
                // Distribute gently inside the parent span when ruby is narrower (JIS X 4051 1-2-1 feel).
                let extra_gap = if slice.len() > 1 && span_w > total_w {
                    ((span_w - total_w) / slice.len() as f32).min(ruby_size * 0.5)
                } else {
                    0.0
                };
                let used_w = total_w + extra_gap * (slice.len().saturating_sub(1)) as f32;
                let mut rx = x0 + 0.5 * (span_w - used_w);
                let ry_base = top_y - ruby_size * 0.18;
                for &(fi, gid, adv) in slice {
                    if let Some(o) = faces[fi].outline_glyphs().get(gid) {
                        let ds = DrawSettings::unhinted(
                            Size::new(ruby_size),
                            LocationRef::default(),
                        );
                        draw_outline_plain(out, &o, ds, (rx, ry_base), slant_tan);
                    }
                    rx += adv + extra_gap;
                }
            } else {
                let y0 = seg.iter().map(|&idx| out.letter_ys[idx][0]).fold(f32::INFINITY, f32::min);
                let y1 = seg
                    .iter()
                    .map(|&idx| out.letter_ys[idx][0] + out.letter_ys[idx][1])
                    .fold(f32::NEG_INFINITY, f32::max);
                let right_x = seg
                    .iter()
                    .map(|&idx| out.letters[idx][0] + out.letters[idx][1])
                    .fold(f32::NEG_INFINITY, f32::max);
                if !y0.is_finite() || !y1.is_finite() || !right_x.is_finite() {
                    continue;
                }
                let total_h = slice.len() as f32 * ruby_size;
                let span_h = (y1 - y0).max(ruby_size);
                let mut ry = y0 + 0.5 * (span_h - total_h);
                let rx_center = right_x + ruby_size * 0.55;
                for &(fi, gid, adv) in slice {
                    let fm = faces[fi].metrics(Size::new(ruby_size), LocationRef::default());
                    if let Some(o) = faces[fi].outline_glyphs().get(gid) {
                        let ds = DrawSettings::unhinted(
                            Size::new(ruby_size),
                            LocationRef::default(),
                        );
                        draw_outline_plain(
                            out,
                            &o,
                            ds,
                            (rx_center - 0.5 * adv, ry + fm.ascent),
                            slant_tan,
                        );
                    }
                    ry += ruby_size;
                }
            }
        }
    }

    // 2. Emphasis marks (圏点/傍点) — deterministic index order, skipping whitespace & control chars.
    let em_size = (size * 0.42).max(4.0);
    for (&idx, &mark_ch) in emphasis {
        if idx >= out.letters.len()
            || (out.letters[idx][1] <= 0.0 && out.letter_ys[idx][1] <= 0.0)
            || chars.get(idx).is_some_and(|ch| ch.is_whitespace() || ch.is_control())
        {
            continue;
        }
        let Some((fi, resolved_ch, raw_gid)) = find_glyph(mark_ch)
            .map(|(fi, gid)| (fi, mark_ch, gid))
            .or_else(|| find_glyph('・').map(|(fi, gid)| (fi, '・', gid)))
            .or_else(|| find_glyph('•').map(|(fi, gid)| (fi, '•', gid)))
            .or_else(|| find_glyph('.').map(|(fi, gid)| (fi, '.', gid)))
        else {
            continue;
        };
        let gid = resolve_vert_glyph(fi, resolved_ch, raw_gid);
        let fm = faces[fi].metrics(Size::new(em_size), LocationRef::default());
        let gm = faces[fi].glyph_metrics(Size::new(em_size), LocationRef::default());
        let adv = gm.advance_width(gid).unwrap_or(em_size);
        let (mx, my) = if !vertical {
            let cx = out.letters[idx][0] + 0.5 * out.letters[idx][1];
            let top_y = out.letter_ys[idx][0];
            (cx - 0.5 * adv, top_y - em_size * 0.14)
        } else {
            let right_x = out.letters[idx][0] + out.letters[idx][1];
            let cy = out.letter_ys[idx][0] + 0.5 * out.letter_ys[idx][1];
            (right_x + em_size * 0.15, cy + 0.35 * fm.ascent)
        };
        if let Some(o) = faces[fi].outline_glyphs().get(gid) {
            let ds = DrawSettings::unhinted(
                Size::new(em_size),
                LocationRef::default(),
            );
            draw_outline_plain(out, &o, ds, (mx, my), slant_tan);
        }
    }
}

/// The words as HTML: each run of characters that the same ranges cover, in a span with their declarations in order.
fn spans(words: &str, styles: &str, fallback: &str) -> String {
    if styles.trim().is_empty() {
        return escape(words);
    }
    let chars: Vec<char> = words.chars().collect();
    let n = chars.len();
    let ranges: Vec<(usize, usize, String)> = parse_range_styles(words, styles, &chars)
        .into_iter()
        .map(|r| {
            let css: Vec<String> = r
                .decls
                .into_iter()
                .filter(|(k, _)| !is_non_blitz_decl(k.as_str()))
                .map(|(k, v)| {
                    if k == "font-family" {
                        format!("{k}: {v}, {fallback}")
                    } else {
                        format!("{k}: {v}")
                    }
                })
                .collect();
            (r.start, r.end, css.join("; "))
        })
        .filter(|r| !r.2.is_empty())
        .collect();
    let mut cuts: Vec<usize> = ranges.iter().flat_map(|r| [r.0, r.1]).chain([0, n]).collect();
    cuts.sort_unstable();
    cuts.dedup();
    let mut html = String::new();
    for w in cuts.windows(2) {
        let piece: String = chars[w[0]..w[1]].iter().collect();
        let css: Vec<&str> = ranges.iter().filter(|r| r.0 <= w[0] && w[1] <= r.1).map(|r| r.2.as_str()).collect();
        if css.is_empty() {
            html += &escape(&piece);
        } else {
            html += &format!(r#"<span style="{}">{}</span>"#, escape(&css.join("; ")), escape(&piece));
        }
    }
    html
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
    out: &mut Text, o: &skrifa::outline::OutlineGlyph<'_>, settings: DrawSettings<'_>,
    at: (f32, f32), italic: f32, rotate_cw: bool, ink: &mut (f32, f32), ink_y: &mut (f32, f32),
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
    out: &mut Text, o: &skrifa::outline::OutlineGlyph<'_>, settings: DrawSettings<'_>, at: (f32, f32), italic: f32,
) {
    let (mut ink, mut ink_y) = ((f32::INFINITY, f32::NEG_INFINITY), (f32::INFINITY, f32::NEG_INFINITY));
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
        self.points.extend([sx + 2.0 / 3.0 * (qx - sx), sy + 2.0 / 3.0 * (qy - sy)]);
        self.points.extend([ex + 2.0 / 3.0 * (qx - ex), ey + 2.0 / 3.0 * (qy - ey)]);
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
    let a = if hex.len() == 8 { u8::from_str_radix(&hex[6..8], 16).ok()? as f32 / 255.0 } else { 1.0 };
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

/// True when `font` has a `vert` or `vrt2` substitution for `c` (so HarfRust handles it upright).
fn has_vertical_glyph(face: &FontRef<'_>, shaper_data: &ShaperData, c: char, script: harfrust::Script) -> bool {
    let Some(gid) = face.charmap().map(c) else { return false };
    let shaper = shaper_data.shaper(face).build();
    let mut buf = UnicodeBuffer::new();
    let mut s = [0u8; 4];
    buf.push_str(c.encode_utf8(&mut s));
    buf.set_direction(Direction::TopToBottom);
    buf.set_script(script);
    let feats = [
        Feature::new(HbTag::new(b"vert"), 1, ..),
        Feature::new(HbTag::new(b"vrt2"), 1, ..),
    ];
    let shaped = shaper.shape(buf, ShapeOptions::new().features(&feats));
    shaped.glyph_infos().first().is_some_and(|g| g.glyph_id != gid.to_u32())
}

/// UAX #50 vertical orientation: Rotated (R) always rotates 90° CW; TransformedRotated (Tr) rotates
/// unless the font supplies an explicit `vert`/`vrt2` vertical glyph form.
fn rotates_in_vertical(
    vo_map: &CodePointMapDataBorrowed<'static, VerticalOrientation>,
    face: &FontRef<'_>,
    shaper_data: &ShaperData,
    font_idx: usize,
    c: char,
    script: harfrust::Script,
    memo: &mut HashMap<(usize, char), bool>,
) -> bool {
    match vo_map.get(c) {
        VerticalOrientation::Upright | VerticalOrientation::TransformedUpright => false,
        VerticalOrientation::Rotated => true,
        VerticalOrientation::TransformedRotated => *memo
            .entry((font_idx, c))
            .or_insert_with(|| !has_vertical_glyph(face, shaper_data, c, script)),
        _ => false,
    }
}

/// Computes UAX #14 / CSS `line-break` break opportunities as a per-character boolean mask
/// (`breaks[i] == true` means a line/column break is permitted immediately before `chars[i]`).
fn line_break_mask(words: &str, kinsoku: &str) -> Vec<bool> {
    let n = words.chars().count();
    let mut mask = vec![false; n + 1];
    let strictness = match kinsoku.trim() {
        "strict" => LineBreakStrictness::Strict,
        "loose" => LineBreakStrictness::Loose,
        "none" | "anywhere" => LineBreakStrictness::Anywhere,
        _ => LineBreakStrictness::Normal,
    };
    let mut opts = LineBreakOptions::default();
    opts.strictness = Some(strictness);
    opts.word_option = Some(LineBreakWordOption::Normal);
    let mut char_at = vec![usize::MAX; words.len() + 1];
    for (ci, (bi, _)) in words.char_indices().enumerate() {
        char_at[bi] = ci;
    }
    char_at[words.len()] = n;
    let segmenter = LineSegmenter::new_auto(opts);
    for byte_idx in segmenter.segment_str(words) {
        if let Some(&ci) = char_at.get(byte_idx) && ci != usize::MAX {
            mask[ci] = true;
        }
    }
    mask
}

/// Vertical-rl Japanese typesetting using HarfRust (`Direction::TopToBottom` + OpenType
/// `vert`/`vrt2`/`vpal`/`vhal`) and Skrifa outlines/metrics, with kinsoku & hanging punctuation.
#[allow(clippy::too_many_arguments)]
fn set_vertical(words: &str, styles: &str, fonts: &[Arc<Vec<u8>>], size: f32, line: f32, tracking: f32, slant: f32,
                wrap: f32, kinsoku: &str, hanging: bool, align: f32, features: &str,
                extras: TextExtras<'_>) -> Option<Text> {
    let first = FontRef::from_index(fonts.first()?.as_slice(), 0).ok()?;
    let m = first.metrics(Size::new(size), LocationRef::default());
    let chars: Vec<char> = words.chars().collect();
    let n = chars.len();
    let ranges = parse_range_styles(words, styles, &chars);
    let transforms = resolve_transforms(&ranges, n, true);

    // Load range fonts alongside the layer/fallback fonts.
    let mut font_bytes: Vec<Arc<Vec<u8>>> = fonts.to_vec();
    let mut font_by_path: HashMap<String, usize> = HashMap::new();
    for path in range_fonts(styles) {
        if let Some(b) = load_font_bytes(&path) {
            let idx = font_bytes.len();
            font_bytes.push(b);
            font_by_path.insert(path, idx);
        }
    }

    let base_feats = parse_features(features);
    let (doc_lang, doc_script) = resolve_locale(words, extras.locale);
    let script_map = CodePointMapData::<Script>::new();
    let vo_map = CodePointMapData::<VerticalOrientation>::new();
    let break_ok = if wrap > 0.0 { line_break_mask(words, kinsoku) } else { Vec::new() };
    let tracking_em = tracking / 1000.0;
    let slant_tan = slant.to_radians().tan();

    // Parse FontRef & ShaperData once per font and reuse across fallback, shaping, and outline drawing.
    let faces: Vec<Option<FontRef<'_>>> = font_bytes.iter().map(|b| FontRef::from_index(b, 0).ok()).collect();
    let shaper_datas: Vec<Option<ShaperData>> = faces.iter().map(|f| f.as_ref().map(ShaperData::new)).collect();

    // Pre-parse range declarations once per range instead of per character.
    enum VerticalDecl {
        FontSizePct(f32),
        FontSizePx(f32),
        LetterSpacingEm(f32),
        Color([f32; 4]),
        FontIdx(usize),
        Variations(Vec<Variation>),
        Features(Vec<([u8; 4], u32)>),
        GlyphId(u32),
        Tatechuyoko(bool),
    }
    struct ParsedVerticalRange {
        start: usize,
        end: usize,
        decls: Vec<VerticalDecl>,
    }
    let parsed_ranges: Vec<ParsedVerticalRange> = ranges
        .iter()
        .filter_map(|r| {
            let mut decls = Vec::with_capacity(r.decls.len());
            for (k, v) in &r.decls {
                match k.as_str() {
                    "font-size" => {
                        if let Some(pct) = v.strip_suffix('%').and_then(|s| s.trim().parse::<f32>().ok())
                            && pct.is_finite()
                            && pct > 0.0
                        {
                            decls.push(VerticalDecl::FontSizePct(pct.clamp(1.0, 2000.0)));
                        } else if let Some(px) = v.strip_suffix("px").and_then(|s| s.trim().parse::<f32>().ok())
                            && px.is_finite()
                            && px > 0.0
                        {
                            decls.push(VerticalDecl::FontSizePx(px.clamp(1.0, 4096.0)));
                        }
                    }
                    "letter-spacing" => {
                        if let Some(em) = v.strip_suffix("em").and_then(|s| s.trim().parse::<f32>().ok())
                            && em.is_finite()
                        {
                            decls.push(VerticalDecl::LetterSpacingEm(em.clamp(-10.0, 20.0)));
                        }
                    }
                    "color" => {
                        if let Some(c) = parse_hex_color(v) {
                            decls.push(VerticalDecl::Color(c));
                        }
                    }
                    "font-family" => {
                        if let Some(first_f) = v.split(',').next() {
                            let clean = first_f.trim().trim_matches(['\'', '"']);
                            if let Some(&idx) = font_by_path.get(clean) {
                                decls.push(VerticalDecl::FontIdx(idx));
                            }
                        }
                    }
                    "font-variation-settings" => {
                        decls.push(VerticalDecl::Variations(parse_variations(v)));
                    }
                    "font-feature-settings" => {
                        let parsed = parse_features(v);
                        if !parsed.is_empty() {
                            decls.push(VerticalDecl::Features(parsed));
                        }
                    }
                    "glyph-id" => {
                        if let Ok(gid) = v.trim().parse::<u32>() {
                            decls.push(VerticalDecl::GlyphId(gid));
                        }
                    }
                    "tatechuyoko" => {
                        let on = !matches!(v.trim().to_ascii_lowercase().as_str(), "0" | "off" | "false" | "none");
                        decls.push(VerticalDecl::Tatechuyoko(on));
                    }
                    _ => {}
                }
            }
            if decls.is_empty() {
                None
            } else {
                Some(ParsedVerticalRange { start: r.start, end: r.end, decls })
            }
        })
        .collect();

    // Per-character resolved attributes.
    struct CharStyle {
        font_idx: usize,
        size: f32,
        tracking_px: f32,
        color: Option<[f32; 4]>,
        variations: Vec<Variation>,
        features: Vec<([u8; 4], u32)>,
        glyph_id: Option<u32>,
        tatechuyoko: bool,
    }
    let mut cstyles = Vec::with_capacity(n);
    for i in 0..n {
        let mut font_idx = 0usize;
        let mut sz = size;
        let mut tr = tracking_em * size;
        let mut color = None;
        let mut vars = Vec::new();
        let mut feats_override: Vec<([u8; 4], u32)> = Vec::new();
        let mut glyph_id = None;
        let mut tatechuyoko = false;
        for r in &parsed_ranges {
            if i < r.start || i >= r.end {
                continue;
            }
            for decl in &r.decls {
                match decl {
                    VerticalDecl::FontSizePct(pct) => sz = size * pct / 100.0,
                    VerticalDecl::FontSizePx(px) => sz = *px,
                    VerticalDecl::LetterSpacingEm(em) => tr = em * sz,
                    VerticalDecl::Color(c) => color = Some(*c),
                    VerticalDecl::FontIdx(idx) => font_idx = *idx,
                    VerticalDecl::Variations(v) => vars = v.clone(),
                    VerticalDecl::Features(fs) => {
                        for &(tag, val) in fs {
                            if let Some(ex) = feats_override.iter_mut().find(|(t, _)| *t == tag) {
                                ex.1 = val;
                            } else {
                                feats_override.push((tag, val));
                            }
                        }
                    }
                    VerticalDecl::GlyphId(gid) => glyph_id = Some(*gid),
                    VerticalDecl::Tatechuyoko(on) => tatechuyoko = *on,
                }
            }
        }
        // Fallback to a later font when the chosen font lacks this character (unless GID is explicit).
        let ch = chars[i];
        if glyph_id.is_none() && ch != '\n' && ch != '\r' {
            let has_in = |idx: usize| faces[idx].as_ref().and_then(|f| f.charmap().map(ch)).is_some();
            if !has_in(font_idx) {
                for alt in 0..faces.len() {
                    if has_in(alt) {
                        font_idx = alt;
                        break;
                    }
                }
            }
        }
        cstyles.push(CharStyle {
            font_idx,
            size: sz,
            tracking_px: tr,
            color,
            variations: vars,
            features: feats_override,
            glyph_id,
            tatechuyoko,
        });
    }

    // Shape each character vertically with HarfRust to obtain glyph id, offsets, and advance.
    struct ShapedChar {
        font_idx: usize,
        glyph_id: u32,
        size: f32,
        advance_y: f32,
        x_offset: f32,
        y_offset: f32,
        rotate_cw: bool,
        color: Option<[f32; 4]>,
        coords: Vec<F2Dot14>,
    }

    let mut rot_memo: HashMap<(usize, char), bool> = HashMap::new();
    let mut shaped_chars: Vec<Vec<ShapedChar>> = (0..n).map(|_| Vec::new()).collect();
    let mut run_start = 0usize;
    while run_start < n {
        if chars[run_start] == '\n' || chars[run_start] == '\r' {
            run_start += 1;
            continue;
        }
        let cs0 = &cstyles[run_start];
        let Some(face) = faces[cs0.font_idx].as_ref() else {
            run_start += 1;
            continue;
        };
        let Some(shaper_data) = shaper_datas[cs0.font_idx].as_ref() else {
            run_start += 1;
            continue;
        };
        let script0 = harfrust_script_of(script_map.get(chars[run_start]), doc_script);
        let rot0 = rotates_in_vertical(&vo_map, face, shaper_data, cs0.font_idx, chars[run_start], script0, &mut rot_memo);

        let mut run_end = run_start + 1;
        while run_end < n {
            let ch = chars[run_end];
            if ch == '\n' || ch == '\r' {
                break;
            }
            let cs = &cstyles[run_end];
            if cs.font_idx != cs0.font_idx
                || cs.size.to_bits() != cs0.size.to_bits()
                || cs.color != cs0.color
                || cs.features != cs0.features
                || cs.glyph_id != cs0.glyph_id
                || cs.tatechuyoko != cs0.tatechuyoko
                || cs.variations.len() != cs0.variations.len()
                || cs.variations.iter().zip(&cs0.variations).any(|(a, b)| a.tag != b.tag || a.value.to_bits() != b.value.to_bits())
            {
                break;
            }
            let sc = harfrust_script_of(script_map.get(ch), doc_script);
            let rot = rotates_in_vertical(&vo_map, face, shaper_data, cs.font_idx, ch, sc, &mut rot_memo);
            if sc != script0 || rot != rot0 {
                break;
            }
            run_end += 1;
        }

        let upem = face.metrics(Size::new(cs0.size), LocationRef::default()).units_per_em as f32;
        let scale = if upem > 0.0 { cs0.size / upem } else { 1.0 };
        let inst = ShaperInstance::from_variations(face, cs0.variations.iter().copied());
        let coords: Vec<F2Dot14> = inst.coords().iter().map(|c| F2Dot14::from_bits(c.to_bits())).collect();
        let shaper = shaper_data.shaper(face).instance(Some(&inst)).build();
        let gm = face.metrics(Size::new(cs0.size), LocationRef::new(&coords));

        let mut feats = Vec::with_capacity(base_feats.len() + cs0.features.len() + 2);
        if !rot0 {
            feats.push(Feature::new(HbTag::new(b"vert"), 1, ..));
            feats.push(Feature::new(HbTag::new(b"vrt2"), 1, ..));
        }
        for &(tag, val) in base_feats.iter().chain(cs0.features.iter()) {
            let mapped = if !rot0 {
                match &tag {
                    b"palt" => *b"vpal",
                    b"halt" => *b"vhal",
                    b"kern" => *b"vkrn",
                    b"pkna" => *b"vkna",
                    _ => tag,
                }
            } else {
                tag
            };
            feats.push(Feature::new(HbTag::new(&mapped), val, ..));
        }

        let mut buf = UnicodeBuffer::new();
        let mut run_str = String::new();
        let mut byte_to_char: Vec<(u32, usize)> = Vec::with_capacity(run_end - run_start);
        for idx in run_start..run_end {
            byte_to_char.push((run_str.len() as u32, idx));
            run_str.push(chars[idx]);
        }
        buf.push_str(&run_str);
        if rot0 {
            buf.set_direction(Direction::LeftToRight);
            buf.guess_segment_properties();
        } else {
            buf.set_direction(Direction::TopToBottom);
            buf.set_script(script0);
            if let Ok(lang) = Language::from_str(doc_lang) {
                buf.set_language(lang);
            }
        }
        let out_buf = shaper.shape(buf, ShapeOptions::new().features(&feats));
        let visual_h = gm.cap_height.unwrap_or_else(|| (gm.ascent + gm.descent).max(gm.ascent * 0.7));
        for (info, pos) in out_buf.glyph_infos().iter().zip(out_buf.glyph_positions().iter()) {
            let idx = match byte_to_char.binary_search_by_key(&info.cluster, |&(b, _)| b) {
                Ok(pos_i) => byte_to_char[pos_i].1,
                Err(ins) => byte_to_char[ins.saturating_sub(1)].1,
            };
            let cs = &cstyles[idx];
            let first_in_cluster = shaped_chars[idx].is_empty();
            let (adv_y, xo, yo) = if rot0 {
                (pos.x_advance as f32 * scale, -0.5 * visual_h, pos.y_offset as f32 * scale)
            } else {
                let raw_adv = (-pos.y_advance as f32 * scale).max(0.0);
                // Combining marks in the same cluster legitimately have zero advance; only the base glyph falls back to em-size.
                let adv = if raw_adv > 1.0 || !first_in_cluster { raw_adv } else { cs.size };
                (adv, pos.x_offset as f32 * scale, -pos.y_offset as f32 * scale)
            };
            shaped_chars[idx].push(ShapedChar {
                font_idx: cs.font_idx,
                glyph_id: cs.glyph_id.unwrap_or(info.glyph_id),
                size: cs.size,
                advance_y: (adv_y + if first_in_cluster { cs.tracking_px } else { 0.0 }).max(0.0),
                x_offset: xo,
                y_offset: yo,
                rotate_cw: rot0 && cs.glyph_id.is_none(),
                color: cs.color,
                coords: coords.clone(),
            });
        }
        run_start = run_end;
    }

    let char_adv = |idx: usize| -> f32 { shaped_chars[idx].iter().map(|s| s.advance_y).sum() };

    let col_height = |c: &[usize]| -> f32 {
        let mut h = 0.0f32;
        let mut pos = 0usize;
        while pos < c.len() {
            let idx = c[pos];
            if cstyles[idx].tatechuyoko {
                let mut end = pos + 1;
                while end < c.len() && end - pos < 4 && cstyles[c[end]].tatechuyoko {
                    end += 1;
                }
                h += (cstyles[idx].size + cstyles[idx].tracking_px).max(0.0);
                pos = end;
                continue;
            }
            let is_last = pos + 1 == c.len();
            if !(hanging && is_last && is_hanging_punct(chars[idx])) {
                h += char_adv(idx);
            }
            pos += 1;
        }
        h
    };

    // Partition into columns respecting `\n`, column wrap height, tatechuyoko groups, kinsoku, and hanging punctuation.
    let mut columns: Vec<Vec<usize>> = Vec::new();
    let mut col: Vec<usize> = Vec::new();
    let mut col_h = 0.0f32;
    let mut i = 0usize;
    while i < n {
        if chars[i] == '\r' {
            i += 1;
            continue;
        }
        if chars[i] == '\n' {
            columns.push(std::mem::take(&mut col));
            col_h = 0.0;
            i += 1;
            continue;
        }
        // Keep 1..=4 consecutive tatechuyoko chars together as one indivisible vertical cell.
        if cstyles[i].tatechuyoko {
            let mut end = i + 1;
            while end < n && end - i < 4 && chars[end] != '\n' && chars[end] != '\r' && cstyles[end].tatechuyoko {
                end += 1;
            }
            let group_adv = (cstyles[i].size + cstyles[i].tracking_px).max(0.0);
            if wrap > 0.0 && !col.is_empty() && col_h + group_adv > wrap + 0.5 {
                columns.push(std::mem::take(&mut col));
                col_h = 0.0;
            }
            for k in i..end {
                col.push(k);
            }
            col_h += group_adv;
            i = end;
            continue;
        }
        let adv = char_adv(i);
        if wrap > 0.0 && !col.is_empty() && col_h + adv > wrap + 0.5 {
            // Hanging punctuation: allow one trailing punctuation mark past the column measure.
            if hanging && is_hanging_punct(chars[i]) {
                col.push(i);
                columns.push(std::mem::take(&mut col));
                col_h = 0.0;
                i += 1;
                continue;
            }
            // ICU4X LineSegmenter kinsoku: when breaking before `chars[i]` is forbidden,
            // backtrack to the nearest legal UAX #14 break opportunity in the current column.
            if !break_ok[i] {
                if let Some(split_pos) = (1..col.len()).rev().find(|&k| break_ok[col[k]] && !cstyles[col[k]].tatechuyoko)
                {
                    let carry = col.split_off(split_pos);
                    columns.push(std::mem::take(&mut col));
                    col = carry;
                    col_h = col_height(&col);
                    continue;
                }
            }
            columns.push(std::mem::take(&mut col));
            col_h = 0.0;
        }
        col.push(i);
        col_h += adv;
        i += 1;
    }
    if !col.is_empty() || columns.is_empty() {
        columns.push(col);
    }

    let col_pitch = size * line.max(0.5);
    let num_cols = columns.len();
    let tallest = columns.iter().map(|c| col_height(c)).fold(0.0f32, f32::max).max(size);

    let mut out = Text {
        verbs: Vec::new(),
        points: Vec::new(),
        lines: Vec::new(),
        letters: vec![[0.0; 5]; n],
        letter_ys: vec![[0.0; 4]; n],
        colors: Vec::new(),
        color_layers: Vec::new(),
        svg_glyphs: Vec::new(),
        font: [m.ascent, -m.descent],
        clean_words: String::new(),
        effective_size: size,
    };
    // Vertical-rl: column 0 sits at the rightmost x, progressing left by `col_pitch`.
    for (col_idx, col_chars) in columns.iter().enumerate() {
        let cx = (num_cols - 1 - col_idx) as f32 * col_pitch + 0.5 * size;
        let ch_total = col_height(col_chars);
        let col_top = align * (tallest - ch_total).max(0.0);
        let mut y = col_top;
        let mut pos = 0usize;
        while pos < col_chars.len() {
            let idx = col_chars[pos];
            // Tatechuyoko (縦中横): group 1..=4 consecutive flagged chars into one upright horizontal cell.
            if cstyles[idx].tatechuyoko {
                let mut end = pos + 1;
                while end < col_chars.len() && end - pos < 4 && cstyles[col_chars[end]].tatechuyoko {
                    end += 1;
                }
                let cell_size = cstyles[idx].size;
                let mut entries: Vec<(usize, usize, GlyphId, f32, f32, Vec<F2Dot14>, Option<[f32; 4]>)> = Vec::new();
                let mut total_w = 0.0f32;
                for &ci in &col_chars[pos..end] {
                    if let Some(sc) = shaped_chars[ci].first()
                        && let Some(face) = faces[sc.font_idx].as_ref()
                    {
                        let gid = cstyles[ci]
                            .glyph_id
                            .map(GlyphId::new)
                            .or_else(|| face.charmap().map(chars[ci]))
                            .unwrap_or(GlyphId::new(sc.glyph_id));
                        let gm = face.glyph_metrics(Size::new(sc.size), LocationRef::new(&sc.coords));
                        let aw = gm.advance_width(gid).unwrap_or(sc.size * 0.5);
                        total_w += aw;
                        entries.push((ci, sc.font_idx, gid, sc.size, aw, sc.coords.clone(), sc.color));
                    }
                }
                let compress = if total_w > 0.0 && cell_size > 0.0 && total_w > cell_size * 1.05 {
                    (cell_size * 1.05) / total_w
                } else {
                    1.0
                };
                let drawn_w = total_w * compress;
                let mut gx = cx - 0.5 * drawn_w;
                let cluster_y0 = y;
                for (ci, fi, gid, sc_size, aw, coords, color) in entries {
                    let Some(face) = faces[fi].as_ref() else { continue };
                    let fm = face.metrics(Size::new(sc_size * compress), LocationRef::new(&coords));
                    let mut ink = (f32::INFINITY, f32::NEG_INFINITY);
                    let mut ink_y = (f32::INFINITY, f32::NEG_INFINITY);
                    let gy = y + fm.ascent + 0.5 * (cell_size - (fm.ascent + (-fm.descent).max(0.0))).max(0.0);
                    let pt_start = out.points.len();
                    let cl_start = out.color_layers.len();
                    let svg_start = out.svg_glyphs.len();
                    if let Some(o) = face.outline_glyphs().get(gid) {
                        let ds = DrawSettings::unhinted(Size::new(sc_size * compress), LocationRef::new(&coords));
                        draw_outline(&mut out, &o, ds, (gx, gy), slant_tan, false, &mut ink, &mut ink_y);
                    }
                    let moved = transforms.get(ci).is_some_and(|tf| !tf.is_identity());
                    if moved {
                        let piv = if ink.0 <= ink.1 && ink_y.0 <= ink_y.1 {
                            (0.5 * (ink.0 + ink.1), 0.5 * (ink_y.0 + ink_y.1))
                        } else {
                            (gx + 0.5 * aw * compress, cluster_y0 + 0.5 * cell_size)
                        };
                        let res = apply_glyph_transform(
                            &transforms[ci], sc_size, piv, &mut out.points[pt_start..],
                            &mut out.color_layers[cl_start..], &mut out.svg_glyphs[svg_start..],
                        );
                        ink = res.0;
                        ink_y = res.1;
                    }
                    let (a, b) = if ink.0 <= ink.1 { ink } else { (0.0, 0.0) };
                    let (ya, yb) = if ink_y.0 <= ink_y.1 { ink_y } else { (0.0, 0.0) };
                    out.letters[ci] = [gx, aw * compress, a, b, col_idx as f32];
                    out.letter_ys[ci] = [cluster_y0, cell_size, ya, yb];
                    if let Some(c) = color {
                        if moved && ink.0 <= ink.1 && ink_y.0 <= ink_y.1 {
                            out.colors.push([
                                a - 2.0, ya - 2.0, (b - a) + 4.0, (yb - ya) + 4.0,
                                c[0], c[1], c[2], c[3],
                            ]);
                        } else {
                            out.colors.push([gx, cluster_y0, aw * compress, cell_size, c[0], c[1], c[2], c[3]]);
                        }
                    }
                    gx += aw * compress;
                }
                y += (cell_size + cstyles[idx].tracking_px).max(0.0);
                pos = end;
                continue;
            }
            pos += 1;
            let glyphs = &shaped_chars[idx];
            if glyphs.is_empty() { continue; }
            let mut ink = (f32::INFINITY, f32::NEG_INFINITY);
            let mut ink_y = (f32::INFINITY, f32::NEG_INFINITY);
            let cluster_y0 = y;
            let mut cluster_adv = 0.0f32;
            let first_size = glyphs[0].size;
            let first_color = glyphs[0].color;
            let pt_start = out.points.len();
            let cl_start = out.color_layers.len();
            let svg_start = out.svg_glyphs.len();
            for sc in glyphs {
                let Some(face) = faces[sc.font_idx].as_ref() else { continue };
                let outlines = face.outline_glyphs();
                let gm = face.metrics(Size::new(sc.size), LocationRef::new(&sc.coords));
                let glyph_metrics = face.glyph_metrics(Size::new(sc.size), LocationRef::new(&sc.coords));
                let (gx, gy) = if sc.rotate_cw {
                    (cx + sc.x_offset, y + sc.y_offset)
                } else {
                    // Center horizontal advance around column axis `cx`, placing baseline at y + ascent.
                    let gw = glyph_metrics.advance_width(sc.glyph_id.into()).unwrap_or(sc.size);
                    (cx - 0.5 * gw + sc.x_offset, y + gm.ascent + sc.y_offset)
                };
                let gid = GlyphId::new(sc.glyph_id);
                let fg = sc.color.unwrap_or([1.0, 1.0, 1.0, 1.0]);
                let is_color = extract_color_glyph(
                    face,
                    gid,
                    sc.size,
                    &sc.coords,
                    (gx, gy),
                    if sc.rotate_cw { 0.0 } else { slant_tan },
                    sc.rotate_cw,
                    extras.palette,
                    fg,
                    &mut out.color_layers,
                    &mut out.svg_glyphs,
                    &mut ink,
                    &mut ink_y,
                );
                if !is_color
                    && let Some(o) = outlines.get(gid)
                {
                    let ds = DrawSettings::unhinted(Size::new(sc.size), LocationRef::new(&sc.coords));
                    let it = if sc.rotate_cw { 0.0 } else { slant_tan };
                    draw_outline(&mut out, &o, ds, (gx, gy), it, sc.rotate_cw, &mut ink, &mut ink_y);
                }
                y += sc.advance_y;
                cluster_adv += sc.advance_y;
            }
            let moved = transforms.get(idx).is_some_and(|tf| !tf.is_identity());
            if moved {
                let piv = if ink.0 <= ink.1 && ink_y.0 <= ink_y.1 {
                    (0.5 * (ink.0 + ink.1), 0.5 * (ink_y.0 + ink_y.1))
                } else {
                    (cx, cluster_y0 + 0.5 * cluster_adv)
                };
                let res = apply_glyph_transform(
                    &transforms[idx], first_size, piv, &mut out.points[pt_start..],
                    &mut out.color_layers[cl_start..], &mut out.svg_glyphs[svg_start..],
                );
                ink = res.0;
                ink_y = res.1;
            }
            let (a, b) = if ink.0 <= ink.1 { ink } else { (0.0, 0.0) };
            let (ya, yb) = if ink_y.0 <= ink_y.1 { ink_y } else { (0.0, 0.0) };
            out.letters[idx] = [cx - 0.5 * first_size, first_size, a, b, col_idx as f32];
            out.letter_ys[idx] = [cluster_y0, cluster_adv, ya, yb];
            if let Some(c) = first_color {
                if moved && ink.0 <= ink.1 && ink_y.0 <= ink_y.1 {
                    out.colors.push([a - 2.0, ya - 2.0, (b - a) + 4.0, (yb - ya) + 4.0, c[0], c[1], c[2], c[3]]);
                } else {
                    let (rx, ry, rw, rh) = (cx - 0.5 * first_size, cluster_y0, first_size, cluster_adv);
                    if let Some(prev) = out.colors.last_mut()
                        && (prev[0] - rx).abs() < 1e-3
                        && (prev[2] - rw).abs() < 1e-3
                        && ((prev[1] + prev[3]) - ry).abs() < 1e-3
                        && prev[4..8] == c
                    {
                        prev[3] += rh;
                    } else {
                        out.colors.push([rx, ry, rw, rh, c[0], c[1], c[2], c[3]]);
                    }
                }
            }
        }
        out.lines.push([col_top, 0.0, (y - col_top).max(0.0), cx - 0.5 * size, size]);
    }
    Some(out)
}

/// Per-line horizontal placement slot produced by shape-inside / shape-outside breaking.
#[derive(Clone, Copy)]
struct LineSlot {
    x_start: f32,
    slot_w: f32,
    y_top: f32,
}

/// Breaks `laid` line-by-line across horizontal intervals carved by `box_shape` and `avoid_shape`.
fn break_layout_in_shape<B: parley::Brush>(
    laid: &mut Layout<B>,
    wrap: f32,
    size: f32,
    box_ref_size: f32,
    line_mult: f32,
    extras: TextExtras<'_>,
) -> Vec<LineSlot> {
    let ref_sz = box_ref_size.max(size).max(1.0);
    let box_w = if wrap > 0.0 { wrap } else { (ref_sz * 12.0).max(ref_sz * 2.0) };
    let line_h = (size * line_mult.max(0.6)).max(1.0);
    let est_box_h = box_w.max(ref_sz * line_mult.max(0.6) * 4.0);
    let box_polys = build_shape_polygons(extras.box_shape, box_w, est_box_h, false);
    let avoid_polys = build_shape_polygons(extras.avoid_shape, box_w, est_box_h, true);
    if box_polys.is_empty() && avoid_polys.is_empty() {
        laid.break_all_lines(if wrap > 0.0 { Some(wrap) } else { None });
        return Vec::new();
    }

    let avoid_pad_px = extras.avoid_pad.max(0.0) * size;
    let min_slot = (size * 0.75).max(8.0);
    let mut slots = Vec::new();
    let mut breaker = laid.break_lines();
    breaker.state_mut().set_layout_max_advance(f32::INFINITY);
    let mut y = 0.0f32;
    let mut guard = 0usize;

    while !breaker.is_done() && guard < 1024 {
        guard += 1;
        let intervals = if y < est_box_h {
            band_intervals(y, y + line_h, box_w, &box_polys, &avoid_polys, avoid_pad_px, min_slot)
        } else {
            // Once past the shape's vertical extent, fall back to full box width so no text vanishes.
            vec![(0.0, box_w)]
        };
        if intervals.is_empty() {
            y += line_h * 0.5;
            continue;
        }
        let mut produced = false;
        for (x0, x1) in intervals {
            if breaker.is_done() {
                break;
            }
            let sw = (x1 - x0).max(min_slot);
            breaker.state_mut().set_line_max_advance(sw);
            breaker.state_mut().set_line_y(y as f64);
            if breaker.break_next().is_some() {
                slots.push(LineSlot { x_start: x0, slot_w: sw, y_top: y });
                produced = true;
            }
        }
        if !produced {
            break;
        }
        y += line_h;
    }
    breaker.finish();
    slots
}

/// Inserts soft-hyphens when `hyphens` is enabled and returns `(shaped_words, orig_char_count, shaped_byte_to_orig_char)`.
fn prepare_hyphenated(words: &str, hyphens: bool, wrap: f32) -> (String, usize, Vec<usize>) {
    let orig_count = words.chars().count();
    let shaped = if hyphens && wrap > 0.0 {
        insert_hyphen_opportunities(words)
    } else {
        words.to_string()
    };
    let mut byte_to_orig = vec![usize::MAX; shaped.len() + 1];
    let mut orig_iter = words.chars().enumerate().peekable();
    for (bi, ch) in shaped.char_indices() {
        if let Some(&(oi, oc)) = orig_iter.peek()
            && oc == ch
        {
            byte_to_orig[bi] = oi;
            orig_iter.next();
        }
    }
    (shaped, orig_count, byte_to_orig)
}

/// Remaps positional `start count` lines in `styles` when soft-hyphens were inserted into `shaped_words`.
fn remap_styles_for_hyphens(orig_words: &str, shaped_words: &str, styles: &str) -> String {
    if styles.trim().is_empty() || orig_words == shaped_words {
        return styles.to_string();
    }
    let mut orig_to_shaped = Vec::new();
    let mut shaped_chars = shaped_words.chars().enumerate().peekable();
    for oc in orig_words.chars() {
        while let Some(&(si, sc)) = shaped_chars.peek() {
            shaped_chars.next();
            if sc == oc {
                orig_to_shaped.push(si);
                break;
            }
        }
    }
    let shaped_len = shaped_words.chars().count();
    let mut out = Vec::new();
    for line in styles.lines() {
        if let Some(ParsedRule::Pos(start, count, decls)) = parse_rule_line(line) {
            if let Some(&ns) = orig_to_shaped.get(start) {
                let end_orig = start.saturating_add(count);
                let ne = orig_to_shaped.get(end_orig).copied().unwrap_or(shaped_len);
                let nc = ne.saturating_sub(ns).max(1);
                out.push(format!("{ns} {nc} {decls}"));
                continue;
            }
        }
        out.push(line.to_string());
    }
    out.join("\n")
}

/// Extracts glyph outlines, color-font layers, line metrics, per-character boxes, and optional span colors from a Parley `Layout`.
#[allow(clippy::too_many_arguments)]
fn extract_layout_text<B: parley::Brush, F>(
    shaped_words: &str,
    orig_char_count: usize,
    byte_to_orig: &[usize],
    laid: &Layout<B>,
    font_metrics: [f32; 2],
    size: f32,
    align: f32,
    hanging: bool,
    extras: TextExtras<'_>,
    glyph_id_overrides: &HashMap<usize, u32>,
    glyph_transforms: &[GlyphTransform],
    slots: &[LineSlot],
    mut brush_color: F,
) -> Text
where
    F: FnMut(&B) -> Option<[f32; 4]>,
{
    let tab_stops: Vec<TabStop> = parse_tab_stops(extras.tab_stops);
    let mut out = Text {
        verbs: Vec::new(),
        points: Vec::new(),
        lines: Vec::new(),
        letters: vec![[0.0; 5]; orig_char_count],
        letter_ys: vec![[0.0; 4]; orig_char_count],
        colors: Vec::new(),
        color_layers: Vec::new(),
        svg_glyphs: Vec::new(),
        font: font_metrics,
        clean_words: String::new(),
        effective_size: 0.0,
    };

    // Measure each line's visible advance (excluding one trailing hanging punctuation when enabled).
    let line_hang: Vec<f32> = laid
        .lines()
        .map(|l| {
            if !hanging {
                return 0.0;
            }
            let r = l.text_range();
            let slice = shaped_words.get(r.start..r.end).unwrap_or("").trim_end_matches(['\n', '\r']);
            let Some(last_ch) = slice.chars().last() else { return 0.0 };
            if !is_hanging_punct(last_ch) {
                return 0.0;
            }
            let last_byte = r.start + slice.len() - last_ch.len_utf8();
            for item in l.items() {
                if let PositionedLayoutItem::GlyphRun(g) = item {
                    for cl in g.run().visual_clusters() {
                        if cl.text_range().start == last_byte {
                            return cl.advance();
                        }
                    }
                }
            }
            0.0
        })
        .collect();

    // Pre-pass: resolve custom tab stops across every line before measuring `widest`,
    // so mixed tab and non-tab lines align accurately.
    let line_tabs: Vec<(bool, Vec<f32>, f32, Vec<crate::text_flow::TabLeaderSpan>)> = laid
        .lines()
        .map(|l| {
            let line_slice = shaped_words.get(l.text_range()).unwrap_or("");
            if tab_stops.is_empty() || !line_slice.contains('\t') {
                return (false, Vec::new(), l.metrics().advance, Vec::new());
            }
            let mut line_clusters: Vec<(char, f32)> = Vec::new();
            let mut pre_read = HashMap::<usize, usize>::new();
            for item in l.items() {
                let PositionedLayoutItem::GlyphRun(g) = item else { continue };
                let run = g.run();
                let from = pre_read.entry(run.index()).or_insert(0);
                let clusters: Vec<_> =
                    run.visual_clusters().skip(*from).take_while(|c| c.style_index() == g.style_index()).collect();
                *from += clusters.len();
                for cl in clusters {
                    let ch = shaped_words.get(cl.text_range()).and_then(|s| s.chars().next()).unwrap_or(' ');
                    line_clusters.push((ch, cl.advance()));
                }
            }
            let (xs, total_w, leaders) = resolve_line_tabs(&line_clusters, &tab_stops, size);
            (true, xs, total_w, leaders)
        })
        .collect();

    let widest = line_tabs
        .iter()
        .enumerate()
        .map(|(k, (_, _, w, _))| (*w - line_hang[k]).max(0.0))
        .fold(0.0, f32::max);

    for (k, l) in laid.lines().enumerate() {
        let lm = l.metrics();
        let line_slice = shaped_words.get(l.text_range()).unwrap_or("");
        let (line_has_tabs, ref tab_cluster_xs, tab_total_w, ref tab_leaders) = line_tabs[k];
        let line_ends_soft_hyphen = line_slice.trim_end_matches(['\n', '\r']).ends_with('\u{00AD}');

        let vis_adv = (tab_total_w - line_hang[k]).max(0.0);
        let (shift, baseline_delta) = if let Some(slot) = slots.get(k) {
            let sx = slot.x_start + align * (slot.slot_w - vis_adv).max(0.0);
            let line_ascent = (lm.baseline - lm.block_min_coord).max(font_metrics[0]);
            let target_base = slot.y_top + line_ascent;
            (sx, target_base - lm.baseline)
        } else {
            (align * (widest - vis_adv).max(0.0), 0.0)
        };
        let across = |x: f32| shift + x;
        let line_baseline = lm.baseline + baseline_delta;

        let (mut up, mut down) = (0.0f32, 0.0f32);
        let mut read = HashMap::<usize, usize>::new();
        let mut cluster_flat_idx = 0usize;
        let mut last_run_font: Option<(parley::FontData, Vec<F2Dot14>, f32, f32, f32)> = None;
        let mut line_end_x = 0.0f32;

        for item in l.items() {
            let PositionedLayoutItem::GlyphRun(g) = item else { continue };
            let run = g.run();
            let font = run.font();
            let Ok(face) = FontRef::from_index(font.data.data(), font.index) else { continue };
            let coords: Vec<F2Dot14> = run.normalized_coords().iter().map(|c| F2Dot14::from_bits(c.to_bits())).collect();
            let fm = run.font_metrics();
            (up, down) = (up.max(fm.ascent), down.max(fm.descent));
            let outlines = face.outline_glyphs();
            let settings = || DrawSettings::unhinted(Size::new(run.font_size()), LocationRef::new(&coords));
            let italic = run.synthesis().skew().map_or(0.0, |a| a.to_radians().tan());
            let run_baseline = g.baseline() + baseline_delta;
            let run_color = brush_color(&g.style().brush);
            let fg_rgba = run_color.unwrap_or([1.0, 1.0, 1.0, 1.0]);
            last_run_font = Some((font.clone(), coords.clone(), run.font_size(), italic, run_baseline));

            let mut x = g.offset();
            let start = x;
            let (mut run_min_x, mut run_max_x) = (f32::INFINITY, f32::NEG_INFINITY);
            let from = read.entry(run.index()).or_insert(0);
            let clusters: Vec<_> =
                run.visual_clusters().skip(*from).take_while(|c| c.style_index() == g.style_index()).collect();
            *from += clusters.len();

            for cluster in clusters {
                let cx_base = if line_has_tabs && cluster_flat_idx < tab_cluster_xs.len() {
                    tab_cluster_xs[cluster_flat_idx]
                } else {
                    x
                };
                cluster_flat_idx += 1;

                let cl_slice = shaped_words.get(cluster.text_range()).unwrap_or("");
                let is_tab_or_shy = cl_slice == "\t" || cl_slice == "\u{00AD}";
                let orig_idx = byte_to_orig.get(cluster.text_range().start).copied().unwrap_or(usize::MAX);
                let gid_override = if orig_idx != usize::MAX {
                    glyph_id_overrides.get(&orig_idx).copied()
                } else {
                    None
                };

                let mut ink = (f32::INFINITY, f32::NEG_INFINITY);
                let mut ink_y = (f32::INFINITY, f32::NEG_INFINITY);
                let mut gx = cx_base;
                let pt_start = out.points.len();
                let cl_start = out.color_layers.len();
                let svg_start = out.svg_glyphs.len();

                if let Some(ogid) = gid_override {
                    let gid = GlyphId::new(ogid);
                    let is_color = extract_color_glyph(
                        &face, gid, run.font_size(), &coords, (across(gx), run_baseline), italic, false,
                        extras.palette, fg_rgba, &mut out.color_layers, &mut out.svg_glyphs, &mut ink, &mut ink_y,
                    );
                    if !is_color
                        && let Some(o) = outlines.get(gid)
                    {
                        draw_outline(
                            &mut out, &o, settings(), (across(gx), run_baseline),
                            italic, false, &mut ink, &mut ink_y,
                        );
                    }
                } else if !is_tab_or_shy {
                    for glyph in cluster.glyphs() {
                        let gid = GlyphId::new(glyph.id);
                        let at = (across(gx + glyph.x), run_baseline + glyph.y);
                        let is_color = extract_color_glyph(
                            &face, gid, run.font_size(), &coords, at, italic, false,
                            extras.palette, fg_rgba, &mut out.color_layers, &mut out.svg_glyphs, &mut ink, &mut ink_y,
                        );
                        if !is_color
                            && let Some(o) = outlines.get(gid)
                        {
                            draw_outline(&mut out, &o, settings(), at, italic, false, &mut ink, &mut ink_y);
                        }
                        gx += glyph.advance;
                    }
                }

                if orig_idx != usize::MAX && orig_idx < orig_char_count {
                    if let Some(tf) = glyph_transforms.get(orig_idx)
                        && !tf.is_identity()
                    {
                        let piv = if ink.0 <= ink.1 && ink_y.0 <= ink_y.1 {
                            (0.5 * (ink.0 + ink.1), 0.5 * (ink_y.0 + ink_y.1))
                        } else {
                            (across(cx_base) + 0.5 * cluster.advance(), line_baseline - 0.5 * fm.ascent)
                        };
                        let res = apply_glyph_transform(
                            tf, run.font_size(), piv, &mut out.points[pt_start..],
                            &mut out.color_layers[cl_start..], &mut out.svg_glyphs[svg_start..],
                        );
                        ink = res.0;
                        ink_y = res.1;
                        if let Some(c) = run_color
                            && ink.0 <= ink.1
                            && ink_y.0 <= ink_y.1
                        {
                            out.colors.push([
                                ink.0 - 2.0, ink_y.0 - 2.0, (ink.1 - ink.0) + 4.0, (ink_y.1 - ink_y.0) + 4.0,
                                c[0], c[1], c[2], c[3],
                            ]);
                        }
                    }
                    let (a, b) = if ink.0 <= ink.1 { ink } else { (0.0, 0.0) };
                    let (ya, yb) = if ink_y.0 <= ink_y.1 { ink_y } else { (0.0, 0.0) };
                    out.letters[orig_idx] = [across(cx_base), cluster.advance(), a, b, k as f32];
                    out.letter_ys[orig_idx] = [line_baseline - fm.ascent, fm.ascent + fm.descent, ya, yb];
                }
                x += cluster.advance();
                run_min_x = run_min_x.min(cx_base);
                run_max_x = run_max_x.max(cx_base + cluster.advance());
                line_end_x = line_end_x.max(cx_base + cluster.advance());
            }
            if let Some(c) = run_color {
                let (top, bottom) = (lm.block_min_coord + baseline_delta, lm.block_max_coord + baseline_delta);
                let (cs, ce) = if line_has_tabs && run_min_x <= run_max_x {
                    (run_min_x, run_max_x)
                } else {
                    (start, x)
                };
                out.colors.push([across(cs), top, ce - cs, bottom - top, c[0], c[1], c[2], c[3]]);
            }
        }

        // Stamp tab leader glyphs across any tab gaps that requested a leader.
        if !tab_leaders.is_empty()
            && let Some((ref fdata, ref coords, fsize, italic, rbase)) = last_run_font
            && fsize.is_finite()
            && fsize > 0.0
            && let Ok(face) = FontRef::from_index(fdata.data.data(), fdata.index)
        {
            let outlines = face.outline_glyphs();
            let gm = face.glyph_metrics(Size::new(fsize), LocationRef::new(coords));
            for span in tab_leaders {
                let Some(gid) = face.charmap().map(span.ch) else { continue };
                let Some(o) = outlines.get(gid) else { continue };
                let glyph_adv = gm.advance_width(gid).unwrap_or(fsize * 0.35).max(fsize * 0.15);
                let step = if matches!(span.ch, '.' | '·' | '•') {
                    (glyph_adv * 1.4).max(fsize * 0.35)
                } else {
                    glyph_adv
                };
                if !(step > 0.0 && step.is_finite()) {
                    continue;
                }
                let margin = fsize * 0.2;
                let mut lx = span.x_start + margin;
                let limit_x = span.x_end - margin - glyph_adv * 0.5;
                let mut steps = 0usize;
                while lx <= limit_x && steps < 512 {
                    steps += 1;
                    let ds = DrawSettings::unhinted(Size::new(fsize), LocationRef::new(coords));
                    draw_outline_plain(&mut out, &o, ds, (across(lx), rbase), italic);
                    lx += step;
                }
            }
        }

        // Stamp a trailing '-' glyph when this line broke on a soft-hyphen (`\u{00AD}`).
        let mut final_vis_adv = vis_adv;
        if line_ends_soft_hyphen
            && let Some((ref fdata, ref coords, fsize, italic, rbase)) = last_run_font
            && let Ok(face) = FontRef::from_index(fdata.data.data(), fdata.index)
            && let Some(gid) = face.charmap().map('-')
            && let Some(o) = face.outline_glyphs().get(gid)
        {
            let gm = face.glyph_metrics(Size::new(fsize), LocationRef::new(coords));
            let hadv = gm.advance_width(gid).unwrap_or(fsize * 0.35);
            let ds = DrawSettings::unhinted(Size::new(fsize), LocationRef::new(coords));
            draw_outline_plain(&mut out, &o, ds, (across(line_end_x), rbase), italic);
            final_vis_adv += hadv;
        }

        out.lines.push([line_baseline, up, down, across(0.0), final_vis_adv]);
    }
    out
}

/// Direct `parley::LayoutContext` horizontal layout for plain (`styles.is_empty()`) text,
/// skipping HTML serialization, DOM parsing, and Stylo cascade while matching Blitz's Parley settings.
#[allow(clippy::too_many_arguments)]
fn set_horizontal_direct(
    words: &str,
    mut ctx: FontContext,
    families: &[String],
    font_metrics: [f32; 2],
    size: f32,
    box_ref_size: f32,
    line: f32,
    tracking: f32,
    slant: f32,
    wrap: f32,
    break_mode: i32,
    align: f32,
    kinsoku: &str,
    hanging: bool,
    parsed_feats: &[([u8; 4], u32)],
    extras: TextExtras<'_>,
    glyph_id_overrides: &HashMap<usize, u32>,
    glyph_transforms: &[GlyphTransform],
) -> Text {
    let has_shapes = is_active_shape(extras.box_shape) || is_active_shape(extras.avoid_shape);
    let effective_wrap = if wrap > 0.0 { wrap } else if has_shapes { box_ref_size * 12.0 } else { 0.0 };
    let (shaped_words, orig_count, byte_to_orig) = prepare_hyphenated(words, extras.hyphens, effective_wrap);
    let (lang, _) = resolve_locale(words, extras.locale);
    let rtl = starts_rtl(words);
    let family_list: Vec<parley::style::FontFamilyName<'static>> = families
        .iter()
        .map(|n| parley::style::FontFamilyName::Named(Cow::Owned(n.clone())))
        .collect();
    let font_features: Vec<parley::FontFeature> = parsed_feats
        .iter()
        .map(|&(tag, val)| parley::FontFeature { tag: parley::setting::Tag::from_bytes(tag), value: val as u16 })
        .collect();
    let word_break = match break_mode {
        1 => parley::style::WordBreak::BreakAll,
        2 => parley::style::WordBreak::KeepAll,
        _ => parley::style::WordBreak::Normal,
    };
    let line_break = match kinsoku.trim() {
        "strict" => parley::style::LineBreak::Strict,
        "loose" => parley::style::LineBreak::Loose,
        "none" | "anywhere" => parley::style::LineBreak::Anywhere,
        _ => parley::style::LineBreak::Normal,
    };
    let text_wrap_mode = if effective_wrap > 0.0 {
        parley::style::TextWrapMode::Wrap
    } else {
        parley::style::TextWrapMode::NoWrap
    };
    let font_style = if slant == 0.0 {
        parley::style::FontStyle::Normal
    } else {
        parley::style::FontStyle::Oblique(Some(slant))
    };
    let parley_style = TextStyle::<[u8; 4]> {
        font_family: parley::style::FontFamily::List(Cow::Owned(family_list)),
        font_size: size,
        font_style,
        font_features: parley::style::FontFeatures::List(Cow::Owned(font_features)),
        locale: parley::Language::parse(lang).ok(),
        line_height: parley::style::LineHeight::FontSizeRelative(line),
        letter_spacing: (tracking / 1000.0) * size,
        text_wrap_mode,
        white_space_collapse: parley::style::WhiteSpaceCollapse::Preserve,
        word_break,
        line_break,
        ..Default::default()
    };

    thread_local! {
        static LAYOUT_CTX: RefCell<LayoutContext<[u8; 4]>> = RefCell::new(LayoutContext::new());
    }
    LAYOUT_CTX.with(|cell| {
        let mut lcx = cell.borrow_mut();
        let mut builder = lcx.tree_builder(&mut ctx, 1.0, true, &parley_style);
        builder.set_base_direction(if rtl { BaseDirection::Rtl } else { BaseDirection::Ltr });
        builder.push_text(&shaped_words);
        let (mut layout, _) = builder.build();
        let slots = if has_shapes {
            break_layout_in_shape(&mut layout, wrap, size, box_ref_size, line, extras)
        } else {
            layout.break_all_lines(if wrap > 0.0 { Some(wrap) } else { None });
            Vec::new()
        };
        layout.align(
            parley::layout::Alignment::Start,
            AlignmentOptions { align_when_overflowing: false, last_line_alignment: None },
        );
        extract_layout_text(
            &shaped_words,
            orig_count,
            &byte_to_orig,
            &layout,
            font_metrics,
            size,
            align,
            hanging,
            extras,
            glyph_id_overrides,
            glyph_transforms,
            &slots,
            |_| None,
        )
    })
}

/// Blitz + Stylo horizontal layout path (handles arbitrary per-range CSS declarations).
#[allow(clippy::too_many_arguments)]
fn set_horizontal_blitz(
    words: &str,
    styles: &str,
    ctx: FontContext,
    families: &[String],
    font_metrics: [f32; 2],
    size: f32,
    box_ref_size: f32,
    line: f32,
    tracking: f32,
    slant: f32,
    wrap: f32,
    break_mode: i32,
    align: f32,
    kinsoku: &str,
    hanging: bool,
    parsed_feats: &[([u8; 4], u32)],
    extras: TextExtras<'_>,
    glyph_id_overrides: &HashMap<usize, u32>,
    glyph_transforms: &[GlyphTransform],
) -> Option<Text> {
    let has_shapes = is_active_shape(extras.box_shape) || is_active_shape(extras.avoid_shape);
    let effective_wrap = if wrap > 0.0 { wrap } else if has_shapes { box_ref_size * 12.0 } else { 0.0 };
    let (shaped_words, orig_count, byte_to_orig) = prepare_hyphenated(words, extras.hyphens, effective_wrap);
    let shaped_styles = remap_styles_for_hyphens(words, &shaped_words, styles);
    let quoted_families = families.iter().map(|n| format!("'{n}'")).collect::<Vec<_>>().join(", ");
    let width = if effective_wrap > 0.0 {
        format!("width: {effective_wrap}px; white-space: pre-wrap;")
    } else {
        "width: max-content; white-space: pre;".into()
    };
    let breaks = match break_mode {
        1 => "word-break: break-all;",
        2 => "word-break: keep-all;",
        _ => "",
    };
    let lb = css_line_break(kinsoku);
    let feat_css = format_css_features(parsed_feats);
    // Tracking in thousandths of an em, as After Effects' Character panel gives it.
    let tracking = tracking / 1000.0;
    // Auto-detected or explicitly chosen BCP-47 locale enables script-appropriate ICU4X line-breaking and OpenType `locl` forms;
    // `dir` + CSS `direction` enable native Unicode BiDi for Arabic/Hebrew/Persian text.
    let (lang, _) = resolve_locale(words, extras.locale);
    let rtl = starts_rtl(words);
    let dir_attr = if rtl { "rtl" } else { "ltr" };
    let dir_css = if rtl { "direction: rtl;" } else { "" };
    let page = format!(
        r#"<html lang="{lang}" dir="{dir_attr}"><body style="margin: 0"><div id="motolii-text" lang="{lang}" dir="{dir_attr}" style="font-family: {quoted_families}; font-size: {size}px; line-height: {line}; letter-spacing: {tracking}em; font-style: oblique {slant}deg; line-break: {lb}; color: {UNSET}; {dir_css} {width} {breaks} {feat_css}">{}</div></body></html>"#,
        spans(&shaped_words, &shaped_styles, &quoted_families)
    );
    let config = DocumentConfig {
        viewport: Some(Viewport::new(1 << 15, 1 << 15, 1.0, ColorScheme::Light)),
        font_ctx: Some(ctx),
        ..Default::default()
    };
    let mut doc = HtmlDocument::from_html(&page, config);
    doc.resolve(0.0);
    let div = doc.get_element_by_id("motolii-text")?;
    let slots = if has_shapes {
        let laid_mut = &mut doc.get_node_mut(div)?.element_data_mut()?.inline_layout_data.as_mut()?.layout;
        let s = break_layout_in_shape(laid_mut, effective_wrap, size, box_ref_size, line, extras);
        laid_mut.align(
            parley::layout::Alignment::Start,
            AlignmentOptions { align_when_overflowing: false, last_line_alignment: None },
        );
        s
    } else {
        Vec::new()
    };
    let laid = &doc.get_node(div)?.element_data()?.inline_layout_data.as_ref()?.layout;
    Some(extract_layout_text(
        &shaped_words,
        orig_count,
        &byte_to_orig,
        laid,
        font_metrics,
        size,
        align,
        hanging,
        extras,
        glyph_id_overrides,
        glyph_transforms,
        &slots,
        |brush| {
            let color = doc.get_node(brush.id).and_then(|n| n.primary_styles().map(|s| s.clone_color()))?;
            let c = *color.to_color_space(style::color::ColorSpace::Srgb).raw_components();
            if (c[0] - 1.0 / 255.0).abs() > 1e-3 || (c[3] - 0.0039).abs() > 1e-3 {
                Some([c[0], c[1], c[2], c[3]])
            } else {
                None
            }
        },
    ))
}

#[allow(clippy::too_many_arguments)]
pub fn set(words: &str, styles: &str, fonts: &[Vec<u8>], size: f32, line: f32, tracking: f32, slant: f32,
           wrap: f32, break_all: bool, align: f32, vertical: bool, kinsoku: &str, hanging: bool,
           features: &str) -> Option<Text> {
    set_ex(words, styles, fonts, size, line, tracking, slant, wrap, break_all, align, vertical, kinsoku, hanging,
           features, TextExtras::default())
}

#[allow(clippy::too_many_arguments)]
pub fn set_ex(words: &str, styles: &str, fonts: &[Vec<u8>], size: f32, line: f32, tracking: f32, slant: f32,
              wrap: f32, break_all: bool, align: f32, vertical: bool, kinsoku: &str, hanging: bool,
              features: &str, extras: TextExtras<'_>) -> Option<Text> {
    let shared: Vec<Arc<Vec<u8>>> = fonts.iter().map(|b| Arc::new(b.clone())).collect();
    set_shared(words, styles, &shared, None, size, line, tracking, slant, wrap, if break_all { 1 } else { 0 }, align,
               vertical, kinsoku, hanging, features, extras)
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
fn set_shared(words: &str, styles: &str, fonts: &[Arc<Vec<u8>>], font_keys: Option<&[FontKey]>, size: f32, line: f32,
              tracking: f32, slant: f32, wrap: f32, break_mode: i32, align: f32, vertical: bool, kinsoku: &str,
              hanging: bool, features: &str, extras: TextExtras<'_>) -> Option<Text> {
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
    let styles_ref = if !inline_rubies.is_empty() { remapped_styles_owned.as_str() } else { styles };
    let (mut rubies, emphasis) = parse_annotations(words_ref, styles_ref);
    if !inline_rubies.is_empty() {
        rubies.extend(inline_rubies);
    }

    let layout_once = |sz: f32| -> Option<Text> {
        if vertical {
            return set_vertical(
                words_ref, styles_ref, fonts, sz, line, tracking, slant, wrap, kinsoku, hanging, align, features,
                extras,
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
        let needs_blitz = style_ranges.iter().any(|r| r.decls.iter().any(|(k, _)| !is_non_blitz_decl(k)));

        if !needs_blitz && !words_ref.contains('\r') {
            return Some(set_horizontal_direct(
                words_ref, ctx, &families, font_metrics, sz, size, line, tracking, slant, wrap,
                break_mode, align, kinsoku, hanging, &parsed_feats, extras, &glyph_id_overrides, &glyph_transforms,
            ));
        }
        set_horizontal_blitz(
            words_ref, styles_ref, ctx, &families, font_metrics, sz, size, line, tracking, slant, wrap,
            break_mode, align, kinsoku, hanging, &parsed_feats, extras, &glyph_id_overrides, &glyph_transforms,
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

    stamp_ruby_and_emphasis(&mut out, &clean_words, fonts, final_size, slant, vertical, &rubies, &emphasis);
    out.clean_words = clean_words;
    out.effective_size = final_size;
    Some(out)
}

/// Reads variable-font axes (`fvar`) and OpenType feature tags + UI labels (`GSUB`/`GPOS`) from font bytes.
pub fn font_meta(bytes: &[u8]) -> Option<String> {
    let face = FontRef::from_index(bytes, 0).ok()?;
    let mut tags = BTreeSet::<Tag>::new();
    let mut ui_names = BTreeMap::<Tag, String>::new();
    let mut collect_list = |list: skrifa::raw::tables::layout::FeatureList<'_>| {
        for rec in list.feature_records() {
            let tag = rec.feature_tag();
            tags.insert(tag);
            if ui_names.contains_key(&tag) {
                continue;
            }
            if let Ok(feat) = rec.feature(list.offset_data())
                && let Some(Ok(params)) = feat.feature_params()
            {
                let name_id = match params {
                    FeatureParams::StylisticSet(ss) => Some(ss.ui_name_id()),
                    FeatureParams::CharacterVariant(cv) => Some(cv.feat_ui_label_name_id()),
                    FeatureParams::Size(_) => None,
                };
                if let Some(nid) = name_id
                    && let Some(label) = face.localized_strings(nid).english_or_first()
                {
                    let clean: String = label.chars().map(|c| if c == '\t' || c == '\n' || c == '\r' { ' ' } else { c }).collect();
                    let clean = clean.trim();
                    if !clean.is_empty() {
                        ui_names.insert(tag, clean.to_string());
                    }
                }
            }
        }
    };
    if let Ok(gsub) = face.gsub() && let Ok(list) = gsub.feature_list() {
        collect_list(list);
    }
    if let Ok(gpos) = face.gpos() && let Ok(list) = gpos.feature_list() {
        collect_list(list);
    }
    let mut out = String::from("features:");
    for t in &tags {
        out.push(' ');
        out.push_str(&t.to_string());
    }
    for (tag, label) in &ui_names {
        out.push_str(&format!("\nfeature: {tag}\t{label}"));
    }
    for axis in face.axes().iter() {
        if axis.is_hidden() {
            continue;
        }
        let name = face
            .localized_strings(axis.name_id())
            .english_or_first()
            .map(|s| s.to_string())
            .unwrap_or_else(|| axis.tag().to_string());
        let name = name.replace(['\t', '\n', '\r'], " ");
        // Order matches app/lib/inspector/text/text_meta.dart: tag, name, min, def, max.
        out.push_str(&format!(
            "\naxis: {}\t{}\t{}\t{}\t{}",
            axis.tag(),
            name.trim(),
            axis.min_value(),
            axis.default_value(),
            axis.max_value()
        ));
    }
    let (palettes, color_kind) = font_color_meta(&face);
    if !color_kind.is_empty() {
        out.push_str(&format!("\ncolor: {color_kind}"));
    }
    if palettes > 0 {
        out.push_str(&format!("\npalettes: {palettes}"));
    }
    Some(out)
}

unsafe fn text<'a>(p: *const c_char) -> &'a str {
    if p.is_null() { "" } else { unsafe { CStr::from_ptr(p) }.to_str().unwrap_or("") }
}

#[unsafe(no_mangle)]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn motolii_text_new(words: *const c_char, styles: *const c_char, fonts: *const c_char,
                                          size: f32, line: f32, tracking: f32, slant: f32, wrap: f32,
                                          break_mode: i32, align: f32, vertical: i32, kinsoku: *const c_char,
                                          hanging: i32, features: *const c_char) -> *mut Text {
    unsafe {
        motolii_text_new_ex(
            words,
            styles,
            fonts,
            size,
            line,
            tracking,
            slant,
            wrap,
            break_mode,
            align,
            vertical,
            kinsoku,
            hanging,
            features,
            std::ptr::null(),
        )
    }
}

#[unsafe(no_mangle)]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn motolii_text_new_ex(words: *const c_char, styles: *const c_char, fonts: *const c_char,
                                             size: f32, line: f32, tracking: f32, slant: f32, wrap: f32,
                                             break_mode: i32, align: f32, vertical: i32, kinsoku: *const c_char,
                                             hanging: i32, features: *const c_char,
                                             extras_ptr: *const MotoliiTextExtras) -> *mut Text {
    if !(size.is_finite() && size > 0.0) {
        return std::ptr::null_mut();
    }
    let line = if line.is_finite() && line > 0.0 { line.clamp(0.1, 100.0) } else { 1.2 };
    let tracking = if tracking.is_finite() { tracking.clamp(-1000.0, 10000.0) } else { 0.0 };
    let slant = if slant.is_finite() { slant.clamp(-85.0, 85.0) } else { 0.0 };
    let wrap = if wrap.is_finite() && wrap > 0.0 { wrap } else { 0.0 };
    let align = if align.is_finite() { align.clamp(0.0, 1.0) } else { 0.0 };
    let (words, styles, fonts, kinsoku, features) =
        unsafe { (text(words), text(styles), text(fonts), text(kinsoku), text(features)) };
    let extras = if let Some(ex) = unsafe { extras_ptr.as_ref() } {
        TextExtras {
            hyphens: ex.hyphens != 0,
            palette: ex.palette.clamp(0, u16::MAX as i32) as u16,
            tab_stops: unsafe { text(ex.tab_stops) },
            box_shape: unsafe { text(ex.box_shape) },
            avoid_shape: unsafe { text(ex.avoid_shape) },
            avoid_pad: if ex.avoid_pad.is_finite() && ex.avoid_pad > 0.0 { ex.avoid_pad.min(10.0) } else { 0.0 },
            auto_fit: ex.auto_fit != 0,
            locale: unsafe { text(ex.locale) },
        }
    } else {
        TextExtras::default()
    };
    crate::catch_stylo("motolii_text_new", || {
        let mut keys = Vec::new();
        let mut bytes = Vec::new();
        for path in fonts.lines() {
            if let Some((k, b)) = load_font_with_key(path) {
                keys.push(k);
                bytes.push(b);
            }
        }
        set_shared(
            words,
            styles,
            &bytes,
            Some(&keys),
            size,
            line,
            tracking,
            slant,
            wrap,
            break_mode,
            align,
            vertical != 0,
            kinsoku,
            hanging != 0,
            features,
            extras,
        )
    })
    .flatten()
    .map_or(std::ptr::null_mut(), |t| Box::into_raw(Box::new(t)))
}

fn write_c_string(text: &str, out: *mut c_char, cap: i32) -> i32 {
    let clean: std::borrow::Cow<'_, str> = if text.as_bytes().contains(&0) {
        std::borrow::Cow::Owned(text.replace('\0', ""))
    } else {
        std::borrow::Cow::Borrowed(text)
    };
    let b = clean.as_bytes();
    if !out.is_null() && cap > 0 {
        let mut take = b.len().min((cap - 1) as usize);
        while take > 0 && !clean.is_char_boundary(take) {
            take -= 1;
        }
        unsafe {
            std::ptr::copy_nonoverlapping(b.as_ptr(), out as *mut u8, take);
            *out.add(take) = 0;
        }
    }
    i32::try_from(b.len()).unwrap_or(i32::MAX)
}

fn font_lacks(bytes: &[u8], words: &str) -> String {
    let Ok(font) = FontRef::from_index(bytes, 0) else { return String::new() };
    let cmap = font.charmap();
    let mut lacks = String::new();
    let mut seen = BTreeSet::new();
    for ch in words.chars() {
        let u = ch as u32;
        if u <= 0x20
            || (0x7f..=0xa0).contains(&u)
            || (0x200b..=0x200f).contains(&u)
            || u == 0xfeff
            || (0xfe00..=0xfe0f).contains(&u)
        {
            continue;
        }
        if cmap.map(ch).is_none() && seen.insert(ch) {
            lacks.push(ch);
        }
    }
    lacks
}

fn font_tags(bytes: &[u8]) -> String {
    let Ok(font) = FontRef::from_index(bytes, 0) else { return String::new() };
    let mut tags: Vec<&'static str> = Vec::new();
    let mut weight: u16 = 400;
    let mut italic = false;
    if let Ok(os2) = font.os2() {
        weight = os2.us_weight_class();
        let kind = (os2.s_family_class() >> 8) as u8;
        match kind {
            1..=7 => tags.push("serif"),
            8 => tags.push("sans"),
            9 => tags.push("ornaments"),
            10 => tags.push("script"),
            12 => tags.push("symbols"),
            _ => {}
        }
        italic = (os2.fs_selection().bits() & 1) != 0;
    }
    if let Ok(post) = font.post()
        && post.is_fixed_pitch() != 0
    {
        tags.push("mono");
    }
    if weight >= 600 {
        tags.push("bold");
    }
    if weight <= 300 {
        tags.push("light");
    }
    if italic {
        tags.push("italic");
    }
    let cmap = font.charmap();
    const SCRIPTS: &[(char, &str)] = &[
        ('\u{3042}', "japanese"),
        ('\u{D55C}', "korean"),
        ('\u{8FD9}', "chinese"),
        ('\u{0416}', "russian"),
        ('\u{03AC}', "greek"),
        ('\u{0639}', "arabic"),
        ('\u{05D0}', "hebrew"),
        ('\u{0E01}', "thai"),
        ('\u{0915}', "hindi"),
    ];
    for &(ch, name) in SCRIPTS {
        if cmap.map(ch).is_some() {
            tags.push(name);
        }
    }
    tags.join(" ")
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_font_meta_read(font_file: *const c_char, out: *mut c_char, cap: i32) -> i32 {
    let path = unsafe { text(font_file) };
    let Some(meta) = crate::catch_stylo("motolii_font_meta_read", || load_font_bytes(path).and_then(|b| font_meta(&b))).flatten() else {
        return 0;
    };
    write_c_string(&meta, out, cap)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_font_alternates_read(
    font_file: *const c_char,
    words: *const c_char,
    out: *mut c_char,
    cap: i32,
) -> i32 {
    let path = unsafe { text(font_file) };
    let sample = unsafe { text(words) };
    let Some(report) =
        crate::catch_stylo("motolii_font_alternates_read", || load_font_bytes(path).map(|b| font_alternates(&b, sample))).flatten()
    else {
        return 0;
    };
    write_c_string(&report, out, cap)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_font_glyphs_read(
    font_file: *const c_char,
    offset: i32,
    limit: i32,
    unencoded_only: i32,
    out: *mut c_char,
    cap: i32,
) -> i32 {
    let path = unsafe { text(font_file) };
    let off = offset.max(0) as u32;
    let lim = limit.clamp(1, 256) as u32;
    let unenc = unencoded_only != 0;
    let Some(report) =
        crate::catch_stylo("motolii_font_glyphs_read", || load_font_bytes(path).map(|b| font_glyphs(&b, off, lim, unenc))).flatten()
    else {
        return 0;
    };
    write_c_string(&report, out, cap)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_font_lacks_read(
    font_file: *const c_char,
    words: *const c_char,
    out: *mut c_char,
    cap: i32,
) -> i32 {
    let path = unsafe { text(font_file) };
    let words = unsafe { text(words) };
    let Some(lacks) = crate::catch_stylo("motolii_font_lacks_read", || load_font_bytes(path).map(|b| font_lacks(&b, words))).flatten() else {
        return 0;
    };
    write_c_string(&lacks, out, cap)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_font_tags_read(font_file: *const c_char, out: *mut c_char, cap: i32) -> i32 {
    let path = unsafe { text(font_file) };
    let Some(tags) = crate::catch_stylo("motolii_font_tags_read", || load_font_bytes(path).map(|b| font_tags(&b))).flatten() else {
        return 0;
    };
    write_c_string(&tags, out, cap)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_text_classes_read(words: *const c_char, out: *mut c_char, cap: i32) -> i32 {
    let words = unsafe { text(words) };
    let Some(report) = crate::catch_stylo("motolii_text_classes_read", || detect_text_classes(words)) else { return 0 };
    write_c_string(&report, out, cap)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_text_path(t: *const Text, verbs: *mut *const u8, verb_count: *mut i32,
                                           points: *mut *const f32, point_count: *mut i32) {
    let Some(t) = (unsafe { t.as_ref() }) else {
        unsafe {
            if !verbs.is_null() { *verbs = std::ptr::null(); }
            if !verb_count.is_null() { *verb_count = 0; }
            if !points.is_null() { *points = std::ptr::null(); }
            if !point_count.is_null() { *point_count = 0; }
        }
        return;
    };
    unsafe {
        if !verbs.is_null() { *verbs = t.verbs.as_ptr(); }
        if !verb_count.is_null() { *verb_count = t.verbs.len() as i32; }
        if !points.is_null() { *points = t.points.as_ptr(); }
        if !point_count.is_null() { *point_count = (t.points.len() / 2) as i32; }
    }
}

unsafe fn give<const N: usize>(all: &[[f32; N]], out: *mut f32) -> i32 {
    if !out.is_null() && !all.is_empty() {
        unsafe { std::ptr::copy_nonoverlapping(all.as_ptr() as *const f32, out, all.len() * N) };
    }
    all.len() as i32
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_text_clean_words(t: *const Text, out: *mut c_char, cap: i32) -> i32 {
    let Some(t) = (unsafe { t.as_ref() }) else { return 0 };
    write_c_string(&t.clean_words, out, cap)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_text_effective_size(t: *const Text) -> f32 {
    let Some(t) = (unsafe { t.as_ref() }) else { return 0.0 };
    t.effective_size
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_text_lines(t: *const Text, out: *mut f32) -> i32 {
    let Some(t) = (unsafe { t.as_ref() }) else { return 0 };
    unsafe { give(&t.lines, out) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_text_letters(t: *const Text, out: *mut f32) -> i32 {
    let Some(t) = (unsafe { t.as_ref() }) else { return 0 };
    unsafe { give(&t.letters, out) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_text_letter_ys(t: *const Text, out: *mut f32) -> i32 {
    let Some(t) = (unsafe { t.as_ref() }) else { return 0 };
    unsafe { give(&t.letter_ys, out) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_text_colors(t: *const Text, out: *mut f32) -> i32 {
    let Some(t) = (unsafe { t.as_ref() }) else { return 0 };
    unsafe { give(&t.colors, out) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_text_color_layer_count(t: *const Text) -> i32 {
    let Some(t) = (unsafe { t.as_ref() }) else { return 0 };
    t.color_layers.len() as i32
}

#[unsafe(no_mangle)]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn motolii_text_color_layer_get(
    t: *const Text,
    index: i32,
    verbs: *mut *const u8,
    verb_count: *mut i32,
    points: *mut *const f32,
    point_count: *mut i32,
    rgba4: *mut f32,
    paint_kind: *mut i32,
    grad_coords6: *mut f32,
    extend: *mut i32,
    stops5: *mut *const f32,
    stop_count: *mut i32,
) -> i32 {
    let Some(t) = (unsafe { t.as_ref() }) else { return 0 };
    let Ok(idx) = usize::try_from(index) else { return 0 };
    let Some(layer) = t.color_layers.get(idx) else { return 0 };
    unsafe {
        if !verbs.is_null() { *verbs = layer.verbs.as_ptr(); }
        if !verb_count.is_null() { *verb_count = layer.verbs.len() as i32; }
        if !points.is_null() { *points = layer.points.as_ptr(); }
        if !point_count.is_null() { *point_count = (layer.points.len() / 2) as i32; }
        if !rgba4.is_null() { std::ptr::copy_nonoverlapping(layer.rgba.as_ptr(), rgba4, 4); }
        if !paint_kind.is_null() { *paint_kind = layer.paint_kind as i32; }
        if !grad_coords6.is_null() { std::ptr::copy_nonoverlapping(layer.grad_coords.as_ptr(), grad_coords6, 6); }
        if !extend.is_null() { *extend = layer.extend as i32; }
        if !stops5.is_null() {
            *stops5 = if layer.stops.is_empty() { std::ptr::null() } else { layer.stops.as_ptr() as *const f32 };
        }
        if !stop_count.is_null() { *stop_count = layer.stops.len() as i32; }
    }
    1
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_text_svg_glyph_count(t: *const Text) -> i32 {
    let Some(t) = (unsafe { t.as_ref() }) else { return 0 };
    t.svg_glyphs.len() as i32
}

#[unsafe(no_mangle)]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn motolii_text_svg_glyph_get(
    t: *const Text,
    index: i32,
    xml: *mut *const u8,
    xml_len: *mut i32,
    x: *mut f32,
    y: *mut f32,
    size: *mut f32,
    upem: *mut f32,
) -> i32 {
    let Some(t) = (unsafe { t.as_ref() }) else { return 0 };
    let Ok(idx) = usize::try_from(index) else { return 0 };
    let Some(g) = t.svg_glyphs.get(idx) else { return 0 };
    unsafe {
        if !xml.is_null() { *xml = g.svg_xml.as_ptr(); }
        if !xml_len.is_null() { *xml_len = g.svg_xml.len() as i32; }
        if !x.is_null() { *x = g.x; }
        if !y.is_null() { *y = g.y; }
        if !size.is_null() { *size = g.size; }
        if !upem.is_null() { *upem = g.upem; }
    }
    1
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_text_font(t: *const Text, ascent: *mut f32, descent: *mut f32) {
    let Some(t) = (unsafe { t.as_ref() }) else {
        unsafe {
            if !ascent.is_null() { *ascent = 0.0; }
            if !descent.is_null() { *descent = 0.0; }
        }
        return;
    };
    unsafe {
        if !ascent.is_null() { *ascent = t.font[0]; }
        if !descent.is_null() { *descent = t.font[1]; }
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_text_free(t: *mut Text) {
    if !t.is_null() {
        let _ = crate::catch_stylo("motolii_text_free", || {
            drop(unsafe { Box::from_raw(t) });
        });
    }
}

#[cfg(test)]
mod tests {
    use super::{font_meta, set};
    use skrifa::MetadataProvider;

    fn noto_jp() -> Vec<u8> {
        std::fs::read(concat!(env!("CARGO_MANIFEST_DIR"), "/../../third_party/noto_sans_jp/NotoSansJP-Regular.otf"))
            .unwrap()
    }

    #[test]
    fn a_range_sets_its_letters_larger_and_coloured() {
        let font = noto_jp();
        let t = set("ひらがな漢字と", "4 2 font-size: 150%; color: #ff8a3d", &[font], 100.0, 1.2, 0.0, 0.0, 0.0,
                    false, 0.0, false, "normal", false, "")
            .unwrap();
        let l = &t.letters;
        assert!((l[0][1] - 100.0).abs() < 0.5, "{l:?}");
        assert!((l[4][1] - 150.0).abs() < 0.5, "{l:?}");
        assert!((l[6][0] - (l[5][0] + l[5][1])).abs() < 0.5, "{l:?}");
        assert_eq!(t.colors.len(), 1, "{:?}", t.colors);
        let c = t.colors[0];
        assert!((c[0] - l[4][0]).abs() < 0.5 && (c[2] - 300.0).abs() < 0.5, "{c:?}");
        assert!((c[4] - 1.0).abs() < 0.01 && (c[5] - 138.0 / 255.0).abs() < 0.01 && (c[6] - 61.0 / 255.0).abs() < 0.01);
        assert!(t.verbs.len() > 20 && l[4][3] > l[4][2]);
    }

    #[test]
    fn a_range_sets_its_letters_in_a_font_file() {
        let jp = noto_jp();
        let roboto = concat!(env!("CARGO_MANIFEST_DIR"), "/../../third_party/filament_src/assets/fonts/Roboto-Medium.ttf");
        let plain = set("MMあ", "", std::slice::from_ref(&jp), 100.0, 1.2, 0.0, 0.0, 0.0, false, 0.0, false, "normal",
                        false, "")
            .unwrap();
        let t = set("MMあ", &format!("1 2 font-family: '{roboto}'"), &[jp], 100.0, 1.2, 0.0, 0.0, 0.0, false, 0.0,
                    false, "normal", false, "")
            .unwrap();
        let (a, b) = (&plain.letters, &t.letters);
        assert!((a[0][1] - b[0][1]).abs() < 0.5, "{a:?} {b:?}");
        assert!((a[1][1] - b[1][1]).abs() > 1.0, "{a:?} {b:?}");
        assert!(b[2][3] > b[2][2], "{b:?}");
    }

    #[test]
    fn proportional_metrics_tightens_japanese_punctuation() {
        let jp = noto_jp();
        let fixed = set("あ、い。「う」", "", std::slice::from_ref(&jp), 100.0, 1.2, 0.0, 0.0, 0.0, false, 0.0, false,
                        "normal", false, "")
            .unwrap();
        let palt = set("あ、い。「う」", "", std::slice::from_ref(&jp), 100.0, 1.2, 0.0, 0.0, 0.0, false, 0.0, false,
                       "normal", false, "palt kern")
            .unwrap();
        assert!(palt.lines[0][4] < fixed.lines[0][4] - 50.0, "fixed={} palt={}", fixed.lines[0][4], palt.lines[0][4]);
    }

    #[test]
    fn kinsoku_prevents_period_at_line_start() {
        let jp = noto_jp();
        // 3 chars wide (300px): "あいう。" with strict kinsoku must not leave "。" alone on line 2.
        let strict = set("あいう。", "", std::slice::from_ref(&jp), 100.0, 1.2, 0.0, 0.0, 300.0, false, 0.0, false,
                         "strict", false, "")
            .unwrap();
        // Line of 'う' (index 2) and '。' (index 3) must match (pushed together to line 2).
        assert_eq!(strict.letters[2][4], strict.letters[3][4], "{:?}", strict.letters);
    }

    #[test]
    fn hanging_punctuation_aligns_right_edge_without_period_width() {
        let jp = noto_jp();
        let no_hang = set("あいう\nあいう。", "", std::slice::from_ref(&jp), 100.0, 1.2, 0.0, 0.0, 0.0, false, 1.0,
                          false, "normal", false, "")
            .unwrap();
        let hang = set("あいう\nあいう。", "", std::slice::from_ref(&jp), 100.0, 1.2, 0.0, 0.0, 0.0, false, 1.0,
                       false, "normal", true, "")
            .unwrap();
        // Without hanging, line 1 shifts right by 100px to match "あいう。". With hanging, both lines start at x=0.
        assert!(no_hang.letters[0][0] > 50.0, "{:?}", no_hang.letters);
        assert!(hang.letters[0][0].abs() < 1.0, "{:?}", hang.letters);
    }

    #[test]
    fn vertical_typesetting_flows_top_to_bottom_and_right_to_left() {
        let jp = noto_jp();
        let t = set("あー。\nいう", "", std::slice::from_ref(&jp), 100.0, 1.2, 0.0, 0.0, 0.0, false, 0.0, true,
                    "strict", true, "")
            .unwrap();
        assert_eq!(t.lines.len(), 2, "{:?}", t.lines);
        // Column 0 ("あー。") lies to the right of column 1 ("いう") in vertical-rl.
        assert!(t.lines[0][3] > t.lines[1][3], "{:?}", t.lines);
        // Per-character vertical Y coordinates advance strictly downward in each column.
        assert!(t.letter_ys[1][0] > t.letter_ys[0][0] + 50.0, "{:?}", t.letter_ys);
        assert!(t.letter_ys[2][0] > t.letter_ys[1][0] + 50.0, "{:?}", t.letter_ys);
        assert!(t.letter_ys[5][0] > t.letter_ys[4][0] + 50.0, "{:?}", t.letter_ys);
        assert!(t.verbs.len() > 30);
    }

    #[test]
    fn font_meta_reads_opentype_features() {
        let jp = noto_jp();
        let meta = font_meta(&jp).unwrap();
        assert!(meta.contains("palt"), "{meta}");
        assert!(meta.contains("vert"), "{meta}");
    }

    #[test]
    fn class_rules_scale_hiragana_and_latin_case_while_explicit_range_wins() {
        let jp = noto_jp();
        // Kanji '漢' (100%), hiragana 'あ' (70%), uppercase 'A' (130%), lowercase 'a' (70%),
        // with explicit range overriding index 1 ('あ') to 150%.
        let styles = "@hiragana font-size: 70%\n@upper font-size: 130%\n@lower font-size: 70%\n1 1 font-size: 150%";
        let t = set("漢ああAa", styles, std::slice::from_ref(&jp), 100.0, 1.2, 0.0, 0.0, 0.0, false, 0.0, false,
                    "normal", false, "")
            .unwrap();
        // Index 0 ('漢') ~100px, index 1 ('あ' overridden) ~150px, index 2 ('あ' @hiragana) ~70px.
        assert!(t.letters[1][1] > t.letters[0][1] + 25.0, "{:?}", t.letters);
        assert!(t.letters[2][1] < t.letters[0][1] - 15.0, "{:?}", t.letters);
        // Uppercase 'A' (index 3) is wider than lowercase 'a' (index 4).
        assert!(t.letters[3][1] > t.letters[4][1] + 25.0, "{:?}", t.letters);
    }

    #[test]
    fn class_rules_apply_in_vertical_typesetting() {
        let jp = noto_jp();
        let plain = set("漢あ", "", std::slice::from_ref(&jp), 100.0, 1.2, 0.0, 0.0, 0.0, false, 0.0, true, "normal",
                        false, "")
            .unwrap();
        let scaled = set("漢あ", "@hiragana font-size: 75%", std::slice::from_ref(&jp), 100.0, 1.2, 0.0, 0.0, 0.0,
                         false, 0.0, true, "normal", false, "")
            .unwrap();
        // Column height shrinks when hiragana is scaled to 75%.
        assert!(scaled.lines[0][2] < plain.lines[0][2] - 10.0, "plain={} scaled={}", plain.lines[0][2],
                scaled.lines[0][2]);
    }

    #[test]
    fn hangul_and_script_classes_match_cleanly() {
        assert!(super::char_matches_class('한', "hangul"));
        assert!(super::char_matches_class('글', "hangul"));
        assert!(!super::char_matches_class('A', "hangul"));
        assert!(super::char_matches_class('А', "cyrillic"));
        assert!(!super::char_matches_class('А', "upper"));
        assert!(super::char_matches_class('A', "upper"));
        assert!(super::char_matches_class('Ω', "greek"));
        assert!(super::char_matches_class('ก', "thai"));
        // Arbitrary Unicode scripts via ICU4X PropertyParser without hardcoding:
        assert!(super::char_matches_class('न', "devanagari"));
        assert!(super::char_matches_class('א', "hebrew"));
        assert!(super::char_matches_class('🔥', "emoji"));
        assert!(super::char_matches_class('«', "punct"));
        assert!(super::char_matches_class('٣', "digit"));
    }

    #[test]
    fn detect_locale_adapts_to_japanese_korean_chinese_and_latin() {
        assert_eq!(super::detect_locale("あいうえお").0, "ja");
        assert_eq!(super::detect_locale("안녕하세요").0, "ko");
        assert_eq!(super::detect_locale("漢字世界").0, "zh");
        assert_eq!(super::detect_locale("Hello world").0, "en");
        assert_eq!(super::detect_locale("Привет").0, "ru");
        assert_eq!(super::detect_locale("नमस्ते").0, "hi");
    }

    #[test]
    fn parse_features_lets_later_user_tag_override_metrics_preset() {
        let feats = super::parse_features("palt kern, -kern ss05=2");
        assert_eq!(feats, vec![(*b"palt", 1), (*b"kern", 0), (*b"ss05", 2)]);
    }

    #[test]
    fn vertical_kinsoku_uses_icu_segmenter_and_uax50_rotation() {
        let jp = noto_jp();
        // 3 chars tall (300px): "あいう。" with strict kinsoku must keep 'う' and '。' together.
        let strict = set("あいう。", "", std::slice::from_ref(&jp), 100.0, 1.2, 0.0, 0.0, 300.0, false, 0.0, true,
                         "strict", false, "")
            .unwrap();
        assert_eq!(strict.letters[2][4], strict.letters[3][4], "{:?}", strict.letters);
        // Mixed vertical text with Latin rotates 'A' optically centered without crashing.
        let mixed = set("あAい", "", std::slice::from_ref(&jp), 100.0, 1.2, 0.0, 0.0, 0.0, false, 0.0, true,
                        "normal", false, "")
            .unwrap();
        assert_eq!(mixed.letters.len(), 3);
        assert!(mixed.letters[1][3] > mixed.letters[1][2], "{:?}", mixed.letters);
    }

    #[test]
    fn detect_text_classes_reports_multilingual_classes() {
        let report = super::detect_text_classes("Motolii 안녕 नमस्ते 2026!");
        assert!(report.contains("upper\t"), "{report}");
        assert!(report.contains("lower\t"), "{report}");
        assert!(report.contains("hangul\t"), "{report}");
        assert!(report.contains("devanagari\t"), "{report}");
        assert!(report.contains("digit\t"), "{report}");
        assert!(report.contains("punct\t"), "{report}");
    }

    #[test]
    fn starts_rtl_and_keep_all_preserve_multilingual_layout() {
        assert!(super::starts_rtl("مرحبا Motolii"));
        assert!(super::starts_rtl("2026 שלום"));
        assert!(!super::starts_rtl("Hello مرحبا"));
        assert!(!super::starts_rtl("안녕하세요"));

        // `break_mode == 2` (`word-break: keep-all`) keeps CJK/Korean word groups intact across line wraps.
        let jp = std::sync::Arc::new(noto_jp());
        let kept = super::set_shared(
            "あいう かきくけこ",
            "",
            std::slice::from_ref(&jp),
            None,
            100.0,
            1.2,
            0.0,
            0.0,
            550.0,
            2,
            0.0,
            false,
            "normal",
            false,
            "",
            super::TextExtras::default(),
        )
        .unwrap();
        // With keep-all at 550px, "かきくけこ" (500px) moves intact onto line 1 instead of splitting mid-word.
        assert_eq!(kept.letters[0][4], 0.0, "{:?}", kept.letters);
        for idx in 4..9 {
            assert_eq!(kept.letters[idx][4], 1.0, "char {idx} split under keep-all: {:?}", kept.letters);
        }
    }

    #[test]
    fn regex_rules_style_horizontal_and_respect_priority_order() {
        let jp = noto_jp();
        // Priority: @digit (70%) < @/\d+/ (140%) < explicit range 1 1 (200%).
        let styles = "@digit font-size: 70%; color: #0000ff\n\
                      @/\\d+/ font-size: 140%; color: #ff0000\n\
                      @/abc/i font-size: 130%\n\
                      1 1 font-size: 200%; color: #00ff00";
        let t = set("012AbCあ", styles, std::slice::from_ref(&jp), 100.0, 1.2, 0.0, 0.0, 0.0, false, 0.0, false,
                    "normal", false, "")
            .unwrap();
        // '0' and '2' take regex 140% over @digit 70%; '1' takes explicit 200%; 'あ' stays 100%.
        assert!(t.letters[0][1] > t.letters[6][1] * 0.70, "digit 0 should be scaled by regex: {:?}", t.letters);
        assert!(t.letters[1][1] > t.letters[0][1] + 20.0, "explicit range should beat regex: {:?}", t.letters);
        assert!((t.letters[0][1] - t.letters[2][1]).abs() < 1.0, "{:?}", t.letters);
        // Case-insensitive `/abc/i` scales 'A','b','C' to 130%.
        let plain = set("012AbCあ", "", std::slice::from_ref(&jp), 100.0, 1.2, 0.0, 0.0, 0.0, false, 0.0, false,
                        "normal", false, "")
            .unwrap();
        assert!(t.letters[3][1] > plain.letters[3][1] + 15.0, "plain={:?} styled={:?}", plain.letters, t.letters);
        assert!(t.letters[4][1] > plain.letters[4][1] + 10.0, "plain={:?} styled={:?}", plain.letters, t.letters);
    }

    #[test]
    fn regex_rules_apply_in_vertical_typesetting() {
        let jp = noto_jp();
        let plain = set("漢2026あ", "", std::slice::from_ref(&jp), 100.0, 1.2, 0.0, 0.0, 0.0, false, 0.0, true,
                        "normal", false, "")
            .unwrap();
        let styled = set("漢2026あ", "@/\\d+/ font-size: 150%; color: #ff8a3d", std::slice::from_ref(&jp), 100.0,
                         1.2, 0.0, 0.0, 0.0, false, 0.0, true, "normal", false, "")
            .unwrap();
        assert!(styled.lines[0][2] > plain.lines[0][2] + 40.0, "plain={} styled={}", plain.lines[0][2],
                styled.lines[0][2]);
        // Adjacent same-color digits ('2','0','2','6') merge into one color rect covering all four.
        assert_eq!(styled.colors.len(), 1, "{:?}", styled.colors);
        let digits_h: f32 = (1..=4).map(|idx| styled.letter_ys[idx][1]).sum();
        assert!((styled.colors[0][1] - styled.letter_ys[1][0]).abs() < 0.5, "{:?}", styled.colors);
        assert!((styled.colors[0][3] - digits_h).abs() < 0.5, "{:?}", styled.colors);
    }

    #[test]
    fn direct_parley_matches_blitz_exactly() {
        let jp = std::sync::Arc::new(noto_jp());
        let fonts = std::slice::from_ref(&jp);
        let cases: &[(&str, f32, f32, f32, f32, f32, i32, f32, &str, bool, &str)] = &[
            ("Hello 00:00:12", 100.0, 1.2, 0.0, 0.0, 0.0, 0, 0.0, "normal", false, ""),
            ("あ、い。「う」", 100.0, 1.2, 0.0, 0.0, 0.0, 0, 0.0, "normal", false, "palt kern"),
            ("あいう。", 100.0, 1.2, 0.0, 0.0, 300.0, 0, 0.0, "strict", false, ""),
            ("あいう\nあいう。", 100.0, 1.2, 0.0, 0.0, 0.0, 0, 1.0, "normal", true, ""),
            ("あいう かきくけこ", 100.0, 1.2, 0.0, 0.0, 550.0, 2, 0.5, "normal", false, ""),
            ("MOTOLII\nTEST", 80.0, 1.4, 50.0, 12.0, 0.0, 0, 0.5, "normal", false, ""),
            ("abcdef", 100.0, 1.2, 0.0, 0.0, 200.0, 1, 0.0, "none", false, ""),
            ("trailing\n", 100.0, 1.2, 0.0, 0.0, 0.0, 0, 0.0, "normal", false, ""),
            ("<a & \"b\">", 100.0, 1.2, 0.0, -8.0, 0.0, 0, 0.5, "normal", false, ""),
            ("   ", 100.0, 1.2, 0.0, 0.0, 0.0, 0, 0.0, "normal", false, ""),
        ];
        let first = skrifa::FontRef::from_index(jp.as_slice(), 0).unwrap();
        for &(words, size, line, tracking, slant, wrap, break_mode, align, kinsoku, hanging, features) in cases {
            let m = first.metrics(skrifa::instance::Size::new(size), skrifa::instance::LocationRef::default());
            let fm = [m.ascent, -m.descent];
            let parsed_feats = super::parse_features(features);
            let (ctx1, fam1) = super::acquire_font_context(None, fonts, &[]);
            let empty_gids = std::collections::HashMap::new();
            let direct = super::set_horizontal_direct(
                words, ctx1, &fam1, fm, size, size, line, tracking, slant, wrap, break_mode, align, kinsoku, hanging,
                &parsed_feats, super::TextExtras::default(), &empty_gids, &[],
            );
            let (ctx2, fam2) = super::acquire_font_context(None, fonts, &[]);
            let blitz = super::set_horizontal_blitz(
                words, "", ctx2, &fam2, fm, size, size, line, tracking, slant, wrap, break_mode, align, kinsoku,
                hanging, &parsed_feats, super::TextExtras::default(), &empty_gids, &[],
            )
            .unwrap();
            assert_eq!(direct.verbs, blitz.verbs, "verbs mismatch for {words:?}");
            assert_eq!(direct.points.len(), blitz.points.len(), "points len mismatch for {words:?}");
            for (i, (&a, &b)) in direct.points.iter().zip(&blitz.points).enumerate() {
                assert!((a - b).abs() < 1e-3, "point {i} mismatch for {words:?}: {a} vs {b}");
            }
            assert_eq!(direct.lines.len(), blitz.lines.len(), "lines len mismatch for {words:?}");
            for (i, (a, b)) in direct.lines.iter().zip(&blitz.lines).enumerate() {
                for j in 0..5 {
                    assert!((a[j] - b[j]).abs() < 1e-3, "line[{i}][{j}] mismatch for {words:?}: {a:?} vs {b:?}");
                }
            }
            assert_eq!(direct.letters.len(), blitz.letters.len(), "letters len mismatch for {words:?}");
            for (i, (a, b)) in direct.letters.iter().zip(&blitz.letters).enumerate() {
                for j in 0..5 {
                    assert!((a[j] - b[j]).abs() < 1e-3, "letter[{i}][{j}] mismatch for {words:?}: {a:?} vs {b:?}");
                }
            }
            assert_eq!(direct.letter_ys.len(), blitz.letter_ys.len(), "letter_ys len mismatch for {words:?}");
            for (i, (a, b)) in direct.letter_ys.iter().zip(&blitz.letter_ys).enumerate() {
                for j in 0..4 {
                    assert!((a[j] - b[j]).abs() < 1e-3, "letter_ys[{i}][{j}] mismatch for {words:?}: {a:?} vs {b:?}");
                }
            }
            assert_eq!(direct.colors.len(), blitz.colors.len(), "colors mismatch for {words:?}");
        }
    }

    #[test]
    fn cached_font_context_reuses_entries_across_calls() {
        let jp_path = concat!(env!("CARGO_MANIFEST_DIR"), "/../../third_party/noto_sans_jp/NotoSansJP-Regular.otf");
        let (k1, b1) = super::load_font_with_key(jp_path).unwrap();
        let (k2, b2) = super::load_font_with_key(jp_path).unwrap();
        assert_eq!(k1, k2);
        assert!(std::sync::Arc::ptr_eq(&b1, &b2));
        let keys = [k1];
        let bytes = [b1];
        let t1 = super::set_shared(
            "00:00:01", "", &bytes, Some(&keys), 100.0, 1.2, 0.0, 0.0, 0.0, 0, 0.0, false, "normal", false, "",
            super::TextExtras::default(),
        )
        .unwrap();
        let t2 = super::set_shared(
            "00:00:02", "", &bytes, Some(&keys), 100.0, 1.2, 0.0, 0.0, 0.0, 0, 0.0, false, "normal", false, "",
            super::TextExtras::default(),
        )
        .unwrap();
        assert_eq!(t1.letters.len(), 8);
        assert_eq!(t2.letters.len(), 8);
        assert!(t1.verbs.len() > 20 && t2.verbs.len() > 20);
    }

    #[test]
    fn regex_escapes_semicolons_colons_and_invalid_patterns_are_safe() {
        // Escaped slash `\/` matches literal `/`, and `;` / `:` inside pattern do not split declarations or leak into range_fonts.
        let styles = "@/font-family:fake;a\\/b/ color: #ff0000; font-family: '/fonts/Ok.ttf'\n\
                      @/[unclosed/ color: #00ff00\n\
                      @/abc/g color: #0000ff\n\
                      @// color: #112233\n\
                      @/\\b/ color: #445566\n\
                      @/z*/ color: #778899";
        assert_eq!(super::range_fonts(styles), vec!["/fonts/Ok.ttf".to_string()]);
        let words = "x font-family:fake;a/b y";
        let chars: Vec<char> = words.chars().collect();
        let ranges = super::parse_range_styles(words, styles, &chars);
        // Only the escaped-slash rule matches (zero-width matches & invalid rules are skipped).
        assert_eq!(ranges.len(), 1, "{:?}", ranges.iter().map(|r| (r.start, r.end)).collect::<Vec<_>>());
        assert_eq!(ranges[0].start, 2);
        assert_eq!(ranges[0].end, 22);
        // Mixed zero-width / non-zero-width pattern `/a*/` keeps only non-empty 'a' spans.
        let a_ranges = super::parse_range_styles(words, "@/a*/ color: #123456", &chars);
        assert_eq!(
            a_ranges.iter().map(|r| (r.start, r.end)).collect::<Vec<_>>(),
            vec![(8, 9), (15, 16), (19, 20)]
        );
    }

    #[test]
    fn font_alternates_finds_opentype_variants_in_noto_jp() {
        let jp = noto_jp();
        // '辻' has distinct JIS90/JIS2004/NLC variants in NotoSansJP-Regular.otf.
        let report = super::font_alternates(&jp, "辻");
        assert!(report.starts_with("default\t0\t"), "{report}");
        let lines: Vec<&str> = report.lines().collect();
        assert!(lines.len() >= 2, "expected at least one alternate glyph for 辻: {report}");
        assert!(lines[1].contains("\tM"), "expected SVG path outline: {}", lines[1]);
    }

    #[test]
    fn font_glyphs_lists_unencoded_glyphs_and_direct_gid_override_draws_them() {
        let jp = noto_jp();
        let report = super::font_glyphs(&jp, 0, 16, true);
        let mut lines = report.lines();
        let header = lines.next().unwrap_or("");
        assert!(header.starts_with("total\t"), "{header}");
        let first_glyph = lines.next().expect("NotoSansJP has unencoded glyphs");
        let cols: Vec<&str> = first_glyph.split('\t').collect();
        assert_eq!(cols.len(), 3, "{first_glyph}");
        let gid: u32 = cols[0].parse().unwrap();
        assert!(cols[1].is_empty(), "unencoded glyph should have empty codepoint: {first_glyph}");
        assert!(cols[2].starts_with('M'), "expected SVG path: {first_glyph}");

        // Render unencoded glyph directly via `glyph-id: <gid>` in both horizontal & vertical.
        let styles = format!("0 1 glyph-id: {gid}");
        let h = set("◌", &styles, std::slice::from_ref(&jp), 100.0, 1.2, 0.0, 0.0, 0.0, false, 0.0, false, "normal",
                    false, "")
            .unwrap();
        assert!(!h.verbs.is_empty(), "horizontal direct GID should emit outlines");
        let v = set("◌", &styles, std::slice::from_ref(&jp), 100.0, 1.2, 0.0, 0.0, 0.0, false, 0.0, true, "normal",
                    false, "")
            .unwrap();
        assert!(!v.verbs.is_empty(), "vertical direct GID should emit outlines");
    }

    #[test]
    fn vertical_range_font_feature_settings_changes_glyph_outline() {
        let jp = noto_jp();
        let plain = set("辻あ", "", std::slice::from_ref(&jp), 100.0, 1.2, 0.0, 0.0, 0.0, false, 0.0, true, "normal",
                        false, "")
            .unwrap();
        let alt = set("辻あ", "0 1 font-feature-settings: 'jp90' 1", std::slice::from_ref(&jp), 100.0, 1.2, 0.0, 0.0,
                      0.0, false, 0.0, true, "normal", false, "")
            .unwrap();
        assert_ne!(plain.verbs, alt.verbs, "scoped vertical jp90 should alter glyph outline");
    }

    #[test]
    fn hyphenation_breaks_long_english_word_with_hyphen() {
        let jp = noto_jp();
        let plain = set("internationalization", "", std::slice::from_ref(&jp), 100.0, 1.2, 0.0, 0.0, 500.0, false, 0.0,
                        false, "normal", false, "")
            .unwrap();
        let hyph = super::set_ex(
            "internationalization",
            "",
            std::slice::from_ref(&jp),
            100.0,
            1.2,
            0.0,
            0.0,
            500.0,
            false,
            0.0,
            false,
            "normal",
            false,
            "",
            super::TextExtras { hyphens: true, ..Default::default() },
        )
        .unwrap();
        assert!(hyph.lines.len() >= 2, "expected hyphenated wrap into >=2 lines: {:?}", hyph.lines);
        assert!(hyph.verbs.len() > plain.verbs.len(), "expected '-' glyph outline stamped on hyphenated break");
        assert_eq!(hyph.letters.len(), "internationalization".len());
    }

    #[test]
    fn tab_stops_align_segments_and_draw_leaders() {
        let jp = noto_jp();
        let no_leader = super::set_ex(
            "Item\t12.50",
            "",
            std::slice::from_ref(&jp),
            100.0,
            1.2,
            0.0,
            0.0,
            0.0,
            false,
            0.0,
            false,
            "normal",
            false,
            "",
            super::TextExtras { tab_stops: "10R", ..Default::default() },
        )
        .unwrap();
        let with_leader = super::set_ex(
            "Item\t12.50",
            "",
            std::slice::from_ref(&jp),
            100.0,
            1.2,
            0.0,
            0.0,
            0.0,
            false,
            0.0,
            false,
            "normal",
            false,
            "",
            super::TextExtras { tab_stops: "10R:.", ..Default::default() },
        )
        .unwrap();
        // Right-aligned "12.50" ends near 10em (1000px).
        let last = no_leader.letters.last().unwrap();
        assert!(((last[0] + last[1]) - 1000.0).abs() < 40.0, "last={last:?}");
        // Leader dots add extra outline verbs across the tab gap.
        assert!(with_leader.verbs.len() > no_leader.verbs.len() + 10, "expected dotted leader glyphs");
    }

    #[test]
    fn freeform_box_shape_and_avoid_shape_sculpt_line_intervals() {
        let jp = noto_jp();
        let copy = "Motolii typography flows inside circles and wraps cleanly around obstacle shapes in every line.";
        let circle = super::set_ex(
            copy,
            "",
            std::slice::from_ref(&jp),
            60.0,
            1.2,
            0.0,
            0.0,
            600.0,
            false,
            0.5,
            false,
            "normal",
            false,
            "",
            super::TextExtras { box_shape: "circle", ..Default::default() },
        )
        .unwrap();
        assert!(circle.lines.len() >= 3, "{:?}", circle.lines);
        // Inside a circle, middle line is wider than top line.
        let top_w = circle.lines[0][4];
        let mid_w = circle.lines[circle.lines.len() / 2][4];
        assert!(mid_w > top_w + 20.0, "circle top_w={top_w} mid_w={mid_w} lines={:?}", circle.lines);

        // Obstacle on the left pushes top lines to the right (`start_x > 100`).
        let avoid = super::set_ex(
            copy,
            "",
            std::slice::from_ref(&jp),
            60.0,
            1.2,
            0.0,
            0.0,
            600.0,
            false,
            0.0,
            false,
            "normal",
            false,
            "",
            super::TextExtras { avoid_shape: "left", avoid_pad: 0.25, ..Default::default() },
        )
        .unwrap();
        assert!(avoid.lines[0][3] > 150.0, "left obstacle should indent first line: {:?}", avoid.lines);

        // Custom SVG diamond path flows cleanly too.
        let custom = super::set_ex(
            copy,
            "",
            std::slice::from_ref(&jp),
            60.0,
            1.2,
            0.0,
            0.0,
            600.0,
            false,
            0.5,
            false,
            "normal",
            false,
            "",
            super::TextExtras { box_shape: "M 50 0 L 100 50 L 50 100 L 0 50 Z", ..Default::default() },
        )
        .unwrap();
        assert!(custom.lines.len() >= 3, "{:?}", custom.lines);
    }

    #[test]
    fn ruby_aozora_markup_and_style_rules_draw_above_and_beside_parent() {
        let jp = noto_jp();
        let plain = set("東京", "", std::slice::from_ref(&jp), 100.0, 1.2, 0.0, 0.0, 0.0, false, 0.0, false, "normal",
                        false, "")
            .unwrap();
        // Aozora-bunko inline ruby markup strips delimiters and draws furigana outlines above parent.
        let inline_h = set("｜東京《とうきょう》", "", std::slice::from_ref(&jp), 100.0, 1.2, 0.0, 0.0, 0.0, false, 0.0,
                           false, "normal", false, "")
            .unwrap();
        assert_eq!(inline_h.letters.len(), 2);
        assert!(inline_h.verbs.len() > plain.verbs.len() + 10);
        // Minimum Y point should rise above plain text due to ruby glyphs above the top.
        let min_y = |t: &super::Text| t.points.chunks_exact(2).map(|p| p[1]).fold(f32::INFINITY, f32::min);
        assert!(min_y(&inline_h) < min_y(&plain) - 10.0, "ruby should sit above parent");

        // `text_styles` ruby rule in vertical typesetting draws to the right of the column.
        let plain_v = set("東京", "", std::slice::from_ref(&jp), 100.0, 1.2, 0.0, 0.0, 0.0, false, 0.0, true, "normal",
                          false, "")
            .unwrap();
        let ruby_v = set("東京", "0 2 ruby: とうきょう", std::slice::from_ref(&jp), 100.0, 1.2, 0.0, 0.0, 0.0, false, 0.0,
                         true, "normal", false, "")
            .unwrap();
        let max_x = |t: &super::Text| t.points.chunks_exact(2).map(|p| p[0]).fold(f32::NEG_INFINITY, f32::max);
        assert!(max_x(&ruby_v) > max_x(&plain_v) + 15.0, "vertical ruby should sit to the right");
    }

    #[test]
    fn emphasis_marks_and_tatechuyoko_work_in_horizontal_and_vertical() {
        let jp = noto_jp();
        let plain = set("強調", "", std::slice::from_ref(&jp), 100.0, 1.2, 0.0, 0.0, 0.0, false, 0.0, false, "normal",
                        false, "")
            .unwrap();
        let emph = set("強調", "0 2 emphasis: sesame", std::slice::from_ref(&jp), 100.0, 1.2, 0.0, 0.0, 0.0, false, 0.0,
                       false, "normal", false, "")
            .unwrap();
        assert!(emph.verbs.len() > plain.verbs.len(), "emphasis marks should add glyph outlines");

        // Tatechuyoko packs "26" horizontally inside a single upright cell in vertical text.
        let v_plain = set("年26日", "", std::slice::from_ref(&jp), 100.0, 1.2, 0.0, 0.0, 0.0, false, 0.0, true, "normal",
                          false, "")
            .unwrap();
        let v_tcy = set("年26日", "1 2 tatechuyoko: 1", std::slice::from_ref(&jp), 100.0, 1.2, 0.0, 0.0, 0.0, false, 0.0,
                        true, "normal", false, "")
            .unwrap();
        // '2' (index 1) and '6' (index 2) share the same Y cell and '6' sits to the right of '2'.
        assert!((v_tcy.letter_ys[1][0] - v_tcy.letter_ys[2][0]).abs() < 1.0, "{:?}", v_tcy.letter_ys);
        assert!(v_tcy.letters[2][0] > v_tcy.letters[1][0] + 10.0, "{:?}", v_tcy.letters);
        // And '日' (index 3) sits higher than without tatechuyoko (saves a vertical cell).
        assert!(v_tcy.letter_ys[3][0] <= v_plain.letter_ys[3][0] + 1.0);
    }

    #[test]
    fn auto_fit_shrinks_overflowing_copy_into_box_height() {
        let jp = noto_jp();
        let copy = "Motolii auto-fit shrinks long headlines cleanly inside a fixed box without squashing aspect ratio.";
        let raw = set(copy, "", std::slice::from_ref(&jp), 120.0, 1.2, 0.0, 0.0, 400.0, false, 0.0, false, "normal",
                      false, "")
            .unwrap();
        let fitted = super::set_ex(
            copy,
            "",
            std::slice::from_ref(&jp),
            120.0,
            1.2,
            0.0,
            0.0,
            400.0,
            false,
            0.0,
            false,
            "normal",
            false,
            "",
            super::TextExtras { auto_fit: true, ..Default::default() },
        )
        .unwrap();
        let h = |t: &super::Text| t.lines.last().unwrap()[0] + t.lines.last().unwrap()[2] - (t.lines[0][0] - t.lines[0][1]);
        assert!(h(&raw) > 450.0, "raw should overflow 400px box: {}", h(&raw));
        assert!(h(&fitted) <= 410.0, "auto_fit should shrink to <=400px box: {}", h(&fitted));
        // Auto-fit keeps nominal font metrics so the canvas normalizer does not scale shrunk text back up.
        assert!((fitted.font[0] - raw.font[0]).abs() < 1.0, "{:?} vs {:?}", fitted.font, raw.font);
        assert!((fitted.font[1] - raw.font[1]).abs() < 1.0, "{:?} vs {:?}", fitted.font, raw.font);
    }

    #[test]
    fn inline_ruby_remaps_trailing_positional_styles() {
        let jp = noto_jp();
        // "｜東京《とうきょう》!" -> clean "東京!" (indices: 0='東', 1='京', 2='!')
        // Raw index 10 is '!' (len("｜東京《とうきょう》") == 10 chars).
        let t = set(
            "｜東京《とうきょう》!",
            "10 1 color: #ff0000",
            std::slice::from_ref(&jp),
            80.0,
            1.2,
            0.0,
            0.0,
            0.0,
            false,
            0.0,
            false,
            "normal",
            false,
            "",
        )
        .unwrap();
        assert_eq!(t.letters.len(), 3);
        assert!(!t.colors.is_empty(), "trailing color style should survive ruby stripping");
        assert!((t.colors[0][4] - 1.0).abs() < 0.01 && t.colors[0][5] < 0.01);
    }

    #[test]
    fn box_shape_rect_is_noop_and_non_positive_or_nan_size_is_safe() {
        let jp = noto_jp();
        // `box_shape: "rect"` with no wrap width must not silently wrap to a fallback box.
        let rect_noop = super::set_ex(
            "One single unwrapped line of text here",
            "",
            std::slice::from_ref(&jp),
            60.0,
            1.2,
            0.0,
            0.0,
            0.0,
            false,
            0.0,
            false,
            "normal",
            false,
            "",
            super::TextExtras { box_shape: "rect", ..Default::default() },
        )
        .unwrap();
        assert_eq!(rect_noop.lines.len(), 1);

        // Non-positive or NaN font size returns None instead of panicking or looping.
        for bad in [0.0f32, -10.0, f32::NAN, f32::INFINITY] {
            let res = super::set_ex(
                "Hi",
                "",
                std::slice::from_ref(&jp),
                bad,
                1.2,
                0.0,
                0.0,
                0.0,
                false,
                0.0,
                false,
                "normal",
                false,
                "",
                super::TextExtras::default(),
            );
            assert!(res.is_none(), "size={bad} should return None");
        }
    }

    #[test]
    fn tatechuyoko_stays_indivisible_across_vertical_column_wrap() {
        let jp = noto_jp();
        // "あいう26え" with wrap height just enough for 3 chars forces "26" onto column 2 together.
        let t = set(
            "あいう26え",
            "3 2 tatechuyoko: 1",
            std::slice::from_ref(&jp),
            100.0,
            1.2,
            0.0,
            0.0,
            340.0,
            false,
            0.0,
            true,
            "normal",
            false,
            "",
        )
        .unwrap();
        // Indices 3 ('2') and 4 ('6') must share the same column (same line index & Y band).
        assert_eq!(t.letters[3][4] as i32, t.letters[4][4] as i32, "{:?}", t.letters);
        assert!((t.letter_ys[3][0] - t.letter_ys[4][0]).abs() < 1.0, "{:?}", t.letter_ys);
    }

    #[test]
    fn emphasis_skips_whitespace_is_deterministic_and_nan_tracking_is_safe() {
        let jp = noto_jp();
        let a = set("あ い", "0 3 emphasis: sesame", std::slice::from_ref(&jp), 80.0, 1.2, 0.0, 0.0, 0.0, false, 0.0, false, "normal", false, "").unwrap();
        let b = set("あ い", "0 3 emphasis: sesame", std::slice::from_ref(&jp), 80.0, 1.2, 0.0, 0.0, 0.0, false, 0.0, false, "normal", false, "").unwrap();
        let no_space = set("あい", "0 2 emphasis: sesame", std::slice::from_ref(&jp), 80.0, 1.2, 0.0, 0.0, 0.0, false, 0.0, false, "normal", false, "").unwrap();
        assert_eq!(a.verbs, b.verbs, "emphasis output must be deterministic");
        assert_eq!(a.points, b.points);
        // Space receives no emphasis glyph, so total verb count matches "あい".
        assert_eq!(a.verbs.len(), no_space.verbs.len());

        // Non-finite vertical letter-spacing must be ignored instead of producing NaN coordinates.
        let safe_v = set("年26日", "1 2 tatechuyoko: 1; letter-spacing: NaNem", std::slice::from_ref(&jp), 80.0, 1.2, 0.0, 0.0, 0.0, false, 0.0, true, "normal", false, "").unwrap();
        assert!(safe_v.points.iter().all(|v| v.is_finite()));

        // Vertical emphasis fallback never overwrites resolved fallback glyph with `.notdef`,
        // and `emphasis: none` cancels an inherited class emphasis rule cleanly.
        let v_emph = set("強調", "@kanji emphasis: sesame\n1 1 emphasis: none", std::slice::from_ref(&jp), 80.0, 1.2, 0.0, 0.0, 0.0, false, 0.0, true, "normal", false, "").unwrap();
        let v_plain = set("強調", "", std::slice::from_ref(&jp), 80.0, 1.2, 0.0, 0.0, 0.0, false, 0.0, true, "normal", false, "").unwrap();
        assert!(v_emph.verbs.len() > v_plain.verbs.len(), "first kanji should still draw vertical emphasis");
        let v_both = set("強調", "@kanji emphasis: sesame", std::slice::from_ref(&jp), 80.0, 1.2, 0.0, 0.0, 0.0, false, 0.0, true, "normal", false, "").unwrap();
        assert!(v_emph.verbs.len() < v_both.verbs.len(), "second kanji emphasis should be cleared by `emphasis: none`");
    }

    #[test]
    fn prolonged_sound_mark_inherits_kana_context() {
        let clf = super::CharClassifier::new();
        let matches = |s: &str, idx: usize, cls: &str| {
            let chars: Vec<char> = s.chars().collect();
            let compiled = clf.compile_class(cls);
            clf.matches_at(&chars, idx, &compiled)
        };
        // Hiragana context: あー and chained ふぁーーー inherit hiragana, not katakana/punct.
        assert!(matches("あー", 1, "hiragana"));
        assert!(!matches("あー", 1, "katakana"));
        assert!(!matches("あー", 1, "punct"));
        for idx in 2..=4 {
            assert!(matches("ふぁーーー", idx, "hiragana"), "idx={idx}");
            assert!(!matches("ふぁーーー", idx, "katakana"), "idx={idx}");
        }
        // Katakana context: アー and コーヒー inherit katakana, not hiragana/punct.
        assert!(matches("アー", 1, "katakana"));
        assert!(!matches("アー", 1, "hiragana"));
        assert!(matches("コーヒー", 1, "katakana"));
        assert!(matches("コーヒー", 3, "katakana"));
        // Standalone or after kanji: falls back to punct (neither hiragana nor katakana).
        assert!(matches("ー", 0, "punct"));
        assert!(!matches("ー", 0, "hiragana"));
        assert!(!matches("ー", 0, "katakana"));
        assert!(matches("漢字ー", 2, "punct"));
        assert!(!matches("漢字ー", 2, "hiragana"));
        assert!(!matches("漢字ー", 2, "katakana"));

        // Detection must not report katakana for pure hiragana + prolonged sound mark.
        let det_hira = super::detect_text_classes("あーいーーー");
        assert!(det_hira.contains("hiragana\t"), "{det_hira}");
        assert!(!det_hira.contains("katakana\t"), "{det_hira}");
        let det_kata = super::detect_text_classes("コーヒー");
        assert!(det_kata.contains("katakana\t"), "{det_kata}");
        assert!(!det_kata.contains("hiragana\t"), "{det_kata}");
    }
}
