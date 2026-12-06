// A shelf shown as a pane of its own: Media, Effects, Fonts, Colors, Create or Looks.
// It has a header, a search field and a body. Each shelf is one tab of the window's panes.
// Media is the one file browser, for the project and the disk (media/media_shelf.dart).
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/app_glyphs.dart';
import 'package:motolii/widgets/dice_painter.dart';
import 'package:motolii/widgets/media.dart' show MiniSlider;
import 'package:motolii/widgets/controls.dart' show IconPress, Pressable;
import 'package:motolii/widgets/panel_header.dart';
import 'package:motolii/widgets/tip.dart';
import 'package:motolii/workspace/dock/colors/color_palette.dart';
import 'package:motolii/workspace/dock/colors/colors_controller.dart';
import 'package:motolii/workspace/dock/colors/colors_shelf.dart';
import 'package:motolii/workspace/dock/common/shelf_search_field.dart';
import 'package:motolii/workspace/dock/common/shelf_tags.dart';
import 'package:motolii/workspace/dock/create/create_catalog.dart';
import 'package:motolii/workspace/dock/create/create_shelf.dart';
import 'package:motolii/workspace/dock/effects/effects_controller.dart';
import 'package:motolii/workspace/dock/effects/effects_shelf.dart';
import 'package:motolii/workspace/dock/fonts/fonts_controller.dart';
import 'package:motolii/workspace/dock/fonts/fonts_shelf.dart';
import 'package:motolii/workspace/dock/looks/looks_shelf.dart';
import 'package:motolii/workspace/dock/media/media_controller.dart';
import 'package:motolii/workspace/dock/media/media_shelf.dart';
import 'package:motolii/workspace/state/extensions/tiles/effect_tiles.dart';
import 'package:motolii/workspace/shelf/shelf_context.dart';
import 'package:motolii/workspace/shelf/tile_colors.dart';
import 'package:motolii/workspace/state/effects.dart';
import 'package:motolii/workspace/state/layer.dart' show LayerKind;
import 'package:motolii/workspace/state/media/shelf_reads.dart'
    show elementsOf, presetsOf;
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

/// One shelf pane. [name] picks which shelf it is and [hint] is the search field's placeholder.
class ShelfPane extends StatefulWidget {
  const ShelfPane(this.name, this.hint, {super.key});
  final String name, hint;
  @override
  State<ShelfPane> createState() => _ShelfPaneState();
}

class _ShelfPaneState extends State<ShelfPane> {
  // What the shelf remembers of itself (selection, folds, search). It lives in the window's view,
  // so the shelf looks the same when it is opened again.
  ShelfMemory get _mem =>
      WorkspaceScope.read(context).view
              .putIfAbsent('dock.${widget.name}', ShelfMemory.new)
          as ShelfMemory;

  static const _refsKey = 'dock._refs';
  // Acquisition-ordered keys held by this pane so release disposes child controllers before `dock.reads`.
  final _held = <String>{};

  Map<String, _KeptRef> _refsFor(WorkspaceController ws) =>
      ws.view.putIfAbsent(_refsKey, () => <String, _KeptRef>{})
          as Map<String, _KeptRef>;

  /// What a shelf keeps between builds besides its memory: made by [make] the first time it is asked for, then kept
  /// in the window's view under [name] until the last pane using it disposes.
  T _kept<T extends Object>(
    String name,
    T Function() make, {
    void Function(T)? onDispose,
  }) {
    final ws = WorkspaceScope.read(context);
    final key = 'dock.$name';
    final value = ws.view.putIfAbsent(key, make) as T;
    if (onDispose != null && _held.add(key)) {
      final map = _refsFor(ws);
      final ref = map.putIfAbsent(key, () => _KeptRef(() => onDispose(value)));
      ref.count++;
    }
    return value;
  }

