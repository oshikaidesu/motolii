// Per-character/per-range CSS Transforms Level 2 codec (`translate`, `rotate`,
// `scale`, `skew`) and compact Inspector strip for scoped text selections.
import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/cards/text/text_ranges.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/widgets/overlays/tip.dart';
import 'package:motolii/widgets/primitives/number_field.dart';

/// Per-glyph non-destructive transform stored in `text_styles` (`em`, `deg`, unitless).
class GlyphTransformState {
  const GlyphTransformState({
    this.tx = 0,
    this.ty = 0,
    this.rot = 0,
    this.sx = 1,
    this.sy = 1,
    this.skx = 0,
    this.sky = 0,
  });

  final double tx;
  final double ty;
  final double rot;
  final double sx;
  final double sy;
  final double skx;
  final double sky;

  bool get isIdentity =>
      tx.abs() < 1e-4 &&
      ty.abs() < 1e-4 &&
      rot.abs() < 1e-3 &&
      (sx - 1).abs() < 1e-4 &&
      (sy - 1).abs() < 1e-4 &&
      skx.abs() < 1e-3 &&
      sky.abs() < 1e-3;

  GlyphTransformState copyWith({
    double? tx,
    double? ty,
    double? rot,
    double? sx,
    double? sy,
    double? skx,
    double? sky,
  }) => GlyphTransformState(
    tx: tx ?? this.tx,
    ty: ty ?? this.ty,
    rot: rot ?? this.rot,
    sx: sx ?? this.sx,
    sy: sy ?? this.sy,
    skx: skx ?? this.skx,
    sky: sky ?? this.sky,
  );
}

String formatCssNumber(double v) {
  if (!v.isFinite || v.abs() < 1e-5) return '0';
  final r = v.roundToDouble();
  if ((v - r).abs() < 1e-4) return '${r.round()}';
  return v
      .toStringAsFixed(3)
      .replaceFirst(RegExp(r'0+$'), '')
      .replaceFirst(RegExp(r'\.$'), '');
}

double? _parseLenEm(String? tok) {
  if (tok == null) return null;
  final t = tok.trim();
  if (t.endsWith('em')) {
    return double.tryParse(t.substring(0, t.length - 2).trim());
  }
  if (t.endsWith('%')) {
    final v = double.tryParse(t.substring(0, t.length - 1).trim());
    return v == null ? null : v / 100.0;
  }
  return double.tryParse(t);
}

double? _parseAngleDeg(String? tok) {
  if (tok == null) return null;
  final t = tok.trim();
  if (t.endsWith('deg')) {
    return double.tryParse(t.substring(0, t.length - 3).trim());
  }
  if (t.endsWith('rad')) {
    final v = double.tryParse(t.substring(0, t.length - 3).trim());
    return v == null ? null : v * 180.0 / 3.141592653589793;
  }
  if (t.endsWith('turn')) {
    final v = double.tryParse(t.substring(0, t.length - 4).trim());
    return v == null ? null : v * 360.0;
  }
  return double.tryParse(t);
}

double? _parseScaleVal(String? tok) {
  if (tok == null) return null;
  final t = tok.trim();
  if (t.endsWith('%')) {
    final v = double.tryParse(t.substring(0, t.length - 1).trim());
    return v == null ? null : v / 100.0;
  }
  return double.tryParse(t);
}

/// Reads the current `GlyphTransformState` for `[start, start + count)` (or [activeClass]).
GlyphTransformState parseGlyphTransform(
  String styles,
  int start,
  int count, {
  String? activeClass,
}) {
  String? read(String prop) => activeClass != null
      ? classValue(styles, activeClass, prop)
      : rangeValue(styles, start, count, prop);

  double tx = 0, ty = 0, rot = 0, sx = 1, sy = 1, skx = 0, sky = 0;
  if (read('translate') case final tr?) {
    final parts = tr.trim().split(RegExp(r'\s+'));
    tx = _parseLenEm(parts.firstOrNull) ?? 0;
    ty = parts.length > 1 ? (_parseLenEm(parts[1]) ?? 0) : 0;
  }
  if (read('rotate') case final r?) {
    rot = _parseAngleDeg(r.trim().split(RegExp(r'\s+')).firstOrNull) ?? 0;
  }
  if (read('scale') case final s?) {
    final parts = s.trim().split(RegExp(r'\s+'));
    final a = _parseScaleVal(parts.firstOrNull);
    if (a != null) {
      sx = a;
      sy = parts.length > 1 ? (_parseScaleVal(parts[1]) ?? a) : a;
    }
  }
  if (read('skew') case final k?) {
    final parts = k.trim().split(RegExp(r'\s+'));
    skx = _parseAngleDeg(parts.firstOrNull) ?? 0;
    sky = parts.length > 1 ? (_parseAngleDeg(parts[1]) ?? 0) : 0;
  }
  return GlyphTransformState(
    tx: tx,
    ty: ty,
    rot: rot,
    sx: sx,
    sy: sy,
    skx: skx,
    sky: sky,
  );
}

