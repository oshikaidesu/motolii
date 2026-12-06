// Layer-2 rigid-invariant visual sensitivity metric for empirical parameter
// weighting. Decodes 8-bit RGB/RGBA PNGs in pure Dart (via package:archive
// ZLibDecoder, zero ffmpeg subprocesses) and measures non-rigid deformation,
// gradient-orientation change, luminance/chroma shift, and texture-frequency
// change while mathematically cancelling pure translation, uniform scale,
// cyclic UV scroll, flat collapse, and binary B&W mask previews.
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart' show ZLibDecoder;

/// Compact 64x64 RGBA buffer used for fast rigid-invariant visual comparisons.
class Rgba64 {
  Rgba64(this.rgba) : assert(rgba.length == size * size * 4);

  static const size = 64;
  static const pixels = size * size;
  final Uint8List rgba;
}

/// Decodes an 8-bit RGB (colorType 2) or RGBA (colorType 6) non-interlaced PNG
/// directly into a 64x64 [Rgba64] buffer. Returns null if unsupported/invalid.
Rgba64? decodePngToRgba64(List<int> bytes) {
  if (bytes.length < 33) return null;
  const sig = [137, 80, 78, 71, 13, 10, 26, 10];
  for (var i = 0; i < 8; i++) {
    if (bytes[i] != sig[i]) return null;
  }

  var width = 0;
  var height = 0;
  var bitDepth = 0;
  var colorType = 0;
  var interlace = 0;
  final idat = BytesBuilder(copy: false);

  var pos = 8;
  while (pos + 12 <= bytes.length) {
    final len = _u32(bytes, pos);
    final t0 = bytes[pos + 4];
    final t1 = bytes[pos + 5];
    final t2 = bytes[pos + 6];
    final t3 = bytes[pos + 7];
    final dataStart = pos + 8;
    final dataEnd = dataStart + len;
    if (dataEnd + 4 > bytes.length) break;

    if (t0 == 73 && t1 == 72 && t2 == 68 && t3 == 82 && len >= 13) {
      // IHDR
      width = _u32(bytes, dataStart);
      height = _u32(bytes, dataStart + 4);
      bitDepth = bytes[dataStart + 8];
      colorType = bytes[dataStart + 9];
      interlace = bytes[dataStart + 12];
    } else if (t0 == 73 && t1 == 68 && t2 == 65 && t3 == 84) {
      // IDAT
      idat.add(bytes.sublist(dataStart, dataEnd));
    } else if (t0 == 73 && t1 == 69 && t2 == 78 && t3 == 68) {
      // IEND
      break;
    }
    pos = dataEnd + 4;
  }

  if (width <= 0 ||
      height <= 0 ||
      bitDepth != 8 ||
      interlace != 0 ||
      (colorType != 2 && colorType != 6)) {
    return null;
  }
  final bpp = colorType == 6 ? 4 : 3;
  final stride = width * bpp;
  final List<int> raw;
  try {
    raw = ZLibDecoder().decodeBytes(idat.takeBytes());
  } catch (_) {
    return null;
  }
  if (raw.length < height * (stride + 1)) return null;

  // Unfilter PNG scanlines (filters 0..4) while keeping only 2 rows in memory
  // and sampling directly onto the 64x64 target rows.
  final out = Uint8List(Rgba64.pixels * 4);
  var prev = Uint8List(stride);
  var curr = Uint8List(stride);

  // Map each target row (0..63) to its nearest source scanline index.
  final targetYs = List<int>.generate(
    Rgba64.size,
    (ty) => ((ty + 0.5) * height / Rgba64.size).floor().clamp(0, height - 1),
  );
  final targetXs = List<int>.generate(
    Rgba64.size,
    (tx) => ((tx + 0.5) * width / Rgba64.size).floor().clamp(0, width - 1),
  );
  var nextTy = 0;

  for (var y = 0; y < height; y++) {
    final rowBase = y * (stride + 1);
    final filter = raw[rowBase];
    final src = rowBase + 1;
    switch (filter) {
      case 0:
        for (var i = 0; i < stride; i++) {
          curr[i] = raw[src + i];
        }
      case 1:
        for (var i = 0; i < stride; i++) {
          final a = i >= bpp ? curr[i - bpp] : 0;
          curr[i] = (raw[src + i] + a) & 0xff;
        }
      case 2:
        for (var i = 0; i < stride; i++) {
          curr[i] = (raw[src + i] + prev[i]) & 0xff;
        }
      case 3:
        for (var i = 0; i < stride; i++) {
          final a = i >= bpp ? curr[i - bpp] : 0;
          final b = prev[i];
          curr[i] = (raw[src + i] + ((a + b) >> 1)) & 0xff;
        }
      case 4:
        for (var i = 0; i < stride; i++) {
          final a = i >= bpp ? curr[i - bpp] : 0;
          final b = prev[i];
          final c = i >= bpp ? prev[i - bpp] : 0;
          curr[i] = (raw[src + i] + _paeth(a, b, c)) & 0xff;
        }
      default:
        return null;
    }

    while (nextTy < Rgba64.size && targetYs[nextTy] == y) {
      final dstRow = nextTy * Rgba64.size * 4;
      for (var tx = 0; tx < Rgba64.size; tx++) {
        final sx = targetXs[tx] * bpp;
        final di = dstRow + tx * 4;
        out[di] = curr[sx];
        out[di + 1] = curr[sx + 1];
        out[di + 2] = curr[sx + 2];
        out[di + 3] = bpp == 4 ? curr[sx + 3] : 255;
      }
      nextTy++;
    }

    final tmp = prev;
    prev = curr;
    curr = tmp;
  }

  return Rgba64(out);
}

