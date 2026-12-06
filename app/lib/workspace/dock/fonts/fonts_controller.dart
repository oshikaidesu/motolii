// What the Fonts shelf keeps while the window is open: the font files it offers, the fonts used lately, and the
// fonts' dots on the map.
import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueNotifier, visibleForTesting;

import 'package:motolii/storage/font_recent.dart';
import 'package:motolii/storage/fonts/composite_presets_file.dart';
import 'package:motolii/workspace/dock/common/shelf_tags.dart';
import 'package:motolii/workspace/dock/fonts/composite_presets.dart';
import 'package:motolii/workspace/dock/fonts/font_file.dart';
import 'package:motolii/workspace/dock/map/shelf_map.dart';
import 'package:motolii/workspace/state/media/fonts_service.dart';
import 'package:motolii/workspace/state/media/pictures_service.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

/// The size in pixels of a font's dot on the map.
/// The engine draws each family's sample word into [FontsController.dotsDrawn], because not every font is loaded in
/// Flutter. The embedding input is that image at half size, where each pixel averages four.
const fontDotSize = (96, 32);

/// What the Fonts shelf keeps while the window is open: the font files it offers, the fonts used lately, and each
/// font's dot on the map.
class FontsController {
  /// [reads] is the counter the shelves listen to; it goes up when the fonts or their dots have been read. [tags] is
  /// the window's tags, which a search of the shelf matches.
  FontsController(this.reads, this.tags);

  /// Goes up each time the fonts or their dots have been read: the shelf then looks again.
  final ValueNotifier<int> reads;

  /// The tags of the fonts, which a search matches beside their names.
  final ShelfTags tags;

  final _fileTagsCache = <String, Set<String>>{};

  /// Pending Base + per-class font overrides configured while no text layer is selected,
  /// applied when `+ Text` or double-click Place creates a text layer.
  String? pendingBaseFont;
  final _pendingClassFonts = <String, String>{};
  Map<String, String> get pendingClassFonts =>
      Map.unmodifiable(_pendingClassFonts);
  void setPendingClassFont(String cls, String path) =>
      _pendingClassFonts[cls] = path;
  void clearPendingClassFont(String cls) => _pendingClassFonts.remove(cls);
  void clearPendingClassFonts() {
    pendingBaseFont = null;
    _pendingClassFonts.clear();
  }

  void applyPendingPreset(String base, Map<String, String> classes) {
    pendingBaseFont = base.isNotEmpty ? base : null;
    _pendingClassFonts
      ..clear()
      ..addAll({
        for (final e in classes.entries)
          if (e.value.isNotEmpty && e.value != base) e.key: e.value,
      });
  }

  List<CompositeFontPreset>? _customPresets;
  List<CompositeFontPreset>? _builtInPresetsCache;
  List<FontFile>? _builtInSource;

  /// User-saved composite font presets, newest first.
  List<CompositeFontPreset> get customPresets => _customPresets ??= [
    for (final p in compositePresetsKept())
      CompositeFontPreset(
        id: p.id,
        name: p.name,
        base: p.base,
        classes: p.classes,
      ),
  ];

  /// Reloads custom presets from disk (used by tests after redirecting storage).
  void reloadCustomPresets() {
    _customPresets = null;
  }

  /// Built-in composite presets resolved once per loaded font list.
  List<CompositeFontPreset> builtInPresets(
    List<FontFile> fonts,
    WorkspaceController ws,
  ) {
    if (identical(_builtInSource, fonts) && _builtInPresetsCache != null) {
      return _builtInPresetsCache!;
    }
    _builtInSource = fonts;
    return _builtInPresetsCache = resolveBuiltInCompositePresets(
      fonts,
      tagsOf: (f) => tagsOf(f, ws),
    );
  }

  /// Saves (or updates by name) a user composite font preset and persists to disk.
  CompositeFontPreset saveCustomPreset({
    required String name,
    required String base,
    required Map<String, String> classes,
  }) {
    final trimmed = name.trim();
    final cleanedClasses = <String, String>{
      for (final e in classes.entries)
        if (e.value.isNotEmpty && e.value != base) e.key: e.value,
    };
    final list = [...customPresets];
    final existing = list.indexWhere(
      (p) => p.name.toLowerCase() == trimmed.toLowerCase(),
    );
    final preset = CompositeFontPreset(
      id: existing >= 0
          ? list[existing].id
          : 'user:${DateTime.now().microsecondsSinceEpoch}',
      name: trimmed,
      base: base,
      classes: Map.unmodifiable(cleanedClasses),
    );
    if (existing >= 0) {
      list.removeAt(existing);
    }
    list.insert(0, preset);
    _customPresets = list;
    _persistCustomPresets(list);
    return preset;
  }

