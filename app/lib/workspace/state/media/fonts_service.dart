// What the Fonts shelf asks of the engine: the font files it can set text in, the text layers in each font, setting a
// text layer's font or adding one, and each font's kind and look for the map.
import 'dart:convert';
import 'dart:typed_data';

import 'package:motolii/bridge/engine_paths.dart' show motoliiDir, motoliiOwn;
import 'package:motolii/bridge/motolii.dart' show Motolii;
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/bridge/motolii_shelves.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/inspector/cards/text/text_ranges.dart';
import 'package:motolii/storage/io/disk.dart'
    show entriesKept, modifiedMicrosOf;
import 'package:motolii/storage/io/host_platform.dart'
    show homeFolder, windowsFontFolders;
import 'package:motolii/storage/media/picture_files.dart'
    show featuresKept, keepFeatures;
import 'package:motolii/storage/io/disk.dart' show readTextNow;
import 'package:motolii/workspace/state/inspector/inspector_selection.dart'
    show activeUnlockedTargets;
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/layers/layer_reads.dart' show layerWord;
import 'package:motolii/workspace/state/media/pictures_service.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

final _fontFile = RegExp(r'\.(ttf|otf|ttc|otc)$', caseSensitive: false);

typedef FontsRead = ({
  List<({String path, String family, String? script, String? sample})> fonts,
  int unoffered,
  Map<String, String> samples,
  Map<String, Set<String>> tags,
});

/// Orders script probes so distinctive non-Latin scripts (Japanese/Korean before Han,
/// then Arabic/Hebrew/Thai/Indic/etc.) win over Latin [sampleLine], while Cyrillic and
/// Greek follow Latin so pan-European Latin fonts (Helvetica, Times) stay Latin.
List<({String? script, String text})> buildFontScriptProbes(
  List<(String script, String text)> scripts,
  String sampleLine,
) {
  const cjkPriority = {'Japanese', 'Korean'};
  const panEuropean = {'Cyrillic', 'Greek'};
  final firstTier = <({String? script, String text})>[];
  final distinctive = <({String? script, String text})>[];
  final afterLatin = <({String? script, String text})>[];
  for (final (script, text) in scripts) {
    if (text.isEmpty || script == 'Latin') continue;
    if (cjkPriority.contains(script)) {
      firstTier.add((script: script, text: text));
    } else if (panEuropean.contains(script)) {
      afterLatin.add((script: script, text: text));
    } else {
      distinctive.add((script: script, text: text));
    }
  }
  return [
    ...firstTier,
    ...distinctive,
    (script: null, text: sampleLine),
    ...afterLatin,
  ];
}

/// Resolves a relative document font path via the attached engine, or returns [path].
String wholeFontPath(WorkspaceController ws, String path) {
  final m = ws.inside;
  if (m == null || path.isEmpty) return path;
  return m.whole(path);
}

