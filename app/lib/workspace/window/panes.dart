// The window's panes: panels laid out by the `docking` package.
// A tab can be dragged onto another strip or split off to a side, and every divider can be resized.
// A tab cannot be detached into its own window, because that needs the native shell.
// Colors come from WindowTokens, so both the light and dark shades apply.
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'package:docking/docking.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/glyphs.dart' show Glyph;
import 'package:motolii/widgets/forms/forms.dart';
import 'package:motolii/widgets/panel_header.dart';
import 'package:motolii/workspace/state/pane.dart';
import 'package:motolii/workspace/state/shipped_layout.dart';
import 'package:motolii/workspace/state/workspace_aspect.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';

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
    final ws = WorkspaceScope.read(context);
    if (ws == _ws) return;
    _ws?.on[WorkspaceAspect.fronted]!.removeListener(_follow);
    _ws?.on[WorkspaceAspect.view]!.removeListener(_switch);
    _ws = ws
      ..on[WorkspaceAspect.fronted]!.addListener(_follow)
      ..on[WorkspaceAspect.view]!.addListener(_switch);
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
    _layout.removeListener(_onLayoutChanged);
    _ws?.on[WorkspaceAspect.fronted]!.removeListener(_follow);
    _ws?.on[WorkspaceAspect.view]!.removeListener(_switch);
    super.dispose();
  }

  (String, int)? _fronted;
  (Pane, String?, int)? _dockOpened;
  int _layoutResetCount = 0;
  final _dynamicPanes = <String, Pane>{};
  // Measured width of each pane's enclosing strip so tab labels adapt dynamically
  // without hardcoded icon-only vs named disparities.
  final _stripWidths = <String, double>{};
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

  /// Dynamically assigns each [DockingItem.name] from its enclosing strip width:
  /// - Room for every tab's label -> all tabs show icon + name.
  /// - Tighter strip -> selected tab keeps its name, inactive tabs compact to icon-only.
  /// - Very narrow -> all tabs compact to icon-only.
  void _syncTabLabels() {
    var changed = false;
    double fullWidth(String label, bool closable) =>
        Shape.z(closable ? 48 : 34) + label.length * Shape.z(6.4);
    final iconWidth = Shape.z(28);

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
        double? width;
        for (var i = 0; i < count; i++) {
          if (_stripWidths['${area.childAt(i).id}'] case final w?) {
            width = w;
            break;
          }
        }
        final selIdx = area.selectedIndex.clamp(0, count - 1);
        final totalFull = [
          for (var i = 0; i < count; i++)
            fullWidth('${area.childAt(i).id}', area.childAt(i).closable),
        ].fold<double>(0, (a, b) => a + b);
        final showAll = count <= 1 || (width != null && width >= totalFull + 8);
        final selItem = area.childAt(selIdx);
        final showSelected =
            !showAll &&
            width != null &&
            width >=
                fullWidth('${selItem.id}', selItem.closable) +
                    (count - 1) * iconWidth +
                    8;
        for (var i = 0; i < count; i++) {
          final item = area.childAt(i);
          final want = (showAll || (showSelected && i == selIdx))
              ? '${item.id}'
              : null;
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
    if (changed) _layout.rebuild();
  }

  void _resetCurrentLayout() {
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
          return;
        }
      }
      _toFront(f.$1);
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
          });
        }
      }
      _toFront(pane.name);
      _syncOpenTabs();
      return;
    }
    final DropArea? target =
        (onPane != null
            ? (_layout.findDockingTabsWithItem(onPane) ??
                  _layout.findDockingItem(onPane))
            : null) ??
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
    });
    _toFront(pane.name);
    _syncOpenTabs();
  }

  // docking 1.16.2's AddItem/RemoveItem drops weight on every rebuilt
  // DockingRow/DockingColumn/DockingTabs, collapsing split ratios when adding
  // or closing a dynamic tab. Snapshot weights by tree path and restore them.
  bool _interceptClose(DockingItem item) {
    _dynamicPanes.remove(item.id);
    _preservingWeights(() => _layout.removeItem(item: item));
    _syncOpenTabs();
    return false;
  }

  void _preservingWeights(void Function() mutate) {
    final before = _layout.root;
    final weights = <String, double>{};
    if (before != null) _recordWeights(before, '', weights);
    mutate();
    final after = _layout.root;
    if (after != null && weights.isNotEmpty) {
      _restoreWeights(after, '', weights);
      _layout.rebuild();
    }
  }

  static void _recordWeights(
    DockingArea area,
    String path,
    Map<String, double> out,
  ) {
    if (area.weight case final w?) out[path] = w;
    if (area is DockingRow || area is DockingColumn) {
      final parent = area as DockingParentArea;
      for (var i = 0; i < parent.childrenCount; i++) {
        _recordWeights(parent.childAt(i), '$path/$i', out);
      }
    }
  }

  static void _restoreWeights(
    DockingArea area,
    String path,
    Map<String, double> weights,
  ) {
    if (weights[path] case final w?) {
      // ignore: invalid_use_of_internal_member
      area.updateWeight(w);
    }
    if (area is DockingRow || area is DockingColumn) {
      final parent = area as DockingParentArea;
      for (var i = 0; i < parent.childrenCount; i++) {
        _restoreWeights(parent.childAt(i), '$path/$i', weights);
      }
    }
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
        return Semantics(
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
                Panel(child: p.build()),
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
    data: _tabs(),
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
        maximizableItem: false,
        maximizableTab: false,
        maximizableTabsArea: false,
      ),
    ),
  );
}

/// The tab strip theme: a quiet band on the gutter, with the selected tab in the panel's body color and an accent underline.
/// A form with [Forms.plainTabs] drops the tab backgrounds, so its own glyph is the only sign of which pane is selected.
TabbedViewThemeData _tabs() {
  final t = Grey.light
      ? TabbedViewThemeData.minimalist()
      : TabbedViewThemeData.dark();
  final plain = Forms.worn.plainTabs;
  t.tabsArea
    ..color = WindowTokens.ground
    ..border = null
    ..initialGap = 0
    ..middleGap = plain ? Shape.s(2) : WindowTokens.gutter
    ..gapBottomBorder = BorderSide.none
    ..dropColor = WindowTokens.accent.withValues(alpha: .35)
    ..normalButtonColor = Grey.g56
    ..hoverButtonColor = Grey.g91;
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
    ..hoverButtonColor = Grey.g91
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
      ..fontColor = Grey.g95)
    ..highlightedStatus = (TabStatusThemeData()
      ..decoration = plain
          ? const BoxDecoration()
          : BoxDecoration(color: WindowTokens.raised)
      ..fontColor = Grey.g91);
  t.contentArea
    ..decoration = BoxDecoration(color: WindowTokens.body)
    ..padding = EdgeInsets.zero;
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
