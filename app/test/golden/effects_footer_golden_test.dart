// Golden: Effects shelf subtraction footer & compact search field contact sheet.
// Renders both Narrow (280px) and Standard (372px) widths in Dark and Light shades
// across all 4 states: normal, applied (Remove), requirement (Needs audio), and
// expanded Similar drawer with 96x68 cards and Filter ↗.
// Run with:
//   flutter test --no-pub --dart-define=MOTOLII_RUN_EVERY_TEST=yes --update-goldens test/golden/effects_footer_golden_test.dart
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/workspace/dock/common/shelf_search_field.dart';
import 'package:motolii/workspace/dock/effects/effects_shelf.dart';

import '../main_tests_only.dart';

Future<void> _loadFonts() async {
  final jp = File('../engine/third_party/noto_sans_jp/NotoSansJP-Regular.otf');
  if (jp.existsSync()) {
    final bytes = jp.readAsBytesSync().buffer.asByteData();
    for (final family in [
      TextStyles.sans,
      TextStyles.mono,
      'NotoSansJP',
      'Roboto',
    ]) {
      final loader = FontLoader(family)..addFont(Future.value(bytes));
      await loader.load();
    }
  }
}

class _ThumbArt extends CustomPainter {
  const _ThumbArt(this.accent, this.seed);
  final Color accent;
  final int seed;

  @override
  void paint(Canvas canvas, Size s) {
    final r = Offset.zero & s;
    canvas.clipRect(r);
    canvas.drawRect(
      r,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.lerp(const Color(0xFF141820), accent, 0.34)!,
            const Color(0xFF0C0E12),
          ],
        ).createShader(r),
    );
    final cx = s.width * (0.38 + (seed % 3) * 0.12);
    final cy = s.height * 0.48;
    for (var k = 2; k >= 0; k--) {
      canvas.drawCircle(
        Offset(cx + (k - 1) * 5, cy),
        s.height * (0.18 + k * 0.14),
        Paint()..color = accent.withValues(alpha: 0.18 + (2 - k) * 0.2),
      );
    }
    final wave = Path();
    for (var x = 0.0; x <= s.width; x += 4) {
      final y =
          s.height * 0.56 +
          math.sin((x / s.width) * math.pi * 2.5 + seed) * s.height * 0.16;
      if (x == 0) {
        wave.moveTo(x, y);
      } else {
        wave.lineTo(x, y);
      }
    }
    canvas.drawPath(
      wave,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..color = const Color(0xCCFFFFFF),
    );
  }

  @override
  bool shouldRepaint(_ThumbArt old) => false;
}

List<SimilarEffectItem> _sampleSimilar() {
  const specs = [
    ('radial', 'Radial Blur', Color(0xFF38BDF8)),
    ('motion', 'Directional Blur', Color(0xFF818CF8)),
    ('bokeh', 'Bokeh Lens', Color(0xFFF59E0B)),
    ('bloom', 'Soft Bloom', Color(0xFFEC4899)),
    ('tilt', 'Tilt Shift', Color(0xFF10B981)),
  ];
  return [
    for (var i = 0; i < specs.length; i++)
      SimilarEffectItem(
        id: specs[i].$1,
        name: specs[i].$2,
        label: 'Blur',
        picture: '',
        onPick: () {},
        onApply: () {},
        placeholder: CustomPaint(painter: _ThumbArt(specs[i].$3, i)),
      ),
  ];
}

