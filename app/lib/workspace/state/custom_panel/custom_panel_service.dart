// Engine bridge for JS custom panels: lists panels, evaluates QuickJS render/action,
// and applies returned document ops in one undo step.
// 詳細: docs/design/custom_panels.md
import 'dart:convert';

import 'package:motolii/bridge/motolii.dart' show Motolii;
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/bridge/motolii_moment.dart';
import 'package:motolii/bridge/motolii_shelves.dart';
import 'package:motolii/bridge/motolii_questions.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/inspector/card_actions.dart' show CardCustomUi;
import 'package:motolii/storage/agent/agent_files.dart'
    show fileExistsOnDisk, resolveAgentFontFile, resolveAgentWorkspacePath;
import 'package:motolii/storage/host_platform.dart'
    show homeFolder, tempFolder, windowsFontFolders;
import 'package:motolii/storage/panel_presets_file.dart';
import 'package:motolii/storage/shelf/shelf_disk.dart'
    show makeFolder, readBytesAt, readTextIfThere, writeText;
import 'package:motolii/storage/shelf/shelf_meta.dart' show clearShelfMetaCache;
import 'package:motolii/widgets/custom_ui/panel_node.dart'
    show PanelOp, panelThemeHexMap, panelToneColor, parsePanelList;
import 'package:motolii/workspace/state/art_scene.dart' show ArtGeometry;
import 'package:motolii/workspace/state/engine_access.dart'
    show ownFolder, shelvesFolder;
import 'package:motolii/workspace/state/inspector/card_guidance.dart'
    show clearCardGuidanceCache;
import 'package:motolii/workspace/state/layers/layer_edits.dart'
    show groupBegin, groupEnd;
import 'package:motolii/workspace/state/mcp/motolii_ops_schema.dart'
    show normalizePropWord, validateAndNormalizeOps;
import 'package:motolii/importers/svg/svg_compiler.dart'
    show compileSvgToPanelOps, probeImageSizeFromBytes;
import 'package:motolii/workspace/state/pane.dart';
import 'package:motolii/workspace/state/tiles/effect_code_cards.dart'
    show clearEffectCodeCardsCache, codeOfCard, codeSource;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/tool_panel/custom_panel/js_panel_tool.dart'
    show JsPanelTool;

/// True when the engine handle is open and can evaluate QuickJS panels.
bool customPanelsReady(WorkspaceController ws) => ws.inside != null;

/// Writes the full scene JSON (`scene.json`) and/or current stage still (`stage.png`)
/// into [folder] for ACP agents.
({String? sceneJson, String? stagePng}) writeAgentSceneSnapshot(
  WorkspaceController ws,
  String folder, {
  bool writeJson = true,
  bool writePng = true,
}) {
  final m = ws.inside;
  if (m == null || (!writeJson && !writePng)) {
    return (sceneJson: null, stagePng: null);
  }
  try {
    makeFolder(folder);
    String? scenePath;
    if (writeJson) {
      scenePath = '$folder/scene.json';
      writeText(scenePath, customPanelCtxJson(ws, const {}));
    }
    String? stagePath;
    if (writePng) {
      final path = '$folder/stage.png';
      if (m.still(path)) stagePath = path;
    }
    return (sceneJson: scenePath, stagePng: stagePath);
  } catch (_) {
    return (sceneJson: null, stagePng: null);
  }
}

/// Lists discovered custom panels from `shelves/panels/` and user `panels/`.
String customPanelListRaw(WorkspaceController ws) =>
    ws.inside?.panelListRaw() ?? '';

double _round3(double v) =>
    v.isFinite ? double.parse(v.toStringAsFixed(3)) : 0.0;

/// Single canonical bounding-box readout for one measured non-null layer in
/// both stage units (`+y` up) and composition pixels (`+y` down).
typedef LayerBoundsBox = ({
  double wStage,
  double hStage,
  double cxStage,
  double cyStage,
  Map<String, double> stageRect,
  Map<String, int> pxRect,
});

/// Measures [layerId] once from [m] into both stage units and composition pixels,
/// or returns null when unmeasured / null group / non-finite bounds.
LayerBoundsBox? layerBoundsOf(
  Motolii m,
  int layerId, {
  double? pt,
  double? compW,
  double? compH,
  String? shapeWord,
}) {
  final shape = shapeWord ?? m.word(layerId, 'shape');
  if (shape == 'null') return null;
  final scale = pt ?? m.point;
  final b = m.bounds(layerId);
  if (b == null ||
      b.length < 4 ||
      !scale.isFinite ||
      scale <= 0 ||
      !b[0].isFinite ||
      !b[1].isFinite ||
      !b[2].isFinite ||
      !b[3].isFinite) {
    return null;
  }
  final cw = compW ?? ArtGeometry.comp.width;
  final ch = compH ?? ArtGeometry.comp.height;
  final wStage = b[2] / scale;
  final hStage = b[3] / scale;
  final cxStage = (b[0] - cw / 2) / scale;
  final cyStage = (ch / 2 - b[1]) / scale;
  final pxX = (b[0] - b[2] / 2).round();
  final pxY = (b[1] - b[3] / 2).round();
  final pxW = b[2].round();
  final pxH = b[3].round();
  return (
    wStage: wStage,
    hStage: hStage,
    cxStage: cxStage,
    cyStage: cyStage,
    stageRect: {
      'left': _round3(cxStage - wStage / 2),
      'right': _round3(cxStage + wStage / 2),
      'bottom': _round3(cyStage - hStage / 2),
      'top': _round3(cyStage + hStage / 2),
    },
    pxRect: {
      'x': pxX,
      'y': pxY,
      'w': pxW,
      'h': pxH,
      'right': pxX + pxW,
      'bottom': pxY + pxH,
    },
  );
}

/// Single canonical layer JSON builder shared by Vism dock panels (`customPanelCtxJson`)
/// and custom Inspector cards (`cardCustomUiOf`), including live drag readouts and bounds.
Map<String, Object?> _panelLayerMap(
  WorkspaceController ws,
  Motolii? m,
  int id,
  double at, {
  required Set<int> selSet,
  required double fps,
  required double pt,
  required double compW,
  required double compH,
  required bool hasMomentNow,
}) {
  double liveNum(String name, double fallback) {
    if (m == null) return fallback;
    if (ws.live.isCarry && hasMomentNow) {
      if (m.shows(id, name, at) case (final v, _)) return v;
    }
    return m.valueOrShown(id, name, at) ?? fallback;
  }

  final l = ws.layers.where((e) => e.id == id).firstOrNull;
  final shapeWord = m?.word(id, 'shape') ?? '';
  final box = m != null
      ? layerBoundsOf(
          m,
          id,
          pt: pt,
          compW: compW,
          compH: compH,
          shapeWord: shapeWord,
        )
      : null;
  final engineKind = m?.word(id, 'kind') ?? '';
  return {
    'id': id,
    'name': l?.name ?? m?.word(id, 'name') ?? '',
    'kind': engineKind.isNotEmpty ? engineKind : (l?.kind.name ?? ''),
    'shape': shapeWord,
    'selected': selSet.contains(id),
    'parent': m?.parentOf(id) ?? 0,
    'order': m?.value(id, 'order', 0) ?? 0.0,
    'visible': (m?.valueOrShown(id, 'visible', at) ?? 1.0) > 0.5,
    'clip': (m?.valueOrShown(id, 'clip', at) ?? 0.0) > 0.5,
    'script': m?.word(id, 'script') ?? '',
    'fx': m?.word(id, 'fx') ?? '',
    'audio_fx': m?.word(id, 'audio_fx') ?? '',
    'data_file': m?.word(id, 'data_file') ?? '',
    'data_row': m?.valueOrShown(id, 'data_row', at) ?? 0.0,
    'keys': [
      if (l != null)
        for (final f in l.keys) _round3(f / (fps > 0 ? fps : 60.0)),
    ],
    'animated': [
      if (l != null)
        for (final lane in l.lanes) lane.name,
    ],
    'start': m?.valueOrShown(id, 'start', 0) ?? 0.0,
    'duration': m?.valueOrShown(id, 'duration', 0) ?? -1.0,
    'x': liveNum('x', 0.0),
    'y': liveNum('y', 0.0),
    'z': liveNum('z', 0.0),
    'rotate': liveNum('rotate', 0.0),
    'rotate_x': m?.valueOrShown(id, 'rotate_x', at) ?? 0.0,
    'rotate_y': m?.valueOrShown(id, 'rotate_y', at) ?? 0.0,
    'scale_x': liveNum('scale_x', 1.0),
    'scale_y': liveNum('scale_y', 1.0),
    'scale_z': m?.valueOrShown(id, 'scale_z', at) ?? 1.0,
    'anchor_x': m?.valueOrShown(id, 'anchor_x', at) ?? 0.0,
    'anchor_y': m?.valueOrShown(id, 'anchor_y', at) ?? 0.0,
    'anchor_z': m?.valueOrShown(id, 'anchor_z', at) ?? 0.0,
    'opacity': liveNum('opacity', 1.0),
    'fill': m?.word(id, 'fill') ?? '',
    'text': m?.word(id, 'text') ?? '',
    'split': m?.word(id, 'split') ?? '',
    'space': m?.word(id, 'space') ?? '',
    'font': m?.word(id, 'file') ?? '',
    'size': m?.valueOrShown(id, 'size', at) ?? 1.0,
    'width': _round3(box?.wStage ?? 0.0),
    'height': _round3(box?.hStage ?? 0.0),
    if (box != null) 'rect': box.stageRect,
    if (box != null) 'pxRect': box.pxRect,
  };
}

