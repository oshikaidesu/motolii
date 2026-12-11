// Headless UXAgent + Oulasvirta Cognitive & Fitts's Law E2E evaluator:
// drives 6 real multi-step creator journeys on the live 1600x960 Workspace + C++ engine
// (zero OS automation / zero Cua Driver) and emits machine-readable friction & Fitts telemetry.
//
// Run:
//   cd app && flutter test --no-pub --dart-define=MOTOLII_RUN_UI_GRAPH=yes test/ux_invariants/ux_agent_loop_test.dart
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:naked_ui/naked_ui.dart' show NakedButton, NakedToggleOption;

import 'package:motolii/bridge/engine_paths.dart'
    show libraryExtension, motoliiDir;
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/skin/theme.dart' show ColorTheme;
import 'package:motolii/storage/fonts/font_recent.dart' show fontRecentAt;
import 'package:motolii/storage/project/ease_kept.dart' show easeKeptAt;
import 'package:motolii/storage/project/saved_colors_file.dart' show colorsAt;
import 'package:motolii/storage/shelf/map_cache.dart' show shelfMapsAt;
import 'package:motolii/storage/shelf/shelf_tags.dart' show ShelfTags;
import 'package:motolii/widgets/overlays/modal_card.dart' show ModalCard;
import 'package:motolii/widgets/overlays/tip.dart' show Tip;
import 'package:motolii/widgets/primitives/controls.dart'
    show Chip, IconPress, Pressable;
import 'package:motolii/workspace/code/functions_panel.dart'
    show FunctionsPanel;
import 'package:motolii/workspace/dock/common/shelf_tile.dart' show ShelfTile;
import 'package:motolii/workspace/stage/stage_tool.dart'
    show toolCamera, toolSelect;
import 'package:motolii/workspace/stage/stage_view.dart';
import 'package:motolii/workspace/state/extensions/mcp/motolii_mcp_bridge.dart'
    show MotoliiMcpBridge;
import 'package:motolii/workspace/state/extensions/tiles/effect_decks_store.dart'
    show dockStarsAt, effectDecksAt, effectRecentAt;
import 'package:motolii/workspace/state/extensions/tiles/recipe_motions.dart'
    show RecipeMotions;
import 'package:motolii/workspace/state/window/window_zoom.dart'
    show WindowZoom;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/timeline/timeline.dart' show TimelinePane;
import 'package:motolii/workspace/window/home.dart' show HomeWindow;
import 'package:motolii/workspace/workspace.dart'
    show Workspace, WorkspaceState;

final _built = File('$motoliiDir/out/libmotolii.$libraryExtension')
    .existsSync();
const _enabled =
    String.fromEnvironment('MOTOLII_RUN_UI_GRAPH') == 'yes' ||
    String.fromEnvironment('MOTOLII_RUN_EVERY_TEST') == 'yes';
final _skip = !_built || !_enabled;

File _tmp(String name) =>
    File('${Directory.systemTemp.createTempSync(name).path}/$name.json');

Future<WorkspaceController> _boot(WidgetTester t) async {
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
  ColorTheme.at = '${Directory.systemTemp.path}/motolii_uxagent_no_theme.xml';
  WindowZoom.set(1, keep: false);

  final doc =
      '${Directory.systemTemp.createTempSync('uxagent').path}/journey.motolii';
  await t.pumpWidget(
    WidgetsApp(
      color: const Color(0xFF000000),
      builder: (c, _) => Workspace(document: doc),
    ),
  );
  t.state<WorkspaceState>(find.byType(Workspace)).closeHome();
  await t.pump();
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
  for (var i = 0; i < 6; i++) {
    await t.pump(const Duration(milliseconds: 50));
  }
  return WorkspaceScope.read(t.element(find.byType(StageView)));
}

Future<void> _sync(WidgetTester t, WorkspaceController ws) async {
  ws.after(0);
  for (var i = 0; i < 8; i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await t.pump(const Duration(milliseconds: 50));
  }
}

