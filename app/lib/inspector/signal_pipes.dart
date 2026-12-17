// Pure parser, serializer, and preset helpers for Motolii's per-layer `signals` word pipe.
import 'dart:math' as math;

import 'package:motolii/inspector/card_actions.dart' show MacroLayerChoice;

const _knownSources = <String>{
  'wave',
  'audio',
  'midi',
  'osc',
  'lipsync',
  'ref',
  'index',
  'field',
  'beat',
  'solved',
  'vision',
};

const _audioBands = <String>{
  'rms',
  'bass',
  'low_mid',
  'high_mid',
  'treble',
  'energy',
  'onset',
};

const _numericOps = <String>{'+', '*', '='};

/// One parsed pipe stage from a layer's `signals` text, matching `parse_signals_word` in C++.
class SignalPipe {
  const SignalPipe({
    required this.prop,
    required this.muted,
    required this.op,
    required this.lo,
    required this.hi,
    required this.source,
    this.extraTokens = const [],
    this.args = const [],
    this.minProp,
    this.amtProp,
    this.phaseProp,
  });

  final String prop;
  final bool muted;
  final String op; // '+', '*', '=', '~', '@'
  final List<String> extraTokens; // e.g. ['morph', 'circle'] or ['a|b|c']
  final double lo;
  final double hi;
  final String source;
  final List<String> args;
  final String? minProp;
  final String? amtProp;
  final String? phaseProp;

  bool get isNumeric => _numericOps.contains(op);

  /// Referenced layer id when the source points to another layer (> 0), or null.
  int? get refLayerId {
    if (args.isEmpty) return null;
    if (source == 'audio') {
      final idx = _audioBands.contains(args.first) ? 1 : 0;
      if (idx < args.length) {
        final id = int.tryParse(args[idx]);
        if (id != null && id > 0) return id;
      }
      return null;
    }
    if (source == 'field') {
      for (final a in args) {
        if (a.startsWith('layer:') && a.length > 6) {
          final id = int.tryParse(a.substring(6));
          if (id != null && id > 0) return id;
        }
      }
      return null;
    }
    if (source == 'lipsync' ||
        source == 'ref' ||
        source == 'solved' ||
        source == 'vision') {
      final id = int.tryParse(args.first);
      if (id != null && id > 0) return id;
    }
    return null;
  }

  /// True when this pipe references a layer id that no longer exists in the composition.
  bool isBroken(Set<int> existingLayerIds) {
    final id = refLayerId;
    return id != null && !existingLayerIds.contains(id);
  }

  /// Compact human-readable source name for footer chips and menu rows.
  String shortSource([Map<int, String> layerNames = const {}]) {
    switch (source) {
      case 'wave':
        if (args.isNotEmpty && args.first == 'noise' && amtProp != null) {
          final spd = args.length >= 2
              ? (double.tryParse(args[1]) ?? 0.0)
              : 0.0;
          return spd <= 1e-4 ? 'scatter' : 'wiggle';
        }
        return args.isNotEmpty ? 'wave:${args.first}' : 'wave';
      case 'beat':
        return args.isNotEmpty ? 'beat:${args.first}' : 'beat';
      case 'audio':
        final band = args.isNotEmpty && _audioBands.contains(args.first)
            ? args.first
            : null;
        final id = refLayerId;
        final prefix = band == null || band == 'rms' ? 'audio' : 'audio:$band';
        if (id != null) {
          final n = layerNames[id];
          return n == null ? '$prefix #$id' : '$prefix:$n';
        }
        return prefix;
      case 'ref':
        final id = refLayerId;
        final sub = args.length >= 2 ? args[1] : 'rotate';
        if (id != null) {
          final n = layerNames[id] ?? '#$id';
          return '$n.$sub';
        }
        return 'self.$sub';
      case 'index':
        return args.isNotEmpty ? 'index:${args.first}' : 'index';
      case 'field':
        final id = refLayerId;
        if (id != null) {
          final n = layerNames[id] ?? '#$id';
          return 'field:$n';
        }
        return args.isNotEmpty ? 'field:${args.first}' : 'field';
      case 'solved':
        final sub = args.length >= 2 ? args[1] : 'speed';
        return 'solved:$sub';
      case 'vision':
        final sub = args.length >= 2 ? args[1] : 'face_x';
        return 'vision:$sub';
      default:
        return source;
    }
  }

