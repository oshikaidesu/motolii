// Builds rich situational context for ACP agents: current playhead/beat/marks,
// single or multi-layer selection, selected keyframes/stretches, Group Focus,
// compact scene tree, layer cards & own code copies, and accurate Motolii rules.
import 'package:acpd/acpd.dart'
    show ContentBlock, ImageContent, ResourceLink, TextContentBlock;

import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/storage/agent_files.dart'
    show listProjectFonts, readBase64Image;
import 'package:motolii/workspace/inspector_feed/cards.dart';
import 'package:motolii/workspace/shelf/effect_code.dart';
import 'package:motolii/workspace/state/agent_context.dart';
import 'package:motolii/workspace/state/custom_panel_service.dart'
    show writeAgentSceneSnapshot;
import 'package:motolii/workspace/state/document/document_reads.dart'
    show documentPoint;
import 'package:motolii/workspace/state/document/expression_engine.dart';
import 'package:motolii/workspace/state/engine_access.dart';
import 'package:motolii/workspace/state/layer.dart' show LayerKind;
import 'package:motolii/workspace/state/tiles/effect_code_cards.dart'
    show isVismPackPath, vismPackCells;
import 'package:motolii/workspace/state/workspace_controller.dart';

/// Whether the user currently has the top-bar `CODE` workspace active.
bool isCodeWorkspace(WorkspaceController ws) =>
    ws.viewOf('workspace', 'Standard') == 'Code';

bool _layerHasVismPack(WorkspaceController ws, LayerCode? code) =>
    code != null &&
    code.cards.any((c) => isVismPackPath(EffectCode.source(c.$2)));

int _layerCodeCount(WorkspaceController ws, int layerId, LayerCode? code) {
  final byCard = code?.cards.length ?? 0;
  final byFx = ws.fxOf(layerId).length;
  return byCard > byFx ? byCard : byFx;
}

class LayerCode {
  const LayerCode(this.thing, this.layer, this.cards, this.values, this.picked);
  final int thing;
  final String layer;

  /// Each card that has code: its title, its file as the layer's slot names it, and the slot.
  final List<(String, String, String)> cards;

  /// Every card of the Inspector as a line: its title, then each value as `Label (name)=value`.
  final List<String> values;

  /// The property picked in the Timeline (a stretch between two of its keyframes), or ''.
  final String picked;

  /// What is sent with a request, as one line: the layer, its cards with code and the picked property.
  String get line => [
    layer,
    if (cards.isNotEmpty) [for (final c in cards) c.$1].join(', '),
    if (picked.isNotEmpty) picked,
  ].join(' · ');
}

/// The selected layer as the agent is told of it, or null with no layer selected.
LayerCode? layerCode(WorkspaceController ws) {
  final t = ws.selected;
  if (!projectOpen(ws) || t == null) return null;
  final name = ws.layers.where((l) => l.id == t).firstOrNull?.name;
  final stretch = ws.selection.stretch;
  return LayerCode(
    t,
    name ?? 'Layer $t',
    [
      for (final c in valueCards(ws, ws.selected) ?? const <CardDeclaration>[])
        if (EffectCode.ofCard(ws, t, c.name, [for (final p in c.params) p.id])
            case final code?)
          (c.name, code.word, code.slot),
    ],
    cardValueLines(ws, t),
    stretch != null && stretch.layer == ws.selected ? stretch.name : '',
  );
}

