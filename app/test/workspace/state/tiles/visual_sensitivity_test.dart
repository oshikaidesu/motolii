// Verifies Layer-2 pure-Dart PNG decoding, rigid-invariant PV visual
// sensitivity (rejecting pure translation, uniform scale, cyclic UV scroll,
// solid collapse, and B&W mask toggles), calibration coverage gate, and
// EmpiricalWeightsStore mtime-keyed persistence.
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart' show ZLibEncoder;
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/storage/shelf/empirical_weights_store.dart';
import 'package:motolii/workspace/state/extensions/tiles/visual_sensitivity.dart';

/// Builds a rich 64x64 synthetic RGBA scene with a textured colored square
/// object centered at (cx, cy) with half-size [half] and rotation [angle].
Rgba64 _drawScene({
  double cx = 32,
  double cy = 32,
  double half = 14,
  double angle = 0,
  bool warp = false,
  bool solidBlack = false,
  bool bwMask = false,
  bool fullOpaque = false,
}) {
  const n = Rgba64.size;
  final out = Uint8List(n * n * 4);
  if (solidBlack) {
    for (var i = 0; i < n * n; i++) {
      out[i * 4 + 3] = 255;
    }
    return Rgba64(out);
  }
  final ca = math.cos(angle);
  final sa = math.sin(angle);
  for (var y = 0; y < n; y++) {
    for (var x = 0; x < n; x++) {
      final i = (y * n + x) * 4;
      final dx = x - cx;
      final dy = y - cy;
      var rx = dx * ca - dy * sa;
      var ry = dx * sa + dy * ca;
      if (warp) {
        rx += math.sin(y * 0.45) * 6.0;
        ry += math.cos(x * 0.45) * 6.0;
      }
      final inside = rx.abs() <= half && ry.abs() <= half;
      if (inside) {
        final u = (rx / half + 1) * 0.5;
        final v = (ry / half + 1) * 0.5;
        final stripe = ((u * 6).floor() + (v * 6).floor()).isEven ? 1.0 : 0.45;
        if (bwMask) {
          final g = stripe > 0.7 ? 245 : 15;
          out[i] = g;
          out[i + 1] = g;
          out[i + 2] = g;
          out[i + 3] = 255;
        } else {
          out[i] = (230 * u * stripe + 20).round().clamp(0, 255);
          out[i + 1] = (210 * v * stripe + 20).round().clamp(0, 255);
          out[i + 2] = (220 * (1 - u) * stripe + 20).round().clamp(0, 255);
          out[i + 3] = 255;
        }
      } else {
        out[i] = 12;
        out[i + 1] = 14;
        out[i + 2] = 18;
        out[i + 3] = fullOpaque ? 255 : 0;
      }
    }
  }
  return Rgba64(out);
}

/// Builds a full-frame textured image and optionally applies a toroidal cyclic shift.
Rgba64 _drawCyclicScene({
  int shiftX = 0,
  int shiftY = 0,
  bool addNoise = false,
}) {
  const n = Rgba64.size;
  final out = Uint8List(n * n * 4);
  for (var y = 0; y < n; y++) {
    for (var x = 0; x < n; x++) {
      final sx = (x + shiftX) & (n - 1);
      final sy = (y + shiftY) & (n - 1);
      var r = (128 + 90 * math.sin(sx * 0.25) + 30 * math.cos(sy * 0.15))
          .round();
      var g = (128 + 80 * math.cos(sy * 0.30)).round();
      var b = (128 + 85 * math.sin((sx + sy) * 0.2)).round();
      if (addNoise) {
        final h = ((x * 73856093) ^ (y * 19349663)) & 0xff;
        r = (r + (h - 128)).clamp(0, 255);
        g = (g + ((h * 3 & 0xff) - 128)).clamp(0, 255);
        b = (b + ((h * 7 & 0xff) - 128)).clamp(0, 255);
      }
      final o = (y * n + x) * 4;
      out[o] = r.clamp(0, 255);
      out[o + 1] = g.clamp(0, 255);
      out[o + 2] = b.clamp(0, 255);
      out[o + 3] = 255;
    }
  }
  return Rgba64(out);
}

