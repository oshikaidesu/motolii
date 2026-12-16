// Code cell contracts: first-line card naming, wheel capture on focus, and bottom-strip resize drag.
import 'dart:io' show Directory, File;

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/workspace/code/code_field.dart';
import 'package:motolii/workspace/state/extensions/tiles/effect_code_cards.dart'
    show codeNameRefused, codeRenamed;

void main() {
  late String file;
  setUp(() {
    final dir = Directory.systemTemp.createTempSync('code_cell_test_');
    addTearDown(() => dir.deleteSync(recursive: true));
    file = '${dir.path}/long.js';
    File(file).writeAsStringSync(
      [for (var i = 0; i < 60; i++) 'const line$i = $i;'].join('\n'),
    );
  });

  test('a card is named in the first line of its code', () {
    expect(
      codeRenamed(
        '// Empty: the copies where they are\n\nfunction each() {}\n',
        'Wave',
      ),
      '// Wave: the copies where they are\n\nfunction each() {}\n',
    );
    expect(
      codeRenamed('function each() {}\n', 'Wave'),
      '// Wave:\nfunction each() {}\n',
    );
    expect(
      codeRenamed('// --property: rotation\ntime * 90', 'Spin'),
      '// Spin:\n// --property: rotation\ntime * 90',
    );
    expect(codeNameRefused('Wave', ['Empty']), '');
    expect(codeNameRefused('  ', const []), isNotEmpty);
    expect(codeNameRefused('a: b', const []), isNotEmpty);
    expect(codeNameRefused('Empty', ['Empty']), isNotEmpty);
  });

  Future<(ScrollController, List<double?>)> page(WidgetTester t) async {
    final outer = ScrollController();
    addTearDown(outer.dispose);
    final heights = <double?>[];
    await t.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: TapRegionSurface(
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 600,
              height: 300,
              child: SingleChildScrollView(
                controller: outer,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    CodeField(
                      file,
                      (_) {},
                      fit: true,
                      height: 120,
                      onHeight: heights.add,
                    ),
                    const SizedBox(key: ValueKey('rest'), height: 600),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    return (outer, heights);
  }

  Future<void> leave(WidgetTester t) async {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await t.pump();
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 2));
  }

  Future<void> wheel(WidgetTester t, Offset at, double by) async {
    final mouse = TestPointer(1, PointerDeviceKind.mouse)..hover(at);
    await t.sendEventToBinding(mouse.scroll(Offset(0, by)));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
  }

  testWidgets(
    'wheel scrolls page until focused, and bottom strip drags & double-taps to resize',
    (t) async {
      final (outer, heights) = await page(t);
      const inCode = Offset(300, 60), below = Offset(300, 250);

      await wheel(t, inCode, 40);
      expect(outer.offset, 40);

      outer.jumpTo(0);
      await t.pump();
      await t.tapAt(inCode);
      await t.pump(const Duration(milliseconds: 100));
      await wheel(t, inCode, 40);
      expect(outer.offset, 0);

      await t.tapAt(below);
      await t.pump(const Duration(milliseconds: 100));
      await wheel(t, inCode, 40);
      expect(outer.offset, 40);

      outer.jumpTo(0);
      await t.pump();
      final strip = find.byKey(const ValueKey('code-cell-size'));
      await t.drag(strip, const Offset(0, 50));
      await t.pump();
      expect(heights.last, closeTo(170, 20));

      await t.tap(strip);
      await t.pump(kDoubleTapMinTime);
      await t.tap(strip);
      await t.pump(const Duration(milliseconds: 400));
      expect(heights.last, isNull);
      expect(t.takeException(), isNull);
      await leave(t);
    },
  );
}
