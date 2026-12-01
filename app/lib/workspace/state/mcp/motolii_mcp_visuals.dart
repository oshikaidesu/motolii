// Diagnostic filmstrip, onion-skin, and vision downscale PNG synthesis for MCP tools.
part of 'motolii_mcp_bridge.dart';

/// Inspects an `apply_ops` batch and returns 4 diagnostic timestamps whenever
/// the batch creates or modifies animation (keys, `*_loop`, or animated SVG),
/// or `null` for purely static edits.
List<double>? inferAutoFilmstripTimes(
  List<PanelOp> ops, {
  double fallbackSpan = 2.0,
}) {
  var hasMotion = false;
  var hasLoop = false;
  var minAt = double.infinity;
  var maxAt = double.negativeInfinity;

  void scan(PanelOp o) {
    if (o.op == 'key') {
      hasMotion = true;
      final t = o.at ?? 0.0;
      if (t < minAt) minAt = t;
      if (t > maxAt) maxAt = t;
    }
    final maxStagger =
        (o.op == 'update' && o.layers.length > 1 && o.stagger > 0)
        ? o.stagger * (o.layers.length - 1)
        : 0.0;
    for (final k in o.keys) {
      hasMotion = true;
      if (k.at < minAt) minAt = k.at;
      if (k.at + maxStagger > maxAt) maxAt = k.at + maxStagger;
    }
    for (final e in o.sayMap.entries) {
      if (e.key.endsWith('_loop') &&
          e.value.trim().isNotEmpty &&
          e.value.trim().toLowerCase() != 'none') {
        hasMotion = true;
        hasLoop = true;
      }
    }
    if (o.op == 'say' &&
        o.name.endsWith('_loop') &&
        o.word.trim().isNotEmpty &&
        o.word.trim().toLowerCase() != 'none') {
      hasMotion = true;
      hasLoop = true;
    }
    if (o.op == 'import_svg' && o.svg.isNotEmpty) {
      final low = o.svg.toLowerCase();
      if (low.contains('@keyframes') ||
          low.contains('<animate') ||
          low.contains('data-trim') ||
          low.contains('data-fade') ||
          low.contains('data-slide-')) {
        hasMotion = true;
        if (low.contains('infinite') || low.contains('indefinite')) {
          hasLoop = true;
        }
      }
    }
    for (final c in o.children) {
      scan(c);
    }
  }

  for (final o in ops) {
    scan(o);
  }
  if (!hasMotion) return null;

  final t0 = minAt.isFinite ? math.max(0.0, minAt) : 0.0;
  final rawSpan = (minAt.isFinite && maxAt.isFinite && maxAt > minAt + 0.05)
      ? (maxAt - minAt)
      : fallbackSpan;
  final span = rawSpan.clamp(0.2, 12.0);
  double r3(double v) => (v * 1000).round() / 1000.0;

  // Use non-aliasing sample fractions so 2-, 3-, and 4-fold symmetric loops
  // (e.g. 120deg/180deg icons) never land on identical visual phases.
  final raw = <double>[
    r3(t0),
    r3(t0 + span * 0.18),
    r3(t0 + span * 0.52),
    r3(hasLoop ? t0 + span * 1.27 : t0 + span),
  ];
  final unique = <double>[];
  for (final t in raw) {
    if (unique.isEmpty || (t - unique.last).abs() > 0.01) unique.add(t);
  }
  return unique.length >= 2 ? unique : null;
}

