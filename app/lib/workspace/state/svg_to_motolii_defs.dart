// Defs indexing (<use>, gradients, <clipPath>/<mask>), full CSS selector &
// @keyframes compiler, SMIL <animate>/<animateTransform>/<animateMotion>
// compiler, and anatomical pivot/bounds helpers for svg_to_motolii_ops.dart.
part of 'svg_to_motolii_ops.dart';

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
  const _SvgDefs({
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
    final op = (double.tryParse(opRaw?.trim() ?? '') ?? 1.0).clamp(0.0, 1.0);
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

// ── CSS Block, Selectors, Variables & @keyframes Parser ──────────────────────

void _parseCssBlockInto(
  String rawCss,
  List<_CssRule> cssRules,
  Map<String, String> cssVars,
  Map<String, List<_CssKeyframeStop>> keyframes,
) {
  final css = rawCss.replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '');
  var i = 0;
  final n = css.length;
  while (i < n) {
    final open = css.indexOf('{', i);
    if (open < 0) break;
    final header = css.substring(i, open).trim();
    var depth = 1;
    var j = open + 1;
    while (j < n && depth > 0) {
      if (css[j] == '{') {
        depth++;
      } else if (css[j] == '}') {
        depth--;
      }
      j++;
    }
    final body = css.substring(open + 1, j - 1);
    i = j;

    final kfMatch = RegExp(
      r'^@(?:-\w+-)?keyframes\s+([a-zA-Z0-9_-]+)',
      caseSensitive: false,
    ).firstMatch(header);
    if (kfMatch != null) {
      final name = kfMatch.group(1)!.trim();
      final byFrac = <double, Map<String, String>>{};
      for (final sm in RegExp(r'([^{}]+)\{([^{}]+)\}').allMatches(body)) {
        final decls = _parseInlineStyle(sm.group(2));
        if (decls.isEmpty) continue;
        for (final rawKey in sm.group(1)!.split(',')) {
          final k = rawKey.trim().toLowerCase();
          double? frac;
          if (k == 'from') {
            frac = 0.0;
          } else if (k == 'to') {
            frac = 1.0;
          } else if (k.endsWith('%')) {
            final pct = double.tryParse(k.substring(0, k.length - 1).trim());
            if (pct != null) frac = (pct / 100.0).clamp(0.0, 1.0);
          }
          if (frac != null) {
            byFrac[frac] = {...?byFrac[frac], ...decls};
          }
        }
      }
      if (byFrac.isNotEmpty) {
        final fracs = byFrac.keys.toList()..sort();
        keyframes[name] = [
          for (final f in fracs)
            _CssKeyframeStop(fraction: f, decls: byFrac[f]!),
        ];
      }
      continue;
    }

    if (header.startsWith('@')) continue;
    final decls = _parseInlineStyle(body);
    if (decls.isEmpty) continue;
    for (final sel in _splitTopLevelCommas(header)) {
      final clean = sel.trim();
      if (clean.isEmpty) continue;
      if (clean == ':root' || clean == 'svg' || clean == '*') {
        for (final e in decls.entries) {
          if (e.key.startsWith('--')) cssVars[e.key] = e.value;
        }
      }
      cssRules.add(
        _CssRule(
          selector: clean,
          specificity: _cssSpecificity(clean),
          order: cssRules.length,
          decls: decls,
        ),
      );
    }
  }
}

int _cssSpecificity(String selector) {
  var ids = 0;
  var classes = 0;
  var tags = 0;
  final clean = selector.replaceAll(RegExp(r'\([^)]*\)'), '');
  ids += '#'.allMatches(clean).length;
  classes += '.'.allMatches(clean).length;
  classes += '['.allMatches(clean).length;
  classes += ':'.allMatches(clean).length;
  for (final tok in clean.split(RegExp(r'[\s>+~]+'))) {
    final head = tok.split(RegExp(r'[#.\[:]')).first.trim();
    if (head.isNotEmpty && head != '*') tags++;
  }
  return ids * 10000 + classes * 100 + tags;
}

/// Tokenizes a CSS selector into `(compound, combinatorToRight)` pairs.
List<(String compound, String combinator)> _parseSelectorChain(String sel) {
  final parts = <(String, String)>[];
  final buf = StringBuffer();
  var paren = 0;
  var bracket = 0;
  var pendingComb = '';

  void flush(String comb) {
    final s = buf.toString().trim();
    if (s.isNotEmpty) {
      parts.add((s, pendingComb));
      buf.clear();
      pendingComb = comb;
    } else if (comb != ' ' || pendingComb.isEmpty) {
      pendingComb = comb;
    }
  }

  for (var i = 0; i < sel.length; i++) {
    final ch = sel[i];
    if (ch == '(') {
      paren++;
      buf.write(ch);
    } else if (ch == ')') {
      paren = math.max(0, paren - 1);
      buf.write(ch);
    } else if (ch == '[') {
      bracket++;
      buf.write(ch);
    } else if (ch == ']') {
      bracket = math.max(0, bracket - 1);
      buf.write(ch);
    } else if (paren == 0 &&
        bracket == 0 &&
        (ch == '>' || ch == '+' || ch == '~')) {
      flush(ch);
    } else if (paren == 0 && bracket == 0 && _isSpace(sel.codeUnitAt(i))) {
      if (buf.isNotEmpty) flush(' ');
    } else {
      buf.write(ch);
    }
  }
  if (buf.isNotEmpty) parts.add((buf.toString().trim(), pendingComb));
  return parts;
}

bool _cssSelectorMatches(_XmlNode node, String selector) {
  final chain = _parseSelectorChain(selector);
  if (chain.isEmpty) return false;
  if (!_matchesCompound(node, chain.last.$1)) return false;

  bool matchAt(_XmlNode cur, int idx) {
    if (idx == 0) return true;
    final comb = chain[idx].$2;
    final prevCompound = chain[idx - 1].$1;
    if (comb == '>') {
      final p = cur.parent;
      return p != null &&
          _matchesCompound(p, prevCompound) &&
          matchAt(p, idx - 1);
    }
    if (comb == '+') {
      final p = cur.parent;
      if (p == null) return false;
      final ci = p.children.indexOf(cur);
      if (ci <= 0) return false;
      final sib = p.children[ci - 1];
      return _matchesCompound(sib, prevCompound) && matchAt(sib, idx - 1);
    }
    if (comb == '~') {
      final p = cur.parent;
      if (p == null) return false;
      final ci = p.children.indexOf(cur);
      for (var k = ci - 1; k >= 0; k--) {
        final sib = p.children[k];
        if (_matchesCompound(sib, prevCompound) && matchAt(sib, idx - 1)) {
          return true;
        }
      }
      return false;
    }
    // Descendant combinator (' ')
    var p = cur.parent;
    while (p != null) {
      if (_matchesCompound(p, prevCompound) && matchAt(p, idx - 1)) return true;
      p = p.parent;
    }
    return false;
  }

  return matchAt(node, chain.length - 1);
}

bool _matchesCompound(_XmlNode node, String compound) {
  var i = 0;
  final n = compound.length;
  final classes = (node.attrs['class']?.trim() ?? '')
      .split(RegExp(r'\s+'))
      .where((c) => c.isNotEmpty)
      .toSet();
  final nodeId = node.attrs['id']?.trim() ?? '';

  while (i < n) {
    final ch = compound[i];
    if (ch == '*') {
      i++;
    } else if (ch == '#') {
      final start = ++i;
      while (i < n && !'#.:['.contains(compound[i])) {
        i++;
      }
      if (nodeId != compound.substring(start, i)) return false;
    } else if (ch == '.') {
      final start = ++i;
      while (i < n && !'#.:['.contains(compound[i])) {
        i++;
      }
      if (!classes.contains(compound.substring(start, i))) return false;
    } else if (ch == '[') {
      final close = compound.indexOf(']', i + 1);
      if (close < 0) return false;
      final inner = compound.substring(i + 1, close).trim();
      i = close + 1;
      final eq = inner.indexOf('=');
      if (eq < 0) {
        if (!node.attrs.containsKey(inner.toLowerCase())) return false;
      } else {
        final k = inner.substring(0, eq).trim().toLowerCase();
        var v = inner.substring(eq + 1).trim();
        if (v.length >= 2 &&
            ((v.startsWith('"') && v.endsWith('"')) ||
                (v.startsWith("'") && v.endsWith("'")))) {
          v = v.substring(1, v.length - 1);
        }
        if ((node.attrs[k] ?? '') != v) return false;
      }
    } else if (ch == ':') {
      i++;
      if (i < n && compound[i] == ':') return false; // pseudo-element
      final start = i;
      while (i < n && !'#.:[('.contains(compound[i])) {
        i++;
      }
      final pseudo = compound.substring(start, i).toLowerCase();
      var arg = '';
      if (i < n && compound[i] == '(') {
        final close = compound.indexOf(')', i + 1);
        if (close < 0) return false;
        arg = compound.substring(i + 1, close).trim().toLowerCase();
        i = close + 1;
      }
      if (!_matchesPseudo(node, pseudo, arg)) return false;
    } else {
      final start = i;
      while (i < n && !'#.:['.contains(compound[i])) {
        i++;
      }
      final tag = compound.substring(start, i).toLowerCase();
      if (tag.isNotEmpty && node.tag != tag) return false;
    }
  }
  return true;
}

bool _matchesPseudo(_XmlNode node, String pseudo, String arg) {
  if (pseudo == 'root') return node.parent == null;
  final p = node.parent;
  if (p == null) return false;
  switch (pseudo) {
    case 'first-child':
      return p.children.isNotEmpty && identical(p.children.first, node);
    case 'last-child':
      return p.children.isNotEmpty && identical(p.children.last, node);
    case 'only-child':
      return p.children.length == 1 && identical(p.children.first, node);
    case 'nth-child':
      final idx = p.children.indexOf(node) + 1;
      return idx > 0 && _matchesAnPlusB(idx, arg);
    case 'nth-last-child':
      final idx = p.children.indexOf(node);
      return idx >= 0 && _matchesAnPlusB(p.children.length - idx, arg);
    case 'first-of-type':
      final same = p.children.where((c) => c.tag == node.tag);
      return same.isNotEmpty && identical(same.first, node);
    case 'last-of-type':
      final same = p.children.where((c) => c.tag == node.tag);
      return same.isNotEmpty && identical(same.last, node);
    case 'nth-of-type':
      final same = p.children.where((c) => c.tag == node.tag).toList();
      final idx = same.indexOf(node) + 1;
      return idx > 0 && _matchesAnPlusB(idx, arg);
    case 'not':
      return arg.isNotEmpty && !_matchesCompound(node, arg);
    default:
      return false;
  }
}

bool _matchesAnPlusB(int idx, String expr) {
  final s = expr.replaceAll(RegExp(r'\s+'), '').toLowerCase();
  if (s == 'odd') return idx.isOdd;
  if (s == 'even') return idx.isEven;
  final single = int.tryParse(s);
  if (single != null) return idx == single;
  final m = RegExp(r'^([+-]?\d*)n([+-]\d+)?$').firstMatch(s);
  if (m == null) return false;
  final aStr = m.group(1) ?? '';
  final a = aStr.isEmpty || aStr == '+'
      ? 1
      : (aStr == '-' ? -1 : int.tryParse(aStr) ?? 0);
  final b = m.group(2) != null ? (int.tryParse(m.group(2)!) ?? 0) : 0;
  if (a == 0) return idx == b;
  final diff = idx - b;
  return diff % a == 0 && diff ~/ a >= 0;
}

String _resolveCssVars(String raw, Map<String, String> vars, {int depth = 0}) {
  if (depth > 4 || (!raw.contains('var(') && !raw.contains('calc('))) {
    return raw;
  }
  var out = raw;
  if (out.contains('var(')) {
    out = out.replaceAllMapped(
      RegExp(r'var\(\s*(--[a-zA-Z0-9_-]+)\s*(?:,\s*([^)]+))?\)'),
      (m) {
        final name = m.group(1)!;
        final hit = vars[name];
        if (hit != null && hit.isNotEmpty) {
          return _resolveCssVars(hit, vars, depth: depth + 1);
        }
        final fb = m.group(2)?.trim();
        return fb != null
            ? _resolveCssVars(fb, vars, depth: depth + 1)
            : m.group(0)!;
      },
    );
  }
  if (out.contains('calc(')) {
    out = out.replaceAllMapped(RegExp(r'calc\(([^()]+)\)'), (m) {
      final evaluated = _evalSimpleCalc(m.group(1)!);
      return evaluated ?? m.group(0)!;
    });
  }
  return out;
}

String? _evalSimpleCalc(String expr) {
  // Supports simple arithmetic with a shared unit (s, ms, px, deg, % or unitless).
  final unitMatch = RegExp(r'(ms|px|deg|rad|turn|s|%)').firstMatch(expr);
  final unit = unitMatch?.group(1) ?? '';
  final clean = expr
      .replaceAllMapped(RegExp(r'([-+]?(?:\d+\.?\d*|\.\d+))ms\b'), (m) {
        final v = double.tryParse(m.group(1)!) ?? 0.0;
        return unit == 's' ? '${v / 1000.0}' : '$v';
      })
      .replaceAll(RegExp(r'(ms|px|deg|rad|turn|s|%)'), '')
      .trim();
  final val = _evalArith(clean);
  if (val == null || val.isNaN || val.isInfinite) return null;
  return '${_r3(val)}$unit';
}

double? _evalArith(String expr) {
  final tokens = <String>[];
  final re = RegExp(r'(?:\d+\.?\d*|\.\d+)|[+\-*/]');
  for (final m in re.allMatches(expr)) {
    tokens.add(m.group(0)!);
  }
  if (tokens.isEmpty) return null;
  var pos = 0;

  double? parseFactor() {
    if (pos >= tokens.length) return null;
    if (tokens[pos] == '-') {
      pos++;
      final f = parseFactor();
      return f == null ? null : -f;
    }
    if (tokens[pos] == '+') {
      pos++;
      return parseFactor();
    }
    return double.tryParse(tokens[pos++]);
  }

  double? parseTerm() {
    final first = parseFactor();
    if (first == null) return null;
    var acc = first;
    while (pos < tokens.length && (tokens[pos] == '*' || tokens[pos] == '/')) {
      final op = tokens[pos++];
      final right = parseFactor();
      if (right == null) return null;
      acc = op == '*' ? acc * right : (right.abs() > 1e-9 ? acc / right : 0.0);
    }
    return acc;
  }

  final first = parseTerm();
  if (first == null) return null;
  var acc = first;
  while (pos < tokens.length && (tokens[pos] == '+' || tokens[pos] == '-')) {
    final op = tokens[pos++];
    final right = parseTerm();
    if (right == null) return null;
    acc = op == '+' ? acc + right : acc - right;
  }
  return acc;
}

Map<String, String> _mergedCssDecls(_XmlNode node, _SvgDefs defs) {
  final merged = <String, String>{};
  // 1. Presentation attributes (lowest precedence per SVG2 / CSS cascade).
  for (final e in node.attrs.entries) {
    if (e.key != 'style' && e.key != 'class') merged[e.key] = e.value;
  }
  // 2. Matching stylesheet rules sorted by (specificity, source order).
  final matched = <_CssRule>[
    for (final r in defs.cssRules)
      if (_cssSelectorMatches(node, r.selector)) r,
  ];
  matched.sort((a, b) {
    final s = a.specificity.compareTo(b.specificity);
    return s != 0 ? s : a.order.compareTo(b.order);
  });
  for (final r in matched) {
    merged.addAll(r.decls);
  }
  // 3. Inline style (highest precedence).
  merged.addAll(_parseInlineStyle(node.attrs['style']));

  // 4. Resolve CSS custom properties (`var(--...)` / `calc(...)`).
  final localVars = <String, String>{...defs.cssVars};
  var anc = node.parent;
  final ancChain = <_XmlNode>[];
  while (anc != null) {
    ancChain.add(anc);
    anc = anc.parent;
  }
  for (final a in ancChain.reversed) {
    final inline = _parseInlineStyle(a.attrs['style']);
    for (final e in inline.entries) {
      if (e.key.startsWith('--')) localVars[e.key] = e.value;
    }
  }
  for (final e in merged.entries) {
    if (e.key.startsWith('--')) localVars[e.key] = e.value;
  }
  if (localVars.isNotEmpty || merged.values.any((v) => v.contains('calc('))) {
    for (final k in merged.keys.toList()) {
      final v = merged[k]!;
      if (v.contains('var(') || v.contains('calc(')) {
        merged[k] = _resolveCssVars(v, localVars);
      }
    }
  }
  return merged;
}

// ── CSS + SMIL Animation Compilation -> Native Motolii Keyframes + _loop ─────

class _ParsedCssAnim {
  const _ParsedCssAnim({
    required this.name,
    required this.duration,
    required this.delay,
    required this.ease,
    required this.infinite,
    required this.iterations,
    required this.alternate,
    required this.reverse,
  });

  final String name;
  final double duration;
  final double delay;
  final String ease;
  final bool infinite;
  final int iterations;
  final bool alternate;
  final bool reverse;
}

class _ScalarStop {
  const _ScalarStop({required this.t, required this.value, required this.ease});

  final double t;
  final double value;
  final String ease;
}

double? _parseCssTime(String? raw) {
  if (raw == null) return null;
  final t = raw.trim().toLowerCase();
  if (t.isEmpty) return null;
  if (t.endsWith('ms')) {
    final v = double.tryParse(t.substring(0, t.length - 2).trim());
    return v == null ? null : v / 1000.0;
  }
  if (t.endsWith('s')) {
    return double.tryParse(t.substring(0, t.length - 1).trim());
  }
  return double.tryParse(t);
}

String _cssEaseToMotolii(String? raw) {
  final t = (raw ?? '').trim().toLowerCase();
  if (t.isEmpty || t == 'ease') return 'Bezier 0.25 0.1 0.25 1';
  if (t == 'linear') return 'Linear';
  if (t == 'ease-in') return 'Bezier 0.42 0 1 1';
  if (t == 'ease-out') return 'Bezier 0 0 0.58 1';
  if (t == 'ease-in-out') return 'Bezier 0.42 0 0.58 1';
  if (t == 'step-start') return 'Steps 1 start';
  if (t == 'step-end') return 'Steps 1 end';
  final st = RegExp(r'steps\(\s*(\d+)(?:\s*,\s*([a-z-]+))?\s*\)').firstMatch(t);
  if (st != null) {
    final n = (int.tryParse(st.group(1)!) ?? 1).clamp(1, 60);
    final pos = st.group(2) ?? 'end';
    return 'Steps $n $pos';
  }
  final cb = RegExp(r'cubic-bezier\(([^)]+)\)').firstMatch(t);
  if (cb != null) {
    final nums = _parseNumList(cb.group(1)!);
    if (nums.length >= 4) {
      return 'Bezier ${nums[0]} ${nums[1]} ${nums[2]} ${nums[3]}';
    }
  }
  return 'Bezier 0.25 0.1 0.25 1';
}

/// Expands any `Steps N start|end` segments into discrete `Hold` stops so
/// ticking clock hands and stepped CSS animations play faithfully in Motolii.
List<_ScalarStop> _expandStepStops(List<_ScalarStop> stops) {
  if (!stops.any((s) => s.ease.startsWith('Steps '))) return stops;
  final out = <_ScalarStop>[];
  for (var i = 0; i < stops.length; i++) {
    final a = stops[i];
    if (i + 1 >= stops.length || !a.ease.startsWith('Steps ')) {
      out.add(a);
      continue;
    }
    final b = stops[i + 1];
    final parts = a.ease.split(' ');
    final n = (parts.length > 1 ? int.tryParse(parts[1]) : null) ?? 1;
    final jumpStart = parts.length > 2 && parts[2].contains('start');
    final span = b.t - a.t;
    final dv = b.value - a.value;
    if (n <= 1 || span <= 1e-6) {
      out.add(
        _ScalarStop(t: a.t, value: jumpStart ? b.value : a.value, ease: 'Hold'),
      );
      continue;
    }
    for (var s = 0; s < n; s++) {
      final fracT = s / n;
      final fracV = jumpStart ? (s + 1) / n : s / n;
      out.add(
        _ScalarStop(
          t: a.t + span * fracT,
          value: a.value + dv * fracV,
          ease: 'Hold',
        ),
      );
    }
  }
  return out;
}

double _evalMotoliiEase(String ease, double u) {
  final c = u.clamp(0.0, 1.0);
  if (ease.isEmpty || ease == 'Linear') return c;
  if (ease == 'Hold') return c >= 1.0 ? 1.0 : 0.0;
  if (ease.startsWith('Bezier ')) {
    final nums = _parseNumList(ease.substring(7));
    if (nums.length >= 4) {
      return _evalCubicBezier(nums[0], nums[1], nums[2], nums[3], c);
    }
  }
  return c;
}

double _evalCubicBezier(double x1, double y1, double x2, double y2, double x) {
  if (x <= 0.0) return 0.0;
  if (x >= 1.0) return 1.0;
  double bx(double t) {
    final mt = 1.0 - t;
    return 3.0 * mt * mt * t * x1 + 3.0 * mt * t * t * x2 + t * t * t;
  }

  double by(double t) {
    final mt = 1.0 - t;
    return 3.0 * mt * mt * t * y1 + 3.0 * mt * t * t * y2 + t * t * t;
  }

  var lo = 0.0;
  var hi = 1.0;
  for (var i = 0; i < 16; i++) {
    final mid = 0.5 * (lo + hi);
    if (bx(mid) < x) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  return by(0.5 * (lo + hi));
}

List<_ParsedCssAnim> _extractCssAnimations(_XmlNode node, _SvgDefs defs) {
  final merged = _mergedCssDecls(node, defs);
  final out = <_ParsedCssAnim>[];

  final shorthand = merged['animation']?.trim() ?? '';
  if (shorthand.isNotEmpty && shorthand.toLowerCase() != 'none') {
    for (final part in _splitTopLevelCommas(shorthand)) {
      final parsed = _parseCssAnimationShorthand(part);
      if (parsed != null) out.add(parsed);
    }
  }
  if (out.isEmpty) {
    final nameList = merged['animation-name']?.trim() ?? '';
    if (nameList.isNotEmpty && nameList.toLowerCase() != 'none') {
      final names = _splitTopLevelCommas(nameList);
      final durs = _splitTopLevelCommas(merged['animation-duration'] ?? '1s');
      final delays = _splitTopLevelCommas(merged['animation-delay'] ?? '0s');
      final eases = _splitTopLevelCommas(
        merged['animation-timing-function'] ?? 'ease',
      );
      final dirs = _splitTopLevelCommas(
        merged['animation-direction'] ?? 'normal',
      );
      final iters = _splitTopLevelCommas(
        merged['animation-iteration-count'] ?? '1',
      );
      for (var i = 0; i < names.length; i++) {
        final name = names[i].trim();
        if (name.isEmpty || name.toLowerCase() == 'none') continue;
        final dur = _parseCssTime(durs[i % durs.length]) ?? 1.0;
        final delay = _parseCssTime(delays[i % delays.length]) ?? 0.0;
        final ease = _cssEaseToMotolii(eases[i % eases.length]);
        final dir = dirs[i % dirs.length].trim().toLowerCase();
        final iterRaw = iters[i % iters.length].trim().toLowerCase();
        final alternate = dir.contains('alternate');
        final reverse = dir == 'reverse' || dir == 'alternate-reverse';
        final infinite = iterRaw == 'infinite';
        final count = infinite ? 1 : (int.tryParse(iterRaw) ?? 1).clamp(1, 12);
        if (dur > 0) {
          out.add(
            _ParsedCssAnim(
              name: name,
              duration: dur,
              delay: delay,
              ease: ease,
              infinite: infinite,
              iterations: count,
              alternate: alternate,
              reverse: reverse,
            ),
          );
        }
      }
    }
  }
  // Apply separate longhand overrides (e.g. `animation: ...; animation-delay: -0.4s;`)
  final extraDelay = _parseCssTime(merged['animation-delay']);
  final extraDur = _parseCssTime(merged['animation-duration']);
  final extraIter = merged['animation-iteration-count']?.trim().toLowerCase();
  final extraDir = merged['animation-direction']?.trim().toLowerCase();
  final extraEase = merged['animation-timing-function']?.trim();
  if (shorthand.isNotEmpty &&
      out.isNotEmpty &&
      (extraDelay != null ||
          extraDur != null ||
          extraIter != null ||
          extraDir != null ||
          extraEase != null)) {
    return [
      for (final a in out)
        _ParsedCssAnim(
          name: a.name,
          duration: (extraDur != null && extraDur > 0) ? extraDur : a.duration,
          delay: extraDelay ?? a.delay,
          ease: extraEase != null ? _cssEaseToMotolii(extraEase) : a.ease,
          infinite: extraIter != null ? extraIter == 'infinite' : a.infinite,
          iterations: extraIter != null
              ? (extraIter == 'infinite'
                    ? 1
                    : (int.tryParse(extraIter) ?? a.iterations).clamp(1, 12))
              : a.iterations,
          alternate: extraDir != null
              ? extraDir.contains('alternate')
              : a.alternate,
          reverse: extraDir != null
              ? (extraDir == 'reverse' || extraDir == 'alternate-reverse')
              : a.reverse,
        ),
    ];
  }
  return out;
}

_ParsedCssAnim? _parseCssAnimationShorthand(String spec) {
  final tokens = _tokenizeCssValue(spec);
  if (tokens.isEmpty) return null;

  double? duration;
  var delay = 0.0;
  var ease = 'Bezier 0.25 0.1 0.25 1';
  var infinite = false;
  var iterations = 1;
  var alternate = false;
  var reverse = false;
  String? name;

  const keywords = {
    'none',
    'forwards',
    'backwards',
    'both',
    'running',
    'paused',
    'normal',
  };

  for (final rawTok in tokens) {
    final tok = rawTok.trim();
    final low = tok.toLowerCase();
    if (low.isEmpty || keywords.contains(low)) continue;
    if (low == 'linear' ||
        low == 'ease' ||
        low == 'ease-in' ||
        low == 'ease-out' ||
        low == 'ease-in-out' ||
        low == 'step-start' ||
        low == 'step-end' ||
        low.startsWith('cubic-bezier(') ||
        low.startsWith('steps(')) {
      ease = _cssEaseToMotolii(tok);
      continue;
    }
    if (low == 'infinite') {
      infinite = true;
      continue;
    }
    if (low == 'alternate' || low == 'alternate-reverse') {
      alternate = true;
      if (low == 'alternate-reverse') reverse = true;
      continue;
    }
    if (low == 'reverse') {
      reverse = true;
      continue;
    }
    if (RegExp(r'^[-+]?(?:\d+\.?\d*|\.\d+)m?s$').hasMatch(low)) {
      final sec = _parseCssTime(low);
      if (sec != null) {
        if (duration == null) {
          duration = sec;
        } else {
          delay = sec;
        }
        continue;
      }
    }
    final asInt = int.tryParse(low);
    if (asInt != null && asInt > 0) {
      iterations = asInt.clamp(1, 12);
      continue;
    }
    name ??= tok;
  }

  if (name == null || duration == null || duration <= 0) return null;
  return _ParsedCssAnim(
    name: name,
    duration: duration,
    delay: delay,
    ease: ease,
    infinite: infinite,
    iterations: iterations,
    alternate: alternate,
    reverse: reverse,
  );
}

List<String> _splitTopLevelCommas(String raw) {
  final out = <String>[];
  var depth = 0;
  var start = 0;
  for (var i = 0; i < raw.length; i++) {
    final ch = raw[i];
    if (ch == '(') {
      depth++;
    } else if (ch == ')') {
      depth = math.max(0, depth - 1);
    } else if (ch == ',' && depth == 0) {
      out.add(raw.substring(start, i).trim());
      start = i + 1;
    }
  }
  final tail = raw.substring(start).trim();
  if (tail.isNotEmpty) out.add(tail);
  return out;
}

List<String> _tokenizeCssValue(String raw) {
  final out = <String>[];
  var depth = 0;
  var start = -1;
  for (var i = 0; i < raw.length; i++) {
    final ch = raw[i];
    if (ch == '(') {
      if (start < 0) start = i;
      depth++;
    } else if (ch == ')') {
      depth = math.max(0, depth - 1);
    } else if (_isSpace(raw.codeUnitAt(i)) && depth == 0) {
      if (start >= 0) {
        out.add(raw.substring(start, i));
        start = -1;
      }
    } else if (start < 0) {
      start = i;
    }
  }
  if (start >= 0) out.add(raw.substring(start));
  return out;
}

bool _nodeHasAnimateMotion(_XmlNode node) =>
    node.children.any((c) => c.tag == 'animatemotion');

bool _nodeHasTransformAnimation(_XmlNode node, _SvgDefs defs) {
  for (final attr in const ['data-slide-x', 'data-slide-y']) {
    if ((node.attrs[attr]?.trim() ?? '').isNotEmpty) return true;
  }
  for (final c in node.children) {
    if (c.tag == 'animatetransform' || c.tag == 'animatemotion') return true;
  }
  for (final anim in _extractCssAnimations(node, defs)) {
    final stops = defs.keyframes[anim.name];
    if (stops == null) continue;
    if (stops.any((s) => s.decls.containsKey('transform'))) return true;
  }
  return false;
}

bool _hasExplicitTransformOrigin(_XmlNode node, _SvgDefs defs) {
  final merged = _mergedCssDecls(node, defs);
  return (merged['transform-origin']?.trim().isNotEmpty ?? false);
}

/// Evaluates a piecewise-eased periodic waveform at time `t` within `[stops.first.t, stops.last.t]`.
double _sampleScalarTrack(List<_ScalarStop> stops, double t) {
  if (stops.isEmpty) return 0.0;
  if (t <= stops.first.t) return stops.first.value;
  if (t >= stops.last.t) return stops.last.value;
  for (var i = 0; i + 1 < stops.length; i++) {
    final a = stops[i];
    final b = stops[i + 1];
    if (t >= a.t && t <= b.t) {
      final span = b.t - a.t;
      if (span <= 1e-9) return b.value;
      final u = (t - a.t) / span;
      return a.value + (b.value - a.value) * _evalMotoliiEase(a.ease, u);
    }
  }
  return stops.last.value;
}

/// Emits a normalized 1-cycle scalar track with optional infinite loop,
/// alternate pingpong, and negative-delay phase-shifting into `[0, period]`.
void _emitScalarTrack({
  required String prop,
  required List<_ScalarStop> oneCycle,
  required double duration,
  required double delay,
  required bool infinite,
  required int finiteIterations,
  required bool alternate,
  required bool reverse,
  required bool accumulateSum,
  required List<PanelKeySpec> outKeys,
  required Map<String, String> outLoops,
}) {
  if (oneCycle.length < 2 || duration <= 0) return;
  final expanded = _expandStepStops(oneCycle);

  List<_ScalarStop> orient(List<_ScalarStop> src, bool rev) {
    if (!rev) return src;
    final out = <_ScalarStop>[];
    for (var i = src.length - 1; i >= 0; i--) {
      final t = duration - src[i].t;
      final ease = i > 0 ? src[i - 1].ease : '';
      out.add(_ScalarStop(t: t, value: src[i].value, ease: ease));
    }
    return out;
  }

  if (infinite) {
    if (delay >= 0) {
      final ordered = orient(expanded, reverse);
      for (var i = 0; i < ordered.length; i++) {
        outKeys.add(
          PanelKeySpec(
            name: prop,
            at: _r3(delay + ordered[i].t),
            value: _r3(ordered[i].value),
            ease: i + 1 < ordered.length ? ordered[i].ease : '',
          ),
        );
      }
      outLoops['${prop}_loop'] = alternate
          ? 'pingpong'
          : (accumulateSum ? 'offset' : 'cycle');
      return;
    }

    // Negative delay on an infinite loop: phase-shift the full cycle into
    // [0, period] so t=0 starts mid-phase seamlessly with native `cycle` loop.
    final baseCycle = orient(expanded, reverse);
    final period = alternate ? duration * 2.0 : duration;
    final fullPeriod = <_ScalarStop>[...baseCycle];
    if (alternate) {
      final back = orient(expanded, !reverse);
      for (var i = 1; i < back.length; i++) {
        fullPeriod.add(
          _ScalarStop(
            t: duration + back[i].t,
            value: back[i].value,
            ease: back[i].ease,
          ),
        );
      }
    }
    final shift = ((-delay) % period + period) % period;
    final startVal = _sampleScalarTrack(fullPeriod, shift);
    // Find easing of segment containing `shift`.
    var startEase = 'Linear';
    for (var i = 0; i + 1 < fullPeriod.length; i++) {
      if (shift >= fullPeriod[i].t && shift < fullPeriod[i + 1].t) {
        startEase = fullPeriod[i].ease;
        break;
      }
    }
    final rotated = <_ScalarStop>[
      _ScalarStop(t: 0.0, value: startVal, ease: startEase),
    ];
    for (var i = 0; i < fullPeriod.length; i++) {
      final s = fullPeriod[i];
      if (s.t > shift + 1e-5 && s.t < period - 1e-5) {
        rotated.add(_ScalarStop(t: s.t - shift, value: s.value, ease: s.ease));
      }
    }
    // Wrap seam at period - shift (the original 0% point)
    if (shift > 1e-5 && shift < period - 1e-5) {
      rotated.add(
        _ScalarStop(
          t: period - shift,
          value: fullPeriod.first.value,
          ease: fullPeriod.first.ease,
        ),
      );
    }
    for (var i = 0; i < fullPeriod.length; i++) {
      final s = fullPeriod[i];
      if (s.t > 1e-5 && s.t < shift - 1e-5) {
        rotated.add(
          _ScalarStop(t: period - shift + s.t, value: s.value, ease: s.ease),
        );
      }
    }
    rotated.add(_ScalarStop(t: period, value: startVal, ease: ''));
    // Deduplicate near-coincident timestamps.
    final clean = <_ScalarStop>[];
    for (final s in rotated) {
      if (clean.isNotEmpty && (s.t - clean.last.t).abs() < 1e-4) {
        clean[clean.length - 1] = s;
      } else {
        clean.add(s);
      }
    }
    for (var i = 0; i < clean.length; i++) {
      outKeys.add(
        PanelKeySpec(
          name: prop,
          at: _r3(clean[i].t),
          value: _r3(clean[i].value),
          ease: i + 1 < clean.length ? clean[i].ease : '',
        ),
      );
    }
    outLoops['${prop}_loop'] = accumulateSum ? 'offset' : 'cycle';
    return;
  }

  // Finite iterations (with optional negative delay clipping at t = 0).
  final all = <_ScalarStop>[];
  final deltaPerCycle = accumulateSum
      ? (expanded.last.value - expanded.first.value)
      : 0.0;
  for (var cyc = 0; cyc < finiteIterations; cyc++) {
    final isRev = (reverse && cyc.isEven) || (alternate && cyc.isOdd);
    final ordered = orient(expanded, isRev);
    final offsetVal = cyc * deltaPerCycle;
    for (var i = 0; i < ordered.length; i++) {
      final t = delay + cyc * duration + ordered[i].t;
      final v = ordered[i].value + offsetVal;
      final ease = (i + 1 < ordered.length) ? ordered[i].ease : '';
      if (all.isNotEmpty && (t - all.last.t).abs() < 1e-4) {
        all[all.length - 1] = _ScalarStop(t: t, value: v, ease: ease);
      } else {
        all.add(_ScalarStop(t: t, value: v, ease: ease));
      }
    }
  }
  if (all.isEmpty || all.last.t < 0) return;

  // Clip negative timestamps cleanly at t = 0.0 via exact interpolation.
  final clipped = <_ScalarStop>[];
  if (all.first.t < 0) {
    final v0 = _sampleScalarTrack(all, 0.0);
    var e0 = 'Linear';
    for (var i = 0; i + 1 < all.length; i++) {
      if (all[i].t <= 0.0 && all[i + 1].t > 0.0) {
        e0 = all[i].ease;
        break;
      }
    }
    clipped.add(_ScalarStop(t: 0.0, value: v0, ease: e0));
    for (final s in all) {
      if (s.t > 1e-4) clipped.add(s);
    }
  } else {
    clipped.addAll(all);
  }
  for (var i = 0; i < clipped.length; i++) {
    outKeys.add(
      PanelKeySpec(
        name: prop,
        at: _r3(clipped[i].t),
        value: _r3(clipped[i].value),
        ease: i + 1 < clipped.length ? clipped[i].ease : '',
      ),
    );
  }
}

/// Parses a single CSS `transform` value into Motolii channel targets.
({double? x, double? y, double? rotate, double? scaleX, double? scaleY})
_parseCssTransformChannels(
  String rawTransform, {
  required double baseX,
  required double baseY,
  required double baseRotDeg,
  required double baseScaleX,
  required double baseScaleY,
  required double fitScale,
  required double matScale,
  _SvgBounds? bounds,
}) {
  double? x;
  double? y;
  double? rotate;
  double? scaleX;
  double? scaleY;
  final bw = bounds != null ? math.max(bounds.maxX - bounds.minX, 1.0) : 100.0;
  final bh = bounds != null ? math.max(bounds.maxY - bounds.minY, 1.0) : 100.0;

  double parseTx(String tok, double basis) {
    final t = tok.trim().toLowerCase();
    if (t.endsWith('%')) {
      final p = double.tryParse(t.substring(0, t.length - 1).trim()) ?? 0.0;
      return (p / 100.0) * basis * fitScale;
    }
    final v = _parseSvgLength(t, 16.0) ?? 0.0;
    return v * matScale * fitScale;
  }

  double parseAngleDeg(String tok) {
    final t = tok.trim().toLowerCase();
    if (t.endsWith('turn')) {
      return (double.tryParse(t.substring(0, t.length - 4).trim()) ?? 0.0) *
          360.0;
    }
    if (t.endsWith('rad')) {
      return (double.tryParse(t.substring(0, t.length - 3).trim()) ?? 0.0) *
          180.0 /
          math.pi;
    }
    if (t.endsWith('grad')) {
      return (double.tryParse(t.substring(0, t.length - 4).trim()) ?? 0.0) *
          0.9;
    }
    if (t.endsWith('deg')) {
      return double.tryParse(t.substring(0, t.length - 3).trim()) ?? 0.0;
    }
    return double.tryParse(t) ?? 0.0;
  }

  final re = RegExp(r'([a-zA-Z]+)\s*\(([^)]*)\)');
  for (final m in re.allMatches(rawTransform)) {
    final fn = m.group(1)!.toLowerCase();
    final argStr = m.group(2)!.trim();
    if (argStr.isEmpty) continue;
    final parts = argStr
        .split(RegExp(r'[\s,]+'))
        .where((s) => s.isNotEmpty)
        .toList();
    if (parts.isEmpty) continue;
    switch (fn) {
      case 'translate':
      case 'translate3d':
        final dx = parseTx(parts[0], bw);
        final dy = parts.length > 1 ? parseTx(parts[1], bh) : 0.0;
        x = (x ?? baseX) + dx;
        y = (y ?? baseY) - dy;
      case 'translatex':
        x = (x ?? baseX) + parseTx(parts[0], bw);
      case 'translatey':
        y = (y ?? baseY) - parseTx(parts[0], bh);
      case 'scale':
      case 'scale3d':
        final sx = double.tryParse(parts[0]) ?? 1.0;
        final sy = parts.length > 1 ? (double.tryParse(parts[1]) ?? sx) : sx;
        scaleX = (scaleX ?? baseScaleX) * sx;
        scaleY = (scaleY ?? baseScaleY) * sy;
      case 'scalex':
        final sx = double.tryParse(parts[0]) ?? 1.0;
        scaleX = (scaleX ?? baseScaleX) * sx;
      case 'scaley':
        final sy = double.tryParse(parts[0]) ?? 1.0;
        scaleY = (scaleY ?? baseScaleY) * sy;
      case 'rotate':
      case 'rotatez':
        final deg = parseAngleDeg(parts[0]);
        rotate = (rotate ?? baseRotDeg) - deg;
    }
  }
  return (x: x, y: y, rotate: rotate, scaleX: scaleX, scaleY: scaleY);
}

_CompiledAnim _compileNodeAnimations(
  _XmlNode node, {
  required _SvgDefs defs,
  required _SvgStyle style,
  required _Mat2D mat,
  required double baseOpacity,
  required double baseX,
  required double baseY,
  required double baseRotDeg,
  required double baseScaleX,
  required double baseScaleY,
  required double fitScale,
  required double matScale,
  required double strokeScale,
  _SvgBounds? bounds,
}) {
  final keys = _parseDataKeys(
    node,
    baseOpacity: baseOpacity,
    baseX: baseX,
    baseY: baseY,
    fitScale: fitScale,
  );
  final loops = <String, String>{};

  // 1. CSS @keyframes animations (with implicit 0%/100% stops, per-stop timing,
  //    negative-delay phase shifting, and native `*_loop` infinite repetition).
  for (final anim in _extractCssAnimations(node, defs)) {
    final stops = defs.keyframes[anim.name];
    if (stops == null || stops.isEmpty) continue;
    final dashLen = style.strokeDash > 0 ? style.strokeDash : 100.0;
    final baseStrokeW = (style.strokeWidth * matScale * strokeScale).clamp(
      0.25,
      120.0,
    );

    // Collect explicit channel values per stop index.
    final opPts = <(double frac, double val, String ease)>[];
    final trimPts = <(double frac, double val, String ease)>[];
    final swPts = <(double frac, double val, String ease)>[];
    final tfDecoded =
        <
          (
            double frac,
            String ease,
            ({
              double? x,
              double? y,
              double? rotate,
              double? scaleX,
              double? scaleY,
            })
            tf,
          )
        >[];

    var anyX = false;
    var anyY = false;
    var anyRot = false;
    var anySx = false;
    var anySy = false;

    for (final stop in stops) {
      final stopEase = stop.decls.containsKey('animation-timing-function')
          ? _cssEaseToMotolii(stop.decls['animation-timing-function'])
          : anim.ease;

      final opStr = stop.decls['opacity'];
      if (opStr != null) {
        final v = double.tryParse(opStr.trim());
        if (v != null) {
          opPts.add((
            stop.fraction,
            (v * baseOpacity).clamp(0.0, 1.0),
            stopEase,
          ));
        }
      }

      final dashOff = stop.decls['stroke-dashoffset'];
      if (dashOff != null) {
        final v = _parseSvgLength(dashOff, dashLen);
        if (v != null) {
          trimPts.add((
            stop.fraction,
            (v.abs() / math.max(dashLen, 1.0)).clamp(0.0, 1.0),
            stopEase,
          ));
        }
      }

      final swStr = stop.decls['stroke-width'];
      if (swStr != null) {
        final v = _parseSvgLength(swStr, style.fontSize);
        if (v != null) {
          swPts.add((
            stop.fraction,
            (v * matScale * strokeScale).clamp(0.25, 120.0),
            stopEase,
          ));
        }
      }

      final tf = stop.decls['transform'];
      if (tf != null && tf.trim().isNotEmpty) {
        final parsed = _parseCssTransformChannels(
          tf,
          baseX: baseX,
          baseY: baseY,
          baseRotDeg: baseRotDeg,
          baseScaleX: baseScaleX,
          baseScaleY: baseScaleY,
          fitScale: fitScale,
          matScale: matScale,
          bounds: bounds,
        );
        if (parsed.x != null) anyX = true;
        if (parsed.y != null) anyY = true;
        if (parsed.rotate != null) anyRot = true;
        if (parsed.scaleX != null) anySx = true;
        if (parsed.scaleY != null) anySy = true;
        tfDecoded.add((stop.fraction, stopEase, parsed));
      }
    }

    void emitWithBaseline(
      String prop,
      List<(double frac, double val, String ease)> pts,
      double baseline,
    ) {
      if (pts.isEmpty) return;
      final full = <_ScalarStop>[];
      if (pts.first.$1 > 1e-4) {
        full.add(_ScalarStop(t: 0.0, value: baseline, ease: anim.ease));
      }
      for (final p in pts) {
        full.add(_ScalarStop(t: p.$1 * anim.duration, value: p.$2, ease: p.$3));
      }
      if (pts.last.$1 < 1.0 - 1e-4) {
        full.add(_ScalarStop(t: anim.duration, value: baseline, ease: ''));
      }
      _emitScalarTrack(
        prop: prop,
        oneCycle: full,
        duration: anim.duration,
        delay: anim.delay,
        infinite: anim.infinite,
        finiteIterations: anim.iterations,
        alternate: anim.alternate,
        reverse: anim.reverse,
        accumulateSum: false,
        outKeys: keys,
        outLoops: loops,
      );
    }

    emitWithBaseline('opacity', opPts, baseOpacity);
    emitWithBaseline('trim', trimPts, 0.0);
    emitWithBaseline('stroke_width', swPts, baseStrokeW);
    if (anyX) {
      emitWithBaseline('x', [
        for (final s in tfDecoded) (s.$1, s.$3.x ?? baseX, s.$2),
      ], baseX);
    }
    if (anyY) {
      emitWithBaseline('y', [
        for (final s in tfDecoded) (s.$1, s.$3.y ?? baseY, s.$2),
      ], baseY);
    }
    if (anyRot) {
      emitWithBaseline('rotate', [
        for (final s in tfDecoded) (s.$1, s.$3.rotate ?? baseRotDeg, s.$2),
      ], baseRotDeg);
    }
    if (anySx) {
      emitWithBaseline('scale_x', [
        for (final s in tfDecoded) (s.$1, s.$3.scaleX ?? baseScaleX, s.$2),
      ], baseScaleX);
    }
    if (anySy) {
      emitWithBaseline('scale_y', [
        for (final s in tfDecoded) (s.$1, s.$3.scaleY ?? baseScaleY, s.$2),
      ], baseScaleY);
    }
  }

  // 2. SMIL <animate>, <animateTransform>, and <animateMotion> child elements.
  for (final c in node.children) {
    if (c.tag == 'animate') {
      _appendSmilAnimateKeys(
        c,
        owner: node,
        style: style,
        baseOpacity: baseOpacity,
        baseX: baseX,
        baseY: baseY,
        baseScaleX: baseScaleX,
        baseScaleY: baseScaleY,
        fitScale: fitScale,
        matScale: matScale,
        strokeScale: strokeScale,
        outKeys: keys,
        outLoops: loops,
      );
    } else if (c.tag == 'animatetransform') {
      _appendSmilTransformKeys(
        c,
        baseX: baseX,
        baseY: baseY,
        baseRotDeg: baseRotDeg,
        baseScaleX: baseScaleX,
        baseScaleY: baseScaleY,
        fitScale: fitScale,
        matScale: matScale,
        outKeys: keys,
        outLoops: loops,
      );
    } else if (c.tag == 'animatemotion') {
      _appendSmilMotionKeys(
        c,
        defs: defs,
        mat: mat,
        baseX: baseX,
        baseY: baseY,
        baseRotDeg: baseRotDeg,
        fitScale: fitScale,
        outKeys: keys,
        outLoops: loops,
      );
    }
  }

  return (keys: keys, loopProps: loops);
}

// ── SMIL Parsing Helpers (calcMode, keySplines, keyTimes, repeatCount) ───────

({bool infinite, int count, bool accumulateSum}) _parseSmilRepeat(
  _XmlNode anim,
) {
  final rep = (anim.attrs['repeatcount'] ?? '').trim().toLowerCase();
  final infinite = rep == 'indefinite';
  var count = 1;
  if (!infinite && rep.isNotEmpty) {
    final parsed = double.tryParse(rep);
    if (parsed != null && parsed > 0) count = parsed.ceil().clamp(1, 12);
  }
  final acc = (anim.attrs['accumulate'] ?? '').trim().toLowerCase() == 'sum';
  return (infinite: infinite, count: count, accumulateSum: acc);
}

List<String> _smilSegmentEasings(_XmlNode anim, int sampleCount) {
  final segCount = math.max(0, sampleCount - 1);
  if (segCount == 0) return const [];
  final mode = (anim.attrs['calcmode'] ?? 'linear').trim().toLowerCase();
  if (mode == 'discrete') return List.filled(segCount, 'Hold');
  if (mode == 'spline') {
    final raw = (anim.attrs['keysplines'] ?? '').trim();
    final parts = raw
        .split(';')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    return [
      for (var i = 0; i < segCount; i++)
        i < parts.length ? _smilSplineToBezier(parts[i]) : 'Linear',
    ];
  }
  return List.filled(segCount, 'Linear');
}

String _smilSplineToBezier(String raw) {
  final nums = _parseNumList(raw);
  if (nums.length >= 4) {
    return 'Bezier ${nums[0]} ${nums[1]} ${nums[2]} ${nums[3]}';
  }
  return 'Linear';
}

List<(double localT, String rawVal)> _smilValueSamples(
  _XmlNode anim, {
  required double dur,
  String? fallbackFrom,
}) {
  final valuesAttr = anim.attrs['values']?.trim() ?? '';
  List<String> vals;
  if (valuesAttr.isNotEmpty) {
    vals = valuesAttr
        .split(';')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
  } else {
    final fromRaw = anim.attrs['from']?.trim() ?? '';
    final toRaw = anim.attrs['to']?.trim() ?? '';
    final byRaw = anim.attrs['by']?.trim() ?? '';
    if (fromRaw.isNotEmpty && toRaw.isNotEmpty) {
      vals = [fromRaw, toRaw];
    } else if (fromRaw.isNotEmpty && byRaw.isNotEmpty) {
      final fNums = _parseNumList(fromRaw);
      final bNums = _parseNumList(byRaw);
      if (fNums.isNotEmpty && bNums.isNotEmpty) {
        final summed = [
          for (var i = 0; i < math.max(fNums.length, bNums.length); i++)
            (i < fNums.length ? fNums[i] : 0.0) +
                (i < bNums.length ? bNums[i] : 0.0),
        ];
        vals = [fromRaw, summed.map(_r3).join(' ')];
      } else {
        vals = const [];
      }
    } else if (toRaw.isNotEmpty && fallbackFrom != null) {
      vals = [fallbackFrom, toRaw];
    } else {
      vals = const [];
    }
  }
  if (vals.length < 2) return const [];

  final keyTimesRaw = anim.attrs['keytimes']?.trim() ?? '';
  final times = keyTimesRaw.isNotEmpty
      ? keyTimesRaw
            .split(';')
            .map((s) => double.tryParse(s.trim()))
            .whereType<double>()
            .toList()
      : <double>[];

  final mode = (anim.attrs['calcmode'] ?? 'linear').trim().toLowerCase();
  if (mode == 'paced' && times.length != vals.length) {
    final pts = [for (final v in vals) _parseNumList(v)];
    if (pts.every((p) => p.isNotEmpty)) {
      final dists = <double>[0.0];
      var total = 0.0;
      for (var i = 1; i < pts.length; i++) {
        var sq = 0.0;
        final dim = math.min(pts[i].length, pts[i - 1].length);
        for (var d = 0; d < dim; d++) {
          final diff = pts[i][d] - pts[i - 1][d];
          sq += diff * diff;
        }
        total += math.sqrt(sq);
        dists.add(total);
      }
      if (total > 1e-6) {
        return [
          for (var i = 0; i < vals.length; i++)
            (dur * (dists[i] / total), vals[i]),
        ];
      }
    }
  }

  return [
    for (var i = 0; i < vals.length; i++)
      (
        dur *
            (times.length == vals.length
                ? times[i].clamp(0.0, 1.0)
                : i / (vals.length - 1)),
        vals[i],
      ),
  ];
}

void _appendSmilAnimateKeys(
  _XmlNode anim, {
  required _XmlNode owner,
  required _SvgStyle style,
  required double baseOpacity,
  required double baseX,
  required double baseY,
  required double baseScaleX,
  required double baseScaleY,
  required double fitScale,
  required double matScale,
  required double strokeScale,
  required List<PanelKeySpec> outKeys,
  required Map<String, String> outLoops,
}) {
  final attr = (anim.attrs['attributename'] ?? '').trim().toLowerCase();
  final dur = _parseCssTime(anim.attrs['dur']);
  if (dur == null || dur <= 0) return;
  final begin = _parseCssTime(anim.attrs['begin']) ?? 0.0;
  final rep = _parseSmilRepeat(anim);
  final fallbackFrom = owner.attrs[attr];
  final samples = _smilValueSamples(anim, dur: dur, fallbackFrom: fallbackFrom);
  if (samples.length < 2) return;
  final easings = _smilSegmentEasings(anim, samples.length);

  void emitTrack(String prop, List<double> values) {
    if (values.length != samples.length) return;
    final cycle = [
      for (var i = 0; i < samples.length; i++)
        _ScalarStop(
          t: samples[i].$1,
          value: values[i],
          ease: i < easings.length ? easings[i] : '',
        ),
    ];
    _emitScalarTrack(
      prop: prop,
      oneCycle: cycle,
      duration: dur,
      delay: begin,
      infinite: rep.infinite,
      finiteIterations: rep.count,
      alternate: false,
      reverse: false,
      accumulateSum: rep.accumulateSum,
      outKeys: outKeys,
      outLoops: outLoops,
    );
  }

  if (attr == 'opacity' || attr == 'fill-opacity' || attr == 'stroke-opacity') {
    final vals = [
      for (final s in samples)
        ((double.tryParse(s.$2.trim()) ?? 1.0) * baseOpacity).clamp(0.0, 1.0),
    ];
    emitTrack('opacity', vals);
  } else if (attr == 'stroke-dashoffset') {
    final nums = [
      for (final s in samples)
        _parseSvgLength(
              s.$2,
              style.strokeDash > 0 ? style.strokeDash : 100.0,
            ) ??
            0.0,
    ];
    final maxAbs = nums.map((v) => v.abs()).fold(style.strokeDash, math.max);
    final denom = maxAbs > 1e-4 ? maxAbs : 100.0;
    emitTrack('trim', [
      for (final v in nums) (v.abs() / denom).clamp(0.0, 1.0),
    ]);
  } else if (attr == 'stroke-width') {
    final vals = [
      for (final s in samples)
        ((_parseSvgLength(s.$2, style.fontSize) ?? style.strokeWidth) *
                matScale *
                strokeScale)
            .clamp(0.25, 120.0),
    ];
    emitTrack('stroke_width', vals);
  } else if (attr == 'x' || attr == 'cx') {
    final origin = _numAttr(owner, attr) ?? 0.0;
    final vals = [
      for (final s in samples)
        baseX +
            ((_parseSvgLength(s.$2, 16.0) ?? origin) - origin) *
                matScale *
                fitScale,
    ];
    emitTrack('x', vals);
  } else if (attr == 'y' || attr == 'cy') {
    final origin = _numAttr(owner, attr) ?? 0.0;
    final vals = [
      for (final s in samples)
        baseY -
            ((_parseSvgLength(s.$2, 16.0) ?? origin) - origin) *
                matScale *
                fitScale,
    ];
    emitTrack('y', vals);
  } else if (attr == 'r') {
    final baseR = _numAttr(owner, 'r') ?? 1.0;
    if (baseR > 1e-4) {
      final ratios = [
        for (final s in samples)
          math.max(0.0, (_parseSvgLength(s.$2, 16.0) ?? baseR) / baseR),
      ];
      emitTrack('scale_x', [for (final r in ratios) baseScaleX * r]);
      emitTrack('scale_y', [for (final r in ratios) baseScaleY * r]);
    }
  } else if (attr == 'rx' || attr == 'width') {
    final baseDim = _numAttr(owner, attr) ?? 1.0;
    if (baseDim > 1e-4) {
      emitTrack('scale_x', [
        for (final s in samples)
          baseScaleX *
              math.max(0.0, (_parseSvgLength(s.$2, 16.0) ?? baseDim) / baseDim),
      ]);
    }
  } else if (attr == 'ry' || attr == 'height') {
    final baseDim = _numAttr(owner, attr) ?? 1.0;
    if (baseDim > 1e-4) {
      emitTrack('scale_y', [
        for (final s in samples)
          baseScaleY *
              math.max(0.0, (_parseSvgLength(s.$2, 16.0) ?? baseDim) / baseDim),
      ]);
    }
  }
}

void _appendSmilTransformKeys(
  _XmlNode anim, {
  required double baseX,
  required double baseY,
  required double baseRotDeg,
  required double baseScaleX,
  required double baseScaleY,
  required double fitScale,
  required double matScale,
  required List<PanelKeySpec> outKeys,
  required Map<String, String> outLoops,
}) {
  final type = (anim.attrs['type'] ?? '').trim().toLowerCase();
  final dur = _parseCssTime(anim.attrs['dur']);
  if (dur == null || dur <= 0 || type.isEmpty) return;
  final begin = _parseCssTime(anim.attrs['begin']) ?? 0.0;
  final rep = _parseSmilRepeat(anim);
  final samples = _smilValueSamples(anim, dur: dur);
  if (samples.length < 2) return;
  final easings = _smilSegmentEasings(anim, samples.length);

  void emitTrack(String prop, List<double> vals) {
    final cycle = [
      for (var i = 0; i < samples.length; i++)
        _ScalarStop(
          t: samples[i].$1,
          value: vals[i],
          ease: i < easings.length ? easings[i] : '',
        ),
    ];
    _emitScalarTrack(
      prop: prop,
      oneCycle: cycle,
      duration: dur,
      delay: begin,
      infinite: rep.infinite,
      finiteIterations: rep.count,
      alternate: false,
      reverse: false,
      accumulateSum: rep.accumulateSum,
      outKeys: outKeys,
      outLoops: outLoops,
    );
  }

  final parsed = [for (final s in samples) _parseNumList(s.$2)];
  if (parsed.any((n) => n.isEmpty)) return;

  switch (type) {
    case 'translate':
      emitTrack('x', [
        for (final n in parsed) baseX + n[0] * matScale * fitScale,
      ]);
      emitTrack('y', [
        for (final n in parsed)
          baseY - (n.length > 1 ? n[1] : 0.0) * matScale * fitScale,
      ]);
    case 'scale':
      emitTrack('scale_x', [for (final n in parsed) baseScaleX * n[0]]);
      emitTrack('scale_y', [
        for (final n in parsed) baseScaleY * (n.length > 1 ? n[1] : n[0]),
      ]);
    case 'rotate':
      emitTrack('rotate', [for (final n in parsed) baseRotDeg - n[0]]);
  }
}

// ── SMIL <animateMotion> (path / <mpath> + rotate="auto"|"auto-reverse") ────

class _PolylinePt {
  const _PolylinePt(this.x, this.y, this.dist);

  final double x;
  final double y;
  final double dist;
}

class _FlattenPathProxy extends PathProxy {
  final List<_PolylinePt> points = [];
  double _cx = 0;
  double _cy = 0;
  double _sx = 0;
  double _sy = 0;
  double _total = 0;

  void _push(double x, double y, {bool move = false}) {
    if (points.isEmpty || move) {
      points.add(_PolylinePt(x, y, _total));
    } else {
      final dx = x - _cx;
      final dy = y - _cy;
      final seg = math.sqrt(dx * dx + dy * dy);
      if (seg > 1e-6) {
        _total += seg;
        points.add(_PolylinePt(x, y, _total));
      }
    }
    _cx = x;
    _cy = y;
  }

  @override
  void moveTo(double x, double y) {
    _sx = x;
    _sy = y;
    _push(x, y, move: true);
  }

  @override
  void lineTo(double x, double y) => _push(x, y);

  @override
  void cubicTo(
    double x1,
    double y1,
    double x2,
    double y2,
    double x3,
    double y3,
  ) {
    final x0 = _cx;
    final y0 = _cy;
    const steps = 16;
    for (var s = 1; s <= steps; s++) {
      final t = s / steps;
      final mt = 1.0 - t;
      final px =
          mt * mt * mt * x0 +
          3 * mt * mt * t * x1 +
          3 * mt * t * t * x2 +
          t * t * t * x3;
      final py =
          mt * mt * mt * y0 +
          3 * mt * mt * t * y1 +
          3 * mt * t * t * y2 +
          t * t * t * y3;
      _push(px, py);
    }
  }

  @override
  void close() => _push(_sx, _sy);
}

({double x, double y, double tx, double ty}) _samplePolylineAt(
  List<_PolylinePt> pts,
  double frac,
) {
  final total = pts.last.dist;
  final target = frac.clamp(0.0, 1.0) * total;
  for (var i = 0; i + 1 < pts.length; i++) {
    final a = pts[i];
    final b = pts[i + 1];
    if (target <= b.dist || i + 2 == pts.length) {
      final seg = b.dist - a.dist;
      final u = seg > 1e-7 ? ((target - a.dist) / seg).clamp(0.0, 1.0) : 0.0;
      final dx = b.x - a.x;
      final dy = b.y - a.y;
      final len = math.sqrt(dx * dx + dy * dy);
      return (
        x: a.x + dx * u,
        y: a.y + dy * u,
        tx: len > 1e-7 ? dx / len : 1.0,
        ty: len > 1e-7 ? dy / len : 0.0,
      );
    }
  }
  final last = pts.last;
  return (x: last.x, y: last.y, tx: 1.0, ty: 0.0);
}

void _appendSmilMotionKeys(
  _XmlNode anim, {
  required _SvgDefs defs,
  required _Mat2D mat,
  required double baseX,
  required double baseY,
  required double baseRotDeg,
  required double fitScale,
  required List<PanelKeySpec> outKeys,
  required Map<String, String> outLoops,
}) {
  final dur = _parseCssTime(anim.attrs['dur']);
  if (dur == null || dur <= 0) return;
  var pathD = anim.attrs['path']?.trim() ?? '';
  if (pathD.isEmpty) {
    for (final c in anim.children) {
      if (c.tag == 'mpath') {
        final ref = defs.nodesById[_refIdOf(c)];
        if (ref != null) {
          pathD = _rawGeometryPath(ref) ?? '';
          break;
        }
      }
    }
  }
  if (pathD.isEmpty) return;

  final flat = _FlattenPathProxy();
  try {
    writeSvgPathDataToPath(pathD, flat);
  } catch (_) {
    return;
  }
  if (flat.points.length < 2 || flat.points.last.dist <= 1e-5) return;

  final begin = _parseCssTime(anim.attrs['begin']) ?? 0.0;
  final rep = _parseSmilRepeat(anim);
  final rotAttr = (anim.attrs['rotate'] ?? '').trim().toLowerCase();
  final autoRot = rotAttr == 'auto' || rotAttr == 'auto-reverse';
  final autoReverse = rotAttr == 'auto-reverse';

  // Build keyPoints / keyTimes / keySplines timing curve (progress u -> pathFrac).
  final kpRaw = anim.attrs['keypoints']?.trim() ?? '';
  final keyPoints = kpRaw.isNotEmpty
      ? kpRaw
            .split(';')
            .map((s) => double.tryParse(s.trim()))
            .whereType<double>()
            .toList()
      : <double>[0.0, 1.0];
  if (keyPoints.length < 2) return;
  final ktRaw = anim.attrs['keytimes']?.trim() ?? '';
  final keyTimes = ktRaw.isNotEmpty
      ? ktRaw
            .split(';')
            .map((s) => double.tryParse(s.trim()))
            .whereType<double>()
            .toList()
      : [for (var i = 0; i < keyPoints.length; i++) i / (keyPoints.length - 1)];
  final easings = _smilSegmentEasings(anim, keyPoints.length);

  double pathFracAt(double u) {
    final c = u.clamp(0.0, 1.0);
    for (var i = 0; i + 1 < keyTimes.length && i + 1 < keyPoints.length; i++) {
      final t0 = keyTimes[i];
      final t1 = keyTimes[i + 1];
      if (c <= t1 || i + 2 == keyTimes.length) {
        final span = t1 - t0;
        final local = span > 1e-7 ? ((c - t0) / span).clamp(0.0, 1.0) : 1.0;
        final eased = i < easings.length
            ? _evalMotoliiEase(easings[i], local)
            : local;
        return keyPoints[i] + (keyPoints[i + 1] - keyPoints[i]) * eased;
      }
    }
    return keyPoints.last;
  }

  const samples = 32;
  final xStops = <_ScalarStop>[];
  final yStops = <_ScalarStop>[];
  final rStops = <_ScalarStop>[];
  double? prevDeg;

  for (var i = 0; i <= samples; i++) {
    final u = i / samples;
    final t = u * dur;
    final sample = _samplePolylineAt(flat.points, pathFracAt(u));
    // Transform local motion vector (px, py) by the parent matrix's linear part.
    final dx = (mat.a * sample.x + mat.c * sample.y) * fitScale;
    final dy = -(mat.b * sample.x + mat.d * sample.y) * fitScale;
    final ease = i < samples ? 'Linear' : '';
    xStops.add(_ScalarStop(t: t, value: baseX + dx, ease: ease));
    yStops.add(_ScalarStop(t: t, value: baseY + dy, ease: ease));
    if (autoRot) {
      final wtx = mat.a * sample.tx + mat.c * sample.ty;
      final wty = mat.b * sample.tx + mat.d * sample.ty;
      var deg =
          -math.atan2(wty, wtx) * 180.0 / math.pi + (autoReverse ? 180.0 : 0.0);
      if (prevDeg != null) {
        while (deg - prevDeg > 180.0) {
          deg -= 360.0;
        }
        while (deg - prevDeg < -180.0) {
          deg += 360.0;
        }
      }
      prevDeg = deg;
      rStops.add(_ScalarStop(t: t, value: baseRotDeg + deg, ease: ease));
    }
  }

  _emitScalarTrack(
    prop: 'x',
    oneCycle: xStops,
    duration: dur,
    delay: begin,
    infinite: rep.infinite,
    finiteIterations: rep.count,
    alternate: false,
    reverse: false,
    accumulateSum: rep.accumulateSum,
    outKeys: outKeys,
    outLoops: outLoops,
  );
  _emitScalarTrack(
    prop: 'y',
    oneCycle: yStops,
    duration: dur,
    delay: begin,
    infinite: rep.infinite,
    finiteIterations: rep.count,
    alternate: false,
    reverse: false,
    accumulateSum: rep.accumulateSum,
    outKeys: outKeys,
    outLoops: outLoops,
  );
  if (autoRot && rStops.length >= 2) {
    _emitScalarTrack(
      prop: 'rotate',
      oneCycle: rStops,
      duration: dur,
      delay: begin,
      infinite: rep.infinite,
      finiteIterations: rep.count,
      alternate: false,
      reverse: false,
      accumulateSum: false,
      outKeys: outKeys,
      outLoops: outLoops,
    );
  }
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
      String ch(double v) =>
          v.round().clamp(0, 255).toRadixString(16).padLeft(2, '0');
      return '${ch(nums[0])}${ch(nums[1])}${ch(nums[2])}';
    }
  }
  if (t.length == 6 && RegExp(r'^[0-9a-f]{6}$').hasMatch(t)) return t;
  return null;
}

// ── <clipPath> & <mask> -> Motolii Native `group_mask` / `clip_matte` ────────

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

  final attachInsideGroup =
      built.op == 'group' && !built.sayMap.containsKey('group_mask');
  final maskLayer = _compileClipOrMaskLayer(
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
