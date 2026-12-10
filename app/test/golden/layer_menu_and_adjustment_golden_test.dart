// Golden: Create > Layers tiles (Before vs After Adjustment icon) and real Layer right-click menu.
// Run with:
//   flutter test --no-pub --dart-define=MOTOLII_RUN_EVERY_TEST=yes --update-goldens test/golden/layer_menu_and_adjustment_golden_test.dart
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/widgets/overlays/context_menu.dart';
import 'package:motolii/workspace/commands/layer_menu.dart';
import 'package:motolii/workspace/dock/create/built_in_tiles.dart';
import 'package:motolii/workspace/dock/common/shelf_looks.dart';
import 'package:motolii/workspace/dock/common/shelf_tile.dart';
import 'package:motolii/workspace/state/media/shelf_reads.dart' show ShelfItem;
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';

import '../main_tests_only.dart';

void main() {
  if (skipUnlessEveryTest()) return;

  testWidgets('layer context menu and adjustment tile contact sheet', (
    tester,
  ) async {
    final ws = WorkspaceController();
    addTearDown(ws.dispose);
    final shape = Layer(1, 'Torus Glass', LayerKind.shape, 0, 120, const []);
    ws.select(shape.id);

    final look = shelfLooks['Create']!;
    final layersGroup = builtInGroups.firstWhere((g) => g.$1 == 'Layers').$2;
    const tileW = 112.0;
    final tileH = tileW / look.aspect + Shape.z(ShelfTile.bar);
    final menuCtrl = MenuController();

    tester.view.physicalSize = const Size(520, 575);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    late List<ContextMenuItem> menuItems;

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: WorkspaceScope(
          ws: ws,
          child: ColoredBox(
            color: WindowTokens.body,
            child: Overlay(
              initialEntries: [
                OverlayEntry(
                  builder: (context) {
                    menuItems = layerContextMenu(context, ws, shape);
                    return Padding(
                      padding: EdgeInsets.all(Shape.s(14)),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _heading(
                            'Create > Layers — After (distinct Adjustment icon)',
                          ),
                          Wrap(
                            spacing: WindowTokens.gutter * 3,
                            children: [
                              for (final t in layersGroup)
                                SizedBox(
                                  width: tileW,
                                  height: tileH,
                                  child: ShelfTile(
                                    ShelfItem(t.name, t.name),
                                    look,
                                    art: (_) => Center(
                                      child: Glyph(
                                        t.g,
                                        size: Shape.z(22),
                                        color: t.hue,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          SizedBox(height: Shape.s(16)),
                          _heading(
                            'Layer right-click menu (Group / Group and Mask / Save to My Elements)',
                          ),
                          MenuHost(
                            controller: menuCtrl,
                            items: menuItems,
                            width: 240,
                            child: const SizedBox(width: 240, height: 1),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    menuCtrl.open();
    await tester.pumpAndSettle();

    await expectLater(
      find.byType(ColoredBox).first,
      matchesGoldenFile('goldens/layer_menu_and_adjustment.png'),
    );
  });
}

Widget _heading(String text) => Padding(
  padding: EdgeInsets.only(bottom: Shape.s(6)),
  child: Text(text, style: TextStyles.label(Grey.g63)),
);