/// Reads the font files the engine can set text in: the fonts of this machine, the bundled fallback font, the user's own and
/// the document's folder. A font is named after its file. A collection (.ttc) is one row and only its first face is used,
/// because ThorVG sets no other (see thorvg_ttc.patch).
/// Distinctive non-Latin scripts are probed before [sampleLine] (from Google Fonts' gflanguages samples.json),
/// and pan-European scripts (Cyrillic/Greek) after [sampleLine] so Latin fonts are not misclassified.
/// Font tags are fetched in the same background isolate to avoid synchronous FFI on the UI thread.
Future<FontsRead> readFontFiles(
  WorkspaceController ws,
  String sampleLine,
) async {
  final files = <String>[];
  for (final dir in [
    '/System/Library/Fonts',
    '/System/Library/Fonts/Supplemental',
    '/Library/Fonts',
    '$homeFolder/Library/Fonts',
    ...windowsFontFolders,
    // The bundled fallback font the engine draws with.
    '$motoliiDir/third_party/noto_sans_jp',
    '$motoliiOwn/fonts',
    ?ws.documentFolder,
  ]) {
    files.addAll(
      await entriesKept(
        dir,
        (e, _) async => e.file && _fontFile.hasMatch(e.path) ? e.path : null,
      ),
    );
  }
  var scripts = const <(String, String)>[];
  try {
    scripts = [
      for (final s in jsonDecode(
        readTextNow('$motoliiDir/third_party/gflanguages/samples.json'),
      ) as List)
        for (final w in [s['sample'], s['letters']])
          // The sample text, or else the first letters of the alphabet for a script that has no sample.
          if (w is String && w.isNotEmpty) ('${s['script']}', w),
    ];
  } catch (_) {
    // Without samples.json only fonts with Latin letters are offered.
  }
  final m = ws.inside;
  if (m == null || m.libPath.isEmpty) {
    return (
      fonts:
          const <
            ({String path, String family, String? script, String? sample})
          >[],
      unoffered: 0,
      samples: const <String, String>{},
      tags: const <String, Set<String>>{},
    );
  }
  final probes = buildFontScriptProbes(scripts, sampleLine);
  final probeTexts = [for (final p in probes) p.text];
  final scanned = await scanFontsInIsolate(m.libPath, files, probeTexts);
  final first = scanned.first;
  final tags = scanned.tags;
  if (!m.isClosed) {
    m.fontKinds.addAll(tags);
  }
  String familyOf(String f) {
    final base = f.split(RegExp(r'[/\\]')).last;
    final dot = base.lastIndexOf('.');
    return dot > 0 ? base.substring(0, dot) : base;
  }

  final fonts = [
    for (final (i, f) in files.indexed)
      if (i < first.length && first[i] >= 0 && first[i] < probes.length)
        (
          path: f,
          family: familyOf(f),
          script: probes[first[i]].script,
          sample: probes[first[i]].script == null
              ? null
              : probes[first[i]].text,
        ),
  ]..sort((a, b) => a.family.toLowerCase().compareTo(b.family.toLowerCase()));
  return (
    fonts: fonts,
    unoffered: first.where((k) => k < 0).length,
    samples: {
      for (final f in fonts)
        if (f.sample != null) f.path: f.sample!,
    },
    tags: tags,
  );
}

Set<String> fontFileTags(WorkspaceController ws, String path) =>
    ws.inside?.fontTags(path) ?? const <String>{};

Map<String, Layer> textLayersByFile(WorkspaceController ws) {
  final m = ws.inside;
  if (m == null) return const {};
  return {
    for (final l in ws.layers)
      if (m.word(l.id, 'kind') == 'text') m.whole(m.word(l.id, 'file')): l,
  };
}

bool isTextLayer(WorkspaceController ws, int layer) =>
    layerWord(ws, layer, 'kind') == 'text';

bool selectedIsText(WorkspaceController ws) {
  final ids = <int>{?ws.selected, ...ws.many};
  for (final id in ids) {
    if (isTextLayer(ws, id)) return true;
  }
  return false;
}

List<int> _selectedUnlockedTextLayers(WorkspaceController ws, Motolii m) {
  final targets = activeUnlockedTargets(ws, ws.selected);
  return [
    for (final id in targets)
      if (m.word(id, 'kind') == 'text') id,
  ];
}

void setFontOnSelection(
  WorkspaceController ws,
  String path, {
  required ({String text, int start, int end})? picked,
  String? charClass,
  required void Function(bool done, String why) told,
}) {
  final m = ws.inside;
  if (m == null) return;
  final t = ws.selected;
  final textTargets = _selectedUnlockedTextLayers(ws, m);
  if (textTargets.length == 1 && textTargets.first == t && t != null) {
    // Letters selected in a single unlocked text layer take the font as a range.
    if (pickedLetters(m.word(t, 'text'), picked) case final at?) {
      return ws.after(
        m.sayLater(
          t,
          'text_styles',
          styleRange(
            m.word(t, 'text_styles'),
            at.start,
            at.count,
            'font-family',
            "'$path'",
          ),
        ),
        told,
      );
    }
  }
  if (textTargets.isNotEmpty) {
    if (textTargets.length == 1) {
      final only = textTargets.first;
      if (charClass != null && charClass.isNotEmpty) {
        final next = styleClass(
          m.word(only, 'text_styles'),
          charClass,
          'font-family',
          "'$path'",
        );
        return ws.after(m.sayLater(only, 'text_styles', next), told);
      }
      return ws.after(m.sayLater(only, 'file', path), told);
    }
    m.beginUndoGroup();
    for (final id in textTargets) {
      if (charClass != null && charClass.isNotEmpty) {
        final next = styleClass(
          m.word(id, 'text_styles'),
          charClass,
          'font-family',
          "'$path'",
        );
        ws.after(m.sayLater(id, 'text_styles', next));
      } else {
        ws.after(m.sayLater(id, 'file', path));
      }
    }
    return ws.after(m.endUndoGroup(), told);
  }
  if (selectedIsText(ws)) return;
  addTextIn(ws, path, told);
}