int _u32(List<int> b, int o) =>
    ((b[o] & 0xff) << 24) |
    ((b[o + 1] & 0xff) << 16) |
    ((b[o + 2] & 0xff) << 8) |
    (b[o + 3] & 0xff);

int _paeth(int a, int b, int c) {
  final p = a + b - c;
  final pa = (p - a).abs();
  final pb = (p - b).abs();
  final pc = (p - c).abs();
  if (pa <= pb && pa <= pc) return a;
  return pb <= pc ? b : c;
}

/// Result of a single Layer-2 rigid-invariant visual probe: scalar PV
/// sensitivity, compact 16-D visual-change signature (for Design-Galleries MMR
/// dispersion), and component metrics (for automatic visual-behavior tagging).
class ProbeEffect {
  const ProbeEffect({
    required this.score,
    required this.signature,
    this.macroNonRigid = 0.0,
    this.nonRigid = 0.0,
    this.dOri = 0.0,
    this.dColor = 0.0,
    this.dHfSigned = 0.0,
  });

  final double score;
  final Float64List signature;
  final double macroNonRigid;
  final double nonRigid;
  final double dOri;
  final double dColor;

  /// Signed normalized high-frequency texture change (`> 0` adds grain/glitch/
  /// sharpening; `< 0` smooths/blurs).
  final double dHfSigned;
}

/// Computes the rigid-invariant PV visual sensitivity between [base] and
/// [probe]. Pure translation (`offset`, `position`), uniform scaling (`scale`),
/// cyclic UV scroll (`scroll`), solid collapse, and B&W mask toggles are
/// suppressed; structural warp, 3D rotation, texture/blur/glitch, and color
/// styling score strongly.
double pvSensitivity(
  Rgba64 base,
  Rgba64 probe, {
  bool isToggle = false,
  bool isBinaryChoice = false,
  bool isSeed = false,
  bool isPointAxis = false,
}) => measurePvSensitivity(
  base,
  probe,
  isToggle: isToggle,
  isBinaryChoice: isBinaryChoice,
  isSeed: isSeed,
  isPointAxis: isPointAxis,
).score;

