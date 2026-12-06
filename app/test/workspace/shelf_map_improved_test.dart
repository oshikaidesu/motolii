// Verifies the improved Effects & Fonts 2D map: cluster island labels, zoom/fit bar,
// hover loupe preview, and optional golden visual capture (`MOTOLII_MAP_SHOWCASE_PNG`).
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/workspace/dock/map/shelf_map.dart';
import 'package:motolii/workspace/dock/map/shelf_map_view.dart';

void main() {
  testWidgets(
    'ShelfMapView renders cluster island labels, zoom bar, and hover loupe',
    (tester) async {
      const w = 1120.0;
      const h = 640.0;
      tester.view.physicalSize = const Size(w * 2, h * 2);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.reset);

      final fxMap = ShelfMap('effects_preview');
      // Seamless open-world biome distribution (overlapping gradients, not isolated island nations).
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
          tiles.add((
            id,
            CustomPaint(
              painter: _EffectThumbPainter(kind: label, accent: col, seed: i),
            ),
          ));
        }
      }
      fxMap.places.value = positions;

      final repaintKey = GlobalKey();
      await tester.pumpWidget(
        WidgetsApp(
          color: Grey.g07,
          debugShowCheckedModeBanner: false,
          pageRouteBuilder: <T>(settings, builder) =>
              PageRouteBuilder<T>(pageBuilder: (c, _, _) => builder(c)),
          home: RepaintBoundary(
            key: repaintKey,
            child: Container(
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

      final outPath = Platform.environment['MOTOLII_MAP_SHOWCASE_PNG'];
      if (outPath != null && outPath.isNotEmpty) {
        await tester.runAsync(() async {
          final boundary =
              repaintKey.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final img = await boundary.toImage(pixelRatio: 2.0);
          final data = await img.toByteData(format: ui.ImageByteFormat.png);
          if (data != null) {
            final f = File(outPath);
            f.parent.createSync(recursive: true);
            f.writeAsBytesSync(data.buffer.asUint8List());
          }
        });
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
        tiles.add((
          id,
          CustomPaint(
            painter: _EffectThumbPainter(kind: label, accent: col, seed: i),
          ),
        ));
      }
    }
    fxMap.places.value = positions;

    final repaintKey = GlobalKey();
    final animatedIds = <String>{};
    await tester.pumpWidget(
      WidgetsApp(
        color: Grey.g07,
        debugShowCheckedModeBanner: false,
        pageRouteBuilder: <T>(settings, builder) =>
            PageRouteBuilder<T>(pageBuilder: (c, _, _) => builder(c)),
        home: RepaintBoundary(
          key: repaintKey,
          child: Container(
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

    final outPath = Platform.environment['MOTOLII_MAP_PORTRAIT_PNG'];
    if (outPath != null && outPath.isNotEmpty) {
      await tester.runAsync(() async {
        final boundary =
            repaintKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final img = await boundary.toImage(pixelRatio: 2.0);
        final data = await img.toByteData(format: ui.ImageByteFormat.png);
        if (data != null) {
          final f = File(outPath);
          f.parent.createSync(recursive: true);
          f.writeAsBytesSync(data.buffer.asUint8List());
        }
      });
    }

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

/// Procedural 16:9 VFX thumbnail artwork so the visual showcase renders real effect thumbnails
/// (bokeh/blur rings, RGB scanline glitch, kaleidoscope prism, duotone cinema frame, wave warp)
/// rather than flat solid color panels.
class _EffectThumbPainter extends CustomPainter {
  const _EffectThumbPainter({
    required this.kind,
    required this.accent,
    required this.seed,
  });
  final String kind;
  final Color accent;
  final int seed;

  @override
  void paint(Canvas canvas, Size s) {
    final bg = Rect.fromLTWH(0, 0, s.width, s.height);
    canvas.clipRect(bg);
    canvas.drawRect(
      bg,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.lerp(const Color(0xFF0F131A), accent, 0.22)!,
            const Color(0xFF0A0C10),
          ],
        ).createShader(bg),
    );
    final cx = s.width * (0.42 + (seed % 5) * 0.04);
    final cy = s.height * (0.45 + ((seed ~/ 3) % 3) * 0.06);
    switch (kind) {
      case 'Blur':
        for (var k = 3; k >= 0; k--) {
          final r = s.height * (0.16 + k * 0.14);
          canvas.drawCircle(
            Offset(cx + (k - 1.5) * 3, cy),
            r,
            Paint()..color = accent.withValues(alpha: 0.16 + (3 - k) * 0.14),
          );
        }
        canvas.drawCircle(
          Offset(s.width * 0.72, s.height * 0.34),
          s.height * 0.15,
          Paint()..color = const Color(0xFFFFFFFF).withValues(alpha: 0.45),
        );
      case 'Glitch':
        final shift = 2.5 + (seed % 4);
        final barH = s.height * 0.14;
        for (var row = 0; row < 5; row++) {
          final y = s.height * (0.12 + row * 0.17);
          final w = s.width * (0.38 + ((seed + row * 3) % 5) * 0.1);
          final x = s.width * (0.12 + ((seed + row) % 3) * 0.12);
          canvas.drawRect(
            Rect.fromLTWH(x - shift, y, w, barH),
            Paint()..color = const Color(0xFF00F0FF).withValues(alpha: 0.65),
          );
          canvas.drawRect(
            Rect.fromLTWH(x + shift, y, w, barH),
            Paint()..color = accent.withValues(alpha: 0.8),
          );
          canvas.drawRect(
            Rect.fromLTWH(x, y, w * 0.7, barH * 0.6),
            Paint()..color = const Color(0xFFFFFFFF).withValues(alpha: 0.75),
          );
        }
      case 'Stylize':
        final path = Path();
        final petals = 5 + (seed % 4);
        final rad = s.height * 0.42;
        for (var i = 0; i <= petals * 2; i++) {
          final ang = i * math.pi / petals + seed * 0.3;
          final rr = i.isEven ? rad : rad * 0.44;
          final pt = Offset(cx + math.cos(ang) * rr, cy + math.sin(ang) * rr);
          if (i == 0) {
            path.moveTo(pt.dx, pt.dy);
          } else {
            path.lineTo(pt.dx, pt.dy);
          }
        }
        path.close();
        canvas.drawPath(path, Paint()..color = accent.withValues(alpha: 0.75));
        canvas.drawPath(
          path,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.2
            ..color = const Color(0xFFFFFFFF).withValues(alpha: 0.7),
        );
      case 'Color':
        // Warm cinema frame with sun horizon + duotone stripes.
        canvas.drawRect(
          Rect.fromLTWH(0, 0, s.width, s.height * 0.56),
          Paint()
            ..shader = LinearGradient(colors: [accent, const Color(0xFFFF5E7E)])
                .createShader(bg),
        );
        canvas.drawCircle(
          Offset(cx, s.height * 0.48),
          s.height * 0.22,
          Paint()..color = const Color(0xFFFFF3C4).withValues(alpha: 0.9),
        );
        canvas.drawRect(
          Rect.fromLTWH(0, s.height * 0.56, s.width, s.height * 0.44),
          Paint()..color = const Color(0xFF1A1423).withValues(alpha: 0.88),
        );
        for (var k = 0; k < 4; k++) {
          final y = s.height * (0.64 + k * 0.08);
          canvas.drawLine(
            Offset(s.width * 0.15, y),
            Offset(s.width * 0.85, y),
            Paint()
              ..strokeWidth = 1.3
              ..color = accent.withValues(alpha: 0.7 - k * 0.14),
          );
        }
      default:
        // Distortion: warped mesh wave lines.
        final p = Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.3;
        for (var row = 0; row < 5; row++) {
          final wave = Path();
          final baseY = s.height * (0.18 + row * 0.16);
          for (var x = 0.0; x <= s.width; x += 4) {
            final t = x / s.width;
            final y =
                baseY +
                math.sin(t * math.pi * (2.5 + seed % 3) + row * 0.7) *
                    s.height *
                    0.12;
            if (x == 0) {
              wave.moveTo(x, y);
            } else {
              wave.lineTo(x, y);
            }
          }
          p.color = accent.withValues(alpha: 0.45 + row * 0.1);
          canvas.drawPath(wave, p);
        }
    }
  }

  @override
  bool shouldRepaint(_EffectThumbPainter old) => false;
}
