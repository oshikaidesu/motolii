// A dialog closes the way a Mac or Windows dialog does: Esc, Cmd+. and a press on the scrim close it, and the keyboard focus goes back
// to where it was. The expected behaviour comes from those systems' dialogs. Needs no engine.
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/base/host_platform.dart' show hostIsMacOS;
import 'package:motolii/widgets/overlays/modal_card.dart';

class _Host extends StatefulWidget {
  const _Host();
  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  bool open = false;
  final before = FocusNode();
  void show() => setState(() => open = true);
  @override
  Widget build(BuildContext context) => Stack(
    children: [
      Focus(focusNode: before, child: const SizedBox.expand()),
      if (open)
        ModalCard(
          title: 'Dialog',
          onClose: () => setState(() => open = false),
          children: const [Text('inside')],
        ),
    ],
  );
}

Widget _window() => WidgetsApp(
  color: const Color(0xFF000000),
  builder: (_, _) => const _Host(),
);

Future<_HostState> _opened(WidgetTester tester) async {
  await tester.pumpWidget(_window());
  final host = tester.state<_HostState>(find.byType(_Host));
  host.before.requestFocus();
  await tester.pump();
  host.show();
  await tester.pumpAndSettle();
  return host;
}

void main() {
  testWidgets('Esc closes it and the focus goes back', (tester) async {
    final host = await _opened(tester);
    expect(find.text('inside'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('inside'), findsNothing);
    expect(host.before.hasPrimaryFocus, isTrue);
  });

  testWidgets('Cmd+. closes it', (tester) async {
    await _opened(tester);
    final mod = hostIsMacOS
        ? LogicalKeyboardKey.meta
        : LogicalKeyboardKey.control;
    await tester.sendKeyDownEvent(mod);
    await tester.sendKeyEvent(LogicalKeyboardKey.period);
    await tester.sendKeyUpEvent(mod);
    await tester.pumpAndSettle();
    expect(find.text('inside'), findsNothing);
  });

  testWidgets('a press on the scrim closes it', (tester) async {
    await _opened(tester);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(find.text('inside'), findsNothing);
  });

  testWidgets('Tab stays inside the dialog FocusScope', (tester) async {
    final host = await _opened(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(host.before.hasPrimaryFocus, isFalse);
  });

  testWidgets('closing after previous FocusNode disposal does not crash', (
    tester,
  ) async {
    final temp = FocusNode();
    var showTemp = true;
    var open = false;
    late StateSetter set;
    await tester.pumpWidget(
      WidgetsApp(
        color: const Color(0xFF000000),
        builder: (_, _) => StatefulBuilder(
          builder: (_, s) {
            set = s;
            return Stack(
              children: [
                if (showTemp)
                  Focus(focusNode: temp, child: const SizedBox.expand()),
                if (open)
                  ModalCard(
                    title: 'Dialog',
                    onClose: () => set(() => open = false),
                    children: const [Text('inside')],
                  ),
              ],
            );
          },
        ),
      ),
    );
    temp.requestFocus();
    await tester.pump();
    set(() => open = true);
    await tester.pumpAndSettle();
    set(() => showTemp = false);
    await tester.pump();
    temp.dispose();
    set(() => open = false);
    await tester.pumpAndSettle();
    expect(find.text('inside'), findsNothing);
  });

  testWidgets(
    'ModalCard shows title/body/cardKey and ChipGroup places label above chips',
    (tester) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            width: 800,
            height: 600,
            child: ModalCard(
              title: 'Document',
              onClose: () {},
              cardKey: const ValueKey('card'),
              children: const [
                ChipGroup('Shape', [Text('16:9'), Text('9:16')]),
              ],
            ),
          ),
        ),
      );
      expect(find.text('Document'), findsOneWidget);
      expect(find.byKey(const ValueKey('card')), findsOneWidget);
      expect(find.text('Shape'), findsOneWidget);
      expect(find.text('9:16'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('16:9')).dy,
        greaterThan(tester.getTopLeft(find.text('Shape')).dy),
      );
    },
  );
}
