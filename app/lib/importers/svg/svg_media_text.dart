// Compiles SVG <image>, <text>/<tspan>, image dimension probing, and data-* motion shortcuts.
part of 'svg_compiler.dart';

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

  String normalizeLexical(String raw) {
    final s = raw.replaceAll('\\', '/');
    var prefix = '';
    var rest = s;
    if (RegExp(r'^[A-Za-z]:/').hasMatch(s)) {
      prefix = s.substring(0, 3);
      rest = s.substring(3);
    } else if (s.startsWith('/')) {
      prefix = '/';
      rest = s.substring(1);
    }
    final segs = <String>[];
    for (final part in rest.split('/')) {
      if (part.isEmpty || part == '.') continue;
      if (part == '..') {
        if (segs.isNotEmpty) segs.removeLast();
      } else {
        segs.add(part);
      }
    }
    return '$prefix${segs.join('/')}';
  }

  bool isAbsolutePath(String p) =>
      p.startsWith('/') || RegExp(r'^[A-Za-z]:[/\\]').hasMatch(p);

  var filePath = rawHref;
  if (filePath.startsWith('file://')) {
    final uri = Uri.tryParse(filePath);
    if (uri == null || uri.scheme != 'file') {
      warnings.add('import_svg: skipped invalid file URI <image> "$rawHref"');
      return null;
    }
    try {
      filePath = uri.toFilePath().replaceAll('\\', '/');
    } catch (_) {
      warnings.add('import_svg: skipped invalid file URI <image> "$rawHref"');
      return null;
    }
  }
  if (baseDir != null && baseDir.isNotEmpty) {
    final normBase = normalizeLexical(baseDir);
    final basePrefix = normBase.endsWith('/') ? normBase : '$normBase/';
    if (isAbsolutePath(filePath)) {
      final normFile = normalizeLexical(filePath);
      final caseInsensitive = RegExp(r'^[A-Za-z]:/').hasMatch(normBase);
      final cmpFile = caseInsensitive ? normFile.toLowerCase() : normFile;
      final cmpBase = caseInsensitive ? normBase.toLowerCase() : normBase;
      final cmpPrefix = caseInsensitive ? basePrefix.toLowerCase() : basePrefix;
      if (cmpFile != cmpBase && !cmpFile.startsWith(cmpPrefix)) {
        warnings.add('import_svg: skipped <image> outside baseDir "$rawHref"');
        return null;
      }
      filePath = normFile;
    } else {
      final segs = <String>[];
      for (final part in filePath.replaceAll('\\', '/').split('/')) {
        if (part.isEmpty || part == '.') continue;
        if (part == '..') {
          if (segs.isEmpty) {
            warnings.add(
              'import_svg: skipped <image> escaping baseDir "$rawHref"',
            );
            return null;
          }
          segs.removeLast();
        } else {
          segs.add(part);
        }
      }
      filePath = '$basePrefix${segs.join('/')}';
    }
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
  final svgStart = headText.indexOf('<svg');
  if (svgStart >= 0) {
    final tagEnd = headText.indexOf('>', svgStart);
    if (tagEnd > svgStart) {
      var openTag = headText.substring(svgStart, tagEnd + 1);
      if (!openTag.endsWith('/>')) {
        openTag = '${openTag.substring(0, openTag.length - 1)}/>';
      }
      final parsed = _parseXmlRoot(openTag);
      if (parsed != null && parsed.tag == 'svg') {
        final vb = _parseViewBox(parsed);
        if (vb.w > 0 && vb.h > 0) return (width: vb.w, height: vb.h);
      }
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
