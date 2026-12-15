//! Unit tests for text typesetting, ruby/emphasis, and font metadata.

use super::{font_meta, set};
use skrifa::MetadataProvider;

fn noto_jp() -> Vec<u8> {
    std::fs::read(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../third_party/noto_sans_jp/NotoSansJP-Regular.otf"
    ))
    .unwrap()
}

#[test]
fn a_range_sets_its_letters_larger_and_coloured() {
    let font = noto_jp();
    let t = set(
        "ひらがな漢字と",
        "4 2 font-size: 150%; color: #ff8a3d",
        &[font],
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
    )
    .unwrap();
    let l = &t.letters;
    assert!((l[0][1] - 100.0).abs() < 0.5, "{l:?}");
    assert!((l[4][1] - 150.0).abs() < 0.5, "{l:?}");
    assert!((l[6][0] - (l[5][0] + l[5][1])).abs() < 0.5, "{l:?}");
    assert_eq!(t.colors.len(), 1, "{:?}", t.colors);
    let c = t.colors[0];
    assert!(
        (c[0] - l[4][0]).abs() < 0.5 && (c[2] - 300.0).abs() < 0.5,
        "{c:?}"
    );
    assert!(
        (c[4] - 1.0).abs() < 0.01
            && (c[5] - 138.0 / 255.0).abs() < 0.01
            && (c[6] - 61.0 / 255.0).abs() < 0.01
    );
    assert!(t.verbs.len() > 20 && l[4][3] > l[4][2]);
}

#[test]
fn a_range_sets_its_letters_in_a_font_file() {
    let jp = noto_jp();
    let roboto = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../third_party/filament_src/assets/fonts/Roboto-Medium.ttf"
    );
    let plain = set(
        "MMあ",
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
    )
    .unwrap();
    let t = set(
        "MMあ",
        &format!("1 2 font-family: '{roboto}'"),
        &[jp],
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
    )
    .unwrap();
    let (a, b) = (&plain.letters, &t.letters);
    assert!((a[0][1] - b[0][1]).abs() < 0.5, "{a:?} {b:?}");
    assert!((a[1][1] - b[1][1]).abs() > 1.0, "{a:?} {b:?}");
    assert!(b[2][3] > b[2][2], "{b:?}");
}

#[test]
fn proportional_metrics_tightens_japanese_punctuation() {
    let jp = noto_jp();
    let fixed = set(
        "あ、い。「う」",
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
    )
    .unwrap();
    let palt = set(
        "あ、い。「う」",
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
        "palt kern",
    )
    .unwrap();
    assert!(
        palt.lines[0][4] < fixed.lines[0][4] - 50.0,
        "fixed={} palt={}",
        fixed.lines[0][4],
        palt.lines[0][4]
    );
}

#[test]
fn kinsoku_prevents_period_at_line_start() {
    let jp = noto_jp();
    // 3 chars wide (300px): "あいう。" with strict kinsoku must not leave "。" alone on line 2.
    let strict = set(
        "あいう。",
        "",
        std::slice::from_ref(&jp),
        100.0,
        1.2,
        0.0,
        0.0,
        300.0,
        false,
        0.0,
        false,
        "strict",
        false,
        "",
    )
    .unwrap();
    // Line of 'う' (index 2) and '。' (index 3) must match (pushed together to line 2).
    assert_eq!(
        strict.letters[2][4], strict.letters[3][4],
        "{:?}",
        strict.letters
    );
}

#[test]
fn hanging_punctuation_aligns_right_edge_without_period_width() {
    let jp = noto_jp();
    let no_hang = set(
        "あいう\nあいう。",
        "",
        std::slice::from_ref(&jp),
        100.0,
        1.2,
        0.0,
        0.0,
        0.0,
        false,
        1.0,
        false,
        "normal",
        false,
        "",
    )
    .unwrap();
    let hang = set(
        "あいう\nあいう。",
        "",
        std::slice::from_ref(&jp),
        100.0,
        1.2,
        0.0,
        0.0,
        0.0,
        false,
        1.0,
        false,
        "normal",
        true,
        "",
    )
    .unwrap();
    // Without hanging, line 1 shifts right by 100px to match "あいう。". With hanging, both lines start at x=0.
    assert!(no_hang.letters[0][0] > 50.0, "{:?}", no_hang.letters);
    assert!(hang.letters[0][0].abs() < 1.0, "{:?}", hang.letters);
}

