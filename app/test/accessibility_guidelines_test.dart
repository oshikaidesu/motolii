// External requirement: Flutter's own accessibility guidelines (docs.flutter.dev/ui/accessibility/accessibility-testing)
// applied to the app's real window (Workspace on a new document, the engine library loaded through FFI).
// Expected values live in flutter_test, not here. Failures are information about the UI; do not edit the UI to pass.
// Skipped where engine/out/libmotolii.dylib (.dll on Windows) is not built (engine/edit.sh).
//   cd app && flutter test --no-pub --dart-define=MOTOLII_RUN_A11Y=yes test/accessibility_guidelines_test.dart
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/bridge/engine_paths.dart'
    show motoliiDir, libraryExtension;
import 'package:motolii/skin/theme.dart' show ColorTheme;
import 'package:motolii/workspace/shelf/create_preview.dart' show RecipeMotions;
import 'package:motolii/workspace/dock/fonts/fonts_controller.dart'
    show fontRecentAt;
import 'package:motolii/workspace/dock/colors/saved_colors.dart' show colorsAt;
import 'package:motolii/workspace/dock/map/shelf_map.dart' show shelfMapsAt;
import 'package:motolii/workspace/dock/common/shelf_tags.dart' show ShelfTags;
import 'package:motolii/workspace/tool_panel/ease/ease_shelf.dart'
    show easeKeptAt;
import 'package:motolii/workspace/state/tiles/effect_decks_store.dart'
    show dockStarsAt, effectDecksAt, effectRecentAt;
import 'package:motolii/workspace/timeline/timeline.dart' show TimelinePane;
import 'package:motolii/workspace/workspace.dart'
    show Workspace, WorkspaceState;
import 'package:motolii/workspace/state/window_zoom.dart' show WindowZoom;

final _built = File('$motoliiDir/out/libmotolii.$libraryExtension')
    .existsSync();
// Opens the real engine (~70s); opt in so everyday `flutter test` stays fast.
const _enabled =
    String.fromEnvironment('MOTOLII_RUN_A11Y') == 'yes' ||
    String.fromEnvironment('MOTOLII_RUN_EVERY_TEST') == 'yes';
final _skip = !_built || !_enabled;

File _tmp(String name) =>
    File('${Directory.systemTemp.createTempSync(name).path}/$name.json');

Future<void> _open(WidgetTester t) async {
  const size = Size(1600, 960);
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('motolii/stage'),
    (_) async => -1,
  );
  t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.menu,
    (_) async => null,
  );
  // (the maker's own kept state is left alone: every store points at a temp file)
  colorsAt(_tmp('colors').path);
  effectDecksAt(_tmp('decks').path);
  effectRecentAt(_tmp('recent').path);
  easeKeptAt(_tmp('kept').path);
  shelfMapsAt(Directory.systemTemp.createTempSync('maps'));
  ShelfTags.latchedAt(_tmp('latched').path);
  dockStarsAt(_tmp('stars').path);
  fontRecentAt(_tmp('fonts'));
  ColorTheme.at = '${Directory.systemTemp.path}/motolii_test_no_theme.xml';
  WindowZoom.set(1, keep: false);
  final doc =
      '${Directory.systemTemp.createTempSync('a11y').path}/a11y.motolii';
  await t.pumpWidget(
    WidgetsApp(
      color: const Color(0xFF000000),
      builder: (c, _) => Workspace(document: doc),
    ),
  );
  // Close the home screen (shown on every startup since UAT 94) before the
  // pump loop — the overlay's layout in the test viewport throws overflow.
  // ignore: invalid_use_of_protected_member
  t.state<WorkspaceState>(find.byType(Workspace)).home = false;
  for (
    var i = 0;
    i < 1500 && find.byType(TimelinePane).evaluate().isEmpty;
    i++
  ) {
    // (the engine answers in real time)
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await t.pump();
  }
  await t.pumpAndSettle();
}

void main() {
  final guidelines = <String, AccessibilityGuideline>{
    // Mobile tap-target sizes (48×48 Android, 44×44 iOS) do not apply to a desktop app.
    'labeledTapTargetGuideline': labeledTapTargetGuideline,
    'textContrastGuideline': textContrastGuideline,
  };
  for (final MapEntry(key: name, value: guideline) in guidelines.entries) {
    testWidgets('the real window meets $name', (t) async {
      final SemanticsHandle semantics = t.ensureSemantics();
      addTearDown(() async {
        semantics.dispose();
        await t.runAsync(RecipeMotions.stop);
        await t.pumpWidget(const SizedBox());
        t.view.reset();
      });
      await _open(t);
      expect(
        find.byType(TimelinePane),
        findsOneWidget,
        reason: 'the real window opened',
      );
      t.takeException(); // (a layout overflow on opening is its own test below, not counted against each guideline)
      await expectLater(t, meetsGuideline(guideline));
      t.takeException();
    }, skip: _skip);
  }
  testWidgets(
    'the real window opens without a framework exception (layout overflow etc.)',
    (t) async {
      addTearDown(() async {
        await t.runAsync(RecipeMotions.stop);
        await t.pumpWidget(const SizedBox());
        t.view.reset();
      });
      await _open(t);
      expect(t.takeException(), isNull);
    },
    skip: _skip,
  );
}
