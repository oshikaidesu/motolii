// Dynamic schema-driven invariants derived directly from engine/document/kinds.h.
// Zero hand-maintained property blacklists: every moving property and environment
// property list is read dynamically from kinds.h / motoliiPropSpecs.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/workspace/dock/colors/color_commands.dart'
    show ColorCommands;
import 'package:motolii/workspace/state/extensions/mcp/motolii_ops_schema.dart'
    show
        motoliiPropSpecs,
        motoliiValidKinds,
        motoliiValidShapes,
        motoliiValidSolids;

Directory _repoRoot() {
  final cwd = Directory.current;
  if (File('${cwd.path}/engine/document/kinds.h').existsSync()) return cwd;
  if (File('${cwd.parent.path}/engine/document/kinds.h').existsSync()) {
    return cwd.parent;
  }
  throw StateError('Cannot locate repo root from ${cwd.path}');
}

/// Strips `// ...` line comments and `/* ... */` block comments while preserving line count.
String _stripCommentsPreserveLines(String src) {
  final out = StringBuffer();
  var i = 0;
  var inSingle = false;
  var inDouble = false;
  while (i < src.length) {
    final c = src[i];
    final next = i + 1 < src.length ? src[i + 1] : '';
    if (!inSingle && !inDouble && c == '/' && next == '/') {
      while (i < src.length && src[i] != '\n') {
        i++;
      }
      continue;
    }
    if (!inSingle && !inDouble && c == '/' && next == '*') {
      i += 2;
      while (i < src.length) {
        if (src[i] == '\n') out.write('\n');
        if (src[i] == '*' && i + 1 < src.length && src[i + 1] == '/') {
          i += 2;
          break;
        }
        i++;
      }
      continue;
    }
    if (c == '\\' && (inSingle || inDouble) && i + 1 < src.length) {
      out.write(c);
      out.write(src[i + 1]);
      i += 2;
      continue;
    }
    if (c == "'" && !inDouble) {
      inSingle = !inSingle;
    } else if (c == '"' && !inSingle) {
      inDouble = !inDouble;
    }
    out.write(c);
    i++;
  }
  return out.toString();
}

/// Parses `doc_values[]` directly from `engine/document/kinds.h`.
({
  Set<String> propNames,
  Set<String> movingProps,
  Set<String> envProps,
  Set<String> kinds,
  Set<String> shapes,
  Set<String> solids,
})
_parseKindsHeader(String headerText) {
  final clean = _stripCommentsPreserveLines(headerText);
  final consts = <String, String>{};
  final constRe = RegExp(
    r'inline const char\* const (\w+)\s*=\s*((?:"[^"]*"\s*)+);',
    multiLine: true,
  );
  for (final m in constRe.allMatches(clean)) {
    final name = m.group(1)!;
    final parts = RegExp(r'"([^"]*)"')
        .allMatches(m.group(2)!)
        .map((s) => s.group(1)!)
        .join();
    consts[name] = parts;
  }

  final tableStart = clean.indexOf('doc_values[] = {');
  if (tableStart < 0) {
    throw StateError('doc_values[] not found in kinds.h');
  }
  final tableBody = clean.substring(tableStart);
  final rowRe = RegExp(
    r'\{\s*"([^"]+)"\s*,\s*([^,]+?)\s*,\s*([^,]+?)\s*,\s*([^,]+?)\s*,\s*(true|false)\s*,',
    multiLine: true,
  );

  final propNames = <String>{};
  final movingProps = <String>{};
  final envProps = <String>{};
  for (final m in rowRe.allMatches(tableBody)) {
    final name = m.group(1)!;
    final rawKinds = m.group(2)!.trim();
    final moves = m.group(5) == 'true';
    final resolvedKinds = rawKinds.startsWith('"')
        ? RegExp(r'"([^"]*)"')
              .allMatches(rawKinds)
              .map((s) => s.group(1)!)
              .join()
        : (consts[rawKinds] ?? '');
    final kindSet = resolvedKinds
        .split(RegExp(r'\s+'))
        .where((s) => s.isNotEmpty)
        .toSet();
    propNames.add(name);
    if (moves) movingProps.add(name);
    if (kindSet.contains('stage') && kindSet.contains('environment')) {
      envProps.add(name);
    }
  }

  Set<String> wordsOf(String key) => (consts[key] ?? '')
      .split(RegExp(r'\s+'))
      .where((s) => s.isNotEmpty)
      .toSet();

  return (
    propNames: propNames,
    movingProps: movingProps,
    envProps: envProps,
    kinds: wordsOf('doc_kinds'),
    shapes: wordsOf('doc_flat_shapes'),
    solids: wordsOf('doc_shapes'),
  );
}

