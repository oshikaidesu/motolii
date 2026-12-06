// Engine bridge for JS custom panels: lists panels, evaluates QuickJS render/action,
// and applies returned document ops in one undo step.
// 詳細: docs/design/custom_panels.md
import 'dart:convert';

import 'package:motolii/bridge/motolii.dart' show Motolii;
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/bridge/motolii_moment.dart';
import 'package:motolii/bridge/motolii_shelves.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/inspector/card_actions.dart' show CardCustomUi;
import 'package:motolii/storage/agent/agent_files.dart'
    show resolveAgentWorkspacePath;
import 'package:motolii/storage/host_platform.dart'
    show systemFontFolders, tempFolder;
import 'package:motolii/storage/panel_presets_file.dart';
import 'package:motolii/storage/shelf/shelf_disk.dart'
    show makeFolder, writeText;
import 'package:motolii/storage/shelf/shelf_meta.dart' show clearShelfMetaCache;
import 'package:motolii/widgets/custom_ui/panel_node.dart'
    show
        PanelDescriptor,
        PanelOp,
        panelThemeHexMap,
        panelToneColor,
        parsePanelList;
import 'package:motolii/workspace/state/stage/art_scene.dart' show ArtGeometry;
import 'package:motolii/workspace/state/document/engine_access.dart'
    show ownFolder, shelvesFolder;
import 'package:motolii/workspace/state/inspector/card_guidance.dart'
    show clearCardGuidanceCache;
import 'package:motolii/workspace/state/layers/layer_edits.dart'
    show groupBegin, groupEnd;
import 'package:motolii/workspace/state/mcp/motolii_ops_schema.dart'
    show normalizePropWord;
import 'package:motolii/workspace/state/window/pane.dart';
import 'package:motolii/workspace/state/tiles/effect_code_cards.dart'
    show clearEffectCodeCardsCache, codeOfCard, codeSource;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:flutter/widgets.dart' show SizedBox, Widget;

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
final _cardUiWarmQueue = <String>[];
bool _cardUiWarming = false;

/// Clears cached `.ui.js` detection results (called when packs are imported or folders reload).
void clearCustomCardUiCache() {
  _cardUiCache.clear();
  _cardUiWarmQueue.clear();
  _cardUiWarming = false;
  _cardUiCacheOwner = null;
}

/// True when [effectPath] has a sidecar `<stem>.ui.js` or co-located `renderCard(ctx)`.
/// Bulk shelf builds must never block the UI thread reading 1,400+ files synchronously;
/// unknown entries return false on the first pass and warm asynchronously in small chunks.
bool hasCustomCardUi(WorkspaceController ws, String effectPath) {
  final m = ws.inside;
  if (effectPath.isEmpty || m == null || m.isClosed) return false;
  if (!identical(_cardUiCacheOwner, m)) {
    _cardUiCache.clear();
    _cardUiWarmQueue.clear();
    _cardUiWarming = false;
    _cardUiCacheOwner = m;
  }
  if (_cardUiCache[effectPath] case final cached?) return cached;
  // Fast synchronous check only for explicit .vism bundles/manifests (rare, <1ms);
  // defer the 1,400+ regular shaders/scripts to chunked micro-batches so focusing Effects never freezes.
  if (effectPath.endsWith('.vism') || effectPath.endsWith('/vism.json')) {
    final hit = m.cardUiFile(effectPath).isNotEmpty;
    _cardUiCache[effectPath] = hit;
    return hit;
  }
  _cardUiCache[effectPath] = false;
  _cardUiWarmQueue.add(effectPath);
  if (!_cardUiWarming) {
    _cardUiWarming = true;
    _pumpCardUiWarm(m);
  }
  return false;
}

void _pumpCardUiWarm(Motolii m) {
  Future<void>.delayed(const Duration(milliseconds: 16), () {
    if (!identical(_cardUiCacheOwner, m) || m.isClosed) {
      _cardUiWarming = false;
      return;
    }
    var n = 0;
    while (n < 32 && _cardUiWarmQueue.isNotEmpty) {
      final path = _cardUiWarmQueue.removeLast();
      _cardUiCache[path] = m.cardUiFile(path).isNotEmpty;
      n++;
    }
    if (_cardUiWarmQueue.isNotEmpty) {
      _pumpCardUiWarm(m);
    } else {
      _cardUiWarming = false;
    }
  });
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
      applyPanelPresetOps(presetBucket, ops);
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

/// Registered by the workspace shell so `workspace/state` never imports `workspace/tool_panel`.
Widget Function(PanelDescriptor desc)? customPanelBodyBuilder;

/// Builds a catalog [Pane] for a Vism custom panel descriptor.
Pane customPanelPane(PanelDescriptor desc) => Pane(
  desc.name,
  null,
  () => customPanelBodyBuilder?.call(desc) ?? const SizedBox.shrink(),
  at: PaneStrip.catalog,
  tone: panelToneColor(desc.tone),
  acts: desc.acts,
);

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
  ws.openDockTab(customPanelPane(hit));
  return hit.name;
}

