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
    show fileExistsOnDisk, resolveAgentFontFile;
import 'package:motolii/storage/panel_presets_file.dart';
import 'package:motolii/storage/shelf/shelf_disk.dart'
    show makeFolder, readBytesAt, readTextIfThere, writeText;
import 'package:motolii/storage/shelf/shelf_meta.dart' show clearShelfMetaCache;
import 'package:motolii/widgets/custom_ui/panel_node.dart'
    show PanelOp, panelThemeHexMap, panelToneColor, parsePanelList;
import 'package:motolii/workspace/state/art_scene.dart' show ArtGeometry;
import 'package:motolii/workspace/state/layers/layer_edits.dart'
    show groupBegin, groupEnd;
import 'package:motolii/workspace/state/mcp/motolii_ops_schema.dart'
    show validateAndNormalizeOps;
import 'package:motolii/workspace/state/svg_import/svg_to_motolii_ops.dart'
    show compileSvgToPanelOps, probeImageSizeFromBytes;
import 'package:motolii/workspace/state/pane.dart';
import 'package:motolii/workspace/state/tiles/effect_code_cards.dart'
    show codeOfCard, codeSource;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/tool_panel/custom_panel/js_panel_tool.dart'
    show JsPanelTool;

/// One document mutation produced by a custom panel's `onAction` or an ACP agent.
typedef PanelDocOp = ({
  String op,
  int layer,
  String name,
  String word,
  String kind,
  String file,
  String ease,
  String mode,
  double? value,
  double? at,
  double? x,
  double? y,
  List<int> layers,
});

PanelDocOp panelDocOpOf(PanelOp o) => (
  op: o.op,
  layer: o.layer,
  name: o.name,
  word: o.word,
  kind: o.kind,
  file: o.file,
  ease: o.ease,
  mode: o.mode,
  value: o.value,
  at: o.at,
  x: o.x,
  y: o.y,
  layers: o.layers,
);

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

