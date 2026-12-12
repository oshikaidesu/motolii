// The window's panes: panels laid out by the `docking` package.
// A tab can be dragged onto another strip or split off to a side, and every divider can be resized.
// A tab cannot be detached into its own window, because that needs the native shell.
// Colors come from WindowTokens, so both the light and dark shades apply.
import 'dart:async' show Timer;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'package:docking/docking.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/project/window_settings.dart' show WindowFile;
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/widgets/forms/forms.dart';
import 'package:motolii/widgets/primitives/panel_header.dart';
import 'package:motolii/widgets/overlays/action_hints.dart'
    show ActionHint, ActionHintWidgetExt;
import 'package:motolii/widgets/overlays/tip.dart';
import 'package:motolii/workspace/state/window/pane.dart';
import 'package:motolii/workspace/state/window/panel_layout.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/window/pane_layout_engine.dart';
import 'package:motolii/workspace/window/pane_overflow_menu.dart';

class Panes extends StatefulWidget {
  const Panes({
    super.key,
    required this.panes,
    required this.workspaces,
    this.persist = false,
  });
  final List<Pane> panes;

  /// The arrangements the window switches between by name (the view state `workspace`), the first one at the start,
  /// each with the panes it brings to the front. An arrangement is written in code, or (null) it is the file
  /// `shelves/workspaces/NAME.layout` (NAME in lower case), a layout as docking writes it: the same text as one kept below.
  final Map<String, (Arrangement?, List<String>)> workspaces;

  /// When true, user tab/divider layout edits persist across restarts and project
  /// switches in [WindowFile] and reset cleanly via `Reset Layout`.
  final bool persist;

  @override
  State<Panes> createState() => _PanesState();
}

class _PanesState extends State<Panes> {
  late String _shown = widget.workspaces.keys.first;
  late final _layout = PreservingDockingLayout(
    onStructureMutated: _onStructureMutated,
  );
  WorkspaceController? _ws;

  // What the user made of each workspace left, as docking writes a layout: going back finds it as it was left, as
  // After Effects keeps the changes made to a workspace.
  final _kept = <String, String>{};
  static const _ids = _Ids();

  final _splitControllers = <MultiSplitViewController>{};
  Timer? _persistTimer;

  // Cached docking themes keyed by visual state so unrelated rebuilds keep
  // InheritedWidget identity and avoid rebuilding every TabbedView/MultiSplitView.
  (bool, bool, double)? _themeKey;
  TabbedViewThemeData? _cachedTabsTheme;
  MultiSplitViewThemeData? _cachedSplitTheme;

  /// The layout a workspace ships as, if it ships as a file.
  String? _shipped(String name) => shippedLayoutOf(name);

  static String? _persistKeyFor(String name) {
    final safe = name.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    return safe.isEmpty ? null : 'WorkspaceLayout_$safe';
  }

  String? _persistedOf(String name) {
    if (!widget.persist) return null;
    final key = _persistKeyFor(name);
    if (key == null) return null;
    final raw = WindowFile.get(key);
    return (raw != null && raw.isNotEmpty) ? raw : null;
  }

  bool _tryLoadLayout(String text) {
    try {
      _layout.load(layout: text, parser: _ids, builder: _Areas(this));
      final needsStage = widget.panes.any((p) => p.name == 'Stage');
      if (needsStage && _layout.findDockingItem('Stage') == null) {
        return false;
      }
      return _layout.root != null;
    } catch (_) {
      return false;
    }
  }

  void _loadWorkspace(String name, {bool allowSaved = true}) {
    final to = widget.workspaces[name];
    if (to == null) return;
    final kept = allowSaved ? (_kept[name] ?? _persistedOf(name)) : null;
    if (kept != null && _tryLoadLayout(kept)) {
      _kept[name] = kept;
      return;
    }
    final shipped = to.$1 == null ? _shipped(name) : null;
    if (shipped != null && _tryLoadLayout(shipped)) {
      to.$2.forEach(_toFront);
      return;
    }
    if (to.$1 != null) {
      _layout.root = to.$1!(_strip);
      to.$2.forEach(_toFront);
    }
  }

