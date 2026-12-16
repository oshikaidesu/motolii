// Tests ColorCommands multi-select peer filtering, gradient safety,
// gradient stop picking vs solid preset replacement, palette IDs, and color token parsing.
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/inspector/controls/parameter_grid.dart'
    show parseColorTokens, parseFillColors;
import 'package:motolii/storage/project/saved_colors_file.dart' show colorsAt;
import 'package:motolii/workspace/dock/colors/color_commands.dart';
import 'package:motolii/workspace/dock/colors/color_palette.dart';
import 'package:motolii/workspace/dock/colors/colors_controller.dart';
import 'package:motolii/workspace/dock/colors/photo_palette.dart';
import 'package:motolii/workspace/dock/colors/saved_colors.dart';
import 'package:motolii/workspace/dock/common/shelf_context.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

import '../../helpers/fake_motolii.dart';

class _FakeEngine extends FakeMotolii {
  _FakeEngine([super.bindings]);

  void seedLayers(Map<int, ({String kind, String name, String fill})> items) {
    put({
      'document': {
        'layers': items.keys.toList(),
        'seconds': 8.0,
        'wide': 1920,
        'high': 1080,
        'work': [0.0, 8.0],
        'marks': '',
        'guides': '',
        'settings': '',
      },
      'layer': {
        '0': {
          'word': {'background': '111111'},
          'value': {'frame_rate': 60, 'bpm': 0},
        },
        for (final e in items.entries)
          '${e.key}': {
            'word': {
              'kind': e.value.kind,
              'name': e.value.name,
              'fill': e.value.fill,
              'stroke': '',
              'label': 'none',
            },
            'value': {
              'start': 0.0,
              'duration': 5.0,
              'visible': 1.0,
              'lock': 0.0,
              'parent': 0.0,
              'stroke_width': 0.0,
            },
            'words': <String, List<String>>{},
            'keys': <double>[],
            'keyTimes': <String, List<double>>{},
            'keyValues': <String, List<double>>{},
            'keyEasings': <String, List<String>>{},
          },
      },
    });
  }
}

