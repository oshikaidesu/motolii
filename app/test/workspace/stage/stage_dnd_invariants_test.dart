// Headless real-engine Stage D&D & UX invariant audit harness.
// Boots the real Workspace connected to engine/out/libmotolii.dylib via FFI (no Cua Driver / no window focus),
// drives real pointer gestures over StageView across camera focal lengths, Z depths, camera orbits, 3D rotations,
// 3D solid cubes, viewport zoom, rotated/scaled Null parents, corner resizes, hit tests, and Esc cancel round-trips,
// and measures exact cursor-to-layer projection drift in pixels while capturing a full 1600x960 Workspace screenshot.
//
// Run audit (prints full matrix + writes JSON & 1600x960 workspace screenshot):
//   cd app && flutter test --no-pub --dart-define=MOTOLII_RUN_STAGE_UX=yes --dart-define=MOTOLII_AUDIT_ONLY=yes test/workspace/stage/stage_dnd_invariants_test.dart
//
// Run strict CI-style assertion (fails if any invariant drifts > threshold):
//   cd app && flutter test --no-pub --dart-define=MOTOLII_RUN_STAGE_UX=yes test/workspace/stage/stage_dnd_invariants_test.dart
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/bridge/engine_paths.dart'
    show libraryExtension, motoliiDir;
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/skin/theme.dart' show ColorTheme;
import 'package:motolii/storage/project/saved_colors_file.dart' show colorsAt;
import 'package:motolii/storage/shelf/shelf_tags.dart' show ShelfTags;
import 'package:motolii/storage/fonts/font_recent.dart' show fontRecentAt;
import 'package:motolii/storage/shelf/map_cache.dart' show shelfMapsAt;
import 'package:motolii/workspace/stage/stage_tokens.dart';
import 'package:motolii/workspace/stage/stage_view.dart';
import 'package:motolii/workspace/stage/stage_viewport.dart';
import 'package:motolii/workspace/state/stage/art_scene.dart';
import 'package:motolii/workspace/state/extensions/mcp/motolii_mcp_bridge.dart'
    show MotoliiMcpBridge;
import 'package:motolii/workspace/state/stage/stage_service.dart';
import 'package:motolii/workspace/state/extensions/tiles/effect_decks_store.dart'
    show dockStarsAt, effectDecksAt, effectRecentAt;
import 'package:motolii/workspace/state/window/window_zoom.dart'
    show WindowZoom;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/timeline/timeline.dart' show TimelinePane;
import 'package:motolii/workspace/timeline/timeline_selection.dart'
    show applyLayerSelection;
import 'package:motolii/storage/project/ease_kept.dart' show easeKeptAt;
import 'package:motolii/workspace/workspace.dart'
    show Workspace, WorkspaceState;

final _built = File('$motoliiDir/out/libmotolii.$libraryExtension')
    .existsSync();
const _enabled = String.fromEnvironment('MOTOLII_RUN_STAGE_UX') == 'yes';
const _auditOnly = String.fromEnvironment('MOTOLII_AUDIT_ONLY') == 'yes';
final _skip = !_built || !_enabled;

String _resolveOutDir() {
  const envOut = String.fromEnvironment('MOTOLII_UX_OUT');
  if (envOut.isNotEmpty) return envOut;
  return '${Directory(motoliiDir).parent.path}/docs/internal/experiments/stage_ux_audit';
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
  ColorTheme.at = '${Directory.systemTemp.path}/motolii_stage_ux_no_theme.xml';
  WindowZoom.set(1, keep: false);

  final doc =
      '${Directory.systemTemp.createTempSync('stage_ux').path}/ux_audit.motolii';
  await t.pumpWidget(
    WidgetsApp(
      color: const Color(0xFF000000),
      builder: (c, _) => RepaintBoundary(
        key: _captureKey,
        child: Workspace(document: doc),
      ),
    ),
  );
  // Close startup home overlay so StageView is directly interactive.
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
  final stageCtx = t.element(find.byType(StageView));
  return WorkspaceScope.read(stageCtx);
}

Future<void> _syncEngine(WidgetTester t, WorkspaceController ws) async {
  ws.after(0);
  for (var i = 0; i < 12; i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
    await t.pump();
  }
  await t.pumpAndSettle();
}

