// Typed workspace-owned shelf controllers disposed deterministically with WorkspaceController.
import 'package:flutter/foundation.dart' show ValueNotifier, visibleForTesting;

import 'package:motolii/workspace/dock/colors/colors_controller.dart';
import 'package:motolii/workspace/dock/common/shelf_tags.dart';
import 'package:motolii/workspace/dock/effects/effects_controller.dart';
import 'package:motolii/workspace/dock/fonts/fonts_controller.dart';
import 'package:motolii/workspace/dock/media/media_controller.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

/// Lazy, workspace-owned shelf controllers registered once per [WorkspaceController].
class DockControllers {
  DockControllers._(this._ws) : _tags = ShelfTags.shared;

  /// Returns the [DockControllers] owned by [ws], creating it on first use.
  static DockControllers of(WorkspaceController ws) =>
      ws.ownService<DockControllers>(
        () => DockControllers._(ws),
        (d) => d.dispose(),
      );

  /// Seeds custom shelf controller instances on [ws] for tests before shelves build.
  @visibleForTesting
  static DockControllers seedForTest(
    WorkspaceController ws, {
    ValueNotifier<int>? reads,
    ShelfTags? tags,
    MediaController? media,
    ColorsController? colors,
    EffectsController? effects,
    FontsController? fonts,
  }) {
    final d = of(ws);
    if (reads != null) d._reads = reads;
    if (tags != null) d._tags = tags;
    if (media != null) d._media = media;
    if (colors != null) d._colors = colors;
    if (effects != null) d._effects = effects;
    if (fonts != null) d._fonts = fonts;
    return d;
  }

  final WorkspaceController _ws;
  ShelfTags _tags;
  ValueNotifier<int>? _reads;
  MediaController? _media;
  ColorsController? _colors;
  EffectsController? _effects;
  FontsController? _fonts;
  bool _disposed = false;

  bool get isDisposed => _disposed;

  /// The tags of the shelves' items and the words searches complete from.
  ShelfTags get tags => _tags;

  /// Goes up each time a shelf finishes reading from disk off the UI thread.
  ValueNotifier<int> get reads => _reads ??= ValueNotifier<int>(0);

  MediaController get media => _media ??= MediaController(_ws, reads, tags);

  ColorsController get colors => _colors ??= ColorsController();

  EffectsController get effects => _effects ??= EffectsController(tags);

  FontsController get fonts => _fonts ??= FontsController(reads, tags);

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    // Dispose child controllers before shared `reads` so in-flight callbacks never hit a disposed notifier.
    _media?.dispose();
    _colors?.dispose();
    _effects?.dispose();
    _fonts?.dispose();
    _reads?.dispose();
  }
}
