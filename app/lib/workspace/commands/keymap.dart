// Keyboard shortcuts and the commands they run, in the manner of VS Code's keybindings.json.
// The app's default table is loaded first, then the user's file ~/.motolii/keybindings.json overrides it.
// That file is a list such as {"key": "cmd+shift+z", "command": "edit.redo"}. A command starting with '-' removes the key from that command.
// Flutter's Shortcuts and Actions carry the keys, and the menus show the same keys.
// While the user is typing text, a key without cmd, ctrl or alt goes to the text field.
import 'package:motolii/workspace/code/code_field.dart' show CodeField;

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:motolii/base/host_platform.dart' show userHomeFolder;
import 'package:motolii/storage/io/disk.dart' show readTextNow;
import 'package:motolii/base/host_platform.dart' show hostIsMacOS;
import 'package:motolii/widgets/overlays/modal_card.dart' show ModalCard;

/// The default keys: Ableton Live 12's (manual chapter 42; command_actions.dart says where each comes from),
/// the standard Mac ones (New, Undo, Cut, Copy, Paste, Select All), and the canvas tools.
const defaultKeys = <(String, String)>[
  ('cmd+n', 'file.new'),
  ('cmd+o', 'file.home'), // Lists the projects: the Mac's Open, as Alight Motion's home screen lists its projects.
  (
    'cmd+,',
    'file.settings',
  ), // macOS / cross-platform standard Settings shortcut.
  ('cmd+shift+r', 'file.render'), // Live 42.3: Export Audio/Video.
  ('shift+e', 'file.exportFrame'), // Premiere Pro's Export Frame.
  ('cmd+z', 'edit.undo'),
  ('cmd+shift+z', 'edit.redo'),
  ('cmd+y', 'edit.redo'),
  ('cmd+x', 'edit.cut'),
  ('cmd+c', 'edit.copy'),
  ('cmd+v', 'edit.paste'),
  (
    'cmd+alt+c',
    'edit.copyStyle',
  ), // The Mac's Copy Style, as in Pages, Keynote and TextEdit.
  ('cmd+alt+v', 'edit.pasteStyle'),
  ('cmd+a', 'edit.selectAll'),
  (
    'cmd+shift+a',
    'edit.deselectAll',
  ), // Deselect All, as in After Effects and Premiere Pro.
  ('cmd+alt+b', 'edit.workToPicked'),
  ('b', 'edit.workStart'), // After Effects: Work Area Start / End.
  ('n', 'edit.workEnd'),
  ('alt+x', 'edit.workReset'),
  ('alt+l', 'edit.clampToggle'),
  (
    'i',
    'frame.layerIn',
  ), // After Effects: jump to selected layer's In / Out point.
  ('o', 'frame.layerOut'),
  ('cmd+d', 'thing.duplicate'), // Live 42.5.
  ('cmd+alt+d', 'thing.duplicateLinked'), // One-click linked Element instance.
  ('cmd+g', 'thing.group'), // Group, as in Figma and Keynote.
  ('cmd+shift+g', 'thing.ungroup'),
  ('cmd+]', 'thing.forward'), // Bring Forward and Send Backward, as in After Effects, Figma and Illustrator.
  ('cmd+[', 'thing.backward'),
  ('cmd+e', 'thing.split'), // Live 42.5: Split.
  ('[', 'time.playhead'), // After Effects: move the layer's in point, or its out point for ], to the current time.
  (']', 'time.playhead_end'),
  ('alt+[', 'time.extend'), // Final Cut Pro: Trim Start and Trim End.
  ('alt+]', 'time.trim_end'),
  (
    'enter',
    'thing.rename',
  ), // After Effects / Finder: Enter renames selected layer.
  ('cmd+r', 'thing.rename'),
  (
    'cmd+shift+h',
    'thing.deactivate',
  ), // Avoid bare '0' accidentally hiding layers.
  ('s', 'thing.solo'), // Live 42.15 and 42.19.
  (
    'shift+s',
    'thing.isolate',
  ), // Enter/exit pre-comp-style group focus centered at origin.
  (
    'u',
    'thing.lanes',
  ), // After Effects' U: show the keyframed properties of the selected layers.
  // Shift+A prevents accidental keyframe recording when a stray 'a' is pressed.
  ('shift+a', 'mark.animate'),
  ('backspace', 'thing.remove'),
  ('delete', 'thing.remove'),
  ('space', 'play.continue'),
  ('shift+space', 'play.fromStart'),
  ('alt+space', 'play.slowMotion'),
  ('left', 'frame.previous'),
  ('right', 'frame.next'),
  ('shift+left', 'frame.back10'),
  ('shift+right', 'frame.forward10'),
  ('alt+left', 'nudge.left'),
  ('alt+right', 'nudge.right'),
  ('alt+shift+left', 'nudge.left10'),
  ('alt+shift+right', 'nudge.right10'),
  ('up', 'layer.previous'),
  ('down', 'layer.next'),
  ('shift+up', 'layer.extendPrevious'),
  ('shift+down', 'layer.extendNext'),
  ('cmd+l', 'loop.toggle'),
  ('cmd+shift+l', 'loop.selectMaterial'),
  ('cmd+shift+d', 'time.duplicate'),
  ('cmd+shift+backspace', 'time.delete'),
  ('cmd+i', 'time.insertSilence'),
  ('=', 'zoom.in'),
  ('shift+=', 'zoom.in'),
  ('-', 'zoom.out'),
  ('z', 'zoom.selection'),
  ('x', 'zoom.back'),
  ('w', 'zoom.width'),
  ('shift+z', 'zoom.selection'),
  ('alt+z', 'zoom.back'),
  ('shift+w', 'zoom.width'),
  (',', 'frame.previous'),
  ('.', 'frame.next'),
  ('j', 'frame.previousStop'),
  ('k', 'frame.nextStop'),
  ('shift+,', 'frame.back10'),
  ('shift+.', 'frame.forward10'),
  (
    'home',
    'frame.first',
  ), // Live 42.20: move the insert marker to the beginning.
  ('end', 'frame.last'),
  // The canvas tools, with the letters stage.dart lists
  ('v', 'tool.select'),
  ('r', 'tool.rectangle'),
  ('e', 'tool.ellipse'),
  ('p', 'tool.pen'),
  ('t', 'tool.text'),
  ('shift+b', 'tool.brush'),
  ('c', 'tool.camera'),
  ('shift+c', 'view.overview'),
  ('alt+c', 'camera.alignToView'),
];

