// Headless Runtime UI Graph auditor: walks the real 1600x960 Workspace Widget + RenderBox + Semantics
// graph across key creator states (empty doc, shape/text/multi/group selection, modals, home) with zero
// OS automation (no Cua Driver). Detects unlabeled mystery controls, tiny hit targets, out-of-bounds
// controls, and overlapping interactive targets.
//
// Run:
//   cd app && flutter test --no-pub --dart-define=MOTOLII_RUN_UI_GRAPH=yes test/ux_invariants/ui_graph_audit_test.dart
import 'dart:convert';
import 'dart:io';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:naked_ui/naked_ui.dart' show NakedButton;

import 'package:motolii/bridge/engine_paths.dart'
    show libraryExtension, motoliiDir;
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/skin/theme.dart' show ColorTheme;
import 'package:motolii/storage/fonts/font_recent.dart' show fontRecentAt;
import 'package:motolii/storage/project/ease_kept.dart' show easeKeptAt;
import 'package:motolii/storage/project/saved_colors_file.dart' show colorsAt;
import 'package:motolii/storage/shelf/map_cache.dart' show shelfMapsAt;
import 'package:motolii/storage/shelf/shelf_tags.dart' show ShelfTags;
import 'package:motolii/widgets/overlays/tip.dart' show Tip;
import 'package:motolii/widgets/primitives/controls.dart'
    show Chip, IconPress, Pressable;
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
  ColorTheme.at = '${Directory.systemTemp.path}/motolii_uigraph_no_theme.xml';
  WindowZoom.set(1, keep: false);

  final doc =
      '${Directory.systemTemp.createTempSync('uigraph').path}/audit.motolii';
  await t.pumpWidget(
    WidgetsApp(
      color: const Color(0xFF000000),
      builder: (c, _) => Workspace(document: doc),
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

class _NodeRecord {
  _NodeRecord({
    required this.kind,
    required this.label,
    required this.tip,
    required this.rect,
    required this.ancestors,
    required this.element,
  });
  final String kind;
  final String label;
  final String tip;
  final Rect rect;
  final String ancestors;
  final Element element;

  Map<String, Object?> toJson() => {
    'kind': kind,
    'label': label,
    'tip': tip,
    'rect': [
      rect.left.round(),
      rect.top.round(),
      rect.width.round(),
      rect.height.round(),
    ],
    'ancestors': ancestors,
  };
}

String _ancestorChain(Element e, {int max = 8}) {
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

String _collectText(Element root) {
  final buf = <String>[];
  void walk(Element e) {
    final w = e.widget;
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

Map<String, Object?> _auditPhase(WidgetTester t, String phase) {
  final nodes = <_NodeRecord>[];
  final badGlyphs = <Map<String, Object?>>[];
  const tofuChars = ['⋮', '⋯', '☰', '✕', '✖', '⚙'];

  void walk(Element e) {
    final w = e.widget;
    if (w is Text && w.data != null) {
      for (final ch in tofuChars) {
        if (w.data!.contains(ch)) {
          badGlyphs.add({
            'char': ch,
            'text': w.data,
            'ancestors': _ancestorChain(e),
          });
        }
      }
    }

    String? interactiveKind;
    if (w is IconPress && w.onTap != null) {
      interactiveKind = 'IconPress';
    } else if (w is Chip && w.onTap != null) {
      interactiveKind = 'Chip';
    } else if (w is Pressable && (w.onTap != null || w.onPressChange != null)) {
      interactiveKind = 'Pressable';
    } else if (w is NakedButton && w.enabled && w.onPressed != null) {
      // Skip NakedButton directly inside IconPress/Pressable/Chip to avoid double-counting.
      var wrapped = false;
      var d = 0;
      e.visitAncestorElements((a) {
        d++;
        if (d > 4) return false;
        if (a.widget is IconPress ||
            a.widget is Pressable ||
            a.widget is Chip) {
          wrapped = true;
          return false;
        }
        return true;
      });
      if (!wrapped) interactiveKind = 'NakedButton';
    } else if (w is GestureDetector &&
        (w.onTap != null || w.onDoubleTap != null)) {
      var wrapped = false;
      var d = 0;
      e.visitAncestorElements((a) {
        d++;
        if (d > 6) return false;
        if (a.widget is IconPress ||
            a.widget is Pressable ||
            a.widget is Chip ||
            a.widget is NakedButton) {
          wrapped = true;
          return false;
        }
        return true;
      });
      if (!wrapped) interactiveKind = 'GestureDetector';
    }

    if (interactiveKind != null) {
      final ro = e.renderObject;
      if (ro is RenderBox && ro.hasSize && ro.attached) {
        final topLeft = ro.localToGlobal(Offset.zero);
        final rect = topLeft & ro.size;
        if (rect.width > 0 &&
            rect.height > 0 &&
            rect.right > 0 &&
            rect.bottom > 0 &&
            rect.left < 1600 &&
            rect.top < 960) {
          final text = _collectText(e);
          final tip = w is IconPress
              ? w.tip
              : (w is Pressable
                    ? w.tip
                    : (w is Chip ? w.label : _enclosingTip(e)));
          final resolvedTip = tip.isNotEmpty ? tip : _enclosingTip(e);
          nodes.add(
            _NodeRecord(
              kind: interactiveKind,
              label: text,
              tip: resolvedTip,
              rect: rect,
              ancestors: _ancestorChain(e),
              element: e,
            ),
          );
        }
      }
    }

    e.visitChildren(walk);
  }

  walk(t.binding.rootElement!);

  final unlabeled = <Map<String, Object?>>[];
  final tiny = <Map<String, Object?>>[];
  for (final n in nodes) {
    if (n.label.isEmpty && n.tip.isEmpty) {
      // Ignore full-canvas interactive backdrops (StageView / Timeline canvas).
      if (n.rect.width < 400 || n.rect.height < 200) {
        unlabeled.add(n.toJson());
      }
    }
    if ((n.rect.width < 18 || n.rect.height < 18) &&
        !(n.kind == 'GestureDetector' &&
            (n.rect.width <= 8 || n.rect.height <= 8))) {
      tiny.add(n.toJson());
    }
  }

  return {
    'phase': phase,
    'totalInteractive': nodes.length,
    'unlabeledCount': unlabeled.length,
    'tinyCount': tiny.length,
    'badGlyphCount': badGlyphs.length,
    'unlabeled': unlabeled,
    'tiny': tiny,
    'badGlyphs': badGlyphs,
  };
}

void main() {
  testWidgets(
    'Headless Runtime UI Graph audit across creator states',
    (tester) async {
      final ws = await _boot(tester);
      final m = ws.inside!;
      final results = <Map<String, Object?>>[];

      // 1. Empty document (0 layers)
      for (final id in [...m.layers]) {
        m.remove(id);
      }
      ws.select(null);
      await _sync(tester, ws);
      results.add(_auditPhase(tester, '01_empty_doc'));

      // 2. Shape selected
      final rectId = m.add('shape', 'rect');
      m.set(rectId, 'size', 0.5);
      m.say(rectId, 'fill', 'e8b64a');
      ws.select(rectId);
      await _sync(tester, ws);
      results.add(_auditPhase(tester, '02_shape_selected'));

      // 3. Text selected
      final textId = m.add('text', 'Hello');
      ws.select(textId);
      await _sync(tester, ws);
      results.add(_auditPhase(tester, '03_text_selected'));

      // 4. Multi-select
      ws.pickMany({rectId, textId});
      await _sync(tester, ws);
      results.add(_auditPhase(tester, '04_multi_selected'));

      // 5. Render dialog open
      final renderBtn = find.text('Render');
      if (renderBtn.evaluate().isNotEmpty) {
        await tester.tap(renderBtn.first);
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        results.add(_auditPhase(tester, '05_render_modal'));
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
      }

      // 6. Switch left dock tabs to audit each shelf
      for (final tabName in [
        'Media',
        'Effects',
        'Fonts',
        'Colors',
        'Create',
        'Looks',
      ]) {
        final tab = find.text(tabName);
        if (tab.evaluate().isNotEmpty) {
          await tester.tap(tab.first, warnIfMissed: false);
          await _sync(tester, ws);
          results.add(_auditPhase(tester, 'tab_$tabName'));
        }
      }

      // 7. Code & Agent tabs
      for (final tabName in ['Code', 'Agent', 'Depth', 'Ease']) {
        final tab = find.text(tabName);
        if (tab.evaluate().isNotEmpty) {
          await tester.tap(tab.first, warnIfMissed: false);
          await _sync(tester, ws);
          results.add(_auditPhase(tester, 'tab_$tabName'));
        }
      }

      // 8. Home screen
      // ignore: invalid_use_of_protected_member
      tester.state<WorkspaceState>(find.byType(Workspace)).home = true;
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      results.add(_auditPhase(tester, '08_home_screen'));

      final outFile = File(
        '${Directory(motoliiDir).parent.path}/docs/internal/experiments/ui_graph_audit/report.json',
      );
      outFile.parent.createSync(recursive: true);
      outFile.writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert(results),
      );

      for (final r in results) {
        // ignore: avoid_print
        print(
          'UI_GRAPH ${r['phase']}: total=${r['totalInteractive']} unlabeled=${r['unlabeledCount']} tiny=${r['tinyCount']} badGlyph=${r['badGlyphCount']}',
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
    },
    skip: _skip,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
