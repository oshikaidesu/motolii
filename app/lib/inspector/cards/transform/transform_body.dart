// What the Transform card holds inside its frame: Space, the preview and After Effects' Transform rows under one
// X / Y / Z heading. Restored from 52289b693~1 (inspector_direct_transform.dart, inspector_transform_rows.dart),
// each number now the panel's standard field.
import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/controls/chooser.dart';
import 'package:motolii/inspector/controls/inspector_disclosure.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart' show LayerKind;
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/cards/transform/row_marks.dart';
import 'package:motolii/inspector/cards/transform/transform_canvas.dart';
import 'package:motolii/inspector/cards/transform/transform_layout.dart';
import 'package:motolii/inspector/cards/transform/transform_rows.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/painting/paint_helpers.dart';
import 'package:motolii/widgets/primitives/controls.dart'
    show Pressable, Segmented;
import 'package:motolii/widgets/forms/forms.dart' show Forms, SwitchSpec;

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
    final targetId = InspectorKey.value('target');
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
        doc.watch(targetId),
      ]),
      builder: (context, _) {
        final isCamera = doc.kind == LayerKind.camera;
        final isTracking = isCamera && (doc.get(targetId) ?? 0.0) != 0.0;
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
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (space != null)
              TransformRow(
                label: 'Space',
                cells: [
                  if (space.options.length == 3)
                    Builder(
                      builder: (_) {
                        final cur = doc.layer.mixed.contains(spaceId)
                            ? -1
                            : (doc.get(spaceId) ?? 0).round().clamp(0, 2);
                        return Row(
                          key: ValueKey('choice:$spaceId'),
                          children: [
                            Expanded(
                              flex: 1,
                              child: Segmented(
                                key: const ValueKey('space-2d-segment'),
                                items: [space.options[0]],
                                index: cur == 0 ? 0 : -1,
                                onChanged: (_) => doc.set(spaceId, 0.0),
                                glyphs: [_spaceGlyph(space.options[0])],
                              ),
                            ),
                            SizedBox(width: Shape.s(6)),
                            Expanded(
                              flex: 2,
                              child: Segmented(
                                key: const ValueKey('space-world-segment'),
                                items: space.options.sublist(1),
                                index: cur > 0 ? cur - 1 : -1,
                                onChanged: (i) =>
                                    doc.set(spaceId, (i + 1).toDouble()),
                                glyphs: [
                                  for (final o in space.options.sublist(1))
                                    _spaceGlyph(o),
                                ],
                              ),
                            ),
                          ],
                        );
                      },
                    )
                  else
                    Segmented(
                      key: ValueKey('choice:$spaceId'),
                      items: space.options,
                      index: doc.layer.mixed.contains(spaceId)
                          ? -1
                          : (doc.get(spaceId) ?? 0).round().clamp(
                              0,
                              space.options.length - 1,
                            ),
                      onChanged: (i) => doc.set(spaceId, i.toDouble()),
                      glyphs: [for (final o in space.options) _spaceGlyph(o)],
                    ),
                ],
              ),
            // Show the interactive preview for any layer with scale or rotation:
            // scalable layers toggle between Move/Scale and 3D Rotation; cameras
            // and lights without scale open directly on the 3D Rotation dial.
            if (scale.isNotEmpty || rotate.isNotEmpty) ...[
              TransformCanvas(
                params: params,
                linked: linked,
                canMove: scale.isNotEmpty,
                canRotate: rotate.isNotEmpty,
              ),
              SizedBox(height: InspectorSkin.titleGap),
            ],
            if (pos.isNotEmpty || scale.isNotEmpty || rotate.isNotEmpty)
              const AxisHeader(),
            if (pos.isNotEmpty)
              TransformRow(
                mark: (c, s) => drawMove(c, s, _lit(TransformZone.move)),
                hot: TransformZone.move,
                label: isTracking ? 'Offset' : 'Position',
                unit: params[xId]?.unit ?? '',
                cells: [for (final id in pos) field(id)],
              ),
            if (scale.isNotEmpty)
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
                trail: _Link(
                  on: linked,
                  onTap: () => doc.flag('transform.link', !linked),
                ),
                cells: [
                  for (final id in scale)
                    field(
                      id,
                      onSet: _scaleAxisOnSet(
                        doc,
                        linked,
                        scale,
                        id,
                        scaleZId,
                        params,
                      ),
                    ),
                ],
              ),
            if (rotate.isNotEmpty)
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
                cells: [for (final id in rotate) field(id)],
              ),
            if (params[opacityId] case final op?)
              TransformRow(
                mark: (c, s) =>
                    drawOpacity(c, s, Grey.g76, doc.get(opacityId) ?? 100),
                label: isCamera ? 'Blend' : 'Opacity',
                unit: op.unit,
                cells: [field(opacityId)],
              ),
            ..._buildSecondaryRows(
              context: context,
              doc: doc,
              params: params,
              parentId: parentId,
              postProcessId: postProcessId,
            ),
          ],
        );
      },
    );
  }

  List<Widget> _buildSecondaryRows({
    required BuildContext context,
    required InspectorValues doc,
    required Map<String, Parameter> params,
    required String parentId,
    required String postProcessId,
  }) {
    final parentParam = params[parentId];
    final postParam = params[postProcessId];
    if (parentParam == null && postParam == null) return const <Widget>[];

    final parentActive =
        parentParam != null &&
        ((doc.get(parentId) ?? 0) > 0 || doc.layer.mixed.contains(parentId));
    final postActive =
        postParam != null &&
        (((doc.get(postProcessId) ?? postParam.def) - postParam.def).abs() >
                0.5 ||
            doc.layer.mixed.contains(postProcessId));

    Widget parentRow() => TransformRow(
      mark: (c, s) =>
          drawChain(c, s, (doc.get(parentId) ?? 0) > 0 ? Grey.g76 : Grey.g44),
      label: 'Parent',
      cells: [
        SizedBox(
          height: InspectorSkin.cell,
          child: Chooser(id: parentId, options: parentParam!.options),
        ),
      ],
    );

    Widget postProcessRow() => TransformRow(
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
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (doc.layer.mixed.contains(postProcessId)) ...[
                  Text(
                    'Mixed',
                    style: TextStyles.micro(Grey.g56)
                        .copyWith(fontStyle: FontStyle.italic),
                  ),
                  SizedBox(width: Shape.s(6)),
                ],
                Forms.worn.onOff(
                  context,
                  SwitchSpec(
                    on:
                        !doc.layer.mixed.contains(postProcessId) &&
                        (doc.get(postProcessId) ?? 0) > 0.5,
                    onChanged: (on) => doc.set(postProcessId, on ? 1 : 0),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );

    // Active parenting or non-default Post Process stays immediately visible;
    // untouched default rows tuck into one quiet disclosure row.
    final foldedLabels = <String>[
      if (parentParam != null && !parentActive) 'Parent',
      if (postParam != null && !postActive) 'Post Process',
    ];
    final open = doc.flags['transform.options'] ?? false;
    return [
      if (parentActive) parentRow(),
      if (postActive) postProcessRow(),
      if (foldedLabels.isNotEmpty)
        InspectorFold(
          triggerKey: const ValueKey('transform-options-fold'),
          label: foldedLabels.join(' · '),
          open: open,
          onChanged: (v) => doc.flag('transform.options', v),
          panel: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (parentParam != null && !parentActive) parentRow(),
              if (postParam != null && !postActive) postProcessRow(),
            ],
          ),
        ),
    ];
  }

  Color _lit(TransformZone z) =>
      transformHot.value == z.id ? z.color : Grey.g76;
}

