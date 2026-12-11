// The menu bar, built from the workspace's commands (menu_bar.dart): the items, their shortcuts, and the skins offered.
import 'package:flutter/widgets.dart';
import 'package:motolii/skin/theme.dart';
import 'package:motolii/storage/io/open_in_host.dart';
import 'package:motolii/storage/project/window_paths.dart'
    show clipboardFileThere;
import 'package:motolii/widgets/gestures/ime_guard.dart'
    show isEditableTextFocused;
import 'package:motolii/widgets/overlays/modal_card.dart' show ModalCard;
import 'package:motolii/workspace/state/document/engine_access.dart'
    show projectOpen;
import 'package:motolii/workspace/state/extensions/update_check.dart';
import 'package:motolii/workspace/state/layer.dart' show LayerKind;
import 'package:motolii/workspace/state/layers/layer_reads.dart' show layerWord;
import 'package:motolii/workspace/timeline/row_flags.dart' show RowFlags;
import 'package:motolii/workspace/state/window/pane.dart' show PaneStrip;
import 'package:motolii/workspace/workspace.dart';
import 'package:motolii/workspace/commands/command_arrange.dart'
    show workspaceAligns, workspaceTimes;
import 'package:motolii/workspace/commands/command_layers.dart'
    show canOutlineLayer, canUngroupLayers;
import 'package:motolii/workspace/commands/keymap.dart'
    show commandsAllowedInTextInput;
import 'package:motolii/workspace/commands/menu_bar.dart' show WorkspaceMenus;
import 'package:motolii/workspace/commands/undo_step_name.dart'
    show undoStepName;

extension WorkspaceMenuItems on WorkspaceState {
  List<PlatformMenuItem> menus() {
    final does = commands();
    const textEditCommands = {
      'edit.undo',
      'edit.redo',
      'edit.cut',
      'edit.copy',
      'edit.paste',
      'edit.selectAll',
    };
    const homeFileCommands = {'file.new', 'file.home', 'file.settings'};
    PlatformMenuItem item(String label, String command, {bool enabled = true}) {
      final run = does[command];
      final key = keymap.menuKeyOf(command);
      // Only bind modified shortcuts to native NSMenu so bare Space / single keys never double-fire with Flutter handlers.
      final menuShortcut = key != null && (key.meta || key.control || key.alt)
          ? key
          : null;
      final isTextEdit = textEditCommands.contains(command);
      final allowOnHome = homeFileCommands.contains(command) || isTextEdit;
      // Keep text-edit commands active in NSMenu so Cmd+C/X/V/A/Z work inside Home/modal/0-layer text fields.
      final canSelect =
          run != null && (isTextEdit || (enabled && (!home || allowOnHome)));
      return PlatformMenuItem(
        label: label,
        shortcut: menuShortcut,
        onSelected: canSelect
            ? () {
                final typing = isEditableTextFocused();
                if (isTextEdit && !typing && !enabled) return;
                if (home && !homeFileCommands.contains(command)) {
                  if (!(typing && isTextEdit)) return;
                }
                if (ModalCard.isAnyOpen &&
                    !(typing && isTextEdit) &&
                    !(command == 'file.settings' && (settings || home))) {
                  return;
                }
                if (typing &&
                    !isTextEdit &&
                    !commandsAllowedInTextInput.contains(command)) {
                  return;
                }
                run();
              }
            : null,
      );
    }

    return [
      _motoliiMenu(item),
      _fileMenu(item),
      _editMenu(item),
      _markMenu(item),
      _viewMenu(item),
      _arrangeMenu(item),
      _animationMenu(item),
      _windowMenu(),
      _helpMenu(),
    ];
  }

  PlatformMenu _motoliiMenu(
    PlatformMenuItem Function(String, String, {bool enabled}) item,
  ) => PlatformMenu(
    label: 'Motolii',
    menus: [
      // macOS's own About panel, which shows macos/Runner/Credits.rtf (FFmpeg's LGPL notice is there).
      if (PlatformProvidedMenuItem.hasMenu(PlatformProvidedMenuItemType.about))
        const PlatformProvidedMenuItem(
          type: PlatformProvidedMenuItemType.about,
        ),
      PlatformMenuItemGroup(members: [item('Settings…', 'file.settings')]),
      if (PlatformProvidedMenuItem.hasMenu(PlatformProvidedMenuItemType.quit))
        const PlatformProvidedMenuItem(type: PlatformProvidedMenuItemType.quit),
    ],
  );

