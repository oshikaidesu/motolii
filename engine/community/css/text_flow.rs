//! Advanced layout helpers for `text.rs`:
//! - Freeform text box shapes (`shape-inside`) & obstacle wrap-around (`shape-outside`)
//!   via polygon scanline interval solving over `svgtypes` SVG paths or named presets.
//! - Tab stops (Left / Center / Right / Decimal) and repeated tab leader layout.
//! - Lightweight English/Latin Knuth-Liang-style hyphenation + Unicode soft-hyphen (`U+00AD`).

use svgtypes::{PathParser, PathSegment};

/// One ruby (furigana) annotation bound to a parent character range `[start, end)`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RubySpan {
    pub start: usize,
    pub end: usize,
    pub reading: String,
}

/// Strips inline Aozora-bunko ruby markup (`｜親文字《ふりがな》` or `漢字《かんじ》`) from `words`,
/// returning `(clean_words, extracted_ruby_spans, orig_to_clean_char_index)`.
/// Leaves plain text untouched when no `《` exists.
pub fn extract_inline_ruby(words: &str) -> (String, Vec<RubySpan>, Vec<Option<usize>>) {
    let orig_len = words.chars().count();
    if !words.contains('《') || !words.contains('》') {
        return (words.to_string(), Vec::new(), (0..orig_len).map(Some).collect());
    }
    let chars: Vec<char> = words.chars().collect();
    let n = chars.len();
    let mut clean = String::with_capacity(words.len());
    let mut clean_chars: Vec<char> = Vec::with_capacity(n);
    let mut orig_to_clean: Vec<Option<usize>> = vec![None; n];
    let mut rubies: Vec<RubySpan> = Vec::new();
    let mut i = 0usize;

    while i < n {
        // Explicit anchor `｜親文字《ルビ》` (abort if another pipe/close bracket appears before `《`)
        if (chars[i] == '｜' || chars[i] == '|')
            && let Some(open) = (i + 1..n).find(|&k| matches!(chars[k], '《' | '\n' | '｜' | '|' | '》'))
            && chars[open] == '《'
            && let Some(close) = (open + 1..n).find(|&k| matches!(chars[k], '》' | '\n' | '《'))
            && chars[close] == '》'
            && open > i + 1
            && close > open + 1
        {
            let start = clean_chars.len();
            for k in (i + 1)..open {
                let c = chars[k];
                orig_to_clean[k] = Some(clean_chars.len());
                clean.push(c);
                clean_chars.push(c);
            }
            let reading: String = chars[open + 1..close].iter().collect();
            rubies.push(RubySpan { start, end: clean_chars.len(), reading });
            i = close + 1;
            continue;
        }
        // Implicit kanji/base run before `《ルビ》` (stop at previous ruby end to avoid encroachment)
        if chars[i] == '《'
            && let Some(close) = (i + 1..n).find(|&k| matches!(chars[k], '》' | '\n' | '《'))
            && chars[close] == '》'
            && close > i + 1
            && !clean_chars.is_empty()
        {
            let min_start = rubies.last().map_or(0, |r| r.end);
            let mut start = clean_chars.len();
            while start > min_start {
                let prev = clean_chars[start - 1];
                if prev.is_whitespace() || matches!(prev, '、' | '。' | '「' | '」' | '（' | '）' | '！' | '？' | ',' | '.') {
                    break;
                }
                start -= 1;
                if start > min_start && is_cjk_ideograph(prev) != is_cjk_ideograph(clean_chars[start - 1]) {
                    break;
                }
            }
            if start < clean_chars.len() {
                let reading: String = chars[i + 1..close].iter().collect();
                rubies.push(RubySpan { start, end: clean_chars.len(), reading });
                i = close + 1;
                continue;
            }
        }
        orig_to_clean[i] = Some(clean_chars.len());
        clean.push(chars[i]);
        clean_chars.push(chars[i]);
        i += 1;
    }

    (clean, rubies, orig_to_clean)
}

fn is_cjk_ideograph(c: char) -> bool {
    let u = c as u32;
    (0x4E00..=0x9FFF).contains(&u) || (0x3400..=0x4DBF).contains(&u) || c == '々'
}

