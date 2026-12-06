// The Effects shelf: every effect the engine can apply, as tiles sorted by what each is for.
// - Layer effects go on the selected layer; the footer button adds or removes one.
// - Whole-screen effects apply to the selected layer as the camera sees it, or to the stage, in order.
// - Presets saved from a layer's values can be applied to another layer.
import 'package:motolii/workspace/dock/effects/effect_entries.dart';
import 'package:motolii/workspace/dock/effects/effect_commands.dart';
import 'package:motolii/workspace/dock/effects/effect_catalog.dart';
import 'package:motolii/workspace/dock/effects/effect_map_pane.dart';
import 'package:motolii/workspace/shelf/shelf_looks.dart';
import 'package:motolii/workspace/shelf/tile_moving.dart';
import 'package:motolii/workspace/state/custom_panel/custom_panel_service.dart'
    show hasCustomCardUi;
import 'package:motolii/workspace/state/engine_access.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/app_glyphs.dart';
import 'package:motolii/widgets/context_menu.dart';
import 'package:motolii/widgets/controls.dart' show IconPress, Pressable;
import 'package:motolii/widgets/ime_guard.dart' show isEditableTextFocused;
import 'package:motolii/workspace/dock/common/empty_shelf.dart';
import 'package:motolii/workspace/dock/common/filter_chips.dart';
import 'package:motolii/workspace/dock/common/resizable_band.dart';
import 'package:motolii/workspace/dock/effects/effect_places.dart';
import 'package:motolii/workspace/dock/effects/effects_controller.dart';
import 'package:motolii/workspace/state/tiles/effect_decks_store.dart';
import 'package:motolii/workspace/state/tiles/tile_review.dart';
import 'package:motolii/workspace/shelf/shelf_add.dart';
import 'package:motolii/workspace/state/media/shelf_items.dart'
    show shelfRename;
import 'package:motolii/workspace/state/media/shelf_reads.dart' show ShelfItem;
import 'package:motolii/workspace/shelf/shelf_context.dart';
import 'package:motolii/workspace/shelf/shelf_tile.dart';
import 'package:motolii/workspace/shelf/tile_colors.dart';

/// The Effects shelf: the list of places to look in, the tiles or the map of what is there, and the footer for the
/// picked effect.
class EffectsShelf extends StatefulWidget {
  const EffectsShelf(this.c, this.effects, {super.key});
  final ShelfContext c;

  /// What the shelf keeps between builds: its map, and which effect a dragged tile carries.
  final EffectsController effects;

  @override
  State<EffectsShelf> createState() => _EffectsShelfState();
}

class _EffectsShelfState extends State<EffectsShelf> {
  final _menu = GlobalKey<ContextMenuState>(),
      _places = GlobalKey<EffectPlacesState>();
  final _tileKeys = FocusNode(debugLabel: 'ws-fx-tiles'); // Once a tile is pressed, B goes to the tiles instead of the stage's brush.
  ShelfContext get c => widget.c;
  String? _renaming; // The file the user added whose name is being edited in its tile (shelf_add.dart).
  String? _tagging; // The effect whose own tags are being edited in its tile, as words with spaces between.
  String? _footerTagsId;
  bool _footerTagsExpanded = false;
  bool _similarExpanded = false;

  void _tagged(String id, String? to) {
    setState(() => _tagging = null);
    if (to != null) {
      widget.effects.tags.setOwn('Effects', id, to.split(RegExp(r'\s+')));
    }
  }

  // Renames by the displayed name written beside the tile, never by the file name.
  void _renamed(String file, String was, String? to) {
    setState(() => _renaming = null);
    if (to == null || to.trim() == was) return;
    final why = shelfRename(
      c.ws,
      file,
      to,
      shelfTaken(c.ws, expression: false).difference({was}),
    );
    if (why.isNotEmpty) c.ws.notice = 'Not renamed: $why';
  }

