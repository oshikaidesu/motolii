// What the Transform card holds inside its frame: Space, the preview and After Effects' Transform rows under one
// X / Y / Z heading. Restored from 52289b693~1 (inspector_direct_transform.dart, inspector_transform_rows.dart),
// each number now the panel's standard field.
import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/chooser.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/controls/signal_popover.dart';
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/signal_pipes.dart' show parseSignalLines;
import 'package:motolii/inspector/transform/row_marks.dart';
import 'package:motolii/inspector/transform/transform_canvas.dart';
import 'package:motolii/inspector/transform/transform_layout.dart';
import 'package:motolii/inspector/transform/transform_rows.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/controls.dart' show Pressable, Segmented;
import 'package:motolii/widgets/forms/forms.dart' show Forms, SwitchSpec;
import 'package:motolii/widgets/media.dart' show glyph;

/// The Transform card's inside. Values of the card it does not draw are left to the card's own blocks below it.
class TransformBody extends StatelessWidget {
  const TransformBody(this.card, {super.key});
  final CardDeclaration card;

  /// The values drawn here. Position, Scale and Rotation have X, Y and Z in every space: the space says what the layer
  /// is placed against, not which of its values exist (place.cpp turns and sizes a layer the same way in all three).
  /// (space semantics: kinds.h — 2d stuck to the camera; 2.5d a sheet in the world, always facing the viewer; 3d filmed
  /// as it is.)
  static const drawn = {
    'space',
    'parent',
    'post_process',
    'x',
    'y',
    'z',
    'scale_x',
    'scale_y',
    'scale_z',
    'rotate_x',
    'rotate_y',
    'rotate',
    'opacity',
  };