  PlatformMenu _fileMenu(
    PlatformMenuItem Function(String, String, {bool enabled}) item,
  ) => PlatformMenu(
    label: 'File',
    menus: [
      PlatformMenuItemGroup(
        members: [
          item('New Project', 'file.new'),
          item('Projects…', 'file.home'),
          PlatformMenu(
            label: 'Open',
            menus: [
              for (final f in beside)
                PlatformMenuItem(
                  label: f.split('/').last,
                  onSelected:
                      (f == documentPath && !home) || ModalCard.isAnyOpen
                      ? null
                      : () {
                          if (ModalCard.isAnyOpen) return;
                          closeHome();
                          if (f != documentPath) open(f);
                        },
                ),
            ],
          ),
        ],
      ),
      item(
        'Export Video…',
        'file.render',
        enabled: projectOpen(ws) && ws.noticeProgress == null,
      ), // Live's File menu: Export Audio/Video.
      item(
        'Export Frame',
        'file.exportFrame',
        enabled: projectOpen(ws) && ws.noticeProgress == null,
      ),
      item(
        'Package Project',
        'file.package',
        enabled: projectOpen(ws) && ws.noticeProgress == null,
      ),
      item('Import Pack (.vism)…', 'file.importPack', enabled: projectOpen(ws)),
      item(
        'Use Frame as Project Picture',
        'file.poster',
        enabled: projectOpen(ws),
      ),
    ],
  );

  PlatformMenu _editMenu(
    PlatformMenuItem Function(String, String, {bool enabled}) item,
  ) {
    final open = projectOpen(ws);
    final sel = ws.layer;
    final pickedIds = ws.many.isNotEmpty
        ? ws.many
        : (ws.selected != null ? {ws.selected!} : const <int>{});
    final hasSel = open && pickedIds.isNotEmpty;
    final hasTarget =
        hasSel ||
        ws.keys.isNotEmpty ||
        ws.stretches.isNotEmpty ||
        ws.requests.selectedMarker.value != null;
    final canOutline = canOutlineLayer(ws, sel?.id);
    final canUngroup = hasSel && canUngroupLayers(ws, pickedIds);
    final canUnlink =
        open && sel != null && layerWord(ws, sel.id, 'element').isNotEmpty;
    final canSplit =
        open && sel != null && ws.frame > sel.inF && ws.frame < sel.outF;
    final selKind = open && sel != null ? layerWord(ws, sel.id, 'kind') : '';
    final canExtractSound = selKind == 'video';
    final selHidden = sel != null && sel.hidden;
    return PlatformMenu(
      label: 'Edit',
      menus: [
        // Undo's label picks up what the last change touched ("Undo: Stage distance")
        // Premiere Pro name undo steps. Redo's label stays plain, because the engine does not report the next
        // forward step; the `ws.notice` after a redo spells out what came back.
        PlatformMenuItemGroup(
          members: [
            item(undoStepName(ws, 'Undo'), 'edit.undo', enabled: open),
            item('Redo', 'edit.redo', enabled: open),
          ],
        ),
        // These menus replace the system's Edit menu, so text boxes handle their own editing keys.
        PlatformMenuItemGroup(
          members: [
            item('Cut', 'edit.cut', enabled: hasTarget),
            item('Copy', 'edit.copy', enabled: hasTarget),
            item('Paste', 'edit.paste', enabled: open),
            item('Copy Style', 'edit.copyStyle', enabled: hasSel),
            item(
              'Paste Style',
              'edit.pasteStyle',
              enabled: hasSel && clipboardFileThere('style'),
            ),
            item('Save Look', 'thing.saveLook', enabled: hasSel),
            item('Save to My Elements', 'thing.saveElement', enabled: hasSel),
            item('Add Adjustment Layer', 'thing.addAdjustment', enabled: open),
            item(
              'Select All',
              'edit.selectAll',
              enabled: open && ws.layers.isNotEmpty,
            ),
            item('Deselect All', 'edit.deselectAll', enabled: hasTarget),
            item(
              'Select Previous Layer',
              'layer.previous',
              enabled: open && ws.layers.isNotEmpty,
            ), // After Effects' names for its ⌘↑ and ⌘↓.
            item(
              'Select Next Layer',
              'layer.next',
              enabled: open && ws.layers.isNotEmpty,
            ),
          ],
        ),
        PlatformMenuItemGroup(
          members: [
            item('Duplicate', 'thing.duplicate', enabled: hasSel),
            item('Duplicate Linked', 'thing.duplicateLinked', enabled: hasSel),
            item('Convert to Outline', 'thing.outline', enabled: canOutline),
            item('Group', 'thing.group', enabled: hasSel),
            item('Link as Group', 'thing.linkGroup', enabled: hasSel),
            item('Group and Mask', 'thing.groupMask', enabled: hasSel),
            item('Group and Exclude', 'thing.groupExclude', enabled: hasSel),
            item('Ungroup', 'thing.ungroup', enabled: canUngroup),
            item(
              'Unlink from Element',
              'thing.unlinkElement',
              enabled: canUnlink,
            ),
            item('Split', 'thing.split', enabled: canSplit),
            item('Extract Work Area', 'edit.extractWork', enabled: open),
            item('Set Work Area Start', 'edit.workStart', enabled: open),
            item('Set Work Area End', 'edit.workEnd', enabled: open),
            item('Reset Work Area', 'edit.workReset', enabled: open),
            item(
              'Set Work Area to Selected',
              'edit.workToPicked',
              enabled: open,
            ),
            item('Clamp Loop to Selection', 'edit.clampToggle', enabled: open),
            item(
              'Detach Audio',
              'thing.extractSound',
              enabled: canExtractSound,
            ),
            item(
              'Rename',
              'thing.rename',
              enabled:
                  open &&
                  (sel != null || ws.requests.selectedMarker.value != null),
            ),
            item('Delete', 'thing.remove', enabled: hasTarget),
          ],
        ),
        item('Solo', 'thing.solo', enabled: hasSel),
        item(
          'Focus / Exit Group',
          'thing.isolate',
          enabled: hasSel || ws.isolatedGroup != null,
        ),
        item('Keyed Values', 'thing.lanes', enabled: hasSel),
        item(
          sel?.kind == LayerKind.audio
              ? (RowFlags(ws).isAudioMuted(sel!.id) ? 'Unmute' : 'Mute')
              : (selHidden ? 'Show' : 'Hide'),
          'thing.deactivate',
          enabled: hasSel,
        ),
      ],
    );
  }

