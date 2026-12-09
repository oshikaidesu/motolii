// Regression tests for video bottom-edge waveform overlay, audio mute reflection, and audio label speaker toggle.
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/widgets/overlays/tip.dart';
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/slip_edit.dart';
import 'package:motolii/workspace/timeline/timeline_labels.dart';
import 'package:motolii/workspace/timeline/timeline_media_cache.dart';
import 'package:motolii/workspace/timeline/timeline_metrics.dart';
import 'package:motolii/workspace/timeline/timeline_paint.dart';
import 'package:motolii/workspace/timeline/timeline_rows.dart';
import 'package:motolii/workspace/timeline/timeline_tracks_paint.dart';
import 'package:motolii/workspace/timeline/timeline_viewport.dart';
import 'package:motolii/workspace/timeline/track_drag.dart';

Future<ui.Image> _solidFrame(int r, int g, int b) async {
  final rec = ui.PictureRecorder();
  final c = Canvas(rec);
  c.drawRect(
    const Rect.fromLTWH(0, 0, 32, 20),
    Paint()..color = Color.fromARGB(255, r, g, b),
  );
  final pic = rec.endRecording();
  final img = await pic.toImage(32, 20);
  pic.dispose();
  return img;
}

Future<Uint8List> _rasterizePainter(
  TimelineTracksPainter painter,
  Size size,
) async {
  final rec = ui.PictureRecorder();
  final c = Canvas(rec);
  painter.paint(c, size);
  final pic = rec.endRecording();
  final img = await pic.toImage(size.width.round(), size.height.round());
  pic.dispose();
  final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  img.dispose();
  return data!.buffer.asUint8List();
}

/// Sums blue-minus-red channel excess across the bottom band of row 0 to measure cyan waveform presence.
int _bottomBandCyanEnergy(Uint8List rgba, int width, int height) {
  var total = 0;
  // Row 0 bar sits centered at y=11.5 with height 18 (y=2.5..20.5); bottom wave band is y=15..20.
  for (var y = 15; y <= 20 && y < height; y++) {
    for (var x = 40; x < width - 40; x++) {
      final idx = (y * width + x) * 4;
      final r = rgba[idx];
      final b = rgba[idx + 2];
      if (b > r) total += b - r;
    }
  }
  return total;
}

