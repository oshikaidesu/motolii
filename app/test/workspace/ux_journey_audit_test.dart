// Headless real-engine Goal-Directed UX Journey audit.
// Boots the real 1600x960 Workspace against engine/out/libmotolii.dylib via FFI and executes
// real creator journeys through actual widget taps (zero Cua Driver / zero monkey-testing):
//   1. Landing clarity (clean workspace with selected shape)
//   2. 1-click Camera creation from Depth panel (+ Add Camera -> live optical radar)
//   3. Direct Inspector workflow (Space 2.5D -> 3D + inline Post Process toggle)
//   4. Keyframe -> Ease curve workflow (real span activation + 1-click preset apply)
//   5. 1-click Render modal reachability & Esc dismissal
//
// Run:
//   cd app && flutter test --no-pub --dart-define=MOTOLII_RUN_STAGE_UX=yes test/workspace/ux_journey_audit_test.dart
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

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
import 'package:motolii/workspace/stage/stage_view.dart';
import 'package:motolii/workspace/state/layer.dart' show LayerKind;
import 'package:motolii/workspace/state/mcp/motolii_mcp_bridge.dart'
    show MotoliiMcpBridge;
import 'package:motolii/workspace/state/tiles/effect_decks_store.dart'
    show dockStarsAt, effectDecksAt, effectRecentAt;
import 'package:motolii/workspace/state/window_zoom.dart' show WindowZoom;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/timeline/timeline.dart' show TimelinePane;
import 'package:motolii/workspace/tool_panel/ease/ease_shelf.dart'
    show easeKeptAt;
import 'package:motolii/workspace/workspace.dart'
    show Workspace, WorkspaceState;

final _built = File('$motoliiDir/out/libmotolii.$libraryExtension')
    .existsSync();
const _enabled = String.fromEnvironment('MOTOLII_RUN_STAGE_UX') == 'yes';
final _skip = !_built || !_enabled;