  String formatNumber(double v) {
    if ((v - v.roundToDouble()).abs() < 1e-6) return v.round().toString();
    final s = v.toStringAsFixed(3);
    return s.replaceFirst(RegExp(r'\.?0+$'), '');
  }

  /// Serializes this stage back to its canonical single-line `signals` syntax.
  String serialize() {
    final parts = <String>[
      prop,
      '${muted ? '!' : ''}$op',
      ...extraTokens,
      formatNumber(lo),
      formatNumber(hi),
      source,
      ...args,
      if (minProp != null && minProp!.isNotEmpty) 'min=$minProp',
      if (amtProp != null && amtProp!.isNotEmpty) 'amt=$amtProp',
      if (phaseProp != null && phaseProp!.isNotEmpty) 'phase=$phaseProp',
    ];
    return parts.join(' ');
  }

  SignalPipe copyWith({
    bool? muted,
    String? op,
    double? lo,
    double? hi,
    String? source,
    List<String>? args,
    String? minProp,
    String? amtProp,
    String? phaseProp,
    bool clearMinProp = false,
    bool clearAmtProp = false,
    bool clearPhaseProp = false,
  }) => SignalPipe(
    prop: prop,
    muted: muted ?? this.muted,
    op: op ?? this.op,
    extraTokens: extraTokens,
    lo: lo ?? this.lo,
    hi: hi ?? this.hi,
    source: source ?? this.source,
    args: args ?? this.args,
    minProp: clearMinProp ? null : (minProp ?? this.minProp),
    amtProp: clearAmtProp ? null : (amtProp ?? this.amtProp),
    phaseProp: clearPhaseProp ? null : (phaseProp ?? this.phaseProp),
  );
}

/// One raw line in a layer's `signals` text. Unparsed/comment lines stay intact on round-trip.
class SignalLine {
  const SignalLine({required this.index, required this.raw, this.pipe});

  final int index;
  final String raw;
  final SignalPipe? pipe;
}

/// Parses a single `signals` line, or returns null for comments/blank/unknown syntax.
SignalPipe? parseSignalLine(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty || trimmed.startsWith('#')) return null;
  final tokens = trimmed.split(RegExp(r'\s+'));
  if (tokens.length < 5) return null;
  final prop = tokens[0];
  if (prop.isEmpty || prop == 'signals') return null;

  var opTok = tokens[1];
  var muted = false;
  if (opTok.startsWith('!')) {
    muted = true;
    opTok = opTok.substring(1);
  }

  var i = 2;
  var extra = const <String>[];
  if (_numericOps.contains(opTok)) {
    // No extra tokens before lo/hi.
  } else if (opTok == '~') {
    if (tokens.length < 7) return null;
    extra = [tokens[2], tokens[3]];
    i = 4;
  } else if (opTok == '@') {
    if (tokens.length < 6 || tokens[2].isEmpty) return null;
    extra = [tokens[2]];
    i = 3;
  } else {
    return null;
  }

  if (i + 2 >= tokens.length) return null;
  final lo = double.tryParse(tokens[i]);
  final hi = double.tryParse(tokens[i + 1]);
  final source = tokens[i + 2];
  if (lo == null ||
      hi == null ||
      !lo.isFinite ||
      !hi.isFinite ||
      !_knownSources.contains(source)) {
    return null;
  }
  final rawArgs = i + 3 < tokens.length
      ? tokens.sublist(i + 3)
      : const <String>[];
  String? minProp;
  String? amtProp;
  String? phaseProp;
  final args = <String>[];
  for (final tok in rawArgs) {
    if (tok.startsWith('min=') && tok.length > 4) {
      minProp = tok.substring(4);
    } else if (tok.startsWith('amt=') && tok.length > 4) {
      amtProp = tok.substring(4);
    } else if (tok.startsWith('phase=') && tok.length > 6) {
      phaseProp = tok.substring(6);
    } else {
      args.add(tok);
    }
  }
  return SignalPipe(
    prop: prop,
    muted: muted,
    op: opTok,
    extraTokens: extra,
    lo: lo,
    hi: hi,
    source: source,
    args: args,
    minProp: minProp,
    amtProp: amtProp,
    phaseProp: phaseProp,
  );
}

