// Single source of truth for Motolii's engine layer properties (derived from
// engine/document/kinds.h): powers MCP instructions, unified `props` routing,
// CSS/AE/Figma alias normalization, and 0ms pre-flight validation with suggestions.
import 'dart:convert' show jsonDecode;

import 'package:motolii/bridge/motolii.dart' show Motolii;
import 'package:motolii/widgets/custom_ui/panel_node.dart'
    show PanelKeySpec, PanelOp;
import 'package:motolii/workspace/state/mcp/motolii_ops_schema_data.dart'
    show motoliiEngineSchemaJson;

/// Metadata for one Motolii engine layer/stage property.
class MotoliiPropSpec {
  const MotoliiPropSpec(
    this.name, {
    required this.isWord,
    required this.kinds,
    this.low,
    this.high,
    this.keyframeable = false,
    this.enumWords,
    this.note = '',
  });

  final String name;
  final bool isWord;
  final Set<String> kinds;
  final double? low;
  final double? high;
  final bool keyframeable;
  final Set<String>? enumWords;
  final String note;
}

/// Valid `op` names accepted by `apply_ops`.
const motoliiValidOps = {
  'group',
  'import_svg',
  'add',
  'update',
  'set',
  'say',
  'raise',
  'key',
  'unkey',
  'duplicate',
  'mark',
  'unmark',
  'fx',
  'pivot',
  'explode',
  'outline',
  'remove',
  'create',
  'relate',
  'psd',
  'select',
  'time',
  'play',
  'undo',
  'redo',
  'reload_shelves',
  'open_panel',
  'later',
  'preset_save',
  'preset_delete',
};

const motoliiValidBehaviours = {
  'oscillator',
  'noise',
  'random',
  'stagger',
  'relate',
};

/// Valid built-in light subtypes for `add(kind: "light", file: ...)`.
const motoliiValidLights = {'sun', 'point', 'spot'};

const _fallbackValidKinds = {
  'shape',
  'text',
  'image',
  'solid',
  'video',
  'sound',
  'camera',
  'light',
  'environment',
  'behaviour',
};

const _fallbackValidShapes = {
  'rect',
  'circle',
  'polygon',
  'star',
  'line',
  'null',
  'ring',
  'arc',
  'arrow',
  'squircle',
  'cog',
  'path',
  'spiral',
  'chamfer',
  'wave',
};

const _fallbackValidSolids = {'ring', 'gem', 'cube', 'ball', 'sketch'};

const _colorWordProps = {
  'fill',
  'stroke',
  'background',
  'bevel_color',
  'side_color',
  'back_color',
  'copy_fill',
};

const _propNotes = <String, String>{
  'round': 'fraction of shorter side (0..0.5)',
  'align': '0=left, 0.5=center, 1=right',
  'letter_spacing': 'thousandths of em (e.g. -20 tight, 80 wide)',
  'line_spacing': 'line-height multiplier (default 1.2)',
};

typedef _ParsedEngineSchema = ({
  Map<String, MotoliiPropSpec> props,
  Set<String> kinds,
  Set<String> shapes,
  Set<String> solids,
});

String? _loadedSchemaSource;
_ParsedEngineSchema? _cachedSchema;

Set<String> _splitWords(Object? raw) => raw is String
    ? raw.split(' ').where((s) => s.isNotEmpty).toSet()
    : const <String>{};

_ParsedEngineSchema? _tryParseEngineSchemaJson(String raw) {
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return null;
    final entries = decoded['props'];
    if (entries is! List) return null;
    final out = <String, MotoliiPropSpec>{};
    Set<String> shapes = const {};
    for (final item in entries) {
      if (item is! Map) continue;
      final name = item['name'];
      final kindsRaw = item['kinds'];
      final isWord = item['word'];
      if (name is! String ||
          name.isEmpty ||
          kindsRaw is! String ||
          isWord is! bool) {
        continue;
      }
      final kinds = _splitWords(kindsRaw);
      final wordsRaw = _splitWords(item['words']);
      final words = wordsRaw.isNotEmpty ? wordsRaw : null;
      if (name == 'shape' && kinds.contains('shape') && words != null) {
        shapes = words;
      }
      final lowRaw = item['low'];
      final highRaw = item['high'];
      final low = lowRaw is num && lowRaw.isFinite ? lowRaw.toDouble() : null;
      final high = highRaw is num && highRaw.isFinite
          ? highRaw.toDouble()
          : null;
      final moves = item['moves'] == true;
      final prev = out[name];
      if (prev == null) {
        out[name] = MotoliiPropSpec(
          name,
          isWord: isWord,
          kinds: kinds,
          low: low,
          high: high,
          keyframeable: moves,
          enumWords: name == 'shape' ? null : words,
          note: _propNotes[name] ?? '',
        );
      } else {
        // Merge multi-kind entries from kinds.h (shape, offset, stagger).
        final mergedWords =
            (name == 'shape' || prev.enumWords == null || words == null)
            ? null
            : {...prev.enumWords!, ...words};
        out[name] = MotoliiPropSpec(
          name,
          isWord: prev.isWord && isWord,
          kinds: {...prev.kinds, ...kinds},
          low: prev.low == null
              ? low
              : (low == null ? prev.low : (low < prev.low! ? low : prev.low)),
          high: prev.high == null
              ? high
              : (high == null
                    ? prev.high
                    : (high > prev.high! ? high : prev.high)),
          keyframeable: prev.keyframeable || moves,
          enumWords: mergedWords,
          note: prev.note,
        );
      }
    }
    if (out.isEmpty) return null;
    final parsedKinds = _splitWords(decoded['kinds']);
    final parsedSolids = _splitWords(decoded['solids']);
    return (
      props: out,
      kinds: parsedKinds.isNotEmpty
          ? {...parsedKinds, 'sound', 'behaviour'}
          : _fallbackValidKinds,
      shapes: shapes.isNotEmpty ? shapes : _fallbackValidShapes,
      solids: parsedSolids.isNotEmpty ? parsedSolids : _fallbackValidSolids,
    );
  } catch (_) {
    return null;
  }
}

_ParsedEngineSchema _loadEngineSchema() {
  final src = Motolii.liveSchemaJson ?? motoliiEngineSchemaJson;
  if (_cachedSchema == null || _loadedSchemaSource != src) {
    _cachedSchema =
        _tryParseEngineSchemaJson(src) ??
        _tryParseEngineSchemaJson(motoliiEngineSchemaJson) ??
        (
          props: const <String, MotoliiPropSpec>{},
          kinds: _fallbackValidKinds,
          shapes: _fallbackValidShapes,
          solids: _fallbackValidSolids,
        );
    _loadedSchemaSource = src;
  }
  return _cachedSchema!;
}

/// Valid `kind` values for `add`, derived directly from C++ `kinds.h`.
Set<String> get motoliiValidKinds => _loadEngineSchema().kinds;

