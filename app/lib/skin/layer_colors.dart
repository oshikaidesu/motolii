import 'package:flutter/widgets.dart';

import 'package:motolii/skin/theme.dart';

// Read-only active-workspace provider for legacy callers without a WorkspaceController in scope.
Map<int, int> Function()? _activeLabelColors;

/// Binds a read-only provider for the active workspace's chosen label colours.
void bindActiveLabelColors(Map<int, int> Function()? provider) {
  _activeLabelColors = provider;
}

/// The active workspace's chosen label colours, by layer id. Each value is an index into Ableton Live's 16 colours.
Map<int, int> get chosenLabelColors =>
    Map.unmodifiable(_activeLabelColors?.call() ?? const {});

/// A layer's label colour.
/// Pass [colorIndex] or [chosen] when workspace state is available; otherwise falls back to the active workspace
/// and then a deterministic palette index spaced five apart so neighbours differ.
Color layerLabelColor(int id, {int? colorIndex, Map<int, int>? chosen}) =>
    labelColor(
      colorIndex ??
          (chosen != null ? chosen[id] : _activeLabelColors?.call()[id]) ??
          (id * 5) % _live.length,
    );

/// The label colour [k], from 0 to 15. Marks use these colours too.
Color labelColor(int k) => ColorTheme.of('Label${k + 1}', Color(_live[k]));
const _live = [
  0xFFFF94A6,
  0xFFFFA529,
  0xFFF7F47C,
  0xFFBFFB00,
  0xFF1AFF2F,
  0xFF25FFA8,
  0xFF5CFFE8,
  0xFF8BC5FF,
  0xFF5480E4,
  0xFF92A7FF,
  0xFFD86CE4,
  0xFFE553A0,
  0xFFFF3636,
  0xFFF66C03,
  0xFF10A4EE,
  0xFF00BFAF,
]; // Ableton Live's clip colours.
