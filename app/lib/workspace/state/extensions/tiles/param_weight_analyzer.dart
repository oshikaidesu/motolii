// Unified Layer-1 static parameter importance analyzer (0..10) driving:
//   - Inspector 3-step Nippon Colors duotone tinting (ParameterTile.step)
//   - Ungrouped hero selection (cards.dart splitCardParams)
//   - Shelf tile preview knob selection (TileReview.weighed / tile_knob.dart)
// Uses pure program-structure features (Def-Use graph, non-linear vs pure
// linear-shift ops, early-return guards, Lua->HLSL cbuffer linkage, declaration
// topology, and zero-dictionary self-document alignment) with weights learned
// via 5-fold ListNet cross-validation across 902 multi-format effects.
import 'dart:convert';
import 'dart:math' as math;

import 'package:motolii/storage/io/bounded_map.dart' show putBounded;
import 'package:motolii/storage/io/disk.dart' show modifiedOf;
import 'package:motolii/storage/shelf/shelf_disk.dart' show readBytes;

/// Lightweight descriptor for metadata-only weighting when no script source is
/// available (e.g. binary plugins, `.am` presets, or synthetic test cards).
class ParamMeta {
  const ParamMeta({
    required this.name,
    this.label = '',
    this.kind = ParamMetaKind.track,
    this.folded = false,
    this.group = '',
    this.low = 0,
    this.high = 1,
    this.usual = 0,
    this.choiceCount = 0,
  });

  final String name;
  final String label;
  final ParamMetaKind kind;
  final bool folded;
  final String group;
  final double low;
  final double high;
  final double usual;
  final int choiceCount;
}

enum ParamMetaKind { track, select, color, check, text, point, image, other }

/// Single source of truth for Layer-1 static parameter importance (`0..10`).
abstract final class ParamWeightAnalyzer {
  static final _cache =
      <String, (int, Map<String, double>, Map<String, double>)>{};

  /// Clears the file mtime cache (for tests).
  static void clearCache() => _cache.clear();

  /// Lightweight tie-breaker used only by [splitCardParams] on unweighted
  /// synthetic cards where neither source nor empirical weights exist.
  static bool isRepresentativeName(String nameOrLabel) {
    final norm = _splitCamel(nameOrLabel).toLowerCase();
    if (_nonCreativeRe.hasMatch(norm) || _tieBreakerSkipRe.hasMatch(norm)) {
      return false;
    }
    return _tieBreakerRepRe.hasMatch(norm);
  }

  /// Analyzes [filePath] (may include `#section` for AviUtl `@` scripts) and
  /// returns calibrated weights keyed by raw parameter name.
  static Map<String, double> analyzeFile(String filePath) =>
      _analyzeFileCached(filePath).$1;

  /// Returns only author-declared explicit `@weight(N)` annotations in
  /// [filePath] (if any), which take precedence over all automatic layers.
  static Map<String, double> explicitWeightsOf(String filePath) =>
      _analyzeFileCached(filePath).$2;

  static (Map<String, double>, Map<String, double>) _analyzeFileCached(
    String filePath,
  ) {
    final hash = filePath.indexOf('#', filePath.lastIndexOf('/') + 1);
    final diskPath = hash >= 0 ? filePath.substring(0, hash) : filePath;
    final section = hash >= 0 ? filePath.substring(hash + 1) : '';
    final mod = modifiedOf(diskPath);
    if (mod == null) return const ({}, {});
    final mtime = mod.millisecondsSinceEpoch;
    final cached = _cache[filePath];
    if (cached != null && cached.$1 == mtime) return (cached.$2, cached.$3);

    final source = _readTextSafe(diskPath);
    if (source.isEmpty) return const ({}, {});
    final fileName = diskPath
        .split('/')
        .last
        .replaceFirst(RegExp(r'\.[^.]*$'), '');
    final title = section.isNotEmpty ? '$fileName $section' : fileName;
    final parsed = _parse(
      source,
      extension: _extOf(diskPath),
      section: section,
      title: title,
    );
    if (parsed == null || parsed.decls.isEmpty) return const ({}, {});

    final weights = _scoreAndCalibrate(parsed);
    final explicit = _extractExplicit(parsed);
    putBounded(_cache, filePath, (mtime, weights, explicit), maxEntries: 256);
    return (weights, explicit);
  }

  /// Pure in-memory analysis entry point (used by [analyzeFile] and unit tests).
  static Map<String, double> analyzeSource(
    String source, {
    required String extension,
    String section = '',
    String title = '',
  }) {
    final parsed = _parse(
      source,
      extension: extension,
      section: section,
      title: title,
    );
    if (parsed == null || parsed.decls.isEmpty) return const {};
    return _scoreAndCalibrate(parsed);
  }

  /// Metadata-only fallback scoring for plugins or cards without readable
  /// source code (AE plugins, Vision FX, Worker FX, `.am`, Lottie slots).
  static Map<String, double> scoreMetadata(
    List<ParamMeta> params, {
    String title = '',
  }) {
    if (params.isEmpty) return const {};
    final decls = [
      for (var i = 0; i < params.length; i++)
        _Decl(
          name: params[i].name,
          label: params[i].label.isEmpty ? params[i].name : params[i].label,
          kind: params[i].kind,
          index: i,
          group: params[i].group,
          folded: params[i].folded,
          low: params[i].low,
          high: params[i].high,
          usual: params[i].usual,
          choiceCount: params[i].choiceCount,
        ),
    ];
    return _scoreAndCalibrate(
      _Parsed(lang: 'meta', decls: decls, codeBody: '', title: title),
    );
  }