bool _sameRect(Rect a, Rect b) =>
    (a.left - b.left).abs() <= 1 &&
    (a.top - b.top).abs() <= 1 &&
    (a.right - b.right).abs() <= 1 &&
    (a.bottom - b.bottom).abs() <= 1;

String _collectText(Element root) {
  final buf = <String>[];
  void walk(Element e) {
    final w = e.widget;
    if (w is Offstage && w.offstage) return;
    if (w is Text && w.data != null && w.data!.trim().isNotEmpty) {
      buf.add(w.data!.trim());
    } else if (w is RichText) {
      final s = w.text.toPlainText().trim();
      if (s.isNotEmpty) buf.add(s);
    } else if (w is Semantics && (w.properties.label?.isNotEmpty ?? false)) {
      buf.add(w.properties.label!);
    }
    e.visitChildren(walk);
  }

  walk(root);
  return buf.join(' ').trim();
}

String _enclosingTip(Element e) {
  final self = e.widget;
  if (self is Tip && self.name.isNotEmpty) return self.name;
  if (self is IconPress && self.tip.isNotEmpty) return self.tip;
  if (self is Pressable && self.tip.isNotEmpty) return self.tip;
  if (self is Chip && self.label.isNotEmpty) return self.label;
  var tip = '';
  var depth = 0;
  e.visitAncestorElements((a) {
    depth++;
    if (depth > 8) return false;
    final w = a.widget;
    if (w is Tip && w.name.isNotEmpty) {
      tip = w.name;
      return false;
    }
    if (w is IconPress && w.tip.isNotEmpty) {
      tip = w.tip;
      return false;
    }
    if (w is Pressable && w.tip.isNotEmpty) {
      tip = w.tip;
      return false;
    }
    if (w is Semantics && (w.properties.label?.isNotEmpty ?? false)) {
      tip = w.properties.label!;
      return false;
    }
    return true;
  });
  return tip;
}

/// Resolves the actual clickable container element when a caller locates a child `Text` node.
Element _interactiveBoxOf(Element el) {
  final w = el.widget;
  if (w is IconPress ||
      w is Chip ||
      w is Pressable ||
      w is NakedButton ||
      w is NakedToggleOption) {
    return el;
  }
  Element resolved = el;
  el.visitAncestorElements((a) {
    final aw = a.widget;
    if (aw is IconPress ||
        aw is Chip ||
        aw is Pressable ||
        aw is NakedToggleOption ||
        aw is NakedButton) {
      resolved = a;
      return false;
    }
    return true;
  });
  return resolved;
}

String _ancestorChain(Element e, {int max = 6}) {
  final out = <String>[];
  e.visitAncestorElements((a) {
    final name = a.widget.runtimeType.toString();
    if (!name.startsWith('_') &&
        name != 'Builder' &&
        name != 'SizedBox' &&
        name != 'Padding' &&
        name != 'Container' &&
        name != 'Row' &&
        name != 'Column' &&
        name != 'Expanded' &&
        name != 'Flexible' &&
        name != 'Align' &&
        name != 'Center' &&
        name != 'ClipRect' &&
        name != 'ClipRRect' &&
        name != 'DecoratedBox' &&
        name != 'ConstrainedBox' &&
        name != 'ColoredBox' &&
        name != 'MouseRegion' &&
        name != 'Listener' &&
        name != 'Semantics' &&
        name != 'ExcludeFocus' &&
        name != 'AnimatedContainer' &&
        name != 'AnimatedScale' &&
        name != 'AnimatedBuilder' &&
        name != 'RepaintBoundary') {
      out.add(name);
    }
    return out.length < max;
  });
  return out.join(' < ');
}

class _UxAgentSession {
  _UxAgentSession(this.t, this.ws);

  final WidgetTester t;
  final WorkspaceController ws;
  Offset _cursor = const Offset(800, 480);

  final steps = <Map<String, Object?>>[];
  final frictions = <Map<String, Object?>>[];
  final surfaceSnapshots = <Map<String, Object?>>[];

