// Verifies right-click menu parity (Group, Group and Mask, Save to My Elements,
// Add Adjustment Layer) and distinct Adjustment icon in Create shelf.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/widgets/app_glyphs.dart';
import 'package:motolii/widgets/context_menu.dart';
import 'package:motolii/workspace/commands/keymap.dart' show commandTitle;
import 'package:motolii/workspace/commands/layer_menu.dart';
import 'package:motolii/workspace/dock/create/built_in_tiles.dart';
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';

void main() {
  testWidgets(
    'layerContextMenu includes Group, Group and Mask, Save to My Elements',
    (tester) async {
      final ws = WorkspaceController();
      addTearDown(ws.dispose);
      final shape = Layer(1, 'Torus', LayerKind.shape, 0, 120, const []);
      final group = Layer(2, 'Group', LayerKind.group, 0, 120, const []);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: WorkspaceScope(ws: ws, child: const SizedBox.shrink()),
        ),
      );
      final context = tester.element(find.byType(SizedBox));
      final shapeItems = layerContextMenu(context, ws, shape);
      final groupItems = layerContextMenu(context, ws, group);
      final emptyItems = emptyContextMenu(context, ws);

      final shapeLabels = [for (final it in shapeItems) it.label];
      expect(
        shapeLabels,
        containsAll([
          'Duplicate',
          'Group',
          'Group and Mask',
          'Save to My Elements',
        ]),
      );
      expect(shapeLabels, isNot(contains('Ungroup')));

      final groupLabels = [for (final it in groupItems) it.label];
      expect(groupLabels, contains('Ungroup'));

      final emptyLabels = [for (final it in emptyItems) it.label];
      expect(emptyLabels.first, 'Add Adjustment Layer');
      expect(commandTitle('thing.addAdjustment'), 'Add Adjustment Layer');
    },
  );

  test('Adjustment tile uses a distinct glyph from Null', () {
    final layers = builtInGroups.firstWhere((g) => g.$1 == 'Layers').$2;
    final nullTile = layers.firstWhere((t) => t.name == 'Null');
    final adjTile = layers.firstWhere((t) => t.name == 'Adjustment');
    expect(nullTile.g, AppGlyphs.nullObj);
    expect(adjTile.g, AppGlyphs.adjustment);
    expect(adjTile.g, isNot(nullTile.g));
  });
}
