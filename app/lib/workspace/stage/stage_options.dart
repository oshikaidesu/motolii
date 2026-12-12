// The strip under the stage: the selected tool's options (fill, stroke, radius, font, brush kind), read from the
// selected layer or from the fill and stroke the next drawn layer gets, and the selected layer's position.
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/hex_color.dart' show colorOfHex;
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/primitives/controls.dart'
    show Badge, Chip, ChipLook;
import 'package:motolii/widgets/forms/forms.dart';
import 'package:motolii/widgets/primitives/tool_strip.dart';
import 'package:motolii/workspace/state/inspector/inspector_values_service.dart'
    show layerPlacement;
import 'package:motolii/workspace/stage/camera_gestures.dart'
    show
        cameraAlignToView,
        cameraCenterOffset,
        cameraFocusEditView,
        cameraReleaseTarget,
        cameraResetTilt,
        cameraTargetOf,
        ensureCameraLayer;
import 'package:motolii/workspace/stage/stage_tool.dart';
import 'package:motolii/workspace/stage/stroke_smooth.dart'
    show strokeSmoothLabels;
import 'package:motolii/workspace/stage/toggle.dart';
import 'package:motolii/workspace/state/stage/art_scene.dart';
import 'package:motolii/workspace/state/document/document_reads.dart'
    show documentPoint, documentNow;
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/layers/layer_reads.dart'
    show layerValue, layerWord;
import 'package:motolii/workspace/state/stage/stage_service.dart';
import 'package:motolii/workspace/state/window/panel_layout.dart'
    show StageViewKey;
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/document/engine_access.dart'
    show projectOpen;

/// A document colour (six hex digits) as a Flutter [Color], or null when there is none.
/// A gradient is read as its first stop, with the stop's position left out.
Color? _colorOf(String word) =>
    colorOfHex(word.split(' ').first.split('@').first)?.withAlpha(255);

/// What the selected layer is painted with and how it is set.
/// With nothing selected, it is the fill and stroke the next drawn layer gets.
({
  Color? fill,
  Color? stroke,
  String width,
  String round,
  String font,
  String size,
  int align,
})
paintOf(WorkspaceController ws) {
  final t = ws.selected;
  if (t == null) {
    return (
      fill: _colorOf(ws.ink),
      stroke: _colorOf(ws.edge),
      width: ws.edge.isEmpty ? 'None' : '6 px',
      round: '0%',
      font: '—',
      size: '—',
      align: 0,
    );
  }
  final at = documentNow(ws) ?? 0,
      w = layerValue(ws, t, 'stroke_width', at),
      r = layerValue(ws, t, 'round', at),
      text = layerWord(ws, t, 'kind') == 'text';
  return (
    fill: _colorOf(layerWord(ws, t, 'fill')),
    stroke: _colorOf(layerWord(ws, t, 'stroke')),
    width: layerWord(ws, t, 'stroke').isEmpty
        ? 'None'
        : '${(w ?? 0).round()} px',
    // A share of half the shorter side.
    round: '${((r ?? 0) * 200).round()}%',
    font: text
        ? layerWord(
            ws,
            t,
            'file',
          ).split('/').last.replaceFirst(RegExp(r'\.ttf$'), '')
        : '—',
    size: text
        ? '${((layerValue(ws, t, 'size', at) ?? 1) * (documentPoint(ws) ?? 1)).round()} px'
        : '—',
    align: ((layerValue(ws, t, 'align', at) ?? 0.5) * 2).round().clamp(0, 2),
  );
}

// ---- tool options strip ------------------------------------------------------------------------------------------------

/// The strip of the selected tool's options, with the selected layer's readout at its right.
class OptionsStrip extends StatelessWidget {
  const OptionsStrip({
    super.key,
    required this.tool,
    required this.opts,
    required this.onOpt,
    required this.layer,
    required this.ws,
  });
  final WorkspaceController ws;
  final int tool;
  final Map<String, int> opts;
  final void Function(String, int) onOpt;
  final Layer? layer;

  Widget _seg(
    BuildContext c,
    String key,
    List<String> items, {
    int initial = 0,
  }) => Forms.worn.segment(
    c,
    ChoiceSpec(
      labels: items,
      selected: opts[key] ?? initial,
      onSelect: (i) => onOpt(key, i),
    ),
  );
  Widget _flag(
    String key,
    String label, {
    required StageIcon icon,
    bool initial = false,
  }) {
    final on = (opts[key] ?? (initial ? 1 : 0)) == 1;
    return Toggle(
      label: label,
      on: on,
      icon: icon,
      onTap: () => onOpt(key, on ? 0 : 1),
    );
  }

