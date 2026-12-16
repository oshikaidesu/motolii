// Verifies the Effects & Fonts 2D map: cluster island labels, zoom/fit bar, zero tile overlap, and portrait dock.
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/workspace/dock/map/shelf_map.dart';
import 'package:motolii/workspace/dock/map/shelf_map_view.dart';

void main() {
  testWidgets(
    'ShelfMapView renders cluster island labels, zoom bar, and zero overlapping tiles',
    (tester) async {
      const w = 1120.0;
      const h = 640.0;
      tester.view.physicalSize = const Size(w * 2, h * 2);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.reset);

      final fxMap = ShelfMap('effects_preview');
      addTearDown(fxMap.dispose);
      final clusters = [
        ('Blur', const Offset(390, 290), const Color(0xFF38BDF8)),
        ('Glitch', const Offset(1020, 290), const Color(0xFFFF4DCA)),
        ('Stylize', const Offset(705, 450), const Color(0xFFA855F7)),
        ('Color', const Offset(430, 620), const Color(0xFFFFB547)),
        ('Distortion', const Offset(990, 620), const Color(0xFF10B981)),
      ];
      final positions = <String, Offset>{};
      final names = <String, String>{};
      final groups = <String, String>{};
      final tiles = <(String, Widget)>[];
      final rng = math.Random(42);
      for (final (label, center, col) in clusters) {
        for (var i = 0; i < 24; i++) {
          final angle = i * 2.39996;
          final rad = 34 + math.sqrt(i) * 44;
          final id = '${label.toLowerCase()}_$i';
          positions[id] = Offset(
            center.dx + math.cos(angle) * rad + (rng.nextDouble() - 0.5) * 26,
            center.dy +
                math.sin(angle) * rad * 0.72 +
                (rng.nextDouble() - 0.5) * 26,
          );
          names[id] = '$label FX ${i + 1}';
          groups[id] = label;
          tiles.add((id, ColoredBox(color: col)));
        }
      }
      fxMap.places.value = positions;

      await tester.pumpWidget(
        WidgetsApp(
          color: Grey.g07,
          debugShowCheckedModeBanner: false,
          pageRouteBuilder: <T>(settings, builder) =>
              PageRouteBuilder<T>(pageBuilder: (c, _, _) => builder(c)),
          home: Container(
            color: WindowTokens.body,
            child: ShelfMapView(
              fxMap,
              tiles,
              aspect: 16 / 9,
              picked: 'glitch_0',
              names: names,
              groups: groups,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Cluster island labels and zoom controls must be visible.
      for (final label in const [
        'Blur',
        'Glitch',
        'Stylize',
        'Color',
        'Distortion',
      ]) {
        expect(find.text(label), findsOneWidget);
      }
      expect(
        find.byKey(const ValueKey('ws-map-effects_preview-zoom-in')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('ws-map-effects_preview-zoom-fit')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('ws-map-effects_preview-labels')),
        findsOneWidget,
      );

      // Zoom in updates the zoom indicator from Fit to a percentage, Fit resets it.
      await tester.tap(
        find.byKey(const ValueKey('ws-map-effects_preview-zoom-in')),
      );
      await tester.pumpAndSettle();
      expect(find.text('140%'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('ws-map-effects_preview-zoom-fit')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Fit'), findsOneWidget);

      // Assert ZERO overlaps between any rendered tile rectangles.
      final tileFinders = find.byWidgetPredicate((w) {
        if (w is! Positioned || w.key is! ValueKey<String>) return false;
        final v = (w.key as ValueKey<String>).value;
        return v.startsWith('ws-map-effects_preview-') &&
            !v.contains('-island-') &&
            !v.contains('-zoom-') &&
            !v.endsWith('-labels') &&
            !v.endsWith('-forces') &&
            !v.endsWith('-prev') &&
            !v.endsWith('-next') &&
            !v.endsWith('-refresh');
      });
      final rects = [
        for (final el in tileFinders.evaluate())
          tester.getRect(find.byElementPredicate((e) => e == el)),
      ];
      expect(rects.length, greaterThan(60));
      for (var i = 0; i < rects.length; i++) {
        for (var j = i + 1; j < rects.length; j++) {
          expect(
            rects[i].deflate(0.5).overlaps(rects[j].deflate(0.5)),
            isFalse,
            reason: 'Tiles $i and $j overlapped: ${rects[i]} vs ${rects[j]}',
          );
        }
      }
    },
  );

  testWidgets('ShelfMapView portrait vertical dock (phone-like 360x700)', (
    tester,
  ) async {
    const w = 360.0;
    const h = 700.0;
    tester.view.physicalSize = const Size(w * 2, h * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);

    final fxMap = ShelfMap('effects_portrait');
    addTearDown(fxMap.dispose);
    final clusters = [
      ('Blur', const Offset(110, 140), const Color(0xFF38BDF8)),
      ('Glitch', const Offset(250, 190), const Color(0xFFFF4DCA)),
      ('Stylize', const Offset(180, 320), const Color(0xFFA855F7)),
      ('Color', const Offset(120, 460), const Color(0xFFFFB547)),
      ('Distortion', const Offset(245, 500), const Color(0xFF10B981)),
    ];
    final positions = <String, Offset>{};
    final names = <String, String>{};
    final groups = <String, String>{};
    final tiles = <(String, Widget)>[];
    final rng = math.Random(7);
    for (final (label, center, col) in clusters) {
      for (var i = 0; i < 16; i++) {
        final angle = i * 2.39996;
        final rad = 22 + math.sqrt(i) * 26;
        final id = '${label.toLowerCase()}_$i';
        positions[id] = Offset(
          center.dx + math.cos(angle) * rad + (rng.nextDouble() - 0.5) * 14,
          center.dy + math.sin(angle) * rad + (rng.nextDouble() - 0.5) * 14,
        );
        names[id] = '$label FX ${i + 1}';
        groups[id] = label;
        tiles.add((id, ColoredBox(color: col)));
      }
    }
    fxMap.places.value = positions;

    final animatedIds = <String>{};
    await tester.pumpWidget(
      WidgetsApp(
        color: Grey.g07,
        debugShowCheckedModeBanner: false,
        pageRouteBuilder: <T>(settings, builder) =>
            PageRouteBuilder<T>(pageBuilder: (c, _, _) => builder(c)),
        home: Container(
          color: WindowTokens.body,
          child: ShelfMapView(
            fxMap,
            tiles,
            aspect: 16 / 9,
            picked: 'glitch_0',
            names: names,
            groups: groups,
            onApply: (_) {},
            actionLabel: (_) => 'Add',
            detailBuilder: (id, _, _, animate) {
              if (animate) animatedIds.add(id);
              return tiles.firstWhere((e) => e.$1 == id).$2;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Portrait view keeps picked tile live at any zoom, and similarity strip keeps >= 12 items (never collapsed to 3).
    expect(animatedIds, contains('glitch_0'));
    final alikeFinder = find.byWidgetPredicate(
      (w) =>
          w.key is ValueKey<String> &&
          (w.key as ValueKey<String>).value.startsWith(
            'ws-alike-effects_portrait-',
          ),
    );
    expect(alikeFinder.evaluate().length, greaterThanOrEqualTo(12));

    // Zooming out to Fit stops ambient neighbor animations while keeping the picked tile live.
    animatedIds.clear();
    await tester.tap(
      find.byKey(const ValueKey('ws-map-effects_portrait-zoom-fit')),
    );
    await tester.pumpAndSettle();
    expect(animatedIds, {'glitch_0'});

    for (var step = 0; step < 4; step++) {
      await tester.tap(
        find.byKey(const ValueKey('ws-map-effects_portrait-zoom-in')),
      );
      await tester.pumpAndSettle();
    }
    expect(animatedIds.length, greaterThan(1));
  });
}