/// Full Layer-2 measurement returning both scalar sensitivity and a 16-D
/// unit-normalized visual delta signature (8 orientation-bin shifts, 4 coarse
/// luma-quartile shifts, chroma delta, HF texture delta, R-B hue shift, and
/// foreground aspect-ratio shift).
ProbeEffect measurePvSensitivity(
  Rgba64 base,
  Rgba64 probe, {
  bool isToggle = false,
  bool isBinaryChoice = false,
  bool isSeed = false,
  bool isPointAxis = false,
}) {
  final bStats = _imageStats(base);
  final pStats = _imageStats(probe);
  final zeroSig = Float64List(16);

  // Fast exit if raw pixels are practically identical.
  var rawMse = 0.0;
  for (var i = 0; i < Rgba64.pixels; i++) {
    final o = i * 4;
    final dr = (base.rgba[o] - probe.rgba[o]) / 255.0;
    final dg = (base.rgba[o + 1] - probe.rgba[o + 1]) / 255.0;
    final db = (base.rgba[o + 2] - probe.rgba[o + 2]) / 255.0;
    final da = (base.rgba[o + 3] - probe.rgba[o + 3]) / 255.0;
    rawMse += (dr * dr + dg * dg + db * db + da * da) * 0.25;
  }
  rawMse /= Rgba64.pixels;
  if (rawMse < 1e-5) return ProbeEffect(score: 0.0, signature: zeroSig);

  // 1. Similarity-aligned residual (cancels pure translation & uniform scale).
  final mseSim = _similarityAlignedMse(base, probe, bStats, pStats);

  // 2. Sub-pixel 2D cyclic shift residual on box-averaged 32x32 grid (cancels UV scroll).
  final mseCyc = _cyclicAlignedMse(bStats.luma, pStats.luma);

  final nonRigid = math.sqrt(math.min(rawMse, math.min(mseSim, mseCyc)));

  // 2b. Coarse 16x16 macro-structure non-rigid diff (4x4 box-averaged).
  //     White pixel noise averages out by ~4x at 16x16, whereas real geometric
  //     warps (distortion, 3D rotation, pixel sort, block dissolve) stay strong.
  final macroNonRigid = _coarseMacroNonRigid(base, probe, bStats, pStats);

  // 3. Translation- and scale-invariant gradient orientation histogram diff.
  final dOri = _l1Dist(bStats.oriHist, pStats.oriHist);

  // 4. Translation-invariant luminance histogram + chroma shift diff.
  final dLumaHist = _l1Dist(bStats.lumaHist, pStats.lumaHist);
  final dChroma =
      (bStats.meanChroma - pStats.meanChroma).abs() * 2.0 +
      ((bStats.meanR - pStats.meanR).abs() +
              (bStats.meanG - pStats.meanG).abs() +
              (bStats.meanB - pStats.meanB).abs()) *
          0.35;
  final dColor = math.min(1.5, dLumaHist * 0.65 + dChroma * 0.5);

  // 5. High-frequency texture / edge energy change (blur, sharpen, crush, CRT).
  var dHf =
      (bStats.hfEnergy - pStats.hfEnergy).abs() /
      math.max(0.03, bStats.hfEnergy + pStats.hfEnergy);

  // Pure similarity-transform guard: when translation + uniform scale already
  // explains >72% of pixel MSE with stable orientation/color, suppress scaling
  // resampling artifacts in dHf (e.g. 3D Box `scale`).
  final pureSimilarity = mseSim < rawMse * 0.28 && dOri < 0.14 && dColor < 0.22;
  if (pureSimilarity) {
    dHf *= 0.20;
  }

  // White-noise guard: fine pixel-level static inflates fine nonRigid & dHf
  // while leaving the 16x16 macro structure nearly intact.
  final isFineGrainNoise =
      nonRigid > 0.08 &&
      macroNonRigid < nonRigid * 0.45 &&
      pStats.hfEnergy > bStats.hfEnergy * 1.35;
  final noiseGuard = isFineGrainNoise ? 0.58 : 1.0;

  // 6. Guard against solid-color collapse (black/white wipe) & B&W mask toggles.
  var alive = 1.0;
  if (bStats.lumaStd > 0.04 && pStats.lumaStd < 0.015) {
    alive *= 0.25;
  }
  if (bStats.meanChroma > 0.04 &&
      pStats.meanChroma < 0.008 &&
      (isToggle || pStats.extremeLumaShare > 0.72)) {
    alive *= 0.22;
  }

  final kindFactor = isToggle
      ? 0.40
      : isSeed
      ? 0.38
      : isBinaryChoice
      ? 0.55
      : isPointAxis
      ? 0.62
      : 1.0;
  final score =
      (1.35 * macroNonRigid +
          0.85 * nonRigid +
          1.25 * dOri +
          0.85 * dColor +
          0.75 * dHf) *
      noiseGuard *
      alive *
      kindFactor;

  // Compact 16-D unit-normalized visual delta signature for MMR dispersion.
  final sig = Float64List(16);
  for (var i = 0; i < 8; i++) {
    sig[i] = (pStats.oriHist[i] - bStats.oriHist[i]) * 2.5;
  }
  for (var q = 0; q < 4; q++) {
    var dq = 0.0;
    for (var j = 0; j < 4; j++) {
      dq += pStats.lumaHist[q * 4 + j] - bStats.lumaHist[q * 4 + j];
    }
    sig[8 + q] = dq * 2.0;
  }
  sig[12] = (pStats.meanChroma - bStats.meanChroma) * 3.0;
  final dHfSigned =
      (pStats.hfEnergy - bStats.hfEnergy) /
      math.max(0.03, bStats.hfEnergy + pStats.hfEnergy);
  sig[13] = dHfSigned;
  sig[14] = (pStats.meanR - bStats.meanR) - (pStats.meanB - bStats.meanB);
  sig[15] =
      math.log((pStats.sx / pStats.sy).clamp(0.2, 5.0)) -
      math.log((bStats.sx / bStats.sy).clamp(0.2, 5.0));

  var norm2 = 0.0;
  for (var i = 0; i < 16; i++) {
    norm2 += sig[i] * sig[i];
  }
  if (norm2 > 1e-10) {
    final inv = 1.0 / math.sqrt(norm2);
    for (var i = 0; i < 16; i++) {
      sig[i] *= inv;
    }
  }
  return ProbeEffect(
    score: score,
    signature: sig,
    macroNonRigid: macroNonRigid,
    nonRigid: nonRigid,
    dOri: dOri,
    dColor: dColor,
    dHfSigned: dHfSigned,
  );
}

/// Derives up to 2 concise visual-behavior tags (`blur`, `glitch`, `warp`,
/// `color`, `edge`, `motion`) purely from measured Layer-2 probe statistics
/// (zero word dictionary) so newly imported effects with opaque filenames are
/// immediately discoverable via shelf filter chips and search.
List<String> inferVisualTags(
  Iterable<ProbeEffect> topEffects, {
  String scene = '',
}) {
  final list = [
    for (final e in topEffects)
      if (e.score > 0.04) e,
  ];
  final scored = <(String tag, double strength)>[];
  if (scene == 'shape') scored.add(('edge', 0.90));
  if (scene == 'motion') scored.add(('motion', 0.90));

  if (list.isNotEmpty) {
    var maxMacro = 0.0;
    var maxNonRigid = 0.0;
    var maxOri = 0.0;
    var maxColor = 0.0;
    var minHf = 0.0;
    var maxHf = 0.0;
    for (final e in list) {
      if (e.macroNonRigid > maxMacro) maxMacro = e.macroNonRigid;
      if (e.nonRigid > maxNonRigid) maxNonRigid = e.nonRigid;
      if (e.dOri > maxOri) maxOri = e.dOri;
      if (e.dColor > maxColor) maxColor = e.dColor;
      if (e.dHfSigned < minHf) minHf = e.dHfSigned;
      if (e.dHfSigned > maxHf) maxHf = e.dHfSigned;
    }

    if (minHf < -0.25 && maxMacro < 0.20) {
      scored.add(('blur', -minHf * 1.4));
    }
    if (maxHf > 0.22 && maxNonRigid > 0.14) {
      scored.add(('glitch', maxHf + maxNonRigid));
    }
    if (maxOri > 0.24 && maxMacro > 0.10) {
      scored.add(('warp', maxOri + maxMacro * 1.5));
    }
    if (maxColor > 0.34 && maxMacro < 0.14) {
      scored.add(('color', maxColor * 1.2));
    }
  }

  scored.sort((a, b) => b.$2.compareTo(a.$2));
  final out = <String>[];
  for (final (tag, _) in scored) {
    if (!out.contains(tag)) out.add(tag);
    if (out.length >= 2) break;
  }
  return out;
}

