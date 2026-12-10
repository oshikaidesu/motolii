// Golden contact sheet: mixed multi-select kind filter strip, Group host card
// (Composite vs Each + linked members), and pinned Timeline Summary label in Dark & Light.
// Run with:
//   cd app && flutter test --update-goldens test/golden/linked_group_and_multi_golden_test.dart
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_header.dart';
import 'package:motolii/inspector/inspector_host.dart';
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/values_card.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/layer_colors.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/painting/font_files.dart' show loadFontFile;
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/timeline/timeline_labels.dart';
import 'package:motolii/workspace/timeline/timeline_metrics.dart';
import 'package:motolii/workspace/timeline/timeline_paint.dart';
import 'package:motolii/workspace/timeline/timeline_summary_row.dart';

import '../main_tests_only.dart';

CardDeclaration _groupCard() => CardDeclaration.fromParams('Group', const [
  Parameter(
    id: 'group_apply',
    label: 'Apply',
    look: ParameterLook.choice,
    min: 0,
    max: 1,
    def: 1,
    dec: 0,
    options: ['Composite', 'Each'],
  ),
  Parameter(
    id: 'group_links',
    label: 'Linked',
    look: ParameterLook.scrub,
    min: 0,
    max: 0,
    def: 0,
    dec: 0,
  ),
], toneOf: () => WindowTokens.toneGroup);

InspectorEdits _noopEdits() => InspectorEdits(
  onRoute: (_) {},
  onAim: (_) {},
  onWords: (_, {required live}) => true,
  onAnimateAll: (_) {},
  onValues: (_, {required live}) {},
  onDrop: () {},
  onKey: (_, _) {},
  together: (tells) => tells(),
);

