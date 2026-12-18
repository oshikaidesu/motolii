import 'dart:async' show unawaited;

import 'package:flutter/widgets.dart';

import 'package:motolii/workspace/state/layers/group_links.dart'
    show createLinkedGroup, linkedMembersOf, setLayersLinkedToGroup;
import 'package:motolii/workspace/inspector_feed/detach_audio_state.dart'
    show isDetachingAudio, runDetachAudio;

import 'package:motolii/widgets/overlays/context_menu.dart'
    show ContextMenuItem;
import 'package:motolii/workspace/commands/keymap.dart'
    show CommandIntent, keyLabel;
import 'package:motolii/workspace/commands/keyframe_edits.dart'
    show copiedKeyframes;
import 'package:motolii/workspace/commands/menu_bar.dart' show WorkspaceMenus;
import 'package:motolii/workspace/tool_panel/ease/ease_tool_state.dart'
    show easeCopied;
import 'package:motolii/workspace/stage/camera_gestures.dart'
    show
        cameraAddFollow,
        cameraFrameLayer,
        cameraLockTarget,
        cameraReleaseTarget,
        cameraTargetOf;
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/layers/layer_edits.dart' show sayWord;
import 'package:motolii/workspace/state/layers/layer_reads.dart'
    show isGroupLayer, layerWord;
import 'package:motolii/workspace/state/stage/stage_service.dart'
    show stageCameraLayer;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/row_flags.dart' show RowFlags;
import 'package:motolii/workspace/workspace.dart' show WorkspaceState;

/// The context menu for layer [l], opened by a right-click on its bar, its row or the stage.
/// It follows Ableton Live's clip menu (Rename, Duplicate, Split, Deactivate, Delete) and Figma's right-click on a layer.
/// Each row runs the same command as the menu bar and the keys, and shows the key the user has bound to it.
/// As in Finder and Figma, a right-click on one of the selected layers keeps them all, so the rows act on all of them;
/// on a layer that is not selected it selects that one alone.
List<ContextMenuItem> layerContextMenu(
  BuildContext context,
  WorkspaceController ws,
  Layer l,
) {
  final kept = ws.many.isNotEmpty
      ? ws.many.contains(l.id)
      : ws.selected == l.id;
  if (!kept) ws.select(l.id);
  final (say, keys) = _commands(context);
  final cam = l.kind == LayerKind.camera || l.kind == LayerKind.audio
      ? null
      : stageCameraLayer(ws, null);
  final lockedHere = cam != null && cameraTargetOf(ws, cam) == l.id;
  final canFocus =
      l.kind == LayerKind.group || ws.layers.any((c) => c.parent == l.id);
  final focusedHere = ws.isolatedGroup == l.id;
  final pickedIds = ws.many.isNotEmpty
      ? ws.many
      : (ws.selected != null ? {ws.selected!} : {l.id});
  final canUngroup =
      l.kind == LayerKind.group || pickedIds.any((id) => isGroupLayer(ws, id));
  final linkableGroups = [
    for (final g in ws.layers)
      if (g.kind == LayerKind.group && !pickedIds.contains(g.id)) g,
  ];
  return [
    if (canFocus || focusedHere) ...[
      ContextMenuItem(
        focusedHere ? 'Exit Group Focus' : 'Enter Group (Focus)',
        () {
          ws.isolateGroup(focusedHere ? null : l.id);
          ws.notice = focusedHere
              ? 'Exited group focus'
              : 'Focused group: ${l.name}';
        },
        keys: keys('thing.isolate'),
      ),
      ?_groupApplyMenuItem(ws, l),
      const ContextMenuItem.rule(),
    ],
    if (l.kind != LayerKind.camera) ...[
      if (cam != null)
        ContextMenuItem(
          'Frame Layer (Camera)',
          () => cameraFrameLayer(ws, cam, l.id),
        ),
      ContextMenuItem(
        'Add Follow Camera',
        () => cameraAddFollow(ws, targetId: l.id),
      ),
      if (cam != null)
        ContextMenuItem(
          lockedHere ? 'Release Camera Target' : 'Track with Camera',
          () {
            if (lockedHere) {
              cameraReleaseTarget(ws, cam);
            } else {
              cameraLockTarget(ws, cam, l.id, keepFraming: true);
            }
          },
        ),
      const ContextMenuItem.rule(),
    ],
    ContextMenuItem('Rename…', () {
      // Clear any selected marker and target the right-clicked layer explicitly.
      ws.requests.selectedMarker.value = null;
      ws.select(l.id);
      say('thing.rename');
    }, keys: keys('thing.rename')),
    ContextMenuItem(
      'Duplicate',
      () => say('thing.duplicate'),
      keys: keys('thing.duplicate'),
    ),
    ContextMenuItem(
      'Duplicate Linked',
      () => say('thing.duplicateLinked'),
      keys: keys('thing.duplicateLinked'),
    ),
    const ContextMenuItem.rule(),
    ..._groupAndMaskMenuItems(
      ws,
      l,
      say: say,
      keys: keys,
      pickedIds: pickedIds,
      canUngroup: canUngroup,
      linkableGroups: linkableGroups,
    ),
    ContextMenuItem('Save to My Elements', () => say('thing.saveElement')),
    const ContextMenuItem.rule(),
    ContextMenuItem(
      ws.frame < l.inF
          ? 'Extend Start to Playhead'
          : ws.frame >= l.outF
          ? 'Move Start to Playhead'
          : 'Trim Start to Playhead',
      ws.frame != l.inF ? () => say('time.extend') : null,
      keys: keys('time.extend'),
      why: 'The playhead is already at the start',
    ),
    ContextMenuItem(
      'Split',
      ws.frame > l.inF && ws.frame < l.outF ? () => say('thing.split') : null,
      keys: keys('thing.split'),
      why: 'The playhead is not inside it',
    ),
    ContextMenuItem(
      ws.frame > l.outF
          ? 'Extend End to Playhead'
          : ws.frame <= l.inF
          ? 'Move End to Playhead'
          : 'Trim End to Playhead',
      ws.frame != l.outF ? () => say('time.trim_end') : null,
      keys: keys('time.trim_end'),
      why: 'The playhead is already at the end',
    ),
    ContextMenuItem(
      'Fit to Scene End',
      () => say('time.fit_scene_end'),
      keys: keys('time.fit_scene_end'),
    ),
    if (l.kind != LayerKind.audio &&
        layerWord(ws, l.id, 'kind') == 'video') ...[
      const ContextMenuItem.rule(),
      ContextMenuItem(
        isDetachingAudio(l.id) ? 'Detaching Audio…' : 'Detach Audio',
        isDetachingAudio(l.id)
            ? null
            : () => unawaited(runDetachAudio(ws, l.id)),
        why: 'Audio extraction is already running',
      ),
    ],
    const ContextMenuItem.rule(),
    ContextMenuItem(l.hidden ? 'Show' : 'Hide', () {
      final targets = ws.many.isNotEmpty
          ? ws.many.toList()
          : [if (ws.selected != null) ws.selected!];
      if (targets.length <= 1) {
        say('thing.deactivate');
      } else {
        // Match the menu label shown for the right-clicked layer.
        ws.select(l.id);
        ws.pickMany(targets);
        say('thing.deactivate');
      }
    }, keys: keys('thing.deactivate')),
    ContextMenuItem('Delete', () {
      // Clear keyframe/stretch/marker selection so "Delete" on a layer always deletes the layer(s).
      ws.requests.selectedMarker.value = null;
      ws.clearKeys();
      say('thing.remove');
    }, keys: keys('thing.remove')),
  ];
}

