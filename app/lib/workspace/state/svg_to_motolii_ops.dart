// Compiles standard SVG documents into editable native Motolii PanelOps (groups,
// path shapes, and text layers) mapped directly from viewBox to stage coordinates.
import 'dart:math' as math;

import 'package:flutter/animation.dart' show Cubic;
import 'package:motolii/widgets/custom_ui/panel_node.dart'
    show PanelKeySpec, PanelOp;
import 'package:path_parsing/path_parsing.dart'
    show PathProxy, writeSvgPathDataToPath;

part 'svg_to_motolii_defs.dart';

/// Result of compiling one SVG document into native Motolii ops.
typedef SvgImportResult = ({
  List<PanelOp> ops,
  List<String> errors,
  List<String> warnings,
});

/// Natural pixel dimensions of an image referenced by an SVG `<image>` element.
typedef SvgImageSize = ({double width, double height});

/// Compiles [svgSource] into editable native Motolii `group`, `shape` (`path`),
/// `text`, and `image` [PanelOp]s mapped accurately from the SVG `viewBox` to
/// the Motolii stage (`stageWidth × stageHeight`, origin at center).
SvgImportResult compileSvgToPanelOps(
  String svgSource, {
  required double stageWidth,
  required double stageHeight,
  String defaultName = 'SVG Graphic',
  String defaultPlace = '',
  int? behindLayer,
  int? aboveLayer,
  double? raiseBy,
  String? baseDir,
  SvgImageSize? Function(String path)? probeImageSize,
}) {
  final warnings = <String>[];
  final root = _parseXmlRoot(svgSource);
  if (root == null || root.tag != 'svg') {
    return (
      ops: const [],
      errors: const ['import_svg: expected a root <svg> element'],
      warnings: warnings,
    );
  }

  final vb = _parseViewBox(root);
  final fitScale = math.min(stageWidth / vb.w, stageHeight / vb.h);
  final strokeScale = 1080.0 / vb.h;
  final cx = vb.x + vb.w * 0.5;
  final cy = vb.y + vb.h * 0.5;

  final defs = _buildSvgDefs(root);
  final baseStyle = _SvgStyle.initial().mergeNode(root, defs);

  // Warn on malformed `data-trim` / `data-fade` ranges instead of silently dropping animation.
  void checkDataRanges(_XmlNode n) {
    for (final attr in const ['data-trim', 'data-fade']) {
      final raw = n.attrs[attr]?.trim();
      if (raw != null && raw.isNotEmpty && _parseTimeRange(raw) == null) {
        warnings.add(
          '<${n.tag}> $attr="$raw" ignored: expected "start..end" seconds (e.g. "0.15..0.60").',
        );
      }
    }
    for (final c in n.children) {
      checkDataRanges(c);
    }
  }

  checkDataRanges(root);

  final topGroups = <PanelOp>[];
  final looseChildren = <PanelOp>[];

  for (final child in root.children) {
    if (_skipTags.contains(child.tag)) continue;
    if (child.tag == 'g') {
      final grp = _compileGroup(
        child,
        defs: defs,
        parentStyle: baseStyle,
        parentMat: _Mat2D.identity,
        cx: cx,
        cy: cy,
        fitScale: fitScale,
        strokeScale: strokeScale,
        warnings: warnings,
        isTopLevel: true,
        fallbackPlace: defaultPlace,
        behindLayer: behindLayer,
        aboveLayer: aboveLayer,
        raiseBy: raiseBy,
        baseDir: baseDir,
        probeImageSize: probeImageSize,
      );
      if (grp != null) topGroups.add(grp);
    } else {
      final built = _compileNode(
        child,
        defs: defs,
        parentStyle: baseStyle,
        parentMat: _Mat2D.identity,
        cx: cx,
        cy: cy,
        fitScale: fitScale,
        strokeScale: strokeScale,
        warnings: warnings,
        baseDir: baseDir,
        probeImageSize: probeImageSize,
      );
      if (built != null) looseChildren.add(built);
    }
  }

  final out = <PanelOp>[];
  if (looseChildren.isNotEmpty) {
    out.add(
      PanelOp(
        op: 'group',
        name: defaultName,
        setMap: const {},
        sayMap: {'name': defaultName, 'space': '2d'},
        place: defaultPlace,
        behindLayer: behindLayer,
        aboveLayer: aboveLayer,
        raiseBy: raiseBy,
        children: looseChildren,
      ),
    );
  }
  out.addAll(topGroups);

  if (out.isEmpty) {
    return (
      ops: const [],
      errors: const [
        'import_svg: no supported SVG shapes (<path>, <rect>, <circle>, <ellipse>, <line>, <polyline>, <polygon>), <use>, <text>, or <image> elements found',
      ],
      warnings: warnings,
    );
  }
  return (ops: out, errors: const [], warnings: warnings);
}

const _skipTags = {
  'defs',
  'style',
  'title',
  'desc',
  'metadata',
  'clippath',
  'mask',
  'lineargradient',
  'radialgradient',
  'filter',
  'symbol',
  'animate',
  'animatetransform',
  'animatemotion',
  'set',
};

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

