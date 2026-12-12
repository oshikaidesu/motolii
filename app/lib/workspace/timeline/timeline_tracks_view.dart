// The tracks of the timeline: the ruler, the painted rows with their pointer handling, the overview strip, the playhead drawn over them, the
// box of a selection being dragged and the marker name being edited in place.
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show kMiddleMouseButton;
import 'package:flutter/widgets.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/overlays/action_hints.dart'
    show ActionHint, ActionHintWidgetExt;
import 'package:motolii/widgets/overlays/context_menu.dart';
import 'package:motolii/widgets/gestures/single_pointer.dart';
import 'package:motolii/widgets/gestures/text_gestures.dart';
import 'package:motolii/widgets/gestures/two_finger_gestures.dart';
import 'package:motolii/workspace/state/timeline/timeline_service.dart'
    as timeline_service;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/slip_edit.dart';
import 'package:motolii/workspace/timeline/timeline_cache_painter.dart';
import 'package:motolii/workspace/timeline/timeline_media_cache.dart';
import 'package:motolii/workspace/timeline/timeline_metrics.dart';
import 'package:motolii/workspace/timeline/timeline_overview.dart';
import 'package:motolii/workspace/timeline/timeline_paint.dart';
import 'package:motolii/workspace/timeline/timeline_ruler_painter.dart';
import 'package:motolii/workspace/timeline/timeline_requests.dart';
import 'package:motolii/workspace/timeline/timeline_summary_row.dart';
import 'package:motolii/workspace/timeline/timeline_tracks_paint.dart';
import 'package:motolii/workspace/timeline/timeline_viewport.dart';
import 'package:motolii/workspace/timeline/track_drag.dart';

