// Compiles SVG <clipPath> and <mask> definitions into Motolii group_mask / clip_matte groups.
part of 'svg_compiler.dart';

/// Compiles a `<clipPath>` (alpha matte) or `<mask>` (luma matte) definition
/// into a single top mask layer suitable for a Motolii `group_mask: "mask"` group.
PanelOp? _compileClipOrMaskLayer(
  _XmlNode defNode, {
  required bool isMask,
  required _SvgDefs defs,
  required _Mat2D ownerMat,
  required double cx,
  required double cy,
  required double fitScale,
  required double strokeScale,
  required List<String> warnings,
}) {
  final defMat = ownerMat.multiply(_parseTransform(defNode.attrs['transform']));
  final defId = defNode.attrs['id']?.trim() ?? (isMask ? 'Mask' : 'ClipPath');

  if (isMask) {
    final baseStyle = _SvgStyle.initial().mergeNode(defNode, defs);
    final maskChildren = <PanelOp>[];
    for (final c in defNode.children) {
      if (_skipTags.contains(c.tag)) continue;
      final compiled = _compileNode(
        c,
        defs: defs,
        parentStyle: baseStyle,
        parentMat: defMat,
        cx: cx,
        cy: cy,
        fitScale: fitScale,
        strokeScale: strokeScale,
        warnings: warnings,
        useDepth: 1,
      );
      if (compiled != null) maskChildren.add(compiled);
    }
    if (maskChildren.isEmpty) return null;
    PanelOp? pick;
    for (final m in maskChildren) {
      if (m.kind == 'shape') {
        pick = m;
        break;
      }
      if (m.op == 'group' && m.children.isNotEmpty) {
        final inner = m.children.where((c) => c.kind == 'shape').firstOrNull;
        if (inner != null) {
          pick = inner;
          break;
        }
      }
    }
    if (pick == null) return null;
    final defAnim = _compileNodeAnimations(
      defNode,
      defs: defs,
      style: baseStyle,
      mat: defMat,
      baseOpacity: 1.0,
      baseX: pick.setMap['x'] ?? 0.0,
      baseY: pick.setMap['y'] ?? 0.0,
      baseRotDeg: pick.setMap['rotate'] ?? 0.0,
      baseScaleX: pick.setMap['scale_x'] ?? 1.0,
      baseScaleY: pick.setMap['scale_y'] ?? 1.0,
      fitScale: fitScale,
      matScale: defMat.scaleAvg,
      strokeScale: strokeScale,
    );
    return PanelOp(
      op: pick.op,
      kind: pick.kind,
      file: pick.file,
      name: '$defId Mask',
      setMap: pick.setMap,
      sayMap: {...pick.sayMap, ...defAnim.loopProps, 'name': '$defId Mask'},
      keys: [...pick.keys, ...defAnim.keys],
    );
  }

  final combinedParts = <String>[];
  _XmlNode? primaryChild;
  _Mat2D primaryMat = defMat;

  void collect(_XmlNode n, _Mat2D m, int depth) {
    if (depth > 6) return;
    final nm = m.multiply(_parseTransform(n.attrs['transform']));
    if (n.tag == 'use') {
      final ref = defs.nodesById[_refIdOf(n)];
      if (ref != null) {
        final ux = _numAttr(n, 'x') ?? 0.0;
        final uy = _numAttr(n, 'y') ?? 0.0;
        final um = (ux != 0.0 || uy != 0.0)
            ? nm.multiply(_Mat2D(1, 0, 0, 1, ux, uy))
            : nm;
        collect(ref, um, depth + 1);
      }
      return;
    }
    if (n.tag == 'g') {
      for (final c in n.children) {
        if (!_skipTags.contains(c.tag)) collect(c, nm, depth + 1);
      }
      return;
    }
    final raw = _rawGeometryPath(n);
    if (raw == null || raw.isEmpty) return;
    primaryChild ??= n;
    if (identical(primaryChild, n)) primaryMat = nm;
    final dStr = _transformSvgPath(
      raw,
      mat: nm,
      cx: cx,
      cy: cy,
      fitScale: fitScale,
    );
    if (dStr.isNotEmpty) combinedParts.add(dStr);
  }

  for (final c in defNode.children) {
    if (!_skipTags.contains(c.tag)) collect(c, defMat, 0);
  }
  if (combinedParts.isEmpty) return null;

  final animNode = _nodeHasTransformAnimation(defNode, defs)
      ? defNode
      : (combinedParts.length == 1 &&
                primaryChild != null &&
                _nodeHasTransformAnimation(primaryChild!, defs)
            ? primaryChild!
            : null);
  var pathData = combinedParts.join(' ');
  var baseX = 0.0;
  var baseY = 0.0;
  _SvgBounds? clipBounds;
  if (animNode != null && combinedParts.length == 1 && primaryChild != null) {
    final raw = _rawGeometryPath(primaryChild!);
    if (raw != null) {
      clipBounds = _pathBoundsSvg(raw, primaryMat);
      final piv = _nodePivotSvg(animNode, defs, primaryMat, bounds: clipBounds);
      if (piv != null) {
        baseX = (piv.$1 - cx) * fitScale;
        baseY = (cy - piv.$2) * fitScale;
        final centered = _transformSvgPath(
          raw,
          mat: primaryMat,
          cx: piv.$1,
          cy: piv.$2,
          fitScale: fitScale,
        );
        if (centered.isNotEmpty) pathData = centered;
      }
    }
  }

  final style = _SvgStyle.initial().mergeNode(defNode, defs);
  final defAnim = _compileNodeAnimations(
    defNode,
    defs: defs,
    style: style,
    mat: defMat,
    baseOpacity: 1.0,
    baseX: baseX,
    baseY: baseY,
    baseRotDeg: 0.0,
    baseScaleX: 1.0,
    baseScaleY: 1.0,
    fitScale: fitScale,
    matScale: defMat.scaleAvg,
    strokeScale: strokeScale,
    bounds: clipBounds,
  );
  final childAnim = (primaryChild != null && combinedParts.length == 1)
      ? _compileNodeAnimations(
          primaryChild!,
          defs: defs,
          style: style,
          mat: primaryMat,
          baseOpacity: 1.0,
          baseX: baseX,
          baseY: baseY,
          baseRotDeg: 0.0,
          baseScaleX: 1.0,
          baseScaleY: 1.0,
          fitScale: fitScale,
          matScale: primaryMat.scaleAvg,
          strokeScale: strokeScale,
          bounds: clipBounds,
        )
      : (keys: const <PanelKeySpec>[], loopProps: const <String, String>{});

  return PanelOp(
    op: 'add',
    kind: 'shape',
    file: 'path',
    name: '$defId Clip',
    setMap: {
      if (baseX.abs() > 1e-4) 'x': _r3(baseX),
      if (baseY.abs() > 1e-4) 'y': _r3(baseY),
    },
    sayMap: {
      'name': '$defId Clip',
      'space': '2d',
      'path': pathData,
      'fill': 'ffffff',
      ...defAnim.loopProps,
      ...childAnim.loopProps,
    },
    keys: [...defAnim.keys, ...childAnim.keys],
  );
}

