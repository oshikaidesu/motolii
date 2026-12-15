// Non-destructive Path guide (`copy_on`/`copy_on_offset`/`copy_on_fit`), per-letter Pivot,
// Clip Mask & Delay controls integrated into the Text Details popover, plus Tab Stop widgets.
import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/cards/text/text_meta.dart';
import 'package:motolii/inspector/controls/chooser.dart';
import 'package:motolii/inspector/controls/inspector_number_field.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/rows/row_info.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/gestures/text_gestures.dart' show TypedField;
import 'package:motolii/widgets/gestures/two_finger_gestures.dart'
    show pressingDevices;
import 'package:motolii/widgets/overlays/tip.dart';
import 'package:motolii/widgets/primitives/controls.dart'
    show IconPress, Pressable, Segmented;

/// Text card parameters drawn inside the Text Details popover (registered via `host_cards.dart`).
const textPathDrawn = {
  'copy_on',
  'copy_on_offset',
  'copy_on_fit',
  'text_clip',
  'text_pivot',
  'stagger',
  'stagger_mode',
  'stagger_from',
};

/// Flow tab Path guide (`copy_on`), Offset (`copy_on_offset`), and Fit (`copy_on_fit`) controls.
class TextPathControls extends StatelessWidget {
  const TextPathControls({super.key, required this.doc, required this.layer});

  final InspectorValues doc;
  final Map<String, Parameter> layer;

  @override
  Widget build(BuildContext context) {
    final onParam = layer['copy_on'];
    if (onParam == null) return const SizedBox.shrink();
    final slideParam = layer['copy_on_offset'];
    final fitParam = layer['copy_on_fit'];
    final hasGuide = (doc.get(InspectorKey.value('copy_on')) ?? 0) > 0.5;
    final fitIdx = (doc.get(InspectorKey.value('copy_on_fit')) ?? 0)
        .round()
        .clamp(0, 1);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            SizedBox(
              width: Shape.z(40),
              child: Text('Path', style: TextStyles.micro(Grey.g63)),
            ),
            Expanded(
              flex: 3,
              child: SizedBox(
                key: const ValueKey('text:path'),
                height: InspectorSkin.cell,
                child: Chooser(
                  id: InspectorKey.value('copy_on'),
                  options: onParam.options,
                ),
              ),
            ),
            if (hasGuide && slideParam != null) ...[
              SizedBox(width: InspectorSkin.tileGap),
              Expanded(
                flex: 2,
                child: RowInfo(
                  keys:
                      doc.keys[InspectorKey.value('copy_on_offset')] ??
                      KeyframeState.off,
                  child: InspectorNumberField(
                    slideParam,
                    id: InspectorKey.value('copy_on_offset'),
                    caption: 'Offset',
                    compact: true,
                    showUnitWhenCompact: true,
                  ),
                ),
              ),
            ],
          ],
        ),
        if (hasGuide && fitParam != null) ...[
          SizedBox(height: Shape.s(4)),
          Row(
            children: [
              SizedBox(
                width: Shape.z(40),
                child: Text('Fit', style: TextStyles.micro(Grey.g63)),
              ),
              Expanded(
                child: Segmented(
                  key: const ValueKey('text:path_fit'),
                  items: const ['Fit', 'Flow'],
                  index: fitIdx,
                  subtle: true,
                  compact: true,
                  onChanged: (i) =>
                      doc.set(InspectorKey.value('copy_on_fit'), i.toDouble()),
                ),
              ),
            ],
          ),
        ],
        SizedBox(height: Shape.s(6)),
      ],
    );
  }
}

/// Type tab Pivot (`text_pivot`), Clip Mask (`None | Line | Letter`), and Delay (`stagger`) controls.
class TextMotionControls extends StatelessWidget {
  const TextMotionControls({super.key, required this.doc, required this.layer});

  final InspectorValues doc;
  final Map<String, Parameter> layer;