/// Valid built-in shape subtypes for `add(kind: "shape", file: ...)`, derived from C++ `kinds.h`.
Set<String> get motoliiValidShapes => _loadEngineSchema().shapes;

/// Valid built-in solid subtypes for `add(kind: "solid", file: ...)`, derived from C++ `kinds.h`.
Set<String> get motoliiValidSolids => _loadEngineSchema().solids;

/// Canonical engine properties loaded directly from C++ `kinds.h`
/// (`motolii_schema_json()` at runtime, generated snapshot for headless tests).
Map<String, MotoliiPropSpec> get motoliiPropSpecs => _loadEngineSchema().props;

/// Common CSS / Figma / After Effects / camelCase aliases normalized cleanly.
const _propAliases = <String, String>{
  'tracking': 'letter_spacing',
  'letterSpacing': 'letter_spacing',
  'leading': 'line_spacing',
  'lineHeight': 'line_spacing',
  'line_height': 'line_spacing',
  'lineSpacing': 'line_spacing',
  'fontSize': 'size',
  'font_size': 'size',
  'strokeWidth': 'stroke_width',
  'strokeAlign': 'stroke_align',
  'scaleX': 'scale_x',
  'scaleY': 'scale_y',
  'scaleZ': 'scale_z',
  'rotateX': 'rotate_x',
  'rotateY': 'rotate_y',
  'rotation': 'rotate',
  'angle': 'rotate',
  'anchorX': 'anchor_x',
  'anchorY': 'anchor_y',
  'anchorZ': 'anchor_z',
  'trimBegin': 'trim_begin',
  'trimStart': 'trim_begin',
  'trim_start': 'trim_begin',
  'trimEnd': 'trim',
  'trim_end': 'trim',
  'trimOffset': 'trim_offset',
  'wrapAt': 'wrap_at',
  'cornerRadius': 'round',
  'borderRadius': 'round',
  'radius': 'round',
  'blendMode': 'blend',
  'blend_mode': 'blend',
  'dashGap': 'dash_gap',
  'dashOffset': 'dash_offset',
  'headSize': 'head_size',
  'headShape': 'head_shape',
  'headStart': 'head_start',
  'textAlign': 'align',
  'text_align': 'align',
  'color': 'fill',
  'bg': 'background',
};

/// Dynamic engine props (script params `js_*`, relation links `*_by`, stacked
/// stroke/operator ids `<hex>:stroke_width`) pass through without strict lookup.
bool isDynamicEngineProp(String name) {
  if (name.startsWith('js_') || name.endsWith('_by')) return true;
  final colon = name.indexOf(':');
  if (colon > 0 && colon < name.length - 1) {
    final suffix = name.substring(colon + 1);
    return motoliiPropSpecs.containsKey(suffix) || suffix.startsWith('js_');
  }
  return false;
}

/// Maps CSS/AE/Figma/camelCase aliases to canonical Motolii engine property names.
String canonicalPropName(String raw, {String? layerKind}) {
  if (motoliiPropSpecs.containsKey(raw) || isDynamicEngineProp(raw)) return raw;
  if (raw.endsWith('_loop') && raw.length > 5 && raw != 'time_remap_loop') {
    final base = canonicalPropName(
      raw.substring(0, raw.length - 5),
      layerKind: layerKind,
    );
    return '${base}_loop';
  }
  if (layerKind == 'text' &&
      (raw == 'font' || raw == 'fontFile' || raw == 'font_file')) {
    return 'file';
  }
  if (_propAliases[raw] case final hit?) return hit;
  // Fall back to lower-cased snake_case check (e.g. `StrokeWidth` -> `stroke_width`).
  final snake = raw
      .replaceAllMapped(RegExp(r'([a-z0-9])([A-Z])'), (m) => '${m[1]}_${m[2]}')
      .toLowerCase();
  if (motoliiPropSpecs.containsKey(snake)) return snake;
  return _propAliases[snake] ?? raw;
}

const _namedCssColors = <String, String>{
  'white': 'ffffff',
  'black': '000000',
  'red': 'ff0000',
  'green': '008000',
  'lime': '00ff00',
  'blue': '0000ff',
  'yellow': 'ffff00',
  'cyan': '00ffff',
  'magenta': 'ff00ff',
  'gray': '808080',
  'grey': '808080',
  'orange': 'ffa500',
};

const _flagNumericProps = {
  'keyed',
  'clip',
  'visible',
  'solo',
  'lock',
  'shadows',
  'clip_invert',
};

/// Normalizes a color property word: strips `#`, expands 3-digit CSS hex (`#fff` -> `ffffff`),
/// resolves common CSS color names (`white`, `black`, ...), and maps `transparent` on `fill` to `"none"`.
String normalizePropWord(String canonicalName, String rawWord) {
  final trimmed = rawWord.trim();
  final lower = trimmed.toLowerCase();
  if (canonicalName == 'fill' && lower == 'transparent') {
    return 'none';
  }
  if ((canonicalName == 'stroke' || canonicalName.endsWith(':stroke')) &&
      (lower == 'none' || lower == 'transparent')) {
    return '';
  }
  final isColor =
      _colorWordProps.contains(canonicalName) ||
      canonicalName.endsWith(':stroke');
  if (!isColor) return rawWord;
  if (_namedCssColors[lower] case final named?) return named;
  final tokens = trimmed.split(RegExp(r'\s+'));
  final out = <String>[];
  for (final tok in tokens) {
    if (tok.isEmpty) continue;
    final tLower = tok.toLowerCase();
    if (_namedCssColors[tLower] case final n?) {
      out.add(n);
      continue;
    }
    final hex3 = RegExp(r'^#?([0-9a-fA-F])([0-9a-fA-F])([0-9a-fA-F])$')
        .firstMatch(tok);
    if (hex3 != null) {
      out.add('${hex3[1]}${hex3[1]}${hex3[2]}${hex3[2]}${hex3[3]}${hex3[3]}');
      continue;
    }
    final hex6 = RegExp(r'^#([0-9a-fA-F]{6})(@.*)?$').firstMatch(tok);
    if (hex6 != null) {
      out.add('${hex6[1]}${hex6[2] ?? ''}');
      continue;
    }
    out.add(tok);
  }
  return out.isEmpty ? rawWord : out.join(' ');
}

String _inferKindFromFile(String file) {
  final f = file.trim();
  if (f.isEmpty) return '';
  if (motoliiValidShapes.contains(f) || f == 'ellipse' || f == 'oval') {
    return 'shape';
  }
  if (motoliiValidSolids.contains(f)) return 'solid';
  if (motoliiValidLights.contains(f)) return 'light';
  final lower = f.toLowerCase();
  if (RegExp(r'\.(ttf|otf|ttc|woff2)$').hasMatch(lower)) return 'text';
  if (RegExp(r'\.(svg|png|jpg|jpeg|webp|gif|json|lot|mid|js)$')
      .hasMatch(lower)) {
    return 'image';
  }
  if (RegExp(r'\.(glb|gltf|ply)$').hasMatch(lower)) return 'solid';
  if (RegExp(r'\.(mp4|mov|m4v|webm|mkv)$').hasMatch(lower)) return 'video';
  if (RegExp(r'\.(mp3|wav|m4a|aac|flac|ogg|opus)$').hasMatch(lower)) {
    return 'sound';
  }
  if (RegExp(r'\.hdr$').hasMatch(lower)) return 'environment';
  return '';
}

