// The window's panes: panels laid out by the `docking` package.
// A tab can be dragged onto another strip or split off to a side, and every divider can be resized.
// A tab cannot be detached into its own window, because that needs the native shell.
// Colors come from WindowTokens, so both the light and dark shades apply.
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'package:docking/docking.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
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
import 'package:motolii/workspace/window/pane_overflow_menu.dart';

class Panes extends StatefulWidget {
  const Panes({super.key, required this.panes, required this.workspaces});
  final List<Pane> panes;

  /// The arrangements the window switches between by name (the view state `workspace`), the first one at the start,
  /// each with the panes it brings to the front. An arrangement is written in code, or (null) it is the file
  /// `shelves/workspaces/NAME.layout` (NAME in lower case), a layout as docking writes it: the same text as one kept below.
  final Map<String, (Arrangement?, List<String>)> workspaces;
  @override
  State<Panes> createState() => _PanesState();
}

class _PanesState extends State<Panes> {
  late String _shown = widget.workspaces.keys.first;
  late final _layout = DockingLayout(
    root: widget.workspaces[_shown]!.$1!(_strip),
  );
  WorkspaceController? _ws;

  // What the user made of each workspace left, as docking writes a layout: going back finds it as it was left, as
  // After Effects keeps the changes made to a workspace.
  final _kept = <String, String>{};
  static const _ids = _Ids();

  /// The layout a workspace ships as, if it ships as a file.
  String? _shipped(String name) => shippedLayoutOf(name);

