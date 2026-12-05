// Regression tests for RowFlags live state (solo, hidden, audio mute).
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/row_flags.dart';

Layer _layer(
  int id, {
  bool hidden = false,
  bool solo = false,
  bool muted = false,
  LayerKind kind = LayerKind.shape,
}) => Layer(
  id,
  'Layer $id',
  kind,
  0,
  60,
  const [],
  hidden: hidden,
  solo: solo,
  muted: muted,
);

void main() {
  test('RowFlags reflects solo, hidden, and muted flags without stale Expando cache', () {
    final ws = WorkspaceController();
    addTearDown(ws.dispose);

    ws.layers.addAll([_layer(1), _layer(2, kind: LayerKind.audio)]);
    final flags = RowFlags(ws);
    expect(flags.anySolo, isFalse);
    expect(flags.isSolo(1), isFalse);
    expect(flags.isHidden(1), isFalse);
    expect(flags.isAudioMuted(2), isFalse);

    // Simulate ProjectReader._rereadTaken updating layers[i] and byId[id] in place.
    final soloed = _layer(1, solo: true);
    ws.layers[0] = soloed;
    ws.project.byId[1] = soloed;
    expect(flags.anySolo, isTrue);
    expect(flags.isSolo(1), isTrue);

    final hidden = _layer(1, hidden: true);
    ws.layers[0] = hidden;
    ws.project.byId[1] = hidden;
    expect(flags.anySolo, isFalse);
    expect(flags.isSolo(1), isFalse);
    expect(flags.isHidden(1), isTrue);

    final muted = _layer(2, kind: LayerKind.audio, muted: true);
    ws.layers[1] = muted;
    ws.project.byId[2] = muted;
    expect(flags.isAudioMuted(2), isTrue);
  });
}
