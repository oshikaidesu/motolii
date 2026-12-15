//! Horizontal typesetting via Parley/Blitz, shape-inside breaking, and outline extraction.

use super::*;

/// Per-line horizontal placement slot produced by shape-inside / shape-outside breaking.
#[derive(Clone, Copy)]
pub(super) struct LineSlot {
    x_start: f32,
    slot_w: f32,
    y_top: f32,
}

/// Breaks `laid` line-by-line across horizontal intervals carved by `box_shape` and `avoid_shape`.
pub(super) fn break_layout_in_shape<B: parley::Brush>(
    laid: &mut Layout<B>,
    wrap: f32,
    size: f32,
    box_ref_size: f32,
    line_mult: f32,
    extras: TextExtras<'_>,
) -> Vec<LineSlot> {
    let ref_sz = box_ref_size.max(size).max(1.0);
    let box_w = if wrap > 0.0 {
        wrap
    } else {
        (ref_sz * 12.0).max(ref_sz * 2.0)
    };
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
            band_intervals(
                y,
                y + line_h,
                box_w,
                &box_polys,
                &avoid_polys,
                avoid_pad_px,
                min_slot,
            )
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
                slots.push(LineSlot {
                    x_start: x0,
                    slot_w: sw,
                    y_top: y,
                });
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
pub(super) fn prepare_hyphenated(
    words: &str,
    hyphens: bool,
    wrap: f32,
) -> (String, usize, Vec<usize>) {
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
pub(super) fn remap_styles_for_hyphens(
    orig_words: &str,
    shaped_words: &str,
    styles: &str,
) -> String {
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
pub(super) fn extract_layout_text<B: parley::Brush, F>(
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
            let slice = shaped_words
                .get(r.start..r.end)
                .unwrap_or("")
                .trim_end_matches(['\n', '\r']);
            let Some(last_ch) = slice.chars().last() else {
                return 0.0;
            };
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
                let PositionedLayoutItem::GlyphRun(g) = item else {
                    continue;
                };
                let run = g.run();
                let from = pre_read.entry(run.index()).or_insert(0);
                let clusters: Vec<_> = run
                    .visual_clusters()
                    .skip(*from)
                    .take_while(|c| c.style_index() == g.style_index())
                    .collect();
                *from += clusters.len();
                for cl in clusters {
                    let ch = shaped_words
                        .get(cl.text_range())
                        .and_then(|s| s.chars().next())
                        .unwrap_or(' ');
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
        let line_ends_soft_hyphen = line_slice
            .trim_end_matches(['\n', '\r'])
            .ends_with('\u{00AD}');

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
            let PositionedLayoutItem::GlyphRun(g) = item else {
                continue;
            };
            let run = g.run();
            let font = run.font();
            let Ok(face) = FontRef::from_index(font.data.data(), font.index) else {
                continue;
            };
            let coords: Vec<F2Dot14> = run
                .normalized_coords()
                .iter()
                .map(|c| F2Dot14::from_bits(c.to_bits()))
                .collect();
            let fm = run.font_metrics();
            (up, down) = (up.max(fm.ascent), down.max(fm.descent));
            let outlines = face.outline_glyphs();
            let settings =
                || DrawSettings::unhinted(Size::new(run.font_size()), LocationRef::new(&coords));
            let italic = run.synthesis().skew().map_or(0.0, |a| a.to_radians().tan());
            let run_baseline = g.baseline() + baseline_delta;
            let run_color = brush_color(&g.style().brush);
            let fg_rgba = run_color.unwrap_or([1.0, 1.0, 1.0, 1.0]);
            last_run_font = Some((
                font.clone(),
                coords.clone(),
                run.font_size(),
                italic,
                run_baseline,
            ));

            let mut x = g.offset();
            let start = x;
            let (mut run_min_x, mut run_max_x) = (f32::INFINITY, f32::NEG_INFINITY);
            let from = read.entry(run.index()).or_insert(0);
            let clusters: Vec<_> = run
                .visual_clusters()
                .skip(*from)
                .take_while(|c| c.style_index() == g.style_index())
                .collect();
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
                let orig_idx = byte_to_orig
                    .get(cluster.text_range().start)
                    .copied()
                    .unwrap_or(usize::MAX);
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
                        &face,
                        gid,
                        run.font_size(),
                        &coords,
                        (across(gx), run_baseline),
                        italic,
                        false,
                        extras.palette,
                        fg_rgba,
                        &mut out.color_layers,
                        &mut out.svg_glyphs,
                        &mut ink,
                        &mut ink_y,
                    );
                    if !is_color && let Some(o) = outlines.get(gid) {
                        draw_outline(
                            &mut out,
                            &o,
                            settings(),
                            (across(gx), run_baseline),
                            italic,
                            false,
                            &mut ink,
                            &mut ink_y,
                        );
                    }
                } else if !is_tab_or_shy {
                    for glyph in cluster.glyphs() {
                        let gid = GlyphId::new(glyph.id);
                        let at = (across(gx + glyph.x), run_baseline + glyph.y);
                        let is_color = extract_color_glyph(
                            &face,
                            gid,
                            run.font_size(),
                            &coords,
                            at,
                            italic,
                            false,
                            extras.palette,
                            fg_rgba,
                            &mut out.color_layers,
                            &mut out.svg_glyphs,
                            &mut ink,
                            &mut ink_y,
                        );
                        if !is_color && let Some(o) = outlines.get(gid) {
                            draw_outline(
                                &mut out,
                                &o,
                                settings(),
                                at,
                                italic,
                                false,
                                &mut ink,
                                &mut ink_y,
                            );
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
                            (
                                across(cx_base) + 0.5 * cluster.advance(),
                                line_baseline - 0.5 * fm.ascent,
                            )
                        };
                        let res = apply_glyph_transform(
                            tf,
                            run.font_size(),
                            piv,
                            &mut out.points[pt_start..],
                            &mut out.color_layers[cl_start..],
                            &mut out.svg_glyphs[svg_start..],
                        );
                        ink = res.0;
                        ink_y = res.1;
                        if let Some(c) = run_color
                            && ink.0 <= ink.1
                            && ink_y.0 <= ink_y.1
                        {
                            out.colors.push([
                                ink.0 - 2.0,
                                ink_y.0 - 2.0,
                                (ink.1 - ink.0) + 4.0,
                                (ink_y.1 - ink_y.0) + 4.0,
                                c[0],
                                c[1],
                                c[2],
                                c[3],
                            ]);
                        }
                    }
                    let (a, b) = if ink.0 <= ink.1 { ink } else { (0.0, 0.0) };
                    let (ya, yb) = if ink_y.0 <= ink_y.1 {
                        ink_y
                    } else {
                        (0.0, 0.0)
                    };
                    out.letters[orig_idx] = [across(cx_base), cluster.advance(), a, b, k as f32];
                    out.letter_ys[orig_idx] =
                        [line_baseline - fm.ascent, fm.ascent + fm.descent, ya, yb];
                }
                x += cluster.advance();
                run_min_x = run_min_x.min(cx_base);
                run_max_x = run_max_x.max(cx_base + cluster.advance());
                line_end_x = line_end_x.max(cx_base + cluster.advance());
            }
            if let Some(c) = run_color {
                let (top, bottom) = (
                    lm.block_min_coord + baseline_delta,
                    lm.block_max_coord + baseline_delta,
                );
                let (cs, ce) = if line_has_tabs && run_min_x <= run_max_x {
                    (run_min_x, run_max_x)
                } else {
                    (start, x)
                };
                out.colors.push([
                    across(cs),
                    top,
                    ce - cs,
                    bottom - top,
                    c[0],
                    c[1],
                    c[2],
                    c[3],
                ]);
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
                let Some(gid) = face.charmap().map(span.ch) else {
                    continue;
                };
                let Some(o) = outlines.get(gid) else { continue };
                let glyph_adv = gm
                    .advance_width(gid)
                    .unwrap_or(fsize * 0.35)
                    .max(fsize * 0.15);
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

        out.lines
            .push([line_baseline, up, down, across(0.0), final_vis_adv]);
    }
    out
}

/// Direct `parley::LayoutContext` horizontal layout for plain (`styles.is_empty()`) text,
/// skipping HTML serialization, DOM parsing, and Stylo cascade while matching Blitz's Parley settings.
#[allow(clippy::too_many_arguments)]
pub(super) fn set_horizontal_direct(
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
    let effective_wrap = if wrap > 0.0 {
        wrap
    } else if has_shapes {
        box_ref_size * 12.0
    } else {
        0.0
    };
    let (shaped_words, orig_count, byte_to_orig) =
        prepare_hyphenated(words, extras.hyphens, effective_wrap);
    let (lang, _) = resolve_locale(words, extras.locale);
    let rtl = starts_rtl(words);
    let family_list: Vec<parley::style::FontFamilyName<'static>> = families
        .iter()
        .map(|n| parley::style::FontFamilyName::Named(Cow::Owned(n.clone())))
        .collect();
    let font_features: Vec<parley::FontFeature> = parsed_feats
        .iter()
        .map(|&(tag, val)| parley::FontFeature {
            tag: parley::setting::Tag::from_bytes(tag),
            value: val as u16,
        })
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
        static LAYOUT_CTX: RefCell<LayoutContext<[u8; 4]>> =
            RefCell::new(LayoutContext::new());
    }
    LAYOUT_CTX.with(|cell| {
        let mut lcx = cell.borrow_mut();
        let mut builder = lcx.tree_builder(&mut ctx, 1.0, true, &parley_style);
        builder.set_base_direction(if rtl {
            BaseDirection::Rtl
        } else {
            BaseDirection::Ltr
        });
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
            AlignmentOptions {
                align_when_overflowing: false,
                last_line_alignment: None,
            },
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
pub(super) fn set_horizontal_blitz(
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
    let effective_wrap = if wrap > 0.0 {
        wrap
    } else if has_shapes {
        box_ref_size * 12.0
    } else {
        0.0
    };
    let (shaped_words, orig_count, byte_to_orig) =
        prepare_hyphenated(words, extras.hyphens, effective_wrap);
    let shaped_styles = remap_styles_for_hyphens(words, &shaped_words, styles);
    let quoted_families = families
        .iter()
        .map(|n| format!("'{n}'"))
        .collect::<Vec<_>>()
        .join(", ");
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
        let laid_mut = &mut doc
            .get_node_mut(div)?
            .element_data_mut()?
            .inline_layout_data
            .as_mut()?
            .layout;
        let s = break_layout_in_shape(laid_mut, effective_wrap, size, box_ref_size, line, extras);
        laid_mut.align(
            parley::layout::Alignment::Start,
            AlignmentOptions {
                align_when_overflowing: false,
                last_line_alignment: None,
            },
        );
        s
    } else {
        Vec::new()
    };
    let laid = &doc
        .get_node(div)?
        .element_data()?
        .inline_layout_data
        .as_ref()?
        .layout;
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
            let color = doc
                .get_node(brush.id)
                .and_then(|n| n.primary_styles().map(|s| s.clone_color()))?;
            let c = *color
                .to_color_space(style::color::ColorSpace::Srgb)
                .raw_components();
            if (c[0] - 1.0 / 255.0).abs() > 1e-3 || (c[3] - 0.0039).abs() > 1e-3 {
                Some([c[0], c[1], c[2], c[3]])
            } else {
                None
            }
        },
    ))
}