#[test]
fn vertical_typesetting_flows_top_to_bottom_and_right_to_left() {
    let jp = noto_jp();
    let t = set(
        "あー。\nいう",
        "",
        std::slice::from_ref(&jp),
        100.0,
        1.2,
        0.0,
        0.0,
        0.0,
        false,
        0.0,
        true,
        "strict",
        true,
        "",
    )
    .unwrap();
    assert_eq!(t.lines.len(), 2, "{:?}", t.lines);
    // Column 0 ("あー。") lies to the right of column 1 ("いう") in vertical-rl.
    assert!(t.lines[0][3] > t.lines[1][3], "{:?}", t.lines);
    // Per-character vertical Y coordinates advance strictly downward in each column.
    assert!(
        t.letter_ys[1][0] > t.letter_ys[0][0] + 50.0,
        "{:?}",
        t.letter_ys
    );
    assert!(
        t.letter_ys[2][0] > t.letter_ys[1][0] + 50.0,
        "{:?}",
        t.letter_ys
    );
    assert!(
        t.letter_ys[5][0] > t.letter_ys[4][0] + 50.0,
        "{:?}",
        t.letter_ys
    );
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
    let t = set(
        "漢ああAa",
        styles,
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
    )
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
    let plain = set(
        "漢あ",
        "",
        std::slice::from_ref(&jp),
        100.0,
        1.2,
        0.0,
        0.0,
        0.0,
        false,
        0.0,
        true,
        "normal",
        false,
        "",
    )
    .unwrap();
    let scaled = set(
        "漢あ",
        "@hiragana font-size: 75%",
        std::slice::from_ref(&jp),
        100.0,
        1.2,
        0.0,
        0.0,
        0.0,
        false,
        0.0,
        true,
        "normal",
        false,
        "",
    )
    .unwrap();
    // Column height shrinks when hiragana is scaled to 75%.
    assert!(
        scaled.lines[0][2] < plain.lines[0][2] - 10.0,
        "plain={} scaled={}",
        plain.lines[0][2],
        scaled.lines[0][2]
    );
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
    let strict = set(
        "あいう。",
        "",
        std::slice::from_ref(&jp),
        100.0,
        1.2,
        0.0,
        0.0,
        300.0,
        false,
        0.0,
        true,
        "strict",
        false,
        "",
    )
    .unwrap();
    assert_eq!(
        strict.letters[2][4], strict.letters[3][4],
        "{:?}",
        strict.letters
    );
    // Mixed vertical text with Latin rotates 'A' optically centered without crashing.
    let mixed = set(
        "あAい",
        "",
        std::slice::from_ref(&jp),
        100.0,
        1.2,
        0.0,
        0.0,
        0.0,
        false,
        0.0,
        true,
        "normal",
        false,
        "",
    )
    .unwrap();
    assert_eq!(mixed.letters.len(), 3);
    assert!(
        mixed.letters[1][3] > mixed.letters[1][2],
        "{:?}",
        mixed.letters
    );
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
        assert_eq!(
            kept.letters[idx][4], 1.0,
            "char {idx} split under keep-all: {:?}",
            kept.letters
        );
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
    let t = set(
        "012AbCあ",
        styles,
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
    )
    .unwrap();
    // '0' and '2' take regex 140% over @digit 70%; '1' takes explicit 200%; 'あ' stays 100%.
    assert!(
        t.letters[0][1] > t.letters[6][1] * 0.70,
        "digit 0 should be scaled by regex: {:?}",
        t.letters
    );
    assert!(
        t.letters[1][1] > t.letters[0][1] + 20.0,
        "explicit range should beat regex: {:?}",
        t.letters
    );
    assert!(
        (t.letters[0][1] - t.letters[2][1]).abs() < 1.0,
        "{:?}",
        t.letters
    );
    // Case-insensitive `/abc/i` scales 'A','b','C' to 130%.
    let plain = set(
        "012AbCあ",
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
    )
    .unwrap();
    assert!(
        t.letters[3][1] > plain.letters[3][1] + 15.0,
        "plain={:?} styled={:?}",
        plain.letters,
        t.letters
    );
    assert!(
        t.letters[4][1] > plain.letters[4][1] + 10.0,
        "plain={:?} styled={:?}",
        plain.letters,
        t.letters
    );
}

