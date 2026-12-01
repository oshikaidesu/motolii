// SVG XML DOM adapter, cascaded style state, <defs>/gradient resolver, and color normalization.
part of 'svg_compiler.dart';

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
  double? out;
  if (t.endsWith('px')) {
    out = double.tryParse(t.substring(0, t.length - 2));
  } else if (t.endsWith('pt')) {
    final v = double.tryParse(t.substring(0, t.length - 2));
    out = v == null ? null : v * (96.0 / 72.0);
  } else if (t.endsWith('em')) {
    final v = double.tryParse(t.substring(0, t.length - 2));
    out = v == null ? null : v * emBasis;
  } else {
    out = double.tryParse(t);
  }
  return (out != null && out.isFinite) ? out : null;
}

List<double> _parseNumList(String raw) {
  final out = <double>[];
  final re = RegExp(r'[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?');
  for (final m in re.allMatches(raw)) {
    final v = double.tryParse(m.group(0)!);
    if (v != null && v.isFinite) out.add(v);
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

double _r3(double v) {
  if (!v.isFinite) return 0.0;
  final scaled = v * 1000.0;
  if (!scaled.isFinite) return 0.0;
  return scaled.round() / 1000.0;
}

// ── XML/SVG DOM Adapter backed by package:xml ────────────────────────────────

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

_XmlNode _convertXmlElement(XmlElement el, {_XmlNode? parent}) {
  final attrs = <String, String>{};
  for (final a in el.attributes) {
    final full = a.name.qualified.toLowerCase();
    attrs[full] = a.value;
  }
  final node = _XmlNode(el.name.local.toLowerCase(), attrs, parent: parent);
  for (final child in el.children) {
    if (child is XmlElement) {
      node.children.add(_convertXmlElement(child, parent: node));
    } else if (child is XmlText) {
      node.textParts.add(child.value);
    } else if (child is XmlCDATA) {
      node.textParts.add(child.value);
    }
  }
  return node;
}

bool _isSpace(int cu) => cu == 0x20 || cu == 0x09 || cu == 0x0A || cu == 0x0D;

_XmlNode? _parseXmlRoot(String src) {
  try {
    final doc = XmlDocument.parse(src);
    return _convertXmlElement(doc.rootElement);
  } catch (_) {
    return null;
  }
}

class _SvgGradient {
  const _SvgGradient({
    required this.isRadial,
    required this.rampString,
    required this.angleDeg,
    required this.spread,
  });

  final bool isRadial;
  final String rampString;
  final double angleDeg;
  final String spread;
}

class _CssRule {
  const _CssRule({
    required this.selector,
    required this.specificity,
    required this.order,
    required this.decls,
  });

  final String selector;
  final int specificity;
  final int order;
  final Map<String, String> decls;
}

class _CssKeyframeStop {
  const _CssKeyframeStop({required this.fraction, required this.decls});

  final double fraction;
  final Map<String, String> decls;
}

class _SvgDefs {
  _SvgDefs({
    required this.nodesById,
    required this.gradients,
    required this.clipPaths,
    required this.masks,
    required this.cssRules,
    required this.cssVars,
    required this.keyframes,
  });

  final Map<String, _XmlNode> nodesById;
  final Map<String, _SvgGradient> gradients;
  final Map<String, _XmlNode> clipPaths;
  final Map<String, _XmlNode> masks;
  final List<_CssRule> cssRules;
  final Map<String, String> cssVars;
  final Map<String, List<_CssKeyframeStop>> keyframes;
  final Set<String> activeMasks = <String>{};
}

typedef _CompiledAnim = ({
  List<PanelKeySpec> keys,
  Map<String, String> loopProps,
});

typedef _SvgBounds = ({double minX, double minY, double maxX, double maxY});

_SvgDefs _buildSvgDefs(_XmlNode root) {
  final nodesById = <String, _XmlNode>{};
  final rawGrads = <String, _XmlNode>{};
  final clipPaths = <String, _XmlNode>{};
  final masks = <String, _XmlNode>{};
  final cssRules = <_CssRule>[];
  final cssVars = <String, String>{};
  final keyframes = <String, List<_CssKeyframeStop>>{};

  void walk(_XmlNode n) {
    final id = n.attrs['id']?.trim() ?? '';
    if (id.isNotEmpty) {
      nodesById[id] = n;
      if (n.tag == 'lineargradient' || n.tag == 'radialgradient') {
        rawGrads[id] = n;
      } else if (n.tag == 'clippath') {
        clipPaths[id] = n;
      } else if (n.tag == 'mask') {
        masks[id] = n;
      }
    }
    if (n.tag == 'style') {
      _parseCssBlockInto(n.allText(), cssRules, cssVars, keyframes);
    }
    for (final c in n.children) {
      walk(c);
    }
  }

  walk(root);

  final gradients = <String, _SvgGradient>{};
  for (final id in rawGrads.keys) {
    final built = _resolveGradient(id, rawGrads, <String>{});
    if (built != null) gradients[id] = built;
  }

  return _SvgDefs(
    nodesById: nodesById,
    gradients: gradients,
    clipPaths: clipPaths,
    masks: masks,
    cssRules: cssRules,
    cssVars: cssVars,
    keyframes: keyframes,
  );
}

_SvgGradient? _resolveGradient(
  String id,
  Map<String, _XmlNode> rawGrads,
  Set<String> seen,
) {
  if (!seen.add(id)) return null;
  final node = rawGrads[id];
  if (node == null) return null;

  _XmlNode? baseNode;
  final ref = _refIdOf(node);
  if (ref.isNotEmpty && rawGrads.containsKey(ref) && !seen.contains(ref)) {
    baseNode = rawGrads[ref];
  }

  final stops = <_XmlNode>[
    for (final c in node.children)
      if (c.tag == 'stop') c,
  ];
  final effectiveStops = stops.isNotEmpty
      ? stops
      : [
          if (baseNode != null)
            for (final c in baseNode.children)
              if (c.tag == 'stop') c,
        ];
  if (effectiveStops.length < 2) return null;

  final tokens = <String>[];
  for (var i = 0; i < effectiveStops.length; i++) {
    final st = effectiveStops[i];
    final inline = _parseInlineStyle(st.attrs['style']);
    final rawCol = (inline['stop-color'] ?? st.attrs['stop-color'] ?? '#000000')
        .trim();
    final hex = _toSixHex(rawCol);
    if (hex == null) continue;
    final opRaw = inline['stop-opacity'] ?? st.attrs['stop-opacity'];
    final opParsed = double.tryParse(opRaw?.trim() ?? '');
    final op = (opParsed != null && opParsed.isFinite ? opParsed : 1.0).clamp(
      0.0,
      1.0,
    );
    final off = _parseFraction(
      st.attrs['offset'],
      fallback: i / (effectiveStops.length - 1),
    );
    final alphaHex = op < 0.996
        ? (op * 255.0).round().clamp(0, 255).toRadixString(16).padLeft(2, '0')
        : '';
    tokens.add('$hex$alphaHex@${_r3(off)}');
  }
  if (tokens.length < 2) return null;

  final isRadial = node.tag == 'radialgradient';
  String attr(String k) => (node.attrs[k] ?? baseNode?.attrs[k] ?? '').trim();

  var angleDeg = 90.0;
  if (!isRadial) {
    final x1 = _parseGradCoord(attr('x1'), 0.0);
    final y1 = _parseGradCoord(attr('y1'), 0.0);
    final x2 = _parseGradCoord(attr('x2'), 1.0);
    final y2 = _parseGradCoord(attr('y2'), 0.0);
    var vx = x2 - x1;
    var vy = y2 - y1;
    final gt = attr('gradienttransform');
    if (gt.isNotEmpty) {
      final gm = _parseTransform(gt);
      final nvx = gm.a * vx + gm.c * vy;
      final nvy = gm.b * vx + gm.d * vy;
      vx = nvx;
      vy = nvy;
    }
    if (vx.abs() > 1e-5 || vy.abs() > 1e-5) {
      angleDeg = math.atan2(vx, vy) * 180.0 / math.pi;
    }
  }

  final rawSpread = attr('spreadmethod').toLowerCase();
  final spread = rawSpread == 'reflect' || rawSpread == 'repeat'
      ? rawSpread
      : 'pad';

  return _SvgGradient(
    isRadial: isRadial,
    rampString: tokens.join(' '),
    angleDeg: angleDeg,
    spread: spread,
  );
}

double _parseGradCoord(String raw, double fallback) {
  if (raw.isEmpty) return fallback;
  if (raw.endsWith('%')) {
    final v = double.tryParse(raw.substring(0, raw.length - 1).trim());
    return v == null ? fallback : v / 100.0;
  }
  return double.tryParse(raw) ?? fallback;
}

double _parseFraction(String? raw, {required double fallback}) {
  if (raw == null || raw.trim().isEmpty) return fallback.clamp(0.0, 1.0);
  final t = raw.trim();
  if (t.endsWith('%')) {
    final v = double.tryParse(t.substring(0, t.length - 1).trim());
    return v == null ? fallback.clamp(0.0, 1.0) : (v / 100.0).clamp(0.0, 1.0);
  }
  return (double.tryParse(t) ?? fallback).clamp(0.0, 1.0);
}

String _refIdOf(_XmlNode node) {
  final raw = (node.attrs['href'] ?? node.attrs['xlink:href'] ?? '').trim();
  if (raw.startsWith('#')) return raw.substring(1).trim();
  return '';
}

String? _extractUrlRefId(String value) {
  final m = RegExp(
    r'''url\(\s*['"]?#([^'"\)\s]+)['"]?\s*\)''',
    caseSensitive: false,
  ).firstMatch(value);
  return m?.group(1)?.trim();
}

// ── Named CSS Color & rgb() -> 6-hex Normalizer ──────────────────────────────

const _namedCssHex = <String, String>{
  'black': '000000',
  'white': 'ffffff',
  'red': 'ff0000',
  'green': '008000',
  'blue': '0000ff',
  'yellow': 'ffff00',
  'cyan': '00ffff',
  'aqua': '00ffff',
  'magenta': 'ff00ff',
  'fuchsia': 'ff00ff',
  'orange': 'ffa500',
  'purple': '800080',
  'pink': 'ffc0cb',
  'gray': '808080',
  'grey': '808080',
  'silver': 'c0c0c0',
  'navy': '000080',
  'teal': '008080',
  'lime': '00ff00',
  'maroon': '800000',
  'olive': '808000',
  'gold': 'ffd700',
  'coral': 'ff7f50',
  'indigo': '4b0082',
  'violet': 'ee82ee',
};

String? _toSixHex(String raw) {
  final t = raw.trim().toLowerCase();
  if (t.isEmpty || t == 'none' || t == 'transparent') return null;
  if (_namedCssHex.containsKey(t)) return _namedCssHex[t];
  if (t.startsWith('#')) {
    final h = t.substring(1);
    if (h.length == 3 && RegExp(r'^[0-9a-f]{3}$').hasMatch(h)) {
      return '${h[0]}${h[0]}${h[1]}${h[1]}${h[2]}${h[2]}';
    }
    if ((h.length == 6 || h.length == 8) &&
        RegExp(r'^[0-9a-f]+$').hasMatch(h)) {
      return h.substring(0, 6);
    }
  }
  final rgb = RegExp(r'^rgba?\(([^)]+)\)$').firstMatch(t);
  if (rgb != null) {
    final nums = _parseNumList(rgb.group(1)!);
    if (nums.length >= 3) {
      String ch(double v) => (v.isFinite ? v : 0.0)
          .clamp(0.0, 255.0)
          .round()
          .toRadixString(16)
          .padLeft(2, '0');
      return '${ch(nums[0])}${ch(nums[1])}${ch(nums[2])}';
    }
  }
  if (t.length == 6 && RegExp(r'^[0-9a-f]{6}$').hasMatch(t)) return t;
  return null;
}