/// Mixed into the timeline's State, which provides the drag on the tracks, the media read for the rows and the gestures.
mixin TimelineTracksView<T extends StatefulWidget>
    on State<T>, TimelineRequests<T> {
  /// The bar, keyframe or selection box being dragged on the tracks, and the cursor over them.
  TrackDrag get drag;

  /// Slip editing state (notifies the track painter directly without rebuilding timeline widgets).
  SlipEdit get slip;

  /// The beats, video frames, thumbnails and waveforms read for the rows.
  TimelineMediaCache get media;

  /// The wheel, a two-finger slide and a pinch on the tracks.
  void scrollBy(Offset d, {Offset? at});
  void fingersStart();
  void fingers(Offset by, Offset at);
  void fingersEnd(Offset velocity);
  void pinch(double by, Offset at);

  /// Scrolls the tracks to frame [scroll] from the overview strip.
  void overviewScrollTo(double scroll);

  /// Zooms the lanes from the overview strip's edge-drag, anchored at [anchor].
  void overviewZoom(double zoom, int anchor);

  bool _midPanning = false;

  // The tracks area: the ruler, the painted rows with their pointer handling, the overview strip, and the playhead
  // drawn over them.
  Widget tracks(WorkspaceController ws, List<TimelineRow> drawn) {
    final summary = TimelineSummaryData.of(ws);
    final summaryHeight = summary != null ? TimelineMetrics.row : 0.0;
    return LayoutBuilder(
      builder: (context, box) {
        viewport.layout(
          trackWidth: box.maxWidth,
          rowsHeight: math.max(
            0,
            box.maxHeight -
                TimelineMetrics.ruler -
                summaryHeight -
                TimelineMetrics.overview,
          ),
          rows: drawn.length,
        );
        return ClipRect(
          child: Stack(
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ContextMenu(
                    key: rulerMenu,
                    child: ValueListenableBuilder<MouseCursor>(
                      valueListenable: ruler.cursorNotifier,
                      builder: (_, cursor, child) => MouseRegion(
                        cursor: cursor,
                        onHover: (e) => ruler.hover(e.localPosition),
                        onExit: (_) => ruler.clearHover(),
                        child: child,
                      ),
                      child: SinglePointerSurface(
                        key: const ValueKey('ws-tl-ruler'),
                        onDown: ruler.pointerDown,
                        onMove: ruler.pointerMove,
                        onUp: (pointer, p) => ruler.pointerUp(
                          pointer,
                          p,
                          onTap: rulerTap,
                          onDoubleTap: rulerDouble,
                        ),
                        onCancel: ruler.pointerCancel,
                        onSecondaryDown: rulerRight,
                        child: ClipRect(
                          child: SizedBox(
                            height: TimelineMetrics.ruler,
                            child: CustomPaint(
                              painter: TimelineRulerPainter(
                                viewport: viewport,
                                ruler: ruler,
                                fps: ws.composition.frameRate,
                                loopNotifier: ws.loopNotifier,
                                beats: media.beatsOf(ws),
                                tempo: ws.beats,
                              ),
                              foregroundPainter: TimelineCachePainter(
                                viewport: viewport,
                                kept: ws.kept,
                              ), // Marks the frames cached on disk for playback.
                            ),
                          ),
                        ),
                      ),
                    ),
                  ).withHints(const [
                    ActionHint.lmb('scrubtime'),
                    ActionHint.drag('vzoom'),
                    ActionHint.alt('select'),
                    ActionHint.dblClick('reset'),
                    ActionHint.rmb('menu'),
                  ]),
                  if (summary != null)
                    ValueListenableBuilder<bool>(
                      valueListenable: timeline_service.timelineSnapNotifier,
                      builder: (_, snapOn, child) => child!.withHints([
                        const ActionHint.lmb('select'),
                        const ActionHint.drag('move'),
                        ActionHint.cmd(snapOn ? 'nosnap' : 'snap'),
                        const ActionHint.alt('duplicate'),
                      ]),
                      child: TimelineSummaryTrack(
                        ws: ws,
                        data: summary,
                        viewport: viewport,
                        drag: drag,
                      ),
                    ),
                  Expanded(
                    // Cursor updates only rebuild MouseRegion when the cursor icon itself changes.
                    child:
                        ValueListenableBuilder<MouseCursor>(
                          valueListenable: drag.cursorNotifier,
                          builder: (_, cursor, child) => Listener(
                            onPointerDown: (e) {
                              if (e.buttons == kMiddleMouseButton) {
                                setState(() => _midPanning = true);
                              }
                            },
                            onPointerMove: (e) {
                              if (_midPanning &&
                                  (e.buttons & kMiddleMouseButton) != 0) {
                                viewport.scrollBy(-e.delta.dx);
                                viewport.scrollRowsBy(-e.delta.dy);
                              }
                            },
                            onPointerUp: (_) {
                              if (_midPanning) {
                                setState(() => _midPanning = false);
                              }
                            },
                            onPointerCancel: (_) {
                              if (_midPanning) {
                                setState(() => _midPanning = false);
                              }
                            },
                            child: MouseRegion(
                              cursor: _midPanning
                                  ? SystemMouseCursors.grabbing
                                  : cursor,
                              onHover: (e) => drag.hover(e.localPosition),
                              onExit: (_) => drag.clearHover(),
                              child: child,
                            ),
                          ),
                          child: TwoFingerGestures(
                            onWheelAt: (d, at) => scrollBy(d, at: at),
                            onPanStart: fingersStart,
                            onPan: fingers,
                            onPanEnd: fingersEnd,
                            onPinch: pinch,
                            child: ContextMenu(
                              key: trackMenu,
                              child: SinglePointerSurface(
                                key: const ValueKey('ws-tl-tracks'),
                                onDown: drag.pointerDown,
                                onMove: drag.pointerMove,
                                onUp: drag.pointerUp,
                                onCancel: drag.pointerCancel,
                                onSecondaryDown: trackRight,
                                child: RepaintBoundary(
                                  child: ClipRect(
                                    child: CustomPaint(
                                      size: Size.infinite,
                                      painter: TimelineTracksPainter(
                                        rows: drawn,
                                        viewport: viewport,
                                        fps: ws.composition.frameRate,
                                        drag: drag,
                                        rowsState: rows,
                                        slip: slip,
                                        ruler: ruler,
                                        loopNotifier: ws.loopNotifier,
                                        timeSelectionNotifier:
                                            ws.timeSelectionNotifier,
                                        tempo: ws.beats,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ).withHints([
                          const ActionHint.drag('move'),
                          ActionHint.cmd(
                            timeline_service.isTimelineSnapOn()
                                ? 'nosnap'
                                : 'snap',
                          ),
                          const ActionHint.scroll('scrollrows'),
                          const ActionHint.shift('hscroll'),
                          const ActionHint.rmb('menu'),
                          const ActionHint.esc('cancel'),
                        ]),
                  ),
                  // The overview strip listens to horizontal viewport & live ruler loop edits.
                  ListenableBuilder(
                    listenable: Listenable.merge([
                      viewport.horizontalChanged,
                      ruler,
                    ]),
                    builder: (_, _) => TimelineOverview(
                      from: viewport.scroll,
                      to: viewport.scroll + viewport.visible,
                      total: viewport.overviewSpan,
                      span: viewport.span.toDouble(),
                      duration: ws.composition.duration,
                      frame: ws.frame,
                      moment: ws.moment,
                      work: (ruler.workIn, ruler.workOut),
                      loopNotifier: ws.loopNotifier,
                      onScrollTo: overviewScrollTo,
                      onZoom: overviewZoom,
                    ),
                  ),
                ],
              ),
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                bottom: TimelineMetrics.overview,
                child: IgnorePointer(
                  child: RepaintBoundary(
                    child: ClipRect(
                      child: CustomPaint(
                        painter: TimelinePlayheadPainter(
                          viewport: viewport,
                          frame: ws.frame,
                          headTop: TimelineMetrics.band + 1,
                          moment: ws.moment,
                        ), // Repainted as the playhead moves; no widgets are rebuilt.
                      ),
                    ),
                  ),
                ),
              ),
              // Draggable vertical scrollbar for navigating 500+ timeline rows without endless wheeling.
              Positioned(
                right: 2,
                top: TimelineMetrics.ruler + summaryHeight + 2,
                bottom: TimelineMetrics.overview + 2,
                width: Shape.z(10),
                child: ListenableBuilder(
                  listenable: viewport.verticalChanged,
                  builder: (_, _) => _TimelineVerticalScrollbar(
                    viewport: viewport,
                    totalRows: drawn.length,
                  ),
                ),
              ),
              // The selection box rebuilds only while a lasso drag is active, never during bar/keyframe drags.
              ValueListenableBuilder<(Offset, Offset)?>(
                valueListenable: drag.selectionBoxNotifier,
                builder: (_, box, _) {
                  if (box case (final a, final b)?) {
                    return Positioned.fromRect(
                      rect: Rect.fromPoints(
                        a,
                        b,
                      ).shift(Offset(0, TimelineMetrics.ruler + summaryHeight)),
                      child: IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: WindowTokens.accent.withAlpha(14),
                            border: Border.all(
                              color: WindowTokens.accent.withValues(alpha: .7),
                              width: 1,
                            ),
                          ),
                        ),
                      ),
                    );
                  }
                  return const SizedBox.shrink();
                },
              ),
              // The flag name is edited in place, as wide as its text, like renaming a layer in Figma.
              if (naming case (final at, _)?)
                Positioned(
                  left: viewport.view
                      .x((at * ws.composition.frameRate).round())
                      .roundToDouble(),
                  top: TimelineMetrics.band + 2,
                  height: 12,
                  child: ListenableBuilder(
                    listenable: markText,
                    builder: (_, child) => Container(
                      width: markerFlagWidth('${markText.value}  '),
                      color: WindowTokens.toneText,
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: child,
                    ),
                    // The app's one text field: Return or clicking away says the name, Esc says null.
                    child: TypedField(
                      key: const ValueKey('ws-tl-mark-name'),
                      text: markText.value,
                      style: TextStyles.micro(Grey.g13).bold,
                      cursor: Grey.g13,
                      selection: Grey.g13.withValues(alpha: .3),
                      take: true,
                      escapes: true,
                      onPick: (v) => markText.value = v.text,
                      onDone: nameDone,
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _TimelineVerticalScrollbar extends StatefulWidget {
  const _TimelineVerticalScrollbar({
    required this.viewport,
    required this.totalRows,
  });
  final TimelineViewport viewport;
  final int totalRows;

  @override
  State<_TimelineVerticalScrollbar> createState() =>
      _TimelineVerticalScrollbarState();
}

class _TimelineVerticalScrollbarState
    extends State<_TimelineVerticalScrollbar> {
  bool _hot = false;
  bool _dragging = false;
  double _dragGrabY = 0;

  @override
  Widget build(BuildContext context) {
    final vp = widget.viewport;
    final maxScroll = vp.maxVerticalScroll;
    if (maxScroll <= 0 || vp.rowsHeight <= 0) return const SizedBox.shrink();
    final contentH =
        widget.totalRows * TimelineMetrics.row +
        TimelineViewport.verticalHeadroom;
    return LayoutBuilder(
      builder: (context, box) {
        final trackH = box.maxHeight;
        if (trackH <= 24) return const SizedBox.shrink();
        final thumbH = (trackH * (vp.rowsHeight / contentH)).clamp(
          24.0,
          trackH,
        );
        final travel = math.max(1.0, trackH - thumbH);
        final thumbTop =
            (vp.verticalScroll / maxScroll).clamp(0.0, 1.0) * travel;
        void jumpTo(double localY) {
          final frac = ((localY - thumbH / 2) / travel).clamp(0.0, 1.0);
          vp.scrollRowsTo(frac * maxScroll);
        }

        return MouseRegion(
          cursor: SystemMouseCursors.grab,
          onEnter: (_) => setState(() => _hot = true),
          onExit: (_) => setState(() => _hot = false),
          child: GestureDetector(
            key: const ValueKey('ws-tl-vscroll'),
            behavior: HitTestBehavior.opaque,
            onTapDown: (d) => jumpTo(d.localPosition.dy),
            onVerticalDragStart: (d) {
              setState(() => _dragging = true);
              final y = d.localPosition.dy;
              if (y >= thumbTop && y <= thumbTop + thumbH) {
                _dragGrabY = y - thumbTop;
              } else {
                _dragGrabY = thumbH / 2;
                jumpTo(y);
              }
            },
            onVerticalDragUpdate: (d) {
              final nextTop = (d.localPosition.dy - _dragGrabY).clamp(
                0.0,
                travel,
              );
              vp.scrollRowsTo((nextTop / travel) * maxScroll);
            },
            onVerticalDragEnd: (_) => setState(() => _dragging = false),
            onVerticalDragCancel: () => setState(() => _dragging = false),
            child: Stack(
              children: [
                Positioned(
                  right: 1,
                  top: thumbTop,
                  height: thumbH,
                  width: _hot || _dragging ? 6 : 4,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: (_hot || _dragging ? Grey.g63 : Grey.g44)
                          .withValues(alpha: _hot || _dragging ? 0.85 : 0.5),
                      borderRadius: Shape.round(99),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