/// Compact one-line summary of what the agent sees right now, shown above the composer.
String situationSummary(WorkspaceController ws) {
  if (!projectOpen(ws)) return 'No project open';
  final fps = WorkspaceController.fps > 0 ? WorkspaceController.fps : 60;
  final sec = ws.frame / fps;
  final parts = <String>[];
  if (isCodeWorkspace(ws)) parts.add('CODE');
  if (ws.isolatedGroup case final g?) {
    final gName =
        ws.layers.where((l) => l.id == g).firstOrNull?.name ?? 'Group $g';
    parts.add('Focus: $gName');
  }
  if (ws.many.length > 1) {
    parts.add('${ws.many.length} layers');
  } else if (layerCode(ws) case final code?) {
    parts.add(code.line);
  } else if (ws.layers.isEmpty) {
    parts.add('Empty scene');
  } else {
    parts.add('Scene (${ws.layers.length} layers)');
  }
  if (ws.stretches.isNotEmpty) {
    final s = ws.stretches.first;
    parts.add(
      'Ease ${s.name} ${(s.from / fps).toStringAsFixed(2)}–${(s.to / fps).toStringAsFixed(2)}s',
    );
  } else if (ws.keys.isNotEmpty) {
    parts.add('${ws.keys.length} key${ws.keys.length == 1 ? '' : 's'}');
  }
  parts.add('${sec.toStringAsFixed(2)}s');
  if (ws.bpm > 0) parts.add('${ws.bpm.round()} BPM');
  return parts.join(' · ');
}

