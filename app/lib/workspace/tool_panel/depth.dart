// The Tool Panel's Depth tool: a top view of the camera and the layers.
// Each layer is a slab at its Z position, drawn in the color of its kind.
// The lens cone widens as the focal length shortens.
// The user drags the focus line, together with its depth-of-field band, or clicks a slab to focus on that layer.
import 'package:motolii/workspace/tool_panel/depth_lens.dart';
import 'package:motolii/workspace/tool_panel/depth_diagram.dart';
import 'package:motolii/skin/window_tokens.dart';

import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/painting/app_glyphs.dart';
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/widgets/primitives/tool_strip.dart';
import 'package:motolii/widgets/primitives/controls.dart' show Chip, ChipLook;
import 'package:motolii/workspace/stage/camera_gestures.dart'
    show ensureCameraLayer;
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';

/// The Depth tool: a top view of the camera lens with the layers as slabs.
class DepthTool extends StatefulWidget {
  const DepthTool({super.key});
  @override
  State<DepthTool> createState() => _DepthToolState();
}

class _DepthToolState extends State<DepthTool> {
  @override
  Widget build(BuildContext context) {
    // Rebuild on playhead frames and snapshot changes so the radar tracks live camera motion.
    WorkspaceScope.frameOf(context);
    WorkspaceScope.pictureOf(context);
    final ws = WorkspaceScope.of(context, {
          WorkspaceAspect.document,
          WorkspaceAspect.picked,
        }),
        lens = depthLenses[ws] ??= DepthLens(),
        joined = depthLensOf(ws, lens);
    // Sets one camera value and sends it to the engine as a drag, the same way a drag on the stage does.
    void edit(void Function() f, String name, double value) {
      setState(f);
      if (joined != null) {
        ws.live.hold(joined.camera);
        ws.live.update(name, value);
      }
    }

    final cam = activeDepthCamera(ws);
    if (joined == null) {
      return Center(
        child: Padding(
          padding: EdgeInsets.all(Shape.s(20)),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Glyph(AppGlyphs.camera, size: Shape.z(20), color: Grey.g44),
              SizedBox(height: Shape.s(8)),
              Text(
                'No camera in this composition',
                style: TextStyles.label(Grey.g63),
              ),
              SizedBox(height: Shape.s(12)),
              Chip(
                label: '+ Add Camera',
                look: ChipLook.action,
                onTap: () => ensureCameraLayer(ws, keepTool: true),
              ),
            ],
          ),
        ),
      );
    }
    final d = lens.dof,
        slabs = depthSlabsOf(ws, lens),
        sharp =
            slabs
                .where(
                  (s) =>
                      s.depthPx > 0 &&
                      s.depthPx >= d.near &&
                      s.depthPx <= d.far,
                )
                .toList()
              ..sort(
                (a, b) => (a.depthPx - lens.focus).abs().compareTo(
                  (b.depthPx - lens.focus).abs(),
                ),
              );
    if (lens.autoFocus ||
        (lens.target != null && !ws.layers.any((l) => l.id == lens.target))) {
      lens.target = sharp.firstOrNull?.id;
    }
    final target = ws.layers.where((l) => l.id == lens.target).firstOrNull;
    final locked = ws.layers.where((l) => l.id == lens.lockTarget).firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ToolStrip(
          left: [
            Chip(
              label: cam?.name ?? 'Camera',
              look: ChipLook.flat(WindowTokens.toneCamera),
            ),
            SizedBox(width: Shape.s(8)),
            Text(
              lens.ortho ? 'Ortho' : '${lens.focal.round()} mm',
              style: TextStyles.value(Grey.g91),
            ),
            SizedBox(width: Shape.s(8)),
            Text(
              lens.dofEnabled
                  ? 'f/${lens.fstop.toStringAsFixed(1)}'
                  : 'DOF Off',
              style: TextStyles.value(Grey.g91),
            ),
            SizedBox(width: Shape.s(8)),
            Text(
              '${(lens.fov * 180 / math.pi).toStringAsFixed(1)}° view',
              style: TextStyles.label(Grey.g56),
            ),
          ],
          right: [
            if (locked != null) ...[
              Chip(
                label: 'Lock ${locked.name}',
                dot: WindowTokens.toneCamera,
                look: ChipLook.status,
              ),
              SizedBox(width: Shape.s(6)),
            ],
            Chip(
              label: lens.autoFocus
                  ? (target == null ? 'Auto focus' : 'Auto · ${target.name}')
                  : (target == null ? 'Manual ×' : 'On ${target.name} ×'),
              dot: target == null ? Grey.g56 : layerKindColor(target.kind),
              look: lens.autoFocus ? ChipLook.status : ChipLook.tool,
              onTap: !lens.autoFocus
                  ? () {
                      // Reset manual focus back to 0 (auto-focus on the Boxcam frame).
                      edit(
                        () {
                          lens.autoFocus = true;
                          lens.focus = joined.eye;
                        },
                        'focus',
                        0,
                      );
                      ws.live.letGo();
                    }
                  : null,
            ),
          ],
        ),
        const SizedBox(height: WindowTokens.gutter),
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: ColoredBox(
                  color: WindowTokens.card,
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: DepthDiagram(
                          lens: lens,
                          slabs: slabs,
                          onFocus: (z, id) => edit(
                            () {
                              lens.autoFocus = false;
                              lens.focus = z.clamp(0.0, depthZMax * 3);
                              lens.target = id;
                            },
                            'focus',
                            z.clamp(0.0, depthZMax * 3) / joined.point,
                          ),
                          // A narrower view is a longer lens; write Boxcam `perspective`.
                          onFocal: (f) {
                            final clamped = f.clamp(1.0, 400.0);
                            edit(
                              () => lens.focal = clamped,
                              'perspective',
                              focalToPerspective(clamped),
                            );
                          },
                          onDone: () => ws.live.letGo(),
                          onCancel: () {
                            ws.live.cancel();
                            setState(() {});
                          },
                        ),
                      ),
                      if (slabs.isEmpty)
                        Positioned(
                          left: Shape.s(8),
                          right: Shape.s(8),
                          bottom: Shape.s(6),
                          child: IgnorePointer(
                            child: Text(
                              'No 3D layers in scene — switch a layer to 3D in Inspector',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: TextStyles.micro(Grey.g56),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: WindowTokens.gutter),
              SizedBox(
                width: Shape.z(108),
                child: _LensNumbers(lens: lens),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Compact optical readout beside the radar: depth of field, near/far limits, focus mode, and Boxcam distance.
class _LensNumbers extends StatelessWidget {
  const _LensNumbers({required this.lens});
  final DepthLens lens;
  @override
  Widget build(BuildContext context) {
    final d = lens.dof;
    String far(double v) => v.isInfinite ? '∞' : v.round().toString();
    Widget pair(String a, String b) => Row(
      children: [
        Expanded(child: Text(a, style: TextStyles.label(Grey.g56))),
        Text(
          b,
          style: TextStyles.value(Grey.g91)
              .copyWith(fontSize: TextStyles.px(10.5)),
        ),
      ],
    );
    return ColoredBox(
      color: WindowTokens.card,
      child: SingleChildScrollView(
        padding: EdgeInsets.all(WindowTokens.inset),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ToolReadout(
              value: far(d.far - d.near),
              unit: 'px',
              sub: 'depth of field',
            ),
            SizedBox(height: Shape.s(8)),
            pair('Near', far(d.near)),
            SizedBox(height: Shape.s(4)),
            pair('Far', far(d.far)),
            SizedBox(height: Shape.s(8)),
            pair('Focus', lens.autoFocus ? 'Auto' : '${lens.focus.round()}'),
            SizedBox(height: Shape.s(4)),
            pair('Dist', '${lens.distance.toStringAsFixed(2)}×'),
          ],
        ),
      ),
    );
  }
}