/// Writes [tf] onto `[start, start + count)` (or [activeClass]), removing identity decls.
String applyGlyphTransformToStyles(
  String styles,
  int start,
  int count,
  GlyphTransformState tf, {
  String? activeClass,
}) {
  String write(String cur, String prop, String? val) => activeClass != null
      ? styleClass(cur, activeClass, prop, val)
      : styleRange(cur, start, count, prop, val);

  var next = styles;
  final tx = tf.tx.clamp(-20.0, 20.0);
  final ty = tf.ty.clamp(-20.0, 20.0);
  next = write(
    next,
    'translate',
    (tx.abs() < 1e-4 && ty.abs() < 1e-4)
        ? null
        : '${formatCssNumber(tx)}em ${formatCssNumber(ty)}em',
  );
  final rot = tf.rot.clamp(-3600.0, 3600.0);
  next = write(
    next,
    'rotate',
    rot.abs() < 1e-3 ? null : '${formatCssNumber(rot)}deg',
  );
  double safeScale(double s) {
    final c = s.clamp(-10.0, 10.0);
    return c.abs() < 0.01 ? (c < 0 ? -0.01 : 0.01) : c;
  }

  final sx = safeScale(tf.sx), sy = safeScale(tf.sy);
  final scaleStr = ((sx - 1).abs() < 1e-4 && (sy - 1).abs() < 1e-4)
      ? null
      : (sx - sy).abs() < 1e-4
      ? formatCssNumber(sx)
      : '${formatCssNumber(sx)} ${formatCssNumber(sy)}';
  next = write(next, 'scale', scaleStr);
  final skx = tf.skx.clamp(-80.0, 80.0);
  final sky = tf.sky.clamp(-80.0, 80.0);
  final skewStr = (skx.abs() < 1e-3 && sky.abs() < 1e-3)
      ? null
      : sky.abs() < 1e-3
      ? '${formatCssNumber(skx)}deg'
      : '${formatCssNumber(skx)}deg ${formatCssNumber(sky)}deg';
  return write(next, 'skew', skewStr);
}

/// Single-pass inline ruby scanner mirroring Rust `extract_inline_ruby` (`text_flow.rs`),
/// handling both explicit `｜親《ルビ》` and implicit `漢字《ルビ》` while leaving orphan `《...》` literal.
({List<int> cleanRunes, List<int> cleanToRaw, List<int> rawToClean})
_scanInlineRuby(String raw) {
  final runes = raw.runes.toList();
  final n = runes.length;
  final clean = <int>[];
  final cleanToRaw = <int>[];
  final rawToClean = List<int>.filled(n + 1, 0);
  var lastRubyEnd = 0;
  var i = 0;

  bool isRubyBoundary(int c) =>
      c == 0x20 ||
      c == 0x09 ||
      c == 0x0A ||
      c == 0x0D ||
      c == 0x3000 ||
      c == 0x3001 || // 、
      c == 0x3002 || // 。
      c == 0x300C || // 「
      c == 0x300D || // 」
      c == 0xFF08 || // （
      c == 0xFF09 || // ）
      c == 0xFF01 || // ！
      c == 0xFF1F || // ？
      c == 0x2C || // ,
      c == 0x2E; // .

  int findClose(int openIdx) {
    for (var j = openIdx + 1; j < n; j++) {
      final c = runes[j];
      if (c == 0x300B) return j > openIdx + 1 ? j : -1;
      if (c == 0x0A || c == 0x0D || c == 0x300A) return -1;
    }
    return -1;
  }

  while (i < n) {
    final ch = runes[i];
    if (ch == 0xFF5C || ch == 0x007C) {
      var open = -1;
      for (var j = i + 1; j < n; j++) {
        final c = runes[j];
        if (c == 0x300A) {
          open = j;
          break;
        }
        if (c == 0x0A ||
            c == 0x0D ||
            c == 0xFF5C ||
            c == 0x007C ||
            c == 0x300B) {
          break;
        }
      }
      final close = open > i + 1 ? findClose(open) : -1;
      if (close > open) {
        rawToClean[i] = clean.length;
        for (var k = i + 1; k < open; k++) {
          rawToClean[k] = clean.length;
          cleanToRaw.add(k);
          clean.add(runes[k]);
        }
        for (var k = open; k <= close; k++) {
          rawToClean[k] = clean.length;
        }
        lastRubyEnd = clean.length;
        i = close + 1;
        continue;
      }
    }
    if (ch == 0x300A &&
        clean.length > lastRubyEnd &&
        !isRubyBoundary(clean.last)) {
      final close = findClose(i);
      if (close > i) {
        for (var k = i; k <= close; k++) {
          rawToClean[k] = clean.length;
        }
        lastRubyEnd = clean.length;
        i = close + 1;
        continue;
      }
    }
    rawToClean[i] = clean.length;
    cleanToRaw.add(i);
    clean.add(ch);
    i++;
  }
  rawToClean[n] = clean.length;
  return (cleanRunes: clean, cleanToRaw: cleanToRaw, rawToClean: rawToClean);
}