PanelOp? _compileImage(
  _XmlNode node, {
  required _SvgDefs defs,
  required _SvgStyle style,
  required _Mat2D mat,
  required double cx,
  required double cy,
  required double fitScale,
  required List<String> warnings,
  String? baseDir,
  SvgImageSize? Function(String path)? probeImageSize,
}) {
  final rawHref = (node.attrs['href'] ?? node.attrs['xlink:href'] ?? '').trim();
  if (rawHref.isEmpty) {
    warnings.add('import_svg: skipped <image> without href');
    return null;
  }
  if (rawHref.startsWith('data:') ||
      rawHref.startsWith('http://') ||
      rawHref.startsWith('https://')) {
    warnings.add('import_svg: skipped remote/data-URI <image> "$rawHref"');
    return null;
  }

  var filePath = rawHref;
  if (filePath.startsWith('file://')) {
    final uri = Uri.tryParse(filePath);
    if (uri != null && uri.scheme == 'file') {
      filePath = uri.toFilePath();
    }
  } else if (!filePath.startsWith('/') &&
      baseDir != null &&
      baseDir.isNotEmpty) {
    final cleanBase = baseDir.endsWith('/')
        ? baseDir.substring(0, baseDir.length - 1)
        : baseDir;
    filePath = '$cleanBase/$filePath';
  }

  final x = _numAttr(node, 'x') ?? 0.0;
  final y = _numAttr(node, 'y') ?? 0.0;
  final attrW = _numAttr(node, 'width');
  final attrH = _numAttr(node, 'height');
  final natural = probeImageSize?.call(filePath);
  final naturalAspect =
      (natural != null && natural.width > 0 && natural.height > 0)
      ? natural.width / natural.height
      : null;

  double boxW;
  double boxH;
  if (attrW != null && attrW > 0 && attrH != null && attrH > 0) {
    boxW = attrW;
    boxH = attrH;
  } else if (attrH != null && attrH > 0) {
    boxH = attrH;
    boxW = naturalAspect != null ? attrH * naturalAspect : attrH;
  } else if (attrW != null && attrW > 0) {
    boxW = attrW;
    boxH = naturalAspect != null ? attrW / naturalAspect : attrW;
  } else if (natural != null && natural.width > 0 && natural.height > 0) {
    boxW = natural.width;
    boxH = natural.height;
  } else {
    warnings.add(
      'import_svg: skipped <image> without width/height "$filePath"',
    );
    return null;
  }

  final par = _parsePreserveAspectRatio(
    node.attrs['preserveaspectratio'] ?? node.attrs['preserveAspectRatio'],
  );

  // Motolii's image quad at scale=(1,1) has height=1.0 and width=naturalAspect.
  double localCx;
  double localCy;
  double scaleX;
  double scaleY;
  final sxMag = mat.scaleXMag;
  final syMag = mat.scaleYMag;

  if (par.none && naturalAspect != null) {
    localCx = x + boxW * 0.5;
    localCy = y + boxH * 0.5;
    scaleY = boxH * syMag * fitScale;
    scaleX = (boxW * sxMag * fitScale) / naturalAspect;
  } else if (naturalAspect != null) {
    final boxAspect = boxW / boxH;
    final fitByHeight = par.slice
        ? boxAspect < naturalAspect
        : boxAspect > naturalAspect;
    final drawH = fitByHeight ? boxH : boxW / naturalAspect;
    final drawW = fitByHeight ? boxH * naturalAspect : boxW;
    localCx = x + (boxW - drawW) * par.alignX + drawW * 0.5;
    localCy = y + (boxH - drawH) * par.alignY + drawH * 0.5;
    scaleY = drawH * syMag * fitScale;
    scaleX = drawH * sxMag * fitScale;
  } else {
    localCx = x + boxW * 0.5;
    localCy = y + boxH * 0.5;
    scaleY = boxH * syMag * fitScale;
    scaleX = boxH * sxMag * fitScale;
  }

  if (mat.determinant < 0) {
    scaleX = -scaleX;
  }

  final (tx, ty) = mat.apply(localCx, localCy);
  final mx = (tx - cx) * fitScale;
  final my = (cy - ty) * fitScale;
  final name = _layerName(node, 'Image');
  final sayMap = <String, String>{'name': name, 'space': '2d'};
  final setMap = <String, double>{
    'x': _r3(mx),
    'y': _r3(my),
    'scale_x': _r3(scaleX),
    'scale_y': _r3(scaleY),
  };

  final rot = mat.rotationDeg;
  if (rot.abs() > 0.05) {
    setMap['rotate'] = _r3(-rot);
  }
  final effectiveOpacity = style.opacity.clamp(0.0, 1.0);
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
    baseX: mx,
    baseY: my,
    baseRotDeg: rot.abs() > 0.05 ? -rot : 0.0,
    baseScaleX: scaleX,
    baseScaleY: scaleY,
    fitScale: fitScale,
    matScale: mat.scaleAvg,
    strokeScale: 1.0,
  );
  sayMap.addAll(anim.loopProps);
  final place = (node.attrs['data-place'] ?? node.attrs['data-stack'] ?? '')
      .trim()
      .toLowerCase();

  return PanelOp(
    op: 'add',
    kind: 'image',
    file: filePath,
    name: name,
    setMap: setMap,
    sayMap: sayMap,
    keys: anim.keys,
    place: place,
  );
}

({bool none, bool slice, double alignX, double alignY})
_parsePreserveAspectRatio(String? raw) {
  if (raw == null || raw.trim().isEmpty) {
    return (none: false, slice: false, alignX: 0.5, alignY: 0.5);
  }
  final tokens = raw.trim().split(RegExp(r'\s+'));
  var idx = 0;
  if (tokens.isNotEmpty && tokens[0].toLowerCase() == 'defer') idx++;
  if (idx >= tokens.length) {
    return (none: false, slice: false, alignX: 0.5, alignY: 0.5);
  }
  final align = tokens[idx];
  if (align.toLowerCase() == 'none') {
    return (none: true, slice: false, alignX: 0.5, alignY: 0.5);
  }
  final lower = align.toLowerCase();
  final ax = lower.startsWith('xmin')
      ? 0.0
      : (lower.startsWith('xmax') ? 1.0 : 0.5);
  final ay = lower.endsWith('ymin')
      ? 0.0
      : (lower.endsWith('ymax') ? 1.0 : 0.5);
  final slice =
      idx + 1 < tokens.length && tokens[idx + 1].toLowerCase() == 'slice';
  return (none: false, slice: slice, alignX: ax, alignY: ay);
}

