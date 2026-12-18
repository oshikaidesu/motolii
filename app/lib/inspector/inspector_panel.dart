// Layer 1 (Pure UI): scrollable Inspector card stack driven by InspectorScope (fed by inspector_feed/panel.dart).
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/services.dart' show KeyDownEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';
import 'package:motolii/widgets/primitives/number_field.dart' show NumberField;

import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/empty_state.dart';
import 'package:motolii/inspector/inspector_header.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/host_cards.dart';
import 'package:motolii/inspector/values_card.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/base/bounded_map.dart' show putBounded;
import 'package:motolii/widgets/painting/app_glyphs.dart' show AppGlyphs;
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/widgets/primitives/controls.dart'
    show Chip, ChipLook, Pressable;
import 'package:motolii/widgets/overlays/more_menu.dart';
import 'package:motolii/widgets/gestures/text_gestures.dart';

// Every card follows one rule. The engine declares the cards (card_table.h, sent by motolii_cards and
// written as a WGSL uniform struct by the feed adapter), and [ValuesCard] draws each one the way it draws an effect.
// No card is named in this file.

// Returns all card names absorbed by active host cards (computed once in O(N) instead of O(N^2)).
Set<String> _absorbedNames(List<CardDeclaration> cards) {
  final out = <String>{};
  for (final c in cards) {
    if (hostCards[c.name]?.absorbs case final a?) out.addAll(a);
  }
  return out;
}

int _addAt(InspectorValues doc) {
  final at =
      doc.cards.lastIndexWhere((c) => doc.layer.movable.contains(c.name)) + 1;
  return at > 0 ? at : doc.cards.length;
}

/// The Add Effect row under a layer's effects. It opens the shelf of effects with search ready.
class AddEffectRow extends StatefulWidget {
  const AddEffectRow({super.key});
  @override
  State<AddEffectRow> createState() => _AddEffectRowState();
}