  void _releaseKept(WorkspaceController? ws) {
    if (ws == null || _held.isEmpty) {
      _held.clear();
      return;
    }
    final map = ws.view[_refsKey] as Map<String, _KeptRef>?;
    // Dispose child controllers in reverse order first, and `dock.reads` last to avoid UAF on shared notifiers.
    final ordered = [
      for (final key in _held.toList().reversed)
        if (key != 'dock.reads') key,
      if (_held.contains('dock.reads')) 'dock.reads',
    ];
    for (final key in ordered) {
      final ref = map?[key];
      if (ref == null) continue;
      ref.count--;
      if (ref.count <= 0) {
        map!.remove(key);
        ws.view.remove(key);
        ref.dispose();
      }
    }
    if (map != null && map.isEmpty) {
      ws.view.remove(_refsKey);
    }
    _held.clear();
  }

  /// Goes up each time a shelf has read something from the disk off the UI thread, so the shelves look again.
  ValueNotifier<int> get _reads => _kept(
    'reads',
    () => ValueNotifier<int>(0),
    onDispose: (n) => n.dispose(),
  );

  /// The tags of the shelves' items and the words searches are completed from, shared by the window's shelves.
  ShelfTags get _tags => _kept('tags', () => ShelfTags.shared);

  // What each shelf keeps between builds. What a controller is given is fetched before it is made, because making
  // one must not add to the view while the view is looking its key up.
  MediaController get _media {
    final ws = WorkspaceScope.read(context), reads = _reads, tags = _tags;
    return _kept(
      'Media.controller',
      () => MediaController(ws, reads, tags),
      onDispose: (c) => c.dispose(),
    );
  }

  ColorsController get _colors => _kept(
    'Colors.controller',
    ColorsController.new,
    onDispose: (c) => c.dispose(),
  );
  EffectsController get _effects {
    final tags = _tags;
    return _kept(
      'Effects.controller',
      () => EffectsController(tags),
      onDispose: (c) => c.dispose(),
    );
  }

  FontsController get _fonts {
    final reads = _reads, tags = _tags;
    return _kept(
      'Fonts.controller',
      () => FontsController(reads, tags),
      onDispose: (c) => c.dispose(),
    );
  }

  bool _syncingSearch = false;
  late final TextEditingController _search =
      TextEditingController(
        text: WorkspaceScope.read(context)
            .viewOf('dock.${widget.name}.search', ''),
      )..addListener(() {
        if (_syncingSearch) return;
        final ws = _ws ?? WorkspaceScope.read(context);
        final key = 'dock.${widget.name}.search';
        if ((ws.view[key] as String? ?? '') == _search.text) return;
        setState(() => ws.view[key] = _search.text);
      });

  void _syncSearchFrom(WorkspaceController ws) {
    final nextSearch = ws.viewOf('dock.${widget.name}.search', '');
    if (_search.text == nextSearch) return;
    _syncingSearch = true;
    _search.value = TextEditingValue(
      text: nextSearch,
      selection: TextSelection.collapsed(offset: nextSearch.length),
    );
    _syncingSearch = false;
  }

  // The shelf follows the document one frame after the render thread. After a change, the inspector and the canvas
  // build in that frame and the shelf in the next, once for all the changes since. Building them together
  // was half of each frame's work.
  WorkspaceController? _ws;
  bool _due = false;
  Object? _seen;
  // A new revision of the document is checked for the part this shelf shows. For example, a number
  // the user has finished dragging changes no effects, motion or layers, so the shelf is not rebuilt for it.
  int? _rev;
  Object? _shows;
  Object _showing(WorkspaceController ws) => switch (widget.name) {
    'Effects' => (
      ws.screenFx.join(' '),
      ws.motion,
      ws.fxOf(ws.selected).join(' '),
    ),
    'Create' => ws.layers.map((l) => '${l.id} ${l.name}').join(' '),
    _ => ws.reads,
  };
  Object? _pickedKey(WorkspaceController ws) => switch (widget.name) {
    'Effects' => ws.selected,
    'Colors' => (ws.selected, ws.layer?.name, ws.aim),
    'Fonts' => ws.layer?.kind == LayerKind.text ? ws.selected : null,
    'Create' || 'Looks' => ws.selected != null,
    'Media' =>
      (ws.view['dock.Media'] as ShelfMemory?)?.sel != null ? ws.selected : null,
    _ => ws.selected,
  };
  void _later() {
    final ws = _ws!;
    if (ws.reads != _rev) {
      _rev = ws.reads;
      final shows = _showing(ws);
      if (shows != _shows) {
        _shows = shows;
        _seen = null;
      }
    }
    // Only rebuild when this shelf's own displayed slice or selection dependency changes.
    final now = (_shows, _pickedKey(ws));
    if (_due || now == _seen) return;
    _seen = now;
    _due = true;
    SchedulerBinding.instance
      ..addPostFrameCallback((_) {
        _due = false;
        // Rebuilds in the next frame, on its own.
        if (mounted) setState(() {});
      })
      ..ensureVisualUpdate();
  }