  /// Deletes a user-saved composite font preset by [id] and persists to disk.
  void deleteCustomPreset(String id) {
    final list = [...customPresets]..removeWhere((p) => p.id == id);
    _customPresets = list;
    _persistCustomPresets(list);
  }

  void _persistCustomPresets(List<CompositeFontPreset> list) {
    compositePresetsKeep([
      for (final p in list)
        (id: p.id, name: p.name, base: p.base, classes: p.classes),
    ]);
  }

  /// The tags of a font: the user's own if it has them, else the ones read from the font file by the engine.
  Set<String> tagsOf(FontFile f, WorkspaceController ws) => tags.of(
    'Fonts',
    f.family,
    f.path == null
        ? const <String>{}
        : _fileTagsCache.putIfAbsent(f.path!, () => fontFileTags(ws, f.path!)),
  );

  /// The shelf's map: where each font lies when the shelf is shown as a map.
  final map = ShelfMap('Fonts');
  bool _disposed = false;
  bool get isDisposed => _disposed;

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    map.dispose();
    for (final img in dotImages.values) {
      img.dispose();
    }
    dotImages.clear();
  }

  /// The font files of this machine and of the project folder that the engine can set text in.
  /// They are read once, in the background. A font is named after its file; a collection (.ttc) is one row
  /// and only its first face is used, because ThorVG sets no other (see thorvg_ttc.patch).
  List<FontFile>? _disk;
  Future<void>? _reading;

  /// The fonts the shelf offers, empty until the files are read. The first call starts reading them.
  List<FontFile> fontsOf(WorkspaceController ws) {
    read(ws);
    return _disk ?? const [];
  }

  /// How many fonts the shelf offers, once the files are read.
  int? get offered => _disk?.length;

  /// How many font files the shelf does not offer: they have no letters of any language the engine can set
  /// (symbols, maths, emoji), or ThorVG cannot read them.
  int unoffered = 0;

  /// Sample text for fonts that cannot show Latin letters, keyed by file. Filled by [read].
  var samples = const <String, String>{};

  /// Seeds font entries and tags directly for engine-free widget and golden tests.
  @visibleForTesting
  void seedForTest(
    List<FontFile> fonts, {
    Map<String, Set<String>> tags = const {},
    int unofferedCount = 0,
  }) {
    _disk = List<FontFile>.of(fonts);
    _reading = Future<void>.value();
    unoffered = unofferedCount;
    samples = {
      for (final f in fonts)
        if (f.path != null && f.sample != null) f.path!: f.sample!,
    };
    _fileTagsCache
      ..clear()
      ..addAll(tags);
    if (!_disposed) reads.value++;
  }

  /// Reads the font files once, on the root zone so a test can wait for it. The files are read by [readFontFiles].
  Future<void> read(WorkspaceController ws) =>
      _reading ??= Zone.root.run<Future<void>>(() async {
        final r = await readFontFiles(ws, fontSampleLine);
        _fileTagsCache.addAll(r.tags);
        _disk = [
          for (final f in r.fonts)
            FontFile(
              f.family,
              path: f.path,
              script: f.script,
              sample: f.sample,
            ),
        ];
        unoffered = r.unoffered;
        samples = r.samples;
        if (!_disposed) reads.value++;
      });

  List<String>? _recent;

  /// The families of the fonts used lately, newest first.
  List<String> get recent => _recent ??= recentFontsKept();

  /// Puts [family] at the head of the fonts used lately and stores the list.
  void used(String family) {
    final r = recent
      ..remove(family)
      ..insert(0, family);
    if (r.length > 8) r.removeRange(8, r.length);
    recentFontsKeep(r);
  }

  /// Each font's sample word as the engine drew it for the map, by file: one byte of ink per pixel, [fontDotSize] large.
  final dotsDrawn = <String, Uint8List?>{};
  Future<void>? _drawing;

  /// Has the engine draw the dots of [files], once.
  Future<void> drawDots(WorkspaceController ws, List<String> files) =>
      _drawing ??= Zone.root.run<Future<void>>(() async {
        // Runs once, like read.
        final byWord = <String, List<String>>{};
        for (final f in files) {
          (byWord[wordOf(f, 0)] ??= []).add(f);
        }
        for (final MapEntry(key: w, value: some) in byWord.entries) {
          final drawn = await typePicturesOf(
            ws,
            some,
            w,
            fontDotSize.$1,
            fontDotSize.$2,
          );
          for (final (i, f) in some.indexed) {
            dotsDrawn[f] = drawn[i];
          }
        }
        if (!_disposed) reads.value++;
      });

  /// The sample text for a font: line 0 is for its dot on the map, and lines 1 and 2 are the two lines FontMap uses for FontCLIP.
  /// A font that cannot show Latin letters uses its own sample text. Line 0 is its first word, and lines 1 and 2 are the
  /// two halves of its words. For a script with no spaces between words the halves are of its letters.
  String wordOf(String path, int line) {
    final own = samples[path];
    if (own == null) return const ['Motion', 'Hamburge', 'fonstiv'][line];
    final words = own.split(' '), letters = own.runes.toList();
    final some = words.length > 1
            ? words
            : [for (final r in letters) String.fromCharCode(r)],
        half = (some.length / 2).ceil(),
        by = words.length > 1 ? ' ' : '';
    return switch (line) {
      0 => words.length > 1 ? words.first : some.take(6).join(),
      1 => some.take(half).join(by),
      _ => some.skip(half).join(by),
    };
  }

  /// The dots as images Flutter can draw, by file, and the files whose image is being made.
  final dotImages = <String, ui.Image>{}, dotsMaking = <String>{};

  static const _scriptKeys = <String>[
    'japanese',
    'korean',
    'chinese',
    'arabic',
    'hebrew',
    'greek',
    'russian',
    'cyrillic',
    'thai',
  ];

  static const _styleGroups = <String, List<String>>{
    'mincho': [
      'mincho',
      'serif',
      'songti',
      'kaisei',
      'shippori',
      'garamond',
      'baskerville',
      'georgia',
      'times',
    ],
    'gothic': [
      'gothic',
      'sans',
      'kaku',
      'hiragino',
      'helvetica',
      'avenir',
      'inter',
      'futura',
      'arial',
    ],
    'rounded': ['maru', 'round', 'rounded', 'comic', 'chalk'],
    'mono': ['mono', 'code', 'courier', 'menlo', 'consolas', 'fixed'],
    'script': [
      'script',
      'brush',
      'hand',
      'cursive',
      'callig',
      'zapfino',
      'snell',
    ],
    'bold': [
      'bold',
      'heavy',
      'black',
      'extrabold',
      'semibold',
      'demibold',
      'w6',
      'w7',
      'w8',
      'w9',
    ],
    'light': ['light', 'thin', 'ultralight', 'hairline', 'w1', 'w2', 'w3'],
    'italic': ['italic', 'oblique', 'slant'],
  };

  Set<String> _traitsOf(FontFile f, WorkspaceController ws) {
    final t = <String>{...tagsOf(f, ws)};
    final fam = f.family.toLowerCase();
    final script = f.script?.toLowerCase() ?? '';
    if (script.isNotEmpty) {
      if (script.contains('han')) {
        t.add('script:chinese');
      } else {
        t.add('script:$script');
      }
    }
    for (final s in _scriptKeys) {
      if (t.contains(s)) t.add('script:$s');
    }
    for (final MapEntry(:key, value: words) in _styleGroups.entries) {
      if (words.any((w) => t.contains(w) || fam.contains(w))) {
        t.add('style:$key');
      }
    }
    return t;
  }

  /// Structured script + typographic style vector for stronger Font Map clustering.
  Float32List styleVectorOf(FontFile f, WorkspaceController ws) {
    final traits = _traitsOf(f, ws);
    final keys = [
      for (final s in _scriptKeys) 'script:$s',
      for (final k in _styleGroups.keys) 'style:$k',
    ];
    final v = Float32List(keys.length);
    for (var i = 0; i < keys.length; i++) {
      if (traits.contains(keys[i])) {
        v[i] = i < _scriptKeys.length ? 2.0 : 1.2;
      }
    }
    return v;
  }

  /// Ranks up to [limit] fonts most similar to [target] by script, style, weight, and map proximity.
  List<FontFile> similarFonts(
    FontFile target,
    List<FontFile> pool,
    WorkspaceController ws, {
    int limit = 8,
  }) {
    final want = _traitsOf(target, ws);
    final wantScripts = want.where((x) => x.startsWith('script:')).toSet();
    final wantStyles = want.where((x) => x.startsWith('style:')).toSet();
    final mapRank = <String, int>{};
    if (target.path case final tp? when map.places.value.containsKey(tp)) {
      final near = map.alike(tp, [for (final f in pool) ?f.path], limit * 3);
      for (var i = 1; i < near.length; i++) {
        mapRank[near[i]] = near.length - i;
      }
    }
    final scored = <(FontFile, double)>[];
    for (final f in pool) {
      if (f.family == target.family) continue;
      final got = _traitsOf(f, ws);
      final gotScripts = got.where((x) => x.startsWith('script:')).toSet();
      final gotStyles = got.where((x) => x.startsWith('style:')).toSet();
      var score = 0.0;
      if (wantScripts.isEmpty && gotScripts.isEmpty) {
        score += 5.0; // Both Latin/general.
      } else {
        score += wantScripts.intersection(gotScripts).length * 7.0;
      }
      score += wantStyles.intersection(gotStyles).length * 4.0;
      score += want.intersection(got).length * 0.8;
      if (f.path != null && mapRank.containsKey(f.path)) {
        score += mapRank[f.path]! * 0.35;
      }
      if (score > 0.5) scored.add((f, score));
    }
    scored.sort((a, b) => b.$2.compareTo(a.$2));
    return [for (final (f, _) in scored.take(limit)) f];
  }
}

