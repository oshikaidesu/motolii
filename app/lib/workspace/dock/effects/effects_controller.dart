// What the Effects shelf keeps while the window is open.
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show VoidCallback;

import 'package:motolii/workspace/dock/common/shelf_tags.dart';
import 'package:motolii/workspace/dock/map/image_features.dart';
import 'package:motolii/workspace/dock/map/shelf_map.dart';
import 'package:motolii/workspace/state/extensions/tiles/effect_tiles.dart';
import 'package:motolii/workspace/state/media/shelf_reads.dart' show ShelfItem;

/// What the Effects shelf keeps while the window is open: its map, what the tiles' pictures look like to the map, and
/// which effect a dragged tile carries.
class EffectsController {
  /// [tags] is the window's tags, which a search of the shelf matches.
  EffectsController(this.tags);

  /// The tags of the effects, and the effect each search was last answered with.
  final ShelfTags tags;

  /// The shelf's map: where each effect lies when the shelf is shown as a map.
  final map = ShelfMap('Effects');

  void dispose() {
    _carried.clear();
    _prevCarried.clear();
    _sortedSource = null;
    _sortedScreens = const [];
    map.dispose();
  }

  /// What the tiles' pictures look like, as the numbers the map compares.
  final features = ImageFeatures();

  // Two-generation map keeps an active drag valid across a single entries rebuild without Expando.
  Map<VoidCallback, String> _carried = {};
  Map<VoidCallback, String> _prevCarried = {};

  void beginEntries() {
    _prevCarried = _carried;
    _carried = {};
  }

  void registerCarried(VoidCallback action, String id) => _carried[action] = id;

  String? carriedId(VoidCallback action) =>
      _carried[action] ?? _prevCarried[action];

  // Two-field cache of effect files sorted by displayed name for the current screens list.
  List<ShelfItem>? _sortedSource;
  List<(String, ShelfItem)> _sortedScreens = const [];

  List<(String, ShelfItem)> sortedScreens(
    List<ShelfItem> screens,
    String Function(ShelfItem) displayName,
  ) {
    if (identical(_sortedSource, screens)) return _sortedScreens;
    _sortedSource = screens;
    return _sortedScreens = [for (final i in screens) (displayName(i), i)]
      ..sort((a, b) => a.$1.toLowerCase().compareTo(b.$1.toLowerCase()));
  }

  /// The Effects map's coordinates for the effects whose tile frames are read from [homes].
  /// Visual look (CLIP / tiny colours) drives a seamless open-world layout; [kinds] applies a gentle
  /// regional bias (0.22) so categories blend smoothly into neighboring biomes instead of breaking into isolated islands.
  Future<List<Float32List?>> numbersOf(
    Future<Float32List?> Function(List<String> at)? seen,
    List<String> kinds,
    List<String> homes,
  ) async {
    final look = [
      for (final f in homes)
        await (seen ?? features.tiny)([
          for (final k in const [0, 7, 15]) EffectTiles.frame(f, k),
        ]),
    ];
    final all = kinds.toSet().toList();
    return joinFeatures(
      [
        look,
        [for (final k in kinds) Float32List(all.length)..[all.indexOf(k)] = 1],
      ],
      const [1, 0.22],
      even: const {0},
    );
  }
}