  static _Parsed? _parse(
    String source, {
    required String extension,
    String section = '',
    String title = '',
  }) => switch (extension.toLowerCase()) {
    '.anm2' ||
    '.obj2' ||
    '.anm' ||
    '.obj' => _parseAviutl(source, section, title),
    '.fs' => _parseIsf(source, title),
    '.wgsl' => _parseWgsl(source, title),
    '.js' || '.mjs' => _parseJs(source, title),
    _ => null,
  };

  static Map<String, double> _extractExplicit(_Parsed parsed) {
    final out = <String, double>{};
    for (final d in parsed.decls) {
      if (d.explicitWeight case final ew?) {
        final v = ew.clamp(0.0, 10.0);
        out[d.name] = v;
        if (d.kind == ParamMetaKind.color) {
          out['${d.name}_x'] = v;
          out['${d.name}_y'] = v;
          out['${d.name}_z'] = v;
        }
      }
    }
    return out;
  }

  static String _extOf(String path) {
    final slash = path.lastIndexOf('/');
    final dot = path.lastIndexOf('.');
    if (dot <= slash) return '';
    return path.substring(dot).toLowerCase();
  }

  static String _readTextSafe(String path) {
    try {
      return utf8.decode(readBytes(path), allowMalformed: true);
    } catch (_) {
      return '';
    }
  }
}

class _Decl {
  _Decl({
    required this.name,
    required this.label,
    required this.kind,
    required this.index,
    this.group = '',
    this.folded = false,
    this.low = 0,
    this.high = 1,
    this.usual = 0,
    this.choiceCount = 0,
    this.explicitWeight,
  });

  final String name;
  final String label;
  final ParamMetaKind kind;
  final int index;
  final String group;
  final bool folded;
  final double low;
  final double high;
  final double usual;
  final int choiceCount;
  final double? explicitWeight;

  int hiddenCount = 0;
}

class _ShaderBlock {
  _ShaderBlock(this.name, this.body);
  final String name;
  final String body;
}

class _Parsed {
  _Parsed({
    required this.lang,
    required this.decls,
    required this.codeBody,
    this.shaders = const [],
    this.title = '',
    this.about = '',
  });

  final String lang; // 'lua' | 'glsl' | 'wgsl' | 'js' | 'meta'
  final List<_Decl> decls;
  final String codeBody;
  final List<_ShaderBlock> shaders;
  final String title;
  final String about;
}

// ---------------------------------------------------------------------------
// Language parsers (AviUtl Lua+HLSL, ISF GLSL, WGSL, JS)
// ---------------------------------------------------------------------------

final _aviutlDirectiveRe = RegExp(
  r'^--(track|check|checksection|select|color|text|string|font|file|value|figure)(?:@([A-Za-z_][A-Za-z0-9_]*)|(\d+))?:(.*)$',
);
final _aviutlHideRe = RegExp(r'^--hide@([A-Za-z_][A-Za-z0-9_]*):(.*)$');
final _pixelShaderBlockRe = RegExp(
  r'--\[\[pixelshader@([A-Za-z0-9_]+)\s*:[^\n]*\n([\s\S]*?)\]\]',
);

String _extractAviutlSection(String source, String section) {
  if (section.isEmpty) return source;
  final lines = source.split('\n');
  final out = <String>[];
  var inTarget = false;
  var foundAny = false;
  for (final raw in lines) {
    final line = raw.endsWith('\r') ? raw.substring(0, raw.length - 1) : raw;
    if (line.startsWith('@')) {
      final header = line.substring(1).trim();
      if (inTarget) break;
      if (header == section) {
        inTarget = true;
        foundAny = true;
        continue;
      }
    } else if (inTarget) {
      out.add(line);
    }
  }
  return foundAny ? out.join('\n') : source;
}