  @override
  Widget build(BuildContext context) {
    final doc = InspectorScope.of(context).doc;
    final params = {for (final p in card.params) InspectorKey.value(p.id): p};
    final spaceId = InspectorKey.value('space');
    final xId = InspectorKey.value('x');
    final yId = InspectorKey.value('y');
    final zId = InspectorKey.value('z');
    final scaleXId = InspectorKey.value('scale_x');
    final scaleYId = InspectorKey.value('scale_y');
    final scaleZId = InspectorKey.value('scale_z');
    final rotateXId = InspectorKey.value('rotate_x');
    final rotateYId = InspectorKey.value('rotate_y');
    final rotateId = InspectorKey.value('rotate');
    final opacityId = InspectorKey.value('opacity');
    final parentId = InspectorKey.value('parent');
    final postProcessId = InspectorKey.value('post_process');
    final signalsId = InspectorKey.value('signals');
    final space = params[spaceId];
    final linked = doc.flags['transform.link'] ?? true;
    Widget field(String id, {ValueChanged<double>? onSet}) =>
        axisField(params, doc, id, onSet: onSet);
    return ListenableBuilder(
      // The marks follow the values while a field or the preview is dragged.
      listenable: Listenable.merge([
        for (final id in TransformLayout.watched) doc.watch(id),
        doc.watch(opacityId),
        doc.watch(parentId),
        doc.watch(postProcessId),
        doc.watch(spaceId),
        doc.watch(signalsId),
      ]),
      builder: (context, _) {
        final rawSignals = doc.strings[signalsId] ?? '';
        final activeSignalProps = {
          for (final l in parseSignalLines(rawSignals))
            if (l.pipe != null && !l.pipe!.muted) l.pipe!.prop,
        };
        final pos = [
          for (final id in [xId, yId, zId])
            if (params.containsKey(id)) id,
        ];
        final scale = [
          for (final id in [scaleXId, scaleYId, scaleZId])
            if (params.containsKey(id)) id,
        ];
        final rotate = [
          for (final id in [rotateXId, rotateYId, rotateId])
            if (params.containsKey(id)) id,
        ];
        final posTarget = pos.isEmpty
            ? null
            : SignalPopoverTarget(
                label: 'Position',
                props: const ['x', 'y'],
                axes: [
                  if (params.containsKey(xId))
                    const SignalAxisOption(prop: 'x', label: 'X'),
                  if (params.containsKey(yId))
                    const SignalAxisOption(prop: 'y', label: 'Y'),
                  if (params.containsKey(zId))
                    const SignalAxisOption(
                      prop: 'z',
                      label: 'Z',
                      defaultOn: false,
                    ),
                ],
                groupKey: 'position',
                unit: params[xId]?.unit ?? 'px',
                independentSeeds: true,
              );
        final scaleTarget = scale.isEmpty
            ? null
            : SignalPopoverTarget(
                label: linked ? 'Scale · Linked' : 'Scale',
                props: const ['scale_x', 'scale_y'],
                axes: [
                  if (params.containsKey(scaleXId))
                    const SignalAxisOption(prop: 'scale_x', label: 'X'),
                  if (params.containsKey(scaleYId))
                    const SignalAxisOption(prop: 'scale_y', label: 'Y'),
                  if (params.containsKey(scaleZId))
                    const SignalAxisOption(
                      prop: 'scale_z',
                      label: 'Z',
                      defaultOn: false,
                    ),
                ],
                groupKey: 'scale',
                unit: params[scaleXId]?.unit ?? '%',
                independentSeeds: !linked,
              );
        final rotateTarget = rotate.isEmpty
            ? null
            : SignalPopoverTarget(
                label: 'Rotation',
                props: const ['rotate'],
                axes: [
                  if (params.containsKey(rotateXId))
                    const SignalAxisOption(
                      prop: 'rotate_x',
                      label: 'X',
                      defaultOn: false,
                    ),
                  if (params.containsKey(rotateYId))
                    const SignalAxisOption(
                      prop: 'rotate_y',
                      label: 'Y',
                      defaultOn: false,
                    ),
                  if (params.containsKey(rotateId))
                    const SignalAxisOption(prop: 'rotate', label: 'Z'),
                ],
                groupKey: 'rotation',
                unit: (params[rotateId] ?? params[rotate.first])!.unit,
                independentSeeds: true,
              );
        final opacityTarget = params[opacityId] == null
            ? null
            : SignalPopoverTarget(
                label: 'Opacity',
                props: const ['opacity'],
                groupKey: 'opacity',
                unit: params[opacityId]!.unit,
                min: params[opacityId]!.min,
                max: params[opacityId]!.max,
              );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (space != null)
              TransformRow(
                label: 'Space',
                cells: [
                  Segmented(
                    key: ValueKey('choice:$spaceId'),
                    items: space.options,
                    index: (doc.get(spaceId) ?? 0).round().clamp(
                      0,
                      space.options.length - 1,
                    ),
                    onChanged: (i) => doc.set(spaceId, i.toDouble()),
                    glyphs: [for (final o in space.options) _spaceGlyph(o)],
                  ),
                ],
              ),
            // The preview box drives move, scale, rotate and anchor, so it is
            // shown only for a layer that can scale.  A camera or light keeps
            // just its position and rotation rows below.
            if (scale.isNotEmpty) ...[
              TransformCanvas(params: params, linked: linked),
              SizedBox(height: InspectorSkin.titleGap),
            ],
            if (pos.isNotEmpty || scale.isNotEmpty || rotate.isNotEmpty)
              const AxisHeader(),
            if (posTarget != null) ...[
              TransformRow(
                mark: (c, s) => drawMove(c, s, _lit(TransformZone.move)),
                hot: TransformZone.move,
                label: 'Position',
                unit: params[xId]?.unit ?? '',
                signalKey: const ValueKey('transform-signal-position'),
                signalActive:
                    activeSignalProps.contains('x') ||
                    activeSignalProps.contains('y') ||
                    activeSignalProps.contains('z'),
                signalTip: 'Noise / Scatter / Wiggle for Position (X / Y / Z)',
                onSignal: (at) => SignalPopover.show(
                  context: context,
                  globalAnchor: at,
                  target: posTarget,
                ),
                cells: [for (final id in pos) field(id)],
              ),
              InlineNoiseModulator(target: posTarget),
            ],
            if (scaleTarget != null) ...[
              TransformRow(
                mark: (c, s) => drawScale(
                  c,
                  s,
                  _lit(TransformZone.scale),
                  doc.get(scaleXId) ?? 100,
                  doc.get(scaleYId) ?? 100,
                ),
                hot: TransformZone.scale,
                label: 'Scale',
                unit: params[scaleXId]?.unit ?? '',
                signalKey: const ValueKey('transform-signal-scale'),
                signalActive:
                    activeSignalProps.contains('scale_x') ||
                    activeSignalProps.contains('scale_y') ||
                    activeSignalProps.contains('scale_z'),
                signalTip: 'Noise / Scatter / Wiggle for Scale (X / Y / Z)',
                onSignal: (at) => SignalPopover.show(
                  context: context,
                  globalAnchor: at,
                  target: scaleTarget,
                ),
                trail: _Link(
                  on: linked,
                  onTap: () => doc.flag('transform.link', !linked),
                ),
                cells: [
                  for (final id in scale)
                    field(
                      id,
                      // Z scale (depth/thickness) stays independent even when X/Y are linked.
                      onSet: linked && id != scaleZId
                          ? (v) => _scaleLinked(
                              doc,
                              [
                                for (final a in scale)
                                  if (a != scaleZId) a,
                              ],
                              id,
                              v,
                              params,
                            )
                          : null,
                    ),
                ],
              ),
              InlineNoiseModulator(target: scaleTarget),
            ],
            if (rotateTarget != null) ...[
              TransformRow(
                mark: (c, s) => drawRotation(
                  c,
                  s,
                  _lit(TransformZone.rotate),
                  doc.get(rotateId) ?? 0,
                ),
                hot: TransformZone.rotate,
                label: 'Rotation',
                unit: (params[rotateId] ?? params[rotate.first])!.unit,
                signalKey: const ValueKey('transform-signal-rotation'),
                signalActive:
                    activeSignalProps.contains('rotate') ||
                    activeSignalProps.contains('rotate_x') ||
                    activeSignalProps.contains('rotate_y'),
                signalTip: 'Noise / Scatter / Wiggle for Rotation (X / Y / Z)',
                onSignal: (at) => SignalPopover.show(
                  context: context,
                  globalAnchor: at,
                  target: rotateTarget,
                ),
                cells: [for (final id in rotate) field(id)],
              ),
              InlineNoiseModulator(target: rotateTarget),
            ],
            if (opacityTarget != null) ...[
              TransformRow(
                mark: (c, s) =>
                    drawOpacity(c, s, Grey.g76, doc.get(opacityId) ?? 100),
                label: 'Opacity',
                signalKey: const ValueKey('transform-signal-opacity'),
                signalActive: activeSignalProps.contains('opacity'),
                signalTip: 'Noise / Scatter / Wiggle for Opacity',
                onSignal: (at) => SignalPopover.show(
                  context: context,
                  globalAnchor: at,
                  target: opacityTarget,
                ),
                unit: opacityTarget.unit,
                cells: [field(opacityId)],
              ),
              InlineNoiseModulator(target: opacityTarget),
            ],
            if (params[parentId] case final p?)
              TransformRow(
                mark: (c, s) => drawChain(
                  c,
                  s,
                  (doc.get(parentId) ?? 0) > 0 ? Grey.g76 : Grey.g44,
                ),
                label: 'Parent',
                cells: [
                  SizedBox(
                    height: InspectorSkin.cell,
                    child: Chooser(id: parentId, options: p.options),
                  ),
                ],
              ),
            if (params.containsKey(postProcessId))
              TransformRow(
                mark: (c, s) => drawPostProcess(
                  c,
                  s,
                  (doc.get(postProcessId) ?? 0) > 0.5 ? Grey.g76 : Grey.g44,
                ),
                label: 'Post Process',
                cells: [
                  SizedBox(
                    height: InspectorSkin.cell,
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: Forms.worn.onOff(
                        context,
                        SwitchSpec(
                          on: (doc.get(postProcessId) ?? 0) > 0.5,
                          onChanged: (on) => doc.set(postProcessId, on ? 1 : 0),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
          ],
        );
      },
    );
  }

  Color _lit(TransformZone z) =>
      transformHot.value == z.id ? z.color : Grey.g76;
}

/// After Effects' Scale with Constrain Proportions: a typed or dragged value sets its axis and moves the others by the
/// same factor; from zero, every axis takes the value.
void _scaleLinked(
  InspectorValues doc,
  List<String> axes,
  String id,
  double v,
  Map<String, Parameter> params,
) {
  final old = doc.get(id) ?? 100;
  doc.setMany({
    for (final a in axes)
      a: a == id
          ? v
          : params[a]!.typed(old == 0 ? v : (doc.get(a) ?? 100) * v / old),
  });
}

void Function(Canvas, Paint) _spaceGlyph(String word) => (c, st) {
  Path poly(List<Offset> p) => Path()..addPolygon(p, true);
  switch (word.toLowerCase()) {
    case '2d':
      c.drawRect(const Rect.fromLTWH(2, 1.5, 12, 11), st);
    case '2.5d':
      c.drawPath(
        poly(const [
          Offset(5, 2),
          Offset(15, 2),
          Offset(11, 12),
          Offset(1, 12),
        ]),
        st,
      );
    default:
      c.drawPath(
        poly(const [
          Offset(1, 4.5),
          Offset(10, 4.5),
          Offset(10, 13),
          Offset(1, 13),
        ]),
        st,
      );
      c.drawPath(
        poly(const [
          Offset(1, 4.5),
          Offset(5, 1),
          Offset(14, 1),
          Offset(10, 4.5),
        ]),
        st,
      );
      c.drawPath(
        poly(const [
          Offset(10, 4.5),
          Offset(14, 1),
          Offset(14, 9.5),
          Offset(10, 13),
        ]),
        st,
      );
  }
};

/// Scale's link: a closed chain while the sides scale together, a broken one while each is free.
class _Link extends StatelessWidget {
  const _Link({required this.on, required this.onTap});
  final bool on;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    toggled: on,
    label: 'Link',
    child: Pressable(
      key: const ValueKey('transform:link'),
      onTap: onTap,
      builder: (_, h) => glyph(
        Shape.z(18),
        (c, s) => drawChain(
          c,
          s,
          on ? (h ? Grey.g100 : Grey.g91) : (h ? Grey.g76 : Grey.g44),
          open: !on,
          scale: .6,
          width: 1.2,
        ),
        (on, h),
      ),
    ),
  );
}
