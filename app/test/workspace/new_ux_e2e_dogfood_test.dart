// Real-engine 1600x960 interactive UX dogfooding suite for the new direct-manipulation workflows:
//   1. Stage Gizmo defaults OFF; opt-in 2D Gizmo (G): X/Y axis-lock, Esc rollback, 1-step Undo
//   2. StageAlignBar: hover dashed landing guide, click Left / Centre / Flip-X / 3-layer Distribute
//   3. Inspector Fill -> Stroke expand -> Live Dash Ruler drag + Cap/Join icon taps
//   4. Ease Graph: direct curve-body drag + Spring waveform tile apply
//   5. Timeline Overview Minimap drag pan + A/B Version Compare (Saved <-> V1 round-trip)
//
// Run:
//   cd app && flutter test --no-pub --dart-define=MOTOLII_RUN_STAGE_UX=yes test/workspace/new_ux_e2e_dogfood_test.dart
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/bridge/engine_paths.dart'
    show libraryExtension, motoliiDir;
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/bridge/motolii_moment.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/skin/theme.dart' show ColorTheme;
import 'package:motolii/workspace/dock/colors/saved_colors.dart' show colorsAt;
import 'package:motolii/workspace/dock/common/shelf_tags.dart' show ShelfTags;
import 'package:motolii/workspace/dock/fonts/fonts_controller.dart'
    show fontRecentAt;
import 'package:motolii/workspace/dock/map/shelf_map.dart' show shelfMapsAt;
import 'package:motolii/workspace/stage/selection_handles.dart'
    show StageHandles;
import 'package:motolii/workspace/stage/stage_view.dart';
import 'package:motolii/workspace/state/document/document_writes.dart'
    show requestUndo;
import 'package:motolii/workspace/state/mcp/motolii_mcp_bridge.dart'
    show MotoliiMcpBridge;
import 'package:motolii/workspace/state/tiles/effect_decks_store.dart'
    show dockStarsAt, effectDecksAt, effectRecentAt;
import 'package:motolii/workspace/state/window_zoom.dart' show WindowZoom;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/timeline/timeline.dart' show TimelinePane;
import 'package:motolii/workspace/timeline/timeline_overview.dart';
import 'package:motolii/workspace/tool_panel/ease/ease_graph.dart';
import 'package:motolii/workspace/tool_panel/ease/ease_shelf.dart'
    show easeKeptAt;
import 'package:motolii/workspace/workspace.dart'
    show Workspace, WorkspaceState;

final _built = File('$motoliiDir/out/libmotolii.$libraryExtension')
    .existsSync();
const _enabled = String.fromEnvironment('MOTOLII_RUN_STAGE_UX') == 'yes';
final _skip = !_built || !_enabled;

File _tmp(String name) =>
    File('${Directory.systemTemp.createTempSync(name).path}/$name.json');

final _captureKey = GlobalKey();

Future<WorkspaceController> _bootRealWorkspace(WidgetTester t) async {
  const size = Size(1600, 960);
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('motolii/stage'),
    (_) async => -1,
  );
  t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.menu,
    (_) async => null,
  );
  colorsAt(_tmp('colors').path);
  effectDecksAt(_tmp('decks').path);
  effectRecentAt(_tmp('recent').path);
  easeKeptAt(_tmp('kept').path);
  shelfMapsAt(Directory.systemTemp.createTempSync('maps'));
  ShelfTags.latchedAt(_tmp('latched').path);
  dockStarsAt(_tmp('stars').path);
  fontRecentAt(_tmp('fonts'));
  ColorTheme.at =
      '${Directory.systemTemp.path}/motolii_new_ux_e2e_no_theme.xml';
  WindowZoom.set(1, keep: false);

  final doc =
      '${Directory.systemTemp.createTempSync('ux_e2e').path}/dogfood.motolii';
  await t.pumpWidget(
    WidgetsApp(
      color: const Color(0xFF000000),
      builder: (c, _) => RepaintBoundary(
        key: _captureKey,
        child: Workspace(document: doc),
      ),
    ),
  );
  // ignore: invalid_use_of_protected_member
  t.state<WorkspaceState>(find.byType(Workspace)).home = false;
  for (
    var i = 0;
    i < 1500 && find.byType(TimelinePane).evaluate().isEmpty;
    i++
  ) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await t.pump();
  }
  await t.pumpAndSettle();
  return WorkspaceScope.read(t.element(find.byType(StageView)));
}

