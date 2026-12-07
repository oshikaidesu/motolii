// Parser, formatter, and serializer for Motolii's per-layer `signals` word property.
import 'package:motolii/widgets/path_morph_shapes.dart'
    show PathMorphShape, WavyRailKind;

/// Source category of one signal pipe line in `signals`.
enum SignalSourceKind { beat, solved, wave, audio, field }

/// Parsed representation of one line inside a layer's `signals` property.
///
/// Engine syntax (see `engine/document/evaluate/value_at.cpp`):
/// - Numeric:  `[!]prop op outLo outHi source args...`
/// - Discrete: `[!]prop @ tag1|tag2|... source args...`
class SignalPipeSpec {
  const SignalPipeSpec({
    required this.prop,
    required this.op,
    required this.outLo,
    required this.outHi,
    required this.source,
    required this.args,
    this.muted = false,
    this.discreteTags = const [],
  });

  final String prop;
  final String op; // '+', '*', '=', '@'
  final double outLo;
  final double outHi;
  final SignalSourceKind source;
  final List<String> args;
  final bool muted;
  final List<String> discreteTags;

  bool get isDiscrete => op == '@';

  PathMorphShape get badgeShape {
    if (isDiscrete) return PathMorphShape.scallopCookie;
    return switch (source) {
      SignalSourceKind.beat => PathMorphShape.bloatFlower,
      SignalSourceKind.wave => PathMorphShape.bloatFlower,
      SignalSourceKind.solved => PathMorphShape.scallopCookie,
      SignalSourceKind.audio => PathMorphShape.bloatFlower,
      SignalSourceKind.field => PathMorphShape.wavyBus,
    };
  }

  WavyRailKind get railKind {
    if (isDiscrete) return WavyRailKind.step;
    return switch (source) {
      SignalSourceKind.beat => WavyRailKind.pulse,
      SignalSourceKind.solved => WavyRailKind.zigzag,
      SignalSourceKind.wave => WavyRailKind.wave,
      SignalSourceKind.audio => WavyRailKind.pulse,
      SignalSourceKind.field => WavyRailKind.wave,
    };
  }

  /// Short pro-dense pill caption shown inside a ParameterTile (e.g. `♩ 1/8`, `← Ball · Speed`, `↻ 1/8`).
  String pillLabel({Map<int, String> layerNames = const {}}) {
    if (isDiscrete) {
      if (source == SignalSourceKind.beat && args.length >= 2) {
        return '↻ ${_formatBeatDiv(args[1])}';
      }
      return '↻${discreteTags.length}';
    }
    switch (source) {
      case SignalSourceKind.beat:
        final div = args.length >= 2 ? _formatBeatDiv(args[1]) : '1/4';
        return '♩ $div';
      case SignalSourceKind.solved:
        final lid = args.isNotEmpty ? int.tryParse(args[0]) : null;
        final who = lid != null ? (layerNames[lid] ?? 'L$lid') : 'Layer';
        final metric = args.length >= 2 ? _metricShort(args[1]) : 'Val';
        return '← $who · $metric';
      case SignalSourceKind.wave:
        final shape = args.isNotEmpty ? _titleWord(args[0]) : 'Sin';
        final freq = args.length >= 2 ? '${args[1]}Hz' : '1Hz';
        return '~ $shape $freq';
      case SignalSourceKind.audio:
        final band = args.length >= 2 ? _titleWord(args[1]) : 'Level';
        return '♪ $band';
      case SignalSourceKind.field:
        final name = args.isNotEmpty ? args[0] : 'Bus';
        return '◈ $name';
    }
  }

  String toLine() {
    final prefix = muted ? '!' : '';
    final src = switch (source) {
      SignalSourceKind.beat => 'beat',
      SignalSourceKind.solved => 'solved',
      SignalSourceKind.wave => 'wave',
      SignalSourceKind.audio => 'audio',
      SignalSourceKind.field => 'field',
    };
    final tail = args.isEmpty ? '' : ' ${args.join(' ')}';
    if (isDiscrete) {
      final tags = discreteTags.isEmpty ? 'a|b' : discreteTags.join('|');
      return '$prefix$prop @ $tags $src$tail';
    }
    return '$prefix$prop $op ${_fmtNum(outLo)} ${_fmtNum(outHi)} $src$tail';
  }

  SignalPipeSpec copyWith({
    String? prop,
    String? op,
    double? outLo,
    double? outHi,
    SignalSourceKind? source,
    List<String>? args,
    bool? muted,
    List<String>? discreteTags,
  }) => SignalPipeSpec(
    prop: prop ?? this.prop,
    op: op ?? this.op,
    outLo: outLo ?? this.outLo,
    outHi: outHi ?? this.outHi,
    source: source ?? this.source,
    args: args ?? this.args,
    muted: muted ?? this.muted,
    discreteTags: discreteTags ?? this.discreteTags,
  );
}

