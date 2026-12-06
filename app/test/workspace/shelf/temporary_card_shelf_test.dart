import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/bridge/engine_paths.dart' show motoliiOwn;
import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart' show Kind;
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/values_card.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/storage/reveal_in_finder.dart'
    show revealCommandFor, revealLabelForOs;
import 'package:motolii/storage/shelf/shelf_disk.dart' show pruneTileCache;
import 'package:motolii/workspace/state/media/shelf_items.dart'
    show shelfBucketForCode, shelfLabelForBucket;
import 'package:motolii/workspace/state/extensions/tiles/effect_code_cards.dart'
    show isAgentCodeFile, isTemporaryCodeFile;

void main() {
  test(
    'isTemporaryCodeFile and isAgentCodeFile classify temp vs shelf paths',
    () {
      final agentPath = '$motoliiOwn/programs/agent/abc/hud.js';
      final fxTemp = '$motoliiOwn/programs/fx/abc/glow.wgsl';
      final shelfEffect = '$motoliiOwn/effects/Glow.wgsl';
      final shelfCode = '$motoliiOwn/programs/HUD.js';

      expect(isTemporaryCodeFile(agentPath), isTrue);
      expect(isAgentCodeFile(agentPath), isTrue);
      expect(isTemporaryCodeFile(fxTemp), isTrue);
      expect(isAgentCodeFile(fxTemp), isFalse);
      expect(isTemporaryCodeFile(shelfEffect), isFalse);
      expect(isTemporaryCodeFile(shelfCode), isFalse);
    },
  );

  test(
    'shelfBucketForCode routes shaders, expressions, and standalone sketches',
    () {
      expect(
        shelfBucketForCode('/tmp/a.wgsl', '@fragment fn main() {}'),
        'effects',
      );
      expect(shelfBucketForCode('/tmp/a.fs', 'void main() {}'), 'effects');
      expect(
        shelfBucketForCode(
          '/tmp/a.js',
          'function each(i, n, t, k) { return {}; }',
        ),
        'expressions',
      );
      expect(
        shelfBucketForCode('/tmp/a.css', '.group { display: flex; }'),
        'expressions',
      );
      expect(
        shelfBucketForCode(
          '/tmp/hud.js',
          'function setup() { createCanvas(1920, 1080); }',
        ),
        'code',
      );
      expect(shelfLabelForBucket('effects'), 'Effects');
      expect(shelfLabelForBucket('expressions'), 'Create · Expression');
      expect(shelfLabelForBucket('code'), 'Create · Code');
    },
  );

  test(
    'pruneTileCache removes legacy prefixes and preserves active caches',
    () {
      final tmp = Directory.systemTemp.createTempSync('motolii_prune_test');
      addTearDown(() => tmp.deleteSync(recursive: true));
      File('${tmp.path}/copies_abc.png').writeAsStringSync('old');
      File('${tmp.path}/program24_xyz.png').writeAsStringSync('old');
      File('${tmp.path}/copies4_keep.png').writeAsStringSync('new');
      File('${tmp.path}/program16_keep.png').writeAsStringSync('new');

      final removed = pruneTileCache(
        tmp.path,
        legacyPrefixes: const ['copies_', 'program24_'],
      );
      expect(removed, 2);
      expect(File('${tmp.path}/copies_abc.png').existsSync(), isFalse);
      expect(File('${tmp.path}/program24_xyz.png').existsSync(), isFalse);
      expect(File('${tmp.path}/copies4_keep.png').existsSync(), isTrue);
      expect(File('${tmp.path}/program16_keep.png').existsSync(), isTrue);
    },
  );

  test(
    'revealCommandFor and revealLabelForOs handle macOS, Windows, and Linux',
    () {
      expect(revealLabelForOs('macos'), 'Show in Finder');
      expect(revealLabelForOs('windows'), 'Show in Explorer');
      expect(revealLabelForOs('linux'), 'Show in Files');

      void check(
        String path, {
        required String os,
        bool isDirectory = false,
        required String exe,
        required List<String> args,
      }) {
        final (gotExe, gotArgs) = revealCommandFor(
          path,
          os: os,
          isDirectory: isDirectory,
        );
        expect(gotExe, exe);
        expect(gotArgs, args);
      }

      check(
        '/tmp/a/b.mat',
        os: 'macos',
        exe: 'open',
        args: ['-R', '/tmp/a/b.mat'],
      );
      check(
        '/tmp/a',
        os: 'macos',
        isDirectory: true,
        exe: 'open',
        args: ['/tmp/a'],
      );
      check(
        'C:/art/a.mat',
        os: 'windows',
        exe: 'explorer',
        args: [r'/select,C:\art\a.mat'],
      );
      check(
        'C:/art',
        os: 'windows',
        isDirectory: true,
        exe: 'explorer',
        args: [r'C:\art'],
      );
      check('/home/u/a.mat', os: 'linux', exe: 'xdg-open', args: ['/home/u']);
      check(
        '/home/u/dir',
        os: 'linux',
        isDirectory: true,
        exe: 'xdg-open',
        args: ['/home/u/dir'],
      );
    },
  );

  testWidgets(
    'ValuesCard shows AI badge and save-to-shelf bar when temporary',
    (tester) async {
      String? savedName;
      final card = CardDeclaration(
        'HUD',
        'struct Params {\n  /// @label(Ring) @range(0, 1) @default(0.5)\n  js_ring: f32,\n}',
        toneOf: () => InspectorSkin.toneLayer,
      );
      final doc = InspectorValues(Kind.shape, cards: [card])
        ..layer = InspectedLayer(
          kind: Kind.shape,
          cards: [card],
          movable: const ['HUD'],
        )
        ..actions = CardActions(
          cardTemporary: (title, names) => (
            isAgent: true,
            suggestedName: 'HUD',
            shelfLabel: 'Create · Code',
            saveToShelf: (name) {
              savedName = name;
              return '';
            },
          ),
        );
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: InspectorScope(doc: doc, tick: 0, child: ValuesCard(card)),
        ),
      );
      expect(find.text('AI'), findsOneWidget);
      final saveBtn = find.byKey(const ValueKey('card-save-shelf:HUD'));
      expect(saveBtn, findsOneWidget);
      await tester.tap(saveBtn);
      await tester.pumpAndSettle();
      expect(find.text('Save to Create · Code'), findsOneWidget);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(savedName, 'HUD');
    },
  );
}
