// Declarative document mutation ops (`PanelOp`, `PanelKeySpec`) and shared QuickJS RPC envelope decoding.
import 'dart:convert';

/// Returns [raw] as a finite [double], or null when absent or non-finite (`NaN`/`Infinity`).
double? finiteDouble(Object? raw) {
  if (raw is! num) return null;
  final v = raw.toDouble();
  return v.isFinite ? v : null;
}

/// Returns [raw] as a finite [double], falling back to [fallback].
double finiteNum(Object? raw, [double fallback = 0.0]) =>
    finiteDouble(raw) ?? fallback;

/// Returns [raw] truncated to an [int] only when finite, else null.
int? finiteIntOpt(Object? raw) {
  final v = finiteDouble(raw);
  return v?.toInt();
}

/// Returns [raw] as a finite [int], clamped to optional [min]/[max], falling back to [fallback].
int finiteInt(Object? raw, int fallback, {int? min, int? max}) {
  var v = finiteIntOpt(raw) ?? fallback;
  if (min != null && v < min) v = min;
  if (max != null && v > max) v = max;
  return v;
}

/// Normalizes an optional `[min, max]` pair so both are finite and `min <= max`.
(double?, double?) normalizeMinMax(Object? rawMin, Object? rawMax) {
  final lo = finiteDouble(rawMin);
  final hi = finiteDouble(rawMax);
  if (lo != null && hi != null && lo > hi) return (hi, lo);
  return (lo, hi);
}

/// Clamps an optional height to a positive finite range, or returns null when absent/non-finite.
double? positiveHeight(Object? raw, {double min = 1.0, double max = 2000.0}) {
  final v = finiteDouble(raw);
  return v?.clamp(min, max).toDouble();
}

/// Decodes a standard `{ "ok": true, ... }` QuickJS panel/card RPC JSON envelope.
({Map<Object?, Object?>? body, String? error}) decodePanelRpcEnvelope(
  String rawJson, {
  required String invalidMessage,
  required String failedMessage,
  required String parseErrorPrefix,
}) {
  try {
    final decoded = jsonDecode(rawJson);
    if (decoded is! Map) {
      return (body: null, error: invalidMessage);
    }
    if (decoded['ok'] != true) {
      return (body: null, error: decoded['error']?.toString() ?? failedMessage);
    }
    return (body: decoded, error: null);
  } catch (e) {
    return (body: null, error: '$parseErrorPrefix: $e');
  }
}

/// One keyframe entry inside a compact `add` / `group` [PanelOp].
class PanelKeySpec {
  const PanelKeySpec({
    required this.name,
    required this.at,
    required this.value,
    this.ease = '',
  });

  final String name;
  final double at;
  final double value;
  final String ease;

  static PanelKeySpec? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final name = (raw['name'] ?? raw['prop'])?.toString() ?? '';
    final atD = finiteDouble(raw['at'] ?? raw['t'] ?? raw['time']);
    final valD = finiteDouble(raw['value'] ?? raw['val']);
    if (name.isEmpty || atD == null || valD == null) return null;
    return PanelKeySpec(
      name: name,
      at: atD,
      value: valD,
      ease: raw['ease']?.toString() ?? '',
    );
  }
}

/// One document mutation returned by a custom tab's `onAction(action, ctx)` or MCP `apply_ops`.
class PanelOp {
  const PanelOp({
    required this.op,
    this.layer = 0,
    this.name = '',
    this.word = '',
    this.svg = '',
    this.kind = '',
    this.file = '',
    this.ease = '',
    this.mode = '',
    this.value,
    this.at,
    this.x,
    this.y,
    this.layers = const [],
    this.setMap = const {},
    this.sayMap = const {},
    this.fxFiles = const [],
    this.keys = const [],
    this.raiseBy,
    this.place = '',
    this.behindLayer,
    this.aboveLayer,
    this.stagger = 0,
    this.children = const [],
  });

