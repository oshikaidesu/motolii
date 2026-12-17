// Builds CardActions callbacks for InspectorPane, isolating effect, camera, pin, and group-expose wiring.
import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/card_meta_row.dart' show CardMetaInfo;
import 'package:motolii/skin/tokens.dart' show Shape;
import 'package:motolii/storage/shelf/shelf_meta.dart'
    show ShelfMeta, shelfMetaByName;
import 'package:motolii/storage/shelf/shelf_tags.dart' show ShelfTags;
import 'package:motolii/workspace/code/code_guide_view.dart' show CodeGuideView;
import 'package:motolii/workspace/code/effect_code.dart';
import 'package:motolii/workspace/dock/common/shelf_add.dart' show shelfTaken;
import 'package:motolii/workspace/dock/common/tile_moving.dart' show TileMoving;
import 'package:motolii/workspace/inspector_feed/custom_card_body.dart'
    show buildCardCustomContent;
import 'package:motolii/workspace/inspector_feed/detach_audio_state.dart'
    show LayerDetachingListenable, runDetachAudio;
import 'package:motolii/workspace/inspector_feed/panel.dart'
    show
        PinnedCardEntry,
        addNoiseModPropToGroup,
        inspectorPickPropGroupViewKey,
        togglePinnedCard;
import 'package:motolii/workspace/stage/camera_gestures.dart'
    show cameraLockTarget, cameraReleaseTarget;
import 'package:motolii/workspace/state/extensions/custom_panel/custom_panel_service.dart'
    show cardCustomUiOf;
import 'package:motolii/workspace/state/extensions/tiles/effect_code_cards.dart'
    show
        codeOfCard,
        codeSource,
        codeTitleOf,
        isAgentCodeFile,
        isTemporaryCodeFile;
import 'package:motolii/workspace/state/extensions/tiles/effect_put.dart'
    show
        groupMotionExpressionPut,
        hasTextStyleExpression,
        promoteSignalToJs,
        textStyleExpressionPut;
import 'package:motolii/workspace/state/inspector/card_guidance.dart'
    show cardHintOf, cardIoSummaryOf, cardPreviewPathOf;
import 'package:motolii/workspace/state/inspector/inspector_actions.dart';
import 'package:motolii/workspace/state/inspector/inspector_selection.dart'
    show MultiKindBucket, setMultiKindFilter;
import 'package:motolii/workspace/state/inspector/inspector_values_service.dart'
    show
        multiEditOpViewKey,
        previewSignalsOnLayer,
        signalBaseOf,
        syncSignalSchemaFromEngine,
        unitReadingOf;
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/layers/group_links.dart'
    show createLinkedGroup, setLayersLinkedToGroup;
import 'package:motolii/workspace/state/layers/layer_edits.dart'
    show groupBegin, groupEnd, sayWord, setNumber;
import 'package:motolii/workspace/state/layers/layer_reads.dart'
    show layerValue, layerWord;
import 'package:motolii/workspace/state/media/shelf_items.dart'
    show shelfLabelForBucket, shelfPromoteTemporary;
import 'package:motolii/workspace/state/window/panel_layout.dart'
    show StageViewKey;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/workspace.dart' show WorkspaceState;

class InspectorCardActionsInput {
  const InspectorCardActionsInput({
    required this.ws,
    required this.layer,
    required this.selectedLayer,
    required this.own,
    required this.pinnedForeign,
    required this.isMulti,
    required this.isLocked,
    required this.isHidden,
    required this.activeIds,
    required this.buckets,
    required this.pinnedList,
    required this.pickPropGroupId,
    required this.guideFor,
    required this.cachedShelfBucket,
    required this.buildForeignPinnedCard,
  });

  final WorkspaceController ws;
  final Layer? layer;
  final Layer? selectedLayer;
  final bool own;
  final bool pinnedForeign;
  final bool isMulti;
  final bool isLocked;
  final bool isHidden;
  final List<int> activeIds;
  final List<MultiKindBucket> buckets;
  final List<PinnedCardEntry> pinnedList;
  final int? pickPropGroupId;
  final CardGuide? Function(String title, List<String> names) guideFor;
  final String Function(String src) cachedShelfBucket;
  final Widget Function(PinnedCardEntry pin) buildForeignPinnedCard;
}