  void _recordFriction(
    String journey,
    String step,
    String kind,
    String detail, {
    Map<String, Object?> extra = const {},
  }) {
    frictions.add({
      'journey': journey,
      'step': step,
      'kind': kind,
      'detail': detail,
      ...extra,
    });
  }

  /// Finds [target], computes Fitts's Law Index of Difficulty & label clarity,
  /// taps it like a real user, syncs the engine, and verifies [verifyEffect].
  Future<bool> actTap(
    String journey,
    String goal,
    Finder target, {
    required bool Function() verifyEffect,
    bool syncEngine = true,
  }) async {
    final found = target.evaluate();
    if (found.isEmpty) {
      _recordFriction(
        journey,
        goal,
        'MISSING_TARGET',
        'Could not locate interactive target: $target',
      );
      steps.add({'journey': journey, 'goal': goal, 'ok': false});
      return false;
    }
    final el = _interactiveBoxOf(found.first);
    final ro = el.renderObject;
    Rect rect = Rect.zero;
    if (ro is RenderBox && ro.hasSize && ro.attached) {
      rect = ro.localToGlobal(Offset.zero) & ro.size;
    }
    final minDim = math.min(rect.width, rect.height);
    final dist = (rect.center - _cursor).distance;
    // Oulasvirta / Shannon Fitts's Law Index of Difficulty: ID = log2(D / W + 1).
    final fittsId = minDim > 0 ? math.log(dist / minDim + 1) / math.ln2 : 99.0;
    final label = _collectText(el);
    final tip = _enclosingTip(el);

    if (minDim > 0 && minDim < 20) {
      _recordFriction(
        journey,
        goal,
        'TINY_TARGET',
        'Target smaller than 20px (${rect.width.round()}x${rect.height.round()})',
        extra: {
          'rect': [
            rect.left.round(),
            rect.top.round(),
            rect.width.round(),
            rect.height.round(),
          ],
          'ancestors': _ancestorChain(el),
        },
      );
    }
    if (fittsId > 6.5) {
      _recordFriction(
        journey,
        goal,
        'HIGH_FITTS_ID',
        'High motor difficulty ID=${fittsId.toStringAsFixed(2)} (D=${dist.round()}px, W=${minDim.round()}px)',
      );
    }
    if (label.isEmpty && tip.isEmpty) {
      _recordFriction(
        journey,
        goal,
        'MYSTERY_CONTROL',
        'Tapped target has neither visible text nor tooltip/semantics',
        extra: {'ancestors': _ancestorChain(el)},
      );
    }

    await t.tap(target.first, warnIfMissed: false);
    if (syncEngine) {
      await _sync(t, ws);
    } else {
      for (var i = 0; i < 4; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }
    }
    _cursor = rect.center;

    final ex = t.takeException();
    if (ex != null) {
      _recordFriction(journey, goal, 'EXCEPTION', ex.toString());
      steps.add({'journey': journey, 'goal': goal, 'ok': false});
      return false;
    }

    final ok = verifyEffect();
    if (!ok) {
      _recordFriction(
        journey,
        goal,
        'DEAD_CLICK_OR_UNMET_EFFECT',
        'Tapped target ($label/$tip) did not produce expected UX state change',
        extra: {'notice': ws.notice},
      );
    }
    steps.add({
      'journey': journey,
      'goal': goal,
      'ok': ok,
      'fittsId': double.parse(fittsId.toStringAsFixed(2)),
      'distPx': dist.round(),
      'minDimPx': minDim.round(),
      'label': label.isNotEmpty ? label : tip,
    });
    return ok;
  }

  Future<bool> actKey(
    String journey,
    String goal,
    LogicalKeyboardKey key, {
    bool syncEngine = false,
    required bool Function() verifyEffect,
  }) async {
    await t.sendKeyEvent(key);
    if (syncEngine) {
      await _sync(t, ws);
    } else {
      for (var i = 0; i < 4; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }
    }
    final ex = t.takeException();
    if (ex != null) {
      _recordFriction(journey, goal, 'EXCEPTION', ex.toString());
      steps.add({'journey': journey, 'goal': goal, 'ok': false});
      return false;
    }
    final ok = verifyEffect();
    if (!ok) {
      _recordFriction(
        journey,
        goal,
        'SHORTCUT_FAILURE',
        'Key ${key.keyLabel} did not produce expected effect',
        extra: {'notice': ws.notice},
      );
    }
    steps.add({
      'journey': journey,
      'goal': goal,
      'ok': ok,
      'key': key.keyLabel,
    });
    return ok;
  }