#[test]
fn regex_rules_apply_in_vertical_typesetting() {
    let jp = noto_jp();
    let plain = set(
        "漢2026あ",
        "",
        std::slice::from_ref(&jp),
        100.0,
        1.2,
        0.0,
        0.0,
        0.0,
        false,
        0.0,
        true,
        "normal",
        false,
        "",
    )
    .unwrap();
    let styled = set(
        "漢2026あ",
        "@/\\d+/ font-size: 150%; color: #ff8a3d",
        std::slice::from_ref(&jp),
        100.0,
        1.2,
        0.0,
        0.0,
        0.0,
        false,
        0.0,
        true,
        "normal",
        false,
        "",
    )
    .unwrap();
    assert!(
        styled.lines[0][2] > plain.lines[0][2] + 40.0,
        "plain={} styled={}",
        plain.lines[0][2],
        styled.lines[0][2]
    );
    // Adjacent same-color digits ('2','0','2','6') merge into one color rect covering all four.
    assert_eq!(styled.colors.len(), 1, "{:?}", styled.colors);
    let digits_h: f32 = (1..=4).map(|idx| styled.letter_ys[idx][1]).sum();
    assert!(
        (styled.colors[0][1] - styled.letter_ys[1][0]).abs() < 0.5,
        "{:?}",
        styled.colors
    );
    assert!(
        (styled.colors[0][3] - digits_h).abs() < 0.5,
        "{:?}",
        styled.colors
    );
}