T? _when<T>(bool cond, T Function() make) => cond ? make() : null;

CardActions buildInspectorCardActions(InspectorCardActionsInput input) {
  syncSignalSchemaFromEngine();
  final ws = input.ws;
  final l = input.layer;
  final targetId = l?.id ?? 0;
  final own = input.own;
  final isMulti = input.isMulti;
  final singleOwn = !isMulti && own;
  final singleOwnLayer = singleOwn && l != null;
  final cam = _buildCameraActions(input);
  final pin = _buildPinAndPickActions(input);
  final expose = _buildExposeCallbacks(input);
  final canDetachAudio =
      singleOwnLayer &&
      l.kind != LayerKind.audio &&
      layerWord(ws, l.id, 'kind') == 'video';
  final isSingleText = !isMulti && l != null && l.kind == LayerKind.text;

  return CardActions(
    onCardMove: _when(
      singleOwn,
      () =>
          (title, by) => moveEffect(ws, targetId, title, by),
    ),
    onSum: (sum) => workOutSum(ws, sum),
    onMoreCard: _when(
      singleOwnLayer,
      () =>
          (title) => askMoreCard(ws, l!.id, title),
    ),
    onAddEffect: _when(
      _canAddEffect(isMulti, own, l),
      () => () {
        ws.front('Effects');
        ws.requests.askDockSearch();
      },
    ),
    onCardRemove: _when(
      !isMulti,
      () =>
          (title, names) => removeCard(ws, targetId, title, names),
    ),
    canHideCard: _when(
      singleOwnLayer,
      () =>
          (title) => isMoreCardAsked(ws, l!.id, title),
    ),
    onCardHide: _when(
      singleOwnLayer,
      () =>
          (title, names) => hideMoreCard(ws, l!.id, title, names),
    ),
    onAddStroke: _when(
      !isMulti && l != null && l.kind.canStroke,
      () =>
          () => addStroke(ws, l!.id),
    ),
    cardEdit: (title, names) =>
        EffectCode.ofCard(ws, targetId, title, names) == null
        ? null
        : () => EffectCode.show(ws, title, tab: 'code'),
    cardTemporary: _when(
      !isMulti && l != null,
      () =>
          (title, names) => _buildTemporaryInfo(input, l!.id, title, names),
    ),
    cardGuide: input.guideFor,
    cardGuideView: (cardName, guide, {onOpenInCode}) => CodeGuideView(
      cardName: cardName,
      guide: guide,
      compact: true,
      onOpenInCode: onOpenInCode,
    ),
    cardOpenGuide: (title, names) => input.guideFor(title, names) == null
        ? null
        : () => EffectCode.show(ws, title, tab: 'guide'),
    cardHint: (title, names) => cardHintOf(ws, targetId, title, names),
    cardIoSummary: (title, names) =>
        cardIoSummaryOf(ws, targetId, title, names),
    cardMeta: (title) => _cardMetaOf(shelfMetaByName(title)),
    cardTagsListenable: ShelfTags.shared,
    cardOwnTags: (title) => ShelfTags.shared.ownOf('Effects', title),
    onSetCardTags: (title, tags) =>
        ShelfTags.shared.setOwn('Effects', title, tags),
    completeCardTags: (query) => ShelfTags.shared.completing('Effects', query),
    cardPreview: (title, names) =>
        _buildCardPreview(ws, targetId, title, names),
    onCardEye: _when(
      !isMulti,
      () =>
          (title) => toggleEffect(ws, targetId, title),
    ),
    onCardDuplicate: _when(
      !isMulti,
      () =>
          (title) => duplicateEffect(ws, targetId, title),
    ),
    onCardInfo: (title) => _showCardInfo(ws, title),
    onCardSave: _when(
      !isMulti && l != null,
      () =>
          (title, names) => keepCardPreset(ws, l!.id, title, names),
    ),
    onCardReset: _when(
      own,
      () =>
          (names) => resetCardValues(ws, targetId, names),
    ),
    onCardCopy: _when(
      singleOwn,
      () =>
          (names) => copyCardValues(
            ws,
            targetId,
            names,
            WorkspaceState.clipboard('card'),
          ),
    ),
    onCardPaste: _when(
      singleOwn,
      () =>
          () => pasteCardValues(ws, targetId, WorkspaceState.clipboard('card')),
    ),
    shapeSvg: _when(
      l != null,
      () =>
          () => shapeSvgOf(ws, l!.id),
    ),
    fontMeta: (path) => fontMetaOf(ws, path),
    fontAlternates: (path, words) => fontAlternatesOf(ws, path, words),
    fontGlyphs:
        (path, {int offset = 0, int limit = 64, bool unencodedOnly = false}) =>
            fontGlyphsOf(
              ws,
              path,
              offset: offset,
              limit: limit,
              unencodedOnly: unencodedOnly,
            ),
    textClasses: (words) => textClassesOf(ws, words),
    hasTextStyleExpr: isSingleText && hasTextStyleExpression(ws, l.id),
    onTextStyleExpr: _when(
      isSingleText && own,
      () =>
          (scope) => textStyleExpressionPut(ws, activeScope: scope),
    ),
    layerChoices: _when(
      l != null,
      () =>
          () => _layerChoicesOf(ws, l!.id),
    ),
    cardCustomContent: (context, card) {
      final ui = cardCustomUiOf(ws, targetId, card.name, [
        for (final p in card.params) p.id,
      ]);
      return ui == null ? null : buildCardCustomContent(context, card, ui);
    },
    pickingTarget: cam.pickingTarget,
    onPickTarget: cam.onPickTarget,
    onSelectTarget: cam.onSelectTarget,
    onReleaseTarget: cam.onReleaseTarget,
    onSelectLayer: (id) => ws.select(id),
    onDetachAudio: _when(
      canDetachAudio,
      () =>
          () => unawaited(runDetachAudio(ws, l!.id)),
    ),
    detachingAudio: _when<ValueListenable<bool>>(
      canDetachAudio,
      () => LayerDetachingListenable(l!.id),
    ),
    onUnlock: _when(
      own && l != null && input.isLocked,
      () =>
          () => unlockLayers(ws, isMulti ? input.activeIds : [l!.id]),
    ),
    onShow: _when(
      own && l != null && input.isHidden,
      () =>
          () => showLayers(ws, isMulti ? input.activeIds : [l!.id]),
    ),
    onMultiOp: _when(
      isMulti,
      () =>
          (op) => ws.setView(multiEditOpViewKey, op.name),
    ),
    onMultiKindFilter: _when(
      own && input.buckets.length >= 2,
      () =>
          (kind) => setMultiKindFilter(ws, kind),
    ),
    onLinkGroup: _when(
      own && isMulti && input.activeIds.length >= 2,
      () =>
          () => createLinkedGroup(ws, input.activeIds),
    ),
    onUnlinkGroup: _when(
      singleOwnLayer,
      () =>
          (groupId) => _unlinkGroup(ws, groupId, l!.id),
    ),
    onPreviewSignals: pin.onPreviewSignals,
    onPromoteSignalToJs: _when(
      singleOwnLayer,
      () =>
          (idx, raw) => promoteSignalToJs(ws, idx, raw),
    ),
    onAddGroupMotionJs: _when(
      singleOwnLayer && l.kind == LayerKind.group,
      () =>
          () => groupMotionExpressionPut(ws),
    ),
    baseValueOf: pin.baseValueOf,
    unitReadingOf: pin.unitReadingOf,
    isCardPinned: pin.isCardPinned,
    onToggleCardPin: pin.onToggleCardPin,
    pinnedSource: pin.pinnedSource,
    pinSig: pin.pinSig,
    foreignPinnedCards: pin.foreignPinnedCards,
    pickingProp: pin.pickingProp,
    propPickActive: pin.propPickActive,
    onTogglePickProp: pin.onTogglePickProp,
    onCancelPickProp: pin.onCancelPickProp,
    onPickProp: pin.onPickProp,
    onExposeToGroup: expose.onExpose,
    isExposedToGroup: expose.isExposed,
    onUnexposeFromGroup: expose.onUnexpose,
  );
}