_Parsed _parseAviutl(String source, String section, String title) {
  final text = _extractAviutlSection(source, section);
  final shaders = <_ShaderBlock>[];
  final bodyWithoutShaders = text.replaceAllMapped(_pixelShaderBlockRe, (m) {
    shaders.add(
      _ShaderBlock(m.group(1) ?? '', _stripCComments(m.group(2) ?? '')),
    );
    return '';
  });

  final decls = <_Decl>[];
  final byName = <String, _Decl>{};
  final hideTargets = <String>[];
  final codeLines = <String>[];
  final aboutBuf = StringBuffer();

  var curGroup = '';
  var curFolded = false;
  var seenGroup = false;

  for (final raw in bodyWithoutShaders.split('\n')) {
    final line = raw.endsWith('\r') ? raw.substring(0, raw.length - 1) : raw;
    final trimmed = line.trim();

    if (trimmed.startsWith('--information:') ||
        trimmed.startsWith('--infomation:')) {
      aboutBuf.writeln(trimmed.substring(trimmed.indexOf(':') + 1).trim());
      continue;
    }

    if (trimmed == '--group' || trimmed.startsWith('--group:')) {
      final rest = trimmed.length > 8 ? trimmed.substring(8).trim() : '';
      if (rest.isEmpty) {
        curGroup = '';
        curFolded = false;
      } else {
        final comma = rest.indexOf(',');
        final gname = (comma < 0 ? rest : rest.substring(0, comma)).trim();
        final flag = comma < 0 ? '' : rest.substring(comma + 1).trim();
        final explicitFalse = flag == 'false' || flag == '0';
        final keepOpen = !explicitFalse && !seenGroup && decls.isEmpty;
        seenGroup = true;
        curGroup = gname;
        curFolded = !keepOpen;
      }
      continue;
    }

    if (trimmed.startsWith('--hide@')) {
      final m = _aviutlHideRe.firstMatch(trimmed);
      if (m != null) hideTargets.add(m.group(1)!);
      continue;
    }

    if (trimmed.startsWith('--dialog:')) {
      _parseAviutlDialog(
        trimmed.substring(9),
        decls,
        byName,
        curGroup,
        curFolded,
      );
      continue;
    }

    final dm = _aviutlDirectiveRe.firstMatch(trimmed);
    if (dm != null) {
      final rawKind = dm.group(1)!;
      final named = dm.group(2);
      final numIdx = dm.group(3);
      final rest = dm.group(4)!.trim();
      final varName = named ?? '$rawKind${numIdx ?? ''}';
      if (varName.isEmpty ||
          rawKind == 'value' ||
          rawKind == 'file' ||
          byName.containsKey(varName)) {
        continue;
      }

      final parts = rest.split(',').map((s) => s.trim()).toList();
      final rawLabel = parts.isEmpty ? varName : parts.first;
      final eq = rawLabel.indexOf('=');
      final label = (eq >= 0 ? rawLabel.substring(0, eq) : rawLabel).trim();

      var lo = 0.0;
      var hi = 1.0;
      var usual = 0.0;
      var choices = 0;
      final ParamMetaKind kind;
      if (rawKind == 'track') {
        kind = ParamMetaKind.track;
        lo = parts.length > 1 ? (double.tryParse(parts[1]) ?? 0) : 0.0;
        hi = parts.length > 2 ? (double.tryParse(parts[2]) ?? 100) : 100.0;
        usual = parts.length > 3 ? (double.tryParse(parts[3]) ?? lo) : lo;
      } else if (rawKind == 'check' || rawKind == 'checksection') {
        kind = ParamMetaKind.check;
        final defStr = parts.length > 1 ? parts[1].toLowerCase() : '0';
        usual = (defStr == 'true' || (double.tryParse(defStr) ?? 0) != 0)
            ? 1
            : 0;
      } else if (rawKind == 'select') {
        kind = ParamMetaKind.select;
        choices = math.max(0, parts.length - 1);
        usual = eq >= 0
            ? (double.tryParse(rawLabel.substring(eq + 1).trim()) ?? 0)
            : 0.0;
      } else if (rawKind == 'color') {
        kind = ParamMetaKind.color;
      } else if (rawKind == 'text' ||
          rawKind == 'string' ||
          rawKind == 'font') {
        kind = ParamMetaKind.text;
      } else {
        kind = ParamMetaKind.other;
      }
      final decl = _Decl(
        name: varName,
        label: label,
        kind: kind,
        index: decls.length,
        group: curGroup,
        folded: curFolded,
        low: lo,
        high: hi,
        usual: usual,
        choiceCount: choices,
      );
      decls.add(decl);
      byName[varName] = decl;
      continue;
    }

    if (trimmed.startsWith('--')) continue;
    final cIdx = line.indexOf('--');
    codeLines.add(cIdx >= 0 ? line.substring(0, cIdx) : line);
  }

  for (final child in hideTargets) {
    byName[child]?.hiddenCount++;
  }

  return _Parsed(
    lang: 'lua',
    decls: decls,
    codeBody: codeLines.join('\n'),
    shaders: shaders,
    title: title,
    about: aboutBuf.toString(),
  );
}

void _parseAviutlDialog(
  String rest,
  List<_Decl> decls,
  Map<String, _Decl> byName,
  String curGroup,
  bool curFolded,
) {
  for (final item in rest.split(';')) {
    final comma = item.indexOf(',');
    if (comma < 0) continue;
    final eq = item.indexOf('=', comma);
    if (eq < 0) continue;
    final rawLabel = item.substring(0, comma).trim();
    var varName = item.substring(comma + 1, eq).trim();
    if (varName.startsWith('local ')) varName = varName.substring(6).trim();
    final expr = item.substring(eq + 1).trim();
    if (varName.isEmpty || expr.isEmpty || expr == 'nil') continue;
    if (byName.containsKey(varName)) continue;

    final slash = rawLabel.indexOf('/');
    final label = (slash >= 0 ? rawLabel.substring(0, slash) : rawLabel).trim();
    final ParamMetaKind kind;
    var lo = -1000.0;
    var hi = 1000.0;
    var def = 0.0;
    if (rawLabel.contains('/chk')) {
      kind = ParamMetaKind.check;
      lo = 0;
      hi = 1;
      def = (double.tryParse(expr) ?? 0) != 0 ? 1 : 0;
    } else if (rawLabel.contains('/col')) {
      kind = ParamMetaKind.color;
      lo = 0;
      hi = 1;
    } else if (double.tryParse(expr) case final n?) {
      kind = ParamMetaKind.track;
      def = n;
    } else {
      continue;
    }
    final d = _Decl(
      name: varName,
      label: label,
      kind: kind,
      index: decls.length,
      group: curGroup,
      folded: curFolded,
      low: lo,
      high: hi,
      usual: def,
    );
    decls.add(d);
    byName[d.name] = d;
  }
}

final _isfHeaderRe = RegExp(r'/\*(\s*\{[\s\S]*?\})\s*\*/');