/// Parses all lines of a layer's `signals` text while preserving comments and unrecognized lines.
List<SignalLine> parseSignalLines(String raw) {
  if (raw.isEmpty) return const [];
  final out = <SignalLine>[];
  final lines = raw.split('\n');
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (i == lines.length - 1 && line.isEmpty) continue;
    out.add(SignalLine(index: i, raw: line, pipe: parseSignalLine(line)));
  }
  return out;
}

/// Rebuilds `signals` text from [lines], preserving untouched lines verbatim.
String serializeSignalLines(List<SignalLine> lines) {
  if (lines.isEmpty) return '';
  return [for (final l in lines) l.pipe?.serialize() ?? l.raw].join('\n');
}

/// Appends one [pipe] line to [raw].
String appendSignalPipe(String raw, SignalPipe pipe) {
  final lines = parseSignalLines(raw);
  return serializeSignalLines([
    ...lines,
    SignalLine(index: lines.length, raw: pipe.serialize(), pipe: pipe),
  ]);
}

/// Replaces the pipe at [lineIndex] with [next], or removes it when [next] is null.
String updateSignalLine(String raw, int lineIndex, SignalPipe? next) {
  final lines = parseSignalLines(raw);
  final out = <SignalLine>[];
  for (final l in lines) {
    if (l.index == lineIndex) {
      if (next != null) {
        out.add(SignalLine(index: l.index, raw: next.serialize(), pipe: next));
      }
    } else {
      out.add(l);
    }
  }
  return serializeSignalLines(out);
}

/// Rebinds every pipe in [raw] referencing [brokenLayerId] to [replacementLayerId].
String repairSignalLayerRef(
  String raw,
  int brokenLayerId,
  int replacementLayerId,
) {
  final lines = parseSignalLines(raw);
  final out = <SignalLine>[];
  for (final l in lines) {
    final p = l.pipe;
    if (p != null && p.refLayerId == brokenLayerId && p.args.isNotEmpty) {
      final nextArgs = List<String>.of(p.args);
      if (p.source == 'audio' && _audioBands.contains(nextArgs.first)) {
        if (nextArgs.length > 1) nextArgs[1] = '$replacementLayerId';
      } else if (p.source == 'field') {
        for (var i = 0; i < nextArgs.length; i++) {
          if (nextArgs[i] == 'layer:$brokenLayerId') {
            nextArgs[i] = 'layer:$replacementLayerId';
          }
        }
      } else {
        nextArgs[0] = '$replacementLayerId';
      }
      final updated = p.copyWith(args: nextArgs);
      out.add(
        SignalLine(index: l.index, raw: updated.serialize(), pipe: updated),
      );
    } else {
      out.add(l);
    }
  }
  return serializeSignalLines(out);
}

/// Cycles numeric pipe operator `+` -> `*` -> `=` -> `+`.
String nextSignalOp(String op) => switch (op) {
  '+' => '*',
  '*' => '=',
  _ => '+',
};

/// One source candidate offered in the left-edge signal dot menu.
typedef SignalPreset = ({
  String id,
  String label,
  String op,
  String source,
  List<String> args,
  double lo,
  double hi,
});

