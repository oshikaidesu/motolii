// The stage's artwork: a poster frame drawn from WorkspaceController.layers at one frame, plus the geometry the stage needs to select it.
// Everything here is a pure function of an [ArtScene]: no clock and no randomness at paint time, so a frame always looks the same.
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'package:motolii/bridge/motolii.dart' show Motolii;
import 'package:motolii/bridge/motolii_moment.dart';
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

/// One layer as the artwork needs it: an immutable copy, so a scene can be compared with the previous one.
@immutable
class ArtLayer {
  ArtLayer(Layer l)
    : id = l.id,
      name = l.name,
      kind = l.kind,
      inF = l.inF,
      outF = l.outF,
      parent = l.parent,
      locked = l.locked,
      shape = l.form?.shape,
      _keysOf = l.keys,
      keys = List.unmodifiable([...l.keys]..sort());

  // The copy made of each layer. With thousands of layers, one that is as it was is not copied again when
  // another changes; a layer's bar can be moved in place, so the copy is checked against it.
  static final _made = Expando<ArtLayer>();
  factory ArtLayer.of(Layer l) {
    final made = _made[l];
    if (made != null &&
        made.inF == l.inF &&
        made.outF == l.outF &&
        made.name == l.name &&
        made.kind == l.kind &&
        made.parent == l.parent &&
        made.locked == l.locked &&
        made.shape == l.form?.shape &&
        identical(made._keysOf, l.keys)) {
      return made;
    }
    return _made[l] = ArtLayer(l);
  }

  // The layer's own list of keys this was made from.
  final List<int> _keysOf;
  final int id;
  final String name;
  final LayerKind kind;
  final int inF, outF;
  final int? parent;
  final bool locked;
  final String? shape;
  final List<int> keys;
  bool live(int f) => f >= inF && f <= outF;
  @override
  bool operator ==(Object other) =>
      other is ArtLayer &&
      other.id == id &&
      other.name == name &&
      other.kind == kind &&
      other.inF == inF &&
      other.outF == outF &&
      other.parent == parent &&
      other.locked == locked &&
      other.shape == shape &&
      listEquals(other.keys, keys);
  @override
  int get hashCode =>
      Object.hash(id, inF, outF, parent, locked, shape, Object.hashAll(keys));
}

/// What the stage draws: the frame, the layers, and whether the camera layer frames the view.
/// Two scenes are equal when they would draw the same image.
@immutable
class ArtScene {
  final String title;

  /// The document's guides, in composition px.
  final List<double> guidesX, guidesY;
  // What a scene takes from the document alone, made once a reading of it ([WorkspaceController.rev]): the stage
  // makes a scene on every frame, and the layers and guides are the same until the document is read again.
  static final _read =
      Expando<
        ({
          int rev,
          List<ArtLayer> layers,
          List<double> guidesX,
          List<double> guidesY,
        })
      >();

  factory ArtScene.of(WorkspaceController ws, {required bool camera}) {
    var read = _read[ws];
    if (read == null || read.rev != ws.rev) {
      final guides = ws.guides;
      read = _read[ws] = (
        rev: ws.rev,
        layers: List.unmodifiable([for (final l in ws.layers) ArtLayer.of(l)]),
        guidesX: List.unmodifiable([
          for (final (a, at) in guides)
            if (a == 'x') at,
        ]),
        guidesY: List.unmodifiable([
          for (final (a, at) in guides)
            if (a == 'y') at,
        ]),
      );
    }
    return ArtScene._(
      ws,
      camera: camera,
      layers: read.layers,
      guidesX: read.guidesX,
      guidesY: read.guidesY,
    );
  }

  ArtScene._(
    WorkspaceController ws, {
    required this.camera,
    required this.layers,
    required this.guidesX,
    required this.guidesY,
  }) : frame = ws.frame,
       // The document's own name.
       title = ws.document == null
           ? 'CODA_main'
           : ws.document!.replaceFirst(RegExp(r'\.motolii$'), ''),
       rev = ws.rev,
       eye = ws.eye,
       gizmos = {
         if (ws.freeEye)
           for (final l in ws.layers)
             if (l.kind == LayerKind.camera) l.id: ws.inside?.gizmo(l.id) ?? '',
       },
       _inside = ws.inside;

