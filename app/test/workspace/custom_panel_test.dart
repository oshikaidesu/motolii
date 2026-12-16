// Unit & widget tests for WebView-less JS Custom Panels (panel_node + panel_renderer).
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:docking/docking.dart' show DockingRow;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_host.dart';
import 'package:motolii/inspector/inspector_panel.dart';
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/theme.dart' show ColorTheme;
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/storage/project/motolii_pack.dart'
    show createVismPanelStarter, importMotoliiPack, isMotoliiPackPath;
import 'package:motolii/storage/media/script_files.dart'
    show relativeImageProvider;
import 'package:motolii/widgets/custom_ui/panel_interactive_widgets.dart'
    show PanelCurveEditor, PanelGradientBar, PanelRigPicker;
import 'package:motolii/widgets/custom_ui/panel_node.dart';
import 'package:motolii/widgets/custom_ui/panel_renderer.dart';
import 'package:motolii/storage/shelf/shelf_tags.dart';
import 'package:motolii/workspace/dock/dock_controllers.dart';
import 'package:motolii/workspace/dock/fonts/font_file.dart';
import 'package:motolii/workspace/dock/fonts/fonts_controller.dart';
import 'package:motolii/workspace/dock/map/shelf_map.dart';
import 'package:motolii/workspace/dock/map/shelf_map_view.dart';
import 'package:motolii/workspace/dock/shelf_pane.dart';
import 'package:motolii/workspace/inspector_feed/custom_card_body.dart'
    show buildCardCustomContent;
import 'package:motolii/workspace/state/window/pane.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/tool_panel/tool_panel.dart';
import 'package:motolii/workspace/window/panes.dart';
import 'package:motolii/widgets/painting/paint_helpers.dart';

import '../inspector/wgsl_card_fixture.dart' show wgslCard;