/// Human-readable titles for every built-in command ID, shown in Settings → Shortcuts.
const commandTitles = <String, String>{
  'file.new': 'New Project',
  'file.home': 'Projects Home',
  'file.settings': 'Settings',
  'file.render': 'Render Video',
  'file.exportFrame': 'Export Frame',
  'edit.undo': 'Undo',
  'edit.redo': 'Redo',
  'edit.cut': 'Cut',
  'edit.copy': 'Copy',
  'edit.paste': 'Paste',
  'edit.copyStyle': 'Copy Style',
  'edit.pasteStyle': 'Paste Style',
  'edit.selectAll': 'Select All',
  'edit.deselectAll': 'Deselect All',
  'edit.workToPicked': 'Set Work Area to Selection',
  'edit.workStart': 'Set Work Area Start',
  'edit.workEnd': 'Set Work Area End',
  'edit.workReset': 'Reset Work Area',
  'edit.clampToggle': 'Clamp Loop to Selection',
  'thing.addAdjustment': 'Add Adjustment Layer',
  'thing.duplicate': 'Duplicate Layer',
  'thing.duplicateLinked': 'Duplicate Linked',
  'thing.group': 'Group Layers',
  'thing.linkGroup': 'Link as Group',
  'thing.ungroup': 'Ungroup Layers',
  'thing.forward': 'Bring Forward',
  'thing.backward': 'Send Backward',
  'thing.split': 'Split Layer at Playhead',
  'time.playhead': 'Move Layer Start to Playhead',
  'time.playhead_end': 'Move Layer End to Playhead',
  'time.extend': 'Trim Start to Playhead',
  'time.trim_end': 'Trim End to Playhead',
  'thing.rename': 'Rename Layer',
  'thing.deactivate': 'Toggle Layer Visibility',
  'thing.solo': 'Toggle Solo',
  'thing.isolate': 'Focus / Exit Group',
  'thing.lanes': 'Toggle Keyframed Properties',
  'mark.animate': 'Toggle Animate All',
  'thing.remove': 'Delete Selection',
  'play.continue': 'Play / Pause',
  'play.fromStart': 'Play from Start',
  'play.slowMotion': 'Toggle Slow-Motion Preview',
  'frame.previous': 'Previous Frame',
  'frame.next': 'Next Frame',
  'frame.back10': 'Back 10 Frames',
  'frame.forward10': 'Forward 10 Frames',
  'frame.previousStop': 'Previous Keyframe / Marker',
  'frame.nextStop': 'Next Keyframe / Marker',
  'frame.first': 'Jump to Start',
  'frame.last': 'Jump to End',
  'frame.layerIn': 'Jump to Layer Start',
  'frame.layerOut': 'Jump to Layer End',
  'nudge.left': 'Nudge Left (1 Frame)',
  'nudge.right': 'Nudge Right (1 Frame)',
  'nudge.left10': 'Nudge Left (10 Frames)',
  'nudge.right10': 'Nudge Right (10 Frames)',
  'layer.previous': 'Select Previous Layer',
  'layer.next': 'Select Next Layer',
  'layer.extendPrevious': 'Extend Selection Up',
  'layer.extendNext': 'Extend Selection Down',
  'loop.toggle': 'Loop Selection / Toggle Loop',
  'loop.selectMaterial': 'Select Material in Loop',
  'time.duplicate': 'Duplicate Time',
  'time.delete': 'Delete Time',
  'time.insertSilence': 'Insert Silence',
  'zoom.in': 'Zoom In',
  'zoom.out': 'Zoom Out',
  'zoom.selection': 'Zoom to Selection',
  'zoom.back': 'Restore Previous Zoom',
  'zoom.width': 'Fit Timeline Width',
  'tool.select': 'Select Tool',
  'tool.rectangle': 'Rectangle Tool',
  'tool.ellipse': 'Ellipse Tool',
  'tool.pen': 'Pen Tool',
  'tool.text': 'Text Tool',
  'tool.brush': 'Brush Tool',
  'tool.camera': 'Camera Tool',
  'view.overview': 'Toggle 3D Overview',
  'camera.alignToView': 'Align Camera to View',
};

