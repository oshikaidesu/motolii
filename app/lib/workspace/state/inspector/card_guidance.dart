// Resolves Inspector card guidance from code & `.vism/` bundles: Markdown docs, live examples,
// no-op precondition hints with one-click repairs, and lightweight I/O summaries.
import 'dart:convert' show jsonDecode;

import 'package:flutter/foundation.dart' show VoidCallback;

import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/host_cards.dart' show hostCards;
import 'package:motolii/storage/disk.dart' show existsFile;
import 'package:motolii/storage/guide_translator.dart'
    show GuideTranslator, detectGuideLanguage, supportedAppLanguages;
import 'package:motolii/storage/script_files.dart' show textOf;
import 'package:motolii/storage/shelf/shelf_meta.dart' show shelfMetaOfFile;
import 'package:motolii/workspace/shelf/effect_code.dart' show EffectCode;
import 'package:motolii/workspace/state/inspector/inspector_actions.dart'
    show aboutEffect;
import 'package:motolii/workspace/state/layers/layer_reads.dart'
    show layerValue, layerWord;
import 'package:motolii/workspace/state/tiles/effect_code_cards.dart'
    show codeOfCard, codeSource, isVismPackPath, readVismPack, vismPackDir;
import 'package:motolii/workspace/state/workspace_controller.dart';

const _shelfRoots = {
  'effects',
  'expressions',
  'relations',
  'create',
  'shelves',
};
final _eachDecl = RegExp(r'\bfunction\s+each\b');
final _relateDecl = RegExp(r'\bfunction\s+(?:relate|force)\b');
final _pictureHeader = RegExp(r'//\s*--picture@([A-Za-z0-9_]+):([^\r\n,]+)');
final _soundHeader = RegExp(
  r'--sound@|get(?:Byte|Float)(?:Frequency|TimeDomain)Data',
);
final _dataUse = RegExp(r'\.data\s*\(');
final _outKeys = <String, RegExp>{
  'x': RegExp(r'\bx\s*:'),
  'y': RegExp(r'\by\s*:'),
  'z': RegExp(r'\bz\s*:'),
  'size': RegExp(r'\bsize\s*:'),
  'scale': RegExp(r'\bscale_[xyz]\s*:'),
  'rotate': RegExp(r'\brotate(?:_[xyz])?\s*:'),
  'opacity': RegExp(r'\bopacity\s*:'),
  'color': RegExp(r'\bcolou?r\s*:'),
  'physics': RegExp(r'\bmass\s*:'),
};

String _readCardSource(String word) {
  final src = codeSource(word);
  if (isVismPackPath(src)) {
    final pack = readVismPack(src);
    if (pack == null || pack.steps.isEmpty) return '';
    return [for (final s in pack.steps) textOf(s)].join('\n');
  }
  return existsFile(src) ? textOf(src) : '';
}

String? _packageReadmeOf(String src, {String? preferredLang}) {
  final dir = isVismPackPath(src)
      ? (src.endsWith('.vism')
            ? src
            : (src.contains('/')
                  ? src.substring(0, src.lastIndexOf('/'))
                  : '.'))
      : () {
          final slash = src.lastIndexOf('/');
          if (slash <= 0) return null;
          final d = src.substring(0, slash);
          return _shelfRoots.contains(d.split('/').last) ? null : d;
        }();
  if (dir == null) return null;
  final lang = preferredLang?.trim().toLowerCase();
  if (lang != null && lang.isNotEmpty && lang != 'en') {
    for (final cand in ['$dir/README.$lang.md', '$dir/readme.$lang.md']) {
      if (existsFile(cand)) return cand;
    }
  }
  for (final cand in ['$dir/README.md', '$dir/readme.md']) {
    if (existsFile(cand)) return cand;
  }
  return null;
}

String? _matchParamName(List<String> names, String key) {
  if (names.contains(key)) return key;
  for (final n in names) {
    if (n == 'js_$key' || n.endsWith(':$key') || n.endsWith(':js_$key')) {
      return n;
    }
  }
  for (final n in names) {
    if (n.endsWith('_$key')) return n;
  }
  return null;
}

