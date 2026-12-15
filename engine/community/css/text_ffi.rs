//! C FFI exports and skrifa font metadata readers for text layers.

use super::*;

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
                    let clean: String = label
                        .chars()
                        .map(|c| {
                            if c == '\t' || c == '\n' || c == '\r' {
                                ' '
                            } else {
                                c
                            }
                        })
                        .collect();
                    let clean = clean.trim();
                    if !clean.is_empty() {
                        ui_names.insert(tag, clean.to_string());
                    }
                }
            }
        }
    };
    if let Ok(gsub) = face.gsub()
        && let Ok(list) = gsub.feature_list()
    {
        collect_list(list);
    }
    if let Ok(gpos) = face.gpos()
        && let Ok(list) = gpos.feature_list()
    {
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
    if p.is_null() {
        ""
    } else {
        unsafe { CStr::from_ptr(p) }.to_str().unwrap_or("")
    }
}

#[unsafe(no_mangle)]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn motolii_text_new(
    words: *const c_char,
    styles: *const c_char,
    fonts: *const c_char,
    size: f32,
    line: f32,
    tracking: f32,
    slant: f32,
    wrap: f32,
    break_mode: i32,
    align: f32,
    vertical: i32,
    kinsoku: *const c_char,
    hanging: i32,
    features: *const c_char,
) -> *mut Text {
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
pub unsafe extern "C" fn motolii_text_new_ex(
    words: *const c_char,
    styles: *const c_char,
    fonts: *const c_char,
    size: f32,
    line: f32,
    tracking: f32,
    slant: f32,
    wrap: f32,
    break_mode: i32,
    align: f32,
    vertical: i32,
    kinsoku: *const c_char,
    hanging: i32,
    features: *const c_char,
    extras_ptr: *const MotoliiTextExtras,
) -> *mut Text {
    if !(size.is_finite() && size > 0.0) {
        return std::ptr::null_mut();
    }
    let line = if line.is_finite() && line > 0.0 {
        line.clamp(0.1, 100.0)
    } else {
        1.2
    };
    let tracking = if tracking.is_finite() {
        tracking.clamp(-1000.0, 10000.0)
    } else {
        0.0
    };
    let slant = if slant.is_finite() {
        slant.clamp(-85.0, 85.0)
    } else {
        0.0
    };
    let wrap = if wrap.is_finite() && wrap > 0.0 {
        wrap
    } else {
        0.0
    };
    let align = if align.is_finite() {
        align.clamp(0.0, 1.0)
    } else {
        0.0
    };
    let (words, styles, fonts, kinsoku, features) = unsafe {
        (
            text(words),
            text(styles),
            text(fonts),
            text(kinsoku),
            text(features),
        )
    };
    let extras = if let Some(ex) = unsafe { extras_ptr.as_ref() } {
        TextExtras {
            hyphens: ex.hyphens != 0,
            palette: ex.palette.clamp(0, u16::MAX as i32) as u16,
            tab_stops: unsafe { text(ex.tab_stops) },
            box_shape: unsafe { text(ex.box_shape) },
            avoid_shape: unsafe { text(ex.avoid_shape) },
            avoid_pad: if ex.avoid_pad.is_finite() && ex.avoid_pad > 0.0 {
                ex.avoid_pad.min(10.0)
            } else {
                0.0
            },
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
    let Ok(font) = FontRef::from_index(bytes, 0) else {
        return String::new();
    };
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
    let Ok(font) = FontRef::from_index(bytes, 0) else {
        return String::new();
    };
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
pub unsafe extern "C" fn motolii_font_meta_read(
    font_file: *const c_char,
    out: *mut c_char,
    cap: i32,
) -> i32 {
    let path = unsafe { text(font_file) };
    let Some(meta) = crate::catch_stylo("motolii_font_meta_read", || {
        load_font_bytes(path).and_then(|b| font_meta(&b))
    })
    .flatten() else {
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
    let Some(report) = crate::catch_stylo("motolii_font_alternates_read", || {
        load_font_bytes(path).map(|b| font_alternates(&b, sample))
    })
    .flatten() else {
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
    let Some(report) = crate::catch_stylo("motolii_font_glyphs_read", || {
        load_font_bytes(path).map(|b| font_glyphs(&b, off, lim, unenc))
    })
    .flatten() else {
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
    let Some(lacks) = crate::catch_stylo("motolii_font_lacks_read", || {
        load_font_bytes(path).map(|b| font_lacks(&b, words))
    })
    .flatten() else {
        return 0;
    };
    write_c_string(&lacks, out, cap)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_font_tags_read(
    font_file: *const c_char,
    out: *mut c_char,
    cap: i32,
) -> i32 {
    let path = unsafe { text(font_file) };
    let Some(tags) = crate::catch_stylo("motolii_font_tags_read", || {
        load_font_bytes(path).map(|b| font_tags(&b))
    })
    .flatten() else {
        return 0;
    };
    write_c_string(&tags, out, cap)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_text_classes_read(
    words: *const c_char,
    out: *mut c_char,
    cap: i32,
) -> i32 {
    let words = unsafe { text(words) };
    let Some(report) =
        crate::catch_stylo("motolii_text_classes_read", || detect_text_classes(words))
    else {
        return 0;
    };
    write_c_string(&report, out, cap)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_text_path(
    t: *const Text,
    verbs: *mut *const u8,
    verb_count: *mut i32,
    points: *mut *const f32,
    point_count: *mut i32,
) {
    let Some(t) = (unsafe { t.as_ref() }) else {
        unsafe {
            if !verbs.is_null() {
                *verbs = std::ptr::null();
            }
            if !verb_count.is_null() {
                *verb_count = 0;
            }
            if !points.is_null() {
                *points = std::ptr::null();
            }
            if !point_count.is_null() {
                *point_count = 0;
            }
        }
        return;
    };
    unsafe {
        if !verbs.is_null() {
            *verbs = t.verbs.as_ptr();
        }
        if !verb_count.is_null() {
            *verb_count = t.verbs.len() as i32;
        }
        if !points.is_null() {
            *points = t.points.as_ptr();
        }
        if !point_count.is_null() {
            *point_count = (t.points.len() / 2) as i32;
        }
    }
}

unsafe fn give<const N: usize>(all: &[[f32; N]], out: *mut f32) -> i32 {
    if !out.is_null() && !all.is_empty() {
        unsafe { std::ptr::copy_nonoverlapping(all.as_ptr() as *const f32, out, all.len() * N) };
    }
    all.len() as i32
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_text_clean_words(
    t: *const Text,
    out: *mut c_char,
    cap: i32,
) -> i32 {
    let Some(t) = (unsafe { t.as_ref() }) else {
        return 0;
    };
    write_c_string(&t.clean_words, out, cap)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_text_effective_size(t: *const Text) -> f32 {
    let Some(t) = (unsafe { t.as_ref() }) else {
        return 0.0;
    };
    t.effective_size
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_text_lines(t: *const Text, out: *mut f32) -> i32 {
    let Some(t) = (unsafe { t.as_ref() }) else {
        return 0;
    };
    unsafe { give(&t.lines, out) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_text_letters(t: *const Text, out: *mut f32) -> i32 {
    let Some(t) = (unsafe { t.as_ref() }) else {
        return 0;
    };
    unsafe { give(&t.letters, out) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_text_letter_ys(t: *const Text, out: *mut f32) -> i32 {
    let Some(t) = (unsafe { t.as_ref() }) else {
        return 0;
    };
    unsafe { give(&t.letter_ys, out) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_text_colors(t: *const Text, out: *mut f32) -> i32 {
    let Some(t) = (unsafe { t.as_ref() }) else {
        return 0;
    };
    unsafe { give(&t.colors, out) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_text_color_layer_count(t: *const Text) -> i32 {
    let Some(t) = (unsafe { t.as_ref() }) else {
        return 0;
    };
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
    let Some(t) = (unsafe { t.as_ref() }) else {
        return 0;
    };
    let Ok(idx) = usize::try_from(index) else {
        return 0;
    };
    let Some(layer) = t.color_layers.get(idx) else {
        return 0;
    };
    unsafe {
        if !verbs.is_null() {
            *verbs = layer.verbs.as_ptr();
        }
        if !verb_count.is_null() {
            *verb_count = layer.verbs.len() as i32;
        }
        if !points.is_null() {
            *points = layer.points.as_ptr();
        }
        if !point_count.is_null() {
            *point_count = (layer.points.len() / 2) as i32;
        }
        if !rgba4.is_null() {
            std::ptr::copy_nonoverlapping(layer.rgba.as_ptr(), rgba4, 4);
        }
        if !paint_kind.is_null() {
            *paint_kind = layer.paint_kind as i32;
        }
        if !grad_coords6.is_null() {
            std::ptr::copy_nonoverlapping(layer.grad_coords.as_ptr(), grad_coords6, 6);
        }
        if !extend.is_null() {
            *extend = layer.extend as i32;
        }
        if !stops5.is_null() {
            *stops5 = if layer.stops.is_empty() {
                std::ptr::null()
            } else {
                layer.stops.as_ptr() as *const f32
            };
        }
        if !stop_count.is_null() {
            *stop_count = layer.stops.len() as i32;
        }
    }
    1
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_text_svg_glyph_count(t: *const Text) -> i32 {
    let Some(t) = (unsafe { t.as_ref() }) else {
        return 0;
    };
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
    let Some(t) = (unsafe { t.as_ref() }) else {
        return 0;
    };
    let Ok(idx) = usize::try_from(index) else {
        return 0;
    };
    let Some(g) = t.svg_glyphs.get(idx) else {
        return 0;
    };
    unsafe {
        if !xml.is_null() {
            *xml = g.svg_xml.as_ptr();
        }
        if !xml_len.is_null() {
            *xml_len = g.svg_xml.len() as i32;
        }
        if !x.is_null() {
            *x = g.x;
        }
        if !y.is_null() {
            *y = g.y;
        }
        if !size.is_null() {
            *size = g.size;
        }
        if !upem.is_null() {
            *upem = g.upem;
        }
    }
    1
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn motolii_text_font(t: *const Text, ascent: *mut f32, descent: *mut f32) {
    let Some(t) = (unsafe { t.as_ref() }) else {
        unsafe {
            if !ascent.is_null() {
                *ascent = 0.0;
            }
            if !descent.is_null() {
                *descent = 0.0;
            }
        }
        return;
    };
    unsafe {
        if !ascent.is_null() {
            *ascent = t.font[0];
        }
        if !descent.is_null() {
            *descent = t.font[1];
        }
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
