// Tests typed WorkspaceController-owned DockControllers lifecycle and ShelfPane workspace switching.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/skin/layer_colors.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/workspace/dock/common/shelf_tags.dart';
import 'package:motolii/workspace/dock/dock_controllers.dart';
import 'package:motolii/workspace/dock/fonts/font_file.dart';
import 'package:motolii/workspace/dock/fonts/fonts_controller.dart';
import 'package:motolii/workspace/dock/shelf_pane.dart';
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';

class _ServiceA {}

class _ServiceB {}

class _TrackedReads extends ValueNotifier<int> {
  _TrackedReads(this.log) : super(0);
  final List<String> log;
  bool disposed = false;

  @override
  void dispose() {
    disposed = true;
    log.add('reads');
    super.dispose();
  }
}

class _TrackedFonts extends FontsController {
  _TrackedFonts(super.reads, super.tags, this.log);
  final List<String> log;

  @override
  void dispose() {
    log.add('fonts');
    super.dispose();
  }
}

void main() {
  test(
    'WorkspaceController.ownService disposes services in strict LIFO order',
    () {
      final log = <String>[];
      final ws = WorkspaceController();
      final a = ws.ownService<_ServiceA>(_ServiceA.new, (_) => log.add('A'));
      final b = ws.ownService<_ServiceB>(_ServiceB.new, (_) => log.add('B'));

      expect(
        ws.ownService<_ServiceA>(_ServiceA.new, (_) => log.add('A2')),
        same(a),
      );
      expect(
        ws.ownService<_ServiceB>(_ServiceB.new, (_) => log.add('B2')),
        same(b),
      );
      expect(log, isEmpty);

      ws.dispose();
      expect(log, ['B', 'A']);
    },
  );

  test('DockControllers disposes child controllers before shared reads notifier on ws.dispose', () {
    final log = <String>[];
    final ws = WorkspaceController();
    final reads = _TrackedReads(log);
    final fonts = _TrackedFonts(reads, ShelfTags(), log);
    final dock = DockControllers.seedForTest(ws, reads: reads, fonts: fonts);
    final colors = dock.colors;

    expect(DockControllers.of(ws), same(dock));
    expect(ws.view.containsKey('dock._refs'), isFalse);
    expect(ws.view.containsKey('dock.reads'), isFalse);
    expect(ws.view.containsKey('dock.Fonts.controller'), isFalse);

    ws.dispose();
    expect(dock.isDisposed, isTrue);
    expect(fonts.isDisposed, isTrue);
    expect(colors.isDisposed, isTrue);
    expect(reads.disposed, isTrue);
    expect(log, ['fonts', 'reads']);
  });

  testWidgets(
    'ShelfPane switches WorkspaceController without premature dispose and disposes cleanly with ws',
    (tester) async {
      final ws1 = WorkspaceController();
      final ws2 = WorkspaceController();
      addTearDown(ws1.dispose);
      addTearDown(ws2.dispose);
      ws1.view['dock.Fonts.search'] = 'serif';
      ws2.view['dock.Fonts.search'] = 'mono';
      final reads1 = ValueNotifier<int>(0);
      final reads2 = ValueNotifier<int>(0);
      final fonts1 = FontsController(reads1, ShelfTags())
        ..seedForTest(const [FontFile('Georgia', path: '/f/Georgia.ttf')]);
      final fonts2 = FontsController(reads2, ShelfTags())
        ..seedForTest(const [FontFile('Menlo', path: '/f/Menlo.ttf')]);
      DockControllers.seedForTest(ws1, reads: reads1, fonts: fonts1);
      DockControllers.seedForTest(ws2, reads: reads2, fonts: fonts2);

      var activeWs = ws1;
      late StateSetter switchWs;

      await tester.pumpWidget(
        WidgetsApp(
          color: Grey.g07,
          debugShowCheckedModeBanner: false,
          pageRouteBuilder: <T>(settings, builder) =>
              PageRouteBuilder<T>(pageBuilder: (c, _, _) => builder(c)),
          home: StatefulBuilder(
            builder: (_, setState) {
              switchWs = setState;
              return WorkspaceScope(
                ws: activeWs,
                child: const SizedBox(
                  width: 340,
                  height: 480,
                  child: ShelfPane('Fonts', 'Search fonts'),
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('serif'), findsOneWidget);

      // Switching workspaces keeps ws1's workspace-owned DockControllers alive until ws1.dispose().
      switchWs(() => activeWs = ws2);
      await tester.pumpAndSettle();
      expect(fonts1.isDisposed, isFalse);
      expect(find.text('mono'), findsOneWidget);

      ws1.dispose();
      expect(fonts1.isDisposed, isTrue);

      reads2.value++;
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  test('Layer.tone uses per-layer label index independent of global state', () {
    final a = Layer(1, 'A', LayerKind.shape, 0, 60, const [], label: 2);
    final b = Layer(1, 'B', LayerKind.shape, 0, 60, const [], label: 9);
    final def = Layer(1, 'D', LayerKind.shape, 0, 60, const []);

    expect(a.tone, labelColor(2));
    expect(b.tone, labelColor(9));
    expect(def.tone, labelColor(5));
    expect(a.same(b), isFalse);
  });
}