/// Accurate, pitfall-free Motolii quick reference injected into ACP context.
String buildMotoliiGuide({
  required bool hasMcp,
  required String fresh,
  required String opsPath,
  required String opsResultPath,
  required String hostTypes,
  required String uiTypes,
  required String aeReference,
  required String ownPath,
  required String shelvesPath,
}) {
  return [
    'Motolii folders: user own folder = $ownPath, built-in shelves = $shelvesPath '
        '(custom Vism panels: $ownPath/panels/<Name>.js; sidecar custom Inspector cards: <effect>.ui.js beside the effect).',
    if (hasMcp)
      'Live Motolii MCP server "motolii" is connected. EFFORTLESS VISUAL LOOP: '
          'full frame bounds, front-to-back layer stack, fonts, and stage.png are ALREADY above — send ONE compact `apply_ops` call first (`apply_ops` returns live PNG(s) + `created` rects automatically!), visually inspect the returned PNG, and iterate with fast `op:"update"` or `render_frame`/`get_scene` (both return PNGs) whenever you want to verify or refine.',
    '=== Motolii `apply_ops` Quick Reference (unified `props` + guardrails + front/back stacking) ===',
    '1-shot template (ALWAYS use front/back depth hierarchy: `"place":"back"` or `"behind":<heroId>` for backdrop typography behind hero; `"place":"front"` for foreground HUD. Missing names/fonts/subtypes get safe defaults automatically):',
    '  {"ops":[{"op":"group","name":"Backdrop Type","props":{"space":"2d"},"place":"back","children":['
        '{"kind":"text","props":{"name":"Monumental Title","text":"THE SURFACE","fill":"111111","space":"2d","x":0,"y":-1.15,"size":0.55,"align":"center","letter_spacing":-20}}'
        ']},{"op":"group","name":"Frame HUD","props":{"space":"2d"},"place":"front","children":['
        '{"kind":"shape","file":"rect","props":{"name":"Border","fill":"none","stroke":"111111","space":"2d","x":0,"y":0,"scale_x":5.14,"scale_y":2.89,"stroke_width":2},'
        '"keys":[{"name":"trim","at":0,"value":1,"ease":"Bezier 0.16 1 0.3 1"},{"name":"trim","at":0.45,"value":0}]}'
        ']}],"previewTimes":[0.25,0.6],"notice":"Done"}',
    'Modify existing layer: {"op":"update","layer":2,"props":{"opacity":0.9,"y":0.1},"place":"back","keys":[...]}.',
    'Key props: '
        'Transform: x, y, z, scale_x, scale_y, scale_z, rotate, rotate_x, rotate_y, anchor_x, anchor_y, opacity (0..1), space ("2d"|"2.5d"|"3d"), blend | '
        'Text: text, file (omit for auto default font), size (~0.10 micro / ~0.50 giant), align (0|0.5|1 or "left"|"center"|"right"), letter_spacing (thousandths of em: -20 tight, 80 wide), line_spacing (default 1.2), wrap, wrap_at, writing, split | '
        'Shape: fill (6-hex or "none" for hollow), stroke, stroke_width, wide, tall, round (0..0.5), points, inner, bloat, trim (0=full, 1=hidden — draw-on is 1->0!), trim_begin, trim_offset, dash, dash_gap, heads ("none"|"end"|"start"|"both"), head_shape, path (SVG d) | '
        'Timing: start, duration. Stacking: `place: "back"|"front"`, `behind: <id>`, `above: <id>`, or `raise: -10`.',
    'Motolii exact engine rules (follow strictly — any refused op rolls back the whole undo group):',
    '- Coordinates: stage origin (0,0) is center, +y is UP, +x is RIGHT. `anchor_x`/`anchor_y` are -1..1 (+y UP). Use `pivot` to move a joint without shifting visible position.',
    '- `add` kinds & files: shape = rect|circle|polygon|star|line|null|ring|arc|arrow|squircle|cog|path|spiral|chamfer (NO "ellipse" — use circle + scale_x/scale_y); solid = ring|gem|cube|ball|sketch or .glb/.gltf; image = .png/.jpg/.webp/.svg; text = "" or .ttf/.otf; video/sound = media path; camera; light = sun|point|spot; environment.',
    '- Stage (`layer: 0`) & `environment` layers: `bpm`, `bpm_from`, `frame_rate`, `layer_length`, `behind` (`colour|image|hdr`), `background` (1 or more hex colors for solid/gradient, e.g. `0b1018 1e3a5f`), `background_gradient` (`linear|radial`), `background_angle`, `background_media` (image path), `room` (built-in studio) or `hdr_file` (any `.hdr` equirectangular HDRI), `script`. Prefer Stage/environment background over placing a huge background shape at negative Z. Adding a `.hdr` file creates a timeline `environment` layer automatically.',
    '- Spaces & stacking: `2d` layers ignore Z and 3D X/Y tilt and strictly follow timeline order (never clip/penetrate 3D). Default new layers are `2.5d` (camera-facing in world space); use `2d` for strict overlay layers.',
    '- Expressions vs shaders: attach `.js` expressions via `say` `name: "script"` (or as an `fx` step; up to 8 `--track@` params, exposed as `js_<param>` after commit); attach `.fs`/`.wgsl` shaders via `fx`. Never `set` newly created `js_*` params in the same undo group as attaching the script/fx — put initial values in the script/shader defaults and let subsequent edits or Inspector Vism cards tweak them.',
    '- Vism on demand only: do NOT create Vism files (`.ui.js`, `vism.json` packs, or `panels/*.js`) unless the user explicitly asks to bundle or package repeated work into a reusable Vism tool/card. For everyday motion and look building, use native layers, keyframes, SVG graphics, built-in `shelves/` effects, or plain `.js`/`.fs`/`.wgsl` code directly.',
    '- Group array motion: attaching an expression to a group layer runs `each(i, n, t, k, at)` across its child layers `[0..n-1]`, enabling repeater/stagger/falloff choreography across mixed children.',
    '- Visual craft: follow the bundled `motolii-scene`, `motolii-art-direction`, `motolii-design-science`, `motolii-jp-ornament`, `motolii-vernacular-marks`, `motolii-aesthetic-styles`, `motolii-reference-transfer`, `motolii-typography`, `motolii-choreography`, `motolii-shaders-and-fx`, and `motolii-visual-review` skills (never write standalone HTML/CSS/PDF pages, never fall back to boring Arial + generic wireframe boxes). Inspect every returned preview PNG critically before finishing.',
    '- Implicit & creative partner mode: users often speak tersely ("ここ寂しい", "ちょっと強い", "1枚にまとめて") relying on your awareness of `Recent user activity`, selection, playhead, keyframes, and `stage.png`. Infer intent directly. When the user asks for critique/brainstorming, do NOT mutate the scene yet — inspect `stage.png`, timing, and layers, give concrete critique, and offer 2-3 options you can apply in 1 undo once they pick one.',
    'Fallback ops file (when MCP is unavailable): write a JSON array or {"ops":[...],"notice":"..."} to $opsPath. '
        'Motolii applies $opsPath ONCE when your turn ends (never mid-turn) and writes commit status/errors to $opsResultPath plus refreshed scene.json & stage.png. '
        'Supported ops: add (layer:-1 targets last added, layer:0 targets stage), create, psd, pivot, set, say, key (ease e.g. "Bezier 0.2 0 0.2 1"), fx, explode (mode: letters|strokes), outline, remove, select, time, play, open_panel, reload_shelves, later.',
    'Single new expression/shader for the selected layer: write .js/.fs/.wgsl/.css into $fresh (.ui.js and panels/*.js hot-reload without attaching as layer fx). '
        'Type definitions — Host API: $hostTypes | Vism UI: $uiTypes | AE globals: $aeReference.',
  ].join('\n');
}