/// Remembers the most recently connected signal source for pinned quick-connect and Option-click fan-out.
class SignalPipeMemory {
  static ({String label, String op, String source, List<String> args})? last;

  static void remember(String label, SignalPipe pipe) {
    last = (
      label: label,
      op: pipe.isNumeric ? pipe.op : '+',
      source: pipe.source,
      args: List<String>.unmodifiable(pipe.args),
    );
  }
}

/// Computes a safe default modulation range in engine units from display-unit bounds/current value.
(double, double) defaultSignalRange({
  double? min,
  double? max,
  double? current,
  String op = '+',
  double unitScale = 1.0,
  double unitOffset = 0.0,
}) {
  if (op == '*') return (0.5, 1.5);
  final k = (unitScale.isFinite && unitScale.abs() > 1e-9) ? unitScale : 1.0;
  final f = unitOffset.isFinite ? unitOffset : 0.0;
  if (min != null && max != null && (max - min).abs() > 1e-6) {
    if (op == '=') {
      final a = (min - f) / k;
      final b = (max - f) / k;
      return a <= b ? (a, b) : (b, a);
    }
    final span = ((max - min).abs() * 0.25) / k.abs();
    return (0.0, _niceStep(span));
  }
  final mag = math.max(10.0, (current ?? 0.0).abs() * 0.25) / k.abs();
  return (0.0, _niceStep(mag));
}

double _niceStep(double v) {
  if (v <= 0 || !v.isFinite) return 1.0;
  if (v >= 10) return v.roundToDouble();
  if (v >= 1) return (v * 10).roundToDouble() / 10;
  if (v >= 0.1) return (v * 100).roundToDouble() / 100;
  if (v >= 0.01) return (v * 1000).roundToDouble() / 1000;
  return math.max(0.0001, (v * 10000).roundToDouble() / 10000);
}