int _lineOfOffset(String text, int offset) =>
    '\n'.allMatches(text.substring(0, offset)).length + 1;

const _prunedDirNames = {
  'third_party',
  'out',
  'deps',
  'build',
  '.dart_tool',
  '.git',
};

Iterable<File> _sourceFiles(Directory dir, Set<String> exts) sync* {
  if (!dir.existsSync()) return;
  for (final entity in dir.listSync(recursive: false, followLinks: false)) {
    final p = entity.path.replaceAll('\\', '/');
    final name = p.substring(p.lastIndexOf('/') + 1);
    if (entity is Directory) {
      if (_prunedDirNames.contains(name)) continue;
      yield* _sourceFiles(entity, exts);
      continue;
    }
    if (entity is! File) continue;
    if (p.endsWith('_test.cpp') || p.endsWith('_test.dart')) continue;
    final dot = p.lastIndexOf('.');
    if (dot < 0 || !exts.contains(p.substring(dot))) continue;
    yield entity;
  }
}

void main() {
  final root = _repoRoot();
  final kindsHeader = File('${root.path}/engine/document/kinds.h')
      .readAsStringSync();
  final parsed = _parseKindsHeader(kindsHeader);

  test('kinds.h stays 100% synced with motoliiEngineSchemaJson and ColorCommands', () {
    expect(motoliiValidKinds, equals(parsed.kinds));
    expect(motoliiValidShapes, equals(parsed.shapes));
    expect(motoliiValidSolids, equals(parsed.solids));
    expect(motoliiPropSpecs.keys.toSet(), equals(parsed.propNames));

    for (final prop in parsed.movingProps) {
      expect(
        motoliiPropSpecs[prop]?.keyframeable,
        isTrue,
        reason:
            '$prop is moves=true in kinds.h but keyframeable=false in schema',
      );
    }

    // ColorCommands must agree with kinds.h on every (kind, colorProp) pair.
    const colorProps = [
      'fill',
      'stroke',
      'copy_fill',
      'bevel_color',
      'side_color',
      'back_color',
      'background',
      'effect_background',
    ];
    for (final kind in [...parsed.kinds, 'stage']) {
      for (final prop in colorProps) {
        final expected = motoliiPropSpecs[prop]!.kinds.contains(kind);
        expect(
          ColorCommands.acceptsColorProp(kind, prop),
          expected,
          reason:
              'ColorCommands.acceptsColorProp($kind, $prop) drifted from kinds.h',
        );
      }
      expect(
        ColorCommands.acceptsGradientBlend(kind),
        motoliiPropSpecs['gradient_blend']!.kinds.contains(kind),
        reason:
            'ColorCommands.acceptsGradientBlend($kind) drifted from kinds.h',
      );
    }
  });

  test('dynamic invariant: moves=true properties are not read at literal t=0 in Dart or C++', () {
    final moving = parsed.movingProps;
    expect(moving, isNotEmpty);

    final hits = <String>[];

    // Dart: layerValue(ws, id, '<prop>', 0) or .value(id, '<prop>', 0)
    final dartRe = RegExp(
      r"""(?:layerValue|layerValueOrShown|\.value|\.valueOrShown)\s*\([^;{}]*?['"]([a-z0-9_]+)['"]\s*,\s*0(?:\.0+)?\s*[\),]""",
      multiLine: true,
    );
    for (final f in _sourceFiles(Directory('${root.path}/app/lib'), {
      '.dart',
    })) {
      final raw = f.readAsStringSync();
      final clean = _stripCommentsPreserveLines(raw);
      final rel = f.path.substring(root.path.length + 1);
      for (final m in dartRe.allMatches(clean)) {
        final prop = m.group(1)!;
        if (!moving.contains(prop)) continue;
        final line = _lineOfOffset(clean, m.start);
        hits.add(
          '$rel:$line ($prop @ t=0) -> ${m.group(0)!.replaceAll(RegExp(r'\s+'), ' ')}',
        );
      }
    }

    // C++: doc_number(d, layer, "<prop>", 0, ...) or doc_number(d, layer, "<prop>", 0.0, ...)
    final cppRe = RegExp(
      r'''doc_number\s*\([^;{}]*?"([a-z0-9_]+)"\s*,\s*0(?:\.0+)?(?:f)?\s*,''',
      multiLine: true,
    );
    for (final f in _sourceFiles(Directory('${root.path}/engine'), {
      '.cpp',
      '.h',
    })) {
      final raw = f.readAsStringSync();
      final clean = _stripCommentsPreserveLines(raw);
      final rel = f.path.substring(root.path.length + 1);
      for (final m in cppRe.allMatches(clean)) {
        final prop = m.group(1)!;
        if (!moving.contains(prop)) continue;
        final line = _lineOfOffset(clean, m.start);
        hits.add(
          '$rel:$line ($prop @ t=0) -> ${m.group(0)!.replaceAll(RegExp(r'\s+'), ' ')}',
        );
      }
    }

    expect(
      hits,
      isEmpty,
      reason:
          'Found ${hits.length} hardcoded t=0 reads of moves=true properties:\n${hits.join('\n')}',
    );
  });

  test('dynamic invariant: stage+environment properties route through active environment helpers', () {
    final envProps = parsed.envProps;
    expect(envProps, isNotEmpty);

    final hits = <String>[];
    const allowedFiles = {
      // Canonical fallback helpers / Stage inspector itself / document defaults.
      'app/lib/workspace/state/layers/layer_reads.dart',
      'engine/document/evaluate/camera.cpp',
      'engine/document/evaluate/evaluate_lights.cpp',
    };

    final dartRe = RegExp(
      r"""(?:layerWord|layerValue|layerValueOrShown|\.word|\.value|\.valueOrShown)\s*\([^;{}()]*?\b0\s*,\s*['"]([a-z0-9_]+)['"]""",
      multiLine: true,
    );
    for (final f in _sourceFiles(Directory('${root.path}/app/lib'), {
      '.dart',
    })) {
      final rel = f.path.substring(root.path.length + 1);
      if (allowedFiles.contains(rel)) continue;
      final clean = _stripCommentsPreserveLines(f.readAsStringSync());
      for (final m in dartRe.allMatches(clean)) {
        final prop = m.group(1)!;
        if (!envProps.contains(prop)) continue;
        final line = _lineOfOffset(clean, m.start);
        hits.add(
          '$rel:$line (layer 0 env prop $prop) -> ${m.group(0)!.replaceAll(RegExp(r'\s+'), ' ')}',
        );
      }
    }

    final cppRe = RegExp(
      r'''(?:doc_word|doc_word_ref|doc_word_at|doc_number)\s*\([^;{}]*?,\s*0\s*,\s*"([a-z0-9_]+)"''',
      multiLine: true,
    );
    for (final f in _sourceFiles(Directory('${root.path}/engine'), {
      '.cpp',
      '.h',
    })) {
      final rel = f.path.substring(root.path.length + 1);
      if (allowedFiles.contains(rel)) continue;
      final clean = _stripCommentsPreserveLines(f.readAsStringSync());
      for (final m in cppRe.allMatches(clean)) {
        final prop = m.group(1)!;
        if (!envProps.contains(prop)) continue;
        final line = _lineOfOffset(clean, m.start);
        hits.add(
          '$rel:$line (layer 0 env prop $prop) -> ${m.group(0)!.replaceAll(RegExp(r'\s+'), ' ')}',
        );
      }
    }

    expect(
      hits,
      isEmpty,
      reason:
          'Found ${hits.length} hardcoded layer-0 reads of stage+environment properties:\n${hits.join('\n')}',
    );
  });
}