String _capitalize(String s) =>
    s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';

String _defaultLayerName(
  String op,
  String kind,
  String file,
  Map<String, String> sayMap,
  int Function() nextGroupNum,
) {
  if (op == 'group') return 'Group ${nextGroupNum()}';
  if (kind == 'text') {
    final body = (sayMap['text'] ?? '').trim().split('\n').first.trim();
    if (body.isNotEmpty) {
      return body.length <= 24 ? body : '${body.substring(0, 24)}…';
    }
    return 'Text';
  }
  if (kind == 'shape') {
    return file.isNotEmpty ? _capitalize(file) : 'Rect';
  }
  if (kind == 'solid') {
    if (file.contains('/') || file.contains('.')) {
      final base = file.split(RegExp(r'[/\\]')).last;
      return base.replaceAll(RegExp(r'\.[^.]+$'), '');
    }
    return file.isNotEmpty ? _capitalize(file) : 'Cube';
  }
  if (kind == 'light') {
    return file.isNotEmpty ? '${_capitalize(file)} Light' : 'Sun Light';
  }
  if (kind == 'camera') return 'Camera';
  if (kind == 'environment') return 'Environment';
  if (file.isNotEmpty) {
    final base = file.split(RegExp(r'[/\\]')).last;
    final stem = base.replaceAll(RegExp(r'\.[^.]+$'), '');
    if (stem.isNotEmpty) return stem;
  }
  return kind.isNotEmpty ? _capitalize(kind) : 'Layer';
}

double? parseAlignWord(String raw) => switch (raw.trim().toLowerCase()) {
  'left' || 'start' => 0.0,
  'center' || 'middle' => 0.5,
  'right' || 'end' => 1.0,
  final s => double.tryParse(s),
};

/// Result of pre-flight validation and Poka-Yoke normalization of an op batch.
typedef OpsValidationResult = ({
  List<PanelOp> ops,
  List<String> errors,
  List<String> normalized,
  List<String> warnings,
});

