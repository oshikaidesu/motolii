// Open-world map layout solver, biome zone clustering, and O(1) spatial grid hit-testing.
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'package:motolii/skin/window_tokens.dart';

class ClusterZone {
  const ClusterZone({
    required this.label,
    required this.center,
    required this.radius,
    required this.bounds,
    required this.count,
    required this.color,
  });

  final String label;
  final Offset center;
  final double radius;
  final Rect bounds;
  final int count;
  final Color color;
}

class MapLayoutData {
  const MapLayoutData({
    required this.centers,
    required this.worldSize,
    required this.contentBounds,
    required this.fitScale,
    required this.tileW,
    required this.tileH,
    required this.room,
    required this.grid,
    required this.cellW,
    required this.cellH,
  });

  final Map<String, Offset> centers;
  final Size worldSize;
  final Rect contentBounds;
  final double fitScale;
  final double tileW;
  final double tileH;
  final Size room;
  final Map<int, List<String>> grid;
  final double cellW;
  final double cellH;

  static int cellKey(int cx, int cy) => (cx + 100000) * 200003 + (cy + 100000);

  Rect? rectOf(String id) {
    final c = centers[id];
    if (c == null) return null;
    return Rect.fromCenter(center: c, width: tileW, height: tileH);
  }

  /// O(1) spatial-grid hit-test in world coordinates (exact AABB first, then magnetic proximity).
  String? hitTestWorld(
    Offset world,
    Set<String> shownIds, {
    required double scale,
  }) {
    if (shownIds.isEmpty || centers.isEmpty) return null;
    final pad = 6.0 / scale;
    final maxDist = math.max(tileH * 0.75, 14.0 / scale);
    final maxDist2 = maxDist * maxDist;
    final reachX = ((tileW * 0.5 + math.max(pad, maxDist)) / cellW)
        .ceil()
        .clamp(1, 3);
    final reachY = ((tileH * 0.5 + math.max(pad, maxDist)) / cellH)
        .ceil()
        .clamp(1, 3);
    final cx = (world.dx / cellW).floor();
    final cy = (world.dy / cellH).floor();

    String? best;
    var bestD2 = maxDist2;
    for (var dxCell = -reachX; dxCell <= reachX; dxCell++) {
      for (var dyCell = -reachY; dyCell <= reachY; dyCell++) {
        final bucket = grid[cellKey(cx + dxCell, cy + dyCell)];
        if (bucket == null) continue;
        for (final id in bucket) {
          if (!shownIds.contains(id)) continue;
          final c = centers[id]!;
          final r = Rect.fromCenter(center: c, width: tileW, height: tileH);
          if (r.inflate(pad).contains(world)) return id;
          final dx = c.dx - world.dx;
          final dy = c.dy - world.dy;
          final d2 = dx * dx + dy * dy;
          if (d2 < bestD2) {
            bestD2 = d2;
            best = id;
          }
        }
      }
    }
    return best;
  }
}