  void _switch({bool syncTabs = true}) {
    final name = _ws!.viewOf('workspace', widget.workspaces.keys.first);
    final to = widget.workspaces[name];
    if (name == _shown || to == null) return;
    _overflowMenu.close();
    final hasTarget =
        _kept.containsKey(name) ||
        _persistedOf(name) != null ||
        to.$1 != null ||
        _shipped(name) != null;
    if (!hasTarget) return;
    _captureCurrentLayout(persistNow: false);
    _shown = name;
    _loadWorkspace(name);
    _rebindSplitListeners();
    if (syncTabs) _syncOpenTabs();
  }

  void _captureCurrentLayout({bool persistNow = true}) {
    if (_layout.root == null || _dynamicPanes.isNotEmpty) return;
    final text = _layout.stringify(parser: _ids);
    if (text.isEmpty) return;
    _kept[_shown] = text;
    if (persistNow && widget.persist) {
      final key = _persistKeyFor(_shown);
      if (key != null && WindowFile.get(key) != text) {
        WindowFile.set(key, text);
      }
    }
  }

  void _schedulePersist() {
    if (_dynamicPanes.isNotEmpty) return;
    _persistTimer?.cancel();
    _persistTimer = Timer(const Duration(milliseconds: 350), () {
      if (mounted) _captureCurrentLayout(persistNow: true);
    });
  }

  void _onStructureMutated() {
    _overflowMenu.close();
    _rebindSplitListeners();
    _scheduleLabelSync();
    _schedulePersist();
    _syncOpenTabs();
  }

  void _onSplitResized() => _schedulePersist();

  void _rebindSplitListeners() {
    final current = <MultiSplitViewController>{};
    void walk(DockingArea? area) {
      if (area == null) return;
      if (area is DockingRow) {
        current.add(area.controller);
      } else if (area is DockingColumn) {
        current.add(area.controller);
      }
      if (area is DockingParentArea) {
        for (var i = 0; i < area.childrenCount; i++) {
          walk(area.childAt(i));
        }
      }
    }

    walk(_layout.root);
    for (final old in _splitControllers.difference(current)) {
      old.removeListener(_onSplitResized);
    }
    for (final added in current.difference(_splitControllers)) {
      added.addListener(_onSplitResized);
    }
    _splitControllers
      ..clear()
      ..addAll(current);
  }

  @override
  void initState() {
    super.initState();
    _loadWorkspace(_shown);
    _rebindSplitListeners();
    _layout.addListener(_onLayoutChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Subscribe only to `fronted` (not `view`) so high-frequency view updates
    // like Stage zoom/pan or Inspector card folds never rebuild the Docking tree;
    // WorkspaceScope swaps still fire didChangeDependencies because `ws != old.ws`.
    final ws = WorkspaceScope.of(context, const {WorkspaceAspect.fronted});
    if (ws == _ws) return;
    final hadPrev = _ws != null;
    _ws?.on[WorkspaceAspect.fronted]!.removeListener(_follow);
    _ws?.on[WorkspaceAspect.view]!.removeListener(_switch);
    _ws = ws
      ..on[WorkspaceAspect.fronted]!.addListener(_follow)
      ..on[WorkspaceAspect.view]!.addListener(_switch);
    if (hadPrev) {
      _fronted = null;
      _dockOpened = null;
      _splitToggle = null;
      _layoutResetCount = ws.layoutResetCount;
      final hadDynamic = _dynamicPanes.isNotEmpty;
      _dynamicPanes.clear();
      if (!widget.persist) _kept.clear();
      final prevShown = _shown;
      _switch(syncTabs: false);
      if (hadDynamic && _shown == prevShown) {
        _loadWorkspace(_shown, allowSaved: widget.persist);
        _rebindSplitListeners();
      }
    } else {
      _layoutResetCount = ws.layoutResetCount;
      _switch(syncTabs: false);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncOpenTabs();
    });
  }

