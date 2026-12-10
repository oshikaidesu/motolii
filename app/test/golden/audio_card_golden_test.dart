// Golden: Audio card contact sheet in Dark and Light themes across default Volume + Detach Audio,
// Muted, Detaching Audio, and expanded Audio FX (Lowpass + Reverb active sliders).
// Run with:
//   flutter test --no-pub --dart-define=MOTOLII_RUN_EVERY_TEST=yes --update-goldens test/golden/audio_card_golden_test.dart
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/values_card.dart';
import 'package:motolii/skin/theme.dart' show ColorTheme;
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/workspace/inspector_feed/detach_audio_state.dart'
    show LayerDetachingListenable, detachingAudioLayers;
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';

import '../main_tests_only.dart';

CardDeclaration _audioCard() => CardDeclaration.fromParams('Audio', const [
  Parameter(
    id: 'volume',
    label: 'Volume',
    look: ParameterLook.bar,
    min: 0,
    max: 200,
    def: 100,
    unit: '%',
  ),
  Parameter(
    id: 'audio_fx',
    label: 'Audio FX',
    look: ParameterLook.color,
    unit: 'words',
    advanced: true,
    fold: 'Audio FX',
  ),
  Parameter(
    id: 'beats',
    label: 'Beat Threshold',
    look: ParameterLook.bar,
    min: 0,
    max: 30,
    def: 0,
    unit: 'dB',
    advanced: true,
    fold: 'Beat Detection',
  ),
], toneOf: () => WindowTokens.toneAudio);

Widget _sheetTile(
  String title,
  InspectorValues doc,
  CardDeclaration card,
  WorkspaceController ws,
) => Padding(
  padding: EdgeInsets.only(bottom: Shape.s(12)),
  child: Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Padding(
        padding: EdgeInsets.only(bottom: Shape.s(4)),
        child: Text(title, style: TextStyles.micro(Grey.g63)),
      ),
      SizedBox(
        width: 312,
        child: WorkspaceScope(
          ws: ws,
          child: InspectorScope(doc: doc, tick: 0, child: ValuesCard(card)),
        ),
      ),
    ],
  ),
);

Future<void> _renderThemeGolden(
  WidgetTester tester, {
  required bool light,
  required String goldenPath,
}) async {
  final prevShade = ColorTheme.shadeSaid.value;
  ColorTheme.shadeSaid.value = light;
  detachingAudioLayers.value = const {99};
  addTearDown(() {
    ColorTheme.shadeSaid.value = prevShade;
    detachingAudioLayers.value = const <int>{};
  });

  final card = _audioCard();

  WorkspaceController makeWs(int selectedId) {
    final ws = WorkspaceController();
    ws.layers.add(
      Layer(selectedId, 'Clip $selectedId', LayerKind.image, 0, 120, const []),
    );
    ws.select(selectedId);
    addTearDown(ws.dispose);
    return ws;
  }

  InspectorValues makeDoc({
    required double volume,
    String audioFx = '',
    bool fxOpen = false,
    bool withDetach = true,
    int? detachingLayerId,
    KeyframeState keyState = KeyframeState.off,
  }) {
    final doc = InspectorValues(LayerKind.shape, cards: [card])
      ..numbers['v_volume'] = volume
      ..numbers['v_beats'] = 6
      ..strings['v_audio_fx'] = audioFx
      ..keys['v_volume'] = keyState
      ..flags['v.Audio.fold.Audio FX'] = fxOpen
      ..actions = CardActions(
        onDetachAudio: withDetach ? () {} : null,
        detachingAudio: withDetach && detachingLayerId != null
            ? LayerDetachingListenable(detachingLayerId)
            : null,
      );
    addTearDown(doc.dispose);
    return doc;
  }

  final idleWs = makeWs(1);
  final detachingWs = makeWs(99);

  final normalDoc = makeDoc(
    volume: 100,
    audioFx: 'lowpass=1200 reverb=0.65:0.4',
    withDetach: true,
    detachingLayerId: 1,
    keyState: KeyframeState.at,
  );
  final mutedDoc = makeDoc(volume: 0, withDetach: false);
  final detachingDoc = makeDoc(
    volume: 135,
    withDetach: true,
    detachingLayerId: 99,
  );
  final fxOpenDoc = makeDoc(
    volume: 85,
    audioFx: 'lowpass=2400 reverb=0.70:0.4',
    fxOpen: true,
    withDetach: true,
    detachingLayerId: 1,
  );

  tester.view.physicalSize = const Size(680, 560);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: ColoredBox(
        color: WindowTokens.body,
        child: Padding(
          padding: EdgeInsets.all(Shape.s(14)),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _sheetTile(
                    'Default — Video (100% + FX summary)',
                    normalDoc,
                    card,
                    idleWs,
                  ),
                  _sheetTile(
                    'Muted — Standalone Audio (0%)',
                    mutedDoc,
                    card,
                    idleWs,
                  ),
                  _sheetTile(
                    'Detaching Audio — Locked State',
                    detachingDoc,
                    card,
                    detachingWs,
                  ),
                ],
              ),
              SizedBox(width: Shape.s(14)),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _sheetTile(
                    'Audio FX Expanded — Lowpass + Reverb',
                    fxOpenDoc,
                    card,
                    idleWs,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();

  await expectLater(
    find.byType(ColoredBox).first,
    matchesGoldenFile(goldenPath),
  );
}

void main() {
  if (skipUnlessEveryTest()) return;

  testWidgets('Audio card dark theme contact sheet', (tester) async {
    await _renderThemeGolden(
      tester,
      light: false,
      goldenPath: 'goldens/audio_card_dark.png',
    );
  });

  testWidgets('Audio card light theme contact sheet', (tester) async {
    await _renderThemeGolden(
      tester,
      light: true,
      goldenPath: 'goldens/audio_card_light.png',
    );
  });
}