#[test]
fn direct_parley_matches_blitz_exactly() {
    let jp = std::sync::Arc::new(noto_jp());
    let fonts = std::slice::from_ref(&jp);
    let cases: &[(&str, f32, f32, f32, f32, f32, i32, f32, &str, bool, &str)] = &[
        (
            "Hello 00:00:12",
            100.0,
            1.2,
            0.0,
            0.0,
            0.0,
            0,
            0.0,
            "normal",
            false,
            "",
        ),
        (
            "あ、い。「う」",
            100.0,
            1.2,
            0.0,
            0.0,
            0.0,
            0,
            0.0,
            "normal",
            false,
            "palt kern",
        ),
        (
            "あいう。",
            100.0,
            1.2,
            0.0,
            0.0,
            300.0,
            0,
            0.0,
            "strict",
            false,
            "",
        ),
        (
            "あいう\nあいう。",
            100.0,
            1.2,
            0.0,
            0.0,
            0.0,
            0,
            1.0,
            "normal",
            true,
            "",
        ),
        (
            "あいう かきくけこ",
            100.0,
            1.2,
            0.0,
            0.0,
            550.0,
            2,
            0.5,
            "normal",
            false,
            "",
        ),
        (
            "MOTOLII\nTEST",
            80.0,
            1.4,
            50.0,
            12.0,
            0.0,
            0,
            0.5,
            "normal",
            false,
            "",
        ),
        (
            "abcdef", 100.0, 1.2, 0.0, 0.0, 200.0, 1, 0.0, "none", false, "",
        ),
        (
            "trailing\n",
            100.0,
            1.2,
            0.0,
            0.0,
            0.0,
            0,
            0.0,
            "normal",
            false,
            "",
        ),
        (
            "<a & \"b\">",
            100.0,
            1.2,
            0.0,
            -8.0,
            0.0,
            0,
            0.5,
            "normal",
            false,
            "",
        ),
        (
            "   ", 100.0, 1.2, 0.0, 0.0, 0.0, 0, 0.0, "normal", false, "",
        ),
    ];
    let first = skrifa::FontRef::from_index(jp.as_slice(), 0).unwrap();
    for &(
        words,
        size,
        line,
        tracking,
        slant,
        wrap,
        break_mode,
        align,
        kinsoku,
        hanging,
        features,
    ) in cases
    {
        let m = first.metrics(
            skrifa::instance::Size::new(size),
            skrifa::instance::LocationRef::default(),
        );
        let fm = [m.ascent, -m.descent];
        let parsed_feats = super::parse_features(features);
        let (ctx1, fam1) = super::acquire_font_context(None, fonts, &[]);
        let empty_gids = std::collections::HashMap::new();
        let direct = super::set_horizontal_direct(
            words,
            ctx1,
            &fam1,
            fm,
            size,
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
            super::TextExtras::default(),
            &empty_gids,
            &[],
        );
        let (ctx2, fam2) = super::acquire_font_context(None, fonts, &[]);
        let blitz = super::set_horizontal_blitz(
            words,
            "",
            ctx2,
            &fam2,
            fm,
            size,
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
            super::TextExtras::default(),
            &empty_gids,
            &[],
        )
        .unwrap();
        assert_eq!(direct.verbs, blitz.verbs, "verbs mismatch for {words:?}");
        assert_eq!(
            direct.points.len(),
            blitz.points.len(),
            "points len mismatch for {words:?}"
        );
        for (i, (&a, &b)) in direct.points.iter().zip(&blitz.points).enumerate() {
            assert!(
                (a - b).abs() < 1e-3,
                "point {i} mismatch for {words:?}: {a} vs {b}"
            );
        }
        assert_eq!(
            direct.lines.len(),
            blitz.lines.len(),
            "lines len mismatch for {words:?}"
        );
        for (i, (a, b)) in direct.lines.iter().zip(&blitz.lines).enumerate() {
            for j in 0..5 {
                assert!(
                    (a[j] - b[j]).abs() < 1e-3,
                    "line[{i}][{j}] mismatch for {words:?}: {a:?} vs {b:?}"
                );
            }
        }
        assert_eq!(
            direct.letters.len(),
            blitz.letters.len(),
            "letters len mismatch for {words:?}"
        );
        for (i, (a, b)) in direct.letters.iter().zip(&blitz.letters).enumerate() {
            for j in 0..5 {
                assert!(
                    (a[j] - b[j]).abs() < 1e-3,
                    "letter[{i}][{j}] mismatch for {words:?}: {a:?} vs {b:?}"
                );
            }
        }
        assert_eq!(
            direct.letter_ys.len(),
            blitz.letter_ys.len(),
            "letter_ys len mismatch for {words:?}"
        );
        for (i, (a, b)) in direct.letter_ys.iter().zip(&blitz.letter_ys).enumerate() {
            for j in 0..4 {
                assert!(
                    (a[j] - b[j]).abs() < 1e-3,
                    "letter_ys[{i}][{j}] mismatch for {words:?}: {a:?} vs {b:?}"
                );
            }
        }
        assert_eq!(
            direct.colors.len(),
            blitz.colors.len(),
            "colors mismatch for {words:?}"
        );
    }
}

