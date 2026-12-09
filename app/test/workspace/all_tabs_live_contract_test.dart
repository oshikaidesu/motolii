// Cross-tab & Vism live editing contract tests:
// Every interactive tab and user-authored Vism UI must route live drags through
// WorkspaceController.live (DocHeld) with zero direct SQLite `set`/`say` writes,
// propagate multi-selected peers automatically, commit as a single undo step on
// release, and roll back cleanly on Escape cancel.
import 'dart:convert';
import 'dart:ffi' hide Size;
import 'dart:typed_data';
import 'dart:ui' show Color, Offset, PointerDeviceKind, Rect, Size;

import 'package:ffi/ffi.dart' show StringUtf8Pointer, Utf8, Utf8Pointer, using;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/bridge/motolii.dart';
import 'package:motolii/bridge/motolii_bindings.dart' as c;
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/inspector/card_declaration.dart' show CardDeclaration;
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_sync.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/widgets/custom_ui/panel_node.dart'
    show PanelOp, parseCardUiRenderResponse, parsePanelRenderResponse;
import 'package:motolii/workspace/inspector_feed/custom_card_body.dart'
    show CardCustomUi, CardParamNames, CustomCardBody, buildCardCustomUiContext;
import 'package:motolii/workspace/stage/stage_context.dart';
import 'package:motolii/workspace/stage/stage_drag.dart';
import 'package:motolii/workspace/stage/stage_tool.dart';
import 'package:motolii/workspace/stage/stage_viewport.dart';
import 'package:motolii/workspace/state/stage/art_scene.dart';
import 'package:motolii/workspace/state/extensions/custom_panel/custom_panel_service.dart';
import 'package:motolii/workspace/state/inspector/inspector_actions.dart'
    show putDownValue;
import 'package:motolii/workspace/state/inspector/inspector_values_service.dart'
    show writeNumbers, writeWords;
import 'package:motolii/workspace/state/layers/layer_edits.dart'
    show moveLayerBy;
import 'package:motolii/workspace/state/timeline/timeline_service.dart'
    show shiftLayersBy;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/timeline_selection.dart'
    show applyLayerSelection;

import '../inspector/wgsl_card_fixture.dart' show wgslCard;

typedef _LaterCall = ({
  String call,
  int layer,
  String name,
  String word,
  double number,
});

typedef _DragUpdateCall = ({String by, double a, double b});

class _SpyBindings implements c.MotoliiBindings {
  final laterCalls = <_LaterCall>[];
  final dragUpdates = <_DragUpdateCall>[];
  int _tickets = 0;

  void clear() {
    laterCalls.clear();
    dragUpdates.clear();
  }

  @override
  // ignore: non_constant_identifier_names
  int motolii_rate(Pointer<c.Motolii> m) => 60;

  @override
  // ignore: non_constant_identifier_names
  int motolii_later(
    Pointer<c.Motolii> m,
    Pointer<Utf8> call,
    int layer,
    Pointer<Utf8> name,
    Pointer<Utf8> word,
    double number,
  ) {
    laterCalls.add((
      call: call.toDartString(),
      layer: layer,
      name: name.toDartString(),
      word: word.toDartString(),
      number: number,
    ));
    return ++_tickets;
  }

  @override
  // ignore: non_constant_identifier_names
  int motolii_drag_update(
    Pointer<c.Motolii> m,
    Pointer<Utf8> by,
    double a,
    double b,
  ) {
    dragUpdates.add((by: by.toDartString(), a: a, b: b));
    return 1;
  }

  @override
  // ignore: non_constant_identifier_names
  int motolii_answer(Pointer<c.Motolii> m, int ticket) => 1;

  @override
  // ignore: non_constant_identifier_names
  Pointer<Utf8> motolii_answer_why(Pointer<c.Motolii> m) => nullptr;

  @override
  // ignore: non_constant_identifier_names
  Pointer<Utf8> motolii_error(Pointer<c.Motolii> m) => nullptr;

