// Layer 2 (Workspace Feed Adapter): listens to WorkspaceController and feeds snapshots, live numbers, and callbacks into InspectorHost / InspectorPanel.
import 'dart:async';
import 'dart:developer' show Timeline;

import 'package:flutter/widgets.dart';

import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/card_declaration.dart' show CardDeclaration;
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
import 'package:motolii/inspector/signal_pipes.dart'
    show
        defaultModAmountFor,
        isNoiseModPipe,
        modAmountProp,
        modMinProp,
        modPhaseProp,
        parseSignalLines,
        upsertNoiseModPipes;
import 'package:motolii/inspector/values_card.dart';
import 'package:motolii/skin/tokens.dart' show Shape;
import 'package:motolii/storage/io/disk.dart' show modifiedOf, readText;
import 'package:motolii/widgets/gestures/text_gestures.dart'
    show textClassPicked, wordsPicked;
import 'package:motolii/workspace/code/code_guide_view.dart' show CodeGuideView;
import 'package:motolii/workspace/inspector_feed/cards.dart';
import 'package:motolii/workspace/inspector_feed/custom_card_body.dart'
    show buildCardCustomContent;
import 'package:motolii/workspace/inspector_feed/detach_audio_state.dart'
    show LayerDetachingListenable, runDetachAudio;
import 'package:motolii/workspace/inspector_feed/keyframe_marks.dart';
import 'package:motolii/workspace/inspector_feed/values.dart';
import 'package:motolii/workspace/code/effect_code.dart';
import 'package:motolii/workspace/dock/common/tile_moving.dart' show TileMoving;
import 'package:motolii/workspace/dock/common/shelf_add.dart' show shelfTaken;
import 'package:motolii/workspace/state/media/shelf_items.dart'
    show shelfBucketForCode, shelfLabelForBucket, shelfPromoteTemporary;
import 'package:motolii/workspace/stage/camera_gestures.dart'
    show cameraLockTarget, cameraReleaseTarget;
import 'package:motolii/workspace/state/extensions/custom_panel/custom_panel_service.dart'
    show cardCustomUiOf;
import 'package:motolii/workspace/state/document/engine_access.dart';
import 'package:motolii/workspace/state/inspector/card_guidance.dart'
    show cardGuideOf, cardHintOf, cardIoSummaryOf, cardPreviewPathOf;
import 'package:motolii/workspace/state/inspector/inspector_actions.dart';
import 'package:motolii/workspace/state/inspector/inspector_reads.dart';
import 'package:motolii/workspace/state/inspector/inspector_selection.dart';
import 'package:motolii/workspace/state/window/panel_layout.dart'
    show StageViewKey;
import 'package:motolii/workspace/state/inspector/inspector_values_service.dart';
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/layers/group_links.dart'
    show createLinkedGroup, linkingGroupsOf, setLayersLinkedToGroup;
import 'package:motolii/workspace/state/layers/layer_edits.dart'
    show groupBegin, groupEnd, sayWord, setNumber;
import 'package:motolii/workspace/state/layers/layer_reads.dart'
    show layerValue, layerWord;
import 'package:motolii/workspace/state/extensions/tiles/effect_code_cards.dart'
    show
        codeOfCard,
        codeSource,
        codeTitleOf,
        isAgentCodeFile,
        isTemporaryCodeFile;
import 'package:motolii/workspace/state/extensions/tiles/effect_put.dart'
    show hasTextStyleExpression, textStyleExpressionPut;

import 'package:motolii/storage/shelf/shelf_meta.dart'
    show ShelfMeta, shelfMetaByName;
import 'package:motolii/storage/shelf/shelf_tags.dart' show ShelfTags;
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/row_flags.dart';
import 'package:motolii/workspace/workspace.dart';

/// True when [name] is a dynamically created Noise modulator numeric property.
bool isModNumericProp(String name) =>
    (name.length > 11 && name.endsWith('_mod_amount')) ||
    (name.length > 8 && name.endsWith('_mod_min')) ||
    (name.length > 10 && name.endsWith('_mod_phase'));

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

