// Disposable headless UI snapshot harness for visual inspection (never golden-compared, never committed).
// Run via: ./app/tool/snap.sh [filter] -> writes PNGs to gitignored app/build/snap/.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_host.dart';
import 'package:motolii/inspector/inspector_panel.dart';
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/workspace/state/layer.dart' as ws_layer;
import 'package:motolii/workspace/timeline/timeline_labels.dart';
import 'package:motolii/workspace/timeline/timeline_paint.dart';

const _filter = String.fromEnvironment('MOTOLII_SNAP');
final _outDir = Directory('build/snap');

Future<void> _loadFonts() async {
  Future<void> loadFamily(String family, List<String> paths) async {
    final loader = FontLoader(family);
    for (final path in paths) {
      final file = File(path);
      if (file.existsSync()) {
        final bytes = file.readAsBytesSync();
        loader.addFont(Future.value(bytes.buffer.asByteData()));
      }
    }
    await loader.load();
  }

  await loadFamily('Inter', [
    'fonts/Inter-Regular.ttf',
    'fonts/Inter-Italic.ttf',
    'fonts/Inter-Medium.ttf',
    'fonts/Inter-SemiBold.ttf',
    'fonts/Inter-Bold.ttf',
  ]);
  await loadFamily('Noto Sans JP', ['fonts/NotoSansJP-Regular.otf']);
}

List<CardDeclaration> _sampleCards() => [
  CardDeclaration.fromParams('Transform', const [
    Parameter(
      id: 'space',
      label: 'Space',
      look: ParameterLook.choice,
      min: 0,
      max: 2,
      def: 1,
      options: ['2d', '2.5d', '3d'],
    ),
    Parameter(
      id: 'parent',
      label: 'Parent',
      look: ParameterLook.choice,
      min: 0,
      max: 1,
      def: 0,
      options: ['None', 'Title'],
    ),
    Parameter(
      id: 'x',
      label: 'Position X',
      look: ParameterLook.bipolar,
      min: -3840,
      max: 3840,
      def: 960,
      unit: 'px',
    ),
    Parameter(
      id: 'y',
      label: 'Position Y',
      look: ParameterLook.bipolar,
      min: -2160,
      max: 2160,
      def: 540,
      unit: 'px',
    ),
    Parameter(
      id: 'z',
      label: 'Position Z',
      look: ParameterLook.bipolar,
      min: -5000,
      max: 5000,
      def: 0,
      unit: 'px',
    ),
    Parameter(
      id: 'scale_x',
      label: 'Scale X',
      look: ParameterLook.bar,
      min: 0,
      max: 400,
      def: 100,
      unit: '%',
    ),
    Parameter(
      id: 'scale_y',
      label: 'Scale Y',
      look: ParameterLook.bar,
      min: 0,
      max: 400,
      def: 100,
      unit: '%',
    ),
    Parameter(
      id: 'scale_z',
      label: 'Scale Z',
      look: ParameterLook.bar,
      min: 0,
      max: 400,
      def: 0,
      unit: '%',
    ),
    Parameter(
      id: 'rotate',
      label: 'Rotation',
      look: ParameterLook.angle,
      min: -360,
      max: 360,
      def: 0,
      unit: '°',
    ),
    Parameter(
      id: 'opacity',
      label: 'Opacity',
      look: ParameterLook.percent,
      min: 0,
      max: 100,
      def: 100,
      unit: '%',
    ),
  ], toneOf: () => Grey.g56),
  CardDeclaration.fromParams('Blending', const [
    Parameter(
      id: 'blend',
      label: 'Blend',
      look: ParameterLook.choice,
      min: 0,
      max: 3,
      def: 0,
      options: ['normal', 'multiply', 'screen', 'overlay'],
    ),
    Parameter(
      id: 'clip_matte',
      label: 'Clip to below',
      look: ParameterLook.toggle,
      min: 0,
      max: 1,
      def: 0,
    ),
  ], toneOf: () => Grey.g56),
  CardDeclaration.fromParams('Fill', const [
    Parameter(
      id: 'fill',
      label: 'Fill',
      look: ParameterLook.color,
      unit: 'colours',
      defaultColor: '#D64550',
    ),
    Parameter(
      id: 'gradient',
      label: 'Gradient',
      look: ParameterLook.choice,
      min: 0,
      max: 1,
      def: 0,
      options: ['linear', 'radial'],
    ),
    Parameter(
      id: 'stroke',
      label: 'Stroke',
      look: ParameterLook.color,
      unit: 'colours',
      defaultColor: '#FFFFFF',
    ),
    Parameter(
      id: 'stroke_width',
      label: 'Stroke width',
      look: ParameterLook.bar,
      min: 0,
      max: 16,
      def: 0,
      unit: 'px',
    ),
  ], toneOf: () => Grey.g56),
];

