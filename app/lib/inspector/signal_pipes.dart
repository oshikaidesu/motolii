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
  });

  final String prop;
  final bool muted;
  final String op; // '+', '*', '=', '~', '@'
  final List<String> extraTokens; // e.g. ['morph', 'circle'] or ['a|b|c']
  final double lo;
  final double hi;
  final String source;
  final List<String> args;

  bool get isNumeric => _numericOps.contains(op);

  /// Referenced layer id when the source points to another layer (> 0), or null.
  int? get refLayerId {
    if (args.isEmpty) return null;
    if (source == 'audio' ||
        source == 'lipsync' ||
        source == 'ref' ||
        source == 'solved') {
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
        return args.isNotEmpty ? 'wave:${args.first}' : 'wave';
      case 'beat':
        return args.isNotEmpty ? 'beat:${args.first}' : 'beat';
      case 'audio':
        final id = refLayerId;
        if (id != null) {
          final n = layerNames[id];
          return n == null ? 'audio #$id' : 'audio:$n';
        }
        return 'audio';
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
        return args.isNotEmpty ? 'field:${args.first}' : 'field';
      case 'solved':
        final sub = args.length >= 2 ? args[1] : 'speed';
        return 'solved:$sub';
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
  }) => SignalPipe(
    prop: prop,
    muted: muted ?? this.muted,
    op: op ?? this.op,
    extraTokens: extraTokens,
    lo: lo ?? this.lo,
    hi: hi ?? this.hi,
    source: source ?? this.source,
    args: args ?? this.args,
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
  final args = i + 3 < tokens.length ? tokens.sublist(i + 3) : const <String>[];
  return SignalPipe(
    prop: prop,
    muted: muted,
    op: opTok,
    extraTokens: extra,
    lo: lo,
    hi: hi,
    source: source,
    args: args,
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
      final updated = p.copyWith(
        args: ['$replacementLayerId', ...p.args.skip(1)],
      );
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

/// Computes a safe default additive modulation amplitude for a parameter's natural range.
(double, double) defaultSignalRange({
  double? min,
  double? max,
  double? current,
  String op = '+',
}) {
  if (op == '*') return (0.5, 1.5);
  if (min != null && max != null && (max - min).abs() > 1e-6) {
    final span = (max - min) * 0.25;
    if (op == '=') return (min, max);
    return (0.0, _niceStep(span));
  }
  final mag = math.max(10.0, (current ?? 0.0).abs() * 0.25);
  return (0.0, _niceStep(mag));
}

double _niceStep(double v) {
  if (v <= 0 || !v.isFinite) return 1.0;
  if (v >= 10) return v.roundToDouble();
  if (v >= 1) return (v * 10).roundToDouble() / 10;
  return (v * 100).roundToDouble() / 100;
}

/// Builds the default signal presets for [prop], with audio/layer refs tailored to the composition.
List<SignalPreset> signalPresetsFor({
  double? min,
  double? max,
  double? current,
  List<MacroLayerChoice> layers = const [],
}) {
  final (lo, hi) = defaultSignalRange(min: min, max: max, current: current);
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
  ];
  for (final other in layers.take(4)) {
    presets.add((
      id: 'ref-${other.id}',
      label: 'Ref · ${other.name} (x)',
      op: '+',
      source: 'ref',
      args: ['${other.id}', 'x', '0', '100'],
      lo: lo,
      hi: hi,
    ));
  }
  return presets;
}