final _instanceParamPrefix = RegExp(r'^[0-9a-f]{6}:');

/// Whether any parameter on [card] carries an instance-specific `<6-hex>:` prefix.
bool isInstanceSpecificCard(CardDeclaration card) =>
    card.params.any((p) => _instanceParamPrefix.hasMatch(p.id));

/// Filters [leadCards] to cards shared by every selected peer layer, excluding
/// instance-specific `<6-hex>:` effect cards whose parameter names cannot fan out.
List<CardDeclaration> commonMultiSelectCards(
  List<CardDeclaration> leadCards,
  Iterable<Set<String>> peerCardNames,
) => [
  for (final card in leadCards)
    if (!isInstanceSpecificCard(card) &&
        peerCardNames.every((names) => names.contains(card.name)))
      card,
];

/// Returns inspector parameter keys (e.g. `v_x`, `v_fill`) on [cards] whose values
/// differ between the lead layer and any peer (`> 1e-4` for numbers, `!=` for words).
Set<String> computeMixedKeys({
  required List<CardDeclaration> cards,
  required Map<String, double> leadNumbers,
  required Map<String, String> leadWords,
  required Iterable<({Map<String, double> numbers, Map<String, String> words})>
  peers,
}) {
  final mixed = <String>{};
  final keys = <String>{};
  for (final card in cards) {
    for (final p in card.params) {
      keys.add(InspectorKey.value(p.id));
    }
  }
  for (final key in keys) {
    final leadNum = leadNumbers[key];
    final leadWord = leadWords[key];
    for (final peer in peers) {
      final peerNum = peer.numbers[key];
      final peerWord = peer.words[key];
      // Check word/color values first because layerTransform() populates fallback 0.0
      // into numbers for every card parameter (including fill/stroke/media/font).
      if (leadWord != null || peerWord != null) {
        if ((leadWord ?? '') != (peerWord ?? '')) {
          mixed.add(key);
          break;
        }
      } else if (leadNum != null || peerNum != null) {
        if (leadNum == null ||
            peerNum == null ||
            (leadNum - peerNum).abs() > 1e-4) {
          mixed.add(key);
          break;
        }
      }
    }
  }
  return mixed;
}

/// One pinned card entry `(layerId, cardName)` kept at the top of the Inspector across layer switches.
typedef PinnedCardEntry = ({int layerId, String cardName});

const inspectorPinnedCardsViewKey = 'inspector.pinnedCards';
const inspectorUnpinnedDefaultsViewKey = 'inspector.unpinnedDefaultCards';
const inspectorPickPropGroupViewKey = 'inspector.pickPropGroupId';

/// Binds a 1-property Noise modulator row onto [groupLayerId] (preserving existing rows
/// and independent seeds), initializing `± Amount` and `Evolution` in display units.
void addNoiseModPropToGroup(
  WorkspaceController ws,
  int groupLayerId, {
  required String prop,
  double? min,
  double? max,
}) {
  if (!projectOpen(ws) || !ws.project.byId.containsKey(groupLayerId)) return;
  final raw = layerWord(ws, groupLayerId, 'signals');
  final existing = [
    for (final l in parseSignalLines(raw))
      if (l.pipe != null && isNoiseModPipe(l.pipe!)) l.pipe!,
  ];
  final apply = layerWord(ws, groupLayerId, 'group_apply');
  if (existing.any((p) => p.prop == prop)) {
    if (apply != 'each') {
      final ticket = ws.live.commitAtomicBatch((m) {
        m.sayLater(groupLayerId, 'group_apply', 'each');
      });
      ws.after(ticket, (_, _) => ws.reread());
    }
    writeFlags(ws, {'fold.Group': false, 'noise.fold.$prop': false});
    return;
  }
  final seed = 1.25 + existing.length * 71.3;
  final next = upsertNoiseModPipes(
    rawSignals: raw,
    props: [prop],
    groupKey: prop,
    speed: 0.0,
    seed: seed,
  );
  final minProp = modMinProp(prop);
  final amtProp = modAmountProp(prop);
  final phaseProp = modPhaseProp(prop);
  final minId = InspectorKey.value(minProp);
  final amtId = InspectorKey.value(amtProp);
  final phaseId = InspectorKey.value(phaseProp);
  final curNums = layerTransform(ws, groupLayerId);
  final curAmt = curNums[amtId] ?? 0.0;
  final defAmt = defaultModAmountFor(prop, min: min, max: max);
  final numsToWrite = <String, double>{
    if (curAmt.abs() < 1e-6) amtProp: defAmt,
    if (!curNums.containsKey(minId))
      minProp: -(curAmt.abs() < 1e-6 ? defAmt : curAmt.abs()),
    if (!curNums.containsKey(phaseId)) phaseProp: 0.0,
  };
  final ticket = ws.live.commitAtomicBatch((m) {
    m.sayLater(groupLayerId, 'signals', next);
    if (apply != 'each') m.sayLater(groupLayerId, 'group_apply', 'each');
    for (final e in numsToWrite.entries) {
      m.setLater(
        groupLayerId,
        e.key,
        documentNumber(ws, groupLayerId, e.key, e.value),
      );
    }
  });
  writeFlags(ws, {'fold.Group': false, 'noise.fold.$prop': false});
  ws.after(ticket, (_, _) => ws.reread());
}