void main() {
  test('light fill and image stroke are accepted; video fill falls back cleanly', () {
    final spy = FakeMotoliiBindings();
    final engine = _FakeEngine(spy)
      ..seedLayers({
        1: (kind: 'light', name: 'Sun', fill: 'ffffff'),
        2: (kind: 'image', name: 'Photo', fill: ''),
        3: (kind: 'video', name: 'Clip', fill: ''),
      });
    final ws = WorkspaceController()..project.join(engine);
    final colors = ColorsController();
    addTearDown(ws.dispose);
    addTearDown(colors.dispose);
    final mem = ShelfMemory();
    final ctx = ShelfContext('Colors', mem, '', ws, (fn) => fn(), () {});
    final commands = ColorCommands(ctx, colors);

    // Light accepts fill, rejects gradient_blend.
    ws.select(1);
    expect(commands.colored, 1);
    expect(commands.allowsGradient, isFalse);
    commands.takeColor(const Color(0xFFFFAA00), solid: true);
    expect(
      spy.calls.where(
        (c) => c.call == 'say' && c.layer == 1 && c.name == 'fill',
      ),
      isNotEmpty,
    );

    // Image accepts stroke (auto-sets stroke_width = 6), rejects fill.
    spy.calls.clear();
    ws.select(2);
    ws.aim = 'fill';
    expect(commands.colored, isNull);
    ws.aim = 'stroke';
    expect(commands.colored, 2);
    expect(commands.allowsGradient, isFalse);
    commands.takeColor(const Color(0xFF00CCFF), solid: true);
    expect(
      spy.calls.any(
        (c) =>
            c.call == 'say' &&
            c.layer == 2 &&
            c.name == 'stroke' &&
            c.word == '00ccff',
      ),
      isTrue,
    );
    expect(
      spy.calls.any(
        (c) =>
            c.call == 'set' &&
            c.layer == 2 &&
            c.name == 'stroke_width' &&
            c.number == 6,
      ),
      isTrue,
    );

    // Video fill falls back to ws.ink without sending any layer property write.
    spy.calls.clear();
    ws.select(3);
    ws.aim = 'fill';
    expect(commands.colored, isNull);
    commands.takeColor(const Color(0xFF334455), solid: true);
    expect(ws.ink, '334455');
    expect(spy.calls.where((c) => c.call == 'say'), isEmpty);
  });

  test('mixed multi-select filters unsupported video peers and non-gradient solid peers', () {
    final spy = FakeMotoliiBindings();
    final engine = _FakeEngine(spy)
      ..seedLayers({
        1: (kind: 'text', name: 'Title', fill: 'ffffff'),
        2: (kind: 'video', name: 'Clip', fill: ''),
        3: (kind: 'solid', name: 'Cube', fill: 'aaaaaa'),
      });
    final ws = WorkspaceController()..project.join(engine);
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

    // Multi-select Text (1) + Video (2) + Solid (3), keeping primary = Text (1).
    ws.select(1);
    ws.pickMany({1, 2, 3}, lead: 1);

    // Solid color fill -> sent to Text (1) and Solid (3), NEVER Video (2).
    commands.takeColor(const Color(0xFFFF1122), solid: true);
    final fillLayers = spy.calls
        .where((c) => c.call == 'say' && c.name == 'fill')
        .map((c) => c.layer)
        .toSet();
    expect(fillLayers, {1, 3});
    expect(fillLayers.contains(2), isFalse);

    // Gradient -> gradient_blend and gradient fill ONLY sent to Text (1), NEVER Video (2) or Solid (3).
    spy.calls.clear();
    commands.putGradient(const [Color(0xFFFF0000), Color(0xFF0000FF)], 'oklab');
    final gradFillLayers = spy.calls
        .where((c) => c.call == 'say' && c.name == 'fill')
        .map((c) => c.layer)
        .toSet();
    final blendLayers = spy.calls
        .where((c) => c.call == 'say' && c.name == 'gradient_blend')
        .map((c) => c.layer)
        .toSet();
    expect(gradFillLayers, {1});
    expect(blendLayers, {1});

    // Primary Solid (3): gradient click applies leading solid color safely and never sends gradient_blend.
    spy.calls.clear();
    ws.select(3);
    expect(commands.allowsGradient, isFalse);
    commands.putGradient(const [Color(0xFF112233), Color(0xFF445566)], 'oklab');
    expect(spy.calls.any((c) => c.name == 'gradient_blend'), isFalse);
    expect(
      spy.calls.any(
        (c) =>
            c.call == 'say' &&
            c.layer == 3 &&
            c.name == 'fill' &&
            c.word == '112233',
      ),
      isTrue,
    );

    // setBlend on Solid does nothing and never calls engine.
    spy.calls.clear();
    commands.setBlend('fill', 'hue');
    expect(spy.calls, isEmpty);
  });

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

  test('parseColorTokens and parseFillColors normalize tokens cleanly', () {
    expect(parseColorTokens('#59C3E8@0.0 d64b7a@1.0 invalid'), [
      '#59C3E8',
      '#d64b7a',
    ]);
    expect(parseFillColors('59C3E8 #D64B7A'), const [
      Color(0xFF59C3E8),
      Color(0xFFD64B7A),
    ]);
    expect(parseColorTokens(null), isEmpty);
    expect(parseFillColors('   '), isEmpty);
  });

  test('nextPaletteId never collides across delete and re-add cycles', () {
    final dir = Directory.systemTemp.createTempSync('motolii_colors_test_');
    colorsAt('${dir.path}/colors.json');
    addTearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });

    final saved = SavedColors();
    final id1 = nextPaletteId(saved, stamp: 1000);
    saved.palettes.add(
      ColorPalette(id1, 'A', const [Color(0xFFFF0000)], saved: true),
    );

    final id2 = nextPaletteId(saved, stamp: 1000);
    expect(id2, isNot(equals(id1)));
    saved.palettes.add(
      ColorPalette(id2, 'B', const [Color(0xFF00FF00)], saved: true),
    );

    saved.palettes.removeAt(0);
    final id3 = nextPaletteId(saved, stamp: 1000);
    expect(id3, isNot(equals(id2)));
  });
}
