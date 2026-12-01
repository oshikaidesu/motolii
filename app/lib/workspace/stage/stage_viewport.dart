// The stage's viewport geometry: where the composition lies in the pane at a zoom step and a pan, and the conversion
// between composition pixels and screen pixels.
import 'dart:math' as math;
import 'dart:ui' show Offset, Rect, Size;

import 'package:flutter/foundation.dart' show immutable;

/// Zoom steps of the header chip: fit, then fixed scales.
const stageZooms = ['Fit', '50%', '100%'];

/// The scale of each zoom step. The first step has none: it fits the composition to the pane.
const _fixedScales = [0.0, .5, 1.0];

/// Where the composition lies on the screen.
/// The composition's top-left corner is at [origin], it is drawn at [scale] screen pixels per composition pixel, and
/// [area] is the part of the pane it is shown in.
@immutable
class StageViewport {
  /// A viewport with the composition's top-left at [origin] and [scale] screen pixels per composition pixel.
  const StageViewport(this.origin, this.scale, this.area, this.composition);

  /// The viewport of a pane of [size] that has a [ruler] band along its top and its left.
  /// At [zoom] 0 the composition is fitted into the rest of the pane with [margin] left free on every side, and never
  /// drawn smaller than a fiftieth of its size. At a later step of [stageZooms] it has that step's scale. It is
  /// centred in the area and then moved by [pan].
  factory StageViewport.of(
    Size size, {
    required Size composition,
    required int zoom,
    double? customScale,
    required Offset pan,
    required double ruler,
    required double margin,
  }) {
    final area = Rect.fromLTRB(ruler, ruler, size.width, size.height);
    final compW = composition.width > 0 ? composition.width : 1.0;
    final compH = composition.height > 0 ? composition.height : 1.0;
    final fit = math.max(
      .02,
      math.min(
        (area.width - margin * 2) / compW,
        (area.height - margin * 2) / compH,
      ),
    );
    final z = zoom.clamp(0, _fixedScales.length - 1);
    final s = (customScale != null && customScale.isFinite)
        ? customScale.clamp(.05, 16.0)
        : (z == 0 ? fit : _fixedScales[z]);
    final half = Offset(compW * s, compH * s) / 2;
    return StageViewport(area.center - half + pan, s, area, composition);
  }

  /// The screen position of the composition's top-left corner.
  final Offset origin;

  /// Screen pixels per composition pixel.
  final double scale;

  /// The part of the pane the composition is shown in: the pane without its rulers.
  final Rect area;

  /// The composition's size in its own pixels.
  final Size composition;

  /// The composition's rectangle on the screen.
  Rect get compositionRect => origin & composition * scale;

  /// The screen position of the composition point [p].
  Offset toScreen(Offset p) => origin + p * scale;

  /// The composition point shown at the screen position [p].
  Offset toComposition(Offset p) => (p - origin) / scale;

  /// The pan needed at [nextScale] so the composition pixel under [anchorLocal]
  /// stays pinned at [anchorLocal] during smooth cursor-anchored zoom.
  Offset zoomPan(Offset anchorLocal, double nextScale) {
    final compPt = toComposition(anchorLocal);
    final halfComp = Offset(composition.width / 2, composition.height / 2);
    return anchorLocal - area.center + (halfComp - compPt) * nextScale;
  }

  /// The [pan] nearest to the one asked for that keeps the composition in reach.
  /// The composition may be moved off the middle of [area] until 60 screen pixels of it are left inside, on each axis.
  Offset clampPan(Offset pan) {
    final limitX = math.max(
      0.0,
      composition.width * scale / 2 + area.width / 2 - 60,
    );
    final limitY = math.max(
      0.0,
      composition.height * scale / 2 + area.height / 2 - 60,
    );
    return Offset(
      pan.dx.isFinite ? pan.dx.clamp(-limitX, limitX) : 0.0,
      pan.dy.isFinite ? pan.dy.clamp(-limitY, limitY) : 0.0,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is StageViewport &&
      other.origin == origin &&
      other.scale == scale &&
      other.area == area &&
      other.composition == composition;
  @override
  int get hashCode => Object.hash(origin, scale, area, composition);
}