/// The folder a request's new files go in: a fresh one under the own programs, as an empty expression's (empty_effect.dart).
String newFolder() =>
    '${ownFolder()}/programs/fx/${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';

/// Builds ACP context blocks for the full scene (current editing situation,
/// single/multi selection, playhead/marks/audio, inline layer outline,
/// `scene.json` + `stage.png`, selected layer's cards/code, and attachments).
Future<List<ContentBlock>> ownedFor(
  WorkspaceController ws,
  LayerCode? code,
  String fresh, {
  bool supportsImage = false,
  bool hasMcp = false,
  bool includeGuide = true,
  List<String> attachments = const [],
}) async {
  final snap = writeAgentSceneSnapshot(ws, fresh);
  final files = code == null
      ? const <(String, String)>[]
      : [
          for (final (title, word, slot) in code.cards)
            (
              title,
              EffectCode.alone(ws, code.thing, word, slot)
                  ? EffectCode.source(word)
                  : EffectCode.copyOwn(ws, code.thing, word, slot).$2,
            ),
        ];
  if (code != null) ws.reread();
  final runs = <String>{};
  for (final (_, f) in files) {
    if (f.endsWith('.js')) {
      runs.addAll((await supportedIn(ws, f))?.keys ?? const []);
    }
  }
  final shelves = shelvesFolder();
  final hostTypes = '$shelves/motolii-host.d.ts';
  final uiTypes = '$shelves/motolii-ui.d.ts';
  final reference =
      '${engineFolder()}/third_party/js/expression-globals-typescript/index.d.ts';
  final opsPath = '$fresh/ops.json';
  final opsResultPath = '$fresh/ops_result.json';
  final stageImage = supportsImage && snap.stagePng != null
      ? readBase64Image(snap.stagePng!)
      : null;
  final extraBlocks = <ContentBlock>[];
  for (final path in attachments) {
    final img = supportsImage ? readBase64Image(path) : null;
    if (img != null) {
      extraBlocks.add(
        ImageContent(
          data: img.data,
          mimeType: img.mimeType,
          uri: Uri.file(path).toString(),
        ),
      );
    }
    extraBlocks.add(
      ResourceLink(
        name: path.split('/').last,
        title: path.split('/').last,
        uri: Uri.file(path).toString(),
      ),
    );
  }
  final situationLines = _describeSituation(ws, code, files);
  final outline = sceneOutlineLines(ws);
  return [
    TextContentBlock(
      text: [
        ...situationLines,
        if (outline.isNotEmpty) ...[
          'Current scene layers (TOP #1 = front-most / foreground, BOTTOM = back-most / background; * = selected):',
          ...outline,
        ] else
          'Scene is currently empty (0 layers).',
        if (ws.document != null)
          'Open project: ${ws.document} (folder: ${ws.documentFolder ?? ''}).',
        if (listProjectFonts(ws.documentFolder) case final fonts
            when fonts.isNotEmpty)
          'Project fonts (use directly via say file): ${fonts.join(', ')}.'
        else
          'Project fonts: none (omit `file` on text layers to use default font; do NOT search disk with Find/Glob).',
        if (snap.sceneJson != null) 'Full scene JSON: ${snap.sceneJson}.',
        if (snap.stagePng != null) 'Current stage preview: ${snap.stagePng}.',
        if (includeGuide)
          buildMotoliiGuide(
            hasMcp: hasMcp,
            fresh: fresh,
            opsPath: opsPath,
            opsResultPath: opsResultPath,
            hostTypes: hostTypes,
            uiTypes: uiTypes,
            aeReference: reference,
            ownPath: ownFolder(),
            shelvesPath: shelves,
          )
        else
          'MCP "motolii" active (call get_host_reference(topic:"props"|"ops") if needed; fallback ops file: $opsPath).',
        if (runs.isNotEmpty)
          'Running host calls on selected layer: ${(runs.toList()..sort()).join(', ')}.',
      ].join('\n'),
    ),
    if (stageImage != null)
      ImageContent(
        data: stageImage.data,
        mimeType: stageImage.mimeType,
        uri: Uri.file(snap.stagePng!).toString(),
      ),
    if (snap.sceneJson case final s?)
      ResourceLink(
        name: 'scene.json',
        title: 'Scene JSON',
        uri: Uri.file(s).toString(),
      ),
    if (snap.stagePng case final p?)
      ResourceLink(
        name: 'stage.png',
        title: 'Stage Preview',
        uri: Uri.file(p).toString(),
      ),
    for (final (t, f) in files) ...[
      ResourceLink(name: t, title: t, uri: Uri.file(f).toString()),
      if (isVismPackPath(f))
        for (final c in vismPackCells(f))
          ResourceLink(
            name: c.path.split('/').last,
            title: '$t · ${c.role}',
            uri: Uri.file(c.path).toString(),
          ),
    ],
    ...extraBlocks,
  ];
}

