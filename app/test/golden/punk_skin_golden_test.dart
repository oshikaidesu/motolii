// Golden: Swiss Punk skin (shelves/skins/punk/theme.xml + PunkForms) contact sheet & timeline.
// Run with:
//   flutter test --no-pub --dart-define=MOTOLII_RUN_EVERY_TEST=yes --update-goldens test/golden/punk_skin_golden_test.dart
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/values_card.dart';
import 'package:motolii/skin/theme.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/forms/forms.dart';
import 'package:motolii/widgets/number_field_look.dart';
import 'package:motolii/widgets/panel_header.dart';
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

String _punkThemePath() {
  for (final candidate in const [
    '../shelves/skins/punk/theme.xml',
    'shelves/skins/punk/theme.xml',
  ]) {
    if (File(candidate).existsSync()) return File(candidate).absolute.path;
  }
  throw StateError('shelves/skins/punk/theme.xml not found');
}

void _wearPunkForTest() {
  ColorTheme.load(_punkThemePath());
  addTearDown(() {
    ColorTheme.roles.value = const {};
    ColorTheme.words.value = const {};
    ColorTheme.shadeSaid.value = null;
    Grey.clearCache();
  });
}

List<double> _sample(double Function(double t) fn, [int n = 48]) => [
  for (var i = 0; i <= n; i++) fn(i / n),
];

