// What the Effects shelf draws besides its tiles: a deck's cover and the map of every effect.
import 'package:flutter/widgets.dart';

import 'package:motolii/storage/media/picture_files.dart' show likenessModel;
import 'package:motolii/widgets/primitives/tile_loading.dart';
import 'package:motolii/workspace/dock/effects/effect_catalog.dart';
import 'package:motolii/workspace/dock/effects/effects_controller.dart';
import 'package:motolii/workspace/dock/map/shelf_map_view.dart';
import 'package:motolii/workspace/state/extensions/tiles/effect_tiles.dart';
import 'package:motolii/workspace/shelf/shelf_looks.dart';
import 'package:motolii/workspace/shelf/tile_moving.dart';
import 'package:motolii/workspace/state/effects.dart';
import 'package:motolii/workspace/state/media/pictures_service.dart'
    show layOutMap;
import 'package:motolii/workspace/state/workspace_controller.dart';

/// A deck's cover, as Spotify makes a playlist's cover: the images of its first four effects in a 2x2 grid,
/// or the first one alone while it holds fewer than four. [pic] is an effect's image, '' when it has none.
Widget? deckCover(Iterable<String> ids, String Function(String) pic) {
  final f = [
    for (final id in ids)
      if (pic(id) case final p when p.isNotEmpty) p,
  ].take(4).toList();
  Widget one(String p) => TileMoving(p, playing: false);
  return f.isEmpty
      ? null
      : f.length < 4
      ? one(f.first)
      : Column(
          children: [
            for (final r in const [0, 2])
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: one(f[r])),
                    Expanded(child: one(f[r + 1])),
                  ],
                ),
              ),
          ],
        );
}

/// The map of the effects: each [listed] tile placed by how alike its pictures are, [every] effect being what is placed.
class EffectMapPane extends StatelessWidget {
  const EffectMapPane(
    this.effects,
    this.ws, {
    required this.every,
    required this.listed,
    required this.picked,
    required this.press,
    required this.pic,
    required this.tile,
    super.key,
  });
  final EffectsController effects;
  final WorkspaceController ws;
  final List<EffectEntry> every, listed;
  final String? picked;
  final void Function(String) press;
  final String Function(String) pic;
  final Widget Function(EffectEntry) tile;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    // Laid out by the tiles there are, and again once all are drawn; tiles drawn in between join then.
    listenable: EffectTiles.progress,
    builder: (context, _) {
      final map = effects.map, drawing = EffectTiles.progress.value != null;
      final clip = likenessModel('clip_b32'); // Placed by how CLIP sees each tile's frames once the model is made, else by tiny colours.
      final drawn = [
        for (final e in every)
          if (pic(e.id).isNotEmpty) e,
      ];
      if (!drawing || map.places.value.isEmpty) {
        map.need(
          (points) => layOutMap(ws, points),
          [for (final e in drawn) (e.id, pic(e.id))],
          (from) => effects.numbersOf(
            clip == null
                ? null
                : (List<String> at) => effects.features.seen(ws, clip, at),
            [for (final e in drawn) e.label],
            from,
          ),
          also: '${clip ?? ''} openworld',
        );
      }
      final byId = {for (final e in every) e.id: e};
      return ShelfMapView(
        map,
        [for (final e in listed) (e.id, tile(e))],
        aspect: shelfLooks['Effects']!.aspect,
        picked: picked,
        press: press,
        onApply: (id) => byId[id]?.apply(),
        onHover: (id) => ws.tryOn(id),
        actionLabel: (id) => (byId[id]?.on ?? false) ? 'Remove' : 'Add',
        peek: (id) {
          final p = pic(id);
          if (p.isNotEmpty) return TileMoving(p, playing: true, boost: true);
          return EffectTiles.isLoading(ws, id)
              ? const TileLoading()
              : const SizedBox.shrink();
        },
        // Animate hovered and picked tiles at boosted fps at any zoom; neighbors animate when zoomed in.
        tileBuilder:
            (
              id,
              _, {
              required picked,
              required hovered,
              required animate,
              required boost,
            }) {
              final p = pic(id);
              if (p.isEmpty) {
                if (EffectTiles.isLoading(ws, id)) return const TileLoading();
                final entry = byId[id];
                return entry != null ? tile(entry) : const SizedBox.shrink();
              }
              return TileMoving(p, playing: animate, boost: boost);
            },
        names: {for (final e in every) e.id: e.name},
        groups: {for (final e in every) e.id: e.label},
      );
    },
  );
}
