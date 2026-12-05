// Unified static-analysis parameter importance engine (0..10) driving:
//   - Inspector 3-step Nippon Colors duotone tinting (ParameterTile.step)
//   - Ungrouped hero selection (cards.dart splitCardParams)
//   - Shelf tile preview knob selection (TileReview.weighed / tile_knob.dart)
// Supports AviUtl (.anm2/.obj2/.anm/.obj + embedded HLSL cbuffer mapping),
// ISF (.fs), WGSL (.wgsl + @weight/@range), JS/p5 (.js/.mjs), and metadata-only
// fallback for binary plugins (AE/Vision/Worker/.am/.lot).
import 'dart:convert';
import 'dart:math' as math;

import 'package:motolii/storage/disk.dart' show modifiedOf;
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
    this.choiceCount = 0,
  });

  final String name;
  final String label;
  final ParamMetaKind kind;
  final bool folded;
  final String group;
  final double low;
  final double high;
  final int choiceCount;
}

enum ParamMetaKind { track, select, color, check, text, point, image, other }

/// Single source of truth for static parameter importance estimation (`0..10`).
abstract final class ParamWeightAnalyzer {
  static final _cache = <String, (int, Map<String, double>)>{};

  /// Clears the file mtime cache (for tests).
  static void clearCache() => _cache.clear();

