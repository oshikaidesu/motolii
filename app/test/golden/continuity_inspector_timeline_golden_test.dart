// Golden: Timeline <-> Inspector state continuity (locked/hidden/solo-muted Inspector states,
// video bottom-edge waveform active vs muted, and standalone audio speaker label icon) in Dark & Light themes.
// Run with:
//   flutter test --no-pub --dart-define=MOTOLII_RUN_EVERY_TEST=yes --update-goldens test/golden/continuity_inspector_timeline_golden_test.dart
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_header.dart';
import 'package:motolii/inspector/inspector_panel.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/theme.dart' show ColorTheme;
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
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

import '../main_tests_only.dart';

CardDeclaration _transformCard() =>
    CardDeclaration.fromParams('Transform', const [
      Parameter(
        id: 'x',
        label: 'Position X',
        look: ParameterLook.bipolar,
        min: -500,
        max: 500,
        def: 120,
        unit: 'px',
      ),
      Parameter(
        id: 'y',
        label: 'Position Y',
        look: ParameterLook.bipolar,
        min: -500,
        max: 500,
        def: -40,
        unit: 'px',
      ),
      Parameter(
        id: 'opacity',
        label: 'Opacity',
        look: ParameterLook.percent,
        min: 0,
        max: 100,
        def: 85,
        unit: '%',
      ),
    ], toneOf: () => InspectorSkin.toneLayer);

Future<List<ui.Image>> _syntheticFilmFrames() async {
  // Six stylized film frames with warm/cool landscape gradients so bottom-edge audio contrast is obvious.
  const palettes = [
    (Color(0xFF3E4C5E), Color(0xFFD68D5B)),
    (Color(0xFF475A6E), Color(0xFFE0A46C)),
    (Color(0xFF546878), Color(0xFFCB7D52)),
    (Color(0xFF384A58), Color(0xFFB76E4A)),
    (Color(0xFF4E6373), Color(0xFFDEAD72)),
    (Color(0xFF2F3F4F), Color(0xFFC27955)),
  ];
  final out = <ui.Image>[];
  for (final (i, (top, bottom)) in palettes.indexed) {
    final rec = ui.PictureRecorder();
    final c = Canvas(rec);
    c.drawRect(
      const Rect.fromLTWH(0, 0, 64, 36),
      Paint()
        ..shader = ui.Gradient.linear(const Offset(0, 0), const Offset(0, 36), [
          top,
          bottom,
        ]),
    );
    // Subtle sun/subject silhouette per frame so thumbnails read unmistakably as video footage.
    c.drawCircle(
      Offset(18 + i * 5.0, 12),
      4.5,
      Paint()..color = const Color(0xAAFFF3D8),
    );
    c.drawRect(
      Rect.fromLTWH(0, 22, 64, 14),
      Paint()..color = const Color(0x55221B18),
    );
    final pic = rec.endRecording();
    out.add(await pic.toImage(64, 36));
    pic.dispose();
  }
  return out;
}

List<double> _syntheticWave(int frames) => [
  for (var i = 0; i < frames; i++)
    // Musical envelope with clear beat transients and quieter phrasing valleys.
    -4.0 -
        28.0 *
            (0.45 + 0.35 * math.sin(i * 0.31) + 0.20 * math.cos(i * 0.87))
                .abs(),
];

Widget _sectionCaption(String text) => Padding(
  padding: EdgeInsets.only(bottom: Shape.s(6)),
  child: Text(text, style: TextStyles.micro(Grey.g63)),
);