class _ImgStats {
  _ImgStats({
    required this.luma,
    required this.cx,
    required this.cy,
    required this.sx,
    required this.sy,
    required this.lumaStd,
    required this.meanChroma,
    required this.meanR,
    required this.meanG,
    required this.meanB,
    required this.extremeLumaShare,
    required this.hfEnergy,
    required this.oriHist,
    required this.lumaHist,
  });

  final Float64List luma;
  final double cx, cy, sx, sy;
  final double lumaStd, meanChroma, meanR, meanG, meanB, extremeLumaShare;
  final double hfEnergy;
  final Float64List oriHist;
  final Float64List lumaHist;
}

_ImgStats _imageStats(Rgba64 img) {
  const n = Rgba64.size;
  final rgba = img.rgba;
  final luma = Float64List(Rgba64.pixels);
  final lumaHist = Float64List(16);

  // Detect whether image has transparent background (cutout/sprite) or is full-frame opaque.
  var opaqueCount = 0;
  for (var i = 0; i < Rgba64.pixels; i++) {
    if (rgba[i * 4 + 3] > 240) opaqueCount++;
  }
  final hasTransparency = opaqueCount < Rgba64.pixels * 0.92;

  var sumL = 0.0;
  var sumL2 = 0.0;
  var sumChroma = 0.0;
  var sumR = 0.0;
  var sumG = 0.0;
  var sumB = 0.0;
  var extremeCount = 0;

  for (var i = 0; i < Rgba64.pixels; i++) {
    final o = i * 4;
    final r = rgba[o] / 255.0;
    final g = rgba[o + 1] / 255.0;
    final b = rgba[o + 2] / 255.0;
    final a = rgba[o + 3] / 255.0;
    final y = (0.299 * r + 0.587 * g + 0.114 * b) * a;
    luma[i] = y;
    sumL += y;
    sumL2 += y * y;
    sumR += r * a;
    sumG += g * a;
    sumB += b * a;
    final mx = math.max(r, math.max(g, b));
    final mn = math.min(r, math.min(g, b));
    sumChroma += (mx - mn) * a;
    if (y < 0.08 || y > 0.92) extremeCount++;
    final bin = (y * 15.999).floor().clamp(0, 15);
    lumaHist[bin] += 1.0;
  }
  final meanL = sumL / Rgba64.pixels;
  final lumaStd = math.sqrt(
    math.max(0.0, sumL2 / Rgba64.pixels - meanL * meanL),
  );
  for (var b = 0; b < 16; b++) {
    lumaHist[b] /= Rgba64.pixels;
  }

  // Foreground moments (cx, cy, sx, sy):
  // 1) Transparent cutout -> alpha mask.
  // 2) Opaque frame with uniform border (e.g. 3D Box over black canvas) ->
  //    distance from border RGB so background contributes 0 weight.
  // 3) Full-frame opaque photo -> luma deviation from mean.
  var br = 0.0;
  var bg = 0.0;
  var bb = 0.0;
  var bCount = 0;
  for (var x = 0; x < n; x++) {
    for (final y in [0, n - 1]) {
      final o = (y * n + x) * 4;
      br += rgba[o] / 255.0;
      bg += rgba[o + 1] / 255.0;
      bb += rgba[o + 2] / 255.0;
      bCount++;
    }
  }
  for (var y = 1; y < n - 1; y++) {
    for (final x in [0, n - 1]) {
      final o = (y * n + x) * 4;
      br += rgba[o] / 255.0;
      bg += rgba[o + 1] / 255.0;
      bb += rgba[o + 2] / 255.0;
      bCount++;
    }
  }
  br /= bCount;
  bg /= bCount;
  bb /= bCount;
  var borderVar = 0.0;
  for (var x = 0; x < n; x++) {
    for (final y in [0, n - 1]) {
      final o = (y * n + x) * 4;
      final d =
          (rgba[o] / 255.0 - br).abs() +
          (rgba[o + 1] / 255.0 - bg).abs() +
          (rgba[o + 2] / 255.0 - bb).abs();
      borderVar += d;
    }
  }
  final uniformBorder = !hasTransparency && (borderVar / (2 * n)) < 0.14;

  var wSum = 0.0;
  var wx = 0.0;
  var wy = 0.0;
  final weights = Float64List(Rgba64.pixels);
  for (var y = 0; y < n; y++) {
    for (var x = 0; x < n; x++) {
      final i = y * n + x;
      final o = i * 4;
      final double w;
      if (hasTransparency) {
        w = rgba[o + 3] / 255.0;
      } else if (uniformBorder) {
        final d =
            ((rgba[o] / 255.0 - br).abs() +
                (rgba[o + 1] / 255.0 - bg).abs() +
                (rgba[o + 2] / 255.0 - bb).abs()) /
            3.0;
        w = d > 0.05 ? d : 0.0;
      } else {
        w = (luma[i] - meanL).abs();
      }
      weights[i] = w;
      wSum += w;
      wx += w * x;
      wy += w * y;
    }
  }
  final cx = wSum > 1e-4 ? wx / wSum : (n - 1) * 0.5;
  final cy = wSum > 1e-4 ? wy / wSum : (n - 1) * 0.5;
  var vx = 0.0;
  var vy = 0.0;
  if (wSum > 1e-4) {
    for (var y = 0; y < n; y++) {
      for (var x = 0; x < n; x++) {
        final w = weights[y * n + x];
        vx += w * (x - cx) * (x - cx);
        vy += w * (y - cy) * (y - cy);
      }
    }
    vx /= wSum;
    vy /= wSum;
  }
  final sx = math.max(3.0, math.sqrt(vx));
  final sy = math.max(3.0, math.sqrt(vy));

  // Gradient orientation histogram (8 bins over 0..pi) + Laplacian HF energy.
  final oriHist = Float64List(8);
  var oriTotal = 0.0;
  var hfSum = 0.0;
  for (var y = 1; y < n - 1; y++) {
    for (var x = 1; x < n - 1; x++) {
      final i = y * n + x;
      final gx = luma[i + 1] - luma[i - 1];
      final gy = luma[i + n] - luma[i - n];
      final mag = math.sqrt(gx * gx + gy * gy);
      if (mag > 0.015) {
        var ang = math.atan2(gy, gx);
        if (ang < 0) ang += math.pi;
        final bin = (ang / math.pi * 8.0).floor().clamp(0, 7);
        oriHist[bin] += mag;
        oriTotal += mag;
      }
      final lap =
          (4.0 * luma[i] -
                  luma[i - 1] -
                  luma[i + 1] -
                  luma[i - n] -
                  luma[i + n])
              .abs();
      hfSum += lap;
    }
  }
  if (oriTotal > 1e-5) {
    for (var b = 0; b < 8; b++) {
      oriHist[b] /= oriTotal;
    }
  }

  return _ImgStats(
    luma: luma,
    cx: cx,
    cy: cy,
    sx: sx,
    sy: sy,
    lumaStd: lumaStd,
    meanChroma: sumChroma / Rgba64.pixels,
    meanR: sumR / Rgba64.pixels,
    meanG: sumG / Rgba64.pixels,
    meanB: sumB / Rgba64.pixels,
    extremeLumaShare: extremeCount / Rgba64.pixels,
    hfEnergy: hfSum / ((n - 2) * (n - 2)),
    oriHist: oriHist,
    lumaHist: lumaHist,
  );
}