({
  bool pickingTarget,
  VoidCallback? onPickTarget,
  void Function(int? targetId)? onSelectTarget,
  VoidCallback? onReleaseTarget,
})
_buildCameraActions(InspectorCardActionsInput input) {
  final ws = input.ws;
  final l = input.layer;
  if (input.isMulti || l == null || l.kind != LayerKind.camera) {
    return (
      pickingTarget: false,
      onPickTarget: null,
      onSelectTarget: null,
      onReleaseTarget: null,
    );
  }
  return (
    pickingTarget: ws.viewOf(StageViewKey.pickTarget, false),
    onPickTarget: () => ws.setView(
      StageViewKey.pickTarget,
      !ws.viewOf(StageViewKey.pickTarget, false),
    ),
    onSelectTarget: (targetId) => _selectCameraTarget(ws, l.id, targetId),
    onReleaseTarget: () => cameraReleaseTarget(ws, l.id),
  );
}

({
  void Function(String? preview)? onPreviewSignals,
  double? Function(String prop)? baseValueOf,
  (double, double) Function(String prop)? unitReadingOf,
  bool Function(String cardName)? isCardPinned,
  void Function(String cardName)? onToggleCardPin,
  ({int layerId, String name, Color color})? pinnedSource,
  int pinSig,
  List<Widget> Function()? foreignPinnedCards,
  bool pickingProp,
  bool propPickActive,
  VoidCallback? onTogglePickProp,
  VoidCallback? onCancelPickProp,
  void Function(String prop, {double? min, double? max, bool keepPicking})?
  onPickProp,
})
_buildPinAndPickActions(InspectorCardActionsInput input) {
  final ws = input.ws;
  final l = input.layer;
  final canPinOrPick = (input.own || input.pinnedForeign) && l != null;
  final pickId = input.pickPropGroupId;
  return (
    onPreviewSignals: _when(
      canPinOrPick,
      () =>
          (preview) => previewSignalsOnLayer(ws, l!.id, preview),
    ),
    baseValueOf: _when(
      l != null,
      () =>
          (prop) => signalBaseOf(ws, l!.id, prop),
    ),
    unitReadingOf: _when(
      l != null,
      () =>
          (prop) => unitReadingOf(ws, l!.id, prop),
    ),
    isCardPinned: _when(
      l != null,
      () =>
          (name) => input.pinnedList.contains((layerId: l!.id, cardName: name)),
    ),
    onToggleCardPin: _when(
      canPinOrPick,
      () =>
          (name) =>
              togglePinnedCard(ws, l!.id, name, selected: input.selectedLayer),
    ),
    pinnedSource: input.pinnedForeign && l != null
        ? (layerId: l.id, name: l.name, color: l.tone)
        : null,
    pinSig: Object.hash(
      Object.hashAll(input.pinnedList),
      input.pinnedList.length,
    ),
    foreignPinnedCards: _when(
      input.own,
      () =>
          () => [
            for (final pin in input.pinnedList)
              if (pin.layerId != l?.id) input.buildForeignPinnedCard(pin),
          ],
    ),
    pickingProp: l != null && pickId == l.id,
    propPickActive: pickId != null,
    onTogglePickProp: _when(
      canPinOrPick,
      () =>
          () => ws.setView(
            inspectorPickPropGroupViewKey,
            pickId == l!.id ? null : l.id,
          ),
    ),
    onCancelPickProp: _when(
      pickId != null,
      () =>
          () => ws.setView(inspectorPickPropGroupViewKey, null),
    ),
    onPickProp: _when(
      pickId != null,
      () =>
          (prop, {min, max, keepPicking = false}) => _handlePickProp(
            ws,
            pickId!,
            prop,
            min: min,
            max: max,
            keepPicking: keepPicking,
          ),
    ),
  );
}