_Parsed? _parseIsf(String source, String title) {
  final hm = _isfHeaderRe.firstMatch(source);
  if (hm == null) return null;
  Map<String, dynamic> meta;
  try {
    final cleaned = hm.group(1)!.replaceAll(RegExp(r',\s*([}\]])'), r'$1');
    final decoded = jsonDecode(cleaned);
    if (decoded is! Map<String, dynamic>) return null;
    meta = decoded;
  } catch (_) {
    return null;
  }
  final inputs = meta['INPUTS'];
  if (inputs is! List) return null;

  final decls = <_Decl>[];
  for (final item in inputs) {
    if (item is! Map<String, dynamic>) continue;
    final name = item['NAME']?.toString() ?? '';
    if (name.isEmpty) continue;
    final type = (item['TYPE']?.toString() ?? '').toLowerCase();
    final kind = switch (type) {
      'float' || 'int' => ParamMetaKind.track,
      'long' => ParamMetaKind.select,
      'bool' || 'event' => ParamMetaKind.check,
      'color' => ParamMetaKind.color,
      'point2d' => ParamMetaKind.point,
      'image' || 'audio' || 'audiofft' => ParamMetaKind.image,
      _ => ParamMetaKind.other,
    };
    final lo = (item['MIN'] is num) ? (item['MIN'] as num).toDouble() : 0.0;
    final hi = (item['MAX'] is num) ? (item['MAX'] as num).toDouble() : 1.0;
    final defVal = item['DEFAULT'];
    final usual = defVal is num
        ? defVal.toDouble()
        : (defVal == true ? 1.0 : lo);
    final vals = item['VALUES'];
    decls.add(
      _Decl(
        name: name,
        label: item['LABEL']?.toString() ?? name,
        kind: kind,
        index: decls.length,
        low: lo,
        high: hi,
        usual: usual,
        choiceCount: vals is List ? vals.length : 0,
      ),
    );
  }
  return _Parsed(
    lang: 'glsl',
    decls: decls,
    codeBody: _stripCComments(source.substring(hm.end)),
    title: title,
    about: meta['DESCRIPTION']?.toString() ?? '',
  );
}

final _cDirectiveRe = RegExp(
  r'^//\s*--(track|check|select|color|text|string|point|picture|sound)@([A-Za-z_][A-Za-z0-9_]*):(.*)$',
);
final _wgslUniformStructRe = RegExp(
  r'var\s*<\s*uniform\s*>\s*[A-Za-z_][A-Za-z0-9_]*\s*:\s*([A-Za-z_][A-Za-z0-9_]*)',
);
final _wgslAttrRe = RegExp(r'@([A-Za-z_][A-Za-z0-9_]*)(?:\(([^)]*)\))?');
final _wgslFieldLineRe = RegExp(
  r'([A-Za-z_][A-Za-z0-9_]*)\s*:\s*([A-Za-z0-9_<>]+)\s*,?\s*$',
);

