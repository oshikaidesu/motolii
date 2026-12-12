// Low-overhead docking layout helpers: weight-preserving DockingLayout subclass
// (across user tab drags, splits, adds, and closes) and zero-rebuild width observer.
import 'package:docking/docking.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// [DockingLayout] that preserves split weights across every structural mutation
/// (`moveItem`, `addItemOn`, `addItemOnRoot`, `removeItem`) — including direct
/// user tab drags and splits inside [Docking].
class PreservingDockingLayout extends DockingLayout {
  PreservingDockingLayout({super.root, this.onStructureMutated});

  /// Called once after any structural mutation completes (drag/drop/split/add/remove).
  VoidCallback? onStructureMutated;

  bool _suppressNotify = false;

  @override
  void moveItem({
    required DockingItem draggedItem,
    required DropArea targetArea,
    DropPosition? dropPosition,
    int? dropIndex,
  }) {
    preservingWeights(
      () => super.moveItem(
        draggedItem: draggedItem,
        targetArea: targetArea,
        dropPosition: dropPosition,
        dropIndex: dropIndex,
      ),
      ignoreId: '${draggedItem.id}',
    );
    onStructureMutated?.call();
  }

  @override
  void addItemOn({
    required DockingItem newItem,
    required DropArea targetArea,
    DropPosition? dropPosition,
    int? dropIndex,
  }) {
    preservingWeights(
      () => super.addItemOn(
        newItem: newItem,
        targetArea: targetArea,
        dropPosition: dropPosition,
        dropIndex: dropIndex,
      ),
      ignoreId: '${newItem.id}',
    );
    onStructureMutated?.call();
  }

  @override
  void addItemOnRoot({
    required DockingItem newItem,
    DropPosition? dropPosition,
    int? dropIndex,
  }) {
    preservingWeights(
      () => super.addItemOnRoot(
        newItem: newItem,
        dropPosition: dropPosition,
        dropIndex: dropIndex,
      ),
      ignoreId: '${newItem.id}',
    );
    onStructureMutated?.call();
  }

  @override
  void removeItem({required DockingItem item}) {
    preservingWeights(
      () => super.removeItem(item: item),
      ignoreId: '${item.id}',
    );
    onStructureMutated?.call();
  }

  /// Snapshots all split weights before [mutate] and restores matching splits
  /// (and proportional sibling weights when a split gains or loses a child)
  /// without emitting an extra intermediate notification.
  void preservingWeights(void Function() mutate, {String? ignoreId}) {
    final before = root;
    final exactSplits = <(bool, String), List<(String, double?)>>{};
    final childWeights = <(bool, String), double>{};
    if (before != null) {
      _recordWeights(before, exactSplits, childWeights, ignoreId: ignoreId);
    }
    _suppressNotify = true;
    try {
      mutate();
      final after = root;
      if (after != null &&
          (exactSplits.isNotEmpty || childWeights.isNotEmpty)) {
        _restoreWeights(after, exactSplits, childWeights, ignoreId: ignoreId);
      }
    } finally {
      _suppressNotify = false;
    }
    notifyListeners();
  }

  @override
  void notifyListeners() {
    if (_suppressNotify) return;
    super.notifyListeners();
  }

  static String _signature(DockingArea area, {String? ignoreId}) {
    final ids = <String>[];
    void walk(DockingArea node) {
      if (node is DockingItem) {
        final id = '${node.id}';
        if (id != ignoreId) ids.add(id);
      } else if (node is DockingParentArea) {
        for (var i = 0; i < node.childrenCount; i++) {
          walk(node.childAt(i));
        }
      }
    }

    walk(area);
    ids.sort();
    return ids.join('\x00');
  }

  static void _recordWeights(
    DockingArea area,
    Map<(bool, String), List<(String, double?)>> exactOut,
    Map<(bool, String), double> childOut, {
    String? ignoreId,
  }) {
    if (area is DockingRow || area is DockingColumn) {
      final parent = area as DockingParentArea;
      final isRow = area is DockingRow;
      final parentSig = _signature(area, ignoreId: ignoreId);
      if (parentSig.isNotEmpty) {
        final list = <(String, double?)>[];
        for (var i = 0; i < parent.childrenCount; i++) {
          final child = parent.childAt(i);
          final sig = _signature(child, ignoreId: ignoreId);
          final w = child.weight;
          list.add((sig, w));
          if (sig.isNotEmpty && w != null && w.isFinite && w > 0) {
            childOut[(isRow, sig)] = w;
          }
        }
        exactOut[(isRow, parentSig)] = list;
      }
      for (var i = 0; i < parent.childrenCount; i++) {
        _recordWeights(
          parent.childAt(i),
          exactOut,
          childOut,
          ignoreId: ignoreId,
        );
      }
    }
  }

