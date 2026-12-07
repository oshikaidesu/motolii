// Golden: Single-Rule Continuous Detent & Wire UX (Dark & Light modes + Greeking).
// Showcases:
//   Col 1: Path-Morph badges, On-Skin wavy rails, Continuous Detent Morphing (`0.42` ○↔★),
//          On-Skin Depth rail, and whisper-thin WireLinksStrip (zero Macro Popover).
//   Col 2: Single-Object ValuesCard Inspector (Pixel Glow, Temporal, Field Bus).
//   Col 3: Single-Selection Wire Inspector (ObjectMorphWireCard + PropertyWireCard)
//          and Number-Free Timeline X-Ray jumping over unrelated middle layers.
// Run with:
//   flutter test --dart-define=MOTOLII_RUN_EVERY_TEST=yes --update-goldens test/golden/path_morph_signal_cards_golden_test.dart
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/controls/signal_pipe_parser.dart';
import 'package:motolii/inspector/controls/signal_port_popover.dart';
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_host.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/values_card.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/controls.dart' show Segmented;
import 'package:motolii/widgets/path_morph_shapes.dart';
import 'package:motolii/workspace/timeline/timeline_xray_wires.dart';

import '../main_tests_only.dart';

const _motionFx = '''
struct Params {
  /// @label(Scale X) @ui(bar) @range(0, 400) @unit(%) @default(100)
  scale_x: f32,
  /// @label(Rotation) @ui(angle) @range(-360, 360) @unit(°) @default(18)
  rotate: f32,
  /// @label(Shape) @enum(Circle, Star, Hexagon, Diamond) @default(1)
  shape: u32,
  /// @label(Opacity) @ui(percent) @range(0, 100) @unit(%) @default(100)
  opacity: f32,
  // @advanced(Composite)
  /// @label(Mask) @enum(Auto, None, This Object, Layer Below, Layer, Field Bus) @default(5)
  effect_mask: u32,
  /// @label(Field name) @unit(words)
  effect_mask_field: vec3<f32>,
  /// @label(Apply) @enum(Clip Result, Vary Strength) @default(1)
  effect_mask_apply: u32,
  /// @label(Edge) @enum(Smooth, Solid, Quantum, Ising, Cell) @default(3)
  effect_mask_mode: u32,
}
''';

const _temporal = '''
struct Params {
  /// @label(Mode) @enum(Off, Feedback, Slitscan, Datamosh) @default(2)
  temporal_mode: u32,
  /// @label(Amount) @ui(percent) @range(0, 100) @unit(%) @default(82)
  temporal_amount: f32,
  /// @label(On seek) @enum(Reset, Keep) @default(0)
  temporal_seek: u32,
}
''';

const _fieldBus = '''
struct Params {
  /// @label(Bus name) @unit(words)
  deposit_field: vec3<f32>,
  /// @label(Output) @ui(onoff) @range(0, 1) @default(1)
  deposit_hide: f32,
  /// @label(Blend) @enum(Add, Max, Replace, Alpha) @default(1)
  deposit_mode: u32,
  /// @label(Color space) @enum(sRGB, Linear, Data) @default(1)
  deposit_semantics: u32,
}
''';

CardDeclaration _decl(String name, String wgsl, Color Function() toneOf) =>
    CardDeclaration(name, wgsl, toneOf: toneOf);

Widget _host(
  List<CardDeclaration> cards, {
  Map<String, double> numbers = const {},
  Map<String, String> words = const {},
  Map<String, bool> flags = const {},
  CardActions actions = const CardActions(),
}) {
  final live = ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>(
    (const {}, const {}),
  );
  return InspectorHost(
    layer: InspectedLayer(kind: Kind.shape, title: 'Sample', cards: cards),
    actions: actions,
    snapshot: InspectorSnapshot(numbers: numbers, words: words, flags: flags),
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
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final c in cards)
          Padding(
            padding: EdgeInsets.only(bottom: InspectorSkin.gap),
            child: ValuesCard(c),
          ),
      ],
    ),
  );
}

Widget _sectionLabel(String text) => Padding(
  padding: EdgeInsets.only(bottom: Shape.s(5), top: Shape.s(2)),
  child: Text(
    text.toUpperCase(),
    style: TextStyles.micro(Grey.g63)
        .copyWith(letterSpacing: 0.7, fontWeight: FontWeight.w600),
  ),
);

