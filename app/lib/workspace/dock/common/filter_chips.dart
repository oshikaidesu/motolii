// The row of filter chips at the top of a shelf, with a clean monochrome 1,000-tag command-palette browser
// (type scope, Popular/A–Z sort, crisp hairline frequency meters, rough/Japanese search, keyboard nav, A–Z jump rail).
import 'dart:math' as math;

import 'package:flutter/services.dart' show KeyDownEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';
import 'package:naked_ui/naked_ui.dart'
    show
        NakedPopover,
        NakedTextField,
        OverlayAlignment,
        OverlayPositionConfig,
        OverlaySide;

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/painting/app_glyphs.dart';
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;
import 'package:motolii/widgets/forms/forms.dart';
import 'package:motolii/widgets/gestures/ime_guard.dart' show ImeGuard;
import 'package:motolii/widgets/overlays/tip.dart' show Tip;
import 'package:motolii/workspace/state/media/shelf_items.dart'
    show nearShelfItems;
import 'package:motolii/workspace/state/workspace_scope.dart';

const _maxInlineChips = 10;
const _browserTriggerMin = 9;

const _visualPriorityTags = <String>{
  'blur',
  'glow',
  'color',
  'glitch',
  'warp',
  'edge',
  'motion',
  'stylize',
  '3d',
  'distort',
  'light',
  'retro',
  'film',
  'pixel',
  'grain',
  'noise',
  'halftone',
  'crt',
  'vhs',
  'shadow',
  'outline',
  'mask',
  'gradient',
  'chromatic',
  'bloom',
  'vignette',
  'mosaic',
  'dither',
};

const _metaNoiseTags = <String>{
  'time',
  'generator',
  'pass',
  'multipass',
  'persistent',
  'buffer',
  'feedback-pass',
  'isf',
  'glsl',
  'wgsl',
  'sksl',
  'shader',
};

/// Orders expressive visual `#tags` ahead of implementation meta tags (`#time`, `#generator`, `#pass`).
int filterChipDisplayPriority(String chip) {
  if (!chip.startsWith('#') || chip.length <= 1) return 1;
  final bare = chip.substring(1).toLowerCase();
  if (_visualPriorityTags.contains(bare)) return 0;
  if (_metaNoiseTags.contains(bare)) return 2;
  return 1;
}

/// A row of filter chips with counts; the active one is the accent.
/// When more than 8 tags/kinds exist (up to 1,000+), pins the active filter with a one-click clear
/// and exposes a searchable, virtualized Tag Browser popover with Popular/A–Z sort, scope tabs,
/// hairline frequency meters, rough/Japanese search, keyboard navigation, and an A–Z quick-jump rail.
class FilterChips extends StatefulWidget {
  const FilterChips(
    this.chips, {
    super.key,
    required this.active,
    required this.onPick,
  });
  final List<(String, int?)> chips;
  final String active;
  final ValueChanged<String> onPick;

  @override
  State<FilterChips> createState() => _FilterChipsState();
}

class _FilterChipsState extends State<FilterChips> {
  final _moreMenu = MenuController();

