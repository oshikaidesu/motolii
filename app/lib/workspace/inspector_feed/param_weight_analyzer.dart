// Static code analyzer estimating per-parameter visual importance weights (0..10)
// for AviUtl (.anm2/.obj2/.anm/.obj), ISF (.fs), WGSL (.wgsl), and JS/p5 (.js/.mjs).
import 'dart:convert';
import 'dart:math' as math;

import 'package:motolii/storage/disk.dart' show modifiedOf;
import 'package:motolii/storage/shelf/shelf_disk.dart' show readBytes;

/// Estimates visual importance weights (`0..10`) for each declared parameter of
/// an effect/script file using multi-layer static analysis:
///   1. Parameter & UI structure parsing (order, groups, folds, `--hide@`, types)
///   2. Lightweight 2-hop dataflow & visual sink reachability (Lua/GLSL/WGSL/HLSL/JS)
///   3. Default-off toggle gating & no-op master-mix detection
///   4. Bilingual (EN + JA) semantic priors & per-card contrast calibration
abstract final class ParamWeightAnalyzer {
  static final _cache = <String, (int, Map<String, double>)>{};

  /// Clears the file mtime cache (for tests).
  static void clearCache() => _cache.clear();

  /// Analyzes [filePath] (may include `#section` for AviUtl `@` scripts) and
  /// returns weights keyed by raw parameter name (without `js_<stem>_` prefix).
  static Map<String, double> analyzeFile(String filePath) {
    final hash = filePath.indexOf('#', filePath.lastIndexOf('/') + 1);
    final diskPath = hash >= 0 ? filePath.substring(0, hash) : filePath;
    final section = hash >= 0 ? filePath.substring(hash + 1) : '';
    final mod = modifiedOf(diskPath);
    if (mod == null) return const {};
    final mtime = mod.millisecondsSinceEpoch;
    final cached = _cache[filePath];
    if (cached != null && cached.$1 == mtime) return cached.$2;

    final source = _readTextSafe(diskPath);
    if (source.isEmpty) return const {};
    final result = analyzeSource(
      source,
      extension: _extOf(diskPath),
      section: section,
    );
    if (_cache.length >= 256) _cache.remove(_cache.keys.first);
    _cache[filePath] = (mtime, result);
    return result;
  }

