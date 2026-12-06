// Builds rich situational context for ACP agents: current playhead/beat/marks,
// single or multi-layer selection, selected keyframes/stretches, Group Focus,
// compact scene tree, layer cards & own code copies, and accurate Motolii rules.
import 'package:acpd/acpd.dart'
    show ContentBlock, ImageContent, ResourceLink, TextContentBlock;

import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/storage/agent/agent_files.dart'
    show imageMimeForPath, listProjectFonts, readBase64Image;
import 'package:motolii/storage/shelf/shelf_disk.dart' show readTextIfThere;
import 'package:motolii/workspace/state/extensions/mcp/reference_analysis.dart'
    show analyzeReferenceImage;
import 'package:motolii/workspace/inspector_feed/cards.dart';
import 'package:motolii/workspace/shelf/effect_code.dart';
import 'package:motolii/workspace/state/extensions/mcp/agent_context.dart';
import 'package:motolii/workspace/state/extensions/mcp/agent_scene_snapshot.dart'
    show writeAgentSceneSnapshot;
import 'package:motolii/workspace/state/document/document_reads.dart'
    show documentPoint;
import 'package:motolii/workspace/state/document/expression_engine.dart';
import 'package:motolii/workspace/state/document/engine_access.dart';
import 'package:motolii/workspace/state/layer.dart' show LayerKind;
import 'package:motolii/workspace/state/extensions/mcp/motolii_mcp_bridge.dart'
    show downscalePngForVision;
import 'package:motolii/workspace/state/extensions/mcp/shelf_curation.dart'
    show selectedAssetSummary;
import 'package:motolii/workspace/state/extensions/tiles/effect_code_cards.dart'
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

/// Static prefix of [situationSummary] that only changes with structure/selection,
/// never on 60fps playhead ticks.
({List<String> parts, int bpm})? situationPrefix(WorkspaceController ws) {
  if (!projectOpen(ws)) return null;
  final fps = WorkspaceController.fps > 0 ? WorkspaceController.fps : 60;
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
  return (parts: parts, bpm: ws.bpm > 0 ? ws.bpm.round() : 0);
}

/// Formats a cached [situationPrefix] with the current playhead time (zero FFI/disk I/O).
String formatSituation(
  ({List<String> parts, int bpm})? prefix,
  WorkspaceController ws,
) {
  if (prefix == null) return 'No project open';
  final fps = WorkspaceController.fps > 0 ? WorkspaceController.fps : 60;
  final sec = ws.frame / fps;
  return [
    ...prefix.parts,
    '${sec.toStringAsFixed(2)}s',
    if (prefix.bpm > 0) '${prefix.bpm} BPM',
  ].join(' · ');
}

/// Compact one-line summary of what the agent sees right now, shown above the composer.
String situationSummary(WorkspaceController ws) =>
    formatSituation(situationPrefix(ws), ws);

/// Context-routed guide mode so agents receive only the rules needed right now
/// (cutting prompt clutter and preventing exploration bloat).
enum MotoliiGuideMode { full, editExisting, emptyCreate, codeWorkspace }

/// Infers the optimal guide mode from live workspace state.
MotoliiGuideMode guideModeFor(WorkspaceController ws) {
  if (isCodeWorkspace(ws)) return MotoliiGuideMode.codeWorkspace;
  if (ws.layers.isEmpty) return MotoliiGuideMode.emptyCreate;
  return MotoliiGuideMode.editExisting;
}