/// Strips leading `#` (and normalizes CSS color names / 3-digit hex) on color
/// properties via the canonical schema helper so scripts/agents match the engine's
/// bare `rrggbb` format without rolling back an undo group.
String normalizePanelColorWord(String name, String word) =>
    normalizePropWord(name, word);

String resolveRelationScript(List<(String, String)> relations, String raw) {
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

/// Canonical display label for a relation layer: uses explicit [name] when set,
/// otherwise maps `Group.js` to `'Move in'` or capitalizes the script stem.
String relationLabel(String name, String scriptPath) {
  if (name.trim().isNotEmpty) return name.trim();
  if (scriptPath.endsWith('Group.js')) return 'Move in';
  final base = scriptPath.split('/').last;
  final stem = base.endsWith('.js') ? base.substring(0, base.length - 3) : base;
  if (stem.isEmpty) return 'Relation';
  return stem[0].toUpperCase() + stem.substring(1);
}

/// Non-document panel ops executed on UI/workspace state rather than engine transactions.
const panelNonDocOps = {
  'select',
  'time',
  'play',
  'open_panel',
  'reload_shelves',
  'preset_save',
  'preset_delete',
};

/// True when [o] is an engine history command that cannot run inside `together`.
bool isStandaloneUndoOp(PanelOp o) =>
    o.op == 'undo' ||
    o.op == 'redo' ||
    o.op == 'jump_history' ||
    (o.op == 'later' &&
        (o.name == 'undo' || o.name == 'redo' || o.name == 'jump_history'));

/// Persists `preset_save` / `preset_delete` ops into [bucket] and returns true when changed.
bool applyPanelPresetOps(
  String bucket,
  List<PanelOp> ops, {
  Map<String, Object?>? base,
}) {
  Map<String, Object?>? next;
  for (final o in ops) {
    if (o.op == 'preset_save' && o.name.isNotEmpty) {
      next ??= Map<String, Object?>.of(base ?? readPanelPresets(bucket));
      try {
        next[o.name] = jsonDecode(o.word);
      } catch (_) {
        next[o.name] = o.word;
      }
    } else if (o.op == 'preset_delete' && o.name.isNotEmpty) {
      next ??= Map<String, Object?>.of(base ?? readPanelPresets(bucket));
      next.remove(o.name);
    }
  }
  if (next == null) return false;
  writePanelPresets(bucket, next);
  return true;
}

/// Applies non-document UI ops (`select`, `time`, `play`, `reload_shelves`,
/// `open_panel`) shared by sync and async panel op batches.
void applyPanelUiOps(WorkspaceController ws, Motolii m, Iterable<PanelOp> ops) {
  for (final o in ops) {
    switch (o.op) {
      case 'select':
        final ids = o.layers.toSet();
        if (ids.isEmpty) {
          ws.select(null);
        } else if (ids.length == 1) {
          ws.select(ids.first);
        } else {
          ws.select(ids.last);
          ws.pickMany(ids, lead: ids.last);
        }
      case 'time' when o.at != null && o.at!.isFinite:
        ws.frame = (o.at! * WorkspaceController.fps).round();
      case 'play':
        ws.playing = (o.value ?? 1) > 0.5;
      case 'reload_shelves':
        invalidateShelfCaches(m);
        ws.reread();
      case 'open_panel':
        openVismPanelInDock(
          ws,
          path: o.file.isNotEmpty ? o.file : null,
          name: o.name.isNotEmpty
              ? o.name
              : (o.word.isNotEmpty ? o.word : null),
        );
    }
  }
}

/// Shared low-level engine op emitter (fx list accumulation + single-call doc ops)
/// used by both [applyCustomPanelOps] and [applyPanelOpsAsync].
final class PanelOpEmitter {
  PanelOpEmitter(this.m, {required this.ensureGroup, required this.onTicket});

  final Motolii m;
  final void Function() ensureGroup;
  final void Function(int ticket, String label) onTicket;
  final _pendingFx = <int, String>{};

  void sendSay(int layer, String name, String rawWord) {
    final word = normalizePropWord(name, rawWord);
    if (name == 'fx') _pendingFx[layer] = word;
    onTicket(
      m.later('say', layer: layer, name: name, word: word),
      'say(layer:$layer, $name="$word")',
    );
  }

  void appendFx(int layer, List<String> files) {
    final cur =
        _pendingFx[layer] ?? (layer >= 0 ? m.word(layer, 'fx').trim() : '');
    final joined = files.join(' ');
    sendSay(layer, 'fx', cur.isEmpty ? joined : '$cur $joined');
  }

  /// Dispatches single-call document ops shared between sync and async batches.
  bool dispatchCommon(PanelOp o) {
    switch (o.op) {
      case 'raise':
        if (o.layer != 0 && o.value != null && o.value != 0) {
          ensureGroup();
          onTicket(
            m.later('raise', layer: o.layer, number: o.value!),
            'raise(layer:${o.layer}, ${o.value})',
          );
        }
        return true;
      case 'key':
        if (o.name.isNotEmpty && o.at != null && o.value != null) {
          ensureGroup();
          onTicket(
            m.later(
              'key',
              layer: o.layer,
              name: o.name,
              word: '${o.at}',
              number: o.value!,
            ),
            'key(layer:${o.layer}, ${o.name}@${o.at}=${o.value})',
          );
          if (o.ease.isNotEmpty) {
            onTicket(
              m.later(
                'easing',
                layer: o.layer,
                name: o.name,
                number: o.at!,
                word: o.ease,
              ),
              'easing(layer:${o.layer}, ${o.name}@${o.at}="${o.ease}")',
            );
          }
        }
        return true;
      case 'create':
        final recipe = o.word.isNotEmpty ? o.word : o.name;
        if (recipe.isNotEmpty) {
          ensureGroup();
          onTicket(m.later('create', word: recipe), 'create("$recipe")');
        }
        return true;
      case 'psd':
        if (o.file.isNotEmpty) {
          ensureGroup();
          onTicket(m.later('psd', word: o.file), 'psd("${o.file}")');
        }
        return true;
      case 'pivot':
        if (o.layer != 0) {
          ensureGroup();
          onTicket(
            m.later(
              'pivot',
              layer: o.layer,
              word: '${o.x ?? 0.0} ${o.y ?? 0.0}',
            ),
            'pivot(layer:${o.layer})',
          );
        }
        return true;
      case 'explode':
        if (o.layer > 0) {
          ensureGroup();
          onTicket(
            m.later(
              'text_explode',
              layer: o.layer,
              word: o.mode.isEmpty ? 'letters' : o.mode,
            ),
            'explode(layer:${o.layer})',
          );
        }
        return true;
      case 'outline':
        if (o.layer > 0) {
          ensureGroup();
          onTicket(
            m.later('outline', layer: o.layer),
            'outline(layer:${o.layer})',
          );
        }
        return true;
      case 'unkey':
        if (o.name.isNotEmpty && o.at != null) {
          ensureGroup();
          onTicket(
            m.later('unkey', layer: o.layer, name: o.name, number: o.at!),
            'unkey(layer:${o.layer}, ${o.name}@${o.at})',
          );
        }
        return true;
      case 'duplicate':
        if (o.layer > 0) {
          ensureGroup();
          onTicket(
            m.later('duplicate', layer: o.layer),
            'duplicate(layer:${o.layer})',
          );
        }
        return true;
      case 'mark':
        if (o.at != null) {
          ensureGroup();
          onTicket(
            m.later(
              'mark',
              number: o.at!,
              word: o.word.isNotEmpty ? o.word : o.name,
            ),
            'mark(${o.at})',
          );
        }
        return true;
      case 'unmark':
        if (o.at != null) {
          ensureGroup();
          onTicket(m.later('unmark', number: o.at!), 'unmark(${o.at})');
        }
        return true;
      case 'remove':
        if (o.layer > 0) {
          ensureGroup();
          onTicket(
            m.later('remove', layer: o.layer),
            'remove(layer:${o.layer})',
          );
        }
        return true;
      case 'fx':
        final files = o.fxFiles.isNotEmpty
            ? o.fxFiles
            : [if (o.file.isNotEmpty) o.file];
        if (files.isNotEmpty) {
          ensureGroup();
          appendFx(o.layer, files);
        }
        return true;
      case 'later':
        if (o.name.isNotEmpty) {
          ensureGroup();
          onTicket(
            m.later(
              o.name,
              layer: o.layer,
              name: o.mode,
              word: o.word.isNotEmpty ? o.word : o.file,
              number: o.value ?? o.at ?? 0,
            ),
            'later(${o.name})',
          );
        }
        return true;
      default:
        return false;
    }
  }
}

/// Validates every filesystem path and raw `later` command in [ops] against
/// workspace read/write boundaries using a strict allowlist.
List<String> validatePanelOpPaths(WorkspaceController ws, List<PanelOp> ops) {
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
    if (RegExp(r'[\t\n\r\x0B\x0C]').hasMatch(raw)) {
      pathErrors.add(
        '$label: control whitespace is not permitted in effect/script lists',
      );
      return;
    }
    for (final entry in WorkspaceController.fxFiles(raw)) {
      checkPath(label, entry, requirePathLike: true);
    }
  }

  const fileAddKinds = {
    'image',
    'picture',
    'video',
    'film',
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
  final fontRoots = <String>[...allowedReadRoots, ...systemFontFolders];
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
      } else {
        checkPath('$prefix add($effectiveKind)', o.file, requirePathLike: true);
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
          } else if (addKind.isEmpty ||
              (fileAddKinds.contains(addKind) && addKind != 'behaviour')) {
            checkPath('$prefix later(add:$addKind)', payload);
          } else {
            checkPath(
              '$prefix later(add:$addKind)',
              payload,
              requirePathLike: true,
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

/// Dispatches ops returned by an interactive Vism dock panel (`JsPanelTool`) through
/// [WorkspaceController.live] for zero-SQLite scrubbing, multi-selection propagation,
/// single-step undo, and Escape cancel.
void applyCustomPanelLiveAction(
  WorkspaceController ws,
  List<PanelOp> ops, {
  required bool live,
}) {
  final m = ws.inside;
  if (m == null) return;
  if (validatePanelOpPaths(ws, ops).isNotEmpty) return;
  final docOps = [
    for (final o in ops)
      if (!panelNonDocOps.contains(o.op)) o,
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
    applyPanelUiOps(ws, m, ops);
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
          ws.live.updateWord(o.name, normalizePropWord(o.name, o.word));
        } else {
          ws.live.update(o.name, o.value!);
        }
      }
    } else if (ws.live.isCarry && ws.live.carriedLayer == target) {
      for (final o in docOps) {
        if (o.op == 'say' || (o.op == 'set' && o.value == null)) {
          ws.live.updateWord(o.name, normalizePropWord(o.name, o.word));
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
          if (!panelNonDocOps.contains(o.op) && o.layer <= 0 && target > 0)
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
    applyPanelUiOps(ws, m, ops.where((o) => panelNonDocOps.contains(o.op)));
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
  final pathErrors = validatePanelOpPaths(ws, ops);
  if (pathErrors.isNotEmpty) {
    onDone?.call(
      false,
      'Blocked unsafe panel op:\n- ${pathErrors.join('\n- ')}',
    );
    return;
  }
  final docOps = ops.where((o) => !panelNonDocOps.contains(o.op)).toList();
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

  final emit = PanelOpEmitter(
    m,
    ensureGroup: ensureGroup,
    onTicket: (t, _) => lastTicket = t,
  );

  try {
    for (final o in docOps) {
      if (isStandaloneUndoOp(o)) {
        // Engine undo/redo/history jumps cannot execute inside an open `together` transaction.
        closeGroup();
        final call = o.op == 'later' ? o.name : o.op;
        lastTicket = call == 'jump_history'
            ? m.later('jump_history', number: o.value ?? o.at ?? 0)
            : m.later(call);
        continue;
      }
      if (emit.dispatchCommon(o)) continue;
      switch (o.op) {
        case 'set':
          if (o.name.isNotEmpty && (o.value != null || o.word.isNotEmpty)) {
            ensureGroup();
            if (o.value == null && o.word.isNotEmpty) {
              emit.sendSay(o.layer, o.name, o.word);
            } else {
              lastTicket = m.later(
                'set',
                layer: o.layer,
                name: o.name,
                number: o.value ?? 0,
                word: normalizePropWord(o.name, o.word),
              );
            }
          }
        case 'say':
          if (o.name.isNotEmpty) {
            ensureGroup();
            emit.sendSay(o.layer, o.name, o.word);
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
            final scriptPath = resolveRelationScript(m.relations, rawScript);
            final label = relationLabel(o.name, scriptPath);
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
  applyPanelUiOps(ws, m, ops);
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