  final String op;
  final int layer;
  final String name;
  final String word;
  final String svg;
  final String kind;
  final String file;
  final String ease;
  final String mode;
  final double? value;
  final double? at;
  final double? x;
  final double? y;
  final List<int> layers;
  final Map<String, double> setMap;
  final Map<String, String> sayMap;
  final List<String> fxFiles;
  final List<PanelKeySpec> keys;
  final double? raiseBy;
  final String place;
  final int? behindLayer;
  final int? aboveLayer;
  final double stagger;
  final List<PanelOp> children;

  PanelOp copyWith({
    String? op,
    int? layer,
    String? name,
    String? word,
    String? svg,
    String? kind,
    String? file,
    String? ease,
    String? mode,
    double? value,
    bool clearValue = false,
    double? at,
    double? x,
    double? y,
    List<int>? layers,
    Map<String, double>? setMap,
    Map<String, String>? sayMap,
    List<String>? fxFiles,
    List<PanelKeySpec>? keys,
    double? raiseBy,
    String? place,
    int? behindLayer,
    int? aboveLayer,
    double? stagger,
    List<PanelOp>? children,
  }) => PanelOp(
    op: op ?? this.op,
    layer: layer ?? this.layer,
    name: name ?? this.name,
    word: word ?? this.word,
    svg: svg ?? this.svg,
    kind: kind ?? this.kind,
    file: file ?? this.file,
    ease: ease ?? this.ease,
    mode: mode ?? this.mode,
    value: clearValue ? null : (value ?? this.value),
    at: at ?? this.at,
    x: x ?? this.x,
    y: y ?? this.y,
    layers: layers ?? this.layers,
    setMap: setMap ?? this.setMap,
    sayMap: sayMap ?? this.sayMap,
    fxFiles: fxFiles ?? this.fxFiles,
    keys: keys ?? this.keys,
    raiseBy: raiseBy ?? this.raiseBy,
    place: place ?? this.place,
    behindLayer: behindLayer ?? this.behindLayer,
    aboveLayer: aboveLayer ?? this.aboveLayer,
    stagger: stagger ?? this.stagger,
    children: children ?? this.children,
  );

  static const _reservedOpKeys = {
    'op',
    'layer',
    'name',
    'word',
    'svg',
    'value',
    'kind',
    'file',
    'shape',
    'subtype',
    'type',
    'src',
    'ease',
    'mode',
    'at',
    'x',
    'y',
    'layers',
    'stagger',
    'props',
    'set',
    'say',
    'fx',
    'keys',
    'raise',
    'place',
    'stack',
    'behind',
    'above',
    'inFrontOf',
    'children',
  };

