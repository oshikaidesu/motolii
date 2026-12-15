// Non-destructive Text-on-Path (`arc`/`wave`/`circle`/`layer`), per-letter Pivot & Clip Mask
// controls integrated into the Text Details popover, plus extracted Tab Stop row widgets.
import 'dart:math' as math;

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
import 'package:motolii/widgets/painting/paint_helpers.dart';
import 'package:motolii/widgets/primitives/controls.dart'
    show IconPress, Pressable, Segmented;

/// Text card parameters drawn inside the Text Details popover (registered via `host_cards.dart`).
const textPathDrawn = {
  'text_path',
  'text_path_bend',
  'text_path_fit',
  'copy_on',
  'copy_on_offset',
  'text_clip',
  'text_pivot',
  'stagger',
  'stagger_mode',
  'stagger_from',
};

const _pathModes = ['', 'arc', 'wave', 'circle', 'layer'];

int _pathModeIndex(String raw) {
  final t = raw.trim();
  if (t.isEmpty || t == 'none') return 0;
  final idx = _pathModes.indexOf(t);
  return idx >= 0 ? idx : 4;
}

void drawTextPathMark(Canvas c, Size s, Color ink, int mode) {
  final p = Paint()
    ..color = ink
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.4
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;
  final w = s.width, h = s.height;
  switch (mode) {
    case 0: // Straight / None
      c.drawLine(Offset(w * 0.16, h * 0.56), Offset(w * 0.84, h * 0.56), p);
    case 1: // Arc
      final path = Path()
        ..moveTo(w * 0.16, h * 0.68)
        ..quadraticBezierTo(w * 0.5, h * 0.14, w * 0.84, h * 0.68);
      c.drawPath(path, p);
    case 2: // Wave
      final path = Path()
        ..moveTo(w * 0.12, h * 0.54)
        ..cubicTo(w * 0.32, h * 0.16, w * 0.42, h * 0.16, w * 0.50, h * 0.54)
        ..cubicTo(w * 0.58, h * 0.90, w * 0.68, h * 0.90, w * 0.88, h * 0.54);
      c.drawPath(path, p);
    case 3: // Circle
      c.drawCircle(Offset(w * 0.5, h * 0.5), math.min(w, h) * 0.30, p);
    default: // Layer path
      final path = Path()
        ..moveTo(w * 0.18, h * 0.72)
        ..cubicTo(w * 0.30, h * 0.22, w * 0.70, h * 0.78, w * 0.82, h * 0.28);
      c.drawPath(path, p);
      final dot = Paint()..color = ink;
      c.drawCircle(Offset(w * 0.18, h * 0.72), 1.7, dot);
      c.drawCircle(Offset(w * 0.82, h * 0.28), 1.7, dot);
  }
}

/// Flow tab Text-on-Path icon bar + auto-expanding Bend / Path Layer / Offset controls.
class TextPathControls extends StatelessWidget {
  const TextPathControls({super.key, required this.doc, required this.layer});

  final InspectorValues doc;
  final Map<String, Parameter> layer;