  List<Widget> _cameraStrip(BuildContext c, WorkspaceController ws) {
    final cam = stageCameraLayer(ws, ws.freeEye ? ws.selected : null);
    final camLayers = [
      for (final l in ws.layers)
        if (l.kind == LayerKind.camera) l,
    ];
    final camName = cam == null
        ? null
        : camLayers.where((l) => l.id == cam).firstOrNull?.name;
    final editPresets = Forms.worn.segment(
      c,
      ChoiceSpec(
        labels: const ['Front', '3D', 'Top'],
        selected: _editViewPreset(ws.eye),
        onSelect: (i) => ws.setView(
          StageViewKey.eye,
          const [
            [0.0, 0.0, 1.0],
            [28.0, -18.0, 1.25],
            [0.0, -85.0, 1.35],
          ][i],
        ),
      ),
    );
    if (cam == null) {
      return [
        Chip(
          key: const ValueKey('ws-camera-add-chip'),
          label: '+ Camera',
          look: ChipLook.action,
          onTap: !projectOpen(ws)
              ? null
              : () => ensureCameraLayer(ws, keepTool: true),
        ),
        Forms.worn.segment(
          c,
          ChoiceSpec(
            labels: const ['Camera', 'Edit'],
            selected: ws.freeEye ? 1 : 0,
            onSelect: (i) => ws.setOverview(i == 1),
          ),
        ),
        if (ws.freeEye) editPresets,
      ];
    }
    final at = ws.frame / ws.composition.frameRate;
    final targetId = cameraTargetOf(ws, cam);
    final targetLayer = targetId == null
        ? null
        : ws.layers.where((l) => l.id == targetId).firstOrNull;
    final tilted =
        (layerValue(ws, cam, 'rotate_x', at) ?? 0).abs() > 0.05 ||
        (layerValue(ws, cam, 'rotate_y', at) ?? 0).abs() > 0.05;
    final hasOffset =
        targetId != null &&
        ((layerValue(ws, cam, 'x', at) ?? 0).abs() > 1e-4 ||
            (layerValue(ws, cam, 'y', at) ?? 0).abs() > 1e-4 ||
            (layerValue(ws, cam, 'z', at) ?? 0).abs() > 1e-4);
    return [
      if (camLayers.length > 1 && camName != null)
        Chip(
          label: camName,
          dot: WindowTokens.toneCamera,
          look: ChipLook.flat(WindowTokens.toneCamera),
          onTap: () => ws.select(cam),
        ),
      Forms.worn.segment(
        c,
        ChoiceSpec(
          labels: const ['Camera', 'Edit'],
          selected: ws.freeEye ? 1 : 0,
          onSelect: (i) => ws.setOverview(i == 1),
        ),
      ),
      if (!ws.freeEye) _seg(c, 'cam.drag', const ['Pan', 'Orbit']),
      if (ws.freeEye) ...[
        editPresets,
        Chip(
          key: const ValueKey('ws-camera-focus-chip'),
          label: 'Focus (F)',
          onTap: () => cameraFocusEditView(ws),
        ),
        Chip(
          key: const ValueKey('ws-camera-align-chip'),
          label: 'Match View',
          look: ChipLook.action,
          onTap: () => cameraAlignToView(ws, cam),
        ),
      ],
      if (tilted) Chip(label: 'Flat 0°', onTap: () => cameraResetTilt(ws, cam)),
      if (targetLayer != null) ...[
        Chip(
          label: '${targetLayer.name} ×',
          dot: WindowTokens.toneCamera,
          look: ChipLook.tool,
          onTap: () => cameraReleaseTarget(ws, cam),
        ),
        if (hasOffset)
          Chip(
            key: const ValueKey('ws-camera-center-offset'),
            label: 'Center',
            onTap: () => cameraCenterOffset(ws, cam),
          ),
      ],
    ];
  }

  static int _editViewPreset(List<double> eye) {
    if (eye.length < 2) return 0;
    if (eye[0].abs() < 1 && eye[1].abs() < 1) return 0;
    if (eye[0].abs() < 1 && (eye[1] + 85).abs() < 5) return 2;
    if ((eye[0] - 28).abs() < 5 && (eye[1] + 18).abs() < 5) return 1;
    return -1;
  }

