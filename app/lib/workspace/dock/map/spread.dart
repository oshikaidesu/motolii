// Pushes the items of a shelf's map apart until none covers another.
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'package:force_graph/force_graph.dart'
    show CollideForce, Force, ForceNode, ForceSimulation;

/// A tile's collision radius on the map, in canvas pixels.
const mapTileRadius = 15.5;

/// Pushes [at] apart until no two are within two [mapTileRadius] of each other while weaving the
/// whole collection into a seamless open-world continent (no vast empty oceans between regions).
List<Offset> spreadApart(List<Offset> at, double aspect, double squeeze) {
  if (at.isEmpty) return const [];
  const pad = 28.0, r = mapTileRadius, pull = 0.04;
  // Scale virtual canvas area to item count so 100, 500, and 1,200 items share the same lush density.
  final tileArea = (2 * r) * (2 * r);
  final area = math.max(tileArea * at.length * 2.55, 360.0 * 240.0);
  final w = math.sqrt(area * aspect), h = area / w;
  final nodes = [
    for (final (i, p) in at.indexed)
      ForceNode(id: '$i')
        ..x = p.dx * (w - 2 * pad) + pad
        ..y = p.dy * (h - 2 * pad) + pad,
  ];
  final collide = CollideForce(radius: (_) => r * 1.16),
      sim = ForceSimulation(nodes)
        ..alphaDecay =
            1 -
            math
                .pow(0.001, 1 / 300)
                // d3's value. force_graph keeps the one from its Apeirron graph.
                .toDouble()
        ..alphaTarget = 0
        ..addForce(collide)
        ..addForce(_Toward([for (final n in nodes) Offset(n.x, n.y)], pull));
  // Gentle baseline cohesion (plus user squeeze) closes island gaps into one continuous open world.
  final cohesion = 0.045 + squeeze * 0.10;
  sim.addForce(
    _Toward(List.filled(nodes.length, Offset(w / 2, h / 2)), cohesion),
  );
  for (var tick = 0; tick < 140; tick++) {
    sim.tick();
  }
  sim
    ..clearForces()
    ..addForce(collide);
  for (var tick = 0; tick < 60; tick++) {
    sim.tick();
  }
  return [for (final n in nodes) Offset(n.x, n.y)];
}

/// d3-force's forceX and forceY (x.js, y.js; ISC) in one force, which force_graph leaves out.
/// Each node is pulled toward its own point in [to], scaled by [strength] and the current alpha.
class _Toward implements Force {
  _Toward(this.to, this.strength);
  final List<Offset> to;
  final double strength;
  var _nodes = const <ForceNode>[];
  @override
  void initialize(List<ForceNode> nodes, _) => _nodes = nodes;
  @override
  void apply(double alpha) {
    for (final (i, n) in _nodes.indexed) {
      n
        ..vx += (to[i].dx - n.x) * strength * alpha
        ..vy += (to[i].dy - n.y) * strength * alpha;
    }
  }
}
