// The tool panel's Ease tool: edits the easing between the picked keyframe and the next one (curve, handles, presets, numbers).

import 'package:motolii/workspace/tool_panel/ease/ease_graph_panel.dart';
import 'package:motolii/workspace/tool_panel/ease/ease_stack.dart';
import 'package:motolii/workspace/tool_panel/ease/ease_writer.dart';
import 'package:motolii/workspace/easing/ease.dart';
import 'package:motolii/workspace/easing/ease_stacks.dart';
import 'package:motolii/workspace/easing/ease_text.dart';
import 'package:motolii/skin/window_tokens.dart';

import 'dart:async' show scheduleMicrotask;
import 'dart:math' as math;

import 'package:flutter/services.dart'
    show
        Clipboard,
        ClipboardData,
        HardwareKeyboard,
        KeyDownEvent,
        KeyEvent,
        LogicalKeyboardKey;
import 'package:flutter/widgets.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/storage/project/ease_kept.dart';
import 'package:motolii/widgets/primitives/number_field.dart' show NumberField;
import 'package:motolii/workspace/tool_panel/ease/ease_tool.dart';
import 'package:motolii/workspace/tool_panel/ease/ease_cards.dart';
import 'package:motolii/workspace/tool_panel/ease/ease_ends.dart';
import 'package:motolii/workspace/tool_panel/ease/ease_graph.dart';
import 'package:motolii/workspace/tool_panel/ease/ease_shelf.dart';
import 'package:motolii/workspace/tool_panel/ease/ease_side.dart';
import 'package:motolii/workspace/tool_panel/ease/ease_speed.dart';
import 'package:motolii/workspace/state/ease/ease_reads.dart';
import 'package:motolii/workspace/state/layers/layer_reads.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/document/engine_access.dart'
    show projectOpen;

/// The curve copied in the Ease tool, kept until the app closes. Like Copy Curve in Alight Motion.
Ease? easeCopied;

/// Whether dragging an end of a segment up or down makes the value jump there.
/// When on, a keyframe one frame outside the segment keeps its old value, so the value jumps at the keyframe.
/// When off, only the keyframe's value moves and the neighbouring segment follows. Kept until the app closes.
bool easeJump = true;

/// Whether the graph shows values past 0 and 1. Like Enable Overshoot in Alight Motion. Kept until the app closes.
bool easeOvershoot = false;

/// Whether the Ease graph is in Speed mode (`|f'(u)|`) instead of Value mode. Kept until the app closes.
bool easeSpeedMode = false;

/// Whether Speed mode overlays sibling animated property velocity peaks from the same layer.
bool easeShowSiblings = true;

class EaseToolState extends State<EaseTool> with EaseEnds {
  // What is written to the document, and how far the write has got (ease_writer.dart).
  late final writer = EaseWriter(
    alive: () => mounted,
    rebuild: setState,
    showTrouble: (why) => setState(() => trouble = why),
  );
  // For layered cards, the card the graph shows. Below 0 means the whole stack. Another segment resets it to the first card.
  int _card = 0;
  String _cardOf = '';
  // What a tile dragged over the graph would produce, shown before it is dropped. Like skimming an effect in Final Cut Pro.
  Ease? _held;
  // Preset hovering inside the outer graph/flow DragTarget, and any nested card index currently hovered.
  Ease? _outerHover;
  int? _cardHover;
  // True after the user clicks the empty slot in the card flow: the next pick is added there, like Bitwig's + button.
  bool _adding = false;
  // The shelf is open, and the shelf is built. It stays built until it has slid away.
  bool _shelf = false, _shelfShown = false;
  // lockOvershoot: once the graph shows past 0 and 1 it stays so, until the menu or another card or segment resets it.
  bool _overLocked = false;
  int _cancelSeq = 0;
  bool _cancelledDrag = false;
  bool _previewDown = false;
  Ease? _previewBefore;
  String? _previewSpanId;

