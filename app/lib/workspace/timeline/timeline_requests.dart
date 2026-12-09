// Timeline commands, ruler clicks/context menus, and renaming in place.
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'package:motolii/skin/layer_colors.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/overlays/context_menu.dart';
import 'package:motolii/widgets/gestures/text_gestures.dart';
import 'package:motolii/workspace/commands/layer_menu.dart';
import 'package:motolii/workspace/commands/keymap.dart'
    show deleteKeyLabel, keyLabel;
import 'package:motolii/workspace/workspace.dart' show WorkspaceState;
import 'package:motolii/workspace/commands/panel_requests.dart'
    show PanelRequests;
import 'package:motolii/workspace/state/document/document_reads.dart'
    show isConnected;
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/timeline/timeline_service.dart'
    as timeline_service;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/ruler_marks.dart';
import 'package:motolii/workspace/timeline/timeline_hit.dart';
import 'package:motolii/workspace/timeline/timeline_metrics.dart';
import 'package:motolii/workspace/timeline/timeline_rows.dart';
import 'package:motolii/workspace/timeline/timeline_selection.dart'
    show selectTimelineStretch;
import 'package:motolii/workspace/timeline/timeline_viewport.dart';

mixin TimelineRequests<T extends StatefulWidget> on State<T> {
  WorkspaceController? get workspace;
  TimelineViewport get viewport;
  RulerMarks get ruler;
  TimelineRows get rows;

  void setZoom(double z, {int? anchor, double? scroll, bool animate = true});
  void fitView();

  final rulerMenu = GlobalKey<ContextMenuState>();
  final trackMenu = GlobalKey<ContextMenuState>();
  final labelMenu = GlobalKey<ContextMenuState>();
  (double, String)? naming;
  final markText = ValueNotifier<String>('');

  void nameDone(String? said) {
    final was = naming, ws = workspace!, words = said?.trim() ?? '';
    if (was == null) return;
    setState(() => naming = null);
    if (words.isNotEmpty && words != was.$2 && isConnected(ws)) {
      ws.after(timeline_service.addMarker(ws, was.$1, words));
    }
  }

  (double, double)? _before;
  int? _renaming;
  PanelRequests? _boundRequests;

  void listenForRequests([WorkspaceController? ws]) {
    final next = (ws ?? workspace)?.requests;
    if (next == _boundRequests) return;
    _boundRequests?.timelineRequest.removeListener(_heard);
    _boundRequests?.renameRequested.removeListener(_rename);
    _boundRequests = next;
    _boundRequests?.timelineRequest.addListener(_heard);
    _boundRequests?.renameRequested.addListener(_rename);
  }

  void disposeRequests() {
    _boundRequests?.timelineRequest.removeListener(_heard);
    _boundRequests?.renameRequested.removeListener(_rename);
    _boundRequests = null;
    markText.dispose();
  }

  void _heard() {
    final ws = workspace;
    if (!mounted || ws == null || !isConnected(ws)) return;
    switch (ws.requests.timelineRequest.value.$1) {
      case 'loop':
        setState(() => timeline_service.toggleLooping(ws));
      case 'loopSync':
        setState(() => timeline_service.syncLoopPreference(ws));
      case 'in':
        setZoom(viewport.zoom * 1.5);
      case 'out':
        setZoom(viewport.zoom / 1.5);
      case 'fit':
        fitView();
      case 'selection':
        final frames = ws.keys.isNotEmpty
            ? [for (final k in ws.keys) k.frame]
            : [
                if (ws.layer case final l?) ...[l.inF, l.outF],
              ];
        if (frames.isEmpty) return;
        final a = frames.reduce((p, q) => p < q ? p : q),
            b = frames.reduce((p, q) => p > q ? p : q),
            span = (b - a).clamp(6, viewport.span);
        _before ??= (viewport.zoom, viewport.scroll);
        setZoom(viewport.span / (span * 1.2), scroll: a - span * .1);
      case 'back':
        if (_before case (final z, final s)?) {
          _before = null;
          setZoom(z, scroll: s);
        }
    }
  }

  // Playback must be stopped first so the clock restarts at the new frame.
  void _playAt(int f) {
    final ws = workspace!;
    ws.playing = false;
    ws.frame = f;
    ws.playing = true;
  }

  /// On a marker: selects it. Elsewhere (including work-area band click): moves the playhead and stops playback.
  void rulerTap(Offset p) {
    final ws = workspace;
    if (ws == null) return;
    final int f;
    if (ruler.flagAt(p) case final flag?) {
      ws.requests.selectedMarker.value = flag;
      f = (flag.$1 * ws.composition.frameRate).round();
    } else {
      ws.requests.selectedMarker.value = null;
      f = viewport.view.frameAt(p.dx).round().clamp(0, ws.composition.duration);
    }
    ws
      ..playing = false
      ..frame = f;
  }

  /// Double-click: on a marker renames it, on the work-area band resets the work area, elsewhere fits the timeline.
  void rulerDouble(Offset p) {
    final ws = workspace;
    if (ruler.flagAt(p) case final flag?) {
      ws?.requests.selectedMarker.value = flag;
      return _rename();
    }
    if (p.dy <= TimelineMetrics.band + 2) {
      if (ws != null && isConnected(ws)) {
        final total = ws.composition.duration / ws.composition.frameRate;
        ws.after(timeline_service.setWorkArea(ws, 0.0, total));
      }
      return;
    }
    fitView();
  }

  /// Right-click on the ruler: marker menu or add-marker menu.
  void rulerRight(Offset p) {
    final ws = workspace;
    if (ws == null || !isConnected(ws)) return;
    final fps = ws.composition.frameRate;
    final duration = ws.composition.duration;
    if (ruler.flagAt(p) case final flag?) {
      ws.requests.selectedMarker.value = flag;
      return rulerMenu.currentState?.show(p, [
        ContextMenuItem(
          'Rename…',
          _rename,
          keys: keyLabel(
            context.findAncestorStateOfType<WorkspaceState>()?.keymap.keyOf(
              'thing.rename',
            ),
          ),
        ),
        ContextMenuItem(
          'Play from Here',
          () => _playAt((flag.$1 * fps).round()),
        ),
        const ContextMenuItem.rule(),
        ContextMenuItem('Delete', () {
          ws.requests.selectedMarker.value = null;
          ws.after(timeline_service.removeMarker(ws, flag.$1));
        }, keys: deleteKeyLabel),
        const ContextMenuItem.rule(),
        ContextMenuItem.colors(
          [for (var k = 0; k < 16; k++) labelColor(k)],
          (ws.markColors[flag.$1] ?? 0) - 1,
          (k) => ws.after(timeline_service.recolourMarker(ws, flag.$1, k + 1)),
        ),
      ]);
    }
    final at = viewport.view.frameAt(p.dx).round().clamp(0, duration) / fps,
        taken = ws.marks.any((k) => (k.$1 - at).abs() < 0.5 / fps);
    final total = duration / fps;
    final minSpan = math.max(1 / fps, 0.1);
    final (wFrom, wTo) = ws.work;
    final keys = context.findAncestorStateOfType<WorkspaceState>()?.keymap;
    rulerMenu.currentState?.show(p, [
      ContextMenuItem('Set Work Area Start Here', () {
        final start = at.clamp(0.0, math.max(0.0, total - minSpan)).toDouble();
        final end = wTo > start + minSpan
            ? wTo
            : math.min(total, start + minSpan);
        ws.after(timeline_service.setWorkArea(ws, start, end));
      }, keys: keyLabel(keys?.keyOf('edit.workStart'))),
      ContextMenuItem('Set Work Area End Here', () {
        final end = at.clamp(math.min(total, minSpan), total).toDouble();
        final start = wFrom < end - minSpan
            ? wFrom
            : math.max(0.0, end - minSpan);
        ws.after(timeline_service.setWorkArea(ws, start, end));
      }, keys: keyLabel(keys?.keyOf('edit.workEnd'))),
      ContextMenuItem(
        'Reset Work Area',
        () => ws.after(timeline_service.setWorkArea(ws, 0.0, total)),
        keys: keyLabel(keys?.keyOf('edit.workReset')),
      ),
      const ContextMenuItem.rule(),
      ContextMenuItem(
        'Add Marker',
        taken ? null : () => _addMark(at, named: false),
        why: 'One is here',
      ),
      ContextMenuItem(
        'Add Marker and Name…',
        taken ? null : () => _addMark(at, named: true),
        why: 'One is here',
      ),
      if (ws.beats != null)
        ContextMenuItem(
          'Set 1.1.1 Here',
          () => ws.after(
            timeline_service.setBeatGridStart(ws, at),
            (_, _) => ws.reread(),
          ),
        ),
    ]);
  }

  void trackRight(Offset p) {
    final ws = workspace;
    if (ws == null) return;
    switch (hitTestTrack(ws: ws, viewport: viewport, rows: rows, p: p)) {
      case LaneKeyHit(:final layer, :final property, :final frame):
        final key = (layer: layer.id, frame: frame, property: property);
        if (!ws.keys.contains(key)) ws.pickKey(key);
        trackMenu.currentState?.show(p, keyframeContextMenu(context, ws));
      case BarKeyHit(:final layer, :final frame):
        final key = (layer: layer.id, frame: frame, property: null);
        if (!ws.keys.contains(key)) ws.pickKey(key);
        trackMenu.currentState?.show(p, keyframeContextMenu(context, ws));
      case LaneStretchHit(
        :final layer,
        :final property,
        :final fromFrame,
        :final laneFrames,
      ):
        if (!ws.stretches.any(
          (s) =>
              s.layer == layer.id && s.name == property && s.from == fromFrame,
        )) {
          selectTimelineStretch(
            ws,
            layer.id,
            property,
            fromFrame,
            laneFrames: laneFrames,
            add: false,
            span: false,
          );
        }
        trackMenu.currentState?.show(p, keyframeContextMenu(context, ws));
      case LaneBlankHit():
        trackMenu.currentState?.show(p, keyframeContextMenu(context, ws));
      case BarTrimHit(:final layer) || BarBodyHit(:final layer):
        trackMenu.currentState?.show(p, layerContextMenu(context, ws, layer));
      case EmptyTrackHit(:final layer, :final locked):
        if (layer != null && locked) {
          final f = viewport.view.frameAt(p.dx);
          if (f >= layer.inF && f <= layer.outF) {
            trackMenu.currentState?.show(
              p,
              layerContextMenu(context, ws, layer),
            );
            return;
          }
        }
        trackMenu.currentState?.show(p, emptyContextMenu(context, ws));
      case StretchHandleHit() || BarSlipHit():
        trackMenu.currentState?.show(p, emptyContextMenu(context, ws));
    }
  }

  void labelRight(Layer l, Offset global) {
    final menu = labelMenu.currentState, ws = workspace;
    if (menu == null || ws == null) return;
    menu.show(
      (menu.context.findRenderObject() as RenderBox).globalToLocal(global),
      layerContextMenu(context, ws, l),
    );
  }

  void labelLink(Layer l, Offset global) {
    final menu = labelMenu.currentState, ws = workspace;
    if (menu == null || ws == null) return;
    menu.show(
      (menu.context.findRenderObject() as RenderBox).globalToLocal(global),
      layerLinkMenu(ws, l),
    );
  }

  /// Adds a marker at the playhead; if one is there, deletes it.
  void setMark() {
    final ws = workspace;
    if (ws == null || !isConnected(ws)) return;
    final fps = ws.composition.frameRate;
    if (ws.marks.where((k) => (k.$1 * fps).round() == ws.frame).firstOrNull
        case (final was, _)?) {
      ws.requests.selectedMarker.value = null;
      return ws.after(timeline_service.removeMarker(ws, was));
    }
    _addMark(ws.frame / fps, named: false);
  }

  void _addMark(double at, {required bool named}) {
    final ws = workspace!, marks = ws.marks;
    var n = marks.length + 1;
    while (marks.any((k) => k.$2 == 'M$n')) {
      n++;
    }
    ws.after(timeline_service.addMarker(ws, at, 'M$n'), (done, _) {
      if (!done || !mounted) return;
      ws.requests.selectedMarker.value = (at, 'M$n');
      if (named) _rename();
    });
  }

  void startRenameLayer(int id) {
    if (!mounted) return;
    workspace?.requests.selectedMarker.value = null;
    setState(() => _renaming = id);
  }

  void _rename() {
    final ws = workspace;
    if (!mounted || ws == null) return;
    if (ws.requests.selectedMarker.value case final flag?) {
      markText.value = flag.$2;
      setState(() => naming = flag);
      return;
    }
    if (ws.layer == null) return;
    setState(() => _renaming = ws.layer!.id);
  }

  void _renamed(int id, String? said) {
    final ws = workspace, words = said?.trim() ?? '';
    setState(() => _renaming = null);
    final was = ws?.layers.where((l) => l.id == id).firstOrNull?.name;
    if (words.isNotEmpty && words != was && ws != null && isConnected(ws)) {
      ws.after(timeline_service.renameLayer(ws, id, words));
    }
  }

  /// The name field over the row being renamed. Enter commits; Esc cancels.
  Widget? renameField(int i, int id, double top) => _renaming != id
      ? null
      : Positioned(
          left: Shape.s(28),
          right: Shape.s(4),
          top: top + Shape.s(4),
          height: TimelineMetrics.row - Shape.s(8),
          child: Container(
            color: Grey.g91,
            padding: EdgeInsets.symmetric(horizontal: Shape.s(4)),
            alignment: Alignment.centerLeft,
            child: TypedField(
              key: ValueKey('ws-tl-rename-$id'),
              text:
                  workspace?.layers
                      .where((l) => l.id == id)
                      .firstOrNull
                      ?.name ??
                  '',
              style: TextStyles.label(Grey.g13).bold,
              cursor: Grey.g13,
              take: true,
              escapes: true,
              onDone: (said) => _renamed(id, said),
            ),
          ),
        );
}