/// Builds the JSON context object passed to `render(ctx)` and `onAction(action, ctx)`.
String customPanelCtxJson(
  WorkspaceController ws,
  Map<String, Object?> state, {
  Map<String, Object?> presets = const {},
}) {
  final m = ws.inside;
  final fps = WorkspaceController.fps.toDouble();
  final at = m?.now ?? (ws.frame / (fps > 0 ? fps : 60.0));
  final selected = ws.many.isNotEmpty ? ws.many.toList() : [?ws.selected];
  final selSet = selected.toSet();
  final hasMomentNow =
      m != null && (m.timeLayout.isNotEmpty || m.momentSnapshot['now'] != null);

  final pt = m?.point ?? 1.0;
  final compW = ArtGeometry.comp.width;
  final compH = ArtGeometry.comp.height;
  final stageW = pt > 0 ? compW / pt : compW;
  final stageH = pt > 0 ? compH / pt : compH;
  final layers = [
    for (final l in ws.layers)
      _panelLayerMap(
        ws,
        m,
        l.id,
        at,
        selSet: selSet,
        fps: fps,
        pt: pt,
        compW: compW,
        compH: compH,
        hasMomentNow: hasMomentNow,
      ),
  ];
  return jsonEncode({
    'time': at,
    'frame': ws.frame,
    'fps': WorkspaceController.fps,
    'duration': WorkspaceController.duration,
    'bpm': m?.value(0, 'bpm', 0) ?? 0.0,
    'marks': [
      for (final (markAt, name) in m?.marks ?? const <(double, String)>[])
        {'time': markAt, 'name': name},
    ],
    'comp': {
      'width': compW,
      'height': compH,
      'point': _round3(pt),
      'stageWidth': _round3(stageW),
      'stageHeight': _round3(stageH),
      'left': _round3(-stageW / 2),
      'right': _round3(stageW / 2),
      'bottom': _round3(-stageH / 2),
      'top': _round3(stageH / 2),
      'safeLeft': _round3(-stageW * 0.45),
      'safeRight': _round3(stageW * 0.45),
      'safeBottom': _round3(-stageH * 0.45),
      'safeTop': _round3(stageH * 0.45),
      'fullFrameImageScale': _round3(stageH),
    },
    'selected': selected,
    'isolated_group': ws.isolatedGroup ?? 0,
    'layers': layers,
    'state': state,
    'presets': presets,
    'theme': panelThemeHexMap(),
    'audio': m?.soundSpectrum(at) ?? const <double>[],
    'waveform': _waveformFor(ws, at),
    'strikes': [for (final f in ws.strikes) f / (fps > 0 ? fps : 60.0)],
    'history': m?.history ?? const {'current': 0, 'steps': <Object>[]},
  });
}

List<double> _waveformFor(WorkspaceController ws, double at) {
  final m = ws.inside;
  if (m == null) return const [];
  for (final l in ws.layers) {
    final samples = m.soundWaveform(at, layer: l.id);
    if (samples.isNotEmpty) return samples;
  }
  return m.soundWaveform(at);
}

/// Evaluates `render(ctx)` in [path] via QuickJS.
String customPanelRender(WorkspaceController ws, String path, String ctxJson) =>
    ws.inside?.panelRender(path, ctxJson) ??
    '{"ok":false,"error":"No open project"}';

/// Evaluates `onAction(action, ctx)` in [path] via QuickJS.
String customPanelAction(
  WorkspaceController ws,
  String path,
  String actionJson,
  String ctxJson,
) =>
    ws.inside?.panelAction(path, actionJson, ctxJson) ??
    '{"ok":false,"error":"No open project"}';

final _cardUiCache = <String, bool>{};
Object? _cardUiCacheOwner;

/// Clears cached `.ui.js` detection results (called when packs are imported or folders reload).
void clearCustomCardUiCache() {
  _cardUiCache.clear();
  _cardUiCacheOwner = null;
}

/// True when [effectPath] has a sidecar `<stem>.ui.js` or co-located `renderCard(ctx)`.
bool hasCustomCardUi(WorkspaceController ws, String effectPath) {
  final m = ws.inside;
  if (effectPath.isEmpty || m == null || m.isClosed) return false;
  if (!identical(_cardUiCacheOwner, m)) {
    _cardUiCache.clear();
    _cardUiCacheOwner = m;
  }
  return _cardUiCache.putIfAbsent(
    effectPath,
    () => m.cardUiFile(effectPath).isNotEmpty,
  );
}

/// Resolves a custom Inspector card UI (`<effect>.ui.js` sidecar or co-located `renderCard`)
/// for card [title] on layer [thing], or returns null when the card uses the default grid.
CardCustomUi? cardCustomUiOf(
  WorkspaceController ws,
  int thing,
  String title,
  List<String> names,
) {
  final m = ws.inside;
  if (m == null) return null;
  final code = codeOfCard(ws, thing, title, names);
  if (code == null) return null;
  final uiFile = m.cardUiFile(codeSource(code.word));
  if (uiFile.isEmpty) return null;
  final presetBucket = 'card_$title';
  Map<String, Object?> layerMap(Motolii cur, int id) {
    final fps = WorkspaceController.fps.toDouble();
    final at = cur.now;
    final selSet = ws.many.isNotEmpty ? ws.many.toSet() : {?ws.selected};
    final hasMomentNow =
        cur.timeLayout.isNotEmpty || cur.momentSnapshot['now'] != null;
    return _panelLayerMap(
      ws,
      cur,
      id,
      at,
      selSet: selSet,
      fps: fps,
      pt: cur.point,
      compW: ArtGeometry.comp.width,
      compH: ArtGeometry.comp.height,
      hasMomentNow: hasMomentNow,
    );
  }

  Motolii? liveEngine() {
    final cur = ws.inside;
    return (cur != null && !cur.isClosed) ? cur : null;
  }

  return (
    uiFile: uiFile,
    render: (ctxJson) {
      final cur = liveEngine();
      return cur == null ? '' : cur.cardUiRender(uiFile, ctxJson);
    },
    action: (actionJson, ctxJson) {
      final cur = liveEngine();
      return cur == null ? '' : cur.cardUiAction(uiFile, actionJson, ctxJson);
    },
    liveSignal: () {
      final cur = liveEngine();
      final fps = WorkspaceController.fps > 0
          ? WorkspaceController.fps.toDouble()
          : 60.0;
      final at = ws.frame / fps;
      return (
        time: at,
        fps: fps,
        audio: cur == null ? const <double>[] : cur.soundSpectrum(at),
        waveform: cur == null ? const <double>[] : _waveformFor(ws, at),
        strikes: [for (final f in ws.strikes) f / fps],
      );
    },
    contextExtra: () {
      final cur = liveEngine();
      if (cur == null) return const <String, Object?>{};
      return {
        'layer': layerMap(cur, thing),
        'layers': [for (final l in ws.layers) layerMap(cur, l.id)],
        'duration': WorkspaceController.duration,
        'bpm': cur.value(0, 'bpm', 0) ?? 0.0,
        'marks': [
          for (final (at, name) in cur.marks) {'time': at, 'name': name},
        ],
        'presets': readPanelPresets(presetBucket),
        'comp': {
          'width': ArtGeometry.comp.width,
          'height': ArtGeometry.comp.height,
          'point': cur.point,
        },
      };
    },
    applyOps: (List<PanelOp> ops, String? notice) {
      if (notice != null && notice.isNotEmpty) ws.notice = notice;
      final presets = Map<String, Object?>.of(readPanelPresets(presetBucket));
      var presetsChanged = false;
      for (final o in ops) {
        if (o.op == 'preset_save' && o.name.isNotEmpty) {
          try {
            presets[o.name] = jsonDecode(o.word);
          } catch (_) {
            presets[o.name] = o.word;
          }
          presetsChanged = true;
        } else if (o.op == 'preset_delete' && o.name.isNotEmpty) {
          presets.remove(o.name);
          presetsChanged = true;
        }
      }
      if (presetsChanged) writePanelPresets(presetBucket, presets);
      if (ops.isNotEmpty) {
        applyCustomPanelOps(ws, ops);
      }
    },
  );
}

