// Built-in and user-saved Composite Font presets resolved strictly from installed fonts.
import 'package:motolii/workspace/dock/fonts/font_file.dart';

const compositePresetSlotIds = <String>[
  'kanji',
  'hiragana',
  'katakana',
  'latin',
  'digit',
];

/// A one-click Composite Font recipe combining a Base font with per-script overrides.
class CompositeFontPreset {
  const CompositeFontPreset({
    required this.id,
    required this.name,
    this.jaName,
    required this.base,
    required this.classes,
    this.builtIn = false,
  });

  final String id;
  final String name;
  final String? jaName;
  final String base;
  final Map<String, String> classes;
  final bool builtIn;

  String label({required bool ja}) => ja ? (jaName ?? name) : name;
}

/// True when the active text layer's Base + per-class fonts effectively match [preset].
bool presetMatchesComposite(
  CompositeFontPreset preset, {
  required String basePath,
  required Map<String, String> classMap,
  String Function(String path)? normalize,
}) {
  String norm(String p) => normalize != null ? normalize(p) : p;
  final wantBase = norm(preset.base);
  final curBase = norm(basePath);
  if (wantBase.isEmpty || curBase != wantBase) return false;
  for (final slot in compositePresetSlotIds) {
    final wantRaw = preset.classes[slot];
    final want = wantRaw != null && wantRaw.isNotEmpty
        ? norm(wantRaw)
        : wantBase;
    final curRaw = classMap[slot];
    final cur = curRaw != null && curRaw.isNotEmpty ? norm(curRaw) : curBase;
    if (cur != want) return false;
  }
  return true;
}