  int get _tool => tool.clamp(0, stageTools.length - 1);

  bool get _cameraActive => _tool == toolCamera;

  List<Widget> _items(BuildContext c) =>
      _cameraActive ? _cameraStrip(c, ws) : _joined(c, ws, paintOf(ws));

  /// The tool's own settings (how it draws or moves) and the selected layer's values as the document has them.
  List<Widget> _joined(
    BuildContext c,
    WorkspaceController ws,
    ({
      Color? fill,
      Color? stroke,
      String width,
      String round,
      String font,
      String size,
      int align,
    })
    p,
  ) => switch (_tool) {
    toolSelect => [
      _seg(c, 'sel.level', const ['Layer', 'Group']),
      _flag('sel.snap', 'Snap', icon: StageIcon.snap, initial: false),
      _flag('sel.pivot', 'Pivots', icon: StageIcon.show),
    ],
    toolRect => [
      _StatusInfo('Fill', swatch: p.fill ?? WindowTokens.body),
      _StatusInfo('Stroke', value: p.width),
      _StatusInfo('Radius', value: p.round),
      _seg(c, 'rect.mode', const ['Shape', 'Mask']),
    ],
    toolEllipse => [
      _StatusInfo('Fill', swatch: p.fill ?? WindowTokens.body),
      _StatusInfo('Stroke', value: p.width),
      _seg(c, 'ell.from', const ['Corner', 'Centre']),
    ],
    toolPen => [
      _seg(c, 'pen.mode', const ['Path', 'Mask']),
      Text('Smooth', style: TextStyles.label(Grey.g56)),
      _seg(c, 'draw.smooth', strokeSmoothLabels, initial: 2),
    ],
    toolBrush => [
      _StatusInfo('Fill', swatch: p.fill ?? WindowTokens.body),
      _seg(c, 'brush.kind', const ['Brush', 'Pen', 'Fill', 'Eraser']),
      _seg(c, 'brush.size', const ['Thin', 'Medium', 'Thick'], initial: 1),
      Text('Smooth', style: TextStyles.label(Grey.g56)),
      _seg(c, 'draw.smooth', strokeSmoothLabels, initial: 2),
    ], // Alight Motion's drawing tools: pen (width follows pressure), brush (constant width), fill, and eraser.
    _ => [
      _StatusInfo('Font', value: p.font),
      _StatusInfo('Size', value: p.size),
      Forms.worn.segment(
        c,
        ChoiceSpec(
          labels: const ['L', 'C', 'R'],
          selected: p.align,
          onSelect: (i) {
            final t = ws.selected;
            if (t == null ||
                !projectOpen(ws) ||
                layerWord(ws, t, 'kind') != 'text') {
              return;
            }
            ws.live.put(t, {'align': i / 2});
          },
        ),
      ),
      // The colour sits in the same row text bar: align, font, size, colour.
      _StatusInfo('Fill', swatch: p.fill ?? WindowTokens.body),
    ],
  };

  @override
  Widget build(BuildContext context) {
    // Only tools displaying live document properties (shape/text/brush/camera) listen to document ticks.
    if (_tool != toolSelect || _cameraActive) {
      WorkspaceScope.of(context, const {WorkspaceAspect.document});
    }
    final items = _items(context);
    return LayoutBuilder(
      builder: (_, box) => ToolStrip(
        height: WindowTokens.header,
        color: WindowTokens.body,
        line: true,
        gap: WindowTokens.inset,
        left: [
          SizedBox(
            width: Shape.z(62),
            child: Text(
              _cameraActive ? 'Camera' : stageTools[_tool].$2,
              style: TextStyles.micro(Grey.g63).bold,
            ),
          ),
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) SizedBox(width: Shape.s(6)),
            items[i],
          ],
        ],
        right: [
          ConstrainedBox(
            // As wide as it needs, with the tool options before it getting the rest. If it is wider than the whole
            // strip it is scaled down and never cut off, as the trailing part in dock_widgets.dart is.
            constraints: BoxConstraints(
              maxWidth: (box.maxWidth - 2 * WindowTokens.inset).clamp(
                0,
                double.infinity,
              ),
            ),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerRight,
              child: _Readout(ws: ws, layer: layer),
            ), // Rebuilds only this leaf on playhead/drag ticks.
          ),
        ],
      ),
    );
  }
}