/// Builds the default signal presets for [prop], with audio/layer refs tailored to the composition.
List<SignalPreset> signalPresetsFor({
  double? min,
  double? max,
  double? current,
  List<MacroLayerChoice> layers = const [],
  double unitScale = 1.0,
  double unitOffset = 0.0,
}) {
  final (lo, hi) = defaultSignalRange(
    min: min,
    max: max,
    current: current,
    unitScale: unitScale,
    unitOffset: unitOffset,
  );
  final audioLayer = layers.where((l) => l.hasAudio).firstOrNull;
  final presets = <SignalPreset>[
    (
      id: 'wave-sine',
      label: 'Wave · Sine',
      op: '+',
      source: 'wave',
      args: const ['sine', '1', '0', '0'],
      lo: lo,
      hi: hi,
    ),
    (
      id: 'wave-random',
      label: 'Wave · Random',
      op: '+',
      source: 'wave',
      args: const ['noise', '2', '0', '0'],
      lo: lo,
      hi: hi,
    ),
    (
      id: 'beat-pulse',
      label: 'Beat · Pulse',
      op: '+',
      source: 'beat',
      args: const ['pulse', '1', '0', '4'],
      lo: lo,
      hi: hi,
    ),
    (
      id: 'beat-toggle',
      label: 'Beat · Toggle',
      op: '+',
      source: 'beat',
      args: const ['toggle', '1', '0', '4'],
      lo: lo,
      hi: hi,
    ),
    (
      id: 'audio-bass',
      label: audioLayer == null
          ? 'Audio · Bass (Kick)'
          : 'Audio · Bass (${audioLayer.name})',
      op: '+',
      source: 'audio',
      args: ['bass', '${audioLayer?.id ?? 0}', '1.5', '0.05'],
      lo: lo,
      hi: hi,
    ),
    (
      id: 'audio-onset',
      label: 'Audio · Onset (Hit)',
      op: '+',
      source: 'audio',
      args: ['onset', '${audioLayer?.id ?? 0}', '1.5', '0.04'],
      lo: lo,
      hi: hi,
    ),
    (
      id: 'audio-mid',
      label: 'Audio · Mid (Vocal)',
      op: '+',
      source: 'audio',
      args: ['high_mid', '${audioLayer?.id ?? 0}', '1.5', '0.05'],
      lo: lo,
      hi: hi,
    ),
    (
      id: 'audio-treble',
      label: 'Audio · Treble (Hi-Hat)',
      op: '+',
      source: 'audio',
      args: ['treble', '${audioLayer?.id ?? 0}', '1.5', '0.05'],
      lo: lo,
      hi: hi,
    ),
    (
      id: 'audio-level',
      label: audioLayer == null
          ? 'Audio · Level'
          : 'Audio · ${audioLayer.name}',
      op: '+',
      source: 'audio',
      args: ['${audioLayer?.id ?? 0}', '1.5', '0.05'],
      lo: lo,
      hi: hi,
    ),
    (
      id: 'index-stagger',
      label: 'Index · Stagger',
      op: '+',
      source: 'index',
      args: const ['stagger', '0.1', '1'],
      lo: lo,
      hi: hi,
    ),
    (
      id: 'field-radial',
      label: 'Field · Radial',
      op: '+',
      source: 'field',
      args: const ['radial', '0', '0', '1'],
      lo: lo,
      hi: hi,
    ),
    (
      id: 'solved-impact',
      label: 'Physics · Impact',
      op: '+',
      source: 'solved',
      args: const ['0', 'impact', '0', '8'],
      lo: lo,
      hi: hi,
    ),
    (
      id: 'solved-speed',
      label: 'Physics · Speed',
      op: '+',
      source: 'solved',
      args: const ['0', 'speed', '0', '6'],
      lo: lo,
      hi: hi,
    ),
  ];
  if (layers.isNotEmpty) {
    final target = layers.first;
    presets.add((
      id: 'field-layer-${target.id}',
      label: 'Field · Follow ${target.name}',
      op: '+',
      source: 'field',
      args: ['radial', 'layer:${target.id}', '1.5'],
      lo: lo,
      hi: hi,
    ));
    presets.add((
      id: 'vision-face-${target.id}',
      label: 'Vision · ${target.name} (Face X)',
      op: '+',
      source: 'vision',
      args: ['${target.id}', 'face_x', '0', '1'],
      lo: lo,
      hi: hi,
    ));
    presets.add((
      id: 'vision-track-${target.id}',
      label: 'Track · ${target.name} (DX)',
      op: '+',
      source: 'vision',
      args: ['${target.id}', 'track_dx', '-200', '200'],
      lo: lo,
      hi: hi,
    ));
  }
  for (final other in layers.take(4)) {
    presets.add((
      id: 'ref-${other.id}',
      label: 'Ref · ${other.name} (x)',
      op: '+',
      source: 'ref',
      args: ['${other.id}', 'x', '-1', '1'],
      lo: lo,
      hi: hi,
    ));
  }
  return presets;
}

/// Builds a [SignalPipe] from a [SignalPreset].
SignalPipe pipeFromPreset(String prop, SignalPreset preset) => SignalPipe(
  prop: prop,
  muted: false,
  op: preset.op,
  lo: preset.lo,
  hi: preset.hi,
  source: preset.source,
  args: preset.args,
);

/// Builds a [SignalPipe] from a remembered source with a newly computed range.
SignalPipe buildSignalPipe(
  String prop, {
  required String op,
  required double lo,
  required double hi,
  required String source,
  required List<String> args,
}) => SignalPipe(
  prop: prop,
  muted: false,
  op: op,
  lo: lo,
  hi: hi,
  source: source,
  args: args,
);

