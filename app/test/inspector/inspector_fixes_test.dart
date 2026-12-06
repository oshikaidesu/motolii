// Regression tests for Inspector lifecycle, routing, multi-field clamping,
// and naked_ui / canonical primitive delegations.
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/card_words.dart';
import 'package:motolii/inspector/controls/inspector_number_field.dart';
import 'package:motolii/inspector/controls/link_line.dart' show LinkTo;
import 'package:motolii/inspector/controls/parameter_grid.dart'
    show parseColorTokens, parseFillColors;
import 'package:motolii/inspector/controls/parameter_tile.dart';
import 'package:motolii/inspector/empty_state.dart';
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_header.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/paths/paths_picker.dart';
import 'package:motolii/inspector/rows/row_info.dart';
import 'package:motolii/inspector/rows/section.dart';
import 'package:motolii/inspector/text/text_body.dart';
import 'package:motolii/workspace/inspector_feed/custom_card_body.dart';
import 'package:motolii/workspace/stage/hud.dart';
import 'package:motolii/workspace/window/settings/settings_popover.dart';
import 'package:motolii/widgets/custom_ui/panel_renderer.dart'
    show PanelTreeView;
import 'package:motolii/widgets/number_field.dart' show NumberField;
import 'package:motolii/widgets/text_gestures.dart'
    show textToType, wordsPicked;

Color _tone() => const Color(0xFF000000);

Widget _surface(Widget child) => MediaQuery(
  data: const MediaQueryData(size: Size(400, 800)),
  child: Directionality(
    textDirection: TextDirection.ltr,
    child: DefaultTextStyle(
      style: const TextStyle(),
      child: _UpdatingOverlay(child: child),
    ),
  ),
);

class _UpdatingOverlay extends StatefulWidget {
  const _UpdatingOverlay({required this.child});
  final Widget child;
  @override
  State<_UpdatingOverlay> createState() => _UpdatingOverlayState();
}

class _UpdatingOverlayState extends State<_UpdatingOverlay> {
  late final OverlayEntry _entry = OverlayEntry(
    builder: (_) => Align(
      alignment: Alignment.topLeft,
      child: SizedBox(width: 320, child: widget.child),
    ),
  );

  @override
  void didUpdateWidget(_UpdatingOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _entry.markNeedsBuild();
    });
  }

  @override
  Widget build(BuildContext context) => Overlay(initialEntries: [_entry]);
}

