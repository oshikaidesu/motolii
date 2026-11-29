// Compiles SVG structural & geometric elements (<g>, <use>, paths/shapes) into PanelOps.
part of 'svg_compiler.dart';

PanelOp? _compileGroup(
  _XmlNode node, {
  required _SvgDefs defs,
  required _SvgStyle parentStyle,
  required _Mat2D parentMat,
  required double cx,
  required double cy,
  required double fitScale,
  required double strokeScale,
  required List<String> warnings,
  required bool isTopLevel,
  String fallbackPlace = '',
  int? behindLayer,
  int? aboveLayer,
  double? raiseBy,
  String? baseDir,
  SvgImageSize? Function(String path)? probeImageSize,
  int useDepth = 0,
}) {
  if (_isHidden(node, parentStyle, defs)) return null;
  final style = parentStyle.mergeNode(node, defs);
  final mat = parentMat.multiply(_parseTransform(node.attrs['transform']));

  // When a <g> has transform animations, <animateMotion>, or an explicit
  // transform-origin, center the group on its own anatomical pivot so
  // rotations and scales transform around the joint rather than stage (0,0).
  final needsGroupPivot =
      _nodeHasTransformAnimation(node, defs) ||
      _hasExplicitTransformOrigin(node, defs);
  var groupCx = cx;
  var groupCy = cy;
  var groupOffsetX = 0.0;
  var groupOffsetY = 0.0;
  final groupBounds = needsGroupPivot
      ? _subtreeBoundsSvg(node, defs, mat)
      : null;
  if (needsGroupPivot) {
    final piv = _nodePivotSvg(node, defs, mat, bounds: groupBounds);
    if (piv != null) {
      groupCx = piv.$1;
      groupCy = piv.$2;
      groupOffsetX = (groupCx - cx) * fitScale;
      groupOffsetY = (cy - groupCy) * fitScale;
    }
  }

  final children = <PanelOp>[];
  for (final c in node.children) {
    if (_skipTags.contains(c.tag)) continue;
    if (c.tag == 'g') {
      final sub = _compileGroup(
        c,
        defs: defs,
        parentStyle: style,
        parentMat: mat,
        cx: groupCx,
        cy: groupCy,
        fitScale: fitScale,
        strokeScale: strokeScale,
        warnings: warnings,
        isTopLevel: false,
        baseDir: baseDir,
        probeImageSize: probeImageSize,
        useDepth: useDepth,
      );
      if (sub != null) {
        // Flatten nested transform-only <g> without explicit id, stacking, mask, pivot, or animation.
        if ((c.attrs['id']?.trim().isEmpty ?? true) &&
            (c.attrs['data-place']?.trim().isEmpty ?? true) &&
            !sub.sayMap.containsKey('group_mask') &&
            sub.keys.isEmpty &&
            sub.setMap.isEmpty) {
          children.addAll(sub.children);
        } else {
          children.add(sub);
        }
      }
    } else {
      final leaf = _compileNode(
        c,
        defs: defs,
        parentStyle: style,
        parentMat: mat,
        cx: groupCx,
        cy: groupCy,
        fitScale: fitScale,
        strokeScale: strokeScale,
        warnings: warnings,
        baseDir: baseDir,
        probeImageSize: probeImageSize,
        useDepth: useDepth,
      );
      if (leaf != null) children.add(leaf);
    }
  }
  if (children.isEmpty) return null;

  final id = node.attrs['id']?.trim() ?? '';
  final name = id.isNotEmpty ? id : 'SVG Group';
  final explicitPlace =
      (node.attrs['data-place'] ?? node.attrs['data-stack'] ?? '')
          .trim()
          .toLowerCase();
  final place = explicitPlace.isNotEmpty
      ? explicitPlace
      : (isTopLevel ? fallbackPlace : '');
  final anim = _compileNodeAnimations(
    node,
    defs: defs,
    style: style,
    mat: mat,
    baseOpacity: style.opacity.clamp(0.0, 1.0),
    baseX: groupOffsetX,
    baseY: groupOffsetY,
    baseRotDeg: 0.0,
    baseScaleX: 1.0,
    baseScaleY: 1.0,
    fitScale: fitScale,
    matScale: mat.scaleAvg,
    strokeScale: strokeScale,
    bounds: groupBounds,
  );

  final groupSetMap = <String, double>{
    if (groupOffsetX.abs() > 1e-4) 'x': _r3(groupOffsetX),
    if (groupOffsetY.abs() > 1e-4) 'y': _r3(groupOffsetY),
  };
  final groupSayMap = <String, String>{
    'name': name,
    'space': '2d',
    ...anim.loopProps,
  };
  final groupOp = PanelOp(
    op: 'group',
    name: name,
    setMap: groupSetMap,
    sayMap: groupSayMap,
    keys: anim.keys,
    place: place,
    behindLayer: isTopLevel ? behindLayer : null,
    aboveLayer: isTopLevel ? aboveLayer : null,
    raiseBy: isTopLevel ? raiseBy : null,
    children: children,
  );
  return _wrapWithClipOrMask(
    node,
    groupOp,
    defs: defs,
    ownerMat: mat,
    cx: cx,
    cy: cy,
    innerCx: groupCx,
    innerCy: groupCy,
    fitScale: fitScale,
    strokeScale: strokeScale,
    warnings: warnings,
  );
}