/// The context menu for a right-click where there is no layer: the empty stage, or the timeline below the rows.
/// It offers what can be done there, as Finder's and Figma's right-click on empty space does.
List<ContextMenuItem> emptyContextMenu(
  BuildContext context,
  WorkspaceController ws,
) {
  final (say, keys) = _commands(context);
  return [
    ContextMenuItem('Add Adjustment Layer', () => say('thing.addAdjustment')),
    const ContextMenuItem.rule(),
    ContextMenuItem('Paste', () => say('edit.paste'), keys: keys('edit.paste')),
    const ContextMenuItem.rule(),
    ContextMenuItem(
      'Select All',
      ws.layers.isEmpty ? null : () => say('edit.selectAll'),
      keys: keys('edit.selectAll'),
      why: 'No layers',
    ),
    ContextMenuItem(
      'Deselect All',
      ws.selected == null &&
              ws.many.isEmpty &&
              ws.keys.isEmpty &&
              ws.stretches.isEmpty &&
              ws.timeSelection == null &&
              ws.requests.selectedMarker.value == null
          ? null
          : () => say('edit.deselectAll'),
      keys: keys('edit.deselectAll'),
      why: 'Nothing is selected',
    ),
  ];
}

/// The context menu for a right-click on a keyframe or a property lane that has keyframes.
List<ContextMenuItem> keyframeContextMenu(
  BuildContext context,
  WorkspaceController ws,
) {
  final (say, keys) = _commands(context);
  final hasKeys = ws.keys.isNotEmpty;
  final hasStretches = ws.stretches.isNotEmpty;
  return [
    ContextMenuItem(
      'Copy',
      hasKeys || hasStretches ? () => say('edit.copy') : null,
      keys: keys('edit.copy'),
      why: 'No keyframes selected',
    ),
    ContextMenuItem(
      'Paste',
      copiedKeyframes.isNotEmpty || (hasStretches && easeCopied != null)
          ? () => say('edit.paste')
          : null,
      keys: keys('edit.paste'),
      why: 'Nothing copied',
    ),
    const ContextMenuItem.rule(),
    ContextMenuItem(
      hasStretches && !hasKeys ? 'Reset Easing to Linear' : 'Delete',
      hasKeys || hasStretches ? () => say('thing.remove') : null,
      keys: keys('thing.remove'),
      why: 'No keyframes selected',
    ),
  ];
}

