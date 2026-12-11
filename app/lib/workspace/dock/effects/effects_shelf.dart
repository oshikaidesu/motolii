// The Effects shelf: every effect the engine can apply, as tiles sorted by what each is for.
// - Layer effects go on the selected layer; the footer Remove action removes an applied effect.
// - Whole-screen effects apply to the selected layer as the camera sees it, or to the stage, in order.
// - Presets saved from a layer's values can be applied to another layer.
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/shelf/shelf_tags_file.dart' show ownTagsVersion;
import 'package:motolii/widgets/painting/app_glyphs.dart';
import 'package:motolii/widgets/overlays/context_menu.dart';
import 'package:motolii/widgets/primitives/controls.dart'
    show IconPress, Pressable;
import 'package:motolii/widgets/primitives/disclosure_triangle.dart';
import 'package:motolii/widgets/gestures/ime_guard.dart'
    show isEditableTextFocused;
import 'package:motolii/workspace/dock/common/empty_shelf.dart';
import 'package:motolii/workspace/dock/common/filter_chips.dart';
import 'package:motolii/workspace/dock/common/resizable_band.dart';
import 'package:motolii/workspace/dock/common/shelf_reveal.dart';
import 'package:motolii/workspace/dock/effects/effect_catalog.dart';
import 'package:motolii/workspace/dock/effects/effect_commands.dart';
import 'package:motolii/workspace/dock/effects/effect_entries.dart';
import 'package:motolii/workspace/dock/effects/effect_map_pane.dart';
import 'package:motolii/workspace/dock/effects/effect_places.dart';
import 'package:motolii/workspace/dock/effects/effects_controller.dart';
import 'package:motolii/workspace/dock/common/shelf_add.dart';
import 'package:motolii/workspace/dock/common/shelf_context.dart';
import 'package:motolii/workspace/dock/common/shelf_looks.dart';
import 'package:motolii/workspace/dock/common/shelf_tile.dart';
import 'package:motolii/workspace/dock/common/tile_colors.dart';
import 'package:motolii/workspace/dock/common/tile_hover.dart';
import 'package:motolii/workspace/dock/common/tile_moving.dart';
import 'package:motolii/workspace/state/effects.dart';
import 'package:motolii/workspace/state/document/engine_access.dart';
import 'package:motolii/workspace/state/media/shelf_items.dart'
    show shelfRename;
import 'package:motolii/workspace/state/media/shelf_reads.dart'
    show ShelfItem, itemsOf, presetsOf;
import 'package:motolii/workspace/state/extensions/tiles/effect_decks_store.dart';
import 'package:motolii/workspace/state/extensions/tiles/effect_tiles.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

/// Descriptor for one card in the expandable `Similar` footer strip.
class SimilarEffectItem {
  const SimilarEffectItem({
    required this.id,
    required this.name,
    required this.label,
    required this.picture,
    required this.onPick,
    required this.onApply,
    this.onHover,
    this.placeholder,
  });

  final String id;
  final String name;
  final String label;
  final String picture;
  final VoidCallback onPick;
  final VoidCallback onApply;
  final ValueChanged<bool>? onHover;
  final Widget? placeholder;
}

/// Compact 2–3 row subtraction footer for the selected effect with zero box-in-box nesting
/// and an optional hairline-separated horizontal `Related` strip.
class EffectsFooter extends StatelessWidget {
  const EffectsFooter({
    super.key,
    required this.name,
    this.requirement = '',
    this.requirementActionLabel,
    this.onRequirementAction,
    this.summary = '',
    this.tags = const [],
    this.activeChip = 'All',
    this.isApplied = false,
    this.onApply,
    this.onRemove,
    required this.onMore,
    required this.onPickTag,
    this.similar = const [],
    this.similarExpanded = false,
    this.onToggleSimilar,
    this.onFilterRelated,
  });

  final String name;
  final String requirement;
  final String? requirementActionLabel;
  final VoidCallback? onRequirementAction;
  final String summary;
  final List<String> tags;
  final String activeChip;
  final bool isApplied;
  final VoidCallback? onApply;
  final VoidCallback? onRemove;
  final ValueChanged<Offset> onMore;
  final ValueChanged<String> onPickTag;
  final List<SimilarEffectItem> similar;
  final bool similarExpanded;
  final VoidCallback? onToggleSimilar;
  final VoidCallback? onFilterRelated;