/// Reads natural pixel dimensions from PNG, GIF, WebP, JPEG, or SVG header bytes.
SvgImageSize? probeImageSizeFromBytes(List<int> bytes) {
  final n = bytes.length;
  if (n < 10) return null;

  // PNG: 8-byte signature + IHDR width/height at offsets 16..23 (big-endian)
  if (n >= 24 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47) {
    final w = _be32(bytes, 16);
    final h = _be32(bytes, 20);
    if (w > 0 && h > 0) return (width: w.toDouble(), height: h.toDouble());
  }

  // GIF87a / GIF89a: little-endian 16-bit width/height at offsets 6..9
  if (bytes[0] == 0x47 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x38) {
    final w = bytes[6] | (bytes[7] << 8);
    final h = bytes[8] | (bytes[9] << 8);
    if (w > 0 && h > 0) return (width: w.toDouble(), height: h.toDouble());
  }

  // WebP: RIFF....WEBP followed by VP8X, VP8 , or VP8L chunk
  if (n >= 30 &&
      bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50) {
    final tag = String.fromCharCodes(bytes.sublist(12, 16));
    if (tag == 'VP8X') {
      final w = 1 + (bytes[24] | (bytes[25] << 8) | (bytes[26] << 16));
      final h = 1 + (bytes[27] | (bytes[28] << 8) | (bytes[29] << 16));
      if (w > 0 && h > 0) return (width: w.toDouble(), height: h.toDouble());
    } else if (tag == 'VP8 ') {
      final w = (bytes[26] | (bytes[27] << 8)) & 0x3FFF;
      final h = (bytes[28] | (bytes[29] << 8)) & 0x3FFF;
      if (w > 0 && h > 0) return (width: w.toDouble(), height: h.toDouble());
    } else if (tag == 'VP8L' && bytes[20] == 0x2F) {
      final bits =
          bytes[21] | (bytes[22] << 8) | (bytes[23] << 16) | (bytes[24] << 24);
      final w = 1 + (bits & 0x3FFF);
      final h = 1 + ((bits >> 14) & 0x3FFF);
      if (w > 0 && h > 0) return (width: w.toDouble(), height: h.toDouble());
    }
  }

  // JPEG: SOI (FF D8) -> walk segments until SOF0..SOF15 (excluding DHT/JPG/DAC)
  if (bytes[0] == 0xFF && bytes[1] == 0xD8) {
    var i = 2;
    while (i + 9 < n) {
      if (bytes[i] != 0xFF) {
        i++;
        continue;
      }
      while (i < n && bytes[i] == 0xFF) {
        i++;
      }
      if (i >= n) break;
      final marker = bytes[i++];
      if (marker == 0xD9 || marker == 0xDA) break;
      if (marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) continue;
      if (i + 2 > n) break;
      final segLen = (bytes[i] << 8) | bytes[i + 1];
      if (segLen < 2 || i + segLen > n) break;
      final isSof =
          marker >= 0xC0 &&
          marker <= 0xCF &&
          marker != 0xC4 &&
          marker != 0xC8 &&
          marker != 0xCC;
      if (isSof && i + 7 < n) {
        final h = (bytes[i + 3] << 8) | bytes[i + 4];
        final w = (bytes[i + 5] << 8) | bytes[i + 6];
        if (w > 0 && h > 0) return (width: w.toDouble(), height: h.toDouble());
      }
      i += segLen;
    }
  }

  // SVG file referenced by <image href="...svg"/>
  final headText = String.fromCharCodes(bytes.take(math.min(n, 1024)));
  if (headText.contains('<svg')) {
    final parsed = _parseXmlRoot(headText);
    if (parsed != null && parsed.tag == 'svg') {
      final vb = _parseViewBox(parsed);
      if (vb.w > 0 && vb.h > 0) return (width: vb.w, height: vb.h);
    }
  }
  return null;
}

int _be32(List<int> b, int o) =>
    (b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3];

PanelOp? _compileText(
  _XmlNode node, {
  required _SvgDefs defs,
  required _SvgStyle style,
  required _Mat2D mat,
  required double cx,
  required double cy,
  required double fitScale,
}) {
  final baseX = _numAttr(node, 'x') ?? 0.0;
  final baseY = _numAttr(node, 'y') ?? 0.0;
  final lines = <String>[];
  final lineYs = <double>[];
  var curY = baseY;

  if (node.children.any((c) => c.tag == 'tspan')) {
    var curX = baseX;
    var firstX = baseX;
    var sawLine = false;
    for (final c in node.children) {
      if (c.tag != 'tspan') continue;
      final t = _cleanSvgText(c.allText());
      if (t.isEmpty) continue;
      final tx = _numAttr(c, 'x');
      final ty = _numAttr(c, 'y');
      final tdy = _parseSvgLength(c.attrs['dy'], style.fontSize);
      if (tx != null) curX = tx;
      if (!sawLine) {
        firstX = curX;
        sawLine = true;
      }
      if (ty != null) {
        curY = ty;
      } else if (tdy != null) {
        curY += tdy;
      }
      lines.add(t);
      lineYs.add(curY);
    }
    if (lines.isEmpty) return null;
    final avgY = lineYs.length == 1
        ? lineYs.first
        : (lineYs.first + lineYs.last) * 0.5;
    final lineSpacing = lineYs.length > 1
        ? ((lineYs.last - lineYs.first) / (lineYs.length - 1)) /
              math.max(style.fontSize, 1.0)
        : style.lineHeight;
    return _buildTextOp(
      node,
      defs: defs,
      text: lines.join('\n'),
      svgX: firstX,
      svgY: avgY,
      isMultiline: lines.length > 1,
      lineSpacing: lineSpacing,
      style: style,
      mat: mat,
      cx: cx,
      cy: cy,
      fitScale: fitScale,
    );
  }

  final rawText = _cleanSvgText(node.allText());
  if (rawText.isEmpty) return null;
  return _buildTextOp(
    node,
    defs: defs,
    text: rawText,
    svgX: baseX,
    svgY: baseY,
    isMultiline: rawText.contains('\n'),
    lineSpacing: style.lineHeight,
    style: style,
    mat: mat,
    cx: cx,
    cy: cy,
    fitScale: fitScale,
  );
}