_Parsed _parseWgsl(String source, String title) {
  final decls = <_Decl>[];
  final byName = <String, _Decl>{};
  final aboutBuf = StringBuffer();
  var headerTitle = title;
  var curGroup = '';
  var curFolded = false;
  var seenGroup = false;

  final lines = source.split('\n');
  if (lines.isNotEmpty) {
    final first = lines.first.trim();
    if (first.startsWith('// ') && first.contains(':')) {
      headerTitle = '$headerTitle ${first.substring(3, first.indexOf(':'))}';
    }
  }
  for (final raw in lines) {
    final trimmed = raw.trim();
    if (trimmed.startsWith('// --about:')) {
      aboutBuf.writeln(trimmed.substring(11).trim());
      continue;
    }
    if (trimmed.startsWith('// --label:')) {
      headerTitle = '$headerTitle ${trimmed.substring(11).trim()}';
      continue;
    }
    if (trimmed.startsWith('// --group:')) {
      final rest = trimmed.substring(11).trim();
      if (rest.isEmpty) {
        curGroup = '';
        curFolded = false;
      } else {
        final comma = rest.indexOf(',');
        final gname = (comma < 0 ? rest : rest.substring(0, comma)).trim();
        final flag = comma < 0 ? '' : rest.substring(comma + 1).trim();
        final keepOpen =
            flag != 'false' && flag != '0' && !seenGroup && decls.isEmpty;
        seenGroup = true;
        curGroup = gname;
        curFolded = !keepOpen;
      }
      continue;
    }
    final m = _cDirectiveRe.firstMatch(trimmed);
    if (m == null) continue;
    final rawKind = m.group(1)!;
    final name = m.group(2)!;
    if (byName.containsKey(name)) continue;
    final parts = m.group(3)!.split(',').map((s) => s.trim()).toList();
    final rawLabel = parts.isEmpty ? name : parts.first;
    final eq = rawLabel.indexOf('=');
    final label = (eq >= 0 ? rawLabel.substring(0, eq) : rawLabel).trim();
    final kind = switch (rawKind) {
      'track' => ParamMetaKind.track,
      'check' => ParamMetaKind.check,
      'select' => ParamMetaKind.select,
      'color' => ParamMetaKind.color,
      'text' || 'string' => ParamMetaKind.text,
      'point' => ParamMetaKind.point,
      'picture' || 'sound' => ParamMetaKind.image,
      _ => ParamMetaKind.other,
    };
    final lo = parts.length > 1 ? (double.tryParse(parts[1]) ?? 0) : 0.0;
    final hi = parts.length > 2 ? (double.tryParse(parts[2]) ?? 1) : 1.0;
    final usual = parts.length > 3 ? (double.tryParse(parts[3]) ?? lo) : lo;
    final d = _Decl(
      name: name,
      label: label,
      kind: kind,
      index: decls.length,
      group: curGroup,
      folded: curFolded,
      low: lo,
      high: hi,
      usual: usual,
      choiceCount: rawKind == 'select' ? math.max(0, parts.length - 1) : 0,
    );
    decls.add(d);
    byName[name] = d;
  }

  var structEnd = 0;
  if (decls.isEmpty) {
    const builtins = {
      'time',
      'frame',
      'aspect',
      'resolution',
      'width',
      'height',
      'clip_time',
      'duration',
      'layer',
      'screen',
      'frameRect',
      'passRect',
      'layerRect',
      'passIndex',
      'historyHead',
      'historyCount',
      'sk_FragCoord',
      'sk_FragColor',
      'cameraNear',
      'cameraFar',
      'cameraFov',
      'cameraPos',
      'cameraForward',
    };
    final uniformType = _wgslUniformStructRe.firstMatch(source)?.group(1);
    final structPattern = uniformType != null
        ? RegExp('struct\\s+$uniformType\\s*\\{([\\s\\S]*?)\\}')
        : RegExp(r'struct\s+(?:Knobs|Params|Uniforms|Inputs)\s*\{([\s\S]*?)\}');
    final sm = structPattern.firstMatch(source);
    if (sm != null) {
      structEnd = sm.end;
      String? pendingLabel;
      String? pendingFold;
      var pendingAdvanced = false;
      var pendingAuto = false;
      var pendingToggle = false;
      var pendingChoices = 0;
      double? pLo, pHi, pUsual, pWeight;

      void resetPending() {
        pendingLabel = null;
        pendingFold = null;
        pendingAdvanced = false;
        pendingAuto = false;
        pendingToggle = false;
        pendingChoices = 0;
        pLo = pHi = pUsual = pWeight = null;
      }

      for (final rawLine in (sm.group(1) ?? '').split('\n')) {
        final trimmed = rawLine.trim();
        if (trimmed.isEmpty) continue;
        final codePart = trimmed.replaceFirst(RegExp(r'//.*$'), '').trim();
        final commentPart = trimmed.contains('//')
            ? trimmed.substring(trimmed.indexOf('//') + 2)
            : '';
        var rest = codePart;
        for (final attrSrc in [codePart, commentPart]) {
          for (final am in _wgslAttrRe.allMatches(attrSrc)) {
            final attr = am.group(1)!.toLowerCase();
            final args = (am.group(2) ?? '').trim();
            if (attr == 'auto' || attr == 'builtin' || attr == 'location') {
              pendingAuto = true;
            } else if (attr == 'label') {
              pendingLabel = args
                  .replaceAll('"', '')
                  .replaceAll("'", '')
                  .trim();
            } else if (attr == 'advanced') {
              pendingAdvanced = true;
              if (args.isNotEmpty) {
                pendingFold = args
                    .replaceAll('"', '')
                    .replaceAll("'", '')
                    .trim();
              }
            } else if (attr == 'toggle') {
              pendingToggle = true;
            } else if (attr == 'weight') {
              pWeight = double.tryParse(args);
            } else if (attr == 'enum') {
              pendingChoices = args.isEmpty ? 2 : args.split(',').length;
            } else if (attr == 'range') {
              final nums = args
                  .split(',')
                  .map((s) => double.tryParse(s.trim()))
                  .whereType<double>()
                  .toList();
              if (nums.length >= 2) {
                pLo = nums[0];
                pHi = nums[1];
                if (nums.length >= 4) {
                  pUsual = nums[3];
                } else if (nums.length == 3) {
                  pUsual = nums[2];
                }
              }
            }
            if (identical(attrSrc, codePart)) {
              rest = rest.replaceFirst(am.group(0)!, '').trim();
            }
          }
        }
        final fm = _wgslFieldLineRe.firstMatch(rest);
        if (fm == null) continue;
        final name = fm.group(1)!;
        final ty = fm.group(2)!;
        if (pendingAuto ||
            builtins.contains(name) ||
            name.startsWith('_') ||
            byName.containsKey(name)) {
          resetPending();
          continue;
        }
        final kind = pendingChoices > 0
            ? ParamMetaKind.select
            : (pendingToggle || ty == 'bool')
            ? ParamMetaKind.check
            : (ty.startsWith('vec3') || ty.startsWith('vec4'))
            ? ParamMetaKind.color
            : ty.startsWith('vec2')
            ? ParamMetaKind.point
            : ParamMetaKind.track;
        final lo = pLo ?? 0.0;
        final hi = pHi ?? 1.0;
        final d = _Decl(
          name: name,
          label: pendingLabel ?? name,
          kind: kind,
          index: decls.length,
          group: pendingFold ?? (pendingAdvanced ? 'Advanced' : ''),
          folded: pendingAdvanced,
          low: lo,
          high: hi,
          usual: pUsual ?? lo,
          choiceCount: pendingChoices,
          explicitWeight: pWeight,
        );
        decls.add(d);
        byName[name] = d;
        resetPending();
      }
    }
  }

  return _Parsed(
    lang: 'wgsl',
    decls: decls,
    codeBody: _stripCComments(source.substring(structEnd)),
    title: headerTitle,
    about: aboutBuf.toString(),
  );
}

_Parsed _parseJs(String source, String title) {
  final parsed = _parseWgsl(source, title);
  return _Parsed(
    lang: 'js',
    decls: parsed.decls,
    codeBody: parsed.codeBody,
    title: parsed.title,
    about: parsed.about,
  );
}

String _stripCComments(String s) => s
    .replaceAll(RegExp(r'/\*[\s\S]*?\*/'), ' ')
    .replaceAll(RegExp(r'//[^\n]*'), ' ');

// ---------------------------------------------------------------------------
// Pure structural feature extraction & CV-fitted scoring (ZERO word dictionary)
// ---------------------------------------------------------------------------