/// Clears shelf and custom-card caches and notifies the engine that shelf files changed.
void invalidateShelfCaches(Motolii? m) {
  clearShelfMetaCache();
  clearCustomCardUiCache();
  clearCardGuidanceCache();
  clearEffectCodeCardsCache();
  if (m != null && !m.isClosed) m.forgetFolders();
}

/// Clears shelf and custom-card caches, notifies the engine that shelf files changed,
/// and triggers a workspace reread.
void reloadAgentShelves(WorkspaceController ws) {
  invalidateShelfCaches(ws.inside);
  ws.reread();
}

/// Reloads shelves/panel caches and opens a discovered Vism panel by [path] or [name]
/// as a live docking tab. Returns the opened panel name, or null if not found.
String? openVismPanelInDock(
  WorkspaceController ws, {
  String? path,
  String? name,
}) {
  invalidateShelfCaches(ws.inside);
  final panels = parsePanelList(customPanelListRaw(ws));
  final wantPath = path?.trim() ?? '';
  final wantName = name?.trim().toLowerCase() ?? '';
  final hit = panels
      .where(
        (d) =>
            (wantPath.isNotEmpty && d.path == wantPath) ||
            (wantName.isNotEmpty && d.name.toLowerCase() == wantName),
      )
      .firstOrNull;
  if (hit == null) return null;
  ws.openDockTab(
    Pane(
      hit.name,
      null,
      () => JsPanelTool(hit),
      at: PaneStrip.catalog,
      tone: panelToneColor(hit.tone),
      acts: hit.acts,
    ),
  );
  return hit.name;
}

/// Strips leading `#` (and normalizes CSS color names / 3-digit hex) on color
/// properties via the canonical schema helper so scripts/agents match the engine's
/// bare `rrggbb` format without rolling back an undo group.
String normalizePanelColorWord(String name, String word) =>
    normalizePropWord(name, word);

String _resolveRelationScript(List<(String, String)> relations, String raw) {
  final wanted = raw.trim();
  if (wanted.isEmpty) return wanted;
  final lower = wanted.toLowerCase();
  final stem = lower.endsWith('.js')
      ? lower.substring(0, lower.length - 3)
      : lower;
  for (final (name, path) in relations) {
    final fileName = path.split('/').last.toLowerCase();
    final fileStem = fileName.endsWith('.js')
        ? fileName.substring(0, fileName.length - 3)
        : fileName;
    if (path == wanted ||
        name.toLowerCase() == lower ||
        fileName == lower ||
        fileStem == stem) {
      return path;
    }
  }
  return wanted;
}

String _relationLabel(String name, String scriptPath) {
  if (name.trim().isNotEmpty) return name.trim();
  final base = scriptPath.split('/').last;
  return base.endsWith('.js') ? base.substring(0, base.length - 3) : base;
}

/// Applies non-document UI ops (`select`, `time`, `play`, `reload_shelves`,
/// `open_panel`) shared by sync and async panel op batches.
void _applyUiOp(
  WorkspaceController ws,
  Motolii m, {
  required String op,
  required List<int> layers,
  required double? at,
  required double? value,
  required String file,
  required String name,
  required String word,
}) {
  switch (op) {
    case 'select':
      final ids = layers.toSet();
      if (ids.isEmpty) {
        ws.select(null);
      } else if (ids.length == 1) {
        ws.select(ids.first);
      } else {
        ws.select(ids.last);
        ws.pickMany(ids, lead: ids.last);
      }
    case 'time' when at != null && at.isFinite:
      ws.frame = (at * WorkspaceController.fps).round();
    case 'play':
      ws.playing = (value ?? 1) > 0.5;
    case 'reload_shelves':
      invalidateShelfCaches(m);
      ws.reread();
    case 'open_panel':
      openVismPanelInDock(
        ws,
        path: file.isNotEmpty ? file : null,
        name: name.isNotEmpty ? name : (word.isNotEmpty ? word : null),
      );
  }
}

/// Dispatches single-call document ops shared between [applyCustomPanelOps] and
/// [applyPanelOpsAsync]. Returns true when [op] was handled.
bool _dispatchCommonDocOp(
  Motolii m, {
  required String op,
  required int layer,
  required String name,
  required String word,
  required String file,
  required String ease,
  required String mode,
  required double? value,
  required double? at,
  required double? x,
  required double? y,
  required List<String> fxFiles,
  required void Function() ensureGroup,
  required void Function(int ticket, String label) onTicket,
  required void Function(int layer, List<String> files) appendFx,
}) {
  switch (op) {
    case 'raise':
      if (layer != 0 && value != null && value != 0) {
        ensureGroup();
        onTicket(
          m.later('raise', layer: layer, number: value),
          'raise(layer:$layer, $value)',
        );
      }
      return true;
    case 'key':
      if (name.isNotEmpty && at != null && value != null) {
        ensureGroup();
        onTicket(
          m.later('key', layer: layer, name: name, word: '$at', number: value),
          'key(layer:$layer, $name@$at=$value)',
        );
        if (ease.isNotEmpty) {
          onTicket(
            m.later('easing', layer: layer, name: name, number: at, word: ease),
            'easing(layer:$layer, $name@$at="$ease")',
          );
        }
      }
      return true;
    case 'create':
      final recipe = word.isNotEmpty ? word : name;
      if (recipe.isNotEmpty) {
        ensureGroup();
        onTicket(m.later('create', word: recipe), 'create("$recipe")');
      }
      return true;
    case 'psd':
      if (file.isNotEmpty) {
        ensureGroup();
        onTicket(m.later('psd', word: file), 'psd("$file")');
      }
      return true;
    case 'pivot':
      if (layer != 0) {
        ensureGroup();
        onTicket(
          m.later('pivot', layer: layer, word: '${x ?? 0.0} ${y ?? 0.0}'),
          'pivot(layer:$layer)',
        );
      }
      return true;
    case 'explode':
      if (layer > 0) {
        ensureGroup();
        onTicket(
          m.later(
            'text_explode',
            layer: layer,
            word: mode.isEmpty ? 'letters' : mode,
          ),
          'explode(layer:$layer)',
        );
      }
      return true;
    case 'outline':
      if (layer > 0) {
        ensureGroup();
        onTicket(m.later('outline', layer: layer), 'outline(layer:$layer)');
      }
      return true;
    case 'unkey':
      if (name.isNotEmpty && at != null) {
        ensureGroup();
        onTicket(
          m.later('unkey', layer: layer, name: name, number: at),
          'unkey(layer:$layer, $name@$at)',
        );
      }
      return true;
    case 'duplicate':
      if (layer > 0) {
        ensureGroup();
        onTicket(m.later('duplicate', layer: layer), 'duplicate(layer:$layer)');
      }
      return true;
    case 'mark':
      if (at != null) {
        ensureGroup();
        onTicket(
          m.later('mark', number: at, word: word.isNotEmpty ? word : name),
          'mark($at)',
        );
      }
      return true;
    case 'unmark':
      if (at != null) {
        ensureGroup();
        onTicket(m.later('unmark', number: at), 'unmark($at)');
      }
      return true;
    case 'remove':
      if (layer > 0) {
        ensureGroup();
        onTicket(m.later('remove', layer: layer), 'remove(layer:$layer)');
      }
      return true;
    case 'fx':
      final files = fxFiles.isNotEmpty ? fxFiles : [if (file.isNotEmpty) file];
      if (files.isNotEmpty) {
        ensureGroup();
        appendFx(layer, files);
      }
      return true;
    case 'later':
      if (name.isNotEmpty) {
        ensureGroup();
        onTicket(
          m.later(
            name,
            layer: layer,
            name: mode,
            word: word.isNotEmpty ? word : file,
            number: value ?? at ?? 0,
          ),
          'later($name)',
        );
      }
      return true;
    default:
      return false;
  }
}