  /// Pure in-memory analysis entry point (used by [analyzeFile] and unit tests).
  static Map<String, double> analyzeSource(
    String source, {
    required String extension,
    String section = '',
  }) {
    final ext = extension.toLowerCase();
    final _Parsed? parsed = switch (ext) {
      '.anm2' || '.obj2' || '.anm' || '.obj' => _parseAviutl(source, section),
      '.fs' => _parseIsf(source),
      '.wgsl' => _parseWgsl(source),
      '.js' || '.mjs' => _parseJs(source),
      _ => null,
    };
    if (parsed == null || parsed.decls.isEmpty) return const {};
    return _scoreAndCalibrate(parsed);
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

enum _ParamKind { track, select, color, check, text, point, image, other }

class _Decl {
  _Decl({
    required this.name,
    required this.label,
    required this.kind,
    required this.index,
    this.group = '',
    this.folded = false,
    this.explicitOpenGroup = false,
    this.isFirstInGroup = false,
    this.low = 0,
    this.high = 1,
    this.usual = 0,
    this.defaultBool = false,
    this.choiceCount = 0,
    this.colorUnset = false,
  });

  final String name;
  final String label;
  final _ParamKind kind;
  final int index;
  final String group;
  final bool folded;
  final bool explicitOpenGroup;
  final bool isFirstInGroup;
  final double low;
  final double high;
  final double usual;
  final bool defaultBool;
  final int choiceCount;
  final bool colorUnset;

  final List<String> hiddenBy = [];
  int hidesOthers = 0;
}

class _Parsed {
  _Parsed({
    required this.lang,
    required this.decls,
    required this.codeBody,
    this.shaderBodies = const [],
  });

  final String lang; // 'lua' | 'glsl' | 'wgsl' | 'js'
  final List<_Decl> decls;
  final String codeBody;
  final List<String> shaderBodies;
}

// ---------------------------------------------------------------------------
// Language parsers
// ---------------------------------------------------------------------------

final _aviutlDirectiveRe = RegExp(
  r'^--(track|check|checksection|select|color|text|string|font|file|value|figure)(?:@([A-Za-z_][A-Za-z0-9_]*)|(\d+))?:(.*)$',
);
final _aviutlHideRe = RegExp(r'^--hide@([A-Za-z_][A-Za-z0-9_]*):(.*)$');
final _pixelShaderBlockRe = RegExp(r'--\[\[pixelshader@[^\n]*\n([\s\S]*?)\]\]');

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

_Parsed _parseAviutl(String source, String section) {
  final text = _extractAviutlSection(source, section);
  final shaders = <String>[];
  final bodyWithoutShaders = text.replaceAllMapped(_pixelShaderBlockRe, (m) {
    shaders.add(_stripCComments(m.group(1) ?? ''));
    return '';
  });

  final decls = <_Decl>[];
  final byName = <String, _Decl>{};
  final hideLinks = <(String, String)>[];
  final codeLines = <String>[];

  var curGroup = '';
  var curFolded = false;
  var curExplicitOpen = false;
  var firstInGroup = false;
  var seenGroup = false;

  for (final raw in bodyWithoutShaders.split('\n')) {
    final line = raw.endsWith('\r') ? raw.substring(0, raw.length - 1) : raw;
    final trimmed = line.trim();

    if (trimmed == '--group' || trimmed.startsWith('--group:')) {
      final rest = trimmed.length > 8 ? trimmed.substring(8).trim() : '';
      if (rest.isEmpty) {
        curGroup = '';
        curFolded = false;
        curExplicitOpen = false;
        firstInGroup = false;
      } else {
        final comma = rest.indexOf(',');
        final gname = (comma < 0 ? rest : rest.substring(0, comma)).trim();
        final flag = comma < 0 ? '' : rest.substring(comma + 1).trim();
        final explicitFalse = flag == 'false' || flag == '0';
        final explicitTrue = flag == 'true' || flag == '1';
        final keepOpen = !explicitFalse && !seenGroup && decls.isEmpty;
        seenGroup = true;
        curGroup = gname;
        curFolded = !keepOpen;
        curExplicitOpen = explicitTrue;
        firstInGroup = true;
      }
      continue;
    }

    if (trimmed.startsWith('--hide@')) {
      final m = _aviutlHideRe.firstMatch(trimmed);
      if (m != null) {
        hideLinks.add((m.group(1)!, m.group(2)!.trim()));
      }
      continue;
    }

    if (trimmed.startsWith('--dialog:')) {
      _parseAviutlDialog(
        trimmed.substring(9),
        decls,
        byName,
        curGroup,
        curFolded,
        curExplicitOpen,
      );
      firstInGroup = false;
      continue;
    }

    final dm = _aviutlDirectiveRe.firstMatch(trimmed);
    if (dm != null) {
      final rawKind = dm.group(1)!;
      final named = dm.group(2);
      final numIdx = dm.group(3);
      final rest = dm.group(4)!.trim();
      final varName = named ?? '$rawKind${numIdx ?? ''}';
      if (varName.isEmpty || rawKind == 'value' || rawKind == 'file') continue;

      final parts = rest.split(',').map((s) => s.trim()).toList();
      final rawLabel = parts.isEmpty ? varName : parts.first;
      final eq = rawLabel.indexOf('=');
      final label = (eq >= 0 ? rawLabel.substring(0, eq) : rawLabel).trim();

      _Decl? decl;
      if (rawKind == 'track') {
        final lo = parts.length > 1 ? (double.tryParse(parts[1]) ?? 0) : 0.0;
        final hi = parts.length > 2
            ? (double.tryParse(parts[2]) ?? 100)
            : 100.0;
        final def = parts.length > 3 ? (double.tryParse(parts[3]) ?? lo) : lo;
        decl = _Decl(
          name: varName,
          label: label,
          kind: _ParamKind.track,
          index: decls.length,
          group: curGroup,
          folded: curFolded,
          explicitOpenGroup: curExplicitOpen,
          isFirstInGroup: firstInGroup,
          low: lo,
          high: hi,
          usual: def,
        );
      } else if (rawKind == 'check' || rawKind == 'checksection') {
        final defStr = parts.length > 1 ? parts[1].toLowerCase() : '0';
        final on = defStr == 'true' || (double.tryParse(defStr) ?? 0) != 0;
        decl = _Decl(
          name: varName,
          label: label,
          kind: _ParamKind.check,
          index: decls.length,
          group: curGroup,
          folded: curFolded,
          explicitOpenGroup: curExplicitOpen,
          isFirstInGroup: firstInGroup,
          defaultBool: on,
          usual: on ? 1 : 0,
        );
      } else if (rawKind == 'select') {
        final choices = math.max(0, parts.length - 1);
        final def = eq >= 0
            ? (double.tryParse(rawLabel.substring(eq + 1).trim()) ?? 0)
            : 0.0;
        decl = _Decl(
          name: varName,
          label: label,
          kind: _ParamKind.select,
          index: decls.length,
          group: curGroup,
          folded: curFolded,
          explicitOpenGroup: curExplicitOpen,
          isFirstInGroup: firstInGroup,
          usual: def,
          choiceCount: choices,
        );
      } else if (rawKind == 'color') {
        final unset = parts.length < 2 || parts[1] == 'nil';
        decl = _Decl(
          name: varName,
          label: label,
          kind: _ParamKind.color,
          index: decls.length,
          group: curGroup,
          folded: curFolded,
          explicitOpenGroup: curExplicitOpen,
          isFirstInGroup: firstInGroup,
          colorUnset: unset,
        );
      } else if (rawKind == 'text' ||
          rawKind == 'string' ||
          rawKind == 'font') {
        decl = _Decl(
          name: varName,
          label: label,
          kind: _ParamKind.text,
          index: decls.length,
          group: curGroup,
          folded: curFolded,
          explicitOpenGroup: curExplicitOpen,
          isFirstInGroup: firstInGroup,
        );
      }
      if (decl != null && !byName.containsKey(decl.name)) {
        decls.add(decl);
        byName[decl.name] = decl;
        firstInGroup = false;
      }
      continue;
    }

    if (trimmed.startsWith('--')) continue;
    final cIdx = line.indexOf('--');
    codeLines.add(cIdx >= 0 ? line.substring(0, cIdx) : line);
  }

  for (final (child, cond) in hideLinks) {
    final cDecl = byName[child];
    if (cDecl == null) continue;
    cDecl.hiddenBy.add(cond);
    for (final m in _identRe.allMatches(cond)) {
      final pDecl = byName[m.group(0)!];
      if (pDecl != null && pDecl.name != child) pDecl.hidesOthers++;
    }
  }

  return _Parsed(
    lang: 'lua',
    decls: decls,
    codeBody: codeLines.join('\n'),
    shaderBodies: shaders,
  );
}

void _parseAviutlDialog(
  String rest,
  List<_Decl> decls,
  Map<String, _Decl> byName,
  String curGroup,
  bool curFolded,
  bool curExplicitOpen,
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
    final _ParamKind kind;
    var def = 0.0;
    var defBool = false;
    if (rawLabel.contains('/chk')) {
      kind = _ParamKind.check;
      defBool = (double.tryParse(expr) ?? 0) != 0;
      def = defBool ? 1 : 0;
    } else if (rawLabel.contains('/col')) {
      kind = _ParamKind.color;
    } else if (double.tryParse(expr) case final n?) {
      kind = _ParamKind.track;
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
      explicitOpenGroup: curExplicitOpen,
      low: -1000,
      high: 1000,
      usual: def,
      defaultBool: defBool,
    );
    decls.add(d);
    byName[d.name] = d;
  }
}

final _isfHeaderRe = RegExp(r'/\*(\s*\{[\s\S]*?\})\s*\*/');

_Parsed? _parseIsf(String source) {
  final hm = _isfHeaderRe.firstMatch(source);
  if (hm == null) return null;
  Map<String, dynamic> meta;
  try {
    final raw = hm.group(1)!;
    final cleaned = raw.replaceAll(RegExp(r',\s*([}\]])'), r'$1');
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
    final label = item['LABEL']?.toString() ?? name;
    final kind = switch (type) {
      'float' || 'int' => _ParamKind.track,
      'long' => _ParamKind.select,
      'bool' || 'event' => _ParamKind.check,
      'color' => _ParamKind.color,
      'point2d' => _ParamKind.point,
      'image' || 'audio' || 'audiofft' => _ParamKind.image,
      _ => _ParamKind.other,
    };
    final lo = (item['MIN'] is num) ? (item['MIN'] as num).toDouble() : 0.0;
    final hi = (item['MAX'] is num) ? (item['MAX'] as num).toDouble() : 1.0;
    final defVal = item['DEFAULT'];
    final usual = defVal is num ? defVal.toDouble() : lo;
    final defBool = defVal == true || (defVal is num && defVal != 0);
    final vals = item['VALUES'];
    decls.add(
      _Decl(
        name: name,
        label: label,
        kind: kind,
        index: decls.length,
        low: lo,
        high: hi,
        usual: usual,
        defaultBool: defBool,
        choiceCount: vals is List ? vals.length : 0,
      ),
    );
  }
  final body = _stripCComments(source.substring(hm.end));
  return _Parsed(lang: 'glsl', decls: decls, codeBody: body);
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

_Parsed _parseWgsl(String source) {
  final decls = <_Decl>[];
  final byName = <String, _Decl>{};
  var curGroup = '';
  var curFolded = false;
  var seenGroup = false;

  for (final raw in source.split('\n')) {
    final trimmed = raw.trim();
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
      'track' => _ParamKind.track,
      'check' => _ParamKind.check,
      'select' => _ParamKind.select,
      'color' => _ParamKind.color,
      'text' || 'string' => _ParamKind.text,
      'point' => _ParamKind.point,
      'picture' || 'sound' => _ParamKind.image,
      _ => _ParamKind.other,
    };
    final lo = parts.length > 1 ? (double.tryParse(parts[1]) ?? 0) : 0.0;
    final hi = parts.length > 2 ? (double.tryParse(parts[2]) ?? 1) : 1.0;
    final usual = parts.length > 3 ? (double.tryParse(parts[3]) ?? lo) : lo;
    final defBool =
        parts.length > 1 &&
        (parts[1] == 'true' || (double.tryParse(parts[1]) ?? 0) != 0);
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
      defaultBool: defBool,
      choiceCount: rawKind == 'select' ? math.max(0, parts.length - 1) : 0,
    );
    decls.add(d);
    byName[name] = d;
  }