void main() {
  test('TimelineRows sets audioMuted from Layer/RowFlags and TimelineRow equality tracks it', () {
    final ws = WorkspaceController();
    addTearDown(ws.dispose);
    ws.layers.addAll([
      Layer(1, 'BGM', LayerKind.audio, 0, 90, const [], muted: false),
      Layer(2, 'SFX', LayerKind.audio, 0, 90, const [], muted: true),
    ]);
    final viewport = TimelineViewport(() => 120)
      ..layout(trackWidth: 400, rowsHeight: 100, rows: 2);
    addTearDown(viewport.dispose);
    final media = TimelineMediaCache();
    addTearDown(media.dispose);
    final slip = SlipEdit(media: media);
    addTearDown(slip.dispose);
    final rowsState = TimelineRows(
      workspaceOf: () => ws,
      viewport: viewport,
      media: media,
      slip: slip,
    );
    addTearDown(rowsState.dispose);

    final drawn = rowsState.layOut();
    expect(drawn[0].audioMuted, isFalse);
    expect(drawn[1].audioMuted, isTrue);

    const unmuted = TimelineRow(
      id: 5,
      name: 'Clip',
      kind: LayerKind.image,
      inF: 0,
      outF: 60,
      keys: [],
      picked: {},
      hasAudio: true,
      audioMuted: false,
    );
    const muted = TimelineRow(
      id: 5,
      name: 'Clip',
      kind: LayerKind.image,
      inF: 0,
      outF: 60,
      keys: [],
      picked: {},
      hasAudio: true,
      audioMuted: true,
    );
    expect(unmuted == muted, isFalse);
  });

  testWidgets(
    'video row with both frames and wave paints bottom-edge waveform and dims it when audioMuted',
    (tester) async {
      final frames = await tester.runAsync(
        () async => [
          await _solidFrame(170, 120, 90),
          await _solidFrame(160, 115, 85),
          await _solidFrame(150, 110, 80),
        ],
      );
      addTearDown(() {
        for (final f in frames!) {
          f.dispose();
        }
      });
      final wave = [
        for (var i = 0; i < 120; i++)
          -6.0 - 18.0 * (0.5 + 0.5 * math.sin(i * 0.45)),
      ];

      final ws = WorkspaceController();
      addTearDown(ws.dispose);
      final viewport = TimelineViewport(() => 120)
        ..layout(trackWidth: 360, rowsHeight: 60, rows: 1);
      addTearDown(viewport.dispose);
      final media = TimelineMediaCache();
      addTearDown(media.dispose);
      final slip = SlipEdit(media: media);
      addTearDown(slip.dispose);
      final rowsState = TimelineRows(
        workspaceOf: () => ws,
        viewport: viewport,
        media: media,
        slip: slip,
      );
      addTearDown(rowsState.dispose);
      final drag = TrackDrag(
        workspaceOf: () => ws,
        viewport: viewport,
        rows: rowsState,
        slip: slip,
        snapTo: (_) => null,
      );
      addTearDown(drag.dispose);

      const size = Size(360, 28);
      TimelineRow makeRow({List<double>? rowWave, bool audioMuted = false}) =>
          TimelineRow(
            id: 1,
            name: 'Interview.mp4',
            kind: LayerKind.image,
            inF: 5,
            outF: 115,
            keys: const [],
            picked: const {},
            hasAudio: rowWave != null,
            audioMuted: audioMuted,
            frames: frames,
            wave: rowWave,
          );

      final noWaveBytes = await tester.runAsync(
        () => _rasterizePainter(
          TimelineTracksPainter(
            rows: [makeRow()],
            viewport: viewport,
            fps: 30,
            drag: drag,
          ),
          size,
        ),
      );
      final activeWaveBytes = await tester.runAsync(
        () => _rasterizePainter(
          TimelineTracksPainter(
            rows: [makeRow(rowWave: wave, audioMuted: false)],
            viewport: viewport,
            fps: 30,
            drag: drag,
          ),
          size,
        ),
      );
      final mutedWaveBytes = await tester.runAsync(
        () => _rasterizePainter(
          TimelineTracksPainter(
            rows: [makeRow(rowWave: wave, audioMuted: true)],
            viewport: viewport,
            fps: 30,
            drag: drag,
          ),
          size,
        ),
      );

      final baseCyan = _bottomBandCyanEnergy(noWaveBytes!, 360, 28);
      final activeCyan = _bottomBandCyanEnergy(activeWaveBytes!, 360, 28);
      final mutedCyan = _bottomBandCyanEnergy(mutedWaveBytes!, 360, 28);

      // Active video waveform adds clear cyan signal over the warm thumbnail frames.
      expect(activeCyan, greaterThan(baseCyan + 1500));
      // Muted video waveform dims significantly compared to active waveform.
      expect(mutedCyan, lessThan(activeCyan * 0.5));
    },
  );

  testWidgets(
    'standalone audio TimelineLabelRow uses Mute Audio / Unmute Audio while visual layers keep Hide/Show Layer',
    (tester) async {
      var audioToggled = 0;

      Widget wrap(Widget child, String tag) => Directionality(
        textDirection: TextDirection.ltr,
        child: Overlay(
          key: ValueKey(tag),
          initialEntries: [
            OverlayEntry(
              builder: (_) => Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 240,
                  height: TimelineMetrics.row,
                  child: child,
                ),
              ),
            ),
          ],
        ),
      );

      const audioRow = TimelineRow(
        id: 7,
        name: 'Voiceover.wav',
        kind: LayerKind.audio,
        inF: 0,
        outF: 90,
        keys: [],
        picked: {},
        hasAudio: true,
      );

      await tester.pumpWidget(
        wrap(
          TimelineLabelRow(
            index: 0,
            depth: 0,
            row: audioRow,
            hidden: false,
            solo: false,
            lanes: null,
            onLanes: () {},
            onSelect: () {},
            onEye: () => audioToggled++,
            onSolo: () {},
            onLock: () {},
            clip: false,
            onClip: () {},
          ),
          'audio-active',
        ),
      );

      expect(
        find.byWidgetPredicate((w) => w is Tip && w.name == 'Mute Audio'),
        findsOneWidget,
      );
      expect(
        find.byWidgetPredicate((w) => w is Tip && w.name == 'Hide Layer'),
        findsNothing,
      );
      await tester.tap(find.byKey(const ValueKey('ws-tl-mute-7')));
      await tester.pump();
      expect(audioToggled, 1);

      // Muted audio row displays Unmute Audio tooltip.
      await tester.pumpWidget(
        wrap(
          TimelineLabelRow(
            index: 0,
            depth: 0,
            row: const TimelineRow(
              id: 7,
              name: 'Voiceover.wav',
              kind: LayerKind.audio,
              inF: 0,
              outF: 90,
              keys: [],
              picked: {},
              hasAudio: true,
              audioMuted: true,
            ),
            hidden: true,
            solo: false,
            lanes: null,
            onLanes: () {},
            onSelect: () {},
            onEye: () {},
            onSolo: () {},
            onLock: () {},
            clip: false,
            onClip: () {},
          ),
          'audio-muted',
        ),
      );
      expect(
        find.byWidgetPredicate((w) => w is Tip && w.name == 'Unmute Audio'),
        findsOneWidget,
      );

      // Visual shape row retains Hide Layer vocabulary.
      await tester.pumpWidget(
        wrap(
          TimelineLabelRow(
            index: 1,
            depth: 0,
            row: const TimelineRow(
              id: 8,
              name: 'Card',
              kind: LayerKind.shape,
              inF: 0,
              outF: 90,
              keys: [],
              picked: {},
            ),
            hidden: false,
            solo: false,
            lanes: null,
            onLanes: () {},
            onSelect: () {},
            onEye: () {},
            onSolo: () {},
            onLock: () {},
            clip: false,
            onClip: () {},
          ),
          'shape-visible',
        ),
      );
      expect(
        find.byWidgetPredicate((w) => w is Tip && w.name == 'Hide Layer'),
        findsOneWidget,
      );
    },
  );
}