/// Minimal PNG encoder for testing [decodePngToRgba64] across filter types.
Uint8List _encodeTestPng(int w, int h, Uint8List rgba, {int filterType = 0}) {
  final raw = BytesBuilder();
  final stride = w * 4;
  for (var y = 0; y < h; y++) {
    raw.addByte(filterType);
    for (var i = 0; i < stride; i++) {
      final cur = rgba[y * stride + i];
      final a = i >= 4 ? rgba[y * stride + i - 4] : 0;
      final b = y > 0 ? rgba[(y - 1) * stride + i] : 0;
      final enc = switch (filterType) {
        0 => cur,
        1 => (cur - a) & 0xff,
        2 => (cur - b) & 0xff,
        _ => cur,
      };
      raw.addByte(enc);
    }
  }
  final zdata = ZLibEncoder().encode(raw.takeBytes());
  final out = BytesBuilder()..add(const [137, 80, 78, 71, 13, 10, 26, 10]);

  void chunk(String type, List<int> data) {
    final len = ByteData(4)..setUint32(0, data.length);
    out.add(len.buffer.asUint8List());
    out.add(type.codeUnits);
    out.add(data);
    out.add(const [0, 0, 0, 0]); // CRC ignored by lightweight decoder
  }

  final ihdr = ByteData(13)
    ..setUint32(0, w)
    ..setUint32(4, h)
    ..setUint8(8, 8)
    ..setUint8(9, 6)
    ..setUint8(10, 0)
    ..setUint8(11, 0)
    ..setUint8(12, 0);
  chunk('IHDR', ihdr.buffer.asUint8List());
  chunk('IDAT', zdata);
  chunk('IEND', const []);
  return out.takeBytes();
}