  @override
  // ignore: non_constant_identifier_names
  int motolii_sound_spectrum(
    Pointer<c.Motolii> m,
    int layer,
    double at,
    Pointer<Float> out,
    int bands,
  ) => 0;

  @override
  // ignore: non_constant_identifier_names
  int motolii_loudness_over(
    Pointer<c.Motolii> m,
    int layer,
    double from,
    double to,
    int count,
    Pointer<Float> out,
  ) => 0;

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _SpyEngine implements Motolii {
  _SpyEngine(this.spy);
  final _SpyBindings spy;

  @override
  bool get isClosed => false;
  @override
  c.MotoliiBindings get bindings => spy;
  @override
  EngineHandle get handle => nullptr;
  @override
  Map<String, dynamic> documentSnapshot = const {};
  @override
  final layerSnapshots = <int, Map<String, dynamic>>{};
  @override
  bool structureTaken = false;
  @override
  final layersTaken = <int>{};
  @override
  bool layerListTaken = false;
  @override
  final shownOf = <String, Shown?>{};
  @override
  final kindProperties = <String, Set<String>>{
    'shape': {'x', 'y', 'rotate', 'opacity', 'fill', 'scale_x', 'scale_y'},
  };
  @override
  final asked = <int, Set<String>>{};
  @override
  Map<String, dynamic> momentSnapshot = const {'layer': <String, dynamic>{}};
  @override
  String get answerWhy => '';
  @override
  Float64List timeLayout = Float64List(0);
  @override
  final timeIndex = <int, int>{};
  @override
  void takeSnapshots([int taken = 1]) {}
  @override
  final Set<String> shaping = const {};
  @override
  Set<int> watched = const {};
  @override
  void Function({
    required bool document,
    required bool moment,
    required bool cache,
  })?
  listener;
  @override
  List<int> get layers =>
      ((documentSnapshot['layers'] as List<dynamic>?) ?? const []).cast<int>();
  @override
  String whole(String file) => file;

  @override
  T withStrings<T>(List<String> words, T Function(List<Pointer<Utf8>>) call) =>
      using((a) => call([for (final w in words) w.toNativeUtf8(allocator: a)]));

  void seedLayers() {
    put({
      'document': {
        'layers': [1, 2],
        'seconds': 8.0,
        'wide': 1920,
        'high': 1080,
        'work': [0.0, 8.0],
        'marks': '',
        'guides': '',
        'settings': '',
      },
      'layer': {
        '0': {
          'value': {'frame_rate': 60, 'bpm': 0},
        },
        '1': {
          'word': {
            'kind': 'shape',
            'name': 'Rect',
            'shape': 'rect',
            'fill': '5848e3',
            'label': 'none',
          },
          'value': {
            'start': 0.0,
            'duration': -1.0,
            'visible': 1.0,
            'lock': 0.0,
            'parent': 0.0,
            'x': 0.0,
            'y': 0.0,
            'rotate': 10.0,
            'opacity': 1.0,
            'scale_x': 1.0,
            'scale_y': 1.0,
          },
          'words': <String, List<String>>{},
          'keys': <double>[],
          'keyTimes': <String, List<double>>{},
          'keyValues': <String, List<double>>{},
          'keyEasings': <String, List<String>>{},
        },
        '2': {
          'word': {
            'kind': 'shape',
            'name': 'Circle',
            'shape': 'circle',
            'fill': 'e459b2',
            'label': 'none',
          },
          'value': {
            'start': 0.0,
            'duration': -1.0,
            'visible': 1.0,
            'lock': 0.0,
            'parent': 0.0,
            'x': 2.0,
            'y': 0.0,
            'rotate': 25.0,
            'opacity': 0.8,
            'scale_x': 1.0,
            'scale_y': 1.0,
          },
          'words': <String, List<String>>{},
          'keys': <double>[],
          'keyTimes': <String, List<double>>{},
          'keyValues': <String, List<double>>{},
          'keyEasings': <String, List<String>>{},
        },
      },
    });
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _FakeStageContext implements StageContext {
  _FakeStageContext(this.workspace, this.scene);
  @override
  final WorkspaceController workspace;
  @override
  final ArtScene scene;
  @override
  int? get selected => workspace.selected;
  @override
  StageTool get tool => const StageTool();
  @override
  List<double> get crop => const [0, 0, 0, 0];
  @override
  bool get editingPath => false;
  @override
  Map<String, Offset> get handles => const {
    'corner 0': Offset(100, 100),
    'corner 1': Offset(200, 100),
    'corner 2': Offset(200, 200),
    'corner 3': Offset(100, 200),
    'turn': Offset(150, 80),
  };
}

({WorkspaceController ws, _SpyBindings spy}) _makeWorkspace() {
  final spy = _SpyBindings();
  final engine = _SpyEngine(spy)..seedLayers();
  final ws = WorkspaceController();
  ws.project.join(engine);
  applyLayerSelection(ws, [1, 2], primary: 1, lead: 1);
  spy.clear();
  return (ws: ws, spy: spy);
}

PanelOp _op(
  String op, {
  int layer = 0,
  String name = '',
  String word = '',
  double? value,
  String kind = '',
  String file = '',
}) => PanelOp(
  op: op,
  layer: layer,
  name: name,
  word: word,
  kind: kind,
  file: file,
  value: value,
);

void main() {
  group('All-tabs & Vism live editing contract', () {
    test('Stage multi-select drag holds all peers live, zero direct set, single drag_end', () {
      final (:ws, :spy) = _makeWorkspace();
      addTearDown(ws.dispose);
      final drag = StageDrag(
        _FakeStageContext(ws, ArtScene.of(ws, camera: false)),
      );
      addTearDown(drag.dispose);
      const vp = StageViewport(
        Offset.zero,
        1.0,
        Rect.fromLTWH(0, 0, 800, 600),
        Size(1920, 1080),
      );

      drag.layerDragStart(1, const Offset(150, 150));
      drag.dragUpdate(vp, const Offset(210, 190));

      // Before release: drag_start holds lead=1 with peer=2; zero direct SQLite set/say.
      expect(
        spy.laterCalls.where((e) => e.call == 'set' || e.call == 'say'),
        isEmpty,
      );
      expect(spy.laterCalls.where((e) => e.call == 'drag_start'), hasLength(1));
      final start = spy.laterCalls.firstWhere((e) => e.call == 'drag_start');
      expect(start.layer, 1);
      expect(start.word, '2');
      expect(spy.dragUpdates.where((u) => u.by == 'place'), isNotEmpty);
      expect(ws.live.carriedPeers, [2]);

      // Release commits everything in one drag_end (no post-drop multi-select warp).
      drag.dragEnd(keep: true);
      final ends = spy.laterCalls.where((e) => e.call == 'drag_end').toList();
      expect(ends, hasLength(1));
      expect(ends.first.number, 1);
      expect(spy.laterCalls.where((e) => e.call == 'drag_start'), hasLength(1));
    });

    test('Stage multi-select handle scale/turn holds peers live and Esc cancels cleanly', () {
      final (:ws, :spy) = _makeWorkspace();
      addTearDown(ws.dispose);
      final drag = StageDrag(
        _FakeStageContext(ws, ArtScene.of(ws, camera: false)),
      );
      addTearDown(drag.dispose);
      const vp = StageViewport(
        Offset.zero,
        1.0,
        Rect.fromLTWH(0, 0, 800, 600),
        Size(1920, 1080),
      );

      expect(drag.handleDragStart(vp, const Offset(150, 80)), isTrue);
      drag.dragUpdate(vp, const Offset(200, 120));

      final start = spy.laterCalls.firstWhere((e) => e.call == 'drag_start');
      expect(start.layer, 1);
      expect(start.word, '2');
      expect(spy.dragUpdates.any((u) => u.by == 'turn'), isTrue);

      // Escape cancels via ws.live.cancel() -> drag_end(0).
      expect(ws.live.cancel(), isTrue);
      expect(spy.laterCalls.last.call, 'drag_end');
      expect(spy.laterCalls.last.number, 0);
    });

    test('Inspector multi-select numeric & word drags hold peers live with zero SQLite writes', () {
      final (:ws, :spy) = _makeWorkspace();
      addTearDown(ws.dispose);

      // Numeric live drag.
      writeNumbers(ws, 1, {'v_rotate': 45.0}, live: true);
      expect(
        spy.laterCalls.where((e) => e.call == 'set' || e.call == 'say'),
        isEmpty,
      );
      final numStart = spy.laterCalls.firstWhere((e) => e.call == 'drag_start');
      expect(numStart.layer, 1);
      expect(numStart.word, '2');
      expect(spy.dragUpdates.last.by, 'rotate');

      // Settled release commits in one drag_end without re-taking peers.
      writeNumbers(ws, 1, {'v_rotate': 60.0}, live: false);
      expect(spy.laterCalls.where((e) => e.call == 'drag_start'), hasLength(1));
      expect(spy.laterCalls.last.call, 'drag_end');
      expect(spy.laterCalls.last.number, 1);

      spy.clear();

      // Word/color live drag.
      expect(writeWords(ws, 1, {'v_fill': '00ff00'}, live: true), isTrue);
      expect(
        spy.laterCalls.where((e) => e.call == 'set' || e.call == 'say'),
        isEmpty,
      );
      final wordStart = spy.laterCalls.firstWhere(
        (e) => e.call == 'drag_start',
      );
      expect(wordStart.layer, 1);
      expect(wordStart.word, '2');
      expect(spy.dragUpdates.last.by, 'say:fill=00ff00');

      expect(writeWords(ws, 1, {'v_fill': '00ff88'}, live: false), isTrue);
      expect(spy.laterCalls.where((e) => e.call == 'say'), isEmpty);
      expect(spy.laterCalls.last.call, 'drag_end');
      expect(spy.laterCalls.last.number, 1);
    });

    testWidgets(
      'Vism Inspector card (.ui.js) routes both numeric AND color drags live to all peers',
      (tester) async {
        final (:ws, :spy) = _makeWorkspace();
        addTearDown(ws.dispose);

        const cardDecl = '''
struct VismDemo {
  rotate: f32, // @range(-180, 180) @default(10)
  fill: color,
}
''';
        final card = wgslCard(
          'VismDemo',
          cardDecl,
          toneOf: () => const Color(0xFF000000),
        );
        final names = CardParamNames(card);
        final doc = InspectorValues(Kind.shape, cards: [card]);
        addTearDown(doc.dispose);
        final sync = InspectorSync()
          ..start(
            doc,
            const InspectorSnapshot(
              numbers: {'v_rotate': 10.0},
              words: {'v_fill': '5848e3'},
            ),
          );
        final edits = InspectorEdits(
          onValues: (changed, {required live}) =>
              writeNumbers(ws, 1, changed, live: live),
          onDrop: () => ws.live.letGo(keep: false),
          onKey: (_, _) {},
          onWords: (changed, {required live}) =>
              writeWords(ws, 1, changed, live: live),
          onAnimateAll: (_) {},
          together: (fn) => fn(),
          onRoute: (_) {},
          onAim: (_) {},
        );
        doc.addListener(() => sync.report(doc, edits));

        final ui = (
          uiFile: '/tmp/vism_demo.ui.js',
          render: (_) => jsonEncode({
            'ok': true,
            'ui': {
              'type': 'column',
              'children': [
                {
                  'type': 'slider',
                  'id': 'rotate',
                  'label': 'Rotate',
                  'value': 10,
                  'min': -180,
                  'max': 180,
                },
                {
                  'type': 'color',
                  'id': 'fill',
                  'label': 'Fill',
                  'value': '#5848e3',
                },
              ],
            },
          }),
          action: (actionJson, _) {
            final a = jsonDecode(actionJson) as Map<String, dynamic>;
            if (a['id'] == 'fill') {
              return jsonEncode({
                'ok': true,
                'result': {
                  'say': {'fill': a['value']},
                },
              });
            }
            return jsonEncode({'ok': true, 'result': {}});
          },
          liveSignal: null,
          contextExtra: null,
          applyOps: null,
        ) as CardCustomUi;

        final ctxJson = buildCardCustomUiContext(doc, card, ui, names);
        final initialResult = parseCardUiRenderResponse(ui.render(ctxJson));

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: SizedBox(
              width: 300,
              height: 300,
              child: CustomCardBody(
                card: card,
                doc: doc,
                ui: ui,
                result: initialResult,
                ctxJson: ctxJson,
                names: names,
              ),
            ),
          ),
        );
        await tester.pump();

        // 1. Live slider drag inside Vism card -> carry hold with peer=2, zero direct set.
        final sliderRect = tester.getRect(find.text('Rotate'));
        final g = await tester.startGesture(
          Offset(sliderRect.left + 80, sliderRect.center.dy),
          kind: PointerDeviceKind.mouse,
        );
        await g.moveBy(const Offset(40, 0));
        await tester.pump();
        expect(ws.live.isCarry, isTrue);
        expect(ws.live.carriedPeers, [2]);
        expect(spy.laterCalls.where((e) => e.call == 'set'), isEmpty);
        await g.up();
        await tester.pump();
        expect(ws.live.isCarry, isFalse);
        expect(spy.laterCalls.last.call, 'drag_end');
        expect(spy.laterCalls.last.number, 1);

        // 2. Live string/color update through CustomCardBody enters gesture & routes live word drag.
        spy.clear();
        doc.beginGesture();
        doc.str('v_fill', 'ff3366');
        expect(ws.live.isCarry, isTrue);
        expect(ws.live.carriedPeers, [2]);
        expect(spy.laterCalls.where((e) => e.call == 'say'), isEmpty);
        expect(spy.dragUpdates.last.by, 'say:fill=ff3366');
        doc.endGesture();
        expect(ws.live.isCarry, isFalse);
        expect(spy.laterCalls.last.call, 'drag_end');
        expect(spy.laterCalls.last.number, 1);
      },
    );

    test('Vism dock panel (applyCustomPanelLiveAction) auto-routes set/say to live carry + peers + Esc', () {
      final (:ws, :spy) = _makeWorkspace();
      addTearDown(ws.dispose);

      // Panel author emits plain `{op:'set', name:'rotate', value:30}` (layer omitted!).
      applyCustomPanelLiveAction(ws, [
        _op('set', name: 'rotate', value: 30.0),
      ], live: true);

      // Host automatically uses selected lead=1 + peer=2 via DocHeld with zero SQLite `set`.
      expect(spy.laterCalls.where((e) => e.call == 'set'), isEmpty);
      final start = spy.laterCalls.firstWhere((e) => e.call == 'drag_start');
      expect(start.layer, 1);
      expect(start.word, '2');
      expect(spy.dragUpdates.last.by, 'rotate');
      expect(spy.dragUpdates.last.a, 30.0);

      // Live color update from panel also normalizes hex and stays in memory.
      applyCustomPanelLiveAction(ws, [
        _op('say', name: 'fill', word: '#12ab34'),
      ], live: true);
      expect(spy.laterCalls.where((e) => e.call == 'say'), isEmpty);
      expect(spy.dragUpdates.last.by, 'say:fill=12ab34');

      // Escape cancels both numeric and color previews cleanly.
      expect(ws.live.cancel(), isTrue);
      expect(spy.laterCalls.last.call, 'drag_end');
      expect(spy.laterCalls.last.number, 0);

      // Next drag + release commits in one undo step.
      spy.clear();
      applyCustomPanelLiveAction(ws, [
        _op('set', layer: 1, name: 'opacity', value: 0.5),
      ], live: true);
      applyCustomPanelLiveAction(ws, [
        _op('set', layer: 1, name: 'opacity', value: 0.4),
      ], live: false);
      expect(spy.laterCalls.where((e) => e.call == 'set'), isEmpty);
      expect(spy.laterCalls.last.call, 'drag_end');
      expect(spy.laterCalls.last.number, 1);

      // Structural/complex live ops still open a ws.live transaction so Esc rolls them back.
      spy.clear();
      applyCustomPanelLiveAction(ws, [
        _op('add', kind: 'shape', file: 'rect'),
      ], live: true);
      expect(ws.live.isOpen, isTrue);
      expect(ws.live.cancel(), isTrue);
      expect(
        spy.laterCalls.any((e) => e.call == 'together' && e.number == -1),
        isTrue,
      );
    });

    test('Timeline multi-bar drag & Depth radar drag obey the same live carry + Esc contract', () {
      final (:ws, :spy) = _makeWorkspace();
      addTearDown(ws.dispose);

      // Timeline multi-selected bar shift.
      ws.live.holdBars([1, 2]);
      ws.live.update('bar', 1.5);
      final barStart = spy.laterCalls.firstWhere((e) => e.call == 'drag_start');
      expect(barStart.layer, 0);
      expect(barStart.word, '1 2');
      expect(spy.dragUpdates.last.by, 'bar');
      expect(spy.laterCalls.where((e) => e.call == 'set'), isEmpty);
      expect(ws.live.cancel(), isTrue);
      expect(spy.laterCalls.last.call, 'drag_end');
      expect(spy.laterCalls.last.number, 0);

      // Depth radar camera focus drag.
      spy.clear();
      ws.live.hold(1);
      ws.live.update('focus', 3.5);
      expect(spy.dragUpdates.last.by, 'focus');
      expect(spy.laterCalls.where((e) => e.call == 'set'), isEmpty);
      ws.live.letGo(keep: true);
      expect(spy.laterCalls.last.call, 'drag_end');
      expect(spy.laterCalls.last.number, 1);

      // Bar span trim + commitCarryBatch runs atomically in one undo group.
      spy.clear();
      ws.live.hold(1);
      expect(ws.live.updateBarSpan(1.0, 2.5), isTrue);
      expect(spy.dragUpdates.last.by, 'span');
      expect(spy.dragUpdates.last.a, 1.0);
      expect(spy.dragUpdates.last.b, 2.5);
      ws.live.commitCarryBatch((m) {
        m.dragStart(2);
        m.dragUpdateLater('tail', number: 0.5);
        m.dragEnd(keep: true);
      });
      expect(ws.live.isOpen, isFalse);
      expect(
        spy.laterCalls.any((e) => e.call == 'together' && e.number == 1),
        isTrue,
      );
      expect(spy.laterCalls.last.call, 'together');
      expect(spy.laterCalls.last.number, 0);

      // Keyframe overlay drag routes through LiveEdit and cancels cleanly via ws.live.cancel().
      spy.clear();
      var cancelled = false;
      ws.live.holdKeyOverlay(onCancel: () => cancelled = true);
      expect(ws.live.isOpen, isTrue);
      expect(ws.live.isKeyOverlay, isTrue);
      ws.live.updateKeyOverlay('1|x|0.000000:0.500000');
      expect(spy.dragUpdates.last.by, 'keys:1|x|0.000000:0.500000');
      expect(ws.live.cancel(), isTrue);
      expect(cancelled, isTrue);
      expect(ws.live.isOpen, isFalse);
      expect(ws.live.isKeyOverlay, isFalse);
      expect(spy.dragUpdates.last.by, 'keys:');

      // Keyframe overlay commit atomically writes and clears overlay in one undo group.
      spy.clear();
      ws.live.holdKeyOverlay();
      ws.live.updateKeyOverlay('1|x|0.000000:1.000000');
      ws.live.commitKeyOverlay((m) {
        m.later('slide_keys', word: '1|x|0:1');
        return const [1];
      });
      expect(ws.live.isOpen, isFalse);
      expect(
        spy.laterCalls.any(
          (e) => e.call == 'drag_update' && e.name == 'keys' && e.word == '',
        ),
        isTrue,
      );
      expect(spy.laterCalls.last.call, 'together');
      expect(spy.laterCalls.last.number, 0);
    });

    test('Vism panel live opt-in, live drag readout, history context & jump_history op', () {
      // 1. Static panel stays zero-cost (no frame/drag tracking).
      final staticRes = parsePanelRenderResponse(
        jsonEncode({
          'ok': true,
          'ui': {
            'type': 'column',
            'children': [
              {'type': 'text', 'text': 'Hello'},
            ],
          },
        }),
      );
      expect(staticRes.error, isNull);
      expect(staticRes.liveFrame, isFalse);
      expect(staticRes.liveDrag, isFalse);

      // 2. Explicit `live: true` opts into both frame & drag updates.
      final liveBoth = parsePanelRenderResponse(
        jsonEncode({
          'ok': true,
          'live': true,
          'ui': {'type': 'column', 'children': const []},
        }),
      );
      expect(liveBoth.liveFrame, isTrue);
      expect(liveBoth.liveDrag, isTrue);

      // 3. Fine-grained `watch: ['frame']` vs `watch: ['drag']`.
      final watchFrame = parsePanelRenderResponse(
        jsonEncode({
          'ok': true,
          'ui': {
            'type': 'column',
            'watch': ['frame'],
            'children': const [],
          },
        }),
      );
      expect(watchFrame.liveFrame, isTrue);
      expect(watchFrame.liveDrag, isFalse);

      final watchDrag = parsePanelRenderResponse(
        jsonEncode({
          'ok': true,
          'watch': ['drag'],
          'ui': {'type': 'column', 'children': const []},
        }),
      );
      expect(watchDrag.liveFrame, isFalse);
      expect(watchDrag.liveDrag, isTrue);

      // 4. Visual live nodes (waveform / shader) auto-opt into frame tracking.
      final autoWave = parsePanelRenderResponse(
        jsonEncode({
          'ok': true,
          'ui': {
            'type': 'column',
            'children': [
              {
                'type': 'waveform',
                'samples': const [0.1, 0.5],
              },
            ],
          },
        }),
      );
      expect(autoWave.liveFrame, isTrue);
      expect(autoWave.liveDrag, isFalse);

      // 5. Structured history & live carry values flow into `customPanelCtxJson`.
      final (:ws, :spy) = _makeWorkspace();
      addTearDown(ws.dispose);
      final engine = ws.inside! as _SpyEngine;
      engine.put({
        'document': {
          'history': jsonEncode({
            'current': 2,
            'steps': [
              {'n': 1, 'summary': 'L1: x'},
              {'n': 2, 'summary': 'L1: rotate'},
            ],
          }),
        },
      });
      engine.momentSnapshot = {
        'now': 0.0,
        'layer': {
          '1': {
            'shows': {
              'x': [9.5, false],
            },
          },
        },
      };
      ws.live.hold(1);
      final ctx =
          jsonDecode(customPanelCtxJson(ws, const {})) as Map<String, dynamic>;
      final hist = ctx['history'] as Map<String, dynamic>;
      expect(hist['current'], 2);
      expect((hist['steps'] as List).length, 2);
      final layer1 = (ctx['layers'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((l) => l['id'] == 1);
      expect(layer1['x'], 9.5);
      ws.live.cancel();

      // 6. `jump_history` op routes directly to `later('jump_history', number: N)`.
      spy.clear();
      applyCustomPanelOps(ws, [_op('jump_history', value: 1)]);
      expect(
        spy.laterCalls.any((e) => e.call == 'jump_history' && e.number == 1.0),
        isTrue,
      );
    });

    test('Hover preview, putDownValue, moveLayerBy, and shiftLayersBy all route through LiveEdit without collisions', () {
      final (:ws, :spy) = _makeWorkspace();
      addTearDown(ws.dispose);

      // 1. Hover preview opens LiveEdit in hover mode (never mistaken for a real carry).
      var hoverCancelled = false;
      expect(
        ws.live.holdHover(1, onCancel: () => hoverCancelled = true),
        isTrue,
      );
      expect(ws.live.isOpen, isTrue);
      expect(ws.live.isHover, isTrue);
      expect(ws.live.isCarry, isFalse);
      expect(ws.live.carriedLayer, isNull);
      ws.live.updateHover('effect', word: 'Glow.fs');
      expect(
        spy.laterCalls.any(
          (e) =>
              e.call == 'drag_update' &&
              e.name == 'effect' &&
              e.word == 'Glow.fs',
        ),
        isTrue,
      );

      // Escape cancels hover preview with drag_end(0) and runs onCancel.
      expect(ws.live.cancel(), isTrue);
      expect(hoverCancelled, isTrue);
      expect(ws.live.isOpen, isFalse);
      expect(ws.live.isHover, isFalse);
      expect(spy.laterCalls.last.call, 'drag_end');
      expect(spy.laterCalls.last.number, 0);

      // 2. Active real carry drag blocks hover preview from stealing the drag.
      spy.clear();
      ws.live.hold(1);
      expect(ws.live.holdHover(1), isFalse);
      expect(ws.live.isCarry, isTrue);
      expect(ws.live.isHover, isFalse);
      expect(spy.laterCalls.where((e) => e.call == 'drag_start'), hasLength(1));

      // putDownValue cancels the active carry drag; calling again when idle emits no rogue drag_end.
      putDownValue(ws);
      expect(ws.live.isOpen, isFalse);
      expect(spy.laterCalls.last.call, 'drag_end');
      expect(spy.laterCalls.last.number, 0);
      spy.clear();
      putDownValue(ws);
      expect(spy.laterCalls, isEmpty);

      // 3. Starting a real carry drag while hover is active discards hover (keep: false) first.
      spy.clear();
      expect(ws.live.holdHover(1), isTrue);
      ws.live.hold(1, peers: [2]);
      final calls = spy.laterCalls.map((e) => '${e.call}:${e.number}').toList();
      expect(calls, ['drag_start:0.0', 'drag_end:0.0', 'drag_start:0.0']);
      expect(ws.live.isCarry, isTrue);
      expect(ws.live.isHover, isFalse);
      ws.live.letGo(keep: true);

      // 4. moveLayerBy & shiftLayersBy discard any open hover preview before atomic commit.
      spy.clear();
      expect(ws.live.holdHover(1), isTrue);
      moveLayerBy(ws, 1, 10.0, -5.0, (_, _) {});
      expect(ws.live.isHover, isFalse);
      expect(spy.laterCalls.map((e) => '${e.call}:${e.number}').toList(), [
        'drag_start:0.0',
        'drag_end:0.0',
        'drag_start:0.0',
        'drag_end:1.0',
      ]);
      expect(spy.dragUpdates.last.by, 'place');

      spy.clear();
      expect(ws.live.holdHover(1), isTrue);
      shiftLayersBy(ws, [1, 2], 0.5);
      expect(ws.live.isHover, isFalse);
      expect(spy.laterCalls.first.call, 'drag_start');
      expect(spy.laterCalls[1].call, 'drag_end');
      expect(spy.laterCalls[1].number, 0);
      expect(spy.laterCalls[2].call, 'together');
      expect(spy.laterCalls[2].number, 1);
      expect(spy.laterCalls.last.call, 'together');
      expect(spy.laterCalls.last.number, 0);
    });
  });
}
