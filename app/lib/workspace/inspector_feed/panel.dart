// Layer 2 (Workspace Feed Adapter): listens to WorkspaceController and feeds snapshots, live numbers, and callbacks into InspectorHost / InspectorPanel.
import 'dart:async';
import 'dart:developer' show Timeline;

import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/card_meta_row.dart' show CardMetaInfo;
import 'package:motolii/inspector/host_cards.dart';
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_host.dart';
import 'package:motolii/inspector/inspector_panel.dart';
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/values_card.dart';
import 'package:motolii/skin/tokens.dart' show Shape;
import 'package:motolii/storage/disk.dart' show modifiedOf;
import 'package:motolii/widgets/text_gestures.dart'
    show textClassPicked, wordsPicked;
import 'package:motolii/workspace/code/code_guide_view.dart' show CodeGuideView;
import 'package:motolii/workspace/inspector_feed/cards.dart';
import 'package:motolii/workspace/inspector_feed/custom_card_body.dart'
    show buildCardCustomContent;
import 'package:motolii/workspace/inspector_feed/detach_audio_state.dart'
    show LayerDetachingListenable, runDetachAudio;
import 'package:motolii/workspace/inspector_feed/keyframe_marks.dart';
import 'package:motolii/workspace/inspector_feed/relation_stack.dart';
import 'package:motolii/workspace/inspector_feed/values.dart';
import 'package:motolii/workspace/shelf/effect_code.dart';
import 'package:motolii/workspace/shelf/tile_moving.dart' show TileMoving;
import 'package:motolii/workspace/shelf/shelf_add.dart' show shelfTaken;
import 'package:motolii/workspace/state/media/shelf_items.dart'
    show shelfBucketForCode, shelfLabelForBucket, shelfPromoteTemporary;
import 'package:motolii/workspace/stage/camera_gestures.dart'
    show cameraReleaseTarget;
import 'package:motolii/workspace/state/extensions/custom_panel/custom_panel_service.dart'
    show cardCustomUiOf;
import 'package:motolii/workspace/state/document/command_writes.dart'
    show alignPicked;
import 'package:motolii/workspace/state/document/engine_access.dart';
import 'package:motolii/workspace/state/inspector/card_guidance.dart'
    show cardGuideOf, cardHintOf, cardIoSummaryOf, cardPreviewPathOf;
import 'package:motolii/workspace/state/inspector/inspector_actions.dart';
import 'package:motolii/workspace/state/inspector/inspector_reads.dart';
import 'package:motolii/workspace/state/inspector/inspector_values_service.dart';
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/layers/layer_edits.dart'
    show groupBegin, groupEnd, soundLayer;
import 'package:motolii/workspace/state/layers/layer_reads.dart' show layerWord;
import 'package:motolii/workspace/state/extensions/tiles/effect_code_cards.dart'
    show
        codeOfCard,
        codeSource,
        codeTitleOf,
        isAgentCodeFile,
        isTemporaryCodeFile;
import 'package:motolii/workspace/state/extensions/tiles/effect_put.dart'
    show hasTextStyleExpression, textStyleExpressionPut;
import 'package:motolii/storage/shelf/shelf_disk.dart' show readTextIfThere;
import 'package:motolii/storage/shelf/shelf_meta.dart'
    show ShelfMeta, shelfMetaByName;
import 'package:motolii/storage/shelf/shelf_tags.dart' show ShelfTags;
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/row_flags.dart';
import 'package:motolii/workspace/workspace.dart';

/// Returns true when a document change only mutated numeric, non-structural
/// fields on [selectedLayerId] so the Inspector can push live numbers to
/// individual watching fields instead of rebuilding the whole panel tree.
bool isNumericOnlyInspectorDiff({
  required bool hasOpenProject,
  required bool layersChanged,
  required int? selectedLayerId,
  required String cardsSignature,
  required String? previousCardsSignature,
  required Iterable<(int layerId, String propName)> changedValues,
  required Set<String> shapingNames,
  required bool Function(String propName) hasNumericRange,
  required bool Function(String propName) isLayerReference,
  required bool Function(String propName) isColourPart,
  bool disableFastPath = false,
}) {
  if (!hasOpenProject ||
      layersChanged ||
      selectedLayerId == null ||
      disableFastPath) {
    return false;
  }
  if (cardsSignature != previousCardsSignature) return false;
  for (final (thing, name) in changedValues) {
    if (name == 'name' ||
        name == 'lock' ||
        name == 'visible' ||
        name == 'solo') {
      return false;
    }
    if (thing == selectedLayerId &&
        (shapingNames.contains(name) ||
            !hasNumericRange(name) ||
            isLayerReference(name) ||
            isColourPart(name))) {
      return false;
    }
  }
  return true;
}

