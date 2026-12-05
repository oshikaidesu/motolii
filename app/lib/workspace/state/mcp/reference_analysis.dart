// Deterministic reference-image analyzer: extracts exact HEX palette shares,
// ground/ink contrast, margin ratios, 3x3 focal zone, and visual density using
// QuantizerCelebi (same quantizer as photo_palette.dart) so agents translate
// human-chosen references with exact tokens instead of guessing from prose.
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_color_utilities/material_color_utilities.dart'
    show QuantizerCelebi;

import 'package:motolii/storage/agent/agent_files.dart' show readAgentBytes;

class ReferenceSwatch {
  const ReferenceSwatch({
    required this.argb,
    required this.share,
    required this.luma,
    required this.role,
  });

  final int argb;
  final double share;
  final double luma;
  final String role;

  /// Six-digit lowercase hex without `#` (ready for Motolii `fill`/`stroke`).
  String get rawHex => (argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0');

  /// CSS `#rrggbb` form.
  String get hex => '#$rawHex';

  Map<String, Object?> toJson() => {
    'hex': hex,
    'motoliiHex': rawHex,
    'sharePct': (share * 1000).round() / 10.0,
    'luma': (luma * 1000).round() / 1000.0,
    'role': role,
  };
}

class ReferenceAnalysis {
  const ReferenceAnalysis({
    required this.path,
    required this.width,
    required this.height,
    required this.theme,
    required this.groundHex,
    required this.inkHex,
    required this.contrastRatio,
    required this.palette,
    required this.marginsPct,
    required this.focusZone,
    required this.visualDensity,
    required this.edgeScore,
    this.sourceUrl,
  });

  final String path;
  final String? sourceUrl;
  final int width;
  final int height;
  final String theme;
  final String groundHex;
  final String inkHex;
  final double contrastRatio;
  final List<ReferenceSwatch> palette;
  final ({double top, double right, double bottom, double left}) marginsPct;
  final String focusZone;
  final String visualDensity;
  final double edgeScore;

  double get aspect => height > 0 ? width / height : 1.0;

  Map<String, Object?> toJson() => {
    'path': path,
    if (sourceUrl != null && sourceUrl!.isNotEmpty) 'sourceUrl': sourceUrl,
    'size': {'width': width, 'height': height, 'aspect': _r3(aspect)},
    'theme': theme,
    'ground': groundHex,
    'ink': inkHex,
    'contrastRatio': _r2(contrastRatio),
    'palette': [for (final s in palette) s.toJson()],
    'marginsPct': {
      'top': _r1(marginsPct.top),
      'right': _r1(marginsPct.right),
      'bottom': _r1(marginsPct.bottom),
      'left': _r1(marginsPct.left),
    },
    'focusZone': focusZone,
    'visualDensity': visualDensity,
    'edgeScore': _r3(edgeScore),
  };

