// Real-engine 1600x960 interactive UX dogfooding suite for core Stage / Inspector / Ease / Timeline feel:
//   1. Clicking a rotation handle without dragging never deselects the layer
//   2. Pressing near an unselected layer's corner and dragging moves it instead of accidentally resizing
//   3. Inspector Fill -> Stroke expand -> Cap/Join icon taps + labeled Dash/Gap/Offset fields
//   4. Ease Graph: local-weighted direct curve-body drag
//   5. Timeline Overview Minimap drag pan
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
    'Real-engine 1600x960 E2E dogfooding of Stage pointer lifecycle, Stroke details, Ease curve, and Timeline overview',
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
      ws.select(rectId);
      await _sync(tester, ws);

      final stageEl = find.byType(StageView);
      final stageTopLeft = tester.getTopLeft(stageEl);
      StageHandles stageHandles() => tester.state(stageEl) as StageHandles;
      double val(int id, String prop) => m.value(id, prop, 0) ?? 0.0;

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

      // 1. Clicking the rotation handle without dragging must keep the layer selected.
      final turnPt = stageTopLeft + stageHandles().handles['turn']!;
      await mouse.moveTo(turnPt);
      await tester.pump();
      await mouse.down(turnPt);
      await tester.pump();
      await mouse.up();
      await _sync(tester, ws);
      expect(
        ws.selected,
        rectId,
        reason: 'Single-clicking rotation knob must not deselect the layer',
      );

      // 2. Deselect, then press near corner 0 (slightly inside the shape) and drag:
      // must move the layer rather than hijacking into a corner resize.
      final corner0 = stageHandles().handles['corner 0']!;
      final body = stageHandles().handles['body']!;
      final insideCorner = stageTopLeft + Offset.lerp(corner0, body, 0.08)!;
      ws.select(null);
      await _sync(tester, ws);
      final sxBefore = val(rectId, 'scale_x');
      final xBefore = val(rectId, 'x');
      await mouseDrag(insideCorner, const Offset(40, 20));
      await _sync(tester, ws);
      expect(ws.selected, rectId);
      expect(
        (val(rectId, 'x') - xBefore).abs(),
        greaterThan(0.03),
        reason: 'Dragging newly selected layer must translate it',
      );
      expect(
        (val(rectId, 'scale_x') - sxBefore).abs(),
        lessThan(0.01),
        reason:
            'Dragging newly selected layer must not resize via corner handle',
      );
      await _capture(tester, '$outDir/e2e_01_clean_stage.png');

      // 3. Inspector Fill -> Stroke expand -> Cap/Join icon taps + labeled Dash/Gap/Offset fields.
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

      await tester.tap(find.byKey(const ValueKey('stroke-cap-1')));
      await tester.tap(find.byKey(const ValueKey('stroke-join-2')));
      await _sync(tester, ws);
      expect(m.word(rectId, 'cap'), 'round');
      expect(m.word(rectId, 'join'), 'bevel');
      expect(find.text('Dash'), findsOneWidget);
      expect(find.text('Gap'), findsOneWidget);
      expect(find.text('Offset'), findsOneWidget);

      // 4. Ease Graph: local-weighted direct curve-body drag.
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
      await mouseDrag(tester.getCenter(easeGraph), const Offset(-18, -32));
      await _sync(tester, ws);
      expect(m.easingOf(rectId, 'x', 0.0), isNot(equals(easeBefore)));

      // 5. Timeline Overview Minimap drag pan.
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