/// The Inspector of the lab, fed by the workspace's selection; its panel links open the dock's shelves or the tool panel.
class InspectorPane extends StatefulWidget {
  const InspectorPane({super.key, this.layer, this.only}); // (no layer: the Inspector; a layer and the titles of its cards: LayerCards)
  final int? layer;
  final List<String>? only;
  @override
  State<InspectorPane> createState() => _InspectorPanelState();
}

class _InspectorPanelState extends State<InspectorPane> {
  // (the inspector follows only what it shows: the document, what is picked, Animate, and the moment only while what is
  //  picked has keys; played, a thing with no keys shows the same numbers, so it is not built again each picture)
  WorkspaceController? _ws;
  Object? _projectToken;
  final _cardCache = InspectorCardCache();
  final _panelMemory = InspectorPanelMemory();
  final _tempBucketCache = <String, (int, String)>{};
  int? _id(WorkspaceController ws) => widget.layer ?? ws.selected;
  Layer? _layerOf(WorkspaceController ws) => widget.layer == null
      ? ws.layer
      : ws.layers.where((x) => x.id == widget.layer).firstOrNull;
  Object? _seen;
  (int, bool)? _stageKeyed;
  bool _keyed(WorkspaceController ws) {
    final l = _layerOf(ws);
    if (l != null) {
      return l.keys.isNotEmpty ||
          layerWord(ws, l.id, 'signals').isNotEmpty ||
          layerWord(ws, l.id, 'script').isNotEmpty;
    }
    if (!projectOpen(ws)) return true;
    if (_stageKeyed?.$1 != ws.rev) {
      _stageKeyed = (
        ws.rev,
        stageHasKeys(ws),
      ); // (the stage's: once a document)
    }
    return _stageKeyed!.$2;
  }

  // (the moment alone moved: the values and key marks told to the inspector as it stands; anything else: built again)
  final _live =
      ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>((
        const {},
        const {},
      ));
  int? _frame;
  String? _cards; // (the picked thing's cards, titles and values, as last read)
  Object _now(WorkspaceController ws) => (
    ws.rev,
    _id(ws),
    ws.many.length,
    ws.animating,
    ws.on[WorkspaceAspect.view]!.value,
  );

  // Fast path: when only numeric, non-structural values changed, push live updates directly to watching fields.
  bool _onlyNumbers(WorkspaceController ws) {
    final c = ws.lastChange, t = _id(ws);
    if (!projectOpen(ws) ||
        c == null ||
        c.layers ||
        t == null ||
        const bool.fromEnvironment('NOPOUR')) {
      return false;
    }
    final prevCards = _cards;
    final cards = '${layerCardsOf(ws, t)}';
    if (cards != prevCards) _cards = cards;
    return isNumericOnlyInspectorDiff(
      hasOpenProject: true,
      layersChanged: false,
      selectedLayerId: t,
      cardsSignature: cards,
      previousCardsSignature: prevCards,
      changedValues: c.values,
      shapingNames: shapingNamesOf(ws),
      hasNumericRange: (name) => layerRangeOf(ws, t, name) != null,
      isLayerReference: (name) => shownFactOf(ws, name)?.look == 'thing',
      isColourPart: (name) => isColourPartOf(ws, name),
    );
  }