class _AddEffectRowState extends State<AddEffectRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final doc = InspectorScope.of(context).doc;
    final names = [
      'fx',
      'fx_off',
      for (final c in doc.cards)
        if (doc.layer.movable.contains(c.name))
          for (final p in c.params) p.id,
    ];
    Widget word(String key, String word, VoidCallback? does) => Padding(
      padding: EdgeInsets.only(left: Shape.s(10)),
      child: Chip(
        key: ValueKey(key),
        label: word,
        onTap: does,
        look: ChipLook.word,
      ),
    );
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Padding(
        padding: EdgeInsets.only(bottom: InspectorSkin.gap),
        child: LayoutBuilder(
          builder: (context, box) {
            final compact = box.maxWidth < 260;
            final showCopy =
                !compact &&
                doc.layer.movable.isNotEmpty &&
                doc.actions.onCardCopy != null;
            final showPaste = !compact && doc.actions.onCardPaste != null;
            return Row(
              children: [
                Expanded(
                  child: Pressable(
                    key: const ValueKey('add-effect'),
                    onTap: doc.actions.onAddEffect,
                    builder: (_, h) => Container(
                      height: InspectorSkin.cell,
                      padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: h ? Grey.g20 : InspectorSkin.well,
                        borderRadius: Shape.round(6),
                      ),
                      child: Text(
                        compact ? '+ Effect' : '+ Add Effect',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyles.label(h ? Grey.g95 : Grey.g76),
                      ),
                    ),
                  ),
                ),
                // + Stroke lives inside the Fill card when present; fall back here only
                // for layers that accept strokes without a Fill card.
                if (!compact &&
                    doc.actions.onAddStroke != null &&
                    !doc.cards.any((c) => c.name == 'Fill'))
                  word('add-stroke', '+ Stroke', doc.actions.onAddStroke),
                // Copy/Paste reveal dynamically on row hover so the resting desk stays calm.
                if (showCopy || showPaste)
                  AnimatedSize(
                    duration: Motion.durOf(context, Motion.spatialFastDur),
                    curve: Motion.curveOf(context, Motion.spatialFastCurve),
                    alignment: Alignment.centerRight,
                    child: _hovered
                        ? Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (showCopy)
                                word(
                                  'effects-copy',
                                  'Copy all',
                                  () => doc.actions.onCardCopy!(names),
                                ),
                              if (showPaste)
                                word(
                                  'effects-paste',
                                  'Paste',
                                  doc.actions.onCardPaste,
                                ),
                            ],
                          )
                        : const SizedBox.shrink(),
                  ),
                if (doc.layer.moreCards.isNotEmpty &&
                    doc.actions.onMoreCard != null) ...[
                  //, only the cards for the layer's kind show by default. The rest are listed by name here.
                  SizedBox(width: Shape.s(compact ? 6 : 10)),
                  CardMore(
                    name: 'More',
                    word: 'More',
                    items: [
                      for (final title in doc.layer.moreCards)
                        (title, title, () => doc.actions.onMoreCard!(title)),
                    ],
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Per-workspace scroll offset and card filter memory shared across [InspectorPanel]
/// rebuilds when switching layers, without leaking across projects or tests.
class InspectorPanelMemory {
  InspectorPanelMemory({this.maxEntries = 64});

  final int maxEntries;
  final _scroll = <Object, double>{};
  final _filter = <Object, String>{};

  double? scrollOf(Object key) => _scroll[key];

  void saveScroll(Object key, double offset) {
    putBounded(
      _scroll,
      key,
      offset,
      maxEntries: maxEntries,
      refreshOrder: true,
    );
  }

  String filterOf(Object key) => _filter[key] ?? '';

  void saveFilter(Object key, String value) {
    if (value.isEmpty) {
      _filter.remove(key);
    } else {
      putBounded(
        _filter,
        key,
        value,
        maxEntries: maxEntries,
        refreshOrder: true,
      );
    }
  }

  void clear() {
    _scroll.clear();
    _filter.clear();
  }
}

/// The Inspector: one scrolling stack of the app's cards. Needs an InspectorHost above it.
class InspectorPanel extends StatefulWidget {
  const InspectorPanel({
    super.key,
    required this.width,
    required this.height,
    this.memory,
    this.searchFocusRequest,
    this.isSearchFocusAwaited,
  });
  final double width, height;

  /// Optional external scroll/filter memory scoped to the enclosing pane or workspace.
  final InspectorPanelMemory? memory;

  /// Optional notifier bumped when an action inside the panel hands focus to an external search box.
  final ValueListenable<int>? searchFocusRequest;

  /// Optional predicate returning true while an external search box is awaiting focus handoff.
  final bool Function()? isSearchFocusAwaited;

  @override
  State<InspectorPanel> createState() => _InspectorPanelState();
}

class _InspectorPanelState extends State<InspectorPanel> {
  final _localMemory = InspectorPanelMemory();
  InspectorPanelMemory get _memory => widget.memory ?? _localMemory;

  final _node = FocusNode(debugLabel: 'inspector');
  final _scroll = ScrollController();
  InspectorValues? _doc;
  Object? _stateKey;
  String _filter = '';
  bool _searchOpen = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_rememberScroll);
    textToTypeRequest.addListener(_onTextToTypeRequest);
  }

  void _onTextToTypeRequest() {
    if (!mounted || !textToType) return;
    final doc = _doc;
    if (doc != null && !doc.isDisposed && doc.flags['fold.Text'] == true) {
      doc.setFlags({'fold.Text': false});
    }
    setState(() {});
  }

  void _rememberScroll() {
    final k = _stateKey;
    if (k != null && _scroll.hasClients) {
      _memory.saveScroll(k, _scroll.offset);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final doc = InspectorScope.of(context).doc;
    _doc = doc;
    final nextKey = (doc.kind, doc.name);
    if (_stateKey != nextKey) {
      _stateKey = nextKey;
      _filter = _memory.filterOf(nextKey);
      final savedOffset = _memory.scrollOf(nextKey);
      if (savedOffset != null && savedOffset > 0) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_scroll.hasClients) return;
          final max = _scroll.position.maxScrollExtent;
          _scroll.jumpTo(savedOffset.clamp(0.0, max));
        });
      }
    }
  }

  void _setFilter(String value) {
    final k = _stateKey;
    if (k != null) _memory.saveFilter(k, value);
    setState(() => _filter = value);
  }

  void _toggleFilter(bool currentlyOpen) {
    setState(() {
      if (currentlyOpen) {
        _searchOpen = false;
        if (_filter.isNotEmpty) _setFilter('');
      } else {
        _searchOpen = true;
      }
    });
  }

  Widget _buildFilterRow(InspectorValues doc, {required bool allFolded}) =>
      Padding(
        padding: EdgeInsets.fromLTRB(
          InspectorSkin.gap,
          Shape.s(6),
          InspectorSkin.gap,
          0,
        ),
        child: Row(
          children: [
            Expanded(
              child: Container(
                height: Shape.z(22),
                padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
                alignment: Alignment.centerLeft,
                decoration: BoxDecoration(
                  color: InspectorSkin.well,
                  borderRadius: Shape.round(4),
                  border: Border.all(
                    color: _filter.isNotEmpty
                        ? WindowTokens.accent.withValues(alpha: 0.55)
                        : Grey.g20,
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: TypedField(
                        key: const ValueKey('inspector-card-filter'),
                        text: _filter,
                        standing: true,
                        placeholder: 'Filter ${doc.cards.length} cards…',
                        style: TextStyles.micro(Grey.g95),
                        cursor: WindowTokens.accent,
                        escapes: true,
                        onPick: (v) => _setFilter(v.text),
                        onDone: (v) {
                          if (v == null) _setFilter('');
                        },
                      ),
                    ),
                    if (_filter.isNotEmpty)
                      Pressable(
                        tip: 'Clear filter',
                        onTap: () => _setFilter(''),
                        builder: (_, hot) => SizedBox(
                          width: Shape.z(20),
                          height: Shape.z(20),
                          child: Center(
                            child: Glyph(
                              AppGlyphs.close,
                              size: Shape.z(10),
                              color: hot ? Grey.g95 : Grey.g56,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            SizedBox(width: Shape.s(6)),
            Chip(
              key: const ValueKey('inspector-fold-all'),
              label: allFolded ? 'Expand' : 'Fold all',
              look: ChipLook.word,
              onTap: () {
                final fold = !allFolded;
                doc.setFlags({
                  for (final c in doc.cards) 'fold.${c.name}': fold,
                });
              },
            ),
          ],
        ),
      );

  @override
  void dispose() {
    textToTypeRequest.removeListener(_onTextToTypeRequest);
    if (_doc case final prev? when !prev.isDisposed && prev.inGesture) {
      prev.endGesture();
    }
    _doc = null;
    _rememberScroll();
    _scroll
      ..removeListener(_rememberScroll)
      ..dispose();
    _node.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final doc = InspectorScope.of(context).doc, k = doc.kind;
    // Build lightweight item descriptors in O(N) and materialize ValuesCard lazily via ListView.builder.
    // Pinned cards (from this layer or travelling from another layer) live in the top pinned dock.
    final isCardPinned = doc.actions.isCardPinned;
    final localPinned = <CardDeclaration>[];
    final items = <CardDeclaration?>[];
    if (k != null) {
      final absorbed = _absorbedNames(doc.cards);
      final addAt = doc.actions.onAddEffect != null ? _addAt(doc) : -1;
      final q = _filter.trim().toLowerCase();
      for (final (i, c) in doc.cards.indexed) {
        if (i == addAt && q.isEmpty) items.add(null);
        if (absorbed.contains(c.name)) continue;
        if (isCardPinned?.call(c.name) ?? false) {
          localPinned.add(c);
          continue;
        }
        if (q.isNotEmpty) {
          final hit =
              c.name.toLowerCase().contains(q) ||
              c.params.any(
                (p) =>
                    p.label.toLowerCase().contains(q) ||
                    p.id.toLowerCase().contains(q),
              );
          if (!hit) continue;
        }
        items.add(c);
      }
      if (addAt >= doc.cards.length && q.isEmpty) items.add(null);
    }
    final foreignPinned = doc.actions.foreignPinnedCards?.call() ?? const [];
    final hasPinnedDock = localPinned.isNotEmpty || foreignPinned.isNotEmpty;
    final canFilter =
        k != null && (doc.cards.length >= 6 || _filter.isNotEmpty);
    final showTools = k != null && (_searchOpen || _filter.isNotEmpty);
    final allFolded =
        doc.cards.isNotEmpty &&
        doc.cards.every((c) => doc.flags['fold.${c.name}'] ?? false);

    final panel = Focus(
      focusNode: _node,
      onKeyEvent: (_, e) {
        if (e is KeyDownEvent &&
            e.logicalKey == LogicalKeyboardKey.escape &&
            doc.actions.propPickActive) {
          doc.actions.onCancelPickProp?.call();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: TapRegion(
        onTapInside: (_) {
          // Do not fight focus handoff when a button inside the Inspector (e.g. + Add Effect) opens shelf search.
          if (widget.isSearchFocusAwaited?.call() ?? false) return;
          final searchSeq = widget.searchFocusRequest?.value;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if ((widget.isSearchFocusAwaited?.call() ?? false) ||
                widget.searchFocusRequest?.value != searchSeq) {
              return;
            }
            // If the tap landed on a text-editing widget, let it keep focus.
            final target = FocusManager.instance.primaryFocus;
            if (target != null &&
                target.context?.findAncestorStateOfType<EditableTextState>() !=
                    null) {
              return;
            }
            if (mounted && !_node.hasFocus) _node.requestFocus();
          });
        },
        child: Container(
          width: widget.width,
          height: widget.height,
          color: Grey.g07,
          child: Column(
            children: [
              // The name and Animate switch stay pinned while the cards scroll under them.
              if (k != null)
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    InspectorSkin.gap,
                    InspectorSkin.gap,
                    InspectorSkin.gap,
                    0,
                  ),
                  child: InspectorHeader(
                    filterOpen: showTools,
                    onToggleFilter: canFilter
                        ? () => _toggleFilter(showTools)
                        : null,
                  ),
                ),
              if (showTools) _buildFilterRow(doc, allFolded: allFolded),
              AnimatedSize(
                duration: Motion.durOf(context, Motion.spatialDur),
                curve: Motion.curveOf(context, Motion.spatialCurve),
                alignment: Alignment.topCenter,
                clipBehavior: Clip.hardEdge,
                child: AnimatedSwitcher(
                  duration: Motion.durOf(context, Motion.effectsFastDur),
                  switchInCurve: Motion.curveOf(
                    context,
                    Motion.effectsFastCurve,
                  ),
                  switchOutCurve: Motion.curveOf(
                    context,
                    Motion.effectsFastCurve,
                  ),
                  child: hasPinnedDock
                      ? Container(
                          key: const ValueKey('inspector-pinned-dock'),
                          decoration: BoxDecoration(
                            color: Grey.g07,
                            border: Border(bottom: BorderSide(color: Grey.g20)),
                          ),
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxHeight: widget.height * 0.46,
                            ),
                            child: SingleChildScrollView(
                              padding: EdgeInsets.fromLTRB(
                                InspectorSkin.gap,
                                Shape.s(6),
                                InspectorSkin.gap,
                                0,
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  for (final c in localPinned)
                                    IgnorePointer(
                                      ignoring: doc.layer.locked,
                                      child: ExcludeFocus(
                                        excluding: doc.layer.locked,
                                        child: Opacity(
                                          opacity: doc.layer.locked
                                              ? 0.48
                                              : 1.0,
                                          child: ValuesCard(c),
                                        ),
                                      ),
                                    ),
                                  ...foreignPinned,
                                ],
                              ),
                            ),
                          ),
                        )
                      : const SizedBox.shrink(
                          key: ValueKey('inspector-pinned-dock-empty'),
                        ),
                ),
              ),
              Expanded(
                child: k == null
                    ? ListView(
                        controller: _scroll,
                        padding: EdgeInsets.all(InspectorSkin.gap),
                        children: const [EmptyState()],
                      )
                    : RawScrollbar(
                        key: const ValueKey('inspector-locked-body'),
                        controller: _scroll,
                        child: ListView.builder(
                          controller: _scroll,
                          padding: EdgeInsets.all(InspectorSkin.gap),
                          scrollCacheExtent:
                              textToType || NumberField.asked.value != null
                              ? const ScrollCacheExtent.pixels(4000)
                              : null,
                          itemCount: items.length,
                          itemBuilder: (_, i) {
                            final card = items[i];
                            final child = card == null
                                ? const AddEffectRow()
                                : ValuesCard(card);
                            return IgnorePointer(
                              ignoring: doc.layer.locked,
                              child: ExcludeFocus(
                                excluding: doc.layer.locked,
                                child: Opacity(
                                  opacity: doc.layer.locked ? 0.48 : 1.0,
                                  child: child,
                                ),
                              ),
                            );
                          },
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
    return panel;
  }
}
