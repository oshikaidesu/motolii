// Verifies Motion physics invariants (Spatial vs. Effects springs, Reduced Motion)
// and WCAG AA contrast floors across Dark and Light modes (DESIGN.md §2, §4).
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';

double _contrastRatio(Color a, Color b) {
  final l1 = math.max(a.computeLuminance(), b.computeLuminance());
  final l2 = math.min(a.computeLuminance(), b.computeLuminance());
  return (l1 + 0.05) / (l2 + 0.05);
}

void main() {
  group('Motion physics (DESIGN.md §4)', () {
    test(
      'Spatial spring curves start at 0, end at 1, and gently overshoot',
      () {
        for (final curve in [
          Motion.spatialFastCurve,
          Motion.spatialCurve,
          Motion.spatialSlowCurve,
        ]) {
          expect(curve.transform(0.0), 0.0);
          expect(curve.transform(1.0), 1.0);
          var maxV = 0.0;
          for (var i = 1; i < 100; i++) {
            final v = curve.transform(i / 100.0);
            if (v > maxV) maxV = v;
          }
          // Subtle Pro-App overshoot: > 1.0, never toy-like (> 1.08).
          expect(maxV, greaterThan(1.0));
          expect(maxV, lessThan(1.08));
        }
      },
    );

    test(
      'Effects spring curves are strictly monotonic with zero overshoot',
      () {
        for (final curve in [Motion.effectsFastCurve, Motion.effectsCurve]) {
          expect(curve.transform(0.0), 0.0);
          expect(curve.transform(1.0), 1.0);
          var prev = 0.0;
          for (var i = 1; i <= 100; i++) {
            final v = curve.transform(i / 100.0);
            expect(v, greaterThanOrEqualTo(prev - 1e-9));
            expect(v, lessThanOrEqualTo(1.0));
            prev = v;
          }
        }
      },
    );

    testWidgets(
      'Motion.durOf and curveOf collapse when disableAnimations is on',
      (tester) async {
        late Duration resolvedDur;
        late Curve resolvedCurve;
        late bool isReduced;

        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: Builder(
              builder: (context) {
                isReduced = Motion.reduced(context);
                resolvedDur = Motion.durOf(context, Motion.spatialDur);
                resolvedCurve = Motion.curveOf(context, Motion.spatialCurve);
                return const SizedBox.shrink();
              },
            ),
          ),
        );

        expect(isReduced, isTrue);
        expect(resolvedDur, Duration.zero);
        expect(resolvedCurve, Curves.linear);
      },
    );
  });

  group('Contrast floors (DESIGN.md §2)', () {
    tearDown(() {
      Grey.shade.value = Shade.dark;
    });

    for (final shade in Shade.values) {
      test('${shade.name} mode meets WCAG AA (>= 4.5:1) on body, well, card', () {
        Grey.shade.value = shade;
        final grounds = {
          'body': WindowTokens.body,
          'well': WindowTokens.well,
          'card': WindowTokens.card,
        };
        final inks = {
          'g56(dim)': Grey.g56,
          'g63(label)': Grey.g63,
          'g76': Grey.g76,
          'g91(name)': Grey.g91,
          'g95(strong)': Grey.g95,
          'alert': WindowTokens.alert,
        };
        for (final ink in inks.entries) {
          for (final bg in grounds.entries) {
            final ratio = _contrastRatio(ink.value, bg.value);
            expect(
              ratio,
              greaterThanOrEqualTo(4.5),
              reason:
                  '${shade.name}: ${ink.key} on ${bg.key} was ${ratio.toStringAsFixed(2)}:1',
            );
          }
        }
        expect(
          _contrastRatio(WindowTokens.onAccent, WindowTokens.accent),
          greaterThanOrEqualTo(7.0),
        );
      });
    }
  });
}