/// Dispatches ops returned by an interactive Vism dock panel (`JsPanelTool`) through
/// [WorkspaceController.live] so panel authors get zero-SQLite live scrubbing,
/// Validates every filesystem path and raw `later` command in [ops] against
/// workspace read/write boundaries using a strict allowlist.
List<String> _validatePanelOpPaths(WorkspaceController ws, List<PanelOp> ops) {
  final workspaceCwd =
      (ws.documentFolder != null && ws.documentFolder!.isNotEmpty)
      ? ws.documentFolder!
      : ownFolder();
  final allowedReadRoots = <String>[ownFolder(), shelvesFolder(), tempFolder];
  final allowedWriteRoots = <String>[ownFolder()];
  final pathErrors = <String>[];

  String expandPlaceholder(String p) {
    if (p.startsWith('{own}/')) return '${ownFolder()}/${p.substring(6)}';
    if (p.startsWith('{motolii}/')) {
      return '${shelvesFolder()}/${p.substring(10)}';
    }
    return p;
  }

  void checkPath(
    String label,
    String raw, {
    bool requirePathLike = false,
    bool write = false,
  }) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed == 'none') return;
    final expanded = expandPlaceholder(trimmed);
    if (requirePathLike &&
        !expanded.contains('/') &&
        !expanded.contains(r'\')) {
      return;
    }
    final roots = write ? allowedWriteRoots : allowedReadRoots;
    if (resolveAgentWorkspacePath(expanded, workspaceCwd, roots) == null) {
      pathErrors.add(
        '$label: path "$raw" is outside allowed ${write ? 'writable ' : ''}workspace folders',
      );
    }
  }

  void checkFxList(String label, String raw) {
    for (final entry in WorkspaceController.fxFiles(raw)) {
      checkPath(label, entry, requirePathLike: true);
    }
  }

  const fileAddKinds = {
    'image',
    'video',
    'sound',
    'environment',
    'model',
    'gltf',
    'svg',
    'solid',
    'behaviour',
  };
  const fileSayKeys = {
    'data_file',
    'hdr_file',
    'environment',
    'room',
    'background_media',
    'fill_media',
    'element',
  };
  const multiFileSayKeys = {'fx', 'audio_fx', 'script'};
  const fontExts = ['.ttf', '.otf', '.ttc', '.woff2'];
  final fontRoots = <String>[
    ...allowedReadRoots,
    ...windowsFontFolders,
    '/System/Library/Fonts',
    '/Library/Fonts',
    '/usr/share/fonts',
    '/usr/local/share/fonts',
    if (homeFolder case final h?) ...[
      '$h/Library/Fonts',
      '$h/.local/share/fonts',
      '$h/.fonts',
    ],
  ];
  void checkFileProp(String label, String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed == 'none') return;
    final expanded = expandPlaceholder(trimmed);
    if (!expanded.contains('/') && !expanded.contains(r'\')) return;
    if (resolveAgentWorkspacePath(expanded, workspaceCwd, allowedReadRoots) !=
        null) {
      return;
    }
    final lower = expanded.toLowerCase();
    if (fontExts.any(lower.endsWith) &&
        resolveAgentWorkspacePath(expanded, workspaceCwd, fontRoots) != null) {
      return;
    }
    pathErrors.add('$label: path "$raw" is outside allowed workspace folders');
  }

  const safeNoPathLaters = {
    'set',
    'undo',
    'redo',
    'jump_history',
    'duplicate',
    'split',
    'extract',
    'align',
    'flip',
    'time_stretch',
    'time_align',
    'reset',
    'fit',
    'extract_sound',
    'freehand',
    'outline',
    'text_explode',
    'pivot',
    'isolate',
    'curve',
    'fx_duplicate',
    'follow_elements',
    'remove',
    'relate',
    'fx_out',
    'fx_visible',
    'fx_move',
    'stroke_add',
    'stroke_out',
    'lead',
    'free',
    'release',
    'mark',
    'mark_colour',
    'guide',
    'work',
    'setting',
    'size',
    'raise',
    'sequence',
    'key_here',
    'key',
    'unkey',
    'stay',
    'easing',
    'slide_keys',
    'unkey_batch',
    'paste_keys',
    'set_easings',
    'define',
    'effect',
    'pen',
    'duck',
    'drag_start',
    'drag_end',
  };
  const readPathLaters = {
    'psd',
    'element',
    'vector',
    'paste',
    'paste_style',
    'brush',
  };
  const readPathLikeLaters = {'create', 'fx_file', 'adapter', 'code'};
  const writePathLaters = {'copy', 'copy_style'};

  void checkOp(PanelOp o, String prefix) {
    final effectiveKind = o.kind.toLowerCase();
    if (o.op == 'psd' && o.file.trim().isNotEmpty) {
      checkPath('$prefix psd', o.file);
    }
    if (o.op == 'add' && o.file.trim().isNotEmpty) {
      if (effectiveKind == 'text') {
        checkFileProp('$prefix add(text)', o.file);
      } else if (effectiveKind.isEmpty ||
          (fileAddKinds.contains(effectiveKind) &&
              effectiveKind != 'behaviour')) {
        checkPath('$prefix add($effectiveKind)', o.file);
      } else if (effectiveKind == 'behaviour') {
        checkPath('$prefix add(behaviour)', o.file, requirePathLike: true);
      }
    }
    if (o.op == 'create') {
      final recipe = o.word.isNotEmpty ? o.word : o.name;
      checkPath('$prefix create', recipe, requirePathLike: true);
    }
    if (o.op == 'relate') {
      final rawScript = o.file.isNotEmpty
          ? o.file
          : (o.word.isNotEmpty ? o.word : (o.sayMap['script'] ?? ''));
      checkPath('$prefix relate', rawScript, requirePathLike: true);
    }
    if (o.op == 'fx' && o.file.trim().isNotEmpty) {
      checkFxList('$prefix fx', o.file);
    }
    for (final fx in o.fxFiles) {
      checkFxList('$prefix fx', fx);
    }
    void checkSayEntry(String key, String value) {
      final k = key.toLowerCase();
      if (multiFileSayKeys.contains(k)) {
        checkFxList('$prefix say($k)', value);
      } else if (fileSayKeys.contains(k)) {
        checkPath('$prefix say($k)', value, requirePathLike: true);
      } else if (k == 'file') {
        checkFileProp('$prefix say(file)', value);
      }
    }

    if ((o.op == 'say' || o.op == 'set') && o.name.isNotEmpty) {
      checkSayEntry(o.name, o.word);
    }
    for (final e in o.sayMap.entries) {
      checkSayEntry(e.key, e.value);
    }
    if (o.op == 'later') {
      final call = o.name.toLowerCase();
      final payload = o.word.isNotEmpty ? o.word : o.file;
      if (safeNoPathLaters.contains(call)) {
        // Safe document-only edit; no host filesystem access.
      } else if (writePathLaters.contains(call)) {
        checkPath('$prefix later($call)', payload, write: true);
      } else if (readPathLaters.contains(call)) {
        checkPath('$prefix later($call)', payload);
      } else if (readPathLikeLaters.contains(call)) {
        checkPath('$prefix later($call)', payload, requirePathLike: true);
      } else if (call == 'add') {
        final addKind = o.mode.trim().toLowerCase();
        if (payload.trim().isNotEmpty) {
          if (addKind == 'text') {
            checkFileProp('$prefix later(add:text)', payload);
          } else if (addKind.isEmpty || fileAddKinds.contains(addKind)) {
            checkPath(
              '$prefix later(add:$addKind)',
              payload,
              requirePathLike: addKind == 'behaviour',
            );
          }
        }
      } else if (call == 'say') {
        checkSayEntry(o.mode, payload);
      } else if (call == 'drag_update') {
        final mode = o.mode.trim().toLowerCase();
        if (mode == 'effect') {
          checkFxList('$prefix later(drag_update:effect)', payload);
        } else if (mode.startsWith('say:')) {
          checkSayEntry(mode.substring(4), payload);
        }
      } else {
        pathErrors.add(
          '$prefix later($call): command is not permitted in panel/MCP ops',
        );
      }
    }
    for (var ci = 0; ci < o.children.length; ci++) {
      checkOp(o.children[ci], '$prefix.children[$ci]');
    }
  }

  for (var i = 0; i < ops.length; i++) {
    checkOp(ops[i], 'ops[$i]');
  }
  return pathErrors;
}

