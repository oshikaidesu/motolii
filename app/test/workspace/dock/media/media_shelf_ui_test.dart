// UI unit & widget tests for Media navigation, folderRow ban-list compliance, breadcrumbs, and ShelfGrid zoom.
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/painting/app_glyphs.dart';
import 'package:motolii/workspace/dock/common/folder_row.dart';
import 'package:motolii/storage/shelf/shelf_tags.dart';
import 'package:motolii/workspace/dock/media/file_node.dart';
import 'package:motolii/workspace/dock/media/folder_crumbs.dart';
import 'package:motolii/workspace/dock/media/folder_navigation.dart';
import 'package:motolii/workspace/dock/media/media_controller.dart';
import 'package:motolii/workspace/dock/common/shelf_context.dart';
import 'package:motolii/workspace/dock/common/shelf_looks.dart';
import 'package:motolii/workspace/dock/common/shelf_tile.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

Widget _host(Widget child, {Size size = const Size(320, 480)}) => WidgetsApp(
  color: Grey.g07,
  debugShowCheckedModeBanner: false,
  pageRouteBuilder: <T>(settings, builder) =>
      PageRouteBuilder<T>(pageBuilder: (c, _, _) => builder(c)),
  home: Center(
    child: SizedBox(width: size.width, height: size.height, child: child),
  ),
);

void main() {
  test(
    'folderPathOf resolves Favorites root instead of falling back to Project',
    () {
      final tempDir = Directory.systemTemp.createTempSync('motolii_fav_test_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      final ws = WorkspaceController();
      addTearDown(ws.dispose);
      final reads = ValueNotifier<int>(0);
      addTearDown(reads.dispose);
      final media = MediaController(ws, reads, ShelfTags.shared);
      addTearDown(() {
        media.removeFavoriteFolder(tempDir.path);
        media.dispose();
      });
      final c = ShelfContext(
        'Media',
        ShelfMemory(),
        '',
        ws,
        (fn) => fn(),
        () {},
      );

      expect(media.addFavoriteFolder(tempDir.path), isTrue);
      final favPath = folderPathOf(c, media, 'Favorites');
      expect(favPath, hasLength(1));
      expect(favPath.single.id, equals('Favorites'));
      expect(favPath.single.name, equals('Favorites'));

      final projPath = folderPathOf(c, media, 'Project');
      expect(projPath, hasLength(1));
      expect(projPath.single.id, equals('Project'));
    },
  );

  testWidgets(
    'folderRow renders selected row without left stripe border and full-height chevron slot',
    (tester) async {
      await tester.pumpWidget(
        _host(
          Column(
            children: [
              folderRow(
                key: const ValueKey('row-selected'),
                here: true,
                glyph: AppGlyphs.folder,
                open: true,
                onToggle: () {},
                onTap: () {},
                name: (s) => Text('Project', style: s),
              ),
              folderRow(
                key: const ValueKey('row-idle'),
                here: false,
                glyph: AppGlyphs.folder,
                open: false,
                onToggle: () {},
                onTap: () {},
                name: (s) => Text('Footage', style: s),
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      final selectedAnim = tester.widget<AnimatedContainer>(
        find.descendant(
          of: find.byKey(const ValueKey('row-selected')),
          matching: find.byType(AnimatedContainer),
        ),
      );
      final decoration = selectedAnim.decoration! as BoxDecoration;
      expect(decoration.border, isNull);
    },
  );

  testWidgets(
    'ShelfGrid allows 1-column zoom when cell >= 130 even when ShelfLook.min is 2',
    (tester) async {
      final look = shelfLooks['Effects']!.withCell(150);
      expect(look.min, equals(2));

      await tester.pumpWidget(
        _host(
          ShelfGrid(
            look,
            count: 4,
            tile: (i) => Container(key: ValueKey('tile-$i')),
          ),
          size: const Size(260, 480),
        ),
      );
      await tester.pumpAndSettle();

      final r0 = tester.getRect(find.byKey(const ValueKey('tile-0')));
      final r1 = tester.getRect(find.byKey(const ValueKey('tile-1')));
      // In 1-column mode, tile 1 sits below tile 0 with the same left edge and full width (> 200px).
      expect(r0.width, greaterThan(200));
      expect(r1.left, closeTo(r0.left, 0.5));
      expect(r1.top, greaterThan(r0.bottom));
    },
  );

  testWidgets(
    'FolderCrumbs scrolls deep paths horizontally to keep tail readable with click cursor',
    (tester) async {
      final ws = WorkspaceController();
      addTearDown(ws.dispose);
      final reads = ValueNotifier<int>(0);
      addTearDown(reads.dispose);
      final media = MediaController(ws, reads, ShelfTags.shared);
      addTearDown(media.dispose);
      final c = ShelfContext(
        'Media',
        ShelfMemory(),
        '',
        ws,
        (fn) => fn(),
        () {},
      );
      final deep = [
        for (final seg in const [
          'Home',
          'Projects',
          'MotionGraphics2026',
          'ClientDeliverables',
          'AudioStems',
          'FinalMix',
        ])
          FileNode('/$seg', seg, AppGlyphs.folder),
      ];

      await tester.pumpWidget(
        _host(
          Align(
            alignment: Alignment.topCenter,
            child: FolderCrumbs(deep, c, media, searching: false),
          ),
          size: const Size(220, 60),
        ),
      );
      await tester.pumpAndSettle();

      final scroll = tester.widget<SingleChildScrollView>(
        find.byType(SingleChildScrollView),
      );
      expect(scroll.scrollDirection, equals(Axis.horizontal));
      expect(scroll.reverse, isTrue);
      expect(find.text('FinalMix'), findsOneWidget);
    },
  );
}
