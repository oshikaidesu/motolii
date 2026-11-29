// SVG primitive-to-path converters, 2D affine transforms, path bounds, and anatomical pivots.
part of 'svg_compiler.dart';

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

// ── Shape & Group Bounds & Pivot Helpers ─────────────────────────────────────

class _BoundsPathProxy extends PathProxy {
  _BoundsPathProxy(this.mat);

  final _Mat2D mat;
  double minX = double.infinity;
  double minY = double.infinity;
  double maxX = double.negativeInfinity;
  double maxY = double.negativeInfinity;

  bool get hasBounds => minX.isFinite && maxX.isFinite;

  void _add(double x, double y) {
    final (tx, ty) = mat.apply(x, y);
    if (tx < minX) minX = tx;
    if (ty < minY) minY = ty;
    if (tx > maxX) maxX = tx;
    if (ty > maxY) maxY = ty;
  }

  @override
  void moveTo(double x, double y) => _add(x, y);

  @override
  void lineTo(double x, double y) => _add(x, y);

  @override
  void cubicTo(
    double x1,
    double y1,
    double x2,
    double y2,
    double x3,
    double y3,
  ) {
    _add(x1, y1);
    _add(x2, y2);
    _add(x3, y3);
  }

  @override
  void close() {}
}

_SvgBounds? _pathBoundsSvg(String rawD, _Mat2D mat) {
  final bounds = _BoundsPathProxy(mat);
  try {
    writeSvgPathDataToPath(rawD, bounds);
  } catch (_) {
    return null;
  }
  if (!bounds.hasBounds) return null;
  return (
    minX: bounds.minX,
    minY: bounds.minY,
    maxX: bounds.maxX,
    maxY: bounds.maxY,
  );
}

_SvgBounds? _subtreeBoundsSvg(
  _XmlNode root,
  _SvgDefs defs,
  _Mat2D rootMat, {
  int depth = 0,
}) {
  if (depth > 8) return null;
  var minX = double.infinity;
  var minY = double.infinity;
  var maxX = double.negativeInfinity;
  var maxY = double.negativeInfinity;

  void include(_SvgBounds? b) {
    if (b == null) return;
    if (b.minX < minX) minX = b.minX;
    if (b.minY < minY) minY = b.minY;
    if (b.maxX > maxX) maxX = b.maxX;
    if (b.maxY > maxY) maxY = b.maxY;
  }

  void includePt(double x, double y) {
    if (x < minX) minX = x;
    if (y < minY) minY = y;
    if (x > maxX) maxX = x;
    if (y > maxY) maxY = y;
  }

  void walk(_XmlNode n, _Mat2D m, int d) {
    if (d > 8) return;
    for (final c in n.children) {
      if (_skipTags.contains(c.tag)) continue;
      final cm = m.multiply(_parseTransform(c.attrs['transform']));
      if (c.tag == 'g') {
        walk(c, cm, d + 1);
      } else if (c.tag == 'use') {
        final ref = defs.nodesById[_refIdOf(c)];
        if (ref != null) {
          final ux = _numAttr(c, 'x') ?? 0.0;
          final uy = _numAttr(c, 'y') ?? 0.0;
          final um = (ux != 0.0 || uy != 0.0)
              ? cm.multiply(_Mat2D(1, 0, 0, 1, ux, uy))
              : cm;
          if (ref.tag == 'g' || ref.tag == 'symbol') {
            walk(ref, um, d + 1);
          } else {
            final raw = _rawGeometryPath(ref);
            if (raw != null) include(_pathBoundsSvg(raw, um));
          }
        }
      } else if (c.tag == 'image') {
        final x = _numAttr(c, 'x') ?? 0.0;
        final y = _numAttr(c, 'y') ?? 0.0;
        final w = _numAttr(c, 'width') ?? 0.0;
        final h = _numAttr(c, 'height') ?? 0.0;
        if (w > 0 && h > 0) {
          for (final (px, py) in [
            (x, y),
            (x + w, y),
            (x + w, y + h),
            (x, y + h),
          ]) {
            final (tx, ty) = cm.apply(px, py);
            includePt(tx, ty);
          }
        }
      } else if (c.tag == 'text') {
        final x = _numAttr(c, 'x') ?? 0.0;
        final y = _numAttr(c, 'y') ?? 0.0;
        final (tx, ty) = cm.apply(x, y);
        includePt(tx, ty);
      } else {
        final raw = _rawGeometryPath(c);
        if (raw != null && raw.isNotEmpty) {
          include(_pathBoundsSvg(raw, cm));
        }
      }
    }
  }

  walk(root, rootMat, depth);
  if (!minX.isFinite || !maxX.isFinite) return null;
  return (minX: minX, minY: minY, maxX: maxX, maxY: maxY);
}

