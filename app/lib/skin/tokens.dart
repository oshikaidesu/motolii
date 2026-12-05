// Every value here comes from docs/app/DESIGN.md, and the comment on it says where.
// A part uses a token and never picks a number of its own.
import 'package:flutter/widgets.dart';
import 'package:material_color_utilities/hct/hct.dart';

import 'package:motolii/skin/theme.dart';

/// Motion physics tokens split into Spatial (physical movement, slides, layout, press)
/// and Effects (color, opacity, border transitions without bounce).
abstract final class Motion {
  /// Effects transitions (color, hover tint, opacity) — critically damped, zero bounce.
  static const effectsDur = Duration(milliseconds: 100);
  static const effectsCurve = Curves.easeOutCubic;

  /// Spatial transitions (slides, disclosure panels, modal elevation) — subtle Pro-App spring settle.
  static const spatialDur = Duration(milliseconds: 220);
  static const spatialFastDur = Duration(milliseconds: 160);
  static const spatialCurve = Cubic(0.22, 1.08, 0.36, 1.0);

  /// Tactile scale compression on pressed controls.
  static const pressScale = 0.97;

  /// Legacy default aliases pointing to effects timing.
  static const dur = effectsDur;
  static const ease = effectsCurve;
}

/// Strict achromatic (R=G=B) dark grey ramp so UI chrome never biases color grading or video evaluation.
abstract final class DarkGrey {
  static const transparent = Color(0x00000000),
      transparentWhite = Color(0x00FFFFFF),
      black = Color(0xFF000000),
      shadow = Color(0x80000000),
      g00 = Color(0xFF0A0A0A),
      g07 = Color(0xFF121212),
      g10 = Color(0xFF171717),
      g13 = Color(0xFF202020),
      g15 = Color(0xFF272727);
  static const g20 = Color(0xFF333333),
      g26 = Color(0xFF424242),
      g38 = Color(0xFF616161),
      g44 = Color(0xFF717171),
      g56 = Color(0xFF8E8E8E);
  static const g63 = Color(0xFFA1A1A1),
      g76 = Color(0xFFC1C1C1),
      g91 = Color(0xFFE7E7E7),
      g95 = Color(0xFFF2F2F2),
      g100 = Color(0xFFFFFFFF);
}

/// Themed parts read [Grey], never [DarkGrey] directly.
enum Shade { dark, light }

/// The grey ramp for the current [Grey.shade], using [DarkGrey]'s names.
/// Each step keeps its role in both shades: ground (the gutter), body, card, well, raised, lines, quiet text, text, strong text.
/// Only the lightness turns around: in the light shade the cards are the brightest and the text the darkest.
/// The dark shade is exactly [DarkGrey].
abstract final class Grey {
  static final shade = ValueNotifier<Shade>(Shade.dark);
  // A skin that names its shade overrides the switch.
  static bool get light =>
      ColorTheme.shadeSaid.value ?? shade.value == Shade.light;
  static Color _p(String role, Color dark, Color light) =>
      ColorTheme.of(role, _made(Grey.light ? light : dark));

  /// Maps [own] onto the skin's Background↔Foreground range using HCT tones.
  /// A skin sets two colours and every grey follows; if neither is set, [own] is returned unchanged.
  static Color _made(Color own) {
    final bg = ColorTheme.roles.value['Background'],
        fg = ColorTheme.roles.value['Foreground'];
    if (bg == null && fg == null) return own;
    _bindCacheInvalidation();
    return _madeOnce.putIfAbsent((own, bg, fg, light), () {
      final body = light ? const Color(0xFFF2F2F2) : DarkGrey.g07,
          text = light ? const Color(0xFF141414) : DarkGrey.g95;
      final b = bg ?? body,
          f = fg ?? text,
          tb = Hct.fromInt(b.toARGB32()).tone,
          tf = Hct.fromInt(f.toARGB32()).tone;
      final t =
          (Hct.fromInt(own.toARGB32()).tone -
              Hct.fromInt(body.toARGB32()).tone) /
          (Hct.fromInt(text.toARGB32()).tone -
              Hct.fromInt(body.toARGB32()).tone);
      // Grounds take the background's hue and inks the foreground's, so two strong colours never mix into mud.
      final side = Hct.fromInt((t < .5 ? b : f).toARGB32());
      final made = t == 0
          ? b
          : (t == 1
                ? f
                : Color(
                    Hct.from(
                      side.hue,
                      side.chroma,
                      (tb + (tf - tb) * t).clamp(0.0, 100.0),
                    ).toInt(),
                  ));
      return made.withAlpha((own.a * 255).round());
    });
  }

  static final _madeOnce = <(Color, Color?, Color?, bool), Color>{};
  static bool _cacheBound = false;