/// Advances a numeric signal pipe's upper bound smoothly in engine units during horizontal drag.
({double raw, double rounded}) stepSignalHi({
  required double current,
  required double deltaDx,
  required double baseStep,
  required bool isMultiply,
  required double unitScale,
}) {
  final scale = (unitScale.isFinite && unitScale.abs() > 1e-9)
      ? unitScale.abs()
      : 1.0;
  final step = isMultiply ? 0.01 : baseStep / scale;
  final raw = current + deltaDx * step;
  final prec = scale >= 10 ? 10000.0 : 100.0;
  return (raw: raw, rounded: ((raw * prec).roundToDouble() / prec) + 0);
}

/// Formats a compact 1-line summary chip for a signal pipe in [ValuesCard]'s footer.
String formatSignalChipLabel(
  SignalPipe pipe, {
  required String propLabel,
  required Map<int, String> layerNames,
  required Set<int> existingIds,
  required double shownHi,
}) {
  final src = pipe.shortSource(layerNames);
  if (pipe.isBroken(existingIds)) return '⚠ $propLabel · $src (Fix)';
  final range = '${pipe.formatNumber(pipe.lo)}..${pipe.formatNumber(shownHi)}';
  return '${pipe.muted ? '!' : ''}$propLabel ${pipe.op}$src $range';
}

/// Canonical keyframeable Amount / Evolution property names for a signal target or grouped axis key (`position`, `scale`, `rotate`, etc.).
/// Modulator property name for a keyframeable Noise minimum bound (`<key>_mod_min`).
String modMinProp(String key) => '${key}_mod_min';

/// Modulator property name for a keyframeable Noise maximum/amount bound (`<key>_mod_amount`).
String modAmountProp(String key) => '${key}_mod_amount';
String modPhaseProp(String key) => '${key}_mod_phase';

/// True when [pipe] is a unified Noise (Scatter / Wiggle) wave pipe.
bool isNoiseModPipe(SignalPipe pipe) =>
    pipe.source == 'wave' && pipe.args.isNotEmpty && pipe.args.first == 'noise';

/// True when [pipe] is managed inline inside a Group card modulator row.
bool isGroupModPipe(SignalPipe pipe) =>
    isNoiseModPipe(pipe) || (pipe.isNumeric && pipe.amtProp != null);

/// Human-readable 1-property label for Transform axes and arbitrary effect/layer properties.
String propDisplayLabel(String raw, {String fallback = ''}) {
  var base = raw;
  final colon = base.indexOf(':');
  if (colon > 0 && colon < base.length - 1) base = base.substring(colon + 1);
  if (base.startsWith('js_') && base.length > 3) base = base.substring(3);
  final known = switch (base) {
    'position' => 'Position',
    'scale' => 'Scale',
    'rotation' || 'rotate' => 'Rotation',
    'rotate_x' => 'Rotation X',
    'rotate_y' => 'Rotation Y',
    'scale_x' => 'Scale X',
    'scale_y' => 'Scale Y',
    'scale_z' => 'Scale Z',
    'opacity' => 'Opacity',
    'x' => 'Position X',
    'y' => 'Position Y',
    'z' => 'Position Z',
    _ => null,
  };
  if (known != null) return known;
  if (fallback.isNotEmpty) return fallback;
  return base
      .split(RegExp(r'[_-]+'))
      .where((w) => w.isNotEmpty)
      .map((w) => '${w[0].toUpperCase()}${w.substring(1)}')
      .join(' ');
}

/// Formats a keyframeable modulator property name (`position_mod_amount`, `a1b2c3:js_blur_size_mod_phase`, etc.) for timeline lanes.
String formatModLaneLabel(String name) {
  if (name.endsWith('_mod_amount')) {
    return '${propDisplayLabel(name.substring(0, name.length - 11))} Max';
  }
  if (name.endsWith('_mod_min')) {
    return '${propDisplayLabel(name.substring(0, name.length - 8))} Min';
  }
  if (name.endsWith('_mod_phase')) {
    return '${propDisplayLabel(name.substring(0, name.length - 10))} Evolution';
  }
  return name;
}

