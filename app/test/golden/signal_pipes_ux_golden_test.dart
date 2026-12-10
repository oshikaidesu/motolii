// Golden: Unix signal pipe fingertip UX on ValuesCard (Dark & Light).
// 3 columns at real inspector width (300px):
// 1. Clean unconnected card (quiet left-edge hollow sockets, 0px footer)
// 2. Active modulated card (left-edge lit dots, bottom 2px Base(t) tick + ΣMod bar, 1-line hairline footer)
// 3. Multi-signal + muted (`!`) + broken reference (`⚠ Fix`) states
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/card_declaration.dart' show CardDeclaration;
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_host.dart';
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/values_card.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/painting/font_files.dart' show loadFontFile;

import '../inspector/wgsl_card_fixture.dart' show wgslCard;

const _glowCard = '''
struct Params {
  /// @label(Radius) @ui(bar) @range(0, 64) @unit(px) @default(12)
  radius: f32,
  /// @label(Intensity) @ui(bar) @range(0, 1) @default(0.5)
  intensity: f32,
  /// @label(Threshold) @ui(bipolar) @range(-1, 1) @default(0)
  threshold: f32,
}
''';

Widget _buildCard({
  required Map<String, double> numbers,
  required String signals,
  required double? Function(String prop) baseValueOf,
  Map<String, KeyframeState> keyMarks = const {},
}) {
  final card = wgslCard(
    'Glow',
    _glowCard,
    toneOf: () => const Color(0xFF9AA4B2),
  );
  final live = ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>(
    (const {}, const {}),
  );
  return SizedBox(
    width: 300,
    child: InspectorHost(
      layer: InspectedLayer(
        kind: LayerKind.shape,
        title: 'Glow Layer',
        cards: [card],
      ),
      snapshot: InspectorSnapshot(
        numbers: numbers,
        words: {InspectorKey.value('signals'): signals},
        keyMarks: keyMarks,
      ),
      actions: CardActions(
        layerChoices: () => const [
          (id: 2, name: 'Drums', hasAudio: true),
          (id: 3, name: 'Hero', hasAudio: false),
        ],
        baseValueOf: baseValueOf,
      ),
      edits: InspectorEdits(
        onValues: (_, {required live}) {},
        onDrop: () {},
        onKey: (_, _) {},
        onWords: (_, {required live}) => true,
        onAnimateAll: (_) {},
        together: (f) => f(),
        onRoute: (_) {},
        onAim: (_) {},
      ),
      live: live,
      child: ValuesCard(card),
    ),
  );
}

void main() {
  setUpAll(() async {
    await loadFontFile('assets/Inter-Regular.ttf');
    await loadFontFile('assets/Inter-Medium.ttf');
    await loadFontFile('assets/Inter-SemiBold.ttf');
  });

  Future<void> pumpSheet(WidgetTester tester, Shade shade) async {
    Grey.shade.value = shade;
    tester.view.physicalSize = const Size(980, 260);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      Grey.shade.value = Shade.dark;
    });

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Overlay(
          initialEntries: [
            OverlayEntry(
              builder: (_) => ColoredBox(
                key: const ValueKey('signal-golden-root'),
                color: Grey.g07,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Col 1: Unconnected (0px footer, subtle hollow left-edge sockets)
                      _buildCard(
                        numbers: const {
                          'v_radius': 12.0,
                          'v_intensity': 0.5,
                          'v_threshold': 0.0,
                        },
                        signals: '',
                        baseValueOf: (_) => null,
                      ),
                      const SizedBox(width: 16),
                      // Col 2: Active signals with 2-layer bottom bar (Base tick + ΣMod) + 1-line footer
                      _buildCard(
                        numbers: const {
                          'v_radius': 44.0,
                          'v_intensity': 0.82,
                          'v_threshold': 0.45,
                        },
                        signals:
                            'radius + 0 24 wave sine 1 0 0\n'
                            'intensity + 0 0.4 audio 2 1.5 0.05\n'
                            'threshold + -0.5 0.5 beat pulse 1 0 4',
                        baseValueOf: (p) => switch (p) {
                          'radius' => 24.0,
                          'intensity' => 0.48,
                          'threshold' => -0.1,
                          _ => null,
                        },
                        keyMarks: const {
                          'v_radius': KeyframeState.at,
                          'v_intensity': KeyframeState.anim,
                        },
                      ),
                      const SizedBox(width: 16),
                      // Col 3: Multi-pipe + muted (`!`) + broken reference (`⚠ Fix`)
                      _buildCard(
                        numbers: const {
                          'v_radius': 34.0,
                          'v_intensity': 0.5,
                          'v_threshold': 0.0,
                        },
                        signals:
                            'radius + 0 18 wave sine 1 0 0\n'
                            'radius !+ 0 8 beat pulse 2 0 4\n'
                            'intensity + 0 0.5 ref 99 x 0 100',
                        baseValueOf: (p) => p == 'radius' ? 20.0 : null,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('signal pipes fingertip UX golden (dark)', (tester) async {
    await pumpSheet(tester, Shade.dark);
    await expectLater(
      find.byKey(const ValueKey('signal-golden-root')),
      matchesGoldenFile('goldens/signal_pipes_ux_dark.png'),
    );
  });

  testWidgets('signal pipes fingertip UX golden (light)', (tester) async {
    await pumpSheet(tester, Shade.light);
    await expectLater(
      find.byKey(const ValueKey('signal-golden-root')),
      matchesGoldenFile('goldens/signal_pipes_ux_light.png'),
    );
  });
}
