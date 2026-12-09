// A tool's sticker and the lookup of a tool by name.
import 'package:motolii/skin/window_tokens.dart';
import 'package:flutter/widgets.dart';

import 'package:motolii/widgets/painting/app_glyphs.dart';
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/workspace/state/extensions/custom_panel/custom_panel_service.dart'
    show customPanelBodyBuilder, customPanelPane;
import 'package:motolii/workspace/state/window/pane.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/tool_panel/js_panel_tool.dart';
import 'package:motolii/widgets/custom_ui/panel_node.dart';

/// All tools in the Tool Panel catalog: built-in tools followed by `.js` Vism custom panels.
List<Pane> allPanelTools(WorkspaceController ws) {
  customPanelBodyBuilder ??= JsPanelTool.new;
  return [
    ...ws.tools,
    for (final d in discoverJsPanels(ws)) customPanelPane(d),
  ];
}

/// Every panel in the workspace on equal footing: Vism custom panels, built-in catalog tools,
/// and all default dockable panels (except `Tool Panel` itself).
List<Pane> allDockablePanels(WorkspaceController ws) {
  final custom = allPanelTools(ws);
  final seen = {for (final p in custom) p.name, 'Tool Panel'};
  return [
    ...custom,
    for (final p in ws.panes)
      if (!seen.contains(p.name)) p,
  ];
}

/// The tool or panel named [name], or null if there is none.
Pane? panelTool(WorkspaceController ws, String name) =>
    allDockablePanels(ws).where((t) => t.name == name).firstOrNull;

/// The JS custom panel descriptor for [name], or null if [name] is a built-in tool.
PanelDescriptor? jsPanelDescriptor(WorkspaceController ws, String name) =>
    discoverJsPanels(ws).where((d) => d.name == name).firstOrNull;

/// A tool's sticker: a flat tile in its colour with the glyph knocked out in dark ink.
class ToolSticker extends StatelessWidget {
  const ToolSticker(this.name, {super.key, this.size = 16});
  final String name;
  final double size;
  @override
  Widget build(BuildContext context) {
    final tool = panelTool(WorkspaceScope.read(context), name);
    final tone = name == 'Tools' ? Grey.g76 : tool?.tone ?? Grey.g63;
    final g = name == 'Tools' ? AppGlyphs.tools : tool?.glyph;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: tone,
        borderRadius: BorderRadius.circular(size * .3),
      ),
      child: g == null
          // A tool the user made shows its first letter.
          ? Center(
              child: Text(
                name.characters.first,
                style: TextStyles.micro(WindowTokens.onAccent),
              ),
            )
          : Glyph(g, size: size, color: WindowTokens.onAccent),
    );
  }
}