List<String> _describeSituation(
  WorkspaceController ws,
  LayerCode? code,
  List<(String, String)> files,
) {
  final fps = WorkspaceController.fps > 0 ? WorkspaceController.fps : 60;
  final sec = ws.frame / fps;
  final totalSec = WorkspaceController.duration / fps;
  final comp = WorkspaceController.comp;
  final pt = documentPoint(ws) ?? 1.0;
  final stageW = pt > 0 ? comp.width / pt : comp.width;
  final stageH = pt > 0 ? comp.height / pt : comp.height;
  final (workFrom, workTo) = ws.work;
  final hasAudio = sceneHasAudio(ws);
  final hasCamera = ws.layers.any((l) => l.kind == LayerKind.camera);
  final lines = <String>[
    'Current Motolii editing situation (use this to infer the user\'s intent without asking them to repeat context):',
    if (isCodeWorkspace(ws)) '- Active workspace mode: CODE (the user opened the Code workspace — Inspector + Code Notebook + Stage side-by-side — so they are inspecting, writing, debugging, or extending expressions/shaders rather than just nudging timeline transforms).',
    '- Composition: ${comp.width.round()}x${comp.height.round()} @ ${fps}fps, '
        'duration ${totalSec.toStringAsFixed(2)}s, playhead at ${sec.toStringAsFixed(2)}s (frame ${ws.frame})'
        '${workTo > workFrom ? ', work area ${workFrom.toStringAsFixed(2)}s..${workTo.toStringAsFixed(2)}s' : ''}'
        '${ws.bpm > 0 ? ', BPM ${_fmtNum(ws.bpm)} (beat ${_fmtNum(sec * ws.bpm / 60)})' : ''}'
        '${hasAudio ? ', audio present (${ws.strikes.length} beat strikes)' : ''}'
        '${hasCamera ? ', 3D camera present' : ''}.',
    '- Full Stage Frame (stage units, origin (0,0) center, +x right, +y up): '
        'x=${(-stageW / 2).toStringAsFixed(3)}..+${(stageW / 2).toStringAsFixed(3)} (width ${stageW.toStringAsFixed(3)}), '
        'y=${(-stageH / 2).toStringAsFixed(3)}..+${(stageH / 2).toStringAsFixed(3)} (height ${stageH.toStringAsFixed(3)}); '
        '5% safe margin: x=${(-stageW * 0.45).toStringAsFixed(3)}..+${(stageW * 0.45).toStringAsFixed(3)}, '
        'y=${(-stageH * 0.45).toStringAsFixed(3)}..+${(stageH * 0.45).toStringAsFixed(3)}. '
        'A full-frame ${comp.width.round()}x${comp.height.round()} SVG/image overlay uses x=0, y=0, scale_x=${stageH.toStringAsFixed(3)}, scale_y=${stageH.toStringAsFixed(3)}; '
        'a full-frame rect (wide=1) uses scale_x=${stageW.toStringAsFixed(3)}, scale_y=${stageH.toStringAsFixed(3)}.',
  ];
  if (ws.marks.isNotEmpty) {
    final markList = [
      for (final (at, name) in ws.marks.take(12))
        '${at.toStringAsFixed(2)}s:"$name"',
    ].join(', ');
    lines.add('- Timeline markers: $markList.');
  }
  if (ws.isolatedGroup case final g?) {
    final gName =
        ws.layers.where((l) => l.id == g).firstOrNull?.name ?? 'Group $g';
    lines.add(
      '- Group Focus active on "$gName" (id $g): stage.png shows only this group centered and upright.',
    );
  }
  if (ws.many.length > 1) {
    final picked = [
      for (final id in ws.many)
        '"${ws.layers.where((l) => l.id == id).firstOrNull?.name ?? 'Layer $id'}" (id $id)',
    ].join(', ');
    lines.add(
      '- Multi-selection (${ws.many.length} layers${ws.manyInOrder ? ', first is leader' : ''}): $picked.',
    );
  } else if (code != null) {
    lines.add(
      '- Selected layer: "${code.layer}" (id ${code.thing}). Inspector cards now (card values override code defaults):',
    );
    for (final v in code.values) {
      lines.add('  * $v');
    }
    if (files.isNotEmpty) {
      lines.add(
        '- Selected layer\'s own code copies (editing saves directly to this layer, never the shelf):',
      );
      for (final (t, f) in files) {
        lines.add('  * $t: $f');
        if (isVismPackPath(f)) {
          for (final c in vismPackCells(f)) {
            lines.add('    - [${c.role}] ${c.path}');
          }
        }
      }
    }
  } else {
    lines.add(
      '- No specific layer selected (user is asking about the whole scene or wants something created).',
    );
  }
  if (ws.stretches.isNotEmpty) {
    final st = [
      for (final s in ws.stretches)
        'layer ${s.layer} "${s.name}" ${(s.from / fps).toStringAsFixed(2)}s..${(s.to / fps).toStringAsFixed(2)}s',
    ].join(', ');
    lines.add(
      '- Selected timeline easing stretch(es): $st (user is likely tuning motion feel/easing on this span).',
    );
  } else if (ws.keys.isNotEmpty) {
    final ks = [
      for (final k in ws.keys.take(8))
        'layer ${k.layer} @ ${(k.frame / fps).toStringAsFixed(2)}s (frame ${k.frame})',
    ].join(', ');
    lines.add('- Selected keyframe(s): $ks.');
  }
  if (ws.recentActivity.isNotEmpty) {
    lines.add(
      '- Recent user activity (oldest → newest): ${ws.recentActivity.join(' -> ')}.',
    );
  }
  return lines;
}