/// Returns a readable label for [commandId], falling back to a formatted label for custom IDs.
String commandTitle(String commandId) {
  if (commandTitles[commandId] case final title?) return title;
  final tail = commandId.contains('.') ? commandId.split('.').last : commandId;
  final spaced = tail
      .replaceAll('_', ' ')
      .replaceAllMapped(RegExp(r'([a-z])([A-Z])'), (m) => '${m[1]} ${m[2]}');
  return spaced.isEmpty
      ? commandId
      : '${spaced[0].toUpperCase()}${spaced.substring(1)}';
}

/// The keys in use: the defaults with the user's keybindings.json applied over them.
class Keymap {
  Keymap(this.pairs);
  final List<(SingleActivator, String)> pairs;

  static Keymap load() {
    final all = [
      for (final (k, c) in defaultKeys)
        if (activatorOf(k) case final a?) (a, c),
    ];
    try {
      final told = jsonDecode(
        readTextNow('$userHomeFolder/.motolii/keybindings.json'),
      ) as List;
      for (final e in told.cast<Map>()) {
        final a = activatorOf('${e['key']}'), c = '${e['command']}';
        if (a == null) continue;
        // One key runs one command, and the user's file wins.
        all.removeWhere((p) => _same(p.$1, a));
        if (!c.startsWith('-')) all.add((a, c));
      }
    } catch (_) {} // No file, or not a list: keep the default keys.
    return Keymap(all);
  }

  /// The first key bound to [command], or null.
  SingleActivator? keyOf(String command) =>
      pairs.where((p) => p.$2 == command).firstOrNull?.$1;

  /// Prefer a modifier-bearing shortcut for OS menu bars (which ignore bare keys).
  SingleActivator? menuKeyOf(String command) {
    final matches = [
      for (final (a, c) in pairs)
        if (c == command) a,
    ];
    for (final a in matches) {
      if (a.meta || a.control || a.alt) return a;
    }
    return matches.firstOrNull;
  }

  static bool _same(SingleActivator a, SingleActivator b) =>
      a.trigger == b.trigger &&
      a.meta == b.meta &&
      a.shift == b.shift &&
      a.control == b.control &&
      a.alt == b.alt;
}

