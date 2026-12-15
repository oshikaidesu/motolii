//! Per-character/per-range CSS Transforms Level 2 (`translate`, `rotate`, `scale`, `skew`)
//! applied non-destructively after shaping and glyph outline emission.

use crate::text::RangeStyle;
use crate::text_glyphs::{ColorLayer, SvgGlyph};

#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) struct GlyphTransform {
    pub tx: f32,
    pub ty: f32,
    pub tx_px: f32,
    pub ty_px: f32,
    pub base_tx: f32,
    pub base_tx_px: f32,
    pub rot_deg: f32,
    pub sx: f32,
    pub sy: f32,
    pub skx_deg: f32,
    pub sky_deg: f32,
}

impl Default for GlyphTransform {
    fn default() -> Self {
        Self {
            tx: 0.0, ty: 0.0, tx_px: 0.0, ty_px: 0.0,
            base_tx: 0.0, base_tx_px: 0.0,
            rot_deg: 0.0, sx: 1.0, sy: 1.0, skx_deg: 0.0, sky_deg: 0.0,
        }
    }
}

impl GlyphTransform {
    pub fn is_identity(&self) -> bool {
        self.tx.abs() < 1e-6
            && self.ty.abs() < 1e-6
            && self.tx_px.abs() < 1e-6
            && self.ty_px.abs() < 1e-6
            && self.base_tx.abs() < 1e-6
            && self.base_tx_px.abs() < 1e-6
            && self.rot_deg.abs() < 1e-5
            && (self.sx - 1.0).abs() < 1e-5
            && (self.sy - 1.0).abs() < 1e-5
            && self.skx_deg.abs() < 1e-5
            && self.sky_deg.abs() < 1e-5
    }
}

pub(crate) fn is_non_blitz_decl(k: &str) -> bool {
    matches!(k, "glyph-id" | "ruby" | "emphasis" | "tatechuyoko" | "translate" | "rotate" | "scale" | "skew")
}

fn parse_len(tok: &str) -> Option<(f32, bool)> {
    let t = tok.trim();
    if let Some(v) = t.strip_suffix("em").and_then(|s| s.trim().parse::<f32>().ok())
        && v.is_finite()
    {
        return Some((v.clamp(-20.0, 20.0), false));
    }
    if let Some(v) = t.strip_suffix("px").and_then(|s| s.trim().parse::<f32>().ok())
        && v.is_finite()
    {
        return Some((v.clamp(-4096.0, 4096.0), true));
    }
    if let Some(v) = t.strip_suffix('%').and_then(|s| s.trim().parse::<f32>().ok())
        && v.is_finite()
    {
        return Some(((v / 100.0).clamp(-20.0, 20.0), false));
    }
    if let Ok(v) = t.parse::<f32>()
        && v.is_finite()
    {
        return Some((v.clamp(-20.0, 20.0), false));
    }
    None
}

fn parse_angle(tok: &str) -> Option<f32> {
    let t = tok.trim();
    let deg = if let Some(v) = t.strip_suffix("deg").and_then(|s| s.trim().parse::<f32>().ok()) {
        v
    } else if let Some(v) = t.strip_suffix("rad").and_then(|s| s.trim().parse::<f32>().ok()) {
        v.to_degrees()
    } else if let Some(v) = t.strip_suffix("turn").and_then(|s| s.trim().parse::<f32>().ok()) {
        v * 360.0
    } else if let Ok(v) = t.parse::<f32>() {
        v
    } else {
        return None;
    };
    deg.is_finite().then_some(deg)
}

fn parse_scale(tok: &str) -> Option<f32> {
    let t = tok.trim();
    let raw = if let Some(v) = t.strip_suffix('%').and_then(|s| s.trim().parse::<f32>().ok()) {
        v / 100.0
    } else if let Ok(v) = t.parse::<f32>() {
        v
    } else {
        return None;
    };
    if !raw.is_finite() {
        return None;
    }
    let c = raw.clamp(-10.0, 10.0);
    Some(if c.abs() < 0.01 { if c < 0.0 { -0.01 } else { 0.01 } } else { c })
}