/// Resolves an emphasis-mark keyword (`sesame`, `dot`, `circle`, `double-circle`, `triangle`)
/// or single character into the Unicode mark to stamp above/beside each character.
pub fn emphasis_char(spec: &str) -> Option<char> {
    let s = spec.trim();
    if s.is_empty() || s.eq_ignore_ascii_case("none") || s.eq_ignore_ascii_case("off") {
        return None;
    }
    match s.to_ascii_lowercase().as_str() {
        "sesame" | "filled-sesame" | "goma" => Some('﹅'),
        "open-sesame" => Some('﹆'),
        "dot" | "filled-dot" | "bullet" => Some('•'),
        "circle" | "open-circle" => Some('○'),
        "filled-circle" => Some('●'),
        "double-circle" => Some('◎'),
        "triangle" => Some('▲'),
        _ => s.chars().next(),
    }
}

/// Alignment mode for a single tab stop.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TabAlign {
    Left,
    Center,
    Right,
    Decimal,
}

/// One parsed tab stop definition (`pos_em` in em units from line start).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct TabStop {
    pub pos_em: f32,
    pub align: TabAlign,
    pub leader: Option<char>,
}

/// Parses a space- or comma-separated tab-stop specification such as:
/// `4L 10R:. 14C:- 18D` (position in em, optional alignment `L|C|R|D`, optional `:leader`).
pub fn parse_tab_stops(spec: &str) -> Vec<TabStop> {
    let mut stops = Vec::new();
    for raw in spec.split(|c: char| c.is_whitespace() || c == ',' || c == ';') {
        let tok = raw.trim();
        if tok.is_empty() {
            continue;
        }
        let (head, leader) = match tok.split_once(':') {
            Some((h, l)) => (h, l.chars().next()),
            None => (tok, None),
        };
        if head.is_empty() {
            continue;
        }
        let last = head.chars().last().unwrap_or('L');
        let (num_str, align) = match last.to_ascii_uppercase() {
            'L' => (&head[..head.len() - 1], TabAlign::Left),
            'C' => (&head[..head.len() - 1], TabAlign::Center),
            'R' => (&head[..head.len() - 1], TabAlign::Right),
            'D' => (&head[..head.len() - 1], TabAlign::Decimal),
            _ => (head, TabAlign::Left),
        };
        if let Ok(pos_em) = num_str.parse::<f32>()
            && pos_em.is_finite()
            && pos_em > 0.0
        {
            stops.push(TabStop { pos_em, align, leader });
        }
    }
    stops.sort_by(|a, b| a.pos_em.partial_cmp(&b.pos_em).unwrap_or(std::cmp::Ordering::Equal));
    stops
}

/// One leader fill span generated between two tab-aligned segments on a line.
#[derive(Clone, Copy, Debug)]
pub struct TabLeaderSpan {
    pub x_start: f32,
    pub x_end: f32,
    pub ch: char,
}

/// Resolves tab stops across one line's character clusters (`(char, natural_advance)`).
/// Returns `(per_cluster_x, total_line_width, leader_spans)`.
pub fn resolve_line_tabs(
    clusters: &[(char, f32)],
    stops: &[TabStop],
    em_px: f32,
) -> (Vec<f32>, f32, Vec<TabLeaderSpan>) {
    let n = clusters.len();
    let mut xs = vec![0.0f32; n];
    let mut leaders = Vec::new();
    if n == 0 {
        return (xs, 0.0, leaders);
    }

    // Split cluster indices into segments separated by `\t`.
    let mut segs: Vec<(Option<usize>, usize, usize)> = Vec::new();
    let mut start = 0usize;
    let mut tab_idx: Option<usize> = None;
    for (i, &(ch, _)) in clusters.iter().enumerate() {
        if ch == '\t' {
            segs.push((tab_idx, start, i));
            tab_idx = Some(i);
            start = i + 1;
        }
    }
    segs.push((tab_idx, start, n));

    let default_tab = (4.0 * em_px).max(1.0);
    let mut cursor = 0.0f32;

    for (seg_i, &(ti, s, e)) in segs.iter().enumerate() {
        if seg_i == 0 {
            for i in s..e {
                xs[i] = cursor;
                cursor += clusters[i].1;
            }
            continue;
        }
        let tab_origin = cursor;
        if let Some(tab_cluster) = ti {
            xs[tab_cluster] = tab_origin;
        }

        // Measure segment width (and offset to decimal separator `.` or `,` for Decimal alignment).
        let mut seg_w = 0.0f32;
        let mut dec_w = None;
        for &(ch, adv) in &clusters[s..e] {
            if dec_w.is_none() && (ch == '.' || ch == ',') {
                dec_w = Some(seg_w);
            }
            seg_w += adv;
        }

        // Find the first tab stop strictly past `tab_origin`.
        let chosen = stops.iter().find(|st| st.pos_em * em_px > tab_origin + 0.5).copied();
        let (target_x, align, leader) = match chosen {
            Some(st) => (st.pos_em * em_px, st.align, st.leader),
            None => ((((tab_origin / default_tab).floor() + 1.0) * default_tab), TabAlign::Left, None),
        };

        let seg_start = match align {
            TabAlign::Left => target_x,
            TabAlign::Center => (target_x - 0.5 * seg_w).max(tab_origin),
            TabAlign::Right => (target_x - seg_w).max(tab_origin),
            TabAlign::Decimal => (target_x - dec_w.unwrap_or(seg_w)).max(tab_origin),
        };

        if let Some(lch) = leader
            && seg_start > tab_origin + em_px * 0.25
        {
            leaders.push(TabLeaderSpan { x_start: tab_origin, x_end: seg_start, ch: lch });
        }

        cursor = seg_start;
        for i in s..e {
            xs[i] = cursor;
            cursor += clusters[i].1;
        }
    }

    (xs, cursor, leaders)
}