/// Extracts an explicit 3-argument SMIL `<animateTransform type="rotate" from="deg cx cy">`
/// rotation center `(cx, cy)` in local SVG user units, or null.
(double, double)? _smilRotateOriginLocal(_XmlNode node) {
  for (final c in node.children) {
    if (c.tag != 'animatetransform') continue;
    if ((c.attrs['type'] ?? '').trim().toLowerCase() != 'rotate') continue;
    for (final attr in const ['from', 'to', 'values']) {
      final raw = c.attrs[attr]?.trim() ?? '';
      if (raw.isEmpty) continue;
      final firstPart = raw.split(';').first;
      final nums = _parseNumList(firstPart);
      if (nums.length >= 3) return (nums[1], nums[2]);
    }
  }
  return null;
}

/// Resolves the exact anatomical pivot `(pivX, pivY)` in root SVG space for
/// any shape or `<g>`, respecting:
/// 1. `<animateMotion>` local origin `mat.apply(0, 0)`
/// 2. SMIL `<animateTransform type="rotate" ...>` 3-arg `(cx, cy)` pivot
/// 3. CSS / SVG `transform-origin` (keywords, `%`, `px`, `transform-box`)
/// 4. Bounding-box center fallback
(double, double)? _nodePivotSvg(
  _XmlNode node,
  _SvgDefs defs,
  _Mat2D mat, {
  _SvgBounds? bounds,
}) {
  final merged = _mergedCssDecls(node, defs);
  final origin = merged['transform-origin']?.trim().toLowerCase() ?? '';
  final tfBox = (merged['transform-box'] ?? '').trim().toLowerCase();

  // 1. <animateMotion> translates the element's local origin along the curve.
  if (_nodeHasAnimateMotion(node) && origin.isEmpty) {
    return mat.apply(0.0, 0.0);
  }

  // 2. SMIL 3-argument rotate(angle, cx, cy) defines the exact pivot.
  final smilPivot = _smilRotateOriginLocal(node);
  if (smilPivot != null) {
    return mat.apply(smilPivot.$1, smilPivot.$2);
  }

  // 3. Explicit transform-origin (CSS or presentation attribute).
  if (origin.isNotEmpty) {
    final toks = origin.split(RegExp(r'\s+'));
    final isFillBox = tfBox == 'fill-box';
    var tokX = toks[0];
    var tokY = toks.length > 1 ? toks[1] : 'center';
    // CSS allows vertical keyword first (e.g. `transform-origin: bottom center`).
    if (tokX == 'top' ||
        tokX == 'bottom' ||
        tokY == 'left' ||
        tokY == 'right') {
      final tmp = tokX;
      tokX = tokY;
      tokY = tmp;
    }
    final xKeywordOrPct =
        tokX == 'left' ||
        tokX == 'right' ||
        tokX == 'center' ||
        tokX.endsWith('%');
    final yKeywordOrPct =
        tokY == 'top' ||
        tokY == 'bottom' ||
        tokY == 'center' ||
        tokY.endsWith('%');

    if (!xKeywordOrPct && !yKeywordOrPct && !isFillBox) {
      // Absolute SVG user-space coordinates (e.g. `transform-origin="100 100"`).
      final lx = _parseSvgLength(tokX, 16.0);
      final ly = _parseSvgLength(tokY, 16.0);
      if (lx != null && ly != null) return mat.apply(lx, ly);
    }

    if (bounds != null) {
      final ox = _parseOriginCoord(
        tokX,
        bounds.minX,
        bounds.maxX,
        isFillBox: isFillBox,
      );
      final oy = _parseOriginCoord(
        tokY,
        bounds.minY,
        bounds.maxY,
        isFillBox: isFillBox,
      );
      if (ox != null && oy != null) return (ox, oy);
    }
  }

  // 4. Default: bounding box center.
  if (bounds == null) return null;
  return ((bounds.minX + bounds.maxX) * 0.5, (bounds.minY + bounds.maxY) * 0.5);
}

double? _parseOriginCoord(
  String tok,
  double lo,
  double hi, {
  required bool isFillBox,
}) {
  if (tok == 'left' || tok == 'top') return lo;
  if (tok == 'right' || tok == 'bottom') return hi;
  if (tok == 'center') return (lo + hi) * 0.5;
  if (tok.endsWith('%')) {
    final pct = double.tryParse(tok.substring(0, tok.length - 1));
    return pct == null ? null : lo + (hi - lo) * (pct / 100.0);
  }
  final px = _parseSvgLength(tok, 16.0);
  if (px == null) return null;
  return isFillBox ? lo + px : px;
}

/// Extracts raw SVG path `d` for any geometric shape tag (or null).
String? _rawGeometryPath(_XmlNode node) {
  switch (node.tag) {
    case 'path':
      return node.attrs['d']?.trim();
    case 'rect':
      return _rectToSvgPath(node);
    case 'circle':
      return _circleToSvgPath(node);
    case 'ellipse':
      return _ellipseToSvgPath(node);
    case 'line':
      return _lineToSvgPath(node);
    case 'polyline':
      return _polyToSvgPath(node, close: false);
    case 'polygon':
      return _polyToSvgPath(node, close: true);
    default:
      return null;
  }
}
