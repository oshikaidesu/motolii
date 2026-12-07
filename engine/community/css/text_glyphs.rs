//! Glyph introspection, alternate-glyph enumeration, unencoded glyph palette,
//! and OpenType COLR/CPAL + SVG color-glyph extraction via `skrifa` and `harfrust`.

use std::collections::{BTreeSet, HashMap};
use std::fmt::Write as _;

use harfrust::{Direction, Feature, ShapeOptions, ShaperData, Tag as HbTag, UnicodeBuffer};
use skrifa::color::{Brush, ColorGlyphFormat, ColorPainter, CompositeMode, Extend, Transform};
use skrifa::instance::{LocationRef, Size};
use skrifa::outline::{DrawSettings, OutlinePen};
use skrifa::raw::TableProvider;
use skrifa::raw::types::{BoundingBox, F2Dot14, GlyphId};
use skrifa::{FontRef, MetadataProvider};

/// One painted vector layer extracted from a COLRv0/v1 color glyph.
pub struct ColorLayer {
    pub verbs: Vec<u8>,
    pub points: Vec<f32>,
    /// Solid fill RGBA (or first gradient stop fallback) in sRGB 0..1.
    pub rgba: [f32; 4],
    /// Paint kind: 0 = solid, 1 = linear gradient, 2 = radial gradient.
    pub paint_kind: u8,
    /// Gradient geometry in screen coordinates:
    /// - linear: `[p0.x, p0.y, p1.x, p1.y, 0, 0]`
    /// - radial: `[c0.x, c0.y, r0, c1.x, c1.y, r1]`
    pub grad_coords: [f32; 6],
    /// Extend mode: 0 = pad, 1 = repeat, 2 = reflect.
    pub extend: u8,
    /// Gradient color stops: `[offset, r, g, b, a]`.
    pub stops: Vec<[f32; 5]>,
}

/// One OpenType `SVG ` table glyph positioned on the canvas.
pub struct SvgGlyph {
    pub svg_xml: Vec<u8>,
    pub x: f32,
    pub y: f32,
    pub size: f32,
    pub upem: f32,
}

/// Returns `(palette_count, color_kind)` for `motolii_font_meta`.
pub fn font_color_meta(face: &FontRef<'_>) -> (usize, &'static str) {
    let palettes = face.cpal().map(|c| c.num_palettes() as usize).unwrap_or(0);
    if face.colr().is_ok() && palettes > 0 {
        return (palettes, "colr");
    }
    if face.svg().is_ok() {
        return (palettes, "svg");
    }
    (0, "")
}

/// Formats a glyph's outline as an SVG path string normalized to a `[0, 1000]` viewBox (y-down, baseline at y=800).
pub fn glyph_to_svg_path(face: &FontRef<'_>, gid: GlyphId) -> String {
    let outlines = face.outline_glyphs();
    let Some(outline) = outlines.get(gid) else {
        return String::new();
    };
    let size = 1000.0f32;
    let gm = face.glyph_metrics(Size::new(size), LocationRef::default());
    let adv = gm.advance_width(gid).unwrap_or(1000.0).max(1.0);
    let m = face.metrics(Size::new(size), LocationRef::default());
    let asc = if m.ascent > 0.0 { m.ascent } else { 800.0 };
    let desc = if m.descent < 0.0 { -m.descent } else { m.descent.max(200.0) };
    let total_h = (asc + desc).max(1000.0);
    let scale = 900.0 / total_h.max(adv);
    let tx = (1000.0 - adv * scale) * 0.5;
    let ty = (1000.0 - total_h * scale) * 0.5 + asc * scale;

    struct SvgPen {
        out: String,
        scale: f32,
        tx: f32,
        ty: f32,
    }
    impl SvgPen {
        fn map(&self, x: f32, y: f32) -> (f32, f32) {
            (self.tx + x * self.scale, self.ty - y * self.scale)
        }
    }
    impl OutlinePen for SvgPen {
        fn move_to(&mut self, x: f32, y: f32) {
            let (px, py) = self.map(x, y);
            let _ = write!(self.out, "M{px:.1} {py:.1}");
        }
        fn line_to(&mut self, x: f32, y: f32) {
            let (px, py) = self.map(x, y);
            let _ = write!(self.out, "L{px:.1} {py:.1}");
        }
        fn quad_to(&mut self, cx: f32, cy: f32, x: f32, y: f32) {
            let (q0, q1) = self.map(cx, cy);
            let (px, py) = self.map(x, y);
            let _ = write!(self.out, "Q{q0:.1} {q1:.1} {px:.1} {py:.1}");
        }
        fn curve_to(&mut self, cx0: f32, cy0: f32, cx1: f32, cy1: f32, x: f32, y: f32) {
            let (a0, a1) = self.map(cx0, cy0);
            let (b0, b1) = self.map(cx1, cy1);
            let (px, py) = self.map(x, y);
            let _ = write!(self.out, "C{a0:.1} {a1:.1} {b0:.1} {b1:.1} {px:.1} {py:.1}");
        }
        fn close(&mut self) {
            self.out.push('Z');
        }
    }

    let mut pen = SvgPen { out: String::new(), scale, tx, ty };
    let _ = outline.draw(DrawSettings::unhinted(Size::new(size), LocationRef::default()), &mut pen);
    pen.out
}