/// Inserts Unicode soft-hyphens (`\u{00AD}`) into Latin words >= 5 ASCII letters when `hyphens` is enabled,
/// while preserving any user-supplied `\u{00AD}` break points across all scripts.
pub fn insert_hyphen_opportunities(words: &str) -> String {
    let mut out = String::with_capacity(words.len() + words.len() / 8);
    let mut word = String::new();
    let flush = |w: &mut String, out: &mut String| {
        if w.is_empty() {
            return;
        }
        if w.len() >= 5 && w.bytes().all(|b| b.is_ascii_alphabetic()) {
            let pts = english_hyphen_points(w);
            for (i, ch) in w.chars().enumerate() {
                if i > 0 && pts[i] {
                    out.push('\u{00AD}');
                }
                out.push(ch);
            }
        } else {
            out.push_str(w);
        }
        w.clear();
    };
    for ch in words.chars() {
        if ch.is_ascii_alphabetic() {
            word.push(ch);
        } else {
            flush(&mut word, &mut out);
            out.push(ch);
        }
    }
    flush(&mut word, &mut out);
    out
}

/// Compact Knuth-Liang-inspired English syllable break finder (min 2 chars before, min 3 chars after).
fn english_hyphen_points(word: &str) -> Vec<bool> {
    let lower: Vec<u8> = word.bytes().map(|b| b.to_ascii_lowercase()).collect();
    let n = lower.len();
    let mut pts = vec![false; n];
    if n < 5 {
        return pts;
    }
    let is_vowel = |b: u8| matches!(b, b'a' | b'e' | b'i' | b'o' | b'u' | b'y');

    // Common prefixes & suffixes give high-precision cuts first.
    const PREFIXES: &[&[u8]] = &[
        b"inter", b"super", b"trans", b"under", b"multi", b"micro", b"photo", b"compo", b"auto", b"anti", b"over",
        b"semi", b"sub", b"pre", b"pro", b"non", b"mis", b"dis", b"con", b"com", b"un", b"re", b"in", b"ex", b"de",
    ];
    for p in PREFIXES {
        if lower.starts_with(p) && n - p.len() >= 3 {
            pts[p.len()] = true;
            break;
        }
    }
    const SUFFIXES: &[&[u8]] = &[
        b"ation", b"ition", b"ment", b"ness", b"less", b"able", b"ible", b"tion", b"sion", b"ious", b"eous", b"ance",
        b"ence", b"ical", b"ship", b"ward", b"ing", b"ful", b"ity", b"ive", b"ous", b"ize", b"ise", b"est", b"ary",
        b"ory", b"ly",
    ];
    for s in SUFFIXES {
        if lower.ends_with(s) && n - s.len() >= 2 {
            pts[n - s.len()] = true;
            break;
        }
    }

    // General English V-C-C-V and V-C-V rules, protecting digraphs.
    let digraph = |a: u8, b: u8| {
        matches!(
            (a, b),
            (b'c', b'h')
                | (b's', b'h')
                | (b't', b'h')
                | (b'p', b'h')
                | (b'w', b'h')
                | (b'c', b'k')
                | (b'n', b'g')
                | (b'q', b'u')
                | (b't', b'r')
                | (b'p', b'r')
                | (b'b', b'r')
                | (b'c', b'r')
                | (b'd', b'r')
                | (b'f', b'r')
                | (b'g', b'r')
                | (b'p', b'l')
                | (b'b', b'l')
                | (b'c', b'l')
                | (b'f', b'l')
                | (b'g', b'l')
                | (b's', b't')
                | (b's', b'p')
        )
    };

    for i in 2..n.saturating_sub(2) {
        if is_vowel(lower[i - 1]) && !is_vowel(lower[i]) {
            // Find consonant cluster length starting at i.
            let mut j = i;
            while j < n && !is_vowel(lower[j]) {
                j += 1;
            }
            if j >= n {
                break;
            }
            let clen = j - i;
            let cut = if clen == 1 {
                // V-CV (e.g. ty-pog-ra-phy)
                i
            } else if clen == 2 {
                if digraph(lower[i], lower[i + 1]) { i } else { i + 1 }
            } else {
                // V-C-CCV
                i + 1
            };
            if cut >= 2 && n - cut >= 3 {
                pts[cut] = true;
            }
        }
    }
    pts
}

