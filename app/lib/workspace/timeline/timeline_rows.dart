// The timeline's rows: the order they are laid out in, what each one shows, and the drag that reorders them.
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ChangeNotifier, VoidCallback;

import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/layers/group_links.dart'
    show groupsByLinkedMember, linkHighlightGroups, linkedMembersOf;
import 'package:motolii/workspace/state/layers/layer_reads.dart'
    show layerValue, layerWord;
import 'package:motolii/workspace/state/timeline/timeline_service.dart'
    as timeline_service;
import 'package:motolii/workspace/state/live_edit.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/row_flags.dart';
import 'package:motolii/workspace/timeline/slip_edit.dart';
import 'package:motolii/workspace/timeline/timeline_media_cache.dart';
import 'package:motolii/workspace/timeline/timeline_metrics.dart';
import 'package:motolii/workspace/timeline/timeline_paint.dart';
import 'package:motolii/workspace/timeline/timeline_viewport.dart';
import 'package:motolii/workspace/state/document/engine_access.dart'
    show projectOpen;

/// The timeline's rows as they are laid out: each layer's own row, then, while it is expanded, a row naming each of
/// its targets and a lane for each of its animated properties.
/// The lanes follow Ableton's automation lanes, where every automated envelope has its own lane.
class TimelineRows extends ChangeNotifier {
  /// The rows of the workspace that `workspaceOf` returns, placed by `viewport`, showing what `media` and `slip`
  /// have read of each layer's file.
  TimelineRows({
    required this._workspaceOf,
    required this._viewport,
    required this._media,
    required this._slip,
  });

  final WorkspaceController? Function() _workspaceOf;
  final TimelineViewport _viewport;
  final TimelineMediaCache _media;
  final SlipEdit _slip;

  /// The workspace the timeline is shown in, read each time it is needed.
  WorkspaceController? get workspace => _workspaceOf();

  /// The rows in the order [layOut] last placed them, from the top.
  /// `layer` is the index of the row's layer. `value` is the property a lane shows, and null for the layer's own row.
  /// `aim` is set on a row that names one of the layer's targets; such a row has an empty value and no keyframes.
  List<({int layer, String? value, (String, int)? aim})> get order => _order;
  List<({int layer, String? value, (String, int)? aim})> _order = const [];

  /// Most recent laid-out rows produced by [layOut], shared by painter and hit-testing.
  List<TimelineRow> get laidOut => _laidOut;
  List<TimelineRow> _laidOut = const [];

  /// Resolved layer ID per visible row (including pulled-in linked reference bars).
  List<int> get rowLayerIds => [for (final r in _laidOut) r.id];

  double _lift = 0; // how far a label row has been carried up or down
  int? _draggingLayerId;
  int? _draggingRowIndex;
  Set<int> _draggingDescendants = const {};
  int _cachedBlockRows = 1;
  String _filter = '';
  double? _dragPointerY;

  /// Optional case-insensitive substring filter for the layer list (for navigating 500+ layers).
  String get filter => _filter;
  VoidCallback? onFilterChanged;
  void setFilter(String value) {
    final next = value.trim();
    if (next == _filter) return;
    _filter = next;
    onFilterChanged?.call();
    notifyListeners();
  }

  double _dragViewHeight = 0;
  int _lastDelta = 0;
  double _liftAmount = 0;
  double _shiftProgress = 1;
  Map<int, double> _fromOffsets = const {};
  double? _settleFrom;
  double? _settleTo;
  double _settleStartLift = 1;
  double _settleProgress = 0;
  final _reorderCommit = PendingCommit();

  /// Animation hooks driven by the timeline's State (AbsentMotion lift/slide/drop timings).
  VoidCallback? onLiftStart;
  VoidCallback? onShiftChanged;
  void Function(VoidCallback done)? onDropSettle;