Future<void> _capture(
  WidgetTester tester, {
  required String name,
  required Size size,
  required Shade shade,
  required Widget child,
}) async {
  if (_filter.isNotEmpty && !name.contains(_filter)) return;
  final prevShade = Grey.shade.value;
  Grey.shade.value = shade;
  tester.view.physicalSize = size * 2;
  tester.view.devicePixelRatio = 2;
  addTearDown(() {
    Grey.shade.value = prevShade;
    tester.view.reset();
  });

  final key = GlobalKey();
  await tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: DefaultTextStyle(
        style: TextStyle(
          fontFamily: 'Inter',
          fontFamilyFallback: const ['Noto Sans JP'],
          color: Grey.g91,
          fontSize: 12,
        ),
        child: RepaintBoundary(
          key: key,
          child: ColoredBox(color: Grey.g07, child: child),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(
    tester.takeException(),
    isNull,
    reason: '$name had layout/paint error',
  );

  final boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final png = await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      return data!.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  });
  expect(png, isNotNull, reason: 'PNG capture failed for $name');

  _outDir.createSync(recursive: true);
  final file = File('${_outDir.path}/$name.png')..writeAsBytesSync(png!);
  // ignore: avoid_print
  print('SNAP: ${file.absolute.path}');
}

Widget _inspectorSample(
  ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)> live,
) => InspectorHost(
  layer: InspectedLayer(
    kind: LayerKind.shape,
    title: 'Rect 矩形テスト',
    cards: _sampleCards(),
  ),
  snapshot: const InspectorSnapshot(
    numbers: {'space': 1, 'x': 730, 'y': 953, 'scale_x': 100, 'scale_y': 100},
    words: {'fill': '#D64550,#F07A82,#E6B8BC'},
  ),
  actions: const CardActions(),
  edits: InspectorEdits(
    onValues: (_, {required live}) {},
    onDrop: () {},
    onKey: (_, _) {},
    onWords: (_, {required live}) => true,
    onAnimateAll: (_) {},
    together: (tells) => tells(),
    onRoute: (_) {},
    onAim: (_) {},
  ),
  live: live,
  child: const InspectorPanel(width: 380, height: 600),
);

List<CardDeclaration> _compositingCards({required double maskDefault}) => [
  CardDeclaration.fromParams('Group', [
    const Parameter(
      id: 'group_apply',
      label: 'Apply',
      look: ParameterLook.choice,
      min: 0,
      max: 1,
      def: 0,
      options: ['composite', 'each'],
    ),
    Parameter(
      id: 'group_mask',
      label: 'Mask',
      look: ParameterLook.choice,
      min: 0,
      max: 2,
      def: maskDefault,
      options: const ['none', 'mask', 'exclude'],
    ),
    const Parameter(
      id: 'group_links',
      label: 'Links',
      look: ParameterLook.choice,
      min: 0,
      max: 0,
      def: 0,
    ),
  ], toneOf: () => Grey.g56),
  CardDeclaration.fromParams('Fill', const [
    Parameter(
      id: 'fill',
      label: 'Fill',
      look: ParameterLook.color,
      unit: 'colours',
      defaultColor: '#3B82F6',
    ),
    Parameter(
      id: 'stroke',
      label: 'Stroke',
      look: ParameterLook.color,
      unit: 'colours',
      defaultColor: '#FFFFFF',
    ),
    Parameter(
      id: 'stroke_width',
      label: 'Stroke width',
      look: ParameterLook.bar,
      min: 0,
      max: 16,
      def: 2,
      unit: 'px',
    ),
  ], toneOf: () => Grey.g56),
];

InspectorEdits _noopEdits() => InspectorEdits(
  onValues: (_, {required live}) {},
  onDrop: () {},
  onKey: (_, _) {},
  onWords: (_, {required live}) => true,
  onAnimateAll: (_) {},
  together: (tells) => tells(),
  onRoute: (_) {},
  onAim: (_) {},
);