  // Parse annotated WGSL uniform structs (`struct Knobs { @range(...) x: f32, }`).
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
      double? pLo, pHi, pUsual;

      void resetPending() {
        pendingLabel = null;
        pendingFold = null;
        pendingAdvanced = false;
        pendingAuto = false;
        pendingToggle = false;
        pendingChoices = 0;
        pLo = pHi = pUsual = null;
      }

      for (final rawLine in (sm.group(1) ?? '').split('\n')) {
        final line = rawLine.replaceFirst(RegExp(r'//.*$'), '').trim();
        if (line.isEmpty) continue;

        // Collect all `@attr(...)` annotations on this line.
        var rest = line;
        for (final am in _wgslAttrRe.allMatches(line)) {
          final attr = am.group(1)!.toLowerCase();
          final args = (am.group(2) ?? '').trim();
          if (attr == 'auto' || attr == 'builtin' || attr == 'location') {
            pendingAuto = true;
          } else if (attr == 'label') {
            pendingLabel = args.replaceAll('"', '').replaceAll("'", '').trim();
          } else if (attr == 'advanced') {
            pendingAdvanced = true;
            if (args.isNotEmpty) {
              pendingFold = args.replaceAll('"', '').replaceAll("'", '').trim();
            }
          } else if (attr == 'toggle') {
            pendingToggle = true;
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
          rest = rest.replaceFirst(am.group(0)!, '').trim();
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
            ? _ParamKind.select
            : (pendingToggle || ty == 'bool')
            ? _ParamKind.check
            : (ty.startsWith('vec3') || ty.startsWith('vec4'))
            ? _ParamKind.color
            : ty.startsWith('vec2')
            ? _ParamKind.point
            : _ParamKind.track;
        final lo = pLo ?? 0.0;
        final hi = pHi ?? 1.0;
        final usual = pUsual ?? lo;
        final d = _Decl(
          name: name,
          label: pendingLabel ?? name,
          kind: kind,
          index: decls.length,
          group: pendingFold ?? (pendingAdvanced ? 'Advanced' : ''),
          folded: pendingAdvanced,
          low: lo,
          high: hi,
          usual: usual,
          defaultBool: usual != 0,
          choiceCount: pendingChoices,
        );
        decls.add(d);
        byName[name] = d;
        resetPending();
      }
    }
  }