Widget _column({
  required bool light,
  required ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>
  live,
}) {
  Grey.shade.value = light ? Shade.light : Shade.dark;
  final summary = TimelineSummaryData.fromLayers(
    selectedLayers: [
      Layer(1, 'Title', LayerKind.text, 0, 90, const [0, 30, 60]),
      Layer(2, 'Ring', LayerKind.shape, 0, 90, const [15, 30, 75]),
      Layer(3, 'Glow BG', LayerKind.image, 0, 90, const [0, 75]),
    ],
    pickedKeys: const {
      (layer: 1, frame: 30, property: null),
      (layer: 2, frame: 30, property: null),
    },
  )!;
  final glowTone = layerLabelColor(10);
  final pulseTone = layerLabelColor(11);
  final tlRows = [
    TimelineRow(
      id: 10,
      name: 'Glow Group',
      kind: LayerKind.group,
      inF: 0,
      outF: 90,
      keys: const [],
      picked: const {},
      selected: true,
      tone: glowTone,
      linkedMemberCount: 2,
    ),
    TimelineRow(
      id: 2,
      name: 'Character Eyes',
      kind: LayerKind.shape,
      inF: 0,
      outF: 90,
      keys: const [0, 30],
      picked: const {},
      tone: layerLabelColor(2),
      linkedGroupColors: [glowTone],
      linkHighlight: glowTone,
    ),
    TimelineRow(
      id: 5,
      name: 'Background Neon',
      kind: LayerKind.image,
      inF: 0,
      outF: 90,
      keys: const [],
      picked: const {},
      tone: layerLabelColor(5),
      linkedGroupColors: [glowTone, pulseTone],
      linkHighlight: glowTone,
    ),
    TimelineRow(
      id: 9,
      name: 'Camera',
      kind: LayerKind.camera,
      inF: 0,
      outF: 90,
      keys: const [],
      picked: const {},
      tone: layerLabelColor(9),
    ),
  ];
  return Container(
    width: 340,
    padding: const EdgeInsets.all(14),
    color: WindowTokens.body,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(light ? 'Light' : 'Dark', style: TextStyles.micro(Grey.g63)),
        const SizedBox(height: 8),
        // 1. Mixed multi-selection Inspector header + 1-click Link button + kind-filter strip.
        Container(
          decoration: BoxDecoration(
            color: InspectorSkin.card,
            border: Border.all(color: Grey.g20),
          ),
          child: InspectorHost(
            key: ValueKey('hdr-$light'),
            layer: const InspectedLayer(
              kind: LayerKind.text,
              title: 'Title',
              pickedCount: 3,
              totalPickedCount: 6,
              multiKinds: [
                (kind: 'Text', count: 3),
                (kind: 'Shape', count: 2),
                (kind: 'Image', count: 1),
              ],
              activeMultiKind: 'Text',
              multiOp: MultiEditOp.delta,
            ),
            snapshot: const InspectorSnapshot(),
            actions: CardActions(
              onMultiOp: (_) {},
              onMultiKindFilter: (_) {},
              onLinkGroup: () {},
            ),
            edits: _noopEdits(),
            live: live,
            child: const InspectorHeader(),
          ),
        ),
        const SizedBox(height: 10),
        // 2. Linked member Inspector header + Linked-by group chips.
        Container(
          decoration: BoxDecoration(
            color: InspectorSkin.card,
            border: Border.all(color: Grey.g20),
          ),
          child: InspectorHost(
            key: ValueKey('member-hdr-$light'),
            layer: InspectedLayer(
              kind: LayerKind.shape,
              title: 'Background Neon',
              linkedByGroups: [
                (id: 10, name: 'Glow Group', color: glowTone),
                (id: 11, name: 'Pulse Group', color: pulseTone),
              ],
            ),
            snapshot: const InspectorSnapshot(),
            actions: CardActions(onSelectLayer: (_) {}, onUnlinkGroup: (_) {}),
            edits: _noopEdits(),
            live: live,
            child: const InspectorHeader(),
          ),
        ),
        const SizedBox(height: 10),
        // 3. Timeline rows: selected Linked Group, highlighted linked members with color dots, and unlinked row.
        Container(
          decoration: BoxDecoration(border: Border.all(color: Grey.g20)),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < tlRows.length; i++)
                SizedBox(
                  height: TimelineMetrics.row,
                  child: TimelineLabelRow(
                    index: i,
                    depth: 0,
                    row: tlRows[i],
                    hidden: false,
                    solo: false,
                    lanes: tlRows[i].kind == LayerKind.group ? false : null,
                    onLanes: () {},
                    onSelect: () {},
                    onEye: () {},
                    onSolo: () {},
                    onLock: () {},
                    clip: false,
                    onClip: () {},
                    onLink: (_) {},
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        // 4. Group host card (Each mode + linked members).
        InspectorHost(
          key: ValueKey('group-card-$light'),
          layer: InspectedLayer(
            kind: LayerKind.group,
            title: 'Glow Group',
            cards: [_groupCard()],
          ),
          snapshot: InspectorSnapshot(
            numbers: {InspectorKey.value('group_apply'): 1.0},
            words: {InspectorKey.value('group_links'): '2 5 8'},
          ),
          actions: CardActions(
            layerChoices: () => const [
              (id: 2, name: 'Character Eyes', hasAudio: false),
              (id: 5, name: 'Background Neon', hasAudio: false),
              (id: 8, name: 'Title Text', hasAudio: false),
              (id: 9, name: 'Camera', hasAudio: false),
            ],
            onSelectLayer: (_) {},
          ),
          edits: _noopEdits(),
          live: live,
          child: ValuesCard(_groupCard()),
        ),
        const SizedBox(height: 10),
        // 5. Pinned Timeline Summary label row.
        Container(
          decoration: BoxDecoration(border: Border.all(color: Grey.g20)),
          child: TimelineSummaryLabel(data: summary, onSelectAll: () {}),
        ),
      ],
    ),
  );
}

void main() {
  if (skipUnlessEveryTest()) return;
  testWidgets(
    'linked group, mixed kind filter, and summary row golden (Dark & Light)',
    (tester) async {
      await tester.runAsync(() => loadFontFile('fonts/NotoSansJP-Regular.otf'));
      await tester.binding.setSurfaceSize(const Size(380, 620));
      addTearDown(() async {
        Grey.shade.value = Shade.dark;
        await tester.binding.setSurfaceSize(null);
      });

      final live =
          ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>((
            const {},
            const {},
          ));
      addTearDown(live.dispose);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: DefaultTextStyle(
            style: const TextStyle(),
            child: ColoredBox(
              color: const Color(0xFF0E0E10),
              child: Center(child: _column(light: false, live: live)),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(ColoredBox).first,
        matchesGoldenFile('goldens/linked_group_and_multi_dark.png'),
      );

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: DefaultTextStyle(
            style: const TextStyle(),
            child: ColoredBox(
              color: const Color(0xFFF2F2F4),
              child: Center(child: _column(light: true, live: live)),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(ColoredBox).first,
        matchesGoldenFile('goldens/linked_group_and_multi_light.png'),
      );
    },
  );
}