  /// Computes vertical auto-scroll speed (px/s) when dragging near the top or bottom edge of the row viewport.
  static double edgeScrollSpeed(
    double y,
    double viewHeight, {
    double zone = 56,
  }) {
    final reach = math.min(zone, viewHeight / 3);
    if (reach <= 0) return 0;
    final up = reach - y;
    final down = y - (viewHeight - reach);
    final depth = math.max(up, down) / reach;
    if (depth <= 0) return 0;
    final eased = math.min(depth, 1.0);
    final slow = TimelineMetrics.row * 1.0;
    final fast = TimelineMetrics.row * 12.0;
    final speed = slow + (fast - slow) * (eased * eased);
    return up > down ? -speed : speed;
  }

  /// Records the pointer's Y coordinate inside the rows viewport for edge auto-scroll during reorder.
  void setDragPointerY(double y, double viewHeight) {
    _dragPointerY = y;
    _dragViewHeight = viewHeight;
  }

  /// Advances vertical auto-scroll by [dtSeconds] while dragging near the top/bottom edge.
  void autoScrollStep(double dtSeconds) {
    if (_draggingLayerId == null || isSettling) return;
    final y = _dragPointerY;
    if (y == null || _dragViewHeight <= 0) return;
    final speed = edgeScrollSpeed(y, _dragViewHeight);
    if (speed == 0) return;
    final before = _viewport.verticalScroll;
    _viewport.scrollRowsBy(speed * math.min(dtSeconds, 0.1));
    final scrolled = _viewport.verticalScroll - before;
    if (scrolled != 0) reorderBy(scrolled);
  }

  /// Whether a layer row is currently lifted or settling into its drop slot.
  bool get isReordering => _draggingLayerId != null;

  /// Whether the dragged row is currently playing its drop-settle animation.
  bool get isSettling => _settleFrom != null;

  /// The index in [order] of the layer row being drag-reordered, or null when idle.
  int? get draggingRowIndex => _draggingRowIndex;

  /// Lift progress (0..1) controlling row elevation, scale, shadow, and background dim.
  double get liftAmount => _liftAmount;

  /// Updates lift progress (0..1) during drag pickup.
  void setLiftProgress(double t) {
    if (_draggingLayerId == null || isSettling) return;
    _liftAmount = t.clamp(0.0, 1.0);
    notifyListeners();
  }

  /// Advances the sibling-row slide animation (0..1).
  void setShiftProgress(double t) {
    if (_draggingLayerId == null) return;
    _shiftProgress = t.clamp(0.0, 1.0);
    notifyListeners();
  }

  /// Advances the drop-settle animation (0..1), lowering the row cleanly into its slot.
  void setDropProgress(double t) {
    if (!isSettling) return;
    _settleProgress = t.clamp(0.0, 1.0);
    _liftAmount = _settleStartLift * (1.0 - _settleProgress);
    notifyListeners();
  }

  /// Live vertical offset in pixels for the lifted row (clamped, or eased during drop-settle).
  double get dragOffsetY {
    final row = _draggingRowIndex;
    if (row == null || _order.isEmpty) return 0;
    if (_settleFrom != null && _settleTo != null) {
      return _settleFrom! + (_settleTo! - _settleFrom!) * _settleProgress;
    }
    final minLift = -row * TimelineMetrics.row;
    final maxLift = (_order.length - 1 - row) * TimelineMetrics.row;
    return _lift.clamp(minLift, maxLift);
  }

  /// True when [rowIndex] is part of the currently dragged row block (lead row, multi-selected peers, or descendants).
  bool isDraggingRow(int rowIndex) => _isDraggingMemberRow(rowIndex);

  bool _isDraggingMemberRow(int rowIndex) {
    final dragRow = _draggingRowIndex;
    if (dragRow == null || rowIndex < 0 || rowIndex >= _order.length) {
      return false;
    }
    if (rowIndex == dragRow) return true;
    // Property lanes and link rows belonging to the dragged layer move with their parent row.
    if (_order[rowIndex].layer == _order[dragRow].layer) return true;
    if (_draggingDescendants.isEmpty) return false;
    final ws = workspace;
    if (ws == null) return false;
    final li = _order[rowIndex].layer;
    if (li < 0 || li >= ws.layers.length) return false;
    return _draggingDescendants.contains(ws.layers[li].id);
  }