  final bodySrc = structEnd > 0 ? source.substring(structEnd) : source;
  return _Parsed(
    lang: 'wgsl',
    decls: decls,
    codeBody: _stripCComments(bodySrc),
  );
}

_Parsed _parseJs(String source) {
  final wgslStyle = _parseWgsl(source);
  return _Parsed(
    lang: 'js',
    decls: wgslStyle.decls,
    codeBody: _stripCComments(source),
  );
}

String _stripCComments(String src) {
  return src
      .replaceAll(RegExp(r'/\*[\s\S]*?\*/'), ' ')
      .replaceAll(RegExp(r'//[^\n]*'), '');
}

// ---------------------------------------------------------------------------
// Multi-layer static scoring & per-card calibration
// ---------------------------------------------------------------------------

final _identRe = RegExp(r'\b[A-Za-z_][A-Za-z0-9_]*\b');

const _skipBridgeVars = {
  'i',
  'j',
  'k',
  'n',
  'm',
  'x',
  'y',
  'z',
  'w',
  'h',
  't',
  'u',
  'v',
  'p',
  'q',
  'r',
  'g',
  'b',
  'a',
  'c',
  'd',
  's',
  'f',
  'uv',
  'st',
  'pos',
  'col',
  'color',
  'rgb',
  'rgba',
  'out',
  'res',
  'ret',
  'val',
  'tmp',
  'temp',
  'obj',
  'math',
  'string',
  'table',
  'float',
  'float2',
  'float3',
  'float4',
  'vec2',
  'vec3',
  'vec4',
  'int',
  'uint',
  'bool',
  'true',
  'false',
  'nil',
  'null',
  'if',
  'then',
  'else',
  'elseif',
  'end',
  'for',
  'while',
  'do',
  'return',
  'local',
  'function',
  'let',
  'var',
  'const',
  'in',
  'and',
  'or',
  'not',
  'self',
  'this',
  'select',
  'f32',
  'i32',
  'u32',
  'max',
  'min',
  'abs',
  'clamp',
  'saturate',
};

final _luaAssignRe = RegExp(
  r'^\s*(?:local\s+)?([A-Za-z_][A-Za-z0-9_]*(?:\s*,\s*[A-Za-z_][A-Za-z0-9_]*)*)\s*=\s*(.+)$',
);
final _cAssignRe = RegExp(
  r'^\s*(?:(?:const|let|var|float|int|uint|bool|vec[234]|float[234]|f32|i32|u32|auto)\s+)?([A-Za-z_][A-Za-z0-9_]*)(?:\s*:\s*[A-Za-z0-9_<>]+)?\s*(?:\+|-|\*|/)?=\s*(.+?);?\s*$',
);
final _luaTableFieldRe = RegExp(
  r'([A-Za-z_][A-Za-z0-9_]*)\s*=\s*([A-Za-z_][A-Za-z0-9_]*)',
);

final _sinkPrimaryRe = RegExp(
  r'(gl_FragColor|sk_FragColor|IMG_NORM_PIXEL|IMG_PIXEL|textureSample|texture2D|\.Sample\s*\(|'
  r'\breturn\s+(?:vec[34]|float[34])|\bmix\s*\(|\blerp\s*\(|'
  r'\bobj\.(?:ox|oy|oz|rx|ry|rz|zoom|sx|sy|sz|alpha|draw|drawpoly|effect|pixelshader|load|setfont|putpixeldata)\b|'
  r'\b(?:translate|rotate|scale|fill|stroke|rect|ellipse|circle|line|vertex|bezier)\s*\()',
);
final _sinkUvRe = RegExp(
  r'(?:IMG_NORM_PIXEL|IMG_PIXEL|textureSample|texture2D|\.Sample)\s*\([^;]*\)|'
  r'\b(?:uv|coord|st|p)\s*(?:\+|-|\*|/)?=',
);
final _sinkMathRe = RegExp(
  r'\b(?:sin|cos|tan|atan2?|pow|exp|log|sqrt|smoothstep|step|floor|fract|mod|fmod|'
  r'length|distance|dot|cross|reflect|refract|noise|snoise|fbm|hash|hsv2rgb|rgb2hsv|'
  r'RGB|HSV|math\.(?:sin|cos|rad|pow|exp|sqrt|floor|atan2?))\s*\(',
);
final _modCallRe = RegExp(r'\b([A-Za-z_][A-Za-z0-9_]*)\s*=\s*obj\.module\s*\(');
final _multiLineCallRe = RegExp(
  r'(?:obj\.(?:pixelshader|effect|draw|drawpoly|load)|[A-Za-z_][A-Za-z0-9_]*\.[A-Za-z_][A-Za-z0-9_]*)\s*\(',
);

final _hardZeroRe = RegExp(
  r'^(?:endimage|inputimage|startimage|backdrop|pi|_0|debug|debuglog|debug_log|debug_mode|verbose|version|info|ref_layer|reflayer|terminate)$|'
  r'デバッグ|終端|バージョン',
  caseSensitive: false,
);

final _masterMixNameRe = RegExp(
  r'^(?:intensity|mix|opacity|blend|effect_opacity|alpha)$',
  caseSensitive: false,
);