Future<void> _saveFullWorkspacePng(WidgetTester t, String filePath) async {
  final rb =
      _captureKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
  if (rb == null) return;
  late ByteData? bytes;
  await t.runAsync(() async {
    final img = await rb.toImage(pixelRatio: 1.0);
    bytes = await img.toByteData(format: ui.ImageByteFormat.png);
  });
  if (bytes != null) {
    final f = File(filePath);
    f.parent.createSync(recursive: true);
    f.writeAsBytesSync(bytes!.buffer.asUint8List());
  }
}

StageViewport _currentViewport(WidgetTester t) {
  final finder = find.byType(StageView);
  final view = t.widget<StageView>(finder);
  final box = t.renderObject<RenderBox>(finder);
  final ruler = view.rulers ? StageTokens.ruler : 0.0;
  final ws = WorkspaceScope.read(t.element(finder));
  return StageViewport.of(
    box.size,
    composition: ws.composition.size,
    zoom: view.zoom,
    pan: Offset.zero,
    ruler: ruler,
    margin: StageTokens.fitMargin,
  );
}

Offset _stageTopLeft(WidgetTester t) {
  final box = t.renderObject<RenderBox>(find.byType(StageView));
  return box.localToGlobal(Offset.zero);
}

ArtBox? _projectedBox(WidgetTester t, int layerId) {
  final view = t.widget<StageView>(find.byType(StageView));
  return view.scene.box(layerId);
}

typedef _CaseResult = ({
  String name,
  String kind,
  double expectedDx,
  double expectedDy,
  double actualDx,
  double actualDy,
  double driftScreenPx,
  double driftCompPx,
  double pivotDriftScreenPx,
  bool hitOk,
  bool pass,
  String detail,
});