  Widget? _footerTags(
    String id,
    Map<String, ShelfItem> seen,
    String activeChip,
    ShelfContext c,
  ) {
    if (_footerTagsId != id) {
      _footerTagsId = id;
      _footerTagsExpanded = false;
    }
    final effectTags = {
      ...widget.effects.tags.of('Effects', id, seen[id]?.tags ?? const {}),
      if (seen[id]?.from == 'screen') ...TileReview.visualTags('', id),
      if (seen[id]?.from == 'screen' && hasCustomCardUi(c.ws, id)) ...const [
        'vism',
        'custom-ui',
      ],
    };
    if (effectTags.isEmpty) return null;
    final all = <String>[
      if (seen[id]?.label case final kind? when kind.isNotEmpty) kind,
      for (final t in effectTags) '#$t',
    ];
    const maxShown = 8;
    final capped = !_footerTagsExpanded && all.length > maxShown;
    final visible = capped ? all.take(maxShown) : all;
    return Wrap(
      spacing: Shape.s(4),
      runSpacing: Shape.s(3),
      children: [
        for (final label in visible) _tagChip(label, activeChip == label, c),
        if (capped)
          Pressable(
            onTap: () => setState(() => _footerTagsExpanded = true),
            builder: (_, h) => Container(
              padding: EdgeInsets.symmetric(horizontal: Shape.s(5)),
              height: Shape.z(16),
              decoration: BoxDecoration(
                color: h ? WindowTokens.raised : WindowTokens.well,
                borderRadius: Shape.round(WindowTokens.chipRadius),
              ),
              child: Center(
                child: Text(
                  '+${all.length - maxShown}',
                  style: TextStyles.micro(Grey.g63),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _tagChip(String label, bool on, ShelfContext c) {
    final isTag = label.startsWith('#') && label.length > 1;
    final body = isTag ? label.substring(1) : label;
    return Pressable(
      onTap: () => c.pickChip(on ? 'All' : label),
      builder: (context, h) => AnimatedContainer(
        duration: Motion.dur,
        curve: Motion.ease,
        padding: EdgeInsets.symmetric(horizontal: Shape.s(5)),
        height: Shape.z(16),
        decoration: BoxDecoration(
          color: on
              ? WindowTokens.accent
              : (h ? WindowTokens.raised : WindowTokens.well),
          borderRadius: Shape.round(WindowTokens.chipRadius),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isTag)
              Text(
                '#',
                style: TextStyles.micro(
                  on
                      ? WindowTokens.onAccent.withValues(alpha: 0.78)
                      : WindowTokens.seiji,
                ).copyWith(fontWeight: FontWeight.w700),
              ),
            Text(
              body,
              style: TextStyles.micro(on ? WindowTokens.onAccent : Grey.g76)
                  .copyWith(fontWeight: on ? FontWeight.w700 : FontWeight.w500),
            ),
          ],
        ),
      ),
    );
  }

  List<EffectEntry> _similarEffectsOf(
    EffectEntry sel,
    List<EffectEntry> pool,
    Map<String, ShelfItem> seen,
  ) {
    final map = widget.effects.map;
    final byId = {for (final e in pool) e.id: e};
    final out = <EffectEntry>[];
    final added = <String>{sel.id, 'empty:effect'};
    if (map.places.value.containsKey(sel.id)) {
      for (final id in map.alike(sel.id, byId.keys, 10)) {
        if (added.add(id)) {
          if (byId[id] case final e?) out.add(e);
        }
        if (out.length >= 8) return out;
      }
    }
    Set<String> tagsOf(String id) => {
      ...widget.effects.tags.of('Effects', id, seen[id]?.tags ?? const {}),
      if (seen[id]?.from == 'screen') ...TileReview.visualTags('', id),
    };
    final wantTags = tagsOf(sel.id);
    final scored = <(EffectEntry, double)>[];
    for (final e in pool) {
      if (added.contains(e.id)) continue;
      final t = tagsOf(e.id);
      var s = wantTags.intersection(t).length * 3.0;
      if (sel.label.isNotEmpty && e.label == sel.label) s += 2.0;
      if (s > 0) scored.add((e, s));
    }
    scored.sort((a, b) => b.$2.compareTo(a.$2));
    for (final (e, _) in scored) {
      if (out.length >= 8) break;
      out.add(e);
    }
    return out;
  }

  Widget _effectFooter(
    EffectEntry sel,
    List<EffectEntry> pool,
    Map<String, ShelfItem> seen,
    String activeChip,
    ShelfContext c,
    EffectCommands commands,
    String Function(String) pic,
    void Function(EffectEntry, Offset) menuOn,
  ) {
    final tags = _footerTags(sel.id, seen, activeChip, c);
    // Compute similar effects lazily only while expanded so browsing 1,405 effects stays instant.
    final similar = _similarExpanded
        ? _similarEffectsOf(sel, pool, seen)
        : const <EffectEntry>[];
    final about = (seen[sel.id]?.about ?? '').trim();
    final remove = commands.off(sel);
    return Container(
      decoration: BoxDecoration(
        color: WindowTokens.card,
        border: Border(top: BorderSide(color: WindowTokens.line)),
      ),
      padding: EdgeInsets.fromLTRB(
        WindowTokens.inset,
        Shape.s(7),
        WindowTokens.inset,
        Shape.s(7),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        sel.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyles.name(Grey.g95)
                            .copyWith(fontWeight: FontWeight.w600),
                      ),
                    ),
                    if (sel.label.isNotEmpty) ...[
                      SizedBox(width: Shape.s(6)),
                      Text(sel.label, style: TextStyles.micro(Grey.g56)),
                    ],
                  ],
                ),
              ),
              if (sel.on && remove != null)
                Padding(
                  padding: EdgeInsets.only(right: Shape.s(4)),
                  child: Pressable(
                    key: const ValueKey('ws-fx-remove'),
                    onTap: remove,
                    builder: (_, h) => Text(
                      'Remove',
                      style: TextStyles.micro(h ? WindowTokens.alert : Grey.g63)
                          .copyWith(fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
              Builder(
                builder: (b) => IconPress(
                  dockMark(AppGlyphs.more),
                  key: const ValueKey('ws-fx-more'),
                  tip: 'More',
                  onTap: () => menuOn(
                    sel,
                    (b.findRenderObject() as RenderBox).localToGlobal(
                      Offset.zero,
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (about.isNotEmpty) ...[
            SizedBox(height: Shape.s(3)),
            Text(
              about,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyles.micro(Grey.g63),
            ),
          ],
          SizedBox(height: Shape.s(5)),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(child: tags ?? const SizedBox.shrink()),
              SizedBox(width: Shape.s(6)),
              Pressable(
                key: const ValueKey('ws-fx-similar-toggle'),
                onTap: () =>
                    setState(() => _similarExpanded = !_similarExpanded),
                builder: (_, h) => Text(
                  _similarExpanded ? 'Similar ▾' : 'Similar ▸',
                  style: TextStyles.micro(h ? Grey.g95 : WindowTokens.seiji)
                      .copyWith(fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
          if (_similarExpanded && similar.isNotEmpty) ...[
            SizedBox(height: Shape.s(6)),
            SizedBox(
              height: Shape.z(52),
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: similar.length,
                separatorBuilder: (_, _) => SizedBox(width: Shape.s(5)),
                itemBuilder: (_, i) {
                  final e = similar[i];
                  final p = pic(e.id);
                  return GestureDetector(
                    onDoubleTap: e.apply,
                    child: Pressable(
                      key: ValueKey('ws-fx-similar-${e.id}'),
                      tip: '${e.name} · double-click to apply',
                      onTap: () => c.pick(e.id),
                      builder: (_, h) => Container(
                        width: Shape.z(72),
                        decoration: BoxDecoration(
                          color: h ? WindowTokens.raised : WindowTokens.well,
                          borderRadius: Shape.round(WindowTokens.radius),
                          border: Border.all(
                            color: h
                                ? WindowTokens.accentInk
                                : WindowTokens.line,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(
                              child: ClipRRect(
                                borderRadius: BorderRadius.vertical(
                                  top: Radius.circular(
                                    Shape.z(WindowTokens.radius - 1),
                                  ),
                                ),
                                child: p.isNotEmpty
                                    ? TileMoving(p, playing: true)
                                    : Container(
                                        color: WindowTokens.card,
                                        alignment: Alignment.center,
                                        child: Text(
                                          e.label.isNotEmpty ? e.label : 'FX',
                                          style: TextStyles.micro(Grey.g56),
                                        ),
                                      ),
                              ),
                            ),
                            Padding(
                              padding: EdgeInsets.symmetric(
                                horizontal: Shape.s(4),
                                vertical: Shape.s(2),
                              ),
                              child: Text(
                                e.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyles.micro(Grey.g91),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ],
      ),
    );
  }

  @override
  void dispose() {
    _tileKeys.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ws = c.ws;
    if (!projectOpen(ws)) return EmptyShelf(c.query);
    final commands = EffectCommands(c, widget.effects);
    final look = shelfLooks['Effects']!.withCell(c.mem.fxTileSize);
    final entries = effectEntries(
      c: c,
      effects: widget.effects,
      commands: commands,
      tagging: _tagging,
      renaming: _renaming,
      tagged: _tagged,
      renamed: _renamed,
    );
    final every = entries.every, seen = entries.seen;
    String pic(String id) => seen[id]?.picture ?? '';
    final listing = effectListing(
      c: c,
      tags: widget.effects.tags,
      every: every,
      seen: seen,
    );
    final all = listing.all,
        byId = listing.byId,
        recent = listing.recent,
        decks = listing.decks,
        deckIds = listing.deckIds,
        used = listing.used,
        packs = listing.packs,
        deck = listing.deck,
        place = listing.place,
        building = listing.building,
        here = listing.here,
        kinds = listing.kinds,
        tagChips = listing.tagChips,
        chip = listing.chip,
        shown = listing.shown,
        known = listing.known;
    if (deck != null && deck.things.any((t) => !known.contains(t.id))) {
      deckSettle(deck, known);
    }
    final lost = effectLost(c: c, deck: deck, known: known);
    final listed = building ? shown : [...shown, ...lost];
    // What the deck holds in the order added, then what its words find. Effects not on this machine come last.
    final holds = place == '★'
        ? {for (final id in c.mem.starred) id}
        : deck == null
        ? const <String>{}
        : deckIds[deck]!;
    final held = !building
        ? const <EffectEntry>[]
        : [for (final id in holds) ?byId[id], ...lost];
    void menuOn(EffectEntry e, Offset at) {
      final box = _menu.currentContext?.findRenderObject() as RenderBox?;
      _menu.currentState?.show(
        box?.globalToLocal(at) ?? Offset.zero,
        commands.menuItems(
          listing,
          e,
          tags: () => setState(() => _tagging = e.id),
          rename: () => setState(() => _renaming = e.id),
          newDeck: (thing) => _places.currentState?.newDeck(thing: thing),
        ),
      );
    }

    Widget tile(EffectEntry e, bool small) =>
        e.tile(small, (at) => menuOn(e, at));
    // A strip for an effect the deck holds, under the deck's row, like a card in a Hearthstone deck list: its image and name.
    // A click selects it, a double-click applies it, a drop applies it where released, and a right-click opens its menu, as on its tile.
    Widget strip(EffectEntry e) => ShelfTile(
      ShelfItem(e.id, e.name, picture: pic(e.id)),
      look,
      key: ValueKey('ws-fx-held-${e.id}'),
      list: true,
      indent: Shape.z(14),
      ink: e.label == 'Not here' ? Grey.g56 : null,
      picked: c.sel == e.id,
      onTap: () => c.pick(e.id),
      onApply: e.apply,
      onMenu: e.label == 'Not here' ? null : (at) => menuOn(e, at),
    );
    Widget list(bool narrow) => EffectPlaces(
      c,
      key: _places,
      carried: widget.effects.carried,
      narrow: narrow,
      known: known,
      packs: Map.fromEntries(
        packs.entries.toList()
          ..sort((a, b) => a.key.toLowerCase().compareTo(b.key.toLowerCase())),
      ),
      counts: {
        'All': all.length,
        'Recent': recent.length,
        '★': all.where((e) => c.starred(e.id)).length,
        'In video': all.where((e) => used.contains(e.id)).length,
        'Mine': all.where((e) => e.id.startsWith(ownFolder())).length,
      },
      decks: {
        for (final d in decks)
          d: deckIds[d]!.intersection(byId.keys.toSet()).length,
      },
      mapped: c.mem.mapped.contains('Effects'),
      held: [for (final e in held) strip(e)],
      covers: {
        for (final d in decks) '@${d.name}': ?deckCover(deckIds[d]!, pic),
      },
      put: (d, id) {
        if (every.where((e) => e.id == id).firstOrNull case final e?
            when !(deckIds[d]?.contains(id) ?? false)) {
          commands.put(listing, d, e); // A deck made a moment ago is not in the table yet (Save Favorites...).
        }
      },
    );
    final sel = c.foot(
      [...all, ...lost].where((e) => e.id == c.sel).firstOrNull,
    );
    final tiles = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FilterChips(
          [
            ('All', here.length),
            for (final t in tagChips) (t.key, t.value),
            for (final k
                in kinds.entries.toList()
                  ..sort((a, b) => b.value.compareTo(a.value)))
              (k.key, k.value),
          ],
          active: chip,
          onPick: c.pickChip,
        ), // Tags first, as Shadertoy's filters head its results; the kinds follow, since there are over a hundred.
        Expanded(
          child: CallbackShortcuts(
            // B runs the target action on the selected effect, like the menu's single row, as in Lightroom's Library grid.
            bindings: {
              const SingleActivator(LogicalKeyboardKey.keyB): () {
                if (isEditableTextFocused() || sel == null) return;
                commands.target(listing, sel);
              },
            },
            child: Focus(
              focusNode: _tileKeys,
              child: TapRegion(
                behavior: HitTestBehavior.translucent,
                onTapInside: (_) {
                  if (c.mem.mapped.contains('Effects') ||
                      isEditableTextFocused()) {
                    return;
                  }
                  _tileKeys.requestFocus(); // The map handles the keys itself.
                },
                child: listed.isEmpty
                    ? EmptyShelf(
                        c.query,
                        said: c.query.isNotEmpty
                            ? null
                            : deck != null
                            ? (identical(deck, commands.aim(listing))
                                  ? 'Drag an effect onto the deck, or right-click one'
                                  : 'Drag an effect onto the deck')
                            : 'Nothing here yet',
                      )
                    : c.mem.mapped.contains('Effects')
                    ? EffectMapPane(
                        widget.effects,
                        ws,
                        every: every,
                        listed: listed,
                        picked: c.sel,
                        press: c.pick,
                        pic: pic,
                        tile: (e) => tile(e, true),
                      )
                    : ShelfGrid(
                        look,
                        count: listed.length,
                        tile: (i) => tile(listed[i], false),
                      ),
              ),
            ),
          ),
        ),
      ],
    );
    return ContextMenu(
      key: _menu,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: LayoutBuilder(
              // Keep one Flex widget across wide/narrow resizes so the 1,200+ effect grid preserves scroll offset.
              builder: (context, box) {
                final wide = box.maxWidth >= 440;
                return Flex(
                  direction: wide ? Axis.horizontal : Axis.vertical,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (wide) ...[
                      SizedBox(width: Shape.z(160), child: list(false)),
                      ColoredBox(
                        color: WindowTokens.ground,
                        child: SizedBox(width: WindowTokens.gutter),
                      ),
                    ] else if (c.mem.fxListOpen || building)
                      ResizableBand(
                        height: c.mem.fxListHeight,
                        max: box.maxHeight - 160,
                        reset: defaultEffectListHeight,
                        gripKey: const ValueKey('ws-fx-list-grip'),
                        onHeight: (h) => c.set(() => c.mem.fxListHeight = h),
                        child: list(true),
                      )
                    else
                      SizedBox(height: Shape.z(26), child: list(true)),
                    Expanded(child: tiles),
                  ],
                );
              },
            ),
          ),
          if (sel != null && !c.mem.mapped.contains('Effects'))
            _effectFooter(sel, all, seen, chip, c, commands, pic, menuOn),
        ],
      ),
    );
  }
}
