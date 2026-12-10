// What a shelf body is given by the dock for one build: ShelfMemory (what each shelf remembers) and ShelfContext (the memory,
// the search text, the project and a way to change local state), and the file that stores which items are starred.
import 'package:flutter/widgets.dart';

import 'package:motolii/workspace/dock/common/tile_hover.dart';
import 'package:motolii/workspace/state/extensions/tiles/effect_decks_store.dart'
    show starsKeep, starsRead;
import 'package:motolii/workspace/state/media/shelf_items.dart'
    show nearShelfItems;
import 'package:motolii/workspace/state/workspace_controller.dart';

/// What the dock remembers per shelf while the user switches between shelves (selection, chip, folds).
/// It lives in the dock's state, never in [WorkspaceController].
class ShelfMemory {
  ShelfMemory({int? fxOrderSeed}) : fxOrderSeed = _resolveSeed(fxOrderSeed);

  static int _sessionSeedCounter = 0;

  static int _defaultSessionSeed() {
    final mixed =
        DateTime.now().microsecondsSinceEpoch ^
        ((++_sessionSeedCounter) * 2654435761);
    final positive = mixed & 2147483647;
    return positive == 0 ? 1 : positive;
  }

  static int _resolveSeed(int? seed) {
    if (seed == null) return _defaultSessionSeed();
    return seed == 0 ? 1 : seed;
  }

  final sel = <String, String>{
    'Media': 'coda_intro',
    'Effects': 'Glow',
    'Fonts': 'Avenir Next',
    'Colors': 'pop-2',
    'Create': 'Shape',
  };
  final chip = <String, String>{};
  final folded = <String>{'Time'};
  final open = <String>{'Project'};

  /// The ids the user has starred, stored in ~/.motolii/effect_stars.json like the Ease tool panel's stars.
  final starred = starsRead();

  /// Monotonic counter bumped whenever [starred] mutates so shelves can memoize cheaply.
  int starredVersion = 0;

  /// Why the last request to the engine for an entry failed, by the entry's id.
  final trouble = <String, String>{};

  /// Whether the shelf's footer is open (see [ShelfContext.foot]).
  bool footOpen = false;
  bool mediaList = false;

  /// The shelves shown as a map with similar items close together (dock_map.dart), instead of as rows of tiles.
  final mapped = <String>{};

  /// Colors: show the colors as a uniform tile grid instead of the default bento.
  bool colorGrid = false;

  /// Media: list the folders below the open one together with it, and where the tree sits.
  /// [treeSide] is 0 for automatic by the available room, 1 for left, 2 for above.
  bool mediaDeep = false;

  /// Create: the sections the user has folded. None at first, so the moving tiles of every recipe can be looked over.
  final createFolded = <String>{};
  int treeSide = 0;

  /// Media: the open folder (a [FileNode] id) and the height of the tree band when the shelf is narrow.
  String folder = 'Footage';
  double treeHeight = 132;

  /// Effects: which row of the list is chosen (All, Recent, ★, In video, /pack, @deck) and the list's height
  /// when the shelf is narrow.
  String fxPlace = 'All';
  double fxListHeight = 176;

  /// Effects: whether the list is open. When closed in a narrow shelf, it shows only the chosen row.
  bool fxListOpen = false;

  /// Effects: the tile cell size the user chose with the slider. 76 is the default (shelfLooks).
  double fxTileSize = 76;

  /// Effects: varied discovery order seed (session-varying non-zero default; pass explicit seed in tests).
  int fxOrderSeed;

  /// Effects: when true, sort alphabetically A–Z instead of varied discovery order.
  bool fxAlpha = false;
}

/// What a shelf body needs from the dock for one build: the memory, the search text, the project, and a way to change local state.
class ShelfContext {
  ShelfContext(
    this.shelf,
    this.mem,
    this.query,
    this.ws,
    this.set,
    this.clearSearch,
  );
  final String shelf;
  final ShelfMemory mem;
  final String query;
  final WorkspaceController ws;
  final void Function(VoidCallback) set;
  final VoidCallback clearSearch;

  String? get sel => mem.sel[shelf];
  void pick(String id) => set(() => mem.sel[shelf] = id);

  /// Returns [picked] if the footer should show it, otherwise null.
  /// Opening the footer shortens the tiles, so a tile low on the shelf could move away before the second click of a
  /// double-click. A closed footer therefore opens only once a second click can no longer come, following Microsoft's
  /// "How to distinguish between single and double clicks". The selection itself does not wait,
  /// and neither does a footer that is already open.
  P? foot<P>(P? picked) {
    mem.footOpen =
        picked != null && (mem.footOpen || !DockHover.secondMayCome.value);
    return mem.footOpen ? picked : null;
  }

  String get chip => mem.chip[shelf] ?? 'All';
  void pickChip(String c) => set(() => mem.chip[shelf] = c);
  bool hit(String name) =>
      query.isEmpty || name.toLowerCase().contains(query.toLowerCase());

  /// The ids of the closest [items], best first (RapidFuzz for typos/partial words and Japanese WordNet + shelves/words
  /// for Japanese rough queries). Empty while nothing is typed. [least] is the score below which an item is left out.
  List<String> near(
    Iterable<(String, String, String)> items, {
    double least = 0,
    int limit = 24,
  }) => query.trim().isEmpty
      ? const []
      : nearShelfItems(ws, query, items, least: least, limit: limit);
  Set<String> get _stars => mem.starred;
  bool starred(String id) => _stars.contains(id);
  void star(String id) => set(() {
    _stars.contains(id) ? _stars.remove(id) : _stars.add(id);
    mem.starredVersion++;
    starsKeep(_stars);
  });
  void unstar(Iterable<String> ids) => set(() {
    _stars.removeAll(ids);
    mem.starredVersion++;
    starsKeep(_stars);
  });
  void toggle(Set<String> s, String id) =>
      set(() => s.contains(id) ? s.remove(id) : s.add(id));
}