bool _canAddEffect(bool isMulti, bool own, Layer? l) =>
    !isMulti &&
    own &&
    (l == null || (l.kind != LayerKind.audio && l.kind != LayerKind.light));

void _showCardInfo(WorkspaceController ws, String title) {
  final about = aboutEffect(ws, title);
  ws.notice = about.isEmpty ? '$title: no description' : '$title: $about';
}

Widget Function(bool hover)? _buildCardPreview(
  WorkspaceController ws,
  int targetId,
  String title,
  List<String> names,
) {
  final pic = cardPreviewPathOf(ws, targetId, title, names);
  if (pic == null) return null;
  return (hover) => ClipRRect(
    borderRadius: Shape.round(3),
    child: SizedBox(
      width: Shape.z(18),
      height: Shape.z(18),
      child: TileMoving(pic, playing: hover),
    ),
  );
}

CardTemporary? _buildTemporaryInfo(
  InspectorCardActionsInput input,
  int layerId,
  String title,
  List<String> names,
) {
  final ws = input.ws;
  final info = codeOfCard(ws, layerId, title, names);
  if (info == null || !isTemporaryCodeFile(info.word)) return null;
  final src = codeSource(info.word);
  final bucket = input.cachedShelfBucket(src);
  final suggested = title == 'Script' ? codeTitleOf(info.word) : title;
  return (
    isAgent: isAgentCodeFile(info.word),
    suggestedName: suggested,
    shelfLabel: shelfLabelForBucket(bucket),
    saveToShelf: (name) => shelfPromoteTemporary(
      ws,
      layerId,
      info.word,
      info.slot,
      src,
      name,
      shelfTaken(ws, expression: bucket != 'effects'),
    ),
  );
}