/// Parses a key written as "cmd+shift+z", "space", "left", "+" or "cmd++" into a [SingleActivator]; null if unknown.
SingleActivator? activatorOf(String said) {
  final raw = said.trim().toLowerCase();
  if (raw.isEmpty) return null;
  final List<String> parts;
  if (raw == '+') {
    parts = const ['+'];
  } else if (raw.endsWith('++')) {
    parts = [
      ...raw.substring(0, raw.length - 2).split('+').map((p) => p.trim()),
      '+',
    ];
  } else {
    parts = raw.split('+').map((p) => p.trim()).toList();
  }
  final key =
      _keys[parts.last] ??
      (parts.last.length == 1
          ? LogicalKeyboardKey.findKeyByKeyId(parts.last.codeUnitAt(0))
          : null);
  if (key == null) return null;
  final mods = parts.sublist(0, parts.length - 1).toSet();
  // cmd is the Mac's Command key and Ctrl on Windows and Linux, as VS Code's "cmd" and "ctrl" bindings pair up.
  final cmd = mods.contains('cmd');
  return SingleActivator(
    key,
    meta: (cmd && hostIsMacOS) || mods.contains('meta'),
    shift: mods.contains('shift'),
    control:
        (cmd && !hostIsMacOS) ||
        mods.contains('ctrl') ||
        mods.contains('control'),
    alt: mods.contains('alt') || mods.contains('option'),
    // Holding Space (e.g. hold-to-pan over Stage) must never auto-repeat play/pause.
    includeRepeats: key != LogicalKeyboardKey.space,
  );
}

/// Platform-appropriate labels for common modifier and delete keys shown in UI hints and menus.
String get primaryModLabel => hostIsMacOS ? '⌘' : 'Ctrl';
String get deleteKeyLabel => hostIsMacOS ? '⌫' : 'Del';

/// How [a] is written beside a menu row: ⌃⌥⇧⌘R on the Mac (Apple's order for the modifier symbols),
/// Ctrl+Alt+Shift+R on Windows and Linux (Microsoft's order). Empty when nothing is bound.
String keyLabel(SingleActivator? a) {
  if (a == null) return '';
  final k = a.trigger;
  if (hostIsMacOS) {
    return '${a.control ? '⌃' : ''}${a.alt ? '⌥' : ''}${a.shift ? '⇧' : ''}${a.meta ? '⌘' : ''}'
        '${_macKeys[k] ?? k.keyLabel.toUpperCase()}';
  }
  return [
    if (a.control) 'Ctrl',
    if (a.alt) 'Alt',
    if (a.shift) 'Shift',
    if (a.meta) 'Win',
    _otherKeys[k] ?? k.keyLabel.toUpperCase(),
  ].join('+');
}

// The Mac's menu symbols for keys without a letter (Apple's Human Interface Guidelines, Keyboards).
final _macKeys = {
  LogicalKeyboardKey.backspace: '⌫',
  LogicalKeyboardKey.delete: '⌦',
  LogicalKeyboardKey.enter: '↩',
  LogicalKeyboardKey.escape: '⎋',
  LogicalKeyboardKey.tab: '⇥',
  LogicalKeyboardKey.space: 'Space',
  LogicalKeyboardKey.arrowLeft: '←',
  LogicalKeyboardKey.arrowRight: '→',
  LogicalKeyboardKey.arrowUp: '↑',
  LogicalKeyboardKey.arrowDown: '↓',
};
final _otherKeys = {
  LogicalKeyboardKey.backspace: 'Backspace',
  LogicalKeyboardKey.delete: 'Del',
  LogicalKeyboardKey.enter: 'Enter',
  LogicalKeyboardKey.escape: 'Esc',
  LogicalKeyboardKey.space: 'Space',
};

const _keys = {
  'space': LogicalKeyboardKey.space,
  'left': LogicalKeyboardKey.arrowLeft,
  'right': LogicalKeyboardKey.arrowRight,
  'up': LogicalKeyboardKey.arrowUp,
  'down': LogicalKeyboardKey.arrowDown,
  'home': LogicalKeyboardKey.home,
  'end': LogicalKeyboardKey.end,
  'pageup': LogicalKeyboardKey.pageUp,
  'pagedown': LogicalKeyboardKey.pageDown,
  'backspace': LogicalKeyboardKey.backspace,
  'delete': LogicalKeyboardKey.delete,
  'comma': LogicalKeyboardKey.comma,
  'enter': LogicalKeyboardKey.enter,
  'escape': LogicalKeyboardKey.escape,
  'tab': LogicalKeyboardKey.tab,
  'plus': LogicalKeyboardKey.add,
  'f1': LogicalKeyboardKey.f1,
  'f2': LogicalKeyboardKey.f2,
  'f3': LogicalKeyboardKey.f3,
  'f4': LogicalKeyboardKey.f4,
  'f5': LogicalKeyboardKey.f5,
  'f6': LogicalKeyboardKey.f6,
  'f7': LogicalKeyboardKey.f7,
  'f8': LogicalKeyboardKey.f8,
  'f9': LogicalKeyboardKey.f9,
  'f10': LogicalKeyboardKey.f10,
  'f11': LogicalKeyboardKey.f11,
  'f12': LogicalKeyboardKey.f12,
};