final _strongSemanticRe = RegExp(
  r'(?:^|_|\b)(?:progress|amount|amt|strength|str|intensity|amplitude|amp|radius|size|scale|zoom|'
  r'threshold|thresh|th|count|num|parts|density|distortion|displace|glitch|crush|blur|glow|bloom|'
  r'exposure|contrast|saturation|vibrance|temperature|tint|gamma|wave|ripple|twist|swirl|vortex|'
  r'mosaic|halftone|dither|noise|grain|scratch|decay|echo|trail|fade|speed|rate|freq|frequency|'
  r'phase|angle|rot|rotx|roty|rotz|rotation|direction|dir|shape|pattern|sort|quality|compression|'
  r'stroke|thickness|width|height|distance|dist|spread|depth|length|spacing|gap|interval|level|'
  r'vertices|star|columns|rows|grid|cell|pixel|block|typing|lift|shift|cycle|mix|blend|power|gain|'
  r'force|darkness|snow|tracking|vhs|sharpen|chroma|luma|scanline)(?:$|_|\b|\d)|'
  r'強さ|強度|量|サイズ|大きさ|半径|拡大|太さ|幅|高さ|距離|間隔|数|個数|密度|移動量|量子化|'
  r'歪み|グリッチ|破壊|ぼかし|発光|露出|コントラスト|彩度|色温度|色相|閾値|しきい値|波|振幅|'
  r'ノイズ|減衰|残像|速度|入力速度|文字サイズ|角度|回転|方向|形状|品質|圧縮|ソート|文章|対象文字|進行|濃度',
  caseSensitive: false,
);

final _weakSemanticRe = RegExp(
  r'(?:^|_|\b)(?:seed|random_seed|center|cx|cy|anchor|pivot|origin|margin|pad|padding|expand|'
  r'border|wrap|clamp|clip|overflow|res|resolution|steps|iter|iterations|loop_count|samples|sample_count|'
  r'pass_count|precision|quality_mode|max_mpx|cache|bilinear|bi|aa|antialias|color_space|col_space|'
  r'keep|preserve|pause|fix|fixed|invert|reverse|rev|flip|mirror|cursor|underline|'
  r'replace_min|replace_max|range_start|range_end|bypass|restart|resize|log|mask|single|'
  r'anisotropy|vert_blend|alpha_mode)(?:$|_|\b|\d)|'
  r'シード|乱数|中心|基準座標|位置を変更|余白|範囲開始|範囲終了|開始位置|終了位置|'
  r'解像度|分割数|色空間|品質モード|保持|反転|固定|スキップ|完了後|カーソル|下線|未確定|リサイズ|マスク|単一|その他',
  caseSensitive: false,
);

// Strong modifiers that override any co-occurring strong noun (e.g. `resize_height`
// is a resize control, not a primary height control; `cursor_height_scale` is cursor).
final _overrideWeakRe = RegExp(
  r'(?:^|_|\b)(?:resize|cursor|underline|seed|random_seed|margin|pad|padding|bypass|restart|cache|loop_count|sample_count|pass_count|quality_mode|color_space|col_space|anisotropy|alpha_mode)(?:$|_|\b|\d)|'
  r'リサイズ|カーソル|下線|未確定|シード|乱数|余白|色空間|スキップ',
  caseSensitive: false,
);

final _auxGroupRe = RegExp(
  r'その他|高度|詳細|オプション|デバッグ|カーソル|未確定|リサイズ|アルファ|バイパス|マーカー|'
  r'advanced|debug|option|other|misc|extra|cursor|resize|alpha|bypass',
  caseSensitive: false,
);

final _togglePrefixRe = RegExp(
  r'^(?:use_|enable_|is_|show_|has_)?(.+?)(?:_enable|_enabled|_on|_active)?$',
  caseSensitive: false,
);

