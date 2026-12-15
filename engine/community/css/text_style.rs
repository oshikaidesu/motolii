//! CSS style rule parsing, Unicode script/class detection, and ruby/emphasis stamping.

use super::*;

pub(super) fn escape(s: &str) -> String {
    s.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
}

/// Stops and commas allowed to hang past the line/column end (CSS Text 4 `allow-end`).
pub(super) fn is_hanging_punct(c: char) -> bool {
    matches!(
        c,
        '、' | '。'
            | '，'
            | '．'
            | '｡'
            | '､'
            | ','
            | '.'
            | '\u{FE50}'
            | '\u{FE52}'
            | '\u{FE10}'
            | '\u{FE11}'
    )
}

/// True when the first strong directional character belongs to an RTL script (UAX #9 heuristic).
pub(super) fn starts_rtl(words: &str) -> bool {
    let scripts = CodePointMapData::<Script>::new();
    for c in words.chars() {
        match scripts.get(c) {
            Script::Arabic | Script::Hebrew | Script::Syriac | Script::Thaana | Script::Nko => {
                return true;
            }
            Script::Common | Script::Inherited | Script::Unknown => continue,
            _ => return false,
        }
    }
    false
}

/// Detects the primary BCP-47 language tag and HarfRust script from Unicode script properties.
pub(super) fn detect_locale(words: &str) -> (&'static str, harfrust::Script) {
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
pub(super) fn resolve_locale(
    words: &str,
    override_locale: &str,
) -> (&'static str, harfrust::Script) {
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
pub(super) fn harfrust_script_of(s: Script, fallback: harfrust::Script) -> harfrust::Script {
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
pub(super) fn parse_features(raw: &str) -> Vec<([u8; 4], u32)> {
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
            if clean.len() == 4
                && clean
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b == b' ')
            {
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

pub(super) fn format_css_features(feats: &[([u8; 4], u32)]) -> String {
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

pub(super) fn css_line_break(kinsoku: &str) -> &'static str {
    match kinsoku.trim() {
        "strict" => "strict",
        "loose" => "loose",
        "none" | "anywhere" => "anywhere",
        _ => "normal",
    }
}

/// Parses a regex rule line `@/<pattern>/<flags> <css-declarations>`, unescaping `\/` to `/`
/// and validating flags (`i`, `m`, `s`, `u`). Returns `(pattern, flags, declarations)`.
pub(super) fn parse_regex_rule_line(line: &str) -> Option<(String, String, &str)> {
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
    let flag_end = after
        .find(|c: char| !c.is_ascii_alphabetic())
        .unwrap_or(after.len());
    let flags = &after[..flag_end];
    if !flags
        .bytes()
        .all(|b| matches!(b, b'i' | b'm' | b's' | b'u'))
    {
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
pub(super) enum ParsedRule<'a> {
    Regex(String, String, &'a str),
    Class(&'a str, &'a str),
    Pos(usize, usize, &'a str),
}

/// Parses one `text_styles` rule line in a single pass so `;` / `:` inside
/// a regex pattern cannot be misread as CSS declarations.
pub(super) fn parse_rule_line(line: &str) -> Option<ParsedRule<'_>> {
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
pub(super) fn split_rule_decls(line: &str) -> Option<&str> {
    match parse_rule_line(line)? {
        ParsedRule::Regex(_, _, decls)
        | ParsedRule::Class(_, decls)
        | ParsedRule::Pos(_, _, decls) => Some(decls),
    }
}

/// Compiles and caches a `text_styles` regular expression with bounded NFA/DFA limits.
pub(super) fn compile_regex(pattern: &str, flags: &str) -> Option<Arc<Regex>> {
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
pub(super) fn range_fonts(styles: &str) -> Vec<String> {
    if styles.trim().is_empty() {
        return Vec::new();
    }
    let mut files: Vec<String> = styles
        .lines()
        .filter_map(split_rule_decls)
        .flat_map(|decls| decls.split(';'))
        .filter_map(|d| {
            d.trim()
                .split_once(':')
                .filter(|(k, _)| k.trim().ends_with("font-family"))
        })
        .filter_map(|(_, v)| v.split(',').next())
        .map(|f| f.trim().trim_matches(['\'', '"']).to_string())
        .filter(|f| !f.is_empty())
        .collect();
    files.sort();
    files.dedup();
    files
}

pub(super) enum CompiledClass {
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

pub(super) struct CharClassifier {
    scripts: CodePointMapDataBorrowed<'static, Script>,
    gc: CodePointMapDataBorrowed<'static, GeneralCategory>,
    emoji: CodePointSetDataBorrowed<'static>,
    script_parser: PropertyParserBorrowed<'static, Script>,
}

impl CharClassifier {
    pub(super) fn new() -> Self {
        Self {
            scripts: CodePointMapData::<Script>::new(),
            gc: CodePointMapData::<GeneralCategory>::new(),
            emoji: CodePointSetData::new::<ExtendedPictographic>(),
            script_parser: PropertyParser::<Script>::new(),
        }
    }

    pub(super) fn compile_class(&self, cls: &str) -> CompiledClass {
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
                Some(want) if want != Script::Common && want != Script::Inherited => {
                    CompiledClass::Script(want)
                }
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

    pub(super) fn matches_at(&self, chars: &[char], idx: usize, cls: &CompiledClass) -> bool {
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
                self.scripts.get(c) == Script::Latin
                    && GeneralCategoryGroup::UppercaseLetter.contains(self.gc.get(c))
            }
            CompiledClass::Lower => {
                self.scripts.get(c) == Script::Latin
                    && GeneralCategoryGroup::LowercaseLetter.contains(self.gc.get(c))
            }
            CompiledClass::Latin => self.scripts.get(c) == Script::Latin,
            CompiledClass::Digit => self.gc.get(c) == GeneralCategory::DecimalNumber,
            CompiledClass::Punct => {
                GeneralCategoryGroup::Punctuation.contains(self.gc.get(c))
                    || matches!(c, 'ー' | '〜' | '～')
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
pub(super) fn char_matches_class(c: char, cls: &str) -> bool {
    let classifier = CharClassifier::new();
    let compiled = classifier.compile_class(cls);
    classifier.matches(c, &compiled)
}

/// Canonical class key for one character in context, or None for whitespace/control characters.
pub(super) fn primary_class_at(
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
        let Some((id, label, name)) = primary_class_at(&chars, i, &classifier, &script_names)
        else {
            continue;
        };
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

pub(super) fn parse_decls(raw: &str) -> Vec<(String, String)> {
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

pub(super) fn parse_range_styles(words: &str, styles: &str, chars: &[char]) -> Vec<RangeStyle> {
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
        let Some(rule) = parse_rule_line(line) else {
            continue;
        };
        match rule {
            ParsedRule::Regex(pattern, flags, decl_raw) => {
                let decls = parse_decls(decl_raw);
                if decls.is_empty() {
                    continue;
                }
                let Some(re) = compile_regex(&pattern, &flags) else {
                    continue;
                };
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
                        regex_ranges.push(RangeStyle {
                            start: s,
                            end: e,
                            decls: decls.clone(),
                        });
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
                    class_ranges.push(RangeStyle {
                        start,
                        end: i,
                        decls: decls.clone(),
                    });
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
                    pos_ranges.push(RangeStyle {
                        start: s,
                        end: e,
                        decls,
                    });
                }
            }
        }
    }
    class_ranges.extend(regex_ranges);
    class_ranges.extend(pos_ranges);
    class_ranges
}

/// Extracts explicit `glyph-id: <u32>` overrides per character index from `styles`.
pub(super) fn parse_glyph_id_overrides(words: &str, styles: &str) -> HashMap<usize, u32> {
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
pub(super) fn parse_annotations(
    words: &str,
    styles: &str,
) -> (Vec<RubySpan>, BTreeMap<usize, char>) {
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
                    rubies.push(RubySpan {
                        start: r.start,
                        end: r.end,
                        reading: reading.to_string(),
                    });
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
pub(super) fn stamp_ruby_and_emphasis(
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
    let faces: Vec<FontRef<'_>> = fonts
        .iter()
        .filter_map(|b| FontRef::from_index(b, 0).ok())
        .collect();
    if faces.is_empty() {
        return;
    }
    let chars: Vec<char> = clean_words.chars().collect();
    let shaper_datas: Vec<Option<ShaperData>> = if vertical {
        faces.iter().map(|f| Some(ShaperData::new(f))).collect()
    } else {
        Vec::new()
    };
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
        let feats = [
            Feature::new(HbTag::new(b"vert"), 1, ..),
            Feature::new(HbTag::new(b"vrt2"), 1, ..),
        ];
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
                let x0 = seg
                    .iter()
                    .map(|&idx| out.letters[idx][0])
                    .fold(f32::INFINITY, f32::min);
                let x1 = seg
                    .iter()
                    .map(|&idx| out.letters[idx][0] + out.letters[idx][1])
                    .fold(f32::NEG_INFINITY, f32::max);
                let top_y = seg
                    .iter()
                    .map(|&idx| out.letter_ys[idx][0])
                    .fold(f32::INFINITY, f32::min);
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
                        let ds =
                            DrawSettings::unhinted(Size::new(ruby_size), LocationRef::default());
                        draw_outline_plain(out, &o, ds, (rx, ry_base), slant_tan);
                    }
                    rx += adv + extra_gap;
                }
            } else {
                let y0 = seg
                    .iter()
                    .map(|&idx| out.letter_ys[idx][0])
                    .fold(f32::INFINITY, f32::min);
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
                        let ds =
                            DrawSettings::unhinted(Size::new(ruby_size), LocationRef::default());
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
            || chars
                .get(idx)
                .is_some_and(|ch| ch.is_whitespace() || ch.is_control())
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
            let ds = DrawSettings::unhinted(Size::new(em_size), LocationRef::default());
            draw_outline_plain(out, &o, ds, (mx, my), slant_tan);
        }
    }
}

/// The words as HTML: each run of characters that the same ranges cover, in a span with their declarations in order.
pub(super) fn spans(words: &str, styles: &str, fallback: &str) -> String {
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
    let mut cuts: Vec<usize> = ranges
        .iter()
        .flat_map(|r| [r.0, r.1])
        .chain([0, n])
        .collect();
    cuts.sort_unstable();
    cuts.dedup();
    let mut html = String::new();
    for w in cuts.windows(2) {
        let piece: String = chars[w[0]..w[1]].iter().collect();
        let css: Vec<&str> = ranges
            .iter()
            .filter(|r| r.0 <= w[0] && w[1] <= r.1)
            .map(|r| r.2.as_str())
            .collect();
        if css.is_empty() {
            html += &escape(&piece);
        } else {
            html += &format!(
                r#"<span style="{}">{}</span>"#,
                escape(&css.join("; ")),
                escape(&piece)
            );
        }
    }
    html
}
