// Compiles standard SVG documents into editable native Motolii PanelOps (groups,
// path shapes, and text layers) mapped directly from viewBox to stage coordinates.
import 'dart:math' as math;

import 'package:motolii/widgets/custom_ui/panel_node.dart'
    show PanelKeySpec, PanelOp;
import 'package:path_parsing/path_parsing.dart'
    show PathProxy, writeSvgPathDataToPath;

/// Result of compiling one SVG document into native Motolii ops.
typedef SvgImportResult = ({
  List<PanelOp> ops,
  List<String> errors,
  List<String> warnings,
});

/// Compiles [svgSource] into editable native Motolii `group`, `shape` (`path`),
/// and `text` [PanelOp]s mapped accurately from the SVG `viewBox` to the
/// Motolii stage (`stageWidth × stageHeight`, origin at center).
SvgImportResult compileSvgToPanelOps(
  String svgSource, {
  required double stageWidth,
  required double stageHeight,
  String defaultName = 'SVG Graphic',
  String defaultPlace = '',
  int? behindLayer,
  int? aboveLayer,
  double? raiseBy,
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

  final cssRules = _parseCssStyleBlocks(root);
  final baseStyle = _SvgStyle.initial().mergeNode(root, cssRules);

  final topGroups = <PanelOp>[];
  final looseChildren = <PanelOp>[];

  for (final child in root.children) {
    if (_skipTags.contains(child.tag)) continue;
    if (child.tag == 'g') {
      final grp = _compileGroup(
        child,
        parentStyle: baseStyle,
        parentMat: _Mat2D.identity,
        cssRules: cssRules,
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
      );
      if (grp != null) topGroups.add(grp);
    } else {
      final built = _compileLeaf(
        child,
        parentStyle: baseStyle,
        parentMat: _Mat2D.identity,
        cssRules: cssRules,
        cx: cx,
        cy: cy,
        fitScale: fitScale,
        strokeScale: strokeScale,
        warnings: warnings,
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
        'import_svg: no supported SVG shapes (<path>, <rect>, <circle>, <ellipse>, <line>, <polyline>, <polygon>) or <text> elements found',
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
};

PanelOp? _compileGroup(
  _XmlNode node, {
  required _SvgStyle parentStyle,
  required _Mat2D parentMat,
  required Map<String, Map<String, String>> cssRules,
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
}) {
  if (_isHidden(node, parentStyle, cssRules)) return null;
  final style = parentStyle.mergeNode(node, cssRules);
  final mat = parentMat.multiply(_parseTransform(node.attrs['transform']));
  final children = <PanelOp>[];

  for (final c in node.children) {
    if (_skipTags.contains(c.tag)) continue;
    if (c.tag == 'g') {
      final sub = _compileGroup(
        c,
        parentStyle: style,
        parentMat: mat,
        cssRules: cssRules,
        cx: cx,
        cy: cy,
        fitScale: fitScale,
        strokeScale: strokeScale,
        warnings: warnings,
        isTopLevel: false,
      );
      if (sub != null) {
        // Flatten nested transform-only <g> without explicit id into parent group
        // to keep Motolii's timeline clean and readable.
        if ((c.attrs['id']?.trim().isEmpty ?? true) &&
            (c.attrs['data-place']?.trim().isEmpty ?? true)) {
          children.addAll(sub.children);
        } else {
          children.add(sub);
        }
      }
    } else {
      final leaf = _compileLeaf(
        c,
        parentStyle: style,
        parentMat: mat,
        cssRules: cssRules,
        cx: cx,
        cy: cy,
        fitScale: fitScale,
        strokeScale: strokeScale,
        warnings: warnings,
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
  final keys = _parseDataKeys(node, baseOpacity: 1.0);

  return PanelOp(
    op: 'group',
    name: name,
    setMap: const {},
    sayMap: {'name': name, 'space': '2d'},
    keys: keys,
    place: place,
    behindLayer: isTopLevel ? behindLayer : null,
    aboveLayer: isTopLevel ? aboveLayer : null,
    raiseBy: isTopLevel ? raiseBy : null,
    children: children,
  );
}

PanelOp? _compileLeaf(
  _XmlNode node, {
  required _SvgStyle parentStyle,
  required _Mat2D parentMat,
  required Map<String, Map<String, String>> cssRules,
  required double cx,
  required double cy,
  required double fitScale,
  required double strokeScale,
  required List<String> warnings,
}) {
  if (_isHidden(node, parentStyle, cssRules)) return null;
  final style = parentStyle.mergeNode(node, cssRules);
  final mat = parentMat.multiply(_parseTransform(node.attrs['transform']));

  if (node.tag == 'text') {
    return _compileText(
      node,
      style: style,
      mat: mat,
      cssRules: cssRules,
      cx: cx,
      cy: cy,
      fitScale: fitScale,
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

  final transformed = _transformSvgPath(
    rawPath,
    mat: mat,
    cx: cx,
    cy: cy,
    fitScale: fitScale,
  );
  if (transformed.isEmpty) return null;

  final fillRaw = node.tag == 'line' ? 'none' : style.fill;
  final strokeRaw = style.stroke;
  final hasStroke =
      strokeRaw.isNotEmpty && strokeRaw != 'none' && strokeRaw != 'transparent';
  final hasFill =
      fillRaw.isNotEmpty && fillRaw != 'none' && fillRaw != 'transparent';
  if (!hasFill && !hasStroke) return null;

  final name = _layerName(node, node.tag);
  final sayMap = <String, String>{
    'name': name,
    'space': '2d',
    'path': transformed,
    'fill': hasFill ? fillRaw : 'none',
    if (hasStroke) 'stroke': strokeRaw,
  };
  final setMap = <String, double>{};
  if (hasStroke) {
    final sw = (style.strokeWidth * mat.scaleAvg * strokeScale).clamp(
      0.25,
      120.0,
    );
    setMap['stroke_width'] = _r3(sw);
    if (style.strokeDash > 0) {
      setMap['dash'] = _r3(style.strokeDash * mat.scaleAvg * strokeScale);
      if (style.strokeGap > 0) {
        setMap['dash_gap'] = _r3(style.strokeGap * mat.scaleAvg * strokeScale);
      }
    }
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

  final keys = _parseDataKeys(node, baseOpacity: effectiveOpacity);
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

PanelOp? _compileText(
  _XmlNode node, {
  required _SvgStyle style,
  required _Mat2D mat,
  required Map<String, Map<String, String>> cssRules,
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
  final fontSizeStage = (style.fontSize * mat.scaleAvg * fitScale).clamp(
    0.015,
    4.0,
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
  final fill = (style.fill.isEmpty || style.fill == 'none')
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

  final keys = _parseDataKeys(
    node,
    baseOpacity: effectiveOpacity,
    baseX: mx,
    baseY: my,
  );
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
    keys: keys,
    place: place,
  );
}

List<PanelKeySpec> _parseDataKeys(
  _XmlNode node, {
  required double baseOpacity,
  double baseX = 0.0,
  double baseY = 0.0,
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

  // data-slide-x="-0.35@0.0..0.6" or data-slide-y="-0.15@0.1..0.55"
  for (final (attr, prop, base) in [
    ('data-slide-x', 'x', baseX),
    ('data-slide-y', 'y', baseY),
  ]) {
    final raw = node.attrs[attr]?.trim();
    if (raw == null || raw.isEmpty) continue;
    final parts = raw.split('@');
    final delta = double.tryParse(parts[0].trim());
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
  if (lower.contains('mono') ||
      lower.contains('courier') ||
      lower.contains('menlo') ||
      lower.contains('consolas')) {
    return 'SFNSMono';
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

bool _isHidden(
  _XmlNode node,
  _SvgStyle parentStyle,
  Map<String, Map<String, String>> cssRules,
) {
  final disp = (node.attrs['display'] ?? '').trim().toLowerCase();
  final vis = (node.attrs['visibility'] ?? '').trim().toLowerCase();
  if (disp == 'none' || vis == 'hidden') return true;
  final inline = _parseInlineStyle(node.attrs['style']);
  if (inline['display'] == 'none' || inline['visibility'] == 'hidden') {
    return true;
  }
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

  double get scaleAvg =>
      0.5 * (math.sqrt(a * a + b * b) + math.sqrt(c * c + d * d));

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

  _SvgStyle mergeNode(
    _XmlNode node,
    Map<String, Map<String, String>> cssRules,
  ) {
    final merged = <String, String>{};
    // 1. Tag CSS rule, 2. .class CSS rules, 3. Presentation attrs, 4. Inline style=""
    if (cssRules.containsKey(node.tag)) merged.addAll(cssRules[node.tag]!);
    final clsAttr = node.attrs['class']?.trim() ?? '';
    if (clsAttr.isNotEmpty) {
      for (final c in clsAttr.split(RegExp(r'\s+'))) {
        final hit = cssRules['.$c'];
        if (hit != null) merged.addAll(hit);
      }
    }
    for (final e in node.attrs.entries) {
      if (e.key != 'style' && e.key != 'class') merged[e.key] = e.value;
    }
    merged.addAll(_parseInlineStyle(node.attrs['style']));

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

    return _SvgStyle(
      fill: merged.containsKey('fill') ? _cleanColor(merged['fill']!) : fill,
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
  if (t.startsWith('url(')) return 'none';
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

Map<String, Map<String, String>> _parseCssStyleBlocks(_XmlNode root) {
  final rules = <String, Map<String, String>>{};
  void walk(_XmlNode n) {
    if (n.tag == 'style') {
      final css = n.allText().replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '');
      for (final m in RegExp(r'([^{}]+)\{([^{}]+)\}').allMatches(css)) {
        final decls = _parseInlineStyle(m.group(2));
        for (final sel in m.group(1)!.split(',')) {
          final key = sel.trim();
          if (key.isNotEmpty) rules[key] = {...?rules[key], ...decls};
        }
      }
    }
    for (final c in n.children) {
      walk(c);
    }
  }

  walk(root);
  return rules;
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
  _XmlNode(this.tag, this.attrs);
  final String tag;
  final Map<String, String> attrs;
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

    final node = _XmlNode(tag, attrs);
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