/// automatic multi-selection propagation, single-step undo, and Escape cancel for free.
void applyCustomPanelLiveAction(
  WorkspaceController ws,
  List<PanelOp> ops, {
  required bool live,
}) {
  final m = ws.inside;
  if (m == null) return;
  if (_validatePanelOpPaths(ws, ops).isNotEmpty) return;
  const nonDocOps = {
    'select',
    'time',
    'play',
    'open_panel',
    'reload_shelves',
    'preset_save',
    'preset_delete',
  };
  final docOps = [
    for (final o in ops)
      if (!nonDocOps.contains(o.op)) o,
  ];

  // Empty release closes any gesture this panel opened.
  if (docOps.isEmpty) {
    if (!live) {
      if (ws.live.isCarry) {
        ws.live.letGo(keep: true);
      } else if (ws.live.isOpen) {
        ws.live.done();
      }
    }
    for (final o in ops) {
      _applyUiOp(
        ws,
        m,
        op: o.op,
        layers: o.layers,
        at: o.at,
        value: o.value,
        file: o.file,
        name: o.name,
        word: o.word,
      );
    }
    return;
  }

  // Fast carry path: all doc ops are `set`/`say` targeting one layer (omitted layer
  // defaults to the primary selection and automatically follows multi-selected peers).
  int? singleTarget;
  var canCarry = true;
  for (final o in docOps) {
    if ((o.op != 'set' && o.op != 'say') || o.name.isEmpty) {
      canCarry = false;
      break;
    }
    if (o.op == 'set' && o.value == null && o.word.isEmpty) {
      canCarry = false;
      break;
    }
    final target = o.layer > 0 ? o.layer : (ws.selected ?? 0);
    if (singleTarget == null) {
      singleTarget = target;
    } else if (singleTarget != target) {
      canCarry = false;
      break;
    }
  }

  if (canCarry && singleTarget != null) {
    final target = singleTarget;
    final peers =
        target > 0 &&
            target == ws.selected &&
            ws.many.length > 1 &&
            ws.many.contains(target)
        ? [
            for (final id in ws.many)
              if (id != target) id,
          ]
        : const <int>[];
    if (live) {
      ws.live.hold(target, scrub: true, peers: peers);
      for (final o in docOps) {
        if (o.op == 'say' || (o.op == 'set' && o.value == null)) {
          ws.live.updateWord(o.name, normalizePanelColorWord(o.name, o.word));
        } else {
          ws.live.update(o.name, o.value!);
        }
      }
    } else if (ws.live.isCarry && ws.live.carriedLayer == target) {
      for (final o in docOps) {
        if (o.op == 'say' || (o.op == 'set' && o.value == null)) {
          ws.live.updateWord(o.name, normalizePanelColorWord(o.name, o.word));
        } else {
          ws.live.updateLater(o.name, o.value!);
        }
      }
      ws.live.letGo(keep: true);
    } else {
      // If selection switched mid-drag, settle the previous carry before applying.
      if (ws.live.isCarry) ws.live.letGo(keep: true);
      // One-shot settled click on multi-selection: apply to target + peers in one undo step.
      final expanded = <PanelOp>[
        for (final o in ops)
          if (!nonDocOps.contains(o.op) && o.layer <= 0 && target > 0)
            o.copyWith(layer: target)
          else
            o,
        if (peers.isNotEmpty)
          for (final peer in peers)
            for (final o in docOps) o.copyWith(layer: peer),
      ];
      applyCustomPanelOps(ws, expanded);
      return;
    }
    for (final o in ops) {
      if (nonDocOps.contains(o.op)) {
        _applyUiOp(
          ws,
          m,
          op: o.op,
          layers: o.layers,
          at: o.at,
          value: o.value,
          file: o.file,
          name: o.name,
          word: o.word,
        );
      }
    }
    return;
  }

  // Complex multi-layer/structural ops during a drag still route through ws.live
  // so Escape cancel and single-step undo share one gateway with every other tab.
  if (live) {
    ws.live.move((_) {
      applyCustomPanelOps(ws, ops, grouped: false);
      return {
        for (final o in docOps)
          if (o.layer > 0) o.layer,
      };
    });
  } else if (ws.live.isOpen && !ws.live.isCarry) {
    ws.live.done((_) {
      applyCustomPanelOps(ws, ops, grouped: false);
      return const [];
    });
  } else {
    applyCustomPanelOps(ws, ops);
  }
}

/// Executes [ops] returned by `onAction` or an ACP agent in a single undo step.
/// Layer 0 (stage/composition properties) and raw engine `later` calls are permitted.
/// When [onDone] is given, reports the engine's actual commit result `(done, why)`.
void applyCustomPanelOps(
  WorkspaceController ws,
  List<PanelOp> ops, {
  bool grouped = true,
  void Function(bool done, String why)? onDone,
}) {
  final m = ws.inside;
  if (m == null) {
    onDone?.call(false, 'No open project');
    return;
  }
  final pathErrors = _validatePanelOpPaths(ws, ops);
  if (pathErrors.isNotEmpty) {
    onDone?.call(
      false,
      'Blocked unsafe panel op:\n- ${pathErrors.join('\n- ')}',
    );
    return;
  }
  const nonDocOps = {
    'select',
    'time',
    'play',
    'open_panel',
    'reload_shelves',
    'preset_save',
    'preset_delete',
  };
  final docOps = ops.where((o) => !nonDocOps.contains(o.op)).toList();
  var openedGroup = false;
  int? lastTicket;
  void ensureGroup() {
    if (grouped && !openedGroup) {
      groupBegin(ws);
      openedGroup = true;
    }
  }

  void closeGroup() {
    if (openedGroup) {
      lastTicket = groupEnd(ws);
      openedGroup = false;
    }
  }

  final pendingFx = <int, String>{};
  void sendSay(int layer, String name, String word) {
    final normalized = normalizePanelColorWord(name, word);
    if (name == 'fx') pendingFx[layer] = normalized;
    lastTicket = m.later('say', layer: layer, name: name, word: normalized);
  }

  void appendFx(int layer, List<String> files) {
    final cur =
        pendingFx[layer] ?? (layer >= 0 ? m.word(layer, 'fx').trim() : '');
    final joined = files.join(' ');
    sendSay(layer, 'fx', cur.isEmpty ? joined : '$cur $joined');
  }

  try {
    for (final o in docOps) {
      final isStandaloneUndo =
          o.op == 'undo' ||
          o.op == 'redo' ||
          o.op == 'jump_history' ||
          (o.op == 'later' &&
              (o.name == 'undo' ||
                  o.name == 'redo' ||
                  o.name == 'jump_history'));
      if (isStandaloneUndo) {
        // Engine undo/redo/history jumps cannot execute inside an open `together` transaction.
        closeGroup();
        final call = o.op == 'later' ? o.name : o.op;
        lastTicket = call == 'jump_history'
            ? m.later('jump_history', number: o.value ?? o.at ?? 0)
            : m.later(call);
        continue;
      }
      if (_dispatchCommonDocOp(
        m,
        op: o.op,
        layer: o.layer,
        name: o.name,
        word: o.word,
        file: o.file,
        ease: o.ease,
        mode: o.mode,
        value: o.value,
        at: o.at,
        x: o.x,
        y: o.y,
        fxFiles: o.fxFiles,
        ensureGroup: ensureGroup,
        onTicket: (t, _) => lastTicket = t,
        appendFx: appendFx,
      )) {
        continue;
      }
      switch (o.op) {
        case 'set':
          if (o.name.isNotEmpty && (o.value != null || o.word.isNotEmpty)) {
            ensureGroup();
            if (o.value == null && o.word.isNotEmpty) {
              sendSay(o.layer, o.name, o.word);
            } else {
              lastTicket = m.later(
                'set',
                layer: o.layer,
                name: o.name,
                number: o.value ?? 0,
                word: normalizePanelColorWord(o.name, o.word),
              );
            }
          }
        case 'say':
          if (o.name.isNotEmpty) {
            ensureGroup();
            sendSay(o.layer, o.name, o.word);
          }
        case 'add':
          if (o.kind.isNotEmpty || o.file.isNotEmpty) {
            ensureGroup();
            lastTicket = m.later('add', name: o.kind, word: o.file);
          }
        case 'relate':
          final rawScript = o.file.isNotEmpty ? o.file : o.word;
          if (rawScript.isNotEmpty && o.layers.isNotEmpty) {
            ensureGroup();
            final scriptPath = _resolveRelationScript(m.relations, rawScript);
            final label = _relationLabel(o.name, scriptPath);
            m.later('add', name: 'behaviour', word: 'relate');
            m.later('say', layer: -1, name: 'script', word: scriptPath);
            m.later('say', layer: -1, name: 'name', word: label);
            m.later('set', layer: -1, name: 'strength', number: o.value ?? 1.0);
            lastTicket = m.later('relate', layer: -1, word: o.layers.join(' '));
            if (o.layer > 0) {
              lastTicket = m.later(
                'lead',
                layer: -1,
                number: o.layer.toDouble(),
              );
            }
          }
      }
    }
    closeGroup();
  } catch (e) {
    if (openedGroup) {
      openedGroup = false;
      if (!m.isClosed) m.later('together', number: -1);
    }
    onDone?.call(false, '$e');
    return;
  }
  if (lastTicket case final ticket?) {
    ws.after(ticket, onDone);
  } else {
    onDone?.call(true, '');
  }
  for (final o in ops) {
    _applyUiOp(
      ws,
      m,
      op: o.op,
      layers: o.layers,
      at: o.at,
      value: o.value,
      file: o.file,
      name: o.name,
      word: o.word,
    );
  }
}