PanelOp? _compileNode(
  _XmlNode node, {
  required _SvgDefs defs,
  required _SvgStyle parentStyle,
  required _Mat2D parentMat,
  required double cx,
  required double cy,
  required double fitScale,
  required double strokeScale,
  required List<String> warnings,
  String? baseDir,
  SvgImageSize? Function(String path)? probeImageSize,
  int useDepth = 0,
}) {
  final built = node.tag == 'use'
      ? _compileUse(
          node,
          defs: defs,
          parentStyle: parentStyle,
          parentMat: parentMat,
          cx: cx,
          cy: cy,
          fitScale: fitScale,
          strokeScale: strokeScale,
          warnings: warnings,
          baseDir: baseDir,
          probeImageSize: probeImageSize,
          useDepth: useDepth,
        )
      : _compileLeaf(
          node,
          defs: defs,
          parentStyle: parentStyle,
          parentMat: parentMat,
          cx: cx,
          cy: cy,
          fitScale: fitScale,
          strokeScale: strokeScale,
          warnings: warnings,
          baseDir: baseDir,
          probeImageSize: probeImageSize,
        );
  if (built == null) return null;
  final nodeMat = parentMat.multiply(_parseTransform(node.attrs['transform']));
  return _wrapWithClipOrMask(
    node,
    built,
    defs: defs,
    ownerMat: nodeMat,
    cx: cx,
    cy: cy,
    fitScale: fitScale,
    strokeScale: strokeScale,
    warnings: warnings,
  );
}