({String label, VoidCallback run})? _exampleRunner(
  WorkspaceController ws,
  int thing,
  List<String> names,
  String exampleFile,
) {
  try {
    final decoded = jsonDecode(textOf(exampleFile));
    if (decoded is! Map) return null;
    final label =
        decoded['label'] is String &&
            (decoded['label'] as String).trim().isNotEmpty
        ? (decoded['label'] as String).trim()
        : 'Try Example';
    final copies = decoded['copies'] is num
        ? (decoded['copies'] as num).round()
        : null;
    final split = decoded['split'] is String
        ? (decoded['split'] as String).trim()
        : null;
    final values = decoded['values'] is Map ? decoded['values'] as Map : null;
    return (
      label: label,
      run: () {
        final m = ws.inside;
        if (m == null || thing <= 0) return;
        final kind = layerWord(ws, thing, 'kind');
        final curSplit = layerWord(ws, thing, 'split');
        final curCopies = (layerValue(ws, thing, 'copies', 1) ?? 1).round();
        final children = ws.layers
            .where(
              (l) => (layerValue(ws, l.id, 'parent', 0) ?? 0).round() == thing,
            )
            .length;
        int? ticket;
        if (kind == 'text' &&
            split != null &&
            split.isNotEmpty &&
            (curSplit.isEmpty || curSplit == 'none')) {
          ticket = m.later('say', layer: thing, name: 'split', word: split);
        } else if (copies != null &&
            copies > 1 &&
            curCopies <= 1 &&
            children <= 1 &&
            (curSplit.isEmpty || curSplit == 'none')) {
          ticket = m.later(
            'put',
            layer: thing,
            name: 'copies',
            number: copies.toDouble(),
          );
        }
        if (values != null) {
          for (final entry in values.entries) {
            final key = '${entry.key}';
            final val = entry.value;
            final target = _matchParamName(names, key);
            if (target == null) continue;
            if (val is num) {
              ticket = m.later(
                'put',
                layer: thing,
                name: target,
                number: val.toDouble(),
              );
            } else if (val is String) {
              ticket = m.later('say', layer: thing, name: target, word: val);
            }
          }
        }
        if (ticket != null) {
          ws.after(ticket, (_, _) => ws.reread());
        }
      },
    );
  } catch (_) {
    return null;
  }
}

String _langLabel(String code) {
  final c = code.trim().toLowerCase();
  for (final (k, label) in supportedAppLanguages) {
    if (k == c) return label;
  }
  return c.toUpperCase();
}

String _rewriteGuidePrompt(String src, String targetLang) {
  final lang = targetLang.trim().toLowerCase();
  final label = _langLabel(lang);
  if (isVismPackPath(src)) {
    final dir = vismPackDir(src);
    final outFile = lang == 'en' ? '$dir/README.md' : '$dir/README.$lang.md';
    return 'Read the `.vism/` effect code in `$dir` and write a concise, beginner-friendly Markdown guide in $label to `$outFile`. '
        'Focus on what visual look the user gets, any prerequisites, and what each slider visibly changes (avoid formulas or GPU jargon; keep exact slider labels).';
  }
  final sep = src.lastIndexOf('/');
  final dir = sep > 0 ? src.substring(0, sep) : '.';
  final file = sep >= 0 ? src.substring(sep + 1) : src;
  final stem = file.endsWith('.tgpu.js')
      ? file.substring(0, file.length - 8)
      : (file.contains('.') ? file.substring(0, file.lastIndexOf('.')) : file);
  final keyName = lang == 'en' ? 'guide' : 'guide_$lang';
  return 'Read `$src` and write a concise, beginner-friendly `$keyName: |` Markdown guide in $label under "$stem" in `$dir/meta.yaml`, preserving all existing entries and fields. '
      'Focus on what visual look the user gets, any prerequisites, and what each slider visibly changes (avoid formulas or GPU jargon; keep exact slider labels).';
}

/// Resolves Markdown guide and optional `example.json` trigger for card [title] on layer [thing].
CardGuide? cardGuideOf(
  WorkspaceController ws,
  int thing,
  String title,
  List<String> names,
) {
  final code = codeOfCard(ws, thing, title, names);
  final targetLang = GuideTranslator.targetLanguage();
  String markdown = '';
  String? originalMarkdown;
  String? codeSrc;
  ({String label, VoidCallback run})? example;
  if (code != null) {
    final src = codeSource(code.word);
    codeSrc = src;
    final readme = _packageReadmeOf(src, preferredLang: targetLang);
    if (readme != null) {
      markdown = textOf(readme).trim();
      final fallbackReadme = _packageReadmeOf(src);
      if (fallbackReadme != null && fallbackReadme != readme) {
        final orig = textOf(fallbackReadme).trim();
        if (orig.isNotEmpty && orig != markdown) originalMarkdown = orig;
      }
    }
    if (markdown.isEmpty) {
      final meta = shelfMetaOfFile(src);
      if (meta != null) {
        final localized = meta.guideFor(targetLang).trim();
        if (localized.isNotEmpty) {
          markdown = localized;
          final orig = meta.guide.trim();
          if (orig.isNotEmpty && orig != markdown) originalMarkdown = orig;
        }
      }
    }
    if (isVismPackPath(src)) {
      final ex = readVismPack(src)?.exampleFile;
      if (ex != null && thing > 0) {
        example = _exampleRunner(ws, thing, names, ex);
      }
    }
  }
  if (markdown.isEmpty) {
    final about = aboutEffect(ws, title).trim();
    if (about.isNotEmpty) markdown = about;
  }
  if (markdown.isEmpty && example == null) return null;
  final sourceLang = detectGuideLanguage(markdown);
  return (
    markdown: markdown,
    sourceLang: sourceLang,
    originalMarkdown: originalMarkdown,
    exampleLabel: example?.label,
    onTryExample: example?.run,
    onTranslate: (lang) => GuideTranslator.translateMarkdown(
      markdown,
      fromLang: sourceLang,
      toLang: lang,
    ),
    onDownloadModel: (lang) => GuideTranslator.downloadModel(sourceLang, lang),
    onRewriteWithAgent: codeSrc == null
        ? null
        : () {
            final lang = GuideTranslator.targetLanguage();
            final prompt = _rewriteGuidePrompt(codeSrc!, lang);
            final prev = ws.viewOf<(String, int)?>('agent.ask', null)?.$2 ?? 0;
            ws.setView('agent.ask', (prompt, prev + 1));
            ws.front('Agent');
          },
  );
}