/// Enumerates alternate glyphs available in `bytes` for `sample` via OpenType GSUB features.
/// Output format (one line per candidate): `<tag>\t<index>\t<gid>\t<svg_path>`.
pub fn font_alternates(bytes: &[u8], sample: &str) -> String {
    let trimmed = sample.trim_matches(['\r', '\n']);
    if trimmed.is_empty() || trimmed.chars().count() > 8 {
        return String::new();
    }
    let Ok(face) = FontRef::from_index(bytes, 0) else {
        return String::new();
    };
    let shaper_data = ShaperData::new(&face);
    let shaper = shaper_data.shaper(&face).build();

    let shape_with = |feats: &[Feature]| -> Vec<u32> {
        let mut buf = UnicodeBuffer::new();
        buf.push_str(trimmed);
        buf.set_direction(Direction::LeftToRight);
        buf.guess_segment_properties();
        let out = shaper.shape(buf, ShapeOptions::new().features(feats));
        out.glyph_infos().iter().map(|g| g.glyph_id).collect()
    };

    let base_gids = shape_with(&[]);
    if base_gids.is_empty() {
        return String::new();
    }

    // Collect all GSUB feature tags declared by this font.
    let mut gsub_tags = BTreeSet::<[u8; 4]>::new();
    if let Ok(gsub) = face.gsub()
        && let Ok(list) = gsub.feature_list()
    {
        for rec in list.feature_records() {
            gsub_tags.insert(rec.feature_tag().into_bytes());
        }
    }
    if gsub_tags.is_empty() {
        return String::new();
    }

    // Priority order for user-meaningful alternate & ligature tags.
    const PRIORITY: &[[u8; 4]] = &[
        *b"aalt", *b"salt", *b"dlig", *b"hlig", *b"calt", *b"liga", *b"swsh", *b"jp04", *b"jp90", *b"jp83", *b"jp78",
        *b"trad", *b"nlck", *b"smcp", *b"c2sc", *b"pcap", *b"titl", *b"zero", *b"tnum", *b"pnum", *b"onum", *b"lnum",
        *b"fwid", *b"hwid", *b"pwid", *b"sups", *b"subs", *b"ordn", *b"frac", *b"hist", *b"ruby", *b"hkna", *b"pkna",
    ];
    const SKIP: &[[u8; 4]] = &[
        *b"vert", *b"vrt2", *b"vrtr", *b"locl", *b"ccmp", *b"rvrn", *b"palt", *b"halt", *b"vpal", *b"vhal", *b"kern",
        *b"vkrn", *b"mark", *b"mkmk",
    ];

    let mut ordered_tags: Vec<[u8; 4]> = Vec::new();
    for t in PRIORITY {
        if gsub_tags.contains(t) {
            ordered_tags.push(*t);
        }
    }
    for t in &gsub_tags {
        if !ordered_tags.contains(t) && !SKIP.contains(t) {
            ordered_tags.push(*t);
        }
    }

    let mut seen_gids: BTreeSet<Vec<u32>> = BTreeSet::new();
    seen_gids.insert(base_gids.clone());

    let mut lines: Vec<String> = Vec::new();
    // Always emit the default glyph(s) as line 0 (`default\t0\t<gid>\t<svg_path>`) when alternates exist.
    let mut candidates: Vec<(String, u32, u32, String)> = Vec::new();

    for tag_bytes in ordered_tags {
        let Ok(tag_str) = std::str::from_utf8(&tag_bytes) else {
            continue;
        };
        let is_multi = tag_bytes == *b"aalt"
            || tag_bytes == *b"salt"
            || (tag_bytes[0] == b'c' && tag_bytes[1] == b'v')
            || tag_bytes == *b"swsh";
        let max_idx: u32 = if is_multi { 12 } else { 1 };
        for idx in 1..=max_idx {
            let feats = [Feature::new(HbTag::new(&tag_bytes), idx, ..)];
            let gids = shape_with(&feats);
            if gids.is_empty() || gids == base_gids {
                if idx > 1 {
                    break;
                }
                continue;
            }
            if !seen_gids.insert(gids.clone()) {
                continue;
            }
            let primary_gid = gids[0];
            let svg = glyph_to_svg_path(&face, GlyphId::new(primary_gid));
            if svg.is_empty() {
                continue;
            }
            candidates.push((tag_str.to_string(), idx, primary_gid, svg));
            if candidates.len() >= 24 {
                break;
            }
        }
        if candidates.len() >= 24 {
            break;
        }
    }

    if candidates.is_empty() {
        return String::new();
    }
    let default_gid = base_gids[0];
    let default_svg = glyph_to_svg_path(&face, GlyphId::new(default_gid));
    lines.push(format!("default\t0\t{default_gid}\t{default_svg}"));
    for (tag, idx, gid, svg) in candidates {
        lines.push(format!("{tag}\t{idx}\t{gid}\t{svg}"));
    }
    lines.join("\n")
}

