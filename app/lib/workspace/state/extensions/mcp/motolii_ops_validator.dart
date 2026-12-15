// Pre-flight validation and Poka-Yoke normalization for MCP `apply_ops` batches.
import 'package:motolii/widgets/custom_ui/panel_node.dart'
    show PanelKeySpec, PanelOp;
import 'package:motolii/workspace/state/extensions/mcp/motolii_ops_schema.dart'
    show
        MotoliiPropSpec,
        canonicalPropName,
        isDynamicEngineProp,
        motoliiPropSpecs,
        motoliiValidKinds,
        motoliiValidLights,
        motoliiValidOps,
        motoliiValidShapes,
        motoliiValidSolids,
        normalizePropWord,
        parseAlignWord;

/// Result of pre-flight validation and Poka-Yoke normalization of an op batch.
typedef OpsValidationResult = ({
  List<PanelOp> ops,
  List<String> errors,
  List<String> normalized,
  List<String> warnings,
});

const _flagNumericProps = {
  'keyed',
  'clip',
  'visible',
  'solo',
  'lock',
  'shadows',
  'clip_invert',
};

const _strictRangeProps = {
  'opacity',
  'copy_opacity_end',
  'visible',
  'clip_invert',
  'zigzag_smooth',
  'hanging',
  'shadows',
  'contact_shadows',
  'keyed',
  'mosh',
  'render_alpha',
};

const _validLoopModes = {'none', 'cycle', 'pingpong', 'offset'};

/// Validates and normalizes an entire `apply_ops` batch in <1ms before touching
/// the C++ engine, auto-filling safe defaults and returning actionable errors.
OpsValidationResult validateAndNormalizeOps(
  List<PanelOp> ops, {
  Map<int, String> existingLayerKinds = const {},
  String Function(String? requested)? resolveFont,
  bool Function(String path)? fileExists,
}) => _OpsBatchValidator(
  existingLayerKinds: existingLayerKinds,
  resolveFont: resolveFont,
  fileExists: fileExists,
).run(ops);

class _OpsBatchValidator {
  _OpsBatchValidator({
    required this.existingLayerKinds,
    required this.resolveFont,
    required this.fileExists,
  });

  final Map<int, String> existingLayerKinds;
  final String Function(String? requested)? resolveFont;
  final bool Function(String path)? fileExists;
  final errors = <String>[];
  final normalized = <String>{};
  final warnings = <String>[];
  var _unnamedGroups = 0;

  String? _kindForLayer(int layer, String? fallback) {
    if (layer == 0) return 'stage';
    if (layer > 0) return existingLayerKinds[layer];
    return fallback;
  }

  void _routeEntry({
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

    if (_tryRouteLoopProp(path, prop, rawValue, layerKind, outSay)) return;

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
      _routeWordEntry(path, prop, spec, rawValue, layerKind, outSay);
    } else {
      _routeNumberEntry(path, prop, spec, rawValue, outSet);
    }
  }

  bool _tryRouteLoopProp(
    String path,
    String prop,
    Object? rawValue,
    String? layerKind,
    Map<String, String> outSay,
  ) {
    if (!prop.endsWith('_loop') ||
        prop.length <= 5 ||
        prop == 'time_remap_loop') {
      return false;
    }
    final base = prop.substring(0, prop.length - 5);
    final baseSpec = motoliiPropSpecs[base];
    if (baseSpec == null ||
        baseSpec.isWord ||
        !baseSpec.keyframeable ||
        (layerKind != null && !baseSpec.kinds.contains(layerKind))) {
      return false;
    }
    final word = (rawValue?.toString() ?? '').trim().toLowerCase();
    if (word.isNotEmpty && !_validLoopModes.contains(word)) {
      errors.add(
        '$path.$prop: invalid loop mode "$word". Valid values: cycle, none, offset, pingpong.',
      );
      return true;
    }
    outSay[prop] = word;
    return true;
  }