PanelOp _buildTextOp(
  _XmlNode node, {
  required _SvgDefs defs,
  required String text,
  required double svgX,
  required double svgY,
  required bool isMultiline,
  required double lineSpacing,
  required _SvgStyle style,
  required _Mat2D mat,
  required double cx,
  required double cy,
  required double fitScale,
}) {
  final (tx, ty) = mat.apply(svgX, svgY);
  // Motolii text `size` spans ascent + descent (~1.22em), while SVG font-size is 1em.
  final fontSizeStage = (style.fontSize * 1.22 * mat.scaleAvg * fitScale).clamp(
    0.015,
    100.0,
  );
  final isVertical =
      style.writingMode.contains('vertical') ||
      style.writingMode == 'tb' ||
      style.writingMode == 'tb-rl';

  var mx = (tx - cx) * fitScale;
  var my = (cy - ty) * fitScale;

  // SVG <text y> is alphabetic baseline by default; Motolii text y is vertical center.
  if (!isVertical) {
    final bl = style.dominantBaseline;
    if (bl == 'hanging' || bl == 'text-before-edge' || bl == 'top') {
      if (!isMultiline) my -= fontSizeStage * 0.45;
    } else if (bl != 'central' && bl != 'middle') {
      my += fontSizeStage * 0.30;
    }
  } else {
    // In vertical-rl SVG, y marks the top of the vertical run; shift down to center.
    final charCount = text.replaceAll('\n', '').runes.length;
    final runHeight = fontSizeStage * charCount * 1.05;
    if (style.textAnchor == 'start') {
      my -= runHeight * 0.5;
    } else if (style.textAnchor == 'end') {
      my += runHeight * 0.5;
    }
  }

  final alignWord = switch (style.textAnchor) {
    'middle' || 'center' => 'center',
    'end' || 'right' => 'right',
    _ => 'left',
  };
  final anchorX = switch (style.textAnchor) {
    'middle' || 'center' => 0.0,
    'end' || 'right' => 1.0,
    _ => -1.0,
  };

  final fontFile = _resolveSvgFontHint(
    style.fontFamily,
    weight: style.fontWeight,
    italic: style.fontStyle == 'italic' || style.fontStyle == 'oblique',
    text: text,
  );

  final name = _layerName(node, 'Text');
  final fillGradId = _extractUrlRefId(style.fill);
  final fillGrad = fillGradId != null ? defs.gradients[fillGradId] : null;
  final fill = fillGrad != null
      ? fillGrad.rampString
      : (style.fill.isEmpty || style.fill == 'none' || fillGradId != null)
      ? '111111'
      : style.fill;
  final sayMap = <String, String>{
    'name': name,
    'space': '2d',
    'text': text,
    'fill': fill,
    'align': isVertical ? 'center' : alignWord,
    if (isVertical) 'writing': 'vertical',
  };
  final setMap = <String, double>{
    'x': _r3(mx),
    'y': _r3(my),
    'size': _r3(fontSizeStage),
    'anchor_x': isVertical ? 0.0 : anchorX,
  };
  if (fillGrad != null) {
    sayMap['gradient'] = fillGrad.isRadial ? 'radial' : 'linear';
    if (!fillGrad.isRadial) {
      setMap['gradient_angle'] = _r3(fillGrad.angleDeg + mat.rotationDeg);
    }
    if (fillGrad.spread != 'pad') {
      sayMap['gradient_spread'] = fillGrad.spread;
    }
  }
  if (style.letterSpacingEm != 0.0) {
    setMap['letter_spacing'] = _r3(style.letterSpacingEm * 1000.0);
  }
  if (isMultiline && lineSpacing > 0.4 && (lineSpacing - 1.2).abs() > 0.04) {
    setMap['line_spacing'] = _r3(lineSpacing);
  }
  final rot = mat.rotationDeg;
  if (rot.abs() > 0.05) {
    setMap['rotate'] = _r3(-rot);
  }
  final effectiveOpacity = (style.opacity * style.fillOpacity).clamp(0.0, 1.0);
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
    baseX: mx,
    baseY: my,
    baseRotDeg: rot.abs() > 0.05 ? -rot : 0.0,
    baseScaleX: 1.0,
    baseScaleY: 1.0,
    fitScale: fitScale,
    matScale: mat.scaleAvg,
    strokeScale: 1.0,
  );
  sayMap.addAll(anim.loopProps);
  final place = (node.attrs['data-place'] ?? node.attrs['data-stack'] ?? '')
      .trim()
      .toLowerCase();

  return PanelOp(
    op: 'add',
    kind: 'text',
    file: fontFile,
    name: name,
    setMap: setMap,
    sayMap: sayMap,
    keys: anim.keys,
    place: place,
  );
}

List<PanelKeySpec> _parseDataKeys(
  _XmlNode node, {
  required double baseOpacity,
  double baseX = 0.0,
  double baseY = 0.0,
  double fitScale = 1.0,
}) {
  final keys = <PanelKeySpec>[];
  const defaultEase = 'Bezier 0.22 1 0.36 1';

  // data-trim="0.15..0.60" -> trim 1.0 -> 0.0
  final trimRange = _parseTimeRange(node.attrs['data-trim']);
  if (trimRange != null) {
    keys.add(
      PanelKeySpec(
        name: 'trim',
        at: trimRange.$1,
        value: 1.0,
        ease: defaultEase,
      ),
    );
    keys.add(PanelKeySpec(name: 'trim', at: trimRange.$2, value: 0.0));
  }

  // data-fade="0.20..0.55" -> opacity 0.0 -> baseOpacity
  final fadeRange = _parseTimeRange(node.attrs['data-fade']);
  if (fadeRange != null) {
    keys.add(
      PanelKeySpec(
        name: 'opacity',
        at: fadeRange.$1,
        value: 0.0,
        ease: defaultEase,
      ),
    );
    keys.add(
      PanelKeySpec(name: 'opacity', at: fadeRange.$2, value: baseOpacity),
    );
  }

  // data-slide-x="-0.35@0.0..0.6" (stage units) or "-40px@0.0..0.6" (SVG px)
  for (final (attr, prop, base, invertPx) in [
    ('data-slide-x', 'x', baseX, false),
    ('data-slide-y', 'y', baseY, true),
  ]) {
    final raw = node.attrs[attr]?.trim();
    if (raw == null || raw.isEmpty) continue;
    final parts = raw.split('@');
    final deltaRaw = parts[0].trim().toLowerCase();
    double? delta;
    if (deltaRaw.endsWith('px')) {
      final px = double.tryParse(deltaRaw.substring(0, deltaRaw.length - 2));
      if (px != null) delta = (invertPx ? -px : px) * fitScale;
    } else {
      delta = double.tryParse(deltaRaw);
    }
    final range = parts.length > 1 ? _parseTimeRange(parts[1]) : (0.0, 0.55);
    if (delta != null && range != null) {
      keys.add(
        PanelKeySpec(
          name: prop,
          at: range.$1,
          value: _r3(base + delta),
          ease: defaultEase,
        ),
      );
      keys.add(PanelKeySpec(name: prop, at: range.$2, value: _r3(base)));
    }
  }
  return keys;
}