/// Compact Motolii weapon routing table shared by Talk and Edit modes so the
/// agent always picks the cleanest native/procedural tool instead of lazy SVG
/// spam or superficial renaming.
String _weaponMapLines(String fresh) => [
  '=== Motolii Weapon Map (`list_shelves` to search live files) ===',
  '- Extra outlines/dashed rings on a shape: native `strokes` (`strokes:"r1"`, `r1:stroke`/`r1:stroke_width`/`r1:dash`/`r1:stroke_align`) or `path_ops` — 0 extra layers.',
  '- Repeated ticks/rings/grids/plexus: `copies`+`each()` or `op:"create"` (`recipes`: Cavalry `concentric_rings`/`wave_grid`, `plexus`, `ae_ring`).',
  '- Orbit/follow/spring/modulators: `op:"relate"` (`{"op":"relate","file":"Around.js","layers":[1,2],"layer":1}`, `relations`) or `kind:"behaviour"` (`oscillator`/`noise`/`stagger` + `<prop>_by:<id>`).',
  '- Auto layout: `.css` (`flex_row.css`, `bento_grid.css`, `expressions`) via `fx`.',
  '- Cross-layer dynamic HUD/leaders/telemetry/waveforms: ONE 2D p5.js (`$fresh/hud.js`, `{"op":"add","kind":"image","file":"<abs>.js","props":{"name":"HUD","space":"2d","size":3.2154}}`; `clear()`, `layer("Name").bounds`, `stage.time`, `audio.bass`, `setLineDash([6,4])`, and `// --track@name:Label,min,max,def` Inspector sliders; `reload_file` to iterate; never spam static SVGs).',
  '- Texture/optical/GPU FX: `fx` (`effects`, incl. TypeGPU `.tgpu.js` with pure-JS `\'use gpu\'` compute/fragment shaders, `.wgsl`, ISF/Shadertoy `.fs`, Three.js TSL `.js`, AviUtl2). Bespoke static mark: ONE `op:"import_svg"` (`viewBox="0 0 1920 1080"`).',
].join('\n');

/// Concise Motolii technical reference injected into ACP context.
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
  MotoliiGuideMode mode = MotoliiGuideMode.full,
}) {
  if (mode == MotoliiGuideMode.codeWorkspace) {
    return [
      'Motolii CODE workspace: own=$ownPath, shelves=$shelvesPath.',
      if (hasMcp)
        'Live MCP "motolii" connected. Edit the selected layer\'s code copy directly or write `.js`/`.fs`/`.wgsl`/`.css` into $fresh, then reload with `reload_file` and inspect with `render_frame`.',
      '- Expressions: `.js` `each(i, n, t, k, at)` via `say` `name: "script"` (header `// --track@name:Label,min,max,def` -> `js_<name>`). Shaders: `.fs`/`.wgsl`/`.tgpu.js` via `fx`. CSS layout/animation: `.css` via `fx`.',
      'Types: Host=$hostTypes | UI=$uiTypes | AE=$aeReference.',
    ].join('\n');
  }
  final common = [
    if (hasMcp) 'Live MCP "motolii" connected. Scene tree (with `px=[x,y WxH]` and stage `box`) + preview are below; call `apply_ops` directly, `render_frame` for timestamps, `list_shelves` for effects/fonts/recipes/relations, and `analyze_reference` for reference images.',
    _weaponMapLines(fresh),
    '- Units: `x`/`y`/`size`/`width`/`height` = stage units (center `(0,0)`, `+x` right, `+y` up); `stroke_width`/`dash`/`dash_gap` = PIXELS (`1..4`); `letter_spacing` = 1/1000 em; `path` SVG `d` uses `+y` DOWN; `rotate` CCW deg; `fill:"none"` = hollow; `trim` 0=full/1=hidden (shape & text); `group_mask: "mask"` for track mattes; `<prop>_loop` (`none`|`cycle`|`pingpong`|`offset`).',
    if (!hasMcp)
      'Fallback ops file: write JSON to $opsPath (applied once at turn end; status in $opsResultPath).',
  ];
  if (mode == MotoliiGuideMode.editExisting ||
      mode == MotoliiGuideMode.emptyCreate) {
    return [
      ...common,
      if (mode == MotoliiGuideMode.emptyCreate) '- Use `op:"import_svg"` (`viewBox="0 0 1920 1080"`) or native `op:"group"` with flat `props`; omit `file` on text for default font.',
    ].join('\n');
  }
  return [
    'Motolii folders: own=$ownPath, shelves=$shelvesPath (panels: $ownPath/panels/<Name>.js).',
    ...common,
    '- `add` kinds & files: shape = rect|circle|polygon|star|line|null|ring|arc|arrow|squircle|cog|path|spiral|chamfer; solid = ring|gem|cube|ball|sketch or .glb/.gltf; image = .png/.jpg/.webp/.svg/.js (2D p5.js); text = "" or .ttf/.otf; video/sound; camera; light = sun|point|spot; environment; behaviour.',
    '- Stage (`layer:0`): bpm, bpm_from, frame_rate, layer_length, behind, background, room, hdr_file. Call `get_host_reference(topic:"props"|"ops")` for full property tables.',
    'Fallback ops file (only when MCP is unavailable): write JSON to $opsPath (status in $opsResultPath). Types: Host=$hostTypes | UI=$uiTypes | AE=$aeReference.',
  ].join('\n');
}

