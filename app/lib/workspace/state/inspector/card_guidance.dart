// Resolves Inspector card guidance from code & `.vism/` bundles: Markdown docs, live examples,
// no-op precondition hints with one-click repairs, and lightweight I/O summaries.
import 'dart:convert' show jsonDecode;

import 'package:flutter/foundation.dart' show VoidCallback;

import 'package:motolii/bridge/engine_paths.dart' show motoliiDir;
import 'package:motolii/bridge/motolii_shelves.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/host_cards.dart' show hostCards;
import 'package:motolii/storage/disk.dart' show existsFile, modifiedOf;
import 'package:motolii/storage/guide_translator.dart'
    show GuideTranslator, detectGuideLanguage, supportedAppLanguages;
import 'package:motolii/storage/script_files.dart' show textOf;
import 'package:motolii/storage/shelf/shelf_meta.dart' show shelfMetaOfFile;
import 'package:motolii/workspace/shelf/effect_code.dart' show EffectCode;
import 'package:motolii/workspace/state/inspector/inspector_actions.dart'
    show aboutEffect;
import 'package:motolii/workspace/state/inspector/inspector_reads.dart'
    show shownFactOf;
import 'package:motolii/workspace/state/layers/layer_reads.dart'
    show layerValue, layerWord;
import 'package:motolii/workspace/state/tiles/effect_code_cards.dart'
    show codeOfCard, codeSource, isVismPackPath, readVismPack, vismPackDir;
import 'package:motolii/workspace/state/tiles/tile_review.dart';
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

/// Pre-parsed static facts extracted from a card's source code, cached by file mtime.
class CardSourceAnalysis {
  const CardSourceAnalysis({
    required this.isEmpty,
    required this.hasEach,
    required this.hasRelate,
    required this.hasSound,
    required this.hasData,
    required this.pictureHeaders,
    required this.outputs,
  });

  static const empty = CardSourceAnalysis(
    isEmpty: true,
    hasEach: false,
    hasRelate: false,
    hasSound: false,
    hasData: false,
    pictureHeaders: [],
    outputs: [],
  );

  final bool isEmpty;
  final bool hasEach;
  final bool hasRelate;
  final bool hasSound;
  final bool hasData;
  final List<({String key, String label, bool guardsUnset})> pictureHeaders;
  final List<String> outputs;
}

typedef _ExampleSpec = ({
  String label,
  int? copies,
  String? split,
  Map<String, Object?>? values,
});

const _maxGuidanceCache = 256;
final _analysisCache = <String, (String, CardSourceAnalysis)>{};
final _readmePathCache = <String, (int, String?)>{};
final _readmeTextCache = <String, (int, String)>{};
final _exampleCache = <String, (int, _ExampleSpec?)>{};

void _putBounded<K, V>(Map<K, V> cache, K key, V value) {
  if (!cache.containsKey(key) && cache.length >= _maxGuidanceCache) {
    cache.remove(cache.keys.first);
  }
  cache[key] = value;
}

/// Clears cached source analysis, README paths/texts, and example JSON specs.
void clearCardGuidanceCache() {
  _analysisCache.clear();
  _readmePathCache.clear();
  _readmeTextCache.clear();
  _exampleCache.clear();
}

int _stampMs(String path) => modifiedOf(path)?.microsecondsSinceEpoch ?? -1;

String _cachedTextOf(String path) {
  final stamp = _stampMs(path);
  if (stamp < 0) return '';
  final hit = _readmeTextCache[path];
  if (hit != null && hit.$1 == stamp) return hit.$2;
  final text = textOf(path);
  _putBounded(_readmeTextCache, path, (stamp, text));
  return text;
}

