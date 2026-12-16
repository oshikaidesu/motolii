// Security, parser, bundle, and AST guard tests for WebView-less JS Custom Panels.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/storage/media/script_files.dart'
    show relativeImageProvider;
import 'package:motolii/storage/project/motolii_pack.dart'
    show createVismPanelStarter, importMotoliiPack, isMotoliiPackPath;
import 'package:motolii/widgets/custom_ui/panel_node.dart';
import 'package:motolii/widgets/custom_ui/panel_renderer.dart';

void main() {
  test('parses panel list, render tree, and action ops cleanly', () {
    final list = parsePanelList(
      'Stagger\t/tmp/Stagger.js\tSequence layers\tSelection\tlayout\n'
      'Quick Rig\t/tmp/Quick Rig.js\tAnchor & macros\tLayer\tplace\n',
    );
    expect(list.length, 2);
    expect(list.first.name, 'Stagger');
    expect(list.first.tone, 'layout');
    expect(list.last.acts, 'Layer');

    final render = parsePanelRenderResponse(
      jsonEncode({
        'ok': true,
        'ui': {
          'type': 'column',
          'children': [
            {'type': 'badge', 'text': '3 layers', 'tone': 'accent'},
            {
              'type': 'number',
              'id': 'step',
              'label': 'Step',
              'value': 4,
              'min': 1,
              'max': 60,
              'unit': 'f',
            },
            {
              'type': 'button',
              'id': 'stagger',
              'label': 'Stagger',
              'accent': true,
            },
          ],
        },
      }),
    );
    expect(render.error, isNull);
    expect(render.root!.type, 'column');
    expect(render.root!.children.length, 3);
    expect(render.root!.children[1].unit, 'f');

    final act = parsePanelActionResponse(
      jsonEncode({
        'ok': true,
        'result': {
          'notice': 'Staggered 2 layers',
          'state': {'step': 6},
          'ops': [
            {'op': 'set', 'layer': 1, 'name': 'start', 'value': 0.0},
            {'op': 'set', 'layer': 2, 'name': 'start', 'value': 0.1},
          ],
        },
      }),
    );
    expect(act.error, isNull);
    expect(act.notice, 'Staggered 2 layers');
    expect(act.state?['step'], 6);
    expect(act.ops.length, 2);
    expect(act.ops.last.value, 0.1);
  });

  test(
    'parsePanelOpsJson parses import_svg op and resolves SVG theme vars',
    () {
      final parsed = parsePanelOpsJson(
        '{"ops":[{"op":"import_svg","name":"Title Frame","svg":"<svg viewBox=\\"0 0 1920 1080\\"><rect width=\\"100\\" height=\\"100\\"/></svg>"}]}',
      );
      expect(parsed.error, isNull);
      expect(parsed.ops, hasLength(1));
      expect(parsed.ops.first.op, 'import_svg');
      expect(parsed.ops.first.name, 'Title Frame');
      expect(parsed.ops.first.svg, contains('<rect'));

      final resolved = resolveSvgThemeVars(
        '<svg viewBox="0 0 100 100"><circle cx="50" cy="50" r="20" fill="var(--accent)"/></svg>',
      );
      expect(resolved, isNot(contains('var(--accent)')));
      expect(resolved, contains(panelThemeHexMap()['accent']!));
    },
  );

  test(
    '1-folder VST bundle drop detects and installs code + 3D/image assets',
    () {
      final tmp = Directory.systemTemp.createTempSync(
        'motolii_vst_bundle_test_',
      );
      addTearDown(() => tmp.deleteSync(recursive: true));
      final bundle = Directory('${tmp.path}/PopBounce')..createSync();
      File('${bundle.path}/pop_bounce.js').writeAsStringSync('// effect');
      File('${bundle.path}/pop_bounce.ui.js').writeAsStringSync('// ui');
      File('${bundle.path}/mascot.glb').writeAsBytesSync(const [1, 2, 3, 4]);
      File('${bundle.path}/faceplate.png').writeAsBytesSync(const [5, 6, 7, 8]);

      expect(isMotoliiPackPath(bundle.path), isTrue);
      final own = Directory('${tmp.path}/own')..createSync();
      final res = importMotoliiPack(bundle.path, ownFolder: own.path);
      expect(res.kind, 'expression');
      expect(res.installedPaths.length, 4);
      expect(
        File('${own.path}/expressions/pop_bounce.ui.js').existsSync(),
        isTrue,
      );
      expect(File('${own.path}/expressions/mascot.glb').existsSync(), isTrue);
      expect(
        File('${own.path}/expressions/faceplate.png').existsSync(),
        isTrue,
      );
    },
  );

  test('createVismPanelStarter scaffolds runnable Vism panel + IDE IntelliSense and recognizes .vism', () {
    final tmp = Directory.systemTemp.createTempSync('motolii_vism_starter_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final own = '${tmp.path}/own';
    final made1 = createVismPanelStarter(
      ownFolder: own,
      shelvesFolder: '../shelves',
    );
    final made2 = createVismPanelStarter(
      ownFolder: own,
      shelvesFolder: '../shelves',
    );
    expect(made1.name, 'My Vism');
    expect(made2.name, 'My Vism 2');
    expect(File(made1.path).existsSync(), isTrue);
    expect(File(made1.path).readAsStringSync(), contains('ui.shader'));
    expect(File('$own/motolii-ui.d.ts').existsSync(), isTrue);
    expect(File('$own/motolii-host.d.ts').existsSync(), isTrue);
    final jsconfigText = File('$own/jsconfig.json').readAsStringSync();
    expect(jsconfigText, contains('motolii-ui.d.ts'));
    expect(jsconfigText, contains('motolii-host.d.ts'));
    expect(isMotoliiPackPath('/tmp/my_cool_fx.vism'), isTrue);
  });

  test('ui.image asset reads reject traversal, rooted paths, symlink escapes, and oversized files while caching valid reads', () {
    final root = Directory.systemTemp.createTempSync('motolii_rel_img_test_');
    addTearDown(() => root.deleteSync(recursive: true));

    final panelDir = Directory('${root.path}/panel')..createSync();
    final subDir = Directory('${panelDir.path}/assets')..createSync();
    final baseFile = File('${panelDir.path}/demo.ui.js')
      ..writeAsStringSync('// panel');
    final okPng = File('${subDir.path}/icon.png')
      ..writeAsBytesSync(const [137, 80, 78, 71, 13, 10, 26, 10]);
    final outsideSecret = File('${root.path}/secret.txt')
      ..writeAsStringSync('TOP_SECRET');
    final escapeLink = Link('${panelDir.path}/escape.png')
      ..createSync(outsideSecret.path);
    final bigFile = File('${panelDir.path}/big.png')
      ..writeAsBytesSync(List<int>.filled(64, 1));

    expect(okPng.existsSync(), isTrue);
    bindRelativePanelImageLoader(relativeImageProvider);
    final p1 = relativeImageProvider(baseFile.path, 'assets/icon.png');
    final p2 = relativeImageProvider(baseFile.path, 'assets/icon.png');
    expect(p1, isA<FileImage>());
    expect(identical(p1, p2), isTrue);

    const dataUri = 'data:image/png;base64,iVBORw0KGgo=';
    final mp1 = resolvePanelImageProvider(dataUri, baseFile.path);
    final mp2 = resolvePanelImageProvider(dataUri, baseFile.path);
    expect(mp1, isA<MemoryImage>());
    expect(identical(mp1, mp2), isTrue);

    for (final bad in [
      '../secret.txt',
      'assets/../../secret.txt',
      outsideSecret.path,
      '/etc/passwd',
      r'\Windows\win.ini',
      r'C:\Windows\win.ini',
      'C:secret.txt',
      escapeLink.path.split('/').last,
    ]) {
      expect(relativeImageProvider(baseFile.path, bad), isNull, reason: bad);
      expect(
        resolvePanelImageProvider(bad, baseFile.path),
        isNull,
        reason: bad,
      );
    }
    expect(relativeImageProvider('', 'assets/icon.png'), isNull);

    expect(
      relativeImageProvider(baseFile.path, 'big.png', maxBytes: 32),
      isNull,
    );
    expect(
      relativeImageProvider(
        baseFile.path,
        bigFile.path.split('/').last,
        maxBytes: 64,
      ),
      isA<FileImage>(),
    );
  });

  testWidgets(
    'Custom UI AST guards: empty sequencer, min > max, non-finite numbers, negative VU height, and aligned-first stack',
    (tester) async {
      final tree = PanelNode.fromJson({
        'type': 'column',
        'children': [
          {
            'type': 'sequencer',
            'id': 'empty_seq',
            'cols': double.nan,
            'activeStep': double.infinity,
            'steps': <Object>[],
          },
          {
            'type': 'knob',
            'id': 'rev_knob',
            'label': 'RevKnob',
            'value': double.nan,
            'min': 10.0,
            'max': 2.0,
            'size': double.infinity,
            'dec': double.nan,
          },
          {
            'type': 'fader',
            'id': 'rev_fader',
            'label': 'RevFader',
            'value': double.infinity,
            'min': 8.0,
            'max': 1.0,
            'height': double.negativeInfinity,
          },
          {
            'type': 'number',
            'id': 'rev_num',
            'label': 'RevNum',
            'value': 5.0,
            'min': 100.0,
            'max': 10.0,
            'dec': double.infinity,
          },
          {
            'type': 'xy',
            'id': 'rev_xy',
            'label': 'RevXY',
            'x': double.nan,
            'y': double.infinity,
            'min': 5.0,
            'max': -5.0,
          },
          {
            'type': 'vu',
            'label': 'NegVU',
            'value': double.nan,
            'right': double.infinity,
            'peak': double.negativeInfinity,
            'segments': double.nan,
            'horizontal': true,
            'height': -24.0,
          },
          {
            'type': 'stack',
            'children': [
              {'type': 'badge', 'text': 'AlignedFirst', 'align': 'topRight'},
              {'type': 'badge', 'text': 'Second', 'align': 'bottomLeft'},
            ],
          },
          {
            'type': 'canvas',
            'height': double.nan,
            'draw': [
              {
                'op': 'circle',
                'x': double.nan,
                'y': 0.5,
                'r': double.infinity,
                'fill': 'accent',
              },
              {'op': 'text', 'x': 0.5, 'y': 0.5, 'text': 'OK', 'fill': 'text'},
            ],
          },
        ],
      })!;

      tester.view.physicalSize = const Size(360, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        WidgetsApp(
          color: Grey.g07,
          debugShowCheckedModeBanner: false,
          pageRouteBuilder: <T>(settings, builder) =>
              PageRouteBuilder<T>(pageBuilder: (c, _, _) => builder(c)),
          home: ColoredBox(
            color: Grey.g10,
            child: ListView(
              padding: const EdgeInsets.all(8),
              children: [
                PanelTreeView(node: tree, onAction: (_, _, {live = false}) {}),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('RevKnob'), findsOneWidget);
      expect(find.text('RevFader'), findsOneWidget);
      expect(find.text('NegVU'), findsOneWidget);
      expect(find.text('AlignedFirst'), findsOneWidget);

      await tester.drag(
        find.byKey(const ValueKey('panel:knob:rev_knob')),
        const Offset(0, -20),
      );
      await tester.drag(
        find.byKey(const ValueKey('panel:fader:rev_fader')),
        const Offset(0, -20),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}