/// Strips inline ruby markup (`｜親《ルビ》` / `親《ルビ》`) matching `extract_inline_ruby` in Rust.
String stripInlineRuby(String raw) =>
    String.fromCharCodes(_scanInlineRuby(raw).cleanRunes);

/// Maps a clean-text rune index (inline ruby `《...》` stripped) to raw rune index.
int cleanToRawTextIndex(String raw, int cleanIdx) {
  final map = _scanInlineRuby(raw);
  if (cleanIdx < 0) return 0;
  if (cleanIdx >= map.cleanToRaw.length) return raw.runes.length;
  return map.cleanToRaw[cleanIdx];
}

/// Maps a raw rune index to clean-text rune index (`《...》` stripped).
int rawToCleanTextIndex(String raw, int rawIdx) {
  final map = _scanInlineRuby(raw);
  return map.rawToClean[rawIdx.clamp(0, map.rawToClean.length - 1)];
}

/// Shared scoped text parameters (extracted from `text_body.dart`).
const textSizeParam = Parameter(
  id: 'size',
  label: 'Size',
  look: ParameterLook.scrub,
  unit: '%',
  def: 100,
  min: 25,
  max: 400,
  open: true,
);

const textBaselineParam = Parameter(
  id: 'baseline',
  label: 'Baseline',
  look: ParameterLook.bipolar,
  unit: 'em',
  dec: 2,
  min: -1,
  max: 1,
  open: true,
);

Parameter textLikeParam(Parameter p, {required double def}) => Parameter(
  id: p.id,
  label: p.label,
  look: p.look,
  unit: p.unit,
  dec: p.dec,
  min: p.min,
  max: p.max,
  def: def,
  open: true,
);

/// Compact 24px per-letter/range transform row shown inside TextBody when scoped.
class TextTransformStrip extends StatelessWidget {
  const TextTransformStrip({
    super.key,
    required this.value,
    required this.onChanged,
    this.onGrab,
    this.onDrop,
    this.onCancel,
  });

  final GlyphTransformState value;
  final ValueChanged<GlyphTransformState> onChanged;
  final VoidCallback? onGrab;
  final VoidCallback? onDrop;
  final VoidCallback? onCancel;

  Widget _cell({
    required String id,
    required String label,
    required String tip,
    required double val,
    required double def,
    required double min,
    required double max,
    required double step,
    required String unit,
    required int dec,
    required ValueChanged<double> onSet,
  }) => Expanded(
    child: Tip(
      tip,
      child: NumberField(
        key: ValueKey('text:glyph:$id'),
        value: () => val,
        text: (v, _) => dec == 0 ? '${v.round()}' : v.toStringAsFixed(dec),
        unit: unit.isEmpty ? null : (_, _) => unit,
        caption: label,
        min: min,
        max: max,
        step: step,
        perPx: step,
        reach: (to, _) => to.clamp(min, max).toDouble(),
        bipolar: min < 0 && max > 0,
        inline: true,
        height: InspectorSkin.cell,
        onChange: onSet,
        onType: onSet,
        onGrab: onGrab,
        onDrop: onDrop,
        onCancel: onCancel,
        onReset: () => onSet(def),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final gap = SizedBox(width: InspectorSkin.tileGap);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            _cell(
              id: 'tx',
              label: 'X',
              tip: 'Letter horizontal offset (em)',
              val: value.tx,
              def: 0,
              min: -5,
              max: 5,
              step: 0.02,
              unit: 'em',
              dec: 2,
              onSet: (v) => onChanged(value.copyWith(tx: v)),
            ),
            gap,
            _cell(
              id: 'ty',
              label: 'Y',
              tip: 'Letter vertical offset (em)',
              val: value.ty,
              def: 0,
              min: -5,
              max: 5,
              step: 0.02,
              unit: 'em',
              dec: 2,
              onSet: (v) => onChanged(value.copyWith(ty: v)),
            ),
            gap,
            _cell(
              id: 'rot',
              label: 'Rot',
              tip: 'Letter rotation (deg)',
              val: value.rot,
              def: 0,
              min: -180,
              max: 180,
              step: 1,
              unit: '°',
              dec: 1,
              onSet: (v) => onChanged(value.copyWith(rot: v)),
            ),
          ],
        ),
        SizedBox(height: InspectorSkin.tileGap),
        Row(
          children: [
            _cell(
              id: 'scale',
              label: 'Scale',
              tip: 'Letter uniform scale (%)',
              val: value.sx * 100,
              def: 100,
              min: 10,
              max: 400,
              step: 2,
              unit: '%',
              dec: 0,
              onSet: (v) {
                final s = v / 100.0;
                onChanged(value.copyWith(sx: s, sy: s));
              },
            ),
            gap,
            _cell(
              id: 'skew',
              label: 'Skew',
              tip: 'Letter skew X (deg)',
              val: value.skx,
              def: 0,
              min: -60,
              max: 60,
              step: 1,
              unit: '°',
              dec: 1,
              onSet: (v) => onChanged(value.copyWith(skx: v)),
            ),
          ],
        ),
      ],
    );
  }
}