void main() {
  group('CustomCardBody gesture closing', () {
    testWidgets(
      'live: false ends active gesture even when numWrites is empty or action errors',
      (tester) async {
        const wgsl = '''
struct Fx {
  amount: f32, // @range(0, 10) @default(4)
}
''';
        final card = CardDeclaration('Fx', wgsl, toneOf: _tone);
        final doc = InspectorValues(Kind.shape, cards: [card]);
        addTearDown(doc.dispose);
        var returnError = false;
        final CardCustomUi ui = (
          uiFile: '',
          render: (_) => jsonEncode({
            'ok': true,
            'ui': {
              'type': 'slider',
              'id': 'amount',
              'label': 'Amount',
              'value': 4,
              'min': 0,
              'max': 10,
            },
          }),
          action: (actionJson, _) {
            final req = jsonDecode(actionJson) as Map<String, Object?>;
            if (req['live'] == true) {
              return jsonEncode({
                'ok': true,
                'set': {'amount': 7.0},
              });
            }
            if (returnError) {
              return jsonEncode({'ok': false, 'error': 'release error'});
            }
            return jsonEncode({
              'ok': true,
              'state': {'drag': null},
            });
          },
          liveSignal: null,
          contextExtra: null,
          applyOps: null,
        );
        final eval = evaluateCardCustomUi(doc, card, ui);
        await tester.pumpWidget(
          _surface(
            InspectorScope(
              doc: doc,
              tick: 0,
              child: CustomCardBody(
                doc: doc,
                card: card,
                ui: ui,
                result: eval.result,
                ctxJson: eval.ctxJson,
                names: eval.names,
              ),
            ),
          ),
        );

        final view = tester.widget<PanelTreeView>(find.byType(PanelTreeView));
        view.onAction('amount', 7.0, live: true);
        expect(doc.inGesture, isTrue);
        expect(doc.get('v_amount'), 7.0);

        view.onAction('amount', 7.0, live: false);
        expect(doc.inGesture, isFalse);

        // Error on release also closes an active gesture.
        returnError = true;
        view.onAction('amount', 8.0, live: true);
        expect(doc.inGesture, isTrue);
        view.onAction('amount', 8.0, live: false);
        await tester.pump();
        expect(doc.inGesture, isFalse);
      },
    );
  });

  group('TextBody scoped routing, lifecycle and textToType', () {
    const textWgsl = '''
struct Text {
  text: vec3<f32>, // @unit(words)
  text_styles: vec3<f32>, // @unit(words)
  file: vec3<f32>, // @unit(file)
  fill: vec3<f32>, // @unit(colours)
  size: f32, // @range(1, 200) @default(32)
  letter_spacing: f32, // @range(-100, 100) @default(0)
  line_spacing: f32, // @range(0.5, 3) @default(1.2)
  italic: f32, // @range(-30, 30) @default(0)
  align: u32, // @enum(Left, Center, Right) @default(1)
  writing: u32, // @enum(Horizontal, Vertical) @default(0)
  wrap: u32, // @enum(None, Char, Word, Smart, Clip, Col) @default(0)
  wrap_at: f32, // @range(1, 40) @default(12)
}
''';

    testWidgets(
      'forwards route and route.at from _RangeValues to parent doc and safely retires ranges',
      (tester) async {
        final card = CardDeclaration('Text', textWgsl, toneOf: _tone);
        final doc = InspectorValues(Kind.text, cards: [card]);
        doc.strings['v_text'] = 'Hello World';
        doc.strings['v_fill'] = '#FFFFFF';
        addTearDown(() {
          wordsPicked.value = null;
          doc.dispose();
        });

        wordsPicked.value = (text: 'Hello World', start: 0, end: 5);
        await tester.pumpWidget(
          _surface(
            InspectorScope(
              doc: doc,
              tick: 0,
              child: SingleChildScrollView(child: TextBody(card)),
            ),
          ),
        );

        await tester.tap(find.byKey(const ValueKey('link:fonts:v_file')));
        await tester.pump();
        expect(doc.strings['route'], LinkTo.fonts.route);
        expect(doc.strings['route.at'], 'v_file');

        doc.strings.remove('route');
        doc.strings.remove('route.at');
        await tester.tap(find.byKey(const ValueKey('link:colors:v_fill')));
        await tester.pump();
        expect(doc.strings['route'], LinkTo.colors.route);
        expect(doc.strings['route.at'], 'v_fill');

        // Switching ranges retires the old _RangeValues post-frame without use-after-dispose.
        wordsPicked.value = (text: 'Hello World', start: 6, end: 11);
        await tester.pump();
        await tester.pump();
        wordsPicked.value = null;
        await tester.pump();
        await tester.pump();
      },
    );

    testWidgets('TextNotebook consumes textToType on build', (tester) async {
      final card = CardDeclaration('Text', textWgsl, toneOf: _tone);
      final doc = InspectorValues(Kind.text, cards: [card]);
      doc.strings['v_text'] = 'Title';
      textToType = true;
      addTearDown(() {
        textToType = false;
        wordsPicked.value = null;
        doc.dispose();
      });

      await tester.pumpWidget(
        _surface(
          InspectorScope(
            doc: doc,
            tick: 0,
            child: SingleChildScrollView(child: TextBody(card)),
          ),
        ),
      );
      await tester.pump();
      expect(textToType, isFalse);
    });
  });

  group('InspectorNumberField didUpdateWidget & multi-field clamping', () {
    const wgsl = '''
struct Params {
  a: f32, // @default(10)
  b: f32, // @default(20)
  opacity: f32, // @range(0, 100) @default(50)
}
''';

    testWidgets(
      're-subscribes watchers when widget.id changes without remounting',
      (tester) async {
        final card = CardDeclaration('Params', wgsl, toneOf: _tone);
        final doc = InspectorValues(Kind.shape, cards: [card]);
        addTearDown(doc.dispose);
        final paramA = card.params[0];
        final paramB = card.params[1];

        Widget buildField(String id, int index) => _surface(
          InspectorScope(
            doc: doc,
            tick: 0,
            child: RowInfo(
              keys: KeyframeState.off,
              child: InspectorNumberField(
                index == 0 ? paramA : paramB,
                id: id,
                caption: index == 0 ? 'A' : 'B',
              ),
            ),
          ),
        );

        await tester.pumpWidget(buildField('v_a', 0));
        expect(find.textContaining('10'), findsOneWidget);

        await tester.pumpWidget(buildField('v_b', 1));
        await tester.pump();
        expect(find.textContaining('20'), findsOneWidget);

        // showAt only notifies the watcher for v_b, not the whole InspectorValues.
        doc.showAt({'v_b': 77}, {'v_b': KeyframeState.at});
        await tester.pump();
        expect(find.textContaining('77'), findsOneWidget);
      },
    );

    testWidgets(
      'clamps multi-field FieldSelection edits through each parameter typed() bounds',
      (tester) async {
        final card = CardDeclaration('Params', wgsl, toneOf: _tone);
        final doc = InspectorValues(Kind.shape, cards: [card]);
        addTearDown(doc.dispose);
        doc.fields.pick('v_a');
        doc.fields.pick('v_opacity', add: true);

        await tester.pumpWidget(
          _surface(
            InspectorScope(
              doc: doc,
              tick: 0,
              child: RowInfo(
                keys: KeyframeState.off,
                child: InspectorNumberField(
                  card.params[0],
                  id: 'v_a',
                  caption: 'A',
                ),
              ),
            ),
          ),
        );

        final nf = tester.widget<NumberField>(find.byType(NumberField));
        nf.onType!(250);
        expect(doc.get('v_a'), 250);
        expect(doc.get('v_opacity'), 100);

        // Delta drag down by -500 clamps v_opacity at 0.
        nf.onChange!(-250);
        expect(doc.get('v_a'), -250);
        expect(doc.get('v_opacity'), 0);
      },
    );
  });

  group('Inspector naked_ui & helper delegations', () {
    testWidgets('ParameterLook.toggle delegates to Forms.worn.onOff', (
      tester,
    ) async {
      const wgsl = '''
struct Flags {
  invert: u32, // @toggle @default(0)
}
''';
      final card = CardDeclaration('Flags', wgsl, toneOf: _tone);
      final doc = InspectorValues(Kind.shape, cards: [card]);
      addTearDown(doc.dispose);

      await tester.pumpWidget(
        _surface(
          InspectorScope(
            doc: doc,
            tick: 0,
            child: ParameterTile(card.params.single),
          ),
        ),
      );
      expect(doc.get('v_invert'), 0);
      await tester.tap(find.byKey(const ValueKey('toggle:v_invert')));
      await tester.pump();
      expect(doc.get('v_invert'), 1);
    });

    testWidgets('EmptyState Stage settings uses NakedDisclosure', (
      tester,
    ) async {
      const wgsl = '''
struct Stage {
  rate: f32, // @default(60)
}
''';
      final card = CardDeclaration('Stage', wgsl, toneOf: _tone);
      final doc = InspectorValues(Kind.none, cards: [card]);
      addTearDown(doc.dispose);

      await tester.pumpWidget(
        _surface(
          ListenableBuilder(
            listenable: doc,
            builder: (_, _) => InspectorScope(
              doc: doc,
              tick: doc.flags['stage.open'] == true ? 1 : 0,
              child: const SingleChildScrollView(child: EmptyState()),
            ),
          ),
        ),
      );
      expect(find.text('Stage'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('stage-settings')));
      await tester.pump();
      expect(doc.flags['stage.open'], isTrue);
      expect(find.text('Stage'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('stage-settings')));
      await tester.pump();
      expect(doc.flags['stage.open'], isFalse);
      expect(find.text('Stage'), findsNothing);
    });

    testWidgets('PathsPicker opens NakedPopover and picks an operator', (
      tester,
    ) async {
      String? picked;
      await tester.pumpWidget(
        _surface(
          PathsPicker(
            available: const {'round', 'trim'},
            isSub: (_) => false,
            onAdd: (id) => picked = id,
          ),
        ),
      );
      expect(find.byKey(const ValueKey('paths-pick:round')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('paths-add-operator')));
      await tester.pump();
      expect(find.byKey(const ValueKey('paths-pick:round')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('paths-pick:round')));
      await tester.pump();
      expect(picked, 'round');
      expect(find.byKey(const ValueKey('paths-pick:round')), findsNothing);
    });

    test('parseColorTokens and parseFillColors normalize tokens cleanly', () {
      expect(parseColorTokens('#59C3E8@0.0 d64b7a@1.0 invalid'), [
        '#59C3E8',
        '#d64b7a',
      ]);
      expect(parseFillColors('59C3E8 #D64B7A'), const [
        Color(0xFF59C3E8),
        Color(0xFFD64B7A),
      ]);
      expect(parseColorTokens(null), isEmpty);
      expect(parseFillColors('   '), isEmpty);
    });

    testWidgets(
      'TextNotebook Escape commits edited text and re-focuses on repeat textToType',
      (tester) async {
        const textWgsl = '''
struct Text {
  text: vec3<f32>, // @unit(words)
  text_styles: vec3<f32>, // @unit(words)
}
''';
        final card = CardDeclaration('Text', textWgsl, toneOf: _tone);
        final doc = InspectorValues(Kind.text, cards: [card]);
        doc.strings['v_text'] = 'Text';
        addTearDown(() {
          textToType = false;
          wordsPicked.value = null;
          doc.dispose();
        });

        await tester.pumpWidget(
          _surface(
            InspectorScope(
              doc: doc,
              tick: 0,
              child: SingleChildScrollView(child: TextBody(card)),
            ),
          ),
        );
        await tester.pump();

        // Arming textToType on an already-mounted TextNotebook immediately focuses & selects all.
        textToType = true;
        await tester.pump();
        await tester.pump();
        expect(textToType, isFalse);

        // Typing then pressing Escape commits the new text instead of reverting to 'Text'.
        await tester.enterText(
          find.descendant(
            of: find.byKey(const ValueKey('text:box')),
            matching: find.byType(EditableText),
          ),
          'MOTOLII PRO',
        );
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        expect(doc.strings['v_text'], 'MOTOLII PRO');
      },
    );

    testWidgets(
      'InspectorHeader shows multi-select count and InspectorAlignBar dispatches align/distribute',
      (tester) async {
        final aligned = <String>[];
        final doc = InspectorValues(Kind.text)
          ..layer = const InspectedLayer(
            kind: Kind.text,
            title: 'Hero Title',
            pickedCount: 2,
          )
          ..actions = CardActions(onAlign: aligned.add);
        addTearDown(doc.dispose);

        await tester.pumpWidget(
          _surface(
            InspectorScope(
              doc: doc,
              tick: 0,
              child: const Column(
                mainAxisSize: MainAxisSize.min,
                children: [InspectorHeader(), InspectorAlignBar()],
              ),
            ),
          ),
        );

        expect(find.text('2 layers'), findsOneWidget);
        expect(find.text('Hero Title'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('inspector-align-centre')));
        await tester.pump();
        expect(aligned, ['centre']);

        // Distribute buttons are disabled when fewer than 3 layers are selected.
        await tester.tap(find.byKey(const ValueKey('inspector-align-across')));
        await tester.pump();
        expect(aligned, ['centre']);

        // Selecting 3 layers enables horizontal/vertical distribute.
        doc.layer = const InspectedLayer(
          kind: Kind.text,
          title: 'Hero Title',
          pickedCount: 3,
        );
        await tester.pumpWidget(
          _surface(
            InspectorScope(
              doc: doc,
              tick: 1,
              child: const Column(
                mainAxisSize: MainAxisSize.min,
                children: [InspectorHeader(), InspectorAlignBar()],
              ),
            ),
          ),
        );
        expect(find.text('3 layers'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('inspector-align-across')));
        await tester.pump();
        expect(aligned, ['centre', 'across']);
      },
    );

    test('InspectorValues.setKey syncs scale_x and scale_y when transform.link is active', () {
      final doc = InspectorValues(Kind.shape)
        ..numbers['v_scale_x'] = 100
        ..numbers['v_scale_y'] = 100;
      addTearDown(doc.dispose);

      // Linked by default: keying scale_x also keys scale_y.
      doc.setKey('v_scale_x', KeyframeState.at);
      expect(doc.keys['v_scale_x'], KeyframeState.at);
      expect(doc.keys['v_scale_y'], KeyframeState.at);

      // Unlinked: keying scale_x leaves scale_y untouched.
      doc.flag('transform.link', false);
      doc.setKey('v_scale_x', KeyframeState.anim);
      expect(doc.keys['v_scale_x'], KeyframeState.anim);
      expect(doc.keys['v_scale_y'], KeyframeState.at);
    });

    testWidgets('Section dims body when bypassed is true', (tester) async {
      final doc = InspectorValues(Kind.shape);
      addTearDown(doc.dispose);
      await tester.pumpWidget(
        _surface(
          InspectorScope(
            doc: doc,
            tick: 0,
            child: const Section(
              title: 'Bad TV',
              tone: Color(0xFF88AAFF),
              trailing: null,
              bypassed: true,
              children: [Text('Param')],
            ),
          ),
        ),
      );
      final opacities = tester.widgetList<Opacity>(find.byType(Opacity));
      expect(opacities.any((o) => o.opacity < 0.5), isTrue);
    });

    testWidgets(
      'HomeSettingsPopover closes on Escape key even after switching tabs',
      (tester) async {
        tester.view.physicalSize = const Size(900, 700);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        var closed = false;
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(size: Size(900, 700)),
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: DefaultTextStyle(
                style: const TextStyle(),
                child: Overlay(
                  initialEntries: [
                    OverlayEntry(
                      builder: (_) => Center(
                        child: HomeSettingsPopover(
                          folder: '/tmp',
                          onFolder: null,
                          onSkin: (_) {},
                          onClose: () => closed = true,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.byKey(const ValueKey('settings-nav-workers')));
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        expect(closed, isTrue);
      },
    );

    testWidgets(
      'CardWords consolidates Copy/Paste/Reset into overflow menu and invokes callbacks',
      (tester) async {
        final called = <String>[];
        final doc = InspectorValues(Kind.shape)
          ..actions = CardActions(
            onCardReset: (ids) => called.add('reset:${ids.join(",")}'),
            onCardCopy: (ids) => called.add('copy:${ids.join(",")}'),
            onCardPaste: () => called.add('paste'),
          );
        addTearDown(doc.dispose);

        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(size: Size(600, 400)),
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: DefaultTextStyle(
                style: const TextStyle(),
                child: Overlay(
                  initialEntries: [
                    OverlayEntry(
                      builder: (_) => Center(
                        child: InspectorScope(
                          doc: doc,
                          tick: 0,
                          child: const CardWords('Transform', ['v_x', 'v_y']),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        // No inline Copy/Paste/Reset text clutter on the card header at rest.
        expect(find.text('Copy'), findsNothing);
        expect(find.text('Paste'), findsNothing);
        expect(find.text('Reset'), findsNothing);
        expect(
          find.byKey(const ValueKey('card-more:Transform')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const ValueKey('card-more:Transform')));
        await tester.pumpAndSettle();
        expect(find.text('Reset to Defaults'), findsOneWidget);
        expect(find.text('Copy'), findsOneWidget);
        expect(find.text('Paste'), findsOneWidget);

        await tester.tap(find.text('Reset to Defaults'));
        await tester.pumpAndSettle();
        expect(called, ['reset:v_x,v_y']);
      },
    );

    testWidgets(
      'InspectorHeader omits duplicate kind word and avoids FittedBox squish',
      (tester) async {
        final doc = InspectorValues(Kind.text)
          ..layer = const InspectedLayer(kind: Kind.text, title: 'Text');
        addTearDown(doc.dispose);

        await tester.pumpWidget(
          _surface(
            InspectorScope(
              doc: doc,
              tick: 0,
              child: const SizedBox(width: 300, child: InspectorHeader()),
            ),
          ),
        );

        expect(find.text('Text'), findsOneWidget);
        expect(find.byType(FittedBox), findsNothing);
      },
    );

    testWidgets(
      'Hud hides X/Y coordinates when cursor is idle and shows on hover',
      (tester) async {
        final cursor = ValueNotifier<Offset?>(null);
        addTearDown(cursor.dispose);

        await tester.pumpWidget(_surface(Hud(scale: 0.7, cursor: cursor)));
        expect(find.text('70%'), findsOneWidget);
        expect(find.text('X '), findsNothing);
        expect(find.text('—'), findsNothing);

        cursor.value = const Offset(128.4, 256.2);
        await tester.pump();
        expect(find.text('X '), findsOneWidget);
        expect(find.text('128'), findsOneWidget);
        expect(find.text('256'), findsOneWidget);
      },
    );
  });
}
