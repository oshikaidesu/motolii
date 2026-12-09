// Shelf metadata: author, licence and source of each effect, read from meta.yaml in shelf folders.
// The engine reads tags from each file's header (isf_tags); this reads what the file header does not carry.
import 'dart:io';

import 'package:yaml/yaml.dart';

import 'package:motolii/storage/io/host_platform.dart' show slashed;
import 'package:motolii/storage/io/text_file.dart' show readText;

/// What a shelf's meta.yaml says about one item: who made it, under what licence, where it came from, and an optional Markdown guide.
class ShelfMeta {
  const ShelfMeta({
    this.author = '',
    this.license = '',
    this.source = '',
    this.origin = '',
    this.guide = '',
    this.localizedGuides = const {},
  });
  final String author, license, source, origin, guide;

  /// Optional per-language guides from `guide_<lang>:` (e.g. `guide_ja:`) in `meta.yaml`.
  final Map<String, String> localizedGuides;

  /// Returns the hand-written / ACP-authored guide for [lang] when present, falling back to [guide].
  String guideFor(String lang) {
    final code = lang.trim().toLowerCase();
    if (code.isNotEmpty) {
      final hit = localizedGuides[code];
      if (hit != null && hit.isNotEmpty) return hit;
    }
    return guide;
  }

  // Metadata line in CardMetaRow only renders attribution fields; guide is shown in the Code tab.
  bool get isEmpty =>
      author.isEmpty && license.isEmpty && source.isEmpty && origin.isEmpty;

  /// The resolved origin: explicit yaml value, or derived from [author].
  /// 'builtin' for motolii's own effects, 'community' for third-party, 'self' for the user's.
  String get resolvedOrigin {
    if (origin.isNotEmpty) return origin;
    if (author.toLowerCase() == 'motolii') return 'builtin';
    return 'community';
  }
}

final _cache = <String, Map<String, ShelfMeta>>{};

/// The metadata of the item [name] in the shelf folder [folder], or null when there is none.
/// The folder's meta.yaml is read once and cached for the life of the app.
ShelfMeta? shelfMetaOf(String folder, String name) {
  final key = slashed(folder);
  final map = _cache.putIfAbsent(key, () => _read(key));
  return map[name];
}

/// The metadata of the item whose file is [path] (an effect's .fs, .js or .wgsl), looked up by filename stem.
ShelfMeta? shelfMetaOfFile(String path) {
  final norm = slashed(path);
  final sep = norm.lastIndexOf('/');
  if (sep < 0) return null;
  final folder = norm.substring(0, sep);
  final file = norm.substring(sep + 1);
  final dot = file.lastIndexOf('.');
  final stem = dot > 0 ? file.substring(0, dot) : file;
  final hit = shelfMetaOf(folder, stem);
  if (hit != null) return hit;
  if (file.endsWith('.tgpu.js')) {
    return shelfMetaOf(folder, file.substring(0, file.length - 8));
  }
  return null;
}

Map<String, ShelfMeta> _read(String folder) {
  try {
    final text = readText('$folder/meta.yaml');
    if (text == null) return const {};
    final doc = loadYaml(text);
    if (doc is! YamlMap) return const {};
    return {
      for (final e in doc.entries)
        if (e.key is String && e.value is YamlMap)
          e.key as String: _metaFromYaml(e.value as YamlMap),
    };
  } catch (_) {
    return const {};
  }
}

ShelfMeta _metaFromYaml(YamlMap map) {
  final localized = <String, String>{};
  for (final entry in map.entries) {
    final k = '${entry.key}'.toLowerCase();
    if ((k.startsWith('guide_') || k.startsWith('guide-')) && k.length > 6) {
      final lang = k.substring(6).trim();
      final text = '${entry.value ?? ''}'.trim();
      if (lang.isNotEmpty && text.isNotEmpty) localized[lang] = text;
    }
  }
  return ShelfMeta(
    author: '${map['author'] ?? ''}',
    license: '${map['license'] ?? ''}',
    source: '${map['source'] ?? ''}',
    origin: '${map['origin'] ?? ''}',
    guide: '${map['guide'] ?? ''}'.trim(),
    localizedGuides: localized,
  );
}

/// The metadata of an item looked up by its display name, searching all meta.yaml files under [shelvesDir].
/// The first call scans the shelves folder once; after that it is a map lookup.
/// Call [loadAllShelfMeta] with the shelves path before the first lookup by name.
ShelfMeta? shelfMetaByName(String name) => _byName[name];

final _byName = <String, ShelfMeta>{};
bool _allLoaded = false;

/// Scans [shelvesDir] for every meta.yaml and caches the entries by name. Called once early (engine_access.dart).
void loadAllShelfMeta(String shelvesDir) {
  if (_allLoaded) return;
  _allLoaded = true;
  try {
    for (final d in Directory(
      shelvesDir,
    ).listSync(recursive: true, followLinks: false)) {
      if (d is! File || !slashed(d.path).endsWith('/meta.yaml')) continue;
      final folder = slashed(d.parent.path);
      final map = _cache.putIfAbsent(folder, () => _read(folder));
      _byName.addAll(map);
    }
  } catch (_) {}
}

/// Drops the cache so the next lookup re-reads from disk. Called when a meta.yaml is known to have changed.
void clearShelfMetaCache() {
  _cache.clear();
  _byName.clear();
  _allLoaded = false;
}