  static void _bindCacheInvalidation() {
    if (_cacheBound) return;
    _cacheBound = true;
    ColorTheme.roles.addListener(clearCache);
    ColorTheme.shadeSaid.addListener(clearCache);
    shade.addListener(clearCache);
  }

  /// Clears the derived grey cache when the skin or shade changes.
  static void clearCache() => _madeOnce.clear();

  static Color get g00 => _p('Grey00', DarkGrey.g00, const Color(0xFFD0D0D0));
  static Color get g07 => _p('Grey07', DarkGrey.g07, const Color(0xFFF2F2F2));
  static Color get g10 => _p('Grey10', DarkGrey.g10, const Color(0xFFECECEC));
  static Color get g13 => _p('Grey13', DarkGrey.g13, const Color(0xFFFFFFFF));
  static Color get g15 => _p('Grey15', DarkGrey.g15, const Color(0xFFEAEAEA));
  static Color get g20 => _p('Grey20', DarkGrey.g20, const Color(0xFFDEDEDE));
  static Color get g26 => _p('Grey26', DarkGrey.g26, const Color(0xFFD2D2D2));
  static Color get g38 => _p('Grey38', DarkGrey.g38, const Color(0xFFB5B5B5));
  static Color get g44 => _p('Grey44', DarkGrey.g44, const Color(0xFF9E9E9E));
  static Color get g56 => _p('Grey56', DarkGrey.g56, const Color(0xFF7B7B7B));
  static Color get g63 => _p('Grey63', DarkGrey.g63, const Color(0xFF6A6A6A));
  static Color get g76 => _p('Grey76', DarkGrey.g76, const Color(0xFF4C4C4C));
  static Color get g91 => _p('Grey91', DarkGrey.g91, const Color(0xFF242424));
  static Color get g95 => _p('Grey95', DarkGrey.g95, const Color(0xFF141414));
  static Color get g100 =>
      _p('Grey100', DarkGrey.g100, const Color(0xFF000000));
  static Color get bandA => ColorTheme.of('BandA', g10);
  static Color get bandB => ColorTheme.of('BandB', g13);
  static Color get rowLine => ColorTheme.of('RowLine', g07);
}

/// The colours for states.
abstract final class Role {
  static const selected = Color(0xFF7A87E3);
  static const warning = Color(0xFFF69260);
  static const error = Color(0xFFE5584B);
}

/// Colours for the Light Table form skin (film, opal glass, grease pencil, graphite, loupe).
abstract final class LightTablePalette {
  static const film = Color(0xFF1B1A18),
      opal = Color(0xFFF6F7F4),
      grease = Color(0xFFF06A1E),
      graphite = Color(0xFF26292B),
      loupe = Color(0xFFA9AEAB);
}

/// Colours for the Swiss Poster form skin.
abstract final class PosterPalette {
  static const red = Color(0xFFE5432D),
      yellow = Color(0xFFF7D046),
      blue = Color(0xFF2A62C9),
      green = Color(0xFF6BBF8C),
      pink = Color(0xFFF2A7C6),
      ink = Color(0xFF111111),
      paper = Color(0xFFF4F1EA);
  static const blocks = [red, yellow, blue, green, pink];
}

/// The accent colour: fill, ink drawn on it, keyframe mark, and [ink] for lines/text.
/// In the light shade [ink] is darkened for readability, unless the skin sets it.
abstract final class Accent {
  static Color get fill =>
      ColorTheme.of('ChosenDefault', const Color(0xFFB3C66B));
  static Color get on =>
      ColorTheme.of('ControlOnForeground', const Color(0xFF15170D));
  static Color get key => ColorTheme.of('Keyframe', const Color(0xFFF2C94C));
  static Color get ink {
    if (!Grey.light) return ColorTheme.of('ChosenInk', fill);
    final h = HSLColor.fromColor(fill);
    return ColorTheme.of(
      'ChosenInk',
      h.withLightness(h.lightness.clamp(0, .34)).toColor(),
    );
  }
}

/// The skin's shapes, set by theme file roles. A role the skin does not set keeps the built-in value.
abstract final class Shape {
  /// How round every corner is. Any number a skin sets is clamped to what the app can draw.
  static double get corner => ColorTheme.number('Corner', 1).clamp(0, 10);

  /// A corner radius of [x] px, scaled by the skin's `Corner`.
  static Radius r(double x) => Radius.circular(x * corner);

  /// A [BorderRadius] with every corner at [x] px, scaled by the skin's `Corner`.
  static BorderRadius round(double x) => BorderRadius.all(r(x));

  /// A margin of [x] px, scaled by the skin's `Spacing`.
  /// Spacing is limited to twice the default, because more than that pushes the dock's tabs out of the window.
  static double s(double x) => x * ColorTheme.number('Spacing', 1).clamp(0, 2);