List<MacroLayerChoice> _layerChoicesOf(WorkspaceController ws, int selfId) => [
  for (final other in ws.layers)
    if (other.id != selfId)
      (
        id: other.id,
        name: other.name,
        hasAudio:
            other.kind == LayerKind.audio ||
            layerWord(ws, other.id, 'kind') == 'video',
      ),
];

void _selectCameraTarget(WorkspaceController ws, int camId, int? targetId) {
  if (ws.viewOf(StageViewKey.pickTarget, false)) {
    ws.setView(StageViewKey.pickTarget, false);
  }
  if (targetId == null || targetId <= 0) {
    cameraReleaseTarget(ws, camId);
  } else {
    cameraLockTarget(ws, camId, targetId, keepFraming: true);
  }
}

void _unlinkGroup(WorkspaceController ws, int groupId, int memberId) {
  setLayersLinkedToGroup(
    ws,
    groupId: groupId,
    memberIds: [memberId],
    linked: false,
    groupName: ws.layers.where((g) => g.id == groupId).firstOrNull?.name,
  );
}

void _handlePickProp(
  WorkspaceController ws,
  int pickPropGroupId,
  String prop, {
  double? min,
  double? max,
  required bool keepPicking,
}) {
  addNoiseModPropToGroup(ws, pickPropGroupId, prop: prop, min: min, max: max);
  if (!keepPicking) {
    ws.setView(inspectorPickPropGroupViewKey, null);
  }
}

({
  void Function(String propName, String label)? onExpose,
  bool Function(String propName)? isExposed,
  void Function(String propName)? onUnexpose,
})
_buildExposeCallbacks(InspectorCardActionsInput input) {
  final l = input.layer;
  if (input.isMulti || !(input.own || input.pinnedForeign) || l == null) {
    return (onExpose: null, isExposed: null, onUnexpose: null);
  }
  final ws = input.ws;
  final parentGroup = _parentGroupOf(ws, l);
  return (
    onExpose: parentGroup == null
        ? null
        : (propName, label) =>
              _exposePropToGroup(ws, l, parentGroup, propName, label),
    isExposed: (propName) => _isPropExposed(ws, l, parentGroup, propName),
    onUnexpose: (propName) => _unexposeProp(ws, l, parentGroup, propName),
  );
}