Widget _columnForWidth(double width, TextEditingController searchCtrl) {
  final similar = _sampleSimilar();
  Widget card(String heading, Widget child) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      Padding(
        padding: EdgeInsets.only(bottom: Shape.s(4)),
        child: Text(
          heading,
          style: TextStyles.micro(Grey.g63)
              .copyWith(fontWeight: FontWeight.w600),
        ),
      ),
      Container(
        decoration: BoxDecoration(
          color: WindowTokens.body,
          border: Border.all(color: WindowTokens.line),
          borderRadius: Shape.round(6),
        ),
        clipBehavior: Clip.antiAlias,
        child: child,
      ),
    ],
  );

  return SizedBox(
    width: width,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: EdgeInsets.only(bottom: Shape.s(8)),
          child: Text(
            'Width ${width.round()}px',
            style: TextStyles.name(Grey.g95, 12, FontWeight.w700),
          ),
        ),
        card(
          'Search field (# trigger + compact hint)',
          ShelfSearchField(
            controller: searchCtrl,
            hint: 'Search effects or #tag (e.g. #glow #blur)',
          ),
        ),
        SizedBox(height: Shape.s(10)),
        card(
          '1. Normal (2-3 rows, curated tags, quiet Similar)',
          EffectsFooter(
            name: 'Gaussian Blur',
            summary: 'Smooth directional softening across bright highlights',
            tags: const ['blur', 'glow', 'soft', 'lens'],
            onMore: (_) {},
            onPickTag: (_) {},
            similar: similar,
            onToggleSimilar: () {},
          ),
        ),
        SizedBox(height: Shape.s(10)),
        card(
          '2. Applied on layer (quiet Remove + active tag)',
          EffectsFooter(
            name: 'Chromatic Aberration',
            summary: 'RGB channel fringe shift from optical center',
            tags: const ['chromatic', 'glitch', 'color'],
            activeChip: '#glitch',
            isApplied: true,
            onRemove: () {},
            onMore: (_) {},
            onPickTag: (_) {},
            similar: similar,
            onToggleSimilar: () {},
          ),
        ),
        SizedBox(height: Shape.s(10)),
        card(
          '3. Requirement priority (Needs audio, 0 similar -> hidden)',
          EffectsFooter(
            name: 'Audio Spectrum Ring',
            requirement: 'Needs audio',
            tags: const ['motion', 'glow'],
            onMore: (_) {},
            onPickTag: (_) {},
            similar: const [],
          ),
        ),
        SizedBox(height: Shape.s(10)),
        card(
          '4. Expanded Similar (hairline + Related + Filter ↗ + 96×68)',
          EffectsFooter(
            name: 'Gaussian Blur',
            summary: 'Smooth directional softening across bright highlights',
            tags: const ['blur', 'glow', 'soft', 'lens'],
            onMore: (_) {},
            onPickTag: (_) {},
            similar: similar,
            similarExpanded: true,
            onToggleSimilar: () {},
            onFilterRelated: () {},
          ),
        ),
      ],
    ),
  );
}

void main() {
  if (skipUnlessEveryTest()) return;

  tearDown(() {
    Grey.shade.value = Shade.dark;
  });

  testWidgets('effects footer contact sheet — Dark & Light (280px & 372px)', (
    tester,
  ) async {
    await tester.runAsync(_loadFonts);
    const totalW = 700.0;
    const totalH = 660.0;
    tester.view.physicalSize = const Size(totalW * 2, totalH * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);

    final searchCtrl = TextEditingController();
    addTearDown(searchCtrl.dispose);

    Future<void> capture(Shade shade, String goldenFile) async {
      Grey.shade.value = shade;
      await tester.pumpWidget(
        WidgetsApp(
          color: Grey.g07,
          debugShowCheckedModeBanner: false,
          pageRouteBuilder: <T>(settings, builder) =>
              PageRouteBuilder<T>(pageBuilder: (c, _, _) => builder(c)),
          home: ColoredBox(
            key: const ValueKey('effects-footer-golden-root'),
            color: WindowTokens.ground,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _columnForWidth(280, searchCtrl),
                  const SizedBox(width: 16),
                  _columnForWidth(372, searchCtrl),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await expectLater(
        find.byKey(const ValueKey('effects-footer-golden-root')),
        matchesGoldenFile(goldenFile),
      );
    }

    await capture(Shade.dark, 'goldens/effects_footer_dark.png');
    await capture(Shade.light, 'goldens/effects_footer_light.png');
  });
}