/// A closed 2D polygon used for scanline shape-inside / shape-outside interval solving.
pub type Polygon = Vec<(f32, f32)>;

/// True when `spec` names an active shape preset or SVG path (excludes empty / `none` / `rect`).
pub fn is_active_shape(spec: &str) -> bool {
    let s = spec.trim();
    !s.is_empty() && !s.eq_ignore_ascii_case("none") && !s.eq_ignore_ascii_case("rect")
}

fn sample_polygon_uniform(poly: &Polygon, steps: usize) -> Polygon {
    if poly.len() < 2 || steps == 0 {
        return Vec::new();
    }
    let n = poly.len();
    let mut cum = Vec::with_capacity(n + 1);
    cum.push(0.0f32);
    let mut total = 0.0f32;
    for i in 0..n {
        let (x0, y0) = poly[i];
        let (x1, y1) = poly[(i + 1) % n];
        total += (x1 - x0).hypot(y1 - y0);
        cum.push(total);
    }
    if total <= 1e-6 {
        return vec![poly[0]; steps];
    }
    // Rotate starting index to topmost point so rect <-> circle <-> diamond morphs stay untwisted.
    let mut start_idx = 0usize;
    let mut best_y = f32::INFINITY;
    for (i, &(_, y)) in poly.iter().enumerate() {
        if y < best_y {
            best_y = y;
            start_idx = i;
        }
    }
    let start_d = cum[start_idx];
    let mut out = Vec::with_capacity(steps);
    for k in 0..steps {
        let target = (start_d + (k as f32 / steps as f32) * total) % total;
        let mut seg = 0usize;
        while seg + 1 < n && cum[seg + 1] < target {
            seg += 1;
        }
        let seg_len = (cum[seg + 1] - cum[seg]).max(1e-6);
        let f = ((target - cum[seg]) / seg_len).clamp(0.0, 1.0);
        let (x0, y0) = poly[seg];
        let (x1, y1) = poly[(seg + 1) % n];
        out.push((x0 + (x1 - x0) * f, y0 + (y1 - y0) * f));
    }
    out
}

fn shape_or_rect(spec: &str, box_w: f32, box_h: f32, is_avoid: bool) -> Vec<Polygon> {
    let s = spec.trim();
    if s.is_empty() || s.eq_ignore_ascii_case("rect") || s.eq_ignore_ascii_case("none") {
        // Start at top-center clockwise so perimeter correspondence with diamond/circle/triangle is symmetric.
        return vec![vec![
            (box_w * 0.5, 0.0),
            (box_w, 0.0),
            (box_w, box_h),
            (0.0, box_h),
            (0.0, 0.0),
        ]];
    }
    build_shape_polygons(s, box_w, box_h, is_avoid)
}