/// Reasonable initial ±Amount (in inspector display units) when enabling Noise/Scatter on [groupKey].
double defaultModAmountFor(String groupKey, {double? min, double? max}) =>
    switch (groupKey) {
      'position' || 'x' || 'y' || 'z' => 120.0,
      'scale' || 'scale_x' || 'scale_y' || 'scale_z' => 25.0,
      'rotate' || 'rotation' || 'rotate_x' || 'rotate_y' => 25.0,
      'opacity' => 30.0,
      _ => () {
        if (min != null && max != null && max > min) {
          final span = max - min;
          if (span <= 2.0) {
            return double.parse((span * 0.25).toStringAsFixed(2));
          }
          return _niceStep(span * 0.2);
        }
        return 20.0;
      }(),
    };

/// Slider upper bound and decimal precision for the ±Amount field of [groupKey],
/// adapting smoothly to narrow effect parameters (e.g. 0..1) as well as wide transforms.
({double max, int dec}) modAmountRangeFor(
  String groupKey, {
  double? min,
  double? max,
  String unit = '',
}) {
  if (min != null && max != null && max > min) {
    final span = max - min;
    final dec = span <= 2.0
        ? 2
        : span <= 20.0
        ? 1
        : (unit == 'px' || unit == '%' ? 0 : 1);
    return (max: span, dec: dec);
  }
  final def = defaultModAmountFor(groupKey, min: min, max: max);
  return (
    max: def * 4 > 100 ? def * 4 : 100.0,
    dec: unit == 'px' || unit == '%' ? 0 : 1,
  );
}

/// Builds a unified Noise (Scatter when speed == 0, Wiggle/Evolution when speed > 0 or Evolution is keyed) pipe.
SignalPipe buildNoiseModPipe({
  required String prop,
  String? minProp,
  required String amtProp,
  required String phaseProp,
  double speed = 0.0,
  double seed = 1.25,
  double spread = 13.7,
  bool muted = false,
}) {
  String fmt(double v) {
    if ((v - v.roundToDouble()).abs() < 1e-6) return v.round().toString();
    return v.toStringAsFixed(3).replaceFirst(RegExp(r'\.?0+$'), '');
  }

  return SignalPipe(
    prop: prop,
    muted: muted,
    op: '+',
    lo: -1.0,
    hi: 1.0,
    source: 'wave',
    args: ['noise', fmt(speed), fmt(seed), fmt(spread)],
    minProp: minProp,
    amtProp: amtProp,
    phaseProp: phaseProp,
  );
}

/// One editable numeric argument inside a [SignalPipe]'s `args` list.
typedef SignalArgField = ({
  String key,
  String label,
  int argIndex,
  double value,
  double min,
  double perPx,
  double step,
  int dec,
});

