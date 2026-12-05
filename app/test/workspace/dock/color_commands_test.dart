// Tests gradient stop picking vs solid preset replacement in ColorCommands.
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/workspace/dock/colors/color_commands.dart';
import 'package:motolii/workspace/dock/colors/colors_controller.dart';
import 'package:motolii/workspace/shelf/shelf_context.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

void main() {
  test('solid preset replaces gradient unless a gradient stop was explicitly clicked', () {
    final ws = WorkspaceController();
    final colors = ColorsController();
    addTearDown(ws.dispose);
    addTearDown(colors.dispose);

    final ctx = ShelfContext(
      'Colors',
      ShelfMemory(),
      '',
      ws,
      (fn) => fn(),
      () {},
    );
    final commands = ColorCommands(ctx, colors);

    // Start with a 2-stop gradient, no stop explicitly clicked.
    ws.ink = 'ff0000@0.000 0000ff@1.000';
    colors.stop = 0;
    colors.stopPicked = false;

    // Clicking a solid preset without clicking a stop switches to solid.
    commands.takeColor(const Color(0xFF00FF00), solid: true);
    expect(ws.ink, '00ff00');
    expect(colors.stopPicked, isFalse);

    // Put gradient back, then explicitly click stop 1.
    commands.putGradient(const [Color(0xFFFF0000), Color(0xFF0000FF)], 'rgb');
    expect(colors.stopPicked, isFalse);

    colors.stop = 1;
    colors.stopPicked = true;

    // Now clicking a solid preset edits stop 1 instead of replacing with solid.
    commands.takeColor(const Color(0xFF00FF00), solid: true);
    expect(ws.ink, 'ff0000@0.000 00ff00@1.000');
    expect(colors.stopPicked, isTrue);

    // Switching to another gradient preset clears stopPicked.
    commands.putGradient(const [Color(0xFFFFFFFF), Color(0xFF000000)], 'rgb');
    expect(colors.stopPicked, isFalse);
  });
}