(double, double)? _parseTimeRange(String? raw) {
  if (raw == null || raw.trim().isEmpty) return null;
  final parts = raw.trim().split(RegExp(r'\.\.|-|,'));
  if (parts.length < 2) return null;
  final t0 = double.tryParse(parts[0].trim());
  final t1 = double.tryParse(parts[1].trim());
  if (t0 == null || t1 == null || t1 <= t0) return null;
  return (t0, t1);
}

String _resolveSvgFontHint(
  String familyList, {
  required int weight,
  required bool italic,
  required String text,
}) {
  final hasCjk = RegExp(r'[\u3040-\u30ff\u3400-\u9fff]').hasMatch(text);
  final first = familyList
      .split(',')
      .map((s) => s.trim().replaceAll("'", '').replaceAll('"', ''))
      .where((s) => s.isNotEmpty)
      .toList();
  final lower = first.map((s) => s.toLowerCase()).join(' ');

  if (hasCjk) {
    // Only use an explicit CJK font file if named; otherwise verified Arial Unicode.
    return 'Arial Unicode';
  }
  if (lower.contains('sfnsmono')) {
    return 'SFNSMono';
  }
  if (lower.contains('mono') ||
      lower.contains('courier') ||
      lower.contains('menlo') ||
      lower.contains('consolas')) {
    return weight >= 600 ? 'Courier New Bold' : 'Andale Mono';
  }
  if (lower.contains('condensed') ||
      lower.contains('impact') ||
      lower.contains('oswald') ||
      lower.contains('bebas')) {
    return 'DIN Condensed Bold';
  }
  if (lower.contains('newyork') ||
      lower.contains('bodoni') ||
      lower.contains('caslon') ||
      lower.contains('georgia') ||
      lower.contains('times') ||
      lower.contains('serif') && !lower.contains('sans-serif')) {
    if (italic) return 'NewYorkItalic';
    if (lower.contains('bodoni')) return 'Bodoni 72 Smallcaps Book';
    if (lower.contains('caslon')) return 'BigCaslon';
    return 'NewYork';
  }
  if (lower.contains('arial black') || weight >= 800) {
    return 'Arial Black';
  }
  if (weight >= 700 &&
      (lower.contains('helvetica') ||
          lower.contains('arial') ||
          lower.contains('inter') ||
          lower.contains('sans'))) {
    return italic ? 'Arial Bold Italic' : 'Arial Bold';
  }
  if (lower.contains('helvetica') || lower.contains('arial')) {
    return italic ? 'Arial Italic' : 'Arial';
  }
  if (first.isNotEmpty &&
      first.first.toLowerCase() != 'sans-serif' &&
      first.first.toLowerCase() != 'system-ui') {
    return first.first;
  }
  return italic ? 'SFNSItalic' : 'SFNS';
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

// ── SVG primitive -> path data converters ────────────────────────────────────

String? _rectToSvgPath(_XmlNode n) {
  final x = _numAttr(n, 'x') ?? 0.0;
  final y = _numAttr(n, 'y') ?? 0.0;
  final w = _numAttr(n, 'width') ?? 0.0;
  final h = _numAttr(n, 'height') ?? 0.0;
  if (w <= 0 || h <= 0) return null;
  var rx = _numAttr(n, 'rx') ?? _numAttr(n, 'ry') ?? 0.0;
  var ry = _numAttr(n, 'ry') ?? _numAttr(n, 'rx') ?? 0.0;
  rx = rx.clamp(0.0, w * 0.5);
  ry = ry.clamp(0.0, h * 0.5);
  if (rx <= 0.001 || ry <= 0.001) {
    return 'M $x $y L ${x + w} $y L ${x + w} ${y + h} L $x ${y + h} Z';
  }
  const k = 0.55228475;
  final kx = rx * k;
  final ky = ry * k;
  return 'M ${x + rx} $y '
      'L ${x + w - rx} $y '
      'C ${x + w - rx + kx} $y ${x + w} ${y + ry - ky} ${x + w} ${y + ry} '
      'L ${x + w} ${y + h - ry} '
      'C ${x + w} ${y + h - ry + ky} ${x + w - rx + kx} ${y + h} ${x + w - rx} ${y + h} '
      'L ${x + rx} ${y + h} '
      'C ${x + rx - kx} ${y + h} $x ${y + h - ry + ky} $x ${y + h - ry} '
      'L $x ${y + ry} '
      'C $x ${y + ry - ky} ${x + rx - kx} $y ${x + rx} $y Z';
}

String? _circleToSvgPath(_XmlNode n) {
  final cx = _numAttr(n, 'cx') ?? 0.0;
  final cy = _numAttr(n, 'cy') ?? 0.0;
  final r = _numAttr(n, 'r') ?? 0.0;
  if (r <= 0) return null;
  return _ellipsePath(cx, cy, r, r);
}

String? _ellipseToSvgPath(_XmlNode n) {
  final cx = _numAttr(n, 'cx') ?? 0.0;
  final cy = _numAttr(n, 'cy') ?? 0.0;
  final rx = _numAttr(n, 'rx') ?? 0.0;
  final ry = _numAttr(n, 'ry') ?? 0.0;
  if (rx <= 0 || ry <= 0) return null;
  return _ellipsePath(cx, cy, rx, ry);
}

String _ellipsePath(double cx, double cy, double rx, double ry) {
  const k = 0.55228475;
  final kx = rx * k;
  final ky = ry * k;
  return 'M $cx ${cy - ry} '
      'C ${cx + kx} ${cy - ry} ${cx + rx} ${cy - ky} ${cx + rx} $cy '
      'C ${cx + rx} ${cy + ky} ${cx + kx} ${cy + ry} $cx ${cy + ry} '
      'C ${cx - kx} ${cy + ry} ${cx - rx} ${cy + ky} ${cx - rx} $cy '
      'C ${cx - rx} ${cy - ky} ${cx - kx} ${cy - ry} $cx ${cy - ry} Z';
}

String? _lineToSvgPath(_XmlNode n) {
  final x1 = _numAttr(n, 'x1') ?? 0.0;
  final y1 = _numAttr(n, 'y1') ?? 0.0;
  final x2 = _numAttr(n, 'x2') ?? 0.0;
  final y2 = _numAttr(n, 'y2') ?? 0.0;
  return 'M $x1 $y1 L $x2 $y2';
}

String? _polyToSvgPath(_XmlNode n, {required bool close}) {
  final raw = n.attrs['points']?.trim() ?? '';
  if (raw.isEmpty) return null;
  final nums = _parseNumList(raw);
  if (nums.length < 4) return null;
  final buf = StringBuffer('M ${nums[0]} ${nums[1]}');
  for (var i = 2; i + 1 < nums.length; i += 2) {
    buf.write(' L ${nums[i]} ${nums[i + 1]}');
  }
  if (close) buf.write(' Z');
  return buf.toString();
}

String _transformSvgPath(
  String rawD, {
  required _Mat2D mat,
  required double cx,
  required double cy,
  required double fitScale,
}) {
  final proxy = _TransformingPathProxy(
    mat: mat,
    cx: cx,
    cy: cy,
    fitScale: fitScale,
  );
  try {
    writeSvgPathDataToPath(rawD, proxy);
  } catch (_) {
    return '';
  }
  return proxy.build();
}

class _TransformingPathProxy extends PathProxy {
  _TransformingPathProxy({
    required this.mat,
    required this.cx,
    required this.cy,
    required this.fitScale,
  });

  final _Mat2D mat;
  final double cx;
  final double cy;
  final double fitScale;
  final StringBuffer _buf = StringBuffer();

  (double, double) _pt(double x, double y) {
    final (tx, ty) = mat.apply(x, y);
    return ((tx - cx) * fitScale, (ty - cy) * fitScale);
  }

  String _f(double v) {
    final s = v.toStringAsFixed(4);
    if (!s.contains('.')) return s;
    return s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  }

  @override
  void moveTo(double x, double y) {
    final (px, py) = _pt(x, y);
    if (_buf.isNotEmpty) _buf.write(' ');
    _buf.write('M ${_f(px)} ${_f(py)}');
  }

  @override
  void lineTo(double x, double y) {
    final (px, py) = _pt(x, y);
    _buf.write(' L ${_f(px)} ${_f(py)}');
  }

  @override
  void cubicTo(
    double x1,
    double y1,
    double x2,
    double y2,
    double x3,
    double y3,
  ) {
    final (p1x, p1y) = _pt(x1, y1);
    final (p2x, p2y) = _pt(x2, y2);
    final (p3x, p3y) = _pt(x3, y3);
    _buf.write(
      ' C ${_f(p1x)} ${_f(p1y)} ${_f(p2x)} ${_f(p2y)} ${_f(p3x)} ${_f(p3y)}',
    );
  }

  @override
  void close() {
    _buf.write(' Z');
  }

  String build() => _buf.toString();
}

// ── 2D Affine Transform Matrix ───────────────────────────────────────────────

class _Mat2D {
  const _Mat2D(this.a, this.b, this.c, this.d, this.e, this.f);

  static const identity = _Mat2D(1, 0, 0, 1, 0, 0);

  final double a, b, c, d, e, f;

  _Mat2D multiply(_Mat2D o) => _Mat2D(
    a * o.a + c * o.b,
    b * o.a + d * o.b,
    a * o.c + c * o.d,
    b * o.c + d * o.d,
    a * o.e + c * o.f + e,
    b * o.e + d * o.f + f,
  );

  (double, double) apply(double x, double y) =>
      (a * x + c * y + e, b * x + d * y + f);

  double get scaleXMag => math.sqrt(a * a + b * b);

  double get scaleYMag => math.sqrt(c * c + d * d);

  double get determinant => a * d - b * c;

  double get scaleAvg => 0.5 * (scaleXMag + scaleYMag);

  double get rotationDeg => math.atan2(b, a) * 180.0 / math.pi;
}

_Mat2D _parseTransform(String? raw) {
  if (raw == null || raw.trim().isEmpty) return _Mat2D.identity;
  var acc = _Mat2D.identity;
  final re = RegExp(r'([a-zA-Z]+)\s*\(([^)]*)\)');
  for (final m in re.allMatches(raw)) {
    final fn = m.group(1)!.toLowerCase();
    final nums = _parseNumList(m.group(2)!);
    switch (fn) {
      case 'translate':
        if (nums.isNotEmpty) {
          final tx = nums[0];
          final ty = nums.length > 1 ? nums[1] : 0.0;
          acc = acc.multiply(_Mat2D(1, 0, 0, 1, tx, ty));
        }
      case 'scale':
        if (nums.isNotEmpty) {
          final sx = nums[0];
          final sy = nums.length > 1 ? nums[1] : sx;
          acc = acc.multiply(_Mat2D(sx, 0, 0, sy, 0, 0));
        }
      case 'rotate':
        if (nums.isNotEmpty) {
          final rad = nums[0] * math.pi / 180.0;
          final cos = math.cos(rad);
          final sin = math.sin(rad);
          if (nums.length >= 3) {
            final rcx = nums[1];
            final rcy = nums[2];
            acc = acc
                .multiply(_Mat2D(1, 0, 0, 1, rcx, rcy))
                .multiply(_Mat2D(cos, sin, -sin, cos, 0, 0))
                .multiply(_Mat2D(1, 0, 0, 1, -rcx, -rcy));
          } else {
            acc = acc.multiply(_Mat2D(cos, sin, -sin, cos, 0, 0));
          }
        }
      case 'skewx':
        if (nums.isNotEmpty) {
          acc = acc.multiply(
            _Mat2D(1, 0, math.tan(nums[0] * math.pi / 180.0), 1, 0, 0),
          );
        }
      case 'skewy':
        if (nums.isNotEmpty) {
          acc = acc.multiply(
            _Mat2D(1, math.tan(nums[0] * math.pi / 180.0), 0, 1, 0, 0),
          );
        }
      case 'matrix':
        if (nums.length >= 6) {
          acc = acc.multiply(
            _Mat2D(nums[0], nums[1], nums[2], nums[3], nums[4], nums[5]),
          );
        }
    }
  }
  return acc;
}

// ── Cascaded SVG Style State ─────────────────────────────────────────────────

class _SvgStyle {
  const _SvgStyle({
    required this.fill,
    required this.fillRule,
    required this.stroke,
    required this.strokeWidth,
    required this.strokeDash,
    required this.strokeGap,
    required this.opacity,
    required this.fillOpacity,
    required this.strokeOpacity,
    required this.fontFamily,
    required this.fontSize,
    required this.fontWeight,
    required this.fontStyle,
    required this.textAnchor,
    required this.dominantBaseline,
    required this.writingMode,
    required this.letterSpacingEm,
    required this.lineHeight,
    required this.blend,
  });

  factory _SvgStyle.initial() => const _SvgStyle(
    fill: '000000',
    fillRule: 'nonzero',
    stroke: '',
    strokeWidth: 1.0,
    strokeDash: 0.0,
    strokeGap: 0.0,
    opacity: 1.0,
    fillOpacity: 1.0,
    strokeOpacity: 1.0,
    fontFamily: '',
    fontSize: 32.0,
    fontWeight: 400,
    fontStyle: 'normal',
    textAnchor: 'start',
    dominantBaseline: 'alphabetic',
    writingMode: 'horizontal-tb',
    letterSpacingEm: 0.0,
    lineHeight: 1.25,
    blend: '',
  );

  final String fill;
  final String fillRule;
  final String stroke;
  final double strokeWidth;
  final double strokeDash;
  final double strokeGap;
  final double opacity;
  final double fillOpacity;
  final double strokeOpacity;
  final String fontFamily;
  final double fontSize;
  final int fontWeight;
  final String fontStyle;
  final String textAnchor;
  final String dominantBaseline;
  final String writingMode;
  final double letterSpacingEm;
  final double lineHeight;
  final String blend;

  _SvgStyle mergeNode(_XmlNode node, _SvgDefs defs) {
    final merged = _mergedCssDecls(node, defs);

    final nextFontSize =
        _parseSvgLength(merged['font-size'], fontSize) ?? fontSize;

    var nextDash = strokeDash;
    var nextGap = strokeGap;
    if (merged.containsKey('stroke-dasharray')) {
      final rawDash = merged['stroke-dasharray']!.trim().toLowerCase();
      if (rawDash == 'none' || rawDash.isEmpty) {
        nextDash = 0.0;
        nextGap = 0.0;
      } else {
        final nums = _parseNumList(rawDash);
        if (nums.isNotEmpty) {
          nextDash = nums[0];
          nextGap = nums.length > 1 ? nums[1] : nums[0];
        }
      }
    }

    var nextLetterEm = letterSpacingEm;
    if (merged.containsKey('letter-spacing')) {
      final ls = merged['letter-spacing']!.trim().toLowerCase();
      if (ls == 'normal') {
        nextLetterEm = 0.0;
      } else if (ls.endsWith('em')) {
        nextLetterEm =
            double.tryParse(ls.substring(0, ls.length - 2)) ?? nextLetterEm;
      } else {
        final px = _parseSvgLength(ls, nextFontSize);
        if (px != null && nextFontSize > 0) nextLetterEm = px / nextFontSize;
      }
    }

    var nextWeight = fontWeight;
    if (merged.containsKey('font-weight')) {
      final fw = merged['font-weight']!.trim().toLowerCase();
      if (fw == 'bold' || fw == 'bolder') {
        nextWeight = 700;
      } else if (fw == 'normal') {
        nextWeight = 400;
      } else {
        nextWeight = int.tryParse(fw) ?? nextWeight;
      }
    }

    final rawFillRule = (merged['fill-rule'] ?? fillRule).trim().toLowerCase();
    return _SvgStyle(
      fill: merged.containsKey('fill') ? _cleanColor(merged['fill']!) : fill,
      fillRule: rawFillRule == 'evenodd' ? 'evenodd' : 'nonzero',
      stroke: merged.containsKey('stroke')
          ? _cleanColor(merged['stroke']!)
          : stroke,
      strokeWidth:
          _parseSvgLength(merged['stroke-width'], nextFontSize) ?? strokeWidth,
      strokeDash: nextDash,
      strokeGap: nextGap,
      opacity: opacity * (double.tryParse(merged['opacity'] ?? '') ?? 1.0),
      fillOpacity: double.tryParse(merged['fill-opacity'] ?? '') ?? fillOpacity,
      strokeOpacity:
          double.tryParse(merged['stroke-opacity'] ?? '') ?? strokeOpacity,
      fontFamily: merged['font-family'] ?? fontFamily,
      fontSize: nextFontSize,
      fontWeight: nextWeight,
      fontStyle: (merged['font-style'] ?? fontStyle).trim().toLowerCase(),
      textAnchor: (merged['text-anchor'] ?? textAnchor).trim().toLowerCase(),
      dominantBaseline: (merged['dominant-baseline'] ?? dominantBaseline)
          .trim()
          .toLowerCase(),
      writingMode: (merged['writing-mode'] ?? writingMode).trim().toLowerCase(),
      letterSpacingEm: nextLetterEm,
      lineHeight: double.tryParse(merged['line-height'] ?? '') ?? lineHeight,
      blend: merged['mix-blend-mode'] ?? blend,
    );
  }
}

String _cleanColor(String raw) {
  final t = raw.trim().toLowerCase();
  if (t.isEmpty || t == 'none' || t == 'transparent') return 'none';
  if (t.startsWith('url(')) return raw.trim();
  if (t == 'currentcolor') return '#111111';
  final hex = _toSixHex(raw);
  if (hex != null) return '#$hex';
  return raw.trim();
}

Map<String, String> _parseInlineStyle(String? style) {
  final out = <String, String>{};
  if (style == null || style.trim().isEmpty) return out;
  for (final decl in style.split(';')) {
    final idx = decl.indexOf(':');
    if (idx <= 0) continue;
    final k = decl.substring(0, idx).trim().toLowerCase();
    final v = decl.substring(idx + 1).trim();
    if (k.isNotEmpty && v.isNotEmpty) out[k] = v;
  }
  return out;
}

({double x, double y, double w, double h}) _parseViewBox(_XmlNode svg) {
  final vb = svg.attrs['viewbox'] ?? svg.attrs['viewBox'];
  if (vb != null && vb.trim().isNotEmpty) {
    final nums = _parseNumList(vb);
    if (nums.length >= 4 && nums[2] > 0 && nums[3] > 0) {
      return (x: nums[0], y: nums[1], w: nums[2], h: nums[3]);
    }
  }
  final w = _parseSvgLength(svg.attrs['width'], 1920) ?? 1920.0;
  final h = _parseSvgLength(svg.attrs['height'], 1080) ?? 1080.0;
  return (x: 0.0, y: 0.0, w: w > 0 ? w : 1920.0, h: h > 0 ? h : 1080.0);
}

double? _numAttr(_XmlNode n, String key) => _parseSvgLength(n.attrs[key], 16.0);

double? _parseSvgLength(String? raw, double emBasis) {
  if (raw == null) return null;
  final t = raw.trim().toLowerCase();
  if (t.isEmpty) return null;
  if (t.endsWith('px')) return double.tryParse(t.substring(0, t.length - 2));
  if (t.endsWith('pt')) {
    final v = double.tryParse(t.substring(0, t.length - 2));
    return v == null ? null : v * (96.0 / 72.0);
  }
  if (t.endsWith('em')) {
    final v = double.tryParse(t.substring(0, t.length - 2));
    return v == null ? null : v * emBasis;
  }
  return double.tryParse(t);
}

List<double> _parseNumList(String raw) {
  final out = <double>[];
  final re = RegExp(r'[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?');
  for (final m in re.allMatches(raw)) {
    final v = double.tryParse(m.group(0)!);
    if (v != null) out.add(v);
  }
  return out;
}

String _cleanSvgText(String raw) => raw
    .replaceAll('\r\n', '\n')
    .replaceAll('\r', '\n')
    .split('\n')
    .map((line) => line.replaceAll(RegExp(r'[ \t]+'), ' ').trim())
    .where((line) => line.isNotEmpty)
    .join('\n');

double _r3(double v) => (v * 1000).round() / 1000.0;

// ── Minimal Pure-Dart XML/SVG DOM Parser (zero external dependencies) ────────

class _XmlNode {
  _XmlNode(this.tag, this.attrs, {this.parent});
  final String tag;
  final Map<String, String> attrs;
  final _XmlNode? parent;
  final List<_XmlNode> children = [];
  final List<String> textParts = [];

  String allText() {
    if (children.isEmpty) return textParts.join();
    final buf = StringBuffer();
    for (final t in textParts) {
      buf.write(t);
    }
    for (final c in children) {
      buf.write(c.allText());
    }
    return buf.toString();
  }
}

_XmlNode? _parseXmlRoot(String src) {
  final stack = <_XmlNode>[];
  _XmlNode? root;
  var i = 0;
  final len = src.length;

  while (i < len) {
    final lt = src.indexOf('<', i);
    if (lt < 0) {
      if (stack.isNotEmpty) {
        stack.last.textParts.add(_decodeXmlEntities(src.substring(i)));
      }
      break;
    }
    if (lt > i && stack.isNotEmpty) {
      stack.last.textParts.add(_decodeXmlEntities(src.substring(i, lt)));
    }
    if (src.startsWith('<!--', lt)) {
      final end = src.indexOf('-->', lt + 4);
      i = end < 0 ? len : end + 3;
      continue;
    }
    if (src.startsWith('<![CDATA[', lt)) {
      final end = src.indexOf(']]>', lt + 9);
      if (stack.isNotEmpty && end > lt) {
        stack.last.textParts.add(src.substring(lt + 9, end));
      }
      i = end < 0 ? len : end + 3;
      continue;
    }
    if (src.startsWith('<?', lt) || src.startsWith('<!', lt)) {
      final end = src.indexOf('>', lt + 2);
      i = end < 0 ? len : end + 1;
      continue;
    }
    if (src.startsWith('</', lt)) {
      final end = src.indexOf('>', lt + 2);
      if (stack.isNotEmpty) stack.removeLast();
      i = end < 0 ? len : end + 1;
      continue;
    }

    // Parse opening/self-closing tag respecting quoted attribute values.
    var p = lt + 1;
    while (p < len &&
        !_isSpace(src.codeUnitAt(p)) &&
        src[p] != '>' &&
        src[p] != '/') {
      p++;
    }
    final rawTag = src.substring(lt + 1, p);
    final colon = rawTag.indexOf(':');
    final tag = (colon >= 0 ? rawTag.substring(colon + 1) : rawTag)
        .toLowerCase();
    final attrs = <String, String>{};
    var selfClosing = false;

    while (p < len) {
      while (p < len && _isSpace(src.codeUnitAt(p))) {
        p++;
      }
      if (p >= len) break;
      if (src[p] == '>') {
        p++;
        break;
      }
      if (src[p] == '/' && p + 1 < len && src[p + 1] == '>') {
        selfClosing = true;
        p += 2;
        break;
      }
      final kStart = p;
      while (p < len &&
          !_isSpace(src.codeUnitAt(p)) &&
          src[p] != '=' &&
          src[p] != '>' &&
          src[p] != '/') {
        p++;
      }
      final key = src.substring(kStart, p).toLowerCase();
      while (p < len && _isSpace(src.codeUnitAt(p))) {
        p++;
      }
      var val = '';
      if (p < len && src[p] == '=') {
        p++;
        while (p < len && _isSpace(src.codeUnitAt(p))) {
          p++;
        }
        if (p < len && (src[p] == '"' || src[p] == "'")) {
          final q = src[p++];
          final vStart = p;
          while (p < len && src[p] != q) {
            p++;
          }
          val = _decodeXmlEntities(src.substring(vStart, p));
          if (p < len) p++;
        } else {
          final vStart = p;
          while (p < len && !_isSpace(src.codeUnitAt(p)) && src[p] != '>') {
            p++;
          }
          val = _decodeXmlEntities(src.substring(vStart, p));
        }
      }
      if (key.isNotEmpty) attrs[key] = val;
    }

    final node = _XmlNode(
      tag,
      attrs,
      parent: stack.isNotEmpty ? stack.last : null,
    );
    if (stack.isNotEmpty) {
      stack.last.children.add(node);
    } else {
      root ??= node;
    }
    if (!selfClosing) stack.add(node);
    i = p;
  }
  return root;
}

bool _isSpace(int cu) => cu == 0x20 || cu == 0x09 || cu == 0x0A || cu == 0x0D;

String _decodeXmlEntities(String s) {
  if (!s.contains('&')) return s;
  return s
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) {
        final cp = int.tryParse(m.group(1)!, radix: 16);
        return cp != null ? String.fromCharCode(cp) : m.group(0)!;
      })
      .replaceAllMapped(RegExp(r'&#([0-9]+);'), (m) {
        final cp = int.tryParse(m.group(1)!);
        return cp != null ? String.fromCharCode(cp) : m.group(0)!;
      });
}
