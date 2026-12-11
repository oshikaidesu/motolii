// The column of layer names beside the timeline's tracks: a row for each layer (its eye, solo and lock, its number and name, its twirl), the
// lanes of properties under a layer, the targets of a relation, and the rename field. Dragging a row reorders the layer.
import 'package:flutter/gestures.dart'
    show DragStartBehavior, kDoubleTapTimeout;
import 'package:flutter/widgets.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/overlays/action_hints.dart'
    show ActionHint, ActionHintWidgetExt;
import 'package:motolii/widgets/overlays/context_menu.dart';
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/widgets/primitives/picks.dart' show clickKeys;
import 'package:motolii/widgets/painting/timeline_painters.dart'
    show TimelineGlyphs;
import 'package:motolii/widgets/gestures/two_finger_gestures.dart';
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/row_flags.dart';
import 'package:motolii/workspace/timeline/timeline_labels.dart';
import 'package:motolii/workspace/timeline/timeline_metrics.dart';
import 'package:motolii/workspace/timeline/timeline_paint.dart';
import 'package:motolii/workspace/timeline/timeline_requests.dart';
import 'package:motolii/workspace/timeline/timeline_selection.dart';
import 'package:motolii/workspace/timeline/timeline_summary_row.dart';

/// Mixed into the timeline's State, which provides the scrolling (the labels scroll with the rows).
mixin TimelineLabelsView<T extends StatefulWidget>
    on State<T>, TimelineRequests<T> {
  /// Scrolls the rows (and the tracks beside them) by the wheel or two-finger movement [d].
  void scrollBy(Offset d, {Offset? at});
  void fingersStart();
  void fingersEnd(Offset velocity);

  // Track double-clicks on the label select target alone (avoids GestureDetector.onDoubleTap's
  // 300ms click delay and stops rapid Eye/Solo/Lock clicks from triggering rename).
  int? _lastLabelTapId;
  DateTime? _lastLabelTapAt;

  /// The layer's row number and name
  String numbered(WorkspaceController ws, int id) {
    final i = ws.layers.indexWhere((l) => l.id == id);
    return i < 0 ? '$id' : '${i + 1} ${ws.layers[i].name}';
  }

  // The lane a property row shows.
  Lane? _lane(WorkspaceController ws, int i, String name) => ws
      .layers[rows.order[i].layer]
      .lanes
      .where((a) => a.name == name)
      .firstOrNull;

  // The column of layer names beside the tracks.
  Widget labels(WorkspaceController ws, List<TimelineRow> drawn) {
    final summary = TimelineSummaryData.of(ws);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TimelineLabelHeader(
          count: ws.layers.length,
          shownCount: rows.order.where((o) => o.value == null).length,
          solo: RowFlags(ws).anySolo,
          filter: rows.filter,
          onFilter: rows.setFilter,
        ),
        if (summary != null)
          TimelineSummaryLabel(
            data: summary,
            onSelectAll: () => ws.pickKeys(summary.allKeys),
          ),
        Expanded(
          child: ContextMenu(
            key: labelMenu,
            child: TwoFingerGestures(
              onWheel: scrollBy,
              onPanStart: fingersStart,
              // The labels scroll vertically together with the track rows.
              onPan: (by, _) => scrollBy(Offset(0, -by.dy)),
              onPanEnd: (v) => fingersEnd(Offset(0, v.dy)),
              child: ClipRect(
                child: LayoutBuilder(
                  builder: (context, box) {
                    final top = viewport.clampVerticalScroll(drawn.length);
                    final reordering = rows.isReordering;
                    final lift = rows.liftAmount;

                    Widget buildRow(int i) {
                      // Use the same animatedRowOffset as the track painter so labels and bars move in lockstep.
                      final offset = rows.animatedRowOffset(i);
                      final rowTop = i * TimelineMetrics.row - top + offset;
                      final isDragged = rows.isDraggingRow(i);
                      if (rows.order[i].aim case (final said, final other)?) {
                        final rails = drawn[i].groupRails;
                        final isLinkedGhost = said == 'Linked';
                        final member =
                            ws.project.byId[other] ??
                            ws.layers.where((l) => l.id == other).firstOrNull;
                        final selected = drawn[i].selected;
                        return Positioned(
                          key: ValueKey(
                            'ws-tl-aim-${ws.layers[rows.order[i].layer].id}-$said-$other',
                          ),
                          left: 0,
                          right: 0,
                          top: rowTop,
                          height: TimelineMetrics.row,
                          child: GestureDetector(
                            behavior: HitTestBehavior.translucent,
                            onSecondaryTapDown: member == null
                                ? null
                                : (d) => labelRight(member, d.globalPosition),
                            child: Stack(
                              children: [
                                if (rails.isNotEmpty)
                                  Positioned.fill(
                                    child: IgnorePointer(
                                      child: CustomPaint(
                                        painter: GroupBracketPainter(
                                          rails: rails,
                                          startX: Shape.z(45),
                                        ),
                                      ),
                                    ),
                                  ),
                                Positioned.fill(
                                  child: Padding(
                                    padding: EdgeInsets.only(
                                      left: rails.isEmpty
                                          ? Shape.s(34)
                                          : Shape.z(45) +
                                                rails.length * Shape.z(10) +
                                                Shape.s(6),
                                      right: Shape.s(8),
                                    ),
                                    child: Pressable(
                                      cursor: SystemMouseCursors.click,
                                      onTap: () =>
                                          selectTimelineLayer(ws, other),
                                      builder: (_, hot) => Align(
                                        alignment: Alignment.centerLeft,
                                        child: Row(
                                          children: [
                                            if (isLinkedGhost) ...[
                                              Glyph(
                                                TimelineGlyphs.link,
                                                size: 10,
                                                color: hot || selected
                                                    ? Grey.g76
                                                    : Grey.g56,
                                              ),
                                              SizedBox(width: Shape.s(5)),
                                              if (member != null) ...[
                                                Container(
                                                  width: Shape.z(6),
                                                  height: Shape.z(6),
                                                  decoration: BoxDecoration(
                                                    color: member.tone
                                                        .withValues(
                                                          alpha: selected
                                                              ? 0.9
                                                              : 0.65,
                                                        ),
                                                    shape: BoxShape.circle,
                                                  ),
                                                ),
                                                SizedBox(width: Shape.s(5)),
                                              ],
                                            ] else ...[
                                              Text(
                                                said,
                                                maxLines: 1,
                                                style: TextStyles.label(
                                                  hot ? Grey.g76 : Grey.g56,
                                                ),
                                              ),
                                              SizedBox(width: Shape.s(5)),
                                            ],
                                            Flexible(
                                              child: Text(
                                                numbered(ws, other),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyles.label(
                                                  hot || selected
                                                      ? Grey.g95
                                                      : Grey.g76,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      }
                      // A property lane shows the property name under its layer's name; clicking selects all keys on that lane.
                      if (rows.order[i].value case final n?) {
                        final layerId = ws.layers[rows.order[i].layer].id;
                        final rails = drawn[i].groupRails;
                        return Positioned(
                          key: ValueKey('ws-tl-lane-$layerId-$n'),
                          left: 0,
                          right: 0,
                          top: rowTop,
                          height: TimelineMetrics.row,
                          // The lane shows the effect card's name, then the property's own label (for example Threshold, not js_am_rays_threshold).
                          // This follows Ableton's Device and Control choosers and Logic's plug-in and parameter names.
                          child: Stack(
                            children: [
                              if (rails.isNotEmpty)
                                Positioned.fill(
                                  child: IgnorePointer(
                                    child: CustomPaint(
                                      painter: GroupBracketPainter(
                                        rails: rails,
                                        startX: Shape.z(45),
                                      ),
                                    ),
                                  ),
                                ),
                              Positioned.fill(
                                child: Padding(
                                  padding: EdgeInsets.only(
                                    left: rails.isEmpty
                                        ? Shape.s(34)
                                        : Shape.z(45) +
                                              rails.length * Shape.z(10) +
                                              Shape.s(6),
                                    right: Shape.s(8),
                                  ),
                                  child: Pressable(
                                    cursor:
                                        RowFlags(ws)
                                            .isEffectivelyLocked(layerId)
                                        ? MouseCursor.defer
                                        : SystemMouseCursors.click,
                                    onTap: () {
                                      if (RowFlags(ws)
                                          .isEffectivelyLocked(layerId)) {
                                        ws.notice = 'Layer is locked';
                                        return;
                                      }
                                      selectTimelineLaneKeys(ws, layerId, n);
                                    },
                                    builder: (_, hot) => Align(
                                      alignment: Alignment.centerLeft,
                                      child: Row(
                                        children: [
                                          if (_lane(ws, i, n)?.card
                                              case final card?) ...[
                                            Flexible(
                                              child: Text(
                                                card,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyles.label(
                                                  hot ? Grey.g76 : Grey.g56,
                                                ),
                                              ),
                                            ),
                                            SizedBox(width: Shape.s(5)),
                                          ],
                                          Flexible(
                                            child: Text(
                                              _lane(ws, i, n)?.label ?? n,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyles.label(
                                                hot ? Grey.g95 : Grey.g76,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      }
                      final l = ws.layers[rows.order[i].layer];
                      final flags = RowFlags(ws);
                      final selfLocked = flags.isLocked(l.id);
                      final effectiveLocked = flags.isEffectivelyLocked(l.id);
                      final parentLocked = effectiveLocked && !selfLocked;
                      Widget labelChild =
                          TimelineLabelRow(
                            // The layer's number, not the row's: After Effects' # column counts layers only, not property lanes.
                            index: rows.order[i].layer,
                            depth: ws.depth(l),
                            row: drawn[i],
                            hidden: l.kind == LayerKind.audio
                                ? (drawn[i].audioMuted ||
                                      flags.isAudioMuted(l.id))
                                : flags.isHidden(l.id),
                            solo: flags.isSolo(l.id),
                            lanes: l.kind == LayerKind.group
                                ? (ws.groupOpen(l.id) || ws.lanesOpen(l.id))
                                : l.keys.isEmpty && l.links.isEmpty && !l.lined
                                ? null
                                : ws.lanesOpen(l.id),
                            onLanes: () => l.kind == LayerKind.group
                                ? ws.turnGroup(l.id)
                                : ws.twirl([l.id]),
                            // Shift takes visible rows from the last one picked; Cmd adds or removes this layer.
                            onSelect: () {
                              final now = DateTime.now();
                              final keys = clickKeys();
                              final twice =
                                  !keys.add &&
                                  !keys.span &&
                                  _lastLabelTapId == l.id &&
                                  _lastLabelTapAt != null &&
                                  now.difference(_lastLabelTapAt!) <=
                                      kDoubleTapTimeout;
                              if (twice) {
                                _lastLabelTapId = null;
                                _lastLabelTapAt = null;
                                if (l.kind == LayerKind.group) {
                                  ws.turnGroup(l.id);
                                } else if (effectiveLocked) {
                                  ws.notice = 'Layer is locked';
                                } else {
                                  ws.select(l.id);
                                  startRenameLayer(l.id);
                                }
                                return;
                              }
                              _lastLabelTapId = l.id;
                              _lastLabelTapAt = now;
                              selectTimelineLayer(ws, l.id);
                            },
                            onEye: () => l.kind == LayerKind.audio
                                ? flags.toggleAudioMute(l.id)
                                : flags.toggleHidden(l.id),
                            onSolo: () => flags.toggle('solo', l.id),
                            onLock: () {
                              // Avoid silently adding a second lock on a child inherited from a locked parent group.
                              if (parentLocked) {
                                ws.notice = 'Locked by parent group';
                                return;
                              }
                              flags.toggle('lock', l.id);
                            },
                            clip: l.clipped,
                            onClip: () => flags.toggleClipped(l.id),
                            onLink: (pos) => labelLink(l, pos),
                            onMenu: (pos) => labelRight(l, pos),
                          ).withHints([
                            const ActionHint.lmb('select'),
                            if (l.kind == LayerKind.group)
                              const ActionHint.dblClick('toggle')
                            else if (!effectiveLocked)
                              const ActionHint.dblClick('rename'),
                            if (!effectiveLocked)
                              const ActionHint.drag('reorder'),
                            const ActionHint.rmb('menu'),
                          ]);
                      if (isDragged && lift > 0) {
                        // Keep GestureDetector outside the lift wrapper so changing lift does not dispose the active drag recognizer.
                        labelChild = Transform.scale(
                          scale: 1.0 + 0.015 * lift,
                          alignment: Alignment.center,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              boxShadow: [
                                BoxShadow(
                                  color: Grey.g00.withValues(
                                    alpha: 0.55 * lift,
                                  ),
                                  blurRadius: 14 * lift,
                                  offset: Offset(0, 5 * lift),
                                ),
                              ],
                            ),
                            child: labelChild,
                          ),
                        );
                      }
                      final rowWidget = MouseRegion(
                        cursor: effectiveLocked
                            ? MouseCursor.defer
                            : isDragged
                            ? SystemMouseCursors.grabbing
                            : SystemMouseCursors.grab,
                        child: GestureDetector(
                          supportedDevices: pressingDevices,
                          onSecondaryTapDown: (d) =>
                              labelRight(l, d.globalPosition),
                          // Count the whole drag from the pointer-down position.
                          dragStartBehavior: DragStartBehavior.down,
                          onVerticalDragStart: (d) {
                            if (effectiveLocked) {
                              ws.notice = 'Layer is locked';
                              return;
                            }
                            rows.reorderStart(l, i);
                            rows.setDragPointerY(
                              rowTop + d.localPosition.dy,
                              box.maxHeight,
                            );
                          },
                          onVerticalDragUpdate: (d) {
                            rows.setDragPointerY(
                              rowTop + d.localPosition.dy,
                              box.maxHeight,
                            );
                            rows.reorderBy(d.delta.dy);
                          },
                          onVerticalDragEnd: (_) => rows.reorderEnd(l),
                          onVerticalDragCancel: rows.reorderCancel,
                          child: labelChild,
                        ),
                      );
                      return Positioned(
                        key: ValueKey('ws-tl-label-${l.id}'),
                        left: 0,
                        right: 0,
                        top: rowTop,
                        height: TimelineMetrics.row,
                        child: rowWidget,
                      );
                    }

                    // Viewport culling: only instantiate label widgets visible on screen (+2-row overscan),
                    // so 500 layers + expanded lanes build ~25 widgets instead of 1,500+.
                    final rowH = TimelineMetrics.row;
                    final firstVis = ((top / rowH).floor() - 2).clamp(
                      0,
                      drawn.length,
                    );
                    final lastVis = (((top + box.maxHeight) / rowH).ceil() + 2)
                        .clamp(0, drawn.length);
                    return Stack(
                      children: [
                        Positioned.fill(
                          child: GestureDetector(
                            behavior: HitTestBehavior.translucent,
                            onTap: () {
                              final mods = clickKeys();
                              if (!mods.add && !mods.span) ws.select(null);
                            },
                          ),
                        ),
                        if (drawn.isEmpty)
                          Center(
                            child: SingleChildScrollView(
                              padding: EdgeInsets.all(Shape.s(12)),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    rows.filter.trim().isNotEmpty
                                        ? 'No matches'
                                        : 'No layers yet',
                                    textAlign: TextAlign.center,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyles.label(Grey.g63),
                                  ),
                                  SizedBox(height: Shape.s(8)),
                                  Pressable(
                                    key: ValueKey(
                                      rows.filter.trim().isNotEmpty
                                          ? 'ws-tl-clear-filter'
                                          : 'ws-tl-add-layer',
                                    ),
                                    onTap: rows.filter.trim().isNotEmpty
                                        ? () => rows.setFilter('')
                                        : () => ws.front('Create'),
                                    builder: (_, h) => Container(
                                      height: Shape.z(22),
                                      padding: EdgeInsets.symmetric(
                                        horizontal: Shape.s(10),
                                      ),
                                      alignment: Alignment.center,
                                      decoration: BoxDecoration(
                                        color: h
                                            ? WindowTokens.raised
                                            : WindowTokens.card,
                                        borderRadius: Shape.round(
                                          WindowTokens.chipRadius,
                                        ),
                                        border: Border.all(
                                          color: WindowTokens.line,
                                        ),
                                      ),
                                      child: Text(
                                        rows.filter.trim().isNotEmpty
                                            ? 'Clear filter'
                                            : 'Add Layer',
                                        style: TextStyles.micro(
                                          h ? Grey.g95 : Grey.g76,
                                        ).copyWith(fontWeight: FontWeight.w600),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        for (var i = firstVis; i < lastVis; i++)
                          if (!rows.isDraggingRow(i)) buildRow(i),
                        if (reordering && lift > 0)
                          Positioned.fill(
                            child: IgnorePointer(
                              child: ColoredBox(
                                color: WindowTokens.body.withValues(
                                  alpha: 0.42 * lift,
                                ),
                              ),
                            ),
                          ),
                        if (reordering)
                          for (var i = 0; i < drawn.length; i++)
                            if (rows.isDraggingRow(i)) buildRow(i),
                        for (var i = firstVis; i < lastVis; i++)
                          if (rows.order[i].value == null)
                            // The rename field is written over the label (Cmd+R).
                            ?renameField(
                              i,
                              ws.layers[rows.order[i].layer].id,
                              i * rowH - top,
                            ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