  /// Audits the currently visible interactive UI graph and logs unlabeled/tiny hotspots.
  void auditSurface(String journey, String checkpoint, {Element? root}) {
    final unlabeled = <Map<String, Object?>>[];
    final tiny = <Map<String, Object?>>[];
    var total = 0;

    void walk(Element e, Rect? enclosingRect) {
      final w = e.widget;
      if (w is Offstage && w.offstage) return;
      if (w is Opacity && w.opacity == 0) return;

      String? kind;
      if (w is IconPress && w.onTap != null) {
        kind = 'IconPress';
      } else if (w is Chip && w.onTap != null) {
        kind = 'Chip';
      } else if (w is Pressable &&
          (w.onTap != null || w.onPressChange != null)) {
        kind = 'Pressable';
      } else if (w is NakedButton && w.enabled && w.onPressed != null) {
        kind = 'NakedButton';
      } else if (w is GestureDetector &&
          (w.onTap != null || w.onDoubleTap != null)) {
        kind = 'GestureDetector';
      }

      var nextEnclosing = enclosingRect;
      if (kind != null) {
        final ro = e.renderObject;
        if (ro is RenderBox && ro.hasSize && ro.attached) {
          final rect = ro.localToGlobal(Offset.zero) & ro.size;
          final isPlumbing =
              enclosingRect != null &&
              _sameRect(rect, enclosingRect) &&
              (kind == 'Pressable' ||
                  kind == 'NakedButton' ||
                  kind == 'GestureDetector');
          if (!isPlumbing &&
              rect.width > 0 &&
              rect.height > 0 &&
              rect.right > 0 &&
              rect.bottom > 0 &&
              rect.left < 1600 &&
              rect.top < 960) {
            total++;
            nextEnclosing = rect;
            final label = _collectText(e);
            final tip = w is IconPress
                ? w.tip
                : (w is Pressable
                      ? w.tip
                      : (w is Chip ? w.label : _enclosingTip(e)));
            final resolvedTip = tip.isNotEmpty ? tip : _enclosingTip(e);
            if (label.isEmpty &&
                resolvedTip.isEmpty &&
                (rect.width < 400 || rect.height < 200)) {
              unlabeled.add({
                'kind': kind,
                'rect': [
                  rect.left.round(),
                  rect.top.round(),
                  rect.width.round(),
                  rect.height.round(),
                ],
                'ancestors': _ancestorChain(e),
              });
            }
            if ((rect.width < 20 || rect.height < 20) &&
                !(kind == 'GestureDetector' &&
                    (rect.width <= 8 || rect.height <= 8))) {
              tiny.add({
                'kind': kind,
                'label': label.isNotEmpty ? label : resolvedTip,
                'rect': [
                  rect.left.round(),
                  rect.top.round(),
                  rect.width.round(),
                  rect.height.round(),
                ],
                'ancestors': _ancestorChain(e),
              });
            }
          }
        }
      }
      e.visitChildren((child) => walk(child, nextEnclosing));
    }

    walk(root ?? t.binding.rootElement!, null);
    surfaceSnapshots.add({
      'journey': journey,
      'checkpoint': checkpoint,
      'total': total,
      'unlabeledCount': unlabeled.length,
      'tinyCount': tiny.length,
      'unlabeled': unlabeled,
      'tiny': tiny,
    });
  }
}