  @override
  Widget build(BuildContext context) {
    if (!layer.containsKey('text_path')) return const SizedBox.shrink();
    final pathKey = InspectorKey.value('text_path');
    final raw = (doc.strings[pathKey] ?? '').trim();
    final modeIdx = _pathModeIndex(raw);
    final bendParam = layer['text_path_bend'];
    final fitParam = layer['text_path_fit'];
    final slideParam = layer['copy_on_offset'];
    final onParam = layer['copy_on'];
    final isPreset = modeIdx == 1 || modeIdx == 2 || modeIdx == 3;
    final isLayer = modeIdx == 4;
    final fitIdx = (doc.get(InspectorKey.value('text_path_fit')) ?? 0)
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
              child: Container(
                key: const ValueKey('text:path'),
                height: Shape.z(22),
                padding: EdgeInsets.all(Shape.s(1.5)),
                decoration: BoxDecoration(
                  color: InspectorSkin.well,
                  borderRadius: Shape.round(4),
                ),
                child: Row(
                  children: [
                    for (var i = 0; i < 5; i++)
                      Expanded(
                        child: Tip(
                          const [
                            'No text path',
                            'Arc path',
                            'Wave path',
                            'Circle path',
                            'Follow a path layer',
                          ][i],
                          child: Pressable(
                            key: ValueKey('text:path:$i'),
                            onTap: () {
                              final next = _pathModes[i];
                              doc.str(pathKey, next);
                              if ((i == 1 || i == 2) &&
                                  (doc.get(
                                                InspectorKey.value(
                                                  'text_path_bend',
                                                ),
                                              ) ??
                                              0)
                                          .abs() <
                                      1e-3) {
                                doc.set(
                                  InspectorKey.value('text_path_bend'),
                                  35.0,
                                );
                              }
                            },
                            builder: (_, hot) {
                              final on = i == modeIdx;
                              return Container(
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: on
                                      ? (Grey.light ? Grey.g13 : Grey.g26)
                                      : (hot ? Grey.g20 : null),
                                  borderRadius: Shape.round(3),
                                  border: on
                                      ? Border.all(
                                          color: Grey.light
                                              ? WindowTokens.segmentEdge
                                              : Grey.g38,
                                          width: 0.5,
                                        )
                                      : null,
                                ),
                                child: glyph(
                                  Shape.z(14),
                                  (cv, sz) => drawTextPathMark(
                                    cv,
                                    sz,
                                    on ? Grey.g95 : (hot ? Grey.g91 : Grey.g63),
                                    i,
                                  ),
                                  (i, on, hot),
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
        if (isPreset && (bendParam != null || slideParam != null)) ...[
          SizedBox(height: Shape.s(4)),
          Row(
            children: [
              SizedBox(width: Shape.z(40)),
              if (bendParam != null)
                Expanded(
                  child: RowInfo(
                    keys:
                        doc.keys[InspectorKey.value('text_path_bend')] ??
                        KeyframeState.off,
                    child: InspectorNumberField(
                      bendParam,
                      id: InspectorKey.value('text_path_bend'),
                      caption: 'Bend',
                      compact: true,
                      showUnitWhenCompact: true,
                    ),
                  ),
                ),
              if (bendParam != null && slideParam != null)
                SizedBox(width: InspectorSkin.tileGap),
              if (slideParam != null)
                Expanded(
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
          ),
        ],
        if (isLayer) ...[
          SizedBox(height: Shape.s(4)),
          Row(
            children: [
              SizedBox(width: Shape.z(40)),
              if (onParam != null)
                Expanded(
                  flex: 3,
                  child: SizedBox(
                    height: InspectorSkin.cell,
                    child: Chooser(
                      id: InspectorKey.value('copy_on'),
                      options: onParam.options,
                    ),
                  ),
                ),
              if (onParam != null && slideParam != null)
                SizedBox(width: InspectorSkin.tileGap),
              if (slideParam != null)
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
          ),
          if (fitParam != null) ...[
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
                    items: const ['Flow', 'Fit'],
                    index: fitIdx,
                    subtle: true,
                    compact: true,
                    onChanged: (i) => doc.set(
                      InspectorKey.value('text_path_fit'),
                      i.toDouble(),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
        SizedBox(height: Shape.s(6)),
      ],
    );
  }
}

/// Type tab Pivot (`Bot | Mid | Top`) and Clip Mask (`None | Line | Letter`) controls.
class TextMotionControls extends StatelessWidget {
  const TextMotionControls({super.key, required this.doc, required this.layer});

  final InspectorValues doc;
  final Map<String, Parameter> layer;

  @override
  Widget build(BuildContext context) {
    final hasPivot = layer.containsKey('text_pivot');
    final hasClip = layer.containsKey('text_clip');
    final staggerParam = layer['stagger'];
    final hasStagger = staggerParam != null;
    if (!hasPivot && !hasClip && !hasStagger) return const SizedBox.shrink();
    final pivRaw = doc.get(InspectorKey.value('text_pivot')) ?? 0.0;
    final pivIdx = pivRaw < -25 ? 0 : (pivRaw > 25 ? 2 : 1);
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
    final stepStaggerParam = staggerParam == null
        ? null
        : (staggerModeIdx == 1
              ? Parameter(
                  id: staggerParam.id,
                  label: staggerParam.label,
                  look: staggerParam.look,
                  unit: staggerParam.unit,
                  dec: 3,
                  min: 0,
                  max: 0.5,
                  def: 0,
                  open: true,
                )
              : staggerParam);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (hasPivot) ...[
          SizedBox(height: Shape.s(6)),
          Row(
            children: [
              SizedBox(
                width: Shape.z(40),
                child: Text('Pivot', style: TextStyles.micro(Grey.g63)),
              ),
              Expanded(
                child: Segmented(
                  key: const ValueKey('text:pivot'),
                  items: const ['Bot', 'Mid', 'Top'],
                  index: pivIdx,
                  subtle: true,
                  compact: true,
                  onChanged: (i) => doc.set(
                    InspectorKey.value('text_pivot'),
                    const [-100.0, 0.0, 100.0][i],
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
        if (stepStaggerParam != null) ...[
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
                    stepStaggerParam,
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
          if (staggerVal > 1e-6 && layer.containsKey('stagger_from')) ...[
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
  if (layer.containsKey('text_path')) {
    final p = (doc.strings[InspectorKey.value('text_path')] ?? '').trim();
    if (p == 'arc') out.add('Arc');
    if (p == 'wave') out.add('Wave');
    if (p == 'circle') out.add('Circle');
    if (p == 'layer' || p.startsWith('M')) out.add('Path');
  }
  if (layer.containsKey('text_clip')) {
    final c = (doc.get(InspectorKey.value('text_clip')) ?? 0).round();
    if (c == 1) out.add('Line Mask');
    if (c == 2) out.add('Mask');
  }
  if (layer.containsKey('text_pivot')) {
    final piv = doc.get(InspectorKey.value('text_pivot')) ?? 0.0;
    if (piv < -25) out.add('Bot');
    if (piv > 25) out.add('Top');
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
