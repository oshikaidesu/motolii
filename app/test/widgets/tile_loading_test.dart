import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/widgets/painting/app_glyphs.dart';
import 'package:motolii/widgets/primitives/tile_loading.dart';
import 'package:motolii/workspace/dock/common/empty_shelf.dart';

void main() {
  testWidgets('TileLoading settles cleanly in tests without hanging timers', (
    t,
  ) async {
    await t.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(
          width: 120,
          height: 68,
          child: TileLoading(glyph: AppGlyphs.video),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.byType(TileLoading), findsOneWidget);
  });

  testWidgets('EmptyShelf distinguishes loading, empty, and no search hits', (
    t,
  ) async {
    await t.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: Column(
          children: [
            EmptyShelf('', loading: true, said: 'Reading folder…'),
            EmptyShelf(''),
            EmptyShelf('blur'),
          ],
        ),
      ),
    );
    await t.pumpAndSettle();

    expect(find.text('Reading folder…'), findsOneWidget);
    expect(find.text('Empty'), findsOneWidget);
    expect(find.text('Nothing matches “”'), findsNothing);
    expect(find.byType(TileLoading), findsOneWidget);
  });
}
