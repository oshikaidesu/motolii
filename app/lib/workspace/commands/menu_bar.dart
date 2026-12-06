// The workspace's commands by name, which a key, a menu item or the command line runs. The menu bar built from them is menu_items.dart.

import 'package:flutter/widgets.dart';

import 'package:motolii/workspace/commands/command_arrange.dart';
import 'package:motolii/workspace/commands/command_edit.dart';
import 'package:motolii/workspace/commands/command_layers.dart';
import 'package:motolii/workspace/commands/command_actions.dart';
import 'package:motolii/workspace/stage/stage.dart';
import 'package:motolii/workspace/state/extensions/pack_service.dart'
    show importPackFromDialog;
import 'package:motolii/workspace/state/document/project_session.dart'
    show setProjectPoster;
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
        open(fresh());
        ws.requests.sizeBoxRequested.value = true; // Ask for its shape and resolution first, as Alight Motion's new-project box does.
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
      'play.toggle': () => ws.playing = !ws.playing,
      ...abletonCommands(ws), // Ableton Live's keys: see command_actions.dart.
      ...stageToolCommands(ws), // The canvas tools: see stage.dart.
      'frame.first': () => step(-ws.frame),
      'frame.last': () => step(ws.composition.duration - ws.frame),
    };
  }
}