  List<int> _visibleLayerRows({bool skipDragMembers = false}) => [
    for (var i = 0; i < _order.length; i++)
      if (_order[i].value == null &&
          (!skipDragMembers ||
              i == _draggingRowIndex ||
              !_isDraggingMemberRow(i)))
        i,
  ];

  /// Signed count of visible layers the dragged row would move past if released now.
  int get dragDeltaLayers {
    final row = _draggingRowIndex;
    if (row == null || _order.isEmpty) return 0;
    if (isSettling) return _lastDelta;
    final layerRows = _visibleLayerRows(skipDragMembers: true);
    final at = layerRows.indexOf(row);
    if (at < 0) return 0;
    final offset = dragOffsetY;
    if (offset > 0) {
      final bottomEdge = (row + 1) * TimelineMetrics.row + offset;
      var passed = 0;
      for (var k = at + 1; k < layerRows.length; k++) {
        if (bottomEdge > (layerRows[k] + 0.5) * TimelineMetrics.row) {
          passed++;
        } else {
          break;
        }
      }
      return passed;
    }
    if (offset < 0) {
      final topEdge = row * TimelineMetrics.row + offset;
      var passed = 0;
      for (var k = at - 1; k >= 0; k--) {
        if (topEdge < (layerRows[k] + 0.5) * TimelineMetrics.row) {
          passed--;
        } else {
          break;
        }
      }
      return passed;
    }
    return 0;
  }

  int _targetBoundaryRow(int dragRow, int by) {
    final layerRows = _visibleLayerRows(skipDragMembers: true);
    final at = layerRows.indexOf(dragRow);
    if (at < 0) return dragRow;
    final target = (at + by).clamp(0, layerRows.length - 1);
    if (by < 0) return layerRows[target];
    return target + 1 < layerRows.length
        ? layerRows[target + 1]
        : _order.length;
  }

  /// Target vertical displacement in pixels for row [rowIndex] while dragging.
  double rowVisualOffset(int rowIndex) {
    final dragRow = _draggingRowIndex;
    if (dragRow == null || _order.isEmpty) return 0;
    if (_isDraggingMemberRow(rowIndex)) return dragOffsetY;
    final by = dragDeltaLayers;
    if (by == 0) return 0;
    final boundary = _targetBoundaryRow(dragRow, by);
    final blockRows = _cachedBlockRows;
    if (by < 0) {
      if (rowIndex >= boundary && rowIndex < dragRow) {
        return TimelineMetrics.row * blockRows;
      }
    } else {
      final dragLayer = _order[dragRow].layer;
      if (rowIndex > dragRow &&
          rowIndex < boundary &&
          _order[rowIndex].layer != dragLayer) {
        return -TimelineMetrics.row * blockRows;
      }
    }
    return 0;
  }

  /// Eased vertical displacement for row [rowIndex], shared by tracks and labels.
  double animatedRowOffset(int rowIndex) {
    final target = rowVisualOffset(rowIndex);
    if (rowIndex == _draggingRowIndex || _shiftProgress >= 1.0) return target;
    final from = _fromOffsets[rowIndex] ?? 0.0;
    return from + (target - from) * _shiftProgress;
  }

  /// The lane for the property [name] of [l]: its keyframe times and values as the window last read them.
  TimelineRow laneRow(
    Layer l,
    String name, {
    List<GroupRail> groupRails = const [],
    RowFlags? flags,
    bool? anySolo,
  }) {
    final ws = workspace!, f = flags ?? RowFlags(ws);
    final solo = anySolo ?? f.anySolo;
    final lane = l.lanes.where((a) => a.name == name).firstOrNull;
    if (lane == null) {
      return TimelineRow(
        id: l.id,
        name: name,
        kind: l.kind,
        inF: l.inF,
        outF: l.outF,
        keys: const [],
        picked: const {},
        lane: const [],
        groupRails: groupRails,
      );
    }
    final keys = [
      for (final s in lane.at) (s * ws.composition.frameRate).round(),
    ];
    final lo = lane.values.fold(double.infinity, math.min),
        hi = lane.values.fold(-double.infinity, math.max);
    return TimelineRow(
      id: l.id,
      name: name,
      kind: l.kind,
      inF: l.inF,
      outF: l.outF,
      keys: keys,
      picked: {
        for (final k in ws.keys)
          if (k.layer == l.id && (k.property == null || k.property == name))
            k.frame,
      },
      tone: l.tone,
      dim: f.isEffectivelyHidden(l.id) || (solo && !f.isEffectivelySolo(l.id)),
      locked: f.isEffectivelyLocked(l.id),
      lane: [
        for (final (i, v) in lane.values.indexed)
          (keys[i], hi > lo ? (v - lo) / (hi - lo) : .5),
      ],
      laneWays: lane.curves,
      laneOn: {
        for (final s in ws.stretches)
          if (s.layer == l.id && s.name == name)
            if (keys.indexOf(s.from) case final idx when idx >= 0) idx,
      },
      groupRails: groupRails,
    );
  }

