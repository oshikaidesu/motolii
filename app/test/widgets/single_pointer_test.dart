import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/gestures.dart'
    show
        GestureBinding,
        GestureDisposition,
        GestureArenaMember,
        kPrimaryButton,
        kSecondaryMouseButton;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/widgets/gestures/single_pointer.dart';

class _SwallowMember extends GestureArenaMember {
  @override
  void acceptGesture(int pointer) {}
  @override
  void rejectGesture(int pointer) {}
}

void main() {
  Widget wrap(Widget child) => WidgetsApp(
    color: const Color(0xFF000000),
    pageRouteBuilder: <T>(RouteSettings settings, WidgetBuilder builder) =>
        PageRouteBuilder<T>(
          settings: settings,
          pageBuilder: (context, _, _) => builder(context),
        ),
    home: child,
  );

  testWidgets(
    'SinglePointerSurface routes primary down/move/up and secondary click cleanly',
    (tester) async {
      final events = <String>[];
      await tester.pumpWidget(
        wrap(
          SinglePointerSurface(
            onDown: (_, p) =>
                events.add('down:${p.dx.round()},${p.dy.round()}'),
            onMove: (_, p) =>
                events.add('move:${p.dx.round()},${p.dy.round()}'),
            onUp: (_, p) => events.add('up:${p.dx.round()},${p.dy.round()}'),
            onCancel: (_) => events.add('cancel'),
            onSecondaryDown: (p) =>
                events.add('secondary:${p.dx.round()},${p.dy.round()}'),
            child: const SizedBox.expand(),
          ),
        ),
      );

      final g = await tester.startGesture(
        const Offset(40, 50),
        kind: PointerDeviceKind.mouse,
        buttons: kPrimaryButton,
      );
      await g.moveTo(const Offset(60, 50));
      await g.up();
      await tester.pump();

      expect(events, ['down:40,50', 'move:60,50', 'up:60,50']);

      events.clear();
      final r = await tester.startGesture(
        const Offset(80, 90),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await r.up();
      await tester.pump();

      expect(events, ['secondary:80,90']);
    },
  );

  testWidgets(
    'SinglePointerSurface yields when an overlay (PressOutside) claims the arena',
    (tester) async {
      var downs = 0;
      var ups = 0;
      await tester.pumpWidget(
        wrap(
          TapRegionSurface(
            child: Stack(
              children: [
                Positioned.fill(
                  child: SinglePointerSurface(
                    onDown: (_, _) => downs++,
                    onUp: (_, _) => ups++,
                    child: const SizedBox.expand(),
                  ),
                ),
                Positioned(
                  left: 200,
                  top: 200,
                  width: 40,
                  height: 40,
                  child: TapRegion(
                    onTapOutside: (e) {
                      GestureBinding.instance.gestureArena
                          .add(e.pointer, _SwallowMember())
                          .resolve(GestureDisposition.accepted);
                    },
                    child: const SizedBox.expand(),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      // Clicking outside the TapRegion is swallowed by the overlay -> surface never fires onDown/onUp.
      final g = await tester.startGesture(
        const Offset(20, 20),
        kind: PointerDeviceKind.mouse,
        buttons: kPrimaryButton,
      );
      await g.up();
      await tester.pump();

      expect(downs, 0);
      expect(ups, 0);
    },
  );
}
