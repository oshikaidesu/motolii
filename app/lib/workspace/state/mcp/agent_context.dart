// What an agent is told of the scene and selected layer's values, read from the engine now.
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/bridge/motolii_moment.dart';
import 'package:motolii/bridge/motolii_shelves.dart';
import 'package:motolii/workspace/state/custom_panel/custom_panel_service.dart'
    show layerBoundsOf;
import 'package:motolii/workspace/state/layer.dart' show LayerKind;
import 'package:motolii/workspace/state/mcp/motolii_ops_schema.dart'
    show motoliiPropSpecs;
import 'package:motolii/workspace/state/workspace_controller.dart';

/// Every card of the Inspector on layer [t] as a line: its title, then each value as `Label (name)=value`, now.
List<String> cardValueLines(WorkspaceController ws, int t) {
  final m = ws.inside;
  if (m == null) return const [];
  String value(String n) {
    if ((motoliiPropSpecs[n]?.isWord ?? false) || m.words(t, n).isNotEmpty) {
      return m.word(t, n);
    }
    final numVal = m.valueOrShown(t, n, m.now);
    return numVal == null ? m.word(t, n) : _number(numVal);
  }

  return [
    for (final (title, names) in m.cards(t))
      '$title: ${[for (final n in names) '${m.shown(n)?.label ?? n} ($n)=${value(n)}'].join(', ')}',
  ];
}

/// True when the open composition has any audio or sound-carrying video layer.
bool sceneHasAudio(WorkspaceController ws) {
  final m = ws.inside;
  if (m == null) return false;
  return ws.layers.any(
    (l) => l.kind == LayerKind.audio || isSoundLayer(m, l.id),
  );
}

/// Current stage background color word (e.g. `ffffff` or `0f172a`), or empty.
String stageBackground(WorkspaceController ws) =>
    ws.inside?.word(0, 'background').trim() ?? '';

