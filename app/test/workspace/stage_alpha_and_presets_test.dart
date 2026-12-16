// Pure-Dart tests for Stage selection handles hit-testing/edge axes and panel preset CRUD.
import 'dart:math' as math;
import 'dart:ui' show Offset, Size;

import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/storage/project/panel_presets_file.dart'
    show readPanelPresets, writePanelPresets;
import 'package:motolii/workspace/stage/selection_handles.dart'
    show edgeAxisForHandle, hitSelectionHandle, selectionHandles;
import 'package:motolii/workspace/state/stage/art_scene.dart' show ArtBox;

void main() {
  group('selection_handles hit-testing and edge axes', () {
    ArtBox boxAt(Offset c, Size size, {double angle = 0, Offset? anchor}) =>
        ArtBox(c, size, angle, anchor ?? c);

    test(
      'hits corners, sides, turn knob, and outside-corner rotation zone',
      () {
        final b = boxAt(const Offset(100, 100), const Size(100, 80));
        final h = selectionHandles((p) => p, b, knob: true);

        expect(hitSelectionHandle(h, h['corner 0']!), ('scale', 'corner 0'));
        expect(hitSelectionHandle(h, h['corner 2']!), ('scale', 'corner 2'));
        expect(hitSelectionHandle(h, h['side 0']!), ('edge', 'side 0'));
        expect(hitSelectionHandle(h, h['side 1']!), ('edge', 'side 1'));
        expect(hitSelectionHandle(h, h['turn']!), ('turn', 'turn'));

        expect(hitSelectionHandle(h, h['corner 0']! + const Offset(-11, -11)), (
          'turn',
          'turn',
        ));
        expect(
          hitSelectionHandle(h, h['corner 0']! + const Offset(-18, -18)),
          isNull,
        );
        final noKnob = selectionHandles((p) => p, b, knob: false);
        expect(
          hitSelectionHandle(
            noKnob,
            noKnob['corner 0']! + const Offset(-11, -11),
          ),
          isNull,
        );
      },
    );

    test('prioritizes body center on tiny layers (< 24px)', () {
      final tiny = selectionHandles(
        (p) => p,
        boxAt(const Offset(50, 50), const Size(14, 14)),
        knob: true,
      );
      expect(hitSelectionHandle(tiny, const Offset(50, 50)), isNull);
      expect(hitSelectionHandle(tiny, const Offset(54, 50)), isNull);
      expect(
        hitSelectionHandle(tiny, tiny['corner 0']! + const Offset(-2, -2)),
        ('scale', 'corner 0'),
      );
    });

    test('handles anchor pivot gating and crop handles', () {
      final centered = selectionHandles(
        (p) => p,
        boxAt(const Offset(100, 100), const Size(100, 80)),
        knob: true,
      );
      expect(hitSelectionHandle(centered, const Offset(100, 100)), isNull);
      expect(
        hitSelectionHandle(centered, const Offset(100, 100), allowAnchor: true),
        isNull,
      );
      expect(
        hitSelectionHandle(
          centered,
          const Offset(100, 100),
          allowAnchor: true,
          altPressed: true,
        ),
        ('pivot', 'anchor'),
      );

      final offsetAnchor = selectionHandles(
        (p) => p,
        boxAt(
          const Offset(100, 100),
          const Size(100, 80),
          anchor: const Offset(125, 100),
        ),
        knob: true,
      );
      expect(
        hitSelectionHandle(
          offsetAnchor,
          const Offset(125, 100),
          allowAnchor: true,
        ),
        ('pivot', 'anchor'),
      );

      final cropped = selectionHandles(
        (p) => p,
        boxAt(const Offset(100, 100), const Size(120, 100)),
        knob: true,
        crop: const [0.1, 0.1, 0.1, 0.1],
      );
      expect(hitSelectionHandle(cropped, cropped['crop 0']!), (
        'crop 0',
        'crop 0',
      ));
      expect(hitSelectionHandle(cropped, cropped['crop c1']!), (
        'crop c1',
        'crop c1',
      ));
    });

    test('edgeAxisForHandle computes unit resize axes including rotation', () {
      final aligned = selectionHandles(
        (p) => p,
        boxAt(const Offset(100, 100), const Size(100, 80)),
        knob: true,
      );
      final left = edgeAxisForHandle(aligned, 'side 0')!;
      final top = edgeAxisForHandle(aligned, 'side 1')!;
      final right = edgeAxisForHandle(aligned, 'side 2')!;
      final bottom = edgeAxisForHandle(aligned, 'side 3')!;
      expect(left.dx, closeTo(-1, 1e-6));
      expect(left.dy, closeTo(0, 1e-6));
      expect(top.dx, closeTo(0, 1e-6));
      expect(top.dy, closeTo(-1, 1e-6));
      expect(right.dx, closeTo(1, 1e-6));
      expect(right.dy, closeTo(0, 1e-6));
      expect(bottom.dx, closeTo(0, 1e-6));
      expect(bottom.dy, closeTo(1, 1e-6));

      final rotated = selectionHandles(
        (p) => p,
        boxAt(const Offset(100, 100), const Size(100, 80), angle: math.pi / 2),
        knob: true,
      );
      final rotRight = edgeAxisForHandle(rotated, 'side 2')!;
      expect(rotRight.dx, closeTo(0, 1e-6));
      expect(rotRight.dy, closeTo(1, 1e-6));

      expect(edgeAxisForHandle(aligned, 'corner 0'), isNull);
      expect(edgeAxisForHandle(aligned, 'side 9'), isNull);
    });
  });

  test(
    'writePanelPresets and readPanelPresets save, update, and delete cleanly',
    () {
      const cardName = 'VismPurePresetCrudTest';
      writePanelPresets(cardName, const {});
      addTearDown(() => writePanelPresets(cardName, const {}));

      writePanelPresets(cardName, {
        'Preset 1': {'amount': 0.85, 'mode': 'Soft'},
      });
      expect(readPanelPresets(cardName), {
        'Preset 1': {'amount': 0.85, 'mode': 'Soft'},
      });

      writePanelPresets(cardName, const {});
      expect(readPanelPresets(cardName), isEmpty);
    },
  );
}