/// Enumerates glyphs in `bytes` (either all glyphs or strictly Unicode-unencoded glyphs)
/// with pagination (`offset`, `limit`), returning:
/// line 0: `total\t<total_matching>\tunencoded\t<total_unencoded>`
/// lines 1..: `<gid>\t<codepoint_hex_or_empty>\t<svg_path>`.
pub fn font_glyphs(bytes: &[u8], offset: u32, limit: u32, unencoded_only: bool) -> String {
    let Ok(face) = FontRef::from_index(bytes, 0) else {
        return String::new();
    };
    let num_glyphs = face.maxp().map(|m| m.num_glyphs() as u32).unwrap_or(0);
    if num_glyphs == 0 {
        return String::new();
    }

    // Build reverse cmap: glyph_id -> lowest Unicode codepoint.
    let mut gid_to_cp: HashMap<u32, u32> = HashMap::new();
    for (cp, gid) in face.charmap().mappings() {
        let g = gid.to_u32();
        gid_to_cp.entry(g).and_modify(|e| *e = (*e).min(cp)).or_insert(cp);
    }

    let outlines = face.outline_glyphs();
    let mut matching: Vec<(u32, Option<u32>)> = Vec::new();
    let mut unencoded_total = 0u32;
    // Skip GID 0 (.notdef).
    for g in 1..num_glyphs {
        let cp = gid_to_cp.get(&g).copied();
        let has_outline = outlines.get(GlyphId::new(g)).is_some();
        if !has_outline {
            continue;
        }
        if cp.is_none() {
            unencoded_total += 1;
        }
        if !unencoded_only || cp.is_none() {
            matching.push((g, cp));
        }
    }

    let total = matching.len();
    let start = (offset as usize).min(total);
    let take = (limit as usize).clamp(1, 256);
    let end = (start + take).min(total);

    let mut out = format!("total\t{total}\tunencoded\t{unencoded_total}");
    for &(g, cp) in &matching[start..end] {
        let svg = glyph_to_svg_path(&face, GlyphId::new(g));
        if svg.is_empty() {
            continue;
        }
        match cp {
            Some(c) => {
                let _ = write!(out, "\n{g}\t{c:04X}\t{svg}");
            }
            None => {
                let _ = write!(out, "\n{g}\t\t{svg}");
            }
        }
    }
    out
}

