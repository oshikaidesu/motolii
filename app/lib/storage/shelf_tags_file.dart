// The Shelves' own tags and latched items on disk (~/.motolii/tags.json and latched.json). Panels import this
// instead of dart:io.
import 'dart:convert';
import 'dart:io';

import 'package:motolii/storage/host_platform.dart' show homeFolder;
import 'package:motolii/storage/json_file.dart' show fileJson, fileKeep;

File _tags = File('$homeFolder/.motolii/tags.json');
File _latched = File('$homeFolder/.motolii/latched.json');
int _ownTagsVersion = 0;

/// Monotonic counter bumped whenever the user's tag file path or contents change,
/// so in-memory caches (e.g. `ShelfTags.shared`) stay in sync with ACP edits.
int get ownTagsVersion => _ownTagsVersion;

/// Sets where the user's own tags are kept. A test points it at a file of its own before it opens a window.
void ownTagsAt(String path) {
  _tags = File(path);
  _ownTagsVersion++;
}

/// The user's own tags as JSON, or null when there is no file or it is not JSON.
Object? ownTagsJson() => fileJson(_tags);

/// Writes [text] as the user's own tags.
void keepOwnTags(String text) {
  fileKeep(_tags, text);
  _ownTagsVersion++;
}

/// Parses `~/.motolii/tags.json` into a normalized `{"Shelf|id": {"tag"}}` map.
Map<String, Set<String>> readOwnTagsMap() {
  final out = <String, Set<String>>{};
  try {
    final raw = ownTagsJson();
    if (raw is Map) {
      for (final e in raw.entries) {
        if (e.value is List) {
          out['${e.key}'] = {
            for (final t in e.value as List) '$t'.trim().toLowerCase(),
          }..remove('');
        }
      }
    }
  } catch (_) {}
  return out;
}

/// Reads user tags for one shelf item (e.g. `shelf: 'Effects'` or `'Fonts'`).
Set<String> ownTagsOf(String shelf, String id) => {
  ...?readOwnTagsMap()['$shelf|$id'],
};

/// Adds and/or removes user tags on `shelf|id` and writes `~/.motolii/tags.json`.
/// Returns the sorted resulting tag list for that item.
List<String> updateOwnTags(
  String shelf,
  String id, {
  Iterable<String> add = const [],
  Iterable<String> remove = const [],
}) {
  final all = readOwnTagsMap();
  final key = '$shelf|$id';
  final cur = {...?all[key]};
  String norm(String s) =>
      s.trim().toLowerCase().replaceFirst(RegExp(r'^#'), '');
  for (final t in add) {
    final c = norm(t);
    if (c.isNotEmpty) cur.add(c);
  }
  for (final t in remove) {
    final c = norm(t);
    if (c.isNotEmpty) cur.remove(c);
  }
  if (cur.isEmpty) {
    all.remove(key);
  } else {
    all[key] = cur;
  }
  keepOwnTags(
    jsonEncode({for (final e in all.entries) e.key: e.value.toList()..sort()}),
  );
  return cur.toList()..sort();
}

/// Sets where the latched items are stored. A test points it at a file of its own before it opens a window.
void latchFileAt(String path) => _latched = File(path);

/// The latched items as JSON, or null when there is no file or it is not JSON.
Object? latchedJson() => fileJson(_latched);

/// Writes [text] as the latched items.
void keepLatched(String text) => fileKeep(_latched, text);
