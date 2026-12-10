// Tests for speed formatting, the redesigned Audio inspector card (single-audio visibility,
// % unit readout, Unity 100% double-tap reset, Audio FX slider round-trip, Detach Audio lock),
// and timeline trim hover ergonomics.
import 'dart:async' show Completer;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/cards/audio_body.dart' show audioFxSummary;
import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/card_declaration.dart' show CardDeclaration;
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_host.dart';
import 'package:motolii/inspector/inspector_panel.dart';
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/workspace/inspector_feed/detach_audio_state.dart'
    show
        LayerDetachingListenable,
        detachingAudioLayers,
        isDetachingAudio,
        runDetachAudio;
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/slip_edit.dart';
import 'package:motolii/workspace/timeline/timeline_media_cache.dart';
import 'package:motolii/workspace/timeline/timeline_metrics.dart';
import 'package:motolii/workspace/timeline/timeline_rows.dart';
import 'package:motolii/workspace/timeline/timeline_speed.dart'
    show formatSpeed;
import 'package:motolii/workspace/timeline/timeline_viewport.dart';
import 'package:motolii/workspace/timeline/track_drag.dart';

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
], toneOf: () => const Color(0xFF9AA4B2));

Future<void> _pumpAudioInspector(
  WidgetTester tester, {
  String kindWord = 'audio',
  double volume = 85,
  String audioFx = '',
  Map<String, bool> flags = const {},
  VoidCallback? onDetachAudio,
  ValueListenable<bool>? detachingAudio,
  void Function(Map<String, double> changed)? onValues,
  void Function(Map<String, String> changed)? onWords,
}) async {
  tester.view.physicalSize = const Size(372, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final live = ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>(
    (const {}, const {}),
  );
  addTearDown(live.dispose);
  await tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: MediaQuery(
        data: const MediaQueryData(size: Size(372, 900)),
        child: InspectorHost(
          layer: InspectedLayer(
            kind: LayerKind.shape,
            kindWord: kindWord,
            title: kindWord == 'audio' ? 'Track 1' : 'Clip 1',
            cards: [_audioCard()],
          ),
          snapshot: InspectorSnapshot(
            numbers: {'v_volume': volume, 'v_beats': 6},
            words: {'v_audio_fx': audioFx},
            flags: flags,
            keyMarks: const {'v_volume': KeyframeState.off},
          ),
          actions: CardActions(
            onDetachAudio: onDetachAudio,
            detachingAudio: detachingAudio,
          ),
          edits: InspectorEdits(
            onValues: (m, {required live}) => onValues?.call(m),
            onDrop: () {},
            onKey: (_, _) {},
            onWords: (m, {required live}) {
              onWords?.call(m);
              return true;
            },
            onAnimateAll: (_) {},
            together: (tells) => tells(),
            onRoute: (_) {},
            onAim: (_) {},
          ),
          live: live,
          child: const InspectorPanel(width: 372, height: 900),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  tearDown(() {
    detachingAudioLayers.value = const <int>{};
  });

  test('formatSpeed prints compact multipliers', () {
    expect(formatSpeed(1.0), '1×');
    expect(formatSpeed(0.5), '0.5×');
    expect(formatSpeed(0.25), '0.25×');
    expect(formatSpeed(-1.5), '-1.5×');
  });

  test('audioFxSummary summarizes built-in DSP chains cleanly', () {
    expect(audioFxSummary(''), isNull);
    expect(audioFxSummary('lowpass=1200 reverb=0.65:0.4'), 'Lowpass · Reverb');
    expect(audioFxSummary('lpf=800 pan=0.2'), 'Lowpass · Custom');
  });

  testWidgets(
    'standalone audio layer renders Audio card with % readout, no redundant Volume label, and folds Beat Detection',
    (tester) async {
      await _pumpAudioInspector(tester, kindWord: 'audio', volume: 85);

      expect(find.text('Audio'), findsOneWidget);
      expect(find.text('Volume'), findsNothing);
      expect(find.text('Beats'), findsNothing);
      expect(find.text('Audio FX'), findsOneWidget);
      expect(find.text('Beat Detection'), findsOneWidget);
      expect(find.byKey(const ValueKey('film-strip')), findsNothing);
      expect(find.byKey(const ValueKey('ws-audio-detach')), findsNothing);

      // Volume readout always keeps its `%` unit visible (width >= 74px > unitMinWidth).
      expect(
        find.byWidgetPredicate(
          (w) => w is RichText && w.text.toPlainText().contains('%'),
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets('double-tapping the Unity fader resets volume to 100%', (
    tester,
  ) async {
    double? writtenVol;
    await _pumpAudioInspector(
      tester,
      kindWord: 'audio',
      volume: 42,
      onValues: (m) => writtenVol = m['v_volume'],
    );

    final fader = find.byKey(const ValueKey('ws-audio-volume-slider'));
    expect(fader, findsOneWidget);
    await tester.tap(fader);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(fader);
    await tester.pump(kDoubleTapTimeout);

    expect(writtenVol, closeTo(100.0, 1e-6));
  });

  testWidgets('Audio FX toggles and sliders write back to v_audio_fx', (
    tester,
  ) async {
    String? writtenFx;
    await _pumpAudioInspector(
      tester,
      kindWord: 'video',
      audioFx: 'lowpass=1200',
      flags: const {'v.Audio.fold.Audio FX': true},
      onWords: (m) => writtenFx = m['v_audio_fx'],
    );

    expect(find.byKey(const ValueKey('ws-audio-fx-lowpass')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('ws-audio-fx-slider-lowpass')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('ws-audio-fx-slider-reverb')),
      findsNothing,
    );

    // Toggle Reverb on -> writes `lowpass=1200 reverb=0.65:0.4`.
    await tester.tap(find.byKey(const ValueKey('ws-audio-fx-reverb')));
    await tester.pump();
    expect(writtenFx, 'lowpass=1200 reverb=0.65:0.4');

    // Drag Lowpass slider to the right -> updates cutoff frequency in `v_audio_fx`.
    final lpSlider = find.byKey(const ValueKey('ws-audio-fx-slider-lowpass'));
    final box = tester.getRect(lpSlider);
    await tester.tapAt(Offset(box.right - 2, box.center.dy));
    await tester.pump();
    expect(writtenFx, contains('lowpass=16000'));
  });

  testWidgets('runDetachAudio prevents duplicate launches and locks button', (
    tester,
  ) async {
    final ws = WorkspaceController();
    addTearDown(ws.dispose);

    final gate = Completer<void>();
    var calls = 0;

    final first = runDetachAudio(
      ws,
      7,
      runner: (_, _) async {
        calls++;
        await gate.future;
      },
    );
    expect(isDetachingAudio(7), isTrue);

    // Duplicate call for the same layer is ignored while in flight.
    await runDetachAudio(
      ws,
      7,
      runner: (_, _) async {
        calls++;
      },
    );
    expect(calls, 1);

    var tapCount = 0;
    await _pumpAudioInspector(
      tester,
      kindWord: 'video',
      onDetachAudio: () => tapCount++,
      detachingAudio: const LayerDetachingListenable(7),
    );
    expect(find.text('Detaching Audio…'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ws-audio-detach')));
    await tester.pump();
    expect(tapCount, 0);

    gate.complete();
    await first;
    await tester.pump();
    expect(isDetachingAudio(7), isFalse);
    expect(find.text('Detach Audio'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('ws-audio-detach')));
    await tester.pump();
    expect(tapCount, 1);
  });

  test(
    'TrackDrag hover updates hoveredTrimNotifier on clip edges and clears',
    () {
      final ws = WorkspaceController();
      final layer = Layer(1, 'Clip', LayerKind.image, 10, 80, const []);
      ws.layers.add(layer);
      final viewport = TimelineViewport(() => 120)
        ..layout(trackWidth: 600, rowsHeight: 200, rows: 1);
      final media = TimelineMediaCache();
      final slip = SlipEdit(media: media);
      final rows = TimelineRows(
        workspaceOf: () => ws,
        viewport: viewport,
        media: media,
        slip: slip,
      )..layOut();
      final drag = TrackDrag(
        workspaceOf: () => ws,
        viewport: viewport,
        rows: rows,
        slip: slip,
        snapTo: (_) => null,
      );
      addTearDown(() {
        drag.dispose();
        rows.dispose();
        slip.dispose();
        media.dispose();
        viewport.dispose();
        ws.dispose();
      });

      final view = viewport.view;
      final cy = TimelineMetrics.row / 2;
      drag.hover(Offset(view.x(layer.inF) + 2, cy));
      expect(drag.hoveredTrim, (id: 1, isHead: true));

      drag.hover(Offset(view.x(layer.outF) - 2, cy));
      expect(drag.hoveredTrim, (id: 1, isHead: false));

      drag.hover(Offset((view.x(layer.inF) + view.x(layer.outF)) / 2, cy));
      expect(drag.hoveredTrim, isNull);

      drag.hover(Offset(view.x(layer.inF) + 2, cy));
      expect(drag.hoveredTrim, (id: 1, isHead: true));
      drag.clearHover();
      expect(drag.hoveredTrim, isNull);
    },
  );
}