/// 1-click link popup menu opened from a timeline layer row's link icon/dots.
/// On a group row, toggles which layers are linked into it; on any other layer, toggles which groups link to it
/// or creates a new linked group from the current selection.
List<ContextMenuItem> layerLinkMenu(WorkspaceController ws, Layer l) {
  if (l.kind == LayerKind.group) {
    final current = linkedMembersOf(l).toSet();
    final others = [
      for (final other in ws.layers)
        if (other.id != l.id) other,
    ];
    if (others.isEmpty) {
      return const [ContextMenuItem('No other layers to link', null)];
    }
    return [
      for (final other in others)
        ContextMenuItem(
          current.contains(other.id) ? '✓ ${other.name}' : other.name,
          () => setLayersLinkedToGroup(
            ws,
            groupId: l.id,
            memberIds: [other.id],
            linked: !current.contains(other.id),
            groupName: l.name,
          ),
          id: 'link-menu-member-${other.id}',
        ),
    ];
  }
  final targets = ws.many.contains(l.id) ? ws.many.toList() : <int>[l.id];
  final targetSet = targets.toSet();
  final groups = [
    for (final g in ws.layers)
      if (g.kind == LayerKind.group && !targetSet.contains(g.id)) g,
  ];
  return [
    for (final g in groups)
      () {
        final members = linkedMembersOf(g).toSet();
        final allLinked = targets.every(members.contains);
        return ContextMenuItem(
          allLinked ? '✓ ${g.name}' : g.name,
          () => setLayersLinkedToGroup(
            ws,
            groupId: g.id,
            memberIds: targets,
            linked: !allLinked,
            groupName: g.name,
          ),
          id: 'link-menu-group-${g.id}',
        );
      }(),
    if (groups.isNotEmpty) const ContextMenuItem.rule(),
    ContextMenuItem(
      targets.length > 1
          ? '+ New Linked Group (${targets.length})'
          : '+ New Linked Group',
      () => createLinkedGroup(ws, targets),
      id: 'link-menu-new-group',
    ),
  ];
}

// Runs a command by name, and the key bound to it as the menus write it (keymap.dart).
// Context-menu clicks explicitly unfocus text fields first so the keyboard text-input guard never swallows them.
(void Function(String), String Function(String)) _commands(
  BuildContext context,
) {
  final state = context.findAncestorStateOfType<WorkspaceState>();
  final keymap = state?.keymap;
  return (
    (c) {
      FocusManager.instance.primaryFocus?.unfocus();
      final fn = state?.commands()[c];
      if (fn != null) {
        fn();
      } else {
        Actions.maybeInvoke(context, CommandIntent(c, false));
      }
    },
    (c) => keyLabel(keymap?.menuKeyOf(c)),
  );
}

ContextMenuItem? _groupApplyMenuItem(WorkspaceController ws, Layer l) {
  if (l.kind != LayerKind.group) return null;
  final each = layerWord(ws, l.id, 'group_apply') == 'each';
  return ContextMenuItem(
    each ? 'Switch to Composite Group' : 'Switch to Each Group',
    () {
      final next = each ? 'composite' : 'each';
      ws.after(sayWord(ws, l.id, 'group_apply', next), (_, _) => ws.reread());
      ws.notice = each ? '${l.name}: Composite mode' : '${l.name}: Each mode';
    },
  );
}

ContextMenuItem? _clipLayerMenuItem(WorkspaceController ws, Layer l) {
  if (l.kind == LayerKind.group ||
      l.kind == LayerKind.camera ||
      l.kind == LayerKind.audio ||
      l.kind == LayerKind.light ||
      l.kind == LayerKind.environment) {
    return null;
  }
  return ContextMenuItem(
    l.clipped ? 'Release Clipping Mask' : 'Clip to Layer Below',
    () => RowFlags(ws).toggleClipped(l.id),
  );
}

List<ContextMenuItem> _groupAndMaskMenuItems(
  WorkspaceController ws,
  Layer l, {
  required void Function(String) say,
  required String Function(String) keys,
  required Set<int> pickedIds,
  required bool canUngroup,
  required List<Layer> linkableGroups,
}) => [
  ContextMenuItem('Group', () => say('thing.group'), keys: keys('thing.group')),
  ContextMenuItem(
    'Link as Group',
    () => say('thing.linkGroup'),
    keys: keys('thing.linkGroup'),
  ),
  for (final g in linkableGroups.take(3))
    ContextMenuItem(
      'Link to ${g.name}',
      () => setLayersLinkedToGroup(
        ws,
        groupId: g.id,
        memberIds: pickedIds,
        linked: true,
        groupName: g.name,
      ),
    ),
  ?_clipLayerMenuItem(ws, l),
  ContextMenuItem('Group and Mask', () => say('thing.groupMask')),
  ContextMenuItem('Group and Exclude', () => say('thing.groupExclude')),
  if (canUngroup)
    ContextMenuItem(
      'Ungroup',
      () => say('thing.ungroup'),
      keys: keys('thing.ungroup'),
    ),
];
