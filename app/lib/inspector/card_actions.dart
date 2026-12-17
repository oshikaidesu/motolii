import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/card_declaration.dart' show CardDeclaration;
import 'package:motolii/inspector/card_meta_row.dart' show CardMetaInfo;
import 'package:motolii/inspector/inspector_state.dart' show MultiEditOp;
import 'package:motolii/skin/panel_style.dart' show PanelStyle;

/// One layer entry offered as an Audio or Layer signal source in the Macros card.
typedef MacroLayerChoice = ({int id, String name, bool hasAudio});

/// Evaluated custom body and chrome metadata supplied by the host for one card.
typedef CardCustomContent = ({
  Widget body,
  Set<String> hiddenParamIds,
  PanelStyle? surface,
  VoidCallback? onSavePreset,
});

/// Builds the inline guide widget rendered inside a card when `?` is toggled.
typedef CardGuideBuilder = Widget Function(
  String cardName,
  CardGuide guide, {
  VoidCallback? onOpenInCode,
});

/// Temporary (agent/session) code backing a card that can be promoted to a shelf.
typedef CardTemporary = ({
  bool isAgent,
  String suggestedName,
  String shelfLabel,
  String Function(String name) saveToShelf,
});

/// One-click repair or example action shown inside a card hint or guide.
typedef CardQuickAction = ({String label, VoidCallback run});

/// Markdown documentation and optional live example + offline translation / ACP rewrite for an Inspector card.
typedef CardGuide = ({
  String markdown,
  String sourceLang,
  String? originalMarkdown,
  String? exampleLabel,
  VoidCallback? onTryExample,
  Future<({String? text, String? error, bool needsModel})> Function(
    String targetLang,
  )?
  onTranslate,
  Future<String?> Function(String targetLang)? onDownloadModel,
  VoidCallback? onRewriteWithAgent,
});

/// Precondition warning or empty-code guidance shown only when a card needs setup.
typedef CardHint = ({String message, List<CardQuickAction> actions});

/// What the buttons and menus on the Inspector's cards do. An action that is null is not offered.
class CardActions {
  /// Creates the actions offered on an Inspector's cards.
  const CardActions({
    this.onCardMove,
    this.onMoreCard,
    this.onAddEffect,
    this.onSum,
    this.onCardReset,
    this.onCardRemove,
    this.canHideCard,
    this.onCardHide,
    this.onAddStroke,
    this.cardEdit,
    this.cardTemporary,
    this.cardGuide,
    this.cardGuideView,
    this.cardOpenGuide,
    this.cardHint,
    this.cardIoSummary,
    this.cardMeta,
    this.cardTagsListenable,
    this.cardOwnTags,
    this.onSetCardTags,
    this.completeCardTags,
    this.cardPreview,
    this.onCardEye,
    this.onCardSave,
    this.onCardInfo,
    this.onCardDuplicate,
    this.onCardCopy,
    this.onCardPaste,
    this.shapeSvg,
    this.fontMeta,
    this.fontAlternates,
    this.fontGlyphs,
    this.textClasses,
    this.hasTextStyleExpr = false,
    this.onTextStyleExpr,
    this.layerChoices,
    this.cardCustomContent,
    this.pickingTarget = false,
    this.onPickTarget,
    this.onSelectTarget,
    this.onReleaseTarget,
    this.onSelectLayer,
    this.onDetachAudio,
    this.detachingAudio,
    this.onUnlock,
    this.onShow,
    this.onMultiOp,
    this.onMultiKindFilter,
    this.onLinkGroup,
    this.onUnlinkGroup,
    this.onPreviewSignals,
    this.onPromoteSignalToJs,
    this.onAddGroupMotionJs,
    this.baseValueOf,
    this.unitReadingOf,
    this.isCardPinned,
    this.onToggleCardPin,
    this.pinnedSource,
    this.foreignPinnedCards,
    this.pinSig = 0,
    this.pickingProp = false,
    this.propPickActive = false,
    this.onTogglePickProp,
    this.onCancelPickProp,
    this.onPickProp,
    this.onExposeToGroup,
    this.isExposedToGroup,
    this.onUnexposeFromGroup,
  });

  /// Moves a card that can move (see [InspectedLayer.movable]) by that many places in its stack.
  final void Function(String title, int by)? onCardMove;

  /// Adds one of the cards that are not shown yet (see [InspectedLayer.moreCards]).
  final void Function(String title)? onMoreCard;

  /// Opens the effect shelf with its search focused (the Add Effect row).
  final VoidCallback? onAddEffect;

  /// Evaluates an arithmetic expression typed into a number field. Returns null if the text is not one.
  final double? Function(String sum)? onSum;

