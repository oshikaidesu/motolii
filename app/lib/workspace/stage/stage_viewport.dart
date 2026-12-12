// The stage's viewport geometry: where the composition lies in the pane at a zoom step and a pan, and the conversion
// between composition pixels and screen pixels.
import 'dart:math' as math;
import 'dart:ui' show Offset, Rect, Size;

import 'package:flutter/foundation.dart' show immutable;

/// Smooth zoom bounds: 1% lets ultra-wide scroll/emaki canvases fit in view, up to 1600% for pixel detail.
const stageMinScale = 0.01;
const stageMaxScale = 16.0;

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
        ? customScale.clamp(stageMinScale, stageMaxScale)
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

  /// Computes `(scale, pan)` that centres and fits [worldRect] (in composition px,
  /// e.g. the union of all layers on an ultra-wide scroll canvas) into [area].
  ({double scale, Offset pan}) fitRect(Rect worldRect, {double margin = 28.0}) {
    final w = math.max(1.0, worldRect.width);
    final h = math.max(1.0, worldRect.height);
    final availW = math.max(16.0, area.width - margin * 2);
    final availH = math.max(16.0, area.height - margin * 2);
    final nextScale = math
        .min(availW / w, availH / h)
        .clamp(stageMinScale, stageMaxScale);
    final compCenter = Offset(composition.width / 2, composition.height / 2);
    final nextPan = (compCenter - worldRect.center) * nextScale;
    return (scale: nextScale, pan: nextPan);
  }

  /// The [pan] nearest to the one asked for that keeps the reachable canvas in view.
  /// When [contentBounds] is omitted, keeps at least 60 screen pixels of the composition inside [area].
  /// When [contentBounds] is given (e.g. a wide scroll canvas extending far outside the composition),
  /// allows panning freely across the full union of the composition and all layer bounds plus generous workspace margin.
  Offset clampPan(Offset pan, {Rect? contentBounds}) {
    if (contentBounds == null) {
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
    final compRect = Rect.fromLTWH(0, 0, composition.width, composition.height);
    final world = compRect.expandToInclude(contentBounds);
    // Allow panning at least one extra composition width/height beyond the outermost artwork.
    final padX = math.max(composition.width, world.width * 0.25);
    final padY = math.max(composition.height, world.height * 0.25);
    final reachable = Rect.fromLTRB(
      world.left - padX,
      world.top - padY,
      world.right + padX,
      world.bottom + padY,
    );
    final compCenter = compRect.center;
    final minPanX =
        (compCenter.dx - reachable.right) * scale - area.width / 2 + 60;
    final maxPanX =
        (compCenter.dx - reachable.left) * scale + area.width / 2 - 60;
    final minPanY =
        (compCenter.dy - reachable.bottom) * scale - area.height / 2 + 60;
    final maxPanY =
        (compCenter.dy - reachable.top) * scale + area.height / 2 - 60;
    final loX = math.min(minPanX, maxPanX);
    final hiX = math.max(minPanX, maxPanX);
    final loY = math.min(minPanY, maxPanY);
    final hiY = math.max(minPanY, maxPanY);
    return Offset(
      pan.dx.isFinite ? pan.dx.clamp(loX, hiX) : 0.0,
      pan.dy.isFinite ? pan.dy.clamp(loY, hiY) : 0.0,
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