/// Returns the active list of pinned cards for [ws], pruning deleted layers and applying
/// the default-ON pin rule for a Group layer's `Group` card (and any group linking [selected])
/// unless the user explicitly unpinned it.
List<PinnedCardEntry> resolvedPinnedCardsOf(
  WorkspaceController ws,
  Layer? selected,
) {
  final raw = ws.viewOf<List<PinnedCardEntry>>(
    inspectorPinnedCardsViewKey,
    const [],
  );
  final unpinnedDefaults = ws.viewOf<Set<PinnedCardEntry>>(
    inspectorUnpinnedDefaultsViewKey,
    const {},
  );
  final out = <PinnedCardEntry>[
    for (final p in raw)
      if (ws.project.byId.containsKey(p.layerId)) p,
  ];
  void addDefaultGroup(int groupId) {
    final def = (layerId: groupId, cardName: 'Group');
    if (!unpinnedDefaults.contains(def) && !out.contains(def)) {
      out.insert(0, def);
    }
  }

  if (selected != null) {
    if (selected.kind == LayerKind.group) {
      addDefaultGroup(selected.id);
    } else {
      for (final g in linkingGroupsOf(ws.layers, selected.id)) {
        addDefaultGroup(g.id);
      }
    }
  }
  return out;
}

/// Toggles pin ON/OFF for `(layerId, cardName)`.
/// Keeps explicit user pins separate from transient default-ON `Group` cards so pinning
/// one card never leaks unrelated groups into the permanent pin list.
void togglePinnedCard(
  WorkspaceController ws,
  int layerId,
  String cardName, {
  required Layer? selected,
}) {
  final entry = (layerId: layerId, cardName: cardName);
  final wasPinned = resolvedPinnedCardsOf(ws, selected).contains(entry);
  final explicit = [
    for (final p in ws.viewOf<List<PinnedCardEntry>>(
      inspectorPinnedCardsViewKey,
      const [],
    ))
      if (ws.project.byId.containsKey(p.layerId)) p,
  ];
  final unpinnedDefaults = {
    ...ws.viewOf<Set<PinnedCardEntry>>(
      inspectorUnpinnedDefaultsViewKey,
      const {},
    ),
  };
  if (wasPinned) {
    explicit.remove(entry);
    if (cardName == 'Group') unpinnedDefaults.add(entry);
  } else {
    if (!explicit.contains(entry)) explicit.add(entry);
    unpinnedDefaults.remove(entry);
  }
  ws.setView(inspectorUnpinnedDefaultsViewKey, unpinnedDefaults);
  ws.setView(inspectorPinnedCardsViewKey, explicit);
}