pub(crate) fn resolve_transforms(ranges: &[RangeStyle], n: usize, vertical: bool) -> Vec<GlyphTransform> {
    let mut out = vec![GlyphTransform::default(); n];
    for r in ranges {
        let end = r.end.min(n);
        if r.start >= end {
            continue;
        }
        for (k, v) in &r.decls {
            let parts: Vec<&str> = v.split_whitespace().collect();
            match k.as_str() {
                "translate" => {
                    let Some((x, x_px)) = parts.first().and_then(|t| parse_len(t)) else { continue };
                    let (y, y_px) = parts.get(1).and_then(|t| parse_len(t)).unwrap_or((0.0, false));
                    for tf in &mut out[r.start..end] {
                        tf.tx_px = if x_px { x } else { 0.0 };
                        tf.tx = if x_px { 0.0 } else { x };
                        tf.ty_px = if y_px { y } else { 0.0 };
                        tf.ty = if y_px { 0.0 } else { y };
                    }
                }
                "rotate" => {
                    if let Some(deg) = parts.first().and_then(|t| parse_angle(t)) {
                        let d = deg.clamp(-3600.0, 3600.0);
                        for tf in &mut out[r.start..end] {
                            tf.rot_deg = d;
                        }
                    }
                }
                "scale" => {
                    if let Some(sx) = parts.first().and_then(|t| parse_scale(t)) {
                        let sy = parts.get(1).and_then(|t| parse_scale(t)).unwrap_or(sx);
                        for tf in &mut out[r.start..end] {
                            tf.sx = sx;
                            tf.sy = sy;
                        }
                    }
                }
                "skew" => {
                    if let Some(ax) = parts.first().and_then(|t| parse_angle(t)) {
                        let ay = parts.get(1).and_then(|t| parse_angle(t)).unwrap_or(0.0);
                        let (cx, cy) = (ax.clamp(-80.0, 80.0), ay.clamp(-80.0, 80.0));
                        for tf in &mut out[r.start..end] {
                            tf.skx_deg = cx;
                            tf.sky_deg = cy;
                        }
                    }
                }
                "baseline-shift" if vertical => {
                    if let Some((v_len, is_px)) = parts.first().and_then(|t| parse_len(t)) {
                        for tf in &mut out[r.start..end] {
                            tf.base_tx_px = if is_px { v_len } else { 0.0 };
                            tf.base_tx = if is_px { 0.0 } else { v_len };
                        }
                    }
                }
                _ => {}
            }
        }
    }
    out
}

pub(crate) fn apply_glyph_transform(
    tf: &GlyphTransform,
    font_size: f32,
    pivot: (f32, f32),
    points: &mut [f32],
    color_layers: &mut [ColorLayer],
    svg_glyphs: &mut [SvgGlyph],
) -> ((f32, f32), (f32, f32)) {
    let (px, py) = pivot;
    let dx = (tf.tx + tf.base_tx) * font_size + tf.tx_px + tf.base_tx_px;
    let dy = tf.ty * font_size + tf.ty_px;
    let rad = tf.rot_deg.to_radians();
    let (c, s) = (rad.cos(), rad.sin());
    let (kx, ky) = (tf.skx_deg.to_radians().tan(), tf.sky_deg.to_radians().tan());
    let m00 = (c - s * ky) * tf.sx;
    let m01 = (c * kx - s) * tf.sy;
    let m10 = (s + c * ky) * tf.sx;
    let m11 = (s * kx + c) * tf.sy;
    let (ox, oy) = (px + dx, py + dy);
    let xform = |x: f32, y: f32| -> (f32, f32) {
        let (ux, uy) = (x - px, y - py);
        (ox + m00 * ux + m01 * uy, oy + m10 * ux + m11 * uy)
    };
    let mut ink = (f32::INFINITY, f32::NEG_INFINITY);
    let mut ink_y = (f32::INFINITY, f32::NEG_INFINITY);
    let mut grow = |nx: f32, ny: f32| {
        ink = (ink.0.min(nx), ink.1.max(nx));
        ink_y = (ink_y.0.min(ny), ink_y.1.max(ny));
    };
    for pair in points.chunks_exact_mut(2) {
        let (nx, ny) = xform(pair[0], pair[1]);
        pair[0] = nx;
        pair[1] = ny;
        grow(nx, ny);
    }
    let scale_avg = 0.5 * (tf.sx.abs() + tf.sy.abs());
    for cl in color_layers {
        for pair in cl.points.chunks_exact_mut(2) {
            let (nx, ny) = xform(pair[0], pair[1]);
            pair[0] = nx;
            pair[1] = ny;
            grow(nx, ny);
        }
        if cl.paint_kind == 1 {
            let (a0, a1) = xform(cl.grad_coords[0], cl.grad_coords[1]);
            let (b0, b1) = xform(cl.grad_coords[2], cl.grad_coords[3]);
            cl.grad_coords[0..4].copy_from_slice(&[a0, a1, b0, b1]);
        } else if cl.paint_kind == 2 {
            let (a0, a1) = xform(cl.grad_coords[0], cl.grad_coords[1]);
            let (b0, b1) = xform(cl.grad_coords[3], cl.grad_coords[4]);
            cl.grad_coords[0] = a0;
            cl.grad_coords[1] = a1;
            cl.grad_coords[2] *= scale_avg;
            cl.grad_coords[3] = b0;
            cl.grad_coords[4] = b1;
            cl.grad_coords[5] *= scale_avg;
        }
    }
    for sg in svg_glyphs {
        let old_cx = sg.x + 0.5 * sg.size;
        let old_cy = sg.y - 0.375 * sg.size;
        let (ncx, ncy) = xform(old_cx, old_cy);
        sg.size *= scale_avg;
        sg.x = ncx - 0.5 * sg.size;
        sg.y = ncy + 0.375 * sg.size;
        if sg.size > 0.0 {
            grow(sg.x, sg.y - sg.size);
            grow(sg.x + sg.size, sg.y + 0.25 * sg.size);
        }
    }
    (ink, ink_y)
}