/// Builds the JSON context object passed to `render(ctx)` and `onAction(action, ctx)`.
String customPanelCtxJson(
  WorkspaceController ws,
  Map<String, Object?> state, {
  Map<String, Object?> presets = const {},
}) {
  final m = ws.inside;
  final fps = WorkspaceController.fps;
  final at = m?.now ?? (ws.frame / (fps > 0 ? fps : 60.0));
  final selected = ws.many.isNotEmpty ? ws.many.toList() : [?ws.selected];
  final selSet = selected.toSet();
  final hasMomentNow =
      m != null && (m.timeLayout.isNotEmpty || m.momentSnapshot['now'] != null);
  double liveNum(int layer, String name, double fallback) {
    if (m == null) return fallback;
    if (ws.live.isCarry && hasMomentNow) {
      if (m.shows(layer, name, at) case (final v, _)) return v;
    }
    return m.valueOrShown(layer, name, at) ?? fallback;
  }

  final pt = m?.point ?? 1.0;
  final compW = ArtGeometry.comp.width;
  final compH = ArtGeometry.comp.height;
  final stageW = pt > 0 ? compW / pt : compW;
  final stageH = pt > 0 ? compH / pt : compH;
  double round3(double v) => double.parse(v.toStringAsFixed(3));
  final layers = [
    for (final l in ws.layers)
      () {
        final b = m?.bounds(l.id);
        final shapeWord = m?.word(l.id, 'shape') ?? '';
        final hasBox =
            b != null && b.length >= 4 && pt > 0 && shapeWord != 'null';
        final wStage = hasBox ? b[2] / pt : 0.0;
        final hStage = hasBox ? b[3] / pt : 0.0;
        final cxStage = hasBox ? (b[0] - compW / 2) / pt : 0.0;
        final cyStage = hasBox ? (compH / 2 - b[1]) / pt : 0.0;
        final pxX = hasBox ? (b[0] - b[2] / 2).round() : 0;
        final pxY = hasBox ? (b[1] - b[3] / 2).round() : 0;
        final pxW = hasBox ? b[2].round() : 0;
        final pxH = hasBox ? b[3].round() : 0;
        final engineKind = m?.word(l.id, 'kind') ?? '';
        return {
          'id': l.id,
          'name': l.name,
          'kind': engineKind.isNotEmpty ? engineKind : l.kind.name,
          'shape': shapeWord,
          'selected': selSet.contains(l.id),
          'parent': m?.parentOf(l.id) ?? 0,
          'order': m?.value(l.id, 'order', 0) ?? 0.0,
          'visible': (m?.valueOrShown(l.id, 'visible', at) ?? 1.0) > 0.5,
          'clip': (m?.valueOrShown(l.id, 'clip', at) ?? 0.0) > 0.5,
          'script': m?.word(l.id, 'script') ?? '',
          'fx': m?.word(l.id, 'fx') ?? '',
          'audio_fx': m?.word(l.id, 'audio_fx') ?? '',
          'data_file': m?.word(l.id, 'data_file') ?? '',
          'data_row': m?.valueOrShown(l.id, 'data_row', at) ?? 0.0,
          'keys': [
            for (final f in l.keys)
              double.parse((f / (fps > 0 ? fps : 60.0)).toStringAsFixed(3)),
          ],
          'animated': [for (final lane in l.lanes) lane.name],
          'start': m?.valueOrShown(l.id, 'start', 0) ?? 0.0,
          'duration': m?.valueOrShown(l.id, 'duration', 0) ?? -1.0,
          'x': liveNum(l.id, 'x', 0.0),
          'y': liveNum(l.id, 'y', 0.0),
          'z': liveNum(l.id, 'z', 0.0),
          'rotate': liveNum(l.id, 'rotate', 0.0),
          'rotate_x': m?.valueOrShown(l.id, 'rotate_x', at) ?? 0.0,
          'rotate_y': m?.valueOrShown(l.id, 'rotate_y', at) ?? 0.0,
          'scale_x': liveNum(l.id, 'scale_x', 1.0),
          'scale_y': liveNum(l.id, 'scale_y', 1.0),
          'scale_z': m?.valueOrShown(l.id, 'scale_z', at) ?? 1.0,
          'anchor_x': m?.valueOrShown(l.id, 'anchor_x', at) ?? 0.0,
          'anchor_y': m?.valueOrShown(l.id, 'anchor_y', at) ?? 0.0,
          'anchor_z': m?.valueOrShown(l.id, 'anchor_z', at) ?? 0.0,
          'opacity': liveNum(l.id, 'opacity', 1.0),
          'fill': m?.word(l.id, 'fill') ?? '',
          'text': m?.word(l.id, 'text') ?? '',
          'split': m?.word(l.id, 'split') ?? '',
          'space': m?.word(l.id, 'space') ?? '',
          'font': m?.word(l.id, 'file') ?? '',
          'size': m?.valueOrShown(l.id, 'size', at) ?? 1.0,
          'width': round3(wStage),
          'height': round3(hStage),
          if (hasBox)
            'rect': {
              'left': round3(cxStage - wStage / 2),
              'right': round3(cxStage + wStage / 2),
              'bottom': round3(cyStage - hStage / 2),
              'top': round3(cyStage + hStage / 2),
            },
          if (hasBox)
            'pxRect': {
              'x': pxX,
              'y': pxY,
              'w': pxW,
              'h': pxH,
              'right': pxX + pxW,
              'bottom': pxY + pxH,
            },
        };
      }(),
  ];
  return jsonEncode({
    'time': at,
    'frame': ws.frame,
    'fps': fps,
    'duration': WorkspaceController.duration,
    'bpm': m?.value(0, 'bpm', 0) ?? 0.0,
    'marks': [
      for (final (markAt, name) in m?.marks ?? const <(double, String)>[])
        {'time': markAt, 'name': name},
    ],
    'comp': {
      'width': compW,
      'height': compH,
      'point': round3(pt),
      'stageWidth': round3(stageW),
      'stageHeight': round3(stageH),
      'left': round3(-stageW / 2),
      'right': round3(stageW / 2),
      'bottom': round3(-stageH / 2),
      'top': round3(stageH / 2),
      'safeLeft': round3(-stageW * 0.45),
      'safeRight': round3(stageW * 0.45),
      'safeBottom': round3(-stageH * 0.45),
      'safeTop': round3(stageH * 0.45),
      'fullFrameImageScale': round3(stageH),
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

/// Clears cached `.ui.js` detection results (called when packs are imported or folders reload).
void clearCustomCardUiCache() => _cardUiCache.clear();

/// True when [effectPath] has a sidecar `<stem>.ui.js` or co-located `renderCard(ctx)`.
bool hasCustomCardUi(WorkspaceController ws, String effectPath) {
  if (effectPath.isEmpty || ws.inside == null) return false;
  return _cardUiCache.putIfAbsent(
    effectPath,
    () => ws.inside!.cardUiFile(effectPath).isNotEmpty,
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
  Map<String, Object?> layerMap(int id) {
    final fps = WorkspaceController.fps;
    final at = ws.frame / (fps > 0 ? fps : 60.0);
    final pt = m.point;
    final b = m.bounds(id);
    final l = ws.layers.where((e) => e.id == id).firstOrNull;
    return {
      'id': id,
      'name': l?.name ?? m.word(id, 'name'),
      'kind': l?.kind.name ?? m.word(id, 'kind'),
      'parent': m.parentOf(id),
      'order': m.value(id, 'order', 0) ?? 0.0,
      'visible': (m.value(id, 'visible', at) ?? 1.0) > 0.5,
      'clip': (m.value(id, 'clip', at) ?? 0.0) > 0.5,
      'fx': m.word(id, 'fx'),
      'start': m.value(id, 'start', 0) ?? 0.0,
      'duration': m.value(id, 'duration', 0) ?? -1.0,
      'x': m.value(id, 'x', at) ?? 0.0,
      'y': m.value(id, 'y', at) ?? 0.0,
      'z': m.value(id, 'z', at) ?? 0.0,
      'rotate': m.value(id, 'rotate', at) ?? 0.0,
      'scale_x': m.value(id, 'scale_x', at) ?? 1.0,
      'scale_y': m.value(id, 'scale_y', at) ?? 1.0,
      'opacity': m.value(id, 'opacity', at) ?? 1.0,
      'fill': m.word(id, 'fill'),
      'text': m.word(id, 'text'),
      'split': m.word(id, 'split'),
      'space': m.word(id, 'space'),
      'size': m.value(id, 'size', at) ?? 1.0,
      'width': b != null && b.length >= 4 && pt > 0 ? b[2] / pt : 0.0,
      'height': b != null && b.length >= 4 && pt > 0 ? b[3] / pt : 0.0,
    };
  }

  return (
    uiFile: uiFile,
    render: (ctxJson) => m.cardUiRender(uiFile, ctxJson),
    action: (actionJson, ctxJson) =>
        m.cardUiAction(uiFile, actionJson, ctxJson),
    liveSignal: () {
      final fps = WorkspaceController.fps > 0
          ? WorkspaceController.fps.toDouble()
          : 60.0;
      final at = ws.frame / fps;
      return (
        time: at,
        fps: fps,
        audio: m.soundSpectrum(at),
        waveform: _waveformFor(ws, at),
        strikes: [for (final f in ws.strikes) f / fps],
      );
    },
    contextExtra: () => {
      'layer': layerMap(thing),
      'layers': [for (final l in ws.layers) layerMap(l.id)],
      'duration': WorkspaceController.duration,
      'bpm': m.value(0, 'bpm', 0) ?? 0.0,
      'marks': [
        for (final (at, name) in m.marks) {'time': at, 'name': name},
      ],
      'presets': readPanelPresets(presetBucket),
      'comp': {
        'width': ArtGeometry.comp.width,
        'height': ArtGeometry.comp.height,
        'point': m.point,
      },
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
        applyCustomPanelOps(ws, [for (final o in ops) panelDocOpOf(o)]);
      }
    },
  );
}

/// Clears shelf and custom-card caches, notifies the engine that shelf files changed,
/// and triggers a workspace reread.
void reloadAgentShelves(WorkspaceController ws) {
  clearShelfMetaCache();
  clearCustomCardUiCache();
  ws.inside?.forgetFolders();
  ws.reread();
}

/// Reloads shelves/panel caches and opens a discovered Vism panel by [path] or [name]
/// as a live docking tab. Returns the opened panel name, or null if not found.
String? openVismPanelInDock(
  WorkspaceController ws, {
  String? path,
  String? name,
}) {
  clearShelfMetaCache();
  clearCustomCardUiCache();
  ws.inside?.forgetFolders();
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

const _colorWordProps = {
  'fill',
  'stroke',
  'background',
  'bevel_color',
  'side_color',
  'back_color',
  'copy_fill',
};

/// Strips leading `#` from 6-digit hex colors so `#ff3366` from scripts/agents
/// matches the engine's bare `rrggbb` format without rolling back an undo group.
String normalizePanelColorWord(String name, String word) {
  final isColor = _colorWordProps.contains(name) || name.endsWith(':stroke');
  if (!isColor || !word.contains('#')) return word;
  return word.replaceAllMapped(
    RegExp(r'#([0-9a-fA-F]{6})\b'),
    (m) => m.group(1)!,
  );
}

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
    case 'time' when at != null:
      ws.frame = (at * WorkspaceController.fps).round();
    case 'play':
      ws.playing = (value ?? 1) > 0.5;
    case 'reload_shelves':
      clearShelfMetaCache();
      clearCustomCardUiCache();
      m.forgetFolders();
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
  required void Function(int layer, String name, String word) sendSay,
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
        final cur = layer >= 0 ? m.word(layer, 'fx') : '';
        final joined = files.join(' ');
        sendSay(layer, 'fx', cur.isEmpty ? joined : '$cur $joined');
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
/// automatic multi-selection propagation, single-step undo, and Escape cancel for free.
void applyCustomPanelLiveAction(
  WorkspaceController ws,
  List<PanelDocOp> ops, {
  required bool live,
}) {
  final m = ws.inside;
  if (m == null) return;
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
      // One-shot settled click on multi-selection: apply to target + peers in one undo step.
      final expanded = [
        for (final o in ops)
          if (!nonDocOps.contains(o.op) && o.layer <= 0 && target > 0)
            (
              op: o.op,
              layer: target,
              name: o.name,
              word: o.word,
              kind: o.kind,
              file: o.file,
              ease: o.ease,
              mode: o.mode,
              value: o.value,
              at: o.at,
              x: o.x,
              y: o.y,
              layers: o.layers,
            )
          else
            o,
        if (peers.isNotEmpty)
          for (final peer in peers)
            for (final o in docOps)
              (
                op: o.op,
                layer: peer,
                name: o.name,
                word: o.word,
                kind: o.kind,
                file: o.file,
                ease: o.ease,
                mode: o.mode,
                value: o.value,
                at: o.at,
                x: o.x,
                y: o.y,
                layers: o.layers,
              ),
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
  List<PanelDocOp> ops, {
  bool grouped = true,
  void Function(bool done, String why)? onDone,
}) {
  final m = ws.inside;
  if (m == null) {
    onDone?.call(false, 'No open project');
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

  void sendSay(int layer, String name, String word) {
    lastTicket = m.later(
      'say',
      layer: layer,
      name: name,
      word: normalizePanelColorWord(name, word),
    );
  }

  for (final o in docOps) {
    final isStandaloneUndo =
        o.op == 'undo' ||
        o.op == 'redo' ||
        o.op == 'jump_history' ||
        (o.op == 'later' &&
            (o.name == 'undo' || o.name == 'redo' || o.name == 'jump_history'));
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
      fxFiles: const [],
      ensureGroup: ensureGroup,
      onTicket: (t, _) => lastTicket = t,
      sendSay: sendSay,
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
            lastTicket = m.later('lead', layer: -1, number: o.layer.toDouble());
          }
        }
    }
  }
  closeGroup();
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
  if (m == null || m.word(layerId, 'shape') == 'null') return null;
  final pt = m.point;
  final b = m.bounds(layerId);
  if (b == null || b.length < 4 || pt <= 0) return null;
  final compW = ArtGeometry.comp.width;
  final compH = ArtGeometry.comp.height;
  final wStage = b[2] / pt;
  final hStage = b[3] / pt;
  final cxStage = (b[0] - compW / 2) / pt;
  final cyStage = (compH / 2 - b[1]) / pt;
  double round3(double v) => double.parse(v.toStringAsFixed(3));
  return {
    'left': round3(cxStage - wStage / 2),
    'right': round3(cxStage + wStage / 2),
    'bottom': round3(cyStage - hStage / 2),
    'top': round3(cyStage + hStage / 2),
  };
}

/// Returns the live composition-pixel bounding box `{x, y, w, h, right, bottom}`
/// matching SVG `viewBox="0 0 compW compH"` (+y down), or null for groups/unmeasured layers.
Map<String, int>? layerPxRect(WorkspaceController ws, int layerId) {
  final m = ws.inside;
  if (m == null || m.word(layerId, 'shape') == 'null') return null;
  final b = m.bounds(layerId);
  if (b == null || b.length < 4 || b[2] <= 0 || b[3] <= 0) return null;
  final x = (b[0] - b[2] / 2).round();
  final y = (b[1] - b[3] / 2).round();
  final w = b[2].round();
  final h = b[3].round();
  return {'x': x, 'y': y, 'w': w, 'h': h, 'right': x + w, 'bottom': y + h};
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
  if (m == null || rawOps.isEmpty) {
    return (
      ok: true,
      error: '',
      created: const <Map<String, Object?>>[],
      normalized: const <String>[],
      warnings: const <String>[],
    );
  }
  final pt = m.point;
  final stageW = WorkspaceController.comp.width / pt;
  final stageH = WorkspaceController.comp.height / pt;
  final expandedOps = <PanelOp>[];
  final svgErrors = <String>[];
  final svgWarnings = <String>[];
  for (var i = 0; i < rawOps.length; i++) {
    final o = rawOps[i];
    if (o.op == 'import_svg' || o.op == 'svg') {
      var source = o.svg.trim().isNotEmpty ? o.svg : o.word;
      if (source.trim().isEmpty && o.file.trim().isNotEmpty) {
        final diskText = readTextIfThere(o.file.trim());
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
      final baseDir = o.file.trim().contains('/')
          ? o.file.trim().substring(0, o.file.trim().lastIndexOf('/'))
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
          final head = readBytesAt(path, 0, 65536);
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
  if (checked.errors.isNotEmpty) {
    return (
      ok: false,
      error:
          'Pre-flight validation failed (no changes applied):\n- ${checked.errors.join('\n- ')}',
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

  void sendSay(int layer, String name, String rawWord) {
    final word = normalizePanelColorWord(name, rawWord);
    track(
      m.later('say', layer: layer, name: name, word: word),
      'say(layer:$layer, $name="$word")',
    );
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
    if (delta == 0) return;
    track(
      m.later('raise', layer: layer, number: delta),
      'raise(layer:$layer, $delta)',
    );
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
        final idx = ws.layers.indexWhere((l) => l.id == bgLayer);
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
      final idx = ws.layers.indexWhere((l) => l.id == target);
      if (idx >= 0) {
        if (newlyCreated) {
          maybeRaise(layer, -(idx + 1).toDouble());
        } else {
          final cur = ws.layers.indexWhere((l) => l.id == layer);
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
      final idx = ws.layers.indexWhere((l) => l.id == target);
      if (idx >= 0) {
        if (newlyCreated) {
          if (idx > 0) maybeRaise(layer, -idx.toDouble());
        } else {
          final cur = ws.layers.indexWhere((l) => l.id == layer);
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
      final cur = layer > 0 ? m.word(layer, 'fx') : '';
      final joined = o.fxFiles.join(' ');
      final next = cur.isEmpty ? joined : '$cur $joined';
      sendSay(layer, 'fx', next);
    }
    if (includeRaise && hasStacking(o)) {
      applyStacking(layer, o, newlyCreated: newlyCreated);
    }
  }

  Future<int?> createLayerOrGroup(PanelOp o, {int? parentId}) async {
    ensureGroup();
    if (o.op == 'group') {
      final (groupId, _) = await track(
        m.later('add', name: 'shape', word: 'null'),
        'add(group "${o.name}")',
      );
      if (groupId <= 0) return null;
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
    if (newId <= 0) return null;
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
      final isStandaloneUndo =
          o.op == 'undo' ||
          o.op == 'redo' ||
          (o.op == 'later' && (o.name == 'undo' || o.name == 'redo'));
      if (isStandaloneUndo) {
        final (closedOk, closedWhy) = await closeGroup();
        if (!closedOk) {
          ok = false;
          why = closedWhy;
          break;
        }
        final (code, err) = await track(
          m.later(o.op == 'later' ? o.name : o.op),
          o.op,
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
        sendSay: sendSay,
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
      m.later('together', number: -1);
    }
    return (
      ok: false,
      error: '$e',
      created: const <Map<String, Object?>>[],
      normalized: checked.normalized,
      warnings: checked.warnings,
    );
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
  // Always reread even on rollback so stale pre-rollback layer IDs never linger.
  ws.reread();
  return (
    ok: ok,
    error: why,
    created: ok ? created : const <Map<String, Object?>>[],
    normalized: checked.normalized,
    warnings: checked.warnings,
  );
}
