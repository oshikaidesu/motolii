import 'dart:ui' show Color;

import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/inspector_state.dart';

/// A linked group that affects the currently inspected member layer via `group_links`.
typedef LinkedByGroup = ({int id, String name, Color color});

/// The layer the Inspector shows, as its caller describes it: its kind and name, and its cards.
/// With no layer selected its kind is [Kind.none], and its cards are whatever the caller shows then.
class InspectedLayer {
  /// Creates the description of the layer an Inspector shows.
  const InspectedLayer({
    required this.kind,
    this.kindWord,
    this.title,
    this.cards,
    this.movable = const [],
    this.moreCards = const [],
    this.cardsOff = const [],
    this.pickedCount = 1,
    this.totalPickedCount = 0,
    this.multiKinds = const [],
    this.activeMultiKind,
    this.locked = false,
    this.hidden = false,
    this.soloDimmed = false,
    this.multiOp = MultiEditOp.delta,
    this.mixed = const {},
    this.linkedByGroups = const [],
  });

  /// The kind of the layer, or [Kind.none] when no layer is selected.
  final Kind kind;

  /// The caller's name for the layer kind where the six kinds have none, such as video, image or solid. Null uses the kind's own name.
  final String? kindWord;

  /// The layer's name, when the caller knows it.
  final String? title;

  /// The caller's cards of values. Each card's params become fields keyed `v_` plus the value name.
  final List<CardDeclaration>? cards;

  /// Titles of the cards that can move up or down (the layer's effects), in the order of their stack.
  final List<String> movable;

  /// Titles of cards the caller could add that are not shown yet.
  final List<String> moreCards;

  /// Titles of the effects that are turned off.
  final List<String> cardsOff;

  /// Number of layers currently targeted by the Inspector (> 1 indicates multi-selection).
  final int pickedCount;

  /// Total layers selected in the workspace before any multi-select kind filter (0 defaults to [pickedCount]).
  final int totalPickedCount;

  /// Kind buckets across a mixed multi-selection (empty unless >= 2 distinct kinds are selected).
  final List<({String kind, int count})> multiKinds;

  /// Active kind filter inside a mixed multi-selection, or null when editing all selected kinds.
  final String? activeMultiKind;

  /// Whether the layer (or an ancestor group) is locked from editing.
  final bool locked;

  /// Whether the layer (or an ancestor group) is hidden on the stage.
  final bool hidden;

  /// Whether another layer's Solo switch currently mutes this layer.
  final bool soloDimmed;

  /// How multi-selected numeric edits apply to peer layers ([MultiEditOp.delta] or [MultiEditOp.set]).
  final MultiEditOp multiOp;

  /// Inspector parameter IDs (e.g. `v_x`) whose values differ across multi-selected layers.
  final Set<String> mixed;

  /// Linked groups affecting this layer via `group_links` (shown on member layers for quick jump/unlink).
  final List<LinkedByGroup> linkedByGroups;
}