/// One subtle, locally detected action chip (0ms, no LLM call) — short label only;
/// the underlying intent stays invisible so the pane never feels like a template list.
typedef ContextChip = ({String id, String label, String prompt});

/// Detects at most 2 genuinely relevant context chips from the live scene structure.
List<ContextChip> contextChipsFor(WorkspaceController ws) {
  if (!projectOpen(ws)) return const [];
  final chips = <ContextChip>[];
  final sel = ws.layer;
  final selCode = sel != null ? layerCode(ws) : null;
  final fps = WorkspaceController.fps > 0 ? WorkspaceController.fps : 60;
  final totalSec = WorkspaceController.duration / fps;
  final inCode = isCodeWorkspace(ws);

  if (inCode) {
    if (sel != null) {
      final hasPack = _layerHasVismPack(ws, selCode);
      final fxCount = _layerCodeCount(ws, sel.id, selCode);
      final children = ws.layers.where((l) => l.parent == sel.id).length;
      if (hasPack) {
        chips.add((
          id: 'code-pack-step',
          label: 'ステップを1本足す',
          prompt: '選択中レイヤーのVismパック（vism.json）に、今の表現と相性のいいコードステップ（WGSL/ISF/p5.js/Expression）を1本追加して、Inspector Vismカードにも操作を統合して',
        ));
        chips.add((
          id: 'code-pack-ui',
          label: 'Vism UI を磨く',
          prompt: '選択中レイヤーのVismパックの .ui.js を読み、ステージ上の変化がもっと直感的に見えて直接操作しやすい可視化UIにブラッシュアップして',
        ));
      } else if (fxCount >= 2) {
        chips.add((
          id: 'code-bundle-pack',
          label: '1枚のVismパックに束ねる',
          prompt: '選択中レイヤーに重なっている複数コードを1つのVismパック（vism.json + .ui.js）に束ねて、Codeパネルでは入れ子セル・Inspectorでは1枚の可視化カードにして',
        ));
        chips.add((
          id: 'code-refine',
          label: 'コードを整理・拡張',
          prompt: '選択中レイヤーのコードを読み、表現をもう一段良くする拡張やバグ修正を提案・実装して',
        ));
      } else if (fxCount == 1) {
        chips.add((
          id: 'code-refine',
          label: 'このコードを拡張・調整',
          prompt: '選択中レイヤーのコードを見て、パラメータや表現をもう一段気持ちよく拡張して',
        ));
        chips.add((
          id: 'code-debug',
          label: '動き・バグを直す',
          prompt: '選択中レイヤーのコードを読み、不具合や不自然な挙動があれば直して',
        ));
      } else if (sel.kind == LayerKind.group && children >= 2) {
        chips.add((
          id: 'code-group-array',
          label: '子レイヤーの配列式を書く',
          prompt: 'このグループの子レイヤー群を配列処理（each）で動かす式を書いて',
        ));
      } else {
        chips.add((
          id: 'code-start',
          label: '式・シェーダーを書き始める',
          prompt: '選択中レイヤーに合う Expression またはシェーダー（.js / .fs / .wgsl）をコードから作って',
        ));
      }
    } else {
      chips.add((
        id: 'code-new-fx',
        label: 'シェーダー・式を新規作成',
        prompt: '今のシーンに映える Expression またはシェーダー（.js / .fs / .wgsl）を書いて',
      ));
    }
    return chips.take(2).toList();
  }

  if (ws.stretches.isNotEmpty) {
    chips.add((
      id: 'ease-feel',
      label: '動きのキレを詰める',
      prompt: '今選んでいるイージング区間の動きを見て、もっと気持ちいい緩急に調整して',
    ));
  }
  if (sel != null) {
    final hasPack = _layerHasVismPack(ws, selCode);
    final fxCount = _layerCodeCount(ws, sel.id, selCode);
    if (fxCount >= 2 && !hasPack) {
      chips.add((
        id: 'pack-vism',
        label: '1枚のVismパックに束ねる',
        prompt: '選択中レイヤーに重なっているエフェクト・式を、可視化付きの1枚のInspector Vismパック（vism.json + .ui.js）に束ねて',
      ));
    }
    final children = ws.layers.where((l) => l.parent == sel.id).length;
    if (sel.kind == LayerKind.group && children >= 2) {
      chips.add(
        hasPack
            ? (
                id: 'group-array-tune',
                label: '配列の動き・見た目を詰める',
                prompt: 'このグループに付いているVismパックの配列モーションとシェーダーを見て、もっと気持ちいい動き・質感にブラッシュアップして',
              )
            : (
                id: 'group-array',
                label: '子レイヤーを配列アニメ化',
                prompt: 'このグループの子レイヤー群を配列処理（each）でリピーター／スタッガー風に動かして',
              ),
      );
    }
  }
  if (ws.many.length > 1) {
    chips.add((
      id: 'multi-group-array',
      label: 'まとめて配列アニメ化',
      prompt: '選択中のレイヤー群をグループ化して配列モーション（each）を付けて',
    ));
  }
  if (chips.length < 2 && ws.layers.isNotEmpty && totalSec >= 2.0) {
    int maxKey = -1;
    for (final l in ws.layers) {
      for (final f in l.keys) {
        if (f > maxKey) maxKey = f;
      }
    }
    final maxSec = maxKey >= 0 ? maxKey / fps : -1.0;
    if (maxSec > 0.1 && maxSec < totalSec * 0.45) {
      chips.add((
        id: 'hold-after-intro',
        label: '${maxSec.toStringAsFixed(1)}s以降の余韻を足す',
        prompt:
            '${maxSec.toStringAsFixed(1)}sまでの既存モーションは活かしつつ、それ以降も画面が生きて見える演出を提案・構築して',
      ));
    }
  }
  if (chips.length < 2 && sceneHasAudio(ws)) {
    chips.add((
      id: 'audio-link',
      label: '音・ビートに連動',
      prompt: 'このシーンの音声・ビートに合わせて反応する動きや演出を付けて',
    ));
  }
  if (chips.isEmpty && ws.layers.isNotEmpty) {
    chips.add((
      id: 'cut-review',
      label: '今のカットを見る',
      prompt: '今のカットの見た目・構成・テンポを見て、良くなっている点ともう一段良くする演出案を2〜3個提案して（まだ変更しないで）',
    ));
  }
  return chips.take(2).toList();
}