/// Returns the ID of the bottom-most layer if it is a full-frame opaque
/// background shape/image covering >=90% of the stage, or null otherwise.
int? _bottomFullFrameBackground(WorkspaceController ws) {
  final m = ws.inside;
  if (m == null || ws.layers.isEmpty) return null;
  final bottom = ws.layers.last;
  final kind = m.word(bottom.id, 'kind');
  if (kind != 'shape' && kind != 'image') return null;
  if (m.word(bottom.id, 'fill') == 'none') return null;
  final pt = m.point;
  final b = m.bounds(bottom.id);
  if (b == null || b.length < 4 || pt <= 0) return null;
  final compW = ArtGeometry.comp.width;
  final compH = ArtGeometry.comp.height;
  return b[2] >= compW * 0.9 && b[3] >= compH * 0.9 ? bottom.id : null;
}

/// Returns the live stage-unit bounding box `{left, right, bottom, top}` for [layerId],
/// or null if the layer has no measurable bounds yet (or is a null group).
Map<String, double>? layerStageRect(WorkspaceController ws, int layerId) {
  final m = ws.inside;
  if (m == null || m.isClosed) return null;
  return layerBoundsOf(m, layerId)?.stageRect;
}

/// Returns the live composition-pixel bounding box `{x, y, w, h, right, bottom}`
/// matching SVG `viewBox="0 0 compW compH"` (+y down), or null for groups/unmeasured layers.
Map<String, int>? layerPxRect(WorkspaceController ws, int layerId) {
  final m = ws.inside;
  if (m == null || m.isClosed) return null;
  final box = layerBoundsOf(m, layerId);
  if (box == null || box.pxRect['w']! <= 0 || box.pxRect['h']! <= 0) {
    return null;
  }
  return box.pxRect;
}

/// Result of [applyPanelOpsAsync]: atomic undo outcome, newly created layer IDs,
/// and any auto-normalizations or non-fatal warnings.
typedef PanelOpsBatchResult = ({
  bool ok,
  String error,
  List<Map<String, Object?>> created,
  List<String> normalized,
  List<String> warnings,
});