#[test]
fn cached_font_context_reuses_entries_across_calls() {
    let jp_path = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../third_party/noto_sans_jp/NotoSansJP-Regular.otf"
    );
    let (k1, b1) = super::load_font_with_key(jp_path).unwrap();
    let (k2, b2) = super::load_font_with_key(jp_path).unwrap();
    assert_eq!(k1, k2);
    assert!(std::sync::Arc::ptr_eq(&b1, &b2));
    let keys = [k1];
    let bytes = [b1];
    let t1 = super::set_shared(
        "00:00:01",
        "",
        &bytes,
        Some(&keys),
        100.0,
        1.2,
        0.0,
        0.0,
        0.0,
        0,
        0.0,
        false,
        "normal",
        false,
        "",
        super::TextExtras::default(),
    )
    .unwrap();
    let t2 = super::set_shared(
        "00:00:02",
        "",
        &bytes,
        Some(&keys),
        100.0,
        1.2,
        0.0,
        0.0,
        0.0,
        0,
        0.0,
        false,
        "normal",
        false,
        "",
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
    assert_eq!(
        super::range_fonts(styles),
        vec!["/fonts/Ok.ttf".to_string()]
    );
    let words = "x font-family:fake;a/b y";
    let chars: Vec<char> = words.chars().collect();
    let ranges = super::parse_range_styles(words, styles, &chars);
    // Only the escaped-slash rule matches (zero-width matches & invalid rules are skipped).
    assert_eq!(
        ranges.len(),
        1,
        "{:?}",
        ranges.iter().map(|r| (r.start, r.end)).collect::<Vec<_>>()
    );
    assert_eq!(ranges[0].start, 2);
    assert_eq!(ranges[0].end, 22);
    // Mixed zero-width / non-zero-width pattern `/a*/` keeps only non-empty 'a' spans.
    let a_ranges = super::parse_range_styles(words, "@/a*/ color: #123456", &chars);
    assert_eq!(
        a_ranges
            .iter()
            .map(|r| (r.start, r.end))
            .collect::<Vec<_>>(),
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
    assert!(
        lines.len() >= 2,
        "expected at least one alternate glyph for 辻: {report}"
    );
    assert!(
        lines[1].contains("\tM"),
        "expected SVG path outline: {}",
        lines[1]
    );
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
    assert!(
        cols[1].is_empty(),
        "unencoded glyph should have empty codepoint: {first_glyph}"
    );
    assert!(cols[2].starts_with('M'), "expected SVG path: {first_glyph}");

    // Render unencoded glyph directly via `glyph-id: <gid>` in both horizontal & vertical.
    let styles = format!("0 1 glyph-id: {gid}");
    let h = set(
        "◌",
        &styles,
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
    )
    .unwrap();
    assert!(
        !h.verbs.is_empty(),
        "horizontal direct GID should emit outlines"
    );
    let v = set(
        "◌",
        &styles,
        std::slice::from_ref(&jp),
        100.0,
        1.2,
        0.0,
        0.0,
        0.0,
        false,
        0.0,
        true,
        "normal",
        false,
        "",
    )
    .unwrap();
    assert!(
        !v.verbs.is_empty(),
        "vertical direct GID should emit outlines"
    );
}

#[test]
fn vertical_range_font_feature_settings_changes_glyph_outline() {
    let jp = noto_jp();
    let plain = set(
        "辻あ",
        "",
        std::slice::from_ref(&jp),
        100.0,
        1.2,
        0.0,
        0.0,
        0.0,
        false,
        0.0,
        true,
        "normal",
        false,
        "",
    )
    .unwrap();
    let alt = set(
        "辻あ",
        "0 1 font-feature-settings: 'jp90' 1",
        std::slice::from_ref(&jp),
        100.0,
        1.2,
        0.0,
        0.0,
        0.0,
        false,
        0.0,
        true,
        "normal",
        false,
        "",
    )
    .unwrap();
    assert_ne!(
        plain.verbs, alt.verbs,
        "scoped vertical jp90 should alter glyph outline"
    );
}

#[test]
fn hyphenation_breaks_long_english_word_with_hyphen() {
    let jp = noto_jp();
    let plain = set(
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
    )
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
        super::TextExtras {
            hyphens: true,
            ..Default::default()
        },
    )
    .unwrap();
    assert!(
        hyph.lines.len() >= 2,
        "expected hyphenated wrap into >=2 lines: {:?}",
        hyph.lines
    );
    assert!(
        hyph.verbs.len() > plain.verbs.len(),
        "expected '-' glyph outline stamped on hyphenated break"
    );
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
        super::TextExtras {
            tab_stops: "10R",
            ..Default::default()
        },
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
        super::TextExtras {
            tab_stops: "10R:.",
            ..Default::default()
        },
    )
    .unwrap();
    // Right-aligned "12.50" ends near 10em (1000px).
    let last = no_leader.letters.last().unwrap();
    assert!(((last[0] + last[1]) - 1000.0).abs() < 40.0, "last={last:?}");
    // Leader dots add extra outline verbs across the tab gap.
    assert!(
        with_leader.verbs.len() > no_leader.verbs.len() + 10,
        "expected dotted leader glyphs"
    );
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
        super::TextExtras {
            box_shape: "circle",
            ..Default::default()
        },
    )
    .unwrap();
    assert!(circle.lines.len() >= 3, "{:?}", circle.lines);
    // Inside a circle, middle line is wider than top line.
    let top_w = circle.lines[0][4];
    let mid_w = circle.lines[circle.lines.len() / 2][4];
    assert!(
        mid_w > top_w + 20.0,
        "circle top_w={top_w} mid_w={mid_w} lines={:?}",
        circle.lines
    );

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
        super::TextExtras {
            avoid_shape: "left",
            avoid_pad: 0.25,
            ..Default::default()
        },
    )
    .unwrap();
    assert!(
        avoid.lines[0][3] > 150.0,
        "left obstacle should indent first line: {:?}",
        avoid.lines
    );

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
        super::TextExtras {
            box_shape: "M 50 0 L 100 50 L 50 100 L 0 50 Z",
            ..Default::default()
        },
    )
    .unwrap();
    assert!(custom.lines.len() >= 3, "{:?}", custom.lines);
}

