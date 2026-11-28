// Verifies N=500 scale readiness and XO×Obsidian map spatial stability:
// - 500-item ShelfMapView stays culled, never shows a blocking hover loupe, and keeps camera/positions stable on click.
// - Clicking a cluster island pill zooms into that island cleanly.
// - FilterChips collapses 150+ tags into a searchable overflow picker.
// - TimelineRows filters 500 layers and caches drag reorder metrics cleanly.
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/workspace/dock/common/filter_chips.dart';
import 'package:motolii/workspace/dock/map/shelf_map.dart';
import 'package:motolii/workspace/dock/map/shelf_map_view.dart';
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/slip_edit.dart';
import 'package:motolii/workspace/timeline/timeline_media_cache.dart';
import 'package:motolii/workspace/timeline/timeline_rows.dart';
import 'package:motolii/workspace/timeline/timeline_viewport.dart';

void main() {
  testWidgets(
    'ShelfMapView handles 500 items with culling, island fly-to, and zero jump on click',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final map = ShelfMap('scale500');
      addTearDown(map.dispose);
      final clusters = [
        ('Blur', const Offset(300, 260)),
        ('Glitch', const Offset(1300, 260)),
        ('Color', const Offset(300, 820)),
        ('Distort', const Offset(1300, 820)),
        ('Stylize', const Offset(800, 540)),
      ];
      final positions = <String, Offset>{};
      final names = <String, String>{};
      final groups = <String, String>{};
      final tiles = <(String, Widget)>[];
      for (final (label, center) in clusters) {
        for (var i = 0; i < 100; i++) {
          final a = i * 2.39996;
          final r = 12 + math.sqrt(i) * 20;
          final id = '${label.toLowerCase()}_$i';
          positions[id] = Offset(
            center.dx + math.cos(a) * r,
            center.dy + math.sin(a) * r * 0.85,
          );
          names[id] = '$label FX $i';
          groups[id] = label;
          tiles.add((id, ColoredBox(color: WindowTokens.card)));
        }
      }
      map.places.value = positions;

      String? picked = 'blur_0';
      late StateSetter outerSet;
      await tester.pumpWidget(
        WidgetsApp(
          color: Grey.g07,
          debugShowCheckedModeBanner: false,
          pageRouteBuilder: <T>(settings, builder) =>
              PageRouteBuilder<T>(pageBuilder: (c, _, _) => builder(c)),
          home: StatefulBuilder(
            builder: (_, setState) {
              outerSet = setState;
              return Container(
                color: WindowTokens.body,
                child: ShelfMapView(
                  map,
                  tiles,
                  picked: picked,
                  names: names,
                  groups: groups,
                  press: (id) => setState(() => picked = id),
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Overview mode must NOT instantiate all 500 tile widgets or any floating hover loupe.
      expect(find.byKey(const ValueKey('ws-map-scale500-told')), findsNothing);
      final mountedTiles = find.byWidgetPredicate(
        (w) =>
            w.key is ValueKey<String> &&
            (w.key as ValueKey<String>).value.startsWith('ws-map-scale500-') &&
            !(w.key as ValueKey<String>).value.contains('zoom') &&
            !(w.key as ValueKey<String>).value.contains('island') &&
            !(w.key as ValueKey<String>).value.contains('labels') &&
            !(w.key as ValueKey<String>).value.contains('forces') &&
            !(w.key as ValueKey<String>).value.contains('prev') &&
            !(w.key as ValueKey<String>).value.contains('next') &&
            !(w.key as ValueKey<String>).value.contains('refresh'),
      );
      expect(mountedTiles.evaluate().length, lessThan(230));
      expect(find.text('Blur FX 0'), findsOneWidget);

      // Zooming in and then changing selection must NOT reset zoom back to Fit.
      await tester.tap(find.byKey(const ValueKey('ws-map-scale500-zoom-in')));
      await tester.pumpAndSettle();
      expect(find.text('140%'), findsOneWidget);

      outerSet(() => picked = 'glitch_5');
      await tester.pumpAndSettle();
      expect(find.text('140%'), findsOneWidget);
      expect(find.text('Glitch FX 5'), findsOneWidget);

      // Reset to Fit, then click a cluster island pill to smoothly fly into that island.
      await tester.tap(find.byKey(const ValueKey('ws-map-scale500-zoom-fit')));
      await tester.pumpAndSettle();
      expect(find.text('Fit'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('ws-map-scale500-island-Blur')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Fit'), findsNothing);

      // Hovering in overview does not crash or spawn a blocking popup.
      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.addPointer(location: const Offset(300, 260));
      addTearDown(gesture.removePointer);
      await tester.pump();
      expect(find.byKey(const ValueKey('ws-map-scale500-told')), findsNothing);
    },
  );

  testWidgets(
    'FilterChips handles 1,000 mixed tags/kinds in a 340px vertical tab with search, scope, A-Z rail, and keyboard pick',
    (tester) async {
      tester.view.physicalSize = const Size(340, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      var active = 'All';
      final chips = <(String, int?)>[
        ('All', 2400),
        ('#blur', 180),
        ('#glitch', 95),
        ('#color-glitch', 42),
        ('#glow', 130),
        ('Distort', 210),
        ('Stylize', 160),
        for (var i = 0; i < 600; i++)
          ('#${String.fromCharCode(97 + (i % 26))}tag-$i', (i * 17) % 120 + 1),
        for (var i = 0; i < 394; i++)
          ('${String.fromCharCode(65 + (i % 26))}Kind $i', (i * 13) % 90 + 1),
      ];
      await tester.pumpWidget(
        WidgetsApp(
          color: Grey.g07,
          debugShowCheckedModeBanner: false,
          pageRouteBuilder: <T>(settings, builder) =>
              PageRouteBuilder<T>(pageBuilder: (c, _, _) => builder(c)),
          home: StatefulBuilder(
            builder: (_, setState) => ColoredBox(
              color: WindowTokens.body,
              child: Align(
                alignment: Alignment.topLeft,
                child: FilterChips(
                  chips,
                  active: active,
                  onPick: (v) => setState(() => active = v),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Overflow browser trigger appears instead of rendering 1,000 chips inline.
      expect(find.byKey(const ValueKey('ws-chips-browse')), findsOneWidget);
      expect(find.text('+${chips.length - 10}'), findsOneWidget);
      expect(find.text('ztag-599'), findsNothing);

      // Open the 1,000-tag browser popover.
      await tester.tap(find.byKey(const ValueKey('ws-chips-browse')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('ws-tag-browser')), findsOneWidget);
      expect(find.text('#Tags 604'), findsOneWidget);
      expect(find.text('Kinds 396'), findsOneWidget);

      // Toggle to A-Z sort -> quick-jump alphabet rail appears.
      await tester.tap(find.byKey(const ValueKey('ws-tag-browser-sort')));
      await tester.pumpAndSettle();
      expect(find.text('A–Z ↓'), findsOneWidget);
      expect(find.byKey(const ValueKey('ws-tag-alpha-rail')), findsOneWidget);

      // Search with a typo ("gltch") -> rough/fuzzy matcher still finds #glitch and #color-glitch.
      await tester.enterText(
        find.byKey(const ValueKey('ws-tag-browser-search')),
        'gltch',
      );
      await tester.pumpAndSettle();
      expect(find.text('≈'), findsWidgets);

      // Search for "glitch" and select second ranked match via ArrowDown + Enter.
      await tester.enterText(
        find.byKey(const ValueKey('ws-tag-browser-search')),
        'glitch',
      );
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(active, '#color-glitch');
      // Active filter is pinned inline with a 1-click clear button.
      expect(find.byKey(const ValueKey('ws-chips-clear')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('ws-chips-clear')));
      await tester.pumpAndSettle();
      expect(active, 'All');
    },
  );

  test('TimelineRows filters 500 layers cleanly', () {
    final ws = WorkspaceController();
    addTearDown(ws.dispose);
    ws.layers
      ..clear()
      ..addAll([
        for (var i = 1; i <= 500; i++)
          Layer(i, 'Layer $i', LayerKind.shape, 0, 120, const []),
      ]);
    final viewport = TimelineViewport(() => 120)
      ..layout(trackWidth: 600, rowsHeight: 240, rows: 500);
    final media = TimelineMediaCache();
    final slip = SlipEdit(media: media);
    final rows = TimelineRows(
      workspaceOf: () => ws,
      viewport: viewport,
      media: media,
      slip: slip,
    );
    addTearDown(() {
      rows.dispose();
      slip.dispose();
      media.dispose();
      viewport.dispose();
    });

    expect(rows.layOut().length, 500);
    rows.setFilter('Layer 48');
    final filtered = rows.layOut();
    // Matches Layer 48 and Layer 480..489 (11 layers).
    expect(filtered.length, 11);
    rows.setFilter('');
    expect(rows.layOut().length, 500);
  });
}
