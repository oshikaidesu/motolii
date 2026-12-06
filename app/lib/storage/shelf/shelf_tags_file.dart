// The Shelves' own tags and latched items on disk (~/.motolii/tags.json and latched.json). Panels import this
// instead of dart:io.
import 'dart:convert';
import 'dart:developer' show log;
import 'dart:io';

import 'package:motolii/storage/host_platform.dart' show userHomeFolder;
import 'package:motolii/storage/json_file.dart'
    show backupCorruptFile, fileJson, fileJsonChecked, fileKeep;

File _tags = File('$userHomeFolder/.motolii/tags.json');
File _latched = File('$userHomeFolder/.motolii/latched.json');
int _ownTagsVersion = 0;
bool _ownTagsCorrupt = false;
final _ownTagsListeners = <void Function()>[];

/// Registers a callback invoked whenever user tags change on disk or path.
void addOwnTagsListener(void Function() listener) {
  if (!_ownTagsListeners.contains(listener)) _ownTagsListeners.add(listener);
}

/// Unregisters a previously added user-tags listener.
void removeOwnTagsListener(void Function() listener) {
  _ownTagsListeners.remove(listener);
}

void _notifyOwnTagsChanged() {
  _ownTagsVersion++;
  for (final l in List<void Function()>.of(_ownTagsListeners)) {
    l();
  }
}

/// Canonicalizes a shelf item id so Effects shelf (file paths), Inspector
/// (display names), and ACP all share the exact same key in `~/.motolii/tags.json`.
String canonicalShelfTagId(String shelf, String id) {
  final trimmed = id.trim();
  if (shelf != 'Effects' || trimmed.isEmpty) return trimmed;
  if (!trimmed.contains('/') && !trimmed.contains('\\')) return trimmed;
  final parts = trimmed
      .split(RegExp(r'[/\\]'))
      .where((p) => p.isNotEmpty)
      .toList();
  if (parts.isEmpty) return trimmed;
  final last = parts.last;
  if (last.toLowerCase() == 'vism.json' && parts.length >= 2) {
    return parts[parts.length - 2];
  }
  return last.replaceFirst(
    RegExp(
      r'\.(fs|wgsl|js|mjs|css|json|anm2|obj2|cam2|scn2|tra2|way)$',
      caseSensitive: false,
    ),
    '',
  );
}

/// Monotonic counter bumped whenever the user's tag file path or contents change,
/// so in-memory caches (e.g. `ShelfTags.shared`) stay in sync with ACP edits.
int get ownTagsVersion => _ownTagsVersion;

/// Sets where the user's own tags are kept. A test points it at a file of its own before it opens a window.
void ownTagsAt(String path) {
  _tags = File(path);
  _ownTagsCorrupt = false;
  _notifyOwnTagsChanged();
}

/// The user's own tags as JSON, or null when there is no file or it is not JSON.
Object? ownTagsJson() => fileJson(_tags);

/// Writes [text] as the user's own tags unless the existing file was found corrupt.
void keepOwnTags(String text) {
  if (_ownTagsCorrupt) {
    backupCorruptFile(_tags);
    log(
      'keepOwnTags: refusing to overwrite corrupt ${_tags.path}',
      name: 'motolii',
    );
    return;
  }
  if (fileKeep(_tags, text)) {
    _notifyOwnTagsChanged();
  }
}

({Map<String, Set<String>> tags, bool corrupt}) _readOwnTagsChecked() {
  final out = <String, Set<String>>{};
  final res = fileJsonChecked(_tags);
  if (res.missing) {
    _ownTagsCorrupt = false;
    return (tags: out, corrupt: false);
  }
  if (res.corrupt || res.value is! Map) {
    if (!res.corrupt) {
      backupCorruptFile(_tags, error: 'Expected JSON object');
    }
    _ownTagsCorrupt = true;
    return (tags: out, corrupt: true);
  }
  _ownTagsCorrupt = false;
  final raw = res.value as Map;
  for (final e in raw.entries) {
    if (e.value is List) {
      final k = '${e.key}';
      final bar = k.indexOf('|');
      final normKey = bar > 0
          ? '${k.substring(0, bar)}|${canonicalShelfTagId(k.substring(0, bar), k.substring(bar + 1))}'
          : k;
      final tags = {for (final t in e.value as List) '$t'.trim().toLowerCase()}
        ..remove('');
      if (tags.isNotEmpty) {
        (out[normKey] ??= <String>{}).addAll(tags);
      }
    }
  }
  return (tags: out, corrupt: false);
}

/// Parses `~/.motolii/tags.json` into a normalized `{"Shelf|id": {"tag"}}` map,
/// merging legacy file-path Effects keys into their canonical display-name key.
Map<String, Set<String>> readOwnTagsMap() => _readOwnTagsChecked().tags;

/// Reads user tags for one shelf item (e.g. `shelf: 'Effects'` or `'Fonts'`).
Set<String> ownTagsOf(String shelf, String id) => {
  ...?readOwnTagsMap()['$shelf|${canonicalShelfTagId(shelf, id)}'],
};

/// Adds and/or removes user tags on `shelf|id` and writes `~/.motolii/tags.json`.
/// Returns the sorted resulting tag list for that item.
List<String> updateOwnTags(
  String shelf,
  String id, {
  Iterable<String> add = const [],
  Iterable<String> remove = const [],
}) {
  final loaded = _readOwnTagsChecked();
  if (loaded.corrupt) {
    backupCorruptFile(_tags);
    log(
      'updateOwnTags: refusing to overwrite corrupt ${_tags.path}',
      name: 'motolii',
    );
    return const [];
  }
  final all = loaded.tags;
  final key = '$shelf|${canonicalShelfTagId(shelf, id)}';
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
