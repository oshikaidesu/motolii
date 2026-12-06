// A shelf's map: items laid out so that similar ones lie near each other, like XLN Audio XO's Space.
// Positions come from the engine's t-SNE (motolii_map), then items are pushed apart until none covers another
// A shelf's items laid out as a 2D similarity map and optionally drawn together. The shelf's chips and
// search words narrow which items are shown, as XO's filters do. Flutter's InteractiveViewer pans and zooms. Below the
// map, a similarity list shows the items nearest the picked one (XO's Similarity List, Splice's Similar Sounds). The user
// steps through it with its arrows or the left and right keys. The map is laid out again when the shelf's contents
// change, and positions are cached in ~/Library/Caches/Motolii.
import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import 'package:motolii/storage/shelf/map_cache.dart';
import 'package:motolii/workspace/dock/map/map_palette.dart';

typedef MapLayout = Future<List<(double, double)>?> Function(
  List<Float32List> points,
);

/// Where one shelf's items lie on its map, by id, on a canvas shaped like the viewport. [laying] is true
/// while the layout is being computed. A shelf keeps its map while the window is open.
class ShelfMap {
  /// The map of the shelf called [name]; its positions are cached under that name.
  ShelfMap(this.name) {
    squeeze.addListener(
      () => !_disposed && _laid.isNotEmpty ? _spread() : null,
    );
  }
  final String name;
  final places = ValueNotifier<Map<String, Offset>>(const {});
  final laying = ValueNotifier<bool>(false);