  void _switch() {
    final name = _ws!.viewOf('workspace', widget.workspaces.keys.first);
    final to = widget.workspaces[name];
    if (name == _shown || to == null) return;
    _overflowMenu.close();
    final kept = _kept[name],
        text = kept ?? (to.$1 == null ? _shipped(name) : null);
    if (text == null && to.$1 == null) return; // a file that is not there
    _kept[_shown] = _layout.stringify(parser: _ids);
    _shown = name;
    if (text != null) {
      _layout.load(layout: text, parser: _ids, builder: _Areas(this));
    } else {
      _layout.root = to.$1!(_strip);
    }
    // Only a workspace's first opening brings its panes to the front (a written layout does not say which tab is in
    // front); after that it is as it was left.
    if (kept == null) to.$2.forEach(_toFront);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Subscribe to `view` so WorkspaceScope swaps always trigger didChangeDependencies.
    final ws = WorkspaceScope.of(context, const {WorkspaceAspect.view});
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
      _layoutResetCount = ws.layoutResetCount;
      final hadDynamic = _dynamicPanes.isNotEmpty;
      _dynamicPanes.clear();
      _kept.clear();
      final prevShown = _shown;
      _switch();
      if (hadDynamic && _shown == prevShown) {
        _resetCurrentLayout();
      }
    } else {
      _layoutResetCount = ws.layoutResetCount;
      _switch();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncOpenTabs();
    });
  }

  @override
  void initState() {
    super.initState();
    _layout.addListener(_onLayoutChanged);
  }

  @override
  void dispose() {
    _overflowMenu.close();
    _layout.removeListener(_onLayoutChanged);
    _layout.dispose();
    _ws?.on[WorkspaceAspect.fronted]!.removeListener(_follow);
    _ws?.on[WorkspaceAspect.view]!.removeListener(_switch);
    super.dispose();
  }

  (String, int)? _fronted;
  (Pane, String?, int)? _dockOpened;
  int _layoutResetCount = 0;
  final _dynamicPanes = <String, Pane>{};
  final _overflowMenu = PaneOverflowMenuController();
  // Measured width of each pane's enclosing strip so tab labels adapt dynamically
  // without hardcoded icon-only vs named disparities.
  final _stripWidths = <String, double>{};
  final _overflowingStrips = <Object>{};
  bool _syncScheduled = false;

  void _onLayoutChanged() => _scheduleLabelSync();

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

  double? _stripWidthOf(DockingTabs area) {
    for (var i = 0; i < area.childrenCount; i++) {
      if (_stripWidths['${area.childAt(i).id}'] case final w?) return w;
    }
    return null;
  }

  static double _fullTabWidth(String label, bool closable) =>
      Shape.z(closable ? 48 : 34) + label.length * Shape.z(6.4);

  static double _iconTabWidth(bool closable) => Shape.z(closable ? 42 : 28);

  bool _isStripOverflowing(DockingTabs area) {
    final count = area.childrenCount;
    if (count <= 1) return false;
    final width = _stripWidthOf(area);
    if (width == null) return false;
    final totalIcons = [
      for (var i = 0; i < count; i++) _iconTabWidth(area.childAt(i).closable),
    ].fold<double>(0, (a, b) => a + b);
    return width < totalIcons + Shape.z(16);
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
    if (tabs == null || !_isStripOverflowing(tabs)) return const [];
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
        final totalFull = [
          for (var i = 0; i < count; i++)
            _fullTabWidth('${area.childAt(i).id}', area.childAt(i).closable),
        ].fold<double>(0, (a, b) => a + b);
        if (_isStripOverflowing(area)) nextOverflowing.add(area);
        final showAll = count <= 1 || (width != null && width >= totalFull + 8);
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
    _overflowMenu.close();
    final to = widget.workspaces[_shown];
    if (to == null) return;
    _kept.remove(_shown);
    final text = to.$1 == null ? _shipped(_shown) : null;
    if (text != null) {
      _layout.load(layout: text, parser: _ids, builder: _Areas(this));
    } else if (to.$1 != null) {
      _layout.root = to.$1!(_strip);
    }
    to.$2.forEach(_toFront);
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
    _ws?.syncOpenTabs(ids);
  }

  void _openDynamicTab(Pane pane, {String? onPane}) {
    _dynamicPanes[pane.name] = pane;
    if (_layout.findDockingItem(pane.name) case final existing?) {
      if (onPane != null && onPane != pane.name) {
        final DropArea? target =
            _layout.findDockingTabsWithItem(onPane) ??
            _layout.findDockingItem(onPane);
        if (target != null && target != existing) {
          _preservingWeights(() {
            _layout.moveItem(
              draggedItem: existing,
              targetArea: target,
              dropIndex: target is DockingTabs ? target.childrenCount : 1,
            );
          }, ignoreId: pane.name);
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
        _preservingWeights(() {
          _layout.addItemOn(
            newItem: _item(pane, closable: true),
            targetArea: stageTarget,
            dropPosition: DropPosition.bottom,
          );
        }, ignoreId: pane.name);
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
    _preservingWeights(() {
      _layout.addItemOn(
        newItem: _item(pane, closable: true),
        targetArea: target,
        dropIndex: target is DockingTabs ? target.childrenCount : 1,
      );
    }, ignoreId: pane.name);
    _toFront(pane.name);
    _syncOpenTabs();
  }

  // docking 1.16.2's AddItem/RemoveItem drops weight on rebuilt splits; snapshot
  // weights by canonical descendant-pane signatures and restore only matching splits.
  bool _interceptClose(DockingItem item) {
    _dynamicPanes.remove(item.id);
    _preservingWeights(
      () => _layout.removeItem(item: item),
      ignoreId: item.id?.toString(),
    );
    _syncOpenTabs();
    return false;
  }

  void _preservingWeights(void Function() mutate, {String? ignoreId}) {
    final before = _layout.root;
    final weights = <(bool, String), List<(String, double?)>>{};
    if (before != null) {
      _recordWeights(before, weights, ignoreId: ignoreId);
    }
    mutate();
    final after = _layout.root;
    if (after != null && weights.isNotEmpty) {
      if (_restoreWeights(after, weights, ignoreId: ignoreId)) {
        _layout.rebuild();
      }
    }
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
    Map<(bool, String), List<(String, double?)>> out, {
    String? ignoreId,
  }) {
    if (area is DockingRow || area is DockingColumn) {
      final parent = area as DockingParentArea;
      final parentSig = _signature(area, ignoreId: ignoreId);
      if (parentSig.isNotEmpty) {
        out[(area is DockingRow, parentSig)] = [
          for (var i = 0; i < parent.childrenCount; i++)
            (
              _signature(parent.childAt(i), ignoreId: ignoreId),
              parent.childAt(i).weight,
            ),
        ];
      }
      for (var i = 0; i < parent.childrenCount; i++) {
        _recordWeights(parent.childAt(i), out, ignoreId: ignoreId);
      }
    }
  }

  static bool _restoreWeights(
    DockingArea area,
    Map<(bool, String), List<(String, double?)>> weights, {
    String? ignoreId,
  }) {
    var restored = false;
    if (area is DockingRow || area is DockingColumn) {
      final parent = area as DockingParentArea;
      final parentSig = _signature(area, ignoreId: ignoreId);
      final saved = weights[(area is DockingRow, parentSig)];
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
        }
      }
      for (var i = 0; i < parent.childrenCount; i++) {
        if (_restoreWeights(parent.childAt(i), weights, ignoreId: ignoreId)) {
          restored = true;
        }
      }
    }
    return restored;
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
      widget: LayoutBuilder(
        builder: (context, box) {
          _recordWidth(name, box.maxWidth);
          return DragTarget<Pane>(
            onWillAcceptWithDetails: (d) =>
                d.data.name != name && name != 'Tool Panel',
            onAcceptWithDetails: (d) => _ws?.openDockTab(d.data, onPane: name),
            builder: (context, incoming, _) => Stack(
              fit: StackFit.expand,
              children: [
                Panel(child: p.build()).withPaneSummary(p.paneSummary),
                if (incoming.isNotEmpty)
                  IgnorePointer(
                    child: Container(
                      decoration: BoxDecoration(
                        color: WindowTokens.accent.withValues(alpha: 0.10),
                        border: Border.all(
                          color: WindowTokens.accent,
                          width: 2,
                        ),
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
          );
        },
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

  @override
  Widget build(BuildContext context) => TabbedViewTheme(
    data: paneTabsTheme(),
    child: MultiSplitViewTheme(
      data: MultiSplitViewThemeData(
        dividerThickness: WindowTokens.gutter * 2,
        dividerPainter: DividerPainters.background(
          color: WindowTokens.ground,
          highlightedColor: WindowTokens.accentInk,
        ),
      ),
      child: Docking(
        layout: _layout,
        itemCloseInterceptor: _interceptClose,
        dockingButtonsBuilder: _tabStripButtons,
        maximizableItem: false,
        maximizableTab: false,
        maximizableTabsArea: false,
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

// multi_split_view 2.4 / docking 1.16 expose no public in-place weight setter without rebuilding and discarding keepAlive panes.
void _setAreaWeight(DockingArea area, double weight) {
  // ignore: invalid_use_of_internal_member
  area.updateWeight(weight);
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