/// Builds closed polygon(s) in `[0, box_w] x [0, box_h]` from a preset name (`circle`, `diamond`,
/// `arch`, `triangle`, `left`, `right`), a continuous morph (`morph|<a>|<b>|<u>`), or an arbitrary SVG path (`M...`).
pub fn build_shape_polygons(spec: &str, box_w: f32, box_h: f32, is_avoid: bool) -> Vec<Polygon> {
    let s = spec.trim();
    if !is_active_shape(s) || !box_w.is_finite() || !box_h.is_finite() || box_w <= 1.0 || box_h <= 1.0 {
        return Vec::new();
    }
    if let Some(rest) = s.strip_prefix("morph|") {
        let parts: Vec<&str> = rest.split('|').collect();
        if parts.len() == 3
            && let Ok(u) = parts[2].parse::<f32>()
            && u.is_finite()
        {
            let u = u.clamp(0.0, 1.0);
            let pa = shape_or_rect(parts[0], box_w, box_h, is_avoid);
            let pb = shape_or_rect(parts[1], box_w, box_h, is_avoid);
            if let (Some(a), Some(b)) = (pa.first(), pb.first()) {
                let sa = sample_polygon_uniform(a, 48);
                let sb = sample_polygon_uniform(b, 48);
                let blended: Polygon = sa
                    .iter()
                    .zip(sb.iter())
                    .map(|(&(ax, ay), &(bx, by))| (ax + (bx - ax) * u, ay + (by - ay) * u))
                    .collect();
                return vec![blended];
            }
        }
        return Vec::new();
    }
    match s.to_ascii_lowercase().as_str() {
        "circle" | "ellipse" => {
            let (cx, cy, rx, ry) = if is_avoid {
                (box_w * 0.5, box_h * 0.45, box_w * 0.24, box_h * 0.26)
            } else {
                (box_w * 0.5, box_h * 0.5, box_w * 0.5, box_h * 0.5)
            };
            let steps = 48;
            let poly: Polygon = (0..steps)
                .map(|i| {
                    let a = (i as f32 / steps as f32) * std::f32::consts::TAU;
                    (cx + rx * a.cos(), cy + ry * a.sin())
                })
                .collect();
            vec![poly]
        }
        "diamond" => {
            let (cx, cy, rx, ry) = if is_avoid {
                (box_w * 0.5, box_h * 0.45, box_w * 0.25, box_h * 0.28)
            } else {
                (box_w * 0.5, box_h * 0.5, box_w * 0.5, box_h * 0.5)
            };
            vec![vec![(cx, cy - ry), (cx + rx, cy), (cx, cy + ry), (cx - rx, cy)]]
        }
        "arch" => {
            // Semicircular arch on top + straight sides down to bottom.
            let rx = box_w * 0.5;
            let ry = (box_h * 0.42).min(rx);
            let mut poly = Vec::new();
            poly.push((0.0, box_h));
            let steps = 28;
            for i in 0..=steps {
                let a = std::f32::consts::PI + (i as f32 / steps as f32) * std::f32::consts::PI;
                poly.push((rx + rx * a.cos(), ry + ry * a.sin()));
            }
            poly.push((box_w, box_h));
            vec![poly]
        }
        "triangle" => vec![vec![(box_w * 0.5, 0.0), (box_w, box_h), (0.0, box_h)]],
        "left" => {
            // Obstacle occupying the upper-left inset (classic drop-cap / image wrap-around).
            let ow = box_w * 0.36;
            let oh = box_h * 0.50;
            vec![vec![(0.0, 0.0), (ow, 0.0), (ow, oh), (0.0, oh)]]
        }
        "right" => {
            // Obstacle occupying the upper-right inset.
            let ow = box_w * 0.36;
            let oh = box_h * 0.50;
            vec![vec![(box_w - ow, 0.0), (box_w, 0.0), (box_w, oh), (box_w - ow, oh)]]
        }
        _ => parse_svg_path_polygons(s, box_w, box_h),
    }
}

