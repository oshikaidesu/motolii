// The workspace's commands by name, which a key, a menu item or the command line runs. The menu bar built from them is menu_items.dart.

import 'package:flutter/widgets.dart';

import 'package:motolii/workspace/commands/command_arrange.dart';
import 'package:motolii/workspace/commands/command_edit.dart';
import 'package:motolii/workspace/commands/command_layers.dart';
import 'package:motolii/workspace/commands/command_actions.dart';
import 'package:motolii/workspace/stage/stage.dart';
import 'package:motolii/workspace/state/extensions/pack_service.dart'
    show importPackFromDialog;
import 'package:motolii/storage/project/window_settings.dart' show WindowFile;
import 'package:motolii/workspace/state/document/document_writes.dart'
    show setDocumentNumber;
import 'package:motolii/workspace/state/document/engine_access.dart'
    show projectOpen;
import 'package:motolii/workspace/state/document/project_session.dart'
    show setProjectPoster;
import 'package:motolii/workspace/state/timeline/timeline_service.dart'
    show setWorkArea;
import 'package:motolii/workspace/workspace.dart';

extension WorkspaceMenus on WorkspaceState {
  Map<String, VoidCallback> commands() {
    final ws = this.ws;
    void step(int by) {
      ws.playing = false;
      ws.frame = ws.frame + by;
    }

    return {
      'file.new': () {
        if (ws.noticeProgress != null) return;
        ws.playing = false;
        keepPoster();
        closeHome();
        final defW = int.tryParse(WindowFile.get('DefaultWidth') ?? '');
        final defH = int.tryParse(WindowFile.get('DefaultHeight') ?? '');
        final defFps = int.tryParse(WindowFile.get('DefaultFrameRate') ?? '');
        final defDur = int.tryParse(WindowFile.get('DefaultDuration') ?? '');
        open(fresh()).then((_) {
          if (!mounted || !projectOpen(ws)) return;
          void applySizeThenPrompt() {
            if (!mounted || !projectOpen(ws)) return;
            final needsResize =
                defW != null &&
                defH != null &&
                defW >= 16 &&
                defH >= 16 &&
                (defW != ws.composition.size.width.round() ||
                    defH != ws.composition.size.height.round());
            if (needsResize) {
              ws.onSize?.call(defW, defH);
            }
            ws.requests.sizeBoxRequested.value = true;
          }

          void applyDurationThenSize() {
            if (!mounted || !projectOpen(ws)) return;
            final fps = ws.composition.frameRate > 0
                ? ws.composition.frameRate
                : 30;
            if (defDur != null &&
                defDur > 0 &&
                defDur != ws.composition.duration) {
              ws.after(setWorkArea(ws, 0, defDur / fps), (_, _) {
                ws.reread();
                applySizeThenPrompt();
              });
            } else {
              applySizeThenPrompt();
            }
          }

          if (defFps != null &&
              defFps > 0 &&
              defFps != ws.composition.frameRate) {
            setDocumentNumber(ws, 'frame_rate', defFps.toDouble(), (_, _) {
              ws.reread();
              applyDurationThenSize();
            });
          } else {
            applyDurationThenSize();
          }
        });
      },
      'file.render': () => ws
          .requests
          .renderRequested
          .value++, // Opens the render settings window first.
      'file.exportFrame': exportFrame,
      'file.home': openHome,
      'file.settings': toggleSettings,
      'file.poster': () {
        // The frame the project picture is drawn at from now on.
        if (setProjectPoster(ws, ws.frame / ws.composition.frameRate)) {
          ws.notice = 'Project picture: ${ws.frame}';
        }
      },
      'file.package': package,
      'file.importPack': () => importPackFromDialog(ws),
      ...editCommands(),
      ...layerCommands(),
      ...arrangeCommands(),
      ...abletonCommands(ws), // Ableton Live's keys: see command_actions.dart.
      ...stageToolCommands(ws), // The canvas tools: see stage.dart.
      'frame.first': () => step(-ws.frame),
      'frame.last': () => step(ws.composition.duration - ws.frame),
    };
  }
}