/// Compact inline scene outline so agents understand the layer tree immediately
/// without shelling out to python/jq on scene.json.
/// Prioritizes selected layer(s), their ancestors, and ALL of their descendants
/// so even inside 100+ layer scenes the active target's full subtree is visible
/// on Turn 0 with fill/stroke/dash/trim/loop/keyframe metadata.
List<String> sceneOutlineLines(WorkspaceController ws, {int maxLayers = 40}) {
  final m = ws.inside;
  if (m == null || ws.layers.isEmpty) return const [];
  final fps = WorkspaceController.fps > 0 ? WorkspaceController.fps : 60;
  final at = ws.frame / fps;
  final sel = ws.many.isNotEmpty ? ws.many : {?ws.selected};
  final pt = m.point;
  final comp = WorkspaceController.comp;

  // Build parent lookup and prioritize selected subtrees + ancestors first.
  final parentOf = <int, int>{
    for (final l in ws.layers) l.id: m.parentOf(l.id),
  };
  final priorityIds = <int>{};
  if (sel.isNotEmpty) {
    // Include selected layers and all their ancestors.
    for (final id in sel) {
      var cur = id;
      var guard = 0;
      while (cur > 0 && guard++ < 16) {
        priorityIds.add(cur);
        cur = parentOf[cur] ?? 0;
      }
    }
    // Include every descendant of any selected layer/group.
    var added = true;
    while (added) {
      added = false;
      for (final l in ws.layers) {
        final p = parentOf[l.id] ?? 0;
        if (p > 0 && priorityIds.contains(p) && priorityIds.add(l.id)) {
          added = true;
        }
      }
    }
  }

  final indexed = [
    for (var i = 0; i < ws.layers.length; i++) (i, ws.layers[i]),
  ];
  final selectedSlice = [
    for (final item in indexed)
      if (priorityIds.contains(item.$2.id)) item,
  ];
  final restBudget = (maxLayers - selectedSlice.length).clamp(0, maxLayers);
  final restSlice = [
    for (final item in indexed)
      if (!priorityIds.contains(item.$2.id)) item,
  ].take(restBudget).toList();
  final shown = [...selectedSlice, ...restSlice]
    ..sort((a, b) => a.$1.compareTo(b.$1));

  const loopTracked = [
    'x',
    'y',
    'rotate',
    'scale_x',
    'scale_y',
    'opacity',
    'trim',
    'trim_begin',
    'trim_offset',
  ];

  final lines = <String>[];
  for (final (idx, l) in shown) {
    final parent = parentOf[l.id] ?? 0;
    final rawKind = m.word(l.id, 'kind');
    final kind = rawKind.isNotEmpty ? rawKind : l.kind.name;
    final shape = (kind == 'shape' || kind == 'solid')
        ? m.word(l.id, 'shape')
        : '';
    final space = m.word(l.id, 'space');
    final kindTag = shape.isNotEmpty ? '$kind:$shape' : kind;
    final stackTag = idx == 0
        ? '#1 front'
        : (idx == ws.layers.length - 1 ? '#${idx + 1} back' : '#${idx + 1}');
    final x = _shortNum(m.value(l.id, 'x', at) ?? 0);
    final y = _shortNum(m.value(l.id, 'y', at) ?? 0);
    final z = m.value(l.id, 'z', at) ?? 0;
    final box = layerBoundsOf(
      m,
      l.id,
      pt: pt,
      compW: comp.width,
      compH: comp.height,
      shapeWord: shape,
    );
    String boxInfo = '';
    if (box != null) {
      final sr = box.stageRect;
      final pr = box.pxRect;
      boxInfo =
          'px=[${pr['x']},${pr['y']} ${pr['w']}x${pr['h']}] box=[${_shortNum(sr['left']!)}..${_shortNum(sr['right']!)}, ${_shortNum(sr['bottom']!)}..${_shortNum(sr['top']!)}]';
    }
    final fx = m.word(l.id, 'fx').trim();
    final script = m.word(l.id, 'script').trim();
    final txt = kind == 'text'
        ? m.word(l.id, 'text').replaceAll('\n', ' ').trim()
        : '';

    // Compact visual/geometry summary for shapes so agents don't dig in scene.json.
    String styleInfo = '';
    if (kind == 'shape' && shape != 'null') {
      final fill = m.word(l.id, 'fill').trim();
      final stroke = m.word(l.id, 'stroke').trim();
      final sw = m.value(l.id, 'stroke_width', at) ?? 0;
      final dash = m.value(l.id, 'dash', at) ?? 0;
      final pathStr = shape == 'path' ? m.word(l.id, 'path').trim() : '';
      final closedTag = pathStr.isNotEmpty
          ? (pathStr.toUpperCase().contains('Z') ? 'closed' : 'open')
          : '';
      final sParts = <String>[
        if (fill.isNotEmpty && fill != 'none')
          'fill=${fill.length > 14 ? '${fill.substring(0, 14)}…' : fill}',
        if (stroke.isNotEmpty && stroke != 'none')
          'stroke=${stroke.length > 10 ? '${stroke.substring(0, 10)}…' : stroke}${sw > 0 ? '@${_shortNum(sw)}' : ''}',
        if (dash > 0) 'dash=${_shortNum(dash)}',
        if (closedTag.isNotEmpty) closedTag,
      ];
      if (sParts.isNotEmpty) styleInfo = sParts.join(' ');
    }

    String keyInfo = '';
    if (l.keys.isNotEmpty) {
      final lo = l.keys.reduce((a, b) => a < b ? a : b) / fps;
      final hi = l.keys.reduce((a, b) => a > b ? a : b) / fps;
      final props = [for (final lane in l.lanes) lane.name].take(5).join(',');
      final span = lo == hi
          ? '${lo.toStringAsFixed(2)}s'
          : '${lo.toStringAsFixed(2)}–${hi.toStringAsFixed(2)}s';
      keyInfo = props.isNotEmpty
          ? 'keys=${l.keys.length}@$span($props)'
          : 'keys=${l.keys.length}@$span';
    }
    final activeLoops = <String>[
      for (final p in loopTracked)
        if (m.word(l.id, '${p}_loop').trim() case final lp
            when lp.isNotEmpty && lp != 'none')
          '$p:$lp',
    ];
    final bits = <String>[
      if (sel.contains(l.id)) '*',
      stackTag,
      '[${l.id}]',
      '"${l.name}"',
      space.isNotEmpty ? '($kindTag, $space)' : '($kindTag)',
      if (parent > 0) 'parent=$parent',
      z == 0 ? 'pos=($x,$y)' : 'pos=($x,$y,${_shortNum(z)})',
      if (boxInfo.isNotEmpty) boxInfo,
      if (styleInfo.isNotEmpty) styleInfo,
      if (txt.isNotEmpty)
        'text="${txt.length > 24 ? '${txt.substring(0, 24)}…' : txt}"',
      if (keyInfo.isNotEmpty) keyInfo,
      if (activeLoops.isNotEmpty) 'loop=${activeLoops.join(',')}',
      if (script.isNotEmpty) 'script=${script.split('/').last}',
      if (fx.isNotEmpty)
        'fx=${fx.split(' ').map((p) => p.split('/').last).join(',')}',
    ];
    lines.add('- ${bits.join(' ')}');
  }
  final hidden = ws.layers.length - shown.length;
  if (hidden > 0) {
    lines.add('- …and $hidden more layers in scene.json');
  }
  return lines;
}