void main() {
  if (skipUnlessEveryTest()) return;

  testWidgets('Swiss Punk — controls, ruler numbers, and inspector cards', (
    tester,
  ) async {
    _wearPunkForTest();
    tester.view.physicalSize = const Size(1560, 920);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);

    final roomCard = CardDeclaration.fromParams('Room', const [
      Parameter(
        id: 'environment_rotate',
        label: 'Turn',
        look: ParameterLook.angle,
        min: -180,
        max: 180,
        def: 0,
        unit: '°',
      ),
      Parameter(
        id: 'environment',
        label: 'Bright',
        look: ParameterLook.bar,
        min: 0,
        max: 5,
        def: 1,
        dec: 1,
        unit: '×',
      ),
    ], toneOf: () => WindowTokens.toneText);

    final roomDoc = InspectorValues(Kind.shape)
      ..numbers['v_environment_rotate'] = 42
      ..numbers['v_environment'] = 1.8;
    addTearDown(roomDoc.dispose);

    Widget sectionTag(String idx, String label) => Padding(
      padding: EdgeInsets.only(bottom: Shape.s(6)),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
            color: WindowTokens.accent,
            child: Text(
              idx,
              style: TextStyles.value(WindowTokens.onAccent)
                  .copyWith(fontSize: 9.5, fontWeight: FontWeight.w800),
            ),
          ),
          const SizedBox(width: 8),
          Text(label, style: TextStyles.name(Grey.g63, 10.5, FontWeight.w700)),
        ],
      ),
    );

    Widget numTile(
      BuildContext ctx,
      String caption,
      String val,
      double fill, {
      bool hot = false,
      bool bipolar = false,
      Color? keyDot,
    }) => Forms.worn.number(
      ctx,
      NumberSpec(
        caption: caption,
        value: Text(
          val,
          style: TextStyles.value(hot ? Grey.g100 : Grey.g95)
              .copyWith(fontSize: 13, fontWeight: FontWeight.w700),
        ),
        width: 156,
        height: 46,
        fillColor: Grey.g15,
        borderColor: Grey.g26,
        rangeColor: WindowTokens.accent,
        fill: fill,
        zeroAt: 0.5,
        bipolar: bipolar,
        hot: hot,
        live: hot,
        keyDot: keyDot,
      ),
    );

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Overlay(
          initialEntries: [
            OverlayEntry(
              builder: (ctx) => ColoredBox(
                color: WindowTokens.ground,
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      PanelHeader(
                        'MOTOLII // SWISS PUNK',
                        trailing: [
                          Forms.worn.segment(
                            ctx,
                            ChoiceSpec(
                              labels: const ['2D', '2.5D', '3D'],
                              selected: 2,
                              onSelect: (_) {},
                            ),
                          ),
                          const SizedBox(width: 10),
                          Forms.worn.action(ctx, ActionSpec('Render', () {})),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Expanded(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // Left column: core Swiss Punk form controls
                            Expanded(
                              flex: 11,
                              child: Container(
                                color: WindowTokens.body,
                                padding: const EdgeInsets.all(14),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    sectionTag('01', 'Actions & Switches'),
                                    Wrap(
                                      spacing: 8,
                                      runSpacing: 8,
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      children: [
                                        Forms.worn.action(
                                          ctx,
                                          ActionSpec('Export MP4', () {}),
                                        ),
                                        Forms.worn.action(
                                          ctx,
                                          const ActionSpec('Disabled', null),
                                        ),
                                        Forms.worn.onOff(
                                          ctx,
                                          SwitchSpec(
                                            on: true,
                                            onChanged: (_) {},
                                          ),
                                        ),
                                        Forms.worn.onOff(
                                          ctx,
                                          SwitchSpec(
                                            on: false,
                                            onChanged: (_) {},
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 16),
                                    sectionTag('02', 'Segments & Flags'),
                                    Wrap(
                                      spacing: 10,
                                      runSpacing: 8,
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      children: [
                                        Forms.worn.segment(
                                          ctx,
                                          ChoiceSpec(
                                            labels: const [
                                              'Draft',
                                              'Half',
                                              'Full',
                                            ],
                                            selected: 1,
                                            onSelect: (_) {},
                                          ),
                                        ),
                                        Forms.worn.flag(
                                          ctx,
                                          FlagSpec(
                                            label: 'Motion Blur',
                                            on: true,
                                            onTap: () {},
                                          ),
                                        ),
                                        Forms.worn.flag(
                                          ctx,
                                          FlagSpec(
                                            label: 'Alpha Grid',
                                            on: false,
                                            onTap: () {},
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 16),
                                    sectionTag('03', 'Index Filter Chips'),
                                    Forms.worn.chips(
                                      ctx,
                                      ChipsSpec(
                                        chips: const [
                                          ('All', 48),
                                          ('#shader', 19),
                                          ('#p5js', 12),
                                          ('#cavalry', 9),
                                          ('#ae', 8),
                                        ],
                                        active: '#shader',
                                        onPick: (_) {},
                                      ),
                                    ),
                                    const SizedBox(height: 16),
                                    sectionTag('04', 'Datasheet Number Fields'),
                                    Builder(
                                      builder: (_) => Wrap(
                                        spacing: 8,
                                        runSpacing: 8,
                                        children: [
                                          SizedBox(
                                            width: 164,
                                            child: numTile(
                                              ctx,
                                              'POSITION X',
                                              '960.0 px',
                                              0.62,
                                              bipolar: true,
                                              keyDot: Accent.key,
                                            ),
                                          ),
                                          SizedBox(
                                            width: 164,
                                            child: numTile(
                                              ctx,
                                              'ROTATION Z',
                                              '-24.5°',
                                              0.35,
                                              bipolar: true,
                                              hot: true,
                                              keyDot: Accent.key,
                                            ),
                                          ),
                                          SizedBox(
                                            width: 164,
                                            child: numTile(
                                              ctx,
                                              'OPACITY',
                                              '84 %',
                                              0.84,
                                            ),
                                          ),
                                          SizedBox(
                                            width: 164,
                                            child: numTile(
                                              ctx,
                                              'BLOOM',
                                              '1.42 ×',
                                              0.48,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(height: 16),
                                    sectionTag('05', 'Pane Tab Marks'),
                                    Row(
                                      children: [
                                        for (final (label, sel) in const [
                                          ('Inspector', true),
                                          ('Shelf', false),
                                          ('Nodes', false),
                                        ]) ...[
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 8,
                                              vertical: 5,
                                            ),
                                            decoration: BoxDecoration(
                                              color: sel ? Grey.g20 : Grey.g07,
                                              border: Border.all(
                                                color: sel
                                                    ? Grey.g95
                                                    : Grey.g26,
                                              ),
                                            ),
                                            child: Forms.worn.paneMark(
                                              ctx,
                                              selected: sel,
                                              mark: Text(
                                                label,
                                                style: TextStyles.name(
                                                  sel ? Grey.g95 : Grey.g63,
                                                  11,
                                                  sel
                                                      ? FontWeight.w800
                                                      : FontWeight.w500,
                                                ),
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 6),
                                        ],
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            // Right column: live Inspector cards (custom + ValuesCard)
                            Expanded(
                              flex: 10,
                              child: Container(
                                color: WindowTokens.body,
                                padding: const EdgeInsets.all(14),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    sectionTag('06', 'Inspector Cards'),
                                    Forms.worn.card(
                                      ctx,
                                      CardSpec(
                                        title: 'Transform',
                                        tone: WindowTokens.toneShape,
                                        open: true,
                                        onToggle: () {},
                                        body: [
                                          Row(
                                            children: [
                                              Expanded(
                                                child: numTile(
                                                  ctx,
                                                  'SCALE',
                                                  '112.0 %',
                                                  0.56,
                                                ),
                                              ),
                                              const SizedBox(width: 6),
                                              Expanded(
                                                child: numTile(
                                                  ctx,
                                                  'SKEW',
                                                  '14.0°',
                                                  0.72,
                                                  bipolar: true,
                                                  hot: true,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ],
                                        own: const SizedBox.shrink(),
                                      ),
                                    ),
                                    const SizedBox(height: 10),
                                    Forms.worn.card(
                                      ctx,
                                      CardSpec(
                                        title: 'Chromatic Aberration',
                                        tone: WindowTokens.toneImage,
                                        open: false,
                                        onToggle: () {},
                                        body: const [],
                                        own: const SizedBox.shrink(),
                                      ),
                                    ),
                                    const SizedBox(height: 10),
                                    InspectorScope(
                                      doc: roomDoc,
                                      tick: 0,
                                      child: ValuesCard(roomCard),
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
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(ColoredBox).first,
      matchesGoldenFile('goldens/punk_controls_and_cards.png'),
    );
  });

  testWidgets('Swiss Punk — timeline with inverted index blocks and 0px bars', (
    tester,
  ) async {
    _wearPunkForTest();
    tester.view.physicalSize = const Size(1560, 480);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);

    final ws = WorkspaceController();
    addTearDown(ws.dispose);
    ws.layers.addAll([
      Layer(1, 'Master Comp', LayerKind.group, 5, 175, const [15, 120]),
      Layer(2, 'Basel Headline', LayerKind.text, 10, 140, const [
        20,
        85,
      ], parent: 1),
      Layer(3, 'Red Signal Bar', LayerKind.shape, 25, 165, const [
        30,
        95,
        150,
      ], parent: 1),
      Layer(4, 'Halftone Plate', LayerKind.image, 40, 170, const [
        60,
      ], parent: 1),
      Layer(
        5,
        'Spark Field',
        LayerKind.particles,
        55,
        160,
        const [],
        parent: 1,
      ),
      Layer(6, '3D Camera Rig', LayerKind.camera, 0, 180, const [10, 110]),
      Layer(7, 'Kick & Sub Hit', LayerKind.audio, 20, 155, const []),
    ]);
    ws.turnGroup(1);

    final easeOut = _sample(
      (t) => t == 1 ? 1.0 : (1 - math.pow(2, -8 * t)).toDouble(),
    );

    final viewport = TimelineViewport(() => 180)
      ..layout(trackWidth: 500, rowsHeight: 220, rows: 7);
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

    final baseDrawn = rowsState.layOut();
    final drawn = [
      for (final r in baseDrawn)
        if (r.id == 3)
          TimelineRow(
            id: r.id,
            name: r.name,
            kind: r.kind,
            inF: r.inF,
            outF: r.outF,
            keys: r.keys,
            picked: const {95},
            selected: true,
            stretches: [
              (from: 30, to: 95, way: 'ease_out', shape: easeOut),
              (from: 95, to: 150, way: 'ease_out', shape: easeOut),
            ],
          )
        else
          r,
    ];

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: RepaintBoundary(
          child: ColoredBox(
            color: WindowTokens.ground,
            child: SizedBox(
              width: 780,
              height: TimelineMetrics.row * drawn.length + WindowTokens.header,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  PanelHeader(
                    'TIMELINE // 00:03:05',
                    trailing: [
                      Text(
                        '30.00 FPS',
                        style: TextStyles.value(WindowTokens.accent)
                            .copyWith(fontWeight: FontWeight.w800),
                      ),
                    ],
                  ),
                  Expanded(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SizedBox(
                          width: 280,
                          child: Column(
                            children: [
                              for (var i = 0; i < drawn.length; i++)
                                SizedBox(
                                  height: TimelineMetrics.row,
                                  child: TimelineLabelRow(
                                    index: rowsState.order[i].layer,
                                    depth: ws.depth(
                                      ws.layers[rowsState.order[i].layer],
                                    ),
                                    row: drawn[i],
                                    hidden: false,
                                    solo: false,
                                    lanes: drawn[i].kind == LayerKind.group
                                        ? ws.groupOpen(drawn[i].id)
                                        : null,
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
                        ColoredBox(
                          color: Grey.g26,
                          child: const SizedBox(width: 1),
                        ),
                        Expanded(
                          child: CustomPaint(
                            size: Size(499, TimelineMetrics.row * drawn.length),
                            painter: TimelineTracksPainter(
                              rows: drawn,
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
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(RepaintBoundary),
      matchesGoldenFile('goldens/punk_timeline_workspace.png'),
    );
  });
}
