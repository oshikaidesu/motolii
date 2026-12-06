// Shared in-flight lock and progress notifier for Detach Audio so Inspector and context menus prevent duplicate runs.
import 'package:flutter/foundation.dart'
    show ValueListenable, ValueNotifier, VoidCallback;

import 'package:motolii/workspace/state/media/media_service.dart'
    show detachAudioFromLayer;
import 'package:motolii/workspace/state/workspace_controller.dart';

/// Layer IDs currently extracting audio into standalone tracks.
final detachingAudioLayers = ValueNotifier<Set<int>>(const <int>{});

/// Whether [layerId] (or any layer when null) is currently detaching audio.
bool isDetachingAudio([int? layerId]) => layerId == null
    ? detachingAudioLayers.value.isNotEmpty
    : detachingAudioLayers.value.contains(layerId);

/// Read-only [ValueListenable] exposing whether [layerId] is currently detaching audio.
class LayerDetachingListenable implements ValueListenable<bool> {
  const LayerDetachingListenable(this.layerId);
  final int layerId;

  @override
  bool get value => detachingAudioLayers.value.contains(layerId);

  @override
  void addListener(VoidCallback listener) =>
      detachingAudioLayers.addListener(listener);

  @override
  void removeListener(VoidCallback listener) =>
      detachingAudioLayers.removeListener(listener);
}

/// Wraps [detachAudioFromLayer] with per-layer re-entrancy protection and state notification.
Future<void> runDetachAudio(
  WorkspaceController ws,
  int layerId, {
  Future<void> Function(WorkspaceController ws, int layerId)? runner,
}) async {
  if (detachingAudioLayers.value.contains(layerId)) return;
  detachingAudioLayers.value = {...detachingAudioLayers.value, layerId};
  try {
    await (runner ?? detachAudioFromLayer)(ws, layerId);
  } finally {
    final next = Set<int>.of(detachingAudioLayers.value)..remove(layerId);
    detachingAudioLayers.value = next;
  }
}