  /// A size of [x] px for a part such as a row height, a strip or a rail, scaled by the skin's `Size`.
  /// Size is limited to 0.85 at the smallest, because smaller parts leave no room for the text.
  static double z(double x) => x * ColorTheme.number('Size', 1).clamp(.85, 1.5);
}

/// A laid-out single line of [s] in style [st], to measure or paint on a canvas.
/// The caller disposes it.
TextPainter lineText(String s, TextStyle st) => TextPainter(
  text: TextSpan(text: s, style: st),
  textDirection: TextDirection.ltr,
  maxLines: 1,
)..layout();

/// The app's text styles and sizes.
abstract final class TextStyles {
  static String get sans => ColorTheme.word('FontSans', 'Inter');
  static String get mono => ColorTheme.word('FontMono', 'Menlo');

  /// A text size of [x] px, scaled by the skin's `TextScale`.
  static double px(double x) =>
      x * ColorTheme.number('TextScale', 1).clamp(.85, 1.3);

  // Floor: no text dimmer than g56. Dark ink (g00–g20) is left alone (lifting made it unreadable).
  // Hue is preserved so error colours stay red.

  /// The colour [c] for text, raised to the minimum brightness.
  static Color ink(Color c) => _floor(c);
  static Color _floor(Color c) {
    if (c.a < .5) return c;
    final l = c.computeLuminance();
    final floor = Grey.light ? Grey.g56 : DarkGrey.g56,
        at = floor.computeLuminance();
    if (Grey.light ? (l <= at || l > .6) : (l >= at || l < .04)) return c;
    final h = HSLColor.fromColor(c);
    if (h.saturation < .15) return floor;
    for (var i = 1; i <= 50; i++) {
      final t = (h.lightness + (Grey.light ? -i : i) * .02).clamp(0.0, 1.0);
      final m = h.withLightness(t).toColor();
      if (Grey.light
          ? m.computeLuminance() <= at
          : m.computeLuminance() >= at) {
        return m;
      }
    }
    return floor;
  }

  static TextStyle _sans(
    Color? c,
    Color dim,
    double size,
    FontWeight? w,
    double height, [
    double? ls,
  ]) => TextStyle(
    fontFamily: sans,
    // Inter has no kana or kanji, so Japanese falls to the bundled Noto Sans JP, then the system face.
    fontFamilyFallback: const ['Noto Sans JP', '.AppleSystemUIFont'],
    fontSize: px(size),
    fontWeight: w,
    color: ink(c ?? dim),
    height: height,
    letterSpacing: ls,
    decoration: TextDecoration.none,
  );

  /// The style for a name.
  static TextStyle name([
    Color? c,
    double size = 11,
    FontWeight? w,
    double height = 1,
  ]) => _sans(c, Grey.g91, size, w, height, .05);
  static TextStyle label([Color? c]) => _sans(c, Grey.g63, 11, null, 1, .1);
  static TextStyle micro([Color? c]) =>
      _sans(c, Grey.g63, 10, FontWeight.w500, 1, .15);

  /// Numeric/readout style: uses [sans] with tabular figures by default so UI numbers match prose
  /// without slashed-zero code glyphs; skins that declare `FontMono` keep their custom mono face.
  static TextStyle value([Color? c]) => TextStyle(
    fontFamily: ColorTheme.word('FontMono', sans),
    fontFamilyFallback: const ['Noto Sans JP', '.AppleSystemUIFont'],
    fontSize: px(11),
    fontWeight: FontWeight.w500,
    fontFeatures: const [FontFeature.tabularFigures()],
    color: ink(c ?? Grey.g95),
    height: 1,
    decoration: TextDecoration.none,
  );

  /// Monospace code style for inline code, signatures, and snippets.
  static TextStyle code([Color? c]) => TextStyle(
    fontFamily: mono,
    fontFamilyFallback: const ['Noto Sans JP', '.AppleSystemUIFont'],
    fontSize: px(11),
    fontWeight: FontWeight.w500,
    color: ink(c ?? Grey.g95),
    height: 1,
    decoration: TextDecoration.none,
  );
  static TextStyle title([Color? c]) =>
      _sans(c, Grey.g95, 16, FontWeight.w600, 1);
}

/// Shorthand boldness for the app's text styles.
/// A header, a tab label or a card title that reads heavier than the surrounding
/// text uses `TextStyles.name(c).bold` rather than copying the font weight by
/// hand, so every "stronger" word across the app sits at the same w700 weight.
extension BoldStyle on TextStyle {
  /// This style with [FontWeight.w700] instead of its default weight.
  TextStyle get bold => copyWith(fontWeight: FontWeight.w700);
}

/// Typed text with the full-width letters and digits of a Japanese input method turned into plain ones.
/// For example `１２８：３０` becomes `128:30`.
String halfWidth(String said) => said.replaceAllMapped(
  RegExp('[！-～]'),
  (c) => String.fromCharCode(c[0]!.codeUnitAt(0) - 0xFEE0),
);