final _identRe = RegExp(r'\b[A-Za-z_][A-Za-z0-9_]*\b');
final _nlOpRe = RegExp(
  r'(\*|/|%|\bsin\b|\bcos\b|\btan\b|\batan2?\b|\bpow\b|\bexp2?\b|\blog2?\b|\bsqrt\b'
  r'|\bsmoothstep\b|\bmix\b|\blerp\b|\bstep\b|\bfract\b|\bmod\b|\bfmod\b|\bclamp\b'
  r'|\blength\b|\bdistance\b|\bdot\b|\bcross\b|\breflect\b|\brefract\b|\bmat[234]\b'
  r'|\babs\b|\bfloor\b|\bceil\b|\bround\b|\bnoise\b|\bhash\b|\bmath\.\w+'
  r'|\bfor\b|\bwhile\b|\btextureSample\w*\b|\bIMG_NORM_PIXEL\b|\bIMG_PIXEL\b)',
);
final _timeRe = RegExp(
  r'\b(time|TIME|frame|FRAME|FRAMEINDEX|clip_time|obj\.time|obj\.frame|u\.time)\b',
);
final _luaAssignRe = RegExp(
  r'(?:local\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*([^;\n]+)',
);
final _cAssignRe = RegExp(
  r'(?:(?:const|let|var|float|int|vec[234]|mat[234]|bool|f32|i32|u32)\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*(?::[^=]+)?=\s*([^;\n]+)',
);
final _luaPixelShaderCallRe = RegExp(
  r'''obj\.pixelshader\s*\(\s*['"]([A-Za-z0-9_]+)['"][^)]*,\s*\{([^}]*)\}''',
);
final _hlslCbufferRe = RegExp(
  r'cbuffer\s+[A-Za-z0-9_]+\s*(?::[^{]*)?\{([\s\S]*?)\}',
);
final _hlslFieldRe = RegExp(
  r'\b(?:float[234]?|int[234]?|uint[234]?)\s+([A-Za-z_][A-Za-z0-9_]*)\s*;',
);
final _trackNumRe = RegExp(r'^track\d+$');

// Strictly non-creative technical switches (debug logging / script termination).
final _nonCreativeRe = RegExp(
  r'(?:^|[_\s])(debug|terminate|version|license|info|help)(?:$|[_\s])|デバッグ|バージョン|情報表示|強制終了',
  caseSensitive: false,
);

// Only for unweighted synthetic card tie-breaking in splitCardParams.
final _tieBreakerSkipRe = RegExp(
  r'(?:^|[_\s])(seed|resize|height|width|offset|padding|margin)(?:$|[_\s])',
  caseSensitive: false,
);
final _tieBreakerRepRe = RegExp(
  r'(?:^|[_\s])(amount|strength|intensity|radius|size|scale|speed|blur|glow|glitch|angle|power|progress|threshold)(?:$|[_\s])',
  caseSensitive: false,
);

// Stop-words excluded from zero-dictionary self-document token overlap.
const _selfDocStopWords = {
  'the',
  'and',
  'for',
  'with',
  'from',
  'into',
  'that',
  'this',
  'effect',
  'shader',
  'filter',
  'layer',
  'image',
  'input',
  'output',
  'value',
  'param',
  'track',
  'check',
  'select',
  'color',
  'anm2',
  'obj2',
  'wgsl',
  'glsl',
  'script',
};

String _splitCamel(String text) => text
    .replaceAllMapped(RegExp(r'([a-z])([A-Z])'), (m) => '${m[1]} ${m[2]}')
    .replaceAllMapped(
      RegExp(r'([A-Z]+)([A-Z][a-z])'),
      (m) => '${m[1]} ${m[2]}',
    );

Set<String> _docTokens(String text) {
  final spaced = _splitCamel(text);
  final toks = <String>{};
  for (final m in RegExp(r'[A-Za-z]{3,}').allMatches(spaced)) {
    final t = m.group(0)!.toLowerCase();
    if (!_selfDocStopWords.contains(t)) toks.add(t);
  }
  for (final m in RegExp(
    r'[\u3040-\u30ff\u4e00-\u9fff]{2,}',
  ).allMatches(text)) {
    final w = m.group(0)!;
    toks.add(w);
    if (w.length >= 3) {
      for (var i = 0; i < w.length - 1; i++) {
        toks.add(w.substring(i, i + 2));
      }
    }
  }
  return toks;
}

// 5-fold ListNet CV-fitted universal structural weights (902 multi-format
// effects, zero word dictionary). Minor UI calibration: `k_check` capped below
// `k_track`/`k_select` so 2-state toggles do not beat continuous creative dials.
const _wLinearOnly = -0.42;
const _wEarlyRet = 0.34;
const _wRefDens = 0.35;
const _wTimeCoupled = -0.35;
const _wCbNl = 0.14;
const _wEffArg = 0.34;
const _wDeclFront = 1.06;
const _wIsFirstTrack = 0.52;
const _wFolded = -0.32;
const _wHidden = -0.52;
const _wTrack = 0.71;
const _wSelect = 0.38;
const _wCheck = 0.22;
const _wColor = 0.15;
const _wPoint = -0.25;
const _wText = 0.25;
const _wOther = -1.94;
const _wBipolarZero = -0.06;
const _wZeroEdgePos = 0.14;
const _wSelfDoc = 0.28;

