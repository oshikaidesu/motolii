// The Tool Panel's Align tool: aligns selected layers to the canvas or selection bounds via engine `alignPicked`.
import 'package:motolii/skin/window_tokens.dart';
import 'package:flutter/widgets.dart';

import 'package:motolii/widgets/primitives/controls.dart'
    show Chip, ChipLook, IconPress;

import 'package:motolii/skin/tokens.dart';

import 'package:motolii/widgets/primitives/tool_strip.dart';
import 'package:motolii/widgets/painting/paint_helpers.dart';
import 'package:motolii/workspace/commands/command_arrange.dart'
    show workspaceAligns;
import 'package:motolii/workspace/state/document/command_writes.dart'
    show alignPicked;
import 'package:motolii/workspace/state/document/engine_access.dart'
    show projectOpen;
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/layers/layer_reads.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

/// The Align tool: six buttons that align selected layers to the canvas (single) or selection bounds (multi).
class AlignTool extends StatelessWidget {
  const AlignTool({super.key});

  static List<(int, Rect)> _seenTargets(WorkspaceController ws) {
    final ids = ws.many.length > 1
        ? ws.many.toList()
        : (ws.selected == null ? const <int>[] : [ws.selected!]);
    return [
      for (final id in ids)
        if (layerSeen(ws, id) case final r?) (id, r),
    ];
  }

  static (double, double) _offsetFor(Rect r, Rect ref, int side) => (
    switch (side) {
      0 => ref.left - r.left,
      1 => ref.center.dx - r.center.dx,
      2 => ref.right - r.right,
      _ => 0.0,
    },
    switch (side) {
      3 => ref.top - r.top,
      4 => ref.center.dy - r.center.dy,
      5 => ref.bottom - r.bottom,
      _ => 0.0,
    },
  );

  /// Aligns or distributes selected layers: 0..5 align edges/centers, 6..7 spread across/down.
  static void align(WorkspaceController ws, int side) {
    if (!projectOpen(ws) || side < 0 || side >= workspaceAligns.length) return;
    final ids = [for (final (id, _) in _seenTargets(ws)) id];
    if (ids.isEmpty || (side >= 6 && ids.length < 3)) return;
    ws.after(alignPicked(ws, workspaceAligns[side].$2, ids));
  }