  bool _escapeKey(KeyEvent e) {
    if (e is! KeyDownEvent ||
        e.logicalKey != LogicalKeyboardKey.escape ||
        NumberField.asked.value != null) {
      return false;
    }
    if (_previewDown) {
      _previewDown = false;
      _cancelledDrag = true;
      final before = _previewBefore;
      final id = _previewSpanId;
      _previewBefore = null;
      _previewSpanId = null;
      setState(() {
        if (before != null && id != null && _ws != null) {
          (eases[_ws!] ??= {})[id] = before;
        }
        _cancelSeq++;
      });
      return true;
    }
    if (!writer.down &&
        !isPullingEnd &&
        _held == null &&
        _outerHover == null &&
        _cardHover == null) {
      return false;
    }
    writer.down = false;
    _cancelledDrag = true;
    cancelEnd(_ws!);
    writer.giveUp(_ws!);
    setState(() {
      _held = null;
      _outerHover = null;
      _cardHover = null;
      writer.pending = null;
      _cancelSeq++;
    });
    return true;
  }

  // With no keyframe picked, the segment follows the playhead. The panel rebuilds when it enters another segment, not every frame.
  WorkspaceController? _ws;
  String _spanAt = '';
  void _moved() {
    final id = spanId(easeSpan(_ws!));
    if (id != _spanAt && mounted) setState(() => _spanAt = id);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ws = WorkspaceScope.read(context);
    if (ws == _ws) return;
    _ws?.moment.removeListener(_moved);
    _ws = ws..moment.addListener(_moved);
    _spanAt = spanId(easeSpan(ws));
    HardwareKeyboard.instance.removeHandler(_escapeKey);
    HardwareKeyboard.instance.addHandler(_escapeKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_escapeKey);
    if (_ws case final ws? when writer.down || isPullingEnd) {
      writer.down = false;
      cancelEnd(ws);
      ws.live.cancel();
    }
    _ws?.moment.removeListener(_moved);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ws = WorkspaceScope.of(context, {
          WorkspaceAspect.document,
          WorkspaceAspect.picked,
        }),
        span = easeSpan(ws),
        store = eases[ws] ??= {},
        id = spanId(span);
    if (span != null && projectOpen(ws)) {
      final at = keysAt(ws, span);
      final inDocument = at.isEmpty
          ? easingPreset('Linear')
          : heard(
              layerEasingAt(ws, span.layer.id, at.keys.first, at.values.first),
            );
      if (writer.told case final t?
          when !ws.waiting || said(t) == said(inDocument)) {
        writer.told = null;
      }
      var ease = writer.pending ?? writer.told ?? writer.base ?? inDocument;
      if (easeOther(ease) &&
          (ease.drawn == null || ease.drawn!.length <= easeSteps)) {
        // Ensure non-bezier cards always use full-resolution engine curves (never coarse tile samples).
        ease = easeCardFor(ws, said(ease));
      }
      void set(Ease e) {
        if (_cancelledDrag) return;
        setState(() => writer.pending = e);
        writer.down ? writer.live(ws, e) : writer.settle(ws, span);
      }

      return Listener(
        onPointerDown: (_) {
          resetEndCancel();
          _cancelledDrag = false;
          writer.down = true;
        },
        onPointerUp: (_) {
          final cancelled = _cancelledDrag;
          writer.down = false;
          if (!cancelled) writer.settle(ws, span);
          // Clear after pointer-router DragTarget.onAcceptWithDetails finishes in this same pointer-up turn.
          scheduleMicrotask(() => _cancelledDrag = false);
        },
        onPointerCancel: (_) {
          _cancelledDrag = false;
          writer.down = false;
          cancelEnd(ws);
          writer.giveUp(ws);
          setState(() {
            writer.pending = null;
            _cancelSeq++;
          });
        },
        child: _body(ws, span, ease, set),
      );
    }
    // No segment: the panel keeps its own easing, so the user can make and save presets. The document is not changed.
    final own = store[id] ?? easingPreset(projectOpen(ws) ? 'Linear' : 'Ease');
    final shownOwn = easeOther(own) ? easeCardFor(ws, said(own)) : own;
    return Listener(
      onPointerDown: (_) {
        _cancelledDrag = false;
        _previewDown = true;
        _previewBefore = shownOwn;
        _previewSpanId = id;
      },
      onPointerUp: (_) {
        _previewDown = false;
        _cancelledDrag = false;
        _previewBefore = null;
        _previewSpanId = null;
      },
      onPointerCancel: (_) {
        final before = _previewBefore;
        _previewDown = false;
        _cancelledDrag = false;
        _previewBefore = null;
        _previewSpanId = null;
        setState(() {
          if (before != null) store[id] = before;
          _cancelSeq++;
        });
      },
      child: _body(ws, span, shownOwn, (e) {
        if (_cancelledDrag) return;
        setState(() => store[id] = e);
      }),
    );
  }