  final Motolii? _inside;
  final _asked = <int, ArtBox?>{};
  final _seenAsked = <int, Rect?>{};
  final _byId = <int, ArtLayer>{};

  /// Where the view camera stood, and each camera layer as it sees the stage.
  /// The engine's text (doc_gizmo), read with each image.
  final List<double> eye;
  final Map<int, String> gizmos;

  /// A camera layer's points on the image: the four corners of its frame, the point it looks at and its position.
  /// A point is null when it lies behind the view camera.
  List<Offset?> gizmo(int id) {
    final n = (gizmos[id] ?? '')
        .trim()
        .split(' ')
        .map(double.tryParse)
        .toList();
    return [
      for (var i = 0; i + 1 < n.length; i += 2)
        if (n[i] case final x?) Offset(x, n[i + 1]!) else null,
    ];
  }

  /// A layer's box on the image as the engine sees it at this time, or null when the layer is not shown.
  /// It is asked for only when needed (a handle on the stage, the selected layer's outline), not for every layer
  /// on every image.
  ArtBox? box(int id) => _asked.putIfAbsent(id, () {
    final f = _inside?.bounds(id);
    return f == null
        ? null
        : ArtBox(
            Offset(f[0], f[1]),
            Size(f[2], f[3]),
            f[4] * math.pi / 180,
            Offset(f[5], f[6]),
          );
  });

  /// Tight axis-aligned visible outline bounds from the engine, or null if unavailable.
  Rect? seen(int id) => _seenAsked.putIfAbsent(id, () => _inside?.seen(id));

  /// Whether [id] or any of its ancestor layers is locked.
  bool isLocked(int id) {
    if (_byId.isEmpty && layers.isNotEmpty) {
      for (final l in layers) {
        _byId[l.id] = l;
      }
    }
    int? cur = id;
    for (var depth = 0; cur != null && depth < 64; depth++) {
      final l = _byId[cur];
      if (l == null) return false;
      if (l.locked) return true;
      cur = l.parent;
    }
    return false;
  }

  /// The box of every layer, asked for now.
  Map<int, ArtBox> get boxes => {for (final l in layers) l.id: ?box(l.id)};

  /// How many times the document has been read again. A change at the same frame makes a different scene.
  final int rev;
  final int frame;
  final bool camera;
  final List<ArtLayer> layers;

  ArtLayer? layer(int? id) => layers.where((l) => l.id == id).firstOrNull;
  @override
  bool operator ==(Object other) =>
      other is ArtScene &&
      other.frame == frame &&
      other.rev == rev &&
      other.camera == camera &&
      identical(other.eye, eye) &&
      mapEquals(other.gizmos, gizmos) &&
      listEquals(other.layers, layers);
  @override
  int get hashCode => Object.hash(frame, camera, Object.hashAll(layers));
}

/// A layer's box in document px: centre, unscaled size, rotation and anchor.
class ArtBox {
  const ArtBox(this.c, this.size, this.rot, this.anchor);
  final Offset c, anchor;
  final Size size;
  final double rot;
  Offset _local(double x, double y) =>
      c + _rot(Offset(x * size.width / 2, y * size.height / 2), rot);
  List<Offset> get corners => [
    _local(-1, -1),
    _local(1, -1),
    _local(1, 1),
    _local(-1, 1),
  ];
  Offset get top => _local(0, -1);
  bool contains(Offset p, [double pad = 0]) {
    final q = _rot(p - c, -rot);
    return q.dx.abs() <= size.width / 2 + pad &&
        q.dy.abs() <= size.height / 2 + pad;
  }
}

Offset _rot(Offset p, double a) => Offset(
  p.dx * math.cos(a) - p.dy * math.sin(a),
  p.dx * math.sin(a) + p.dy * math.cos(a),
);