/// Plain read-only status label/swatch in the options strip (styled without an input well so it never looks editable).
class _StatusInfo extends StatelessWidget {
  const _StatusInfo(this.label, {this.value, this.swatch});
  final String label;
  final String? value;
  final Color? swatch;
  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.symmetric(horizontal: Shape.s(4)),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label, style: TextStyles.micro(Grey.g56)),
        SizedBox(width: Shape.s(5)),
        if (swatch case final s?)
          Container(
            width: Shape.z(14),
            height: Shape.z(11),
            decoration: BoxDecoration(
              color: s,
              borderRadius: Shape.round(2),
              border: Border.all(color: Grey.g56.withValues(alpha: 0.4)),
            ),
          )
        else
          Text(value ?? '', style: TextStyles.micro(Grey.g76)),
      ],
    ),
  );
}

/// The selected layer at this frame: its hue and name, then position, scale and rotation as the stage sees them.
class _Readout extends StatefulWidget {
  const _Readout({required this.ws, required this.layer});
  final WorkspaceController ws;
  final Layer? layer;

  @override
  State<_Readout> createState() => _ReadoutState();
}

class _ReadoutState extends State<_Readout> {
  late Listenable _tick = Listenable.merge([widget.ws.moment, widget.ws.seen]);

  @override
  void didUpdateWidget(_Readout oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.ws, widget.ws)) {
      _tick = Listenable.merge([widget.ws.moment, widget.ws.seen]);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ws = WorkspaceScope.of(context, {
      WorkspaceAspect.document,
      WorkspaceAspect.picked,
    });
    return ListenableBuilder(
      listenable: _tick,
      builder: (context, _) {
        final l = widget.layer;
        if (l == null || ws.many.length > 1) {
          return Text(
            ws.many.isEmpty ? 'Nothing selected' : '${ws.many.length} picked',
            style: TextStyles.label(Grey.g56),
          ); // Several layers selected together: say so, as the bar above the stage does.
        }
        final scene = ArtScene.of(ws, camera: !ws.freeEye);
        final box = ArtGeometry.boxOf(scene, l.id);
        Widget pair(String k, String v) => Padding(
          padding: EdgeInsets.only(left: Shape.s(10)),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(k, style: TextStyles.micro(Grey.g56)),
              SizedBox(width: Shape.s(4)),
              Text(v, style: TextStyles.value(Grey.g91)),
            ],
          ),
        );
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Badge(l.tone, size: Shape.z(8), radius: Shape.r(2)),
            SizedBox(width: Shape.s(6)),
            Text(
              l.name,
              style: TextStyles.name(Grey.g95)
                  .copyWith(fontWeight: FontWeight.w600),
            ),
            // Distinguish time-range absence, hidden state, audio, 2D-in-freeEye,
            // and live non-boxed layers (groups, lights, environments, cameras).
            if (l.kind == LayerKind.audio ||
                l.hidden ||
                !(scene.layer(l.id)?.live(scene.frame) ?? false) ||
                (box == null && ws.freeEye && l.kind.hasTransformBox))
              Padding(
                padding: EdgeInsets.only(left: Shape.s(10)),
                child: Text(
                  l.kind == LayerKind.audio
                      ? 'No picture'
                      : l.hidden
                      ? 'Hidden'
                      : !(scene.layer(l.id)?.live(scene.frame) ?? false)
                      ? 'Not on this frame'
                      : '2D (Camera only)',
                  style: TextStyles.label(Grey.g56),
                ), // A 2D layer shows only through the camera, as in After Effects' working views.
              )
            else if (l.kind != LayerKind.camera) ...[
              // The same numbers as the inspector shows, which come from the document.
              if (layerPlacement(ws, l.id) case final at
                  when at.isNotEmpty) ...[
                pair('P', '${at['x']?.round()}, ${at['y']?.round()}'),
                pair(
                  'S',
                  at['scale_x'] == null ||
                          at['scale_x']?.round() == at['scale_y']?.round()
                      ? '${at['scale_y']?.round()}%'
                      : '${at['scale_x']?.round()}×${at['scale_y']?.round()}%',
                ),
                pair('R', '${at['rotate']?.round()}°'),
              ],
            ],
          ],
        );
      },
    );
  }
}