  @override
  Widget build(BuildContext context) {
    final detailLine = requirement.isNotEmpty ? requirement : summary;
    final hasSimilar = similar.isNotEmpty;
    final showRow3 = tags.isNotEmpty || hasSimilar;

    return Container(
      key: const ValueKey('ws-fx-footer'),
      decoration: BoxDecoration(
        color: WindowTokens.card,
        border: Border(top: BorderSide(color: WindowTokens.line)),
      ),
      padding: EdgeInsets.fromLTRB(
        WindowTokens.inset,
        Shape.s(6),
        WindowTokens.inset,
        Shape.s(6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Row 1: Effect name + quiet Remove (only when applied) + More menu.
          Row(
            children: [
              Expanded(
                child: Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyles.name(Grey.g95, 12, FontWeight.w600),
                ),
              ),
              if (isApplied && onRemove != null) ...[
                SizedBox(width: Shape.s(6)),
                Pressable(
                  key: const ValueKey('ws-fx-remove'),
                  onTap: onRemove,
                  builder: (_, h) => Container(
                    height: Shape.z(20),
                    padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: h ? WindowTokens.raised : null,
                      borderRadius: Shape.round(WindowTokens.chipRadius),
                    ),
                    child: Text(
                      'Remove',
                      style: TextStyles.micro(h ? WindowTokens.alert : Grey.g63)
                          .copyWith(fontWeight: FontWeight.w500),
                    ),
                  ),
                ),
              ] else if (!isApplied &&
                  requirement.isEmpty &&
                  onApply != null) ...[
                SizedBox(width: Shape.s(6)),
                Pressable(
                  key: const ValueKey('ws-fx-apply'),
                  onTap: onApply,
                  tactile: true,
                  builder: (_, h) => Container(
                    height: Shape.z(20),
                    padding: EdgeInsets.symmetric(horizontal: Shape.s(9)),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: h ? Grey.g95 : WindowTokens.accent,
                      borderRadius: Shape.round(WindowTokens.pillRadius),
                    ),
                    child: Text(
                      'Apply',
                      style: TextStyles.micro(WindowTokens.onAccent)
                          .copyWith(fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
              ],
              Builder(
                builder: (b) => IconPress(
                  dockMark(AppGlyphs.more),
                  key: const ValueKey('ws-fx-more'),
                  tip: 'More',
                  onTap: () => onMore(
                    (b.findRenderObject() as RenderBox).localToGlobal(
                      Offset.zero,
                    ),
                  ),
                ),
              ),
            ],
          ),
          // Row 2: Requirement (priority, with optional recovery CTA) or sanitized 1-line summary.
          if (detailLine.isNotEmpty) ...[
            SizedBox(height: Shape.s(2)),
            Row(
              children: [
                Expanded(
                  child: Text(
                    detailLine,
                    key: const ValueKey('ws-fx-summary'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style:
                        TextStyles.micro(
                          requirement.isNotEmpty ? Grey.g76 : Grey.g63,
                        ).copyWith(
                          fontWeight: requirement.isNotEmpty
                              ? FontWeight.w500
                              : FontWeight.w400,
                        ),
                  ),
                ),
                if (requirement.isNotEmpty &&
                    requirementActionLabel != null &&
                    onRequirementAction != null) ...[
                  SizedBox(width: Shape.s(6)),
                  Pressable(
                    key: const ValueKey('ws-fx-req-action'),
                    onTap: onRequirementAction,
                    builder: (_, h) => Container(
                      height: Shape.z(20),
                      padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: h ? WindowTokens.raised : WindowTokens.well,
                        borderRadius: Shape.round(WindowTokens.chipRadius),
                      ),
                      child: Text(
                        requirementActionLabel!,
                        style: TextStyles.micro(h ? Grey.g95 : Grey.g76)
                            .copyWith(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ],
          // Row 3: Up to 4 curated visual tags on one line + monochrome Similar disclosure.
          if (showRow3) ...[
            SizedBox(height: Shape.s(5)),
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: tags.isEmpty
                      ? const SizedBox.shrink()
                      : SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (var i = 0; i < tags.length; i++) ...[
                                if (i > 0) SizedBox(width: Shape.s(4)),
                                _FooterTagChip(
                                  tag: tags[i],
                                  active: activeChip == '#${tags[i]}',
                                  onTap: () => onPickTag('#${tags[i]}'),
                                ),
                              ],
                            ],
                          ),
                        ),
                ),
                if (hasSimilar && onToggleSimilar != null) ...[
                  SizedBox(width: Shape.s(8)),
                  Pressable(
                    key: const ValueKey('ws-fx-similar-toggle'),
                    onTap: onToggleSimilar,
                    builder: (_, h) => Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'Similar',
                          style: TextStyles.micro(
                            h || similarExpanded ? Grey.g95 : Grey.g63,
                          ).copyWith(fontWeight: FontWeight.w500),
                        ),
                        SizedBox(width: Shape.s(2)),
                        DisclosureTriangle(
                          open: similarExpanded,
                          hot: h || similarExpanded,
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ],
          // Expandable Related drawer beneath a single 1px hairline.
          if (similarExpanded && hasSimilar) ...[
            Padding(
              padding: EdgeInsets.only(top: Shape.s(6), bottom: Shape.s(5)),
              child: Container(height: 1, color: WindowTokens.line),
            ),
            Row(
              children: [
                Text(
                  'Related (${similar.length})',
                  key: const ValueKey('ws-fx-similar-header'),
                  style: TextStyles.micro(Grey.g63)
                      .copyWith(fontWeight: FontWeight.w500),
                ),
                const Spacer(),
                if (onFilterRelated != null)
                  Pressable(
                    key: const ValueKey('ws-fx-similar-filter'),
                    onTap: onFilterRelated,
                    builder: (_, h) => Text(
                      'Filter ↗',
                      style: TextStyles.micro(h ? Grey.g95 : Grey.g76)
                          .copyWith(fontWeight: FontWeight.w500),
                    ),
                  ),
              ],
            ),
            SizedBox(height: Shape.s(5)),
            SizedBox(
              height: Shape.z(68),
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: similar.length,
                separatorBuilder: (_, _) => SizedBox(width: Shape.s(6)),
                itemBuilder: (_, i) => _SimilarEffectCard(similar[i]),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _FooterTagChip extends StatelessWidget {
  const _FooterTagChip({
    required this.tag,
    required this.active,
    required this.onTap,
  });

  final String tag;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Pressable(
    key: ValueKey('ws-fx-tag-$tag'),
    onTap: onTap,
    builder: (_, h) => AnimatedContainer(
      duration: Motion.dur,
      curve: Motion.ease,
      padding: EdgeInsets.symmetric(horizontal: Shape.s(5)),
      height: Shape.z(16),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: active
            ? WindowTokens.accent
            : (h ? WindowTokens.raised : WindowTokens.well),
        borderRadius: Shape.round(WindowTokens.chipRadius),
      ),
      child: Text(
        '#$tag',
        maxLines: 1,
        style: TextStyles.micro(active ? WindowTokens.onAccent : Grey.g76)
            .copyWith(fontWeight: active ? FontWeight.w700 : FontWeight.w500),
      ),
    ),
  );
}

class _SimilarEffectCard extends StatelessWidget {
  const _SimilarEffectCard(this.item);
  final SimilarEffectItem item;

  @override
  Widget build(BuildContext context) => DockHover(
    picks: true,
    onTap: item.onPick,
    onDoubleTap: item.onApply,
    onHover: item.onHover,
    builder: (_, h) => SizedBox(
      key: ValueKey('ws-fx-similar-${item.id}'),
      width: Shape.z(96),
      height: Shape.z(68),
      child: ClipRRect(
        borderRadius: Shape.round(WindowTokens.chipRadius),
        child: Container(
          decoration: BoxDecoration(
            color: h ? WindowTokens.raised : WindowTokens.well,
          ),
          foregroundDecoration: BoxDecoration(
            borderRadius: Shape.round(WindowTokens.chipRadius),
            border: Border.all(color: h ? Grey.g44 : WindowTokens.line),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: item.picture.isNotEmpty
                    // Animate only the single hovered card to keep footer overhead minimal.
                    ? TileMoving(item.picture, playing: h)
                    : item.placeholder ??
                          Container(
                            color: WindowTokens.body,
                            alignment: Alignment.center,
                            child: Text(
                              item.name.isNotEmpty
                                  ? item.name[0].toUpperCase()
                                  : 'FX',
                              style: TextStyles.micro(Grey.g56),
                            ),
                          ),
              ),
              Container(
                height: Shape.z(16),
                padding: EdgeInsets.symmetric(horizontal: Shape.s(4)),
                alignment: Alignment.centerLeft,
                color: h ? WindowTokens.raised : WindowTokens.card,
                child: Text(
                  item.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyles.micro(h ? Grey.g95 : Grey.g76)
                      .copyWith(fontSize: TextStyles.px(9.5), height: 1.15),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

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
  bool _similarExpanded = false;
  int _revealVersion = 0;

  // Memoized catalog passes so picking a tile or toggling `Similar ▸` never rebuilds 1,405 items.
  WorkspaceController? _entriesWs;
  List<ShelfItem>? _entriesScreens;
  List<ShelfItem>? _entriesThings;
  Object? _entriesKey;
  EffectEntries? _cachedEntries;
  EffectCommands? _cachedCommands;

  Object? _listingKey;
  EffectListing? _cachedListing;
  EffectSimilarityIndex? _similarityIndex;

  String? _similarForId;
  EffectSimilarityIndex? _similarForIndex;
  Map<String, Offset>? _similarForMap;
  List<EffectEntry> _cachedSimilar = const [];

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

  (EffectEntries, EffectCommands) _entriesFor(WorkspaceController ws) {
    final screens = itemsOf(ws, 'screen');
    final things = itemsOf(ws, 'thing');
    final screenFxSig = ws.screenFx.join('\x00');
    final layerFxSig = ws.fxOf(ws.selected).join('\x00');
    final key = (
      ws.reads,
      ws.selected,
      screens.length,
      things.length,
      presetsOf(ws).length,
      screenFxSig,
      layerFxSig,
      c.mem.fxTileSize,
      c.query,
      c.chip,
      _tagging,
      _renaming,
      EffectTiles.progress.value,
    );
    if (_cachedEntries != null &&
        _cachedCommands != null &&
        identical(_entriesWs, ws) &&
        identical(_entriesScreens, screens) &&
        identical(_entriesThings, things) &&
        _entriesKey == key) {
      return (_cachedEntries!, _cachedCommands!);
    }
    final commands = EffectCommands(c, widget.effects);
    final entries = effectEntries(
      c: c,
      effects: widget.effects,
      commands: commands,
      tagging: _tagging,
      renaming: _renaming,
      tagged: _tagged,
      renamed: _renamed,
    );
    _entriesWs = ws;
    _entriesScreens = screens;
    _entriesThings = things;
    _entriesKey = key;
    _cachedCommands = commands;
    _cachedEntries = entries;
    return (entries, commands);
  }

  EffectListing _listingFor(EffectEntries entries) {
    final decks = effectDecks();
    final recent = effectRecent();
    final decksSig = (
      decks.length,
      Object.hashAll([
        for (final d in decks)
          Object.hash(d.name, d.words, d.things.length, d.without.length),
      ]),
    );
    final recentSig = (recent.length, recent.isEmpty ? '' : recent.first);
    final key = (
      identityHashCode(entries),
      c.query,
      c.mem.fxPlace,
      c.chip,
      c.mem.fxAlpha,
      c.mem.fxOrderSeed,
      c.mem.mapped.contains('Effects'),
      c.mem.starredVersion,
      ownTagsVersion,
      c.ws.reads,
      decksSig,
      recentSig,
    );
    if (_cachedListing != null && _listingKey == key) {
      return _cachedListing!;
    }
    final listing = effectListing(
      c: c,
      tags: widget.effects.tags,
      every: entries.every,
      seen: entries.seen,
    );
    _listingKey = key;
    _cachedListing = listing;
    _similarityIndex = EffectSimilarityIndex(
      listing.all,
      tagsOf: (id) => listing.tagsById[id] ?? const <String>{},
    );
    _similarForId = null;
    return listing;
  }

  List<EffectEntry> _similarFor(EffectEntry sel) {
    final index = _similarityIndex;
    if (index == null) return const [];
    final places = widget.effects.map.places.value;
    if (_similarForId == sel.id &&
        identical(_similarForIndex, index) &&
        identical(_similarForMap, places)) {
      return _cachedSimilar;
    }
    _similarForId = sel.id;
    _similarForIndex = index;
    _similarForMap = places;
    return _cachedSimilar = index.similarTo(sel, mapPlaces: places, limit: 12);
  }

  String? _relatedFilterTarget(
    EffectEntry sel,
    EffectListing listing,
    List<EffectEntry> similar,
  ) {
    final curated = pickCuratedFooterTags(listing.tagsById[sel.id] ?? const {});
    for (final t in curated) {
      final chip = '#$t';
      if (listing.tagChips.any((entry) => entry.key == chip)) return chip;
    }
    if (sel.label.isNotEmpty && listing.kinds.containsKey(sel.label)) {
      return sel.label;
    }
    final counts = <String, int>{};
    for (final s in similar) {
      for (final t in listing.tagsById[s.id] ?? const <String>{}) {
        counts[t] = (counts[t] ?? 0) + 1;
      }
    }
    if (counts.isNotEmpty) {
      final sorted = counts.entries.toList()
        ..sort((a, b) {
          final p = effectTagPriority(a.key)
              .compareTo(effectTagPriority(b.key));
          if (p != 0) return p;
          return b.value.compareTo(a.value);
        });
      final chip = '#${sorted.first.key}';
      if (listing.tagChips.any((entry) => entry.key == chip)) return chip;
    }
    return null;
  }

  Widget _buildFooter(
    EffectEntry sel,
    EffectListing listing,
    Map<String, ShelfItem> seen,
    EffectCommands commands,
    String Function(String) pic,
    void Function(EffectEntry, Offset) menuOn,
  ) {
    final item = seen[sel.id];
    final req = effectRequirementOf(id: sel.id, said: sel.said, item: item);
    final summary = req.isEmpty
        ? cleanEffectSummary(item?.about ?? '', name: sel.name)
        : '';
    final curatedTags = pickCuratedFooterTags(
      listing.tagsById[sel.id] ?? const <String>{},
      max: 4,
    );
    final similarEntries = _similarFor(sel);
    final filterTarget = similarEntries.isEmpty
        ? null
        : _relatedFilterTarget(sel, listing, similarEntries);
    final remove =
        commands.off(sel) ??
        (sel.on && item?.from == 'thing' ? sel.apply : null);
    final ws = c.ws;

    final lowerReq = req.toLowerCase();
    final reqAction = lowerReq.contains('audio')
        ? ('Open Media', () => ws.front('Media'))
        : (lowerReq.contains('layer') || lowerReq.contains('pick')
              ? ('Create Layer', () => ws.front('Create'))
              : null);

    return EffectsFooter(
      name: sel.name,
      requirement: req,
      requirementActionLabel: reqAction?.$1,
      onRequirementAction: reqAction?.$2,
      summary: summary,
      tags: curatedTags,
      activeChip: listing.chip,
      isApplied: sel.on,
      onApply: req.isEmpty ? sel.apply : null,
      onRemove: remove,
      onMore: (at) => menuOn(sel, at),
      onPickTag: (label) => c.pickChip(listing.chip == label ? 'All' : label),
      similar: [
        for (final e in similarEntries)
          SimilarEffectItem(
            id: e.id,
            name: e.name,
            label: e.label,
            picture: pic(e.id),
            onPick: () => c.pick(e.id),
            onApply: e.apply,
            onHover: seen[e.id]?.from == 'screen'
                ? (h) => ws.tryOn(h ? e.id : null)
                : null,
          ),
      ],
      similarExpanded: _similarExpanded && similarEntries.isNotEmpty,
      onToggleSimilar: similarEntries.isEmpty
          ? null
          : () => setState(() {
              _similarExpanded = !_similarExpanded;
              if (_similarExpanded) _revealVersion++;
            }),
      onFilterRelated: filterTarget == null
          ? null
          : () => c.set(() {
              c.mem.fxPlace = 'All';
              c.mem.chip[c.shelf] = filterTarget;
            }),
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
    final look = shelfLooks['Effects']!.withCell(c.mem.fxTileSize);
    final (entries, commands) = _entriesFor(ws);
    final every = entries.every, seen = entries.seen;
    String pic(String id) => seen[id]?.picture ?? '';
    final listing = _listingFor(entries);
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

    // Reflect selection immediately with 0ms latency (never wait on double-tap timeout).
    final sel = byId[c.sel] ?? lost.where((e) => e.id == c.sel).firstOrNull;
    final footerOpen = sel != null && !c.mem.mapped.contains('Effects');

    Widget tile(EffectEntry e, bool small) {
      final w = e.tile(small, (at) => menuOn(e, at));
      if (small) return w;
      return ShelfScrollReveal(
        selected: c.sel == e.id,
        footerOpen: footerOpen,
        revealVersion: _revealVersion,
        identity: e.id,
        child: w,
      );
    }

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
      carriedId: widget.effects.carriedId,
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
        ),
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
            _buildFooter(sel, listing, seen, commands, pic, menuOn),
        ],
      ),
    );
  }
}