  static const _hears = [
    WorkspaceAspect.document,
    WorkspaceAspect.picked,
    WorkspaceAspect.animating,
    WorkspaceAspect.view,
  ]; // (what the inspector shows: the picked thing's cards, Animate all)
  void _changed() => Timeline.timeSync(
    'inspector at a moment',
    _changedNow,
  ); // (named in Flutter's timeline)
  void _changedNow() {
    final ws = _ws!, now = _now(ws), was = _seen;
    if (now != _seen) {
      _seen = now;
      _frame = ws.frame;
      if (was is (int, int?, int, bool, int) && was.$2 != _id(ws)) {
        _cards = null;
        // Drop any text range or character-class scope from the previous layer.
        wordsPicked.value = null;
        textClassPicked.value = null;
      }
      if (was is (int, int?, int, bool, int) &&
          was.$2 == _id(ws) &&
          was.$3 == ws.many.length &&
          was.$4 == ws.animating &&
          was.$5 == ws.on[WorkspaceAspect.view]!.value &&
          _onlyNumbers(ws)) {
        _tellLive(ws);
        return;
      }
      if (mounted) setState(() {});
    } else if (ws.frame != _frame) {
      _frame = ws.frame;
      if (!_keyed(ws)) return;
      _tellLive(ws);
      _settle?.cancel();
      _settle = Timer(
        const Duration(milliseconds: 150),
        () => mounted ? setState(() {}) : null,
      ); // (the moment at rest: built once, whatever does not watch its own number shows it too)
    }
  }

  // Tells the fields that show them the picked layer's transform and key marks as they are now; nothing is built again.
  void _tellLive(WorkspaceController ws) {
    _live.value = (
      WorkspaceController.timed(
        'transform',
        () => layerTransform(ws, _layerOf(ws)?.id),
      ),
      WorkspaceController.timed(
        'key marks',
        () => keyframeMarks(ws, _layerOf(ws)?.id),
      ),
    );
  }

  Timer? _settle;
  // The ticket of the end of the step the inspector last told (together).
  int _stepEnd = 0;

  // (the engine showed something new while the document and the pick stayed (a hand carrying on the stage, a relation
  //  at a moment): the numbers told to the fields that show them; nothing built again)
  void _seenNow() {
    final ws = _ws!;
    if (_now(ws) != _seen || _id(ws) == null || ws.playing) {
      return; // (played: the moment's own reading above)
    }
    _tellLive(ws);
  }

  // (the panel itself, made once a size: a new one each build would build its whole tree again, whatever changed)
  (Size, InspectorPanel)? _panel;
  InspectorPanel _panelOf(BoxConstraints box, WorkspaceController ws) {
    final size = Size(box.maxWidth, box.maxHeight);
    if (_panel?.$1 != size) {
      _panel = (
        size,
        InspectorPanel(
          width: box.maxWidth,
          height: box.maxHeight,
          memory: _panelMemory,
          searchFocusRequest: ws.requests.dockSearchAsked,
          isSearchFocusAwaited: () => ws.requests.dockSearchAwaited,
        ),
      );
    }
    return _panel!.$2;
  }

  /// Caches shelf-bucket classification for temporary effect files by (path, mtime)
  /// so edited temporary `.js` files reclassify cleanly without disk reads on every build.
  String _cachedShelfBucket(String src) {
    final stamp = modifiedOf(src)?.microsecondsSinceEpoch ?? 0;
    final hit = _tempBucketCache[src];
    if (hit != null && hit.$1 == stamp) return hit.$2;
    final bucket = shelfBucketForCode(src, readTextIfThere(src) ?? '');
    if (_tempBucketCache.length >= 64) {
      _tempBucketCache.remove(_tempBucketCache.keys.first);
    }
    _tempBucketCache[src] = (stamp, bucket);
    return bucket;
  }

  void _resetProjectCaches(Object? nextProject) {
    _projectToken = nextProject;
    _cardCache.clear();
    _panelMemory.clear();
    _tempBucketCache.clear();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ws = WorkspaceScope.of(context, const {WorkspaceAspect.view});
    if (ws != _ws) {
      for (final a in _hears) {
        _ws?.on[a]!.removeListener(_changed);
        ws.on[a]!.addListener(_changed);
      }
      _ws?.moment.removeListener(_changed);
      _ws?.seen.removeListener(_seenNow);
      _ws = ws;
      _panel = null;
      _resetProjectCaches(openProjectToken(ws));
      ws.moment.addListener(
        _changed,
      ); // (the playhead too: the inspector's numbers are at the moment)
      ws.seen.addListener(_seenNow);
      _seen = _now(ws);
      _frame = ws.frame;
    }
  }

