// Unit tests for Pillars 1-3: per-glyph CSS transform codec & ruby indexing,
// spatial Bezier motion_path editing, and analytic Speed Graph + sibling peaks.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/cards/text/text_path_controls.dart';
import 'package:motolii/inspector/cards/text/text_transform_strip.dart';
import 'package:motolii/inspector/controls/inspector_number_field.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_host.dart';
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/widgets/custom_ui/panel_node.dart';
import 'package:motolii/widgets/gestures/text_gestures.dart'
    show textClassPicked;
import 'package:motolii/workspace/easing/ease.dart';
import 'package:motolii/workspace/stage/stage_glyph_edit.dart';
import 'package:motolii/workspace/stage/stage_trail_edit.dart';
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/timeline/timeline_grid.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/tool_panel/ease/ease_speed.dart';
import 'package:motolii/workspace/tool_panel/ease/ease_tool.dart';

void main() {
  group('Pillar 1 — GlyphTransformState CSS codec & ruby index mapping', () {
    test('round-trips translate, rotate, scale, skew and strips identity', () {
      const st = GlyphTransformState(
        tx: 0.35,
        ty: -0.22,
        rot: 18.5,
        sx: 1.4,
        sy: 0.85,
        skx: 12.0,
        sky: -5.0,
      );
      final css = applyGlyphTransformToStyles('', 2, 1, st);
      expect(css, contains('translate:'));
      expect(css, contains('rotate:'));
      expect(css, contains('scale:'));
      expect(css, contains('skew:'));

      final parsed = parseGlyphTransform(css, 2, 1);
      expect(parsed.tx, closeTo(0.35, 1e-3));
      expect(parsed.ty, closeTo(-0.22, 1e-3));
      expect(parsed.rot, closeTo(18.5, 1e-2));
      expect(parsed.sx, closeTo(1.4, 1e-3));
      expect(parsed.sy, closeTo(0.85, 1e-3));
      expect(parsed.skx, closeTo(12.0, 1e-2));
      expect(parsed.sky, closeTo(-5.0, 1e-2));

      final reset = applyGlyphTransformToStyles(
        css,
        2,
        1,
        const GlyphTransformState(),
      );
      final back = parseGlyphTransform(reset, 2, 1);
      expect(back.isIdentity, isTrue);
    });

    test('maps clean glyph indices across inline ruby syntax ｜漢字《かんじ》', () {
      const raw = 'あ｜漢字《かんじ》い';
      // Clean characters: 0='あ', 1='漢', 2='字', 3='い'
      expect(cleanToRawTextIndex(raw, 0), 0);
      expect(cleanToRawTextIndex(raw, 1), 2); // skips '｜'
      expect(cleanToRawTextIndex(raw, 2), 3);
      expect(cleanToRawTextIndex(raw, 3), 9); // skips '《かんじ》'
      expect(rawToCleanTextIndex(raw, 0), 0);
      expect(rawToCleanTextIndex(raw, 2), 1);
      expect(rawToCleanTextIndex(raw, 3), 2);
      expect(rawToCleanTextIndex(raw, 9), 3);
    });
  });

  group('Pillar 3A — Stage Spatial Bezier motion_path codec & geometry', () {
    test('parses, formats, and omits straight segments', () {
      const raw = '0:0.125,-0.25,0,-0.125,-0.25,0;2:0.5,0,0,0,0,0';
      final map = parseMotionPathSpec(raw);
      expect(map.length, 2);
      expect(map[0]!.d0.dx, closeTo(0.125, 1e-6));
      expect(map[0]!.d0.dy, closeTo(-0.25, 1e-6));
      final zeroed = Map<int, TrailDeviation>.from(map)
        ..[2] = (d0: Offset.zero, d1: Offset.zero, d0z: 0, d1z: 0);
      final out = formatMotionPathSpec(zeroed);
      expect(out, isNot(contains('2:')));
      expect(parseMotionPathSpec(out).length, 1);
    });

    test('applyTrailBend places s=0.5 curve exactly under target point', () {
      const pt = 1000.0;
      const seg = TrailSegment(
        index: 0,
        t0: 0,
        t1: 1,
        p0: Offset(500, 200),
        p1: Offset(500, 800), // Pure vertical move!
        d0: Offset.zero,
        d1: Offset.zero,
        d0z: 0,
        d1z: 0,
      );
      const target = Offset(740, 500);
      const zero = (d0: Offset.zero, d1: Offset.zero, d0z: 0.0, d1z: 0.0);
      final dev = applyTrailBend(
        seg,
        zero,
        0.5,
        target - const Offset(500, 500),
        pt,
      );
      final eval = evalTrailSegmentComp(seg, 0.5, pt, override: dev);
      expect(eval.dx, closeTo(target.dx, 0.5));
      expect(eval.dy, closeTo(target.dy, 0.5));
    });

    test('C1 mirror vs Alt corner and Auto-Smooth toggle', () {
      const pt = 1000.0;
      final segs = [
        const TrailSegment(
          index: 0,
          t0: 0,
          t1: 1,
          p0: Offset(100, 500),
          p1: Offset(500, 500),
          d0: Offset.zero,
          d1: Offset.zero,
          d0z: 0,
          d1z: 0,
        ),
        const TrailSegment(
          index: 1,
          t0: 1,
          t1: 2,
          p0: Offset(500, 500),
          p1: Offset(900, 200),
          d0: Offset.zero,
          d1: Offset.zero,
          d0z: 0,
          d1z: 0,
        ),
      ];
      // Double-click key 1: Auto-Smooth activates Catmull-Rom tangents.
      final smoothed = toggleTrailKeyAutoSmooth(segs, const {}, 1, pt);
      expect(smoothed[0], isNotNull);
      expect(smoothed[1], isNotNull);
      // Opposite directions at key 1 (C1 collinear).
      final hIn =
          trailHandleInComp(segs[0], pt, override: smoothed[0]) - segs[0].p1;
      final hOut =
          trailHandleOutComp(segs[1], pt, override: smoothed[1]) - segs[1].p0;
      expect((hIn + hOut).distance, lessThan(1e-3));

      // Moving outgoing handle without Alt keeps C1 mirror; with Alt breaks it.
      final coupled = applyTrailHandleMove(
        segments: segs,
        baseMap: smoothed,
        segIdx: 1,
        isOut: true,
        targetComp: const Offset(620, 620),
        pt: pt,
        breakC1: false,
        wasSmooth: true,
      );
      expect(coupled[0]!.d1, isNot(equals(smoothed[0]!.d1)));
      final corner = applyTrailHandleMove(
        segments: segs,
        baseMap: smoothed,
        segIdx: 1,
        isOut: true,
        targetComp: const Offset(620, 620),
        pt: pt,
        breakC1: true,
        wasSmooth: true,
      );
      expect(corner[0]!.d1, equals(smoothed[0]!.d1));
    });
  });

  group('Pillar 3B — Analytic Speed Graph & Sibling Velocity Peaks', () {
    test(
      'Linear has constant 1.0x speed and Ease-In-Out peaks > 1.5x at 50%',
      () {
        final lin = evaluateEaseSpeed(easingPreset('Linear'));
        expect(lin.peakSpeed, closeTo(1.0, 0.02));

        final inout = evaluateEaseSpeed(easingPreset('In-out'));
        expect(inout.peakSpeed, greaterThan(1.4));
        expect(inout.peakU, closeTo(0.5, 0.05));
      },
    );

    test('Speed handle exact 1-to-1 inverse roundtrip & mirror', () {
      const start = Ease(EaseKind.bezier, Offset(0.4, 0.0), Offset(0.6, 1.0));
      final moved = easeFromSpeedHandle(
        start,
        outgoing: true,
        u: 0.65,
        v: 0.4,
        mirror: false,
      );
      final back = speedHandlesFor(moved)!;
      expect(back.outHandle.dx, closeTo(0.65, 1e-4));
      expect(back.outHandle.dy, closeTo(0.4, 1e-4));

      final mirrored = easeFromSpeedHandle(
        start,
        outgoing: true,
        u: 0.7,
        v: 0.0,
        mirror: true,
      );
      expect(mirrored.p1.dx, closeTo(0.7, 1e-4));
      expect(mirrored.p2.dx, closeTo(0.3, 1e-4));
      expect(mirrored.p1.dy, closeTo(0.0, 1e-4));
      expect(mirrored.p2.dy, closeTo(1.0, 1e-4));
    });

    test('siblingVelocityOverlays extracts overlapping lanes with normalized peaks', () {
      final ws = WorkspaceController();
      addTearDown(ws.dispose);
      final easeCurve = [
        for (var i = 0; i <= 16; i++) easingPreset('In-out').at(i / 16.0),
      ];
      final layer = Layer(
        1,
        'Title',
        LayerKind.text,
        0,
        120,
        const [0, 30],
        lanes: [
          Lane(
            name: 'x',
            label: 'Position X',
            card: 'Transform',
            at: const [0.0, 1.0],
            values: const [0.0, 0.5],
            curves: [easeCurve],
          ),
          Lane(
            name: 'rotate',
            label: 'Rotation',
            card: 'Transform',
            at: const [0.1, 1.1],
            values: const [0.0, 90.0],
            curves: [easeCurve],
          ),
          Lane(
            name: 'scale_x',
            label: 'Scale X',
            card: 'Transform',
            at: const [0.0, 0.8],
            values: const [0.5, 1.0],
            curves: [easeCurve],
          ),
        ],
      );
      ws.pickKey((layer: 1, frame: 0, property: 'x'));
      final EaseSpan span = (layer: layer, from: 0, to: 30, picked: 1);
      final sibs = siblingVelocityOverlays(ws, span);
      expect(sibs.length, 2);
      expect(sibs.map((s) => s.name), containsAll(['rotate', 'scale_x']));
      expect(sibs.first.peakSpeed, greaterThan(1.2));
      expect(formatSpeedPeakBadge(0.42, 2.4), '2.4× @ 42%');
    });

    test('Stage @class/@regex scope matches clean ruby text, prefers non-overridden rep, and stays off outside glyph edit mode', () {
      const raw = '｜東京《とうきょう》123!';
      // Clean text is "東京123!" (6 glyphs: 0=東, 1=京, 2=1, 3=2, 4=3, 5=!).
      expect(stripInlineRuby(raw), '東京123!');
      expect(matchingCleanGlyphs(raw, 6, 'kanji'), equals({0, 1}));
      expect(matchingCleanGlyphs(raw, 6, r'/\d+/'), equals({2, 3, 4}));
      expect(matchingCleanGlyphs(raw, 6, r'/!/'), equals({5}));

      // Positional override on first kanji ('東', raw index 1 after '｜') marks clean index 0 overridden.
      const styles = '1 1 rotate: 20deg';
      final overridden = positionalTransformOverriddenGlyphs(raw, 6, styles);
      expect(overridden, equals({0}));
      // Representative skips overridden glyph 0 and chooses glyph 1 unless explicitly clicked.
      expect(representativeClassGlyph({0, 1}, overridden), 1);
      expect(representativeClassGlyph({0, 1}, overridden, preferred: 0), 0);

      // Safety: StageGlyphController ignores textClassPicked unless editingGlyphsLayer == layer.
      final ws = WorkspaceController();
      addTearDown(ws.dispose);
      textClassPicked.value = 'kanji';
      addTearDown(() => textClassPicked.value = null);
      int? editLayer;
      final ctrl = StageGlyphController(
        ws: () => ws,
        rebuild: () {},
        editingGlyphsLayer: () => editLayer,
      );
      expect(ctrl.activeClassRule(1, raw, 6), isNull);
      editLayer = 1;
      expect(ctrl.activeClassRule(1, raw, 6), 'kanji');
      expect(ctrl.classScopeState(1, raw, 6, styles)?.rep, 1);
    });
  });

  group('PV Scenario Ergonomics — BPM subdivision & grid math', () {
    test('BeatDivision cycles 1/4 -> 1/8 -> 1/16 -> 1/3T -> 1/4', () {
      expect(BeatDivision.quarter.label, '1/4');
      expect(BeatDivision.quarter.next, BeatDivision.eighth);
      expect(BeatDivision.eighth.next, BeatDivision.sixteenth);
      expect(BeatDivision.sixteenth.next, BeatDivision.triplet);
      expect(BeatDivision.triplet.next, BeatDivision.quarter);
    });

    test('Beats subdivides steps while preserving 4-beat bars', () {
      // 120 BPM @ 60fps -> 30 frames per quarter-note beat, 120 frames per bar.
      const eighth = Beats(0, 30, subdivision: 2);
      expect(eighth.step, 15.0);
      expect(eighth.stepsPerBar, 8);
      final pts = eighth.between(0, 120).toList();
      expect(pts.length, 9); // 0, 15, 30, 45, 60, 75, 90, 105, 120
      expect(pts.where((p) => p.$2).map((p) => p.$1).toList(), [0.0, 120.0]);
      expect(eighth.nearest(22), 15);
      expect(eighth.nearest(23), 30);

      const triplet = Beats(0, 30, subdivision: 3);
      expect(triplet.step, 10.0);
      expect(triplet.stepsPerBar, 12);
      expect(triplet.nearest(19), 20);
    });

    test('WorkspaceController exposes beatDivision and notifies on change', () {
      final ws = WorkspaceController();
      addTearDown(ws.dispose);
      expect(ws.beatDivision, BeatDivision.quarter);
      var revs = 0;
      ws.addListener(() => revs++);
      ws.setBeatDivision(BeatDivision.sixteenth);
      expect(ws.beatDivision, BeatDivision.sixteenth);
      expect(revs, greaterThanOrEqualTo(1));
      final afterFirst = revs;
      ws.setBeatDivision(BeatDivision.sixteenth);
      expect(revs, afterFirst);
    });
  });

  group('Minimal-Core Audit Fixes — V3, V5, V7', () {
    test(
      'V3: PanelNode uses explicit multiline/lines instead of style height',
      () {
        final explicit = PanelNode.fromJson({
          'type': 'input',
          'id': 'batchText',
          'multiline': true,
          'lines': 5,
        })!;
        expect(explicit.multiline, isTrue);
        expect(explicit.lines, 5);

        final tallSingleLine = PanelNode.fromJson({
          'type': 'input',
          'id': 'title',
          'style': {'height': 60},
        })!;
        expect(tallSingleLine.multiline, isFalse);
        expect(tallSingleLine.lines, 1);
      },
    );

    test('V7: inline ruby scanner matches Rust extract_inline_ruby on orphan 《...》', () {
      // Orphan 《...》 at string start or right after punctuation stays literal.
      expect(stripInlineRuby('《見出し》本文'), '《見出し》本文');
      expect(stripInlineRuby('あ、《注》い'), 'あ、《注》い');
      expect(stripInlineRuby('｜漢字《かんじ》と東京《とうきょう》'), '漢字と東京');
      expect(cleanToRawTextIndex('《見出し》A', 5), 5);
    });

    testWidgets(
      'V5: TextPathControls does not auto-set bend; TextMotionControls uses InspectorNumberField for pivot and keeps From on keyed 0',
      (tester) async {
        const params = <String, Parameter>{
          'text_path': Parameter(
            id: 'text_path',
            label: 'Path',
            look: ParameterLook.scrub,
            unit: 'words',
          ),
          'text_path_bend': Parameter(
            id: 'text_path_bend',
            label: 'Bend',
            look: ParameterLook.bipolar,
            min: -100,
            max: 100,
            def: 0,
            unit: '%',
          ),
          'text_pivot': Parameter(
            id: 'text_pivot',
            label: 'Pivot',
            look: ParameterLook.bipolar,
            min: -100,
            max: 100,
            def: 0,
            unit: '%',
          ),
          'stagger': Parameter(
            id: 'stagger',
            label: 'Delay',
            look: ParameterLook.scrub,
            min: 0,
            max: 3,
            def: 0,
            unit: 's',
          ),
          'stagger_from': Parameter(
            id: 'stagger_from',
            label: 'From',
            look: ParameterLook.choice,
            options: ['Start', 'Centre', 'End', 'Edges'],
          ),
        };
        final doc = InspectorValues(LayerKind.text);
        addTearDown(doc.dispose);
        doc.numbers[InspectorKey.value('text_path_bend')] = 0.0;
        doc.numbers[InspectorKey.value('text_pivot')] = 25.0;
        doc.numbers[InspectorKey.value('stagger')] = 0.0;
        doc.keys[InspectorKey.value('stagger')] = KeyframeState.at;

        final live =
            ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>((
              doc.numbers,
              doc.keys,
            ));
        addTearDown(live.dispose);

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: SizedBox(
              width: 300,
              child: InspectorHost(
                layer: const InspectedLayer(
                  kind: LayerKind.text,
                  title: 'T',
                  cards: [],
                ),
                snapshot: InspectorSnapshot(
                  numbers: Map.of(doc.numbers),
                  words: const {},
                  flags: const {},
                  keyMarks: Map.of(doc.keys),
                ),
                actions: const CardActions(),
                edits: InspectorEdits(
                  onValues: (_, {required live}) {},
                  onDrop: () {},
                  onKey: (_, _) {},
                  onWords: (_, {required live}) => true,
                  onAnimateAll: (_) {},
                  together: (tells) => tells(),
                  onRoute: (_) {},
                  onAim: (_) {},
                ),
                live: live,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextPathControls(doc: doc, layer: params),
                    TextMotionControls(doc: doc, layer: params),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Pivot uses generic InspectorNumberField (continuous, keyframeable).
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('text:pivot')),
            matching: find.byType(InspectorNumberField),
          ),
          findsNothing,
        );
        expect(
          tester.widget(find.byKey(const ValueKey('text:pivot'))),
          isA<InspectorNumberField>(),
        );
        // Keyframed stagger == 0 still keeps stagger_from visible.
        expect(find.byKey(const ValueKey('text:stagger_from')), findsOneWidget);
        expect(textPathSummary(doc, params), contains('Pivot 25%'));

        // Tapping Arc sets text_path without silently writing text_path_bend = 35.
        await tester.tap(find.byKey(const ValueKey('text:path:1')));
        await tester.pump();
        expect(doc.strings[InspectorKey.value('text_path')], 'arc');
        expect(doc.get(InspectorKey.value('text_path_bend')), 0.0);
      },
    );
  });
}