Future<void> _renderContinuityGolden(
  WidgetTester tester, {
  required bool light,
  required String goldenPath,
}) async {
  tester.view.physicalSize = const Size(2120, 960);
  tester.view.devicePixelRatio = 2.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final prevShade = ColorTheme.shadeSaid.value;
  ColorTheme.shadeSaid.value = light;
  addTearDown(() => ColorTheme.shadeSaid.value = prevShade);

  final frames = await tester.runAsync(_syntheticFilmFrames);
  addTearDown(() {
    for (final f in frames!) {
      f.dispose();
    }
  });
  final wave = _syntheticWave(140);

  final card = _transformCard();

  final lockedDoc = InspectorValues(LayerKind.shape, cards: [card])
    ..layer = InspectedLayer(
      kind: LayerKind.shape,
      kindWord: 'Video',
      title: 'Interview_A.mp4',
      cards: [card],
      locked: true,
    )
    ..actions = CardActions(onUnlock: () {});
  addTearDown(lockedDoc.dispose);

  final hiddenDoc = InspectorValues(LayerKind.text)
    ..layer = const InspectedLayer(
      kind: LayerKind.text,
      title: 'Lower Third',
      hidden: true,
    )
    ..actions = CardActions(onShow: () {});
  addTearDown(hiddenDoc.dispose);

  final soloDoc = InspectorValues(LayerKind.shape)
    ..layer = const InspectedLayer(
      kind: LayerKind.shape,
      title: 'Background Plate',
      soloDimmed: true,
    );
  addTearDown(soloDoc.dispose);

  final ws = WorkspaceController();
  addTearDown(ws.dispose);
  final viewport = TimelineViewport(() => 150)
    ..layout(trackWidth: 420, rowsHeight: 160, rows: 5);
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

  final rows = <TimelineRow>[
    TimelineRow(
      id: 1,
      name: 'Interview_A.mp4',
      kind: LayerKind.image,
      inF: 5,
      outF: 140,
      keys: const [],
      picked: const {},
      selected: true,
      hasAudio: true,
      audioMuted: false,
      frames: frames,
      wave: wave,
    ),
    TimelineRow(
      id: 2,
      name: 'Interview_Muted.mp4',
      kind: LayerKind.image,
      inF: 5,
      outF: 140,
      keys: const [],
      picked: const {},
      hasAudio: true,
      audioMuted: true,
      frames: frames,
      wave: wave,
    ),
    TimelineRow(
      id: 3,
      name: 'Silent_BRoll.mp4',
      kind: LayerKind.image,
      inF: 15,
      outF: 130,
      keys: const [],
      picked: const {},
      hasAudio: false,
      frames: frames,
    ),
    TimelineRow(
      id: 4,
      name: 'Voiceover.wav',
      kind: LayerKind.audio,
      inF: 10,
      outF: 135,
      keys: const [],
      picked: const {},
      hasAudio: true,
      audioMuted: false,
      wave: wave,
    ),
    TimelineRow(
      id: 5,
      name: 'BGM_Bed.wav',
      kind: LayerKind.audio,
      inF: 10,
      outF: 135,
      keys: const [],
      picked: const {},
      dim: true,
      hasAudio: true,
      audioMuted: true,
      wave: wave,
    ),
  ];

  await tester.pumpWidget(
    MediaQuery(
      data: const MediaQueryData(size: Size(1060, 480)),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: DefaultTextStyle(
          style: TextStyles.name(Grey.g91),
          child: RepaintBoundary(
            child: ColoredBox(
              color: WindowTokens.ground,
              child: Padding(
                padding: EdgeInsets.all(Shape.s(14)),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Left column: Inspector continuity (Locked panel + Hidden & SoloDimmed headers).
                    SizedBox(
                      width: 340,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _sectionCaption(
                            'Inspector — Locked Layer (Header Unlock + 0.48 Dimmed Body)',
                          ),
                          DecoratedBox(
                            decoration: BoxDecoration(
                              border: Border.all(color: Grey.g20),
                            ),
                            child: InspectorScope(
                              doc: lockedDoc,
                              tick: 0,
                              child: const InspectorPanel(
                                width: 340,
                                height: 224,
                              ),
                            ),
                          ),
                          SizedBox(height: Shape.s(14)),
                          _sectionCaption('Inspector — Hidden on Stage'),
                          DecoratedBox(
                            decoration: BoxDecoration(
                              border: Border.all(color: Grey.g20),
                            ),
                            child: InspectorScope(
                              doc: hiddenDoc,
                              tick: 0,
                              child: const InspectorHeader(),
                            ),
                          ),
                          SizedBox(height: Shape.s(12)),
                          _sectionCaption('Inspector — Muted by Solo'),
                          DecoratedBox(
                            decoration: BoxDecoration(
                              border: Border.all(color: Grey.g20),
                            ),
                            child: InspectorScope(
                              doc: soloDoc,
                              tick: 0,
                              child: const InspectorHeader(),
                            ),
                          ),
                        ],
                      ),
                    ),
                    SizedBox(width: Shape.s(18)),
                    // Right column: Timeline video bottom-edge waveform (active vs muted) + audio speaker labels.
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _sectionCaption(
                            'Timeline — Video Bottom-Edge Waveform (Active vs Muted) & Audio Speaker Toggle',
                          ),
                          DecoratedBox(
                            decoration: BoxDecoration(
                              color: WindowTokens.body,
                              border: Border.all(color: Grey.g20),
                            ),
                            child: SizedBox(
                              height: TimelineMetrics.row * rows.length,
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  SizedBox(
                                    width: 244,
                                    child: Column(
                                      children: [
                                        for (var i = 0; i < rows.length; i++)
                                          SizedBox(
                                            height: TimelineMetrics.row,
                                            child: TimelineLabelRow(
                                              index: i,
                                              depth: 0,
                                              row: rows[i],
                                              hidden:
                                                  rows[i].kind ==
                                                      LayerKind.audio &&
                                                  rows[i].audioMuted,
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
                                          ),
                                      ],
                                    ),
                                  ),
                                  Container(width: 1, color: Grey.g20),
                                  Expanded(
                                    child: CustomPaint(
                                      size: Size(
                                        420,
                                        TimelineMetrics.row * rows.length,
                                      ),
                                      painter: TimelineTracksPainter(
                                        rows: rows,
                                        viewport: viewport,
                                        fps: 30,
                                        drag: drag,
                                        rowsState: rowsState,
                                        slip: slip,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  await expectLater(
    find.byType(RepaintBoundary).first,
    matchesGoldenFile(goldenPath),
  );
}

void main() {
  if (skipUnlessEveryTest()) return;

  testWidgets('continuity inspector & timeline — dark theme', (tester) async {
    await _renderContinuityGolden(
      tester,
      light: false,
      goldenPath: 'goldens/continuity_inspector_timeline_dark.png',
    );
  });

  testWidgets('continuity inspector & timeline — light theme', (tester) async {
    await _renderContinuityGolden(
      tester,
      light: true,
      goldenPath: 'goldens/continuity_inspector_timeline_light.png',
    );
  });
}