  // Modelled on Final Cut Pro's Mark menu: Go To Beginning and End, Previous and Next Frame, as its guide's
  // "Navigate within your clips" names them. Ten frames and After Effects' J and K (previous and next visible item) sit beside them.
  // Every command is in the menu bar so that the Help menu's search finds it by name (Apple's HIG).
  PlatformMenu _markMenu(
    PlatformMenuItem Function(String, String, {bool enabled}) item,
  ) => PlatformMenu(
    label: 'Mark',
    menus: [
      PlatformMenu(
        label: 'Go To',
        menus: [item('Beginning', 'frame.first'), item('End', 'frame.last')],
      ),
      PlatformMenu(
        label: 'Previous',
        menus: [
          item('Frame', 'frame.previous'),
          item('10 Frames', 'frame.back10'),
          item('Visible Item', 'frame.previousStop'),
        ],
      ),
      PlatformMenu(
        label: 'Next',
        menus: [
          item('Frame', 'frame.next'),
          item('10 Frames', 'frame.forward10'),
          item('Visible Item', 'frame.nextStop'),
        ],
      ),
      item(
        'Animate All',
        'mark.animate',
      ), // Apple Motion's Mark > Record Animation.
    ],
  );

  PlatformMenu _viewMenu(
    PlatformMenuItem Function(String, String, {bool enabled}) item,
  ) => PlatformMenu(
    label: 'View',
    menus: [
      PlatformMenuItemGroup(
        // Live's View menu: zoom of the arrangement.
        members: [
          item('Zoom In', 'zoom.in'),
          item('Zoom Out', 'zoom.out'),
          item('Zoom to Selection', 'zoom.selection'),
          item('Zoom Back', 'zoom.back'),
          item('Optimize Width', 'zoom.width'),
        ],
      ),
      PlatformMenuItemGroup(
        members: [
          item('Play / Pause', 'play.continue'),
          item('Play / Return to Start', 'play.fromStart'),
          item('Slow-Motion Preview', 'play.slowMotion'),
          item('Loop', 'loop.toggle'),
          item('Select Material in Loop', 'loop.selectMaterial'),
        ],
      ),
      PlatformMenuItemGroup(
        members: [
          item('Toggle 3D Overview', 'view.overview'),
          item('Align Camera to View', 'camera.alignToView'),
        ],
      ),
      PlatformMenu(
        label: 'Skin',
        menus: [
          PlatformMenuItemGroup(
            members: [
              PlatformMenuItem(
                label: 'Default',
                onSelected: ColorTheme.skin == null
                    ? null
                    : () => wearSkin(null),
              ),
              for (final n in ColorTheme.skinNames())
                PlatformMenuItem(
                  label: n,
                  onSelected: n == ColorTheme.skin ? null : () => wearSkin(n),
                ),
            ],
          ),
          PlatformMenuItem(
            label: 'Show Skins Folder',
            onSelected: () => openFolderInHost(ColorTheme.skins),
          ),
        ],
      ),
    ],
  );