  @override
  Widget build(BuildContext context) {
    final all = widget.chips;
    if (all.length < _browserTriggerMin) {
      return Forms.worn.chips(
        context,
        ChipsSpec(chips: all, active: widget.active, onPick: widget.onPick),
      );
    }
    final inline = <(String, int?)>[...all.take(_maxInlineChips)];
    // Always promote an active filter right after 'All' so it stays visible even in a 340px vertical tab.
    if (widget.active != 'All') {
      final activeItem = all.where((c) => c.$1 == widget.active).firstOrNull;
      if (activeItem != null) {
        inline.removeWhere((c) => c.$1 == widget.active);
        inline.insert(
          inline.isNotEmpty && inline.first.$1 == 'All' ? 1 : 0,
          activeItem,
        );
      }
    }
    final overflowCount = math.max(0, all.length - inline.length);
    final hasActiveFilter =
        widget.active != 'All' && all.any((c) => c.$1 == 'All');

    return Row(
      children: [
        Expanded(
          child: Forms.worn.chips(
            context,
            ChipsSpec(
              chips: inline,
              active: widget.active,
              onPick: widget.onPick,
            ),
          ),
        ),
        if (hasActiveFilter)
          Padding(
            padding: EdgeInsets.only(right: Shape.s(4), bottom: Shape.s(4)),
            child: Tip(
              'Clear "${widget.active}" filter',
              child: Pressable(
                key: const ValueKey('ws-chips-clear'),
                onTap: () => widget.onPick('All'),
                builder: (_, hot) => Container(
                  width: Shape.z(20),
                  height: Shape.z(20),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: hot ? WindowTokens.raised : WindowTokens.well,
                    borderRadius: Shape.round(WindowTokens.radius),
                  ),
                  child: Glyph(
                    AppGlyphs.close,
                    size: Shape.z(8.5),
                    color: hot ? Grey.g100 : Grey.g63,
                  ),
                ),
              ),
            ),
          ),
        Padding(
          padding: EdgeInsets.only(
            right: WindowTokens.inset,
            bottom: Shape.s(4),
          ),
          child: NakedPopover(
            controller: _moreMenu,
            positioning: OverlayPositionConfig(
              side: OverlaySide.bottom,
              alignment: OverlayAlignment.end,
              sideOffset: Shape.s(4),
            ),
            popoverBuilder: (context, _) => _TagBrowserPopover(
              chips: all,
              active: widget.active,
              onPick: (name) {
                widget.onPick(name);
                _moreMenu.close();
              },
              onClose: _moreMenu.close,
            ),
            builder: (_, st, _) => Tip(
              'Search & browse all ${all.length} tags',
              child: Container(
                key: const ValueKey('ws-chips-browse'),
                height: Shape.z(20),
                padding: EdgeInsets.symmetric(horizontal: Shape.s(7)),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: st.isOpen || st.isHovered
                      ? WindowTokens.raised
                      : WindowTokens.well,
                  borderRadius: Shape.round(WindowTokens.radius),
                  border: Border.all(
                    color: st.isOpen ? Grey.g38 : WindowTokens.line,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Glyph(
                      AppGlyphs.search,
                      size: Shape.z(9.5),
                      color: st.isOpen || st.isHovered ? Grey.g95 : Grey.g63,
                    ),
                    SizedBox(width: Shape.s(4)),
                    Text(
                      overflowCount > 0 ? '+$overflowCount' : '${all.length}',
                      style: TextStyles.micro(
                        st.isOpen || st.isHovered ? Grey.g95 : Grey.g76,
                      ).copyWith(fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

enum _TagScope { all, tags, kinds }

enum _TagSort { popular, alpha }

class _TagBrowserPopover extends StatefulWidget {
  const _TagBrowserPopover({
    required this.chips,
    required this.active,
    required this.onPick,
    required this.onClose,
  });

  final List<(String, int?)> chips;
  final String active;
  final ValueChanged<String> onPick;
  final VoidCallback onClose;

  @override
  State<_TagBrowserPopover> createState() => _TagBrowserPopoverState();
}

class _TagBrowserPopoverState extends State<_TagBrowserPopover> {
  final _queryCtrl = TextEditingController();
  late final _ime = ImeGuard(controller: _queryCtrl);
  final _scroll = ScrollController();
  late final FocusNode _focus = FocusNode(onKeyEvent: _onKey);

  _TagScope _scope = _TagScope.all;
  _TagSort _sort = _TagSort.popular;
  int _cursor = 0;

  String? _cacheQuery;
  _TagScope? _cacheScope;
  _TagSort? _cacheSort;
  List<(String, int?)>? _cacheChips;
  int _cacheChipsLen = -1;
  ({List<(String, int?)> items, Set<String> rough})? _cacheFiltered;

  static double get _rowHeight => Shape.z(27);

  @override
  void initState() {
    super.initState();
    _queryCtrl.addListener(_onQueryChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _ime.dispose();
    _queryCtrl.removeListener(_onQueryChanged);
    _queryCtrl.dispose();
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onQueryChanged() {
    setState(() => _cursor = 0);
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  String _bare(String name) =>
      name.startsWith('#') && name.length > 1 ? name.substring(1) : name;

  bool _isHashTag(String name) => name.startsWith('#') && name.length > 1;

  ({List<(String, int?)> items, Set<String> rough}) _filtered() {
    final text = _queryCtrl.text;
    if (_cacheFiltered != null &&
        _cacheQuery == text &&
        _cacheScope == _scope &&
        _cacheSort == _sort &&
        identical(_cacheChips, widget.chips) &&
        _cacheChipsLen == widget.chips.length) {
      return _cacheFiltered!;
    }
    final result = _computeFiltered(text);
    _cacheQuery = text;
    _cacheScope = _scope;
    _cacheSort = _sort;
    _cacheChips = widget.chips;
    _cacheChipsLen = widget.chips.length;
    return _cacheFiltered = result;
  }

  ({List<(String, int?)> items, Set<String> rough}) _computeFiltered(
    String text,
  ) {
    final rawQ = text.trim().toLowerCase();
    final forceHash = rawQ.startsWith('#');
    final q = forceHash ? rawQ.substring(1) : rawQ;

    final base = <(String, int?)>[];
    for (final c in widget.chips) {
      final name = c.$1;
      if (name == 'All' && (q.isNotEmpty || _scope != _TagScope.all)) continue;
      if (forceHash && !_isHashTag(name)) continue;
      if (_scope == _TagScope.tags && !_isHashTag(name)) continue;
      if (_scope == _TagScope.kinds && (_isHashTag(name) || name == 'All')) {
        continue;
      }
      base.add(c);
    }

    if (q.isEmpty) {
      if (_sort == _TagSort.alpha) {
        final copy = [...base];
        copy.sort((a, b) {
          if (a.$1 == 'All') return -1;
          if (b.$1 == 'All') return 1;
          return _bare(a.$1).toLowerCase().compareTo(_bare(b.$1).toLowerCase());
        });
        return (items: copy, rough: const {});
      }
      final copy = [...base];
      copy.sort((a, b) {
        if (a.$1 == 'All') return -1;
        if (b.$1 == 'All') return 1;
        final pCmp = filterChipDisplayPriority(a.$1)
            .compareTo(filterChipDisplayPriority(b.$1));
        if (pCmp != 0) return pCmp;
        final cCmp = (b.$2 ?? 0).compareTo(a.$2 ?? 0);
        if (cCmp != 0) return cCmp;
        return _bare(a.$1).toLowerCase().compareTo(_bare(b.$1).toLowerCase());
      });
      return (items: copy, rough: const {});
    }

    // Rank search hits: exact -> prefix -> word boundary -> substring -> rough (fuzzy / Japanese WordNet).
    final ranked = <(int tier, double score, (String, int?) chip)>[];
    final exactIds = <String>{};
    for (final c in base) {
      final b = _bare(c.$1).toLowerCase();
      if (b == q) {
        ranked.add((0, 1.0, c));
        exactIds.add(c.$1);
      } else if (b.startsWith(q)) {
        ranked.add((1, 1.0, c));
        exactIds.add(c.$1);
      } else {
        final idx = b.indexOf(q);
        if (idx > 0) {
          final prev = b.codeUnitAt(idx - 1);
          final boundary = prev == 45 || prev == 95 || prev == 32;
          ranked.add((boundary ? 2 : 3, 1.0, c));
          exactIds.add(c.$1);
        }
      }
    }

    final roughIds = <String>{};
    if (q.length >= 2 && exactIds.length < 8) {
      final byName = {for (final c in base) c.$1: c};
      final ws = WorkspaceScope.maybeRead(context);
      final ascii = q.runes.every((r) => r < 128);
      if (ws != null) {
        final near = nearShelfItems(
          ws,
          q,
          [
            for (final c in base)
              if (!exactIds.contains(c.$1)) (c.$1, _bare(c.$1), ''),
          ],
          least: ascii ? 62 : 0,
          limit: 20,
        );
        for (var i = 0; i < near.length; i++) {
          final id = near[i];
          if (byName[id] case final chip?) {
            if (roughIds.add(id)) {
              ranked.add((4, 1.0 - i * 0.02, chip));
            }
          }
        }
      }
      if (ascii) {
        for (final c in base) {
          if (exactIds.contains(c.$1) || roughIds.contains(c.$1)) continue;
          final s = _roughTagScore(q, _bare(c.$1).toLowerCase());
          if (s >= 0.56) {
            roughIds.add(c.$1);
            ranked.add((4, s, c));
          }
        }
      }
    }

    ranked.sort((a, b) {
      final t = a.$1.compareTo(b.$1);
      if (t != 0) return t;
      if (a.$1 == 4) {
        final sc = b.$2.compareTo(a.$2);
        if (sc != 0) return sc;
      }
      if (_sort == _TagSort.popular) {
        final cnt = (b.$3.$2 ?? 0).compareTo(a.$3.$2 ?? 0);
        if (cnt != 0) return cnt;
      }
      return _bare(a.$3.$1)
          .toLowerCase()
          .compareTo(_bare(b.$3.$1).toLowerCase());
    });
    return (items: [for (final r in ranked) r.$3], rough: roughIds);
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (_ime.consumeIfActive()) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      if (_queryCtrl.text.isNotEmpty) {
        _queryCtrl.clear();
      } else {
        widget.onClose();
      }
      return KeyEventResult.handled;
    }
    final shown = _filtered().items;
    if (shown.isEmpty) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.arrowDown) {
      setState(() => _cursor = (_cursor + 1).clamp(0, shown.length - 1));
      _scrollToIndex(_cursor);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      setState(() => _cursor = (_cursor - 1).clamp(0, shown.length - 1));
      _scrollToIndex(_cursor);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      final pick = shown[_cursor.clamp(0, shown.length - 1)];
      widget.onPick(pick.$1);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _scrollToIndex(int index, {bool jumpTop = false}) {
    if (!_scroll.hasClients) return;
    final rowH = _rowHeight;
    final target = index * rowH;
    final maxOff = _scroll.position.maxScrollExtent;
    if (jumpTop) {
      _scroll.jumpTo(target.clamp(0.0, maxOff));
      return;
    }
    final cur = _scroll.offset;
    final viewH = _scroll.position.viewportDimension;
    if (target < cur) {
      _scroll.jumpTo(target.clamp(0.0, maxOff));
    } else if (target + rowH > cur + viewH) {
      _scroll.jumpTo((target + rowH - viewH).clamp(0.0, maxOff));
    }
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.maybeSizeOf(context) ?? const Size(800, 600);
    final popW = math.min(Shape.z(312), math.max(240.0, screen.width - 20));
    final popH = math.min(Shape.z(384), math.max(220.0, screen.height - 80));

    final hashCount = widget.chips.where((c) => _isHashTag(c.$1)).length;
    final kindCount = widget.chips
        .where((c) => !_isHashTag(c.$1) && c.$1 != 'All')
        .length;
    final hasBothTypes = hashCount > 0 && kindCount > 0;

    final filtered = _filtered();
    final shown = filtered.items;
    final rough = filtered.rough;
    final safeCursor = shown.isEmpty ? 0 : _cursor.clamp(0, shown.length - 1);
    final rawQ = _queryCtrl.text.trim().toLowerCase();
    final needle = rawQ.startsWith('#') ? rawQ.substring(1) : rawQ;

    var maxCount = 1;
    for (final c in shown) {
      if (c.$1 == 'All') continue;
      final n = c.$2 ?? 0;
      if (n > maxCount) maxCount = n;
    }
    final logMax = math.log(maxCount + 1);

    final jumpIndex = <(String letter, int row)>[];
    if (_sort == _TagSort.alpha && shown.length > 20) {
      String? lastLetter;
      for (var i = 0; i < shown.length; i++) {
        final b = _bare(shown[i].$1);
        if (b.isEmpty || shown[i].$1 == 'All') continue;
        final ch = b[0].toUpperCase();
        final bucket = RegExp(r'[A-Z]').hasMatch(ch) ? ch : '#';
        if (bucket != lastLetter) {
          lastLetter = bucket;
          jumpIndex.add((bucket, i));
        }
      }
    }

    return Container(
      key: const ValueKey('ws-tag-browser'),
      width: popW,
      height: popH,
      decoration: BoxDecoration(
        color: WindowTokens.card,
        borderRadius: Shape.round(8),
        border: Border.all(color: WindowTokens.line),
        boxShadow: WindowTokens.lift,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Flush command-palette search header (zero box-in-box clutter).
          Padding(
            padding: EdgeInsets.fromLTRB(
              Shape.s(10),
              Shape.s(8),
              Shape.s(10),
              Shape.s(8),
            ),
            child: Row(
              children: [
                Glyph(AppGlyphs.search, size: Shape.z(12), color: Grey.g63),
                SizedBox(width: Shape.s(8)),
                Expanded(
                  child: NakedTextField(
                    key: const ValueKey('ws-tag-browser-search'),
                    controller: _queryCtrl,
                    focusNode: _focus,
                    style: TextStyles.name(Grey.g95),
                    cursorColor: WindowTokens.accent,
                    cursorWidth: 1.5,
                    maxLines: 1,
                    builder: (_, field, editable) => Stack(
                      alignment: Alignment.centerLeft,
                      children: [
                        if (!field.hasText)
                          IgnorePointer(
                            child: Text(
                              'Search ${widget.chips.length} tags…',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyles.name(Grey.g56),
                            ),
                          ),
                        editable,
                      ],
                    ),
                  ),
                ),
                SizedBox(width: Shape.s(6)),
                Text(
                  needle.isEmpty
                      ? '${shown.length}'
                      : '${rough.isNotEmpty ? '≈ ' : ''}${shown.length}',
                  style: TextStyles.value(
                    rough.isNotEmpty ? WindowTokens.accentInk : Grey.g56,
                  ).copyWith(fontSize: TextStyles.px(10)),
                ),
                if (_queryCtrl.text.isNotEmpty) ...[
                  SizedBox(width: Shape.s(6)),
                  Pressable(
                    onTap: _queryCtrl.clear,
                    builder: (_, h) => Glyph(
                      AppGlyphs.close,
                      size: Shape.z(9.5),
                      color: h ? Grey.g100 : Grey.g56,
                    ),
                  ),
                ],
              ],
            ),
          ),
          Container(height: 1, color: WindowTokens.line),
          // Unified monochrome toolbar: segmented scope control + ghost sort toggle.
          Padding(
            padding: EdgeInsets.fromLTRB(
              Shape.s(8),
              Shape.s(6),
              Shape.s(8),
              Shape.s(5),
            ),
            child: Row(
              children: [
                if (hasBothTypes)
                  Container(
                    padding: EdgeInsets.all(Shape.s(2)),
                    decoration: BoxDecoration(
                      color: WindowTokens.body,
                      borderRadius: Shape.round(5),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _segTab(
                          'All',
                          _scope == _TagScope.all,
                          () => setState(() {
                            _scope = _TagScope.all;
                            _cursor = 0;
                          }),
                        ),
                        _segTab(
                          '#Tags $hashCount',
                          _scope == _TagScope.tags,
                          () => setState(() {
                            _scope = _TagScope.tags;
                            _cursor = 0;
                          }),
                          markColor: WindowTokens.seiji,
                          isHash: true,
                        ),
                        _segTab(
                          'Kinds $kindCount',
                          _scope == _TagScope.kinds,
                          () => setState(() {
                            _scope = _TagScope.kinds;
                            _cursor = 0;
                          }),
                          markColor: WindowTokens.usuki,
                        ),
                      ],
                    ),
                  )
                else
                  Text(
                    _sort == _TagSort.popular ? 'Popular' : 'A–Z',
                    style: TextStyles.micro(Grey.g56),
                  ),
                const Spacer(),
                Pressable(
                  key: const ValueKey('ws-tag-browser-sort'),
                  onTap: () => setState(() {
                    _sort = _sort == _TagSort.popular
                        ? _TagSort.alpha
                        : _TagSort.popular;
                    _cursor = 0;
                    if (_scroll.hasClients) _scroll.jumpTo(0);
                  }),
                  builder: (_, h) => Container(
                    height: Shape.z(20),
                    padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: h ? WindowTokens.raised : null,
                      borderRadius: Shape.round(4),
                    ),
                    child: Text(
                      _sort == _TagSort.popular ? 'Popular ↓' : 'A–Z ↓',
                      style: TextStyles.micro(h ? Grey.g95 : Grey.g63)
                          .copyWith(fontWeight: FontWeight.w500),
                    ),
                  ),
                ),
              ],
            ),
          ),
          // Active filter pill (monochrome surface, zero muddy tint).
          if (widget.active != 'All')
            Padding(
              padding: EdgeInsets.fromLTRB(
                Shape.s(10),
                0,
                Shape.s(10),
                Shape.s(5),
              ),
              child: Row(
                children: [
                  Text('Active', style: TextStyles.micro(Grey.g56)),
                  SizedBox(width: Shape.s(6)),
                  Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: Shape.s(6),
                      vertical: Shape.s(2),
                    ),
                    decoration: BoxDecoration(
                      color: WindowTokens.raised,
                      borderRadius: Shape.round(4),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          widget.active,
                          style: TextStyles.micro(Grey.g95)
                              .copyWith(fontWeight: FontWeight.w600),
                        ),
                        SizedBox(width: Shape.s(5)),
                        Pressable(
                          onTap: () => widget.onPick('All'),
                          builder: (_, h) => Glyph(
                            AppGlyphs.close,
                            size: Shape.z(8),
                            color: h ? Grey.g100 : Grey.g56,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          // Main virtualized list + floating A–Z quick-jump index rail.
          Expanded(
            child: shown.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'No matching tags',
                          style: TextStyles.label(Grey.g63),
                        ),
                        SizedBox(height: Shape.s(6)),
                        Pressable(
                          onTap: () {
                            _queryCtrl.clear();
                            setState(() => _scope = _TagScope.all);
                          },
                          builder: (_, h) => Text(
                            'Reset filter',
                            style: TextStyles.micro(h ? Grey.g100 : Grey.g76)
                                .copyWith(fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ),
                  )
                : Padding(
                    padding: EdgeInsets.symmetric(horizontal: Shape.s(5)),
                    child: Row(
                      children: [
                        Expanded(
                          child: RawScrollbar(
                            controller: _scroll,
                            thumbVisibility: shown.length > 14,
                            thickness: 3,
                            radius: const Radius.circular(2),
                            child: ListView.builder(
                              controller: _scroll,
                              padding: EdgeInsets.only(
                                right: shown.length > 14 ? Shape.s(6) : 0,
                              ),
                              itemCount: shown.length,
                              itemExtent: _rowHeight,
                              itemBuilder: (_, i) {
                                final (name, count) = shown[i];
                                final active = name == widget.active;
                                final focused = i == safeCursor;
                                final isTag = _isHashTag(name);
                                final bare = _bare(name);
                                final ratio =
                                    (name == 'All' ||
                                        count == null ||
                                        logMax <= 0)
                                    ? 0.0
                                    : (math.log(count + 1) / logMax).clamp(
                                        0.0,
                                        1.0,
                                      );
                                return _TagRow(
                                  name: name,
                                  bare: bare,
                                  isTag: isTag,
                                  count: count,
                                  ratio: ratio,
                                  needle: needle,
                                  rough: rough.contains(name),
                                  active: active,
                                  focused: focused,
                                  onTap: () => widget.onPick(name),
                                );
                              },
                            ),
                          ),
                        ),
                        if (jumpIndex.length >= 4) ...[
                          SizedBox(width: Shape.s(2)),
                          _AlphaJumpRail(
                            entries: jumpIndex,
                            onJump: (row) {
                              setState(() => _cursor = row);
                              _scrollToIndex(row, jumpTop: true);
                            },
                          ),
                        ],
                      ],
                    ),
                  ),
          ),
          // Minimal hairline footer with crisp keycap hints.
          Container(height: 1, color: WindowTokens.line),
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: Shape.s(10),
              vertical: Shape.s(5),
            ),
            child: Row(
              children: [
                _keyHint('↑↓', 'move'),
                SizedBox(width: Shape.s(10)),
                _keyHint('↵', 'pick'),
                SizedBox(width: Shape.s(10)),
                _keyHint('esc', 'close'),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _segTab(
    String label,
    bool on,
    VoidCallback onTap, {
    Color? markColor,
    bool isHash = false,
  }) => Pressable(
    onTap: onTap,
    builder: (_, h) {
      final showHash = isHash && label.startsWith('#');
      final text = showHash ? label.substring(1) : label;
      return Container(
        height: Shape.z(18),
        padding: EdgeInsets.symmetric(horizontal: Shape.s(7)),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: on ? WindowTokens.raised : null,
          borderRadius: Shape.round(3.5),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!showHash && markColor != null)
              Container(
                width: Shape.z(5),
                height: Shape.z(5),
                margin: EdgeInsets.only(right: Shape.s(4)),
                decoration: BoxDecoration(
                  color: on ? markColor : markColor.withValues(alpha: 0.72),
                  borderRadius: Shape.round(1.5),
                ),
              ),
            if (showHash && markColor != null)
              Text.rich(
                TextSpan(
                  style:
                      TextStyles.micro(
                        on ? Grey.g95 : (h ? Grey.g76 : Grey.g56),
                      ).copyWith(
                        fontWeight: on ? FontWeight.w600 : FontWeight.w400,
                      ),
                  children: [
                    TextSpan(
                      text: '#',
                      style: TextStyle(
                        color: on
                            ? markColor
                            : markColor.withValues(alpha: 0.75),
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    TextSpan(text: text),
                  ],
                ),
              )
            else
              Text(
                text,
                style: TextStyles.micro(
                  on ? Grey.g95 : (h ? Grey.g76 : Grey.g56),
                ).copyWith(fontWeight: on ? FontWeight.w600 : FontWeight.w400),
              ),
          ],
        ),
      );
    },
  );

  Widget _keyHint(String key, String label) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        padding: EdgeInsets.symmetric(
          horizontal: Shape.s(4),
          vertical: Shape.s(1),
        ),
        decoration: BoxDecoration(
          color: WindowTokens.well,
          borderRadius: Shape.round(3),
        ),
        child: Text(
          key,
          style: TextStyles.micro(Grey.g63)
              .copyWith(fontSize: TextStyles.px(8.5), height: 1.1),
        ),
      ),
      SizedBox(width: Shape.s(4)),
      Text(
        label,
        style: TextStyles.micro(Grey.g56).copyWith(fontSize: TextStyles.px(9)),
      ),
    ],
  );
}

class _TagRow extends StatelessWidget {
  const _TagRow({
    required this.name,
    required this.bare,
    required this.isTag,
    required this.count,
    required this.ratio,
    required this.needle,
    required this.rough,
    required this.active,
    required this.focused,
    required this.onTap,
  });

  final String name;
  final String bare;
  final bool isTag;
  final int? count;
  final double ratio;
  final String needle;
  final bool rough;
  final bool active;
  final bool focused;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final markColor = active
        ? WindowTokens.accent
        : (isTag
              ? WindowTokens.seiji
              : (name == 'All' ? Grey.g56 : _kindTone(name)));
    return Pressable(
      onTap: onTap,
      builder: (_, hot) {
        final lit = active || hot || focused;
        return Padding(
          padding: EdgeInsets.symmetric(vertical: Shape.s(1)),
          child: Container(
            decoration: BoxDecoration(
              color: lit ? WindowTokens.raised : null,
              borderRadius: Shape.round(5),
            ),
            child: Row(
              children: [
                // Surgical 2.5px accent bar strictly on active item (pure dark ground, zero background wash).
                Container(
                  width: 2.5,
                  height: Shape.z(14),
                  margin: EdgeInsets.only(left: Shape.s(3), right: Shape.s(6)),
                  decoration: BoxDecoration(
                    color: active ? WindowTokens.accent : null,
                    borderRadius: Shape.round(1.5),
                  ),
                ),
                SizedBox(
                  width: Shape.z(13),
                  child: isTag
                      ? Text(
                          '#',
                          style: TextStyles.micro(
                            active ? WindowTokens.accentInk : markColor,
                          ).copyWith(fontWeight: FontWeight.w800),
                        )
                      : Align(
                          alignment: Alignment.centerLeft,
                          child: Container(
                            width: Shape.z(5.5),
                            height: Shape.z(5.5),
                            decoration: BoxDecoration(
                              color: markColor,
                              borderRadius: Shape.round(1.5),
                            ),
                          ),
                        ),
                ),
                Expanded(child: _matchText(bare, needle, active)),
                if (rough && !active) ...[
                  SizedBox(width: Shape.s(4)),
                  Text(
                    '≈',
                    style: TextStyles.micro(WindowTokens.usuki)
                        .copyWith(fontWeight: FontWeight.w700),
                  ),
                ],
                if (active) ...[
                  SizedBox(width: Shape.s(5)),
                  Text(
                    '✓',
                    style: TextStyles.micro(WindowTokens.accentInk)
                        .copyWith(fontWeight: FontWeight.w800),
                  ),
                ],
                if (count != null) ...[
                  SizedBox(width: Shape.s(8)),
                  // Crisp solid 3px frequency meter in the item's own Motolii palette color.
                  if (ratio > 0)
                    Container(
                      width: Shape.z(28),
                      height: 3.0,
                      margin: EdgeInsets.only(right: Shape.s(7)),
                      decoration: BoxDecoration(
                        color: WindowTokens.body,
                        borderRadius: Shape.round(2),
                      ),
                      child: FractionallySizedBox(
                        alignment: Alignment.centerLeft,
                        widthFactor: ratio,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: active
                                ? WindowTokens.accent
                                : markColor.withValues(alpha: 0.88),
                            borderRadius: Shape.round(2),
                          ),
                        ),
                      ),
                    ),
                  SizedBox(
                    width: Shape.z(26),
                    child: Text(
                      '$count',
                      textAlign: TextAlign.right,
                      style: TextStyles.value(active ? Grey.g95 : Grey.g63)
                          .copyWith(fontSize: TextStyles.px(10)),
                    ),
                  ),
                ],
                SizedBox(width: Shape.s(7)),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _matchText(String text, String q, bool active) {
    final base = TextStyles.micro(active ? Grey.g100 : Grey.g91)
        .copyWith(fontWeight: active ? FontWeight.w600 : FontWeight.w400);
    if (q.isEmpty) {
      return Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: base,
      );
    }
    final idx = text.toLowerCase().indexOf(q);
    if (idx < 0) {
      return Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: base,
      );
    }
    final end = idx + q.length;
    return Text.rich(
      TextSpan(
        style: base,
        children: [
          if (idx > 0) TextSpan(text: text.substring(0, idx)),
          TextSpan(
            text: text.substring(idx, end),
            style: base.copyWith(
              color: WindowTokens.accentInk,
              fontWeight: FontWeight.w700,
            ),
          ),
          if (end < text.length) TextSpan(text: text.substring(end)),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }
}

/// Curated Motolii palette tones for Kinds (pure solid foreground marks, never muddy background tints).
Color _kindTone(String name) {
  final palette = [
    WindowTokens.toneShape,
    WindowTokens.usuki,
    WindowTokens.toneGroup,
    WindowTokens.nadeshiko,
    WindowTokens.toneAudio,
    WindowTokens.toneParticles,
  ];
  return palette[name.hashCode.abs() % palette.length];
}

/// Lightweight fuzzy scorer for rough ASCII tag search:
/// matches ordered subsequences (e.g. `mblr` -> `motion-blur`) and typo bigrams (e.g. `gltch` -> `glitch`).
double _roughTagScore(String q, String target) {
  if (q.length < 2 || target.isEmpty) return 0;
  var qi = 0;
  var bonus = 0.0;
  var streak = 0;
  for (var ti = 0; ti < target.length && qi < q.length; ti++) {
    if (target.codeUnitAt(ti) == q.codeUnitAt(qi)) {
      streak++;
      if (ti == 0 ||
          target.codeUnitAt(ti - 1) == 45 ||
          target.codeUnitAt(ti - 1) == 95 ||
          target.codeUnitAt(ti - 1) == 32) {
        bonus += 0.14;
      }
      bonus += streak * 0.04;
      qi++;
    } else {
      streak = 0;
    }
  }
  var best = 0.0;
  if (qi == q.length) {
    final density = q.length / target.length;
    best = (0.50 + density * 0.35 + bonus.clamp(0.0, 0.25)).clamp(0.0, 0.99);
  }
  if (q.length >= 3 && target.length >= 3) {
    final qBi = <int, int>{};
    for (var i = 0; i < q.length - 1; i++) {
      final k = (q.codeUnitAt(i) << 16) | q.codeUnitAt(i + 1);
      qBi[k] = (qBi[k] ?? 0) + 1;
    }
    var shared = 0;
    for (var i = 0; i < target.length - 1; i++) {
      final k = (target.codeUnitAt(i) << 16) | target.codeUnitAt(i + 1);
      final left = qBi[k] ?? 0;
      if (left > 0) {
        qBi[k] = left - 1;
        shared++;
      }
    }
    final dice = (2.0 * shared) / ((q.length - 1) + (target.length - 1));
    if (dice > best) best = dice;
  }
  return best;
}

/// Floating A–Z vertical quick-jump rail for instant navigation across 1,000+ tags.
class _AlphaJumpRail extends StatelessWidget {
  const _AlphaJumpRail({required this.entries, required this.onJump});

  final List<(String letter, int row)> entries;
  final ValueChanged<int> onJump;

  void _pickAt(double dy, double height, List<(String, int)> visible) {
    if (visible.isEmpty || height <= 0) return;
    final idx = ((dy / height) * visible.length).floor().clamp(
      0,
      visible.length - 1,
    );
    onJump(visible[idx].$2);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (_, box) {
      final maxSlots = math.max(4, (box.maxHeight / 13.0).floor());
      final visible = entries.length <= maxSlots
          ? entries
          : [
              for (var i = 0; i < maxSlots; i++)
                entries[((i * (entries.length - 1)) / (maxSlots - 1)).round()],
            ];
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (d) => _pickAt(d.localPosition.dy, box.maxHeight, visible),
        onVerticalDragUpdate: (d) =>
            _pickAt(d.localPosition.dy, box.maxHeight, visible),
        child: SizedBox(
          key: const ValueKey('ws-tag-alpha-rail'),
          width: Shape.z(14),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              for (final (letter, _) in visible)
                Text(
                  letter,
                  style: TextStyles.micro(Grey.g44).copyWith(
                    fontSize: TextStyles.px(8.5),
                    fontWeight: FontWeight.w600,
                    height: 1.0,
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}