/// The Inspector of the lab, fed by the workspace's selection; its panel links open the dock's shelves or the tool panel.
class InspectorPane extends StatefulWidget {
  const InspectorPane({
    super.key,
    this.layer,
    this.only,
    this.pinnedForeign = false,
  }); // (no layer: the Inspector; a layer and the titles of its cards: LayerCards)
  final int? layer;
  final List<String>? only;
  final bool pinnedForeign;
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
  int? _id(WorkspaceController ws) {
    if (widget.layer != null) return widget.layer;
    if (widget.only != null) return ws.selected;
    return activeInspectorScope(ws, ws.selected).lead;
  }

  Layer? _layerOf(WorkspaceController ws) {
    final id = _id(ws);
    if (id == null) return null;
    return ws.project.byId[id] ??
        ws.layers.where((x) => x.id == id).firstOrNull;
  }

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
  // Only Inspector-relevant view keys trigger Inspector rebuilds (ignoring 60fps stage.eye orbits, zoom, tools, etc.).
  Object _inspectorViewSig(WorkspaceController ws) {
    final pinned = ws.viewOf<List<PinnedCardEntry>>(
      inspectorPinnedCardsViewKey,
      const [],
    );
    final unpinned = ws.viewOf<Set<PinnedCardEntry>>(
      inspectorUnpinnedDefaultsViewKey,
      const {},
    );
    return (
      Object.hashAll(pinned),
      Object.hashAllUnordered(unpinned),
      ws.view[inspectorPickPropGroupViewKey],
      ws.view[multiEditOpViewKey],
      ws.view[multiKindFilterViewKey],
      ws.view[StageViewKey.pickTarget],
    );
  }

  Object _now(WorkspaceController ws) => (
    ws.rev,
    _id(ws),
    ws.selection.revision,
    ws.animating,
    _inspectorViewSig(ws),
  );

