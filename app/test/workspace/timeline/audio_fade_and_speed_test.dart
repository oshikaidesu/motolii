// Pure-Dart tests for speed formatting, Audio FX summaries, Detach Audio re-entrancy lock,
// and timeline trim hover hit-testing.
import 'dart:async' show Completer;

import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/cards/audio_body.dart' show audioFxSummary;
import 'package:motolii/workspace/inspector_feed/detach_audio_state.dart'
    show detachingAudioLayers, isDetachingAudio, runDetachAudio;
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

  test('runDetachAudio prevents duplicate launches while in flight', () async {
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

    await runDetachAudio(
      ws,
      7,
      runner: (_, _) async {
        calls++;
      },
    );
    expect(calls, 1);

    gate.complete();
    await first;
    expect(isDetachingAudio(7), isFalse);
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
