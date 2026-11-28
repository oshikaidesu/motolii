// Tags shared by all shelves (Colors: hot, cold, pastel; Fonts: serif, gothic; Media: its kinds).
// - A search matches an item by its name, its tags or, for a color, its code. Each word of the search is matched on its own.
// - The word being typed is completed from the tags the shelf has seen.
// - The user's own tags are read once from ~/.motolii/tags.json, as {"Colors|coda": ["title", "warm"]}.
//   The key is the shelf name, a bar, then the item's id. They are the way to tag an item that is not the user's to
//   edit (a file that came with the app or from outside); a file's own `// --tag:` line is read by the engine.
import 'dart:convert';

import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:motolii/storage/shelf_tags_file.dart'
    show
        addOwnTagsListener,
        canonicalShelfTagId,
        keepLatched,
        keepOwnTags,
        latchFileAt,
        latchedJson,
        ownTagsAt,
        ownTagsVersion,
        readOwnTagsMap;

/// The tags of the shelves' items, the words a search is completed from, and the item each search was last answered
/// with. One for the window, shared by its shelves.
class ShelfTags extends ChangeNotifier {
  /// The window's tags. All panes that read or write user tags share this instance,
  /// so a tag added in the Code tab, Inspector, or ACP is seen by every shelf at once.
  static final shared = ShelfTags();

  ShelfTags() {
    addOwnTagsListener(_onFileChanged);
  }

  final _own = <String, Set<String>>{};
  int _readVersion = -1;

  void _onFileChanged() {
    _readVersion = -1;
    notifyListeners();
  }

  /// Sets where the user's own tags are kept. A test points it at a file of its own before it opens a window.
  static void ownAt(String path) => ownTagsAt(path);

  /// The tags each shelf has used so far. A search is completed from these words.
  final seen = <String, Set<String>>{};

  String _key(String shelf, String id) =>
      '$shelf|${canonicalShelfTagId(shelf, id)}';

  void _load() {
    if (_readVersion == ownTagsVersion) return;
    _readVersion = ownTagsVersion;
    _own
      ..clear()
      ..addAll(readOwnTagsMap());
  }

  /// The user's own tags of an item.
  Set<String> ownOf(String shelf, String id) {
    _load();
    return {...?_own[_key(shelf, id)]};
  }

  /// Sets the user's own tags of an item and keeps them in the tag file. A leading # is dropped, so `#basic` is `basic`.
  void setOwn(String shelf, String id, Iterable<String> tags) {
    _load();
    final key = _key(shelf, id);
    final set = {
      for (final t in tags)
        t.trim().toLowerCase().replaceFirst(RegExp(r'^#'), ''),
    }..remove('');
    if (set.isEmpty) {
      _own.remove(key);
    } else {
      _own[key] = set;
    }
    keepOwnTags(
      jsonEncode({
        for (final e in _own.entries) e.key: e.value.toList()..sort(),
      }),
    );
    _readVersion = ownTagsVersion;
  }

  /// The tags of an item: the built-in ones and the user's own.
  Set<String> of(String shelf, String id, Set<String> builtIn) {
    _load();
    final all = {...builtIn, ...?_own[_key(shelf, id)]};
    (seen[shelf] ??= {}).addAll(all);
    return all;
  }

  /// An item chosen after a search becomes the first result the next time the same words are typed.
  /// This follows Alfred's Keyword Latching (alfredapp.com/help/kb/understanding-result-ordering).
  /// It is stored in ~/.motolii/latched.json as {"Effects|adjustment layer": the item's id}. A test can point it elsewhere.
  Map<String, String>? _latches;

  /// Sets where the latched items are stored. A test points it at a file of its own before it opens a window.
  static void latchedAt(String path) => latchFileAt(path);
  Map<String, String> get _latched {
    if (_latches case final l?) return l;
    try {
      return _latches = {
        for (final e in (latchedJson() as Map).entries)
          '${e.key}': '${e.value}',
      };
    } catch (_) {
      // No file yet, or not a map.
      return _latches = {};
    }
  }

  /// The item latched to these words on a shelf, or null if there is none.
  String? latched(String shelf, String query) => query.trim().isEmpty
      ? null
      : _latched['$shelf|${query.trim().toLowerCase()}'];

  /// Latches [id] to [query] on [shelf].
  void latch(String shelf, String query, String id) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty || _latched['$shelf|$q'] == id) return;
    _latched['$shelf|$q'] = id;
    keepLatched(jsonEncode(_latched));
  }

  /// Whether an item matches a search: every word of [query] is in its name or in one of its tags.
  static bool hit(String query, String name, Set<String> tags) {
    if (query.trim().isEmpty) return true;
    final lower = name.toLowerCase();
    for (final w in query.toLowerCase().split(RegExp(r'\s+'))) {
      if (w.isEmpty) continue;
      if (lower.contains(w) || tags.any((t) => t.contains(w))) continue;
      return false;
    }
    return true;
  }

  /// The tags that complete the last word of [query], sorted. A tag equal to the word is not included.
  List<String> completing(String shelf, String query) {
    final words = query.split(RegExp(r'\s+'));
    final last = words.isEmpty ? '' : words.last.toLowerCase();
    if (last.isEmpty) return const [];
    final found = [
      for (final t in seen[shelf] ?? const <String>{})
        if (t.startsWith(last) && t != last) t,
    ]..sort();
    return found;
  }

  /// [query] with its last word replaced by [tag].
  static String complete(String query, String tag) {
    final i = query.lastIndexOf(RegExp(r'\s'));
    return '${i < 0 ? '' : query.substring(0, i + 1)}$tag ';
  }
}