/// Aligns [probe] onto [base] using foreground centroid + uniform scale ratio
/// and measures residual RGBA MSE strictly over the valid overlap region.
double _similarityAlignedMse(
  Rgba64 base,
  Rgba64 probe,
  _ImgStats bs,
  _ImgStats ps,
) {
  const n = Rgba64.size;
  final scale = ((ps.sx / bs.sx + ps.sy / bs.sy) * 0.5).clamp(0.35, 3.0);
  var err = 0.0;
  var count = 0;
  for (var y = 0; y < n; y++) {
    final py = (y - bs.cy) * scale + ps.cy;
    if (py < 0 || py >= n - 1) continue;
    final y0 = py.floor();
    final fy = py - y0;
    for (var x = 0; x < n; x++) {
      final px = (x - bs.cx) * scale + ps.cx;
      if (px < 0 || px >= n - 1) continue;
      final x0 = px.floor();
      final fx = px - x0;

      final bo = (y * n + x) * 4;
      final p00 = (y0 * n + x0) * 4;
      final p10 = p00 + 4;
      final p01 = p00 + n * 4;
      final p11 = p01 + 4;

      var pixErr = 0.0;
      for (var c = 0; c < 4; c++) {
        final top = probe.rgba[p00 + c] * (1 - fx) + probe.rgba[p10 + c] * fx;
        final bot = probe.rgba[p01 + c] * (1 - fx) + probe.rgba[p11 + c] * fx;
        final pv = top * (1 - fy) + bot * fy;
        final d = (base.rgba[bo + c] - pv) / 255.0;
        pixErr += d * d;
      }
      err += pixErr * 0.25;
      count++;
    }
  }
  if (count < Rgba64.pixels ~/ 6) return 1.0;
  return err / count;
}

