// Golden: Ease Speed Graph with Sibling Velocity Peaks + Text Path / Pivot /
// Mask & Per-Letter Transform Strip (Dark & Light).
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/cards/text/text_path_controls.dart';
import 'package:motolii/inspector/cards/text/text_transform_strip.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_host.dart';
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/skin/layer_colors.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/painting/font_files.dart' show loadFontFile;
import 'package:motolii/workspace/easing/ease.dart';
import 'package:motolii/workspace/tool_panel/ease/ease_graph.dart';
import 'package:motolii/workspace/tool_panel/ease/ease_side.dart';
import 'package:motolii/workspace/tool_panel/ease/ease_speed.dart';

const _textParams = <String, Parameter>{
  'text_path': Parameter(
    id: 'text_path',
    label: 'Path',
    look: ParameterLook.scrub,
    unit: 'words',
  ),
  'text_path_bend': Parameter(
    id: 'text_path_bend',
    label: 'Bend',
    look: ParameterLook.bipolar,
    min: -100,
    max: 100,
    def: 0,
    unit: '%',
  ),
  'text_path_fit': Parameter(
    id: 'text_path_fit',
    label: 'Path fit',
    look: ParameterLook.choice,
    options: ['Flow', 'Fit'],
  ),
  'copy_on': Parameter(
    id: 'copy_on',
    label: 'Guide',
    look: ParameterLook.choice,
    options: ['None', 'Curve Path', 'Ribbon'],
  ),
  'copy_on_offset': Parameter(
    id: 'copy_on_offset',
    label: 'Offset',
    look: ParameterLook.bipolar,
    min: -100,
    max: 100,
    def: 0,
    unit: '%',
  ),
  'text_pivot': Parameter(
    id: 'text_pivot',
    label: 'Pivot',
    look: ParameterLook.bipolar,
    min: -100,
    max: 100,
    def: 0,
    unit: '%',
  ),
  'text_clip': Parameter(
    id: 'text_clip',
    label: 'Mask',
    look: ParameterLook.choice,
    options: ['None', 'Line', 'Letter'],
  ),
  'stagger': Parameter(
    id: 'stagger',
    label: 'Delay',
    look: ParameterLook.scrub,
    min: 0,
    max: 3,
    def: 0,
    unit: 's',
  ),
  'stagger_mode': Parameter(
    id: 'stagger_mode',
    label: 'Timing',
    look: ParameterLook.choice,
    options: ['Total', 'Step'],
  ),
  'stagger_from': Parameter(
    id: 'stagger_from',
    label: 'From',
    look: ParameterLook.choice,
    options: ['Start', 'Centre', 'End', 'Edges'],
  ),
};

List<SiblingVelocity> _mockSiblings() {
  final rot = evaluateEaseSpeed(
    const Ease(EaseKind.bezier, Offset(0.62, 0.0), Offset(0.38, 1.0)),
    steps: 64,
  );
  final scl = evaluateEaseSpeed(
    const Ease(EaseKind.bezier, Offset(0.18, 0.0), Offset(0.55, 1.0)),
    steps: 64,
  );
  return [
    SiblingVelocity(
      name: 'rotate',
      shortLabel: 'Rot',
      color: layerLabelColor(2, colorIndex: 4, chosen: const {}),
      points: [for (final s in rot.samples) Offset(s.u, s.speed)],
      peakU: rot.peakU,
      peakSpeed: rot.peakSpeed,
    ),
    SiblingVelocity(
      name: 'scale_x',
      shortLabel: 'Scale X',
      color: layerLabelColor(3, colorIndex: 7, chosen: const {}),
      points: [for (final s in scl.samples) Offset(s.u, s.speed)],
      peakU: scl.peakU,
      peakSpeed: scl.peakSpeed,
    ),
  ];
}