/// Extracts color layers from a COLRv0/v1 glyph (or an OpenType `SVG ` glyph) into `out_layers` / `out_svgs`.
/// Returns `true` when the glyph is a color glyph (so caller skips monochrome outline extraction).
#[allow(clippy::too_many_arguments)]
pub fn extract_color_glyph(
    face: &FontRef<'_>,
    gid: GlyphId,
    size: f32,
    coords: &[F2Dot14],
    at: (f32, f32),
    italic: f32,
    rotate_cw: bool,
    palette_idx: u16,
    fg_rgba: [f32; 4],
    out_layers: &mut Vec<ColorLayer>,
    out_svgs: &mut Vec<SvgGlyph>,
    ink_x: &mut (f32, f32),
    ink_y: &mut (f32, f32),
) -> bool {
    // 1. OpenType COLRv1 / COLRv0 via skrifa::color::ColorPainter.
    let colr_glyph = face
        .color_glyphs()
        .get_with_format(gid, ColorGlyphFormat::ColrV1)
        .or_else(|| face.color_glyphs().get_with_format(gid, ColorGlyphFormat::ColrV0));

    if let Some(cg) = colr_glyph {
        let upem = face.metrics(Size::new(size), LocationRef::new(coords)).units_per_em as f32;
        let scale = if upem > 0.0 { size / upem } else { 1.0 };
        let palette = load_palette(face, palette_idx);

        struct Collector<'a> {
            face: &'a FontRef<'a>,
            coords: &'a [F2Dot14],
            palette: Vec<[f32; 4]>,
            fg: [f32; 4],
            scale: f32,
            at: (f32, f32),
            italic: f32,
            rotate_cw: bool,
            transforms: Vec<Transform>,
            clip_glyphs: Vec<Option<(GlyphId, Transform)>>,
            out: &'a mut Vec<ColorLayer>,
            ink_x: &'a mut (f32, f32),
            ink_y: &'a mut (f32, f32),
        }

        impl Collector<'_> {
            fn current_transform(&self) -> Transform {
                let mut acc = Transform::default();
                for t in &self.transforms {
                    acc = concat_transform(acc, *t);
                }
                acc
            }

            fn map_font_unit(&self, x: f32, y: f32, t: Transform) -> (f32, f32) {
                let tx = t.xx * x + t.xy * y + t.dx;
                let ty = t.yx * x + t.yy * y + t.dy;
                let sx = tx * self.scale;
                let sy = ty * self.scale;
                if self.rotate_cw {
                    (self.at.0 + sy, self.at.1 + sx)
                } else {
                    (self.at.0 + sx + self.italic * sy, self.at.1 - sy)
                }
            }

            fn palette_rgba(&self, palette_index: u16, alpha: f32) -> [f32; 4] {
                let base = if palette_index == 0xFFFF {
                    self.fg
                } else {
                    self.palette.get(palette_index as usize).copied().unwrap_or(self.fg)
                };
                [base[0], base[1], base[2], (base[3] * alpha).clamp(0.0, 1.0)]
            }

            fn emit_glyph_fill(
                &mut self,
                glyph_id: GlyphId,
                glyph_transform: Transform,
                brush_transform: Transform,
                brush: Brush<'_>,
            ) {
                let outlines = self.face.outline_glyphs();
                let Some(outline) = outlines.get(glyph_id) else {
                    return;
                };
                let t = glyph_transform;
                let bt = brush_transform;
                let mut verbs = Vec::new();
                let mut points = Vec::new();
                struct LayerPen<'a> {
                    verbs: &'a mut Vec<u8>,
                    points: &'a mut Vec<f32>,
                    t: Transform,
                    scale: f32,
                    at: (f32, f32),
                    italic: f32,
                    rotate_cw: bool,
                    ink_x: &'a mut (f32, f32),
                    ink_y: &'a mut (f32, f32),
                }
                impl LayerPen<'_> {
                    fn map(&self, x: f32, y: f32) -> (f32, f32) {
                        let tx = self.t.xx * x + self.t.xy * y + self.t.dx;
                        let ty = self.t.yx * x + self.t.yy * y + self.t.dy;
                        let sx = tx * self.scale;
                        let sy = ty * self.scale;
                        if self.rotate_cw {
                            (self.at.0 + sy, self.at.1 + sx)
                        } else {
                            (self.at.0 + sx + self.italic * sy, self.at.1 - sy)
                        }
                    }
                    fn put(&mut self, x: f32, y: f32) {
                        let (px, py) = self.map(x, y);
                        self.ink_x.0 = self.ink_x.0.min(px);
                        self.ink_x.1 = self.ink_x.1.max(px);
                        self.ink_y.0 = self.ink_y.0.min(py);
                        self.ink_y.1 = self.ink_y.1.max(py);
                        self.points.extend([px, py]);
                    }
                }
                impl OutlinePen for LayerPen<'_> {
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

                let mut pen = LayerPen {
                    verbs: &mut verbs,
                    points: &mut points,
                    t,
                    scale: self.scale,
                    at: self.at,
                    italic: self.italic,
                    rotate_cw: self.rotate_cw,
                    ink_x: self.ink_x,
                    ink_y: self.ink_y,
                };
                // Draw in unscaled font units so COLRv1 transforms apply accurately.
                let _ = outline.draw(DrawSettings::unhinted(Size::unscaled(), LocationRef::new(self.coords)), &mut pen);
                if verbs.is_empty() {
                    return;
                }

                let map_extend = |e: Extend| match e {
                    Extend::Repeat => 1u8,
                    Extend::Reflect => 2u8,
                    _ => 0u8,
                };

                let layer = match brush {
                    Brush::Solid { palette_index, alpha } => ColorLayer {
                        verbs,
                        points,
                        rgba: self.palette_rgba(palette_index, alpha),
                        paint_kind: 0,
                        grad_coords: [0.0; 6],
                        extend: 0,
                        stops: Vec::new(),
                    },
                    Brush::LinearGradient { p0, p1, color_stops, extend } => {
                        let (x0, y0) = self.map_font_unit(p0.x, p0.y, bt);
                        let (x1, y1) = self.map_font_unit(p1.x, p1.y, bt);
                        let stops: Vec<[f32; 5]> = color_stops
                            .iter()
                            .map(|s| {
                                let c = self.palette_rgba(s.palette_index, s.alpha);
                                [s.offset, c[0], c[1], c[2], c[3]]
                            })
                            .collect();
                        let fallback = stops.first().map(|s| [s[1], s[2], s[3], s[4]]).unwrap_or(self.fg);
                        ColorLayer {
                            verbs,
                            points,
                            rgba: fallback,
                            paint_kind: if stops.len() >= 2 { 1 } else { 0 },
                            grad_coords: [x0, y0, x1, y1, 0.0, 0.0],
                            extend: map_extend(extend),
                            stops,
                        }
                    }
                    Brush::RadialGradient { c0, r0, c1, r1, color_stops, extend } => {
                        let (x0, y0) = self.map_font_unit(c0.x, c0.y, bt);
                        let (x1, y1) = self.map_font_unit(c1.x, c1.y, bt);
                        let det_scale = (bt.xx * bt.yy - bt.xy * bt.yx).abs().sqrt().max(1e-4) * self.scale;
                        let stops: Vec<[f32; 5]> = color_stops
                            .iter()
                            .map(|s| {
                                let c = self.palette_rgba(s.palette_index, s.alpha);
                                [s.offset, c[0], c[1], c[2], c[3]]
                            })
                            .collect();
                        let fallback = stops.first().map(|s| [s[1], s[2], s[3], s[4]]).unwrap_or(self.fg);
                        ColorLayer {
                            verbs,
                            points,
                            rgba: fallback,
                            paint_kind: if stops.len() >= 2 { 2 } else { 0 },
                            grad_coords: [x0, y0, (r0 * det_scale).max(0.0), x1, y1, (r1 * det_scale).max(0.0)],
                            extend: map_extend(extend),
                            stops,
                        }
                    }
                    Brush::SweepGradient { color_stops, .. } => {
                        let first = color_stops
                            .first()
                            .map(|s| self.palette_rgba(s.palette_index, s.alpha))
                            .unwrap_or(self.fg);
                        ColorLayer {
                            verbs,
                            points,
                            rgba: first,
                            paint_kind: 0,
                            grad_coords: [0.0; 6],
                            extend: 0,
                            stops: Vec::new(),
                        }
                    }
                };
                self.out.push(layer);
            }
        }

        impl ColorPainter for Collector<'_> {
            fn push_transform(&mut self, transform: Transform) {
                self.transforms.push(transform);
            }
            fn pop_transform(&mut self) {
                self.transforms.pop();
            }
            fn push_clip_glyph(&mut self, glyph_id: GlyphId) {
                let t = self.current_transform();
                self.clip_glyphs.push(Some((glyph_id, t)));
            }
            fn push_clip_box(&mut self, _clip_box: BoundingBox<f32>) {
                self.clip_glyphs.push(None);
            }
            fn pop_clip(&mut self) {
                self.clip_glyphs.pop();
            }
            fn fill(&mut self, brush: Brush<'_>) {
                if let Some(Some((gid, gt))) = self.clip_glyphs.iter().rev().find(|c| c.is_some()).copied() {
                    let bt = self.current_transform();
                    self.emit_glyph_fill(gid, gt, bt, brush);
                }
            }
            fn fill_glyph(&mut self, glyph_id: GlyphId, brush_transform: Option<Transform>, brush: Brush<'_>) {
                let gt = self.current_transform();
                let bt = match brush_transform {
                    Some(b) => concat_transform(gt, b),
                    None => gt,
                };
                self.emit_glyph_fill(glyph_id, gt, bt, brush);
            }
            fn push_layer(&mut self, _composite_mode: CompositeMode) {}
            fn pop_layer(&mut self) {}
        }

        let before = out_layers.len();
        let mut collector = Collector {
            face,
            coords,
            palette,
            fg: fg_rgba,
            scale,
            at,
            italic,
            rotate_cw,
            transforms: Vec::new(),
            clip_glyphs: Vec::new(),
            out: out_layers,
            ink_x,
            ink_y,
        };
        if cg.paint(LocationRef::new(coords), &mut collector).is_ok() && collector.out.len() > before {
            return true;
        }
    }

    // 2. OpenType `SVG ` table glyph extraction (rendered natively by Skia SkSVGDOM).
    // Skip multi-glyph shared SVG documents (with >1 `#glyph` IDs) so they cleanly fall back to outlines.
    if let Ok(svg_tbl) = face.svg()
        && let Ok(Some(raw)) = svg_tbl.glyph_data(gid)
        && !raw.is_empty()
        && !(raw.len() >= 2 && raw[0] == 0x1F && raw[1] == 0x8B)
    {
        let multi_glyph_doc = std::str::from_utf8(raw)
            .map(|s| s.matches("id=\"glyph").count() + s.matches("id='glyph").count() > 1)
            .unwrap_or(false);
        if !multi_glyph_doc {
            let upem = face.metrics(Size::new(size), LocationRef::new(coords)).units_per_em as f32;
            let gm = face.glyph_metrics(Size::new(size), LocationRef::new(coords));
            let adv = gm.advance_width(gid).unwrap_or(size);
            ink_x.0 = ink_x.0.min(at.0);
            ink_x.1 = ink_x.1.max(at.0 + adv);
            ink_y.0 = ink_y.0.min(at.1 - size * 0.85);
            ink_y.1 = ink_y.1.max(at.1 + size * 0.15);
            out_svgs.push(SvgGlyph {
                svg_xml: raw.to_vec(),
                x: at.0,
                y: at.1,
                size,
                upem: if upem > 0.0 { upem } else { 1000.0 },
            });
            return true;
        }
    }

    false
}