void main() {
  group('decodePngToRgba64', () {
    test('decodes 8-bit RGBA PNGs with None, Sub, and Up scanline filters', () {
      final src = _drawScene(fullOpaque: true);
      for (final filter in const [0, 1, 2]) {
        final png = _encodeTestPng(64, 64, src.rgba, filterType: filter);
        final decoded = decodePngToRgba64(png);
        expect(decoded, isNotNull);
        expect(decoded!.rgba, equals(src.rgba));
      }
      expect(decodePngToRgba64(const [1, 2, 3, 4]), isNull);
    });
  });

  group('measurePvSensitivity (rigid-invariant)', () {
    test('returns 0 for identical images', () {
      final base = _drawScene();
      expect(measurePvSensitivity(base, base).score, 0.0);
    });

    test('suppresses pure translation & uniform scale below non-rigid warp/rotation', () {
      for (final opaque in const [false, true]) {
        final base = _drawScene(fullOpaque: opaque);
        final shifted = _drawScene(cx: 41, cy: 25, fullOpaque: opaque);
        final scaled = _drawScene(half: 20, fullOpaque: opaque);
        final rotated = _drawScene(angle: 0.72, fullOpaque: opaque);
        final warped = _drawScene(warp: true, fullOpaque: opaque);

        final sShift = measurePvSensitivity(base, shifted).score;
        final sScale = measurePvSensitivity(base, scaled).score;
        final sRot = measurePvSensitivity(base, rotated).score;
        final sWarp = measurePvSensitivity(base, warped).score;

        expect(sShift, lessThan(sRot));
        expect(sShift, lessThan(sWarp));
        expect(sScale, lessThan(sWarp));
      }
    });

    test('cancels toroidal cyclic UV scroll below noise/distortion', () {
      final base = _drawCyclicScene();
      final scrolled = _drawCyclicScene(shiftX: 11, shiftY: 19);
      final noisy = _drawCyclicScene(addNoise: true);

      expect(measurePvSensitivity(base, scrolled).score, lessThan(0.15));
      expect(
        measurePvSensitivity(base, scrolled).score,
        lessThan(measurePvSensitivity(base, noisy).score * 0.25),
      );
    });

    test('suppresses solid-black collapse and B&W mask toggle collapse', () {
      final base = _drawScene(fullOpaque: true);
      final black = _drawScene(solidBlack: true);
      final mask = _drawScene(bwMask: true, fullOpaque: true);
      final warped = _drawScene(warp: true, fullOpaque: true);

      expect(
        measurePvSensitivity(base, black).score,
        lessThan(measurePvSensitivity(base, warped).score),
      );
      expect(
        measurePvSensitivity(base, mask, isToggle: true).score,
        lessThan(measurePvSensitivity(base, warped).score),
      );
    });
  });

  group('calibrateEmpiricalWeights & EmpiricalWeightsStore', () {
    test('coverage gate rejects degenerate single-toggle probes', () {
      final degenerate = calibrateEmpiricalWeights(
        {'visualize_parts': 0.9, 'threshold': 0.0, 'quantize_x': 0.0},
        toggleKeys: {'visualize_parts'},
      );
      expect(degenerate, isEmpty);
    });

    test(
      'calibrates active continuous knobs, caps toggles, and mirrors colors',
      () {
        final cal = calibrateEmpiricalWeights(
          {
            'direction': 0.85,
            'amount': 0.70,
            'tint': 0.55,
            'mask_toggle': 0.90,
            'dead': 0.0,
          },
          staticPrior: {'direction': 6.0, 'amount': 8.0, 'tint': 4.0},
          colorBases: {'tint'},
          toggleKeys: {'mask_toggle'},
        );
        expect(cal['direction'], greaterThanOrEqualTo(8.0));
        expect(cal['amount'], greaterThanOrEqualTo(6.0));
        expect(cal['mask_toggle']!, lessThanOrEqualTo(3.8));
        expect(cal['dead'], 0.0);
        expect(cal['tint_x'], equals(cal['tint']));
        expect(cal['tint_y'], equals(cal['tint']));
        expect(cal['tint_z'], equals(cal['tint']));
      },
    );

    test('Design-Galleries MMR damps visually redundant sibling knobs and seedKeys caps random seeds', () {
      final sigAxisA = Float64List(16)..[0] = 1.0;
      final sigAxisADup = Float64List(16)
        ..[0] = 0.99
        ..[1] = 0.14;
      final sigAxisB = Float64List(16)..[9] = 1.0;

      final cal = calibrateEmpiricalWeights(
        {
          'stretch_x': 0.90,
          'stretch_y': 0.86,
          'block_size': 0.80,
          'binary_seed': 0.95,
        },
        staticPrior: {
          'stretch_x': 6.0,
          'stretch_y': 6.0,
          'block_size': 6.0,
          'binary_seed': 5.0,
        },
        seedKeys: {'binary_seed'},
        signatures: {
          'stretch_x': sigAxisA,
          'stretch_y': sigAxisADup,
          'block_size': sigAxisB,
        },
      );
      expect(cal['stretch_x'], greaterThanOrEqualTo(8.0));
      expect(cal['block_size']!, greaterThan(cal['stretch_y']!));
      expect(cal['binary_seed']!, lessThanOrEqualTo(3.8));
    });

    test('measurePvSensitivity emits unit-normalized 16-D signatures', () {
      final base = _drawScene(fullOpaque: true);
      final warped = _drawScene(warp: true, fullOpaque: true);
      final eff = measurePvSensitivity(base, warped);
      expect(eff.score, greaterThan(0.1));
      expect(eff.signature.length, 16);
      final norm = math.sqrt(
        eff.signature.fold<double>(0.0, (s, v) => s + v * v),
      );
      expect(norm, closeTo(1.0, 1e-6));
      expect(
        measurePvSensitivity(base, warped, isSeed: true).score,
        lessThan(eff.score * 0.5),
      );
      expect(
        measurePvSensitivity(base, warped, isPointAxis: true).score,
        lessThan(eff.score * 0.7),
      );
    });

    test(
      'persists weights and invalidates automatically when file mtime changes',
      () {
        final tmp = Directory.systemTemp.createTempSync('motolii_emp_store_');
        addTearDown(() {
          EmpiricalWeightsStore.cacheDirOverride = null;
          EmpiricalWeightsStore.invalidate();
          try {
            tmp.deleteSync(recursive: true);
          } catch (_) {}
        });
        EmpiricalWeightsStore.cacheDirOverride = tmp.path;
        EmpiricalWeightsStore.invalidate();

        final script = File('${tmp.path}/demo.anm2')
          ..writeAsStringSync('--track0:A,0,100,50');
        expect(EmpiricalWeightsStore.read(script.path), isNull);

        expect(
          EmpiricalWeightsStore.saveProfile(
            script.path,
            const EmpiricalEffectProfile(weights: {'track0': 8.7}),
          ),
          isTrue,
        );
        // Clear memory cache to verify real disk read.
        EmpiricalWeightsStore.invalidate();
        expect(EmpiricalWeightsStore.read(script.path), {'track0': 8.7});

        // Bump mtime by 2 seconds -> cache must auto-invalidate.
        final future = script.lastModifiedSync().add(
          const Duration(seconds: 2),
        );
        script.setLastModifiedSync(future);
        EmpiricalWeightsStore.invalidate();
        expect(EmpiricalWeightsStore.read(script.path), isNull);
      },
    );

    test('saveProfile / readProfile round-trips PV recipe, gate, scene, and visual tags', () {
      final tmp = Directory.systemTemp.createTempSync('motolii_emp_prof_');
      addTearDown(() {
        EmpiricalWeightsStore.cacheDirOverride = null;
        EmpiricalWeightsStore.invalidate();
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      EmpiricalWeightsStore.cacheDirOverride = tmp.path;
      EmpiricalWeightsStore.invalidate();

      final script = File('${tmp.path}/glitch_demo.anm2')
        ..writeAsStringSync('--track@count:Count,0,100,10');
      final saved = EmpiricalWeightsStore.saveProfile(
        script.path,
        const EmpiricalEffectProfile(
          weights: {'count': 8.8, 'enable': 3.5},
          bestKnob: ('count', 10.0, 75.0),
          heldKnobs: {'enable': 1.0},
          scene: 'shape',
          visualTags: ['glitch', 'edge'],
        ),
      );
      expect(saved, isTrue);
      EmpiricalWeightsStore.invalidate();

      final loaded = EmpiricalWeightsStore.readProfile(script.path);
      expect(loaded, isNotNull);
      expect(loaded!.weights['count'], 8.8);
      expect(loaded.bestKnob, ('count', 10.0, 75.0));
      expect(loaded.heldKnobs, {'enable': 1.0});
      expect(loaded.scene, 'shape');
      expect(loaded.visualTags, ['glitch', 'edge']);
    });

    test('inferVisualTags classifies blur, glitch, warp, color, edge, and motion cleanly', () {
      final zero = Float64List(16);
      expect(
        inferVisualTags([
          ProbeEffect(
            score: 0.7,
            signature: zero,
            dHfSigned: -0.45,
            macroNonRigid: 0.08,
          ),
        ]),
        ['blur'],
      );
      expect(
        inferVisualTags([
          ProbeEffect(
            score: 0.9,
            signature: zero,
            dHfSigned: 0.40,
            nonRigid: 0.30,
            macroNonRigid: 0.20,
          ),
        ]),
        ['glitch'],
      );
      expect(
        inferVisualTags([
          ProbeEffect(
            score: 0.85,
            signature: zero,
            dOri: 0.45,
            macroNonRigid: 0.25,
          ),
        ]),
        ['warp'],
      );
      expect(
        inferVisualTags([
          ProbeEffect(
            score: 0.65,
            signature: zero,
            dColor: 0.55,
            macroNonRigid: 0.05,
          ),
        ]),
        ['color'],
      );
      final shapeAndWarp = inferVisualTags([
        ProbeEffect(
          score: 0.85,
          signature: zero,
          dOri: 0.45,
          macroNonRigid: 0.25,
        ),
      ], scene: 'shape');
      expect(shapeAndWarp, containsAll(['edge', 'warp']));
      expect(shapeAndWarp.length, lessThanOrEqualTo(2));
    });
  });
}