/// After Effects' Scale with Constrain Proportions: a typed or dragged value sets its axis and moves the others by the
/// same factor; during a drag, anchor on gesture start so crossing zero preserves aspect ratio.
void _scaleLinked(
  InspectorValues doc,
  List<String> axes,
  String id,
  double v,
  Map<String, Parameter> params,
) {
  final base = doc.gestureStart(id) ?? doc.get(id) ?? 100;
  doc.setMany({
    for (final a in axes)
      a: a == id
          ? v
          : params[a]!.typed(
              base.abs() < 1e-9
                  ? v
                  : (doc.gestureStart(a) ?? doc.get(a) ?? 100) * v / base,
            ),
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

/// Returns the proportional-scale callback for [id]: 3D solids (scale_z default > 0)
/// link all three axes while flat layers keep Z extrusion depth independent of X/Y.
ValueChanged<double>? _scaleAxisOnSet(
  InspectorValues doc,
  bool linked,
  List<String> scale,
  String id,
  String scaleZId,
  Map<String, Parameter> params,
) {
  if (!linked) return null;
  // Multi-selection may mix 3D solids and flat layers; keep Z unlinked so flat peers are not extruded.
  final linkZ = doc.layer.pickedCount <= 1 && (params[scaleZId]?.def ?? 0) > 0;
  if (!linkZ && id == scaleZId) return null;
  final axes = linkZ
      ? scale
      : [
          for (final a in scale)
            if (a != scaleZId) a,
        ];
  return (v) => _scaleLinked(doc, axes, id, v, params);
}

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
      tip: on ? 'Unlink Scale X/Y' : 'Link Scale X/Y',
      onTap: onTap,
      builder: (_, h) => SizedBox(
        width: Shape.z(20),
        height: Shape.z(20),
        child: Center(
          child: glyph(
            Shape.z(16),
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
      ),
    ),
  );
}