/// Detects silent no-op conditions on a code card and offers one-click repairs.
CardHint? cardHintOf(
  WorkspaceController ws,
  int thing,
  String title,
  List<String> names,
) {
  if (hostCards.containsKey(title)) return null;
  final code = codeOfCard(ws, thing, title, names);
  if (code == null) return null;
  final src = _readCardSource(code.word);

  // 1. Array expression (`function each`) on a single unsplit item with no children.
  if (thing > 0 && _eachDecl.hasMatch(src)) {
    final copies = (layerValue(ws, thing, 'copies', 1) ?? 1).round();
    final split = layerWord(ws, thing, 'split');
    final isSplit = split.isNotEmpty && split != 'none';
    final children = ws.layers
        .where((l) => (layerValue(ws, l.id, 'parent', 0) ?? 0).round() == thing)
        .length;
    if (copies <= 1 && !isSplit && children <= 1) {
      final isText = layerWord(ws, thing, 'kind') == 'text';
      return (
        message: '1 item only — needs multiple copies or children',
        actions: [
          if (isText)
            (
              label: 'Split letters',
              run: () => ws.after(
                ws.inside!.later(
                  'say',
                  layer: thing,
                  name: 'split',
                  word: 'letters',
                ),
                (_, _) => ws.reread(),
              ),
            ),
          (
            label: 'Set copies: 8',
            run: () => ws.after(
              ws.inside!.later('put', layer: thing, name: 'copies', number: 8),
              (_, _) => ws.reread(),
            ),
          ),
        ],
      );
    }
  }

  // 2. Required layer reference (`--picture@`) that guards on `!k.<name>` and is currently unset.
  if (thing > 0) {
    for (final m in _pictureHeader.allMatches(src)) {
      final key = m.group(1) ?? '';
      final label = (m.group(2) ?? key).trim();
      if (key.isEmpty) continue;
      final guardsUnset =
          RegExp('!\\s*k\\.$key\\b').hasMatch(src) ||
          key == 'leader' ||
          key == 'target';
      if (!guardsUnset) continue;
      final paramName = _matchParamName(names, key);
      if (paramName == null) continue;
      final cur = layerValue(ws, thing, paramName, 0) ?? 0;
      if (cur <= 0) {
        return (
          message: 'Pick a $label layer below to activate',
          actions: const [],
        );
      }
    }
  }

  // 3. Code card with zero declared sliders/parameters.
  if (names.isEmpty) {
    return (
      message: 'No sliders declared — open Code or add // --track@',
      actions: [(label: 'Open Code', run: () => EffectCode.show(ws, title))],
    );
  }
  return null;
}

/// Lightweight auto-extracted I/O summary for code cards (e.g. `8 copies → x, y, rotate`).
String cardIoSummaryOf(
  WorkspaceController ws,
  int thing,
  String title,
  List<String> names,
) {
  if (hostCards.containsKey(title)) return '';
  final code = codeOfCard(ws, thing, title, names);
  if (code == null) return '';
  final src = _readCardSource(code.word);
  if (src.isEmpty) return '';

  final inputs = <String>[];
  if (_eachDecl.hasMatch(src)) {
    if (thing > 0) {
      final split = layerWord(ws, thing, 'split');
      final children = ws.layers
          .where(
            (l) => (layerValue(ws, l.id, 'parent', 0) ?? 0).round() == thing,
          )
          .length;
      final copies = (layerValue(ws, thing, 'copies', 1) ?? 1).round();
      if (split.isNotEmpty && split != 'none') {
        inputs.add(split);
      } else if (children > 1) {
        inputs.add('$children children');
      } else {
        inputs.add(copies > 1 ? '$copies copies' : 'copies');
      }
    } else {
      inputs.add('copies');
    }
  } else if (_relateDecl.hasMatch(src)) {
    inputs.add('layers');
  }
  if (_soundHeader.hasMatch(src)) inputs.add('audio');
  if (_dataUse.hasMatch(src)) inputs.add('data');
  for (final m in _pictureHeader.allMatches(src)) {
    final label = (m.group(2) ?? '').trim();
    if (label.isNotEmpty && !inputs.contains(label)) {
      inputs.add(label);
      break;
    }
  }

  final outputs = <String>[
    for (final e in _outKeys.entries)
      if (e.value.hasMatch(src)) e.key,
  ];
  if (inputs.isEmpty || outputs.isEmpty) return '';
  return '${inputs.join(' + ')} → ${outputs.join(', ')}';
}
