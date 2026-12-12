import 'dart:io';

import 'package:docking/docking.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/storage/project/window_settings.dart' show WindowFile;
import 'package:motolii/workspace/state/window/pane.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/window/pane_layout_engine.dart';
import 'package:motolii/workspace/window/panes.dart';

DockingItem _stubItem(String id, {double? weight}) => DockingItem(
  id: id,
  name: id,
  weight: weight,
  widget: const SizedBox.shrink(),
);

void main() {
  test('PreservingDockingLayout preserves split weights across drag moves, splits, and closes with single notify', () {
    var notifies = 0;
    var mutations = 0;
    final layout = PreservingDockingLayout(
      root: DockingRow([
        DockingTabs([_stubItem('Media'), _stubItem('Effects')], weight: 0.2),
        DockingTabs([_stubItem('Stage'), _stubItem('Camera')], weight: 0.55),
        DockingTabs([_stubItem('Inspector'), _stubItem('Agent')], weight: 0.25),
      ]),
      onStructureMutated: () => mutations++,
    );
    layout.addListener(() => notifies++);

    // 1. Move tab between strips: all 3 column weights stay intact, 1 notify.
    final effects = layout.findDockingItem('Effects')!;
    final stageTabs = layout.findDockingTabsWithItem('Stage')!;
    layout.moveItem(
      draggedItem: effects,
      targetArea: stageTabs,
      dropIndex: stageTabs.childrenCount,
    );
    expect(notifies, 1);
    expect(mutations, 1);
    final row1 = layout.root as DockingRow;
    expect(row1.childrenCount, 3);
    expect(row1.childAt(0).weight, closeTo(0.2, 1e-4));
    expect(row1.childAt(1).weight, closeTo(0.55, 1e-4));
    expect(row1.childAt(2).weight, closeTo(0.25, 1e-4));

    // 2. Remove the lone remaining item ('Media') in column 0: remaining two
    // columns keep their 0.55 : 0.25 relative proportion (0.6875 : 0.3125),
    // instead of snapping back to 0.5 : 0.5.
    final media = layout.findDockingItem('Media')!;
    layout.removeItem(item: media);
    expect(notifies, 2);
    final row2 = layout.root as DockingRow;
    expect(row2.childrenCount, 2);
    expect(row2.childAt(0).weight, closeTo(0.55 / 0.80, 1e-4));
    expect(row2.childAt(1).weight, closeTo(0.25 / 0.80, 1e-4));

    // 3. Split a tab back onto the right side of the row: surviving columns
    // keep their relative ratio while the new column gets a bounded share.
    final agent = layout.findDockingItem('Agent')!;
    layout.moveItem(
      draggedItem: agent,
      targetArea: row2.childAt(1) as DropArea,
      dropPosition: DropPosition.right,
    );
    final row3 = layout.root as DockingRow;
    expect(row3.childrenCount, 3);
    final w0 = row3.childAt(0).weight!;
    final w1 = row3.childAt(1).weight!;
    final w2 = row3.childAt(2).weight!;
    expect(w0 + w1 + w2, closeTo(1.0, 1e-4));
    expect(w0 / w1, closeTo(0.55 / 0.25, 1e-3));
    expect(w2, greaterThan(0.14));

    layout.dispose();
  });

  testWidgets(
    'Panes isolates pane bodies from WorkspaceAspect.view updates and window resizes',
    (tester) async {
      final ws = WorkspaceController();
      addTearDown(ws.dispose);

      var stageBuilds = 0;
      var inspectorBuilds = 0;
      final panes = [
        Pane(
          'Stage',
          null,
          () => Builder(
            builder: (_) {
              stageBuilds++;
              return const Center(child: Text('STAGE'));
            },
          ),
          at: PaneStrip.stage,
        ),
        Pane(
          'Inspector',
          null,
          () => Builder(
            builder: (_) {
              inspectorBuilds++;
              return const Center(child: Text('INSPECTOR'));
            },
          ),
          at: PaneStrip.inspector,
        ),
      ];

      tester.view.physicalSize = const Size(1100, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        WidgetsApp(
          color: Grey.g07,
          debugShowCheckedModeBanner: false,
          pageRouteBuilder: <T>(settings, builder) =>
              PageRouteBuilder<T>(pageBuilder: (c, _, _) => builder(c)),
          home: WorkspaceScope(
            ws: ws,
            child: Panes(
              panes: panes,
              workspaces: {
                'Standard': (
                  (strip) => DockingRow([
                    strip(PaneStrip.stage),
                    strip(PaneStrip.inspector, size: 300),
                  ]),
                  const [],
                ),
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final initialStage = stageBuilds;
      final initialInspector = inspectorBuilds;

      // Rapid view state changes (zoom, fold, grid) must NOT rebuild pane bodies.
      ws.setView('stage.zoom', 2.5);
      ws.setView('fold.Transform', true);
      ws.setView('stage.grid', true);
      await tester.pump();
      expect(stageBuilds, initialStage);
      expect(inspectorBuilds, initialInspector);

      // Resizing the window updates PaneWidthObserver without re-invoking p.build().
      tester.view.physicalSize = const Size(920, 700);
      await tester.pumpAndSettle();
      expect(stageBuilds, initialStage);
      expect(inspectorBuilds, initialInspector);
    },
  );

  testWidgets(
    'Panes persists custom layout across remounts and clears persisted layout on resetLayout',
    (tester) async {
      final tmp = Directory.systemTemp.createTempSync('motolii_panes_persist_');
      final prevFile = WindowFile.fileForTest;
      WindowFile.fileForTest = File('${tmp.path}/window.xml');
      WindowFile.resetCacheForTest();
      addTearDown(() {
        WindowFile.fileForTest = prevFile;
        WindowFile.resetCacheForTest();
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });

      final ws = WorkspaceController();
      addTearDown(ws.dispose);
      final panes = [
        Pane(
          'Stage',
          null,
          () => const Center(child: Text('STAGE')),
          at: PaneStrip.stage,
        ),
        Pane(
          'Inspector',
          null,
          () => const Center(child: Text('INSPECTOR')),
          at: PaneStrip.inspector,
        ),
        Pane(
          'Agent',
          null,
          () => const Center(child: Text('AGENT')),
          at: PaneStrip.inspector,
        ),
      ];

      Widget buildApp(Key key) => WidgetsApp(
        color: Grey.g07,
        debugShowCheckedModeBanner: false,
        pageRouteBuilder: <T>(settings, builder) =>
            PageRouteBuilder<T>(pageBuilder: (c, _, _) => builder(c)),
        home: WorkspaceScope(
          ws: ws,
          child: Panes(
            key: key,
            panes: panes,
            persist: true,
            workspaces: {
              'Standard': (
                (strip) => DockingRow([
                  strip(PaneStrip.stage),
                  strip(PaneStrip.inspector, size: 300),
                ]),
                const [],
              ),
            },
          ),
        ),
      );

      tester.view.physicalSize = const Size(1100, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(buildApp(const ValueKey('mount-1')));
      await tester.pumpAndSettle();
      expect(ws.openTabs, containsAll(['Stage', 'Inspector', 'Agent']));

      // Close 'Agent' via its tab close button.
      final docking = tester.widget<Docking>(find.byType(Docking));
      final agent = docking.layout!.findDockingItem('Agent')!;
      docking.itemCloseInterceptor!(agent);
      // Advance past the 350ms persist debounce.
      await tester.pump(const Duration(milliseconds: 450));
      expect(WindowFile.get('WorkspaceLayout_Standard'), isNotNull);
      expect(ws.openTabs.contains('Agent'), isFalse);

      // Remount Panes fresh (simulating app restart): 'Agent' stays closed.
      await tester.pumpWidget(buildApp(const ValueKey('mount-2')));
      await tester.pumpAndSettle();
      expect(ws.openTabs.contains('Agent'), isFalse);

      // Reset layout restores 'Agent' and clears the saved WindowFile entry.
      ws.resetLayout();
      await tester.pumpAndSettle();
      expect(WindowFile.get('WorkspaceLayout_Standard'), isNull);
      expect(ws.openTabs.contains('Agent'), isTrue);
    },
  );
}