/// Parses all signal lines from a layer's `signals` string.
List<SignalPipeSpec> parseSignalPipes(String raw) {
  final out = <SignalPipeSpec>[];
  for (final rawLine in raw.split('\n')) {
    final line = rawLine.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    final muted = line.startsWith('!');
    final body = muted ? line.substring(1).trim() : line;
    final toks = body.split(RegExp(r'\s+'));
    if (toks.length < 4) continue;
    final prop = toks[0];
    final op = toks[1];
    if (op == '@') {
      final tags = toks[2].split('|').where((s) => s.isNotEmpty).toList();
      final src = _parseSource(toks[3]);
      if (src == null) continue;
      out.add(
        SignalPipeSpec(
          prop: prop,
          op: '@',
          outLo: 0,
          outHi: 1,
          source: src,
          args: toks.length > 4 ? toks.sublist(4) : const [],
          muted: muted,
          discreteTags: tags,
        ),
      );
      continue;
    }
    if (toks.length < 5) continue;
    final lo = double.tryParse(toks[2]);
    final hi = double.tryParse(toks[3]);
    final src = _parseSource(toks[4]);
    if (lo == null || hi == null || src == null) continue;
    out.add(
      SignalPipeSpec(
        prop: prop,
        op: (op == '+' || op == '*' || op == '=') ? op : '+',
        outLo: lo,
        outHi: hi,
        source: src,
        args: toks.length > 5 ? toks.sublist(5) : const [],
        muted: muted,
      ),
    );
  }
  return out;
}

/// Replaces or inserts the pipe for [spec.prop] inside [raw] `signals` text.
String upsertSignalPipe(String raw, SignalPipeSpec spec) {
  final list = parseSignalPipes(raw);
  final idx = list.indexWhere((e) => e.prop == spec.prop);
  if (idx >= 0) {
    list[idx] = spec;
  } else {
    list.add(spec);
  }
  return [for (final p in list) p.toLine()].join('\n');
}

/// Removes the pipe targeting [prop] from [raw] `signals` text.
String removeSignalPipe(String raw, String prop) {
  final list = parseSignalPipes(raw)..removeWhere((e) => e.prop == prop);
  return [for (final p in list) p.toLine()].join('\n');
}

/// Returns the first pipe driving [prop], or null.
SignalPipeSpec? signalPipeFor(String raw, String prop) {
  for (final p in parseSignalPipes(raw)) {
    if (p.prop == prop) return p;
  }
  return null;
}

/// Builds a concise 1-line Bitwig-style `IN ← ... · BUF · ... · OUT → ...` summary.
/// Returns empty string when nothing is connected so resting cards keep 0px overhead.
String buildLayerFlowSummary({
  required String signalsRaw,
  String temporalMode = '',
  String depositField = '',
  bool depositHide = false,
  Map<int, String> layerNames = const {},
}) {
  final pipes = parseSignalPipes(signalsRaw);
  final ins = <String>[];
  for (final p in pipes) {
    final raw = p.pillLabel(layerNames: layerNames);
    // Strip leading `← ` so `IN ←` never shows a duplicate arrow.
    final clean = raw.startsWith('← ') ? raw.substring(2) : raw;
    if (!ins.contains(clean)) ins.add(clean);
    if (ins.length >= 2) break;
  }
  final extra = pipes.length > ins.length
      ? ' +${pipes.length - ins.length}'
      : '';
  final parts = <String>[];
  if (ins.isNotEmpty) parts.add('IN ← ${ins.join(', ')}$extra');
  if (temporalMode.isNotEmpty && temporalMode != 'none') {
    parts.add('BUF · ${_titleWord(temporalMode)}');
  }
  if (depositField.isNotEmpty) {
    parts.add(
      'OUT → ${depositHide ? '$depositField (Bus Only)' : depositField}',
    );
  }
  return parts.join('   ');
}

SignalSourceKind? _parseSource(String tok) => switch (tok) {
  'beat' => SignalSourceKind.beat,
  'solved' || 'ref' => SignalSourceKind.solved,
  'wave' => SignalSourceKind.wave,
  'audio' || 'midi' || 'lipsync' => SignalSourceKind.audio,
  'field' => SignalSourceKind.field,
  _ => null,
};

String _formatBeatDiv(String raw) {
  final v = double.tryParse(raw);
  if (v == null || v <= 0) return raw;
  if ((v - 0.25).abs() < 1e-3) return '1/16';
  if ((v - 0.5).abs() < 1e-3) return '1/8';
  if ((v - 1.0).abs() < 1e-3) return '1/4';
  if ((v - 2.0).abs() < 1e-3) return '1/2';
  if ((v - 4.0).abs() < 1e-3) return '1 Bar';
  return '${_fmtNum(v)}b';
}

String _metricShort(String metric) => switch (metric) {
  'world_x' => 'World X',
  'world_y' => 'World Y',
  'world_z' => 'World Z',
  'box_w' => 'Width',
  'box_h' => 'Height',
  'box_right' => 'Right',
  'box_top' => 'Top',
  'speed' => 'Speed',
  'accel' => 'Accel',
  'angle' => 'Angle',
  'impact' => 'Impact',
  'omega' => 'Spin',
  _ => _titleWord(metric),
};

String _titleWord(String s) =>
    s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';

String _fmtNum(double v) {
  if (v == v.roundToDouble()) return v.toInt().toString();
  return v.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
}