const _priorityFontTags = <String>[
  'japanese',
  'sans',
  'serif',
  'mono',
  'script',
  'bold',
  'light',
  'italic',
  'condensed',
  'expanded',
  'rounded',
  'display',
  'korean',
  'chinese',
  'arabic',
  'thai',
  'hebrew',
  'devanagari',
];

const _demotedFontTags = <String>{
  'russian',
  'cyrillic',
  'greek',
  'ukrainian',
  'bulgarian',
  'serbian',
  'macedonian',
  'vietnamese',
  'polish',
  'turkish',
  'czech',
  'romanian',
  'hungarian',
  'croatian',
  'slovak',
  'slovenian',
  'lithuanian',
  'latvian',
  'estonian',
  'icelandic',
  'maltese',
  'welsh',
  'irish',
};

/// Up to [limit] clean display tags for a font row subtitle, excluding secondary pan-European tags.
Iterable<String> displayFontMetaTags(Set<String> tags, {int limit = 2}) {
  if (tags.isEmpty) return const [];
  final kept = <String, int>{
    for (final t in tags)
      if (!_demotedFontTags.contains(t.toLowerCase())) t: 1,
  };
  if (kept.isEmpty) return tags.take(limit);
  return sortFontFilterTags(kept).map((e) => e.key).take(limit);
}

/// Orders font filter tags so practical script and typographic style tags lead
/// and pan-European secondary language tags never crowd the front of FilterChips.
List<MapEntry<String, int>> sortFontFilterTags(Map<String, int> vocab) {
  int tierOf(String tag) {
    final lower = tag.toLowerCase();
    if (_priorityFontTags.contains(lower)) return 0;
    if (_demotedFontTags.contains(lower)) return 2;
    return 1;
  }

  final entries = vocab.entries.toList();
  entries.sort((a, b) {
    final ta = tierOf(a.key), tb = tierOf(b.key);
    if (ta != tb) return ta.compareTo(tb);
    if (ta == 0) {
      return _priorityFontTags
          .indexOf(a.key.toLowerCase())
          .compareTo(_priorityFontTags.indexOf(b.key.toLowerCase()));
    }
    final byCount = b.value.compareTo(a.value);
    if (byCount != 0) return byCount;
    return a.key.compareTo(b.key);
  });
  return entries;
}