void main() {
  testWidgets(
    'Stage D&D cursor-lock, corner resize, hit-test & cancel invariants across 3D camera matrix',
    (tester) async {
      final ws = await _bootRealWorkspace(tester);
      final m = ws.inside!;
      final outDir = _resolveOutDir();
      final results = <_CaseResult>[];

      for (final id in [...m.layers]) {
        m.remove(id);
      }
      await _syncEngine(tester, ws);

      final shapeId = m.add('shape', 'rect');
      expect(shapeId, greaterThan(0));
      m.set(shapeId, 'size', 0.55);
      m.say(shapeId, 'fill', 'e8b64a');
      ws.select(shapeId);
      await _syncEngine(tester, ws);

      // Capture full 1600x960 Workspace screenshot (live neutral UI rhythm & margins, zero Cua Driver!).
      await _saveFullWorkspacePng(
        tester,
        '$outDir/workspace_full_1600x960.png',
      );

      int camId = 0;

      Future<void> resetScene({
        bool withCamera = false,
        double focal = 50,
        double distance = 1.0,
        double camRotY = 0,
        double camRotX = 0,
        double z = 0,
        double rotX = 0,
        double rotY = 0,
        double rotZ = 0,
        int zoomIdx = 0,
        int parentId = 0,
      }) async {
        if (camId > 0) {
          m.remove(camId);
          camId = 0;
        }
        if (withCamera) {
          camId = m.add('camera', 'default');
          m.set(camId, 'focal_length', focal);
          m.set(camId, 'distance', distance);
          m.set(camId, 'rotate_y', camRotY);
          m.set(camId, 'rotate_x', camRotX);
        }
        m.set(shapeId, 'visible', 1);
        m.set(shapeId, 'parent', parentId.toDouble());
        m.set(shapeId, 'x', 0);
        m.set(shapeId, 'y', 0);
        m.set(shapeId, 'z', z);
        m.set(shapeId, 'size', 0.55);
        m.set(shapeId, 'scale_x', 1.0);
        m.set(shapeId, 'scale_y', 1.0);
        m.set(shapeId, 'rotate', rotZ);
        m.set(shapeId, 'rotate_x', rotX);
        m.set(shapeId, 'rotate_y', rotY);
        ws.setView('stage.zoom', zoomIdx);
        ws.setView('stage.snap', false);
        ws.select(shapeId);
        await _syncEngine(tester, ws);
      }

      Future<void> runBodyDragCase(
        String name, {
        bool withCamera = false,
        double focal = 50,
        double distance = 1.0,
        double camRotY = 0,
        double camRotX = 0,
        double z = 0,
        double rotX = 0,
        double rotY = 0,
        double rotZ = 0,
        int zoomIdx = 0,
        int parentId = 0,
        Offset screenDelta = const Offset(96, -54),
      }) async {
        await resetScene(
          withCamera: withCamera,
          focal: focal,
          distance: distance,
          camRotY: camRotY,
          camRotX: camRotX,
          z: z,
          rotX: rotX,
          rotY: rotY,
          rotZ: rotZ,
          zoomIdx: zoomIdx,
          parentId: parentId,
        );

        final vp = _currentViewport(tester);
        final topLeft = _stageTopLeft(tester);
        final before = _projectedBox(tester, shapeId);
        expect(before, isNotNull, reason: '$name: missing projected box');

        final grabComp = before!.c + const Offset(18, 12);
        final grabLocal = vp.toScreen(grabComp);
        final grabGlobal = topLeft + grabLocal;
        final hits = stageHitsAt(ws, grabComp.dx, grabComp.dy, slop: 4);
        final hitOk = hits != null && hits.contains(shapeId);

        final g = await tester.startGesture(grabGlobal);
        await tester.pump(const Duration(milliseconds: 16));
        const steps = 6;
        final stepDelta = screenDelta / steps.toDouble();
        for (var s = 0; s < steps; s++) {
          await g.moveBy(stepDelta);
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 16));
        }
        await g.up();
        await _syncEngine(tester, ws);

        final after = _projectedBox(tester, shapeId)!;
        final actualCompDelta = after.c - before.c;
        final actualScreenDelta = actualCompDelta * vp.scale;
        final driftScreen = (actualScreenDelta - screenDelta).distance;
        final driftComp = (actualCompDelta - (screenDelta / vp.scale)).distance;
        final pass = hitOk && driftScreen <= 2.5;
        results.add((
          name: name,
          kind: 'body_drag',
          expectedDx: screenDelta.dx,
          expectedDy: screenDelta.dy,
          actualDx: actualScreenDelta.dx,
          actualDy: actualScreenDelta.dy,
          driftScreenPx: driftScreen,
          driftCompPx: driftComp,
          pivotDriftScreenPx: 0,
          hitOk: hitOk,
          pass: pass,
          detail:
              'cam=${withCamera ? "${focal.round()}mm d=$distance ry=$camRotY rx=$camRotX" : "none"} z=$z rot=($rotX,$rotY,$rotZ) scale=${vp.scale.toStringAsFixed(2)}',
        ));
      }

      Future<void> runCornerResizeCase(
        String name, {
        bool withCamera = false,
        double focal = 50,
        double camRotY = 0,
        double z = 0,
        double rotX = 0,
        double rotY = 0,
        int parentId = 0,
        Offset? screenDelta,
        bool alongDiagonal = false,
      }) async {
        await resetScene(
          withCamera: withCamera,
          focal: focal,
          camRotY: camRotY,
          z: z,
          rotX: rotX,
          rotY: rotY,
          parentId: parentId,
        );
        final vp = _currentViewport(tester);
        final topLeft = _stageTopLeft(tester);
        final before = _projectedBox(tester, shapeId)!;
        final c2Before = before.corners[2];
        final c0Before = before.corners[0];
        final diagScreen = (c2Before - c0Before) * vp.scale;
        final dragDelta = alongDiagonal && diagScreen.distance > 1
            ? diagScreen * (64.0 / diagScreen.distance)
            : (screenDelta ?? const Offset(56, 38));
        final grabGlobal = topLeft + vp.toScreen(c2Before);

        final g = await tester.startGesture(grabGlobal);
        await tester.pump(const Duration(milliseconds: 16));
        const steps = 6;
        final stepDelta = dragDelta / steps.toDouble();
        for (var s = 0; s < steps; s++) {
          await g.moveBy(stepDelta);
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 16));
        }
        await g.up();
        await _syncEngine(tester, ws);

        final after = _projectedBox(tester, shapeId)!;
        final actualCornerScreenDelta =
            (after.corners[2] - c2Before) * vp.scale;
        final oppositeDriftScreen =
            (after.corners[0] - c0Before).distance * vp.scale;
        // 3D-tilted layers scale uniformly along the screen AABB diagonal.
        final isUniform3d = rotX != 0 || rotY != 0;
        final expectedCornerDelta = isUniform3d && diagScreen.distance > 1
            ? diagScreen *
                  ((dragDelta.dx * diagScreen.dx +
                          dragDelta.dy * diagScreen.dy) /
                      (diagScreen.dx * diagScreen.dx +
                          diagScreen.dy * diagScreen.dy))
            : dragDelta;
        final driftScreen =
            (actualCornerScreenDelta - expectedCornerDelta).distance;
        final driftComp = driftScreen / vp.scale;
        final pass = driftScreen <= 2.5 && oppositeDriftScreen <= 2.0;
        results.add((
          name: name,
          kind: 'corner_resize',
          expectedDx: expectedCornerDelta.dx,
          expectedDy: expectedCornerDelta.dy,
          actualDx: actualCornerScreenDelta.dx,
          actualDy: actualCornerScreenDelta.dy,
          driftScreenPx: driftScreen,
          driftCompPx: driftComp,
          pivotDriftScreenPx: oppositeDriftScreen,
          hitOk: true,
          pass: pass,
          detail:
              'corner2 follow + opp corner0 pin (oppDrift=${oppositeDriftScreen.toStringAsFixed(1)}px) cam=${withCamera ? "${focal.round()}mm ry=$camRotY" : "none"} z=$z rot=($rotX,$rotY)',
        ));
      }

      // === SUITE 1: Body D&D Matrix ===
      await runBodyDragCase('01_default_2d_z0');
      await runBodyDragCase('02_wide_18mm_z0', withCamera: true, focal: 18);
      await runBodyDragCase(
        '03_wide_18mm_z_back',
        withCamera: true,
        focal: 18,
        z: -1.4,
      );
      await runBodyDragCase(
        '04_wide_18mm_z_front',
        withCamera: true,
        focal: 18,
        z: 0.6,
      );
      await runBodyDragCase(
        '05_tele_135mm_z_back',
        withCamera: true,
        focal: 135,
        z: -1.4,
      );
      await runBodyDragCase(
        '06_tele_135mm_z_front',
        withCamera: true,
        focal: 135,
        z: 0.6,
      );
      await runBodyDragCase(
        '07_cam_close_d0.6_z_back',
        withCamera: true,
        focal: 35,
        distance: 0.6,
        z: -0.8,
      );
      await runBodyDragCase(
        '08_cam_far_d2.0_z_back',
        withCamera: true,
        focal: 35,
        distance: 2.0,
        z: -0.8,
      );
      await runBodyDragCase(
        '09_cam_orbit_ry30_rx16_z0',
        withCamera: true,
        focal: 35,
        camRotY: 30,
        camRotX: 16,
      );
      await runBodyDragCase(
        '10_cam_orbit_ry-35_rx20_z_back',
        withCamera: true,
        focal: 24,
        camRotY: -35,
        camRotX: 20,
        z: -0.9,
      );
      await runBodyDragCase(
        '11_layer_tilted_3d_z_back',
        withCamera: true,
        focal: 35,
        z: -0.6,
        rotX: 25,
        rotY: 40,
      );
      await runBodyDragCase(
        '12_stage_zoom_100pct_wide_z_back',
        withCamera: true,
        focal: 24,
        z: -0.8,
        zoomIdx: 2,
      );

      // Rotated + non-uniformly scaled Null parent (invisible parent, never occludes hits!)
      final parentId = m.add('shape', 'null');
      m.set(parentId, 'rotate', 35);
      m.set(parentId, 'scale_x', 1.6);
      m.set(parentId, 'scale_y', 0.7);
      await _syncEngine(tester, ws);
      await runBodyDragCase(
        '13_parent_null_rotated_scaled',
        withCamera: true,
        focal: 35,
        z: -0.4,
        parentId: parentId,
      );
      m.set(shapeId, 'parent', 0);
      m.remove(parentId);
      await _syncEngine(tester, ws);

      // 3D solid cube dragged at deep Z under 18mm wide camera
      final cubeId = m.add('solid', 'cube');
      m.set(cubeId, 'size', 0.6);
      m.set(cubeId, 'z', -1.2);
      if (camId > 0) m.remove(camId);
      camId = m.add('camera', 'default');
      m.set(camId, 'focal_length', 18);
      m.set(camId, 'distance', 1.0);
      m.set(shapeId, 'visible', 0);
      ws.setView('stage.zoom', 0);
      ws.setView('stage.snap', false);
      ws.select(cubeId);
      await _syncEngine(tester, ws);
      {
        final vp = _currentViewport(tester);
        final topLeft = _stageTopLeft(tester);
        final before = _projectedBox(tester, cubeId);
        if (before != null) {
          final grabComp = before.c + const Offset(12, 8);
          final hits = stageHitsAt(ws, grabComp.dx, grabComp.dy, slop: 4);
          final hitOk = hits != null && hits.contains(cubeId);
          const delta = Offset(96, -54);
          final g = await tester.startGesture(topLeft + vp.toScreen(grabComp));
          await tester.pump(const Duration(milliseconds: 16));
          for (var s = 0; s < 6; s++) {
            await g.moveBy(delta / 6.0);
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 20)),
            );
            await tester.pump(const Duration(milliseconds: 16));
          }
          await g.up();
          await _syncEngine(tester, ws);
          final after = _projectedBox(tester, cubeId)!;
          final actScreen = (after.c - before.c) * vp.scale;
          final drift = (actScreen - delta).distance;
          results.add((
            name: '14_3d_solid_cube_wide18_z-1.2',
            kind: 'body_drag',
            expectedDx: delta.dx,
            expectedDy: delta.dy,
            actualDx: actScreen.dx,
            actualDy: actScreen.dy,
            driftScreenPx: drift,
            driftCompPx: drift / vp.scale,
            pivotDriftScreenPx: 0,
            hitOk: hitOk,
            pass: hitOk && drift <= 2.5,
            detail: '3D solid cube at z=-1.2 under 18mm wide camera',
          ));
        }
      }
      m.remove(cubeId);
      m.set(shapeId, 'visible', 1);
      await _syncEngine(tester, ws);

      // === SUITE 2: Corner Resize Matrix ===
      await runCornerResizeCase('15_corner_resize_default');
      await runCornerResizeCase(
        '16_corner_resize_wide_18mm_z_back',
        withCamera: true,
        focal: 18,
        z: -1.2,
      );
      await runCornerResizeCase(
        '17_corner_resize_orbit_ry30',
        withCamera: true,
        focal: 35,
        camRotY: 30,
      );
      await runCornerResizeCase(
        '18_corner_resize_tilted_3d',
        withCamera: true,
        focal: 24,
        z: -0.7,
        rotX: 30,
        rotY: 38,
      );
      await runCornerResizeCase(
        '18b_corner_resize_tilted_3d_diag',
        withCamera: true,
        focal: 24,
        z: -0.7,
        rotX: 30,
        rotY: 38,
        alongDiagonal: true,
      );

      // Multi-select drag across two different Z depths (z=+0.3 and z=-1.0) under 24mm camera.
      final peerId = m.add('shape', 'circle');
      m.set(peerId, 'size', 0.45);
      m.set(peerId, 'x', -0.9);
      m.set(peerId, 'y', 0.25);
      m.set(peerId, 'z', -1.0);
      m.say(peerId, 'fill', '59c3e8');
      await resetScene(withCamera: true, focal: 24, z: 0.3);
      m.set(shapeId, 'x', 0.6);
      applyLayerSelection(
        ws,
        [shapeId, peerId],
        primary: shapeId,
        lead: shapeId,
      );
      await _syncEngine(tester, ws);
      {
        final vp = _currentViewport(tester);
        final topLeft = _stageTopLeft(tester);
        final leadBefore = _projectedBox(tester, shapeId)!;
        final peerBefore = _projectedBox(tester, peerId)!;
        const delta = Offset(72, -44);
        final g = await tester.startGesture(
          topLeft + vp.toScreen(leadBefore.c + const Offset(14, 10)),
        );
        await tester.pump(const Duration(milliseconds: 16));
        for (var s = 0; s < 6; s++) {
          await g.moveBy(delta / 6.0);
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 16));
        }
        await g.up();
        await _syncEngine(tester, ws);
        final leadAfter = _projectedBox(tester, shapeId)!;
        final peerAfter = _projectedBox(tester, peerId)!;
        final leadAct = (leadAfter.c - leadBefore.c) * vp.scale;
        final peerAct = (peerAfter.c - peerBefore.c) * vp.scale;
        final leadDrift = (leadAct - delta).distance;
        final peerDrift = (peerAct - delta).distance;
        final worst = leadDrift > peerDrift ? leadDrift : peerDrift;
        results.add((
          name: '20_multi_select_different_z',
          kind: 'multi_drag',
          expectedDx: delta.dx,
          expectedDy: delta.dy,
          actualDx: peerAct.dx,
          actualDy: peerAct.dy,
          driftScreenPx: worst,
          driftCompPx: worst / vp.scale,
          pivotDriftScreenPx: 0,
          hitOk: true,
          pass: worst <= 2.5,
          detail:
              'lead(z=+0.3) drift=${leadDrift.toStringAsFixed(1)}px, peer(z=-1.0) drift=${peerDrift.toStringAsFixed(1)}px under 24mm cam',
        ));
      }
      m.remove(peerId);
      await _syncEngine(tester, ws);

      // Rotated + scaled Null parent corner resize (child resize preserves opposite corner).
      final parent2 = m.add('shape', 'null');
      m.set(parent2, 'rotate', 30);
      m.set(parent2, 'scale_x', 1.4);
      m.set(parent2, 'scale_y', 0.8);
      await _syncEngine(tester, ws);
      await runCornerResizeCase(
        '21_parent_null_corner_resize',
        withCamera: true,
        focal: 35,
        z: -0.4,
        parentId: parent2,
      );
      m.set(shapeId, 'parent', 0);
      m.remove(parent2);
      await _syncEngine(tester, ws);

      // === SUITE 3: Escape Cancel Round-Trip ===
      await resetScene(withCamera: true, focal: 24, z: -0.8);
      final vpCancel = _currentViewport(tester);
      final topLeftCancel = _stageTopLeft(tester);
      final beforeCancel = _projectedBox(tester, shapeId)!;
      final gCancel = await tester.startGesture(
        topLeftCancel +
            vpCancel.toScreen(beforeCancel.c + const Offset(16, 10)),
      );
      await tester.pump(const Duration(milliseconds: 16));
      await gCancel.moveBy(const Offset(110, -70));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 16));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await gCancel.up();
      await _syncEngine(tester, ws);
      final afterCancel = _projectedBox(tester, shapeId)!;
      final cancelDrift =
          (afterCancel.c - beforeCancel.c).distance * vpCancel.scale;
      results.add((
        name: '19_drag_escape_cancel_roundtrip',
        kind: 'cancel',
        expectedDx: 0,
        expectedDy: 0,
        actualDx: (afterCancel.c.dx - beforeCancel.c.dx) * vpCancel.scale,
        actualDy: (afterCancel.c.dy - beforeCancel.c.dy) * vpCancel.scale,
        driftScreenPx: cancelDrift,
        driftCompPx: cancelDrift / vpCancel.scale,
        pivotDriftScreenPx: 0,
        hitOk: true,
        pass: cancelDrift <= 1.0,
        detail: 'Esc mid-drag restores exact pre-drag projection',
      ));

      final passed = results.where((r) => r.pass).length;
      final failed = results.length - passed;
      debugPrint(
        '\n================ STAGE D&D INVARIANT AUDIT ($passed/${results.length} PASS, $failed FAIL) ================',
      );
      for (final r in results) {
        final tag = r.pass ? 'PASS' : 'FAIL';
        debugPrint(
          '[$tag] ${r.name.padRight(34)} exp=(${r.expectedDx.toStringAsFixed(1)},${r.expectedDy.toStringAsFixed(1)}) '
          'act=(${r.actualDx.toStringAsFixed(1)},${r.actualDy.toStringAsFixed(1)}) '
          'drift=${r.driftScreenPx.toStringAsFixed(1)}px (comp=${r.driftCompPx.toStringAsFixed(1)}px) '
          'hit=${r.hitOk} | ${r.detail}',
        );
      }

      final jsonFile = File('$outDir/stage_dnd_audit.json');
      jsonFile.parent.createSync(recursive: true);
      jsonFile.writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert([
          for (final r in results)
            {
              'name': r.name,
              'kind': r.kind,
              'expectedDx': r.expectedDx,
              'expectedDy': r.expectedDy,
              'actualDx': r.actualDx,
              'actualDy': r.actualDy,
              'driftScreenPx': r.driftScreenPx,
              'driftCompPx': r.driftCompPx,
              'pivotDriftScreenPx': r.pivotDriftScreenPx,
              'hitOk': r.hitOk,
              'pass': r.pass,
              'detail': r.detail,
            },
        ]),
      );

      // Tear down Workspace & MCP HTTP server cleanly before exit.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() async {
        await MotoliiMcpBridge.instance.close().timeout(
          const Duration(seconds: 2),
          onTimeout: () {},
        );
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });
      await tester.pump();

      if (!_auditOnly) {
        final failures = [
          for (final r in results)
            if (!r.pass)
              '${r.name}: drift=${r.driftScreenPx.toStringAsFixed(1)}px (hit=${r.hitOk}) — ${r.detail}',
        ];
        expect(
          failures,
          isEmpty,
          reason: 'Stage D&D invariants failed:\n${failures.join('\n')}',
        );
      }
    },
    skip: _skip,
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