/// Quiet, context-sensitive single-line placeholder for the composer.
String composerHintFor(WorkspaceController ws, String agentName) {
  final sel = ws.layer;
  final selCode = sel != null ? layerCode(ws) : null;
  if (isCodeWorkspace(ws)) {
    if (sel != null && _layerHasVismPack(ws, selCode)) {
      return '例:「motion.jsに揺らぎ足して」「UIにスライダー追加」…';
    }
    if (sel != null && _layerCodeCount(ws, sel.id, selCode) > 0) {
      return '例:「この式に揺らぎ足して」「バグ直して」…';
    }
    return '例:「p5.jsで背景描いて」「WGSLでグリッチ書いて」…';
  }
  if (!projectOpen(ws) || ws.layers.isEmpty) {
    return '例:「タイトル演出を一緒に考えて」「3Dと音で…」';
  }
  if (ws.stretches.isNotEmpty) {
    return '例:「もう少しキレを出して」「余韻を長めに」…';
  }
  if (ws.many.length > 1) {
    return '例:「順番にずらして」「グループにして配列で動かして」…';
  }
  if (sel != null) {
    if (sel.kind == LayerKind.group) {
      if (_layerHasVismPack(ws, selCode)) {
        return '例:「もう少し大胆に波打たせて」「オーラ弱めに」…';
      }
      return '例:「子レイヤーを波打たせて」「順番にずらして」…';
    }
    if (_layerCodeCount(ws, sel.id, selCode) >= 2) {
      return '例:「重ねたFXのバランス整えて」「強すぎた」…';
    }
    return '例:「ここ物足りない」「もう少し気持ちよく動かして」…';
  }
  return '一言でOK（例:「ここ寂しい」「次どう繋ごう？」）';
}

String _fmtNum(double v) =>
    v == v.roundToDouble() ? '${v.toInt()}' : v.toStringAsFixed(2);
