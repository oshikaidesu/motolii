// The window's panels (PanelLayout): the tabs, which panel was brought to the front, the tool open in the tool panel,
// and what each panel keeps of its own view.
import 'package:flutter/foundation.dart' show VoidCallback;

import 'package:motolii/storage/io/disk.dart' show existsFile;
import 'package:motolii/storage/io/disk.dart' show readTextNow;
import 'package:motolii/workspace/state/document/engine_access.dart'
    show shelvesFolder;
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/window/pane.dart';

/// The layout that workspace [name] ships as, trimmed, or null when it ships none.
String? shippedLayoutOf(String name) {
  final file = '${shelvesFolder()}/workspaces/${name.toLowerCase()}.layout';
  return existsFile(file) ? readTextNow(file).trim() : null;
}

/// Canonical keys for Stage panel view state so typos fail at compile time
/// instead of silently writing dead entries into [PanelLayout.view].
abstract final class StageViewKey {
  static const tool = 'stage.tool';
  static const zoom = 'stage.zoom';
  static const safe = 'stage.safe';
  static const grid = 'stage.grid';
  static const alpha = 'stage.alpha';
  static const overlay2d = 'stage.overlay2d';
  static const rulers = 'stage.rulers';
  static const navigator = 'stage.navigator';
  static const options = 'stage.options';
  static const overview = 'stage.overview';
  static const isolate = 'stage.isolate';
  static const eye = 'stage.eye';
  static const pickTarget = 'stage.pickTarget';
}

/// The window's panels: its tabs, the panel last brought to the front, the tool open in the tool panel, and the view
/// state each panel keeps by name.
class PanelLayout {
  /// Creates it with no tabs and nothing brought to the front.
  /// [onViewChanged] is called when a value of [view] changes, [onFronted] every time a panel is brought to the front.
  PanelLayout({
    required this._layers,
    required this._onViewChanged,
    required this._onFronted,
  });

  final List<Layer> Function() _layers;
  final VoidCallback _onViewChanged, _onFronted;

  /// View state by name ('stage.tool', 'fold.Transform'): what a panel keeps of itself that is not part of the document.
  final view = <String, Object?>{};

  /// The view state kept under [name], or [otherwise] when there is none.
  T viewOf<T>(String name, T otherwise) => view[name] as T? ?? otherwise;

  /// Keeps [value] as the view state under [name].
  void setView(String name, Object? value) {
    if (view[name] == value) return;
    view[name] = value;
    _onViewChanged();
  }

  /// Whether the project currently has any camera layer.
  bool get hasCamera => _layers().any((l) => l.kind == LayerKind.camera);

  /// Whether the stage shows the infinite Boxcam canvas (default true) instead of active camera preview.
  /// Works with or without a Camera layer (implicit default Boxcam until moved).
  bool get freeEye => viewOf(StageViewKey.overview, true);

  /// Switches the stage between the active camera and the 3D overview.
  void setOverview(bool on) => setView(StageViewKey.overview, on);

  /// The group/parent layer currently isolated for pre-comp-style centered local editing, or null.
  int? get isolatedGroup {
    final id = viewOf<int?>(StageViewKey.isolate, null);
    if (id == null || id <= 0) return null;
    return _layers().any((l) => l.id == id) ? id : null;
  }

  /// Sets the isolated group/parent layer ID (null exits back to the full stage).
  void setIsolatedGroup(int? id) =>
      setView(StageViewKey.isolate, id != null && id > 0 ? id : null);

  /// The working camera's position as an orbit around the world's centre: yaw, pitch and distance.
  /// Defaults straight-on at 1:1 distance so entering Edit View never shrinks the Stage.
  List<double> get eye => viewOf(StageViewKey.eye, const [0.0, 0.0, 1.0]);

  /// The tool currently open inside the Tool Panel, or null to show the Tools catalog.
  String? toolPanelManual;

  /// Every tab in the window, set once by Workspace. The tool panel's catalog is the tabs that do not start in a strip.
  List<Pane> panes = const [];

  /// The tabs of [panes] that are opened inside the tool panel.
  List<Pane> get tools => [
    for (final p in panes)
      if (p.at == PaneStrip.catalog) p,
  ];

  /// Opens the tool [name] in the tool panel and brings the tool panel to the front.
  void openToolPanel(String? name) {
    toolPanelManual = name;
    front('Tool Panel');
  }

  /// Brings a panel to the front of its tabs (the panels follow, see panes.dart).
  void front(String pane) {
    fronted = (pane, (fronted?.$2 ?? 0) + 1);
    _onFronted();
  }

  /// The panel last brought to the front, with a count that goes up every time, so that fronting the same panel again is heard.
  (String, int)? fronted;

  /// Incremented whenever the user asks to reset the active workspace layout to defaults.
  int layoutResetCount = 0;

  /// Resets the active workspace's docking layout back to its shipped default.
  void resetLayout() {
    layoutResetCount++;
    _onFronted();
  }

  /// Set of pane names currently open in the docking layout (kept in sync by `Panes`).
  Set<String> openTabs = const {};

  /// True while `Camera View` is docked side-by-side in a separate split from `Stage`.
  bool isTwoViews = false;

  /// Records the set of pane names currently mounted in the docking layout.
  void syncOpenTabs(Set<String> ids, {bool twoViews = false}) {
    if (openTabs.length == ids.length &&
        openTabs.containsAll(ids) &&
        isTwoViews == twoViews) {
      return;
    }
    openTabs = Set.unmodifiable(ids);
    isTwoViews = twoViews;
    _onFronted();
  }

  /// Request to toggle [pane] side-by-side next to [beside] (used by Two Views).
  (String, String, int)? splitToggle;

  /// Toggles [pane] open in a side-by-side split beside [beside].
  void toggleSplitPane(String pane, {required String beside}) {
    splitToggle = (pane, beside, (splitToggle?.$3 ?? 0) + 1);
    _onFronted();
  }

  /// A custom tool pane requested to open as an independent closable docking tab
  /// (optionally docked onto a specific target pane [onPane]).
  (Pane, String?, int)? dockOpened;

  /// Opens [pane] as an independent closable tab in the workspace docking layout
  /// (docked onto [onPane] when given, or fronts it if already open).
  void openDockTab(Pane pane, {String? onPane}) {
    dockOpened = (pane, onPane, (dockOpened?.$3 ?? 0) + 1);
    _onFronted();
  }

  /// The tool the tool panel shows: the one opened by hand, else 'Tools'.
  String get toolPanel => toolPanelManual ?? 'Tools';

  /// Handles a link from another panel to a panel (fonts, colours, ease): the dock or tool panel shows it.
  void route(String to) => front(to.split('›').last.trim());
}
