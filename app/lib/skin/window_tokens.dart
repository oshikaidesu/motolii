import 'package:flutter/widgets.dart';

import 'package:motolii/skin/theme.dart';
import 'package:motolii/skin/tokens.dart';

/// The window's own sizes and colours. A panel names one of these; it never types a number that is the window's business.
abstract final class WindowTokens {
  /// The gutter between panels: the dark you see between tiles.
  static const gutter = 2.0;

  /// A panel's header strip (title, tabs, small actions).
  static double get header => Shape.z(28);

  /// The stage's tool column.
  static double get rail => Shape.z(40);

  /// Panel widths and the lower band's height, at the reference window (1600 x 960).
  static const dock = 300.0, inspector = 372.0, lower = 300.0;
  static double get topBar => Shape.z(40);
  static const minWindow = Size(1280, 800);

  /// Grounds: gutter < body < recessed well < card < elevated control.
  static Color get ground => Grey.g00;
  static Color get body => Grey.g07;
  static Color get card => Grey.g13;
  static Color get well => Grey.g10;
  static Color get raised => Grey.g20;
  static Color get line => Grey.g20;

  /// Subtle 0.5px elevation edge for floating cards, recessed inputs, and tonal thumbnails.
  static Color get hairline =>
      Grey.light ? const Color(0x18000000) : const Color(0x18FFFFFF);

  /// Push-control bezel border and micro-shadow optics.
  static Color get bezelEdge =>
      Grey.light ? const Color(0x24000000) : const Color(0x18FFFFFF);
  static Color get bezelShadow =>
      Grey.light ? const Color(0x14000000) : const Color(0x45000000);
  static Color get segmentEdge =>
      Grey.light ? const Color(0x20000000) : const Color(0x22FFFFFF);
  static Color get segmentShadow =>
      Grey.light ? const Color(0x16000000) : const Color(0x55000000);

  /// Translucent dark scrim behind overlay badges on thumbnails.
  static const scrim = Color(0xAA000000);

  /// Ink for built-in path-effect tile drawings.
  static const effectInk = Color(0xFFE0A35A);

  /// Stage overlay grid and safe-area guide colours.
  static const stageOverlay = Color(0x40FFFFFF);
  static const stageSafe = Color(0x99F6EFDD);

  /// Hover rim spectrum for color palette groups.
  static const spectrum = [
    Color(0xFFFF3B30),
    Color(0xFFFF9500),
    Color(0xFFFFCC00),
    Color(0xFF34C759),
    Color(0xFF00C7BE),
    Color(0xFF007AFF),
    Color(0xFFAF52DE),
    Color(0xFFFF3B30),
  ];

  /// The one accent (same as the Inspector's) and the ink drawn on it.
  static Color get accent => Accent.fill;

  /// Something is wrong or used up: the diagnostics dot, a load over its frame. A skin's Alert role overrides it.
  static Color get alert => ColorTheme.of('Alert', const Color(0xFFE5484D));
  static Color get accentHot =>
      Color.lerp(accent, const Color(0xFFFFFFFF), .14)!;
  static Color get onAccent => Accent.on;
  static Color get keyDot => Accent.key;

  /// The accent drawn as a line or text on a ground. Lime reads on dark but vanishes on white, so the light shade inks it darker; fills stay [accent].
  static Color get accentInk => Accent.ink;

  /// Semantic shape scale (concentric radii: innerRadius = controlRadius - 2px padding).
  static const radius = 6.0,
      chipRadius = 4.0,
      wellRadius = 5.0,
      controlRadius = 7.0,
      innerRadius = 5.0,
      modalRadius = 14.0,
      pillRadius = 999.0;

  /// The outline that marks a selected card, tile or preview. One width across the
  /// whole app, so a chosen item reads the same wherever it sits.
  static Border get chosen => Border.all(color: accent, width: 2);

  /// Two-layer grounded shadow for floating dialogs, popovers, and drag ghosts.
  static List<BoxShadow> get lift => Grey.light
      ? [
          BoxShadow(
            color: ColorTheme.of('Shadow', const Color(0x1E000000)),
            blurRadius: 20,
            spreadRadius: -2,
            offset: const Offset(0, 8),
          ),
          BoxShadow(
            color: ColorTheme.of('Shadow', const Color(0x10000000)),
            blurRadius: 4,
            offset: const Offset(0, 1),
          ),
        ]
      : [
          BoxShadow(
            color: ColorTheme.of('Shadow', const Color(0x70000000)),
            blurRadius: 24,
            spreadRadius: -2,
            offset: const Offset(0, 10),
          ),
          BoxShadow(
            color: ColorTheme.of('Shadow', const Color(0x45000000)),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ];

  /// Paddings inside a panel.
  static double get inset => Shape.s(8);
  static double get gap => Shape.s(4);

  /// Hues per kind of layer or asset, shared by timeline bars, browser tiles and the preview artwork, so a kind keeps its colour everywhere.
  /// Modelled on Ableton's clip colours.
  static Color get toneShape => ColorTheme.of('Clip1', const Color(0xFFF08A5D));
  static Color get toneText => ColorTheme.of('Clip2', const Color(0xFFD9D2C3));
  static Color get toneImage => ColorTheme.of('Clip3', const Color(0xFF7FB8B0));
  static Color get toneCamera =>
      ColorTheme.of('Clip4', const Color(0xFFA7B4C8));
  static Color get toneGroup => ColorTheme.of('Clip5', const Color(0xFFB0A6F0));
  static Color get toneParticles =>
      ColorTheme.of('Clip6', const Color(0xFFF2A65A));
  static Color get toneAudio => ColorTheme.of('Clip7', const Color(0xFF5CC8E8));
  // The marks on the ruler for a layer's intro and outro
  static Color get toneMark =>
      ColorTheme.of('ElementMark', const Color(0xFFF2C94C));

  /// The playhead line: the accent, so "now" is the loudest line in the window. Its head is an [accent] fill.
  static Color get playhead => accentInk;

  /// Transform gizmo axis hues (standard X red, Y green, Z blue).
  static Color get axisX => ColorTheme.of('AxisX', const Color(0xFFE55353));
  static Color get axisY => ColorTheme.of('AxisY', const Color(0xFF56C96E));
  static Color get axisZ => ColorTheme.of('AxisZ', const Color(0xFF539BF5));

  /// The brand triad from the website: seiji (青磁), nadeshiko (撫子), usuki (浅黄).
  static Color get seiji => ColorTheme.of('Seiji', const Color(0xFF69B0AC));
  static Color get nadeshiko =>
      ColorTheme.of('Nadeshiko', const Color(0xFFDC9FB4));
  static Color get usuki => ColorTheme.of('Usuki', const Color(0xFFE8B64A));
  static Color get seijiInk =>
      ColorTheme.of('SeijiInk', const Color(0xFF1f6f6a));
  static Color get nadeshikoInk =>
      ColorTheme.of('NadeshikoInk', const Color(0xFFa85b77));
  static Color get usukiInk =>
      ColorTheme.of('UsukiInk', const Color(0xFF8a6a16));

  /// Mascot (magpie) body and motif colours.
  static Color get magpieBody =>
      Grey.light ? const Color(0xFF0F0F0F) : const Color(0xFFEDEAE0);
  static const magpieMotif = Color(0xFF3ED9A4);
}