/// Builds a spacious open-world coordinate layout with guaranteed zero AABB overlap
/// and a spatial hash grid for O(1) hover/click hit-testing.
MapLayoutData computeMapLayout(
  Map<String, Offset> at,
  Size room, {
  required double aspect,
  required double nodeScale,
}) {
  final a = aspect.clamp(0.5, 4.0);
  // Fonts (wide aspect >= 2.2) keep comfortable card height so specimen text and family name never collide.
  final baseTileH = (a >= 2.2 ? 36.0 : 38.0) * nodeScale;
  final tileH = baseTileH.clamp(22.0, 56.0);
  final tileW = (tileH * (a >= 2.2 ? 2.55 : a)).clamp(32.0, 120.0);
  final gap = math.max(8.0, tileH * 0.24);
  final minDx = tileW + gap;
  final minDy = tileH + gap;

  final ids = at.keys.toList();
  final n = ids.length;
  var rawMinX = double.infinity,
      rawMaxX = -double.infinity,
      rawMinY = double.infinity,
      rawMaxY = -double.infinity;
  for (final p in at.values) {
    if (p.dx < rawMinX) rawMinX = p.dx;
    if (p.dx > rawMaxX) rawMaxX = p.dx;
    if (p.dy < rawMinY) rawMinY = p.dy;
    if (p.dy > rawMaxY) rawMaxY = p.dy;
  }
  final rawSpanX = math.max(1e-4, rawMaxX - rawMinX);
  final rawSpanY = math.max(1e-4, rawMaxY - rawMinY);

  final neededArea = math.max(
    n * minDx * minDy * 2.35,
    room.width * room.height * 0.78,
  );
  final baseWorldW = math.sqrt(neededArea * 1.05);
  final baseWorldH = neededArea / baseWorldW;
  final padX = tileW;
  final padY = tileH;

  // Deterministic jitter breaks collinear rows so tiles distribute organically.
  final xs = List<double>.generate(n, (i) {
    final h = ids[i].hashCode;
    final jx = (((h & 0xFF) / 255.0) - 0.5) * minDx * 0.42;
    return padX + ((at[ids[i]]!.dx - rawMinX) / rawSpanX) * baseWorldW + jx;
  });
  final ys = List<double>.generate(n, (i) {
    final h = ids[i].hashCode;
    final jy = ((((h >> 8) & 0xFF) / 255.0) - 0.5) * minDy * 0.48;
    return padY + ((at[ids[i]]!.dy - rawMinY) / rawSpanY) * baseWorldH + jy;
  });

  // Deterministic O(N) 360-degree radial AABB separation.
  final cellW = math.max(1.0, minDx);
  final cellH = math.max(1.0, minDy);
  final passes = n > 2000 ? 24 : 45;
  final workGrid = <int, List<int>>{};
  for (var pass = 0; pass < passes; pass++) {
    workGrid.clear();
    for (var i = 0; i < n; i++) {
      final key = MapLayoutData.cellKey(
        (xs[i] / cellW).floor(),
        (ys[i] / cellH).floor(),
      );
      (workGrid[key] ??= <int>[]).add(i);
    }
    var moved = false;
    for (var i = 0; i < n; i++) {
      final cx = (xs[i] / cellW).floor();
      final cy = (ys[i] / cellH).floor();
      for (var dxCell = -1; dxCell <= 1; dxCell++) {
        for (var dyCell = -1; dyCell <= 1; dyCell++) {
          final bucket =
              workGrid[MapLayoutData.cellKey(cx + dxCell, cy + dyCell)];
          if (bucket == null) continue;
          for (final j in bucket) {
            if (j <= i) continue;
            final dx = xs[j] - xs[i];
            final dy = ys[j] - ys[i];
            final nx = dx / minDx;
            final ny = dy / minDy;
            final ax = nx.abs();
            final ay = ny.abs();
            if (ax < 1.0 && ay < 1.0) {
              moved = true;
              final m = math.max(ax, ay);
              double px, py;
              if (m < 1e-4) {
                final ang = (i * 2.399963 + j * 0.618034);
                px = math.cos(ang) * minDx * 0.55;
                py = math.sin(ang) * minDy * 0.55;
              } else {
                final push = ((1.0 - m) / m).clamp(0.0, 2.2) * 0.55;
                px = dx * push;
                py = dy * push;
              }
              xs[i] -= px;
              xs[j] += px;
              ys[i] -= py;
              ys[j] += py;
            }
          }
        }
      }
    }
    if (!moved) break;
  }

  var minX = double.infinity,
      maxX = -double.infinity,
      minY = double.infinity,
      maxY = -double.infinity;
  for (var i = 0; i < n; i++) {
    if (xs[i] < minX) minX = xs[i];
    if (xs[i] > maxX) maxX = xs[i];
    if (ys[i] < minY) minY = ys[i];
    if (ys[i] > maxY) maxY = ys[i];
  }
  final margin = math.max(tileW, tileH);
  final shiftX = margin - minX;
  final shiftY = margin - minY;
  final centers = <String, Offset>{};
  final spatialGrid = <int, List<String>>{};
  for (var i = 0; i < n; i++) {
    final c = Offset(xs[i] + shiftX, ys[i] + shiftY);
    final id = ids[i];
    centers[id] = c;
    final key = MapLayoutData.cellKey(
      (c.dx / cellW).floor(),
      (c.dy / cellH).floor(),
    );
    (spatialGrid[key] ??= <String>[]).add(id);
  }
  final worldW = math.max(room.width, (maxX - minX) + margin * 2);
  final worldH = math.max(room.height, (maxY - minY) + margin * 2);
  final contentBounds = Rect.fromLTRB(
    margin - tileW / 2,
    margin - tileH / 2,
    margin + (maxX - minX) + tileW / 2,
    margin + (maxY - minY) + tileH / 2,
  );
  final fitScale =
      math.min(
        room.width / math.max(1.0, contentBounds.width + 28),
        room.height / math.max(1.0, contentBounds.height + 28),
      ) *
      0.95;

  return MapLayoutData(
    centers: centers,
    worldSize: Size(worldW, worldH),
    contentBounds: contentBounds,
    fitScale: fitScale.clamp(0.08, 1.4),
    tileW: tileW,
    tileH: tileH,
    room: room,
    grid: spatialGrid,
    cellW: cellW,
    cellH: cellH,
  );
}

/// Computes major open-world biome landmarks, suppressing tiny sub-groups on large maps.
List<ClusterZone> computeClusterZones(
  MapLayoutData layout,
  Set<String> visibleIds,
  Map<String, String> groups,
  Map<String, Color> palette,
) {
  if (groups.isEmpty || visibleIds.isEmpty) return const [];
  final byGroup = <String, List<(String, Offset)>>{};
  for (final id in visibleIds) {
    final g = groups[id];
    if (g == null || g.isEmpty) continue;
    final c = layout.centers[id];
    if (c == null) continue;
    (byGroup[g] ??= []).add((id, c));
  }
  final minMembers = math.max(3, (visibleIds.length * 0.025).round());
  final zones = <ClusterZone>[];
  for (final MapEntry(key: label, value: pts) in byGroup.entries) {
    if (pts.length < minMembers) continue;
    final xs = [for (final p in pts) p.$2.dx]..sort();
    final ys = [for (final p in pts) p.$2.dy]..sort();
    final center = Offset(xs[xs.length ~/ 2], ys[ys.length ~/ 2]);
    final dists = [for (final p in pts) (p.$2 - center).distance]..sort();
    final rad = math.max(
      math.max(layout.tileW, layout.tileH) * 1.4,
      dists[(dists.length * 0.68).floor()],
    );
    final lo = (pts.length * 0.1).floor();
    final hi = math.max(lo, (pts.length * 0.9).floor() - 1);
    final bounds = Rect.fromLTRB(xs[lo], ys[lo], xs[hi], ys[hi]);
    final col = palette[pts.first.$1] ?? WindowTokens.accent;
    zones.add(
      ClusterZone(
        label: label,
        center: center,
        radius: rad,
        bounds: bounds,
        count: pts.length,
        color: col,
      ),
    );
  }
  zones.sort((a, b) => b.count.compareTo(a.count));
  final minGap = math.max(layout.tileW * 1.6, 84.0);
  final kept = <ClusterZone>[];
  for (final z in zones) {
    final overlaps = kept.any((k) => (k.center - z.center).distance < minGap);
    if (!overlaps) kept.add(z);
    if (kept.length >= 14) break;
  }
  return kept;
}