  static PanelOp? fromJson(Object? raw, {String defaultOp = ''}) {
    if (raw is! Map) return null;
    var op = raw['op']?.toString().trim() ?? '';
    var kind = raw['kind']?.toString().trim() ?? '';
    if (op == 'add' && kind == 'group') {
      op = 'group';
      kind = '';
    }
    if (op.isEmpty) {
      if (defaultOp.isNotEmpty) {
        op = defaultOp;
      } else if (raw['svg'] is String) {
        op = 'import_svg';
      } else if (kind == 'group' || raw['children'] is List) {
        op = 'group';
        if (kind == 'group') kind = '';
      } else if (kind.isNotEmpty ||
          raw['file'] != null ||
          raw['shape'] != null ||
          raw['text'] != null) {
        op = 'add';
      } else if ((raw['layer'] is num || raw['layers'] is List) &&
          (raw['props'] is Map ||
              raw['set'] is Map ||
              raw['say'] is Map ||
              raw['keys'] is List ||
              raw['raise'] is num)) {
        op = 'update';
      }
    }
    if (op.isEmpty) return null;
    final rawWord = raw['word'];
    final rawVal = raw['value'];
    final setMap = <String, double>{};
    final sayMap = <String, String>{};
    void ingestEntry(String k, Object? v) {
      if (v is num) {
        if (v.isFinite) setMap[k] = v.toDouble();
      } else if (v is bool) {
        setMap[k] = v ? 1.0 : 0.0;
      } else if (v != null) {
        sayMap[k] = v.toString();
      }
    }

    void ingestPropMap(Object? rawMap) {
      if (rawMap is! Map) return;
      for (final e in rawMap.entries) {
        ingestEntry(e.key.toString(), e.value);
      }
    }

    // Absorb top-level layer properties on compact ops so callers do not need nested `props`.
    final isCompact = op == 'add' || op == 'group' || op == 'update';
    if (isCompact) {
      for (final e in raw.entries) {
        final k = e.key.toString();
        if (k == 'x' || k == 'y') {
          ingestEntry(k, e.value);
        } else if (!_reservedOpKeys.contains(k)) {
          ingestEntry(k, e.value);
        }
      }
    }

    ingestPropMap(raw['props']);
    ingestPropMap(raw['set']);
    if (raw['say'] is Map) {
      for (final e in (raw['say'] as Map).entries) {
        if (e.value != null) sayMap[e.key.toString()] = e.value.toString();
      }
    }
    var file =
        (raw['file'] ??
                raw['subtype'] ??
                raw['src'] ??
                (op == 'add' ? raw['shape'] ?? raw['type'] : null))
            ?.toString() ??
        '';
    if (file.isEmpty && kind == 'text' && raw['font'] is String) {
      file = raw['font'] as String;
      sayMap.remove('font');
    }
    if (op == 'add' && file.isEmpty && (sayMap['file']?.isNotEmpty ?? false)) {
      file = sayMap['file']!;
    }
    final fxFiles = <String>[];
    final rawFx = raw['fx'];
    if (rawFx is String && rawFx.trim().isNotEmpty) {
      fxFiles.add(rawFx.trim());
    } else if (rawFx is List) {
      for (final f in rawFx) {
        final s = f?.toString().trim() ?? '';
        if (s.isNotEmpty) fxFiles.add(s);
      }
    }
    final keys = <PanelKeySpec>[
      if (raw['keys'] is List)
        for (final k in raw['keys'] as List) ?PanelKeySpec.fromJson(k),
    ];
    final children = <PanelOp>[
      if (raw['children'] is List)
        for (final c in raw['children'] as List)
          ?PanelOp.fromJson(c, defaultOp: 'add'),
    ];
    return PanelOp(
      op: op,
      layer: finiteInt(raw['layer'], 0),
      name: raw['name']?.toString() ?? '',
      word: rawWord != null
          ? rawWord.toString()
          : (rawVal is String ? rawVal : ''),
      svg: raw['svg']?.toString() ?? '',
      kind: kind,
      file: file,
      ease: raw['ease']?.toString() ?? '',
      mode: raw['mode']?.toString() ?? '',
      value: finiteDouble(rawVal),
      at: finiteDouble(raw['at']),
      x: finiteDouble(raw['x']),
      y: finiteDouble(raw['y']),
      layers: [
        if (raw['layers'] is List)
          for (final l in raw['layers'] as List) ?finiteIntOpt(l),
      ],
      setMap: setMap,
      sayMap: sayMap,
      fxFiles: fxFiles,
      keys: keys,
      raiseBy: finiteDouble(raw['raise']),
      place:
          (raw['place'] ?? raw['stack'])?.toString().trim().toLowerCase() ?? '',
      behindLayer: finiteIntOpt(raw['behind']),
      aboveLayer: finiteIntOpt(raw['above'] ?? raw['inFrontOf']),
      stagger: finiteNum(raw['stagger'], 0.0),
      children: children,
    );
  }
}

/// Parses a JSON array of [PanelOp]s or `{ "ops": [...] }` (used by ACP agents).
({List<PanelOp> ops, String? notice, String? error}) parsePanelOpsJson(
  String rawJson,
) {
  try {
    final decoded = jsonDecode(rawJson);
    final List<Object?>? list = decoded is List
        ? decoded
        : (decoded is Map && decoded['ops'] is List
              ? decoded['ops'] as List
              : null);
    if (list == null) {
      return (
        ops: const [],
        notice: null,
        error: 'ops.json must be a JSON array or {"ops": [...]}',
      );
    }
    return (
      ops: [for (final item in list) ?PanelOp.fromJson(item)],
      notice: decoded is Map ? decoded['notice']?.toString() : null,
      error: null,
    );
  } catch (e) {
    return (ops: const [], notice: null, error: 'ops.json parse error: $e');
  }
}