/// Parses an SVG path string (`M...`) into normalized polygons fitted into `[0, box_w] x [0, box_h]`.
fn parse_svg_path_polygons(svg_d: &str, box_w: f32, box_h: f32) -> Vec<Polygon> {
    let mut polys: Vec<Polygon> = Vec::new();
    let mut cur: Polygon = Vec::new();
    let (mut cx, mut cy) = (0.0f32, 0.0f32);
    let (mut sx, mut sy) = (0.0f32, 0.0f32);

    for seg in PathParser::from(svg_d) {
        let Ok(seg) = seg else { break };
        match seg {
            PathSegment::MoveTo { abs, x, y } => {
                if cur.len() >= 3 {
                    polys.push(std::mem::take(&mut cur));
                } else {
                    cur.clear();
                }
                let (nx, ny) = if abs { (x as f32, y as f32) } else { (cx + x as f32, cy + y as f32) };
                cx = nx;
                cy = ny;
                sx = nx;
                sy = ny;
                cur.push((cx, cy));
            }
            PathSegment::LineTo { abs, x, y } => {
                let (nx, ny) = if abs { (x as f32, y as f32) } else { (cx + x as f32, cy + y as f32) };
                cx = nx;
                cy = ny;
                cur.push((cx, cy));
            }
            PathSegment::HorizontalLineTo { abs, x } => {
                cx = if abs { x as f32 } else { cx + x as f32 };
                cur.push((cx, cy));
            }
            PathSegment::VerticalLineTo { abs, y } => {
                cy = if abs { y as f32 } else { cy + y as f32 };
                cur.push((cx, cy));
            }
            PathSegment::CurveTo { abs, x1, y1, x2, y2, x, y } => {
                let (p1x, p1y) = if abs { (x1 as f32, y1 as f32) } else { (cx + x1 as f32, cy + y1 as f32) };
                let (p2x, p2y) = if abs { (x2 as f32, y2 as f32) } else { (cx + x2 as f32, cy + y2 as f32) };
                let (px, py) = if abs { (x as f32, y as f32) } else { (cx + x as f32, cy + y as f32) };
                for step in 1..=10 {
                    let t = step as f32 / 10.0;
                    let u = 1.0 - t;
                    let bx = u * u * u * cx + 3.0 * u * u * t * p1x + 3.0 * u * t * t * p2x + t * t * t * px;
                    let by = u * u * u * cy + 3.0 * u * u * t * p1y + 3.0 * u * t * t * p2y + t * t * t * py;
                    cur.push((bx, by));
                }
                cx = px;
                cy = py;
            }
            PathSegment::Quadratic { abs, x1, y1, x, y } => {
                let (p1x, p1y) = if abs { (x1 as f32, y1 as f32) } else { (cx + x1 as f32, cy + y1 as f32) };
                let (px, py) = if abs { (x as f32, y as f32) } else { (cx + x as f32, cy + y as f32) };
                for step in 1..=8 {
                    let t = step as f32 / 8.0;
                    let u = 1.0 - t;
                    let bx = u * u * cx + 2.0 * u * t * p1x + t * t * px;
                    let by = u * u * cy + 2.0 * u * t * p1y + t * t * py;
                    cur.push((bx, by));
                }
                cx = px;
                cy = py;
            }
            PathSegment::ClosePath { .. } => {
                cx = sx;
                cy = sy;
                if cur.len() >= 3 {
                    polys.push(std::mem::take(&mut cur));
                } else {
                    cur.clear();
                }
            }
            _ => {}
        }
    }
    if cur.len() >= 3 {
        polys.push(cur);
    }
    if polys.is_empty() {
        return polys;
    }

    // Normalize path bounds into [0, box_w] x [0, box_h] so Motolii's normalized SVG paths
    // (such as [-0.5..0.5] or [0..100]) fit the text box cleanly without magic coordinates.
    let (mut min_x, mut max_x, mut min_y, mut max_y) = (f32::INFINITY, f32::NEG_INFINITY, f32::INFINITY, f32::NEG_INFINITY);
    for poly in &polys {
        for &(x, y) in poly {
            if !x.is_finite() || !y.is_finite() {
                return Vec::new();
            }
            min_x = min_x.min(x);
            max_x = max_x.max(x);
            min_y = min_y.min(y);
            max_y = max_y.max(y);
        }
    }
    let pw = max_x - min_x;
    let ph = max_y - min_y;
    if !pw.is_finite() || !ph.is_finite() || pw <= 1e-4 || ph <= 1e-4 {
        return Vec::new();
    }
    for poly in &mut polys {
        for p in poly {
            p.0 = (p.0 - min_x) / pw * box_w;
            p.1 = (p.1 - min_y) / ph * box_h;
        }
    }
    polys
}