#[test]
fn ruby_aozora_markup_and_style_rules_draw_above_and_beside_parent() {
    let jp = noto_jp();
    let plain = set(
        "東京",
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
    )
    .unwrap();
    // Aozora-bunko inline ruby markup strips delimiters and draws furigana outlines above parent.
    let inline_h = set(
        "｜東京《とうきょう》",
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
    )
    .unwrap();
    assert_eq!(inline_h.letters.len(), 2);
    assert!(inline_h.verbs.len() > plain.verbs.len() + 10);
    // Minimum Y point should rise above plain text due to ruby glyphs above the top.
    let min_y = |t: &super::Text| {
        t.points
            .chunks_exact(2)
            .map(|p| p[1])
            .fold(f32::INFINITY, f32::min)
    };
    assert!(
        min_y(&inline_h) < min_y(&plain) - 10.0,
        "ruby should sit above parent"
    );

    // `text_styles` ruby rule in vertical typesetting draws to the right of the column.
    let plain_v = set(
        "東京",
        "",
        std::slice::from_ref(&jp),
        100.0,
        1.2,
        0.0,
        0.0,
        0.0,
        false,
        0.0,
        true,
        "normal",
        false,
        "",
    )
    .unwrap();
    let ruby_v = set(
        "東京",
        "0 2 ruby: とうきょう",
        std::slice::from_ref(&jp),
        100.0,
        1.2,
        0.0,
        0.0,
        0.0,
        false,
        0.0,
        true,
        "normal",
        false,
        "",
    )
    .unwrap();
    let max_x = |t: &super::Text| {
        t.points
            .chunks_exact(2)
            .map(|p| p[0])
            .fold(f32::NEG_INFINITY, f32::max)
    };
    assert!(
        max_x(&ruby_v) > max_x(&plain_v) + 15.0,
        "vertical ruby should sit to the right"
    );
}

#[test]
fn emphasis_marks_and_tatechuyoko_work_in_horizontal_and_vertical() {
    let jp = noto_jp();
    let plain = set(
        "強調",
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
    )
    .unwrap();
    let emph = set(
        "強調",
        "0 2 emphasis: sesame",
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
    )
    .unwrap();
    assert!(
        emph.verbs.len() > plain.verbs.len(),
        "emphasis marks should add glyph outlines"
    );

    // Tatechuyoko packs "26" horizontally inside a single upright cell in vertical text.
    let v_plain = set(
        "年26日",
        "",
        std::slice::from_ref(&jp),
        100.0,
        1.2,
        0.0,
        0.0,
        0.0,
        false,
        0.0,
        true,
        "normal",
        false,
        "",
    )
    .unwrap();
    let v_tcy = set(
        "年26日",
        "1 2 tatechuyoko: 1",
        std::slice::from_ref(&jp),
        100.0,
        1.2,
        0.0,
        0.0,
        0.0,
        false,
        0.0,
        true,
        "normal",
        false,
        "",
    )
    .unwrap();
    // '2' (index 1) and '6' (index 2) share the same Y cell and '6' sits to the right of '2'.
    assert!(
        (v_tcy.letter_ys[1][0] - v_tcy.letter_ys[2][0]).abs() < 1.0,
        "{:?}",
        v_tcy.letter_ys
    );
    assert!(
        v_tcy.letters[2][0] > v_tcy.letters[1][0] + 10.0,
        "{:?}",
        v_tcy.letters
    );
    // And '日' (index 3) sits higher than without tatechuyoko (saves a vertical cell).
    assert!(v_tcy.letter_ys[3][0] <= v_plain.letter_ys[3][0] + 1.0);
}