/// The folder a request's new files go in: kept under `programs/agent/` so
/// agent-generated sketches stay isolated from the user's `programs/fx/` code
/// while still inheriting `programs/` live hot-reload watching.
String newFolder() =>
    '${ownFolder()}/programs/agent/${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';

/// How an attached reference image should influence the current scene.
enum ReferenceMode {
  /// Keep existing layers & composition intact; transfer palette, typography,
  /// texture, accents, and motion language only.
  style,

  /// Keep existing composition intact and borrow decorative/UI motifs from the reference.
  detail,

  /// Explicitly allow rebuilding/re-arranging the composition around the reference layout.
  layout,
}

extension ReferenceModeX on ReferenceMode {
  String get badge => switch (this) {
    ReferenceMode.style => 'STYLE',
    ReferenceMode.detail => 'DETAIL',
    ReferenceMode.layout => 'LAYOUT',
  };

  ReferenceMode get next => switch (this) {
    ReferenceMode.style => ReferenceMode.detail,
    ReferenceMode.detail => ReferenceMode.layout,
    ReferenceMode.layout => ReferenceMode.style,
  };

  String promptDirective({required bool hasExistingLayers}) => switch (this) {
    ReferenceMode.style =>
      hasExistingLayers
          ? 'MODE=STYLE (PRESERVE EXISTING SCENE): Keep ALL existing user layers, their text/shapes, and their core composition. Do NOT delete or replace existing hero layers (`remove` is forbidden unless explicitly asked). Restyle colors, fills, strokes, typography, shaders, motion feel, and subtle accents using the reference tokens.'
          : 'MODE=STYLE: Apply the reference color palette, contrast, typography feel, and visual mood.',
    ReferenceMode.detail =>
      hasExistingLayers
          ? 'MODE=DETAIL (ENHANCE EXISTING SCENE): Keep ALL existing user layers and composition intact (do NOT delete them). Layer complementary UI/graphic accents, frames, or textures inspired by the reference around the existing focal elements.'
          : 'MODE=DETAIL: Incorporate graphic motifs, framing details, and accents inspired by the reference.',
    ReferenceMode.layout => 'MODE=LAYOUT: You may adapt the spatial layout and hierarchy to echo the reference while keeping the user\'s subject matter and text.',
  };
}

