// Shared native Flutter renderer for declarative QuickJS UI trees
// (used by both Custom Docking Tabs and Effect Custom Inspector Cards).
// 詳細: docs/design/custom_panels.md
import 'package:motolii/skin/panel_style.dart';

import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:naked_ui/naked_ui.dart'
    show NakedCheckbox, NakedDisclosure, NakedToggleGroup, NakedToggleOption;

import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;
import 'package:motolii/widgets/custom_ui/panel_canvas.dart';
import 'package:motolii/widgets/custom_ui/panel_framed_surface.dart';
import 'package:motolii/widgets/custom_ui/panel_knob.dart';
import 'package:motolii/widgets/custom_ui/panel_node.dart';
import 'package:motolii/widgets/primitives/disclosure_triangle.dart';
import 'package:motolii/widgets/primitives/list_select.dart';
import 'package:motolii/widgets/primitives/number_field.dart';
import 'package:motolii/widgets/primitives/number_format.dart';
import 'package:motolii/widgets/gestures/text_gestures.dart' show TypedField;
import 'package:motolii/widgets/overlays/action_hints.dart'
    show ActionHint, ActionHintWidgetExt;

export 'package:motolii/widgets/custom_ui/panel_framed_surface.dart'
    show PanelActionCallback;

/// Renders a [PanelNode] tree using Motolii's native widgets and current skin
/// (or a creator's VST faceplate theme when `surface` / `style` is declared).
class PanelTreeView extends StatelessWidget {
  const PanelTreeView({
    required this.node,
    required this.onAction,
    this.baseFile = '',
    super.key,
  });

  final PanelNode node;
  final PanelActionCallback onAction;
  final String baseFile;

  @override
  Widget build(BuildContext context) => _buildNode(context, node);

  Alignment _parseAlign(String align) => switch (align) {
    'topLeft' => Alignment.topLeft,
    'topCenter' => Alignment.topCenter,
    'topRight' => Alignment.topRight,
    'centerLeft' => Alignment.centerLeft,
    'centerRight' => Alignment.centerRight,
    'bottomLeft' => Alignment.bottomLeft,
    'bottomCenter' => Alignment.bottomCenter,
    'bottomRight' => Alignment.bottomRight,
    _ => Alignment.center,
  };

  TextAlign _parseTextAlign(String align) => switch (align) {
    'center' => TextAlign.center,
    'right' => TextAlign.right,
    _ => TextAlign.left,
  };

  Widget _buildNode(BuildContext context, PanelNode n) {
    final theme = effectivePanelTheme(context);
    final st = effectivePanelStyle(n.style);
    final built =
        _buildLayoutNode(context, n, theme, st) ??
        _buildDisplayNode(n, theme, st) ??
        _buildControlNode(n, theme, st) ??
        buildPanelSurfaceNode(n, st, baseFile: baseFile, onAction: onAction) ??
        Text('Unknown node: ${n.type}', style: TextStyles.micro(Grey.g44));
    final nodeHints = _hintsFor(n);
    return nodeHints.isEmpty ? built : built.withHints(nodeHints);
  }

  /// Resolves author-provided Vism `hints` / `hint` / `tip`, or concise localized
  /// gesture defaults for tactile Vism controls (zero boilerplate for authors).
  List<ActionHint> _hintsFor(PanelNode n) {
    // `slider` and `number` forward custom hints directly to `_PanelNumberField` so inner `NumberField` never overrides them.
    if (n.type == 'slider' || n.type == 'number') return const [];
    if (n.hints.isNotEmpty) return n.hints;
    if (n.tip.isNotEmpty) return [ActionHint.text(n.tip)];
    if (n.disabled) return const [];
    return switch (n.type) {
      'knob' => [
        const ActionHint.drag('scrub'),
        const ActionHint.alt('fine'),
        const ActionHint.shift('coarse'),
        if (n.def != null) const ActionHint.dblClick('reset'),
      ],
      'fader' => [
        const ActionHint.drag('scrub'),
        if (n.def != null) const ActionHint.dblClick('reset'),
      ],
      'xy' => [
        const ActionHint.lmb('setxy'),
        const ActionHint.drag('setxy'),
        if (n.snap9) const ActionHint.text('snap'),
      ],
      'curve' => const [ActionHint.drag('movepoint')],
      'gradient' => const [ActionHint.drag('movestop')],
      'picker' => const [ActionHint.drag('movepin')],
      'sequencer' => const [ActionHint.lmb('toggle'), ActionHint.drag('paint')],
      'waveform' when n.id.isNotEmpty => [
        ActionHint.drag(n.threshold != null ? 'threshold' : 'scrub'),
      ],
      'svg' ||
      'canvas' ||
      'image' ||
      'shader' when n.id.isNotEmpty => const [ActionHint.drag('interact')],
      _ => const [],
    };
  }