  /// Compact 4-line deterministic design-token block injected alongside
  /// reference images so agents never guess HEX codes or composition margins.
  String toPromptSummary() {
    final name = path.split('/').last;
    final swatchList = [
      for (final s in palette)
        '${s.hex}(${(s.share * 100).round()}%,${s.role})',
    ].join(' ');
    return [
      'Reference "$name" (${width}x$height, $theme, $visualDensity, focus=$focusZone):',
      '- Local image file (read directly with your file tool if visual inspection is needed): $path',
      '- Exact palette (use directly in Motolii/SVG): $swatchList',
      '- Ground=#$groundHex, Ink=#$inkHex (contrast ${_r1(contrastRatio)}:1)',
      '- Margins (top/right/bottom/left): ${_r1(marginsPct.top)}% / ${_r1(marginsPct.right)}% / ${_r1(marginsPct.bottom)}% / ${_r1(marginsPct.left)}%',
    ].join('\n');
  }
}

const _maxAnalysisCacheEntries = 64;
final _analysisCache = <String, ReferenceAnalysis>{};

/// Returns a cached [ReferenceAnalysis] synchronously if already computed.
ReferenceAnalysis? cachedReferenceAnalysis(String path) => _analysisCache[path];

/// Analyzes [path] deterministically on CPU (palette, ground/ink contrast,
/// margins, focal zone, and density). Cached per path for instant reuse.
Future<ReferenceAnalysis?> analyzeReferenceImage(
  String path, {
  String? sourceUrl,
  bool force = false,
}) async {
  if (!force) {
    if (_analysisCache.remove(path) case final hit?) {
      _analysisCache[path] = hit;
      return hit;
    }
  }
  final raw = await readAgentBytes(path);
  if (raw == null || raw.isEmpty) return null;
  ui.ImmutableBuffer? buf;
  ui.ImageDescriptor? desc;
  ui.Codec? codec;
  ui.Image? img;
  try {
    // Read natural dimensions via ImageDescriptor header without decoding full pixels.
    buf = await ui.ImmutableBuffer.fromUint8List(raw);
    desc = await ui.ImageDescriptor.encoded(buf);
    final natW = desc.width;
    final natH = desc.height;
    if (natW <= 0 || natH <= 0) return null;
    const sampleW = 128;
    codec = await desc.instantiateCodec(
      targetWidth: natW > sampleW ? sampleW : natW,
    );
    final frame = await codec.getNextFrame();
    img = frame.image;
    final w = img.width;
    final h = img.height;
    final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (bd == null || w <= 0 || h <= 0) return null;

    final res = await analyzeReferenceRgba(
      bd.buffer.asUint8List(),
      sampleWidth: w,
      sampleHeight: h,
      naturalWidth: natW,
      naturalHeight: natH,
      path: path,
      sourceUrl: sourceUrl,
    );
    if (res != null) {
      _analysisCache.remove(path);
      if (_analysisCache.length >= _maxAnalysisCacheEntries) {
        _analysisCache.remove(_analysisCache.keys.first);
      }
      _analysisCache[path] = res;
    }
    return res;
  } catch (_) {
    return null;
  } finally {
    img?.dispose();
    codec?.dispose();
    desc?.dispose();
    buf?.dispose();
  }
}

/// Pure RGBA-buffer entry point (also directly unit-testable without codecs).
Future<ReferenceAnalysis?> analyzeReferenceRgba(
  Uint8List rgba, {
  required int sampleWidth,
  required int sampleHeight,
  required int naturalWidth,
  required int naturalHeight,
  required String path,
  String? sourceUrl,
}) async {
  final pxCount = sampleWidth * sampleHeight;
  if (pxCount <= 0 || rgba.length < pxCount * 4) return null;

  final pixels = <int>[];
  final borderPixels = <int>[];
  for (var y = 0; y < sampleHeight; y++) {
    for (var x = 0; x < sampleWidth; x++) {
      final o = (y * sampleWidth + x) * 4;
      final a = rgba[o + 3];
      if (a <= 180) continue;
      final argb = _packArgb(rgba[o], rgba[o + 1], rgba[o + 2]);
      pixels.add(argb);
      if (x <= 1 || x >= sampleWidth - 2 || y <= 1 || y >= sampleHeight - 2) {
        borderPixels.add(argb);
      }
    }
  }
  if (pixels.isEmpty) return null;

  final quant = await QuantizerCelebi().quantize(pixels, 6);
  final entries = quant.colorToCount.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  final total = entries.fold<int>(0, (s, e) => s + e.value);
  if (total <= 0) return null;

  // Identify ground color by closest palette entry to border median color.
  var groundArgb = entries.first.key;
  if (borderPixels.isNotEmpty) {
    final br = [for (final c in borderPixels) (c >> 16) & 0xFF]..sort();
    final bg = [for (final c in borderPixels) (c >> 8) & 0xFF]..sort();
    final bb = [for (final c in borderPixels) c & 0xFF]..sort();
    final mid = borderPixels.length >> 1;
    final bMedian = _packArgb(br[mid], bg[mid], bb[mid]);
    var bestDist = 1 << 30;
    for (final e in entries) {
      final d = _rgbDistSq(e.key, bMedian);
      if (d < bestDist) {
        bestDist = d;
        groundArgb = e.key;
      }
    }
  }

  final groundLuma = _relativeLuma(groundArgb);
  final theme = groundLuma >= 0.42 ? 'light' : 'dark';

  // Pick ink color as highest contrast entry against ground.
  var inkArgb = entries.first.key;
  var bestContrast = 0.0;
  for (final e in entries) {
    final cr = _contrastRatio(groundLuma, _relativeLuma(e.key));
    if (cr > bestContrast) {
      bestContrast = cr;
      inkArgb = e.key;
    }
  }
  if (bestContrast < 1.5) {
    inkArgb = theme == 'light'
        ? _packArgb(17, 17, 17)
        : _packArgb(245, 245, 245);
    bestContrast = _contrastRatio(groundLuma, _relativeLuma(inkArgb));
  }

  // Classify each swatch role deterministically.
  final swatches = <ReferenceSwatch>[];
  var assignedPrimary = false;
  for (final e in entries) {
    final c = e.key;
    final share = e.value / total;
    final luma = _relativeLuma(c);
    final sat = _saturation(c);
    String role;
    if (c == groundArgb) {
      role = 'ground';
    } else if (c == inkArgb && bestContrast >= 3.0) {
      role = 'ink';
    } else if (!assignedPrimary && share >= 0.08) {
      role = 'primary';
      assignedPrimary = true;
    } else if (sat >= 0.28) {
      role = 'accent';
    } else {
      role = 'neutral';
    }
    swatches.add(
      ReferenceSwatch(argb: c, share: share, luma: luma, role: role),
    );
  }

  // Estimate margins & focal center of non-ground pixels + gradient edge score.
  final gr = (groundArgb >> 16) & 0xFF;
  final gg = (groundArgb >> 8) & 0xFF;
  final gb = groundArgb & 0xFF;
  final rowInk = List<int>.filled(sampleHeight, 0);
  final colInk = List<int>.filled(sampleWidth, 0);
  var inkSumX = 0.0;
  var inkSumY = 0.0;
  var inkCount = 0;
  var edgeSum = 0.0;

  for (var y = 0; y < sampleHeight; y++) {
    for (var x = 0; x < sampleWidth; x++) {
      final o = (y * sampleWidth + x) * 4;
      final r = rgba[o];
      final g = rgba[o + 1];
      final b = rgba[o + 2];
      final diff = (r - gr).abs() + (g - gg).abs() + (b - gb).abs();
      if (diff > 42) {
        rowInk[y]++;
        colInk[x]++;
        inkSumX += x;
        inkSumY += y;
        inkCount++;
      }
      if (x + 1 < sampleWidth && y + 1 < sampleHeight) {
        final ox = o + 4;
        final oy = o + sampleWidth * 4;
        final dx =
            (r - rgba[ox]).abs() +
            (g - rgba[ox + 1]).abs() +
            (b - rgba[ox + 2]).abs();
        final dy =
            (r - rgba[oy]).abs() +
            (g - rgba[oy + 1]).abs() +
            (b - rgba[oy + 2]).abs();
        if (dx + dy > 90) edgeSum += 1.0;
      }
    }
  }

  final minRowInk = math.max(1, (sampleWidth * 0.03).round());
  final minColInk = math.max(1, (sampleHeight * 0.03).round());
  var topPx = 0;
  while (topPx < sampleHeight ~/ 2 && rowInk[topPx] < minRowInk) {
    topPx++;
  }
  var botPx = 0;
  while (botPx < sampleHeight ~/ 2 &&
      rowInk[sampleHeight - 1 - botPx] < minRowInk) {
    botPx++;
  }
  var leftPx = 0;
  while (leftPx < sampleWidth ~/ 2 && colInk[leftPx] < minColInk) {
    leftPx++;
  }
  var rightPx = 0;
  while (rightPx < sampleWidth ~/ 2 &&
      colInk[sampleWidth - 1 - rightPx] < minColInk) {
    rightPx++;
  }

  final marginsPct = (
    top: (topPx / sampleHeight * 100.0).clamp(0.0, 45.0),
    right: (rightPx / sampleWidth * 100.0).clamp(0.0, 45.0),
    bottom: (botPx / sampleHeight * 100.0).clamp(0.0, 45.0),
    left: (leftPx / sampleWidth * 100.0).clamp(0.0, 45.0),
  );

  final fx = inkCount > 0 ? (inkSumX / inkCount) / sampleWidth : 0.5;
  final fy = inkCount > 0 ? (inkSumY / inkCount) / sampleHeight : 0.5;
  final horiz = fx < 0.38 ? 'left' : (fx > 0.62 ? 'right' : 'center');
  final vert = fy < 0.38 ? 'top' : (fy > 0.62 ? 'bottom' : 'middle');
  final focusZone = (horiz == 'center' && vert == 'middle')
      ? 'center'
      : '$vert-$horiz';

  final edgeScore = edgeSum / math.max(1, pxCount);
  final inkRatio = inkCount / math.max(1, pxCount);
  final density = (edgeScore < 0.06 && inkRatio < 0.35)
      ? 'minimal'
      : (edgeScore > 0.18 || inkRatio > 0.72)
      ? 'dense'
      : 'editorial';

  return ReferenceAnalysis(
    path: path,
    sourceUrl: sourceUrl,
    width: naturalWidth,
    height: naturalHeight,
    theme: theme,
    groundHex: (groundArgb & 0xFFFFFF).toRadixString(16).padLeft(6, '0'),
    inkHex: (inkArgb & 0xFFFFFF).toRadixString(16).padLeft(6, '0'),
    contrastRatio: bestContrast,
    palette: swatches,
    marginsPct: marginsPct,
    focusZone: focusZone,
    visualDensity: density,
    edgeScore: edgeScore,
  );
}

int _packArgb(int r, int g, int b) => (255 << 24) | (r << 16) | (g << 8) | b;

int _rgbDistSq(int a, int b) {
  final dr = ((a >> 16) & 0xFF) - ((b >> 16) & 0xFF);
  final dg = ((a >> 8) & 0xFF) - ((b >> 8) & 0xFF);
  final db = (a & 0xFF) - (b & 0xFF);
  return dr * dr + dg * dg + db * db;
}

double _relativeLuma(int argb) {
  double lin(int c) {
    final s = c / 255.0;
    return s <= 0.03928
        ? s / 12.92
        : math.pow((s + 0.055) / 1.055, 2.4).toDouble();
  }

  return 0.2126 * lin((argb >> 16) & 0xFF) +
      0.7152 * lin((argb >> 8) & 0xFF) +
      0.0722 * lin(argb & 0xFF);
}

double _contrastRatio(double l1, double l2) {
  final hi = math.max(l1, l2);
  final lo = math.min(l1, l2);
  return (hi + 0.05) / (lo + 0.05);
}

double _saturation(int argb) {
  final r = ((argb >> 16) & 0xFF) / 255.0;
  final g = ((argb >> 8) & 0xFF) / 255.0;
  final b = (argb & 0xFF) / 255.0;
  final hi = math.max(r, math.max(g, b));
  final lo = math.min(r, math.min(g, b));
  return hi <= 1e-6 ? 0.0 : (hi - lo) / hi;
}

double _r1(double v) => (v * 10).round() / 10.0;
double _r2(double v) => (v * 100).round() / 100.0;
double _r3(double v) => (v * 1000).round() / 1000.0;