Map<String, double> _scoreAndCalibrate(_Parsed parsed) {
  final decls = parsed.decls;
  final body = parsed.codeBody;
  final hasCode = body.trim().length > 20;
  final lines = hasCode ? body.split('\n') : const <String>[];

  // 1. Lightweight Def-Use assignment graph (2-hop forward propagation).
  final varDeps = <String, Set<String>>{};
  final varTime = <String>{};
  if (hasCode) {
    final assignRe = parsed.lang == 'lua' ? _luaAssignRe : _cAssignRe;
    for (final m in assignRe.allMatches(body)) {
      final lhs = m.group(1)!;
      final rhs = m.group(2)!;
      if (const {
        'if',
        'for',
        'while',
        'return',
        'else',
        'elseif',
      }.contains(lhs)) {
        continue;
      }
      final ids = {for (final id in _identRe.allMatches(rhs)) id.group(0)!}
        ..remove(lhs);
      if (ids.isNotEmpty) {
        (varDeps[lhs] ??= <String>{}).addAll(ids);
      }
      if (_timeRe.hasMatch(rhs)) varTime.add(lhs);
    }
  }

  // 2. Lua -> HLSL cbuffer slot mapping.
  final cbufferMap = <String, List<(String, String)>>{};
  if (parsed.lang == 'lua' && parsed.shaders.isNotEmpty) {
    final byShader = {for (final s in parsed.shaders) s.name: s.body};
    for (final m in _luaPixelShaderCallRe.allMatches(body)) {
      final shBody = byShader[m.group(1)!];
      if (shBody == null) continue;
      final cb = _hlslCbufferRe.firstMatch(shBody);
      if (cb == null) continue;
      final slots = [
        for (final f in _hlslFieldRe.allMatches(cb.group(1)!)) f.group(1)!,
      ];
      final args = m
          .group(2)!
          .split(',')
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList();
      for (var i = 0; i < args.length && i < slots.length; i++) {
        for (final id in _identRe.allMatches(args[i])) {
          (cbufferMap[id.group(0)!] ??= []).add((shBody, slots[i]));
        }
      }
    }
  }

  // 3. Raw reference counts for log-density normalization.
  final rawRefs = List<int>.filled(decls.length, 0);
  var maxLogRef = 1.0;
  if (hasCode) {
    for (var i = 0; i < decls.length; i++) {
      final nm = decls[i].name;
      final escaped = RegExp.escape(nm);
      var cnt = RegExp('\\b$escaped\\b').allMatches(body).length;
      if (parsed.lang == 'lua' && _trackNumRe.hasMatch(nm)) {
        cnt += RegExp('\\bobj\\.$escaped\\b').allMatches(body).length;
      }
      rawRefs[i] = cnt;
      final lr = math.log(1 + cnt);
      if (lr > maxLogRef) maxLogRef = lr;
    }
  }

  final docToks = _docTokens('${parsed.title} ${parsed.about}');
  final firstTrackIdx = decls
      .where((d) => d.kind == ParamMetaKind.track && !d.folded)
      .map((d) => d.index)
      .firstOrNull;
  final n = math.max(1, decls.length);
  final decayDenom = math.max(3.0, n * 0.35);

  final rawScores = <String, double>{};
  final hardZero = <String>{};

  for (var i = 0; i < decls.length; i++) {
    final d = decls[i];
    if (d.explicitWeight != null) {
      rawScores[d.name] = d.explicitWeight!.clamp(0.0, 10.0);
      continue;
    }
    if (d.kind == ParamMetaKind.image ||
        _nonCreativeRe.hasMatch('${d.name} ${d.label} ${d.group}')) {
      hardZero.add(d.name);
      continue;
    }

    final cnt = rawRefs[i];
    final nm = d.name;
    final escaped = RegExp.escape(nm);
    final aliases = <String>{
      nm,
      if (parsed.lang == 'lua' && _trackNumRe.hasMatch(nm)) 'obj.$nm',
    };

    var timeCoupled = false;
    var earlyRet = false;
    var cbNl = false;
    var effArg = false;
    var linHits = 0;
    var directNonLinHits = 0;

    if (hasCode) {
      final derived = <String>{...aliases};
      for (var hop = 0; hop < 2; hop++) {
        for (final entry in varDeps.entries) {
          if (entry.value.any(derived.contains)) derived.add(entry.key);
        }
      }
      for (final a in derived) {
        if (varTime.contains(a)) timeCoupled = true;
      }

      final earlyRetRe = RegExp(
        '\\bif\\b[^;\\n]*\\b$escaped\\b[^;\\n]*(?:<=?\\s*0|==\\s*0|!\\s*$escaped)[^;\\n]*\\breturn\\b',
      );
      final effArgRe = RegExp(
        '\\bobj\\.(?:effect|draw|drawpoly|pixelshader|load)\\s*\\([^)\\n]*\\b$escaped\\b',
      );
      final linShiftRe = RegExp(
        '\\b(uv|pos|coord|p|st|tc|texCoord|fragCoord|ox|oy|oz|cx|cy|cz)\\b[^;\\n]{0,24}[+\\-]\\s*[^;\\n]*\\b$escaped\\b'
        '|\\b$escaped\\b\\s*[+\\-]\\s*[^;\\n]{0,24}\\b(uv|pos|coord|p|st|tc|texCoord|fragCoord|ox|oy|oz|cx|cy|cz)\\b',
      );
      for (final line in lines) {
        if (!aliases.any(line.contains)) continue;
        if (_timeRe.hasMatch(line)) timeCoupled = true;
        if (earlyRetRe.hasMatch(line)) earlyRet = true;
        if (_nlOpRe.hasMatch(line)) directNonLinHits++;
        if (effArgRe.hasMatch(line)) {
          effArg = true;
          directNonLinHits++;
        }
        if (linShiftRe.hasMatch(line)) linHits++;
      }

      for (final a in derived) {
        for (final (shBody, hVar)
            in cbufferMap[a] ?? const <(String, String)>[]) {
          final hRe = RegExp('\\b${RegExp.escape(hVar)}\\b');
          for (final sln in shBody.split('\n')) {
            if (hRe.hasMatch(sln) && _nlOpRe.hasMatch(sln)) {
              cbNl = true;
              directNonLinHits++;
            }
          }
        }
      }

      if (cnt == 0 && !cbNl) {
        hardZero.add(d.name);
        continue;
      }
    }

    final linearOnly = hasCode && linHits > 0 && directNonLinHits == 0;
    final refDens = hasCode ? math.log(1 + cnt) / maxLogRef : 0.0;
    final declFront = math.exp(-d.index / decayDenom);
    final isFirstTrack = d.index == firstTrackIdx;
    final bipolarZero =
        d.kind == ParamMetaKind.track &&
        d.low < 0 &&
        d.high > 0 &&
        d.usual.abs() < 1e-6;
    final zeroEdgePos =
        d.kind == ParamMetaKind.track &&
        d.low >= 0 &&
        d.high > d.low &&
        (d.usual - d.low).abs() < 1e-6;

    final pToks = _docTokens('${d.name} ${d.label}');
    var overlap = 0;
    for (final t in pToks) {
      if (docToks.contains(t)) overlap++;
    }
    final selfDoc = overlap > 0 ? math.min(1.0, overlap / 1.5) : 0.0;

    final kindWeight = switch (d.kind) {
      ParamMetaKind.track => _wTrack,
      ParamMetaKind.select => _wSelect,
      ParamMetaKind.check => _wCheck,
      ParamMetaKind.color => _wColor,
      ParamMetaKind.point => _wPoint,
      ParamMetaKind.text => _wText,
      ParamMetaKind.image || ParamMetaKind.other => _wOther,
    };

    final score =
        kindWeight +
        _wDeclFront * declFront +
        (isFirstTrack ? _wIsFirstTrack : 0.0) +
        (d.folded ? _wFolded : 0.0) +
        (d.hiddenCount > 0 ? _wHidden : 0.0) +
        (linearOnly ? _wLinearOnly : 0.0) +
        (earlyRet ? _wEarlyRet : 0.0) +
        _wRefDens * refDens +
        (timeCoupled ? _wTimeCoupled : 0.0) +
        (cbNl ? _wCbNl : 0.0) +
        (effArg ? _wEffArg : 0.0) +
        (bipolarZero ? _wBipolarZero : 0.0) +
        (zeroEdgePos ? _wZeroEdgePos : 0.0) +
        _wSelfDoc * selfDoc;

    rawScores[d.name] = score;
  }

  return _calibrateToNipponSteps(decls, rawScores, hardZero);
}