  /// Places the rows of the project as it is now, and returns each row as it is drawn, in the same order as [order].
  List<TimelineRow> layOut() {
    final ws = workspace!;
    final away = ws.foldedAway, flags = RowFlags(ws), anySolo = flags.anySolo;
    final sel = ws.selected,
        picks = ws.keys,
        ids = {for (final l in ws.layers) l.id},
        lit = {
          ...ws.many,
          for (final p in [?sel, ...ws.many]) ?away[p],
        };
    _media.prune(ids);
    // Reuse ProjectReader's O(1) index when synchronized with ws.layers (falls back for tests mutating ws.layers directly).
    final projById = ws.project.byId;
    final byId =
        projById.length == ws.layers.length &&
            ws.layers.every((l) => identical(projById[l.id], l))
        ? projById
        : {for (final l in ws.layers) l.id: l};

    Set<int>? matched;
    if (_filter.isNotEmpty) {
      final q = _filter.toLowerCase();
      matched = <int>{};
      for (final l in ws.layers) {
        final textBody = l.kind == LayerKind.text
            ? layerWord(ws, l.id, 'text').toLowerCase()
            : '';
        if (l.name.toLowerCase().contains(q) ||
            l.kind.name.toLowerCase().contains(q) ||
            textBody.contains(q)) {
          matched.add(l.id);
          // Keep parent groups visible so nested matches stay intelligible.
          for (final p in l.ancestors(byId)) {
            matched.add(p.id);
          }
        }
      }
    }

    _order = [
      for (final (i, l) in ws.layers.indexed)
        if (!away.containsKey(l.id) &&
            (matched == null || matched.contains(l.id))) ...[
          (layer: i, value: null, aim: null),
          // Show every layer's own animated property lanes directly under its row (Groups included).
          if (ws.lanesOpen(l.id))
            for (final a in l.lanes) (layer: i, value: a.name, aim: null),
          if (l.kind == LayerKind.group
              ? ws.groupOpen(l.id)
              : ws.lanesOpen(l.id))
            for (final a in l.links) (layer: i, value: '', aim: a),
        ],
    ];
    // Pre-group picked keyframes by layer id so 10,000 layers x 1,000 keys stays O(N + K).
    final picksByLayer = <int, Set<int>>{};
    for (final k in picks) {
      (picksByLayer[k.layer] ??= <int>{}).add(k.frame);
    }

    final groupsByMember = groupsByLinkedMember(ws.layers);
    final selectedIds = <int>{?sel, ...ws.many};
    final highlightByLayer = linkHighlightGroups(ws.layers, selectedIds);
    // Collect descendant and linked-member preview clips and counts per group in one pass.
    final groupClipsById = <int, List<GroupPreviewClip>>{};
    final groupClipIdsById = <int, Set<int>>{};
    final groupCountById = <int, int>{};
    for (final l in ws.layers) {
      final ancs = [
        for (final p in l.ancestors(byId))
          if (p.kind == LayerKind.group) p,
      ];
      final linkedGroups = groupsByMember[l.id] ?? const <Layer>[];
      if (ancs.isEmpty && linkedGroups.isEmpty) continue;
      final isDim =
          (l.kind == LayerKind.audio
              ? flags.isAudioMuted(l.id)
              : flags.isEffectivelyHidden(l.id)) ||
          (anySolo && !flags.isEffectivelySolo(l.id));
      void addClip(int groupId) {
        if (l.kind == LayerKind.group) return;
        final seen = groupClipIdsById[groupId] ??= <int>{};
        if (!seen.add(l.id)) return;
        (groupClipsById[groupId] ??= <GroupPreviewClip>[]).add((
          id: l.id,
          inF: l.inF,
          outF: l.outF,
          color: l.tone,
          dim: isDim,
          keys: l.keys,
        ));
      }

      for (final g in ancs) {
        groupCountById[g.id] = (groupCountById[g.id] ?? 0) + 1;
        addClip(g.id);
      }
      for (final g in linkedGroups) {
        addClip(g.id);
      }
    }

    // Track the last visible row inside each open group so bracket rails terminate with a crisp bottom hook.
    final rowAncestorGroups = <List<Layer>>[];
    final lastRowOfGroup = <int, int>{};
    for (var i = 0; i < _order.length; i++) {
      final l = ws.layers[_order[i].layer];
      final isLinkedGhost =
          _order[i].aim?.$1 == 'Linked' && l.kind == LayerKind.group;
      final groups = [
        ...[
          for (final p in l.ancestors(byId))
            if (p.kind == LayerKind.group) p,
        ].reversed,
        if (isLinkedGhost) l,
      ];
      rowAncestorGroups.add(groups);
      for (final g in groups) {
        lastRowOfGroup[g.id] = i;
      }
    }

    List<GroupRail> railsFor(int rowIdx) => [
      for (final g in rowAncestorGroups[rowIdx])
        (color: g.tone, isLast: lastRowOfGroup[g.id] == rowIdx),
    ];

    /// Extracts standard opacity fade-in / fade-out frame spans from the
    /// layer's existing `opacity` keyframe lane (zero duplicate properties).
    (int, int) opacityFadesOf(Layer l, double fps) {
      final lane = l.lanes.where((a) => a.name == 'opacity').firstOrNull;
      if (lane == null ||
          lane.at.length < 2 ||
          lane.values.length != lane.at.length) {
        return (0, 0);
      }
      final frames = [for (final s in lane.at) (s * fps).round()];
      var fIn = 0, fOut = 0;
      if ((frames.first - l.inF).abs() <= 1 &&
          lane.values.first <= 0.05 &&
          lane.values[1] >= 0.95 &&
          frames[1] > l.inF &&
          frames[1] <= l.outF) {
        fIn = frames[1] - l.inF;
      }
      final n = frames.length;
      if ((frames.last - l.outF).abs() <= 1 &&
          lane.values.last <= 0.05 &&
          lane.values[n - 2] >= 0.95 &&
          frames[n - 2] >= l.inF &&
          frames[n - 2] < l.outF) {
        fOut = l.outF - frames[n - 2];
      }
      return (fIn, fOut);
    }

    TimelineRow buildLayerRow(Layer l, int rowIdx, {bool linkedGhost = false}) {
      final (fadeIn, fadeOut) = opacityFadesOf(
        l,
        ws.composition.frameRate.toDouble(),
      );
      final wave = _media.waveOf(ws, l);
      final audio =
          l.kind == LayerKind.audio ||
          (l.media != null && !l.media!.still) ||
          wave != null;
      final vol = audio && projectOpen(ws)
          ? layerValue(ws, l.id, 'volume', ws.frame / ws.composition.frameRate)
          : null;
      final audioMuted =
          audio && (flags.isAudioMuted(l.id) || (vol != null && vol <= 0.001));
      final isGroup = l.kind == LayerKind.group;
      return TimelineRow(
        id: l.id,
        name: l.name,
        kind: l.kind,
        inF: l.inF,
        outF: l.outF,
        keys: l.keys,
        stretches: l.stretches,
        picked: picksByLayer[l.id] ?? const <int>{},
        selected: l.id == sel || lit.contains(l.id),
        dim:
            (l.kind == LayerKind.audio
                ? audioMuted
                : flags.isEffectivelyHidden(l.id)) ||
            (anySolo && !flags.isEffectivelySolo(l.id)),
        locked: flags.isEffectivelyLocked(l.id),
        clipped: l.clipped,
        hasAudio: audio,
        audioMuted: audioMuted,
        wave: wave,
        frames: _media.framesOf(ws, l),
        form: l.form?.shape,
        fill: l.form?.colour,
        outline: l.form?.outline ?? false,
        tone: l.tone,
        whole: _slip.wholeOf(ws, l),
        groupClips: isGroup && !linkedGhost
            ? (groupClipsById[l.id] ?? const [])
            : const [],
        groupCount: isGroup && !linkedGhost ? (groupCountById[l.id] ?? 0) : 0,
        groupOpen:
            isGroup &&
            !linkedGhost &&
            ws.groupOpen(l.id) &&
            lastRowOfGroup.containsKey(l.id),
        groupRole: _groupRoleOf(ws, l, linkedGhost: linkedGhost),
        copyBehind: _isCopyBehindLayer(ws, l),
        groupRails: railsFor(rowIdx),
        linkedGroupColors: [
          for (final g in groupsByMember[l.id] ?? const <Layer>[]) g.tone,
        ],
        linkedMemberCount: isGroup && !linkedGhost
            ? linkedMembersOf(l).length
            : 0,
        linkHighlight: highlightByLayer[l.id]?.tone,
        linkedGhost: linkedGhost,
        fadeIn: fadeIn,
        fadeOut: fadeOut,
      );
    }

    return _laidOut = <TimelineRow>[
      for (var i = 0; i < order.length; i++)
        if (order[i].aim case ('Linked', final memberId)?
            when byId[memberId] != null)
          buildLayerRow(byId[memberId]!, i, linkedGhost: true)
        else if (order[i].value case final n?)
          laneRow(
            ws.layers[order[i].layer],
            n,
            groupRails: railsFor(i),
            flags: flags,
            anySolo: anySolo,
          )
        else
          buildLayerRow(ws.layers[order[i].layer], i),
    ];
  }