Widget _inspectorBox({
  required Map<String, double> numbers,
  required Map<String, String> words,
  required Widget Function(InspectorValues doc) child,
}) {
  final doc = InspectorValues(LayerKind.text);
  for (final e in numbers.entries) {
    doc.set(e.key, e.value);
  }
  for (final e in words.entries) {
    doc.strings[e.key] = e.value;
  }
  final live = ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>(
    (numbers, const {}),
  );
  return Container(
    width: 320,
    padding: const EdgeInsets.all(10),
    decoration: BoxDecoration(
      color: WindowTokens.card,
      borderRadius: Shape.round(8),
      border: Border.all(color: WindowTokens.line),
    ),
    child: InspectorHost(
      layer: const InspectedLayer(
        kind: LayerKind.text,
        title: 'Typography',
        cards: [],
      ),
      snapshot: InspectorSnapshot(
        numbers: numbers,
        words: words,
        flags: const {},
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
      child: child(doc),
    ),
  );
}

void main() {
  setUpAll(() async {
    await loadFontFile('assets/Inter-Regular.ttf');
    await loadFontFile('assets/Inter-Medium.ttf');
    await loadFontFile('assets/Inter-SemiBold.ttf');
  });

  Future<void> pumpSheet(WidgetTester tester, Shade shade) async {
    Grey.shade.value = shade;
    addTearDown(() => Grey.shade.value = Shade.dark);
    final ease = const Ease(
      EaseKind.bezier,
      Offset(0.62, 0.0),
      Offset(0.38, 1.0),
    );
    final sibs = _mockSiblings();
    tester.view.physicalSize = const Size(1120, 500);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ColoredBox(
          color: Grey.g07,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Column 1: Value Graph with 9% speed silhouette
                Container(
                  width: 320,
                  height: 240,
                  decoration: BoxDecoration(
                    color: WindowTokens.card,
                    borderRadius: Shape.round(8),
                    border: Border.all(color: WindowTokens.line),
                  ),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 34,
                        child: EaseLeft(
                          speedMode: false,
                          onToggleSpeed: () {},
                          menu: const [],
                        ),
                      ),
                      Expanded(
                        child: EaseGraph(
                          ease: ease,
                          span: null,
                          frame: 12,
                          onChanged: (_) {},
                          speedMode: false,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 14),
                // Column 2: Speed Graph with Sibling Velocity Peaks & alignment guide
                Container(
                  width: 360,
                  height: 240,
                  decoration: BoxDecoration(
                    color: WindowTokens.card,
                    borderRadius: Shape.round(8),
                    border: Border.all(color: WindowTokens.line),
                  ),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 34,
                        child: EaseLeft(
                          speedMode: true,
                          onToggleSpeed: () {},
                          showSiblings: true,
                          hasSiblings: true,
                          onToggleSiblings: () {},
                          menu: const [],
                        ),
                      ),
                      Expanded(
                        child: EaseGraph(
                          ease: ease,
                          span: null,
                          frame: 12,
                          onChanged: (_) {},
                          speedMode: true,
                          siblings: sibs,
                          speedScale: const SpeedScale(
                            factor: 320,
                            unit: 'px/s',
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 14),
                // Column 3: Text Path + Pivot/Mask + Per-Letter Transform Strip
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _inspectorBox(
                      numbers: {
                        InspectorKey.value('copy_on'): 1,
                        InspectorKey.value('copy_on_offset'): 12,
                        InspectorKey.value('text_path_fit'): 1,
                        InspectorKey.value('text_pivot'): -100,
                        InspectorKey.value('text_clip'): 2,
                        InspectorKey.value('stagger'): 0.06,
                        InspectorKey.value('stagger_mode'): 1,
                        InspectorKey.value('stagger_from'): 1,
                      },
                      words: {InspectorKey.value('text_path'): 'layer'},
                      child: (doc) => Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          TextPathControls(doc: doc, layer: _textParams),
                          TextMotionControls(doc: doc, layer: _textParams),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    Container(
                      width: 320,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: WindowTokens.card,
                        borderRadius: Shape.round(8),
                        border: Border.all(color: WindowTokens.line),
                      ),
                      child: TextTransformStrip(
                        value: const GlyphTransformState(
                          tx: 0.25,
                          ty: -0.15,
                          rot: 15,
                          sx: 1.2,
                          sy: 1.2,
                          skx: 8,
                        ),
                        onChanged: (_) {},
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('speed graph & text path controls dark', (tester) async {
    await pumpSheet(tester, Shade.dark);
    await expectLater(
      find.byType(ColoredBox).first,
      matchesGoldenFile('goldens/speed_graph_and_text_path_dark.png'),
    );
  });

  testWidgets('speed graph & text path controls light', (tester) async {
    await pumpSheet(tester, Shade.light);
    await expectLater(
      find.byType(ColoredBox).first,
      matchesGoldenFile('goldens/speed_graph_and_text_path_light.png'),
    );
  });
}