/// Maps continuous structural scores cleanly into the Inspector's 0..9.5 scale
/// while keeping explicit `@weight(N)` verbatim and respecting calm coloring
/// density (浅黄 >= 8, 撫子 6..8, 青磁 4..6, plain < 4).
Map<String, double> _calibrateToNipponSteps(
  List<_Decl> decls,
  Map<String, double> rawScores,
  Set<String> hardZero,
) {
  final out = <String, double>{};
  final explicitSet = {
    for (final d in decls)
      if (d.explicitWeight != null) d.name,
  };
  final scored = [
    for (final d in decls)
      if (!hardZero.contains(d.name) &&
          !explicitSet.contains(d.name) &&
          rawScores.containsKey(d.name))
        (d, rawScores[d.name]!),
  ]..sort((a, b) => b.$2.compareTo(a.$2));

  final mapped = <String, double>{};
  for (final d in decls) {
    if (d.explicitWeight != null) {
      mapped[d.name] = d.explicitWeight!.clamp(0.0, 10.0);
    } else if (hardZero.contains(d.name)) {
      mapped[d.name] = 0.0;
    }
  }

  if (scored.isNotEmpty) {
    final top = scored.first.$2;
    final bottom = scored.last.$2;
    final span = math.max(0.65, top - bottom);
    final total = scored.length;
    final maxGold = total <= 3 ? 1 : 2;
    final maxPink = total <= 5 ? 2 : 3;
    final maxTeal = math.min(6, math.max(2, (total * 0.35).ceil()));
    var goldCount = 0;
    var pinkCount = 0;
    var tealCount = 0;

    for (final (d, raw) in scored) {
      // Soft normalized 0..9.5 mapping from relative structural margin.
      final rel = ((raw - bottom) / span).clamp(0.0, 1.0);
      final gapFromTop = top - raw;
      var w = 1.5 + rel * 8.0;
      if (d.folded || d.hiddenCount > 0) {
        w = math.min(w, 5.5);
      }
      if (d.kind == ParamMetaKind.check && total >= 3) {
        w = math.min(w, 3.8);
      }
      if (w >= 8.0) {
        if (goldCount >= maxGold || gapFromTop > 0.45) {
          w = math.min(w, 7.6);
        } else {
          goldCount++;
        }
      }
      if (w >= 6.0 && w < 8.0) {
        if (pinkCount >= maxPink) {
          w = math.min(w, 5.6);
        } else {
          pinkCount++;
        }
      }
      if (w >= 4.0 && w < 6.0) {
        if (tealCount >= maxTeal) {
          w = math.min(w, 3.5);
        } else {
          tealCount++;
        }
      }
      mapped[d.name] = (w * 10).round() / 10.0;
    }
  }

  for (final d in decls) {
    final w = mapped[d.name] ?? 0.0;
    out[d.name] = w;
    if (d.kind == ParamMetaKind.color) {
      out['${d.name}_x'] = w;
      out['${d.name}_y'] = w;
      out['${d.name}_z'] = w;
      out['${d.name}_r'] = w;
      out['${d.name}_g'] = w;
      out['${d.name}_b'] = w;
    } else if (d.kind == ParamMetaKind.point) {
      out['${d.name}_x'] = w;
      out['${d.name}_y'] = w;
    }
  }
  return out;
}