  /// The row at vertical position [y]: its index, its layer, and the property it shows.
  /// The property is null for the layer's own row (and for pulled-in linked reference bars, which edit the linked layer directly).
  ({int i, Layer l, String? value})? rowAt(double y) {
    final ws = workspace;
    if (ws == null) return null;
    final i = ((y + _viewport.verticalScroll) / TimelineMetrics.row).floor();
    if (i < 0 || i >= order.length) return null;
    final entry = order[i];
    if (entry.aim case ('Linked', final memberId)?) {
      final member =
          ws.project.byId[memberId] ??
          ws.layers.where((l) => l.id == memberId).firstOrNull;
      if (member != null) return (i: i, l: member, value: null);
    }
    final li = entry.layer;
    if (li < 0 || li >= ws.layers.length) return null;
    return (i: i, l: ws.layers[li], value: entry.value);
  }

  /// How many layers a row dragged by [by] rows moves past. A collapsed group counts as itself plus all its members.
  int _places(WorkspaceController ws, Layer l, int by) {
    final away = ws.foldedAway,
        seen = [
          for (final o in order)
            if (o.value == null &&
                !_draggingDescendants.contains(ws.layers[o.layer].id))
              ws.layers[o.layer].id,
        ],
        at = seen.indexOf(l.id);
    if (at < 0) return 0;
    final past = by > 0
        ? seen.sublist(at + 1, math.min(at + 1 + by, seen.length))
        : seen.sublist(math.max(0, at + by), at);
    return past.fold(
      0,
      (n, id) => n + 1 + away.values.where((g) => g == id).length,
    );
  }