  @override
  void dispose() {
    for (final a in _hears) {
      _ws?.on[a]!.removeListener(_changed);
    }
    _ws?.moment.removeListener(_changed);
    _ws?.seen.removeListener(_seenNow);
    _settle?.cancel();
    _cardCache.dispose();
    _panelMemory.clear();
    _tempBucketCache.clear();
    _live.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ws = WorkspaceScope.of(context, const {WorkspaceAspect.view}),
        l = _layerOf(ws),
        k = _kindOf(l),
        own = widget.only == null;
    final project = openProjectToken(ws);
    if (!identical(_projectToken, project)) {
      _resetProjectCaches(project);
    }
    if (!projectOpen(ws)) {
      return const SizedBox.shrink();
    }
    if (!own && l == null) {
      return const SizedBox.shrink(); // (never the stage's cards)
    }
    // Avoid running disk/YAML guide resolution twice per card (cardGuide + cardOpenGuide) within one build.
    final guideCache = <String, CardGuide?>{};
    CardGuide? guideFor(String title, List<String> names) =>
        guideCache.putIfAbsent(
          '$title\x00${names.join('\x1f')}',
          () => cardGuideOf(ws, l?.id ?? 0, title, names),
        );
    final flags = RowFlags(ws);
    final isLocked = l != null && flags.isEffectivelyLocked(l.id);
    final isHidden =
        l != null &&
        l.kind != LayerKind.audio &&
        flags.isEffectivelyHidden(l.id);
    final isSoloDimmed =
        l != null && flags.anySolo && !flags.isEffectivelySolo(l.id);
    // Key by (kind, layer id) so switching layers of the same kind resets InspectorHost and its subtree state.
    Widget host(Widget child) {
      var inBatch = false;
      var grouped = false;
      void ensureGroup() {
        if (inBatch && !grouped) {
          groupBegin(ws);
          grouped = true;
        }
      }

      return InspectorHost(
        key: ValueKey((k, l?.id)),
        layer: InspectedLayer(
          kind: k,
          kindWord: _kindWord(ws, l?.id),
          cards: WorkspaceController.timed('value cards', () {
            final all = valueCards(
              ws,
              l?.id,
              cache: _cardCache,
            )?.where((c) => own || widget.only!.contains(c.name)).toList();
            if (all == null) return null;
            return [
              ...all.where((c) => hostCards.containsKey(c.name)),
              ...all.where((c) => !hostCards.containsKey(c.name)),
            ];
          }),
          title: l?.name,
          movable: !own || l == null
              ? const []
              : effectTitles(ws, l.id), // (its effects, up or down their stack)
          moreCards: !own || l == null
              ? const []
              : [
                  for (final c in moreCardTitles(ws, l.id))
                    if (l.kind != LayerKind.audio || c == 'Media') c,
                ], // (a sound's speed, Alight Motion's; nothing else)
          cardsOff: l == null ? const [] : effectsOff(ws, l.id),
          pickedCount: ws.many.length > 1
              ? ws.many.length
              : (l != null ? 1 : 0),
          locked: isLocked,
          hidden: isHidden,
          soloDimmed: isSoloDimmed,
        ),
        actions: CardActions(
          onCardMove: !own || l == null
              ? null
              : (title, by) => moveEffect(ws, l.id, title, by),
          onSum: (sum) => workOutSum(ws, sum),
          onMoreCard: !own || l == null
              ? null
              : (title) => askMoreCard(ws, l.id, title),
          onAddEffect:
              !own ||
                  (l != null &&
                      (l.kind == LayerKind.audio ||
                          layerWord(ws, l.id, 'kind') == 'light'))
              ? null
              : () {
                  // Opens Effects shelf for both layers and Stage (layer 0).
                  ws.front('Effects');
                  ws.requests.askDockSearch();
                },
          onCardRemove: l == null
              ? null
              : (title, names) => removeCard(ws, l.id, title, names),
          onAddStroke:
              l == null ||
                  !const {
                    LayerKind.text,
                    LayerKind.shape,
                    LayerKind.image,
                  }.contains(l.kind)
              ? null
              : () => addStroke(ws, l.id),
          cardEdit: (title, names) {
            final targetId = l?.id ?? 0;
            return EffectCode.ofCard(ws, targetId, title, names) == null
                ? null
                : () => EffectCode.show(ws, title, tab: 'code');
          },
          cardTemporary: l == null
              ? null
              : (title, names) {
                  final info = codeOfCard(ws, l.id, title, names);
                  if (info == null || !isTemporaryCodeFile(info.word)) {
                    return null;
                  }
                  final src = codeSource(info.word);
                  final bucket = _cachedShelfBucket(src);
                  final suggested = title == 'Script'
                      ? codeTitleOf(info.word)
                      : title;
                  return (
                    isAgent: isAgentCodeFile(info.word),
                    suggestedName: suggested,
                    shelfLabel: shelfLabelForBucket(bucket),
                    saveToShelf: (name) => shelfPromoteTemporary(
                      ws,
                      l.id,
                      info.word,
                      info.slot,
                      src,
                      name,
                      shelfTaken(ws, expression: bucket != 'effects'),
                    ),
                  );
                },
          cardGuide: guideFor,
          cardGuideView: (cardName, guide, {onOpenInCode}) => CodeGuideView(
            cardName: cardName,
            guide: guide,
            compact: true,
            onOpenInCode: onOpenInCode,
          ),
          cardOpenGuide: (title, names) => guideFor(title, names) == null
              ? null
              : () => EffectCode.show(ws, title, tab: 'guide'),
          cardHint: (title, names) => cardHintOf(ws, l?.id ?? 0, title, names),
          cardIoSummary: (title, names) =>
              cardIoSummaryOf(ws, l?.id ?? 0, title, names),
          cardMeta: (title) => _cardMetaOf(shelfMetaByName(title)),
          cardTagsListenable: ShelfTags.shared,
          cardOwnTags: (title) => ShelfTags.shared.ownOf('Effects', title),
          onSetCardTags: (title, tags) =>
              ShelfTags.shared.setOwn('Effects', title, tags),
          completeCardTags: (query) =>
              ShelfTags.shared.completing('Effects', query),
          cardPreview: (title, names) {
            final pic = cardPreviewPathOf(ws, l?.id ?? 0, title, names);
            if (pic == null) return null;
            return (hover) => ClipRRect(
              borderRadius: Shape.round(3),
              child: SizedBox(
                width: Shape.z(18),
                height: Shape.z(18),
                child: TileMoving(pic, playing: hover),
              ),
            );
          },
          onCardEye: l == null
              ? null
              : (title) => toggleEffect(ws, l.id, title),
          onCardDuplicate: l == null
              ? null
              : (title) => duplicateEffect(ws, l.id, title),
          onCardInfo: (title) => ws.notice = aboutEffect(ws, title).isEmpty
              ? '$title: no words of its maker\'s'
              : '$title: ${aboutEffect(ws, title)}', // (in its maker's words, as the shelf searches them)
          onCardSave: l == null
              ? null
              : (title, names) => keepCardPreset(ws, l.id, title, names),
          onCardReset: !own || l == null
              ? null
              : (names) => resetCardValues(ws, l.id, names),
          onCardCopy: !own || l == null
              ? null
              : (names) => copyCardValues(
                  ws,
                  l.id,
                  names,
                  WorkspaceState.clipboard('card'),
                ), // (that card's values alone: Alight Motion's copy of one effect)
          onCardPaste: !own || l == null
              ? null
              : () =>
                    pasteCardValues(ws, l.id, WorkspaceState.clipboard('card')),
          shapeSvg: l == null ? null : () => shapeSvgOf(ws, l.id),
          fontMeta: (path) => fontMetaOf(ws, path),
          fontAlternates: (path, words) => fontAlternatesOf(ws, path, words),
          fontGlyphs:
              (
                path, {
                int offset = 0,
                int limit = 64,
                bool unencodedOnly = false,
              }) => fontGlyphsOf(
                ws,
                path,
                offset: offset,
                limit: limit,
                unencodedOnly: unencodedOnly,
              ),
          textClasses: (words) => textClassesOf(ws, words),
          hasTextStyleExpr:
              l != null &&
              l.kind == LayerKind.text &&
              hasTextStyleExpression(ws, l.id),
          onTextStyleExpr: !own || l == null || l.kind != LayerKind.text
              ? null
              : (scope) => textStyleExpressionPut(ws, activeScope: scope),
          propScale: l == null ? null : (prop) => propScaleOf(ws, l.id, prop),
          layerChoices: l == null
              ? null
              : () => [
                  for (final other in ws.layers)
                    if (other.id != l.id)
                      (
                        id: other.id,
                        name: other.name,
                        hasAudio:
                            other.kind == LayerKind.audio ||
                            layerWord(ws, other.id, 'kind') == 'video',
                      ),
                ],
          cardCustomContent: l == null
              ? null
              : (context, card) {
                  final ui = cardCustomUiOf(ws, l.id, card.name, [
                    for (final p in card.params) p.id,
                  ]);
                  return ui == null
                      ? null
                      : buildCardCustomContent(context, card, ui);
                },
          pickingTarget:
              l?.kind == LayerKind.camera &&
              ws.viewOf('stage.pickTarget', false),
          onPickTarget: l?.kind != LayerKind.camera
              ? null
              : () => ws.setView(
                  'stage.pickTarget',
                  !ws.viewOf('stage.pickTarget', false),
                ),
          onReleaseTarget: l?.kind != LayerKind.camera
              ? null
              : () => cameraReleaseTarget(ws, l!.id),
          behaviourChoices: behaviourChoicesOf,
          drivenBy: l == null ? null : (prop) => drivenByOf(ws, l.id, prop),
          onDriveBy: l == null
              ? null
              : (prop, behaviour) =>
                    drivePropByBehaviour(ws, l.id, prop, behaviour),
          onUndriveBy: l == null
              ? null
              : (prop) => undrivePropByBehaviour(ws, l.id, prop),
          onSelectLayer: (id) => ws.select(id),
          onAlign:
              !own ||
                  l == null ||
                  l.kind == LayerKind.audio ||
                  l.kind == LayerKind.camera ||
                  l.kind == LayerKind.environment
              ? null
              : (how) {
                  final all = ws.many.length > 1 ? ws.many.toList() : [l.id];
                  if (projectOpen(ws) && all.isNotEmpty) {
                    ws.after(alignPicked(ws, how, all));
                  }
                },
          onDetachAudio:
              !own ||
                  l == null ||
                  l.kind == LayerKind.audio ||
                  layerWord(ws, l.id, 'kind') != 'video'
              ? null
              : () => unawaited(runDetachAudio(ws, l.id)),
          detachingAudio:
              !own ||
                  l == null ||
                  l.kind == LayerKind.audio ||
                  layerWord(ws, l.id, 'kind') != 'video'
              ? null
              : LayerDetachingListenable(l.id),
          onUnlock: !own || l == null || !isLocked
              ? null
              : () {
                  final f = RowFlags(ws);
                  if (f.isLocked(l.id)) {
                    f.toggle('lock', l.id);
                  } else {
                    for (final p in l.ancestors(ws.project.byId)) {
                      if (p.locked) f.toggle('lock', p.id);
                    }
                  }
                },
          onShow: !own || l == null || !isHidden
              ? null
              : () {
                  final f = RowFlags(ws);
                  if (f.isHidden(l.id)) {
                    f.toggleHidden(l.id);
                  } else {
                    for (final p in l.ancestors(ws.project.byId)) {
                      if (p.hidden) f.toggleHidden(p.id);
                    }
                  }
                },
          onPreviewSignals: !own || l == null
              ? null
              : (preview) {
                  if (preview == null) {
                    ws.live.endHover();
                  } else {
                    ws.live.holdHover(l.id);
                    ws.live.updateHover('say:signals', word: preview);
                  }
                },
          baseValueOf: l == null
              ? null
              : (prop) => signalBaseOf(ws, l.id, prop),
        ),
        snapshot: InspectorSnapshot(
          numbers: WorkspaceController.timed(
            'transform',
            () => layerTransform(ws, l?.id),
          ),
          words: WorkspaceController.timed(
            'words',
            () => inspectorWords(ws, l?.id),
          ),
          animating: ws.animating,
          flags: own
              ? WorkspaceController.timed('flags', () => layerFlags(ws, l?.id))
              : const {},
          keyMarks: WorkspaceController.timed(
            'key marks',
            () => keyframeMarks(ws, l?.id),
          ),
        ),
        edits: InspectorEdits(
          onRoute: ws.route,
          onAim: (at) => ws.aim = InspectorKey.stripValue(at),
          onWords: (changed, {required live}) {
            if (!live) ensureGroup();
            return writeWords(ws, l?.id, changed, live: live);
          },
          onAnimateAll: (on) => ws.animating = on,
          onFlags: own ? (changed) => writeFlags(ws, l?.id, changed) : null,
          onValues: (changed, {required live}) {
            if (!live) ensureGroup();
            writeNumbers(ws, l?.id, changed, live: live);
          },
          onDrop: () =>
              putDownValue(ws), // (put down unchanged, without waiting)
          onKey: (prop, mark) {
            ensureGroup();
            applyKeyframeMark(ws, l?.id, prop, mark);
          },
          together: (tells) {
            // Open an engine undo group lazily so view-only notifications skip empty FFI round-trips.
            inBatch = true;
            grouped = false;
            try {
              tells();
            } finally {
              inBatch = false;
              if (grouped) {
                grouped = false;
                ws.after(_stepEnd = groupEnd(ws));
              }
            }
          },
          // (the engine answers the step's end once it has taken it, its snapshots read first)
          whenTaken: (taken) =>
              projectOpen(ws) ? ws.after(_stepEnd, (_, _) => taken()) : taken(),
        ),
        live: _live,
        child: child,
      );
    }

    return own
        ? Column(
            children: [
              const RelationStack(),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, box) => host(_panelOf(box, ws)),
                ),
              ), // (the same panel while the pane keeps its size: built again only by what it reads, InspectorScope)
            ],
          )
        : host(const _Cards());
  }
}