  /// Resets a card's values to their defaults (Reset on the card head).
  final void Function(List<String> names)? onCardReset;

  /// Removes an effect (the bin on the card head). The card's value names are
  /// passed too, because several cards can share a title (e.g. per-instance
  /// Stroke cards): the handler reads the instance id off the names.
  final void Function(String title, List<String> names)? onCardRemove;

  /// True when an optional More card can be hidden again via its card menu.
  final bool Function(String title)? canHideCard;

  /// Hides an optional More card added to the current layer.
  final void Function(String title, List<String> names)? onCardHide;

  /// Adds a stroke slot to the layer (the "+ Stroke" chip in the Add Effect
  /// row). Null when the layer cannot wear extra strokes.
  final VoidCallback? onAddStroke;

  /// What opens a card's code in the Code tab. The card is found by its title and its value names, because two cards
  /// can share a title. Null from the builder means the card has no code, and the row is not shown.
  final VoidCallback? Function(String title, List<String> names)? cardEdit;

  /// Non-null when this card is backed by a temporary (ACP/session) code file not yet
  /// saved to a shelf; exposes badge info and one-click shelf promotion.
  final CardTemporary? Function(String title, List<String> names)?
  cardTemporary;

  /// Inline Markdown guide rendered above a card's sliders when `?` is toggled. Null when no guide exists.
  final CardGuide? Function(String title, List<String> names)? cardGuide;

  /// Builds the inline guide widget when a card's `?` button is toggled.
  final CardGuideBuilder? cardGuideView;

  /// Opens this card's Guide (`README.md` / `meta.yaml` guide) in the Code tab (`Open in Code ↗`). Null when unavailable.
  final VoidCallback? Function(String title, List<String> names)? cardOpenGuide;

  /// Precondition status + one-click repair shown only when the card is currently a no-op.
  final CardHint? Function(String title, List<String> names)? cardHint;

  /// Concise auto-extracted I/O summary of a code card (e.g. `copies → x, y, size`).
  final String Function(String title, List<String> names)? cardIoSummary;

  /// Attribution metadata for a card (from shelf `meta.yaml`), or null when absent.
  final CardMetaInfo? Function(String title)? cardMeta;

  /// Notifies when user tags change so card metadata rows refresh.
  final Listenable? cardTagsListenable;

  /// Returns the user's own tags for a card.
  final Set<String> Function(String title)? cardOwnTags;

  /// Persists the user's own tags for a card.
  final void Function(String title, Iterable<String> tags)? onSetCardTags;

  /// Returns tag completions for a typed prefix.
  final List<String> Function(String query)? completeCardTags;

  /// Optional mini PV preview builder placed in a card's heading (receives
  /// header `hover` so shelf thumbnails play smoothly on hover).
  final Widget Function(bool hover)? Function(String title, List<String> names)?
  cardPreview;

  /// Turns an effect off or on again, keeping its values (the eye on the card head).
  final void Function(String title)? onCardEye;

  /// Saves an effect's values, keys included, as a preset on the shelf.
  final void Function(String title, List<String> names)? onCardSave;

  /// Shows what an effect does, in its author's words.
  final void Function(String title)? onCardInfo;

  /// Adds a copy of an effect after it, with its values.
  final void Function(String title)? onCardDuplicate;

  /// Copies a card's values so they can be pasted onto another layer (Copy on the card head).
  final void Function(List<String> names)? onCardCopy;

  /// Extracts the audio stream of a video layer onto its own audio layer and mutes the video.
  final VoidCallback? onDetachAudio;

  /// Live indicator of whether audio extraction is currently running for this layer.
  final ValueListenable<bool>? detachingAudio;

  /// Pastes the copied card values (Paste on the card head).
  final VoidCallback? onCardPaste;

  /// The SVG path of the selected shape layer's outline at the current time, with all path
  /// operators applied. Empty when the layer is not a drawable shape.
  final String Function()? shapeSvg;

  /// OpenType features (GSUB/GPOS), variable-font axes (fvar), and CPAL/COLR/SVG color info.
  final String Function(String path)? fontMeta;

  /// OpenType GSUB alternate glyphs (`tag\tindex\tgid\tsvg_path` lines) for [words] in [path].
  final String Function(String path, String words)? fontAlternates;

  /// Paginated glyph list (`total\tN\tunencoded\tU` + `gid\thex\tsvg_path`) for [path].
  final String Function(
    String path, {
    int offset,
    int limit,
    bool unencodedOnly,
  })?
  fontGlyphs;

  /// Unicode character classes present in a text string, detected by the engine via ICU4X (`id\tlabel\tname` lines).
  final String Function(String words)? textClasses;