  PlatformMenu _arrangeMenu(
    PlatformMenuItem Function(String, String, {bool enabled}) item,
  ) {
    final hasSel =
        projectOpen(ws) && (ws.selected != null || ws.many.isNotEmpty);
    return PlatformMenu(
      label: 'Arrange', // Keynote's and Figma's Align, Alight Motion's Fit and Flip.
      menus: [
        PlatformMenuItemGroup(
          members: [
            for (final (label, how) in workspaceAligns)
              item(label, 'arrange.$how', enabled: hasSel),
          ],
        ),
        PlatformMenuItemGroup(
          members: [
            item('Fit to Picture', 'arrange.fit', enabled: hasSel),
            item('Fill Picture', 'arrange.fill', enabled: hasSel),
            item('Stretch to Picture', 'arrange.stretch', enabled: hasSel),
          ],
        ),
        PlatformMenuItemGroup(
          members: [
            item('Flip Horizontal', 'arrange.flipX', enabled: hasSel),
            item('Flip Vertical', 'arrange.flipY', enabled: hasSel),
          ],
        ),
        PlatformMenuItemGroup(
          members: [
            item('Bring Forward', 'thing.forward', enabled: hasSel),
            item('Send Backward', 'thing.backward', enabled: hasSel),
          ],
        ),
      ],
    );
  }

  PlatformMenu _animationMenu(
    PlatformMenuItem Function(String, String, {bool enabled}) item,
  ) {
    final hasSel =
        projectOpen(ws) && (ws.selected != null || ws.many.isNotEmpty);
    final hasNudge = hasSel || ws.keys.isNotEmpty || ws.stretches.isNotEmpty;
    return PlatformMenu(
      label: 'Animation',
      menus: [
        item(
          'Sequence Layers',
          'layers.sequence',
          enabled: projectOpen(ws) && ws.many.length > 1,
        ),
        item('Auto Duck', 'sound.duck', enabled: hasSel), // Audacity's Effect menu name: makes the selected layers quieter under the other sounds.
        PlatformMenuItemGroup(
          members: [
            for (final (label, how) in workspaceTimes)
              item(label, 'time.$how', enabled: hasSel),
          ],
        ),
        PlatformMenuItemGroup(
          // Live 42.16's Nudge Selection Left and Right, ten frames with ⇧.
          members: [
            item('Nudge Selection Left', 'nudge.left', enabled: hasNudge),
            item('Nudge Selection Right', 'nudge.right', enabled: hasNudge),
            item(
              'Nudge Selection Left 10 Frames',
              'nudge.left10',
              enabled: hasNudge,
            ),
            item(
              'Nudge Selection Right 10 Frames',
              'nudge.right10',
              enabled: hasNudge,
            ),
          ],
        ),
      ],
    );
  }

  PlatformMenu _windowMenu() {
    final openTabs = ws.openTabs;
    final permanent = [
      for (final p in ws.panes)
        if (p.at != PaneStrip.shelves && p.at != PaneStrip.catalog) p,
    ];
    return PlatformMenu(
      label: 'Window',
      menus: [
        PlatformMenuItemGroup(
          members: [
            for (final p in permanent)
              PlatformMenuItem(
                label: openTabs.contains(p.name) ? p.name : 'Show ${p.name}',
                onSelected: home || ModalCard.isAnyOpen
                    ? null
                    : () {
                        if (home || ModalCard.isAnyOpen) return;
                        ws.front(p.name);
                      },
              ),
          ],
        ),
        PlatformMenuItem(
          label: 'Reset Layout',
          onSelected: home || ModalCard.isAnyOpen
              ? null
              : () {
                  if (home || ModalCard.isAnyOpen) return;
                  ws.resetLayout();
                },
        ),
      ],
    );
  }

  // A menu titled Help: macOS puts its search of every menu item there (Apple's HIG, the Help menu),
  // so a forgotten feature can be found by name. It also links the README, which lists what Motolii has.
  PlatformMenu _helpMenu() => PlatformMenu(
    label: 'Help',
    menus: [
      PlatformMenuItem(
        label: 'Motolii (README)',
        onSelected: () => openInHost(helpReadmePath()),
      ),
      PlatformMenuItemGroup(
        members: [
          PlatformMenuItem(
            label: 'Check for Updates…',
            onSelected: () => checkForUpdates(ws),
          ),
          PlatformMenuItem(
            label: 'Open Logs Folder',
            onSelected: () => openFolderInHost(crashLogsFolder()),
          ),
          PlatformMenuItem(
            label: 'Report an Issue…',
            onSelected: () => openInHost(issueReportUrl),
          ),
        ],
      ),
    ],
  );
}
