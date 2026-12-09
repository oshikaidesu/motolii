// Golden: Media audio waveform sizes/states + folder row alignment contact sheet (Dark & Light).
// Run with:
//   flutter test --no-pub --dart-define=MOTOLII_RUN_EVERY_TEST=yes --update-goldens test/golden/media_waveform_golden_test.dart
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/painting/app_glyphs.dart';
import 'package:motolii/workspace/dock/common/folder_row.dart';
import 'package:motolii/workspace/dock/media/file_footer.dart'
    show AudioPlayScrim;
import 'package:motolii/workspace/dock/media/file_tile.dart'
    show AudioWaveformView;
import 'package:motolii/workspace/state/media/media_preview_cache.dart'
    show WaveformEnvelope;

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

WaveformEnvelope _sampleEnvelope() {
  final peaks = <double>[];
  final rms = <double>[];
  for (var i = 0; i < 64; i++) {
    final t = i / 63.0;
    final phrase =
        0.22 +
        0.58 * math.pow(math.sin(t * math.pi), 0.7).toDouble() +
        0.20 * math.sin(i * 0.85).abs();
    final transient = (i % 8 == 3) ? 0.24 : 0.0;
    final p = (phrase + transient).clamp(0.08, 1.0);
    final r = (p * (0.56 + 0.12 * math.cos(i * 0.4))).clamp(0.05, p);
    peaks.add(p);
    rms.add(r);
  }
  return (peaks: peaks, rms: rms);
}

Widget _specBox(String label, double w, double h, Widget child) => Column(
  crossAxisAlignment: CrossAxisAlignment.start,
  mainAxisSize: MainAxisSize.min,
  children: [
    Text(label, style: TextStyles.micro(Grey.g63)),
    SizedBox(height: Shape.s(4)),
    Container(
      width: w,
      height: h,
      decoration: BoxDecoration(
        borderRadius: Shape.round(WindowTokens.chipRadius),
        border: Border.all(color: WindowTokens.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    ),
  ],
);

Widget _sheet() {
  final env = _sampleEnvelope();
  return ColoredBox(
    key: const ValueKey('media-waveform-golden-root'),
    color: WindowTokens.ground,
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'Media Audio Waveform & Folder Rows',
            style: TextStyles.name(Grey.g95, 13, FontWeight.w700),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 14,
            runSpacing: 14,
            children: [
              _specBox(
                'Tile 130×73 (Peak + RMS)',
                130,
                73,
                AudioWaveformView(envelope: env),
              ),
              _specBox(
                'Compact 76×43',
                76,
                43,
                AudioWaveformView(envelope: env),
              ),
              _specBox(
                'List row 40×28',
                40,
                28,
                AudioWaveformView(envelope: env),
              ),
              _specBox(
                'Footer 72×40 (Idle)',
                72,
                40,
                Stack(
                  fit: StackFit.expand,
                  children: [
                    AudioWaveformView(envelope: env),
                    const Center(child: AudioPlayScrim(playing: false)),
                  ],
                ),
              ),
              _specBox(
                'Footer 72×40 (Playing)',
                72,
                40,
                Stack(
                  fit: StackFit.expand,
                  children: [
                    AudioWaveformView(envelope: env),
                    const Center(child: AudioPlayScrim(playing: true)),
                  ],
                ),
              ),
              _specBox(
                'Loading (TileLoading)',
                130,
                73,
                const AudioWaveformView(loading: true),
              ),
              _specBox(
                'Empty Fallback',
                130,
                73,
                const AudioWaveformView(envelope: null),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Text(
            'Folder Tree Rows (No Left Lime Stripe, Vertical Center)',
            style: TextStyles.micro(Grey.g63)
                .copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          Container(
            width: 240,
            decoration: BoxDecoration(
              color: WindowTokens.body,
              borderRadius: Shape.round(6),
              border: Border.all(color: WindowTokens.line),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                folderRow(
                  here: true,
                  glyph: AppGlyphs.folder,
                  glyphInk: Grey.g63,
                  rest: Grey.g95,
                  bold: true,
                  open: true,
                  count: 14,
                  onTap: () {},
                  onToggle: () {},
                  name: (s) => Text('Project', style: s),
                ),
                folderRow(
                  here: false,
                  glyph: AppGlyphs.star,
                  glyphInk: Grey.g63,
                  rest: Grey.g95,
                  bold: true,
                  open: true,
                  onTap: () {},
                  onToggle: () {},
                  name: (s) => Text('Favorites', style: s),
                ),
                folderRow(
                  here: false,
                  glyph: AppGlyphs.folder,
                  glyphInk: Grey.g63,
                  depth: 1,
                  open: false,
                  count: 8,
                  onTap: () {},
                  onToggle: () {},
                  name: (s) => Text('Audio Stems', style: s),
                ),
                folderRow(
                  here: false,
                  glyph: AppGlyphs.folder,
                  glyphInk: Grey.g63,
                  rest: Grey.g95,
                  bold: true,
                  open: false,
                  onTap: () {},
                  onToggle: () {},
                  name: (s) => Text('Home', style: s),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

void main() {
  if (skipUnlessEveryTest()) return;

  tearDown(() {
    Grey.shade.value = Shade.dark;
  });

  testWidgets('media waveform and folder rows — Dark & Light', (tester) async {
    await tester.runAsync(_loadFonts);
    const totalW = 620.0;
    const totalH = 380.0;
    tester.view.physicalSize = const Size(totalW * 2, totalH * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);

    Future<void> capture(Shade shade, String goldenFile) async {
      Grey.shade.value = shade;
      await tester.pumpWidget(
        WidgetsApp(
          key: ValueKey('media-waveform-app-$shade'),
          color: Grey.g07,
          debugShowCheckedModeBanner: false,
          pageRouteBuilder: <T>(settings, builder) =>
              PageRouteBuilder<T>(pageBuilder: (c, _, _) => builder(c)),
          home: _sheet(),
        ),
      );
      await tester.pumpAndSettle();
      await expectLater(
        find.byKey(const ValueKey('media-waveform-golden-root')),
        matchesGoldenFile(goldenFile),
      );
    }

    await capture(Shade.dark, 'goldens/media_waveform_dark.png');
    await capture(Shade.light, 'goldens/media_waveform_light.png');
  });
}