Widget _compositingRestSample(
  ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)> live,
) => InspectorHost(
  layer: InspectedLayer(
    kind: LayerKind.shape,
    title: 'Clean Desk (Resting)',
    cards: _compositingCards(maskDefault: 0),
  ),
  snapshot: const InspectorSnapshot(
    numbers: {'v_group_apply': 0, 'v_group_mask': 0, 'v_stroke_width': 2},
    words: {'v_fill': '#3b82f6', 'v_stroke': '1e2430'},
  ),
  actions: const CardActions(),
  edits: _noopEdits(),
  live: live,
  child: const InspectorPanel(width: 380, height: 340),
);

Widget _compositingActiveSample(
  ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)> live,
) => Column(
  crossAxisAlignment: CrossAxisAlignment.stretch,
  children: [
    Expanded(
      child: InspectorHost(
        layer: InspectedLayer(
          kind: LayerKind.shape,
          title: 'Lens & Group',
          cards: _compositingCards(maskDefault: 1),
        ),
        snapshot: const InspectorSnapshot(
          numbers: {'v_group_apply': 0, 'v_group_mask': 1, 'v_stroke_width': 2},
          words: {'v_fill': 'behind', 'v_stroke': '1e2430'},
        ),
        actions: const CardActions(),
        edits: _noopEdits(),
        live: live,
        child: const InspectorPanel(width: 380, height: 340),
      ),
    ),
    Container(
      color: Grey.g10,
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TimelineLabelRow(
            index: 0,
            depth: 0,
            row: const TimelineRow(
              id: 1,
              name: 'Title Mask',
              kind: ws_layer.LayerKind.group,
              inF: 0,
              outF: 120,
              keys: [],
              picked: {},
              groupCount: 2,
              groupRole: 'Mask',
              selected: true,
            ),
            hidden: false,
            solo: false,
            lanes: true,
            onLanes: () {},
            onSelect: () {},
            onEye: () {},
            onSolo: () {},
            onLock: () {},
            clip: false,
            onClip: () {},
          ),
          TimelineLabelRow(
            index: 1,
            depth: 1,
            row: const TimelineRow(
              id: 2,
              name: 'Wave Lens',
              kind: ws_layer.LayerKind.shape,
              form: 'circle',
              copyBehind: true,
              inF: 0,
              outF: 120,
              keys: [],
              picked: {},
            ),
            hidden: false,
            solo: false,
            lanes: null,
            onLanes: () {},
            onSelect: () {},
            onEye: () {},
            onSolo: () {},
            onLock: () {},
            clip: false,
            onClip: () {},
          ),
          TimelineLabelRow(
            index: 2,
            depth: 0,
            row: const TimelineRow(
              id: 3,
              name: 'Badges',
              kind: ws_layer.LayerKind.group,
              inF: 0,
              outF: 120,
              keys: [],
              picked: {},
              groupCount: 3,
              groupRole: 'Each',
            ),
            hidden: false,
            solo: false,
            lanes: false,
            onLanes: () {},
            onSelect: () {},
            onEye: () {},
            onSolo: () {},
            onLock: () {},
            clip: false,
            onClip: () {},
          ),
        ],
      ),
    ),
  ],
);

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await _loadFonts();
  });

  for (final shade in Shade.values) {
    final name = 'inspector_${shade.name}';
    testWidgets('snap $name', (tester) async {
      final live =
          ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>((
            const {},
            const {},
          ));
      addTearDown(live.dispose);
      await _capture(
        tester,
        name: name,
        size: const Size(380, 600),
        shade: shade,
        child: _inspectorSample(live),
      );
    });

    final compRest = 'compositing_rest_${shade.name}';
    testWidgets('snap $compRest', (tester) async {
      final live =
          ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>((
            const {},
            const {},
          ));
      addTearDown(live.dispose);
      await _capture(
        tester,
        name: compRest,
        size: const Size(380, 340),
        shade: shade,
        child: _compositingRestSample(live),
      );
    });

    final compName = 'compositing_${shade.name}';
    testWidgets('snap $compName', (tester) async {
      final live =
          ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>((
            const {},
            const {},
          ));
      addTearDown(live.dispose);
      await _capture(
        tester,
        name: compName,
        size: const Size(380, 480),
        shade: shade,
        child: _compositingActiveSample(live),
      );
    });
  }
}