  // Fast path: when only numeric, non-structural values changed, push live updates directly to watching fields.
  bool _onlyNumbers(WorkspaceController ws) {
    final c = ws.lastChange, t = _id(ws);
    if (!projectOpen(ws) ||
        c == null ||
        c.layers ||
        t == null ||
        ws.many.length > 1 ||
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
      hasNumericRange: (name) =>
          layerRangeOf(ws, t, name) != null || isModNumericProp(name),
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
      if (was is (int, int?, int, bool, Object) && was.$2 != _id(ws)) {
        _cards = null;
        // Drop any text range or character-class scope from the previous layer.
        wordsPicked.value = null;
        textClassPicked.value = null;
      }
      if (was is (int, int?, int, bool, Object) &&
          was.$2 == _id(ws) &&
          was.$3 == ws.selection.revision &&
          was.$4 == ws.animating &&
          was.$5 == _inspectorViewSig(ws) &&
          ws.many.length <= 1 &&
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
    final bucket = shelfBucketForCode(src, readText(src) ?? '');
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
    final ws = WorkspaceScope.read(context);
    if (ws != _ws) {
      for (final a in _hears) {
        _ws?.on[a]!.removeListener(_changed);
        ws.on[a]!.addListener(_changed);
      }
      _ws?.moment.removeListener(_changed);
      _ws?.seen.removeListener(_seenNow);
      _ws = ws;
      _panel = null;
      _resetProjectCaches(projectSession(ws));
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
    final ws = WorkspaceScope.read(context),
        l = _layerOf(ws),
        k = l?.kind,
        own = widget.only == null,
        pinnedForeign = widget.pinnedForeign;
    final selectedLayer = own
        ? l
        : (ws.selected == null ? null : ws.project.byId[ws.selected!]);
    final pinnedList = resolvedPinnedCardsOf(ws, selectedLayer);
    final rawPickGroup = ws.viewOf<int?>(inspectorPickPropGroupViewKey, null);
    final pickPropGroupId =
        rawPickGroup != null && ws.project.byId.containsKey(rawPickGroup)
        ? rawPickGroup
        : null;
    final project = projectSession(ws);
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
    final scope = own && widget.layer == null
        ? activeInspectorScope(ws, ws.selected)
        : (
            lead: l?.id,
            targets: l == null ? const <int>[] : [l.id],
            totalPicked: l == null ? 0 : 1,
            activeKind: null,
            buckets: const <MultiKindBucket>[],
          );
    final activeIds = scope.targets;
    final isMulti = own && l != null && activeIds.length > 1;
    final isLocked =
        l != null &&
        (isMulti
            ? activeIds.every(flags.isEffectivelyLocked)
            : flags.isEffectivelyLocked(l.id));
    final isHidden =
        l != null &&
        (isMulti
            ? activeIds.every((id) {
                final layer = ws.project.byId[id];
                return layer != null &&
                    layer.kind != LayerKind.audio &&
                    flags.isEffectivelyHidden(id);
              })
            : l.kind != LayerKind.audio && flags.isEffectivelyHidden(l.id));
    final isSoloDimmed =
        l != null &&
        flags.anySolo &&
        (isMulti
            ? activeIds.every((id) => !flags.isEffectivelySolo(id))
            : !flags.isEffectivelySolo(l.id));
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

      final shownCards = WorkspaceController.timed('value cards', () {
        final all = valueCards(
          ws,
          l?.id,
          cache: _cardCache,
        )?.where((c) => own || widget.only!.contains(c.name)).toList();
        if (all == null) return null;
        final filtered = isMulti
            ? commonMultiSelectCards(all, [
                for (final peerId in activeIds)
                  if (peerId != l.id)
                    {
                      for (final c
                          in valueCards(ws, peerId, cache: _cardCache) ??
                              const <CardDeclaration>[])
                        if (!isInstanceSpecificCard(c)) c.name,
                    },
              ])
            : all;
        return [
          ...filtered.where((c) => hostCards.containsKey(c.name)),
          ...filtered.where((c) => !hostCards.containsKey(c.name)),
        ];
      });
      final leadNumbers = WorkspaceController.timed(
        'transform',
        () => layerTransform(ws, l?.id),
      );
      final leadWords = WorkspaceController.timed(
        'words',
        () => inspectorWords(ws, l?.id),
      );
      final mixed = isMulti && shownCards != null
          ? computeMixedKeys(
              cards: shownCards,
              leadNumbers: leadNumbers,
              leadWords: leadWords,
              peers: [
                for (final peerId in activeIds)
                  if (peerId != l.id)
                    (
                      numbers: layerTransform(ws, peerId),
                      words: inspectorWords(ws, peerId),
                    ),
              ],
            )
          : const <String>{};

      return InspectorHost(
        key: ValueKey((k, l?.id)),
        layer: InspectedLayer(
          kind: k,
          cards: shownCards,
          title: l?.name,
          movable: isMulti || !own
              ? const []
              : effectTitles(
                  ws,
                  l?.id ?? 0,
                ), // (its effects, up or down their stack)
          moreCards: isMulti || !own || l == null
              ? const []
              : [
                  for (final c in moreCardTitles(ws, l.id))
                    if (l.kind != LayerKind.audio || c == 'Media') c,
                ], // (a sound's speed, Alight Motion's; nothing else)
          cardsOff: isMulti ? const [] : effectsOff(ws, l?.id ?? 0),
          pickedCount: isMulti ? activeIds.length : (l != null ? 1 : 0),
          totalPickedCount: scope.totalPicked,
          multiKinds: scope.buckets,
          activeMultiKind: scope.activeKind,
          locked: isLocked,
          hidden: isHidden,
          soloDimmed: isSoloDimmed,
          multiOp: multiEditOpOf(ws),
          mixed: mixed,
          linkedByGroups: !isMulti && l != null
              ? [
                  for (final g in linkingGroupsOf(ws.layers, l.id))
                    (id: g.id, name: g.name, color: g.tone),
                ]
              : const [],
        ),
        actions: CardActions(
          onCardMove: isMulti || !own
              ? null
              : (title, by) => moveEffect(ws, l?.id ?? 0, title, by),
          onSum: (sum) => workOutSum(ws, sum),
          onMoreCard: isMulti || !own || l == null
              ? null
              : (title) => askMoreCard(ws, l.id, title),
          onAddEffect:
              isMulti ||
                  !own ||
                  (l != null &&
                      (l.kind == LayerKind.audio || l.kind == LayerKind.light))
              ? null
              : () {
                  // Opens Effects shelf for both layers and Stage (layer 0).
                  ws.front('Effects');
                  ws.requests.askDockSearch();
                },
          onCardRemove: isMulti
              ? null
              : (title, names) => removeCard(ws, l?.id ?? 0, title, names),
          canHideCard: isMulti || !own || l == null
              ? null
              : (title) => isMoreCardAsked(ws, l.id, title),
          onCardHide: isMulti || !own || l == null
              ? null
              : (title, names) => hideMoreCard(ws, l.id, title, names),
          onAddStroke: isMulti || l == null || !l.kind.canStroke
              ? null
              : () => addStroke(ws, l.id),
          cardEdit: (title, names) {
            final targetId = l?.id ?? 0;
            return EffectCode.ofCard(ws, targetId, title, names) == null
                ? null
                : () => EffectCode.show(ws, title, tab: 'code');
          },
          cardTemporary: isMulti || l == null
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
          onCardEye: isMulti
              ? null
              : (title) => toggleEffect(ws, l?.id ?? 0, title),
          onCardDuplicate: isMulti
              ? null
              : (title) => duplicateEffect(ws, l?.id ?? 0, title),
          onCardInfo: (title) => ws.notice = aboutEffect(ws, title).isEmpty
              ? '$title: no description'
              : '$title: ${aboutEffect(ws, title)}',
          onCardSave: isMulti || l == null
              ? null
              : (title, names) => keepCardPreset(ws, l.id, title, names),
          onCardReset: !own
              ? null
              : (names) => resetCardValues(ws, l?.id ?? 0, names),
          onCardCopy: isMulti || !own
              ? null
              : (names) => copyCardValues(
                  ws,
                  l?.id ?? 0,
                  names,
                  WorkspaceState.clipboard('card'),
                ), // (that card's values alone: Alight Motion's copy of one effect)
          onCardPaste: isMulti || !own
              ? null
              : () => pasteCardValues(
                  ws,
                  l?.id ?? 0,
                  WorkspaceState.clipboard('card'),
                ),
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
              !isMulti &&
              l != null &&
              l.kind == LayerKind.text &&
              hasTextStyleExpression(ws, l.id),
          onTextStyleExpr:
              isMulti || !own || l == null || l.kind != LayerKind.text
              ? null
              : (scope) => textStyleExpressionPut(ws, activeScope: scope),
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
          cardCustomContent: (context, card) {
            final ui = cardCustomUiOf(ws, l?.id ?? 0, card.name, [
              for (final p in card.params) p.id,
            ]);
            return ui == null
                ? null
                : buildCardCustomContent(context, card, ui);
          },
          pickingTarget:
              !isMulti &&
              l?.kind == LayerKind.camera &&
              ws.viewOf(StageViewKey.pickTarget, false),
          onPickTarget: isMulti || l?.kind != LayerKind.camera
              ? null
              : () => ws.setView(
                  StageViewKey.pickTarget,
                  !ws.viewOf(StageViewKey.pickTarget, false),
                ),
          onSelectTarget: isMulti || l?.kind != LayerKind.camera
              ? null
              : (targetId) {
                  if (ws.viewOf(StageViewKey.pickTarget, false)) {
                    ws.setView(StageViewKey.pickTarget, false);
                  }
                  if (targetId == null || targetId <= 0) {
                    cameraReleaseTarget(ws, l!.id);
                  } else {
                    cameraLockTarget(ws, l!.id, targetId, keepFraming: true);
                  }
                },
          onReleaseTarget: isMulti || l?.kind != LayerKind.camera
              ? null
              : () => cameraReleaseTarget(ws, l!.id),
          onSelectLayer: (id) => ws.select(id),
          onDetachAudio:
              isMulti ||
                  !own ||
                  l == null ||
                  l.kind == LayerKind.audio ||
                  layerWord(ws, l.id, 'kind') != 'video'
              ? null
              : () => unawaited(runDetachAudio(ws, l.id)),
          detachingAudio:
              isMulti ||
                  !own ||
                  l == null ||
                  l.kind == LayerKind.audio ||
                  layerWord(ws, l.id, 'kind') != 'video'
              ? null
              : LayerDetachingListenable(l.id),
          onUnlock: !own || l == null || !isLocked
              ? null
              : () => unlockLayers(ws, isMulti ? activeIds : [l.id]),
          onShow: !own || l == null || !isHidden
              ? null
              : () => showLayers(ws, isMulti ? activeIds : [l.id]),
          onMultiOp: isMulti
              ? (op) => ws.setView(multiEditOpViewKey, op.name)
              : null,
          onMultiKindFilter: own && scope.buckets.length >= 2
              ? (kind) => setMultiKindFilter(ws, kind)
              : null,
          onLinkGroup: own && isMulti && activeIds.length >= 2
              ? () => createLinkedGroup(ws, activeIds)
              : null,
          onUnlinkGroup: own && !isMulti && l != null
              ? (groupId) => setLayersLinkedToGroup(
                  ws,
                  groupId: groupId,
                  memberIds: [l.id],
                  linked: false,
                  groupName: ws.layers
                      .where((g) => g.id == groupId)
                      .firstOrNull
                      ?.name,
                )
              : null,
          onPreviewSignals: (!own && !pinnedForeign) || l == null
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
          isCardPinned: l == null
              ? null
              : (name) => pinnedList.contains((layerId: l.id, cardName: name)),
          onToggleCardPin: (!own && !pinnedForeign) || l == null
              ? null
              : (name) =>
                    togglePinnedCard(ws, l.id, name, selected: selectedLayer),
          pinnedSource: pinnedForeign && l != null
              ? (layerId: l.id, name: l.name, color: l.tone)
              : null,
          pinSig: Object.hash(Object.hashAll(pinnedList), pinnedList.length),
          foreignPinnedCards: !own
              ? null
              : () => [
                  for (final pin in pinnedList)
                    if (pin.layerId != l?.id)
                      LayerCards(
                        key: ValueKey(
                          'pinned-foreign:${pin.layerId}:${pin.cardName}',
                        ),
                        layer: pin.layerId,
                        only: [pin.cardName],
                        pinnedForeign: true,
                      ),
                ],
          pickingProp: l != null && pickPropGroupId == l.id,
          propPickActive: pickPropGroupId != null,
          onTogglePickProp: (!own && !pinnedForeign) || l == null
              ? null
              : () => ws.setView(
                  inspectorPickPropGroupViewKey,
                  pickPropGroupId == l.id ? null : l.id,
                ),
          onCancelPickProp: pickPropGroupId == null
              ? null
              : () => ws.setView(inspectorPickPropGroupViewKey, null),
          onPickProp: pickPropGroupId == null
              ? null
              : (prop, {min, max, keepPicking = false}) {
                  addNoiseModPropToGroup(
                    ws,
                    pickPropGroupId,
                    prop: prop,
                    min: min,
                    max: max,
                  );
                  if (!keepPicking) {
                    ws.setView(inspectorPickPropGroupViewKey, null);
                  }
                },
          onExposeToGroup: () {
            if (isMulti ||
                !(own || pinnedForeign) ||
                l == null ||
                (l.parent ?? 0) <= 0) {
              return null;
            }
            final parentLayer = ws.layers
                .where((p) => p.id == l.parent)
                .firstOrNull;
            if (parentLayer == null || parentLayer.kind != LayerKind.group) {
              return null;
            }
            return (String propName, String label) {
              final parentId = parentLayer.id;
              final safeProp = propName.replaceAll(
                RegExp(r'[^A-Za-z0-9_]'),
                '_',
              );
              final cur = layerWord(ws, parentId, 'exposed').trim();
              final existingSlot = _findExposedSlot(cur, l.id, propName);
              final slotKey = existingSlot ?? 'pub_${l.id}_$safeProp';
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
              final curVal = layerValue(
                ws,
                l.id,
                propName,
                ws.frame /
                    (ws.composition.frameRate > 0
                        ? ws.composition.frameRate.toDouble()
                        : 60.0),
              );
              if (curVal != null) {
                setNumber(ws, parentId, slotKey, curVal);
              } else {
                final curWord = layerWord(ws, l.id, propName);
                if (curWord.isNotEmpty) {
                  sayWord(ws, parentId, slotKey, curWord);
                }
              }
              ws.after(groupEnd(ws), (done, _) {
                if (done) ws.notice = 'Exposed $label to ${parentLayer.name}';
              });
            };
          }(),
          isExposedToGroup: isMulti || !(own || pinnedForeign) || l == null
              ? null
              : (propName) {
                  if (l.kind == LayerKind.group &&
                      propName.startsWith('pub_')) {
                    final cur = layerWord(ws, l.id, 'exposed');
                    return cur
                        .split('\n')
                        .any((line) => line.trim().startsWith('$propName '));
                  }
                  if ((l.parent ?? 0) <= 0) return false;
                  final parentLayer = ws.layers
                      .where((p) => p.id == l.parent)
                      .firstOrNull;
                  if (parentLayer == null ||
                      parentLayer.kind != LayerKind.group) {
                    return false;
                  }
                  final cur = layerWord(ws, parentLayer.id, 'exposed');
                  return _findExposedSlot(cur, l.id, propName) != null;
                },
          onUnexposeFromGroup: isMulti || !(own || pinnedForeign) || l == null
              ? null
              : (propName) {
                  int? groupId;
                  String? slotKey;
                  if (l.kind == LayerKind.group &&
                      propName.startsWith('pub_')) {
                    groupId = l.id;
                    slotKey = propName;
                  } else if ((l.parent ?? 0) > 0) {
                    final parentLayer = ws.layers
                        .where((p) => p.id == l.parent)
                        .firstOrNull;
                    if (parentLayer != null &&
                        parentLayer.kind == LayerKind.group) {
                      groupId = parentLayer.id;
                      final cur = layerWord(ws, parentLayer.id, 'exposed');
                      slotKey = _findExposedSlot(cur, l.id, propName);
                    }
                  }
                  if (groupId == null || slotKey == null) return;
                  final cur = layerWord(ws, groupId, 'exposed').trim();
                  final kept = [
                    for (final line in cur.split('\n'))
                      if (line.trim().isNotEmpty &&
                          !line.trim().startsWith('$slotKey '))
                        line.trim(),
                  ];
                  groupBegin(ws);
                  sayWord(ws, groupId, 'exposed', kept.join('\n'));
                  ws.after(groupEnd(ws), (done, _) {
                    if (done) ws.notice = 'Removed exposed control';
                  });
                },
        ),
        snapshot: InspectorSnapshot(
          numbers: leadNumbers,
          words: leadWords,
          animating: ws.animating,
          flags: (own || pinnedForeign)
              ? WorkspaceController.timed('flags', () => layerFlags(ws))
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
            return writeWords(
              ws,
              l?.id,
              changed,
              live: live,
              singleTarget: pinnedForeign,
            );
          },
          onAnimateAll: (on) => ws.animating = on,
          onFlags: (own || pinnedForeign)
              ? (changed) => writeFlags(ws, changed)
              : null,
          onValues: (changed, {required live}) {
            if (!live) ensureGroup();
            writeNumbers(
              ws,
              l?.id,
              changed,
              live: live,
              singleTarget: pinnedForeign,
            );
          },
          onDrop: () =>
              putDownValue(ws), // (put down unchanged, without waiting)
          onKey: (prop, mark) {
            ensureGroup();
            applyKeyframeMark(
              ws,
              l?.id,
              prop,
              mark,
              singleTarget: pinnedForeign,
            );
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
        ? LayoutBuilder(builder: (context, box) => host(_panelOf(box, ws)))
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
  const LayerCards({
    super.key,
    required this.layer,
    required this.only,
    this.pinnedForeign = false,
  });
  final int layer;
  final List<String> only;
  final bool pinnedForeign;
  @override
  Widget build(BuildContext context) => InspectorPane(
    key: ValueKey((layer, pinnedForeign, only.join('|'))),
    layer: layer,
    only: only,
    pinnedForeign: pinnedForeign,
  );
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