  void _routeWordEntry(
    String path,
    String prop,
    MotoliiPropSpec spec,
    Object? rawValue,
    String? layerKind,
    Map<String, String> outSay,
  ) {
    final rawStr = rawValue?.toString() ?? '';
    var word = normalizePropWord(prop, rawStr);
    // Setting `file` on text to empty/missing path rolls back in C++.
    if (prop == 'file' && layerKind == 'text' && resolveFont != null) {
      final resolved = resolveFont!(word);
      if (resolved != word) {
        normalized.add('text.file:"$word"->"${resolved.split('/').last}"');
        word = resolved;
      }
    }
    if (word != rawStr) normalized.add('$prop:"$rawStr"->"$word"');
    if (spec.enumWords != null &&
        word.isNotEmpty &&
        !spec.enumWords!.contains(word)) {
      final hint = _closestMatch(word, spec.enumWords!);
      final suggest = hint != null ? ' Did you mean "$hint"?' : '';
      errors.add(
        '$path.$prop: invalid value "$word".$suggest '
        'Valid values: ${(spec.enumWords!.toList()..sort()).join(", ")}.',
      );
      return;
    }
    outSay[prop] = word;
  }

  void _routeNumberEntry(
    String path,
    String prop,
    MotoliiPropSpec spec,
    Object? rawValue,
    Map<String, double> outSet,
  ) {
    var numVal = _parseNumberValue(prop, rawValue);
    if (numVal == null || !numVal.isFinite) {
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
      numVal = _normalizeOpacity(prop, numVal);
    }
    if ((spec.low != null && numVal < spec.low!) ||
        (spec.high != null && numVal > spec.high!)) {
      final msg =
          '$path.$prop: value $numVal is outside usual range [${spec.low}..${spec.high}]'
          '${spec.note.isNotEmpty ? " (${spec.note})" : ""}.';
      if (_strictRangeProps.contains(prop)) {
        errors.add(msg);
        return;
      }
      warnings.add(msg);
    }
    _warnUnitConfusion(path, prop, numVal);
    outSet[prop] = numVal;
  }

  double? _parseNumberValue(String prop, Object? rawValue) {
    if (rawValue is num) return rawValue.toDouble();
    if (rawValue is bool) return rawValue ? 1.0 : 0.0;
    if (rawValue is String) {
      if (prop == 'align') {
        final v = parseAlignWord(rawValue);
        if (v != null) normalized.add('align:"$rawValue"->$v');
        return v;
      }
      return double.tryParse(rawValue.trim());
    }
    return null;
  }

  double _normalizeOpacity(String prop, double numVal) {
    if (numVal > 1.0 && numVal <= 100.0) {
      final frac = double.parse((numVal / 100.0).toStringAsFixed(4));
      normalized.add('$prop:$numVal->$frac');
      return frac;
    }
    if (numVal < 0 && numVal > -1e-3) return 0.0;
    if (numVal > 1 && numVal < 1 + 1e-3) return 1.0;
    return numVal;
  }