/// Validates and normalizes an entire `apply_ops` batch in <1ms before touching
/// the C++ engine, auto-filling safe defaults (default font, default shape/solid/light
/// subtype, default layer name, CSS colors/aliases) and returning actionable errors.
OpsValidationResult validateAndNormalizeOps(
  List<PanelOp> ops, {
  Map<int, String> existingLayerKinds = const {},
  String Function(String? requested)? resolveFont,
  bool Function(String path)? fileExists,
}) {
  final errors = <String>[];
  final normalized = <String>{};
  final warnings = <String>{};
  var unnamedGroups = 0;

  String? kindForLayer(int layer, String? fallback) {
    if (layer == 0) return 'stage';
    if (layer > 0) return existingLayerKinds[layer];
    return fallback;
  }

  void routeEntry({
    required String path,
    required String rawKey,
    required Object? rawValue,
    required String? layerKind,
    required Map<String, double> outSet,
    required Map<String, String> outSay,
  }) {
    final prop = canonicalPropName(rawKey, layerKind: layerKind);
    if (prop != rawKey) normalized.add('$rawKey->$prop');

    if (isDynamicEngineProp(prop)) {
      if (rawValue is num) {
        outSet[prop] = rawValue.toDouble();
      } else if (rawValue is bool) {
        outSet[prop] = rawValue ? 1.0 : 0.0;
      } else if (rawValue != null) {
        outSay[prop] = normalizePropWord(prop, rawValue.toString());
      }
      return;
    }

    // Native engine per-property keyframe loop mode (`<prop>_loop`: none|cycle|pingpong|offset).
    if (prop.endsWith('_loop') &&
        prop.length > 5 &&
        prop != 'time_remap_loop') {
      final base = prop.substring(0, prop.length - 5);
      final baseSpec = motoliiPropSpecs[base];
      if (baseSpec != null &&
          !baseSpec.isWord &&
          baseSpec.keyframeable &&
          (layerKind == null || baseSpec.kinds.contains(layerKind))) {
        final word = (rawValue?.toString() ?? '').trim().toLowerCase();
        const validLoops = {'none', 'cycle', 'pingpong', 'offset'};
        if (word.isNotEmpty && !validLoops.contains(word)) {
          errors.add(
            '$path.$prop: invalid loop mode "$word". Valid values: cycle, none, offset, pingpong.',
          );
          return;
        }
        outSay[prop] = word;
        return;
      }
    }

    final spec = motoliiPropSpecs[prop];
    if (spec == null) {
      final hint = _closestMatch(
        prop,
        layerKind == null
            ? motoliiPropSpecs.keys
            : motoliiPropSpecs.values
                  .where((s) => s.kinds.contains(layerKind))
                  .map((s) => s.name),
      );
      final suggest = hint != null ? ' Did you mean "$hint"?' : '';
      errors.add('$path.$rawKey: unknown property "$rawKey".$suggest');
      return;
    }

    if (layerKind != null && !spec.kinds.contains(layerKind)) {
      errors.add(
        '$path.$prop: property "$prop" is not valid on kind "$layerKind" '
        '(valid kinds: ${(spec.kinds.toList()..sort()).join(", ")}).',
      );
      return;
    }

    if (spec.isWord) {
      final rawStr = rawValue?.toString() ?? '';
      var word = normalizePropWord(prop, rawStr);
      // Guardrail: setting `file` on a text layer to empty/family/missing path
      // would roll back in C++ (`there is no such file`). Resolve it to a real font!
      if (prop == 'file' && layerKind == 'text' && resolveFont != null) {
        final resolved = resolveFont(word);
        if (resolved != word) {
          normalized.add('text.file:"$word"->"${resolved.split('/').last}"');
          word = resolved;
        }
      }
      if (word != rawStr) normalized.add('$prop:"$rawStr"->"$word"');
      if (spec.enumWords != null &&
          word.isNotEmpty &&
          !spec.enumWords!.contains(word)) {
        // Mirror C++ doc_knows compatibility exceptions (layer_edit.cpp).
        final behindRoomCompat = prop == 'behind' && word == 'room';
        final roomHdrFile =
            prop == 'room' && word.toLowerCase().endsWith('.hdr');
        if (!behindRoomCompat && !roomHdrFile) {
          final hint = _closestMatch(word, spec.enumWords!);
          final suggest = hint != null ? ' Did you mean "$hint"?' : '';
          errors.add(
            '$path.$prop: invalid value "$word".$suggest '
            'Valid values: ${(spec.enumWords!.toList()..sort()).join(", ")}.',
          );
          return;
        }
      }
      outSay[prop] = word;
    } else {
      double? numVal;
      if (rawValue is num) {
        numVal = rawValue.toDouble();
      } else if (rawValue is bool) {
        numVal = rawValue ? 1.0 : 0.0;
      } else if (rawValue is String) {
        if (prop == 'align') {
          numVal = parseAlignWord(rawValue);
          if (numVal != null) normalized.add('align:"$rawValue"->$numVal');
        } else {
          numVal = double.tryParse(rawValue.trim());
        }
      }
      if (numVal == null || numVal.isNaN || numVal.isInfinite) {
        errors.add(
          '$path.$prop: expected a number${spec.note.isNotEmpty ? " (${spec.note})" : ""}, got "$rawValue".',
        );
        return;
      }
      if (_flagNumericProps.contains(prop)) {
        final coerced = numVal > 0.5 ? 1.0 : 0.0;
        if (coerced != numVal) {
          normalized.add('$prop:$numVal->$coerced');
          numVal = coerced;
        }
      }
      if (prop == 'opacity' || prop == 'copy_opacity_end') {
        if (numVal > 1.0 && numVal <= 100.0) {
          final frac = double.parse((numVal / 100.0).toStringAsFixed(4));
          normalized.add('$prop:$numVal->$frac');
          numVal = frac;
        } else if (numVal < 0 && numVal > -1e-3) {
          numVal = 0.0;
        } else if (numVal > 1 && numVal < 1 + 1e-3) {
          numVal = 1.0;
        }
      }
      // Match C++ doc_knows (engine/document/edit/layer_edit.cpp): only non-finite
      // values, strict 0..1 opacity, and 0/1 boolean flags are hard errors.
      // Other slider ranges emit a warning without blocking valid expressions.
      const strictRangeProps = {
        'opacity',
        'copy_opacity_end',
        'visible',
        'clip_invert',
        'zigzag_smooth',
        'falloff_invert',
        'hanging',
        'shadows',
        'contact_shadows',
        'keyed',
        'mosh',
        'render_alpha',
      };
      if (!numVal.isFinite) {
        errors.add('$path.$prop: value must be finite.');
        return;
      }
      if ((spec.low != null && numVal < spec.low!) ||
          (spec.high != null && numVal > spec.high!)) {
        final msg =
            '$path.$prop: value $numVal is outside usual range [${spec.low}..${spec.high}]'
            '${spec.note.isNotEmpty ? " (${spec.note})" : ""}.';
        if (strictRangeProps.contains(prop)) {
          errors.add(msg);
          return;
        }
        warnings.add(msg);
      }
      // Unit-confusion guidance (warnings only so valid engine values are never blocked).
      if ((prop == 'stroke_width' || prop.endsWith(':stroke_width')) &&
          numVal > 0 &&
          numVal < 0.25) {
        warnings.add(
          '$path.$prop: stroke_width is in PIXELS (e.g. 1..4), not stage units — '
          '${numVal}px is sub-pixel and nearly invisible.',
        );
      } else if ((prop == 'dash' || prop == 'dash_gap') &&
          numVal > 0 &&
          numVal < 0.5) {
        warnings.add(
          '$path.$prop: $prop is in PIXELS (e.g. 6..16), not stage units — '
          '${numVal}px will not render visible dashes.',
        );
      } else if (prop == 'letter_spacing' &&
          numVal != 0 &&
          numVal.abs() < 1.0) {
        warnings.add(
          '$path.$prop: letter_spacing is in thousandths of an em (e.g. 80 = +0.08em, -20 tight), '
          'not em — $numVal has virtually no visible effect.',
        );
      }
      outSet[prop] = numVal;
    }
  }

  PanelOp normalizeOp(PanelOp o, String path, {String? lastAddedKind}) {
    var nextOp = o.op;
    var nextKind = o.kind.trim();
    var nextFile = o.file.trim();

    if (!motoliiValidOps.contains(nextOp)) {
      final hint = _closestMatch(nextOp, motoliiValidOps);
      errors.add(
        '$path: unknown op "$nextOp".'
        '${hint != null ? ' Did you mean "$hint"?' : ''} '
        'Valid ops: group, add, update, set, say, raise, key, fx, remove, ...',
      );
      return o;
    }

    String? opLayerKind;
    if (nextOp == 'group') {
      opLayerKind = 'shape';
    } else if (nextOp == 'relate') {
      opLayerKind = 'behaviour';
      final script = nextFile.isNotEmpty
          ? nextFile
          : (o.word.trim().isNotEmpty
                ? o.word.trim()
                : (o.sayMap['script'] ?? '').trim());
      if (script.isEmpty) {
        errors.add(
          '$path: `relate` requires "file" or "word" (e.g. "Around.js", "Follow.js", "spring.js").',
        );
        return o;
      }
      if (o.layers.isEmpty) {
        errors.add(
          '$path: `relate` requires non-empty "layers": [id1, id2, ...].',
        );
        return o;
      }
      nextFile = script;
    } else if (nextOp == 'add') {
      if (nextKind.isEmpty && nextFile.isNotEmpty) {
        nextKind = _inferKindFromFile(nextFile);
        if (nextKind.isNotEmpty) normalized.add('inferred kind "$nextKind"');
      }
      if (nextKind.isEmpty && o.sayMap.containsKey('text')) {
        nextKind = 'text';
        normalized.add('inferred kind "text"');
      }
      if (nextKind.isEmpty && o.sayMap.containsKey('path')) {
        nextKind = 'shape';
        nextFile = 'path';
        normalized.add('inferred kind "shape" file "path"');
      }
      if (nextKind.isEmpty) {
        errors.add(
          '$path: `add` requires "kind" (e.g. shape, text, image, solid).',
        );
        return o;
      }
      if (!motoliiValidKinds.contains(nextKind)) {
        final hint = _closestMatch(nextKind, motoliiValidKinds);
        errors.add(
          '$path: unknown layer kind "$nextKind".'
          '${hint != null ? ' Did you mean "$hint"?' : ''} '
          'Valid kinds: ${(motoliiValidKinds.toList()..sort()).join(", ")}.',
        );
        return o;
      }
      opLayerKind = nextKind == 'sound' ? 'video' : nextKind;

      // Guardrails: auto-fill safe defaults whenever subtype/font `file` is omitted!
      if (nextKind == 'text') {
        if (resolveFont != null) {
          final resolved = resolveFont(nextFile);
          if (resolved != nextFile) {
            normalized.add(
              nextFile.isEmpty
                  ? 'text default font -> ${resolved.split('/').last}'
                  : 'text font "$nextFile" -> ${resolved.split('/').last}',
            );
            nextFile = resolved;
          }
        }
      } else if (nextKind == 'shape') {
        if (nextFile.isEmpty) {
          nextFile = o.sayMap.containsKey('path') ? 'path' : 'rect';
          normalized.add('shape default file -> "$nextFile"');
        } else if (nextFile == 'ellipse' || nextFile == 'oval') {
          normalized.add('shape "$nextFile" -> "circle"');
          nextFile = 'circle';
        } else if (!motoliiValidShapes.contains(nextFile)) {
          final hint = _closestMatch(nextFile, motoliiValidShapes);
          errors.add(
            '$path: unknown shape "$nextFile".'
            '${hint != null ? ' Did you mean "$hint"?' : ''} '
            'Valid shapes: ${(motoliiValidShapes.toList()..sort()).join(", ")}.',
          );
          return o;
        }
      } else if (nextKind == 'solid') {
        if (nextFile.isEmpty) {
          nextFile = 'cube';
          normalized.add('solid default file -> "cube"');
        } else if (!nextFile.contains('/') &&
            !nextFile.contains('.') &&
            !motoliiValidSolids.contains(nextFile)) {
          final hint = _closestMatch(nextFile, motoliiValidSolids);
          errors.add(
            '$path: unknown solid "$nextFile".'
            '${hint != null ? ' Did you mean "$hint"?' : ''} '
            'Valid built-ins: cube, ball, ring, gem, sketch (or a .glb/.gltf path).',
          );
          return o;
        } else if ((nextFile.contains('/') || nextFile.contains('.')) &&
            fileExists != null &&
            !fileExists(nextFile)) {
          errors.add('$path: 3D file not found on disk: "$nextFile".');
          return o;
        }
      } else if (nextKind == 'light') {
        if (nextFile.isEmpty) {
          nextFile = 'sun';
          normalized.add('light default file -> "sun"');
        } else if (!motoliiValidLights.contains(nextFile)) {
          errors.add(
            '$path: unknown light "$nextFile". Valid lights: sun, point, spot.',
          );
          return o;
        }
      } else if (nextKind == 'environment') {
        if (nextFile.isEmpty) nextFile = 'small_studio';
      } else if (nextKind == 'behaviour') {
        if (nextFile.isEmpty) {
          nextFile = 'oscillator';
          normalized.add('behaviour default file -> "oscillator"');
        } else if (!nextFile.contains('/') &&
            !nextFile.contains('.') &&
            !motoliiValidBehaviours.contains(nextFile) &&
            !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(nextFile)) {
          errors.add(
            '$path: invalid behaviour "$nextFile" (use a shelves/behaviours/<name>.js stem or "relate").',
          );
          return o;
        }
      } else if ((nextKind == 'image' ||
              nextKind == 'video' ||
              nextKind == 'sound') &&
          fileExists != null) {
        if (nextFile.isEmpty) {
          errors.add(
            '$path: kind "$nextKind" requires an existing "file" path on disk.',
          );
          return o;
        }
        if (!fileExists(nextFile)) {
          errors.add(
            '$path: file not found on disk: "$nextFile" (write the file first or use native shape/text layers).',
          );
          return o;
        }
      }
    } else {
      opLayerKind = kindForLayer(o.layer, lastAddedKind);
    }

    // Normalize inline maps (`props` + `set` + `say`).
    final nextSet = <String, double>{};
    final nextSay = <String, String>{};
    double? shapeWidthArg;
    double? shapeHeightArg;
    double? toDim(Object? v) => v is num
        ? v.toDouble()
        : (v is String ? double.tryParse(v.trim()) : null);
    for (final e in o.sayMap.entries) {
      if (opLayerKind == 'shape' && (e.key == 'width' || e.key == 'height')) {
        final d = toDim(e.value);
        if (d != null && d > 0) {
          if (e.key == 'width') shapeWidthArg = d;
          if (e.key == 'height') shapeHeightArg = d;
          continue;
        }
      }
      routeEntry(
        path: '$path.props',
        rawKey: e.key,
        rawValue: e.value,
        layerKind: opLayerKind,
        outSet: nextSet,
        outSay: nextSay,
      );
    }
    for (final e in o.setMap.entries) {
      if (opLayerKind == 'shape' && (e.key == 'width' || e.key == 'height')) {
        if (e.value > 0) {
          if (e.key == 'width') shapeWidthArg = e.value;
          if (e.key == 'height') shapeHeightArg = e.value;
          continue;
        }
      }
      routeEntry(
        path: '$path.props',
        rawKey: e.key,
        rawValue: e.value,
        layerKind: opLayerKind,
        outSet: nextSet,
        outSay: nextSay,
      );
    }
    if (opLayerKind == 'shape' &&
        (shapeWidthArg != null || shapeHeightArg != null)) {
      final h = shapeHeightArg ?? nextSet['size'] ?? 1.0;
      if (h > 0) {
        if (shapeHeightArg != null) {
          nextSet['size'] = h;
          normalized.add('height->$h (size)');
        }
        if (shapeWidthArg != null) {
          final ratio = double.parse((shapeWidthArg / h).toStringAsFixed(4));
          nextSet['wide'] = ratio;
          normalized.add('width->$shapeWidthArg (wide=$ratio)');
        }
      }
    }

    // Guardrail: `fill: ""` on a stroked shape draws default beige; auto-switch to `"none"`.
    if (opLayerKind == 'shape' &&
        nextSay['fill'] == '' &&
        nextSay.containsKey('stroke')) {
      nextSay['fill'] = 'none';
      normalized.add('fill:""->"none"');
      warnings.add(
        '$path: auto-converted fill:"" to fill:"none" for hollow stroked shape.',
      );
    }
    // Warn when a hollow shape starts with no visible stroke (allowed for later keys/fx).
    if (nextOp == 'add' &&
        opLayerKind == 'shape' &&
        nextFile != 'null' &&
        nextSay['fill'] == 'none') {
      final hasStrokeColor = (nextSay['stroke'] ?? '').trim().isNotEmpty;
      final sw = nextSet['stroke_width'] ?? 0.0;
      if (!hasStrokeColor || sw < 0.25) {
        warnings.add(
          '$path: hollow shape (fill:"none") needs both stroke (6-hex) and '
          'stroke_width in PIXELS (>= 0.5, e.g. 1.5) to be visible.',
        );
      }
    }
    // Guardrail: non-uniform scale_x/scale_y or tall stretches stroke_width unevenly.
    if (opLayerKind == 'shape' && (nextSet['stroke_width'] ?? 0.0) >= 0.25) {
      final sx = (nextSet['scale_x'] ?? 1.0).abs();
      final sy = ((nextSet['scale_y'] ?? 1.0) * (nextSet['tall'] ?? 1.0)).abs();
      if (sx > 0 && sy > 0 && (sx / sy > 1.35 || sy / sx > 1.35)) {
        warnings.add(
          '$path: non-uniform scale_x/scale_y/tall (${sx.toStringAsFixed(2)} vs ${sy.toStringAsFixed(2)}) '
          'stretches stroke_width unevenly; use size:H + wide:W/H (or op:"import_svg") for uniform borders.',
        );
      }
    }

    if (nextOp == 'add' && nextKind == 'text' && nextSay['file'] == nextFile) {
      nextSay.remove('file');
    }

    // Guardrail: ALWAYS assign a clean default layer/object name when omitted!
    var nextName = o.name.trim();
    if (nextOp == 'group' || nextOp == 'add') {
      final explicitName = (nextSay['name'] ?? '').trim();
      if (explicitName.isNotEmpty) {
        nextName = explicitName;
      } else if (nextName.isEmpty) {
        nextName = _defaultLayerName(
          nextOp,
          nextKind,
          nextFile,
          nextSay,
          () => ++unnamedGroups,
        );
        nextSay['name'] = nextName;
      } else {
        nextSay['name'] = nextName;
      }
      // Guardrail: C++ doc_add defaults `start` to the current playhead, which
      // hides newly created layers at t=0 if the playhead was parked later.
      // Default omitted `start` to 0.0 for timeline layers (behaviours have no `start`).
      if (nextKind != 'behaviour' && !nextSet.containsKey('start')) {
        nextSet['start'] = 0.0;
      }
    }

    // Normalize inline `keys`.
    final nextKeys = <PanelKeySpec>[];
    for (var i = 0; i < o.keys.length; i++) {
      final k = o.keys[i];
      if (!k.at.isFinite || !k.value.isFinite) {
        errors.add('$path.keys[$i]: keyframe time and value must be finite.');
        continue;
      }
      final prop = canonicalPropName(k.name, layerKind: opLayerKind);
      if (prop != k.name) normalized.add('${k.name}->$prop');
      var keyVal = k.value;
      if (!isDynamicEngineProp(prop)) {
        final spec = motoliiPropSpecs[prop];
        if (spec == null) {
          final hint = _closestMatch(prop, motoliiPropSpecs.keys);
          errors.add(
            '$path.keys[$i]: unknown property "${k.name}".'
            '${hint != null ? ' Did you mean "$hint"?' : ''}',
          );
          continue;
        }
        if (spec.isWord) {
          errors.add(
            '$path.keys[$i]: string property "$prop" cannot be keyframed (set it in props instead).',
          );
          continue;
        }
        if (!spec.keyframeable) {
          errors.add(
            '$path.keys[$i]: property "$prop" is not keyframeable (set it in props instead).',
          );
          continue;
        }
        if (opLayerKind != null && !spec.kinds.contains(opLayerKind)) {
          errors.add(
            '$path.keys[$i]: property "$prop" is not valid on kind "$opLayerKind".',
          );
          continue;
        }
        if ((prop == 'opacity' || prop == 'copy_opacity_end') &&
            keyVal > 1.0 &&
            keyVal <= 100.0) {
          keyVal = double.parse((keyVal / 100.0).toStringAsFixed(4));
          normalized.add('$prop:${k.value}->$keyVal');
        }
        if ((spec.low != null && keyVal < spec.low!) ||
            (spec.high != null && keyVal > spec.high!)) {
          final msg =
              '$path.keys[$i]: value $keyVal for "$prop" is outside usual range [${spec.low}..${spec.high}].';
          if (prop == 'opacity' || prop == 'copy_opacity_end') {
            errors.add(msg);
            continue;
          }
          warnings.add(msg);
        }
      }
      nextKeys.add(
        PanelKeySpec(name: prop, at: k.at, value: keyVal, ease: k.ease),
      );
    }

    // Normalize flat `set` / `say` / `key` ops.
    var nextWord = o.word;
    var nextValue = o.value;
    var clearValue = false;
    if ((nextOp == 'set' || nextOp == 'say') && o.name.isNotEmpty) {
      final flatSet = <String, double>{};
      final flatSay = <String, String>{};
      final rawVal = o.value ?? o.word;
      routeEntry(
        path: path,
        rawKey: o.name,
        rawValue: rawVal,
        layerKind: opLayerKind,
        outSet: flatSet,
        outSay: flatSay,
      );
      if (flatSet.isNotEmpty) {
        nextOp = 'set';
        nextName = flatSet.keys.first;
        nextValue = flatSet.values.first;
        nextWord = '';
      } else if (flatSay.isNotEmpty) {
        nextOp = 'say';
        nextName = flatSay.keys.first;
        nextWord = flatSay.values.first;
        nextValue = null;
        clearValue = true;
      }
    } else if (nextOp == 'key' && o.name.isNotEmpty) {
      final prop = canonicalPropName(o.name, layerKind: opLayerKind);
      if (prop != o.name) normalized.add('${o.name}->$prop');
      nextName = prop;
      if ((o.at != null && !o.at!.isFinite) ||
          (o.value != null && !o.value!.isFinite)) {
        errors.add('$path: keyframe time and value must be finite.');
      } else if (!isDynamicEngineProp(prop)) {
        final spec = motoliiPropSpecs[prop];
        if (spec == null) {
          final hint = _closestMatch(prop, motoliiPropSpecs.keys);
          errors.add(
            '$path: unknown keyframe property "${o.name}".'
            '${hint != null ? ' Did you mean "$hint"?' : ''}',
          );
        } else if (spec.isWord || !spec.keyframeable) {
          errors.add(
            '$path: property "$prop" is not keyframeable (use set/props instead).',
          );
        } else if (o.value != null &&
            ((spec.low != null && o.value! < spec.low!) ||
                (spec.high != null && o.value! > spec.high!))) {
          final msg =
              '$path: value ${o.value} for "$prop" is outside usual range [${spec.low}..${spec.high}].';
          if (prop == 'opacity' || prop == 'copy_opacity_end') {
            errors.add(msg);
          } else {
            warnings.add(msg);
          }
        }
      }
    }

    final nextChildren = <PanelOp>[
      for (var i = 0; i < o.children.length; i++)
        normalizeOp(o.children[i], '$path.children[$i]'),
    ];

    return o.copyWith(
      op: nextOp,
      name: nextName,
      word: nextWord,
      kind: nextKind,
      file: nextFile,
      value: nextValue,
      clearValue: clearValue,
      setMap: nextSet,
      sayMap: nextSay,
      keys: nextKeys,
      children: nextChildren,
    );
  }

  final out = <PanelOp>[];
  String? lastAddedKind;
  for (var i = 0; i < ops.length; i++) {
    final o = ops[i];
    if (o.op == 'update' && o.layers.isNotEmpty) {
      final stagger = o.stagger.isFinite ? o.stagger : 0.0;
      for (var j = 0; j < o.layers.length; j++) {
        final targetId = o.layers[j];
        final dt = stagger * j;
        final shiftedKeys = dt == 0
            ? o.keys
            : [
                for (final k in o.keys)
                  PanelKeySpec(
                    name: k.name,
                    at: (k.at.isFinite && (k.at + dt).isFinite)
                        ? (((k.at + dt) < 0 ? 0.0 : (k.at + dt) * 1000)
                                  .round() /
                              1000.0)
                        : k.at,
                    value: k.value,
                    ease: k.ease,
                  ),
              ];
        final single = o.copyWith(
          op: 'update',
          layer: targetId,
          layers: const [],
          stagger: 0,
          keys: shiftedKeys,
        );
        out.add(
          normalizeOp(
            single,
            'ops[$i].layers[$j]',
            lastAddedKind: lastAddedKind,
          ),
        );
      }
      continue;
    }
    final norm = normalizeOp(o, 'ops[$i]', lastAddedKind: lastAddedKind);
    if (norm.op == 'group') {
      lastAddedKind = 'shape';
    } else if (norm.op == 'add' && norm.kind.isNotEmpty) {
      lastAddedKind = norm.kind == 'sound' ? 'video' : norm.kind;
    }
    out.add(norm);
  }

  return (
    ops: out,
    errors: errors,
    normalized: normalized.toList()..sort(),
    warnings: warnings.toList(),
  );
}

