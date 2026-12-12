// The Camera View tab: the image the camera takes, shown beside the stage whichever view camera the stage uses.
// 2 Views with Active Camera. It is view-only; all editing happens on the stage.
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/overlays/action_hints.dart'
    show ActionHint, ActionHintWidgetExt;
import 'package:motolii/widgets/primitives/panel_header.dart' show PanelHeader;
import 'package:motolii/workspace/state/stage/stage_service.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';

/// The Camera View tab: shows what the camera layer sees.
class CameraView extends StatefulWidget {
  const CameraView({super.key});
  @override
  State<CameraView> createState() => _CameraViewState();
}

class _CameraViewState extends State<CameraView> {
  final _told = CameraViewLink();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback(_look);
  }

  /// Tells the engine whether this image is wanted, after every frame the app draws.
  /// It is wanted only while the tab is in front. The tab view keeps a hidden tab built but Offstage, so a tab
  /// nobody looks at costs no second image.
  void _look(Duration _) {
    if (!mounted) return;
    final seen =
        context.findAncestorWidgetOfExactType<Offstage>()?.offstage != true;
    _told.tell(WorkspaceScope.read(context), seen);
    WidgetsBinding.instance.addPostFrameCallback(_look);
  }

  @override
  void dispose() {
    _told.forget();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ws = WorkspaceScope.of(context, {
      WorkspaceAspect.structure,
      WorkspaceAspect.stage,
      WorkspaceAspect.layers,
    });
    WorkspaceScope.frameOf(context);
    final id = ws.stageTexture;
    final activeCamId = stageCameraLayer(ws, null);
    final activeCam = activeCamId == null
        ? null
        : ws.layers.where((l) => l.id == activeCamId).firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PanelHeader(
          activeCam != null ? activeCam.name : 'Default Camera',
          trailing: [Text('View only', style: TextStyles.micro(Grey.g56))],
        ),
        Expanded(
          child: ColoredBox(
            color: Grey.g10,
            child: id == null
                ? Center(
                    child: Text(
                      'No preview frame yet',
                      style: TextStyles.micro(Grey.g56),
                    ),
                  )
                : Center(
                    child: AspectRatio(
                      aspectRatio: ws.composition.size.aspectRatio,
                      child: Texture(
                        textureId: id,
                        filterQuality: FilterQuality.medium,
                      ),
                    ),
                  ),
          ),
        ),
      ],
    ).withHints(const [ActionHint.space('play')]);
  }
}