/// Finds the best 2D toroidal cyclic shift on a box-averaged 32x32 luma grid
/// with half-pixel bilinear refinement so fractional cyclic shifts (like
/// `fract(uv.y - scroll)`) cancel cleanly to ~0 without aliasing error.
double _cyclicAlignedMse(Float64List bLuma, Float64List pLuma) {
  const n = Rgba64.size;
  const s = 32;
  final b32 = Float64List(s * s);
  final p32 = Float64List(s * s);
  final bRow = Float64List(s);
  final pRow = Float64List(s);
  final bCol = Float64List(s);
  final pCol = Float64List(s);

  for (var y = 0; y < s; y++) {
    final y2 = y * 2;
    for (var x = 0; x < s; x++) {
      final x2 = x * 2;
      final i0 = y2 * n + x2;
      final bv =
          0.25 *
          (bLuma[i0] + bLuma[i0 + 1] + bLuma[i0 + n] + bLuma[i0 + n + 1]);
      final pv =
          0.25 *
          (pLuma[i0] + pLuma[i0 + 1] + pLuma[i0 + n] + pLuma[i0 + n + 1]);
      b32[y * s + x] = bv;
      p32[y * s + x] = pv;
      bRow[y] += bv;
      pRow[y] += pv;
      bCol[x] += bv;
      pCol[x] += pv;
    }
  }

  // Stage 1: best cyclic dy from row projections and best cyclic dx from col projections.
  var bestDy = 0;
  var bestRowErr = double.infinity;
  for (var dy = 0; dy < s; dy++) {
    var e = 0.0;
    for (var y = 0; y < s; y++) {
      final d = bRow[y] - pRow[(y + dy) & (s - 1)];
      e += d * d;
    }
    if (e < bestRowErr) {
      bestRowErr = e;
      bestDy = dy;
    }
  }
  var bestDx = 0;
  var bestColErr = double.infinity;
  for (var dx = 0; dx < s; dx++) {
    var e = 0.0;
    for (var x = 0; x < s; x++) {
      final d = bCol[x] - pCol[(x + dx) & (s - 1)];
      e += d * d;
    }
    if (e < bestColErr) {
      bestColErr = e;
      bestDx = dx;
    }
  }

  // Stage 2: half-pixel bilinear cyclic refinement around (bestDx, bestDy).
  var bestMse = double.infinity;
  for (var hdy = -3; hdy <= 3; hdy++) {
    final fy = bestDy + hdy * 0.5;
    final y0 = fy.floor();
    final ty = fy - y0;
    final y0m = y0 & (s - 1);
    final y1m = (y0 + 1) & (s - 1);
    for (var hdx = -3; hdx <= 3; hdx++) {
      final fx = bestDx + hdx * 0.5;
      final x0 = fx.floor();
      final tx = fx - x0;
      final x0m = x0 & (s - 1);
      final x1m = (x0 + 1) & (s - 1);
      var e = 0.0;
      for (var y = 0; y < s; y++) {
        final by = y * s;
        final py0 = ((y + y0m) & (s - 1)) * s;
        final py1 = ((y + y1m) & (s - 1)) * s;
        for (var x = 0; x < s; x++) {
          final px0 = (x + x0m) & (s - 1);
          final px1 = (x + x1m) & (s - 1);
          final top = p32[py0 + px0] * (1 - tx) + p32[py0 + px1] * tx;
          final bot = p32[py1 + px0] * (1 - tx) + p32[py1 + px1] * tx;
          final pv = top * (1 - ty) + bot * ty;
          final d = b32[by + x] - pv;
          e += d * d;
        }
      }
      final mse = e / (s * s);
      if (mse < bestMse) bestMse = mse;
    }
  }
  return bestMse;
}

double _l1Dist(Float64List a, Float64List b) {
  var s = 0.0;
  for (var i = 0; i < a.length; i++) {
    s += (a[i] - b[i]).abs();
  }
  return s;
}