  /// How tightly the open world pulls together, from 0 to 1 (Obsidian's graph "Center force").
  final squeeze = ValueNotifier<double>(0.25);
  bool _disposed = false;
  String? _for;

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    squeeze.dispose();
    places.dispose();
    laying.dispose();
  }

  /// Positions from t-SNE, before overlap removal. Similarity is judged from these.
  Map<String, Offset> _laid = const {};

  /// Canonical viewport aspect locked once laid out so pane resizes or footer changes
  /// never re-scatter items under the user's cursor.
  double _aspect = 16 / 10;
  bool _aspectLocked = false;
  int _lastFastHash = -1;
  int _lastItemCount = -1;
  String _lastAlso = '';

  /// Sets the initial viewport's width to height ratio before the first layout.
  /// Once items are placed, minor pane resizes keep their spatial coordinates stable.
  void roomIs(double aspect) {
    if (_aspectLocked || !aspect.isFinite || aspect <= 0) return;
    final clamped = aspect.clamp(0.75, 2.2);
    if ((clamped - _aspect).abs() < 0.05) return;
    _aspect = clamped;
    if (_laid.isNotEmpty) {
      _aspectLocked = true;
      _spread();
    }
  }

  /// Applies gentle center cohesion (`squeeze`) to [_laid] in O(N) (<0.2 ms);
  /// ShelfMapView runs its own fast O(N) 360-degree AABB overlap solver, avoiding
  /// a slow redundant 200-tick O(N^2) force simulation on every map open.
  void _spread() {
    if (_disposed) return;
    if (_laid.isEmpty) {
      places.value = const {};
      return;
    }
    var sumX = 0.0, sumY = 0.0;
    for (final p in _laid.values) {
      sumX += p.dx;
      sumY += p.dy;
    }
    final cx = sumX / _laid.length;
    final cy = sumY / _laid.length;
    final pull = (squeeze.value.clamp(0.0, 1.0) * 0.45);
    places.value = {
      for (final MapEntry(:key, value: p) in _laid.entries)
        key: Offset(
          (p.dx + (cx - p.dx) * pull) * _aspect,
          p.dy + (cy - p.dy) * pull,
        ),
    };
  }

  /// Lays out [items], each an id and the source it is read from.
  /// [read] turns the sources into feature vectors, or null for an item to leave off the map. [also] is any other input
  /// the layout depends on; all items are laid out again when it changes.
  /// Items laid out before stay where they were. A new or changed item goes to the median of its 25 nearest placed items,
  /// as openTSNE adds points to an existing map (prepare_partial, initialization "median", k 25; BSD-3). Everything goes
  /// through t-SNE only when nothing was laid out before.
  void need(
    MapLayout lay,
    List<(String, String)> items,
    Future<List<Float32List?>> Function(List<String> from) read, {
    String also = '',
  }) {
    // Fast O(N) hash short-circuits repeated builds without re-encoding 1,300 JSON strings per frame.
    var h = Object.hash(also, items.length);
    for (final (id, from) in items) {
      h = Object.hash(h, id, from);
    }
    if (h == _lastFastHash &&
        items.length == _lastItemCount &&
        also == _lastAlso &&
        _for != null) {
      return;
    }
    final key = jsonEncode([
      also,
      for (final (id, from) in items) '$id\t$from',
    ]);
    _lastFastHash = h;
    _lastItemCount = items.length;
    _lastAlso = also;
    if (key == _for) return;
    _for = key;
    Zone.root.run(() async {
      void show(Map<String, Offset> laid) {
        if (_disposed || key != _for) return;
        _laid = laid;
        if (laid.isNotEmpty) _aspectLocked = true;
        _spread();
      }

      var known = <String, Offset>{};
      var preview = <String, Offset>{};
      try {
        final kept =
                jsonDecode(await readMapCache(name)) as Map<String, dynamic>,
            was = (jsonDecode(kept['for'] as String) as List).cast<String>();
        final same = was.skip(1).toSet(),
            from = {for (final (id, f) in items) id: f};
        final rawPlaces = kept['places'] as Map<String, dynamic>;
        if (was.first.trim() == also.trim()) {
          known = {
            for (final MapEntry(key: id, value: at) in rawPlaces.entries)
              if (same.contains('$id\t${from[id]}'))
                id: Offset(
                  ((at as List)[0] as num).toDouble(),
                  (at[1] as num).toDouble(),
                ),
          };
        } else {
          // Even if `also` changed (e.g. model update), show the old cached layout immediately while refreshing in background.
          preview = {
            for (final MapEntry(key: id, value: at) in rawPlaces.entries)
              if (from.containsKey(id))
                id: Offset(
                  ((at as List)[0] as num).toDouble(),
                  (at[1] as num).toDouble(),
                ),
          };
        }
      } catch (
        _
      ) {} // Nothing cached, or the cache is for other items: lay out now.
      if (_disposed) return;
      if (known.length == items.length) {
        show(known);
        return;
      }
      if (known.isNotEmpty) {
        show(known);
      } else if (preview.isNotEmpty) {
        show(preview);
      }
      if (_disposed) return;
      laying.value = known.isEmpty && preview.isEmpty;
      final numbers = await read([for (final (_, from) in items) from]);
      if (_disposed || key != _for) return;
      var at = <String, Offset>{};
      if (known.isEmpty) {
        final ids = [
          for (final (i, (id, _)) in items.indexed)
            if (numbers[i] != null) id,
        ];
        final laid = await lay([for (final v in numbers) ?v]);
        if (laid != null) {
          at = {
            for (final (i, id) in ids.indexed)
              id: Offset(laid[i].$1, laid[i].$2),
          };
        }
      } else {
        final seen = {
          for (final (i, (id, _)) in items.indexed) id: ?numbers[i],
        };
        at = {
          for (final (id, _) in items) id: ?known[id],
          ...await _joinedAway(known, seen),
        };
      }
      if (_disposed || key != _for) return;
      show(at);
      if (_disposed) return;
      laying.value = false;
      try {
        await writeMapCache(
          name,
          jsonEncode({
            'for': key,
            'places': {
              for (final MapEntry(key: id, value: p) in at.entries)
                id: [p.dx, p.dy],
            },
          }),
        );
      } catch (_) {} // Not cached: laid out again next time.
    });
  }

  /// Places each item of [seen] that is not in [known] at the per-axis median of its 25 nearest known items
  /// (openTSNE's initialization.median).
  static Map<String, Offset> _joined(
    Map<String, Offset> known,
    Map<String, Float32List> seen,
  ) {
    final base = [
          for (final id in known.keys)
            if (seen.containsKey(id)) id,
        ],
        out = <String, Offset>{};
    double mid(List<double> v) => (v..sort())[v.length ~/ 2];
    for (final MapEntry(key: id, value: v) in seen.entries) {
      if (known.containsKey(id) || base.isEmpty) continue;
      final far = <(String, double)>[];
      for (final o in base) {
        final w = seen[o]!;
        var d = 0.0;
        for (var i = 0; i < v.length && i < w.length; i++) {
          d += (v[i] - w[i]) * (v[i] - w[i]);
        }
        far.add((o, d));
      }
      far.sort((a, b) => a.$2.compareTo(b.$2));
      final near = [for (final (o, _) in far.take(25)) known[o]!];
      out[id] = Offset(
        mid([for (final p in near) p.dx]),
        mid([for (final p in near) p.dy]),
      );
    }
    return out;
  }

  /// Returns [id] followed by the [k] - 1 items of [among] nearest to it, nearest first (XO's Similarity List).
  /// Distances use the t-SNE positions before overlap removal
  List<String> alike(String id, Iterable<String> among, int k) {
    final at = _laid.isEmpty ? places.value : _laid, p = at[id];
    if (p == null) return const [];
    final near = [
      for (final o in among)
        if (o != id)
          if (at[o] case final q?) (o, (q - p).distanceSquared),
    ]..sort((a, b) => a.$2.compareTo(b.$2));
    return [id, for (final (o, _) in near.take(k - 1)) o];
  }

  Map<String, Offset>? _paletteFor;
  Map<String, Color> _palette = const {};

  /// A colour for each item of [at], by where it lies on the map ([mapPalette]). Worked out once for each layout.
  Map<String, Color> paletteOf(Map<String, Offset> at) {
    if (identical(_paletteFor, at)) return _palette;
    _paletteFor = at;
    return _palette = mapPalette(at);
  }
}

/// Runs [ShelfMap._joined] on its own isolate so adding new items never blocks the UI thread.
Future<Map<String, Offset>> _joinedAway(
  Map<String, Offset> known,
  Map<String, Float32List> seen,
) => Isolate.run(() => ShelfMap._joined(known, seen));