/// Stitches 2–4 captured stage PNGs (plus an optional pre-labeled [extraTile],
/// such as an onion-skin trajectory overlay) into ONE labeled 1x2 or 2x2
/// contact-sheet PNG so agents inspect motion in a single image token.
Future<String?> composeFilmstripPng(
  List<({double at, String path})> frames,
  String outputPath, {
  ({String path, String label})? extraTile,
  int tileWidth = 480,
  int tileHeight = 270,
}) async {
  final maxBase = extraTile != null ? 3 : 4;
  if (frames.length + (extraTile != null ? 1 : 0) < 2) return null;
  final count = math.min(frames.length, maxBase);
  final decoded = <({String label, ui.Image image, bool alreadyBadged})>[];
  try {
    for (var i = 0; i < count; i++) {
      final bytes = await readAgentBytes(frames[i].path);
      if (bytes == null) continue;
      final codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: tileWidth,
      );
      final ui.FrameInfo frame;
      try {
        frame = await codec.getNextFrame();
      } finally {
        codec.dispose();
      }
      decoded.add((
        label: 't=${frames[i].at.toStringAsFixed(2)}s',
        image: frame.image,
        alreadyBadged: false,
      ));
    }
    if (extraTile != null) {
      final bytes = await readAgentBytes(extraTile.path);
      if (bytes != null) {
        final codec = await ui.instantiateImageCodec(
          bytes,
          targetWidth: tileWidth,
        );
        final ui.FrameInfo frame;
        try {
          frame = await codec.getNextFrame();
        } finally {
          codec.dispose();
        }
        decoded.add((
          label: extraTile.label,
          image: frame.image,
          alreadyBadged: true,
        ));
      }
    }
    if (decoded.length < 2) return null;

    final cols = 2;
    final rows = decoded.length <= 2 ? 1 : 2;
    const gutter = 4;
    final totalW = cols * tileWidth + (cols - 1) * gutter;
    final totalH = rows * tileHeight + (rows - 1) * gutter;

    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(
      recorder,
      Rect.fromLTWH(0, 0, totalW.toDouble(), totalH.toDouble()),
    );
    canvas.drawRect(
      Rect.fromLTWH(0, 0, totalW.toDouble(), totalH.toDouble()),
      Paint()..color = DarkGrey.g10,
    );

    final imgPaint = Paint()..filterQuality = ui.FilterQuality.medium;
    final badgeBg = Paint()..color = DarkGrey.g07.withValues(alpha: 0.82);
    final badgeBorder = Paint()
      ..color = DarkGrey.g100.withValues(alpha: 0.40)
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = 1.0;

    for (var i = 0; i < decoded.length; i++) {
      final col = i % cols;
      final row = i ~/ cols;
      final ox = col * (tileWidth + gutter).toDouble();
      final oy = row * (tileHeight + gutter).toDouble();
      final dst = Rect.fromLTWH(
        ox,
        oy,
        tileWidth.toDouble(),
        tileHeight.toDouble(),
      );
      final img = decoded[i].image;
      final src = Rect.fromLTWH(
        0,
        0,
        img.width.toDouble(),
        img.height.toDouble(),
      );
      canvas.drawImageRect(img, src, dst, imgPaint);

      if (!decoded[i].alreadyBadged) {
        final tp = TextPainter(
          text: TextSpan(
            text: decoded[i].label,
            style: const TextStyle(
              color: DarkGrey.g95,
              fontSize: 16,
              fontWeight: FontWeight.w600,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        final pill = RRect.fromRectAndRadius(
          Rect.fromLTWH(ox + 10, oy + 10, tp.width + 16, tp.height + 8),
          const Radius.circular(6),
        );
        canvas.drawRRect(pill, badgeBg);
        canvas.drawRRect(pill, badgeBorder);
        tp.paint(canvas, Offset(ox + 18, oy + 14));
      }
    }

    final picture = recorder.endRecording();
    final ui.Image outImg;
    try {
      outImg = await picture.toImage(totalW, totalH);
    } finally {
      picture.dispose();
    }
    final ByteData? byteData;
    try {
      byteData = await outImg.toByteData(format: ui.ImageByteFormat.png);
    } finally {
      outImg.dispose();
    }
    if (byteData == null) return null;

    await writeAgentBytes(outputPath, byteData.buffer.asUint8List());
    return outputPath;
  } catch (_) {
    return null;
  } finally {
    for (final d in decoded) {
      d.image.dispose();
    }
  }
}

/// Downscales a full-res stage PNG to [maxWidth] before base64 encoding so
/// LLM Vision turns stay fast and token-lean while keeping details crisp.
Future<({String data, String mimeType})?> downscalePngForVision(
  String path, {
  int maxWidth = 640,
}) async {
  final raw = await readAgentBytes(path);
  if (raw == null) return null;
  ui.Codec? codec;
  ui.Image? img;
  try {
    codec = await ui.instantiateImageCodec(raw, targetWidth: maxWidth);
    final frame = await codec.getNextFrame();
    img = frame.image;
    final pngData = await img.toByteData(format: ui.ImageByteFormat.png);
    if (pngData == null) return readBase64Image(path);
    return (
      data: base64Encode(pngData.buffer.asUint8List()),
      mimeType: 'image/png',
    );
  } catch (_) {
    return readBase64Image(path);
  } finally {
    img?.dispose();
    codec?.dispose();
  }
}

/// Returns IDs of existing layers that receive `rotate`/`scale_x`/`scale_y`
/// animation WITHOUT `x`/`y` translation keys, so we can detect off-center
/// pivot orbit drift automatically.
Set<int> _inPlaceTransformLayers(List<PanelOp> ops) {
  final out = <int>{};
  for (final o in ops) {
    if (o.op == 'update' && o.keys.isNotEmpty) {
      final hasRotScale = o.keys.any(
        (k) => k.name == 'rotate' || k.name == 'scale_x' || k.name == 'scale_y',
      );
      final hasXY = o.keys.any((k) => k.name == 'x' || k.name == 'y');
      if (hasRotScale && !hasXY) {
        if (o.layer > 0) out.add(o.layer);
        for (final id in o.layers) {
          if (id > 0) out.add(id);
        }
      }
    }
  }
  return out;
}

/// Composites 2–8 equally-spaced frames into ONE background-clean onion-skin
/// trajectory PNG and returns its path.
Future<String?> composeOnionSkinPng(
  List<({double at, String path})> frames,
  String outputPath, {
  int width = 480,
  int height = 270,
}) async {
  final res = await composeOnionSkinWithMetrics(
    frames,
    outputPath,
    width: width,
    height: height,
  );
  return res?.path;
}

/// Composites 2–8 equally-spaced frames into ONE background-clean onion-skin
/// trajectory PNG AND returns deterministic motion metrics (`movingAreaPct`):
/// estimates static background via per-pixel median so static art stays 100%
/// crisp, renders past moving pixels as time-graded semi-opaque cyan-tinted
/// ghosts, and draws the latest frame at full opacity on top.
Future<({String path, double movingAreaPct})?> composeOnionSkinWithMetrics(
  List<({double at, String path})> frames,
  String outputPath, {
  int width = 480,
  int height = 270,
}) async {
  if (frames.length < 2) return null;
  final count = math.min(frames.length, 8);
  final rawList = <Uint8List>[];
  var imgW = 0;
  var imgH = 0;
  try {
    for (var i = 0; i < count; i++) {
      final bytes = await readAgentBytes(frames[i].path);
      if (bytes == null) continue;
      final codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: width,
        targetHeight: height,
      );
      ui.Image? img;
      try {
        final frame = await codec.getNextFrame();
        img = frame.image;
        final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
        if (imgW == 0) {
          imgW = img.width;
          imgH = img.height;
        }
        final sameSize = img.width == imgW && img.height == imgH;
        if (bd != null && sameSize) {
          rawList.add(bd.buffer.asUint8List());
        }
      } finally {
        img?.dispose();
        codec.dispose();
      }
    }
    final n = rawList.length;
    if (n < 2 || imgW <= 0 || imgH <= 0) return null;

    // Compute per-pixel median background + ghost compositing off the UI Isolate
    // using an inline insertion sort on small N (<=8) instead of 390k List.sort calls.
    final composite = await Isolate.run(() {
      final pxCount = imgW * imgH;
      final out = Uint8List(pxCount * 4);
      final bg = Uint8List(pxCount * 4);
      final chR = Uint8List(n);
      final chG = Uint8List(n);
      final chB = Uint8List(n);
      final mid = n >> 1;

      void sortSmall(Uint8List arr) {
        for (var i = 1; i < n; i++) {
          final v = arr[i];
          var j = i - 1;
          while (j >= 0 && arr[j] > v) {
            arr[j + 1] = arr[j];
            j--;
          }
          arr[j + 1] = v;
        }
      }

      // 1. Estimate clean static background per pixel via channel median.
      for (var p = 0; p < pxCount; p++) {
        final o = p * 4;
        for (var k = 0; k < n; k++) {
          final buf = rawList[k];
          chR[k] = buf[o];
          chG[k] = buf[o + 1];
          chB[k] = buf[o + 2];
        }
        sortSmall(chR);
        sortSmall(chG);
        sortSmall(chB);
        bg[o] = out[o] = chR[mid];
        bg[o + 1] = out[o + 1] = chG[mid];
        bg[o + 2] = out[o + 2] = chB[mid];
        bg[o + 3] = out[o + 3] = 255;
      }

      // 2. Layer past moving pixels (oldest -> newest) with rising opacity & cool past-tint.
      const diffThreshold = 26;
      final movedMask = Uint8List(pxCount);
      for (var k = 0; k < n - 1; k++) {
        final buf = rawList[k];
        final progress = (k + 1) / n;
        final alpha = 0.22 + 0.42 * progress;
        final invA = 1.0 - alpha;
        final coolTint = (1.0 - progress) * 0.28;
        for (var p = 0; p < pxCount; p++) {
          final o = p * 4;
          final r = buf[o];
          final g = buf[o + 1];
          final b = buf[o + 2];
          final diff =
              (r - bg[o]).abs() + (g - bg[o + 1]).abs() + (b - bg[o + 2]).abs();
          if (diff < diffThreshold) continue;
          movedMask[p] = 1;
          final tr = (r * (1.0 - coolTint) + 40.0 * coolTint);
          final tg = (g * (1.0 - coolTint) + 170.0 * coolTint);
          final tb = (b * (1.0 - coolTint) + 235.0 * coolTint);
          out[o] = (out[o] * invA + tr * alpha).round().clamp(0, 255);
          out[o + 1] = (out[o + 1] * invA + tg * alpha).round().clamp(0, 255);
          out[o + 2] = (out[o + 2] * invA + tb * alpha).round().clamp(0, 255);
        }
      }

      // 3. Stamp the final frame's moving pixels at full opacity on top.
      final last = rawList[n - 1];
      for (var p = 0; p < pxCount; p++) {
        final o = p * 4;
        final r = last[o];
        final g = last[o + 1];
        final b = last[o + 2];
        final diff =
            (r - bg[o]).abs() + (g - bg[o + 1]).abs() + (b - bg[o + 2]).abs();
        if (diff < diffThreshold) continue;
        movedMask[p] = 1;
        out[o] = r;
        out[o + 1] = g;
        out[o + 2] = b;
        out[o + 3] = 255;
      }
      var movedPixels = 0;
      for (var p = 0; p < pxCount; p++) {
        movedPixels += movedMask[p];
      }
      return (
        out: out,
        movingAreaPct: pxCount > 0 ? (movedPixels * 100.0) / pxCount : 0.0,
      );
    });
    final out = composite.out;
    final movingAreaPct = composite.movingAreaPct;

    // Encode RGBA buffer + crisp top-left ONION badge into PNG.
    final completer = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      out,
      imgW,
      imgH,
      ui.PixelFormat.rgba8888,
      completer.complete,
    );
    final rawImg = await completer.future;
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(
      recorder,
      Rect.fromLTWH(0, 0, imgW.toDouble(), imgH.toDouble()),
    );
    try {
      canvas.drawImage(rawImg, Offset.zero, Paint());
    } finally {
      rawImg.dispose();
    }

    final badgeBg = Paint()..color = DarkGrey.g07.withValues(alpha: 0.82);
    final badgeBorder = Paint()
      ..color = DarkGrey.g100.withValues(alpha: 0.40)
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = 1.0;
    final label =
        'ONION ${frames.first.at.toStringAsFixed(2)}–${frames[count - 1].at.toStringAsFixed(2)}s (${n}f)';
    final tp = TextPainter(
      text: TextSpan(
        text: label,
        style: const TextStyle(
          color: DarkGrey.g95,
          fontSize: 16,
          fontWeight: FontWeight.w600,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final pill = RRect.fromRectAndRadius(
      Rect.fromLTWH(10, 10, tp.width + 16, tp.height + 8),
      const Radius.circular(6),
    );
    canvas.drawRRect(pill, badgeBg);
    canvas.drawRRect(pill, badgeBorder);
    tp.paint(canvas, const Offset(18, 14));

    final picture = recorder.endRecording();
    final ui.Image finalImg;
    try {
      finalImg = await picture.toImage(imgW, imgH);
    } finally {
      picture.dispose();
    }
    final ByteData? pngData;
    try {
      pngData = await finalImg.toByteData(format: ui.ImageByteFormat.png);
    } finally {
      finalImg.dispose();
    }
    if (pngData == null) return null;

    await writeAgentBytes(outputPath, pngData.buffer.asUint8List());
    return (path: outputPath, movingAreaPct: movingAreaPct);
  } catch (_) {
    return null;
  }
}