void clearFontClassOnSelection(
  WorkspaceController ws,
  String charClass, {
  required void Function(bool done, String why) told,
}) {
  final m = ws.inside;
  if (m == null) return;
  final textTargets = _selectedUnlockedTextLayers(ws, m);
  if (textTargets.isEmpty) return;
  if (textTargets.length == 1) {
    final only = textTargets.first;
    final next = styleClass(
      m.word(only, 'text_styles'),
      charClass,
      'font-family',
      null,
    );
    ws.after(m.sayLater(only, 'text_styles', next), told);
    return;
  }
  m.beginUndoGroup();
  for (final id in textTargets) {
    final next = styleClass(
      m.word(id, 'text_styles'),
      charClass,
      'font-family',
      null,
    );
    ws.after(m.sayLater(id, 'text_styles', next));
  }
  ws.after(m.endUndoGroup(), told);
}

void clearAllFontClassesOnSelection(
  WorkspaceController ws,
  Iterable<String> classes, {
  required void Function(bool done, String why) told,
}) {
  final m = ws.inside;
  if (m == null) return;
  final textTargets = _selectedUnlockedTextLayers(ws, m);
  if (textTargets.isEmpty) return;
  if (textTargets.length == 1) {
    final only = textTargets.first;
    var next = m.word(only, 'text_styles');
    for (final cls in classes) {
      next = styleClass(next, cls, 'font-family', null);
    }
    ws.after(m.sayLater(only, 'text_styles', next), told);
    return;
  }
  m.beginUndoGroup();
  for (final id in textTargets) {
    var next = m.word(id, 'text_styles');
    for (final cls in classes) {
      next = styleClass(next, cls, 'font-family', null);
    }
    ws.after(m.sayLater(id, 'text_styles', next));
  }
  ws.after(m.endUndoGroup(), told);
}

/// Applies a composite font preset (Base font + all per-class font overrides) in a single undo step.
void applyCompositePresetOnSelection(
  WorkspaceController ws, {
  required String basePath,
  required Map<String, String> classFonts,
  required Iterable<String> allClasses,
  required void Function(bool done, String why) told,
}) {
  final m = ws.inside;
  if (m == null) return;
  final textTargets = _selectedUnlockedTextLayers(ws, m);
  if (textTargets.isEmpty) return;
  m.beginUndoGroup();
  for (final id in textTargets) {
    var next = m.word(id, 'text_styles');
    for (final cls in allClasses) {
      final target = classFonts[cls];
      final effective =
          target != null && target.isNotEmpty && target != basePath
          ? "'$target'"
          : null;
      next = styleClass(next, cls, 'font-family', effective);
    }
    if (basePath.isNotEmpty) {
      ws.after(m.sayLater(id, 'file', basePath));
    }
    ws.after(m.sayLater(id, 'text_styles', next));
  }
  ws.after(m.endUndoGroup(), told);
}

void addTextIn(
  WorkspaceController ws,
  String font,
  void Function(bool done, String why) told, {
  String textStyles = '',
}) {
  final m = ws.inside;
  if (m == null) return;
  // The new text layer, its styles, and its colors form one undo step.
  m.beginUndoGroup();
  ws.after(m.addLater(name: 'text', word: font), null, (made) {
    ws.select(made);
  });
  if (textStyles.isNotEmpty) {
    m.sayLater(-1, 'text_styles', textStyles);
  }
  applyChosenInks(ws, 'text', '');
  ws.after(m.endUndoGroup(), told);
}