  /// Single semantic priority hint used as a tie-breaker in [splitCardParams]
  /// when cards have no explicit weights (replaces duplicated regexes in cards.dart).
  static bool isRepresentativeName(String nameOrLabel) {
    final norm = _normalizeWords(nameOrLabel);
    return !_hardZeroRe.hasMatch(norm) &&
        !_overrideWeakRe.hasMatch(norm) &&
        _strongSemanticRe.hasMatch(norm);
  }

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
    final fileName = diskPath
        .split('/')
        .last
        .replaceFirst(RegExp(r'\.[^.]*$'), '');
    final title = section.isNotEmpty ? '$fileName $section' : fileName;
    final result = analyzeSource(
      source,
      extension: _extOf(diskPath),
      section: section,
      title: title,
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
    String title = '',
  }) {
    final ext = extension.toLowerCase();
    final _Parsed? parsed = switch (ext) {
      '.anm2' ||
      '.obj2' ||
      '.anm' ||
      '.obj' => _parseAviutl(source, section, title),
      '.fs' => _parseIsf(source, title),
      '.wgsl' => _parseWgsl(source, title),
      '.js' || '.mjs' => _parseJs(source, title),
      _ => null,
    };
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
          choiceCount: params[i].choiceCount,
        ),
    ];
    return _scoreAndCalibrate(
      _Parsed(lang: 'meta', decls: decls, codeBody: '', title: title),
    );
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
    this.explicitOpenGroup = false,
    this.isFirstInGroup = false,
    this.low = 0,
    this.high = 1,
    this.usual = 0,
    this.defaultBool = false,
    this.choiceCount = 0,
    this.colorUnset = false,
    this.explicitWeight,
  });

  final String name;
  final String label;
  final ParamMetaKind kind;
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
  final double? explicitWeight;

  final List<String> hiddenBy = [];
  int hidesOthers = 0;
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
// Language parsers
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
  final hideLinks = <(String, String)>[];
  final codeLines = <String>[];
  final aboutBuf = StringBuffer();

  var curGroup = '';
  var curFolded = false;
  var curExplicitOpen = false;
  var firstInGroup = false;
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
      if (m != null) hideLinks.add((m.group(1)!, m.group(2)!.trim()));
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
          kind: ParamMetaKind.track,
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
          kind: ParamMetaKind.check,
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
          kind: ParamMetaKind.select,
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
          kind: ParamMetaKind.color,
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
          kind: ParamMetaKind.text,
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
    final ParamMetaKind kind;
    var def = 0.0;
    var defBool = false;
    if (rawLabel.contains('/chk')) {
      kind = ParamMetaKind.check;
      defBool = (double.tryParse(expr) ?? 0) != 0;
      def = defBool ? 1 : 0;
    } else if (rawLabel.contains('/col')) {
      kind = ParamMetaKind.color;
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

_Parsed? _parseIsf(String source, String title) {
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
  final desc = meta['DESCRIPTION']?.toString() ?? '';

  final decls = <_Decl>[];
  for (final item in inputs) {
    if (item is! Map<String, dynamic>) continue;
    final name = item['NAME']?.toString() ?? '';
    if (name.isEmpty) continue;
    final type = (item['TYPE']?.toString() ?? '').toLowerCase();
    final label = item['LABEL']?.toString() ?? name;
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
  return _Parsed(
    lang: 'glsl',
    decls: decls,
    codeBody: body,
    title: title,
    about: desc,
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

  // Parse annotated WGSL uniform structs (`struct Knobs { @range(...) @weight(8) x: f32, }`).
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
        // Attributes may live inside trailing `// @weight(7)` comments too.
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
          explicitWeight: pWeight,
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
    title: headerTitle,
    about: aboutBuf.toString(),
  );
}

_Parsed _parseJs(String source, String title) {
  final wgslStyle = _parseWgsl(source, title);
  return _Parsed(
    lang: 'js',
    decls: wgslStyle.decls,
    codeBody: _stripCComments(source),
    title: wgslStyle.title,
    about: wgslStyle.about,
  );
}

String _stripCComments(String src) => src
    .replaceAll(RegExp(r'/\*[\s\S]*?\*/'), ' ')
    .replaceAll(RegExp(r'//[^\n]*'), '');

// ---------------------------------------------------------------------------
// Unified dataflow, cbuffer slot mapping, early-return & semantic scoring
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
final _earlyReturnRe = RegExp(
  r'^\s*if\b([^\n]*(?:<=|==|<)\s*0(?:\.0+)?|[^\n]*<\s*1\b)[^\n]*\breturn\b',
);
final _mixThirdArgRe = RegExp(r'\b(?:mix|lerp)\s*\([^,]+,[^,]+,([^)]+)\)');
final _modCallRe = RegExp(r'\b([A-Za-z_][A-Za-z0-9_]*)\s*=\s*obj\.module\s*\(');
final _multiLineCallRe = RegExp(
  r'(?:obj\.(?:pixelshader|effect|draw|drawpoly|load)|[A-Za-z_][A-Za-z0-9_]*\.[A-Za-z_][A-Za-z0-9_]*)\s*\(',
);
final _pixelShaderCallRe = RegExp(r'obj\.pixelshader\s*\(\s*"([A-Za-z0-9_]+)"');
final _cbufferRe = RegExp(r'cbuffer\s+\w+[^{]*\{([\s\S]*?)\}');
final _cbufferFieldRe = RegExp(
  r'\b(float[234]?|int[234]?|uint[234]?)\s+([A-Za-z_][A-Za-z0-9_]*)\s*;',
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

// Unified EN+JA semantic lexicon (matched against camelCase-split normalized text).
final _strongSemanticRe = RegExp(
  r'\b(?:progress|completion|evolution|amount|amt|strength|str|intensity|amplitude|amp|'
  r'radius|size|scale|zoom|threshold|thresh|th|tolerance|tol|similarity|sensitivity|'
  r'count|num|parts|density|distortion|displace|glitch|crush|blur|glow|bloom|'
  r'exposure|contrast|saturation|vibrance|temperature|tint|gamma|hue|bright|brightness|'
  r'wave|ripple|twist|swirl|vortex|mosaic|halftone|dither|noise|grain|scratch|decay|'
  r'echo|trail|fade|speed|rate|freq|frequency|phase|angle|rot|rotation|direction|dir|'
  r'shape|form|kind|pattern|solid|preset|sort|quality|compression|stroke|thickness|'
  r'width|height|distance|dist|spread|depth|length|spacing|gap|interval|level|flicker|'
  r'vertices|star|columns|rows|grid|cell|pixel|block|typing|lift|shift|cycle|mix|blend|'
  r'power|gain|force|darkness|snow|tracking|vhs|sharpen|chroma|luma|scanline|ratio|'
  r'lag|delay|offset|focus|feather|softness)\b|'
  r'強さ|強度|量|サイズ|大きさ|半径|拡大|太さ|幅|高さ|距離|間隔|数|個数|密度|移動量|量子化|'
  r'歪み|グリッチ|破壊|ぼかし|発光|露出|コントラスト|彩度|色温度|色相|閾値|しきい値|許容|波|振幅|'
  r'ノイズ|減衰|残像|速度|入力速度|文字サイズ|角度|回転|方向|形状|種類|模様|品質|圧縮|ソート|文章|対象文字|進行|進捗|位相|濃度',
  caseSensitive: false,
);

// Showcase / PV animation levers: continuous motion/rotation axes that demonstrate
// an effect immediately when swept over time.
final _showcaseMotionRe = RegExp(
  r'\b(?:progress|completion|evolution|phase|rot\s*[xy]|rotation\s*[xy]|typing\s*speed)\b|'
  r'進行|進捗|位相|入力速度',
  caseSensitive: false,
);

// Showcase mode/variant switches that dramatically change the visual identity
// (excluding technical settings like color_space / blend_mode / quality_mode).
final _showcaseVariantRe = RegExp(
  r'\b(?:shape|form|kind|pattern|solid|preset|style|sort\s*mode|cursor\s*type|mask\s*shape)\b|'
  r'形状|種類|模様|ソート方向|プリセット',
  caseSensitive: false,
);

final _weakSemanticRe = RegExp(
  r'\b(?:seed|center|cx|cy|anchor|pivot|origin|margin|pad|padding|expand|'
  r'border|wrap|clamp|clip|overflow|res|resolution|steps|iter|iterations|loop\s*count|'
  r'samples|sample\s*count|pass\s*count|precision|quality\s*mode|max\s*mpx|cache|'
  r'bilinear|bi|aa|antialias|color\s*space|col\s*space|filter\s*type|alpha\s*mode|'
  r'keep|preserve|pause|fix|fixed|invert|reverse|rev|flip|mirror|cursor|underline|'
  r'replace\s*min|replace\s*max|range\s*start|range\s*end|bypass|restart|resize|'
  r'log|mask|single|anisotropy|vert\s*blend|bracket|smoothing|perspective|ambient|shine)\b|'
  r'シード|乱数|中心|基準座標|位置を変更|余白|範囲開始|範囲終了|開始位置|終了位置|'
  r'解像度|分割数|色空間|品質モード|保持|反転|固定|スキップ|完了後|カーソル|下線|未確定|リサイズ|マスク|単一|その他',
  caseSensitive: false,
);

final _overrideWeakRe = RegExp(
  r'\b(?:resize|cursor|underline|seed|margin|pad|padding|bypass|restart|'
  r'cache|loop\s*count|sample\s*count|pass\s*count|quality\s*mode|color\s*space|'
  r'col\s*space|anisotropy|alpha\s*mode|filter\s*type|bracket)\b|'
  r'リサイズ|カーソル|下線|未確定|シード|乱数|余白|色空間|スキップ',
  caseSensitive: false,
);

final _blurEffectTitleRe = RegExp(
  r'\b(?:blur|bokeh|soft|glow|defocus|focus|tilt|bloom|halation|shadow|drop|outline|stroke)\b|'
  r'ぼかし|ボケ|ブラー|グロー|ハレーション|影|縁取り|光',
  caseSensitive: false,
);

final _colorEffectTitleRe = RegExp(
  r'\b(?:color|colour|tint|duotone|gradient|hue|chroma|tone|grade|palette)\b|'
  r'色|カラー|トーン|階調|グラデーション',
  caseSensitive: false,
);

final _keyColorNameRe = RegExp(
  r'\b(?:key\s*color|key|mask\s*color|chroma\s*key|target\s*color)\b',
  caseSensitive: false,
);

final _aboutAnimateRe = RegExp(
  r'(?:animate|sweep|move|drag|keyframe|adjust|turn|slide|vary)\s+(?:the\s+)?([A-Za-z][A-Za-z0-9 _-]{1,28})|'
  r'([A-Za-z][A-Za-z0-9 _-]{1,24})\s+(?:is\s+animated|to\s+sweep|to\s+take\s+away|moves|rotates|changes)',
  caseSensitive: false,
);

/// Splits camelCase/snake_case and strips AbsentMotion `R_` prefixes into clean
/// lowercase space-separated words so multi-word English & Japanese tokens match.
String _normalizeWords(String input) {
  final noR = input.replaceAll(RegExp(r'\bR_'), '');
  final splitCamel = noR
      .replaceAllMapped(RegExp(r'([a-z0-9])([A-Z])'), (m) => '${m[1]} ${m[2]}')
      .replaceAllMapped(
        RegExp(r'([A-Z]+)([A-Z][a-z])'),
        (m) => '${m[1]} ${m[2]}',
      );
  return splitCamel
      .replaceAll(RegExp(r'[_\-/]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim()
      .toLowerCase();
}

final _auxGroupRe = RegExp(
  r'その他|高度|詳細|オプション|デバッグ|カーソル|未確定|リサイズ|アルファ|バイパス|マーカー|'
  r'advanced|debug|option|other|misc|extra|cursor|resize|alpha|bypass',
  caseSensitive: false,
);

final _togglePrefixRe = RegExp(
  r'^(?:use_|enable_|is_|show_|has_)?(.+?)(?:_enable|_enabled|_on|_active)?$',
  caseSensitive: false,
);

/// Maps Lua `obj.pixelshader("ps", dst, src, { a, b, c })` constant array slots
/// to HLSL `cbuffer` field names so dataflow survives variable renames across
/// the Lua -> HLSL boundary (e.g. `track0 -> sort_from -> range`).
void _linkPixelShaderCbuffers(
  String luaCode,
  List<_ShaderBlock> shaders,
  Set<String> declNames,
  Map<String, Set<String>> aliasToParam,
  Map<String, Set<String>> paramAliases,
) {
  if (shaders.isEmpty) return;
  final shaderSlots = <String, List<String>>{};
  for (final sh in shaders) {
    final cm = _cbufferRe.firstMatch(sh.body);
    if (cm == null) continue;
    final slots = <String>[];
    for (final fm in _cbufferFieldRe.allMatches(cm.group(1)!)) {
      final ty = fm.group(1)!;
      final fname = fm.group(2)!;
      final width = ty.endsWith('4')
          ? 4
          : ty.endsWith('3')
          ? 3
          : ty.endsWith('2')
          ? 2
          : 1;
      for (var k = 0; k < width; k++) {
        slots.add(fname);
      }
    }
    if (slots.isNotEmpty) shaderSlots[sh.name] = slots;
  }
  if (shaderSlots.isEmpty) return;

  for (final m in _pixelShaderCallRe.allMatches(luaCode)) {
    final psName = m.group(1)!;
    final slots = shaderSlots[psName];
    if (slots == null) continue;
    final openParen = luaCode.indexOf('(', m.start);
    if (openParen < 0) continue;
    final callArgs = _extractBalanced(
      luaCode,
      openParen,
      '(',
      ')',
      maxChars: 700,
    );
    // Find the `{ ... }` constants table (4th argument in AviUtl2 pixelshader).
    final braceStart = callArgs.indexOf('{');
    if (braceStart < 0) continue;
    final tableBody = _extractBalanced(
      callArgs,
      braceStart,
      '{',
      '}',
      maxChars: 500,
    );
    final elems = tableBody.split(',');
    for (var i = 0; i < elems.length && i < slots.length; i++) {
      final cbufField = slots[i];
      if (cbufField.startsWith('_') || cbufField == 'pad') continue;
      for (final id in _extractIdents(elems[i])) {
        final owners = <String>{
          if (declNames.contains(id)) id,
          ...?aliasToParam[id],
        };
        for (final p in owners) {
          if (cbufField.length >= 2) {
            paramAliases[p]!.add(cbufField);
            (aliasToParam[cbufField] ??= <String>{}).add(p);
          }
        }
      }
    }
  }
}

/// Single-pass statement tokenizer + 2-hop distance-decayed dataflow analyzer.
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
  required Set<String> earlyReturnDrivers,
  required Set<String> mixCoeffDrivers,
  required Set<String> defaultOffChecks,
  required Set<String> modVars,
}) {
  final rawLines = code.split('\n');
  final varDeps = <String, Set<String>>{};
  final gateStack = <bool>[];
  var inDefaultOffGate = false;
  final assignRe = lang == 'lua' ? _luaAssignRe : _cAssignRe;

  String? currentTableVar;
  final tableMembers = <String, Set<String>>{};

  // Pre-tokenized lines so the second pass does zero regex identifier extraction.
  final tokenized = <(String, Set<String>, bool, bool, bool, bool)>[];

  Iterable<String> ownersOf(String id) sync* {
    if (targetNames.contains(id)) yield id;
    final aliased = aliasToParam[id];
    if (aliased != null) yield* aliased;
  }

  for (final rawLine in rawLines) {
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

    final lineIdents = _extractIdents(line);

    // Detect early-return gating (`if intensity <= 0 then return end`).
    final er = _earlyReturnRe.firstMatch(line);
    if (er != null) {
      for (final id in _extractIdents(er.group(1)!)) {
        for (final p in ownersOf(id)) {
          earlyReturnDrivers.add(p);
        }
      }
    }

    // Detect `mix(a, b, factor)` / `lerp(a, b, factor)` interpolation coefficients.
    for (final mm in _mixThirdArgRe.allMatches(line)) {
      for (final id in _extractIdents(mm.group(1)!)) {
        for (final p in ownersOf(id)) {
          mixCoeffDrivers.add(p);
        }
      }
    }

    final am = assignRe.firstMatch(line);
    if (am != null) {
      final lhsList = am.group(1)!.split(',').map((s) => s.trim());
      final rhsIdents = _extractIdents(am.group(2)!);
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

    final primary = _sinkPrimaryRe.hasMatch(line);
    final uvSink = _sinkUvRe.hasMatch(line);
    final mathOp = _sinkMathRe.hasMatch(line);
    final modCall = modVars.any((mv) => line.contains('$mv.'));
    if (primary || uvSink || mathOp || modCall) {
      tokenized.add((line, lineIdents, primary, uvSink, mathOp, modCall));
    }
  }

  // Build distance-labeled 2-hop taint sets: hop 0 (direct/alias), hop 1, hop 2.
  final hop0 = <String, Set<String>>{};
  final hop1 = <String, Set<String>>{};
  final hop2 = <String, Set<String>>{};
  for (final p in targetNames) {
    final s0 = <String>{p, ...?paramAliases[p]};
    final s1 = <String>{};
    for (final MapEntry(key: v, value: deps) in varDeps.entries) {
      if (!s0.contains(v) && deps.any(s0.contains)) s1.add(v);
    }
    final s2 = <String>{};
    if (s1.isNotEmpty) {
      for (final MapEntry(key: v, value: deps) in varDeps.entries) {
        if (!s0.contains(v) && !s1.contains(v) && deps.any(s1.contains)) {
          s2.add(v);
        }
      }
    }
    hop0[p] = s0;
    hop1[p] = s1;
    hop2[p] = s2;
  }

  // Accumulate hop-decayed sink hits (direct=1.0, hop1=0.75, hop2=0.5).
  final primaryWeight = <String, double>{for (final p in targetNames) p: 0.0};
  final mathWeight = <String, double>{for (final p in targetNames) p: 0.0};
  final modPassed = <String>{};

  for (final (_, lineIdents, primary, uvSink, mathOp, modCall) in tokenized) {
    if (modCall) {
      for (final id in lineIdents) {
        if (tableMembers.containsKey(id)) modPassed.addAll(tableMembers[id]!);
      }
    }
    for (final p in targetNames) {
      final double decay;
      if (lineIdents.any(hop0[p]!.contains)) {
        decay = 1.0;
      } else if (lineIdents.any(hop1[p]!.contains)) {
        decay = 0.75;
      } else if (lineIdents.any(hop2[p]!.contains)) {
        decay = 0.5;
      } else {
        continue;
      }
      if (primary || uvSink || modCall) {
        primaryWeight[p] = (primaryWeight[p] ?? 0) + decay;
      } else if (mathOp) {
        mathWeight[p] = (mathWeight[p] ?? 0) + decay;
      }
    }
  }

  // Capture multi-line `obj.pixelshader(...)` / `mod.fn(...)` argument lists.
  if (lang == 'lua') {
    for (final m in _multiLineCallRe.allMatches(code)) {
      final callHead = m.group(0)!;
      final isPixelOrEffect = callHead.startsWith('obj.');
      final isMod = modVars.any((mv) => callHead.startsWith('$mv.'));
      if (!isPixelOrEffect && !isMod) continue;
      final argsText = _extractBalanced(
        code,
        m.end - 1,
        '(',
        ')',
        maxChars: 600,
      );
      if (argsText.isEmpty) continue;
      final argIdents = _extractIdents(argsText);
      for (final id in argIdents) {
        if (tableMembers.containsKey(id)) modPassed.addAll(tableMembers[id]!);
      }
      for (final p in targetNames) {
        if (argIdents.any(hop0[p]!.contains) ||
            argIdents.any(hop1[p]!.contains)) {
          primaryWeight[p] =
              (primaryWeight[p] ?? 0) + (isPixelOrEffect ? 1.8 : 1.0);
        }
      }
    }
  }

  for (final p in modPassed) {
    primaryWeight[p] = (primaryWeight[p] ?? 0) + 1.0;
  }

  for (final p in targetNames) {
    final pw = primaryWeight[p] ?? 0;
    final mw = mathWeight[p] ?? 0;
    final add = 1.65 * math.log(1 + pw) + 0.75 * math.log(1 + mw);
    sinkScore[p] = math.min(6.0, (sinkScore[p] ?? 0) + add);
  }
}

String _extractBalanced(
  String src,
  int openIdx,
  String openCh,
  String closeCh, {
  int maxChars = 600,
}) {
  if (openIdx < 0 || openIdx >= src.length || src[openIdx] != openCh) return '';
  var depth = 0;
  final endLimit = math.min(src.length, openIdx + maxChars);
  for (var i = openIdx; i < endLimit; i++) {
    final c = src[i];
    if (c == openCh) {
      depth++;
    } else if (c == closeCh) {
      depth--;
      if (depth == 0) return src.substring(openIdx + 1, i);
    }
  }
  return src.substring(openIdx + 1, endLimit);
}

Map<String, double> _scoreAndCalibrate(_Parsed parsed) {
  final decls = parsed.decls;
  final body = parsed.codeBody;
  final hasCode = parsed.lang != 'meta' && body.length > 40;

  final modVars = <String>{};
  if (parsed.lang == 'lua') {
    for (final m in _modCallRe.allMatches(body)) {
      modVars.add(m.group(1)!);
    }
  }

  final declNames = {for (final d in decls) d.name};
  final defaultOffChecks = {
    for (final d in decls)
      if (d.kind == ParamMetaKind.check && !d.defaultBool) d.name,
  };

  final paramAliases = <String, Set<String>>{
    for (final d in decls) d.name: <String>{},
  };
  final aliasToParam = <String, Set<String>>{};
  final refCount = <String, int>{for (final d in decls) d.name: 0};
  final gatedCount = <String, int>{for (final d in decls) d.name: 0};
  final ungatedCount = <String, int>{for (final d in decls) d.name: 0};
  final sinkScore = <String, double>{for (final d in decls) d.name: 0.0};
  final earlyReturnDrivers = <String>{};
  final mixCoeffDrivers = <String>{};

  if (parsed.lang != 'meta') {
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
      earlyReturnDrivers: earlyReturnDrivers,
      mixCoeffDrivers: mixCoeffDrivers,
      defaultOffChecks: defaultOffChecks,
      modVars: modVars,
    );

    // Bridge Lua -> HLSL cbuffer fields by positional slot before analyzing HLSL.
    if (parsed.lang == 'lua' && parsed.shaders.isNotEmpty) {
      _linkPixelShaderCbuffers(
        body,
        parsed.shaders,
        declNames,
        aliasToParam,
        paramAliases,
      );
      for (final sh in parsed.shaders) {
        _analyzeCodeBlock(
          code: sh.body,
          lang: 'glsl',
          targetNames: declNames,
          aliasToParam: aliasToParam,
          paramAliases: paramAliases,
          refCount: refCount,
          gatedCount: gatedCount,
          ungatedCount: ungatedCount,
          sinkScore: sinkScore,
          earlyReturnDrivers: earlyReturnDrivers,
          mixCoeffDrivers: mixCoeffDrivers,
          defaultOffChecks: defaultOffChecks,
          modVars: const {},
        );
      }
    }
  }

  // Prefix/group-leading default-off toggles (`foo_enable = 0` at group start).
  final offTogglePrefixes = <String>{};
  final offToggleGroups = <String>{};
  for (final d in decls) {
    if (d.kind == ParamMetaKind.check && !d.defaultBool) {
      final low = d.name.toLowerCase();
      final isEnabler = low.contains('enable') || low.startsWith('use_');
      if (!isEnabler) continue;
      final pm = _togglePrefixRe.firstMatch(low);
      final stem = pm?.group(1) ?? '';
      if (stem.length >= 3) offTogglePrefixes.add(stem);
      if (d.group.isNotEmpty && d.isFirstInGroup) offToggleGroups.add(d.group);
    }
  }

  // Detect "no-op master mix" pattern (`intensity=100` over bipolar 0-default sliders).
  var zeroDefaultTracks = 0;
  var totalTracks = 0;
  for (final d in decls) {
    if (d.kind == ParamMetaKind.track && !_masterMixNameRe.hasMatch(d.name)) {
      totalTracks++;
      if (d.low < 0 && d.high > 0 && d.usual.abs() < 1e-6) {
        zeroDefaultTracks++;
      }
    }
  }
  final hasNeutralZeroSliders = totalTracks >= 3 && zeroDefaultTracks >= 2;

  final normTitle = _normalizeWords(parsed.title);
  final normAbout = _normalizeWords(parsed.about);
  final isBlurEffect = _blurEffectTitleRe.hasMatch(normTitle);
  final isColorEffect = _colorEffectTitleRe.hasMatch(normTitle);
  final isCursorEffect = RegExp(r'cursor|pointer|ポインタ|カーソル')
      .hasMatch(normTitle);
  final isResizeEffect = RegExp(r'resize|リサイズ').hasMatch(normTitle);

  // Extract explicit "animate/sweep <Param>" showcase callouts from --about / DESCRIPTION.
  final animateMentions = <String>[];
  if (parsed.about.isNotEmpty) {
    for (final m in _aboutAnimateRe.allMatches(parsed.about)) {
      final phrase = (m.group(1) ?? m.group(2) ?? '').trim();
      if (phrase.isNotEmpty) animateMentions.add(_normalizeWords(phrase));
    }
  }
  // Extract meaningful topic tokens from the effect title / section name.
  const titleStopWords = {
    'am',
    'the',
    'and',
    'for',
    'with',
    'from',
    'effect',
    'filter',
    'script',
    'sashimono',
    'anm2',
    'obj2',
    'wgsl',
    'fs',
    'js',
    '2d',
    '3d',
    'pro',
  };
  final titleTokens = {
    for (final w in normTitle.split(' '))
      if (w.length >= 3 && !titleStopWords.contains(w)) w,
  };

  final rawScores = <String, double>{};
  final total = decls.length;

  for (final d in decls) {
    if (d.explicitWeight != null) {
      rawScores[d.name] = -1.0; // Handled directly during emission.
      continue;
    }

    final normName = _normalizeWords(d.name);
    final normLabel = _normalizeWords(d.label);
    final combinedNorm = _normalizeWords(
      [d.name, d.label, ...paramAliases[d.name]!].join(' '),
    );

    if (d.kind == ParamMetaKind.image ||
        _hardZeroRe.hasMatch(d.name) ||
        _hardZeroRe.hasMatch(d.label)) {
      rawScores[d.name] = 0.0;
      continue;
    }

    final refs = refCount[d.name] ?? 0;
    if (hasCode && refs == 0) {
      rawScores[d.name] = 0.0;
      continue;
    }

    var score = 1.0;
    final isAuxBlur = !isBlurEffect && normName == 'blur';

    // A) Dataflow, sink reachability, early-return dominance & mix-factor leverage
    if (hasCode) {
      final sHit = sinkScore[d.name] ?? 0.0;
      // Non-blur effects often use a gaussian blur helper pass; avoid letting
      // preprocessing `blur` overshadow the effect's flagship showcase lever.
      score += isAuxBlur ? sHit * 0.52 : sHit;
      score += math.min(2.2, 0.75 * math.log(1 + refs));
      if (earlyReturnDrivers.contains(d.name) &&
          d.kind == ParamMetaKind.track &&
          !isAuxBlur) {
        score += 1.45;
      }
      if (mixCoeffDrivers.contains(d.name) &&
          d.kind == ParamMetaKind.track &&
          !(hasNeutralZeroSliders && _masterMixNameRe.hasMatch(d.name))) {
        score += 0.9;
      }
    }

    // B) Control kind & range
    switch (d.kind) {
      case ParamMetaKind.track:
        score += 1.2;
        final span = (d.high - d.low).abs();
        if (span > 0.01 && span <= 200000) score += 0.25;
      case ParamMetaKind.select:
        score += 0.8 + (d.choiceCount >= 3 ? 0.45 : 0.0);
      case ParamMetaKind.text:
        score += 0.9;
      case ParamMetaKind.color:
        // Keying reference colors specify what to remove, not the primary PV lever.
        final isKeyColor =
            _keyColorNameRe.hasMatch(normName) ||
            _keyColorNameRe.hasMatch(normLabel);
        final isSecondaryColor = RegExp(
          r'(?:[2-9]$|\bedge\b|\bback\b|\bshadow\b|\bbg\b)',
          caseSensitive: false,
        ).hasMatch(normName);
        if (isKeyColor) {
          score += 0.05;
        } else {
          score += d.colorUnset ? 0.15 : (isColorEffect ? 1.15 : 0.65);
          if (isSecondaryColor) score -= 0.55;
        }
      case ParamMetaKind.point:
        score += 0.15;
      case ParamMetaKind.check:
        score -= 0.55;
        if (d.hidesOthers > 0) score += 0.5;
      case ParamMetaKind.image || ParamMetaKind.other:
        score = 0.0;
    }

    // C) Declaration order prior
    if (!d.folded || d.explicitOpenGroup) {
      if (d.index == 0) {
        score += 2.1;
      } else if (d.index == 1) {
        score += 1.5;
      } else if (d.index == 2) {
        score += 1.0;
      } else if (d.index == 3) {
        score += 0.6;
      } else if (total > 8 && d.index < total * 0.25) {
        score += 0.3;
      }
    }

    // D) Bilingual (EN + JA) semantic & PV showcase-lever scoring
    var weakOverride = _overrideWeakRe.hasMatch(combinedNorm);
    if (weakOverride) {
      // Do not penalize `cursor`/`resize` when the effect itself IS a cursor/resize effect.
      if (isCursorEffect && RegExp(r'cursor|カーソル').hasMatch(combinedNorm)) {
        weakOverride = false;
      }
      if (isResizeEffect && RegExp(r'resize|リサイズ').hasMatch(combinedNorm)) {
        weakOverride = false;
      }
    }

    if (!weakOverride &&
        !isAuxBlur &&
        _strongSemanticRe.hasMatch(combinedNorm)) {
      score += 1.9;
    }
    if (!weakOverride && _showcaseMotionRe.hasMatch(combinedNorm)) {
      score += 1.35;
    }
    if (!weakOverride && _showcaseVariantRe.hasMatch(combinedNorm)) {
      score += 1.25;
    }
    if (weakOverride) {
      score -= 2.3;
    } else if (_weakSemanticRe.hasMatch(combinedNorm)) {
      score -= 1.65;
    }

    // D2) Effect-identity / PV callout alignment (--about, DESCRIPTION, title)
    if (animateMentions.isNotEmpty) {
      final labelMatch =
          normLabel.length >= 3 &&
          animateMentions.any((p) => p.contains(normLabel));
      final nameMatch =
          normName.length >= 4 &&
          animateMentions.any((p) => p.contains(normName));
      if (labelMatch || nameMatch) {
        score += 3.4;
      }
    }
    if (titleTokens.isNotEmpty) {
      final pTokens = {...normName.split(' '), ...normLabel.split(' ')};
      if (pTokens.any(titleTokens.contains)) {
        score += 1.25;
      }
    }
    // Single-kanji Japanese topic alignment (e.g. "色付き残像" -> "色1").
    if (isColorEffect &&
        d.kind == ParamMetaKind.color &&
        !RegExp(r'[2-9]$').hasMatch(d.name)) {
      score += 1.45;
    }
    // Also credit parameters explicitly named in --about / DESCRIPTION (mildly).
    if (normAbout.isNotEmpty &&
        normLabel.length >= 4 &&
        !isAuxBlur &&
        !weakOverride &&
        normAbout.contains(normLabel)) {
      score += 0.65;
    }

    // No-op master mix dampener
    if (hasNeutralZeroSliders &&
        _masterMixNameRe.hasMatch(d.name) &&
        d.high > d.low &&
        (d.usual - d.high).abs() <= (d.high - d.low) * 0.02) {
      score *= 0.45;
    }

    // E) UI group / fold / `--hide@` hierarchy
    if (d.hiddenBy.isNotEmpty) score *= 0.52;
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
    if (gated > 0 && ungated == 0 && d.kind != ParamMetaKind.check) {
      score *= 0.58;
    } else if (d.kind != ParamMetaKind.check) {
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

  // Per-card contrast calibration to 0..10 (Nippon Colors 4/6/8 steps).
  final positives = [
    for (final d in decls)
      if (d.explicitWeight == null && (rawScores[d.name] ?? 0) > 0)
        (d, rawScores[d.name]!),
  ]..sort((a, b) => b.$2.compareTo(a.$2));

  final out = <String, double>{};
  void emit(_Decl d, double w) {
    final rounded = (w.clamp(0.0, 10.0) * 10).round() / 10.0;
    if (d.kind == ParamMetaKind.color) {
      out['${d.name}_x'] = rounded;
      out['${d.name}_y'] = rounded;
      out['${d.name}_z'] = rounded;
      out['${d.name}_r'] = rounded;
      out['${d.name}_g'] = rounded;
      out['${d.name}_b'] = rounded;
    } else if (d.kind == ParamMetaKind.point) {
      out['${d.name}_x'] = rounded;
      out['${d.name}_y'] = rounded;
      out[d.name] = rounded;
    } else {
      out[d.name] = rounded;
    }
  }

  for (final d in decls) {
    if (d.explicitWeight != null) {
      emit(d, d.explicitWeight!);
    } else if ((rawScores[d.name] ?? 0) <= 0) {
      emit(d, 0.0);
    }
  }
  if (positives.isEmpty) return out;

  final maxRaw = positives.first.$2;
  final nPos = positives.length;
  // Keep card visual hierarchy calm: highlight top 1-2 flagship controls (浅黄),
  // 2-4 secondary controls (撫子), and a modest supporting tier (青磁), leaving
  // the majority of knobs quiet/untinted so the eye lands on what matters.
  final goldCap = math.max(1, math.min(2, (nPos * 0.10).ceil()));
  final pinkCap = math.max(2, math.min(5, (nPos * 0.24).ceil()));
  final tealCap = math.max(3, math.min(9, (nPos * 0.42).ceil()));
  final absDenom = hasCode ? 4.2 : 2.6;

  for (var rank = 0; rank < nPos; rank++) {
    final (d, raw) = positives[rank];
    final ratio = maxRaw > 0 ? (raw / maxRaw) : 0.0;
    final absFactor = (raw / absDenom).clamp(0.45, 1.0);
    double calibrated;
    if (rank < goldCap && ratio >= 0.87) {
      calibrated =
          (8.0 + 1.2 * ((ratio - 0.87) / 0.13).clamp(0.0, 1.0)) * absFactor;
    } else if (rank < pinkCap && ratio >= 0.55) {
      calibrated =
          (6.0 + 1.8 * ((ratio - 0.55) / 0.45).clamp(0.0, 1.0)) * absFactor;
    } else if (rank < tealCap && ratio >= 0.42) {
      calibrated =
          (4.0 + 1.8 * ((ratio - 0.42) / 0.58).clamp(0.0, 1.0)) * absFactor;
    } else {
      calibrated = (3.5 * (ratio / 0.42).clamp(0.0, 1.0)) * absFactor;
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