/// Returns mtime-cached static analysis of a card's code word (used by hints & I/O summary).
CardSourceAnalysis analyzeCardSource(String word) {
  final src = codeSource(word);
  final List<String> files;
  if (isVismPackPath(src)) {
    final pack = readVismPack(src);
    if (pack == null || pack.steps.isEmpty) return CardSourceAnalysis.empty;
    files = pack.steps;
  } else {
    if (!existsFile(src)) return CardSourceAnalysis.empty;
    files = [src];
  }
  final stamp = [for (final f in files) '$f@${_stampMs(f)}'].join('\x00');
  final hit = _analysisCache[word];
  if (hit != null && hit.$1 == stamp) return hit.$2;

  final text = files.length == 1
      ? textOf(files.first)
      : [for (final f in files) textOf(f)].join('\n');
  if (text.isEmpty) {
    _putBounded(_analysisCache, word, (stamp, CardSourceAnalysis.empty));
    return CardSourceAnalysis.empty;
  }

  final pictures = <({String key, String label, bool guardsUnset})>[];
  for (final m in _pictureHeader.allMatches(text)) {
    final key = m.group(1) ?? '';
    final label = (m.group(2) ?? key).trim();
    if (key.isEmpty && label.isEmpty) continue;
    final guardsUnset =
        key.isNotEmpty &&
        (RegExp('!\\s*k\\.$key\\b').hasMatch(text) ||
            key == 'leader' ||
            key == 'target');
    pictures.add((key: key, label: label, guardsUnset: guardsUnset));
  }

  final analysis = CardSourceAnalysis(
    isEmpty: false,
    hasEach: _eachDecl.hasMatch(text),
    hasRelate: _relateDecl.hasMatch(text),
    hasSound: _soundHeader.hasMatch(text),
    hasData: _dataUse.hasMatch(text),
    pictureHeaders: pictures,
    outputs: [
      for (final e in _outKeys.entries)
        if (e.value.hasMatch(text)) e.key,
    ],
  );
  _putBounded(_analysisCache, word, (stamp, analysis));
  return analysis;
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
  final lang = preferredLang?.trim().toLowerCase() ?? '';
  final cacheKey = '$dir\x00$lang';
  final dirStamp = _stampMs(dir);
  final hit = _readmePathCache[cacheKey];
  if (hit != null && hit.$1 == dirStamp) return hit.$2;

  String? found;
  if (lang.isNotEmpty && lang != 'en') {
    for (final cand in ['$dir/README.$lang.md', '$dir/readme.$lang.md']) {
      if (existsFile(cand)) {
        found = cand;
        break;
      }
    }
  }
  if (found == null) {
    for (final cand in ['$dir/README.md', '$dir/readme.md']) {
      if (existsFile(cand)) {
        found = cand;
        break;
      }
    }
  }
  _putBounded(_readmePathCache, cacheKey, (dirStamp, found));
  return found;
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

_ExampleSpec? _readExampleSpec(String exampleFile) {
  final stamp = _stampMs(exampleFile);
  if (stamp < 0) return null;
  final hit = _exampleCache[exampleFile];
  if (hit != null && hit.$1 == stamp) return hit.$2;
  _ExampleSpec? spec;
  try {
    final decoded = jsonDecode(textOf(exampleFile));
    if (decoded is Map) {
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
      final values = decoded['values'] is Map
          ? {
              for (final e in (decoded['values'] as Map).entries)
                '${e.key}': e.value as Object?,
            }
          : null;
      spec = (label: label, copies: copies, split: split, values: values);
    }
  } catch (_) {
    spec = null;
  }
  _putBounded(_exampleCache, exampleFile, (stamp, spec));
  return spec;
}

({String label, VoidCallback run})? _exampleRunner(
  WorkspaceController ws,
  int thing,
  List<String> names,
  String exampleFile,
) {
  final spec = _readExampleSpec(exampleFile);
  if (spec == null) return null;
  final (:label, :copies, :split, :values) = spec;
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
          final key = entry.key;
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
      markdown = _cachedTextOf(readme).trim();
      final fallbackReadme = _packageReadmeOf(src);
      if (fallbackReadme != null && fallbackReadme != readme) {
        final orig = _cachedTextOf(fallbackReadme).trim();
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
  final analysis = analyzeCardSource(code.word);

  // 1. Array expression (`function each`) on a single unsplit item with no children.
  if (thing > 0 && analysis.hasEach) {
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
              run: () {
                final m = ws.inside;
                if (m == null) return;
                ws.after(
                  m.later('say', layer: thing, name: 'split', word: 'letters'),
                  (_, _) => ws.reread(),
                );
              },
            ),
          (
            label: 'Set copies: 8',
            run: () {
              final m = ws.inside;
              if (m == null) return;
              ws.after(
                m.later('put', layer: thing, name: 'copies', number: 8),
                (_, _) => ws.reread(),
              );
            },
          ),
        ],
      );
    }
  }

  // 2. Required layer reference (`--picture@`) that guards on `!k.<name>` and is currently unset.
  if (thing > 0) {
    for (final p in analysis.pictureHeaders) {
      if (p.key.isEmpty || !p.guardsUnset) continue;
      final paramName = _matchParamName(names, p.key);
      if (paramName == null) continue;
      final cur = layerValue(ws, thing, paramName, 0) ?? 0;
      if (cur <= 0) {
        return (
          message: 'Pick a ${p.label} layer below to activate',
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

  // 4. Empirically discovered gate switch (Layer-2 Mini Morris) that is
  // currently off, causing the effect's primary showcase knobs to stay dormant.
  if (thing > 0) {
    for (final MapEntry(key: rawGate, value: gateVal) in TileReview.heldRaw(
      motoliiDir,
      code.word,
    ).entries) {
      if (gateVal <= 0.5) continue;
      final paramName = _matchParamName(names, rawGate);
      if (paramName == null) continue;
      final cur = layerValue(ws, thing, paramName, 0) ?? 0;
      if (cur < 0.5) {
        final label = shownFactOf(ws, paramName)?.label ?? rawGate;
        return (
          message: 'Main effect is currently gated off ($label)',
          actions: [
            (
              label: 'Enable $label',
              run: () {
                final m = ws.inside;
                if (m == null) return;
                ws.after(
                  m.later(
                    'put',
                    layer: thing,
                    name: paramName,
                    number: gateVal,
                  ),
                  (_, _) => ws.reread(),
                );
              },
            ),
          ],
        );
      }
    }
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
  final analysis = analyzeCardSource(code.word);
  if (analysis.isEmpty) return '';

  final inputs = <String>[];
  if (analysis.hasEach) {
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
  } else if (analysis.hasRelate) {
    inputs.add('layers');
  }
  if (analysis.hasSound) inputs.add('audio');
  if (analysis.hasData) inputs.add('data');
  for (final p in analysis.pictureHeaders) {
    if (p.label.isNotEmpty && !inputs.contains(p.label)) {
      inputs.add(p.label);
      break;
    }
  }

  final outputs = analysis.outputs;
  if (inputs.isEmpty || outputs.isEmpty) return '';
  return '${inputs.join(' + ')} → ${outputs.join(', ')}';
}

/// Returns the cached shelf tile PNG path for a file-backed effect card, or
/// null when unavailable (host cards or unrendered tiles).
String? cardPreviewPathOf(
  WorkspaceController ws,
  int thing,
  String title,
  List<String> names,
) {
  if (thing <= 0 || hostCards.containsKey(title)) return null;
  final file = codeOfCard(ws, thing, title, names)?.word;
  if (file == null || file.isEmpty) return null;
  final pic = ws.inside?.tileImage(file) ?? '';
  return pic.isNotEmpty && existsFile(pic) ? pic : null;
}