/// Analyzes one code body (Lua, GLSL, WGSL, HLSL, or JS) and adds dataflow
/// sink scores + reference counts into [sinkScore] and [refCount].
void _analyzeCodeBlock({
  required String code,
  required String lang,
  required Set<String> targetNames,
  required Map<String, Set<String>> aliasToParam,
  required Map<String, Set<String>> paramAliases,
  required Map<String, int> refCount,
  required Map<String, int> gatedCount,
  required Map<String, int> ungatedCount,
  required Map<String, double> sinkScore,
  required Set<String> defaultOffChecks,
  required Set<String> modVars,
}) {
  final lines = code.split('\n');
  final varDeps = <String, Set<String>>{};
  final gateStack = <bool>[];
  var inDefaultOffGate = false;
  final assignRe = lang == 'lua' ? _luaAssignRe : _cAssignRe;

  String? currentTableVar;
  final tableMembers = <String, Set<String>>{};

  // Resolve any identifier (param name or alias) back to its owning param(s).
  Iterable<String> ownersOf(String id) sync* {
    if (targetNames.contains(id)) yield id;
    final aliased = aliasToParam[id];
    if (aliased != null) yield* aliased;
  }

  for (final rawLine in lines) {
    final line = rawLine.trim();
    if (line.isEmpty) continue;

    if (lang == 'lua') {
      if (line.startsWith('if ') || line.startsWith('elseif ')) {
        final cond = line.split('then').first;
        final isOff = _condRequiresDefaultOff(cond, defaultOffChecks);
        if (line.startsWith('if ')) {
          gateStack.add(isOff);
        } else if (gateStack.isNotEmpty) {
          gateStack[gateStack.length - 1] = isOff;
        }
        inDefaultOffGate = gateStack.any((g) => g);
      } else if (line == 'else') {
        if (gateStack.isNotEmpty) gateStack[gateStack.length - 1] = false;
        inDefaultOffGate = gateStack.any((g) => g);
      } else if (line == 'end' || line.startsWith('end ')) {
        if (gateStack.isNotEmpty) gateStack.removeLast();
        inDefaultOffGate = gateStack.any((g) => g);
      }
    } else {
      if (RegExp(r'^\s*if\s*[\(\s]').hasMatch(line) && line.contains('{')) {
        gateStack.add(_condRequiresDefaultOff(line, defaultOffChecks));
        inDefaultOffGate = gateStack.any((g) => g);
      } else if (line.contains('}')) {
        if (gateStack.isNotEmpty) gateStack.removeLast();
        inDefaultOffGate = gateStack.any((g) => g);
      }
    }

    if (lang == 'lua') {
      final tm = RegExp(r'^(?:local\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*\{')
          .firstMatch(line);
      if (tm != null) {
        currentTableVar = tm.group(1)!;
        tableMembers.putIfAbsent(currentTableVar, () => <String>{});
      }
      if (currentTableVar != null) {
        for (final fm in _luaTableFieldRe.allMatches(line)) {
          for (final p in ownersOf(fm.group(2)!)) {
            tableMembers[currentTableVar]!.add(p);
          }
        }
        if (line.contains('}')) currentTableVar = null;
      }
    }

    final am = assignRe.firstMatch(line);
    if (am != null) {
      final lhsList = am.group(1)!.split(',').map((s) => s.trim());
      final rhs = am.group(2)!;
      final rhsIdents = _extractIdents(rhs);
      for (final lhs in lhsList) {
        if (lhs.isEmpty ||
            _skipBridgeVars.contains(lhs) ||
            targetNames.contains(lhs)) {
          continue;
        }
        (varDeps[lhs] ??= <String>{}).addAll(rhsIdents);
        for (final id in rhsIdents) {
          for (final p in ownersOf(id)) {
            if (lhs.length >= 3) {
              paramAliases[p]!.add(lhs);
              (aliasToParam[lhs] ??= <String>{}).add(p);
            }
          }
        }
      }
    }

    final lineIdents = _extractIdents(line);
    for (final id in lineIdents) {
      for (final p in ownersOf(id)) {
        refCount[p] = (refCount[p] ?? 0) + 1;
        if (inDefaultOffGate) {
          gatedCount[p] = (gatedCount[p] ?? 0) + 1;
        } else {
          ungatedCount[p] = (ungatedCount[p] ?? 0) + 1;
        }
      }
    }
  }

  // Build 2-hop forward taint sets per parameter.
  final taint = <String, Set<String>>{};
  for (final p in targetNames) {
    final s = <String>{p, ...?paramAliases[p]};
    for (final MapEntry(key: v, value: deps) in varDeps.entries) {
      if (deps.any(s.contains)) s.add(v);
    }
    final hop1 = Set<String>.from(s);
    for (final MapEntry(key: v, value: deps) in varDeps.entries) {
      if (deps.any(hop1.contains)) s.add(v);
    }
    taint[p] = s;
  }

  // Scan statements and accumulate logarithmic sink scores so heavy dataflow
  // hubs separate cleanly from one-off auxiliary uses.
  final primaryHits = <String, int>{for (final p in targetNames) p: 0};
  final mathHits = <String, int>{for (final p in targetNames) p: 0};
  final modPassed = <String>{};
  for (final rawLine in lines) {
    final line = rawLine.trim();
    if (line.isEmpty) continue;
    final primary = _sinkPrimaryRe.hasMatch(line);
    final uvSink = _sinkUvRe.hasMatch(line);
    final mathOp = _sinkMathRe.hasMatch(line);
    final modCall = modVars.any((mv) => line.contains('$mv.'));
    if (!primary && !uvSink && !mathOp && !modCall) continue;

    final lineIdents = _extractIdents(line);
    if (modCall) {
      for (final id in lineIdents) {
        if (tableMembers.containsKey(id)) modPassed.addAll(tableMembers[id]!);
      }
    }

    for (final p in targetNames) {
      final tset = taint[p]!;
      if (!lineIdents.any(tset.contains)) continue;
      if (primary || uvSink) {
        primaryHits[p] = (primaryHits[p] ?? 0) + 1;
      } else if (modCall) {
        primaryHits[p] = (primaryHits[p] ?? 0) + 1;
      } else if (mathOp) {
        mathHits[p] = (mathHits[p] ?? 0) + 1;
      }
    }
  }

  // Also capture multi-line `obj.pixelshader(...)` / `mod.fn(...)` argument lists.
  if (lang == 'lua') {
    for (final m in _multiLineCallRe.allMatches(code)) {
      final callHead = m.group(0)!;
      final isPixelOrEffect = callHead.startsWith('obj.');
      final isMod = modVars.any((mv) => callHead.startsWith('$mv.'));
      if (!isPixelOrEffect && !isMod) continue;
      final argsText = _extractBalancedParens(code, m.end - 1, maxChars: 600);
      if (argsText.isEmpty) continue;
      final argIdents = _extractIdents(argsText);
      for (final id in argIdents) {
        if (tableMembers.containsKey(id)) modPassed.addAll(tableMembers[id]!);
      }
      for (final p in targetNames) {
        if (argIdents.any(taint[p]!.contains)) {
          primaryHits[p] = (primaryHits[p] ?? 0) + (isPixelOrEffect ? 2 : 1);
        }
      }
    }
  }

  for (final p in modPassed) {
    primaryHits[p] = (primaryHits[p] ?? 0) + 1;
  }

  for (final p in targetNames) {
    final ph = primaryHits[p] ?? 0;
    final mh = mathHits[p] ?? 0;
    final add = 1.65 * math.log(1 + ph) + 0.75 * math.log(1 + mh);
    sinkScore[p] = math.min(6.0, (sinkScore[p] ?? 0) + add);
  }
}