  /// A drag of a row's label up or down starts, lifting the row (and any multi-selected peers / descendants) in depth.
  void reorderStart(Layer l, int rowIndex) {
    if (isSettling) return;
    _reorderCommit.reset();
    _draggingLayerId = l.id;
    _draggingRowIndex = rowIndex;
    final ws = workspace;
    if (ws != null) {
      final seeds = <int>{
        l.id,
        if (ws.many.length > 1 && ws.many.contains(l.id)) ...ws.many,
      };
      final byId = {for (final k in ws.layers) k.id: k};
      _draggingDescendants = {
        for (final k in ws.layers)
          if (k.id != l.id &&
              (seeds.contains(k.id) ||
                  k.ancestors(byId).any((p) => seeds.contains(p.id))))
            k.id,
      };
    } else {
      _draggingDescendants = const {};
    }
    var count = 1;
    for (var i = 0; i < _order.length; i++) {
      if (i != rowIndex && _isDraggingMemberRow(i)) count++;
    }
    _cachedBlockRows = count;
    _dragPointerY = null;
    _lift = 0;
    _lastDelta = 0;
    _shiftProgress = 1;
    _fromOffsets = const {};
    _settleFrom = null;
    _settleTo = null;
    _settleProgress = 0;
    if (onLiftStart != null) {
      _liftAmount = 0;
      onLiftStart!();
    } else {
      _liftAmount = 1;
    }
    notifyListeners();
  }