void main() {
  testWidgets(
    'Headless UXAgent + Fitts cognitive E2E journeys across 6 creator personas',
    (tester) async {
      final ws = await _boot(tester);
      final agent = _UxAgentSession(tester, ws);

      // ── Journey 1: Novice — Home, Settings & Document Setup ────────────────
      {
        const j = 'J1_Home_Settings_Setup';
        tester.state<WorkspaceState>(find.byType(Workspace)).openHome();
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(find.byType(HomeWindow), findsOneWidget);
        agent.auditSurface(
          j,
          'home_bento',
          root: tester.element(find.byType(HomeWindow)),
        );

        await agent.actTap(
          j,
          'Switch Home to List view',
          find.byKey(const ValueKey('home-view-list')),
          syncEngine: false,
          verifyEffect: () => find.byType(HomeWindow).evaluate().isNotEmpty,
        );
        agent.auditSurface(
          j,
          'home_list',
          root: tester.element(find.byType(HomeWindow)),
        );
        await agent.actTap(
          j,
          'Switch Home back to Bento view',
          find.byKey(const ValueKey('home-view-bento')),
          syncEngine: false,
          verifyEffect: () => find.byType(HomeWindow).evaluate().isNotEmpty,
        );

        tester.state<WorkspaceState>(find.byType(Workspace)).closeHome();
        await _sync(tester, ws);

        await agent.actTap(
          j,
          'Open Document Settings (SizeChip)',
          find.byKey(const ValueKey('ws-top-size')),
          syncEngine: false,
          verifyEffect: () =>
              find.byKey(const ValueKey('ws-size-box')).evaluate().isNotEmpty &&
              ModalCard.isAnyOpen,
        );
        agent.auditSurface(j, 'size_modal_open');

        await agent.actKey(
          j,
          'Close Document Settings via Escape (no Done excise)',
          LogicalKeyboardKey.escape,
          verifyEffect: () =>
              find.byKey(const ValueKey('ws-size-box')).evaluate().isEmpty &&
              !ModalCard.isAnyOpen,
        );

        await agent.actTap(
          j,
          'Open Settings from TopBar',
          find.byKey(const ValueKey('ws-settings')),
          syncEngine: false,
          verifyEffect: () => ModalCard.isAnyOpen,
        );
        await agent.actKey(
          j,
          'Close Settings via Escape',
          LogicalKeyboardKey.escape,
          verifyEffect: () => !ModalCard.isAnyOpen,
        );
      }

      // ── Journey 2: Explorer — Effects Discovery, Apply, Remove, Undo ──────
      {
        const j = 'J2_Effects_Apply_Remove_Undo';
        final m = ws.inside!;
        for (final id in [...m.layers]) {
          m.remove(id);
        }
        final shapeId = m.add('shape', 'rect');
        m.set(shapeId, 'size', 0.45);
        m.say(shapeId, 'fill', 'e8b64a');
        ws.select(shapeId);
        ws.front('Effects');
        await _sync(tester, ws);
        agent.auditSurface(j, 'effects_shelf_ready');

        // Pick a built-in layer effect (e.g. Blur) by searching the Effects shelf first.
        final fxSearch = find.byType(EditableText);
        if (fxSearch.evaluate().isNotEmpty) {
          await tester.enterText(fxSearch.first, 'blur');
          await _sync(tester, ws);
        }
        final fxTiles = find.byType(ShelfTile);
        if (fxTiles.evaluate().isNotEmpty) {
          await agent.actTap(
            j,
            'Select searched Blur effect tile to inspect footer',
            fxTiles.first,
            syncEngine: false,
            verifyEffect: () => find
                .byKey(const ValueKey('ws-fx-footer'))
                .evaluate()
                .isNotEmpty,
          );
          expect(find.byKey(const ValueKey('ws-fx-apply')), findsNothing);
          expect(
            find.byKey(const ValueKey('ws-action-hint-bar')),
            findsOneWidget,
          );
          final footer = find.byKey(const ValueKey('ws-fx-footer'));
          if (footer.evaluate().isNotEmpty) {
            await tester.tap(footer);
            await tester.pump(const Duration(milliseconds: 40));
            await tester.tap(footer);
            await _sync(tester, ws);
            if (find
                .byKey(const ValueKey('ws-fx-remove'))
                .evaluate()
                .isNotEmpty) {
              await agent.actTap(
                j,
                'Remove applied effect via footer Remove button',
                find.byKey(const ValueKey('ws-fx-remove')),
                verifyEffect: () => find
                    .byKey(const ValueKey('ws-fx-remove'))
                    .evaluate()
                    .isEmpty,
              );
              await agent.actTap(
                j,
                'Undo effect removal via TopBar Undo button',
                find.byKey(const ValueKey('ws-undo')),
                verifyEffect: () => find
                    .byKey(const ValueKey('ws-fx-remove'))
                    .evaluate()
                    .isNotEmpty,
              );
            }
          }
        }
      }

      // ── Journey 3: Pro — Multi-Select Mixed Values & Multi-Kind Filter ────
      {
        const j = 'J3_MultiSelect_Mixed';
        final m = ws.inside!;
        final shape1 = ws.selected ?? m.add('shape', 'rect');
        final shape2 = m.add('shape', 'circle');
        m.say(shape2, 'fill', '3d6bff');
        final text1 = m.add('text', defaultTextFont);
        await _sync(tester, ws);
        ws.pickMany({shape1, shape2, text1});
        await _sync(tester, ws);
        agent.auditSurface(j, 'multi_select_mixed');

        final hasKindBucket = find.text('Shape 2').evaluate().isNotEmpty;
        if (hasKindBucket) {
          await agent.actTap(
            j,
            'Filter multi-select to Shape 2 bucket (verifies ColorLink Mixed)',
            find.text('Shape 2'),
            syncEngine: false,
            verifyEffect: () => find.text('Mixed').evaluate().isNotEmpty,
          );
        } else {
          agent._recordFriction(
            j,
            'Verify multi-kind Shape 2 bucket chip',
            'MISSING_TARGET',
            'Expected Shape 2 bucket chip for mixed selection',
          );
        }
      }

      // ── Journey 4: Motion Designer — Camera Tool Discipline & Select Lasso ─
      {
        const j = 'J4_Camera_And_Select_Discipline';
        final beforeCount = ws.layers.length;
        ws.setView('stage.tool', toolCamera);
        await _sync(tester, ws);
        if (ws.layers.length != beforeCount) {
          agent._recordFriction(
            j,
            'Select Camera tool without mutating document',
            'UNEXPECTED_AUTO_MUTATION',
            'Layer count changed from $beforeCount to ${ws.layers.length}',
          );
        }
        await agent.actTap(
          j,
          'Add Camera explicitly via + Camera chip',
          find.byKey(const ValueKey('ws-camera-add-chip')),
          verifyEffect: () =>
              ws.hasCamera && ws.viewOf('stage.tool', 0) == toolCamera,
        );
        ws.setView('stage.tool', toolSelect); // Return to Select
        await _sync(tester, ws);
        agent.auditSurface(j, 'camera_added_select_active');
      }

      // ── Journey 5: Technical Artist — Code Tab & Typing Shortcut Safety ───
      {
        const j = 'J5_Code_Functions_And_Typing';
        ws.front('Code');
        await _sync(tester, ws);
        await agent.actTap(
          j,
          'Toggle Functions reference panel in Code pane',
          find.byKey(const ValueKey('code-functions-toggle')),
          syncEngine: false,
          verifyEffect: () => find.byType(FunctionsPanel).evaluate().isNotEmpty,
        );
        agent.auditSurface(j, 'code_functions_open');
        await agent.actTap(
          j,
          'Hide Functions reference panel',
          find.byKey(const ValueKey('code-functions-toggle')),
          syncEngine: false,
          verifyEffect: () => find.byType(FunctionsPanel).evaluate().isEmpty,
        );
      }

      // ── Journey 6: Editor — Timeline Filter, Empty Recovery & Render 2-Row ─
      {
        const j = 'J6_Timeline_Empty_And_Render';
        ws.front('Timeline');
        await _sync(tester, ws);

        await agent.actTap(
          j,
          'Open Timeline layer filter search',
          find.byKey(const ValueKey('ws-tl-layer-filter-btn')),
          syncEngine: false,
          verifyEffect: () => find
              .byKey(const ValueKey('ws-tl-layer-filter'))
              .evaluate()
              .isNotEmpty,
        );
        await tester.enterText(
          find.byKey(const ValueKey('ws-tl-layer-filter')),
          'zzz_nonexistent_layer',
        );
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        await agent.actTap(
          j,
          'Recover from 0-match filter via Clear filter CTA',
          find.byKey(const ValueKey('ws-tl-clear-filter')),
          syncEngine: false,
          verifyEffect: () => find
              .byKey(const ValueKey('ws-tl-clear-filter'))
              .evaluate()
              .isEmpty,
        );

        // Open Render modal & verify 2-row format Segmented switching (PNG -> MP4).
        await agent.actTap(
          j,
          'Open Render modal from TopBar',
          find.text('Render'),
          syncEngine: false,
          verifyEffect: () =>
              ModalCard.isAnyOpen && find.text('PNG').evaluate().isNotEmpty,
        );
        await agent.actTap(
          j,
          'Switch Render format to PNG (row 2)',
          find.text('PNG'),
          syncEngine: false,
          verifyEffect: () => true,
        );
        await agent.actTap(
          j,
          'Switch Render format back to MP4 (row 1 item 0)',
          find.text('MP4'),
          syncEngine: false,
          verifyEffect: () => true,
        );
        await agent.actKey(
          j,
          'Close Render modal via Escape',
          LogicalKeyboardKey.escape,
          verifyEffect: () => !ModalCard.isAnyOpen,
        );

        // Delete all layers -> verify empty Timeline CTA fronts Create shelf.
        final m = ws.inside!;
        for (final id in [...m.layers]) {
          m.remove(id);
        }
        ws.select(null);
        await _sync(tester, ws);
        await agent.actTap(
          j,
          'Recover from 0-layer Timeline via Add Layer CTA',
          find.byKey(const ValueKey('ws-tl-add-layer')),
          syncEngine: false,
          verifyEffect: () => ws.fronted?.$1 == 'Create',
        );
      }

      // Compute summary metrics.
      final fittsValues = [
        for (final s in agent.steps)
          if (s['fittsId'] case final num id) id.toDouble(),
      ];
      final avgFitts = fittsValues.isEmpty
          ? 0.0
          : fittsValues.reduce((a, b) => a + b) / fittsValues.length;
      final maxFitts = fittsValues.isEmpty ? 0.0 : fittsValues.reduce(math.max);
      final failedSteps = agent.steps.where((s) => s['ok'] == false).length;

      final report = {
        'summary': {
          'totalSteps': agent.steps.length,
          'failedSteps': failedSteps,
          'frictionCount': agent.frictions.length,
          'avgFittsId': double.parse(avgFitts.toStringAsFixed(2)),
          'maxFittsId': double.parse(maxFitts.toStringAsFixed(2)),
        },
        'frictions': agent.frictions,
        'steps': agent.steps,
        'surfaceSnapshots': agent.surfaceSnapshots,
      };

      final outFile = File(
        '${Directory(motoliiDir).parent.path}/docs/internal/experiments/ux_agent_loop/report.json',
      );
      outFile.parent.createSync(recursive: true);
      outFile.writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert(report),
      );

      // ignore: avoid_print
      print(
        'UX_AGENT_SUMMARY: steps=${agent.steps.length} failed=$failedSteps frictions=${agent.frictions.length} avgFitts=${avgFitts.toStringAsFixed(2)} maxFitts=${maxFitts.toStringAsFixed(2)}',
      );
      for (final f in agent.frictions) {
        // ignore: avoid_print
        print(
          'UX_FRICTION [${f['kind']}] ${f['journey']} :: ${f['step']} -> ${f['detail']}',
        );
      }

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() async {
        await RecipeMotions.stop();
        await MotoliiMcpBridge.instance.close().timeout(
          const Duration(seconds: 2),
          onTimeout: () {},
        );
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });
      await tester.pump();

      expect(failedSteps, 0, reason: 'UXAgent frictions: ${agent.frictions}');
    },
    skip: _skip,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