  // Lays out the panel EasingPanel.kt does: the left column, the graph and the preset thumbnails.
  Widget _body(
    WorkspaceController ws,
    EaseSpan? span,
    Ease ease,
    ValueChanged<Ease> set,
  ) {
    final stack = EaseStack(ease, ws),
        cards = stack.cards,
        pile = _held == null ? cards : EaseStack(_held!, ws).cards;
    if (spanId(span) != _cardOf) {
      (_cardOf = spanId(span), _card = 0, _adding = false, _overLocked = false);
    }
    final at = _card.clamp(0, cards.length - 1),
        card = cards[at],
        laid = cards.length > 1,
        whole = laid && _card < 0;
    void put(Ease e) => set(stack.replaced(at, e));
    final bezier = easeIsBezier(card);
    final overshoot =
        bezier &&
        (easeOvershoot ||
            _overLocked ||
            [card.p1.dy, card.p2.dy].any((y) => y < 0 || y > 1));
    _overLocked = overshoot;
    // Where the beats fall on the selected card. A card that takes the cards above it as input follows their result, not the clock,
    // so a handle placed on a beat line does not miss the beat in the video.
    final grid = ws.beats,
        clock = !whole && at > 0 && easeThrough(card)
            ? easeLaid(cards.sublist(0, at))
            : null;
    final beats = grid == null || span == null
        ? const <double>[]
        : [
            for (final (f, _) in grid.between(span.from + 1, span.to - 1))
              if ((f - span.from) / (span.to - span.from) case final u)
                clock?.at(u).clamp(0.0, 1.0) ?? u,
          ];
    void add(Ease e) {
      _adding = false;
      _card = cards.length;
      set(stack.laidOn(e));
    }

    void over(Ease? e) {
      setState(() => _held = e);
      if (!projectOpen(ws) || span == null) return;
      if (e == null) return writer.giveUp(ws);
      writer.base ??= ease;
      writer.live(ws, e);
    }

    Future<void> paste(void Function(Ease) put) async {
      ClipboardData? words;
      try {
        words = await Clipboard.getData(Clipboard.kTextPlain);
      } catch (_) {
        // The clipboard is unavailable, so fall back to the curve copied inside the app.
      }
      final e = easeFromPaste(ws, words?.text) ?? easeCopied;
      if (e != null) {
        put(e);
      } else {
        ws.notice = 'No curve to paste';
      }
    }

    // reversed(): a Bezier has its handles turned, any other kind is marked as reversed.
    final turned = bezier
        ? card.reversed()
        : Ease(card.kind, card.p1, card.p2, easeTurn(said(card)));
    void overshootSet() {
      setState(() {
        easeOvershoot = !overshoot;
        _overLocked = !overshoot;
      });
      // Turning it off pulls the handles back inside 0 to 1, or the user could not reach them.
      if (overshoot && [card.p1.dy, card.p2.dy].any((y) => y < 0 || y > 1)) {
        put(
          card.withHandles(
            Offset(card.p1.dx, card.p1.dy.clamp(0.0, 1.0)),
            Offset(card.p2.dx, card.p2.dy.clamp(0.0, 1.0)),
          ),
        );
      }
    }

    final siblings = easeSpeedMode && easeShowSiblings
        ? siblingVelocityOverlays(ws, span)
        : const <SiblingVelocity>[];
    final hasSiblings =
        span != null &&
        span.layer.lanes.where((l) => l.at.length >= 2).length >= 2;
    final speedScale = easeSpeedMode ? speedScaleForSpan(ws, span) : null;

    Widget graph(int frame, [double? trial]) => EaseGraph(
      beats: beats,
      ease: whole ? easeLaid(cards) : card,
      onion: _held ?? (laid && !whole ? easeLaid(cards) : null),
      ends: endsOf(ws, span),
      span: span,
      frame: frame,
      moment: span == null ? null : ws.moment,
      onChanged: put,
      jump: easeJump,
      overshoot: overshoot && !whole,
      onEnd: !projectOpen(ws)
          ? null
          : (start, by) => toEnd(ws, span, start, by, done: true),
      onEndMove: !projectOpen(ws)
          ? null
          : (start, by) => toEnd(ws, span, start, by),
      onEndCancel: !projectOpen(ws) ? null : () => cancelEnd(ws),
      endSays: (start, by) => endSays(ws, span, start, by),
      trial: trial,
      cancelSeq: _cancelSeq,
      speedMode: easeSpeedMode,
      siblings: siblings,
      speedScale: speedScale,
    );
    return LayoutBuilder(
      builder: (_, box) {
        // The left column is as wide as its two buttons. The thumbnails are as large as the height (or width) allows for seven and
        // a bit. The graph takes the rest. In a tall pane the thumbnails and cards go under the graph, like a CSS container query.
        final left = Shape.z(34), tall = box.maxHeight > box.maxWidth * 1.1;
        final side =
            (tall
                    ? math.min(
                        box.maxWidth / easeFits(box.maxWidth) - Shape.s(4),
                        (box.maxHeight * .4) / 2 - Shape.s(12),
                      )
                    : math.min(
                        box.maxHeight / easeFits(box.maxHeight) - Shape.s(6),
                        (box.maxWidth * .55 - left) / 2 - Shape.s(12),
                      ))
                .clamp(Shape.z(16), Shape.z(64));
        final column = side + Shape.s(12);
        final leftColumn = SizedBox(
          width: left,
          child: EaseLeft(
            speedMode: easeSpeedMode,
            onToggleSpeed: () => setState(() => easeSpeedMode = !easeSpeedMode),
            showSiblings: easeShowSiblings,
            hasSiblings: hasSiblings,
            onToggleSiblings: () =>
                setState(() => easeShowSiblings = !easeShowSiblings),
            onReverse:
                !whole && card != easingPreset('Linear') && turned != card
                ? () => put(turned)
                : null,
            menu: [
              (
                'copy',
                'Copy Curve',
                () {
                  setState(() => easeCopied = ease);
                  Clipboard.setData(ClipboardData(text: easeText(ease)))
                      .catchError((_) {});
                },
              ),
              // Pastes the curve copied in the app, or a cubic-bezier() or linear() from a web page. See easeFromText.
              ('paste', 'Paste Curve', () => paste(set)),
              if (easeCopied != null &&
                  projectOpen(ws) &&
                  ws.layers.any((l) => l.keys.isNotEmpty))
                (
                  'all',
                  'Paste Curve to All Keyframes',
                  () => paste((e) => writer.onEveryKey(ws, e)),
                ),
              (
                'jump',
                easeJump ? 'Jump On' : 'Jump Off',
                () => setState(() => easeJump = !easeJump),
              ),
            ],
          ),
        );
        void shelf(bool open) => setState(() {
          _shelf = open;
          _shelfShown = _shelfShown || open;
        });
        void keep(int i) {
          final word = said(i < 0 ? easeLaid(cards) : cards[i]);
          if (word != 'Linear') setState(() => easeKeep(word));
        }

        final shapes = DragTarget<int>(
          onWillAcceptWithDetails: (_) {
            shelf(true);
            return true;
          },
          onAcceptWithDetails: (d) => keep(d.data),
          builder: (_, _, _) => EaseShapes(
            ease: whole ? ease : card,
            side: side,
            across: tall,
            shapes: easeRow(easingsWithoutTile(ws)),
            onPick: (e) {
              if (_adding) return add(e);
              if (whole) {
                // With the whole stack selected, the pick replaces the whole stack, as a click replaces a single card.
                _card = 0;
                return set(e);
              }
              put(e);
            },
          ),
        );
        final target = DragTarget<Object>(
          onWillAcceptWithDetails: (d) {
            if (d.data case final Ease e) {
              _outerHover = e;
              if (_cardHover == null) over(stack.laidOn(e));
            }
            return true; // A card from the flow is accepted too, and stays where it is.
          },
          onLeave: (d) {
            if (d is Ease) {
              _outerHover = null;
              _cardHover = null;
              over(null);
            }
          },
          onAcceptWithDetails: (d) {
            _held = null;
            _outerHover = null;
            _cardHover = null;
            if (d.data case final Ease e) {
              _card =
                  cards.length; // The card just added becomes the selected one.
              set(stack.laidOn(e));
            }
          },
          builder: (_, hot, _) => DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              border: hot.isEmpty ? null : WindowTokens.chosen,
            ),
            child: Flex(
              direction: tall ? Axis.vertical : Axis.horizontal,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: EaseGraphPanel(
                    ws: ws,
                    span: span,
                    ease: ease,
                    graph: graph,
                    trouble: trouble,
                    numbersCard: whole ? easeLaid(cards) : card,
                    onChanged: put,
                    overshoot: overshoot,
                    onOvershoot: overshootSet,
                  ),
                ),
                SizedBox(
                  width: tall ? null : column,
                  height: tall ? column : null,
                  child: EaseCards(
                    side: side,
                    across: tall,
                    cards: pile,
                    adding: _adding,
                    onSlot: () => setState(() => _adding = !_adding),
                    now: whole ? -1 : at,
                    whole: pile.length > 1 ? _held ?? easeLaid(cards) : null,
                    onWhole: () => setState(() => _card = -1),
                    onPress: (i) => setState(
                      () => (_card = i, _adding = false, _overLocked = false),
                    ),
                    onOff: (i) => set(stack.without(i)),
                    onMove: (from, to) {
                      _card = to;
                      set(stack.moved(from, to));
                    },
                    onLay: (e, i) {
                      _held = null;
                      _outerHover = null;
                      _cardHover = null;
                      _card = i.clamp(0, cards.length);
                      set(stack.inserted(i, e));
                    },
                    onOver: (e, i) {
                      if (e != null) {
                        _cardHover = i;
                        over(stack.inserted(i, e));
                      } else {
                        if (_cardHover == i) _cardHover = null;
                        over(
                          _outerHover != null
                              ? stack.laidOn(_outerHover!)
                              : null,
                        );
                      }
                    },
                  ),
                ),
              ],
            ),
          ),
        );
        final across = (box.maxWidth * .3 / column).floor().clamp(1, 6),
            wide = across * column;
        final slide = Motion.durOf(context, Motion.spatialDur);
        final slideCurve = Motion.curveOf(context, Motion.spatialCurve);
        return Stack(
          clipBehavior: Clip.hardEdge,
          children: [
            Positioned.fill(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: tall
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Expanded(
                                child: Row(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    leftColumn,
                                    Expanded(child: target),
                                  ],
                                ),
                              ),
                              SizedBox(height: column, child: shapes),
                            ],
                          )
                        : Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              leftColumn,
                              Expanded(child: target),
                              SizedBox(width: column, child: shapes),
                            ],
                          ),
                  ),
                  ClipRect(
                    child: AnimatedContainer(
                      duration: slide,
                      curve: slideCurve,
                      width: _shelf ? wide : 0,
                      // Once the shelf is closed it is no longer built, so it is not rebuilt while the user drags a handle.
                      onEnd: () =>
                          _shelf ? null : setState(() => _shelfShown = false),
                      child: !_shelfShown
                          ? null
                          : OverflowBox(
                              alignment: Alignment.centerLeft,
                              minWidth: wide,
                              maxWidth: wide,
                              child: EaseShelf(
                                now: said(ease),
                                ways: easeOthers(easingsWithoutTile(ws)),
                                columns: across,
                                pitch: side + Shape.s(6),
                                side: side,
                                ws: ws,
                                onKeep: keep,
                                onForget: (e) => setState(
                                  () => easeKeep(said(e), off: true),
                                ),
                                onPick: (e) {
                                  if (_adding) return add(e);
                                  _card = 0; // A preset is a whole easing.
                                  set(e);
                                },
                              ),
                            ),
                    ),
                  ),
                ],
              ),
            ),
            AnimatedPositioned(
              duration: slide,
              curve: slideCurve,
              top: Shape.s(8),
              right: _shelf ? wide : 0,
              child: EaseGrip(
                key: const ValueKey('ease.shelf'),
                open: _shelf,
                onTap: () => shelf(!_shelf),
              ),
            ),
          ],
        );
      },
    );
  }
}