/// Applies `clip-path="url(#id)"` or `mask="url(#id)"` on [node] to [built]
/// using Motolii's native `group_mask: "mask"` (and `clip_matte: "luma"` for
/// `<mask>`).
PanelOp _wrapWithClipOrMask(
  _XmlNode node,
  PanelOp built, {
  required _SvgDefs defs,
  required _Mat2D ownerMat,
  required double cx,
  required double cy,
  double? innerCx,
  double? innerCy,
  required double fitScale,
  required double strokeScale,
  required List<String> warnings,
}) {
  final merged = _mergedCssDecls(node, defs);
  final maskId = _extractUrlRefId(merged['mask'] ?? '');
  final clipId = _extractUrlRefId(merged['clip-path'] ?? '');
  final isMask = maskId != null && defs.masks.containsKey(maskId);
  final defNode = isMask
      ? defs.masks[maskId]
      : (clipId != null ? defs.clipPaths[clipId] : null);
  if (defNode == null) return built;

  final refKey = isMask ? 'mask:$maskId' : 'clip:$clipId';
  if (defs.activeMasks.length >= 8 || !defs.activeMasks.add(refKey)) {
    return built;
  }
  final attachInsideGroup =
      built.op == 'group' && !built.sayMap.containsKey('group_mask');
  final PanelOp? maskLayer;
  try {
    maskLayer = _compileClipOrMaskLayer(
      defNode,
      isMask: isMask,
      defs: defs,
      ownerMat: ownerMat,
      cx: attachInsideGroup ? (innerCx ?? cx) : cx,
      cy: attachInsideGroup ? (innerCy ?? cy) : cy,
      fitScale: fitScale,
      strokeScale: strokeScale,
      warnings: warnings,
    );
  } finally {
    defs.activeMasks.remove(refKey);
  }
  if (maskLayer == null) return built;

  final extraSay = <String, String>{
    'group_mask': 'mask',
    if (isMask) 'clip_matte': 'luma',
  };

  if (attachInsideGroup) {
    return PanelOp(
      op: 'group',
      name: built.name,
      setMap: built.setMap,
      sayMap: {...built.sayMap, ...extraSay},
      keys: built.keys,
      place: built.place,
      behindLayer: built.behindLayer,
      aboveLayer: built.aboveLayer,
      raiseBy: built.raiseBy,
      children: [...built.children, maskLayer],
    );
  }

  final wrapName = '${built.name} ${isMask ? 'Mask' : 'Clip'}';
  return PanelOp(
    op: 'group',
    name: wrapName,
    setMap: const {},
    sayMap: {'name': wrapName, 'space': '2d', ...extraSay},
    place: built.place,
    behindLayer: built.behindLayer,
    aboveLayer: built.aboveLayer,
    raiseBy: built.raiseBy,
    children: [built, maskLayer],
  );
}