/// Deterministic 24x10 spatial layout grid for LLMs (~180 tokens, 0.1ms, no
/// base64 image overhead). Renders back-to-front so front layers overwrite
/// occluded cells, showing exact placement, overlap, and empty negative space.
String sceneSpatialGrid(
  WorkspaceController ws, {
  int cols = 24,
  int rows = 10,
}) {
  final m = ws.inside;
  if (m == null || ws.layers.isEmpty) return '';
  final comp = WorkspaceController.comp;
  if (comp.width <= 0 || comp.height <= 0) return '';
  final fps = WorkspaceController.fps > 0 ? WorkspaceController.fps : 60;
  final at = ws.frame / fps;
  const symbols = '123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ';
  final grid = List.generate(rows, (_) => List.filled(cols, '.'));
  final legend = <String>[];
  var symIdx = 0;

  // Assign symbols front-to-back (#1 = '1'), then paint back-to-front so front wins.
  final visible =
      <({String sym, int id, String name, String fill, List<double> b})>[];
  for (final l in ws.layers) {
    if (symIdx >= symbols.length) break;
    if ((m.valueOrShown(l.id, 'visible', at) ?? 1.0) <= 0.5) continue;
    if (m.word(l.id, 'shape') == 'null') continue;
    final b = m.bounds(l.id);
    if (b == null ||
        b.length < 4 ||
        !b[0].isFinite ||
        !b[1].isFinite ||
        !b[2].isFinite ||
        !b[3].isFinite ||
        b[2] < 2 ||
        b[3] < 2) {
      continue;
    }
    final sym = symbols[symIdx++];
    visible.add((
      sym: sym,
      id: l.id,
      name: l.name,
      fill: m.word(l.id, 'fill').trim(),
      b: b,
    ));
  }
  if (visible.isEmpty) return '';

  for (final item in visible.reversed) {
    final b = item.b;
    final x0 = ((b[0] - b[2] * 0.5) / comp.width * cols).floor().clamp(
      0,
      cols - 1,
    );
    final x1 = ((b[0] + b[2] * 0.5) / comp.width * cols).ceil().clamp(1, cols);
    final y0 = ((b[1] - b[3] * 0.5) / comp.height * rows).floor().clamp(
      0,
      rows - 1,
    );
    final y1 = ((b[1] + b[3] * 0.5) / comp.height * rows).ceil().clamp(1, rows);
    for (var r = y0; r < y1; r++) {
      for (var c = x0; c < x1; c++) {
        grid[r][c] = item.sym;
      }
    }
  }
  for (final item in visible) {
    final f = item.fill.isNotEmpty && item.fill != 'none'
        ? ' #${item.fill.length > 10 ? item.fill.substring(0, 10) : item.fill}'
        : '';
    legend.add('${item.sym}=#${item.id} "${item.name}"$f');
  }
  final buf = StringBuffer()
    ..writeln('Spatial map (${cols}x$rows, . = empty, front overwrites back):');
  for (final row in grid) {
    buf.writeln('  |${row.join()}|');
  }
  buf.write('  Legend: ${legend.join(', ')}');
  return buf.toString();
}

String _number(double v) => !v.isFinite
    ? '0'
    : (v == v.roundToDouble()
          ? '${v.toInt()}'
          : '${double.parse(v.toStringAsFixed(4))}');

String _shortNum(double v) => !v.isFinite
    ? '0'
    : (v == v.roundToDouble() ? '${v.toInt()}' : v.toStringAsFixed(2));