  void _warnUnitConfusion(String path, String prop, double numVal) {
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
    } else if (prop == 'letter_spacing' && numVal != 0 && numVal.abs() < 1.0) {
      warnings.add(
        '$path.$prop: letter_spacing is in thousandths of an em (e.g. 80 = +0.08em, -20 tight), '
        'not em — $numVal has virtually no visible effect.',
      );
    }
  }

  ({String kind, String file})? _normalizeAddTarget(
    PanelOp o,
    String path,
    String nextKind,
    String nextFile,
  ) {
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
      return null;
    }
    if (nextKind == 'sound' || nextKind == 'audio') {
      normalized.add('kind "$nextKind" -> "video"');
      nextKind = 'video';
    }
    if (!motoliiValidKinds.contains(nextKind)) {
      final hint = _closestMatch(nextKind, motoliiValidKinds);
      errors.add(
        '$path: unknown layer kind "$nextKind".'
        '${hint != null ? ' Did you mean "$hint"?' : ''} '
        'Valid kinds: ${(motoliiValidKinds.toList()..sort()).join(", ")}.',
      );
      return null;
    }
    final resolvedFile = _normalizeAddFileForKind(o, path, nextKind, nextFile);
    if (resolvedFile == null) return null;
    return (kind: nextKind, file: resolvedFile);
  }

  String? _normalizeAddFileForKind(
    PanelOp o,
    String path,
    String kind,
    String file,
  ) {
    if (kind == 'text') return _resolveAddTextFile(file);
    if (kind == 'shape') return _resolveAddShapeFile(o, path, file);
    if (kind == 'solid') return _resolveAddSolidFile(path, file);
    if (kind == 'light') return _resolveAddLightFile(path, file);
    if (kind == 'environment') return file.isEmpty ? 'lightroom' : file;
    if ((kind == 'image' || kind == 'video' || kind == 'sound') &&
        fileExists != null) {
      if (file.isEmpty) {
        errors.add(
          '$path: kind "$kind" requires an existing "file" path on disk.',
        );
        return null;
      }
      if (!fileExists!(file)) {
        errors.add(
          '$path: file not found on disk: "$file" (write the file first or use native shape/text layers).',
        );
        return null;
      }
    }
    return file;
  }

  String _resolveAddTextFile(String file) {
    if (resolveFont == null) return file;
    final resolved = resolveFont!(file);
    if (resolved != file) {
      normalized.add(
        file.isEmpty
            ? 'text default font -> ${resolved.split('/').last}'
            : 'text font "$file" -> ${resolved.split('/').last}',
      );
    }
    return resolved;
  }

  String? _resolveAddShapeFile(PanelOp o, String path, String file) {
    if (file.isEmpty) {
      final def = o.sayMap.containsKey('path') ? 'path' : 'rect';
      normalized.add('shape default file -> "$def"');
      return def;
    }
    if (file == 'ellipse' || file == 'oval') {
      normalized.add('shape "$file" -> "circle"');
      return 'circle';
    }
    if (!motoliiValidShapes.contains(file)) {
      final hint = _closestMatch(file, motoliiValidShapes);
      errors.add(
        '$path: unknown shape "$file".'
        '${hint != null ? ' Did you mean "$hint"?' : ''} '
        'Valid shapes: ${(motoliiValidShapes.toList()..sort()).join(", ")}.',
      );
      return null;
    }
    return file;
  }

  String? _resolveAddSolidFile(String path, String file) {
    if (file.isEmpty) {
      normalized.add('solid default file -> "cube"');
      return 'cube';
    }
    final isPath = file.contains('/') || file.contains('.');
    if (!isPath && !motoliiValidSolids.contains(file)) {
      final hint = _closestMatch(file, motoliiValidSolids);
      errors.add(
        '$path: unknown solid "$file".'
        '${hint != null ? ' Did you mean "$hint"?' : ''} '
        'Valid built-ins: cube, ball, ring, gem, sketch (or a .glb/.gltf path).',
      );
      return null;
    }
    if (isPath && fileExists != null && !fileExists!(file)) {
      errors.add('$path: 3D file not found on disk: "$file".');
      return null;
    }
    return file;
  }

  String? _resolveAddLightFile(String path, String file) {
    if (file.isEmpty) {
      normalized.add('light default file -> "sun"');
      return 'sun';
    }
    if (!motoliiValidLights.contains(file)) {
      errors.add(
        '$path: unknown light "$file". Valid lights: sun, point, spot.',
      );
      return null;
    }
    return file;
  }

  void _normalizeInlineProps(
    PanelOp o,
    String path,
    String nextOp,
    String nextKind,
    String nextFile,
    String? opLayerKind,
    Map<String, double> nextSet,
    Map<String, String> nextSay,
  ) {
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
      _routeEntry(
        path: '$path.props',
        rawKey: e.key,
        rawValue: e.value,
        layerKind: opLayerKind,
        outSet: nextSet,
        outSay: nextSay,
      );
    }
    for (final e in o.setMap.entries) {
      if (opLayerKind == 'shape' &&
          (e.key == 'width' || e.key == 'height') &&
          e.value > 0) {
        if (e.key == 'width') shapeWidthArg = e.value;
        if (e.key == 'height') shapeHeightArg = e.value;
        continue;
      }
      _routeEntry(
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
    _applyShapeGuardrails(
      path,
      nextOp,
      nextFile,
      opLayerKind,
      nextSet,
      nextSay,
    );
    if (nextOp == 'add' && nextKind == 'text' && nextSay['file'] == nextFile) {
      nextSay.remove('file');
    }
  }

  void _applyShapeGuardrails(
    String path,
    String nextOp,
    String nextFile,
    String? opLayerKind,
    Map<String, double> nextSet,
    Map<String, String> nextSay,
  ) {
    if (opLayerKind != 'shape') return;
    if (nextSay['fill'] == '' && nextSay.containsKey('stroke')) {
      nextSay['fill'] = 'none';
      normalized.add('fill:""->"none"');
      warnings.add(
        '$path: auto-converted fill:"" to fill:"none" for hollow stroked shape.',
      );
    }
    if (nextOp == 'add' && nextFile != 'null' && nextSay['fill'] == 'none') {
      final hasStrokeColor = (nextSay['stroke'] ?? '').trim().isNotEmpty;
      final sw = nextSet['stroke_width'] ?? 0.0;
      if (!hasStrokeColor || sw < 0.25) {
        warnings.add(
          '$path: hollow shape (fill:"none") needs both stroke (6-hex) and '
          'stroke_width in PIXELS (>= 0.5, e.g. 1.5) to be visible.',
        );
      }
    }
    if ((nextSet['stroke_width'] ?? 0.0) >= 0.25) {
      final sx = (nextSet['scale_x'] ?? 1.0).abs();
      final sy = ((nextSet['scale_y'] ?? 1.0) * (nextSet['tall'] ?? 1.0)).abs();
      if (sx > 0 && sy > 0 && (sx / sy > 1.35 || sy / sx > 1.35)) {
        warnings.add(
          '$path: non-uniform scale_x/scale_y/tall (${sx.toStringAsFixed(2)} vs ${sy.toStringAsFixed(2)}) '
          'stretches stroke_width unevenly; use size:H + wide:W/H (or op:"import_svg") for uniform borders.',
        );
      }
    }
  }

  ({String prop, double? value})? _validateKey(
    String keyPath,
    String rawName,
    double? at,
    double? rawVal,
    String? layerKind,
  ) {
    if ((at != null && !at.isFinite) || (rawVal != null && !rawVal.isFinite)) {
      errors.add('$keyPath: keyframe time and value must be finite.');
      return null;
    }
    final prop = canonicalPropName(rawName, layerKind: layerKind);
    if (prop != rawName) normalized.add('$rawName->$prop');
    var keyVal = rawVal;
    if (!isDynamicEngineProp(prop)) {
      final spec = motoliiPropSpecs[prop];
      if (spec == null) {
        final hint = _closestMatch(prop, motoliiPropSpecs.keys);
        errors.add(
          '$keyPath: unknown property "$rawName".'
          '${hint != null ? ' Did you mean "$hint"?' : ''}',
        );
        return null;
      }
      if (spec.isWord || !spec.keyframeable) {
        errors.add(
          '$keyPath: property "$prop" is not keyframeable (set it in props instead).',
        );
        return null;
      }
      if (layerKind != null && !spec.kinds.contains(layerKind)) {
        errors.add(
          '$keyPath: property "$prop" is not valid on kind "$layerKind".',
        );
        return null;
      }
      if (keyVal != null) {
        if ((prop == 'opacity' || prop == 'copy_opacity_end') &&
            keyVal > 1.0 &&
            keyVal <= 100.0) {
          keyVal = double.parse((keyVal / 100.0).toStringAsFixed(4));
          normalized.add('$prop:$rawVal->$keyVal');
        }
        if ((spec.low != null && keyVal < spec.low!) ||
            (spec.high != null && keyVal > spec.high!)) {
          final msg =
              '$keyPath: value $keyVal for "$prop" is outside usual range [${spec.low}..${spec.high}].';
          if (prop == 'opacity' || prop == 'copy_opacity_end') {
            errors.add(msg);
            return null;
          }
          warnings.add(msg);
        }
      }
    }
    return (prop: prop, value: keyVal);
  }

  PanelOp _normalizeOp(PanelOp o, String path, {String? lastAddedKind}) {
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
    } else if (nextOp == 'add') {
      final target = _normalizeAddTarget(o, path, nextKind, nextFile);
      if (target == null) return o;
      nextKind = target.kind;
      nextFile = target.file;
      opLayerKind = nextKind;
    } else {
      opLayerKind = _kindForLayer(o.layer, lastAddedKind);
    }

    final nextSet = <String, double>{};
    final nextSay = <String, String>{};
    _normalizeInlineProps(
      o,
      path,
      nextOp,
      nextKind,
      nextFile,
      opLayerKind,
      nextSet,
      nextSay,
    );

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
          () => ++_unnamedGroups,
        );
        nextSay['name'] = nextName;
      } else {
        nextSay['name'] = nextName;
      }
      // C++ doc_add defaults `start` to the playhead; default to 0.0 for batch ops.
      if (!nextSet.containsKey('start')) nextSet['start'] = 0.0;
    }

    final nextKeys = <PanelKeySpec>[];
    for (var i = 0; i < o.keys.length; i++) {
      final k = o.keys[i];
      final checkedKey = _validateKey(
        '$path.keys[$i]',
        k.name,
        k.at,
        k.value,
        opLayerKind,
      );
      if (checkedKey != null) {
        nextKeys.add(
          PanelKeySpec(
            name: checkedKey.prop,
            at: k.at,
            value: checkedKey.value!,
            ease: k.ease,
          ),
        );
      }
    }

    var nextWord = o.word;
    var nextValue = o.value;
    var clearValue = false;
    if ((nextOp == 'set' || nextOp == 'say') && o.name.isNotEmpty) {
      final flatSet = <String, double>{};
      final flatSay = <String, String>{};
      _routeEntry(
        path: path,
        rawKey: o.name,
        rawValue: o.value ?? o.word,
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
      final checkedKey = _validateKey(path, o.name, o.at, o.value, opLayerKind);
      if (checkedKey != null) {
        nextName = checkedKey.prop;
        nextValue = checkedKey.value;
      }
    }

    final nextChildren = <PanelOp>[
      for (var i = 0; i < o.children.length; i++)
        _normalizeOp(o.children[i], '$path.children[$i]'),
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

  OpsValidationResult run(List<PanelOp> ops) {
    final out = <PanelOp>[];
    String? lastAddedKind;
    for (var i = 0; i < ops.length; i++) {
      final o = ops[i];
      if (o.op == 'update' && o.layers.isNotEmpty) {
        final stagger = o.stagger.isFinite ? o.stagger : 0.0;
        for (var j = 0; j < o.layers.length; j++) {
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
            layer: o.layers[j],
            layers: const [],
            stagger: 0,
            keys: shiftedKeys,
          );
          out.add(
            _normalizeOp(
              single,
              'ops[$i].layers[$j]',
              lastAddedKind: lastAddedKind,
            ),
          );
        }
        continue;
      }
      final norm = _normalizeOp(o, 'ops[$i]', lastAddedKind: lastAddedKind);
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
  if (RegExp(r'\.(ttf|otf|ttc)$').hasMatch(lower)) return 'text';
  if (RegExp(
    r'\.(png|jpg|jpeg|webp|avif|bmp|tga|tif|tiff|psd|svg|json|lot|mid|js|srt|ass|lrc)$',
  ).hasMatch(lower)) {
    return 'image';
  }
  if (RegExp(r'\.(glb|gltf|ply|splat|sog)$').hasMatch(lower)) return 'solid';
  if (RegExp(r'\.(mp4|mov|m4v|webm|mkv|avi|gif|apng)$').hasMatch(lower)) {
    return 'video';
  }
  if (RegExp(r'\.(mp3|wav|m4a|aac|flac|ogg|opus)$').hasMatch(lower)) {
    return 'sound';
  }
  if (RegExp(r'\.(hdr|exr)$').hasMatch(lower)) return 'environment';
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
  if (kind == 'shape') return file.isNotEmpty ? _capitalize(file) : 'Rect';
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