Layer? _parentGroupOf(WorkspaceController ws, Layer l) {
  if ((l.parent ?? 0) <= 0) return null;
  final parent = ws.layers.where((p) => p.id == l.parent).firstOrNull;
  return parent != null && parent.kind == LayerKind.group ? parent : null;
}

void _exposePropToGroup(
  WorkspaceController ws,
  Layer l,
  Layer parentLayer,
  String propName,
  String label,
) {
  final parentId = parentLayer.id;
  final safeProp = propName.replaceAll(RegExp(r'[^A-Za-z0-9_]'), '_');
  final cur = layerWord(ws, parentId, 'exposed').trim();
  final slotKey =
      _findExposedSlot(cur, l.id, propName) ?? 'pub_${l.id}_$safeProp';
  final lines = [
    for (final line in cur.split('\n'))
      if (line.trim().isNotEmpty &&
          !line.trim().startsWith('$slotKey ') &&
          !_exposedLineMatches(line, l.id, propName))
        line.trim(),
    '$slotKey ${l.id} $propName $label',
  ];
  groupBegin(ws);
  sayWord(ws, parentId, 'exposed', lines.join('\n'));
  final fps = ws.composition.frameRate > 0
      ? ws.composition.frameRate.toDouble()
      : 60.0;
  final curVal = layerValue(ws, l.id, propName, ws.frame / fps);
  if (curVal != null) {
    setNumber(ws, parentId, slotKey, curVal);
  } else {
    final curWord = layerWord(ws, l.id, propName);
    if (curWord.isNotEmpty) sayWord(ws, parentId, slotKey, curWord);
  }
  ws.after(groupEnd(ws), (done, _) {
    if (done) ws.notice = 'Exposed $label to ${parentLayer.name}';
  });
}

bool _isPropExposed(
  WorkspaceController ws,
  Layer l,
  Layer? parentGroup,
  String propName,
) {
  if (l.kind == LayerKind.group && propName.startsWith('pub_')) {
    final cur = layerWord(ws, l.id, 'exposed');
    return cur.split('\n').any((line) => line.trim().startsWith('$propName '));
  }
  if (parentGroup == null) return false;
  return _findExposedSlot(
        layerWord(ws, parentGroup.id, 'exposed'),
        l.id,
        propName,
      ) !=
      null;
}

void _unexposeProp(
  WorkspaceController ws,
  Layer l,
  Layer? parentGroup,
  String propName,
) {
  int? groupId;
  String? slotKey;
  if (l.kind == LayerKind.group && propName.startsWith('pub_')) {
    groupId = l.id;
    slotKey = propName;
  } else if (parentGroup != null) {
    groupId = parentGroup.id;
    slotKey = _findExposedSlot(
      layerWord(ws, parentGroup.id, 'exposed'),
      l.id,
      propName,
    );
  }
  if (groupId == null || slotKey == null) return;
  final cur = layerWord(ws, groupId, 'exposed').trim();
  final kept = [
    for (final line in cur.split('\n'))
      if (line.trim().isNotEmpty && !line.trim().startsWith('$slotKey '))
        line.trim(),
  ];
  groupBegin(ws);
  sayWord(ws, groupId, 'exposed', kept.join('\n'));
  ws.after(groupEnd(ws), (done, _) {
    if (done) ws.notice = 'Removed exposed control';
  });
}

CardMetaInfo? _cardMetaOf(ShelfMeta? m) => m == null
    ? null
    : CardMetaInfo(
        author: m.author,
        license: m.license,
        source: m.source,
        origin: m.origin,
      );

bool _exposedLineMatches(String line, int childId, String propName) {
  final parts = line.trim().split(RegExp(r'\s+'));
  if (parts.length < 3) return false;
  return int.tryParse(parts[1]) == childId && parts[2] == propName;
}

String? _findExposedSlot(String raw, int childId, String propName) {
  for (final line in raw.split('\n')) {
    final parts = line.trim().split(RegExp(r'\s+'));
    if (parts.length < 3) continue;
    if (int.tryParse(parts[1]) == childId && parts[2] == propName) {
      return parts[0];
    }
  }
  return null;
}