/// Returns inline-editable numeric arguments for [pipe]'s source (e.g. Hz/Phase, Gain/Smooth, Div/Phase).
List<SignalArgField> signalArgFieldsOf(SignalPipe pipe) {
  double numAt(int i, double fallback) => i < pipe.args.length
      ? (double.tryParse(pipe.args[i]) ?? fallback)
      : fallback;

  switch (pipe.source) {
    case 'wave':
      return [
        (
          key: 'hz',
          label: 'Hz',
          argIndex: 1,
          value: numAt(1, 1.0),
          min: 0.0,
          perPx: 0.02,
          step: 0.05,
          dec: 2,
        ),
        (
          key: 'phase',
          label: 'Phase',
          argIndex: 2,
          value: numAt(2, 0.0),
          min: double.negativeInfinity,
          perPx: 0.01,
          step: 0.05,
          dec: 2,
        ),
      ];
    case 'audio':
      final hasBand =
          pipe.args.isNotEmpty && _audioBands.contains(pipe.args.first);
      final gainIdx = hasBand ? 2 : 1;
      final smoothIdx = gainIdx + 1;
      return [
        (
          key: 'gain',
          label: 'Gain',
          argIndex: gainIdx,
          value: numAt(gainIdx, 1.5),
          min: 0.0,
          perPx: 0.02,
          step: 0.1,
          dec: 2,
        ),
        (
          key: 'smooth',
          label: 'Smooth',
          argIndex: smoothIdx,
          value: numAt(smoothIdx, 0.05),
          min: 0.0,
          perPx: 0.002,
          step: 0.01,
          dec: 3,
        ),
      ];
    case 'beat':
      return [
        (
          key: 'div',
          label: 'Div',
          argIndex: 1,
          value: numAt(1, 1.0),
          min: 0.0625,
          perPx: 0.02,
          step: 0.25,
          dec: 2,
        ),
        (
          key: 'phase',
          label: 'Phase',
          argIndex: 2,
          value: numAt(2, 0.0),
          min: double.negativeInfinity,
          perPx: 0.01,
          step: 0.05,
          dec: 2,
        ),
      ];
    case 'index':
      return [
        (
          key: 'step',
          label: 'Step',
          argIndex: 1,
          value: numAt(1, 0.1),
          min: double.negativeInfinity,
          perPx: 0.005,
          step: 0.05,
          dec: 2,
        ),
      ];
    case 'field':
      final hasLayer = pipe.args.any((a) => a.startsWith('layer:'));
      final radIdx = hasLayer ? 2 : 3;
      return [
        (
          key: 'radius',
          label: 'Radius',
          argIndex: radIdx,
          value: numAt(radIdx, 1.0),
          min: 0.01,
          perPx: 0.02,
          step: 0.1,
          dec: 2,
        ),
      ];
    default:
      return const [];
  }
}

/// Returns a copy of [pipe] with numeric argument at [argIndex] replaced by [value], padding defaults if needed.
SignalPipe updateSignalArg(SignalPipe pipe, int argIndex, double value) {
  final args = List<String>.of(pipe.args);
  final defaults = switch (pipe.source) {
    'wave' => const ['sine', '1', '0', '0'],
    'audio' =>
      (args.isNotEmpty && _audioBands.contains(args.first))
          ? const ['bass', '0', '1.5', '0.05']
          : const ['0', '1.5', '0.05'],
    'beat' => const ['pulse', '1', '0', '4'],
    'index' => const ['stagger', '0.1', '1'],
    'field' => const ['radial', '0', '0', '1'],
    _ => const <String>[],
  };
  while (args.length <= argIndex) {
    args.add(args.length < defaults.length ? defaults[args.length] : '0');
  }
  args[argIndex] = pipe.formatNumber(value);
  return pipe.copyWith(args: args);
}

/// Replaces or removes every Noise modulator pipe targeting [clearProps] (default [props])
/// and writes synchronized Noise pipes for [props], preserving all other signal lines untouched.
String upsertNoiseModPipes({
  required String rawSignals,
  required List<String> props,
  required String groupKey,
  required double speed,
  required double seed,
  List<String>? clearProps,
  bool muted = false,
  bool remove = false,
}) {
  final clearSet = (clearProps ?? props).toSet();
  final kept = [
    for (final l in parseSignalLines(rawSignals))
      if (!(l.pipe != null &&
          clearSet.contains(l.pipe!.prop) &&
          isNoiseModPipe(l.pipe!)))
        l,
  ];
  if (remove || props.isEmpty) return serializeSignalLines(kept);
  final minProp = modMinProp(groupKey);
  final amtProp = modAmountProp(groupKey);
  final phaseProp = modPhaseProp(groupKey);
  final nextLines = <SignalLine>[...kept];
  for (final prop in props) {
    final pipe = buildNoiseModPipe(
      prop: prop,
      minProp: minProp,
      amtProp: amtProp,
      phaseProp: phaseProp,
      speed: speed,
      seed: seed,
      muted: muted,
    );
    nextLines.add(
      SignalLine(index: nextLines.length, raw: pipe.serialize(), pipe: pipe),
    );
  }
  return serializeSignalLines(nextLines);
}
