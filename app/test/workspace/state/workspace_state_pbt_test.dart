// Property-based & stateful invariant tests for Workspace Selection,
// TimelineRows layout safety, TimelineViewport math, and PanelNode AST fuzzing.
import 'package:flutter_test/flutter_test.dart';
import 'package:kiri_check/kiri_check.dart';

import 'package:motolii/widgets/custom_ui/panel_node.dart' show PanelNode;
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/slip_edit.dart';
import 'package:motolii/workspace/timeline/timeline_media_cache.dart';
import 'package:motolii/workspace/timeline/timeline_rows.dart';
import 'package:motolii/workspace/timeline/timeline_viewport.dart';

void main() {
  group('Workspace Selection & TimelineRows stateful PBT', () {
    property('random selection, deletion, and group-link sequences keep Selection & TimelineRows consistent', () {
      final opArb = combine3(
        integer(
          min: 0,
          max: 5,
        ), // 0=select,1=pickMany,2=delete,3=add,4=toggleGroup,5=filter
        integer(min: 1, max: 12),
        integer(min: 1, max: 12),
      );
      forAll(list(opArb, minLength: 1, maxLength: 30), (ops) {
        final ws = WorkspaceController();
        final vp = TimelineViewport(() => 240);
        final media = TimelineMediaCache();
        final slip = SlipEdit(media: media);
        final rows = TimelineRows(
          workspaceOf: () => ws,
          viewport: vp,
          media: media,
          slip: slip,
        );
        try {
          var nextId = 1;
          for (var i = 0; i < 6; i++) {
            final id = nextId++;
            ws.layers.add(
              Layer(
                id,
                'Layer $id',
                i == 0 ? LayerKind.group : LayerKind.shape,
                0,
                120,
                const [],
                groupLinks: i == 0 ? const [2, 3] : const [],
              ),
            );
          }
          for (final (kind, a, b) in ops) {
            switch (kind) {
              case 0:
                ws.select(a <= ws.layers.length ? ws.layers[a - 1].id : null);
              case 1:
                final ids = [
                  for (final l in ws.layers)
                    if (l.id == a || l.id == b) l.id,
                ];
                ws.pickMany(ids);
              case 2:
                ws.layers.removeWhere((l) => l.id == a);
                ws.selection.syncWithLayers();
              case 3:
                final id = nextId++;
                ws.layers.add(
                  Layer(
                    id,
                    'L$id',
                    b.isEven ? LayerKind.shape : LayerKind.group,
                    0,
                    90,
                    const [],
                    // Intentionally allow cyclic/self/missing links to fuzz layout resilience.
                    groupLinks: b.isEven ? const [] : [id, a, b],
                  ),
                );
              case 4:
                ws.turnGroup(a);
              case 5:
                rows.setFilter(a.isEven ? '' : 'L');
            }

            final validIds = {for (final l in ws.layers) l.id};
            if (ws.selected != null) {
              expect(validIds.contains(ws.selected), isTrue);
            }
            expect(ws.many.every(validIds.contains), isTrue);
            if (ws.many.isNotEmpty) {
              expect(ws.selected, isNotNull);
            }

            final laid = rows.layOut();
            expect(laid.length, equals(rows.order.length));
            for (final r in laid) {
              expect(r.inF, lessThanOrEqualTo(r.outF));
            }
          }
        } finally {
          rows.dispose();
          slip.dispose();
          media.dispose();
          vp.dispose();
          ws.dispose();
        }
      }, maxExamples: 60);
    });
  });

  group('TimelineViewport math invariant PBT', () {
    property('x(frameAt(px)) round-trips and scroll/zoom stay finite under any resize/zoom/scroll sequence', () {
      final stepArb = combine3(
        float(min: 200.0, max: 3000.0, nan: false, infinity: false),
        float(min: 0.25, max: 16.0, nan: false, infinity: false),
        float(min: -500.0, max: 5000.0, nan: false, infinity: false),
      );
      forAll(list(stepArb, minLength: 1, maxLength: 10), (steps) {
        final vp = TimelineViewport(() => 600);
        try {
          for (final (width, zoom, scrollDelta) in steps) {
            vp.layout(trackWidth: width, rowsHeight: 300, rows: 20);
            vp.setZoom(zoom, anchor: 100);
            vp.scrollBy(scrollDelta);
            expect(vp.pixelsPerFrame.isFinite && vp.pixelsPerFrame > 0, isTrue);
            expect(vp.scroll.isFinite && vp.scroll >= 0, isTrue);
            expect(vp.zoom.isFinite && vp.zoom > 0, isTrue);
            final v = vp.view;
            expect(v.frameAt(v.x(123.5)), closeTo(123.5, 1e-6));
          }
        } finally {
          vp.dispose();
        }
      }, maxExamples: 80);
    });
  });

  group('PanelNode.fromJson fuzz PBT', () {
    property(
      'malformed and adversarial JSON nodes never throw uncaught exceptions',
      () {
        final nodeArb = combine5(
          constantFrom(const [
            'column',
            'row',
            'box',
            'slider',
            'knob',
            'button',
            'text',
            'image',
            'canvas',
            'unknown_widget',
            '',
          ]),
          float(min: -1e9, max: 1e9, nan: true, infinity: true),
          float(min: -1e9, max: 1e9, nan: true, infinity: true),
          string(minLength: 0, maxLength: 32),
          boolean(),
        );
        forAll(nodeArb, (input) {
          final (type, minV, maxV, label, badChildren) = input;
          final payload = <String, Object?>{
            'type': type,
            'label': label,
            'min': minV,
            'max': maxV,
            'value': minV,
            'width': maxV,
            'height': minV,
            'children': badChildren
                ? [
                    'not_a_map',
                    42,
                    null,
                    {'type': 'slider', 'min': maxV, 'max': minV},
                  ]
                : <Object?>[],
          };
          expect(() => PanelNode.fromJson(payload), returnsNormally);
          expect(() => PanelNode.fromJson(null), returnsNormally);
          expect(() => PanelNode.fromJson(label), returnsNormally);
        }, maxExamples: 100);
      },
    );
  });
}