/// Computes rigid- and cyclic-invariant RMSE on 4x4 box-averaged 16x16 coarse
/// RGB images. Independent pixel noise attenuates strongly under 4x4 averaging,
/// while macro geometric warps, 3D rotation, and block/band deformations stay large.
double _coarseMacroNonRigid(
  Rgba64 base,
  Rgba64 probe,
  _ImgStats bs,
  _ImgStats ps,
) {
  const n = Rgba64.size;
  const c = 16;
  const block = n ~/ c; // 4
  final b16 = Float64List(c * c * 3);
  final p16 = Float64List(c * c * 3);

  for (var cy = 0; cy < c; cy++) {
    for (var cx = 0; cx < c; cx++) {
      var br = 0.0, bg = 0.0, bb = 0.0;
      var pr = 0.0, pg = 0.0, pb = 0.0;
      for (var dy = 0; dy < block; dy++) {
        final y = cy * block + dy;
        for (var dx = 0; dx < block; dx++) {
          final o = (y * n + cx * block + dx) * 4;
          br += base.rgba[o];
          bg += base.rgba[o + 1];
          bb += base.rgba[o + 2];
          pr += probe.rgba[o];
          pg += probe.rgba[o + 1];
          pb += probe.rgba[o + 2];
        }
      }
      const inv = 1.0 / (block * block * 255.0);
      final idx = (cy * c + cx) * 3;
      b16[idx] = br * inv;
      b16[idx + 1] = bg * inv;
      b16[idx + 2] = bb * inv;
      p16[idx] = pr * inv;
      p16[idx + 1] = pg * inv;
      p16[idx + 2] = pb * inv;
    }
  }

  // Raw 16x16 MSE.
  var rawMse = 0.0;
  for (var i = 0; i < b16.length; i++) {
    final d = b16[i] - p16[i];
    rawMse += d * d;
  }
  rawMse /= b16.length;

  // Similarity-aligned 16x16 MSE (cancels translation & uniform scale).
  final scale = ((ps.sx / bs.sx + ps.sy / bs.sy) * 0.5).clamp(0.35, 3.0);
  final bcx = bs.cx / block;
  final bcy = bs.cy / block;
  final pcx = ps.cx / block;
  final pcy = ps.cy / block;
  var simErr = 0.0;
  var simCnt = 0;
  for (var y = 0; y < c; y++) {
    final py = (y - bcy) * scale + pcy;
    if (py < 0 || py >= c - 1) continue;
    final y0 = py.floor();
    final fy = py - y0;
    for (var x = 0; x < c; x++) {
      final px = (x - bcx) * scale + pcx;
      if (px < 0 || px >= c - 1) continue;
      final x0 = px.floor();
      final fx = px - x0;
      final bo = (y * c + x) * 3;
      final p00 = (y0 * c + x0) * 3;
      final p10 = p00 + 3;
      final p01 = p00 + c * 3;
      final p11 = p01 + 3;
      for (var ch = 0; ch < 3; ch++) {
        final top = p16[p00 + ch] * (1 - fx) + p16[p10 + ch] * fx;
        final bot = p16[p01 + ch] * (1 - fx) + p16[p11 + ch] * fx;
        final d = b16[bo + ch] - (top * (1 - fy) + bot * fy);
        simErr += d * d;
      }
      simCnt++;
    }
  }
  final simMse = simCnt >= (c * c) ~/ 5 ? simErr / (simCnt * 3) : rawMse;

  // Cyclic-aligned 16x16 MSE with sub-pixel bilinear refinement so fractional
  // shifts (not multiples of 4px on 64x64) cancel cleanly to ~0.
  var bestDx = 0;
  var bestDy = 0;
  var cycMse = rawMse;
  for (var dy = 0; dy < c; dy++) {
    for (var dx = 0; dx < c; dx++) {
      var e = 0.0;
      for (var y = 0; y < c; y++) {
        final by = y * c;
        final py = ((y + dy) & (c - 1)) * c;
        for (var x = 0; x < c; x++) {
          final bo = (by + x) * 3;
          final po = (py + ((x + dx) & (c - 1))) * 3;
          final dr = b16[bo] - p16[po];
          final dg = b16[bo + 1] - p16[po + 1];
          final db = b16[bo + 2] - p16[po + 2];
          e += dr * dr + dg * dg + db * db;
        }
      }
      final m = e / (c * c * 3);
      if (m < cycMse) {
        cycMse = m;
        bestDx = dx;
        bestDy = dy;
      }
    }
  }
  for (var qdy = -3; qdy <= 3; qdy++) {
    final fy = bestDy + qdy * 0.25;
    final y0 = fy.floor();
    final ty = fy - y0;
    final y0m = y0 & (c - 1);
    final y1m = (y0 + 1) & (c - 1);
    for (var qdx = -3; qdx <= 3; qdx++) {
      final fx = bestDx + qdx * 0.25;
      final x0 = fx.floor();
      final tx = fx - x0;
      final x0m = x0 & (c - 1);
      final x1m = (x0 + 1) & (c - 1);
      var e = 0.0;
      for (var y = 0; y < c; y++) {
        final by = y * c;
        final py0 = ((y + y0m) & (c - 1)) * c;
        final py1 = ((y + y1m) & (c - 1)) * c;
        for (var x = 0; x < c; x++) {
          final px0 = (x + x0m) & (c - 1);
          final px1 = (x + x1m) & (c - 1);
          final bo = (by + x) * 3;
          final p00 = (py0 + px0) * 3;
          final p10 = (py0 + px1) * 3;
          final p01 = (py1 + px0) * 3;
          final p11 = (py1 + px1) * 3;
          for (var ch = 0; ch < 3; ch++) {
            final top = p16[p00 + ch] * (1 - tx) + p16[p10 + ch] * tx;
            final bot = p16[p01 + ch] * (1 - tx) + p16[p11 + ch] * tx;
            final d = b16[bo + ch] - (top * (1 - ty) + bot * ty);
            e += d * d;
          }
        }
      }
      final m = e / (c * c * 3);
      if (m < cycMse) cycMse = m;
    }
  }

  return math.sqrt(math.min(rawMse, math.min(simMse, cycMse)));
}

double _cosineSim(Float64List a, Float64List b) {
  var dot = 0.0;
  var na = 0.0;
  var nb = 0.0;
  final len = math.min(a.length, b.length);
  for (var i = 0; i < len; i++) {
    dot += a[i] * b[i];
    na += a[i] * a[i];
    nb += b[i] * b[i];
  }
  if (na < 1e-10 || nb < 1e-10) return 0.0;
  return dot / math.sqrt(na * nb);
}