/// An intent to run the command called [name], produced by a key.
class CommandIntent extends Intent {
  const CommandIntent(this.name, this.plain);
  final String name;

  /// True for a key with no cmd, ctrl or alt, which belongs to the text field while the user is typing.
  final bool plain;
}

/// Installs the shortcuts of [keymap] over [child]. [commands] maps each command name to what it does.
/// Space-based playback shortcuts are also intercepted via [HardwareKeyboard] before widget focus so
/// focused buttons (e.g. `NakedButton`) or empty focus can never swallow Space play/pause.
class KeymapShortcuts extends StatefulWidget {
  const KeymapShortcuts({
    super.key,
    required this.keymap,
    required this.commands,
    required this.child,
    this.enabled = true,
  });
  final Keymap keymap;
  final Map<String, VoidCallback> commands;
  final Widget child;
  final bool enabled;

  @override
  State<KeymapShortcuts> createState() => _KeymapShortcutsState();
}

class _KeymapShortcutsState extends State<KeymapShortcuts> {
  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_handleGlobalSpace);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleGlobalSpace);
    super.dispose();
  }

  bool _handleGlobalSpace(KeyEvent event) {
    if (!widget.enabled || ModalCard.isAnyOpen || isTextInputFocused()) {
      return false;
    }
    if (event.logicalKey != LogicalKeyboardKey.space) return false;
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return false;
    final hw = HardwareKeyboard.instance;
    for (final (activator, cmd) in widget.keymap.pairs) {
      if (activator.trigger != LogicalKeyboardKey.space) continue;
      if (activator.meta != hw.isMetaPressed ||
          activator.control != hw.isControlPressed ||
          activator.alt != hw.isAltPressed ||
          activator.shift != hw.isShiftPressed) {
        continue;
      }
      final fn = widget.commands[cmd];
      if (fn == null) continue;
      if (event is KeyRepeatEvent) {
        if (!activator.includeRepeats) return true;
      }
      fn();
      return true;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) => Shortcuts(
    shortcuts: {
      // Space-triggered commands are owned exclusively by _handleGlobalSpace above
      // so they fire exactly once even when focus is empty or on a non-text control.
      for (final (a, c) in widget.keymap.pairs)
        if (a.trigger != LogicalKeyboardKey.space)
          a: CommandIntent(c, !a.meta && !a.control && !a.alt),
    },
    child: Actions(
      actions: {
        CommandIntent: _Command(widget.commands, enabled: widget.enabled),
      },
      child: widget.child,
    ),
  );
}

/// True while keyboard focus is inside a text field or code editor.
/// flutter_code_editor uses a standard TextField, so EditableTextState covers it too.
bool isTextInputFocused() {
  final at = FocusManager.instance.primaryFocus?.context;
  return at?.findAncestorStateOfType<EditableTextState>() != null ||
      at?.findAncestorWidgetOfExactType<CodeField>() != null;
}

/// Commands allowed to run via modified shortcuts while a text field or code editor is focused.
const commandsAllowedInTextInput = <String>{
  'file.new',
  'file.home',
  'file.render',
  'file.settings',
  'edit.undo',
  'edit.redo',
};

class _Command extends Action<CommandIntent> {
  _Command(this.commands, {required this.enabled});
  final Map<String, VoidCallback> commands;
  final bool enabled;

  @override
  bool isEnabled(CommandIntent intent) =>
      enabled &&
      !ModalCard.isAnyOpen &&
      commands.containsKey(intent.name) &&
      (!isTextInputFocused() ||
          (!intent.plain && commandsAllowedInTextInput.contains(intent.name)));
  @override
  Object? invoke(CommandIntent intent) {
    commands[intent.name]?.call();
    return null;
  }
}