String? _closestMatch(String target, Iterable<String> candidates) {
  final lower = target.toLowerCase();
  String? best;
  var bestDist = 4; // only suggest genuinely close matches (edit distance <= 3)
  for (final c in candidates) {
    final d = _levenshtein(lower, c.toLowerCase());
    if (d < bestDist) {
      bestDist = d;
      best = c;
    }
  }
  return best;
}

int _levenshtein(String a, String b) {
  if (a == b) return 0;
  if (a.isEmpty) return b.length;
  if (b.isEmpty) return a.length;
  var prev = List<int>.generate(b.length + 1, (i) => i);
  var curr = List<int>.filled(b.length + 1, 0);
  for (var i = 1; i <= a.length; i++) {
    curr[0] = i;
    for (var j = 1; j <= b.length; j++) {
      final cost = a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1) ? 0 : 1;
      final del = prev[j] + 1;
      final ins = curr[j - 1] + 1;
      final sub = prev[j - 1] + cost;
      var m = del < ins ? del : ins;
      if (sub < m) m = sub;
      curr[j] = m;
    }
    final tmp = prev;
    prev = curr;
    curr = tmp;
  }
  return prev[b.length];
}

/// Session-level MCP `initialize.instructions` (loaded once by compliant MCP clients).
const motoliiMcpInstructions = '''
Motolii live motion-graphics MCP server.
- PRESERVE & VERIFY: Keep existing layout, colors, and structure unless asked to change them. Prefer real vector/kinetic craft over lazy `opacity: 0->1` fades: `text` layers are vector paths (`trim`/`trim_begin`/`trim_offset` `1->0`, `split: "letters"|"words"|"lines"` + `stagger`, `writing: "vertical"`, `group_mask: "mask"` track mattes, `path_ops`, `<prop>_loop` `cycle`|`pingpong`|`offset`). Keep static additions visible at the current playhead (`0.00s`) and delete any failed retry layers.
- TOOLS FIRST: `get_scene` and the scene outline provide BOTH stage units (`rect`) and exact comp pixels (`pxRect`, matching `<svg viewBox="0 0 compW compH">`). Use `analyze_reference(path|url)` when given a reference image or X/Twitter, GitHub/Gist, Shadertoy, or Pinterest URL to extract exact HEX palette, post text, linked shader code, and detected Motolii target (`.tgpu.js` `'use gpu'` / `.wgsl` / `.fs` / TSL / p5.js). Use `list_shelves(kind:"fonts"|"effects", similarTo:..., preview:true)` for live Font Specimen View & similar-item discovery, and `tag_shelf_item` when the user likes an effect/font and wants to tag it.
- CREATION & BATCHING: For procedural/reactive HUDs, concentric ticks, callout lines tracking existing objects, grids, waveforms, or particles, write ONE 2D p5.js sketch `.js` (`createCanvas(1920,1080)`, `clear()`, `layer("Name").bounds`, `stage.time`, `audio.bass`, `drawingContext.setLineDash([6,4])`) and attach via `{"op":"add","kind":"image","file":"<abs>.js","props":{"name":"HUD","space":"2d","size":3.2154}}` (hot-reload with `reload_file`). Use `op:"import_svg"` (`<svg viewBox="0 0 1920 1080">...`) for bespoke static/editorial vector marks & SMIL/CSS graphics, or native `op:"group"` with UNIFIED `props`. Use `op:"update"` with `layers:[...]` + `stagger:<sec>` for multi-layer edits. Animated edits auto-return a 2x2 sheet + 5f ONION-SKIN + `motionMetrics`.
- UNITS (ENFORCED): `x`/`y`/`size`/`width`/`height` = stage units (origin `(0,0)` center, `+x` right, `+y` up); `stroke_width`/`dash`/`dash_gap` = **PIXELS** (`1..4`; `< 0.25` is rejected!); `letter_spacing` = **1/1000 em** (`-20` tight, `80..120` wide); `path` SVG `d` uses **`+y` DOWN**. `rotate` CCW deg, `fill:"none"` = hollow (requires `stroke` + `stroke_width >= 0.5`), `trim` 0=full / 1=hidden (shape & text).
''';