PanelOp? _compileUse(
  _XmlNode useNode, {
  required _SvgDefs defs,
  required _SvgStyle parentStyle,
  required _Mat2D parentMat,
  required double cx,
  required double cy,
  required double fitScale,
  required double strokeScale,
  required List<String> warnings,
  String? baseDir,
  SvgImageSize? Function(String path)? probeImageSize,
  required int useDepth,
}) {
  if (useDepth >= 8 || _isHidden(useNode, parentStyle, defs)) {
    return null;
  }
  final refId = _refIdOf(useNode);
  final target = defs.nodesById[refId];
  if (target == null) {
    if (refId.isNotEmpty) {
      warnings.add('import_svg: unresolved <use href="#$refId">');
    }
    return null;
  }

  final style = parentStyle.mergeNode(useNode, defs);
  final ux = _numAttr(useNode, 'x') ?? 0.0;
  final uy = _numAttr(useNode, 'y') ?? 0.0;
  var mat = parentMat.multiply(_parseTransform(useNode.attrs['transform']));
  if (ux != 0.0 || uy != 0.0) {
    mat = mat.multiply(_Mat2D(1, 0, 0, 1, ux, uy));
  }

  // Fit <symbol viewBox> into <use width height> when specified.
  double? symCenterX;
  double? symCenterY;
  final uw = _numAttr(useNode, 'width');
  final uh = _numAttr(useNode, 'height');
  if (target.tag == 'symbol') {
    final vbAttr = target.attrs['viewbox'] ?? target.attrs['viewBox'];
    if (vbAttr != null && vbAttr.trim().isNotEmpty) {
      final nums = _parseNumList(vbAttr);
      if (nums.length >= 4 && nums[2] > 0 && nums[3] > 0) {
        final sx = uw != null && uw > 0 ? uw / nums[2] : 1.0;
        final sy = uh != null && uh > 0 ? uh / nums[3] : sx;
        final s = math.min(sx, sy);
        mat = mat
            .multiply(_Mat2D(s, 0, 0, s, 0, 0))
            .multiply(_Mat2D(1, 0, 0, 1, -nums[0], -nums[1]));
        final c = mat.apply(nums[0] + nums[2] * 0.5, nums[1] + nums[3] * 0.5);
        symCenterX = c.$1;
        symCenterY = c.$2;
      }
    }
  }
  if (symCenterX == null && uw != null && uh != null && uw > 0 && uh > 0) {
    final c = mat.apply(uw * 0.5, uh * 0.5);
    symCenterX = c.$1;
    symCenterY = c.$2;
  }

  var useCx = cx;
  var useCy = cy;
  var groupOffsetX = 0.0;
  var groupOffsetY = 0.0;
  // Always pivot-center <use> groups on their own center so later rotations or
  // scales (by the user in UI or a follow-up op:"update") transform in-place.
  if ((target.tag == 'g' || target.tag == 'symbol') &&
      symCenterX != null &&
      symCenterY != null) {
    useCx = symCenterX;
    useCy = symCenterY;
    groupOffsetX = (useCx - cx) * fitScale;
    groupOffsetY = (cy - useCy) * fitScale;
  }

  PanelOp? built;
  if (target.tag == 'g' || target.tag == 'symbol') {
    built = _compileGroup(
      target,
      defs: defs,
      parentStyle: style,
      parentMat: mat,
      cx: useCx,
      cy: useCy,
      fitScale: fitScale,
      strokeScale: strokeScale,
      warnings: warnings,
      isTopLevel: false,
      baseDir: baseDir,
      probeImageSize: probeImageSize,
      useDepth: useDepth + 1,
    );
  } else {
    built = _compileNode(
      target,
      defs: defs,
      parentStyle: style,
      parentMat: mat,
      cx: cx,
      cy: cy,
      fitScale: fitScale,
      strokeScale: strokeScale,
      warnings: warnings,
      baseDir: baseDir,
      probeImageSize: probeImageSize,
      useDepth: useDepth + 1,
    );
  }
  if (built == null) return null;

  final nextSetMap = <String, double>{...built.setMap};
  if (groupOffsetX.abs() > 1e-4) {
    nextSetMap['x'] = _r3((nextSetMap['x'] ?? 0.0) + groupOffsetX);
  }
  if (groupOffsetY.abs() > 1e-4) {
    nextSetMap['y'] = _r3((nextSetMap['y'] ?? 0.0) + groupOffsetY);
  }

  final useAnim = _compileNodeAnimations(
    useNode,
    defs: defs,
    style: style,
    mat: mat,
    baseOpacity: style.opacity.clamp(0.0, 1.0),
    baseX: nextSetMap['x'] ?? 0.0,
    baseY: nextSetMap['y'] ?? 0.0,
    baseRotDeg: nextSetMap['rotate'] ?? 0.0,
    baseScaleX: nextSetMap['scale_x'] ?? 1.0,
    baseScaleY: nextSetMap['scale_y'] ?? 1.0,
    fitScale: fitScale,
    matScale: mat.scaleAvg,
    strokeScale: strokeScale,
  );
  final useId = useNode.attrs['id']?.trim() ?? '';
  final usePlace =
      (useNode.attrs['data-place'] ?? useNode.attrs['data-stack'] ?? '')
          .trim()
          .toLowerCase();
  if (useAnim.keys.isEmpty &&
      useAnim.loopProps.isEmpty &&
      useId.isEmpty &&
      usePlace.isEmpty &&
      groupOffsetX.abs() <= 1e-4 &&
      groupOffsetY.abs() <= 1e-4) {
    return built;
  }

  final nextName = useId.isNotEmpty ? useId : built.name;
  return PanelOp(
    op: built.op,
    kind: built.kind,
    file: built.file,
    name: nextName,
    setMap: nextSetMap,
    sayMap: {...built.sayMap, ...useAnim.loopProps, 'name': nextName},
    keys: [...built.keys, ...useAnim.keys],
    place: usePlace.isNotEmpty ? usePlace : built.place,
    children: built.children,
  );
}

