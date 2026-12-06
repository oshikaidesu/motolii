// GPU painters for the map view backdrop grid, biome atmospheres, neighbor links, and satellite micro-map.
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/workspace/dock/map/map_layout.dart';

class MapGridPainter extends CustomPainter {
  const MapGridPainter();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = WindowTokens.body);
    const step = 24.0;
    final dot = Paint()..color = Grey.g26.withValues(alpha: 0.45);
    for (var y = step / 2; y < size.height; y += step) {
      for (var x = step / 2; x < size.width; x += step) {
        canvas.drawCircle(Offset(x, y), 0.85, dot);
      }
    }
  }

  @override
  bool shouldRepaint(MapGridPainter oldDelegate) => false;
}

/// Single-pass painter for biome atmospheres, neighbor links, and satellite overview
/// when zoomed out past 180 simultaneous items.
class OpenWorldPainter extends CustomPainter {
  OpenWorldPainter({
    required this.layout,
    required this.shownIds,
    required this.shownSig,
    required this.palette,
    required this.zones,
    required this.picked,
    required this.over,
    required this.view,
    required this.neighborsOf,
    required Listenable repaint,
  }) : super(repaint: repaint);

  final MapLayoutData layout;
  final Set<String> shownIds;
  final int shownSig;
  final Map<String, Color> palette;
  final List<ClusterZone> zones;
  final String? picked;
  final ValueNotifier<String?> over;
  final TransformationController view;
  final List<String> Function(String id) neighborsOf;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = view.value.storage[0].clamp(0.05, 16.0);
    final screenW = layout.tileW * scale;
    final screenH = layout.tileH * scale;
    final inv = Matrix4.tryInvert(view.value);
    var visibleCount = shownIds.length;
    if (inv != null && (screenW >= 24.0 || screenH >= 16.0)) {
      final vis = MatrixUtils.transformRect(
        inv,
        Offset.zero & layout.room,
      ).inflate(math.max(layout.tileW, layout.tileH));
      var c = 0;
      for (final id in shownIds) {
        final r = layout.rectOf(id);
        if (r != null && r.overlaps(vis)) {
          c++;
          if (c > 180) break;
        }
      }
      visibleCount = c;
    }
    final detailMode =
        (screenW >= 24.0 || screenH >= 16.0) && visibleCount <= 180;

    // 1. Soft overlapping biome atmospheres.
    for (final z in zones) {
      final wideRad = z.radius * 1.45;
      final rect = Rect.fromCircle(center: z.center, radius: wideRad);
      final paint = Paint()
        ..shader = RadialGradient(
          colors: [
            z.color.withValues(alpha: 0.11),
            z.color.withValues(alpha: 0.045),
            z.color.withValues(alpha: 0.0),
          ],
          stops: const [0.0, 0.55, 1.0],
        ).createShader(rect);
      canvas.drawCircle(z.center, wideRad, paint);
    }

    final hovered = over.value;
    final active = (hovered != null && shownIds.contains(hovered))
        ? hovered
        : (picked != null && shownIds.contains(picked))
        ? picked
        : null;
    final neighbors = active == null ? const <String>[] : neighborsOf(active);
    final neighborSet = neighbors.toSet();

    // 2. Neighbor links from active item to its closest similar items.
    if (active != null && layout.centers[active] != null) {
      final origin = layout.centers[active]!;
      final linePaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = (1.3 / scale).clamp(0.4, 4.0);
      for (var i = 0; i < neighbors.length; i++) {
        final target = layout.centers[neighbors[i]];
        if (target == null) continue;
        final strength = 1.0 - (i / math.max(1, neighbors.length)) * 0.55;
        final tint = palette[active] ?? WindowTokens.accent;
        linePaint.color = tint.withValues(alpha: 0.65 * strength);
        canvas.drawLine(origin, target, linePaint);
      }
    }

    // 3. Background dots for filtered-out items and satellite overview when zoomed out.
    final tilePaint = Paint()..style = PaintingStyle.fill;
    final ringPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = (1.4 / scale).clamp(0.5, 4.5);
    final hasFocus = hovered != null && shownIds.contains(hovered);

    for (final MapEntry(key: id, value: center) in layout.centers.entries) {
      final col = palette[id] ?? Grey.g63;
      if (!shownIds.contains(id)) {
        tilePaint.color = col.withValues(alpha: 0.14);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromCenter(
              center: center,
              width: layout.tileW * 0.45,
              height: layout.tileH * 0.45,
            ),
            Radius.circular(2 / scale),
          ),
          tilePaint,
        );
        continue;
      }
      final isActive = id == active;
      final isPicked = id == picked;
      final isNeighbor = neighborSet.contains(id);
      if (detailMode) {
        if (isActive || isPicked || isNeighbor) {
          final r = Rect.fromCenter(
            center: center,
            width: layout.tileW + (8 / scale),
            height: layout.tileH + (8 / scale),
          );
          tilePaint.color = (isPicked ? WindowTokens.accent : col).withValues(
            alpha: isActive || isPicked ? 0.3 : 0.14,
          );
          canvas.drawRRect(
            RRect.fromRectAndRadius(r, Radius.circular(5 / scale)),
            tilePaint,
          );
        }
        continue;
      }
      final alpha = isActive || isPicked
          ? 1.0
          : isNeighbor
          ? 0.94
          : hasFocus
          ? 0.46
          : 0.85;
      final rect = Rect.fromCenter(
        center: center,
        width: layout.tileW * 0.92,
        height: layout.tileH * 0.92,
      );
      final rad = Radius.circular((3.0 / scale).clamp(2.0, 14.0));
      tilePaint.color = col.withValues(alpha: alpha);
      canvas.drawRRect(RRect.fromRectAndRadius(rect, rad), tilePaint);
      if (isPicked || isActive) {
        ringPaint.color = isPicked ? WindowTokens.accent : Grey.g95;
        canvas.drawRRect(
          RRect.fromRectAndRadius(rect.inflate(3.0 / scale), rad),
          ringPaint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(OpenWorldPainter old) =>
      old.layout != layout ||
      old.shownSig != shownSig ||
      old.picked != picked ||
      old.zones.length != zones.length ||
      !identical(old.palette, palette);
}