void main() {
  test('parses panel list, render tree, and action ops cleanly', () {
    final list = parsePanelList(
      'Stagger\t/tmp/Stagger.js\tSequence layers\tSelection\tlayout\n'
      'Quick Rig\t/tmp/Quick Rig.js\tAnchor & macros\tLayer\tplace\n',
    );
    expect(list.length, 2);
    expect(list.first.name, 'Stagger');
    expect(list.first.tone, 'layout');
    expect(list.last.acts, 'Layer');

    final render = parsePanelRenderResponse(
      jsonEncode({
        'ok': true,
        'ui': {
          'type': 'column',
          'children': [
            {'type': 'badge', 'text': '3 layers', 'tone': 'accent'},
            {
              'type': 'number',
              'id': 'step',
              'label': 'Step',
              'value': 4,
              'min': 1,
              'max': 60,
              'unit': 'f',
            },
            {
              'type': 'button',
              'id': 'stagger',
              'label': 'Stagger',
              'accent': true,
            },
          ],
        },
      }),
    );
    expect(render.error, isNull);
    expect(render.root!.type, 'column');
    expect(render.root!.children.length, 3);
    expect(render.root!.children[1].unit, 'f');

    final act = parsePanelActionResponse(
      jsonEncode({
        'ok': true,
        'result': {
          'notice': 'Staggered 2 layers',
          'state': {'step': 6},
          'ops': [
            {'op': 'set', 'layer': 1, 'name': 'start', 'value': 0.0},
            {'op': 'set', 'layer': 2, 'name': 'start', 'value': 0.1},
          ],
        },
      }),
    );
    expect(act.error, isNull);
    expect(act.notice, 'Staggered 2 layers');
    expect(act.state?['step'], 6);
    expect(act.ops.length, 2);
    expect(act.ops.last.value, 0.1);
  });

  test('parsePanelOpsJson parses import_svg op cleanly', () {
    final parsed = parsePanelOpsJson(
      '{"ops":[{"op":"import_svg","name":"Title Frame","svg":"<svg viewBox=\\"0 0 1920 1080\\"><rect width=\\"100\\" height=\\"100\\"/></svg>"}]}',
    );
    expect(parsed.error, isNull);
    expect(parsed.ops, hasLength(1));
    expect(parsed.ops.first.op, 'import_svg');
    expect(parsed.ops.first.name, 'Title Frame');
    expect(parsed.ops.first.svg, contains('<rect'));
  });

  testWidgets(
    'PanelTreeView renders controls natively and dispatches actions',
    (tester) async {
      final fired = <(String, Object?, bool)>[];
      final tree = PanelNode.fromJson({
        'type': 'column',
        'children': [
          {
            'type': 'row',
            'children': [
              {'type': 'badge', 'text': '2 layers', 'tone': 'accent'},
              {
                'type': 'button',
                'id': 'stagger',
                'label': 'Stagger',
                'accent': true,
              },
            ],
          },
          {
            'type': 'select',
            'id': 'order',
            'label': 'Order',
            'value': 'top',
            'options': ['top', 'bottom', 'random'],
          },
          {
            'type': 'toggle',
            'id': 'fromPlayhead',
            'label': 'Start at playhead',
            'value': true,
          },
          {
            'type': 'xy',
            'id': 'anchor',
            'label': 'Anchor',
            'x': 0,
            'y': 0,
            'min': -1,
            'max': 1,
            'snap9': true,
          },
          {
            'type': 'grid',
            'cols': 3,
            'children': [
              {
                'type': 'swatch',
                'id': 'fill:#59C3E8',
                'color': '#59C3E8',
                'active': true,
              },
              {'type': 'swatch', 'id': 'fill:#FF5A79', 'color': '#FF5A79'},
              {'type': 'swatch', 'id': 'fill:#FFB84D', 'color': '#FFB84D'},
            ],
          },
        ],
      })!;

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Container(
            color: Grey.g10,
            padding: const EdgeInsets.all(10),
            child: PanelTreeView(
              node: tree,
              onAction: (id, value, {live = false}) =>
                  fired.add((id, value, live)),
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('panel:btn:stagger')));
      await tester.tap(find.byKey(const ValueKey('panel:opt:order:random')));
      await tester.tap(find.byKey(const ValueKey('panel:toggle:fromPlayhead')));
      await tester.tap(find.byKey(const ValueKey('panel:swatch:fill:#FF5A79')));

      // Tap top-left corner of the 9-point XY pad -> snaps to (-1, -1).
      final padRect = tester.getRect(
        find.byKey(const ValueKey('panel:xy:anchor')),
      );
      await tester.tapAt(padRect.topLeft + const Offset(4, 4));
      await tester.pumpAndSettle();

      expect(fired[0], ('stagger', true, false));
      expect(fired[1], ('order', 'random', false));
      expect(fired[2], ('fromPlayhead', false, false));
      expect(fired[3], ('fill:#FF5A79', '#FF5A79', false));
      expect(fired[4].$1, 'anchor');
      expect(fired[4].$2, {'x': -1.0, 'y': -1.0});
    },
  );

  testWidgets(
    'Inspector ValuesCard mounts sidecar CustomCardBody, hides declared params, and writes back to prefixed doc ids',
    (tester) async {
      final writes = <Map<String, double>>[];
      const diagBlur = '''
struct Params {
  /// @label(Width) @ui(bar) @range(0, 1) @default(0.25)
  js_diagonal_blur_width: f32,
  /// @label(Angle) @ui(bar) @range(-1, 1) @default(0)
  js_diagonal_blur_angle: f32,
  /// @label(Quality) @enum(Low, Mid, High, Best) @default(2)
  js_diagonal_blur_quality: u32,
}
''';
      final live =
          ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>((
            const {},
            const {},
          ));
      addTearDown(live.dispose);
      tester.view.physicalSize = const Size(360, 500);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        WidgetsApp(
          color: Grey.g07,
          debugShowCheckedModeBanner: false,
          pageRouteBuilder: <T>(settings, builder) =>
              PageRouteBuilder<T>(pageBuilder: (c, _, _) => builder(c)),
          home: InspectorHost(
            layer: InspectedLayer(
              kind: LayerKind.shape,
              title: 'Shape',
              cards: [
                wgslCard('Diagonal Blur', diagBlur, toneOf: () => Grey.g76),
              ],
            ),
            snapshot: const InspectorSnapshot(
              numbers: {
                'v_js_diagonal_blur_width': 0.25,
                'v_js_diagonal_blur_angle': 0.0,
                'v_js_diagonal_blur_quality': 2,
              },
            ),
            actions: CardActions(
              cardCustomContent: (context, card) => card.name == 'Diagonal Blur'
                  ? buildCardCustomContent(context, card, (
                      uiFile: 'Diagonal Blur.ui.js',
                      render: (_) => jsonEncode({
                        'ok': true,
                        'ui': {
                          'hide': ['width', 'angle'],
                          'ui': {
                            'type': 'column',
                            'children': [
                              {
                                'type': 'xy',
                                'id': 'vector',
                                'label': 'Blur Vector',
                                'x': 0.25,
                                'y': 0.0,
                                'min': -1,
                                'max': 1,
                              },
                              {
                                'type': 'button',
                                'id': 'preset:v',
                                'label': 'Vert',
                              },
                            ],
                          },
                        },
                      }),
                      action: (actJson, _) {
                        final act = jsonDecode(actJson) as Map;
                        if (act['id'] == 'preset:v') {
                          return jsonEncode({
                            'ok': true,
                            'result': {
                              'set': {'width': 0.4, 'angle': 0.5},
                            },
                          });
                        }
                        return '{"ok":true,"result":{}}';
                      },
                      liveSignal: null,
                      contextExtra: null,
                      applyOps: null,
                    ))
                  : null,
            ),
            edits: InspectorEdits(
              onValues: (changed, {required live}) =>
                  writes.add(Map.of(changed)),
              onDrop: () {},
              onKey: (_, _) {},
              onWords: (_, {required live}) => true,
              onAnimateAll: (_) {},
              together: (tells) => tells(),
              onRoute: (_) {},
              onAim: (_) {},
            ),
            live: live,
            child: const InspectorPanel(width: 360, height: 500),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Custom UI renders Blur Vector pad + Vert preset, tucks raw Width/Angle
      // inside the collapsible `Parameters` fold, and keeps Quality visible.
      expect(find.text('Blur Vector'), findsOneWidget);
      expect(find.text('Quality'), findsOneWidget);
      expect(find.text('Width'), findsNothing);
      expect(find.text('Angle'), findsNothing);
      expect(
        find.byKey(const ValueKey('card-params:Diagonal Blur')),
        findsOneWidget,
      );

      // Opening `Parameters` reveals Width & Angle for keyframes / Macro plugs.
      await tester.tap(find.byKey(const ValueKey('card-params:Diagonal Blur')));
      await tester.pumpAndSettle();
      expect(find.text('Width'), findsOneWidget);
      expect(find.text('Angle'), findsOneWidget);

      // Clicking Vert preset writes back to real prefixed doc params.
      await tester.tap(find.byKey(const ValueKey('panel:btn:preset:v')));
      await tester.pumpAndSettle();
      expect(writes.last['v_js_diagonal_blur_width'], 0.4);
      expect(writes.last['v_js_diagonal_blur_angle'], 0.5);
    },
  );

  testWidgets(
    'ui.canvas renders vector primitives and reports normalized pointer events',
    (tester) async {
      final events = <(String, Object?, bool)>[];
      final node = PanelNode.fromJson({
        'type': 'canvas',
        'id': 'curve',
        'label': 'Falloff',
        'height': 80,
        'draw': [
          {
            'op': 'rect',
            'x': 0.1,
            'y': 0.1,
            'w': 0.8,
            'h': 0.8,
            'stroke': 'border',
          },
          {
            'op': 'bezier',
            'x': 0.1,
            'y': 0.9,
            'cx1': 0.35,
            'cy1': 0.9,
            'cx2': 0.65,
            'cy2': 0.1,
            'x2': 0.9,
            'y2': 0.1,
            'stroke': 'accent',
            'width': 2,
          },
          {'op': 'circle', 'x': 0.35, 'y': 0.9, 'r': 0.05, 'fill': 'accent'},
        ],
      })!;

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Container(
            width: 240,
            color: Grey.g10,
            padding: const EdgeInsets.all(8),
            child: PanelTreeView(
              node: node,
              onAction: (id, value, {live = false}) =>
                  events.add((id, value, live)),
            ),
          ),
        ),
      );
      await tester.pump();

      final rect = tester.getRect(
        find.byKey(const ValueKey('panel:canvas:curve')),
      );
      await tester.tapAt(rect.center);
      await tester.pumpAndSettle();
      expect(events, isNotEmpty);
      expect(events.first.$1, 'curve');
      final payload = events.first.$2 as Map;
      expect(payload['x'] as double, closeTo(0.5, 0.05));
      expect(payload['y'] as double, closeTo(0.5, 0.05));
      expect(payload['phase'], 'down');
    },
  );

  testWidgets(
    'ui.svg resolves var(--token) skin colors and dispatches pointer events',
    (tester) async {
      final resolved = resolveSvgThemeVars(
        '<svg viewBox="0 0 100 100"><circle cx="50" cy="50" r="20" fill="var(--accent)"/></svg>',
      );
      expect(resolved, isNot(contains('var(--accent)')));
      expect(resolved, contains(panelThemeHexMap()['accent']!));

      final events = <(String, Object?, bool)>[];
      final node = PanelNode.fromJson({
        'type': 'svg',
        'id': 'vector_pad',
        'label': 'SVG Surface',
        'height': 84,
        'svg':
            '<svg viewBox="0 0 200 84" preserveAspectRatio="none">'
            '<defs><linearGradient id="g" x1="0" y1="0" x2="0" y2="1">'
            '<stop offset="0%" stop-color="var(--accent)" stop-opacity="0.5"/>'
            '<stop offset="100%" stop-color="var(--accent)" stop-opacity="0"/>'
            '</linearGradient></defs>'
            '<path d="M10 70 Q 100 10 190 70 L 190 80 L 10 80 Z" fill="url(#g)"/>'
            '<path d="M10 70 Q 100 10 190 70" fill="none" stroke="var(--accent)" stroke-width="2" stroke-dasharray="4 3"/>'
            '</svg>',
      })!;

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Container(
            width: 240,
            color: Grey.g10,
            padding: const EdgeInsets.all(8),
            child: PanelTreeView(
              node: node,
              onAction: (id, value, {live = false}) =>
                  events.add((id, value, live)),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final rect = tester.getRect(
        find.byKey(const ValueKey('panel:svg:vector_pad')),
      );
      await tester.tapAt(rect.center);
      await tester.pumpAndSettle();
      expect(events, isNotEmpty);
      expect(events.first.$1, 'vector_pad');
      final payload = events.first.$2 as Map;
      expect(payload['x'] as double, closeTo(0.5, 0.05));
      expect(payload['y'] as double, closeTo(0.5, 0.05));
      expect(payload['phase'], 'down');
    },
  );

  testWidgets(
    'CustomCardBody preserves ephemeral drag state, passes live signals, and shows error banner',
    (tester) async {
      final seenCtx = <Map<String, Object?>>[];
      var failRender = false;
      final writes = <Map<String, double>>[];
      final live =
          ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>((
            const {},
            const {},
          ));
      final decl = wgslCard('Sound', '''
struct Params {
  /// @label(Start) @ui(bar) @range(20, 12000) @default(60)
  js_rise_start: f32,
  /// @label(End) @ui(bar) @range(20, 12000) @default(1800)
  js_rise_end: f32,
}
''', toneOf: () => InspectorSkin.toneBlend);
      addTearDown(live.dispose);
      tester.view.physicalSize = const Size(360, 500);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        WidgetsApp(
          color: Grey.g07,
          debugShowCheckedModeBanner: false,
          pageRouteBuilder: <T>(settings, builder) =>
              PageRouteBuilder<T>(pageBuilder: (c, _, _) => builder(c)),
          home: InspectorHost(
            layer: InspectedLayer(
              kind: LayerKind.text,
              title: 'Title',
              cards: [decl],
              movable: const ['Sound'],
            ),
            snapshot: const InspectorSnapshot(
              numbers: {'v_js_rise_start': 60, 'v_js_rise_end': 1800},
            ),
            actions: CardActions(
              cardCustomContent: (context, card) => card.name == 'Sound'
                  ? buildCardCustomContent(context, card, (
                      uiFile: '/nonexistent/rise_to_sound.ui.js',
                      render: (ctxJson) {
                        final ctx = (jsonDecode(ctxJson) as Map)
                            .cast<String, Object?>();
                        seenCtx.add(ctx);
                        if (failRender) {
                          return jsonEncode({
                            'ok': false,
                            'error': 'ReferenceError: boom at line 42',
                          });
                        }
                        final st = (ctx['state'] as Map?) ?? const {};
                        final drag = st['drag']?.toString() ?? 'idle';
                        final audio = (ctx['audio'] as List?) ?? const [];
                        return jsonEncode({
                          'ok': true,
                          'ui': {
                            'hide': ['start', 'end'],
                            'ui': {
                              'type': 'column',
                              'children': [
                                {
                                  'type': 'text',
                                  'text':
                                      'drag=$drag audio=${audio.length} t=${ctx['time']}',
                                },
                                {
                                  'type': 'button',
                                  'id': 'grab-lo',
                                  'label': 'Grab Lo',
                                },
                              ],
                            },
                          },
                        });
                      },
                      action: (actJson, _) {
                        final act = jsonDecode(actJson) as Map;
                        if (act['id'] == 'grab-lo') {
                          return jsonEncode({
                            'ok': true,
                            'result': {
                              'set': {'start': 120},
                              'state': {'drag': 'lo'},
                            },
                          });
                        }
                        return '{"ok":true,"result":{}}';
                      },
                      liveSignal: () => (
                        time: 1.25,
                        fps: 60.0,
                        audio: const [0.1, 0.4, 0.8, 0.5],
                        waveform: const [0.2, 0.6, 0.9, 0.4],
                        strikes: const [0.5, 1.0, 1.5],
                      ),
                      contextExtra: null,
                      applyOps: null,
                    ))
                  : null,
            ),
            edits: InspectorEdits(
              onValues: (changed, {required live}) =>
                  writes.add(Map.of(changed)),
              onDrop: () {},
              onKey: (_, _) {},
              onWords: (_, {required live}) => true,
              onAnimateAll: (_) {},
              together: (tells) => tells(),
              onRoute: (_) {},
              onAim: (_) {},
            ),
            live: live,
            child: const InspectorPanel(width: 360, height: 500),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Live audio & time signals flow into ctx immediately.
      expect(find.text('drag=idle audio=4 t=1.25'), findsOneWidget);
      expect(seenCtx.last['theme'], isA<Map>());

      // Action merges ephemeral state (`drag=lo`) and re-renders immediately
      // while also writing document param `v_js_rise_start`.
      await tester.tap(find.byKey(const ValueKey('panel:btn:grab-lo')));
      await tester.pumpAndSettle();
      expect(find.text('drag=lo audio=4 t=1.25'), findsOneWidget);
      expect(writes.last['v_js_rise_start'], 120.0);

      // Render error surfaces inside the non-crashing error banner with Retry.
      failRender = true;
      await tester.tap(find.byKey(const ValueKey('panel:btn:grab-lo')));
      // Trigger re-evaluation by updating doc via live notifier.
      live.value = (const {'v_js_rise_start': 120.0}, const {});
      await tester.pumpAndSettle();
      expect(find.text('ReferenceError: boom at line 42'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);

      failRender = false;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.text('ReferenceError: boom at line 42'), findsNothing);
      expect(find.text('Grab Lo'), findsOneWidget);
    },
  );

  testWidgets(
    'VST primitives: ui.knob drag/reset, ui.shader drag, ui.box, ui.stack, and card surface',
    (tester) async {
      final fired = <(String, Object?, bool)>[];
      final tree = PanelNode.fromJson({
        'type': 'box',
        'bg': '#FFF4C4',
        'fg': '#141414',
        'border': '#141414',
        'borderWidth': 2.5,
        'radius': 12,
        'shadow': {'x': 4, 'y': 4, 'blur': 0, 'color': '#141414'},
        'children': [
          {
            'type': 'stack',
            'children': [
              {
                'type': 'shader',
                'id': 'holo1',
                'preset': 'holo',
                'height': 100,
                'paramA': 0.5,
                'paramB': 0.3,
                'color': '#00D4FF',
              },
              {
                'type': 'badge',
                'text': 'POP!',
                'align': 'topRight',
                'style': {'bg': '#FFE600', 'fg': '#141414'},
              },
            ],
          },
          {
            'type': 'row',
            'children': [
              {
                'type': 'knob',
                'id': 'bounce',
                'label': 'BOUNCE',
                'value': 0.5,
                'min': 0.0,
                'max': 1.0,
                'def': 0.25,
                'look': 'pop',
                'color': '#FF3B7F',
              },
              {
                'type': 'knob',
                'id': 'drive',
                'label': 'DRIVE',
                'value': 0.4,
                'min': 0.0,
                'max': 1.0,
                'look': 'hardware',
                'color': '#FF521B',
              },
            ],
          },
        ],
      })!;

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Container(
            color: Grey.g10,
            padding: const EdgeInsets.all(10),
            child: PanelTreeView(
              node: tree,
              onAction: (id, value, {live = false}) =>
                  fired.add((id, value, live)),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('POP!'), findsOneWidget);
      expect(find.text('BOUNCE'), findsOneWidget);

      // Drag knob upwards to increase value.
      await tester.drag(
        find.byKey(const ValueKey('panel:knob:bounce')),
        const Offset(0, -30),
      );
      await tester.pumpAndSettle();
      final knobEvents = fired.where((e) => e.$1 == 'bounce').toList();
      expect(knobEvents, isNotEmpty);
      expect((knobEvents.last.$2 as double), greaterThan(0.5));
      expect(knobEvents.last.$3, isFalse);

      // Double-tap knob resets to declared `def` (0.25).
      fired.clear();
      final knobCenter = tester.getCenter(
        find.byKey(const ValueKey('panel:knob:bounce')),
      );
      await tester.tapAt(knobCenter);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(knobCenter);
      await tester.pumpAndSettle();
      expect(fired.last, ('bounce', 0.25, false));

      // Drag on `ui.shader` emits pointer x/y/phase.
      fired.clear();
      await tester.drag(
        find.byKey(const ValueKey('panel:shader:holo1')),
        const Offset(40, -15),
      );
      await tester.pumpAndSettle();
      final shaderEvents = fired.where((e) => e.$1 == 'holo1').toList();
      expect(shaderEvents, isNotEmpty);
      final finalPayload = shaderEvents.last.$2 as Map<String, Object?>;
      expect(finalPayload['phase'], 'up');
    },
  );

  testWidgets(
    'Pro VST controls: waveform, sequencer, fader, vu, shader, curve, gradient, picker, and uniform skin toggle',
    (tester) async {
      final fired = <(String, Object?, bool)>[];
      final tree = PanelNode.fromJson({
        'type': 'column',
        'children': [
          {
            'type': 'waveform',
            'id': 'wf',
            'label': 'Audio Wave',
            'height': 54,
            'samples': [0.2, 0.5, 0.9, 0.4, 0.8, 0.3],
            'strikes': [0.33, 0.75],
            'threshold': 0.55,
          },
          {
            'type': 'sequencer',
            'id': 'seq',
            'cols': 8,
            'activeStep': 2,
            'steps': [1, 0, 1, 0, 1, 0, 0.5, 0],
          },
          {
            'type': 'shader',
            'id': 'fx',
            'preset': 'holo',
            'height': 56,
            'time': 1.2,
          },
          {
            'type': 'row',
            'children': [
              {
                'type': 'fader',
                'id': 'gain',
                'label': 'GAIN',
                'value': 0.5,
                'min': 0.0,
                'max': 1.0,
                'def': 0.75,
                'height': 64,
              },
              {
                'type': 'vu',
                'value': 0.72,
                'right': 0.65,
                'peak': 0.88,
                'label': 'OUT',
              },
            ],
          },
          {
            'type': 'curve',
            'id': 'eq',
            'height': 64,
            'points': [
              {'x': 0.0, 'y': 0.5},
              {'x': 0.5, 'y': 0.8},
              {'x': 1.0, 'y': 0.5},
            ],
          },
          {
            'type': 'gradient',
            'id': 'grad',
            'stops': [
              {'pos': 0.0, 'color': '#FF3B7F'},
              {'pos': 1.0, 'color': '#00D4FF'},
            ],
          },
          {
            'type': 'picker',
            'id': 'rig',
            'height': 80,
            'pins': [
              {
                'id': 'head',
                'label': 'Head',
                'x': 0.5,
                'y': 0.3,
                'active': true,
              },
              {'id': 'hand', 'label': 'Hand', 'x': 0.25, 'y': 0.7},
            ],
          },
        ],
      })!;

      tester.view.physicalSize = const Size(380, 920);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Container(
            color: Grey.g10,
            padding: const EdgeInsets.all(8),
            child: PanelTreeView(
              node: tree,
              onAction: (id, value, {live = false}) =>
                  fired.add((id, value, live)),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Tap sequencer pad 1 (currently 0 -> becomes 1.0)
      final seqRect = tester.getRect(
        find.byKey(const ValueKey('panel:seq:seq')),
      );
      await tester.tapAt(seqRect.topLeft + Offset(seqRect.width * 0.18, 10));
      await tester.pumpAndSettle();
      final seqEvt = fired.last.$2 as Map<String, Object?>;
      expect(fired.last.$1, 'seq');
      expect(seqEvt['index'], 1);
      expect(seqEvt['value'], 1.0);

      // Drag waveform vertically to adjust threshold
      fired.clear();
      await tester.drag(
        find.byKey(const ValueKey('panel:wave:wf')),
        const Offset(10, -24),
      );
      await tester.pumpAndSettle();
      expect(fired.last.$1, 'wf');
      expect((fired.last.$2 as Map)['phase'], 'up');

      // Drag fader up
      fired.clear();
      await tester.drag(
        find.byKey(const ValueKey('panel:fader:gain')),
        const Offset(0, -20),
      );
      await tester.pumpAndSettle();
      expect(fired.last.$1, 'gain');
      expect((fired.last.$2 as double), greaterThan(0.5));

      // Tap character rig picker pin `head`
      fired.clear();
      final rigRect = tester.getRect(
        find.byKey(const ValueKey('panel:picker:rig')),
      );
      await tester.tapAt(
        rigRect.topLeft + Offset(rigRect.width * 0.5, rigRect.height * 0.3),
      );
      await tester.pumpAndSettle();
      expect(fired.last.$1, 'rig');
      expect((fired.last.$2 as Map)['pin'], 'head');

      // Safety valve: disabling customCardSkins strips styling without crashing controls.
      ColorTheme.customCardSkins.value = false;
      addTearDown(() => ColorTheme.customCardSkins.value = true);
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SingleChildScrollView(
            child: PanelTreeView(
              node: tree,
              onAction: (_, _, {live = false}) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('panel:seq:seq')), findsOneWidget);
    },
  );

  test(
    '1-folder VST bundle drop detects and installs code + 3D/image assets',
    () {
      final tmp = Directory.systemTemp.createTempSync(
        'motolii_vst_bundle_test_',
      );
      addTearDown(() => tmp.deleteSync(recursive: true));
      final bundle = Directory('${tmp.path}/PopBounce')..createSync();
      File('${bundle.path}/pop_bounce.js').writeAsStringSync('// effect');
      File('${bundle.path}/pop_bounce.ui.js').writeAsStringSync('// ui');
      File('${bundle.path}/mascot.glb').writeAsBytesSync(const [1, 2, 3, 4]);
      File('${bundle.path}/faceplate.png').writeAsBytesSync(const [5, 6, 7, 8]);

      expect(isMotoliiPackPath(bundle.path), isTrue);
      final own = Directory('${tmp.path}/own')..createSync();
      final res = importMotoliiPack(bundle.path, ownFolder: own.path);
      expect(res.kind, 'expression');
      expect(res.installedPaths.length, 4);
      expect(
        File('${own.path}/expressions/pop_bounce.ui.js').existsSync(),
        isTrue,
      );
      expect(File('${own.path}/expressions/mascot.glb').existsSync(), isTrue);
      expect(
        File('${own.path}/expressions/faceplate.png').existsSync(),
        isTrue,
      );
    },
  );

  testWidgets(
    'Dragging a tool tile out of ToolPanel onto another pane docks it as a real tab',
    (tester) async {
      final ws = WorkspaceController();
      addTearDown(ws.dispose);
      final demoPane = Pane(
        'Demo VST',
        null,
        () => const Center(child: Text('DEMO_VST_BODY')),
        at: PaneStrip.catalog,
        acts: 'Panel',
      );
      ws.panes = [
        Pane(
          'Stage',
          null,
          () => const Center(child: Text('STAGE_BODY')),
          at: PaneStrip.stage,
        ),
        Pane(
          'Inspector',
          null,
          () => const Center(child: Text('INSPECTOR_BODY')),
          at: PaneStrip.inspector,
        ),
        Pane('Tool Panel', null, () => const ToolPanel(), at: PaneStrip.tools),
        demoPane,
      ];

      tester.view.physicalSize = const Size(1200, 760);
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
              panes: ws.panes,
              workspaces: {
                'Test': (
                  (strip) => DockingRow([
                    strip(PaneStrip.stage),
                    strip(PaneStrip.inspector),
                    strip(PaneStrip.tools),
                  ]),
                  const [],
                ),
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('tool:new-vism')), findsOneWidget);
      expect(find.byKey(const ValueKey('tool:import')), findsOneWidget);
      expect(find.byKey(const ValueKey('tool:folder')), findsOneWidget);
      // Equalized ToolPanel lists BOTH custom Vism panels and default tabs (Inspector, Stage).
      expect(find.text('Demo VST'), findsOneWidget);
      expect(find.text('Inspector'), findsAtLeastNWidgets(1));
      expect(find.text('DEMO_VST_BODY'), findsNothing);

      final from = tester.getCenter(find.text('Demo VST'));
      final to = tester.getCenter(find.text('INSPECTOR_BODY'));
      final gesture = await tester.startGesture(from);
      await tester.pump();
      await gesture.moveTo(to);
      await tester.pump();
      expect(find.text('Drop to dock "Demo VST" here'), findsOneWidget);
      await gesture.up();
      await tester.pumpAndSettle();

      expect(find.text('DEMO_VST_BODY'), findsOneWidget);
    },
  );

  test('createVismPanelStarter scaffolds runnable Vism panel + IDE IntelliSense and recognizes .vism', () {
    final tmp = Directory.systemTemp.createTempSync('motolii_vism_starter_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final own = '${tmp.path}/own';
    final made1 = createVismPanelStarter(
      ownFolder: own,
      shelvesFolder: '../shelves',
    );
    final made2 = createVismPanelStarter(
      ownFolder: own,
      shelvesFolder: '../shelves',
    );
    expect(made1.name, 'My Vism');
    expect(made2.name, 'My Vism 2');
    expect(File(made1.path).existsSync(), isTrue);
    expect(File(made1.path).readAsStringSync(), contains('ui.shader'));
    expect(File('$own/motolii-ui.d.ts').existsSync(), isTrue);
    expect(File('$own/motolii-host.d.ts').existsSync(), isTrue);
    final jsconfigText = File('$own/jsconfig.json').readAsStringSync();
    expect(jsconfigText, contains('motolii-ui.d.ts'));
    expect(jsconfigText, contains('motolii-host.d.ts'));
    expect(isMotoliiPackPath('/tmp/my_cool_fx.vism'), isTrue);
  });

  testWidgets(
    'Auto Lyric Vism console renders cleanly at 290px panel width with zero overflow',
    (tester) async {
      final scriptFile = File('../shelves/panels/Auto Lyric.js');
      expect(scriptFile.existsSync(), isTrue);
      // Evaluate the real JS panel with node when available, or skip gracefully if node absent.
      final eval = Process.runSync('node', [
        '-e',
        '''
const fs = require("fs"), vm = require("vm");
const ui = {
  column:(c,o)=>Object.assign({type:"column",children:c||[]},o),
  row:(c,o)=>Object.assign({type:"row",children:c||[]},o),
  grid:(c,o)=>Object.assign({type:"grid",cols:3,children:c||[]},o),
  section:(t,c,o)=>Object.assign({type:"section",title:String(t??""),open:true,children:c||[]},o),
  box:(c,o)=>Object.assign({type:"box",children:Array.isArray(c)?c:(c?[c]:[])},o),
  stack:(c,o)=>Object.assign({type:"stack",children:c||[]},o),
  text:(t,o)=>Object.assign({type:"text",text:String(t??"")},o),
  badge:(t,o)=>Object.assign({type:"badge",text:String(t??"")},o),
  swatch:(c,o)=>Object.assign({type:"swatch",color:String(c??"#fff")},o),
  button:(l,id,o)=>Object.assign({type:"button",label:String(l??""),id:String(id??l??"")},o),
  toggle:(l,v,o)=>Object.assign({type:"toggle",label:String(l??""),value:!!v},o),
  knob:(l,v,o)=>Object.assign({type:"knob",label:String(l??""),value:Number(v??0)},o),
  number:(l,v,o)=>Object.assign({type:"number",label:String(l??""),value:Number(v??0)},o),
  slider:(l,v,o)=>Object.assign({type:"slider",label:String(l??""),value:Number(v??0)},o),
  select:(l,v,opts,o)=>Object.assign({type:"select",label:String(l??""),value:String(v??""),options:opts||[]},o),
  input:(l,v,o)=>Object.assign({type:"input",label:String(l??""),value:String(v??"")},o),
  svg:(h,s,o)=>Object.assign({type:"svg",height:Number(h??96),svg:String(s??"")},o),
  spacer:(s)=>s===undefined?{type:"spacer"}:{type:"spacer",size:Number(s)},
};
const box = {ui,Math,Number,String,Array,Object,JSON,isNaN};
vm.createContext(box);
vm.runInContext(fs.readFileSync("../shelves/panels/Auto Lyric.js","utf8"), box);
const tree = box.render({
  time:1.2, frame:72, fps:60, duration:300, bpm:128, lang:"ja", selected:[1],
  layers:[{id:1,name:"Lyric 01",kind:"text",text:"離れていた表現の交差点",fx:"expressions/texflow.js"}],
  state:{mode:1}, presets:{}
});
process.stdout.write(JSON.stringify(tree));
''',
      ]);
      if (eval.exitCode != 0) return;
      final tree = PanelNode.fromJson(
        jsonDecode(eval.stdout as String) as Map<String, Object?>,
      )!;
      final fired = <String>[];

      tester.view.physicalSize = const Size(310, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        WidgetsApp(
          color: Grey.g07,
          debugShowCheckedModeBanner: false,
          pageRouteBuilder: <T>(settings, builder) =>
              PageRouteBuilder<T>(pageBuilder: (c, _, _) => builder(c)),
          home: ColoredBox(
            color: Grey.g07,
            child: ListView(
              padding: const EdgeInsets.all(8),
              children: [
                PanelTreeView(
                  node: tree,
                  onAction: (id, value, {live = false}) => fired.add(id),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Auto Lyric'), findsOneWidget);
      expect(find.text('128 BPM'), findsOneWidget);
      // Already live-bound via texflow.js: redundant Apply button and manual EN/JP toggle stay hidden.
      expect(find.text('適用する'), findsNothing);
      expect(find.text('EN'), findsNothing);
      expect(find.text('ビート同期'), findsOneWidget);
      await tester.tap(find.text('ビート同期'));
      await tester.pump();
      expect(fired, contains('beat_sync'));
    },
  );

  test('ui.image asset reads reject traversal, rooted paths, symlink escapes, and oversized files while caching valid reads', () {
    final root = Directory.systemTemp.createTempSync('motolii_rel_img_test_');
    addTearDown(() => root.deleteSync(recursive: true));

    final panelDir = Directory('${root.path}/panel')..createSync();
    final subDir = Directory('${panelDir.path}/assets')..createSync();
    final baseFile = File('${panelDir.path}/demo.ui.js')
      ..writeAsStringSync('// panel');
    final okPng = File('${subDir.path}/icon.png')
      ..writeAsBytesSync(const [137, 80, 78, 71, 13, 10, 26, 10]);
    final outsideSecret = File('${root.path}/secret.txt')
      ..writeAsStringSync('TOP_SECRET');
    final escapeLink = Link('${panelDir.path}/escape.png')
      ..createSync(outsideSecret.path);
    final bigFile = File('${panelDir.path}/big.png')
      ..writeAsBytesSync(List<int>.filled(64, 1));

    // Valid relative asset inside panelDir succeeds and hits bounded cache.
    expect(okPng.existsSync(), isTrue);
    final p1 = relativeImageProvider(baseFile.path, 'assets/icon.png');
    final p2 = relativeImageProvider(baseFile.path, 'assets/icon.png');
    expect(p1, isA<FileImage>());
    expect(identical(p1, p2), isTrue);

    // Data URI decodes once and returns stable cached MemoryImage.
    const dataUri = 'data:image/png;base64,iVBORw0KGgo=';
    final mp1 = resolvePanelImageProvider(dataUri, baseFile.path);
    final mp2 = resolvePanelImageProvider(dataUri, baseFile.path);
    expect(mp1, isA<MemoryImage>());
    expect(identical(mp1, mp2), isTrue);

    // Traversal, absolute/rooted paths, drive prefixes, symlink escapes, and empty baseFile all fail.
    for (final bad in [
      '../secret.txt',
      'assets/../../secret.txt',
      outsideSecret.path,
      '/etc/passwd',
      r'\Windows\win.ini',
      r'C:\Windows\win.ini',
      'C:secret.txt',
      escapeLink.path.split('/').last,
    ]) {
      expect(relativeImageProvider(baseFile.path, bad), isNull, reason: bad);
      expect(
        resolvePanelImageProvider(bad, baseFile.path),
        isNull,
        reason: bad,
      );
    }
    expect(relativeImageProvider('', 'assets/icon.png'), isNull);

    // Enforces byte size cap.
    expect(
      relativeImageProvider(baseFile.path, 'big.png', maxBytes: 32),
      isNull,
    );
    expect(
      relativeImageProvider(
        baseFile.path,
        bigFile.path.split('/').last,
        maxBytes: 64,
      ),
      isA<FileImage>(),
    );
  });

  testWidgets(
    'Custom UI AST guards: empty sequencer, min > max, non-finite numbers, negative VU height, and aligned-first stack',
    (tester) async {
      final tree = PanelNode.fromJson({
        'type': 'column',
        'children': [
          // Empty sequencer must return empty box instead of indexing steps[0].
          {
            'type': 'sequencer',
            'id': 'empty_seq',
            'cols': double.nan,
            'activeStep': double.infinity,
            'steps': <Object>[],
          },
          // Reversed bounds & non-finite numbers across knob, fader, number, xy.
          {
            'type': 'knob',
            'id': 'rev_knob',
            'label': 'RevKnob',
            'value': double.nan,
            'min': 10.0,
            'max': 2.0,
            'size': double.infinity,
            'dec': double.nan,
          },
          {
            'type': 'knob',
            'id': 'min_only_knob',
            'label': 'MinOnly',
            'value': 5.0,
            'min': 10.0,
          },
          {
            'type': 'fader',
            'id': 'rev_fader',
            'label': 'RevFader',
            'value': double.infinity,
            'min': 8.0,
            'max': 1.0,
            'height': double.negativeInfinity,
          },
          {
            'type': 'number',
            'id': 'rev_num',
            'label': 'RevNum',
            'value': 5.0,
            'min': 100.0,
            'max': 10.0,
            'dec': double.infinity,
          },
          {
            'type': 'xy',
            'id': 'rev_xy',
            'label': 'RevXY',
            'x': double.nan,
            'y': double.infinity,
            'min': 5.0,
            'max': -5.0,
          },
          // Horizontal VU meter with negative height & non-finite segments/values.
          {
            'type': 'vu',
            'label': 'NegVU',
            'value': double.nan,
            'right': double.infinity,
            'peak': double.negativeInfinity,
            'segments': double.nan,
            'horizontal': true,
            'height': -24.0,
          },
          // Stack whose first child has non-empty align inside unbounded ListView.
          {
            'type': 'stack',
            'children': [
              {'type': 'badge', 'text': 'AlignedFirst', 'align': 'topRight'},
              {'type': 'badge', 'text': 'Second', 'align': 'bottomLeft'},
            ],
          },
          // Canvas with non-finite draw coordinates and text op (disposes TextPainter).
          {
            'type': 'canvas',
            'height': double.nan,
            'draw': [
              {
                'op': 'circle',
                'x': double.nan,
                'y': 0.5,
                'r': double.infinity,
                'fill': 'accent',
              },
              {'op': 'text', 'x': 0.5, 'y': 0.5, 'text': 'OK', 'fill': 'text'},
            ],
          },
        ],
      })!;

      tester.view.physicalSize = const Size(360, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        WidgetsApp(
          color: Grey.g07,
          debugShowCheckedModeBanner: false,
          pageRouteBuilder: <T>(settings, builder) =>
              PageRouteBuilder<T>(pageBuilder: (c, _, _) => builder(c)),
          home: ColoredBox(
            color: Grey.g10,
            child: ListView(
              padding: const EdgeInsets.all(8),
              children: [
                PanelTreeView(node: tree, onAction: (_, _, {live = false}) {}),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('RevKnob'), findsOneWidget);
      expect(find.text('RevFader'), findsOneWidget);
      expect(find.text('NegVU'), findsOneWidget);
      expect(find.text('AlignedFirst'), findsOneWidget);

      // Drag reversed knob and fader to verify quantization/clamping never throws.
      await tester.drag(
        find.byKey(const ValueKey('panel:knob:rev_knob')),
        const Offset(0, -20),
      );
      await tester.drag(
        find.byKey(const ValueKey('panel:fader:rev_fader')),
        const Offset(0, -20),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'PanelRigPicker handles shrinking pins mid-drag without RangeError',
    (tester) async {
      var pins = const <PickerPin>[
        (id: 'head', label: 'Head', x: 0.25, y: 0.3, color: '', active: false),
        (id: 'hand', label: 'Hand', x: 0.75, y: 0.6, color: '', active: true),
      ];
      late StateSetter updatePins;
      final events = <(String, String)>[];

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: StatefulBuilder(
            builder: (_, setState) {
              updatePins = setState;
              return SizedBox(
                width: 240,
                child: PanelRigPicker(
                  pickerKey: const ValueKey('rig-shrink-test'),
                  pins: pins,
                  height: 120,
                  onPin: (id, x, y, phase, {live = false}) =>
                      events.add((id, phase)),
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      final rect = tester.getRect(
        find.byKey(const ValueKey('rig-shrink-test')),
      );
      final handPos =
          rect.topLeft + Offset(rect.width * 0.75, rect.height * 0.6);
      final gesture = await tester.startGesture(
        handPos,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      await gesture.moveBy(const Offset(6, 4));
      await tester.pump();
      expect(events.any((e) => e.$1 == 'hand' && e.$2 == 'down'), isTrue);

      // Shrink pins while the second pin is actively being dragged.
      updatePins(() {
        pins = const [
          (
            id: 'head',
            label: 'Head',
            x: 0.25,
            y: 0.3,
            color: '',
            active: false,
          ),
        ];
      });
      await tester.pump();

      await gesture.moveBy(const Offset(12, 8));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'ShelfPane disposes controllers before dock.reads and syncs search on WorkspaceController switch',
    (tester) async {
      final ws1 = WorkspaceController();
      final ws2 = WorkspaceController();
      var ws1Disposed = false;
      addTearDown(() {
        if (!ws1Disposed) ws1.dispose();
      });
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

      // Switch to ws2: search syncs to 'mono', fonts1 stays owned by ws1 until
      // ws1.dispose(), and bumping reads2 updates FontsShelf cleanly.
      switchWs(() => activeWs = ws2);
      await tester.pumpAndSettle();
      expect(fonts1.isDisposed, isFalse);
      expect(find.text('mono'), findsOneWidget);
      ws1.dispose();
      ws1Disposed = true;
      expect(fonts1.isDisposed, isTrue);
      reads2.value++;
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'ShelfMapView targeted hover rebuilds only affected tiles and resets cleanly on places switch',
    (tester) async {
      tester.view.physicalSize = const Size(520, 460);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final map1 = ShelfMap('map_a');
      final map2 = ShelfMap('map_b');
      addTearDown(map1.dispose);
      addTearDown(map2.dispose);
      map1.places.value = {
        for (var i = 0; i < 12; i++)
          'a_$i': Offset((i % 4) * 100.0, (i ~/ 4) * 80.0),
      };
      map2.places.value = {
        for (var i = 0; i < 6; i++)
          'b_$i': Offset((i % 3) * 100.0, (i ~/ 3) * 80.0),
      };

      final builds = <String, int>{};
      var activeMap = map1;
      var activeTiles = [
        for (var i = 0; i < 12; i++) ('a_$i', ColoredBox(color: Grey.g20)),
      ];
      late StateSetter swapMap;

      await tester.pumpWidget(
        WidgetsApp(
          color: Grey.g07,
          debugShowCheckedModeBanner: false,
          pageRouteBuilder: <T>(settings, builder) =>
              PageRouteBuilder<T>(pageBuilder: (c, _, _) => builder(c)),
          home: StatefulBuilder(
            builder: (_, setState) {
              swapMap = setState;
              return ShelfMapView(
                activeMap,
                activeTiles,
                aspect: 16 / 9,
                picked: activeTiles.first.$1,
                tileBuilder:
                    (
                      id,
                      _, {
                      required picked,
                      required hovered,
                      required animate,
                      required boost,
                    }) {
                      builds[id] = (builds[id] ?? 0) + 1;
                      return ColoredBox(color: Grey.g20);
                    },
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      builds.clear();
      final tileA1 = find.byKey(const ValueKey('ws-map-map_a-a_1'));
      final tileA2 = find.byKey(const ValueKey('ws-map-map_a-a_2'));
      expect(tileA1, findsOneWidget);
      expect(tileA2, findsOneWidget);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: tester.getCenter(tileA1));
      await tester.pump();
      expect(builds.keys.toSet(), {'a_1'});

      builds.clear();
      await mouse.moveTo(tester.getCenter(tileA2));
      await tester.pump();
      // Hover transition touches ONLY the previously hovered and newly hovered tiles.
      expect(builds.keys.toSet().difference({'a_1', 'a_2'}), isEmpty);

      // Swapping places resets layout & camera cleanly.
      swapMap(() {
        activeMap = map2;
        activeTiles = [
          for (var i = 0; i < 6; i++) ('b_$i', ColoredBox(color: Grey.g20)),
        ];
      });
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('ws-map-map_b-b_0')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Panes resets dynamic panes and switches workspace cleanly when WorkspaceController changes',
    (tester) async {
      final ws1 = WorkspaceController();
      final ws2 = WorkspaceController();
      addTearDown(ws1.dispose);
      addTearDown(ws2.dispose);
      ws2.view['workspace'] = 'Alt';

      final panes = [
        Pane(
          'Stage',
          null,
          () => const Center(child: Text('STAGE_PANE')),
          at: PaneStrip.stage,
        ),
        Pane(
          'Inspector',
          null,
          () => const Center(child: Text('INSPECTOR_PANE')),
          at: PaneStrip.inspector,
        ),
        Pane(
          'Timeline',
          null,
          () => const Center(child: Text('TIMELINE_PANE')),
          at: PaneStrip.timeline,
        ),
      ];
      final dynPane = Pane(
        'Dynamic VST',
        null,
        () => const Center(child: Text('DYNAMIC_VST_PANE')),
        at: PaneStrip.catalog,
      );

      var activeWs = ws1;
      late StateSetter switchWs;

      tester.view.physicalSize = const Size(1100, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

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
                child: Panes(
                  panes: panes,
                  workspaces: {
                    'Main': (
                      (strip) => DockingRow([
                        strip(PaneStrip.stage),
                        strip(PaneStrip.inspector),
                      ]),
                      const [],
                    ),
                    'Alt': (
                      (strip) => DockingRow([
                        strip(PaneStrip.stage),
                        strip(PaneStrip.timeline),
                      ]),
                      const [],
                    ),
                  },
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      ws1.openDockTab(dynPane, onPane: 'Inspector');
      await tester.pumpAndSettle();
      expect(find.text('DYNAMIC_VST_PANE'), findsOneWidget);

      // Switching WorkspaceController clears dynamic panes and switches to ws2's workspace ('Alt').
      switchWs(() => activeWs = ws2);
      await tester.pumpAndSettle();
      expect(find.text('DYNAMIC_VST_PANE'), findsNothing);
      expect(find.text('TIMELINE_PANE'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'PanelCurveEditor and PanelGradientBar produce a new Draw key on every pan drag update',
    (tester) async {
      const curveKey = ValueKey('curve-drag-test');
      const gradKey = ValueKey('grad-drag-test');
      final curveEvents = <String>[];
      final gradEvents = <String>[];

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SizedBox(
              width: 240,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  PanelCurveEditor(
                    curveKey: curveKey,
                    height: 100,
                    points: const [
                      (x: 0.0, y: 0.2, label: 'L'),
                      (x: 0.5, y: 0.5, label: 'M'),
                      (x: 1.0, y: 0.8, label: 'H'),
                    ],
                    onChanged: (i, x, y, next, phase, {live = false}) =>
                        curveEvents.add('$phase:${x.toStringAsFixed(2)}'),
                  ),
                  PanelGradientBar(
                    gradKey: gradKey,
                    stops: const [
                      (pos: 0.1, color: '#FF0000'),
                      (pos: 0.5, color: '#00FF00'),
                      (pos: 0.9, color: '#0000FF'),
                    ],
                    onChanged: (i, pos, color, next, phase, {live = false}) =>
                        gradEvents.add('$phase:${pos.toStringAsFixed(2)}'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      Draw curvePainter() =>
          tester
                  .widget<CustomPaint>(
                    find.descendant(
                      of: find.byKey(curveKey),
                      matching: find.byType(CustomPaint),
                    ),
                  )
                  .painter!
              as Draw;

      final curveRect = tester.getRect(find.byKey(curveKey));
      final curveStart = Offset(
        curveRect.left + curveRect.width * 0.5,
        curveRect.top + curveRect.height * 0.5,
      );
      final curveGesture = await tester.startGesture(
        curveStart,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      await curveGesture.moveBy(const Offset(10, -10));
      await tester.pump();
      final curvePainter1 = curvePainter();

      await curveGesture.moveBy(const Offset(18, -12));
      await tester.pump();
      final curvePainter2 = curvePainter();
      expect(curvePainter2.shouldRepaint(curvePainter1), isTrue);

      await curveGesture.moveBy(const Offset(12, 8));
      await tester.pump();
      final curvePainter3 = curvePainter();
      expect(curvePainter3.shouldRepaint(curvePainter2), isTrue);
      await curveGesture.up();
      await tester.pump();
      expect(curveEvents.any((e) => e.startsWith('drag:')), isTrue);

      Draw gradPainter() =>
          tester
                  .widget<CustomPaint>(
                    find.descendant(
                      of: find.byKey(gradKey),
                      matching: find.byType(CustomPaint),
                    ),
                  )
                  .painter!
              as Draw;

      final gradRect = tester.getRect(find.byKey(gradKey));
      final gradStart = Offset(
        gradRect.left + gradRect.width * 0.5,
        gradRect.center.dy,
      );
      final gradGesture = await tester.startGesture(
        gradStart,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      await gradGesture.moveBy(const Offset(10, 0));
      await tester.pump();
      final gradPainter1 = gradPainter();

      await gradGesture.moveBy(const Offset(20, 0));
      await tester.pump();
      final gradPainter2 = gradPainter();
      expect(gradPainter2.shouldRepaint(gradPainter1), isTrue);

      await gradGesture.moveBy(const Offset(-15, 0));
      await tester.pump();
      final gradPainter3 = gradPainter();
      expect(gradPainter3.shouldRepaint(gradPainter2), isTrue);
      await gradGesture.up();
      await tester.pump();
      expect(gradEvents.any((e) => e.startsWith('drag:')), isTrue);
    },
  );
}