/// Applies rich [PanelOp] batches (including compact `add`/`update` with unified
/// `props`/`say`/`set`/`keys`/`fx`/`raise` and nested `group` with `children`)
/// atomically inside a single engine undo step after 0ms pre-flight validation.
Future<PanelOpsBatchResult> applyPanelOpsAsync(
  WorkspaceController ws,
  List<PanelOp> rawOps,
) async {
  final m = ws.inside;
  if (m == null || m.isClosed || rawOps.isEmpty) {
    return (
      ok: true,
      error: '',
      created: const <Map<String, Object?>>[],
      normalized: const <String>[],
      warnings: const <String>[],
    );
  }
  final pt = m.point;
  final safePt = (pt.isFinite && pt > 0) ? pt : 1.0;
  final stageW = WorkspaceController.comp.width / safePt;
  final stageH = WorkspaceController.comp.height / safePt;
  final workspaceCwd =
      (ws.documentFolder != null && ws.documentFolder!.isNotEmpty)
      ? ws.documentFolder!
      : ownFolder();
  final allowedReadRoots = <String>[ownFolder(), shelvesFolder(), tempFolder];
  final expandedOps = <PanelOp>[];
  final svgErrors = <String>[];
  final svgWarnings = <String>[];
  for (var i = 0; i < rawOps.length; i++) {
    final o = rawOps[i];
    if (o.op == 'import_svg' || o.op == 'svg') {
      var source = o.svg.trim().isNotEmpty ? o.svg : o.word;
      String? resolvedSvgPath;
      if (o.file.trim().isNotEmpty) {
        resolvedSvgPath = resolveAgentWorkspacePath(
          o.file.trim(),
          workspaceCwd,
          allowedReadRoots,
        );
        if (resolvedSvgPath == null) {
          svgErrors.add(
            'ops[$i] import_svg: path "${o.file}" is outside allowed workspace folders',
          );
          continue;
        }
      }
      if (source.trim().isEmpty && resolvedSvgPath != null) {
        final diskText = readTextIfThere(resolvedSvgPath);
        if (diskText == null) {
          svgErrors.add('ops[$i] import_svg: file not found "${o.file}"');
          continue;
        }
        source = diskText;
      }
      if (source.trim().isEmpty) {
        svgErrors.add(
          'ops[$i] import_svg: provide inline `svg` markup or `file` path',
        );
        continue;
      }
      final baseDir = resolvedSvgPath != null && resolvedSvgPath.contains('/')
          ? resolvedSvgPath.substring(0, resolvedSvgPath.lastIndexOf('/'))
          : null;
      final compiled = compileSvgToPanelOps(
        source,
        stageWidth: stageW,
        stageHeight: stageH,
        defaultName: o.name.isNotEmpty ? o.name : 'SVG Graphic',
        defaultPlace: o.place,
        behindLayer: o.behindLayer,
        aboveLayer: o.aboveLayer,
        raiseBy: o.raiseBy,
        baseDir: baseDir,
        probeImageSize: (path) {
          final safeImg = resolveAgentWorkspacePath(
            path,
            baseDir ?? workspaceCwd,
            allowedReadRoots,
          );
          if (safeImg == null) return null;
          final head = readBytesAt(safeImg, 0, 65536);
          return head == null ? null : probeImageSizeFromBytes(head);
        },
      );
      svgErrors.addAll(compiled.errors.map((e) => 'ops[$i] $e'));
      svgWarnings.addAll(compiled.warnings);
      expandedOps.addAll(compiled.ops);
    } else {
      expandedOps.add(o);
    }
  }
  if (svgErrors.isNotEmpty) {
    return (
      ok: false,
      error:
          'SVG import failed (no changes applied):\n- ${svgErrors.join('\n- ')}',
      created: const <Map<String, Object?>>[],
      normalized: const <String>[],
      warnings: svgWarnings,
    );
  }
  final existingKinds = <int, String>{
    for (final l in ws.layers)
      l.id: () {
        final k = m.word(l.id, 'kind');
        return k.isNotEmpty ? k : l.kind.name;
      }(),
  };
  final checked = validateAndNormalizeOps(
    expandedOps,
    existingLayerKinds: existingKinds,
    resolveFont: (req) => resolveAgentFontFile(
      req,
      documentFolder: ws.documentFolder,
      preferredFont: ws.inks.titleFace,
    ),
    fileExists: fileExistsOnDisk,
  );
  // Enforce workspace path boundary and strict `later` allowlist AFTER normalization.
  final pathErrors = _validatePanelOpPaths(ws, checked.ops);
  final allErrors = [...checked.errors, ...pathErrors];
  if (allErrors.isNotEmpty) {
    return (
      ok: false,
      error:
          'Pre-flight validation failed (no changes applied):\n- ${allErrors.join('\n- ')}',
      created: const <Map<String, Object?>>[],
      normalized: checked.normalized,
      warnings: [...svgWarnings, ...checked.warnings],
    );
  }
  final ops = checked.ops;
  var grouped = false;
  Future<(int, String)>? lastAnswer;
  final tracked = <(Future<(int, String)>, String)>[];
  final created = <Map<String, Object?>>[];
  final existingLayerCount = ws.layers.length;

  // Register `m.answered(ticket)` immediately on issue: each engine ticket reports
  // its answer once, so calling `answered` later on an already-consumed ticket hangs.
  Future<(int, String)> track(int ticket, String label) {
    final fut = m
        .answered(ticket)
        .timeout(
          const Duration(seconds: 30),
          onTimeout: () => (0, 'Engine timed out waiting for $label'),
        );
    lastAnswer = fut;
    tracked.add((fut, label));
    return fut;
  }

  final pendingFx = <int, String>{};
  final stackIds = <int>[for (final l in ws.layers) l.id];

  bool engineAlive() => identical(ws.inside, m) && !m.isClosed;

  void sendSay(int layer, String name, String rawWord) {
    final word = normalizePanelColorWord(name, rawWord);
    if (name == 'fx') pendingFx[layer] = word;
    track(
      m.later('say', layer: layer, name: name, word: word),
      'say(layer:$layer, $name="$word")',
    );
  }

  void appendFx(int layer, List<String> files) {
    final cur =
        pendingFx[layer] ?? (layer >= 0 ? m.word(layer, 'fx').trim() : '');
    final joined = files.join(' ');
    sendSay(layer, 'fx', cur.isEmpty ? joined : '$cur $joined');
  }

  void ensureGroup() {
    if (!grouped) {
      m.later('together', number: 1);
      grouped = true;
    }
  }

  Future<(bool, String)> closeGroup() async {
    if (!grouped) return (true, '');
    grouped = false;
    final t = m.later('together', number: 0);
    final closeFut = m
        .answered(t)
        .timeout(
          const Duration(seconds: 30),
          onTimeout: () => (0, 'Engine timed out closing edit batch'),
        );
    lastAnswer = closeFut;
    final (code, why) = await closeFut;
    if (code != 0) return (true, why);
    for (final (fut, label) in tracked) {
      final (c, err) = await fut;
      if (c == 0) {
        final detail = err.trim().isNotEmpty ? err.trim() : why.trim();
        return (
          false,
          detail.isNotEmpty ? '$label: $detail' : '$label refused by engine',
        );
      }
    }
    return (false, why);
  }

  // C++ doc_raise is idempotent at stack ends, so just skip zero deltas.
  void maybeRaise(int layer, double delta) {
    if (!delta.isFinite || delta == 0) return;
    track(
      m.later('raise', layer: layer, number: delta),
      'raise(layer:$layer, $delta)',
    );
    final cur = stackIds.indexOf(layer);
    if (cur >= 0) {
      stackIds.removeAt(cur);
      final target = (cur - delta.round()).clamp(0, stackIds.length);
      stackIds.insert(target, layer);
    }
  }

  /// Resolves semantic stacking (`place: "back"|"front"`, `behind: <id>`,
  /// `above: <id>`, or numeric `raise`).
  void applyStacking(int layer, PanelOp o, {required bool newlyCreated}) {
    final total = existingLayerCount + created.length;
    if (o.place == 'back' || o.place == 'bottom' || o.place == 'behind') {
      // If the bottom-most existing layer is a full-frame opaque background
      // shape/image (e.g. a wallpaper gradient rect), place right ABOVE it so
      // backdrop typography sits behind the hero without being hidden behind
      // the wallpaper!
      final bgLayer = _bottomFullFrameBackground(ws);
      if (bgLayer != null && bgLayer != layer) {
        final idx = stackIds.indexOf(bgLayer);
        if (idx > 0 && newlyCreated) {
          maybeRaise(layer, -idx.toDouble());
          return;
        }
      }
      maybeRaise(layer, -(total + 16).toDouble());
      return;
    }
    if (o.place == 'front' || o.place == 'top') {
      maybeRaise(layer, (total + 16).toDouble());
      return;
    }
    if (o.behindLayer case final target? when target > 0) {
      final idx = stackIds.indexOf(target);
      if (idx >= 0) {
        if (newlyCreated) {
          final cur = stackIds.indexOf(layer);
          final steps = cur >= 0 ? (idx - cur) : (idx + 1);
          if (steps > 0) maybeRaise(layer, -steps.toDouble());
        } else {
          final cur = stackIds.indexOf(layer);
          if (cur >= 0 && cur < idx) {
            maybeRaise(layer, -(idx - cur).toDouble());
          } else if (cur > idx + 1) {
            maybeRaise(layer, (cur - idx - 1).toDouble());
          }
        }
        return;
      }
      maybeRaise(layer, -(total + 16).toDouble());
      return;
    }
    if (o.aboveLayer case final target? when target > 0) {
      final idx = stackIds.indexOf(target);
      if (idx >= 0) {
        if (newlyCreated) {
          final cur = stackIds.indexOf(layer);
          final steps = cur >= 0 ? (idx - 1 - cur) : idx;
          if (steps > 0) maybeRaise(layer, -steps.toDouble());
        } else {
          final cur = stackIds.indexOf(layer);
          if (cur > idx) {
            maybeRaise(layer, (cur - idx).toDouble());
          } else if (cur >= 0 && cur < idx - 1) {
            maybeRaise(layer, -(idx - 1 - cur).toDouble());
          }
        }
        return;
      }
    }
    if (o.raiseBy != null && o.raiseBy != 0) {
      maybeRaise(layer, o.raiseBy!);
    }
  }

  bool hasStacking(PanelOp o) =>
      o.place.isNotEmpty ||
      o.behindLayer != null ||
      o.aboveLayer != null ||
      (o.raiseBy != null && o.raiseBy != 0);

  void applyInlineProps(
    int layer,
    PanelOp o, {
    bool includeRaise = true,
    bool newlyCreated = false,
  }) {
    if (o.name.isNotEmpty && !o.sayMap.containsKey('name')) {
      sendSay(layer, 'name', o.name);
    }
    for (final e in o.sayMap.entries) {
      sendSay(layer, e.key, e.value);
    }
    for (final e in o.setMap.entries) {
      track(
        m.later('set', layer: layer, name: e.key, number: e.value),
        'set(layer:$layer, ${e.key}=${e.value})',
      );
    }
    for (final k in o.keys) {
      track(
        m.later(
          'key',
          layer: layer,
          name: k.name,
          word: '${k.at}',
          number: k.value,
        ),
        'key(layer:$layer, ${k.name}@${k.at}=${k.value})',
      );
    }
    for (final k in o.keys) {
      if (k.ease.isNotEmpty) {
        track(
          m.later(
            'easing',
            layer: layer,
            name: k.name,
            number: k.at,
            word: k.ease,
          ),
          'easing(layer:$layer, ${k.name}@${k.at}="${k.ease}")',
        );
      }
    }
    if (o.fxFiles.isNotEmpty) {
      appendFx(layer, o.fxFiles);
    }
    if (includeRaise && hasStacking(o)) {
      applyStacking(layer, o, newlyCreated: newlyCreated);
    }
  }

  Future<int?> createLayerOrGroup(PanelOp o, {int? parentId}) async {
    if (!engineAlive()) throw StateError('Project closed during batch');
    ensureGroup();
    if (o.op == 'group') {
      final (groupId, _) = await track(
        m.later('add', name: 'shape', word: 'null'),
        'add(group "${o.name}")',
      );
      if (!engineAlive()) throw StateError('Project closed during batch');
      if (groupId <= 0) return null;
      stackIds.insert(0, groupId);
      final label = o.sayMap['name'] ?? (o.name.isNotEmpty ? o.name : 'Group');
      created.add({'id': groupId, 'name': label, 'kind': 'group'});
      // Attach parent BEFORE applying inline props: C++ doc_parent rewrites
      // x/y/z/size relative to the new parent using cached values, which would
      // wipe coordinates set before parenting inside the same transaction.
      if (parentId != null && parentId > 0) {
        track(
          m.later(
            'set',
            layer: groupId,
            name: 'parent',
            number: parentId.toDouble(),
          ),
          'set(layer:$groupId, parent=$parentId)',
        );
      }
      // Create and parent inline children while the new group is still at
      // identity (0, 0, scale 1) so C++ doc_parent does not inverse-transform
      // child local coordinates against the group's offset/animated transform.
      for (final child in o.children) {
        await createLayerOrGroup(child, parentId: groupId);
      }
      applyInlineProps(groupId, o, includeRaise: false, newlyCreated: true);
      for (final existingId in o.layers) {
        if (existingId <= 0) continue;
        track(
          m.later(
            'set',
            layer: existingId,
            name: 'parent',
            number: groupId.toDouble(),
          ),
          'set(layer:$existingId, parent=$groupId)',
        );
      }
      // doc_raise moves the whole group + descendants together, so call it once
      // after children are attached.
      if (hasStacking(o) &&
          (existingLayerCount > 0 || created.length > o.children.length + 1)) {
        applyStacking(groupId, o, newlyCreated: true);
      }
      return groupId;
    }

    if (o.kind.isEmpty && o.file.isEmpty) return null;
    final addFut = track(
      m.later('add', name: o.kind, word: o.file),
      'add(${o.kind}:${o.file})',
    );
    final hasExtra =
        parentId != null ||
        o.name.isNotEmpty ||
        o.sayMap.isNotEmpty ||
        o.setMap.isNotEmpty ||
        o.keys.isNotEmpty ||
        o.fxFiles.isNotEmpty ||
        hasStacking(o) ||
        o.children.isNotEmpty;
    final (newId, _) = await addFut;
    if (!engineAlive()) throw StateError('Project closed during batch');
    if (newId <= 0) return null;
    stackIds.insert(0, newId);
    final label = o.sayMap['name'] ?? (o.name.isNotEmpty ? o.name : o.kind);
    created.add({'id': newId, 'name': label, 'kind': o.kind});
    if (hasExtra) {
      // Attach parent BEFORE applying inline props so doc_parent does not
      // overwrite the child's x/y/z/size/keys inside the same undo group.
      if (parentId != null && parentId > 0) {
        track(
          m.later(
            'set',
            layer: newId,
            name: 'parent',
            number: parentId.toDouble(),
          ),
          'set(layer:$newId, parent=$parentId)',
        );
      }
      applyInlineProps(
        newId,
        o,
        includeRaise: o.children.isEmpty,
        newlyCreated: true,
      );
      for (final child in o.children) {
        await createLayerOrGroup(child, parentId: newId);
      }
      if (o.children.isNotEmpty &&
          hasStacking(o) &&
          (existingLayerCount > 0 || created.length > o.children.length + 1)) {
        applyStacking(newId, o, newlyCreated: true);
      }
    }
    return newId;
  }

  var ok = true;
  var why = '';
  try {
    for (final o in ops) {
      if (!engineAlive()) throw StateError('Project closed during batch');
      final isStandaloneUndo =
          o.op == 'undo' ||
          o.op == 'redo' ||
          o.op == 'jump_history' ||
          (o.op == 'later' &&
              (o.name == 'undo' ||
                  o.name == 'redo' ||
                  o.name == 'jump_history'));
      if (isStandaloneUndo) {
        final (closedOk, closedWhy) = await closeGroup();
        if (!engineAlive()) throw StateError('Project closed during batch');
        if (!closedOk) {
          ok = false;
          why = closedWhy;
          break;
        }
        final call = o.op == 'later' ? o.name : o.op;
        final (code, err) = await track(
          call == 'jump_history'
              ? m.later('jump_history', number: o.value ?? o.at ?? 0)
              : m.later(call),
          call,
        );
        if (code == 0) {
          ok = false;
          why = err;
          break;
        }
        continue;
      }
      if (_dispatchCommonDocOp(
        m,
        op: o.op,
        layer: o.layer,
        name: o.name,
        word: o.word,
        file: o.file,
        ease: o.ease,
        mode: o.mode,
        value: o.value,
        at: o.at,
        x: o.x,
        y: o.y,
        fxFiles: o.fxFiles,
        ensureGroup: ensureGroup,
        onTicket: track,
        appendFx: appendFx,
      )) {
        continue;
      }
      switch (o.op) {
        case 'group':
        case 'add':
          await createLayerOrGroup(o);
        case 'update':
          ensureGroup();
          applyInlineProps(o.layer, o);
        case 'set':
          if (o.name.isNotEmpty && (o.value != null || o.word.isNotEmpty)) {
            ensureGroup();
            if (o.value == null && o.word.isNotEmpty) {
              sendSay(o.layer, o.name, o.word);
            } else {
              track(
                m.later(
                  'set',
                  layer: o.layer,
                  name: o.name,
                  number: o.value ?? 0,
                  word: normalizePanelColorWord(o.name, o.word),
                ),
                'set(layer:${o.layer}, ${o.name}=${o.value})',
              );
            }
          } else if (o.setMap.isNotEmpty || o.sayMap.isNotEmpty) {
            ensureGroup();
            applyInlineProps(o.layer, o);
          }
        case 'say':
          if (o.name.isNotEmpty) {
            ensureGroup();
            sendSay(o.layer, o.name, o.word);
          } else if (o.sayMap.isNotEmpty) {
            ensureGroup();
            applyInlineProps(o.layer, o);
          }
        case 'relate':
          final rawScript = o.file.isNotEmpty
              ? o.file
              : (o.word.isNotEmpty ? o.word : (o.sayMap['script'] ?? ''));
          if (rawScript.isNotEmpty && o.layers.isNotEmpty) {
            ensureGroup();
            final scriptPath = _resolveRelationScript(m.relations, rawScript);
            final label = _relationLabel(
              o.sayMap['name'] ?? o.name,
              scriptPath,
            );
            final (relId, _) = await track(
              m.later('add', name: 'behaviour', word: 'relate'),
              'relate(add "$label")',
            );
            if (relId > 0) {
              created.add({'id': relId, 'name': label, 'kind': 'behaviour'});
              sendSay(relId, 'script', scriptPath);
              sendSay(relId, 'name', label);
              final strength = o.value ?? o.setMap['strength'] ?? 1.0;
              track(
                m.later(
                  'set',
                  layer: relId,
                  name: 'strength',
                  number: strength,
                ),
                'set(layer:$relId, strength=$strength)',
              );
              track(
                m.later('relate', layer: relId, word: o.layers.join(' ')),
                'relate(layer:$relId, members="${o.layers.join(' ')}")',
              );
              for (final e in o.sayMap.entries) {
                if (e.key == 'script' || e.key == 'name') continue;
                sendSay(relId, e.key, e.value);
              }
              for (final e in o.setMap.entries) {
                if (e.key == 'strength') continue;
                track(
                  m.later('set', layer: relId, name: e.key, number: e.value),
                  'set(layer:$relId, ${e.key}=${e.value})',
                );
              }
              for (final k in o.keys) {
                track(
                  m.later(
                    'key',
                    layer: relId,
                    name: k.name,
                    word: '${k.at}',
                    number: k.value,
                  ),
                  'key(layer:$relId, ${k.name}@${k.at}=${k.value})',
                );
              }
              if (o.layer > 0) {
                track(
                  m.later('lead', layer: relId, number: o.layer.toDouble()),
                  'lead(layer:$relId, leader=${o.layer})',
                );
              }
            }
          }
      }
    }
    if (ok && grouped) {
      final (closedOk, closedWhy) = await closeGroup();
      ok = closedOk;
      why = closedWhy;
    } else if (ok && lastAnswer != null) {
      final (code, err) = await lastAnswer!;
      ok = code != 0;
      why = err;
    }
  } catch (e) {
    if (grouped) {
      grouped = false;
      if (!m.isClosed) m.later('together', number: -1);
    }
    return (
      ok: false,
      error: '$e',
      created: const <Map<String, Object?>>[],
      normalized: checked.normalized,
      warnings: checked.warnings,
    );
  }
  if (engineAlive()) {
    for (final o in ops) {
      _applyUiOp(
        ws,
        m,
        op: o.op,
        layers: o.layers,
        at: o.at,
        value: o.value,
        file: o.file,
        name: o.name,
        word: o.word,
      );
    }
    // Always reread even on rollback so stale pre-rollback layer IDs never linger.
    ws.reread();
  }
  return (
    ok: ok,
    error: why,
    created: ok ? created : const <Map<String, Object?>>[],
    normalized: checked.normalized,
    warnings: checked.warnings,
  );
}
