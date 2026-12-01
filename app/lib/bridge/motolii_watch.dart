// Engine diagnostics, for checks and for people debugging: why the last call was refused, how long calls take,
// when the app had to wait on the engine, and the frame rate.
import 'package:ffi/ffi.dart';

import 'package:motolii/bridge/motolii.dart';

extension MotoliiWatch on Motolii {
  String get error =>
      isClosed ? '' : bindings.motolii_error(handle).toDartString();

  /// The SVG path of a shape layer's outline at the current time, with all path
  /// operators applied. Coordinates are centred at the origin, 1 unit high.
  /// Empty when the layer is not a drawable shape.
  String shapeSvg(int layer) =>
      isClosed ? '' : bindings.motolii_shape_svg(handle, layer).toDartString();

  /// The project's frame rate in frames per second.
  int get rate => isClosed ? 60 : bindings.motolii_rate(handle);

  /// The frame ranges [from, to) of the stage that are cached on disk for playback (motolii_cache).
  List<(int, int)> get cache {
    if (isClosed) return const [];
    final n = bindings
        .motolii_cache(handle)
        .toDartString()
        .split(' ')
        .where((w) => w.isNotEmpty)
        .map(int.parse)
        .toList();
    return [for (var i = 0; i + 1 < n.length; i += 2) (n[i], n[i + 1])];
  }

  /// Diagnostics for the app's thread. [broken] lists, one per line, each change it waited for, each read that
  /// waited on the project longer than 2 ms, and each take of the snapshots over its budget ([SnapshotWatch]).
  /// Empty when there are none.
  String get broken => [
    if (!isClosed) bindings.motolii_broken(handle).toDartString(),
    ...snapshotWatch.lines,
  ].where((l) => l.isNotEmpty).join('\n');

  // How many times since watching began. Reading it does not wait.
  int get brokenCount =>
      (isClosed ? 0 : bindings.motolii_broken_count(handle)) +
      snapshotWatch.count;
}
