// activatorOf and Keymap: a key as the keybindings file writes it ("cmd+shift+z"), and the key a menu shows for a
// command. The expected values are what the code gave when this was written, so a move that changes one fails here.
// Needs no engine. Keymap.load reads the maker's own ~/.motolii/keybindings.json and is not tested here.
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/base/host_platform.dart' show hostIsMacOS;
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;
import 'package:motolii/workspace/commands/command_actions.dart';
import 'package:motolii/workspace/commands/keymap.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

/// The key and its cmd, shift, ctrl and alt, in that order.
(LogicalKeyboardKey, bool, bool, bool, bool)? _read(String said) =>
    switch (activatorOf(said)) {
      final a? => (a.trigger, a.meta, a.shift, a.control, a.alt),
      null => null,
    };

void main() {
  test('a key is its modifiers, then the key, joined by +', () {
    expect(_read('cmd+shift+z'), (
      LogicalKeyboardKey.keyZ,
      hostIsMacOS,
      true,
      !hostIsMacOS,
      false,
    ));
    expect(_read('ctrl+alt+f5'), (
      LogicalKeyboardKey.f5,
      false,
      false,
      true,
      true,
    ));
    expect(_read('z'), (LogicalKeyboardKey.keyZ, false, false, false, false));
  });

  test(
    'capitals and spaces do not matter, and each modifier has a second name',
    () {
      expect(_read(' Cmd + Shift + Z '), _read('cmd+shift+z'));
      expect(_read('meta+control+option+a'), (
        LogicalKeyboardKey.keyA,
        true,
        false,
        true,
        true,
      ));
    },
  );

  test(
    'a key is a word (space, left, backspace) or the one character it types',
    () {
      expect(_read('space')?.$1, LogicalKeyboardKey.space);
      expect(_read('left')?.$1, LogicalKeyboardKey.arrowLeft);
      expect(_read('backspace')?.$1, LogicalKeyboardKey.backspace);
      expect(_read('[')?.$1, LogicalKeyboardKey.bracketLeft);
      expect(_read(',')?.$1, LogicalKeyboardKey.comma);
      expect(_read('0')?.$1, LogicalKeyboardKey.digit0);
    },
  );

  test('an unknown key is null', () {
    expect(activatorOf('cmd+nonsense'), isNull);
    expect(activatorOf(''), isNull);
  });

  test('every default key can be read', () {
    for (final (key, command) in defaultKeys) {
      expect(activatorOf(key), isNotNull, reason: '$key ($command)');
    }
  });

  test(
    'mark.animate uses shift+a so stray plain "a" never toggles recording',
    () {
      expect(
        defaultKeys.where((p) => p.$2 == 'mark.animate').map((p) => p.$1),
        ['shift+a'],
      );
    },
  );

  test('video-editor defaults: Space pauses in place, arrows step frames, Alt+arrows nudge, B/N/Alt+X set work area, I/O jump layer ends, Enter renames', () {
    String? cmdFor(String key) =>
        defaultKeys.where((p) => p.$1 == key).map((p) => p.$2).firstOrNull;
    expect(cmdFor('space'), 'play.continue');
    expect(cmdFor('shift+space'), 'play.fromStart');
    expect(cmdFor('left'), 'frame.previous');
    expect(cmdFor('right'), 'frame.next');
    expect(cmdFor('shift+left'), 'frame.back10');
    expect(cmdFor('shift+right'), 'frame.forward10');
    expect(cmdFor('alt+left'), 'nudge.left');
    expect(cmdFor('alt+right'), 'nudge.right');
    expect(cmdFor('b'), 'edit.workStart');
    expect(cmdFor('n'), 'edit.workEnd');
    expect(cmdFor('alt+x'), 'edit.workReset');
    expect(cmdFor('i'), 'frame.layerIn');
    expect(cmdFor('o'), 'frame.layerOut');
    expect(cmdFor('enter'), 'thing.rename');
    expect(cmdFor('0'), isNull);
    // Every default keybinding string is unique (no accidental collisions).
    final keys = [for (final (k, _) in defaultKeys) k];
    expect(keys.toSet().length, keys.length);
  });

  test('keyOf gives the first key bound to a command, or null', () {
    final back = activatorOf('backspace')!;
    final keys = Keymap([
      (activatorOf('cmd+z')!, 'edit.undo'),
      (back, 'thing.remove'),
      (activatorOf('delete')!, 'thing.remove'),
    ]);
    expect(keys.keyOf('thing.remove'), same(back));
    expect(keys.keyOf('no.such.command'), isNull);
  });

  test('Space activator disables key repeats and play.continue owns single-step play/pause + stage hold', () {
    expect(activatorOf('space')!.includeRepeats, isFalse);
    expect(activatorOf('shift+space')!.includeRepeats, isFalse);

    final ws = WorkspaceController();
    addTearDown(ws.dispose);
    final cmds = abletonCommands(ws);
    final toggle = cmds['play.continue']!;

    var stageClaimed = false;
    ws.onStageSpaceHold = () => stageClaimed;

    // Paused, not hovering Stage -> starts playing.
    expect(ws.playing, isFalse);
    toggle();
    expect(ws.playing, isTrue);

    // Playing -> ALWAYS stops immediately even if Stage hover is true.
    stageClaimed = true;
    toggle();
    expect(ws.playing, isFalse);

    // Paused, hovering Stage -> Stage claims Space for hold-to-pan without starting playback yet.
    toggle();
    expect(ws.playing, isFalse);
  });

  testWidgets(
    'KeymapShortcuts Space toggles play/pause even when a NakedButton has focus, and yields to EditableText',
    (tester) async {
      var plays = 0;
      var buttonClicks = 0;
      final btnFocus = FocusNode();
      final textFocus = FocusNode();
      final textCtrl = TextEditingController();
      addTearDown(() {
        btnFocus.dispose();
        textFocus.dispose();
        textCtrl.dispose();
      });

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: KeymapShortcuts(
            keymap: Keymap([(activatorOf('space')!, 'play.continue')]),
            commands: {'play.continue': () => plays++},
            child: Column(
              children: [
                Focus(
                  focusNode: btnFocus,
                  child: Pressable(
                    onTap: () => buttonClicks++,
                    builder: (_, _) => const Text('Btn'),
                  ),
                ),
                EditableText(
                  controller: textCtrl,
                  focusNode: textFocus,
                  style: const TextStyle(),
                  cursorColor: const Color(0xFFFFFFFF),
                  backgroundCursorColor: const Color(0xFF000000),
                ),
              ],
            ),
          ),
        ),
      );

      // Even with a button focused, Space runs play.continue instead of clicking the button.
      btnFocus.requestFocus();
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.space);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
      expect(plays, 1);
      expect(buttonClicks, 0);

      // Inside EditableText, Space is yielded so the user can type spaces normally.
      textFocus.requestFocus();
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
      expect(plays, 1);
    },
  );
}