String fontKindOf(WorkspaceController ws, String path) {
  final t = ws.inside?.fontTags(path) ?? const <String>{};
  return t.contains('mono')
      ? 'mono'
      : const [
          'serif',
          'sans',
          'script',
          'ornaments',
          'symbols',
        ].firstWhere(t.contains, orElse: () => '');
}

/// Embeds each font with FontCLIP ([model]) from a specimen image drawn as FontMap draws it for FontCLIP.
/// FontMap's code is tfrere/fontmap, pipeline/render/2-generate-svgs.mjs, generateEmbeddingSVG. The specimen has
/// "Hamburge" over "fonstiv" in a 224 pixel square with a 12 pixel margin. Each line fits in its half, at most 200 wide
/// and 85 tall, is set at size 75 or smaller and is centred on its half. The text is black on white.
/// Fonts are embedded 32 at a time, and an entry is null when the font could not be drawn.
/// [wordOf] gives the sample text of a font: its lines 1 and 2 are the two lines of the specimen.
Future<List<Float32List?>> fontClipLooks(
  WorkspaceController ws,
  String model,
  List<String> files,
  String Function(String path, int line) wordOf,
) async {
  String key(String f) {
    // The cache key is the model, the font and its modification time, as for the effect thumbnails, so only a new font is embedded.
    try {
      return '$model\n$f\n${modifiedMicrosOf(f)}\n${wordOf(f, 1)} ${wordOf(f, 2)}';
    } catch (_) {
      return '';
    }
  }

  final out = [for (final f in files) featuresKept(key(f))],
      missing = [
        for (final (k, f) in files.indexed)
          if (out[k] == null && key(f).isNotEmpty) f,
      ];
  if (missing.isEmpty) return out;
  final lines = [
        for (final _ in const [1, 2])
          List<Uint8List?>.filled(missing.length, null),
      ],
      byWords = <(String, String), List<int>>{};
  for (final (k, f) in missing.indexed) {
    (byWords[(wordOf(f, 1), wordOf(f, 2))] ??= []).add(k);
  }
  for (final MapEntry(key: (a, b), value: ks) in byWords.entries) {
    // A font with its own sample text uses its own two lines.
    for (final (j, w) in [a, b].indexed) {
      final drawn = await typePicturesOf(
        ws,
        [for (final k in ks) missing[k]],
        w,
        202,
        87,
        most: 75,
      );
      for (final (i, k) in ks.indexed) {
        lines[j][k] = drawn[i];
      }
    }
  }
  for (var i = 0; i < missing.length; i += 32) {
    final some = [for (var k = i; k < missing.length && k < i + 32; k++) k],
        drawn = [
          for (final k in some)
            if (lines[0][k] != null && lines[1][k] != null) k,
        ];
    final told = drawn.isEmpty
        ? null
        : await likenessOf(ws, model, [
            for (final k in drawn) _specimen(lines[0][k]!, lines[1][k]!),
          ]);
    for (final (j, k) in drawn.indexed) {
      if (told?[j] case final t?) {
        keepFeatures(key(missing[k]), t);
        out[files.indexOf(missing[k])] = t;
      }
    }
  }
  return out;
}

Uint8List _specimen(Uint8List top, Uint8List bottom) {
  final px = Uint8List(224 * 224 * 4)..fillRange(0, 224 * 224 * 4, 255);
  for (final (line, g) in [top, bottom].indexed) {
    // Centres the line on the middle of its half.
    final y0 = 12 + 100 * line + 50 - 87 ~/ 2, x0 = 112 - 202 ~/ 2;
    for (var y = 0; y < 87; y++) {
      for (var x = 0; x < 202; x++) {
        final at = ((y0 + y) * 224 + x0 + x) * 4;
        px[at] = px[at + 1] = px[at + 2] = 255 - g[y * 202 + x];
      }
    }
  }
  return px;
}