  void _tagsChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    ShelfTags.shared.addListener(_tagsChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Subscribe to the rare `view` aspect so WorkspaceScope swaps always trigger didChangeDependencies.
    final ws = WorkspaceScope.of(context, const {WorkspaceAspect.view});
    if (ws != _ws) {
      final hadPrev = _ws != null;
      _releaseKept(_ws);
      for (final a in const [WorkspaceAspect.layers, WorkspaceAspect.picked]) {
        _ws?.on[a]!.removeListener(_later);
        ws.on[a]!.addListener(_later);
      }
      _ws = ws;
      _rev = ws.reads;
      _shows = _showing(ws);
      _seen = (_shows, _pickedKey(ws));
      if (hadPrev) _syncSearchFrom(ws);
    }
  }

  @override
  void didUpdateWidget(ShelfPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.name != oldWidget.name && _ws != null) {
      _syncSearchFrom(_ws!);
    }
  }

  @override
  void dispose() {
    ShelfTags.shared.removeListener(_tagsChanged);
    for (final a in const [WorkspaceAspect.layers, WorkspaceAspect.picked]) {
      _ws?.on[a]!.removeListener(_later);
    }
    _releaseKept(_ws);
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ws = WorkspaceScope.read(context), name = widget.name;
    final c = ShelfContext(
      name,
      _mem,
      _search.text.trim(),
      ws,
      setState,
      _search.clear,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PanelHeader(
          name,
          trailing: [
            if (name == 'Media') ...[
              if (!_mem.mediaList) ...[
                Tip(
                  'Zoom thumbnails',
                  child: SizedBox(
                    width: Shape.z(56),
                    child: MiniSlider(
                      key: const ValueKey('ws-media-tile-size'),
                      values: [_mem.fxTileSize],
                      min: 50,
                      max: 180,
                      width: Shape.z(56),
                      onChanged: (v) {
                        final stepped = (v.first / 10).roundToDouble() * 10;
                        if (stepped != _mem.fxTileSize) {
                          setState(() => _mem.fxTileSize = stepped);
                        }
                      },
                    ),
                  ),
                ),
                SizedBox(width: Shape.s(4)),
              ],
              IconPress(
                dockMark(AppGlyphs.grid),
                tip: 'Grid view',
                on: !_mem.mediaList,
                onTap: () => setState(() => _mem.mediaList = false),
              ),
              IconPress(
                dockMark(AppGlyphs.list),
                tip: 'List view',
                on: _mem.mediaList,
                onTap: () => setState(() => _mem.mediaList = true),
              ),
              IconPress(
                dockMark(AppGlyphs.folder),
                tip: 'Show subfolders',
                on: _mem.mediaDeep,
                onTap: () => setState(() => _mem.mediaDeep = !_mem.mediaDeep),
              ),
              IconPress(
                dockMark(AppGlyphs.files),
                tip: 'Folder tree',
                on: _mem.treeSide != 0,
                onTap: () =>
                    setState(() => _mem.treeSide = (_mem.treeSide + 1) % 3),
              ),
            ] else ...[
              if (name == 'Colors') ...[
                IconPress(
                  dockMark(AppGlyphs.grid),
                  tip: 'Grid view',
                  key: const ValueKey('ws-colors-grid'),
                  on: _mem.colorGrid,
                  onTap: () => setState(() => _mem.colorGrid = true),
                ),
                IconPress(
                  dockMark(AppGlyphs.particles),
                  tip: 'Bento view',
                  key: const ValueKey('ws-colors-bento'),
                  on: !_mem.colorGrid,
                  onTap: () => setState(() => _mem.colorGrid = false),
                ),
              ],
              if (name == 'Effects' || name == 'Fonts') ...[
                // Shows the items as rows or as a map with similar items close together, like XO's Space beside its list (map/shelf_map.dart).
                IconPress(
                  dockMark(AppGlyphs.grid),
                  tip: 'Grid view',
                  key: ValueKey('ws-$name-rows'),
                  on: !_mem.mapped.contains(name),
                  onTap: () => setState(() => _mem.mapped.remove(name)),
                ),
                IconPress(
                  dockMark(AppGlyphs.particles),
                  tip: 'Map view',
                  key: ValueKey('ws-$name-map'),
                  on: _mem.mapped.contains(name),
                  onTap: () => setState(() => _mem.mapped.add(name)),
                ),
              ],
              // Lit while tiles are being drawn. A click draws the selected tile again, or all of them when none is selected.
              if (name == 'Effects') ...[
                IconPress(
                  (col) => CustomPaint(
                    size: Size.square(Shape.z(14)),
                    painter: DicePainter(
                      col,
                      (_mem.fxOrderSeed % 6) + 1,
                      filled: false,
                    ),
                  ),
                  key: const ValueKey('ws-fx-shuffle'),
                  tip: 'Shuffle effect order',
                  on: !_mem.fxAlpha,
                  onTap: () => setState(() {
                    _mem.fxAlpha = false;
                    _mem.fxOrderSeed++;
                  }),
                ),
                IconPress(
                  (col) => Text(
                    'AZ',
                    style: TextStyles.micro(col)
                        .copyWith(fontWeight: FontWeight.w700),
                  ),
                  key: const ValueKey('ws-fx-sort'),
                  tip: _mem.fxAlpha
                      ? 'Sorted A–Z (click for discovery order)'
                      : 'Sort A–Z',
                  on: _mem.fxAlpha,
                  onTap: () => setState(() => _mem.fxAlpha = !_mem.fxAlpha),
                ),
                ListenableBuilder(
                  listenable: EffectTiles.progress,
                  builder: (context, _) => IconPress(
                    dockMark(AppGlyphs.reload),
                    tip: 'Redraw tiles',
                    key: const ValueKey('ws-fx-reload'),
                    on: EffectTiles.progress.value != null,
                    onTap: effectTilesAgain(ws, file: c.sel),
                  ),
                ),
              ],
              if (((name == 'Effects' || name == 'Fonts') &&
                      !_mem.mapped.contains(name)) ||
                  name == 'Create' ||
                  name == 'Looks') ...[
                SizedBox(width: Shape.s(6)),
                Tip(
                  name == 'Fonts' ? 'Zoom specimens' : 'Zoom thumbnails',
                  child: SizedBox(
                    width: Shape.z(56),
                    child: MiniSlider(
                      key: ValueKey(
                        name == 'Effects'
                            ? 'ws-fx-tile-size'
                            : 'ws-${name.toLowerCase()}-tile-size',
                      ),
                      values: [_mem.fxTileSize],
                      min: 50,
                      max: 180,
                      width: Shape.z(56),
                      onChanged: (v) {
                        final stepped = (v.first / 10).roundToDouble() * 10;
                        if (stepped != _mem.fxTileSize) {
                          setState(() => _mem.fxTileSize = stepped);
                        }
                      },
                    ),
                  ),
                ),
                SizedBox(width: Shape.s(6)),
              ],
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: Shape.z(88)),
                child: switch (name) {
                  'Fonts' => ListenableBuilder(
                    listenable: _reads,
                    builder: (context, _) =>
                        _headerFact('${_fonts.offered ?? '…'} fonts'),
                  ),
                  'Effects' => ListenableBuilder(
                    listenable: EffectTiles.progress,
                    builder: (context, _) =>
                        _headerFact(switch (EffectTiles.progress.value) {
                          (final done, final all) => '$done of $all',
                          null => '',
                        }),
                  ),
                  'Colors' => _headerFact(
                    '${usedColors(ws).values.toSet().length} used here',
                  ),
                  'Create' => _headerFact(createFact(ws)),
                  'Looks' => _headerFact(() {
                    final n = presetsOf(ws).length + elementsOf(ws).length;
                    return '$n ${n == 1 ? 'look' : 'looks'}';
                  }()),
                  _ => const SizedBox.shrink(),
                },
              ),
            ],
          ],
        ),
        ShelfSearchField(
          controller: _search,
          hint: widget.hint,
          listenGlobalSearch: true,
        ),
        Builder(
          builder: (context) {
            // Ranked, virtualized tag completions with item counts and match highlights (handles 1,000+ tags smoothly).
            final res = _tags.completingWithCounts(
              name,
              _search.text,
              limit: 40,
            );
            if (res.items.isEmpty) return const SizedBox.shrink();
            final needle = res.needle;
            final extra = res.total - res.items.length;
            return Padding(
              padding: EdgeInsets.symmetric(
                horizontal: WindowTokens.inset,
                vertical: Shape.s(3),
              ),
              child: SizedBox(
                height: Shape.z(20),
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: res.items.length + (extra > 0 ? 1 : 0),
                  separatorBuilder: (_, _) => SizedBox(width: Shape.s(4)),
                  itemBuilder: (context, i) {
                    if (i >= res.items.length) {
                      return Container(
                        padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: WindowTokens.well,
                          borderRadius: Shape.round(WindowTokens.chipRadius),
                        ),
                        child: Text(
                          '+$extra more',
                          style: TextStyles.micro(Grey.g56),
                        ),
                      );
                    }
                    final (t, count) = res.items[i];
                    return Pressable(
                      onTap: () {
                        final text = ShelfTags.complete(_search.text, t);
                        _search.value = TextEditingValue(
                          text: text,
                          selection: TextSelection.collapsed(
                            offset: text.length,
                          ),
                        );
                      },
                      builder: (context, h) => Container(
                        padding: EdgeInsets.symmetric(horizontal: Shape.s(7)),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: h ? WindowTokens.raised : WindowTokens.well,
                          borderRadius: Shape.round(WindowTokens.chipRadius),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '#',
                              style: TextStyles.micro(WindowTokens.seiji)
                                  .copyWith(fontWeight: FontWeight.w700),
                            ),
                            _highlightedTag(t, needle),
                            if (count > 0) ...[
                              SizedBox(width: Shape.s(4)),
                              Text(
                                '$count',
                                style: TextStyles.value(Grey.g56)
                                    .copyWith(fontSize: TextStyles.px(9.5)),
                              ),
                            ],
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            );
          },
        ),
        Expanded(
          child: AnimatedSwitcher(
            duration: Motion.dur,
            child: KeyedSubtree(
              key: ValueKey(name),
              child: switch (name) {
                'Effects' => EffectsShelf(c, _effects),
                'Fonts' => FontsShelf(c, _fonts),
                'Colors' => ColorsShelf(c, _colors),
                'Create' => CreateShelf(c),
                'Looks' => LooksShelf(c),
                _ => MediaShelf(c, _media),
              },
            ),
          ),
        ),
      ],
    );
  }
}

Widget _headerFact(String text) => Text(
  text,
  maxLines: 1,
  overflow: TextOverflow.ellipsis,
  style: TextStyles.label(Grey.g56),
);

class _KeptRef {
  _KeptRef(this.dispose);
  int count = 0;
  final VoidCallback dispose;
}

Widget _highlightedTag(String tag, String needle) {
  final base = TextStyles.micro(Grey.g91);
  if (needle.isEmpty) return Text(tag, style: base);
  final idx = tag.toLowerCase().indexOf(needle);
  if (idx < 0) return Text(tag, style: base);
  final end = idx + needle.length;
  return Text.rich(
    TextSpan(
      style: base,
      children: [
        if (idx > 0) TextSpan(text: tag.substring(0, idx)),
        TextSpan(
          text: tag.substring(idx, end),
          style: base.copyWith(
            color: WindowTokens.accentInk,
            fontWeight: FontWeight.w700,
          ),
        ),
        if (end < tag.length) TextSpan(text: tag.substring(end)),
      ],
    ),
    maxLines: 1,
  );
}