  /// The label being dragged was carried [dy] pixels further down, or up when negative.
  void reorderBy(double dy) {
    if (_draggingLayerId == null || isSettling) return;
    final prevOffsets = <int, double>{
      for (var i = 0; i < _order.length; i++)
        if (i != _draggingRowIndex) i: animatedRowOffset(i),
    };
    _lift += dy;
    final nextDelta = dragDeltaLayers;
    if (nextDelta != _lastDelta) {
      _lastDelta = nextDelta;
      _fromOffsets = prevOffsets;
      if (onShiftChanged != null) {
        _shiftProgress = 0;
        onShiftChanged!();
      } else {
        _shiftProgress = 1;
      }
    }
    notifyListeners();
  }

  void _clearReorderState() {
    _draggingLayerId = null;
    _draggingRowIndex = null;
    _draggingDescendants = const {};
    _dragPointerY = null;
    _lift = 0;
    _lastDelta = 0;
    _liftAmount = 0;
    _shiftProgress = 1;
    _fromOffsets = const {};
    _settleFrom = null;
    _settleTo = null;
    _settleProgress = 0;
    notifyListeners();
  }

  /// Infers the target group parent (0 = root) when dropping [movingIds] at [boundary] in [_order].
  int _inferredParentAt(
    WorkspaceController ws,
    Set<int> movingIds,
    int boundary,
  ) {
    Layer? prevLayer;
    for (var i = boundary - 1; i >= 0; i--) {
      if (_order[i].value != null) continue;
      final cand = ws.layers[_order[i].layer];
      if (!movingIds.contains(cand.id)) {
        prevLayer = cand;
        break;
      }
    }
    if (prevLayer == null) return 0;
    // Dropping directly below an expanded group places the layer inside it.
    if (prevLayer.kind == LayerKind.group && ws.groupOpen(prevLayer.id)) {
      return prevLayer.id;
    }
    // Dropping after a child of a group keeps it in that group only if the next layer is
    // also in that group, or if the dragged layer wasn't being pulled out to the very bottom.
    final prevParent = prevLayer.parent ?? 0;
    if (prevParent == 0) return 0;
    Layer? nextLayer;
    for (var i = boundary; i < _order.length; i++) {
      if (_order[i].value != null) continue;
      final cand = ws.layers[_order[i].layer];
      if (!movingIds.contains(cand.id)) {
        nextLayer = cand;
        break;
      }
    }
    if (nextLayer == null) return 0;
    final byId = {for (final l in ws.layers) l.id: l};
    final nextInSame =
        nextLayer.parent == prevParent ||
        nextLayer.ancestors(byId).any((p) => p.id == prevParent);
    return nextInSame ? prevParent : 0;
  }

