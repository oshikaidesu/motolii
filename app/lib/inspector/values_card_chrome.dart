// Card chrome sub-widgets for ValuesCard: inline hint bars and interactive signal footers.
import 'dart:math' as math;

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
import 'package:motolii/widgets/painting/app_glyphs.dart' show AppGlyphs;
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/widgets/painting/timeline_painters.dart'
    show TimelineGlyphs;
import 'package:motolii/widgets/primitives/controls.dart'
    show Chip, ChipLook, IconPress, Pressable;
import 'package:motolii/widgets/primitives/disclosure_triangle.dart'
    show DisclosureTriangle;
import 'package:motolii/widgets/primitives/number_field.dart' show NumberField;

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
  int? _expandedLine;
  final Map<String, double> _draftNums = {};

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

  void _openSourcePicker(Offset at, SignalLine line, Parameter? param) {
    final pipe = line.pipe!;
    final raw = widget.rawSignals;
    final preview = widget.doc.actions.onPreviewSignals;
    final (unitScale, unitOffset) =
        widget.doc.actions.unitReadingOf?.call(pipe.prop) ?? (1.0, 0.0);
    final presets = signalPresetsFor(
      min: param?.min,
      max: param?.max,
      current: widget.doc.get(InspectorKey.value(pipe.prop)),
      layers: widget.layers,
      unitScale: unitScale,
      unitOffset: unitOffset,
    );
    final items = <ContextMenuItem>[
      for (final preset in presets)
        () {
          final nextPipe = pipe.copyWith(
            source: preset.source,
            args: preset.args,
          );
          final candidate = updateSignalLine(raw, line.index, nextPipe);
          return ContextMenuItem(
            preset.label,
            () {
              SignalPipeMemory.remember(preset.label, nextPipe);
              _commit(candidate);
            },
            id: 'footer-src-${line.index}-${preset.id}',
            onHover: preview == null
                ? null
                : (on) => preview(on ? candidate : null),
          );
        }(),
    ];
    _menu.currentState?.show(at, items, onClose: () => preview?.call(null));
  }

  void _openEasePicker(Offset at, SignalLine line) {
    final pipe = line.pipe!;
    final raw = widget.rawSignals;
    final preview = widget.doc.actions.onPreviewSignals;
    final items = <ContextMenuItem>[
      for (final name in SignalSchema.easings)
        () {
          final nextPipe = name == 'linear'
              ? pipe.copyWith(clearEase: true)
              : pipe.copyWith(ease: name);
          final candidate = updateSignalLine(raw, line.index, nextPipe);
          return ContextMenuItem(
            name == 'linear' ? 'Linear (None)' : name,
            () => _commit(candidate),
            id: 'footer-ease-${line.index}-$name',
            onHover: preview == null
                ? null
                : (on) => preview(on ? candidate : null),
          );
        }(),
    ];
    _menu.currentState?.show(at, items, onClose: () => preview?.call(null));
  }

  void _openRefPropPicker(Offset at, SignalLine line) {
    final pipe = line.pipe!;
    final raw = widget.rawSignals;
    final preview = widget.doc.actions.onPreviewSignals;
    const refProps = ['x', 'y', 'z', 'rotate', 'scale_x', 'scale_y', 'opacity'];
    final layerArg = pipe.args.isNotEmpty ? pipe.args[0] : '0';
    final rest = pipe.args.length > 2
        ? pipe.args.sublist(2)
        : const ['-1', '1'];
    final items = <ContextMenuItem>[
      for (final prop in refProps)
        () {
          final nextPipe = pipe.copyWith(args: [layerArg, prop, ...rest]);
          final candidate = updateSignalLine(raw, line.index, nextPipe);
          return ContextMenuItem(
            propDisplayLabel(prop),
            () => _commit(candidate),
            id: 'footer-ref-prop-${line.index}-$prop',
            onHover: preview == null
                ? null
                : (on) => preview(on ? candidate : null),
          );
        }(),
    ];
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
    SignalLine? expanded;
    if (_expandedLine != null) {
      for (final l in widget.lines) {
        if (l.index == _expandedLine) {
          expanded = l;
          break;
        }
      }
    }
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
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: Shape.s(8),
              runSpacing: Shape.s(3),
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final line in widget.lines)
                  _buildChip(
                    line,
                    layerNames,
                    existingIds,
                    isExpanded: expanded?.index == line.index,
                  ),
              ],
            ),
            if (expanded != null && expanded.pipe != null)
              _buildInlineEditor(expanded, layerNames, existingIds),
          ],
        ),
      ),
    );
  }

  Widget _buildChip(
    SignalLine line,
    Map<int, String> layerNames,
    Set<int> existingIds, {
    required bool isExpanded,
  }) {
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
        onTap: () => setState(() {
          _draftNums.clear();
          _expandedLine = isExpanded ? null : line.index;
        }),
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
              tip: broken
                  ? 'Referenced layer missing · Click to inspect & fix'
                  : '$label · Click to edit inline',
              builder: (_, hot) => Container(
                padding: EdgeInsets.symmetric(
                  horizontal: Shape.s(4),
                  vertical: Shape.s(2),
                ),
                decoration: BoxDecoration(
                  color: isExpanded
                      ? WindowTokens.raised
                      : (hot ? Grey.g15 : null),
                  borderRadius: Shape.round(WindowTokens.chipRadius),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    DisclosureTriangle(
                      open: isExpanded,
                      hot: hot || isExpanded,
                      size: Shape.z(6),
                      color: broken
                          ? Role.warning
                          : pipe.muted
                          ? Grey.g44
                          : (hot || isExpanded ? Grey.g95 : Grey.g56),
                    ),
                    SizedBox(width: Shape.s(4)),
                    Text(
                      label,
                      key: ValueKey(
                        'card-signal-chip:${pipe.prop}:${line.index}',
                      ),
                      style:
                          TextStyles.micro(
                            broken
                                ? Role.warning
                                : pipe.muted
                                ? (hot ? Grey.g76 : Grey.g44)
                                : (hot || isExpanded
                                      ? Grey.g95
                                      : WindowTokens.accentInk),
                          ).copyWith(
                            decoration: pipe.muted
                                ? TextDecoration.lineThrough
                                : null,
                            fontWeight: broken || isDragging || isExpanded
                                ? FontWeight.w600
                                : null,
                          ),
                    ),
                  ],
                ),
              ),
            ).withHints(
              broken
                  ? const [ActionHint.lmb('edit'), ActionHint.rmb('menu')]
                  : [
                      const ActionHint.lmb('edit'),
                      if (pipe.isNumeric) const ActionHint.drag('scrub'),
                      const ActionHint.rmb('menu'),
                    ],
            ),
      ),
    );
  }

  Widget _buildEditorField({
    required SignalLine line,
    required SignalPipe pipe,
    required String fieldKey,
    required String caption,
    required double current,
    required double perPx,
    required double step,
    required int dec,
    double min = double.negativeInfinity,
    required SignalPipe Function(double v) apply,
  }) {
    double clampVal(double v) => min.isFinite ? math.max(min, v) : v;
    return NumberField(
      key: ValueKey('card-signal-$fieldKey:${pipe.prop}:${line.index}'),
      inline: true,
      height: InspectorSkin.cell,
      caption: caption,
      value: () => _draftNums[fieldKey] ?? current,
      text: (v, _) => pipe.formatNumber(double.parse(v.toStringAsFixed(dec))),
      style: TextStyles.value(Grey.g95),
      accent: Accent.ink,
      onGrab: () => _draftNums[fieldKey] = current,
      onChange: (v) {
        final next = clampVal(v);
        _draftNums[fieldKey] = next;
        final cand = updateSignalLine(
          widget.rawSignals,
          line.index,
          apply(next),
        );
        widget.doc.actions.onPreviewSignals?.call(cand);
      },
      onDrop: () {
        final v = _draftNums.remove(fieldKey);
        if (v != null) {
          _commit(updateSignalLine(widget.rawSignals, line.index, apply(v)));
        } else {
          widget.doc.actions.onPreviewSignals?.call(null);
        }
      },
      onCancel: () {
        _draftNums.remove(fieldKey);
        widget.doc.actions.onPreviewSignals?.call(null);
      },
      onType: (v) {
        _draftNums.remove(fieldKey);
        _commit(
          updateSignalLine(widget.rawSignals, line.index, apply(clampVal(v))),
        );
      },
      perPx: perPx,
      step: step,
    );
  }

  Widget _buildEditorHeader(
    SignalLine line,
    SignalPipe pipe,
    Parameter? param,
    String srcLabel,
  ) => Row(
    children: [
      Expanded(
        child: Pressable(
          key: ValueKey('card-signal-source:${pipe.prop}:${line.index}'),
          tip: 'Change signal source',
          onTap: () =>
              _openSourcePicker(Offset(Shape.z(16), Shape.z(28)), line, param),
          builder: (_, hot) => Container(
            height: Shape.z(22),
            padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
            decoration: BoxDecoration(
              color: hot ? WindowTokens.raised : Grey.g15,
              borderRadius: Shape.round(WindowTokens.chipRadius),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    srcLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyles.micro(
                      pipe.muted ? Grey.g44 : (hot ? Grey.g95 : Grey.g76),
                    ),
                  ),
                ),
                SizedBox(width: Shape.s(4)),
                DisclosureTriangle(
                  open: true,
                  size: Shape.z(6),
                  color: hot ? Grey.g95 : Grey.g56,
                ),
              ],
            ),
          ),
        ),
      ),
      if (pipe.isNumeric) ...[
        SizedBox(width: Shape.s(4)),
        Pressable(
          key: ValueKey('card-signal-op:${pipe.prop}:${line.index}'),
          tip: 'Cycle blend mode (+ add, * multiply, = replace)',
          onTap: () => _commit(
            updateSignalLine(
              widget.rawSignals,
              line.index,
              pipe.copyWith(op: nextSignalOp(pipe.op)),
            ),
          ),
          builder: (_, hot) => Container(
            width: Shape.z(22),
            height: Shape.z(22),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: hot ? WindowTokens.raised : Grey.g15,
              borderRadius: Shape.round(WindowTokens.chipRadius),
            ),
            child: Text(
              pipe.op,
              style: TextStyles.micro(hot ? Grey.g95 : WindowTokens.accentInk)
                  .copyWith(fontWeight: FontWeight.w600),
            ),
          ),
        ),
      ],
      SizedBox(width: Shape.s(2)),
      IconPress(
        (ink) => Glyph(
          pipe.muted ? TimelineGlyphs.eyeOff : TimelineGlyphs.eye,
          size: Shape.z(10),
          color: pipe.muted ? Grey.g44 : ink,
        ),
        key: ValueKey('card-signal-mute:${pipe.prop}:${line.index}'),
        tip: pipe.muted ? 'Unmute signal' : 'Mute signal',
        size: Shape.z(20),
        onTap: () => _commit(
          updateSignalLine(
            widget.rawSignals,
            line.index,
            pipe.copyWith(muted: !pipe.muted),
          ),
        ),
      ),
      IconPress(
        (ink) => Glyph(AppGlyphs.close, size: Shape.z(8), color: ink),
        key: ValueKey('card-signal-remove:${pipe.prop}:${line.index}'),
        tip: 'Remove signal',
        size: Shape.z(20),
        onTap: () {
          setState(() {
            _expandedLine = null;
            _draftNums.clear();
          });
          _commit(updateSignalLine(widget.rawSignals, line.index, null));
        },
      ),
    ],
  );

  Widget _buildEditorShapingRow(SignalLine line, SignalPipe pipe) {
    final easeLabel =
        (pipe.ease == null || pipe.ease!.isEmpty || pipe.ease == 'linear')
        ? 'Linear'
        : pipe.ease!;
    final hasPulse = pipe.pulse != null;
    final onPromote = widget.doc.actions.onPromoteSignalToJs;
    return Padding(
      padding: EdgeInsets.only(top: Shape.s(4)),
      child: Row(
        children: [
          Expanded(
            child: Pressable(
              key: ValueKey('card-signal-ease:${pipe.prop}:${line.index}'),
              tip: 'Shape signal response with an easing curve (unclamped overshoot)',
              onTap: () =>
                  _openEasePicker(Offset(Shape.z(16), Shape.z(52)), line),
              builder: (_, hot) => Container(
                height: Shape.z(22),
                padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
                decoration: BoxDecoration(
                  color: hot ? WindowTokens.raised : Grey.g15,
                  borderRadius: Shape.round(WindowTokens.chipRadius),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        'Ease: $easeLabel',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyles.micro(
                          easeLabel == 'Linear'
                              ? (hot ? Grey.g95 : Grey.g56)
                              : (hot ? Grey.g95 : WindowTokens.accentInk),
                        ),
                      ),
                    ),
                    SizedBox(width: Shape.s(4)),
                    DisclosureTriangle(
                      open: true,
                      size: Shape.z(6),
                      color: hot ? Grey.g95 : Grey.g56,
                    ),
                  ],
                ),
              ),
            ),
          ),
          SizedBox(width: Shape.s(4)),
          Pressable(
            key: ValueKey('card-signal-pulse:${pipe.prop}:${line.index}'),
            tip: hasPulse
                ? '1-frame rising-edge pulse active · Click to disable'
                : 'Fire 1-frame pulse when signal crosses threshold (0.5)',
            onTap: () => _commit(
              updateSignalLine(
                widget.rawSignals,
                line.index,
                hasPulse
                    ? pipe.copyWith(clearPulse: true)
                    : pipe.copyWith(pulse: 0.5),
              ),
            ),
            builder: (_, hot) => Container(
              height: Shape.z(22),
              padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: hasPulse
                    ? Accent.fill
                    : (hot ? WindowTokens.raised : Grey.g15),
                borderRadius: Shape.round(WindowTokens.chipRadius),
              ),
              child: Text(
                '1f Pulse',
                style: TextStyles.micro(
                  hasPulse ? Accent.on : (hot ? Grey.g95 : Grey.g76),
                ).copyWith(fontWeight: hasPulse ? FontWeight.w600 : null),
              ),
            ),
          ),
          if (onPromote != null) ...[
            SizedBox(width: Shape.s(4)),
            Pressable(
              key: ValueKey('card-signal-promote:${pipe.prop}:${line.index}'),
              tip: 'Promote this Signal into an editable JS expression in Code',
              onTap: () {
                setState(() {
                  _expandedLine = null;
                  _draftNums.clear();
                });
                onPromote(line.index, widget.rawSignals);
              },
              builder: (_, hot) => Container(
                height: Shape.z(22),
                padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: hot ? WindowTokens.raised : Grey.g15,
                  borderRadius: Shape.round(WindowTokens.chipRadius),
                ),
                child: Text(
                  'JS ↗',
                  style: TextStyles.micro(hot ? Grey.g95 : Grey.g76),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildInlineEditor(
    SignalLine line,
    Map<int, String> layerNames,
    Set<int> existingIds,
  ) {
    final pipe = line.pipe!;
    final param = widget.paramsById[pipe.prop];
    final broken = pipe.isBroken(existingIds);
    final srcLabel = pipe.shortSource(layerNames);
    final argFields = signalArgFieldsOf(pipe);
    final cellChip = ChipLook.tool.copyWith(height: 24, padX: 7);
    final (unitScale, _) =
        widget.doc.actions.unitReadingOf?.call(pipe.prop) ?? (1.0, 0.0);
    final safeScale = (unitScale.isFinite && unitScale.abs() > 1e-9)
        ? unitScale.abs()
        : 1.0;
    final boundPerPx = pipe.op == '*'
        ? 0.01
        : (param?.perPx ?? 0.5) / safeScale;
    final boundStep = pipe.op == '*' ? 0.05 : (param?.step ?? 1.0) / safeScale;
    final boundDec = safeScale >= 10 ? 3 : 2;

    return Container(
      key: ValueKey('card-signal-editor:${pipe.prop}:${line.index}'),
      margin: EdgeInsets.only(top: Shape.s(6)),
      padding: EdgeInsets.all(Shape.s(6)),
      decoration: BoxDecoration(
        color: InspectorSkin.well,
        borderRadius: Shape.round(6),
        border: Border.all(color: broken ? Role.warning : Grey.g20),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildEditorHeader(line, pipe, param, srcLabel),
          if (broken && widget.layers.isNotEmpty) ...[
            SizedBox(height: Shape.s(4)),
            Wrap(
              spacing: Shape.s(4),
              runSpacing: Shape.s(4),
              children: [
                for (final other in widget.layers.take(4))
                  Chip(
                    key: ValueKey(
                      'card-signal-fix:${pipe.prop}:${line.index}:${other.id}',
                    ),
                    label: 'Relink → ${other.name}',
                    look: cellChip,
                    onTap: () => _commit(
                      repairSignalLayerRef(
                        widget.rawSignals,
                        pipe.refLayerId!,
                        other.id,
                      ),
                    ),
                  ),
              ],
            ),
          ],
          if (pipe.isNumeric) ...[
            SizedBox(height: Shape.s(4)),
            Row(
              children: [
                Expanded(
                  child: _buildEditorField(
                    line: line,
                    pipe: pipe,
                    fieldKey: 'lo',
                    caption: 'Lo',
                    current: pipe.lo,
                    perPx: boundPerPx,
                    step: boundStep,
                    dec: boundDec,
                    apply: (v) => pipe.copyWith(lo: v),
                  ),
                ),
                SizedBox(width: Shape.s(4)),
                Expanded(
                  child: _buildEditorField(
                    line: line,
                    pipe: pipe,
                    fieldKey: 'hi',
                    caption: 'Hi',
                    current: pipe.hi,
                    perPx: boundPerPx,
                    step: boundStep,
                    dec: boundDec,
                    apply: (v) => pipe.copyWith(hi: v),
                  ),
                ),
              ],
            ),
          ],
          if (argFields.isNotEmpty) ...[
            SizedBox(height: Shape.s(4)),
            Row(
              children: [
                for (var i = 0; i < argFields.length; i++) ...[
                  if (i > 0) SizedBox(width: Shape.s(4)),
                  Expanded(
                    child: _buildEditorField(
                      line: line,
                      pipe: pipe,
                      fieldKey: argFields[i].key,
                      caption: argFields[i].label,
                      current: argFields[i].value,
                      perPx: argFields[i].perPx,
                      step: argFields[i].step,
                      dec: argFields[i].dec,
                      min: argFields[i].min,
                      apply: (v) =>
                          updateSignalArg(pipe, argFields[i].argIndex, v),
                    ),
                  ),
                ],
              ],
            ),
          ],
          if (pipe.source == 'ref') ...[
            SizedBox(height: Shape.s(4)),
            Chip(
              key: ValueKey('card-signal-refprop:${pipe.prop}:${line.index}'),
              label:
                  'Prop: ${propDisplayLabel(pipe.args.length >= 2 ? pipe.args[1] : 'x')}',
              look: cellChip,
              onTap: () =>
                  _openRefPropPicker(Offset(Shape.z(16), Shape.z(52)), line),
            ),
          ],
          _buildEditorShapingRow(line, pipe),
        ],
      ),
    );
  }
}