fn concat_transform(a: Transform, b: Transform) -> Transform {
    Transform {
        xx: a.xx * b.xx + a.xy * b.yx,
        yx: a.yx * b.xx + a.yy * b.yx,
        xy: a.xx * b.xy + a.xy * b.yy,
        yy: a.yx * b.xy + a.yy * b.yy,
        dx: a.xx * b.dx + a.xy * b.dy + a.dx,
        dy: a.yx * b.dx + a.yy * b.dy + a.dy,
    }
}

fn load_palette(face: &FontRef<'_>, palette_idx: u16) -> Vec<[f32; 4]> {
    let Ok(cpal) = face.cpal() else {
        return Vec::new();
    };
    let num_palettes = cpal.num_palettes();
    let num_entries = cpal.num_palette_entries() as usize;
    if num_palettes == 0 || num_entries == 0 {
        return Vec::new();
    }
    let idx = (palette_idx as usize).min(num_palettes as usize - 1);
    let first = cpal
        .color_record_indices()
        .get(idx)
        .map(|v| v.get() as usize)
        .unwrap_or(0);
    let Ok(records) = cpal.color_records_array().transpose() else {
        return Vec::new();
    };
    let Some(records) = records else {
        return Vec::new();
    };
    let start = first.min(records.len());
    let end = start.saturating_add(num_entries).min(records.len());
    records[start..end]
        .iter()
        .map(|r| {
            [
                r.red as f32 / 255.0,
                r.green as f32 / 255.0,
                r.blue as f32 / 255.0,
                r.alpha as f32 / 255.0,
            ]
        })
        .collect()
}