/// Calibrates raw Layer-2 empirical sensitivities into the Inspector's 0..9.5
/// scale, softly blending with the Layer-1 static prior (`0.82 * empirical +
/// 0.18 * staticPrior`) and applying Design-Galleries MMR dispersion when
/// [signatures] are provided so redundant knobs do not crowd the top slots.
/// Keys in [rawScores] are raw parameter names (without `js_<stem>_`).
/// Color bases in [colorBases] are automatically mirrored to `_x/_y/_z/_r/_g/_b`.
Map<String, double> calibrateEmpiricalWeights(
  Map<String, double> rawScores, {
  Map<String, double> staticPrior = const {},
  Set<String> colorBases = const {},
  Set<String> toggleKeys = const {},
  Set<String> seedKeys = const {},
  Map<String, Float64List> signatures = const {},
}) {
  if (rawScores.isEmpty) return const {};
  var maxSens = 0.0;
  var maxContinuous = 0.0;
  var activeContinuous = 0;
  for (final MapEntry(:key, :value) in rawScores.entries) {
    if (value > maxSens) maxSens = value;
    if (!toggleKeys.contains(key) && !seedKeys.contains(key)) {
      if (value > maxContinuous) maxContinuous = value;
      if (value > 0.025) activeContinuous++;
    }
  }
  // Coverage gate: if fewer than 2 continuous parameters visibly responded on
  // the sample (e.g. a motion-trail or cutout-only script probed on a static
  // opaque photo), keep Layer-1 structural weights rather than misranking.
  if (maxSens < 0.015 || (rawScores.length >= 3 && activeContinuous < 2)) {
    return const {};
  }
  final normBase = activeContinuous >= 2 && maxContinuous > 0.015
      ? maxContinuous
      : maxSens;

  // Blend normalized empirical sensitivity with Layer-1 static prior.
  final pool = <(String, double)>[];
  for (final MapEntry(:key, :value) in rawScores.entries) {
    final empNorm = (value / normBase).clamp(0.0, 1.0);
    // Non-linear contrast curve so top showcase levers clearly separate from noise.
    final empScore = 9.5 * math.pow(empNorm, 0.78).toDouble();
    final prior = (staticPrior[key] ?? staticPrior['${key}_x'] ?? 3.0).clamp(
      0.0,
      9.5,
    );
    final combined = value < 0.005 ? 0.0 : (0.82 * empScore + 0.18 * prior);
    pool.add((key, combined));
  }

  // Design-Galleries MMR dispersion: greedily select top showcase knobs while
  // gently damping candidates whose 16-D visual-change signature closely mirrors
  // an already-selected knob (zero extra renders).
  final blended = <(String, double)>[];
  final selectedSigs = <Float64List>[];
  final remaining = [...pool];
  while (remaining.isNotEmpty) {
    var bestIdx = 0;
    var bestAdj = -1.0;
    for (var i = 0; i < remaining.length; i++) {
      final (k, baseScore) = remaining[i];
      var adj = baseScore;
      final sig = signatures[k];
      if (selectedSigs.isNotEmpty && baseScore > 0 && sig != null) {
        var maxSim = 0.0;
        for (final prev in selectedSigs) {
          final sim = _cosineSim(sig, prev);
          if (sim > maxSim) maxSim = sim;
        }
        // Only damp high redundancy (cos > 0.55) so orthogonal visual axes
        // keep full strength while sibling duplicates spread out.
        if (maxSim > 0.55) {
          final excess = (maxSim - 0.55) / 0.45;
          adj *= (1.0 - 0.28 * excess);
        }
      }
      if (adj > bestAdj) {
        bestAdj = adj;
        bestIdx = i;
      }
    }
    final picked = remaining.removeAt(bestIdx);
    blended.add((picked.$1, bestAdj));
    if (selectedSigs.length < 4 &&
        !toggleKeys.contains(picked.$1) &&
        bestAdj >= 5.0) {
      if (signatures[picked.$1] case final sig?) {
        selectedSigs.add(sig);
      }
    }
  }

  // Apply the same calm Nippon Colors density cap as Layer 1.
  final total = blended.length;
  final maxGold = total <= 3 ? 1 : 2;
  final maxPink = total <= 5 ? 2 : 3;
  final maxTeal = math.min(6, math.max(2, (total * 0.35).ceil()));
  var gold = 0;
  var pink = 0;
  var teal = 0;

  final out = <String, double>{};
  // Preserve unprobed static params capped below verified empirical heroes.
  for (final MapEntry(:key, :value) in staticPrior.entries) {
    out[key] = value <= 0 ? 0.0 : math.min(value, 5.4);
  }

  final topVal = blended.first.$2;
  for (final (key, score) in blended) {
    var w = score;
    if ((toggleKeys.contains(key) || seedKeys.contains(key)) &&
        activeContinuous >= 2) {
      w = math.min(w, 3.8);
    }
    if (w >= 8.0) {
      if (gold >= maxGold || topVal - w > 1.2) {
        w = math.min(w, 7.6);
      } else {
        gold++;
      }
    }
    if (w >= 6.0 && w < 8.0) {
      if (pink >= maxPink) {
        w = math.min(w, 5.6);
      } else {
        pink++;
      }
    }
    if (w >= 4.0 && w < 6.0) {
      if (teal >= maxTeal) {
        w = math.min(w, 3.5);
      } else {
        teal++;
      }
    }
    final rounded = (w.clamp(0.0, 9.5) * 10).round() / 10.0;
    out[key] = rounded;
    if (colorBases.contains(key)) {
      out['${key}_x'] = rounded;
      out['${key}_y'] = rounded;
      out['${key}_z'] = rounded;
      out['${key}_r'] = rounded;
      out['${key}_g'] = rounded;
      out['${key}_b'] = rounded;
    }
  }
  return out;
}
