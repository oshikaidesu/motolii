// CSS block parser, selector matching/specificity, custom properties (var), and calc() evaluator.
part of 'svg_compiler.dart';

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
    final bodyEnd = depth == 0 ? j - 1 : j;
    final body = bodyEnd > open + 1 ? css.substring(open + 1, bodyEnd) : '';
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
            if (pct != null && pct.isFinite) {
              frac = (pct / 100.0).clamp(0.0, 1.0);
            }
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