  @override
  void dispose() {
    _persistTimer?.cancel();
    _overflowMenu.close();
    for (final ctrl in _splitControllers) {
      ctrl.removeListener(_onSplitResized);
    }
    _splitControllers.clear();
    _layout.removeListener(_onLayoutChanged);
    _layout.dispose();
    _ws?.on[WorkspaceAspect.fronted]!.removeListener(_follow);
    _ws?.on[WorkspaceAspect.view]!.removeListener(_switch);
    super.dispose();
  }

  (String, int)? _fronted;
  (Pane, String?, int)? _dockOpened;
  (String, String, int)? _splitToggle;
  int _layoutResetCount = 0;
  final _dynamicPanes = <String, Pane>{};
  final _overflowMenu = PaneOverflowMenuController();
  // Measured width of each pane's enclosing strip so tab labels adapt dynamically
  // without hardcoded icon-only vs named disparities.
  final _stripWidths = <String, double>{};
  final _overflowingStrips = <Object>{};
  bool _syncScheduled = false;

  void _onLayoutChanged() {
    _rebindSplitListeners();
    _scheduleLabelSync();
  }

  void _recordWidth(String paneName, double width) {
    final prev = _stripWidths[paneName];
    if (prev != null && (prev - width).abs() < 2) return;
    _stripWidths[paneName] = width;
    _scheduleLabelSync();
  }