/// Resolves ready-to-use built-in Composite Font presets strictly from installed [fonts].
/// Never invents missing fonts and deduplicates recipes that resolve to identical font pairs.
List<CompositeFontPreset> resolveBuiltInCompositePresets(
  List<FontFile> fonts, {
  Set<String> Function(FontFile)? tagsOf,
}) {
  final available = [
    for (final f in fonts)
      if (f.path != null && f.path!.isNotEmpty) f,
  ];
  if (available.length < 2) return const [];

  Set<String> tags(FontFile f) => tagsOf?.call(f) ?? const <String>{};
  String low(FontFile f) => f.family.toLowerCase();

  bool isJapanese(FontFile f) =>
      f.script == 'Japanese' || tags(f).contains('japanese');
  bool isLatin(FontFile f) => f.script == null;
  bool isMinchoName(String s) =>
      s.contains('mincho') ||
      s.contains('serif') ||
      s.contains('kaisei') ||
      s.contains('shippori');
  bool isBoldName(String s) =>
      s.contains('bold') ||
      s.contains('heavy') ||
      s.contains('black') ||
      s.contains('w6') ||
      s.contains('w7') ||
      s.contains('w8');

  FontFile? pickByOrder(
    List<String> preferred,
    bool Function(FontFile f) fallback, {
    String? avoidPath,
  }) {
    for (final key in preferred) {
      final needle = key.toLowerCase();
      for (final f in available) {
        if (f.path == avoidPath) continue;
        if (low(f).contains(needle)) return f;
      }
    }
    for (final f in available) {
      if (f.path == avoidPath) continue;
      if (fallback(f)) return f;
    }
    return null;
  }

  final jpSans = pickByOrder(
    const [
      'hiragino sans',
      'hiragino kaku',
      'noto sans jp',
      'yugothic',
      'yu gothic',
      'meiryo',
      'source han sans',
      'biz udgothic',
    ],
    (f) => isJapanese(f) && (tags(f).contains('sans') || !isMinchoName(low(f))),
  );

  final jpMincho = pickByOrder(
    const [
      'hiragino mincho',
      'yumincho',
      'yu mincho',
      'shippori mincho',
      'noto serif jp',
      'kaisei',
      'source han serif',
      'biz udmincho',
    ],
    (f) => isJapanese(f) && (tags(f).contains('serif') || isMinchoName(low(f))),
    avoidPath: jpSans?.path,
  );

  final jpBold =
      pickByOrder(
        const [
          'hiragino sans w6',
          'hiragino sans w7',
          'hiragino sans w8',
          'noto sans jp bold',
          'yugothic bold',
          'hiragino mincho w6',
        ],
        (f) =>
            isJapanese(f) && (tags(f).contains('bold') || isBoldName(low(f))),
      ) ??
      jpSans ??
      jpMincho;

  final latinSans = pickByOrder(
    const [
      'helvetica neue',
      'inter',
      'sf pro',
      'avenir next',
      'helvetica',
      'arial',
      'futura',
    ],
    (f) => isLatin(f) && tags(f).contains('sans') && !tags(f).contains('mono'),
  );

  final latinClean =
      pickByOrder(
        const [
          'avenir next',
          'futura',
          'inter',
          'helvetica neue',
          'sf pro',
          'gill sans',
          'optima',
        ],
        (f) =>
            isLatin(f) && tags(f).contains('sans') && !tags(f).contains('mono'),
      ) ??
      latinSans;

  final latinSerif = pickByOrder(const [
    'georgia',
    'baskerville',
    'didot',
    'times new roman',
    'times',
    'palatino',
    'garamond',
    'hoefler',
  ], (f) => isLatin(f) && tags(f).contains('serif'));

  final mono = pickByOrder(const [
    'menlo',
    'sf mono',
    'jetbrains mono',
    'fira code',
    'ibm plex mono',
    'monaco',
    'courier new',
    'courier',
  ], (f) => tags(f).contains('mono'));

  final presets = <CompositeFontPreset>[];
  final seenKeys = <String>{};

  void addIfDistinct({
    required String id,
    required String name,
    required String jaName,
    required String base,
    required Map<String, String> classes,
  }) {
    final cleaned = <String, String>{
      for (final e in classes.entries)
        if (e.value.isNotEmpty && e.value != base) e.key: e.value,
    };
    if (cleaned.isEmpty) return;
    final signature = [
      base,
      for (final s in compositePresetSlotIds) '$s=${cleaned[s] ?? base}',
    ].join('|');
    if (!seenKeys.add(signature)) return;
    presets.add(
      CompositeFontPreset(
        id: id,
        name: name,
        jaName: jaName,
        base: base,
        classes: Map.unmodifiable(cleaned),
        builtIn: true,
      ),
    );
  }

  // 1. Gothic × Sans (ゴシック×欧文)
  if (jpSans != null && latinSans != null) {
    addIfDistinct(
      id: 'builtin:gothic-sans',
      name: 'Gothic × Sans',
      jaName: 'ゴシック×欧文',
      base: jpSans.path!,
      classes: {'latin': latinSans.path!, 'digit': latinSans.path!},
    );
  }

  // 2. Mincho × Serif (明朝×セリフ)
  if (jpMincho != null && latinSerif != null) {
    addIfDistinct(
      id: 'builtin:mincho-serif',
      name: 'Mincho × Serif',
      jaName: '明朝×セリフ',
      base: jpMincho.path!,
      classes: {'latin': latinSerif.path!, 'digit': latinSerif.path!},
    );
  }

  // 3. Mincho × Clean (明朝×モダン英数)
  if (jpMincho != null && latinClean != null) {
    addIfDistinct(
      id: 'builtin:mincho-clean',
      name: 'Mincho × Clean',
      jaName: '明朝×モダン英数',
      base: jpMincho.path!,
      classes: {'latin': latinClean.path!, 'digit': latinClean.path!},
    );
  }

  // 4. Display × Mono (見出し×等幅数字)
  if (jpBold != null && mono != null) {
    addIfDistinct(
      id: 'builtin:display-mono',
      name: 'Display × Mono',
      jaName: '見出し×等幅数字',
      base: jpBold.path!,
      classes: {
        if (latinSans != null && latinSans.path != jpBold.path)
          'latin': latinSans.path!,
        'digit': mono.path!,
      },
    );
  }

  // 5. Editorial Kana (漢字ゴシック×かな明朝)
  if (jpSans != null && jpMincho != null) {
    addIfDistinct(
      id: 'builtin:editorial-kana',
      name: 'Editorial Kana',
      jaName: '漢字ゴシック×かな明朝',
      base: jpSans.path!,
      classes: {
        'hiragana': jpMincho.path!,
        if (latinClean != null && latinClean.path != jpSans.path) ...{
          'latin': latinClean.path!,
          'digit': latinClean.path!,
        },
      },
    );
  }

  // Non-CJK fallback presets when no Japanese fonts are installed.
  if (presets.isEmpty) {
    if (latinSans != null && mono != null) {
      addIfDistinct(
        id: 'builtin:sans-mono',
        name: 'Sans × Mono',
        jaName: 'サンセリフ×等幅数字',
        base: latinSans.path!,
        classes: {'digit': mono.path!},
      );
    }
    if (latinSerif != null && latinSans != null) {
      addIfDistinct(
        id: 'builtin:serif-sans',
        name: 'Serif × Sans',
        jaName: 'セリフ×サンセリフ',
        base: latinSerif.path!,
        classes: {'digit': latinSans.path!},
      );
    }
  }

  return presets;
}