/// The cards alone, sized to themselves (a thing's cards shown in a tool's pane: no head, no Add Effect).
class _Cards extends StatelessWidget {
  const _Cards();
  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final c in InspectorScope.of(context).doc.cards) ValuesCard(c),
    ],
  );
}

/// A layer's own cards by their titles, drawn as the Inspector draws them and written the same way (a tool shows the engine's card, not its own number).
class LayerCards extends StatelessWidget {
  const LayerCards({super.key, required this.layer, required this.only});
  final int layer;
  final List<String> only;
  @override
  Widget build(BuildContext context) =>
      InspectorPane(key: ValueKey(layer), layer: layer, only: only);
}

/// The document's name for a layer's kind, for kinds the inspector's own [Kind] has no entry for (video, image, solid).
String? _kindWord(WorkspaceController ws, int? id) {
  if (id == null) return null;
  final w = layerWord(ws, id, 'kind');
  if (w == 'behaviour') {
    return relationKinds.contains(layerWord(ws, id, 'file'))
        ? 'Relation'
        : 'Behaviour';
  }
  if ((w == 'video' || w == 'film') && soundLayer(ws, id)) return 'Sound';
  return const {
        'video',
        'film',
        'image',
        'picture',
        'solid',
        'light',
      }.contains(w)
      ? w.replaceRange(0, 1, w[0].toUpperCase())
      : null;
}

Kind _kindOf(Layer? l) => switch (l?.kind) {
  null => Kind.none,
  LayerKind.text => Kind.text,
  LayerKind.camera => Kind.camera,
  LayerKind.environment => Kind.camera,
  LayerKind.group => Kind.group,
  _ => Kind.shape,
};

CardMetaInfo? _cardMetaOf(ShelfMeta? m) => m == null
    ? null
    : CardMetaInfo(
        author: m.author,
        license: m.license,
        source: m.source,
        origin: m.origin,
      );
