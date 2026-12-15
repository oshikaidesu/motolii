//! Vertical-rl typesetting via HarfRust and ICU4X line breaking.

use super::*;

/// True when `font` has a `vert` or `vrt2` substitution for `c` (so HarfRust handles it upright).
pub(super) fn has_vertical_glyph(
    face: &FontRef<'_>,
    shaper_data: &ShaperData,
    c: char,
    script: harfrust::Script,
) -> bool {
    let Some(gid) = face.charmap().map(c) else {
        return false;
    };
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
    shaped
        .glyph_infos()
        .first()
        .is_some_and(|g| g.glyph_id != gid.to_u32())
}

/// UAX #50 vertical orientation: Rotated (R) always rotates 90° CW; TransformedRotated (Tr) rotates
/// unless the font supplies an explicit `vert`/`vrt2` vertical glyph form.
pub(super) fn rotates_in_vertical(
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
pub(super) fn line_break_mask(words: &str, kinsoku: &str) -> Vec<bool> {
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
        if let Some(&ci) = char_at.get(byte_idx)
            && ci != usize::MAX
        {
            mask[ci] = true;
        }
    }
    mask
}

/// Vertical-rl Japanese typesetting using HarfRust (`Direction::TopToBottom` + OpenType
/// `vert`/`vrt2`/`vpal`/`vhal`) and Skrifa outlines/metrics, with kinsoku & hanging punctuation.
#[allow(clippy::too_many_arguments)]
pub(super) fn set_vertical(
    words: &str,
    styles: &str,
    fonts: &[Arc<Vec<u8>>],
    size: f32,
    line: f32,
    tracking: f32,
    slant: f32,
    wrap: f32,
    kinsoku: &str,
    hanging: bool,
    align: f32,
    features: &str,
    extras: TextExtras<'_>,
) -> Option<Text> {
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
    let break_ok = if wrap > 0.0 {
        line_break_mask(words, kinsoku)
    } else {
        Vec::new()
    };
    let tracking_em = tracking / 1000.0;
    let slant_tan = slant.to_radians().tan();

    // Parse FontRef & ShaperData once per font and reuse across fallback, shaping, and outline drawing.
    let faces: Vec<Option<FontRef<'_>>> = font_bytes
        .iter()
        .map(|b| FontRef::from_index(b, 0).ok())
        .collect();
    let shaper_datas: Vec<Option<ShaperData>> = faces
        .iter()
        .map(|f| f.as_ref().map(ShaperData::new))
        .collect();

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
                        if let Some(pct) = v
                            .strip_suffix('%')
                            .and_then(|s| s.trim().parse::<f32>().ok())
                            && pct.is_finite()
                            && pct > 0.0
                        {
                            decls.push(VerticalDecl::FontSizePct(pct.clamp(1.0, 2000.0)));
                        } else if let Some(px) = v
                            .strip_suffix("px")
                            .and_then(|s| s.trim().parse::<f32>().ok())
                            && px.is_finite()
                            && px > 0.0
                        {
                            decls.push(VerticalDecl::FontSizePx(px.clamp(1.0, 4096.0)));
                        }
                    }
                    "letter-spacing" => {
                        if let Some(em) = v
                            .strip_suffix("em")
                            .and_then(|s| s.trim().parse::<f32>().ok())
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
                        let on = !matches!(
                            v.trim().to_ascii_lowercase().as_str(),
                            "0" | "off" | "false" | "none"
                        );
                        decls.push(VerticalDecl::Tatechuyoko(on));
                    }
                    _ => {}
                }
            }
            if decls.is_empty() {
                None
            } else {
                Some(ParsedVerticalRange {
                    start: r.start,
                    end: r.end,
                    decls,
                })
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
            let has_in = |idx: usize| {
                faces[idx]
                    .as_ref()
                    .and_then(|f| f.charmap().map(ch))
                    .is_some()
            };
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
        let rot0 = rotates_in_vertical(
            &vo_map,
            face,
            shaper_data,
            cs0.font_idx,
            chars[run_start],
            script0,
            &mut rot_memo,
        );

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
                || cs
                    .variations
                    .iter()
                    .zip(&cs0.variations)
                    .any(|(a, b)| a.tag != b.tag || a.value.to_bits() != b.value.to_bits())
            {
                break;
            }
            let sc = harfrust_script_of(script_map.get(ch), doc_script);
            let rot = rotates_in_vertical(
                &vo_map,
                face,
                shaper_data,
                cs.font_idx,
                ch,
                sc,
                &mut rot_memo,
            );
            if sc != script0 || rot != rot0 {
                break;
            }
            run_end += 1;
        }

        let upem = face
            .metrics(Size::new(cs0.size), LocationRef::default())
            .units_per_em as f32;
        let scale = if upem > 0.0 { cs0.size / upem } else { 1.0 };
        let inst = ShaperInstance::from_variations(face, cs0.variations.iter().copied());
        let coords: Vec<F2Dot14> = inst
            .coords()
            .iter()
            .map(|c| F2Dot14::from_bits(c.to_bits()))
            .collect();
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
        let visual_h = gm
            .cap_height
            .unwrap_or_else(|| (gm.ascent + gm.descent).max(gm.ascent * 0.7));
        for (info, pos) in out_buf
            .glyph_infos()
            .iter()
            .zip(out_buf.glyph_positions().iter())
        {
            let idx = match byte_to_char.binary_search_by_key(&info.cluster, |&(b, _)| b) {
                Ok(pos_i) => byte_to_char[pos_i].1,
                Err(ins) => byte_to_char[ins.saturating_sub(1)].1,
            };
            let cs = &cstyles[idx];
            let first_in_cluster = shaped_chars[idx].is_empty();
            let (adv_y, xo, yo) = if rot0 {
                (
                    pos.x_advance as f32 * scale,
                    -0.5 * visual_h,
                    pos.y_offset as f32 * scale,
                )
            } else {
                let raw_adv = (-pos.y_advance as f32 * scale).max(0.0);
                // Combining marks in the same cluster legitimately have zero advance; only the base glyph falls back to em-size.
                let adv = if raw_adv > 1.0 || !first_in_cluster {
                    raw_adv
                } else {
                    cs.size
                };
                (
                    adv,
                    pos.x_offset as f32 * scale,
                    -pos.y_offset as f32 * scale,
                )
            };
            shaped_chars[idx].push(ShapedChar {
                font_idx: cs.font_idx,
                glyph_id: cs.glyph_id.unwrap_or(info.glyph_id),
                size: cs.size,
                advance_y: (adv_y
                    + if first_in_cluster {
                        cs.tracking_px
                    } else {
                        0.0
                    })
                .max(0.0),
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
            while end < n
                && end - i < 4
                && chars[end] != '\n'
                && chars[end] != '\r'
                && cstyles[end].tatechuyoko
            {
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
                if let Some(split_pos) = (1..col.len())
                    .rev()
                    .find(|&k| break_ok[col[k]] && !cstyles[col[k]].tatechuyoko)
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
    let tallest = columns
        .iter()
        .map(|c| col_height(c))
        .fold(0.0f32, f32::max)
        .max(size);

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
                while end < col_chars.len() && end - pos < 4 && cstyles[col_chars[end]].tatechuyoko
                {
                    end += 1;
                }
                let cell_size = cstyles[idx].size;
                let mut entries: Vec<(
                    usize,
                    usize,
                    GlyphId,
                    f32,
                    f32,
                    Vec<F2Dot14>,
                    Option<[f32; 4]>,
                )> = Vec::new();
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
                        let gm =
                            face.glyph_metrics(Size::new(sc.size), LocationRef::new(&sc.coords));
                        let aw = gm.advance_width(gid).unwrap_or(sc.size * 0.5);
                        total_w += aw;
                        entries.push((
                            ci,
                            sc.font_idx,
                            gid,
                            sc.size,
                            aw,
                            sc.coords.clone(),
                            sc.color,
                        ));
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
                    let Some(face) = faces[fi].as_ref() else {
                        continue;
                    };
                    let fm = face.metrics(Size::new(sc_size * compress), LocationRef::new(&coords));
                    let mut ink = (f32::INFINITY, f32::NEG_INFINITY);
                    let mut ink_y = (f32::INFINITY, f32::NEG_INFINITY);
                    let gy = y
                        + fm.ascent
                        + 0.5 * (cell_size - (fm.ascent + (-fm.descent).max(0.0))).max(0.0);
                    let pt_start = out.points.len();
                    let cl_start = out.color_layers.len();
                    let svg_start = out.svg_glyphs.len();
                    if let Some(o) = face.outline_glyphs().get(gid) {
                        let ds = DrawSettings::unhinted(
                            Size::new(sc_size * compress),
                            LocationRef::new(&coords),
                        );
                        draw_outline(
                            &mut out,
                            &o,
                            ds,
                            (gx, gy),
                            slant_tan,
                            false,
                            &mut ink,
                            &mut ink_y,
                        );
                    }
                    let moved = transforms.get(ci).is_some_and(|tf| !tf.is_identity());
                    if moved {
                        let piv = if ink.0 <= ink.1 && ink_y.0 <= ink_y.1 {
                            (0.5 * (ink.0 + ink.1), 0.5 * (ink_y.0 + ink_y.1))
                        } else {
                            (gx + 0.5 * aw * compress, cluster_y0 + 0.5 * cell_size)
                        };
                        let res = apply_glyph_transform(
                            &transforms[ci],
                            sc_size,
                            piv,
                            &mut out.points[pt_start..],
                            &mut out.color_layers[cl_start..],
                            &mut out.svg_glyphs[svg_start..],
                        );
                        ink = res.0;
                        ink_y = res.1;
                    }
                    let (a, b) = if ink.0 <= ink.1 { ink } else { (0.0, 0.0) };
                    let (ya, yb) = if ink_y.0 <= ink_y.1 {
                        ink_y
                    } else {
                        (0.0, 0.0)
                    };
                    out.letters[ci] = [gx, aw * compress, a, b, col_idx as f32];
                    out.letter_ys[ci] = [cluster_y0, cell_size, ya, yb];
                    if let Some(c) = color {
                        if moved && ink.0 <= ink.1 && ink_y.0 <= ink_y.1 {
                            out.colors.push([
                                a - 2.0,
                                ya - 2.0,
                                (b - a) + 4.0,
                                (yb - ya) + 4.0,
                                c[0],
                                c[1],
                                c[2],
                                c[3],
                            ]);
                        } else {
                            out.colors.push([
                                gx,
                                cluster_y0,
                                aw * compress,
                                cell_size,
                                c[0],
                                c[1],
                                c[2],
                                c[3],
                            ]);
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
            if glyphs.is_empty() {
                continue;
            }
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
                let Some(face) = faces[sc.font_idx].as_ref() else {
                    continue;
                };
                let outlines = face.outline_glyphs();
                let gm = face.metrics(Size::new(sc.size), LocationRef::new(&sc.coords));
                let glyph_metrics =
                    face.glyph_metrics(Size::new(sc.size), LocationRef::new(&sc.coords));
                let (gx, gy) = if sc.rotate_cw {
                    (cx + sc.x_offset, y + sc.y_offset)
                } else {
                    // Center horizontal advance around column axis `cx`, placing baseline at y + ascent.
                    let gw = glyph_metrics
                        .advance_width(sc.glyph_id.into())
                        .unwrap_or(sc.size);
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
                if !is_color && let Some(o) = outlines.get(gid) {
                    let ds =
                        DrawSettings::unhinted(Size::new(sc.size), LocationRef::new(&sc.coords));
                    let it = if sc.rotate_cw { 0.0 } else { slant_tan };
                    draw_outline(
                        &mut out,
                        &o,
                        ds,
                        (gx, gy),
                        it,
                        sc.rotate_cw,
                        &mut ink,
                        &mut ink_y,
                    );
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
                    &transforms[idx],
                    first_size,
                    piv,
                    &mut out.points[pt_start..],
                    &mut out.color_layers[cl_start..],
                    &mut out.svg_glyphs[svg_start..],
                );
                ink = res.0;
                ink_y = res.1;
            }
            let (a, b) = if ink.0 <= ink.1 { ink } else { (0.0, 0.0) };
            let (ya, yb) = if ink_y.0 <= ink_y.1 {
                ink_y
            } else {
                (0.0, 0.0)
            };
            out.letters[idx] = [cx - 0.5 * first_size, first_size, a, b, col_idx as f32];
            out.letter_ys[idx] = [cluster_y0, cluster_adv, ya, yb];
            if let Some(c) = first_color {
                if moved && ink.0 <= ink.1 && ink_y.0 <= ink_y.1 {
                    out.colors.push([
                        a - 2.0,
                        ya - 2.0,
                        (b - a) + 4.0,
                        (yb - ya) + 4.0,
                        c[0],
                        c[1],
                        c[2],
                        c[3],
                    ]);
                } else {
                    let (rx, ry, rw, rh) =
                        (cx - 0.5 * first_size, cluster_y0, first_size, cluster_adv);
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
        out.lines
            .push([col_top, 0.0, (y - col_top).max(0.0), cx - 0.5 * size, size]);
    }
    Some(out)
}