  Widget? _buildLayoutNode(
    BuildContext context,
    PanelNode n,
    PanelThemeData theme,
    PanelStyle? st,
  ) {
    switch (n.type) {
      case 'column':
        final gap = st?.gap ?? Shape.s(6);
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (i, c) in n.children.indexed) ...[
              if (i > 0) SizedBox(height: gap),
              _buildNode(context, c),
            ],
          ],
        );

      case 'row':
        final gap = st?.gap ?? Shape.s(5);
        return Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            for (final (i, c) in n.children.indexed) ...[
              if (i > 0) SizedBox(width: gap),
              if (c.type == 'spacer')
                (c.size == null
                    ? const Spacer()
                    : SizedBox(width: Shape.s(c.size!)))
              else if (c.type == 'badge' || c.type == 'text')
                _buildNode(context, c)
              else
                Expanded(child: _buildNode(context, c)),
            ],
          ],
        );

      case 'grid':
        final cols = n.cols.clamp(1, 32);
        final rows = (n.children.length / cols).ceil();
        final gap = st?.gap ?? Shape.s(4);
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var r = 0; r < rows; r++) ...[
              if (r > 0) SizedBox(height: gap),
              Row(
                children: [
                  for (var c = 0; c < cols; c++) ...[
                    if (c > 0) SizedBox(width: gap),
                    Expanded(
                      child: (r * cols + c) < n.children.length
                          ? _buildNode(context, n.children[r * cols + c])
                          : const SizedBox.shrink(),
                    ),
                  ],
                ],
              ),
            ],
          ],
        );

      case 'box':
        final nextTheme = theme.mergeStyle(st);
        final gap = st?.gap ?? Shape.s(5);
        final pad = st?.resolvePadding() ?? EdgeInsets.all(Shape.s(8));
        final inner = n.children.length == 1
            ? _buildNode(context, n.children.first)
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (i, c) in n.children.indexed) ...[
                    if (i > 0) SizedBox(height: gap),
                    _buildNode(context, c),
                  ],
                ],
              );
        final dec =
            st?.toDecoration(
              fallbackRadius: 8.0,
              fallbackBorder: theme.border,
              fallbackBorderWidth: theme.borderWidth ?? 1.0,
            ) ??
            BoxDecoration(
              color: WindowTokens.card,
              borderRadius: Shape.round(6),
              border: Border.all(color: Grey.g20),
            );
        final Widget box = Container(
          height: st?.height,
          padding: pad,
          decoration: dec,
          child: PanelThemeScope(data: nextTheme, child: inner),
        );
        if (n.id.isNotEmpty) {
          return Pressable(
            key: ValueKey('panel:box:${n.id}'),
            onTap: n.disabled ? null : () => onAction(n.id, true),
            builder: (_, _) => box,
          );
        }
        return box;

      case 'stack':
        final explicitH = n.height ?? st?.height;
        if (n.children.isEmpty) {
          return explicitH != null
              ? SizedBox(height: explicitH)
              : const SizedBox.shrink();
        }
        // Keep a non-positioned anchor child when no explicit height is declared so unbounded parents never crash.
        Widget positionedOverlay(PanelNode c) => c.align == 'fill'
            ? Positioned.fill(child: _buildNode(context, c))
            : Positioned.fill(
                child: Align(
                  alignment: _parseAlign(c.align),
                  child: Padding(
                    padding: EdgeInsets.all(c.inset ?? 6.0),
                    child: _buildNode(context, c),
                  ),
                ),
              );
        Widget anchorChild(PanelNode c) {
          final built = _buildNode(context, c);
          if (c.align.isEmpty || c.align == 'fill') return built;
          return Align(
            alignment: _parseAlign(c.align),
            child: Padding(
              padding: EdgeInsets.all(c.inset ?? 6.0),
              child: built,
            ),
          );
        }

        final stack = Stack(
          clipBehavior: Clip.none,
          alignment: _parseAlign(n.align),
          children: [
            for (final (i, c) in n.children.indexed)
              if (i == 0 && (explicitH == null || c.align.isEmpty))
                anchorChild(c)
              else
                positionedOverlay(c),
          ],
        );
        return explicitH != null
            ? SizedBox(height: explicitH, child: stack)
            : stack;

      case 'section':
        return _PanelSection(
          title: n.title,
          initialOpen: n.open,
          style: st,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (i, c) in n.children.indexed) ...[
                if (i > 0) SizedBox(height: st?.gap ?? Shape.s(5)),
                _buildNode(context, c),
              ],
            ],
          ),
        );

      case 'divider':
        final col =
            resolvePanelColor(st?.border ?? '') ??
            resolvePanelColor(st?.bg ?? '') ??
            theme.border?.withValues(alpha: 0.35) ??
            Grey.g20;
        return Container(height: st?.height ?? 1.0, color: col);

      case 'spacer':
        return SizedBox(height: Shape.s(n.size ?? 6));

      default:
        return null;
    }
  }

  Widget? _buildDisplayNode(PanelNode n, PanelThemeData theme, PanelStyle? st) {
    switch (n.type) {
      case 'text':
        final ink =
            resolvePanelColor(st?.fg ?? '') ??
            (n.muted ? (theme.muted ?? Grey.g56) : (theme.fg ?? Grey.g91));
        final useMono = (st?.mono ?? false) || theme.mono;
        var ts = (n.bold ? TextStyles.name : TextStyles.micro)(ink);
        if (st?.fontSize != null || st?.letterSpacing != null || useMono) {
          ts = ts.copyWith(
            fontSize: st?.fontSize != null
                ? TextStyles.px(st!.fontSize!)
                : null,
            letterSpacing: st?.letterSpacing,
            fontFamily: useMono ? TextStyles.mono : null,
          );
        }
        return Text(
          n.text,
          textAlign: _parseTextAlign(st?.align ?? n.align),
          style: ts,
        );

      case 'badge':
        final tone =
            resolvePanelColor(st?.accent ?? '') ??
            resolvePanelColor(st?.bg ?? '') ??
            (n.tone.isEmpty
                ? (theme.accent ?? Accent.fill)
                : panelToneColor(n.tone));
        final customBg = resolvePanelColor(st?.bg ?? '');
        final customFg = resolvePanelColor(st?.fg ?? '');
        final customBorder = resolvePanelColor(st?.border ?? '');
        final bw = st?.borderWidth ?? 1.0;
        final rad = st?.radius ?? 4.0;
        final useMono = (st?.mono ?? false) || theme.mono;
        return Container(
          padding:
              st?.resolvePadding() ??
              EdgeInsets.symmetric(
                horizontal: Shape.s(6),
                vertical: Shape.s(2),
              ),
          decoration: BoxDecoration(
            color: customBg ?? tone.withValues(alpha: 0.16),
            borderRadius: BorderRadius.circular(rad),
            border: bw > 0
                ? Border.all(
                    color: customBorder ?? tone.withValues(alpha: 0.45),
                    width: bw,
                  )
                : null,
            boxShadow: st?.shadow == null ? null : [st!.shadow!.toBoxShadow()],
          ),
          child: Text(
            n.text,
            style:
                TextStyles.micro(
                  customFg ??
                      (customBg != null ? readableInkOn(customBg) : tone),
                ).copyWith(
                  fontSize: st?.fontSize != null
                      ? TextStyles.px(st!.fontSize!)
                      : null,
                  letterSpacing: st?.letterSpacing,
                  fontWeight: customBg != null ? FontWeight.w800 : null,
                  fontFamily: useMono ? TextStyles.mono : null,
                ),
          ),
        );

      case 'meter':
        final tone =
            resolvePanelColor(st?.accent ?? '') ??
            (n.tone.isEmpty
                ? (theme.accent ?? Accent.fill)
                : panelToneColor(n.tone));
        final trackCol =
            resolvePanelColor(st?.bg ?? '') ?? theme.controlBg ?? Grey.g20;
        final borderCol = resolvePanelColor(st?.border ?? '') ?? theme.border;
        final v = (n.numValue ?? 0.0).clamp(0.0, 1.0);
        final rad = st?.radius ?? 3.0;
        return PanelFieldLabel(
          label: n.label,
          color: resolvePanelColor(st?.muted ?? '') ?? theme.muted ?? Grey.g56,
          child: Container(
            height: st?.height ?? Shape.z(6),
            decoration: BoxDecoration(
              color: trackCol,
              borderRadius: BorderRadius.circular(rad),
              border: borderCol != null && (st?.borderWidth ?? 0) > 0
                  ? Border.all(color: borderCol, width: st!.borderWidth!)
                  : null,
            ),
            alignment: Alignment.centerLeft,
            child: FractionallySizedBox(
              widthFactor: v,
              child: Container(
                decoration: BoxDecoration(
                  color: tone,
                  borderRadius: BorderRadius.circular(rad),
                ),
              ),
            ),
          ),
        );

      case 'swatch':
        final swatchColor = parseHexColor(n.color) ?? Grey.g56;
        final rad = st?.radius ?? theme.radius ?? 4.0;
        final borderCol =
            resolvePanelColor(st?.border ?? '') ?? theme.border ?? Grey.g26;
        final bw = st?.borderWidth ?? (n.active ? 1.8 : 1.0);
        return Pressable(
          key: n.id.isEmpty ? null : ValueKey('panel:swatch:${n.id}'),
          onTap: n.id.isEmpty ? null : () => onAction(n.id, n.color),
          builder: (_, hot) => Container(
            height: st?.height ?? Shape.z(22),
            decoration: BoxDecoration(
              color: swatchColor,
              borderRadius: BorderRadius.circular(rad),
              border: Border.all(
                color: n.active
                    ? (theme.fg ?? Grey.g95)
                    : (hot ? Grey.g76 : borderCol),
                width: n.active ? math.max(1.8, bw) : bw,
              ),
              boxShadow: st?.shadow == null
                  ? null
                  : [st!.shadow!.toBoxShadow()],
            ),
          ),
        );

      default:
        return null;
    }
  }

  Widget? _buildControlNode(PanelNode n, PanelThemeData theme, PanelStyle? st) {
    switch (n.type) {
      case 'button':
        final accentCol =
            resolvePanelColor(st?.accent ?? '') ?? theme.accent ?? Accent.fill;
        final customBg = resolvePanelColor(st?.bg ?? '');
        final baseBg = customBg ?? theme.controlBg;
        final customFg = resolvePanelColor(st?.fg ?? '');
        final borderCol =
            resolvePanelColor(st?.border ?? '') ??
            theme.controlBorder ??
            theme.border;
        final bw = st?.borderWidth ?? theme.borderWidth ?? 1.0;
        final rad = st?.radius ?? theme.radius ?? 5.0;
        final sh = st?.shadow;
        final useMono = (st?.mono ?? false) || theme.mono;
        final highlighted = n.accent || n.active;
        final isSolidStyled =
            customBg != null || (highlighted && theme.accent != null);
        return Opacity(
          opacity: n.disabled ? 0.4 : 1.0,
          child: Pressable(
            key: n.id.isEmpty ? null : ValueKey('panel:btn:${n.id}'),
            onTap: n.disabled ? null : () => onAction(n.id, true),
            builder: (_, hot) {
              final fillCol = customBg != null
                  ? (hot
                        ? Color.lerp(customBg, DarkGrey.g100, 0.12)!
                        : customBg)
                  : (highlighted
                        ? (theme.accent != null
                              ? (hot
                                    ? Color.lerp(
                                        accentCol,
                                        DarkGrey.g100,
                                        0.12,
                                      )!
                                    : accentCol)
                              : accentCol.withValues(alpha: hot ? 0.28 : 0.18))
                        : (baseBg != null
                              ? (hot
                                    ? Color.lerp(baseBg, accentCol, 0.14)!
                                    : baseBg)
                              : (hot ? Grey.g26 : InspectorSkin.well)));
              final textCol =
                  customFg ??
                  (isSolidStyled
                      ? readableInkOn(fillCol)
                      : (highlighted
                            ? accentCol
                            : (theme.controlFg ??
                                  (hot ? Grey.g95 : Grey.g91))));
              final strokeCol =
                  borderCol ??
                  (highlighted ? accentCol.withValues(alpha: 0.70) : Grey.g26);
              return Container(
                height: st?.height ?? Shape.z(24),
                padding:
                    st?.resolvePadding() ??
                    EdgeInsets.symmetric(horizontal: Shape.s(8)),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: fillCol,
                  borderRadius: BorderRadius.circular(rad),
                  border: bw > 0
                      ? Border.all(color: strokeCol, width: bw)
                      : null,
                  boxShadow: sh == null ? null : [sh.toBoxShadow()],
                ),
                child: Text(
                  n.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyles.micro(textCol).copyWith(
                    fontSize: st?.fontSize != null
                        ? TextStyles.px(st!.fontSize!)
                        : null,
                    letterSpacing: st?.letterSpacing,
                    fontWeight: (isSolidStyled || bw >= 1.8)
                        ? FontWeight.w800
                        : null,
                    fontFamily: useMono ? TextStyles.mono : null,
                  ),
                ),
              );
            },
          ),
        );

      case 'toggle':
        final on = n.boolValue ?? false;
        final accentCol =
            resolvePanelColor(st?.accent ?? '') ?? theme.accent ?? Accent.fill;
        final borderCol =
            resolvePanelColor(st?.border ?? '') ??
            theme.controlBorder ??
            theme.border;
        final bw = st?.borderWidth ?? theme.borderWidth ?? 1.0;
        return NakedCheckbox(
          key: n.id.isEmpty ? null : ValueKey('panel:toggle:${n.id}'),
          value: on,
          enabled: !n.disabled,
          enableFeedback: false,
          semanticLabel: n.label,
          onChanged: n.disabled ? null : (next) => onAction(n.id, next ?? !on),
          builder: (_, cb, _) {
            final hot = !n.disabled && (cb.isHovered || cb.isFocused);
            return Opacity(
              opacity: n.disabled ? 0.4 : 1.0,
              child: Row(
                children: [
                  Container(
                    width: Shape.z(14),
                    height: Shape.z(14),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: on
                          ? accentCol.withValues(alpha: 0.22)
                          : (theme.controlBg ??
                                (hot ? Grey.g26 : InspectorSkin.well)),
                      borderRadius: Shape.round(3),
                      border: Border.all(
                        color: on
                            ? accentCol
                            : (borderCol ?? (hot ? Grey.g56 : Grey.g38)),
                        width: bw,
                      ),
                    ),
                    child: on
                        ? Container(
                            width: 6,
                            height: 6,
                            decoration: BoxDecoration(
                              color: accentCol,
                              borderRadius: Shape.round(1.5),
                            ),
                          )
                        : null,
                  ),
                  SizedBox(width: Shape.s(6)),
                  Expanded(
                    child: Text(
                      n.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyles.micro(
                        resolvePanelColor(st?.fg ?? '') ??
                            theme.fg ??
                            (hot ? Grey.g95 : Grey.g91),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        );

      case 'knob':
        final rawMin = n.min ?? 0.0;
        final rawMax = n.max ?? 1.0;
        final (kMin, kMax) = rawMin <= rawMax
            ? (rawMin, rawMax)
            : (rawMax, rawMin);
        return PanelKnob(
          knobKey: n.id.isEmpty ? null : ValueKey('panel:knob:${n.id}'),
          label: n.label,
          value: n.numValue ?? 0.0,
          min: kMin,
          max: kMax,
          def: n.def,
          step: n.step,
          dec: n.dec,
          unit: n.unit,
          size: n.size ?? 44.0,
          look: n.look.isEmpty ? 'arc' : n.look,
          color: n.color,
          trackColor: n.trackColor,
          capColor: n.capColor,
          borderColor: n.borderColor,
          style: st,
          onChanged: (v, {bool live = false}) => onAction(n.id, v, live: live),
        );

      case 'number':
      case 'slider':
        final cur = n.numValue ?? 0.0;
        final min = n.min;
        final max = n.max;
        final step = n.step ?? (n.type == 'slider' ? 0.01 : 1.0);
        final dec = n.dec ?? (step < 1 ? (step < 0.1 ? 2 : 1) : 0);
        final span = (min != null && max != null && max > min)
            ? (max - min)
            : 100.0;
        final customHints = n.hints.isNotEmpty
            ? n.hints
            : (n.tip.isNotEmpty ? [ActionHint.text(n.tip)] : null);
        return _PanelNumberField(
          fieldKey: n.id.isEmpty ? null : ValueKey('panel:num:${n.id}'),
          value: cur,
          dec: dec,
          unit: n.unit,
          caption: n.label.isEmpty ? null : n.label,
          min: min,
          max: max,
          def: n.def,
          perPx: span / 140.0,
          step: step,
          height: st?.height ?? InspectorSkin.tile,
          hints: customHints,
          onAction: (v, {bool live = false}) => onAction(n.id, v, live: live),
        );

      case 'select':
        final accentCol =
            resolvePanelColor(st?.accent ?? '') ?? theme.accent ?? Accent.fill;
        final customBg = resolvePanelColor(st?.bg ?? '') ?? theme.controlBg;
        final borderCol =
            resolvePanelColor(st?.border ?? '') ??
            theme.controlBorder ??
            theme.border;
        final bw = st?.borderWidth ?? theme.borderWidth ?? 1.0;
        final rad = st?.radius ?? theme.radius ?? 4.0;
        final useMono = (st?.mono ?? false) || theme.mono;
        final solidSelected =
            st?.accent.isNotEmpty == true || theme.accent != null;
        return PanelFieldLabel(
          label: n.label,
          color: resolvePanelColor(st?.muted ?? '') ?? theme.muted ?? Grey.g56,
          child: n.options.length > 4
              ? ListSelect<String>(
                  value: n.options.contains(n.stringValue)
                      ? n.stringValue
                      : n.options.first,
                  options: [for (final opt in n.options) (opt, opt)],
                  onChanged: (opt) => onAction(n.id, opt),
                  itemHeight: Shape.z(22),
                  minWidth: Shape.z(100),
                  builder: (_, selState, _) {
                    final hot = selState.isHovered || selState.isOpen;
                    final bgCol =
                        customBg ?? (hot ? Grey.g26 : InspectorSkin.well);
                    final fgCol =
                        resolvePanelColor(st?.fg ?? '') ??
                        theme.controlFg ??
                        (hot ? Grey.g95 : Grey.g91);
                    return Container(
                      key: n.id.isEmpty
                          ? null
                          : ValueKey('panel:select:${n.id}'),
                      height: st?.height ?? Shape.z(22),
                      padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
                      decoration: BoxDecoration(
                        color: bgCol,
                        borderRadius: BorderRadius.circular(rad),
                        border: bw > 0
                            ? Border.all(
                                color: selState.isOpen
                                    ? accentCol
                                    : (borderCol ?? Grey.g26),
                                width: bw,
                              )
                            : null,
                        boxShadow: st?.shadow == null
                            ? null
                            : [st!.shadow!.toBoxShadow()],
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              n.stringValue.isNotEmpty
                                  ? n.stringValue
                                  : n.options.first,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyles.micro(fgCol).copyWith(
                                fontSize: st?.fontSize != null
                                    ? TextStyles.px(st!.fontSize!)
                                    : null,
                                fontFamily: useMono ? TextStyles.mono : null,
                              ),
                            ),
                          ),
                          DisclosureTriangle(open: true, hot: hot),
                        ],
                      ),
                    );
                  },
                )
              : NakedToggleGroup<String>(
                  selectedValue: n.stringValue,
                  onChanged: (opt) {
                    if (opt != null) onAction(n.id, opt);
                  },
                  child: Row(
                    children: [
                      for (final (i, opt) in n.options.indexed) ...[
                        if (i > 0) SizedBox(width: st?.gap ?? Shape.s(3)),
                        Expanded(
                          child: NakedToggleOption<String>(
                            key: n.id.isEmpty
                                ? null
                                : ValueKey('panel:opt:${n.id}:$opt'),
                            value: opt,
                            enableFeedback: false,
                            semanticLabel: opt,
                            builder: (_, optState, _) {
                              final selected = optState.isSelected;
                              final hot =
                                  optState.isHovered || optState.isFocused;
                              final bgCol = selected
                                  ? (solidSelected
                                        ? accentCol
                                        : accentCol.withValues(alpha: 0.20))
                                  : (customBg ??
                                        (hot ? Grey.g26 : InspectorSkin.well));
                              final fgCol = selected
                                  ? (solidSelected
                                        ? readableInkOn(accentCol)
                                        : accentCol)
                                  : (resolvePanelColor(st?.fg ?? '') ??
                                        theme.controlFg ??
                                        (hot ? Grey.g95 : Grey.g76));
                              return Container(
                                height: st?.height ?? Shape.z(22),
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: bgCol,
                                  borderRadius: BorderRadius.circular(rad),
                                  border: bw > 0
                                      ? Border.all(
                                          color: selected
                                              ? (borderCol ??
                                                    accentCol.withValues(
                                                      alpha: 0.65,
                                                    ))
                                              : (borderCol ?? Grey.g26),
                                          width: bw,
                                        )
                                      : null,
                                  boxShadow: st?.shadow == null
                                      ? null
                                      : [st!.shadow!.toBoxShadow()],
                                ),
                                child: Text(
                                  opt,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyles.micro(fgCol).copyWith(
                                    fontSize: st?.fontSize != null
                                        ? TextStyles.px(st!.fontSize!)
                                        : null,
                                    fontWeight: selected && solidSelected
                                        ? FontWeight.w800
                                        : null,
                                    fontFamily: useMono
                                        ? TextStyles.mono
                                        : null,
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
        );

      case 'input':
      case 'color':
        final swatch = n.type == 'color' ? parseHexColor(n.stringValue) : null;
        final bgCol =
            resolvePanelColor(st?.bg ?? '') ??
            theme.controlBg ??
            InspectorSkin.well;
        final borderCol =
            resolvePanelColor(st?.border ?? '') ??
            theme.controlBorder ??
            Grey.g26;
        final fgCol =
            resolvePanelColor(st?.fg ?? '') ?? theme.controlFg ?? Grey.g91;
        return PanelFieldLabel(
          label: n.label,
          child: Container(
            height: st?.height ?? Shape.z(22),
            padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
            decoration: BoxDecoration(
              color: bgCol,
              borderRadius: BorderRadius.circular(st?.radius ?? 4.0),
              border: Border.all(
                color: borderCol,
                width: st?.borderWidth ?? 1.0,
              ),
            ),
            child: Row(
              children: [
                if (swatch != null) ...[
                  Container(
                    width: Shape.z(12),
                    height: Shape.z(12),
                    decoration: BoxDecoration(
                      color: swatch,
                      borderRadius: Shape.round(2),
                      border: Border.all(color: Grey.g38),
                    ),
                  ),
                  SizedBox(width: Shape.s(5)),
                ],
                Expanded(
                  child: TypedField(
                    key: n.id.isEmpty ? null : ValueKey('panel:in:${n.id}'),
                    text: n.stringValue,
                    placeholder: n.placeholder,
                    placeholderStyle: TextStyles.micro(theme.muted ?? Grey.g56),
                    standing: true,
                    escapes: true,
                    style: TextStyles.micro(fgCol),
                    cursor: fgCol,
                    selection: Role.selected.withValues(alpha: 0.4),
                    onDone: (said) {
                      if (said != null) onAction(n.id, said);
                    },
                  ),
                ),
              ],
            ),
          ),
        );

      case 'xy':
        final rawMin = n.min ?? -1.0;
        final rawMax = n.max ?? 1.0;
        final (xyMin, xyMax) = rawMin <= rawMax
            ? (rawMin, rawMax)
            : (rawMax, rawMin);
        return PanelXyPad(
          padKey: n.id.isEmpty ? null : ValueKey('panel:xy:${n.id}'),
          label: n.label,
          x: n.x,
          y: n.y,
          min: xyMin,
          max: xyMax,
          snap9: n.snap9,
          style: st,
          onPick: (nx, ny, {bool live = false}) =>
              onAction(n.id, {'x': nx, 'y': ny}, live: live),
        );

      default:
        return null;
    }
  }
}

/// Tracks live drag values for panel number/slider fields so `onDrop` commits
/// the dragged value even when the parent does not rebuild mid-drag.
class _PanelNumberField extends StatefulWidget {
  const _PanelNumberField({
    required this.fieldKey,
    required this.value,
    required this.dec,
    required this.unit,
    required this.caption,
    required this.min,
    required this.max,
    this.def,
    required this.perPx,
    required this.step,
    required this.height,
    this.hints,
    required this.onAction,
  });

  final Key? fieldKey;
  final double value;
  final int dec;
  final String unit;
  final String? caption;
  final double? min;
  final double? max;
  final double? def;
  final double perPx;
  final double step;
  final double height;
  final List<ActionHint>? hints;
  final void Function(double value, {bool live}) onAction;

  @override
  State<_PanelNumberField> createState() => _PanelNumberFieldState();
}

class _PanelNumberFieldState extends State<_PanelNumberField> {
  double? _live;

  @override
  Widget build(BuildContext context) {
    final rawMin = widget.min;
    final rawMax = widget.max;
    final (min, max) = (rawMin != null && rawMax != null && rawMin > rawMax)
        ? (rawMax, rawMin)
        : (rawMin, rawMax);
    return NumberField(
      key: widget.fieldKey,
      value: () => _live ?? widget.value,
      text: (v, _) => formatNumber(v, widget.dec),
      unit: (_, _) => widget.unit,
      caption: widget.caption,
      min: min,
      max: max,
      perPx: widget.perPx,
      step: widget.step,
      hints: widget.hints,
      reach: (to, _) =>
          (min != null && max != null) ? to.clamp(min, max).toDouble() : to,
      onGrab: () => _live = widget.value,
      onChange: (v) {
        _live = v;
        widget.onAction(v, live: true);
      },
      onType: (v) {
        _live = null;
        final clamped = (min != null && max != null)
            ? v.clamp(min, max).toDouble()
            : v;
        widget.onAction(clamped);
      },
      onReset: widget.def == null
          ? null
          : () {
              _live = null;
              final d = widget.def!;
              final clamped = (min != null && max != null)
                  ? d.clamp(min, max).toDouble()
                  : d;
              widget.onAction(clamped);
            },
      onDrop: () {
        final finalVal = _live ?? widget.value;
        _live = null;
        widget.onAction(finalVal);
      },
      height: widget.height,
      pad: InspectorSkin.tilePad,
    );
  }
}

class _PanelSection extends StatelessWidget {
  const _PanelSection({
    required this.title,
    required this.initialOpen,
    required this.child,
    this.style,
  });

  final String title;
  final bool initialOpen;
  final Widget child;
  final PanelStyle? style;

  @override
  Widget build(BuildContext context) {
    final theme = effectivePanelTheme(context);
    final st = effectivePanelStyle(style);
    final dec =
        st?.toDecoration(
          fallbackBg: theme.controlBg ?? WindowTokens.card,
          fallbackBorder: theme.border ?? Grey.g20,
          fallbackRadius: theme.radius ?? 6.0,
          forceBorder: true,
        ) ??
        BoxDecoration(
          color: theme.controlBg ?? WindowTokens.card,
          borderRadius: BorderRadius.circular(theme.radius ?? 6.0),
          border: Border.all(
            color: theme.border ?? Grey.g20,
            width: theme.borderWidth ?? 1.0,
          ),
        );
    return Container(
      padding: st?.resolvePadding() ?? EdgeInsets.all(Shape.s(6)),
      decoration: dec,
      child: NakedDisclosure(
        defaultExpanded: initialOpen,
        enableFeedback: false,
        semanticLabel: title,
        builder: (_, d, _) {
          final hot = d.isHovered || d.isFocused;
          return Row(
            children: [
              DisclosureTriangle(open: d.isExpanded, hot: hot),
              SizedBox(width: Shape.s(4)),
              Text(
                title,
                style: TextStyles.micro(
                  hot ? (theme.fg ?? Grey.g95) : (theme.fg ?? Grey.g76),
                ),
              ),
            ],
          );
        },
        panel: Padding(
          padding: EdgeInsets.only(top: Shape.s(5)),
          child: child,
        ),
      ),
    );
  }
}