#[cfg(test)]
mod tests {
    use std::path::PathBuf;

    fn noto_jp() -> Vec<u8> {
        let p = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("../../third_party/noto_sans_jp/NotoSansJP-Regular.otf");
        std::fs::read(p).expect("NotoSansJP font missing")
    }

    #[test]
    fn glyph_transforms_move_rotate_scale_skew_and_preserve_neighbors() {
        let fonts = [noto_jp()];
        let run = |s: &str, sty: &str, vert: bool| {
            crate::text::set(
                s, sty, &fonts, 100.0, 1.2, 0.0, 0.0, 0.0, false, 0.0, vert,
                "normal", false, "",
            )
            .unwrap()
        };
        let base = run("ABC", "", false);
        let moved = run(
            "ABC",
            "1 1 translate: 0.5em -0.25em; rotate: 20deg; scale: 1.4 1.2; skew: 10deg; color: #ff0044",
            false,
        );
        assert!((moved.letters[0][2] - base.letters[0][2]).abs() < 1e-2);
        assert!((moved.letters[2][2] - base.letters[2][2]).abs() < 1e-2);
        let b_cx0 = 0.5 * (base.letters[1][2] + base.letters[1][3]);
        let b_cx1 = 0.5 * (moved.letters[1][2] + moved.letters[1][3]);
        let b_cy0 = 0.5 * (base.letter_ys[1][2] + base.letter_ys[1][3]);
        let b_cy1 = 0.5 * (moved.letter_ys[1][2] + moved.letter_ys[1][3]);
        assert!((b_cx1 - b_cx0 - 50.0).abs() < 5.0, "dx={}", b_cx1 - b_cx0);
        assert!((b_cy1 - b_cy0 + 25.0).abs() < 5.0, "dy={}", b_cy1 - b_cy0);
        assert!(
            (moved.letters[1][3] - moved.letters[1][2])
                > (base.letters[1][3] - base.letters[1][2]) * 1.15
        );
        assert!(moved.colors.iter().any(|c| {
            c[0] <= moved.letters[1][2] && c[0] + c[2] >= moved.letters[1][3]
        }));
        let vbase = run("AB", "", true);
        let vmoved = run(
            "AB",
            "0 1 translate: 0.3em 0.2em; baseline-shift: 0.1em; rotate: -15deg",
            true,
        );
        let vx0 = 0.5 * (vbase.letters[0][2] + vbase.letters[0][3]);
        let vx1 = 0.5 * (vmoved.letters[0][2] + vmoved.letters[0][3]);
        assert!((vx1 - vx0 - 40.0).abs() < 5.0, "vdx={}", vx1 - vx0);
    }
}