Widget _buildSheet(Shade shade) {
  Grey.shade.value = shade;
  Grey.clearCache();

  final layers = const <MacroLayerChoice>[
    (id: 2, name: 'Ball', hasAudio: false),
    (id: 3, name: 'Title A', hasAudio: false),
    (id: 4, name: 'Logo B', hasAudio: false),
  ];
  final cardActions = CardActions(layerChoices: () => layers);
  const shapeTags = ['Circle', 'Star', 'Hexagon', 'Diamond'];
  final shapeGlyphs = [
    for (final o in shapeTags)
      (Canvas c, Paint stroke) =>
          SignalGlyphs.drawDiscreteTag(c, const Size(20, 13), o, stroke.color),
  ];

  return Directionality(
    textDirection: TextDirection.ltr,
    child: ColoredBox(
      key: ValueKey('path-morph-root-${shade.name}'),
      color: WindowTokens.body,
      child: Padding(
        padding: EdgeInsets.all(Shape.s(14)),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Column 1: Press = Point, Drag = Line (Continuous Detents & Links Strip)
            SizedBox(
              width: 288,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    padding: EdgeInsets.all(Shape.s(11)),
                    decoration: BoxDecoration(
                      color: WindowTokens.card,
                      borderRadius: Shape.round(WindowTokens.radius),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _sectionLabel('Path-Morph Badges'),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            _badgeCell(
                              'Rest',
                              PathMorphShape.circle,
                              active: false,
                              hollow: true,
                            ),
                            _badgeCell('Beat', PathMorphShape.bloatFlower),
                            _badgeCell('Morph', PathMorphShape.scallopCookie),
                            _badgeCell('Squircle', PathMorphShape.squircle),
                            _badgeCell('Bus', PathMorphShape.wavyBus),
                          ],
                        ),
                        SizedBox(height: Shape.s(11)),
                        _sectionLabel('Continuous Detent · Press / Drag'),
                        // Resting detent snap at Star (1.0)
                        Row(
                          children: [
                            Expanded(
                              child: Segmented(
                                items: shapeTags,
                                glyphs: shapeGlyphs,
                                glyphOnly: true,
                                index: 1,
                                continuousValue: 1.0,
                                subtle: true,
                                compact: true,
                                onChanged: (_) {},
                              ),
                            ),
                            SizedBox(width: Shape.s(8)),
                            _morphPreviewChip(shapeTags, 1.0),
                          ],
                        ),
                        SizedBox(height: Shape.s(6)),
                        // Mid-drag continuous morph at 0.42 between Circle and Star!
                        Row(
                          children: [
                            Expanded(
                              child: Segmented(
                                items: shapeTags,
                                glyphs: shapeGlyphs,
                                glyphOnly: true,
                                index: 0,
                                continuousValue: 0.42,
                                subtle: true,
                                compact: true,
                                onContinuousChanged: (_) {},
                                onChanged: (_) {},
                              ),
                            ),
                            SizedBox(width: Shape.s(8)),
                            _morphPreviewChip(shapeTags, 0.42, lit: true),
                          ],
                        ),
                        SizedBox(height: Shape.s(6)),
                        // Detent strip with On-Skin Depth range bar
                        Segmented(
                          items: const ['Stage', 'Bus'],
                          glyphs: const [
                            SignalGlyphs.stageAndBus,
                            SignalGlyphs.busOnly,
                          ],
                          index: 0,
                          continuousValue: 0.35,
                          depth: 0.52,
                          subtle: true,
                          compact: true,
                          onContinuousChanged: (_) {},
                          onChanged: (_) {},
                        ),
                        SizedBox(height: Shape.s(11)),
                        _sectionLabel('On-Skin Live Signal Rails'),
                        _railRow('Pulse', WavyRailKind.pulse, Accent.ink),
                        _railRow('Zigzag', WavyRailKind.zigzag, Accent.ink),
                        _railRow('Wave', WavyRailKind.wave, Accent.ink),
                        _railRow('Step', WavyRailKind.step, Accent.ink),
                        _railRow(
                          'Muted',
                          WavyRailKind.wave,
                          Accent.ink,
                          muted: true,
                        ),
                      ],
                    ),
                  ),
                  SizedBox(height: Shape.s(10)),
                  _sectionLabel('Knot 1-Click Links (No Macro Form)'),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: WireLinksStrip(
                      links: const [
                        WireLinkEntry(
                          label: '♩ 1/8 · Beat',
                          shape: PathMorphShape.bloatFlower,
                        ),
                        WireLinkEntry(
                          label: 'Ball · Speed',
                          shape: PathMorphShape.scallopCookie,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(width: Shape.s(12)),

            // Column 2: Single-Object ValuesCard Inspector (Pixel Glow, Temporal, Field Bus)
            SizedBox(
              width: 336,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _host(
                    [
                      _decl(
                        'Pixel Glow',
                        _motionFx,
                        () => WindowTokens.toneShape,
                      ),
                    ],
                    numbers: const {
                      'v_scale_x': 124,
                      'v_rotate': 18,
                      'v_shape': 0.42,
                      'v_opacity': 100,
                      'v_effect_mask': 5,
                      'v_effect_mask_apply': 1,
                      'v_effect_mask_mode': 3,
                    },
                    words: const {
                      'v_signals':
                          'scale_x + 100 160 beat pulse 0.5\n'
                          'rotate = -45 45 solved 2 speed 0 12\n'
                          'shape @ circle|star|hexagon|diamond beat step 0.5',
                      'v_effect_mask_field': 'rim_energy',
                    },
                    flags: const {'v.Pixel Glow.adv': true},
                    actions: cardActions,
                  ),
                  _host(
                    [
                      _decl(
                        'Temporal',
                        _temporal,
                        () => WindowTokens.toneGroup,
                      ),
                      _decl(
                        'Field Bus',
                        _fieldBus,
                        () => WindowTokens.toneImage,
                      ),
                    ],
                    numbers: const {
                      'v_temporal_mode': 2,
                      'v_temporal_amount': 82,
                      'v_temporal_seek': 0,
                      'v_deposit_hide': 1,
                      'v_deposit_mode': 1,
                      'v_deposit_semantics': 1,
                    },
                    words: const {'v_deposit_field': 'rim_energy'},
                    actions: cardActions,
                  ),
                ],
              ),
            ),
            SizedBox(width: Shape.s(12)),

            // Column 3: Selected Wire in Single Inspector + Number-Free Timeline X-Ray
            SizedBox(
              width: 304,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _sectionLabel('Selected Wire — Object Morph'),
                  const ObjectMorphWireCard(
                    fromLabel: 'Title A',
                    toLabel: 'Logo B',
                    initialMode: 0.0,
                    initialArc: 0.48,
                    initialSwap: 0.54,
                    progress: 0.46,
                  ),
                  SizedBox(height: Shape.s(10)),
                  _sectionLabel('Selected Wire — Property Driver'),
                  PropertyWireCard(
                    sourceName: 'Ball',
                    targetName: 'Rotation',
                    initial: const SignalPipeSpec(
                      prop: 'rotate',
                      op: '+',
                      outLo: -45,
                      outHi: 45,
                      source: SignalSourceKind.solved,
                      args: ['2', 'speed', '0', '12'],
                    ),
                    liveReadout: '4.82 u/s',
                    onApply: (_) {},
                    onUnplug: () {},
                  ),
                  SizedBox(height: Shape.s(10)),
                  _sectionLabel('Timeline — Number-Free Curves & X-Ray Wires'),
                  TimelineXRayPanel(
                    tracks: [
                      TimelineXRayTrack(
                        name: 'Title A',
                        tone: WindowTokens.toneText,
                        startFrac: 0.04,
                        endFrac: 0.44,
                        knotEnd: true,
                      ),
                      TimelineXRayTrack(
                        name: 'BG Video',
                        tone: Grey.g56,
                        startFrac: 0.0,
                        endFrac: 1.0,
                      ),
                      TimelineXRayTrack(
                        name: 'Particles',
                        tone: WindowTokens.toneGroup,
                        startFrac: 0.12,
                        endFrac: 0.96,
                      ),
                      TimelineXRayTrack(
                        name: 'Logo B',
                        tone: WindowTokens.toneShape,
                        startFrac: 0.36,
                        endFrac: 0.94,
                        selected: true,
                        showShapeCurve: true,
                        knotStart: true,
                      ),
                      TimelineXRayTrack(
                        name: 'Glow',
                        tone: WindowTokens.toneImage,
                        startFrac: 0.22,
                        endFrac: 0.88,
                        knotEnd: true,
                      ),
                    ],
                    wires: const [
                      // Object-to-object morph wire jumping cleanly over BG Video & Particles
                      TimelineXRayWire(
                        fromTrack: 0,
                        fromFrac: 0.44,
                        toTrack: 3,
                        toFrac: 0.36,
                        selected: true,
                      ),
                      // Field Bus wire from Glow's output knot into Logo B
                      TimelineXRayWire(
                        fromTrack: 4,
                        fromFrac: 0.88,
                        toTrack: 3,
                        toFrac: 0.84,
                        dashed: true,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

Widget _morphPreviewChip(List<String> tags, double value, {bool lit = false}) =>
    Container(
      width: Shape.z(28),
      height: Shape.z(22),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: Grey.light ? Grey.g15 : WindowTokens.well,
        borderRadius: Shape.round(6),
        border: lit
            ? Border.all(
                color: Accent.ink,
                width: 0.85,
                strokeAlign: BorderSide.strokeAlignInside,
              )
            : null,
      ),
      child: MorphedShapeBadge(
        tags: tags,
        value: value,
        color: lit ? Accent.ink : Grey.g91,
        size: 15,
        filled: lit,
      ),
    );

Widget _badgeCell(
  String label,
  PathMorphShape shape, {
  bool active = true,
  bool hollow = false,
}) => Column(
  mainAxisSize: MainAxisSize.min,
  children: [
    Container(
      width: 44,
      height: 32,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: WindowTokens.well,
        borderRadius: Shape.round(6),
      ),
      child: PathMorphBadge(
        shape: shape,
        color: active ? Accent.ink : Grey.g56,
        size: 15,
        active: active,
        hollow: hollow,
      ),
    ),
    SizedBox(height: Shape.s(3)),
    Text(label, style: TextStyles.micro(Grey.g76)),
  ],
);

Widget _railRow(
  String label,
  WavyRailKind kind,
  Color color, {
  bool muted = false,
}) => Padding(
  padding: EdgeInsets.only(bottom: Shape.s(6)),
  child: Row(
    children: [
      SizedBox(
        width: 58,
        child: Text(label, style: TextStyles.micro(Grey.g76)),
      ),
      Expanded(
        child: Container(
          height: 15,
          padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: WindowTokens.well,
            borderRadius: Shape.round(4),
          ),
          child: WavySignalRail(kind: kind, color: color, muted: muted),
        ),
      ),
    ],
  ),
);

void main() {
  if (skipUnlessEveryTest()) return;

  tearDown(() {
    Grey.shade.value = Shade.dark;
    Grey.clearCache();
  });

  for (final shade in const [Shade.dark, Shade.light]) {
    testWidgets('path-morph signal cards (${shade.name})', (tester) async {
      tester.view.physicalSize = const Size(980, 700);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        Align(
          alignment: Alignment.topLeft,
          child: SizedBox(width: 980, height: 700, child: _buildSheet(shade)),
        ),
      );
      await tester.pumpAndSettle();

      final rootFinder = find.byKey(ValueKey('path-morph-root-${shade.name}'));
      await expectLater(
        rootFinder,
        matchesGoldenFile('goldens/path_morph_signal_${shade.name}.png'),
      );

      // Anti-Text-Bias Greeking dump: masks every RenderParagraph / RenderEditable
      // with solid bars while keeping all vector paths, curves, and icons 100% sharp.
      if (const bool.fromEnvironment('MOTOLII_GREEKING_OUT')) {
        final rootBox = tester.renderObject<RenderBox>(rootFinder);
        final textRects = <Rect>[];
        for (final ro in tester.allRenderObjects) {
          if (ro is RenderParagraph || ro is RenderEditable) {
            final box = ro as RenderBox;
            if (!box.hasSize || box.size.isEmpty) continue;
            final topLeft = box.localToGlobal(Offset.zero, ancestor: rootBox);
            textRects.add(topLeft & box.size);
          }
        }
        final boundaryKey = GlobalKey();
        await tester.pumpWidget(
          Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 980,
              height: 700,
              child: RepaintBoundary(
                key: boundaryKey,
                child: Stack(
                  fit: StackFit.expand,
                  textDirection: TextDirection.ltr,
                  children: [
                    _buildSheet(shade),
                    Positioned.fill(
                      child: IgnorePointer(
                        child: CustomPaint(
                          painter: _GreekingOverlayPainter(
                            textRects,
                            light: shade == Shade.light,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final boundary =
            boundaryKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        await tester.runAsync(() async {
          final img = await boundary.toImage(pixelRatio: 1.0);
          final data = await img.toByteData(format: ui.ImageByteFormat.png);
          final outDir = Directory('../engine/out/devlog_p1_tactile_ui');
          outDir.createSync(recursive: true);
          File('${outDir.path}/greeking_${shade.name}.png')
              .writeAsBytesSync(data!.buffer.asUint8List());
        });
      }
    });
  }
}

class _GreekingOverlayPainter extends CustomPainter {
  const _GreekingOverlayPainter(this.rects, {required this.light});
  final List<Rect> rects;
  final bool light;

  @override
  void paint(Canvas canvas, Size size) {
    final bg = Paint()
      ..color = light ? const Color(0xFFE6E6E8) : const Color(0xFF1F1F22);
    final bar = Paint()
      ..color = light ? const Color(0xFF9E9EA4) : const Color(0xFF56565C);
    for (final r in rects) {
      canvas.drawRect(r.inflate(0.5), bg);
      final h = (r.height * 0.56).clamp(4.0, 11.0);
      final dy = (r.height - h) * 0.5;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(r.left, r.top + dy, r.width, h),
          Radius.circular(h * 0.45),
        ),
        bar,
      );
    }
  }

  @override
  bool shouldRepaint(_GreekingOverlayPainter o) => false;
}