  @override
  Widget build(BuildContext context) {
    WorkspaceScope.frameOf(context);
    WorkspaceScope.pictureOf(context);
    final ws = WorkspaceScope.of(context, {
          WorkspaceAspect.document,
          WorkspaceAspect.picked,
        }),
        items = _seenTargets(ws),
        ref = items.length > 1
            ? items.map((e) => e.$2).reduce((a, b) => a.expandToInclude(b))
            : Offset.zero & ws.composition.size;
    bool at(int side) =>
        items.isNotEmpty &&
        items.every((e) {
          final (dx, dy) = _offsetFor(e.$2, ref, side);
          return dx.abs() < .5 && dy.abs() < .5;
        });
    return ListView(
      padding: EdgeInsets.all(WindowTokens.gap),
      children: [
        if (ws.many.length > 1)
          ToolStrip(
            left: [
              Chip(
                label: '${ws.many.length} layers',
                look: ChipLook.flat(WindowTokens.accent),
              ),
              SizedBox(width: Shape.s(4)),
              Chip(
                label: items.length > 1 ? 'To: Selection' : 'To: Canvas',
                look: ChipLook.status,
              ),
            ],
          )
        else if (ws.layer case final l?)
          ToolStrip(
            left: [
              Chip(label: l.name, look: ChipLook.flat(layerKindColor(l.kind))),
              SizedBox(width: Shape.s(4)),
              Chip(label: 'To: Canvas', look: ChipLook.status),
            ],
          ),
        SizedBox(height: Shape.s(8)),
        for (final row in const [
          [0, 1, 2],
          [3, 4, 5],
        ])
          Padding(
            padding: EdgeInsets.only(bottom: Shape.s(4)),
            child: Opacity(
              // Dimmed when there is no visible selected layer to align.
              opacity: items.isEmpty ? .35 : 1,
              child: Row(
                children: [
                  for (final side in row) ...[
                    IconPress(
                      paintInk((ink) => _Side(side, ink)),
                      rest: WindowTokens.well,
                      ink: Grey.g76,
                      key: ValueKey('align.$side'),
                      tip: const [
                        'Align Left',
                        'Align Horizontal Centers',
                        'Align Right',
                        'Align Top',
                        'Align Vertical Centers',
                        'Align Bottom',
                      ][side],
                      size: Shape.z(36),
                      on: at(side),
                      onTap: items.isEmpty ? null : () => align(ws, side),
                    ),
                    SizedBox(width: Shape.s(4)),
                  ],
                ],
              ),
            ),
          ),
        Padding(
          padding: EdgeInsets.only(bottom: Shape.s(4)),
          child: Opacity(
            opacity: items.length < 3 ? .35 : 1,
            child: Row(
              children: [
                for (final side in const [6, 7]) ...[
                  IconPress(
                    paintInk((ink) => _Side(side, ink)),
                    rest: WindowTokens.well,
                    ink: Grey.g76,
                    key: ValueKey('align.$side'),
                    tip: side == 6
                        ? 'Distribute Horizontally (3+ layers)'
                        : 'Distribute Vertically (3+ layers)',
                    size: Shape.z(36),
                    on: false,
                    onTap: items.length < 3 ? null : () => align(ws, side),
                  ),
                  SizedBox(width: Shape.s(4)),
                ],
              ],
            ),
          ),
        ),
        if (items.isEmpty)
          Padding(
            padding: EdgeInsets.only(top: Shape.s(4)),
            child: Text(
              'Select a visible layer to align',
              style: TextStyles.label(Grey.g56),
            ),
          ),
      ],
    );
  }
}

/// Draws a side button's icon: the canvas edge or center as a line, with a box placed against it.
class _Side extends CustomPainter {
  _Side(this.side, this.ink);
  final int side;
  final Color ink;
  @override
  void paint(Canvas c, Size s) {
    final line = Paint()
      ..color = ink
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round;
    final box = Paint()..color = ink.withValues(alpha: .55);
    if (side >= 6) {
      final across = side == 6;
      for (final t in const [.22, .5, .78]) {
        if (across) {
          c.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromCenter(
                center: Offset(s.width * t, s.height * .5),
                width: s.width * .14,
                height: s.height * .54,
              ),
              Shape.r(1.5),
            ),
            t == .5 ? (Paint()..color = ink) : box,
          );
        } else {
          c.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromCenter(
                center: Offset(s.width * .5, s.height * t),
                width: s.width * .54,
                height: s.height * .14,
              ),
              Shape.r(1.5),
            ),
            t == .5 ? (Paint()..color = ink) : box,
          );
        }
      }
      return;
    }
    final across = side < 3,
        k = side % 3,
        lo = s.width * .2,
        hi = s.width * .8,
        mid = s.width / 2;
    final edge = k == 0
        ? lo
        : k == 1
        ? mid
        : hi;
    if (across) {
      c.drawLine(
        Offset(edge, s.height * .15),
        Offset(edge, s.height * .85),
        line,
      );
      final w = s.width * .32,
          left = k == 0
              ? edge
              : k == 1
              ? edge - w / 2
              : edge - w;
      c.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(left, s.height * .32, w, s.height * .36),
          Shape.r(1.5),
        ),
        box,
      );
    } else {
      c.drawLine(
        Offset(s.width * .15, edge),
        Offset(s.width * .85, edge),
        line,
      );
      final h = s.height * .32,
          top = k == 0
              ? edge
              : k == 1
              ? edge - h / 2
              : edge - h;
      c.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(s.width * .32, top, s.width * .36, h),
          Shape.r(1.5),
        ),
        box,
      );
    }
  }

  @override
  bool shouldRepaint(_Side o) => o.side != side || o.ink != ink;
}