PanelOp? _compileLeaf(
  _XmlNode node, {
  required _SvgDefs defs,
  required _SvgStyle parentStyle,
  required _Mat2D parentMat,
  required double cx,
  required double cy,
  required double fitScale,
  required double strokeScale,
  required List<String> warnings,
  String? baseDir,
  SvgImageSize? Function(String path)? probeImageSize,
}) {
  if (_isHidden(node, parentStyle, defs)) return null;
  final style = parentStyle.mergeNode(node, defs);
  final mat = parentMat.multiply(_parseTransform(node.attrs['transform']));

  if (node.tag == 'text') {
    return _compileText(
      node,
      defs: defs,
      style: style,
      mat: mat,
      cx: cx,
      cy: cy,
      fitScale: fitScale,
    );
  }
  if (node.tag == 'image') {
    return _compileImage(
      node,
      defs: defs,
      style: style,
      mat: mat,
      cx: cx,
      cy: cy,
      fitScale: fitScale,
      warnings: warnings,
      baseDir: baseDir,
      probeImageSize: probeImageSize,
    );
  }

  String? rawPath;
  switch (node.tag) {
    case 'path':
      rawPath = node.attrs['d']?.trim();
    case 'rect':
      rawPath = _rectToSvgPath(node);
    case 'circle':
      rawPath = _circleToSvgPath(node);
    case 'ellipse':
      rawPath = _ellipseToSvgPath(node);
    case 'line':
      rawPath = _lineToSvgPath(node);
    case 'polyline':
      rawPath = _polyToSvgPath(node, close: false);
    case 'polygon':
      rawPath = _polyToSvgPath(node, close: true);
    default:
      return null;
  }
  if (rawPath == null || rawPath.isEmpty) return null;

  // Always center every imported shape's path around its own pivot (respecting
  // <animateMotion> local origin, SMIL rotate(cx, cy), transform-origin, or
  // bbox center) so rotations/scales always happen in-place.
  var pathCx = cx;
  var pathCy = cy;
  var baseX = 0.0;
  var baseY = 0.0;
  final pathBounds = _pathBoundsSvg(rawPath, mat);
  final piv = _nodePivotSvg(node, defs, mat, bounds: pathBounds);
  if (piv != null) {
    pathCx = piv.$1;
    pathCy = piv.$2;
    baseX = (pathCx - cx) * fitScale;
    baseY = (cy - pathCy) * fitScale;
  }

  final transformed = _transformSvgPath(
    rawPath,
    mat: mat,
    cx: pathCx,
    cy: pathCy,
    fitScale: fitScale,
  );
  if (transformed.isEmpty) return null;

  final fillRaw = node.tag == 'line' ? 'none' : style.fill;
  final strokeRaw = style.stroke;

  final fillGradId = _extractUrlRefId(fillRaw);
  final fillGrad = fillGradId != null ? defs.gradients[fillGradId] : null;
  final strokeGradId = _extractUrlRefId(strokeRaw);
  final strokeGrad = strokeGradId != null ? defs.gradients[strokeGradId] : null;

  final resolvedFill = fillGrad != null
      ? fillGrad.rampString
      : (fillGradId != null ? 'none' : fillRaw);
  final resolvedStroke = strokeGrad != null
      ? strokeGrad.rampString
      : (strokeGradId != null ? '' : strokeRaw);

  final hasStroke =
      resolvedStroke.isNotEmpty &&
      resolvedStroke != 'none' &&
      resolvedStroke != 'transparent';
  final hasFill =
      resolvedFill.isNotEmpty &&
      resolvedFill != 'none' &&
      resolvedFill != 'transparent';
  if (!hasFill && !hasStroke) return null;

  final name = _layerName(node, node.tag);
  final sayMap = <String, String>{
    'name': name,
    'space': '2d',
    'path': transformed,
    'fill': hasFill ? resolvedFill : 'none',
    if (hasStroke) 'stroke': resolvedStroke,
    if (style.fillRule == 'evenodd') 'fill_rule': 'evenodd',
  };
  final setMap = <String, double>{
    if (baseX.abs() > 1e-4) 'x': _r3(baseX),
    if (baseY.abs() > 1e-4) 'y': _r3(baseY),
  };
  final activeGrad = fillGrad ?? strokeGrad;
  if (activeGrad != null) {
    sayMap['gradient'] = activeGrad.isRadial ? 'radial' : 'linear';
    if (!activeGrad.isRadial) {
      setMap['gradient_angle'] = _r3(activeGrad.angleDeg + mat.rotationDeg);
    }
    if (activeGrad.spread != 'pad') {
      sayMap['gradient_spread'] = activeGrad.spread;
    }
  }
  final mergedAttrs = _mergedCssDecls(node, defs);
  final rawCap = (mergedAttrs['stroke-linecap'] ?? '').trim().toLowerCase();
  if (hasStroke &&
      (rawCap == 'butt' || rawCap == 'round' || rawCap == 'square')) {
    sayMap['cap'] = rawCap;
  }
  final rawJoin = (mergedAttrs['stroke-linejoin'] ?? '').trim().toLowerCase();
  if (hasStroke &&
      (rawJoin == 'miter' || rawJoin == 'round' || rawJoin == 'bevel')) {
    sayMap['join'] = rawJoin;
  }
  final effectiveOpacity =
      (style.opacity * (hasFill ? style.fillOpacity : style.strokeOpacity))
          .clamp(0.0, 1.0);
  if (effectiveOpacity < 0.999) {
    setMap['opacity'] = _r3(effectiveOpacity);
  }
  final blend = (node.attrs['data-blend'] ?? style.blend).trim().toLowerCase();
  if (blend.isNotEmpty && blend != 'normal') {
    sayMap['blend'] = blend;
  }

  final anim = _compileNodeAnimations(
    node,
    defs: defs,
    style: style,
    mat: mat,
    baseOpacity: effectiveOpacity,
    baseX: baseX,
    baseY: baseY,
    baseRotDeg: 0.0,
    baseScaleX: 1.0,
    baseScaleY: 1.0,
    fitScale: fitScale,
    matScale: mat.scaleAvg,
    strokeScale: strokeScale,
    bounds: pathBounds,
  );
  sayMap.addAll(anim.loopProps);
  final keys = anim.keys;
  // Skip static dash when stroke-dashoffset was compiled into native `trim`
  // draw-on animation; otherwise clamp to Motolii's valid [0..1000] range.
  final hasTrimAnim = keys.any((k) => k.name == 'trim');
  if (hasStroke) {
    final sw = (style.strokeWidth * mat.scaleAvg * strokeScale).clamp(
      0.25,
      1000.0,
    );
    setMap['stroke_width'] = _r3(sw);
    if (!hasTrimAnim && style.strokeDash > 0) {
      setMap['dash'] = _r3(
        (style.strokeDash * mat.scaleAvg * strokeScale).clamp(0.0, 1000.0),
      );
      if (style.strokeGap > 0) {
        setMap['dash_gap'] = _r3(
          (style.strokeGap * mat.scaleAvg * strokeScale).clamp(0.0, 1000.0),
        );
      }
    }
  }
  final place = (node.attrs['data-place'] ?? node.attrs['data-stack'] ?? '')
      .trim()
      .toLowerCase();

  return PanelOp(
    op: 'add',
    kind: 'shape',
    file: 'path',
    name: name,
    setMap: setMap,
    sayMap: sayMap,
    keys: keys,
    place: place,
  );
}

String _layerName(_XmlNode node, String fallback) {
  final id = node.attrs['id']?.trim() ?? '';
  if (id.isNotEmpty) return id;
  final label = node.attrs['data-name']?.trim() ?? '';
  if (label.isNotEmpty) return label;
  return fallback;
}

bool _isHidden(_XmlNode node, _SvgStyle parentStyle, _SvgDefs defs) {
  final merged = _mergedCssDecls(node, defs);
  final disp = (merged['display'] ?? '').trim().toLowerCase();
  final vis = (merged['visibility'] ?? '').trim().toLowerCase();
  if (disp == 'none' || vis == 'hidden') return true;
  return false;
}