  @override
  Widget build(BuildContext context) {
    final pivotParam = layer['text_pivot'];
    final hasClip = layer.containsKey('text_clip');
    final staggerParam = layer['stagger'];
    if (pivotParam == null && !hasClip && staggerParam == null) {
      return const SizedBox.shrink();
    }
    final clipIdx = (doc.get(InspectorKey.value('text_clip')) ?? 0)
        .round()
        .clamp(0, 2);
    final staggerModeIdx = (doc.get(InspectorKey.value('stagger_mode')) ?? 0)
        .round()
        .clamp(0, 1);
    final staggerFromIdx = (doc.get(InspectorKey.value('stagger_from')) ?? 0)
        .round()
        .clamp(0, 3);
    final staggerVal = doc.get(InspectorKey.value('stagger')) ?? 0.0;
    final staggerKeyed =
        (doc.keys[InspectorKey.value('stagger')] ?? KeyframeState.off) !=
        KeyframeState.off;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (pivotParam != null) ...[
          SizedBox(height: Shape.s(6)),
          Row(
            children: [
              SizedBox(
                width: Shape.z(40),
                child: Text('Pivot', style: TextStyles.micro(Grey.g63)),
              ),
              Expanded(
                child: RowInfo(
                  keys:
                      doc.keys[InspectorKey.value('text_pivot')] ??
                      KeyframeState.off,
                  child: InspectorNumberField(
                    pivotParam,
                    key: const ValueKey('text:pivot'),
                    id: InspectorKey.value('text_pivot'),
                    caption: '',
                    compact: true,
                    showUnitWhenCompact: true,
                  ),
                ),
              ),
            ],
          ),
        ],
        if (hasClip) ...[
          SizedBox(height: Shape.s(6)),
          Row(
            children: [
              SizedBox(
                width: Shape.z(40),
                child: Text('Mask', style: TextStyles.micro(Grey.g63)),
              ),
              Expanded(
                child: Segmented(
                  key: const ValueKey('text:clip'),
                  items: const ['None', 'Line', 'Letter'],
                  index: clipIdx,
                  subtle: true,
                  compact: true,
                  onChanged: (i) =>
                      doc.set(InspectorKey.value('text_clip'), i.toDouble()),
                ),
              ),
            ],
          ),
        ],
        if (staggerParam != null) ...[
          SizedBox(height: Shape.s(6)),
          Row(
            children: [
              SizedBox(
                width: Shape.z(40),
                child: Text('Delay', style: TextStyles.micro(Grey.g63)),
              ),
              Expanded(
                flex: 5,
                child: RowInfo(
                  keys:
                      doc.keys[InspectorKey.value('stagger')] ??
                      KeyframeState.off,
                  child: InspectorNumberField(
                    staggerParam,
                    id: InspectorKey.value('stagger'),
                    caption: '',
                    compact: true,
                    showUnitWhenCompact: true,
                  ),
                ),
              ),
              if (layer.containsKey('stagger_mode')) ...[
                SizedBox(width: InspectorSkin.tileGap),
                Expanded(
                  flex: 6,
                  child: Segmented(
                    key: const ValueKey('text:stagger_mode'),
                    items: const ['Total', 'Step'],
                    index: staggerModeIdx,
                    subtle: true,
                    compact: true,
                    onChanged: (i) => doc.set(
                      InspectorKey.value('stagger_mode'),
                      i.toDouble(),
                    ),
                  ),
                ),
              ],
            ],
          ),
          if ((staggerVal.abs() > 1e-6 || staggerKeyed) &&
              layer.containsKey('stagger_from')) ...[
            SizedBox(height: Shape.s(4)),
            Row(
              children: [
                SizedBox(
                  width: Shape.z(40),
                  child: Text('From', style: TextStyles.micro(Grey.g63)),
                ),
                Expanded(
                  child: Segmented(
                    key: const ValueKey('text:stagger_from'),
                    items: const ['Start', 'Mid', 'End', 'Edge'],
                    index: staggerFromIdx,
                    subtle: true,
                    compact: true,
                    onChanged: (i) => doc.set(
                      InspectorKey.value('stagger_from'),
                      i.toDouble(),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ],
    );
  }
}

/// Summary tags appended to the Text Details Footer when Path / Mask / Pivot are active.
List<String> textPathSummary(
  InspectorValues doc,
  Map<String, Parameter> layer,
) {
  final out = <String>[];
  if (layer.containsKey('copy_on')) {
    if ((doc.get(InspectorKey.value('copy_on')) ?? 0) > 0.5) out.add('Path');
  }
  if (layer.containsKey('text_clip')) {
    final c = (doc.get(InspectorKey.value('text_clip')) ?? 0).round();
    if (c == 1) out.add('Line Mask');
    if (c == 2) out.add('Mask');
  }
  if (layer.containsKey('text_pivot')) {
    final piv = doc.get(InspectorKey.value('text_pivot')) ?? 0.0;
    if (piv.abs() > 0.5) out.add('Pivot ${piv.round()}%');
  }
  return out;
}

/// Scrubbable + directly editable tab stop position (`8em`), extracted from `text_typeset_bar.dart`.
class TextTabPosField extends StatefulWidget {
  const TextTabPosField({
    required this.posEm,
    required this.onChanged,
    super.key,
  });

  final double posEm;
  final ValueChanged<double> onChanged;

  @override
  State<TextTabPosField> createState() => _TextTabPosFieldState();
}

class _TextTabPosFieldState extends State<TextTabPosField> {
  bool _editing = false;
  double _dragStart = 0;
  double _dragAccum = 0;

  @override
  Widget build(BuildContext context) {
    final numStr = widget.posEm == widget.posEm.roundToDouble()
        ? '${widget.posEm.round()}'
        : widget.posEm.toStringAsFixed(1);
    if (_editing) {
      return Container(
        width: Shape.z(36),
        height: Shape.z(20),
        padding: EdgeInsets.symmetric(horizontal: Shape.s(4)),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: InspectorSkin.well,
          borderRadius: Shape.round(4),
          border: Border.all(color: Accent.ink),
        ),
        child: TypedField(
          text: numStr,
          take: true,
          standing: true,
          align: TextAlign.center,
          style: TextStyles.micro(Grey.g95),
          cursor: Grey.g95,
          selection: Role.selected.withValues(alpha: 0.4),
          onDone: (said) {
            if (said != null) {
              final cleaned = said.trim().replaceAll(RegExp(r'[^0-9.]'), '');
              final parsed = double.tryParse(cleaned);
              if (parsed != null && parsed.isFinite) {
                widget.onChanged(parsed.clamp(0.5, 60.0));
              }
            }
            if (mounted) setState(() => _editing = false);
          },
        ),
      );
    }
    return Tip(
      'Tab position in em — drag horizontally to scrub or click to type',
      child: MouseRegion(
        cursor: SystemMouseCursors.resizeLeftRight,
        child: GestureDetector(
          supportedDevices: pressingDevices,
          onHorizontalDragStart: (_) {
            _dragStart = widget.posEm;
            _dragAccum = 0;
          },
          onHorizontalDragUpdate: (d) {
            _dragAccum += d.delta.dx;
            final stepped = ((_dragStart + _dragAccum * 0.08) * 2).round() / 2;
            widget.onChanged(stepped.clamp(0.5, 60.0));
          },
          onHorizontalDragCancel: () => _dragAccum = 0,
          onTap: () => setState(() => _editing = true),
          child: Container(
            width: Shape.z(36),
            height: Shape.z(20),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: InspectorSkin.well,
              borderRadius: Shape.round(4),
            ),
            child: Text(
              '${numStr}em',
              maxLines: 1,
              overflow: TextOverflow.clip,
              style: TextStyles.micro(Grey.g91),
            ),
          ),
        ),
      ),
    );
  }
}

/// One editable tab-stop row (position, alignment, leader, delete).
class TextTabStopRow extends StatelessWidget {
  const TextTabStopRow({
    super.key,
    required this.index,
    required this.stop,
    required this.leaderLabel,
    required this.onPosChanged,
    required this.onAlignChanged,
    required this.onCycleLeader,
    required this.onRemove,
  });

  final int index;
  final TabStopSpec stop;
  final String leaderLabel;
  final ValueChanged<double> onPosChanged;
  final ValueChanged<String> onAlignChanged;
  final VoidCallback onCycleLeader;
  final VoidCallback onRemove;

  static const _alignCodes = ['L', 'C', 'R', 'D'];
  static const _alignLabels = ['L', 'C', 'R', '.'];

  @override
  Widget build(BuildContext context) {
    final alignIdx = _alignCodes.indexOf(stop.align).clamp(0, 3);
    final hasLeader = stop.leader != null;
    return Row(
      children: [
        TextTabPosField(
          key: ValueKey('text:tab:$index:pos'),
          posEm: stop.posEm,
          onChanged: onPosChanged,
        ),
        SizedBox(width: Shape.s(4)),
        Expanded(
          child: Segmented(
            key: ValueKey('text:tab:$index:align'),
            items: _alignLabels,
            index: alignIdx,
            subtle: true,
            compact: true,
            onChanged: (i) => onAlignChanged(_alignCodes[i]),
          ),
        ),
        SizedBox(width: Shape.s(4)),
        Tip(
          'Tab leader — click to cycle (None / ... / --- / ___ / ・・・)',
          child: Pressable(
            key: ValueKey('text:tab:$index:leader'),
            onTap: onCycleLeader,
            tactile: true,
            builder: (_, hot) {
              final darkOn = hasLeader && !Grey.light;
              final lightOn = hasLeader && Grey.light;
              return Container(
                width: Shape.z(36),
                height: Shape.z(20),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: lightOn
                      ? (hot ? Grey.g100 : Grey.g91)
                      : darkOn
                      ? (hot ? Grey.g38 : Grey.g26)
                      : (hot ? Grey.g20 : InspectorSkin.well),
                  borderRadius: Shape.round(4),
                  border: darkOn
                      ? Border.all(color: WindowTokens.segmentEdge, width: 0.75)
                      : null,
                ),
                child: Text(
                  leaderLabel,
                  maxLines: 1,
                  overflow: TextOverflow.clip,
                  style: TextStyles.micro(
                    lightOn
                        ? Grey.g07
                        : darkOn
                        ? Grey.g95
                        : (hot ? Grey.g95 : Grey.g63),
                  ).copyWith(fontWeight: hasLeader ? FontWeight.w600 : null),
                ),
              );
            },
          ),
        ),
        SizedBox(width: Shape.s(2)),
        IconPress(
          (ink) => Text('×', style: TextStyles.micro(ink)),
          key: ValueKey('text:tab:$index:remove'),
          onTap: onRemove,
          tip: 'Remove tab stop',
        ),
      ],
    );
  }
}