  void _finishReorder(Layer? commitLayer, int by) {
    final ws = workspace;
    final dragRow = _draggingRowIndex;
    if (commitLayer != null &&
        dragRow != null &&
        ws != null &&
        projectOpen(ws) &&
        by != 0) {
      final movingIds = <int>{commitLayer.id, ..._draggingDescendants};
      final boundary = _targetBoundaryRow(dragRow, by);
      final inferred = _inferredParentAt(ws, movingIds, boundary);
      final targetParent = movingIds.contains(inferred) ? 0 : inferred;
      final token = _reorderCommit.start();
      if (movingIds.length > 1) {
        int? insertBefore;
        for (var i = boundary; i < _order.length; i++) {
          if (_order[i].value != null) continue;
          final candidate = ws.layers[_order[i].layer].id;
          if (!movingIds.contains(candidate)) {
            insertBefore = candidate;
            break;
          }
        }
        // Only reparent top-level items of the moved block (preserve internal group hierarchy).
        final reparent = <int, int>{};
        for (final l in ws.layers) {
          if (!movingIds.contains(l.id)) continue;
          if (l.parent != null && movingIds.contains(l.parent)) continue;
          if ((l.parent ?? 0) != targetParent) reparent[l.id] = targetParent;
        }
        ws.after(
          timeline_service.reorderLayers(
            ws,
            movingIds,
            insertBefore,
            reparent: reparent,
          ),
          (_, _) {
            if (_reorderCommit.finish(token)) _clearReorderState();
          },
        );
        return;
      }
      final newParent = (commitLayer.parent ?? 0) != targetParent
          ? targetParent
          : null;
      // Hold settled visual offsets until the engine's reordered snapshot arrives to prevent a 1-frame snap-back flicker.
      ws.after(
        timeline_service.reorderLayer(
          ws,
          commitLayer.id,
          (by > 0 ? -1 : 1) * _places(ws, commitLayer, by).toDouble(),
          newParent: newParent,
        ),
        (_, _) {
          if (_reorderCommit.finish(token)) _clearReorderState();
        },
      );
      return;
    }
    _clearReorderState();
  }

  double _landingOffset(int dragRow, int by) {
    if (by == 0) return 0;
    final boundary = _targetBoundaryRow(dragRow, by);
    final slotRow = by < 0 ? boundary : math.max(0, boundary - 1);
    return (slotRow - dragRow) * TimelineMetrics.row;
  }

  /// The drag of the label of [l] ended: settles the lifted row smoothly into its slot, then commits.
  void reorderEnd(Layer l) {
    final dragRow = _draggingRowIndex;
    if (dragRow == null || isSettling) return;
    final by = dragDeltaLayers;
    _lastDelta = by;
    if (onDropSettle != null) {
      _settleFrom = dragOffsetY;
      _settleTo = _landingOffset(dragRow, by);
      _settleStartLift = _liftAmount;
      _settleProgress = 0;
      notifyListeners();
      onDropSettle!(() => _finishReorder(l, by));
    } else {
      _finishReorder(l, by);
    }
  }

  /// Escape pressed while dragging: settles back to the original slot without reordering.
  void reorderCancel() {
    final dragRow = _draggingRowIndex;
    if (dragRow == null || isSettling) return;
    if (onDropSettle != null) {
      _lastDelta = 0;
      _fromOffsets = const {};
      _shiftProgress = 1;
      _settleFrom = dragOffsetY;
      _settleTo = 0;
      _settleStartLift = _liftAmount;
      _settleProgress = 0;
      notifyListeners();
      onDropSettle!(() => _finishReorder(null, 0));
    } else {
      _finishReorder(null, 0);
    }
  }
}

/// Concise compositing role badge for Group rows in the Timeline (`Mask`, `Excl`, `Each`, or `''`).
String _groupRoleOf(
  WorkspaceController ws,
  Layer l, {
  required bool linkedGhost,
}) {
  if (l.kind != LayerKind.group || linkedGhost) return '';
  final mask = layerWord(ws, l.id, 'group_mask').trim().toLowerCase();
  if (mask == 'mask') return 'Mask';
  if (mask == 'exclude') return 'Excl';
  if (layerWord(ws, l.id, 'group_apply').trim().toLowerCase() == 'each') {
    return 'Each';
  }
  return '';
}

bool _isCopyBehindLayer(WorkspaceController ws, Layer l) =>
    l.kind == LayerKind.shape &&
    layerWord(ws, l.id, 'fill').trim().toLowerCase() == 'behind';