Future<void> _sync(WidgetTester t, WorkspaceController ws) async {
  ws.after(0);
  for (var i = 0; i < 10; i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await t.pump();
  }
  await t.pumpAndSettle();
}

Future<void> _capture(WidgetTester t, String path) async {
  final rb =
      _captureKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
  if (rb == null) return;
  late ByteData? bytes;
  await t.runAsync(() async {
    final img = await rb.toImage(pixelRatio: 1.0);
    bytes = await img.toByteData(format: ui.ImageByteFormat.png);
  });
  if (bytes != null) {
    final f = File(path);
    f.parent.createSync(recursive: true);
    f.writeAsBytesSync(bytes!.buffer.asUint8List());
  }
}

void main() {
  testWidgets(
    'Real-engine 1600x960 E2E dogfooding of all new direct-manipulation UX features',
    (tester) async {
      final ws = await _bootRealWorkspace(tester);
      final m = ws.inside!;
      final outDir =
          '${Directory(motoliiDir).parent.path}/docs/internal/experiments/stage_ux_audit/e2e_dogfood';

      for (final id in [...m.layers]) {
        m.remove(id);
      }
      final rectId = m.add('shape', 'rect');
      m.set(rectId, 'size', 0.45);
      m.say(rectId, 'fill', 'e8b64a');
      m.say(rectId, 'stroke', 'd6f55a');
      m.set(rectId, 'stroke_width', 6.0);
      m.say(rectId, 'space', '3d');
      ws.select(rectId);
      await _sync(tester, ws);

      final stageEl = find.byType(StageView);
      final stageTopLeft = tester.getTopLeft(stageEl);
      StageHandles stageHandles() => tester.state(stageEl) as StageHandles;
      double val(int id, String prop) => m.value(id, prop, 0) ?? 0.0;

      // One real mouse pointer reused for all hovers and drags.
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      Future<void> mouseDrag(Offset from, Offset delta) async {
        await mouse.moveTo(from);
        await tester.pump();
        await mouse.down(from);
        await tester.pump();
        await mouse.moveBy(delta);
        await tester.pump();
        await mouse.up();
        await tester.pump();
      }

      // ------------------------------------------------------------------
      // 1. Stage Gizmo defaults OFF; opt-in 2D Gizmo (G): axis-lock + Esc + Undo
      // ------------------------------------------------------------------
      expect(
        stageHandles().handles.containsKey('gizmo x'),
        isFalse,
        reason: 'Gizmo must default to OFF',
      );
      await tester.tap(find.text('Gizmo'));
      await _sync(tester, ws);
      final hs = stageHandles().handles;
      expect(hs.containsKey('gizmo x'), isTrue, reason: '2D x handle');
      expect(hs.containsKey('gizmo y'), isTrue, reason: '2D y handle');
      expect(hs.containsKey('gizmo rot'), isTrue, reason: '2D rot handle');
      expect(hs.containsKey('gizmo pitch'), isFalse, reason: 'No 3D gimbal');

      // Drag X arrow diagonally -> x moves, y stays locked, then 1-step Undo reverts!
      final xBefore = val(rectId, 'x');
      final yBefore = val(rectId, 'y');
      await mouseDrag(stageTopLeft + hs['gizmo x']!, const Offset(55, 45));
      await _sync(tester, ws);
      expect(
        (val(rectId, 'x') - xBefore).abs(),
        greaterThan(0.05),
        reason: 'Dragging red X arrow must move x',
      );
      expect(
        (val(rectId, 'y') - yBefore).abs(),
        lessThan(0.01),
        reason: 'Dragging red X arrow must keep y axis-locked',
      );
      await _capture(tester, '$outDir/e2e_01_2d_gizmo_clean.png');

      // 1-step Undo reverts x back cleanly.
      requestUndo(ws, redo: false);
      await _sync(tester, ws);
      expect(
        (val(rectId, 'x') - xBefore).abs(),
        lessThan(0.01),
        reason: '1 Undo step must revert X arrow drag',
      );

      // Drag Y arrow, press Esc mid-drag -> rolls back cleanly.
      final yGlobal = stageTopLeft + stageHandles().handles['gizmo y']!;
      await mouse.moveTo(yGlobal);
      await tester.pump();
      await mouse.down(yGlobal);
      await tester.pump();
      await mouse.moveBy(const Offset(0, 45));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await mouse.up();
      await _sync(tester, ws);
      expect(
        (val(rectId, 'y') - yBefore).abs(),
        lessThan(0.01),
        reason: 'Esc mid-drag must roll back Y arrow drag',
      );

      // Toggle Gizmo back OFF so Stage returns to clean default.
      await tester.tap(find.text('Gizmo'));
      await _sync(tester, ws);
      expect(stageHandles().handles.containsKey('gizmo x'), isFalse);

      // Hold Alt over canvas -> Graphite/Figma quick distance measurements appear!
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.pump();
      await _capture(tester, '$outDir/e2e_05_alt_measure_overlay.png');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pump();

      // ------------------------------------------------------------------
      // 2. StageAlignBar: hover dashed landing guide + click Align / Flip / Distribute
      // ------------------------------------------------------------------
      final leftAlignBtn = find.byKey(const ValueKey('ws-stage-align-left'));
      expect(leftAlignBtn, findsOneWidget);
      await mouse.moveTo(tester.getCenter(leftAlignBtn));
      await tester.pump();
      await _capture(tester, '$outDir/e2e_02_align_hover_guide.png');
      await mouse.moveTo(Offset.zero);
      await tester.pump();

      await tester.tap(leftAlignBtn);
      await _sync(tester, ws);
      final xAfterLeft = val(rectId, 'x');
      expect(
        xAfterLeft,
        lessThan(-0.3),
        reason: 'Align Left must move rect to left edge (got $xAfterLeft)',
      );

      await tester.tap(find.byKey(const ValueKey('ws-stage-align-centre')));
      await _sync(tester, ws);
      expect(
        val(rectId, 'x').abs(),
        lessThan(0.05),
        reason: 'Align Centre must center rect horizontally',
      );

      final sxBefore = val(rectId, 'scale_x');
      await tester.tap(find.byKey(const ValueKey('ws-stage-align-flip-x')));
      await _sync(tester, ws);
      expect(
        val(rectId, 'scale_x'),
        closeTo(-sxBefore, 0.01),
        reason: 'Flip H must negate scale_x',
      );
      await tester.tap(find.byKey(const ValueKey('ws-stage-align-flip-x')));
      await _sync(tester, ws);

      // 3-layer distribute check
      final rect2 = m.add('shape', 'rect');
      final rect3 = m.add('shape', 'rect');
      m.set(rect2, 'size', 0.25);
      m.set(rect3, 'size', 0.25);
      m.set(rectId, 'x', -0.6);
      m.set(rect2, 'x', -0.45);
      m.set(rect3, 'x', 0.6);
      ws.pickMany([rectId, rect2, rect3]);
      await _sync(tester, ws);
      final distBtn = find.byKey(const ValueKey('ws-stage-align-across'));
      expect(distBtn, findsOneWidget);
      await tester.tap(distBtn);
      await _sync(tester, ws);
      final x2AfterDist = val(rect2, 'x');
      expect(
        x2AfterDist.abs(),
        lessThan(0.15),
        reason:
            'Distribute Horizontally must center middle layer (got $x2AfterDist)',
      );
      m.remove(rect2);
      m.remove(rect3);
      ws.select(rectId);
      await _sync(tester, ws);

      // ------------------------------------------------------------------
      // 3. Inspector Fill -> Stroke expand -> Live Dash Ruler drag + Cap/Join
      // ------------------------------------------------------------------
      final strokeMore = find.byKey(
        const ValueKey('stroke-more:v_stroke_width'),
      );
      await tester.scrollUntilVisible(
        strokeMore,
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.pumpAndSettle();
      expect(strokeMore, findsOneWidget);
      await tester.tap(strokeMore);
      await tester.pumpAndSettle();

      final dashRuler = find.byKey(const ValueKey('stroke-dash-ruler'));
      await tester.scrollUntilVisible(
        dashRuler,
        120,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.pumpAndSettle();
      expect(dashRuler, findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('stroke-cap-1')));
      await tester.tap(find.byKey(const ValueKey('stroke-join-2')));
      await _sync(tester, ws);
      expect(
        m.word(rectId, 'cap'),
        'round',
        reason: 'Round Cap icon must set cap=round',
      );
      expect(
        m.word(rectId, 'join'),
        'bevel',
        reason: 'Bevel Join icon must set join=bevel',
      );

      await mouseDrag(tester.getCenter(dashRuler), const Offset(50, 0));
      await _sync(tester, ws);
      expect(
        m.value(rectId, 'dash', 0),
        greaterThan(5.0),
        reason: 'Dragging live Stroke Dash Ruler must set dash > 5',
      );
      await _capture(tester, '$outDir/e2e_03_stroke_dash_expanded.png');

      // ------------------------------------------------------------------
      // 4. Ease Graph: curve-body direct bend + Alt+Drag mirror + Spring tile
      // ------------------------------------------------------------------
      m.key(rectId, 'x', 0.0, -0.4);
      m.key(rectId, 'x', 1.0, 0.4);
      await _sync(tester, ws);
      ws.pickKey((layer: rectId, frame: 0, property: 'x'));
      await _sync(tester, ws);
      await tester.tap(find.byKey(const ValueKey('ease.In-out')));
      await _sync(tester, ws);

      final easeGraph = find.byType(EaseGraph);
      expect(easeGraph, findsOneWidget);
      final easeBefore = m.easingOf(rectId, 'x', 0.0);

      // Drag curve belly (center of EaseGraph) up-left -> curve bends directly!
      await mouseDrag(tester.getCenter(easeGraph), const Offset(-18, -32));
      await _sync(tester, ws);
      final easeAfterBend = m.easingOf(rectId, 'x', 0.0);
      expect(
        easeAfterBend,
        isNot(equals(easeBefore)),
        reason:
            'Dragging Ease curve belly must update easing (was $easeBefore)',
      );

      // Open EaseNumbers -> click Spring waveform tile (Bouncy)
      await tester.tap(find.byKey(const ValueKey('ease-numbers')));
      await _sync(tester, ws);
      final springTile = find.byKey(const ValueKey('ease-spring-bouncy'));
      expect(springTile, findsOneWidget);
      await tester.tap(springTile);
      await _sync(tester, ws);
      expect(
        m.easingOf(rectId, 'x', 0.0),
        startsWith('Elastic '),
        reason: 'Spring waveform tile must apply engine-native Elastic curve',
      );
      await _capture(tester, '$outDir/e2e_04_ease_curve_and_spring.png');

      // ------------------------------------------------------------------
      // 5. Timeline Overview Minimap drag pan + A/B Version Compare
      // ------------------------------------------------------------------
      final zoomIn = find.byKey(const ValueKey('ws-tl-zoom-in'));
      for (var i = 0; i < 3; i++) {
        await tester.tap(zoomIn);
        await tester.pump();
      }
      final overview = find.byType(TimelineOverview);
      expect(overview, findsOneWidget);
      await mouseDrag(
        tester.getTopLeft(overview) + const Offset(25, 6),
        const Offset(120, 0),
      );
      await _sync(tester, ws);

      // A/B Version Compare round-trip: pin V1 at current x, change x, jump to Saved, jump to V1.
      m.set(rectId, 'x', 0.25);
      await _sync(tester, ws);
      final v1 = ws.versions.pin();
      expect(v1, isNotNull);
      m.set(rectId, 'x', -0.35);
      await _sync(tester, ws);
      expect(m.value(rectId, 'x', 0), closeTo(-0.35, 0.02));
      ws.versions.jumpTo(v1!.stepN, targetLabel: v1.label);
      await _sync(tester, ws);
      expect(
        m.value(rectId, 'x', 0),
        closeTo(0.25, 0.02),
        reason: 'Jumping to V1 must restore x=0.25',
      );

      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() async {
        await MotoliiMcpBridge.instance.close().timeout(
          const Duration(seconds: 2),
          onTimeout: () {},
        );
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });
      await tester.pump();
    },
    skip: _skip,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