/// The stage's image in document px: its size, the layers' boxes, and which layer a point is on.
abstract final class ArtGeometry {
  // The document's own size, kept by the window's state.
  static Size get comp => WorkspaceController.comp;
  static Offset get centre => comp.center(Offset.zero);

  /// The box the stage frames when [id] is selected, or null when the layer has no image at this frame.
  /// The engine gives a box only to what it shows, so whether the layer is on is not worked out again here.
  static ArtBox? boxOf(ArtScene s, int? id) =>
      s.layer(id) == null ? null : s.box(id!);

  /// All pickable layers under [p] (document px), front-to-back.
  /// Skips locked (or locked-ancestor) and non-visual layers. Exact hits always
  /// precede [slop]-padded hits so thin lines stay grabbable without stealing
  /// clicks from exact overlaps.
  static List<int> hits(ArtScene s, Offset p, {double slop = 0}) {
    final exact = <int>[];
    final fuzzy = <int>[];
    for (final l in s.layers) {
      if (s.isLocked(l.id)) continue;
      if (l.kind == LayerKind.audio || l.kind == LayerKind.environment) {
        continue;
      }
      final b = s.box(l.id);
      if (b == null) continue;
      final seen = s.seen(l.id);
      if (_containsLayer(l, b, seen, p, 0)) {
        exact.add(l.id);
      } else if (slop > 0 && _containsLayer(l, b, seen, p, slop)) {
        fuzzy.add(l.id);
      }
    }
    return fuzzy.isEmpty ? exact : [...exact, ...fuzzy];
  }

  /// The topmost pickable layer under [p] (document px), or null.
  static int? hit(ArtScene s, Offset p, {double slop = 0}) =>
      hits(s, p, slop: slop).firstOrNull;
}

bool _containsLayer(ArtLayer l, ArtBox b, Rect? seen, Offset p, double pad) {
  if (seen != null && !seen.inflate(pad).contains(p)) return false;
  final q = _rot(p - b.c, -b.rot);
  final hx = b.size.width / 2, hy = b.size.height / 2;
  if (q.dx.abs() > hx + pad || q.dy.abs() > hy + pad) return false;
  if (l.kind != LayerKind.shape) return true;
  switch (l.shape) {
    case 'circle' || 'ellipse':
      final rx = math.max(hx, 0.5) + pad, ry = math.max(hy, 0.5) + pad;
      final nx = q.dx / rx, ny = q.dy / ry;
      return nx * nx + ny * ny <= 1.0;
    case 'diamond':
      final rx = math.max(hx, 0.5) + pad, ry = math.max(hy, 0.5) + pad;
      return q.dx.abs() / rx + q.dy.abs() / ry <= 1.0;
    case 'triangle':
      final a = Offset(0, -hy), c = Offset(-hx, hy), d = Offset(hx, hy);
      return _pointInTriangle(q, a, d, c) ||
          (pad > 0 &&
              (_distToSegment(q, a, d) <= pad ||
                  _distToSegment(q, d, c) <= pad ||
                  _distToSegment(q, c, a) <= pad));
    default:
      return true;
  }
}

bool _pointInTriangle(Offset p, Offset a, Offset b, Offset c) {
  double cross(Offset o, Offset u, Offset v) =>
      (u.dx - o.dx) * (v.dy - o.dy) - (u.dy - o.dy) * (v.dx - o.dx);
  final d1 = cross(p, a, b), d2 = cross(p, b, c), d3 = cross(p, c, a);
  final neg = (d1 < 0) || (d2 < 0) || (d3 < 0);
  final pos = (d1 > 0) || (d2 > 0) || (d3 > 0);
  return !(neg && pos);
}

double _distToSegment(Offset p, Offset a, Offset b) {
  final ab = b - a;
  final len2 = ab.dx * ab.dx + ab.dy * ab.dy;
  if (len2 <= 1e-9) return (p - a).distance;
  final t = (((p - a).dx * ab.dx + (p - a).dy * ab.dy) / len2).clamp(0.0, 1.0);
  return (p - (a + ab * t)).distance;
}