/// Generates a compact property catalog grouped by layer kind for `get_host_reference(topic:"props")`.
String motoliiPropsReferenceByKind() {
  final groups = <String, List<String>>{
    'Transform (all visible)': [
      'x, y, z, rotate, rotate_x, rotate_y, scale_x, scale_y, scale_z, size, anchor_x, anchor_y, anchor_z, opacity (0..1), space ("2d"|"2.5d"|"3d"), blend, visible (0|1), start, duration',
    ],
    'Shape (rect|circle|polygon|star|line|null|ring|arc|arrow|squircle|cog|path|spiral|chamfer)':
        [
          'fill (6-hex or "none"), stroke (6-hex), stroke_width (**PIXELS** e.g. 1..4 — NOT stage units!), stroke_align ("center"|"inside"|"outside"), cap ("butt"|"round"|"square"), join ("miter"|"round"|"bevel"), strokes (extra multi-outlines e.g. `"r1 r2"`, configured via `r1:stroke`, `r1:stroke_width`, `r1:dash`, `r1:dash_offset`, `r1:stroke_align`), wide (width/height aspect ratio; uniform-stroke W×H rect = size:H + wide:W/H), tall (Y multiplier, default 1 — stretches stroke vertically), round (0..0.5), points (0.1..360; squircle p = 0.1..40), inner (0..1), path (SVG d in stage units, **+y DOWN**), trim (0..1, keyframeable), trim_begin (0..1), trim_offset, dash (**PIXELS** e.g. 8), dash_gap (**PIXELS** e.g. 6), dash_offset (px), heads ("none"|"end"|"start"|"both"), head_size, head_shape, head_start, bloat (-4..4), zigzag, offset, boolean, morph, trail, copies (1..1000 — pair with `script` `each()` / Cavalry), connect / connect_reach (native plexus lines)',
        ],
    'Text (kind:"text", omit file for default font — real vector paths!)': [
      'text, file (font path), text_styles (CSS range/@hiragana/@katakana/@kanji), fill (6-hex or "none"), stroke (6-hex), stroke_width (**PIXELS**), size (stage units: ~0.04..0.06 micro-info, ~0.10 caption, ~0.50 display), align (0=left, 0.5=center, 1=right — or "left"|"center"|"right"), letter_spacing (**thousandths of em**: -20 tight, 80..120 wide — NOT 0.08!), line_spacing (multiplier, default 1.2), italic (-90..90), wrap ("none"|"word"|"smart"|"character"|"ellipsis"|"vertical"), wrap_at, writing ("horizontal"|"vertical"), split ("none"|"letters"|"words"|"lines"), stagger (seconds per split glyph/word/line), trim (0..1 — path trim draw-on works directly on text!), trim_begin (0..1), trim_offset, dash (**PIXELS**), dash_gap (**PIXELS**), path_ops (round/bloat/zigzag/offset/rough)',
    ],
    'Image & 2D p5.js Sketch (kind:"image", file:.png/.jpg/.webp/.svg/.js)': [
      'file (path to image, SVG, Lottie, or 2D p5.js `.js` sketch), space ("2d"), size (use `3.2154` for a 1:1 1920x1080 p5.js canvas aligned with `layer("Name").bounds`), opacity, blend, crop_left/crop_top/crop_right/crop_bottom, round. Header `// --track@name:Label,min,max,default` in `.js` exposes live Inspector sliders (`js_<name>`) readable in `draw()` via `<name>` or `params.<name>`.',
    ],
    'Behaviour & Relation (kind:"behaviour" or op:"relate")': [
      'Modulators: `{"op":"add","kind":"behaviour","file":"oscillator|noise|random|stagger","props":{"minimum":-0.2,"maximum":0.2,"frequency":1.2}}` then wire `<prop>_by: <id>` on any target layer. Relations: `{"op":"relate","file":"Around.js|Follow.js|spring.js|wave.js","layers":[1,2],"layer":1,"value":1.0}` (search via `list_shelves(kind:"relations")`).',
    ],
    'Stage (layer: 0) & Environment': [
      'behind ("colour"|"image"|"hdr"), background (6-hex or space-separated gradient hexes), background_gradient ("linear"|"radial"), background_angle, background_media, room, hdr_file, environment, environment_rotate, bpm, bpm_from, frame_rate, layer_length',
    ],
    '3D Materials (solid / extruded sheet)': [
      'shading ("lit"|"glass"|"filament_glass"|"lacquer"|"bubble"|"cloth"|"subsurface"), metallic, roughness, reflectance, ior (1..3), dispersion (0..0.5), swim, dark, vivid, clear_coat, emissive, bevel, bevel_depth',
    ],
  };
  final buf = StringBuffer(
    '# Motolii Exact Properties by Kind (use in `props: {...}`)\n\n',
  );
  for (final e in groups.entries) {
    buf.writeln('## ${e.key}');
    for (final line in e.value) {
      buf.writeln('- $line');
    }
    buf.writeln();
  }
  buf.writeln(
    'All properties are auto-routed between numeric/word engine storage; pre-flight validation catches any typo or range error in 0ms.',
  );
  return buf.toString();
}