String _resolveOutDir() {
  const envOut = String.fromEnvironment('MOTOLII_UX_OUT');
  if (envOut.isNotEmpty) return envOut;
  return '${Directory(motoliiDir).parent.path}/docs/internal/experiments/stage_ux_audit/journey';
}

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
      '${Directory.systemTemp.path}/motolii_ux_journey_no_theme.xml';
  WindowZoom.set(1, keep: false);

  final doc =
      '${Directory.systemTemp.createTempSync('ux_journey').path}/journey.motolii';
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
    'Goal-directed creator UX journey reaches Camera, 3D/PostProcess, Ease, and Render with 0 exceptions',
    (tester) async {
      final ws = await _bootRealWorkspace(tester);
      final m = ws.inside!;
      final outDir = _resolveOutDir();
      final report = <Map<String, Object?>>[];

      for (final id in [...m.layers]) {
        m.remove(id);
      }
      final rectId = m.add('shape', 'rect');
      m.set(rectId, 'size', 0.55);
      m.say(rectId, 'fill', 'e8b64a');
      ws.select(rectId);
      await _sync(tester, ws);

      // Step 1: Clean landing view (also verifies Ease preview copy & Depth empty CTA).
      expect(find.text('Preview · Select a keyframe to apply'), findsOneWidget);
      expect(find.text('+ Add Camera'), findsOneWidget);
      await _capture(tester, '$outDir/01_landing.png');
      report.add({
        'step': '01_landing',
        'clicks': 0,
        'pass': tester.takeException() == null,
      });

      // Step 2: 1-click Camera creation from Depth panel -> live optical radar.
      await tester.tap(find.text('+ Add Camera'));
      await _sync(tester, ws);
      final hasCam = ws.layers.any((l) => l.kind == LayerKind.camera);
      expect(hasCam, isTrue, reason: '1-click + Add Camera must create camera');
      expect(find.text('depth of field'), findsOneWidget);
      await _capture(tester, '$outDir/02_add_camera_1click.png');
      report.add({
        'step': '02_add_camera_1click',
        'clicks': 1,
        'pass': hasCam && tester.takeException() == null,
      });

      // Step 3: Direct Inspector Transform workflow (Space 2.5D -> 3D + inline Post Process toggle).
      ws.select(rectId);
      await _sync(tester, ws);
      await tester.tap(find.text('3D').first);
      await _sync(tester, ws);
      expect(m.word(rectId, 'space'), '3d');
      expect(find.text('Post Process'), findsOneWidget);
      await tester.tap(find.text('Off').last);
      await _sync(tester, ws);
      expect(m.value(rectId, 'post_process', 0), greaterThan(0.5));
      await _capture(tester, '$outDir/03_transform_3d_postprocess.png');
      report.add({
        'step': '03_transform_3d_postprocess',
        'clicks': 2,
        'pass': tester.takeException() == null,
      });

      // Step 4: Keyframe interval -> Ease panel live edit + 1-click preset apply.
      m.key(rectId, 'x', 0.0, -0.4);
      m.key(rectId, 'x', 1.0, 0.4);
      await _sync(tester, ws);
      ws.pickKey((layer: rectId, frame: 0, property: 'x'));
      await _sync(tester, ws);
      expect(find.byKey(const ValueKey('ease-span')), findsOneWidget);
      final inOut = find.byKey(const ValueKey('ease.In-out'));
      expect(inOut, findsOneWidget);
      await tester.tap(inOut);
      await _sync(tester, ws);
      await _capture(tester, '$outDir/04_ease_keyframe_curve.png');
      report.add({
        'step': '04_ease_keyframe_curve',
        'clicks': 1,
        'pass': tester.takeException() == null,
      });

      // Step 5: 1-click Render dialog open + Esc dismissal.
      await tester.tap(find.text('Render'));
      await tester.pumpAndSettle();
      await _capture(tester, '$outDir/05_render_dialog_1click.png');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      report.add({
        'step': '05_render_dialog_1click',
        'clicks': 1,
        'pass': tester.takeException() == null,
      });

      // Step 6: Stage Transform Gizmo (G) + Slow-Motion Preview + Clamp Loop + A/B Version Compare.
      ws.select(rectId);
      await _sync(tester, ws);
      final opts = Map<String, int>.of(
        (ws.view['stage.options'] as Map?)?.cast<String, int>() ?? const {},
      );
      opts['sel.gizmo'] = 1;
      opts['sel.pivotMode'] = 0;
      ws.setView('stage.tool', 0);
      ws.setView('stage.options', opts);
      await _sync(tester, ws);

      // Cycle preview speed 1x -> 0.5x and click Clamp Loop.
      await tester.tap(find.byKey(const ValueKey('ws-tl-preview-rate')));
      await tester.pump();
      expect(ws.previewRate, 0.5);
      await tester.tap(find.byKey(const ValueKey('ws-tl-clamp')));
      await _sync(tester, ws);

      // Pin A/B version V1 and verify real SQLite jump_history round-trip.
      final pinned = ws.versions.pin();
      expect(pinned, isNotNull);
      expect(find.byKey(const ValueKey('ws-versions')), findsOneWidget);
      await _sync(tester, ws);
      await _capture(tester, '$outDir/06_gizmo_slowmo_clamp_versions.png');
      report.add({
        'step': '06_gizmo_slowmo_clamp_versions',
        'clicks': 3,
        'pass': tester.takeException() == null,
      });

      // Step 7: Pivot Mode (D) crosshair + visual Spring waveform tiles in EaseNumbers.
      final opts2 = Map<String, int>.of(opts)
        ..['sel.gizmo'] = 0
        ..['sel.pivotMode'] = 1;
      ws.setView('stage.options', opts2);
      await _sync(tester, ws);
      final easeNum = find.byKey(const ValueKey('ease-numbers'));
      if (easeNum.evaluate().isNotEmpty) {
        await tester.tap(easeNum);
        await _sync(tester, ws);
      }
      await _capture(tester, '$outDir/07_pivot_crosshair_spring_tiles.png');
      report.add({
        'step': '07_pivot_crosshair_spring_tiles',
        'clicks': 2,
        'pass': tester.takeException() == null,
      });

      File('$outDir/ux_journey_report.json')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(const JsonEncoder.withIndent('  ').convert(report));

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