#[test]
fn auto_fit_shrinks_overflowing_copy_into_box_height() {
    let jp = noto_jp();
    let copy = "Motolii auto-fit shrinks long headlines cleanly inside a fixed box without squashing aspect ratio.";
    let raw = set(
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
    )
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
        super::TextExtras {
            auto_fit: true,
            ..Default::default()
        },
    )
    .unwrap();
    let h = |t: &super::Text| {
        t.lines.last().unwrap()[0] + t.lines.last().unwrap()[2] - (t.lines[0][0] - t.lines[0][1])
    };
    assert!(
        h(&raw) > 450.0,
        "raw should overflow 400px box: {}",
        h(&raw)
    );
    assert!(
        h(&fitted) <= 410.0,
        "auto_fit should shrink to <=400px box: {}",
        h(&fitted)
    );
    // Auto-fit keeps nominal font metrics so the canvas normalizer does not scale shrunk text back up.
    assert!(
        (fitted.font[0] - raw.font[0]).abs() < 1.0,
        "{:?} vs {:?}",
        fitted.font,
        raw.font
    );
    assert!(
        (fitted.font[1] - raw.font[1]).abs() < 1.0,
        "{:?} vs {:?}",
        fitted.font,
        raw.font
    );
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
    assert!(
        !t.colors.is_empty(),
        "trailing color style should survive ruby stripping"
    );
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
        super::TextExtras {
            box_shape: "rect",
            ..Default::default()
        },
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
    assert_eq!(
        t.letters[3][4] as i32, t.letters[4][4] as i32,
        "{:?}",
        t.letters
    );
    assert!(
        (t.letter_ys[3][0] - t.letter_ys[4][0]).abs() < 1.0,
        "{:?}",
        t.letter_ys
    );
}

#[test]
fn emphasis_skips_whitespace_is_deterministic_and_nan_tracking_is_safe() {
    let jp = noto_jp();
    let a = set(
        "あ い",
        "0 3 emphasis: sesame",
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
    let b = set(
        "あ い",
        "0 3 emphasis: sesame",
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
    let no_space = set(
        "あい",
        "0 2 emphasis: sesame",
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
    assert_eq!(a.verbs, b.verbs, "emphasis output must be deterministic");
    assert_eq!(a.points, b.points);
    // Space receives no emphasis glyph, so total verb count matches "あい".
    assert_eq!(a.verbs.len(), no_space.verbs.len());

    // Non-finite vertical letter-spacing must be ignored instead of producing NaN coordinates.
    let safe_v = set(
        "年26日",
        "1 2 tatechuyoko: 1; letter-spacing: NaNem",
        std::slice::from_ref(&jp),
        80.0,
        1.2,
        0.0,
        0.0,
        0.0,
        false,
        0.0,
        true,
        "normal",
        false,
        "",
    )
    .unwrap();
    assert!(safe_v.points.iter().all(|v| v.is_finite()));

    // Vertical emphasis fallback never overwrites resolved fallback glyph with `.notdef`,
    // and `emphasis: none` cancels an inherited class emphasis rule cleanly.
    let v_emph = set(
        "強調",
        "@kanji emphasis: sesame\n1 1 emphasis: none",
        std::slice::from_ref(&jp),
        80.0,
        1.2,
        0.0,
        0.0,
        0.0,
        false,
        0.0,
        true,
        "normal",
        false,
        "",
    )
    .unwrap();
    let v_plain = set(
        "強調",
        "",
        std::slice::from_ref(&jp),
        80.0,
        1.2,
        0.0,
        0.0,
        0.0,
        false,
        0.0,
        true,
        "normal",
        false,
        "",
    )
    .unwrap();
    assert!(
        v_emph.verbs.len() > v_plain.verbs.len(),
        "first kanji should still draw vertical emphasis"
    );
    let v_both = set(
        "強調",
        "@kanji emphasis: sesame",
        std::slice::from_ref(&jp),
        80.0,
        1.2,
        0.0,
        0.0,
        0.0,
        false,
        0.0,
        true,
        "normal",
        false,
        "",
    )
    .unwrap();
    assert!(
        v_emph.verbs.len() < v_both.verbs.len(),
        "second kanji emphasis should be cleared by `emphasis: none`"
    );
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