/// Builds ACP context blocks for the current scene.
/// In [talkMode] (fast chatbot mode), skips disk snapshots and heavy guides,
/// sending only a lean layer outline + measured reference tokens.
Future<List<ContentBlock>> ownedFor(
  WorkspaceController ws,
  LayerCode? code,
  String fresh, {
  bool supportsImage = false,
  bool sendStageImage = false,
  bool hasMcp = false,
  bool includeGuide = true,
  bool talkMode = false,
  List<String> attachments = const [],
  Map<String, ReferenceMode> referenceModes = const {},
}) async {
  final hasExistingLayers = ws.layers.isNotEmpty;
  final extraBlocks = <ContentBlock>[];
  final refSummaries = <String>[];
  for (final path in attachments) {
    final mode = referenceModes[path] ?? ReferenceMode.style;
    final isImg = imageMimeForPath(path) != null;
    if (isImg) {
      final analysis = await analyzeReferenceImage(path);
      if (analysis != null) {
        refSummaries.add(
          '${analysis.toPromptSummary()}\n'
          '  ${mode.promptDirective(hasExistingLayers: hasExistingLayers)}',
        );
      } else if (hasExistingLayers) {
        refSummaries.add(
          '- ${path.split('/').last}: ${mode.promptDirective(hasExistingLayers: hasExistingLayers)}',
        );
      }
      final img = supportsImage
          ? (await downscalePngForVision(path, maxWidth: 640) ??
                readBase64Image(path))
          : null;
      if (img != null) {
        extraBlocks.add(
          ImageContent(
            data: img.data,
            mimeType: img.mimeType,
            uri: Uri.file(path).toString(),
          ),
        );
      }
    } else {
      // Inline attached text/Markdown/code reference notes (e.g. resolved X/Twitter
      // posts, GitHub/Gist code, Shadertoy/CodePen metadata) directly on Turn 0.
      final body = readTextIfThere(path);
      if (body != null && body.trim().isNotEmpty) {
        final clipped = body.length > 24000
            ? '${body.substring(0, 24000)}\n...(truncated)'
            : body;
        extraBlocks.add(TextContentBlock(text: clipped));
      }
    }
    extraBlocks.add(
      ResourceLink(
        name: path.split('/').last,
        title: path.split('/').last,
        uri: Uri.file(path).toString(),
      ),
    );
  }
  if (refSummaries.isNotEmpty) {
    extraBlocks.insert(
      0,
      TextContentBlock(
        text: [
          'Attached reference design tokens (measured directly from pixels):',
          ...refSummaries,
        ].join('\n'),
      ),
    );
  }

  if (talkMode) {
    final outline = sceneOutlineLines(ws, maxLayers: 20);
    final sit = _describeSituation(ws, code, const [], compact: true);
    return [
      TextContentBlock(
        text: [
          'MODE: TALK (read-only). Reply concisely; do not mutate the scene (`apply_ops` is disabled; read-only `list_shelves`/`get_scene`/`tag_shelf_item` are available).',
          _weaponMapLines(fresh),
          ...sit,
          if (outline.isNotEmpty) ...[
            'Scene layers (#1 front -> back):',
            ...outline,
          ] else
            'Scene is currently empty (0 layers).',
        ].join('\n'),
      ),
      ...extraBlocks,
    ];
  }

  final needSceneJson = !hasMcp || isCodeWorkspace(ws) || ws.layers.length > 40;
  final needStagePng = ws.layers.isNotEmpty;
  final snap = writeAgentSceneSnapshot(
    ws,
    fresh,
    writeJson: needSceneJson,
    writePng: needStagePng,
  );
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
  final stageImage = supportsImage && sendStageImage && snap.stagePng != null
      ? await downscalePngForVision(snap.stagePng!, maxWidth: 640)
      : null;
  final situationLines = _describeSituation(
    ws,
    code,
    files,
    compact: !includeGuide,
  );
  final outline = sceneOutlineLines(ws);
  final guideBlock = includeGuide
      ? buildMotoliiGuide(
          hasMcp: hasMcp,
          fresh: fresh,
          opsPath: opsPath,
          opsResultPath: opsResultPath,
          hostTypes: hostTypes,
          uiTypes: uiTypes,
          aeReference: reference,
          ownPath: ownFolder(),
          shelvesPath: shelves,
          mode: guideModeFor(ws),
        )
      : null;
  final fonts = includeGuide
      ? listProjectFonts(ws.documentFolder)
      : const <String>[];
  return [
    // Place static guide before dynamic scene state to maximize prompt-prefix
    // KV caching across multi-turn conversations.
    if (guideBlock != null) TextContentBlock(text: guideBlock),
    TextContentBlock(
      text: [
        ...situationLines,
        if (outline.isNotEmpty) ...[
          'Current scene layers (TOP #1 = front-most / foreground, BOTTOM = back-most / background; * = selected):',
          ...outline,
        ] else
          'Scene is currently empty (0 layers).',
        if (includeGuide && ws.document != null)
          'Open project: ${ws.document} (folder: ${ws.documentFolder ?? ''}).',
        if (fonts.isNotEmpty)
          'Project fonts (use directly via say file): ${fonts.join(', ')}.'
        else if (includeGuide)
          'Project fonts: none (omit `file` on text layers to use default font).',
        if (snap.sceneJson != null) 'Full scene JSON: ${snap.sceneJson}.',
        if (snap.stagePng != null && stageImage == null)
          'Current stage preview file (open with file reader only if pixel inspection is needed): ${snap.stagePng}.',
        if (!includeGuide && !hasMcp) 'Fallback ops file: $opsPath.',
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
    if (snap.stagePng case final p? when stageImage == null)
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
  List<(String, String)> files, {
  bool compact = false,
}) {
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
  final stageBg = stageBackground(ws);
  final lines = <String>[
    if (!compact) 'Current Motolii editing situation:',
    if (isCodeWorkspace(ws)) '- Active workspace mode: CODE (Inspector + Code Notebook + Stage side-by-side).',
    '- Comp: ${comp.width.round()}x${comp.height.round()} @ ${fps}fps, '
        'dur ${totalSec.toStringAsFixed(2)}s, playhead ${sec.toStringAsFixed(2)}s (f${ws.frame})'
        '${stageBg.isNotEmpty ? ', bg=$stageBg' : ''}'
        '${workTo > workFrom ? ', work ${workFrom.toStringAsFixed(2)}..${workTo.toStringAsFixed(2)}s' : ''}'
        '${ws.bpm > 0 ? ', BPM ${_fmtNum(ws.bpm)} (beat ${_fmtNum(sec * ws.bpm / 60)})' : ''}'
        '${hasAudio ? ', audio (${ws.strikes.length} strikes)' : ''}'
        '${hasCamera ? ', 3D camera' : ''}.',
    if (!compact)
      '- Stage Frame (center (0,0), +x right, +y up): '
          'x=${(-stageW / 2).toStringAsFixed(2)}..+${(stageW / 2).toStringAsFixed(2)}, '
          'y=${(-stageH / 2).toStringAsFixed(2)}..+${(stageH / 2).toStringAsFixed(2)} '
          '(safe 5%: x=${(-stageW * 0.45).toStringAsFixed(2)}..+${(stageW * 0.45).toStringAsFixed(2)}, '
          'y=${(-stageH * 0.45).toStringAsFixed(2)}..+${(stageH * 0.45).toStringAsFixed(2)}).',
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
        'layer ${k.layer}${k.property != null ? '.${k.property}' : ''} @ ${(k.frame / fps).toStringAsFixed(2)}s (frame ${k.frame})',
    ].join(', ');
    lines.add('- Selected keyframe(s): $ks.');
  }
  if (ws.recentActivity.isNotEmpty) {
    lines.add(
      '- Recent user activity (oldest → newest): ${ws.recentActivity.join(' -> ')}.',
    );
  }
  lines.addAll(selectedAssetSummary(ws));
  return lines;
}

/// One subtle, locally detected action chip (0ms, no LLM call) — short label only;
/// the underlying intent stays invisible so the pane never feels like a template list.
typedef ContextChip = ({String id, String label, String prompt});

/// Detects at most 2 genuinely relevant context chips from the live scene structure.
List<ContextChip> contextChipsFor(
  WorkspaceController ws, {
  bool talkMode = false,
}) {
  if (!projectOpen(ws)) return const [];
  final chips = <ContextChip>[];
  final sel = ws.layer;
  if (talkMode) {
    if (sel != null && sel.kind == LayerKind.text) {
      chips.add((
        id: 'talk-fonts',
        label: '近いフォントを見比べる',
        prompt: '今選んでいるテキストのフォントに合う近い書体を Font View で並べて見せて',
      ));
    }
    if (ws.layers.isNotEmpty) {
      chips.add((
        id: 'talk-review',
        label: '今のカットを相談',
        prompt: '今のカットの見た目・構成・テンポを見て、良くなっている点ともう一段良くする演出案を2〜3個提案して',
      ));
    }
    if (chips.length < 2) {
      chips.add((
        id: 'talk-fx',
        label: '合いそうなエフェクトを探す',
        prompt: '今のシーンに合いそうなエフェクトや表現の方向性を2〜3個提案して',
      ));
    }
    return chips.take(2).toList();
  }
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
String composerHintFor(
  WorkspaceController ws,
  String agentName, {
  bool talkMode = false,
}) {
  if (talkMode) {
    return 'まずはチャットで相談（例:「この色どう？」「どう動かそう？」）';
  }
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