/// Full `apply_ops` reference for `get_host_reference(topic:"ops")`.
const motoliiOpsReference = '''
# Motolii MCP `apply_ops` Reference

All ops inside one `apply_ops` call are pre-flight validated in 0ms and executed atomically as a single undo step.
Use `layer: 0` for Stage settings, `layer: -1` for the most recently added layer, or a numeric layer ID from `get_scene` / `created`.

## Recommended 1-Shot Pattern: `import_svg` OR `group` + Unified `props`
For crisp frames, corner crop marks, hairlines, grids, and vector ornament, prefer `op:"import_svg"` (`<svg viewBox="0 0 1920 1080">...</svg>`) with exact pixel strokes (`stroke-width="1.2"`).
For native layers, put ALL numeric & string properties in ONE flat `props` object (note `stroke_width` is in **PIXELS**, and uniform-stroke rectangles use `size: H, wide: W/H` instead of non-uniform `scale_x`/`scale_y`):
```json
{
  "ops": [
    {
      "op": "group",
      "name": "Frame HUD",
      "props": {"space": "2d"},
      "raise": 0,
      "children": [
        {
          "kind": "shape",
          "file": "rect",
          "props": {"name": "Border", "fill": "none", "stroke": "111111", "space": "2d", "size": 2.89, "wide": 1.778, "stroke_width": 1.5},
          "keys": [
            {"name": "trim", "at": 0.0, "value": 1.0, "ease": "Bezier 0.16 1 0.3 1"},
            {"name": "trim", "at": 0.45, "value": 0.0}
          ]
        },
        {
          "kind": "text",
          "props": {"name": "Label", "text": "01/04 · INDEX", "fill": "111111", "space": "2d", "x": -2.42, "y": 1.38, "size": 0.06, "align": "left", "letter_spacing": 80}
        }
      ]
    },
    {
      "op": "update",
      "layer": 2,
      "props": {"opacity": 0.9, "y": 0.1}
    }
  ],
  "previewTimes": [0.2, 0.6],
  "notice": "Added animated HUD"
}
```

## Stage Frame & Units
- Origin `(0, 0)` is center; `+x` RIGHT, `+y` UP.
- Always use exact `comp.left..right`, `comp.bottom..top`, `comp.safeLeft..safeTop`, and each layer's `rect` from the prompt or `get_scene`.
- Unit sizes at `scale_x = 1, scale_y = 1`: `shape` height = `size` (default `1.0`), width = `size * wide` (so a `W×H` rect with uniform stroke is `size: H, wide: W / H`; `scale_x`/`scale_y` or `tall` stretches stroke thickness unevenly); `image`/SVG height = `1.0`, width = `aspect`.
- `stroke_width`, `dash`, `dash_gap` are in **PIXELS** (e.g. `0.8..2` for crisp hairlines/frames, `6..12` for dashes — NEVER stage units like `0.006`).
- `path` (SVG `d` on `shape`) is in stage units around `(0,0)` with **`+y` DOWN** (opposite of layer `y`).
- `letter_spacing` is in **thousandths of an em** (`-20` tight display, `80..120` wide uppercase tracking — NEVER `0.08`). `round` is `0..0.5`.
- Hollow shapes MUST use `fill: "none"` (`""` renders default beige) + `stroke` + `stroke_width` (in px).
- `raise: -10` on a `group` moves the whole group + children behind the hero; `+10` brings forward.

## Supported Ops
`group`, `import_svg`, `add`, `update`, `set`, `say`, `raise`, `key`, `fx`, `relate`, `create`, `pivot`, `explode`, `outline`, `remove`, `psd`, `select`, `time`, `play`, `undo`, `redo`, `reload_shelves`, `open_panel`, `later`.
Call `get_host_reference(topic:"props")` for the full property table by layer kind.
''';