  /// True when the inspected text layer already has a `textStyles()` expression attached.
  final bool hasTextStyleExpr;

  /// Opens an existing `textStyles()` expression in Code, or attaches a fresh one seeded with [activeScope].
  final void Function(String? activeScope)? onTextStyleExpr;

  /// Layers available in the current composition for Audio / Layer signal sources.
  final List<MacroLayerChoice> Function()? layerChoices;

  /// Host-provided custom card body, hidden parameter IDs, and optional faceplate styling, or null for the default grid.
  final CardCustomContent? Function(BuildContext context, CardDeclaration card)?
  cardCustomContent;

  /// True while the Stage is armed to pick a Z-target layer on the next click.
  final bool pickingTarget;

  /// Toggles Stage Z-target pick mode for the inspected camera.
  final VoidCallback? onPickTarget;

  /// Locks the inspected camera onto [targetId] (keeping framing) or releases when null.
  final void Function(int? targetId)? onSelectTarget;

  /// Releases the inspected camera's Z-target without jumping its world framing.
  final VoidCallback? onReleaseTarget;

  /// Selects another layer.
  final void Function(int id)? onSelectLayer;

  /// Unlocks the currently inspected layer (or its locking parent group).
  final VoidCallback? onUnlock;

  /// Makes a hidden inspected layer visible on stage again.
  final VoidCallback? onShow;

  /// Switches multi-select numeric edit mode between relative ([MultiEditOp.delta]) and align/set ([MultiEditOp.set]).
  final ValueChanged<MultiEditOp>? onMultiOp;

  /// Switches the active kind filter inside a mixed multi-selection (`null` resets to All).
  final ValueChanged<String?>? onMultiKindFilter;

  /// Creates a new `Each`-mode Linked Group referencing the currently targeted multi-selected layers.
  final VoidCallback? onLinkGroup;

  /// Removes the inspected member layer from the linked group with the given [groupId].
  final ValueChanged<int>? onUnlinkGroup;

  /// Live-previews a candidate `signals` string on hover without writing to SQLite; null ends preview.
  final void Function(String? previewSignals)? onPreviewSignals;

  /// Promotes the signal line at [lineIndex] into an editable JS `each()` cell and opens it in Code.
  final void Function(int lineIndex, String rawSignals)? onPromoteSignalToJs;

  /// Attaches a fresh Group(Each) JS motion expression cell and opens it in Code.
  final VoidCallback? onAddGroupMotionJs;

  /// Returns the pre-signal Base(t) value in inspector display units when [prop] has an active numeric signal pipe.
  final double? Function(String prop)? baseValueOf;

  /// Returns `(scale, offset)` mapping engine value `v` to display `v * scale + offset` for [prop].
  final (double, double) Function(String prop)? unitReadingOf;

  /// True when the card named [cardName] on the current layer is pinned to the top dock.
  final bool Function(String cardName)? isCardPinned;

  /// Toggles pin state ON/OFF for the card named [cardName] on the current layer.
  final void Function(String cardName)? onToggleCardPin;

  /// Non-null when this card is pinned from another layer and travelling into the current Inspector.
  final ({int layerId, String name, Color color})? pinnedSource;

  /// Pinned cards from other layers travelling into the top dock of the current Inspector.
  final List<Widget> Function()? foreignPinnedCards;

  /// Signature of the active pinned-card list so [InspectorHost] rebuilds when pin state changes.
  final int pinSig;

  /// True while this Group card is armed to pick a property by clicking any numeric field.
  final bool pickingProp;

  /// True across the Inspector while any Group card is waiting for a property click.
  final bool propPickActive;

  /// Toggles Click-to-Pick property linking mode for this Group card.
  final VoidCallback? onTogglePickProp;

  /// Cancels any active Click-to-Pick property linking mode (e.g. on Esc).
  final VoidCallback? onCancelPickProp;

  /// Links a clicked numeric property to the armed Group card as a 1-property modulator row.
  final void Function(
    String prop, {
    double? min,
    double? max,
    bool keepPicking,
  })?
  onPickProp;

  /// Publishes a child property onto its parent group's `Controls` card (`exposed`).
  final void Function(String propName, String label)? onExposeToGroup;

  /// True when [propName] is currently exposed on its parent Group's `Controls` card
  /// (or is itself an exposed `pub_*` slot on a Group's `Controls` card).
  final bool Function(String propName)? isExposedToGroup;

  /// Removes an exposed control mapping from the parent Group (or from this Group's `Controls` card).
  final void Function(String propName)? onUnexposeFromGroup;
}