/// Computes horizontal interior intervals `[(x0, x1), ...]` of `polys` at scanline `y` (even-odd rule).
fn scanline_hits(polys: &[Polygon], y: f32) -> Vec<(f32, f32)> {
    let mut xs = Vec::new();
    for poly in polys {
        let n = poly.len();
        if n < 3 {
            continue;
        }
        for i in 0..n {
            let (x0, y0) = poly[i];
            let (x1, y1) = poly[(i + 1) % n];
            if (y0 <= y && y1 > y) || (y1 <= y && y0 > y) {
                let t = (y - y0) / (y1 - y0);
                xs.push(x0 + t * (x1 - x0));
            }
        }
    }
    xs.sort_by(|a, b| a.partial_cmp(b).unwrap_or(std::cmp::Ordering::Equal));
    let mut out = Vec::new();
    for pair in xs.chunks_exact(2) {
        if pair[1] > pair[0] + 1.0 {
            out.push((pair[0], pair[1]));
        }
    }
    out
}

fn intersect_intervals(a: &[(f32, f32)], b: &[(f32, f32)]) -> Vec<(f32, f32)> {
    let mut out = Vec::new();
    for &(a0, a1) in a {
        for &(b0, b1) in b {
            let s = a0.max(b0);
            let e = a1.min(b1);
            if e > s + 1.0 {
                out.push((s, e));
            }
        }
    }
    out
}

fn subtract_interval(base: Vec<(f32, f32)>, hole: (f32, f32)) -> Vec<(f32, f32)> {
    let mut out = Vec::new();
    for (a0, a1) in base {
        if hole.1 <= a0 || hole.0 >= a1 {
            out.push((a0, a1));
        } else {
            if hole.0 > a0 + 1.0 {
                out.push((a0, hole.0));
            }
            if hole.1 < a1 - 1.0 {
                out.push((hole.1, a1));
            }
        }
    }
    out
}

/// Computes available horizontal slots `[(x_start, x_end), ...]` for a line band `[y_top, y_bot]`
/// inside `box_polys` (or `[0, box_w]` when empty) minus `avoid_polys` expanded by `avoid_pad`.
pub fn band_intervals(
    y_top: f32,
    y_bot: f32,
    box_w: f32,
    box_polys: &[Polygon],
    avoid_polys: &[Polygon],
    avoid_pad: f32,
    min_slot_w: f32,
) -> Vec<(f32, f32)> {
    let y_mid = 0.5 * (y_top + y_bot);
    let y_hi = y_top + 0.18 * (y_bot - y_top);
    let y_lo = y_bot - 0.18 * (y_bot - y_top);

    let mut allowed = if box_polys.is_empty() {
        vec![(0.0, box_w)]
    } else {
        // Conservative intersection across upper/mid/lower band so glyph corners stay inside shape.
        let h_mid = scanline_hits(box_polys, y_mid);
        let h_hi = scanline_hits(box_polys, y_hi);
        let h_lo = scanline_hits(box_polys, y_lo);
        let inter = intersect_intervals(&intersect_intervals(&h_mid, &h_hi), &h_lo);
        if inter.is_empty() { h_mid } else { inter }
    };

    if !avoid_polys.is_empty() && !allowed.is_empty() {
        let pad = avoid_pad.max(0.0);
        for &ys in &[y_top - pad, y_hi, y_mid, y_lo, y_bot + pad] {
            for (hx0, hx1) in scanline_hits(avoid_polys, ys) {
                allowed = subtract_interval(allowed, (hx0 - pad, hx1 + pad));
            }
        }
    }

    allowed.retain(|&(a, b)| (b - a) >= min_slot_w);
    allowed
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn morph_rect_to_diamond_is_symmetric() {
        let polys = build_shape_polygons("morph|rect|diamond|0.5", 200.0, 200.0, false);
        assert_eq!(polys.len(), 1);
        let p = &polys[0];
        assert_eq!(p.len(), 48);
        // Top-center vertex must stay centered so the morph never twists.
        assert!((p[0].0 - 100.0).abs() < 1e-3, "top x was {}", p[0].0);
        assert!(p[0].1.abs() < 1e-3, "top y was {}", p[0].1);
        // Left/right scanline hits near top must be symmetric around box_w/2.
        let hits = scanline_hits(&polys, 40.0);
        assert_eq!(hits.len(), 1);
        let (x0, x1) = hits[0];
        assert!(((x0 + x1) * 0.5 - 100.0).abs() < 1.0, "asymmetric hits: {hits:?}");
        assert!(x0 > 10.0 && x1 < 190.0, "expected tapered width, got {hits:?}");
    }
}