  void _scheduleLabelSync() {
    if (_syncScheduled) return;
    _syncScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _syncScheduled = false;
      if (mounted) _syncTabLabels();
    });
  }

  /// Reads the active tab's width first because inactive tabs may still carry
  /// stale widths from a strip they were previously dragged out of.
  double? _stripWidthOf(DockingTabs area) {
    final sel = area.selectedIndex;
    if (sel >= 0 && sel < area.childrenCount) {
      if (_stripWidths['${area.childAt(sel).id}'] case final w?) return w;
    }
    for (var i = 0; i < area.childrenCount; i++) {
      if (_stripWidths['${area.childAt(i).id}'] case final w?) return w;
    }
    return null;
  }

  static double _fullTabWidth(String label, bool closable) =>
      Shape.z(closable ? 48 : 34) + label.length * Shape.z(6.4);

  static double _iconTabWidth(bool closable) => Shape.z(closable ? 42 : 28);

  bool _isStripOverflowing(DockingTabs area, {bool wasOverflowing = false}) {
    final count = area.childrenCount;
    if (count <= 1) return false;
    final width = _stripWidthOf(area);
    if (width == null) return false;
    var totalIcons = 0.0;
    for (var i = 0; i < count; i++) {
      totalIcons += _iconTabWidth(area.childAt(i).closable);
    }
    // 12px hysteresis prevents the overflow trigger from flickering near boundary.
    final threshold = totalIcons + Shape.z(wasOverflowing ? 28 : 16);
    return width < threshold;
  }

  Pane _paneById(String id) =>
      _dynamicPanes[id] ??
      widget.panes.where((p) => p.name == id).firstOrNull ??
      Pane(id, null, () => const SizedBox.shrink());

  List<TabButton> _tabStripButtons(
    BuildContext context,
    DockingTabs? tabs,
    DockingItem? item,
  ) {
    if (tabs == null ||
        !_isStripOverflowing(
          tabs,
          wasOverflowing: _overflowingStrips.contains(tabs),
        )) {
      return const [];
    }
    final btnRest = BoxDecoration(
      color: DarkGrey.transparent,
      borderRadius: Shape.round(WindowTokens.chipRadius),
    );
    final btnHover = BoxDecoration(
      color: WindowTokens.raised,
      borderRadius: Shape.round(WindowTokens.chipRadius),
    );
    return [
      TabButton(
        icon: IconProvider.path(_overflowTabsIcon),
        iconSize: Shape.z(12),
        padding: EdgeInsets.all(Shape.s(3)),
        color: Grey.g56,
        hoverColor: Grey.g95,
        disabledColor: Grey.g26,
        background: btnRest,
        hoverBackground: btnHover,
        onPressed: () {
          final panes = [
            for (var i = 0; i < tabs.childrenCount; i++)
              _paneById('${tabs.childAt(i).id}'),
          ];
          _overflowMenu.toggle(
            anchorContext: context,
            anchorTag: tabs,
            tabs: panes,
            selectedIndex: tabs.selectedIndex,
            onSelect: (index) {
              if (index < 0 || index >= tabs.childrenCount) return;
              if (tabs.selectedIndex == index) return;
              tabs.selectedIndex = index;
              _layout.rebuild();
            },
          );
        },
      ),
    ];
  }

  /// Dynamically assigns each [DockingItem.name] from its enclosing strip width:
  /// - Room for every tab's label -> all tabs show icon + name.
  /// - Tighter strip -> all tabs consistently compact to icon-only (and if icons still overflow,
  ///   [_tabStripButtons] exposes Motolii's floating [PaneOverflowMenuCard] with glyphs & names).
  void _syncTabLabels() {
    var changed = false;
    final nextOverflowing = <Object>{};

    void walk(DockingArea? area) {
      if (area == null) return;
      if (area is DockingItem) {
        final want = '${area.id}';
        if (area.name != want) {
          area.name = want;
          changed = true;
        }
        return;
      }
      if (area is DockingTabs) {
        final count = area.childrenCount;
        final width = _stripWidthOf(area);
        var totalFull = 0.0;
        var currentlyNamed = true;
        for (var i = 0; i < count; i++) {
          final child = area.childAt(i);
          totalFull += _fullTabWidth('${child.id}', child.closable);
          if (child.name == null) currentlyNamed = false;
        }
        final wasOverflowing = _overflowingStrips.contains(area);
        if (_isStripOverflowing(area, wasOverflowing: wasOverflowing)) {
          nextOverflowing.add(area);
        }
        // Hysteresis avoids label/icon oscillation during divider drags.
        final showAll =
            count <= 1 ||
            (width != null &&
                width >= totalFull + (currentlyNamed ? 0 : Shape.z(12)));
        for (var i = 0; i < count; i++) {
          final item = area.childAt(i);
          final want = showAll ? '${item.id}' : null;
          if (item.name != want) {
            item.name = want;
            changed = true;
          }
        }
        return;
      }
      if (area is DockingParentArea) {
        for (var i = 0; i < area.childrenCount; i++) {
          walk(area.childAt(i));
        }
      }
    }

    walk(_layout.root);
    if (nextOverflowing.length != _overflowingStrips.length ||
        !_overflowingStrips.containsAll(nextOverflowing)) {
      _overflowingStrips
        ..clear()
        ..addAll(nextOverflowing);
      changed = true;
    }
    if (changed) _layout.rebuild();
  }

  void _resetCurrentLayout() {
    _persistTimer?.cancel();
    _overflowMenu.close();
    final to = widget.workspaces[_shown];
    if (to == null) return;
    _kept.remove(_shown);
    if (widget.persist) {
      final key = _persistKeyFor(_shown);
      if (key != null) WindowFile.set(key, null);
    }
    _loadWorkspace(_shown, allowSaved: false);
    _rebindSplitListeners();
    _syncOpenTabs();
  }

  void _follow() {
    if (_ws!.layoutResetCount != _layoutResetCount) {
      _layoutResetCount = _ws!.layoutResetCount;
      _resetCurrentLayout();
    }
    if (_ws!.fronted case final f? when f != _fronted) {
      // A pane has asked to be brought to the front; if a permanent pane was closed, reopen it.
      _fronted = f;
      if (_layout.findDockingItem(f.$1) == null) {
        final permanent = widget.panes.where((p) => p.name == f.$1).firstOrNull;
        if (permanent != null) {
          _openDynamicTab(permanent);
        } else {
          _toFront(f.$1);
        }
      } else {
        _toFront(f.$1);
      }
    }
    if (_ws!.dockOpened case final d? when d != _dockOpened) {
      _dockOpened = d;
      _openDynamicTab(d.$1, onPane: d.$2);
    }
    if (_ws!.layout.splitToggle case final sp? when sp != _splitToggle) {
      _splitToggle = sp;
      _toggleSplitPane(sp.$1, beside: sp.$2);
    }
  }

  bool _isSplitSideBySide(String pane, String beside) {
    final item = _layout.findDockingItem(pane);
    final anchor = _layout.findDockingItem(beside);
    if (item == null || anchor == null) return false;
    final itemTabs = _layout.findDockingTabsWithItem(pane);
    final anchorTabs = _layout.findDockingTabsWithItem(beside);
    if (itemTabs != null &&
        anchorTabs != null &&
        identical(itemTabs, anchorTabs)) {
      return false;
    }
    return true;
  }

  void _toggleSplitPane(String paneName, {required String beside}) {
    final existing = _layout.findDockingItem(paneName);
    if (existing != null && _isSplitSideBySide(paneName, beside)) {
      final DropArea? backTarget =
          _layout.findDockingTabsWithItem(beside) ??
          _layout.findDockingItem(beside);
      if (backTarget != null && backTarget != existing) {
        _layout.moveItem(
          draggedItem: existing,
          targetArea: backTarget,
          dropIndex: backTarget is DockingTabs ? backTarget.childrenCount : 1,
        );
      } else {
        _layout.removeItem(item: existing);
      }
      _toFront(beside);
      _syncOpenTabs();
      return;
    }
    final DropArea? anchor =
        _layout.findDockingTabsWithItem(beside) ??
        _layout.findDockingItem(beside);
    if (anchor == null) {
      _toFront(paneName);
      return;
    }
    if (existing != null) {
      _layout.moveItem(
        draggedItem: existing,
        targetArea: anchor,
        dropPosition: DropPosition.right,
      );
      _toFront(beside);
      _toFront(paneName);
      _syncOpenTabs();
      return;
    }
    final pane = widget.panes.where((p) => p.name == paneName).firstOrNull;
    if (pane == null) return;
    _layout.addItemOn(
      newItem: _item(pane, closable: true),
      targetArea: anchor,
      dropPosition: DropPosition.right,
    );
    _toFront(beside);
    _toFront(paneName);
    _syncOpenTabs();
  }

  void _syncOpenTabs() {
    final ids = <String>{};
    void walk(DockingArea? area) {
      if (area == null) return;
      if (area is DockingItem && area.id is String) {
        ids.add(area.id as String);
      } else if (area is DockingParentArea) {
        for (var i = 0; i < area.childrenCount; i++) {
          walk(area.childAt(i));
        }
      }
    }

    walk(_layout.root);
    _ws?.layout.syncOpenTabs(
      ids,
      twoViews: _isSplitSideBySide('Camera View', 'Stage'),
    );
  }

  void _openDynamicTab(Pane pane, {String? onPane}) {
    _dynamicPanes[pane.name] = pane;
    if (_layout.findDockingItem(pane.name) case final existing?) {
      if (onPane != null && onPane != pane.name) {
        final DropArea? target =
            _layout.findDockingTabsWithItem(onPane) ??
            _layout.findDockingItem(onPane);
        if (target != null && target != existing) {
          _layout.moveItem(
            draggedItem: existing,
            targetArea: target,
            dropIndex: target is DockingTabs ? target.childrenCount : 1,
          );
        }
      }
      _toFront(pane.name);
      _syncOpenTabs();
      return;
    }
    DropArea? stripAnchor() {
      for (final p in widget.panes) {
        if (p.at != pane.at || p.name == pane.name) continue;
        final DropArea? found =
            _layout.findDockingTabsWithItem(p.name) ??
            _layout.findDockingItem(p.name);
        if (found != null) return found;
      }
      return null;
    }

    final DropArea? anchor =
        (onPane != null
            ? (_layout.findDockingTabsWithItem(onPane) ??
                  _layout.findDockingItem(onPane))
            : null) ??
        stripAnchor();
    if (anchor == null && pane.at == PaneStrip.timeline) {
      final DropArea? stageTarget =
          _layout.findDockingTabsWithItem('Stage') ??
          _layout.findDockingItem('Stage');
      if (stageTarget != null) {
        _layout.addItemOn(
          newItem: _item(pane, closable: true),
          targetArea: stageTarget,
          dropPosition: DropPosition.bottom,
        );
        _toFront(pane.name);
        _syncOpenTabs();
        return;
      }
    }

    final DropArea? target =
        anchor ??
        _layout.findDockingTabsWithItem('Tool Panel') ??
        _layout.findDockingItem('Tool Panel') ??
        _layout.findDockingTabsWithItem('Inspector') ??
        _layout.findDockingItem('Stage');
    if (target == null) return;
    _layout.addItemOn(
      newItem: _item(pane, closable: true),
      targetArea: target,
      dropIndex: target is DockingTabs ? target.childrenCount : 1,
    );
    _toFront(pane.name);
    _syncOpenTabs();
  }

  bool _interceptClose(DockingItem item) {
    _overflowMenu.close();
    _dynamicPanes.remove(item.id);
    _layout.removeItem(item: item);
    return false;
  }

  void _toFront(String s) {
    final tabs = _layout.findDockingTabsWithItem(s);
    if (tabs == null) return;
    final i = [for (var k = 0; k < tabs.childrenCount; k++) tabs.childAt(k).id]
        .indexOf(s);
    if (i < 0 || tabs.selectedIndex == i) return;
    tabs.selectedIndex = i;
    _layout.rebuild();
  }

  /// The panes that start at [at], in list order: a single pane is returned as it is, several become a tab strip.
  DockingArea _strip(PaneStrip at, {double? size}) {
    final here = [
      for (final p in widget.panes)
        if (p.at == at) p,
    ];
    return here.length == 1
        ? _item(here.single, size: size)
        : DockingTabs([for (final p in here) _item(p)], size: size);
  }

  DockingItem _item(
    Pane p, {
    double? size,
    double? weight,
    bool closable = false,
  }) {
    final name = p.name;
    final canClose =
        closable ||
        (p.at != PaneStrip.shelves &&
            !p.iconOnly &&
            name != 'Stage' &&
            name != 'Tool Panel');
    // Build the pane's widget subtree once and isolate repaints so divider
    // drags and tab hover previews never rebuild or repaint heavy panel content.
    final paneBody = RepaintBoundary(
      child: Panel(child: p.build()).withPaneSummary(p.paneSummary),
    );
    late final DockingItem item;
    item = DockingItem(
      id: name,
      name: p.at == PaneStrip.shelves ? null : name,
      leading: (context, status) {
        final hasName = item.name != null && item.name!.isNotEmpty;
        final selected = status == TabStatus.selected;
        final ink = selected
            ? Grey.g95
            : (status == TabStatus.highlighted ? Grey.g91 : Grey.g56);
        final mark = Semantics(
          label: name,
          button: true,
          child: Padding(
            padding: EdgeInsets.only(right: hasName ? Shape.s(5) : Shape.s(0)),
            child: Forms.worn.paneMark(
              context,
              selected: selected,
              mark: p.glyph == null
                  ? Text(p.name.characters.first, style: TextStyles.micro(ink))
                  : Glyph(p.glyph!, size: Shape.z(12), color: ink),
            ),
          ),
        );
        final tabLead = hasName ? mark : Tip(name, child: mark);
        return tabLead.withPaneSummary(p.paneSummary).withHints(const [
          ActionHint.lmb('select'),
          ActionHint.drag('dock'),
        ]);
      },
      widget: _PaneSlot(
        name: name,
        onWidth: (w) => _recordWidth(name, w),
        onAccept: (incoming) => _ws?.openDockTab(incoming, onPane: name),
        child: paneBody,
      ),
      size: size,
      weight: weight,
      minimalSize: p.minSize,
      keepAlive: true,
      closable: canClose,
      maximizable: false,
    );
    return item;
  }

  void _ensureThemes() {
    final key = (Grey.light, Forms.worn.plainTabs, Shape.z(1.0));
    if (_themeKey == key &&
        _cachedTabsTheme != null &&
        _cachedSplitTheme != null) {
      return;
    }
    _themeKey = key;
    _cachedTabsTheme = paneTabsTheme();
    _cachedSplitTheme = MultiSplitViewThemeData(
      dividerThickness: WindowTokens.gutter * 2,
      dividerPainter: DividerPainters.background(
        color: WindowTokens.ground,
        highlightedColor: WindowTokens.accentInk,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    _ensureThemes();
    return TabbedViewTheme(
      data: _cachedTabsTheme!,
      child: MultiSplitViewTheme(
        data: _cachedSplitTheme!,
        child: Docking(
          layout: _layout,
          onItemSelection: (_) => _overflowMenu.close(),
          itemCloseInterceptor: _interceptClose,
          dockingButtonsBuilder: _tabStripButtons,
          maximizableItem: false,
          maximizableTab: false,
          maximizableTabsArea: false,
        ),
      ),
    );
  }
}

/// Hosts a cached pane body inside a zero-rebuild width observer + drop target.
class _PaneSlot extends StatelessWidget {
  const _PaneSlot({
    required this.name,
    required this.onWidth,
    required this.onAccept,
    required this.child,
  });

  final String name;
  final ValueChanged<double> onWidth;
  final ValueChanged<Pane> onAccept;
  final Widget child;

  @override
  Widget build(BuildContext context) => PaneWidthObserver(
    onWidth: onWidth,
    child: DragTarget<Pane>(
      onWillAcceptWithDetails: (d) =>
          d.data.name != name && name != 'Tool Panel',
      onAcceptWithDetails: (d) => onAccept(d.data),
      builder: (context, incoming, _) => Stack(
        fit: StackFit.expand,
        children: [
          child,
          if (incoming.isNotEmpty)
            IgnorePointer(
              child: Container(
                decoration: BoxDecoration(
                  color: WindowTokens.accent.withValues(alpha: 0.10),
                  border: Border.all(color: WindowTokens.accent, width: 2),
                ),
                alignment: Alignment.center,
                child: Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: Shape.s(10),
                    vertical: Shape.s(5),
                  ),
                  decoration: BoxDecoration(
                    color: WindowTokens.card,
                    borderRadius: Shape.round(6),
                    border: Border.all(color: WindowTokens.accent),
                  ),
                  child: Text(
                    'Drop to dock "${incoming.first!.name}" here',
                    style: TextStyles.name(Grey.g95),
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
  );
}

/// Empty path used to suppress tabbed_view's built-in text-only menu icon in favor of Motolii's
/// glyph-bearing [PaneOverflowMenuCard] triggered from `dockingButtonsBuilder`.
Path _emptyTabMenuIcon(Size _) => Path();

/// Three-dot overflow icon matching [AppGlyphs.more] for hidden-tabs triggers.
Path _overflowTabsIcon(Size s) {
  final r = s.width * .085;
  final p = Path();
  for (final x in const [.2, .5, .8]) {
    p.addOval(
      Rect.fromCircle(center: Offset(s.width * x, s.height * .5), radius: r),
    );
  }
  return p;
}

/// The tab strip theme: a quiet band on the gutter, with the selected tab in the panel's body color and an accent underline,
/// plus a matching Motolii overflow trigger and hidden-tabs menu aligned with [ContextMenuList].
/// A form with [Forms.plainTabs] drops the tab backgrounds, so its own glyph is the only sign of which pane is selected.
TabbedViewThemeData paneTabsTheme() {
  final t = Grey.light
      ? TabbedViewThemeData.minimalist()
      : TabbedViewThemeData.dark();
  final plain = Forms.worn.plainTabs;
  final btnRest = BoxDecoration(
    color: DarkGrey.transparent,
    borderRadius: Shape.round(WindowTokens.chipRadius),
  );
  final btnHover = BoxDecoration(
    color: WindowTokens.raised,
    borderRadius: Shape.round(WindowTokens.chipRadius),
  );
  t.tabsArea
    ..color = WindowTokens.ground
    ..border = null
    ..initialGap = 0
    ..middleGap = plain ? Shape.s(2) : WindowTokens.gutter
    ..gapBottomBorder = BorderSide.none
    ..dropColor = WindowTokens.accent.withValues(alpha: .35)
    ..buttonsAreaDecoration = null
    ..buttonsAreaPadding = EdgeInsets.only(right: Shape.s(2))
    ..buttonsGap = 0
    ..buttonPadding = EdgeInsets.zero
    ..buttonIconSize = 6
    ..menuIcon = IconProvider.path(_emptyTabMenuIcon)
    ..normalButtonColor = DarkGrey.transparent
    ..hoverButtonColor = DarkGrey.transparent
    ..disabledButtonColor = DarkGrey.transparent
    ..normalButtonBackground = null
    ..hoverButtonBackground = null
    ..disabledButtonBackground = null;
  t.tab
    // The padding is small enough for seven shelf tabs to fit a dock squeezed to 229 px by a 1280 px window.
    ..padding = EdgeInsets.fromLTRB(
      Shape.s(plain ? 4 : 8),
      Shape.s(5),
      Shape.s(plain ? 4 : 8),
      Shape.s(5),
    )
    ..margin = EdgeInsets.zero
    ..innerBottomBorder = null
    ..innerTopBorder = null
    ..textStyle = TextStyles.micro(Grey.g63)
        .copyWith(fontWeight: FontWeight.w600, letterSpacing: .6)
    ..decoration = plain
        ? const BoxDecoration()
        : BoxDecoration(color: WindowTokens.card)
    ..draggingDecoration = BoxDecoration(
      color: plain ? WindowTokens.body : WindowTokens.raised,
    )
    ..normalButtonColor = Grey.g56
    ..hoverButtonColor = Grey.g95
    ..disabledButtonColor = Grey.g26
    ..normalButtonBackground = btnRest
    ..hoverButtonBackground = btnHover
    ..disabledButtonBackground = null
    ..buttonIconSize = Shape.z(11)
    ..buttonsOffset = Shape.s(4)
    ..selectedStatus = (TabStatusThemeData()
      ..decoration = plain
          ? const BoxDecoration()
          : BoxDecoration(
              color: WindowTokens.body,
              border: Border(
                bottom: BorderSide(color: WindowTokens.accentInk, width: 2),
              ),
            )
      ..fontColor = Grey.g95
      ..normalButtonColor = Grey.g56
      ..hoverButtonColor = Grey.g95
      ..disabledButtonColor = Grey.g26
      ..normalButtonBackground = btnRest
      ..hoverButtonBackground = btnHover)
    ..highlightedStatus = (TabStatusThemeData()
      ..decoration = plain
          ? const BoxDecoration()
          : BoxDecoration(color: WindowTokens.raised)
      ..fontColor = Grey.g91);
  t.contentArea
    ..decoration = BoxDecoration(color: WindowTokens.body)
    ..padding = EdgeInsets.zero;
  t.menu
    ..color = WindowTokens.card
    ..hoverColor = WindowTokens.raised
    ..border = Border(left: BorderSide(color: Grey.g26))
    ..dividerThickness = 0
    ..dividerColor = null
    ..textStyle = TextStyles.name(Grey.g91)
    ..margin = EdgeInsets.zero
    ..padding = EdgeInsets.symmetric(vertical: Shape.s(4))
    ..menuItemPadding = EdgeInsets.symmetric(
      horizontal: Shape.s(12),
      vertical: Shape.s(6),
    )
    ..maxWidth = Shape.z(140)
    ..ellipsisOverflowText = true
    ..blur = false;
  return t;
}

/// A pane's name is its id in a written layout.
class _Ids with LayoutParserMixin {
  const _Ids();
}

/// Builds a written layout's panes back from their names.
class _Areas with AreaBuilderMixin {
  _Areas(this._panes);
  final _PanesState _panes;
  @override
  DockingItem buildDockingItem({
    required dynamic id,
    required double? weight,
    required bool maximized,
  }) {
    final dynamic = _panes._dynamicPanes[id];
    if (dynamic != null) {
      return _panes._item(dynamic, weight: weight, closable: true);
    }
    final matched = _panes.widget.panes.where((p) => p.name == id).firstOrNull;
    if (matched == null) {
      return DockingItem(
        id: id,
        name: id,
        weight: weight,
        closable: true,
        widget: const SizedBox.shrink(),
      );
    }
    return _panes._item(matched, weight: weight);
  }
}
