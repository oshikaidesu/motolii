// Pure-Dart tests for typed WorkspaceController-owned DockControllers lifecycle and Layer.tone isolation.
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/bridge/motolii.dart';
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/skin/layer_colors.dart';
import 'package:motolii/storage/shelf/shelf_tags.dart';
import 'package:motolii/workspace/dock/dock_controllers.dart';
import 'package:motolii/workspace/dock/fonts/fonts_controller.dart';
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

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

class _LabelEngine extends Motolii {
  _LabelEngine(String labelWord) : super.forTest() {
    put({
      'document': {
        'layers': [7],
        'seconds': 2,
        'size': [1920, 1080],
        'fits': true,
        'marks': '',
        'work': [0, 2],
        'changes': '',
      },
      'layer': {
        '0': {
          'value': {'frame_rate': 60, 'bpm': 0},
        },
        '7': {
          'word': {
            'kind': 'shape',
            'name': 'Layer 7',
            'shape': 'rect',
            'fill': 'ffffff',
            'label': labelWord,
          },
          'words': {'label': 'none red blue green'},
          'value': {'start': 0, 'parent': 0, 'visible': 1},
          'values': 'start parent visible',
          'moving': '',
          'lasts': 2,
          'keys': <double>[],
          'keyTimes': <String, dynamic>{},
          'keyValues': <String, dynamic>{},
          'keyEasings': <String, dynamic>{},
        },
      },
    });
  }

  @override
  Set<String> get shaping => const {};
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

  test('Layer.tone uses per-layer label index independent of global state', () {
    final a = Layer(1, 'A', LayerKind.shape, 0, 60, const [], label: 2);
    final b = Layer(1, 'B', LayerKind.shape, 0, 60, const [], label: 9);
    final def = Layer(1, 'D', LayerKind.shape, 0, 60, const []);

    expect(a.tone, labelColor(2));
    expect(b.tone, labelColor(9));
    expect(def.tone, labelColor(5));
    expect(a.same(b), isFalse);
  });

  test('Layer.tone with label: null never leaks custom label color from another active WorkspaceController', () {
    final ws1 = WorkspaceController();
    final ws2 = WorkspaceController();
    addTearDown(ws1.dispose);
    addTearDown(ws2.dispose);

    ws1.join(_LabelEngine('none'));
    ws2.join(_LabelEngine('blue'));

    final ws1Layer = ws1.layers.single;
    final ws2Layer = ws2.layers.single;
    final defaultColorForId7 = labelColor((7 * 5) % 16);

    expect(ws1Layer.id, 7);
    expect(ws1Layer.label, isNull);
    expect(ws2.labelColors[7], 1);
    expect(chosenLabelColors[7], 1);
    expect(ws2Layer.tone, labelColor(1));
    expect(ws1Layer.tone, defaultColorForId7);
    expect(ws1Layer.tone, isNot(labelColor(1)));
  });
}
