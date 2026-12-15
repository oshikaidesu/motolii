// Card chrome sub-widgets for ValuesCard: inline hint bars and interactive signal footers.
import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart'
    show Parameter;
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/signal_pipes.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/gestures/two_finger_gestures.dart'
    show pressingDevices;
import 'package:motolii/widgets/overlays/action_hints.dart'
    show ActionHint, ActionHintWidgetExt;
import 'package:motolii/widgets/overlays/context_menu.dart'
    show ContextMenu, ContextMenuItem, ContextMenuState;
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;

/// Guidance or quick-action bar rendered inside a [ValuesCard].
class CardHintBar extends StatelessWidget {
  const CardHintBar({super.key, required this.hint, required this.hasControls});
  final CardHint hint;
  final bool hasControls;

  @override
  Widget build(BuildContext context) {
    // Empty code card: match Motolii's Fill (+ Stroke) / Paths (+ Operator) full-width quiet bar.
    if (!hasControls && hint.actions.length == 1) {
      final a = hint.actions.first;
      return Padding(
        padding: EdgeInsets.fromLTRB(
          InspectorSkin.inset,
          Shape.s(2),
          InspectorSkin.inset,
          Shape.s(8),
        ),
        child: Pressable(
          onTap: a.run,
          builder: (_, hot) => Container(
            height: Shape.z(28),
            decoration: BoxDecoration(
              color: hot ? Grey.g15 : null,
              borderRadius: Shape.round(6),
              border: Border.all(
                color: hot ? Grey.g26 : Grey.g20,
                strokeAlign: BorderSide.strokeAlignInside,
              ),
            ),
            alignment: Alignment.center,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  a.label,
                  style: TextStyles.label(hot ? Grey.g95 : Grey.g76),
                ),
                SizedBox(width: Shape.s(4)),
                Text('↗', style: TextStyles.micro(hot ? Grey.g95 : Grey.g56)),
              ],
            ),
          ),
        ),
      );
    }

    // Caption-only guidance (e.g. Follow waiting for a Leader): one quiet line, zero chrome.
    if (hint.actions.isEmpty) {
      return Padding(
        padding: EdgeInsets.fromLTRB(
          InspectorSkin.inset,
          0,
          InspectorSkin.inset,
          Shape.s(6),
        ),
        child: Text(
          hint.message,
          style: TextStyles.micro(Grey.g56).copyWith(height: 1.35),
        ),
      );
    }

    // Card with sliders + quick-fix actions: quiet hairline footer with boxless inline links.
    return Container(
      margin: EdgeInsets.only(top: Shape.s(4)),
      padding: EdgeInsets.fromLTRB(
        InspectorSkin.inset,
        Shape.s(6),
        InspectorSkin.inset,
        Shape.s(7),
      ),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: Grey.g20)),
      ),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: Shape.s(10),
        runSpacing: Shape.s(4),
        children: [
          Text(
            hint.message,
            style: TextStyles.micro(Grey.g56).copyWith(height: 1.35),
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (i, a) in hint.actions.indexed) ...[
                if (i > 0)
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
                    child: Text('·', style: TextStyles.micro(Grey.g44)),
                  ),
                Pressable(
                  onTap: a.run,
                  builder: (_, hot) => Text(
                    a.label,
                    style:
                        TextStyles.micro(
                          i == 0
                              ? (hot ? Grey.g100 : WindowTokens.accentInk)
                              : (hot ? Grey.g100 : Grey.g76),
                        ).copyWith(
                          fontWeight: i == 0
                              ? FontWeight.w600
                              : FontWeight.w500,
                        ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

/// Quiet 1-line hairline signal summary at the bottom of a card when 1+ pipes target its parameters.
class CardSignalFooter extends StatefulWidget {
  const CardSignalFooter({
    super.key,
    required this.rawSignals,
    required this.lines,
    required this.paramsById,
    required this.layers,
    required this.doc,
  });

  final String rawSignals;
  final List<SignalLine> lines;
  final Map<String, Parameter> paramsById;
  final List<MacroLayerChoice> layers;
  final InspectorValues doc;

  @override
  State<CardSignalFooter> createState() => _CardSignalFooterState();
}

class _CardSignalFooterState extends State<CardSignalFooter> {
  final _menu = GlobalKey<ContextMenuState>();
  String? _draft;
  int? _draggingLine;
  double _dragHi = 0;

  void _commit(String next) {
    widget.doc.actions.onPreviewSignals?.call(null);
    widget.doc.str(InspectorKey.value('signals'), next);
  }

  void _openLineMenu(Offset at, SignalLine line, Map<int, String> layerNames) {
    final pipe = line.pipe!;
    final raw = widget.rawSignals;
    final preview = widget.doc.actions.onPreviewSignals;
    final existingIds = layerNames.keys.toSet();
    final broken = pipe.isBroken(existingIds);

    ContextMenuItem item(String id, String label, String candidate) =>
        ContextMenuItem(
          label,
          () => _commit(candidate),
          id: id,
          onHover: preview == null
              ? null
              : (on) => preview(on ? candidate : null),
        );

    final items = <ContextMenuItem>[];
    if (broken && widget.layers.isNotEmpty) {
      final brokenId = pipe.refLayerId!;
      for (final other in widget.layers.take(4)) {
        final repaired = repairSignalLayerRef(raw, brokenId, other.id);
        items.add(
          item(
            'footer-fix-${line.index}-${other.id}',
            'Fix missing ref → ${other.name}',
            repaired,
          ),
        );
      }
      items.add(const ContextMenuItem.rule());
    }
    final toggled = updateSignalLine(
      raw,
      line.index,
      pipe.copyWith(muted: !pipe.muted),
    );
    items.add(
      item(
        'footer-mute-${line.index}',
        pipe.muted ? 'Unmute' : 'Mute (!)',
        toggled,
      ),
    );
    if (pipe.isNumeric) {
      final nextOp = nextSignalOp(pipe.op);
      final cycled = updateSignalLine(
        raw,
        line.index,
        pipe.copyWith(op: nextOp),
      );
      items.add(
        item('footer-op-${line.index}', 'Mode: ${pipe.op} → $nextOp', cycled),
      );
    }
    final removed = updateSignalLine(raw, line.index, null);
    items.add(item('footer-del-${line.index}', 'Remove signal', removed));
    _menu.currentState?.show(at, items, onClose: () => preview?.call(null));
  }

  void _handleDragUpdate(
    SignalLine line,
    SignalPipe pipe,
    Parameter? param,
    double dx,
  ) {
    final (unitScale, _) =
        widget.doc.actions.unitReadingOf?.call(pipe.prop) ?? (1.0, 0.0);
    final moved = stepSignalHi(
      current: _dragHi,
      deltaDx: dx,
      baseStep: param?.perPx ?? 0.5,
      isMultiply: pipe.op == '*',
      unitScale: unitScale,
    );
    final nextText = updateSignalLine(
      widget.rawSignals,
      line.index,
      pipe.copyWith(hi: moved.rounded),
    );
    setState(() {
      _dragHi = moved.raw;
      _draft = nextText;
    });
    widget.doc.actions.onPreviewSignals?.call(nextText);
  }

  void _handleDragEnd() {
    final done = _draft;
    setState(() {
      _draggingLine = null;
      _draft = null;
    });
    if (done != null && done != widget.rawSignals) {
      _commit(done);
    } else {
      widget.doc.actions.onPreviewSignals?.call(null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final layerNames = {for (final l in widget.layers) l.id: l.name};
    final existingIds = layerNames.keys.toSet();
    return ContextMenu(
      key: _menu,
      child: Container(
        margin: EdgeInsets.only(top: Shape.s(4)),
        padding: EdgeInsets.fromLTRB(
          InspectorSkin.inset,
          Shape.s(5),
          InspectorSkin.inset,
          Shape.s(6),
        ),
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: Grey.g20)),
        ),
        child: Wrap(
          spacing: Shape.s(8),
          runSpacing: Shape.s(3),
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final line in widget.lines)
              _buildChip(line, layerNames, existingIds),
          ],
        ),
      ),
    );
  }

  Widget _buildChip(
    SignalLine line,
    Map<int, String> layerNames,
    Set<int> existingIds,
  ) {
    final pipe = line.pipe!;
    final param = widget.paramsById[pipe.prop];
    final broken = pipe.isBroken(existingIds);
    final isDragging = _draggingLine == line.index;
    final canScrub = pipe.isNumeric && !broken;
    final label = formatSignalChipLabel(
      pipe,
      propLabel: param?.label ?? pipe.prop,
      layerNames: layerNames,
      existingIds: existingIds,
      shownHi: isDragging ? _dragHi : pipe.hi,
    );

    return Listener(
      onPointerDown: (e) {
        if (e.buttons == kSecondaryButton) {
          final box = _menu.currentContext?.findRenderObject() as RenderBox?;
          final local = box?.globalToLocal(e.position) ?? Offset.zero;
          _openLineMenu(local, line, layerNames);
        }
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        supportedDevices: pressingDevices,
        onTap: () {
          if (broken) {
            _openLineMenu(Offset(Shape.s(8), Shape.s(18)), line, layerNames);
            return;
          }
          _commit(
            updateSignalLine(
              widget.rawSignals,
              line.index,
              pipe.copyWith(muted: !pipe.muted),
            ),
          );
        },
        onHorizontalDragStart: canScrub
            ? (_) => setState(() {
                _draggingLine = line.index;
                _dragHi = pipe.hi;
                _draft = widget.rawSignals;
              })
            : null,
        onHorizontalDragUpdate: canScrub
            ? (d) => _handleDragUpdate(line, pipe, param, d.delta.dx)
            : null,
        onHorizontalDragEnd: canScrub ? (_) => _handleDragEnd() : null,
        onHorizontalDragCancel: canScrub
            ? () {
                setState(() {
                  _draggingLine = null;
                  _draft = null;
                });
                widget.doc.actions.onPreviewSignals?.call(null);
              }
            : null,
        child:
            Pressable(
              cursor: canScrub
                  ? SystemMouseCursors.resizeLeftRight
                  : SystemMouseCursors.click,
              tip: broken ? 'Referenced layer missing' : label,
              builder: (_, hot) => Text(
                label,
                key: ValueKey('card-signal-chip:${pipe.prop}:${line.index}'),
                style:
                    TextStyles.micro(
                      broken
                          ? Role.warning
                          : pipe.muted
                          ? (hot ? Grey.g76 : Grey.g44)
                          : (hot ? Grey.g95 : WindowTokens.accentInk),
                    ).copyWith(
                      decoration: pipe.muted
                          ? TextDecoration.lineThrough
                          : null,
                      fontWeight: broken || isDragging ? FontWeight.w600 : null,
                    ),
              ),
            ).withHints(
              broken
                  ? const [ActionHint.lmb('menu'), ActionHint.rmb('menu')]
                  : [
                      const ActionHint.lmb('mute'),
                      if (pipe.isNumeric) const ActionHint.drag('scrub'),
                      const ActionHint.rmb('menu'),
                    ],
            ),
      ),
    );
  }
}