  static bool _restoreWeights(
    DockingArea area,
    Map<(bool, String), List<(String, double?)>> exactWeights,
    Map<(bool, String), double> childWeights, {
    String? ignoreId,
  }) {
    var restored = false;
    if (area is DockingRow || area is DockingColumn) {
      final parent = area as DockingParentArea;
      final isRow = area is DockingRow;
      final parentSig = _signature(area, ignoreId: ignoreId);
      final saved = exactWeights[(isRow, parentSig)];
      var handled = false;

      if (saved != null && saved.length == parent.childrenCount) {
        var allMatch = true;
        var sum = 0.0;
        var weightedCount = 0;
        for (var i = 0; i < parent.childrenCount; i++) {
          final child = parent.childAt(i);
          if (_signature(child, ignoreId: ignoreId) != saved[i].$1) {
            allMatch = false;
            break;
          }
          final w = saved[i].$2;
          if (w != null && w.isFinite && w > 0 && child.size == null) {
            sum += w;
            weightedCount++;
          }
        }
        if (allMatch && weightedCount > 0 && sum > 0) {
          for (var i = 0; i < parent.childrenCount; i++) {
            final child = parent.childAt(i);
            final w = saved[i].$2;
            if (w != null && w.isFinite && w > 0 && child.size == null) {
              _setAreaWeight(child, w / sum);
              restored = true;
            }
          }
          handled = true;
        }
      }

      // When a split gained or lost a child (e.g. tab dragged into/out of a row),
      // preserve the relative proportions of surviving siblings instead of snapping
      // every divider back to equal 50/50 shares.
      if (!handled && parent.childrenCount >= 2) {
        final matched = <int, double>{};
        var matchedSum = 0.0;
        var resizableCount = 0;
        for (var i = 0; i < parent.childrenCount; i++) {
          final child = parent.childAt(i);
          if (child.size != null) continue;
          resizableCount++;
          final sig = _signature(child, ignoreId: ignoreId);
          final w = sig.isEmpty ? null : childWeights[(isRow, sig)];
          if (w != null && w.isFinite && w > 0) {
            matched[i] = w;
            matchedSum += w;
          }
        }
        if (matched.isNotEmpty && matchedSum > 0 && resizableCount >= 2) {
          final newCount = resizableCount - matched.length;
          final newShare = newCount > 0
              ? (newCount / (resizableCount + 1)).clamp(0.15, 0.5)
              : 0.0;
          final keptShare = 1.0 - newShare;
          for (var i = 0; i < parent.childrenCount; i++) {
            final child = parent.childAt(i);
            if (child.size != null) continue;
            final w = matched[i];
            if (w != null) {
              _setAreaWeight(child, keptShare * (w / matchedSum));
            } else if (newCount > 0) {
              _setAreaWeight(child, newShare / newCount);
            }
            restored = true;
          }
        }
      }

      for (var i = 0; i < parent.childrenCount; i++) {
        if (_restoreWeights(
          parent.childAt(i),
          exactWeights,
          childWeights,
          ignoreId: ignoreId,
        )) {
          restored = true;
        }
      }
    }
    return restored;
  }
}

// multi_split_view 2.4 / docking 1.16 expose no public in-place weight setter
// without rebuilding and discarding keepAlive panes.
void _setAreaWeight(DockingArea area, double weight) {
  // ignore: invalid_use_of_internal_member
  area.updateWeight(weight);
}

/// Reports layout width changes of [child] without rebuilding [child] during
/// divider drags (replaces `LayoutBuilder` around heavy pane trees).
class PaneWidthObserver extends SingleChildRenderObjectWidget {
  const PaneWidthObserver({
    super.key,
    required this.onWidth,
    required super.child,
  });

  final ValueChanged<double> onWidth;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderPaneWidthObserver(onWidth);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderPaneWidthObserver).onWidth = onWidth;
  }
}

class _RenderPaneWidthObserver extends RenderProxyBox {
  _RenderPaneWidthObserver(this.onWidth);

  ValueChanged<double> onWidth;
  double? _lastWidth;

  @override
  void performLayout() {
    super.performLayout();
    final w = size.width;
    if (w.isFinite &&
        w > 0 &&
        (_lastWidth == null || (w - _lastWidth!).abs() >= 2)) {
      _lastWidth = w;
      onWidth(w);
    }
  }
}