String _extractBalancedParens(String src, int openIdx, {int maxChars = 600}) {
  if (openIdx < 0 || openIdx >= src.length || src[openIdx] != '(') return '';
  var depth = 0;
  final endLimit = math.min(src.length, openIdx + maxChars);
  for (var i = openIdx; i < endLimit; i++) {
    final c = src[i];
    if (c == '(') {
      depth++;
    } else if (c == ')') {
      depth--;
      if (depth == 0) return src.substring(openIdx + 1, i);
    }
  }
  return src.substring(openIdx + 1, endLimit);
}

Map<String, double> _scoreAndCalibrate(_Parsed parsed) {
  final decls = parsed.decls;
  final body = parsed.codeBody;

  final modVars = <String>{};
  if (parsed.lang == 'lua') {
    for (final m in _modCallRe.allMatches(body)) {
      modVars.add(m.group(1)!);
    }
  }

  final declNames = {for (final d in decls) d.name};
  final defaultOffChecks = {
    for (final d in decls)
      if (d.kind == _ParamKind.check && !d.defaultBool) d.name,
  };

  final paramAliases = <String, Set<String>>{
    for (final d in decls) d.name: <String>{},
  };
  final aliasToParam = <String, Set<String>>{};
  final refCount = <String, int>{for (final d in decls) d.name: 0};
  final gatedCount = <String, int>{for (final d in decls) d.name: 0};
  final ungatedCount = <String, int>{for (final d in decls) d.name: 0};
  final sinkScore = <String, double>{for (final d in decls) d.name: 0.0};

  // Primary language body analysis.
  _analyzeCodeBlock(
    code: body,
    lang: parsed.lang,
    targetNames: declNames,
    aliasToParam: aliasToParam,
    paramAliases: paramAliases,
    refCount: refCount,
    gatedCount: gatedCount,
    ungatedCount: ungatedCount,
    sinkScore: sinkScore,
    defaultOffChecks: defaultOffChecks,
    modVars: modVars,
  );

  // Embedded HLSL pixelshader blocks get full dataflow + sink analysis too!
  for (final hlsl in parsed.shaderBodies) {
    _analyzeCodeBlock(
      code: hlsl,
      lang: 'glsl',
      targetNames: declNames,
      aliasToParam: aliasToParam,
      paramAliases: paramAliases,
      refCount: refCount,
      gatedCount: gatedCount,
      ungatedCount: ungatedCount,
      sinkScore: sinkScore,
      defaultOffChecks: defaultOffChecks,
      modVars: const {},
    );
  }

  // Detect prefix/group-leading default-off toggles (`foo_enable = 0` at group start).
  final offTogglePrefixes = <String>{};
  final offToggleGroups = <String>{};
  for (final d in decls) {
    if (d.kind == _ParamKind.check && !d.defaultBool) {
      final low = d.name.toLowerCase();
      final isEnabler = low.contains('enable') || low.startsWith('use_');
      if (!isEnabler) continue;
      final pm = _togglePrefixRe.firstMatch(low);
      final stem = pm?.group(1) ?? '';
      if (stem.length >= 3) offTogglePrefixes.add(stem);
      // Only gate an entire group when the toggle is the FIRST control in that group.
      if (d.group.isNotEmpty && d.isFirstInGroup) {
        offToggleGroups.add(d.group);
      }
    }
  }

  // Detect "no-op master mix" pattern (e.g. Color Grade with `intensity=100`
  // while the actual adjustment sliders default to 0).
  var zeroDefaultTracks = 0;
  var totalTracks = 0;
  for (final d in decls) {
    if (d.kind == _ParamKind.track && !_masterMixNameRe.hasMatch(d.name)) {
      totalTracks++;
      if (d.low < 0 && d.high > 0 && d.usual.abs() < 1e-6) {
        zeroDefaultTracks++;
      }
    }
  }
  final hasNeutralZeroSliders = totalTracks >= 3 && zeroDefaultTracks >= 2;

  final rawScores = <String, double>{};
  final total = decls.length;

  for (final d in decls) {
    final combinedText = [d.name, d.label, ...paramAliases[d.name]!].join(' ');

    if (d.kind == _ParamKind.image ||
        _hardZeroRe.hasMatch(d.name) ||
        _hardZeroRe.hasMatch(d.label)) {
      rawScores[d.name] = 0.0;
      continue;
    }

    final refs = refCount[d.name] ?? 0;
    if (refs == 0 && body.length > 40) {
      rawScores[d.name] = 0.0;
      continue;
    }

    var score = 1.0;

    // A) Dataflow & visual sink reachability
    score += sinkScore[d.name] ?? 0.0;
    score += math.min(2.2, 0.75 * math.log(1 + refs));

    // B) Control kind & range
    switch (d.kind) {
      case _ParamKind.track:
        score += 1.2;
        final span = (d.high - d.low).abs();
        if (span > 0.01 && span <= 200000) score += 0.25;
      case _ParamKind.select:
        score += 0.75 + (d.choiceCount >= 3 ? 0.35 : 0.0);
      case _ParamKind.text:
        score += 0.9;
      case _ParamKind.color:
        score += d.colorUnset ? 0.2 : 1.05;
        if (RegExp(
          r'(?:[2-9]$|edge|back|shadow|bg)',
          caseSensitive: false,
        ).hasMatch(d.name)) {
          score -= 0.55;
        }
      case _ParamKind.point:
        score += 0.15;
      case _ParamKind.check:
        score -= 0.55;
        if (d.hidesOthers > 0) score += 0.5;
      case _ParamKind.image || _ParamKind.other:
        score = 0.0;
    }

    // C) Declaration order prior (strong signal: authors place hero knobs first)
    if (!d.folded || d.explicitOpenGroup) {
      if (d.index == 0) {
        score += 2.2;
      } else if (d.index == 1) {
        score += 1.55;
      } else if (d.index == 2) {
        score += 1.05;
      } else if (d.index == 3) {
        score += 0.65;
      } else if (total > 8 && d.index < total * 0.25) {
        score += 0.3;
      }
    }

    // D) Bilingual (EN + JA) semantic boost / penalty
    final weakOverride = _overrideWeakRe.hasMatch(combinedText);
    if (!weakOverride && _strongSemanticRe.hasMatch(combinedText)) {
      score += 1.9;
    }
    if (weakOverride) {
      score -= 2.2;
    } else if (_weakSemanticRe.hasMatch(combinedText)) {
      score -= 1.65;
    }

    // No-op master mix dampener (e.g. `intensity = 100` when color sliders default to 0).
    if (hasNeutralZeroSliders &&
        _masterMixNameRe.hasMatch(d.name) &&
        d.high > d.low &&
        (d.usual - d.high).abs() <= (d.high - d.low) * 0.02) {
      score *= 0.45;
    }

    // E) UI group / fold / `--hide@` hierarchy
    if (d.hiddenBy.isNotEmpty) {
      score *= 0.52;
    }
    if (d.folded) {
      if (d.explicitOpenGroup) {
        score *= 0.92;
      } else if (_auxGroupRe.hasMatch(d.group)) {
        score *= 0.48;
      } else {
        score *= 0.80;
      }
    }

    // F) Default-off toggle gating
    final gated = gatedCount[d.name] ?? 0;
    final ungated = ungatedCount[d.name] ?? 0;
    if (gated > 0 && ungated == 0 && d.kind != _ParamKind.check) {
      score *= 0.58;
    } else if (d.kind != _ParamKind.check) {
      final lowName = d.name.toLowerCase();
      final prefixGated = offTogglePrefixes.any(
        (p) => lowName.startsWith('${p}_') || lowName.startsWith(p),
      );
      if (prefixGated || (d.folded && offToggleGroups.contains(d.group))) {
        score *= d.explicitOpenGroup ? 0.82 : 0.65;
      }
    }

    rawScores[d.name] = math.max(0.0, score);
  }

  // Per-card contrast calibration to 0..10 (matching Nippon Colors 4/6/8 steps).
  final positives = [
    for (final d in decls)
      if ((rawScores[d.name] ?? 0) > 0) (d, rawScores[d.name]!),
  ]..sort((a, b) => b.$2.compareTo(a.$2));

  final out = <String, double>{};
  void emit(_Decl d, double w) {
    final rounded = (w * 10).round() / 10.0;
    if (d.kind == _ParamKind.color) {
      out['${d.name}_x'] = rounded;
      out['${d.name}_y'] = rounded;
      out['${d.name}_z'] = rounded;
      out['${d.name}_r'] = rounded;
      out['${d.name}_g'] = rounded;
      out['${d.name}_b'] = rounded;
    } else if (d.kind == _ParamKind.point) {
      out['${d.name}_x'] = rounded;
      out['${d.name}_y'] = rounded;
      out[d.name] = rounded;
    } else {
      out[d.name] = rounded;
    }
  }

  for (final d in decls) {
    if ((rawScores[d.name] ?? 0) <= 0) emit(d, 0.0);
  }
  if (positives.isEmpty) return out;

  final maxRaw = positives.first.$2;
  final nPos = positives.length;
  final goldCap = math.max(1, math.min(3, (nPos * 0.14).ceil()));
  final pinkCap = math.max(2, math.min(7, (nPos * 0.35).ceil()));

  for (var rank = 0; rank < nPos; rank++) {
    final (d, raw) = positives[rank];
    final ratio = maxRaw > 0 ? (raw / maxRaw) : 0.0;
    final absFactor = (raw / 4.2).clamp(0.45, 1.0);
    double calibrated;
    if (rank < goldCap && ratio >= 0.84) {
      calibrated =
          (8.0 + 1.2 * ((ratio - 0.84) / 0.16).clamp(0.0, 1.0)) * absFactor;
    } else if (rank < pinkCap && ratio >= 0.54) {
      calibrated =
          (6.0 + 1.8 * ((ratio - 0.54) / 0.46).clamp(0.0, 1.0)) * absFactor;
    } else if (ratio >= 0.34) {
      calibrated =
          (4.0 + 1.8 * ((ratio - 0.34) / 0.66).clamp(0.0, 1.0)) * absFactor;
    } else {
      calibrated = (3.6 * (ratio / 0.34).clamp(0.0, 1.0)) * absFactor;
    }
    emit(d, calibrated.clamp(0.0, 9.5));
  }

  return out;
}

Set<String> _extractIdents(String text) {
  final set = <String>{};
  for (final m in _identRe.allMatches(text)) {
    set.add(m.group(0)!);
  }
  return set;
}

bool _condRequiresDefaultOff(String cond, Set<String> defaultOffChecks) {
  if (defaultOffChecks.isEmpty) return false;
  if (RegExp(r'\bnot\b|==\s*0|==\s*false|!').hasMatch(cond)) return false;
  for (final id in _extractIdents(cond)) {
    if (defaultOffChecks.contains(id)) return true;
  }
  return false;
}
