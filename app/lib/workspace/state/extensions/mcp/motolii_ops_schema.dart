// Single source of truth for Motolii's engine layer properties (derived from
// engine/document/kinds.h): powers MCP instructions, unified `props` routing,
// CSS/AE/Figma alias normalization, and 0ms pre-flight validation with suggestions.
import 'dart:convert' show jsonDecode;

import 'package:motolii/bridge/motolii.dart' show Motolii;
import 'package:motolii/workspace/state/extensions/mcp/motolii_ops_schema_data.dart'
    show motoliiEngineSchemaJson;

export 'motolii_ops_validator.dart'
    show OpsValidationResult, validateAndNormalizeOps;

/// Metadata for one Motolii engine layer/stage property.
class MotoliiPropSpec {
  const MotoliiPropSpec(
    this.name, {
    required this.isWord,
    required this.kinds,
    this.low,
    this.high,
    this.keyframeable = false,
    this.enumWords,
    this.note = '',
  });

  final String name;
  final bool isWord;
  final Set<String> kinds;
  final double? low;
  final double? high;
  final bool keyframeable;
  final Set<String>? enumWords;
  final String note;
}

/// Valid `op` names accepted by `apply_ops`.
const motoliiValidOps = {
  'group',
  'import_svg',
  'add',
  'update',
  'set',
  'say',
  'raise',
  'key',
  'unkey',
  'duplicate',
  'mark',
  'unmark',
  'fx',
  'pivot',
  'explode',
  'outline',
  'remove',
  'create',
  'psd',
  'select',
  'time',
  'play',
  'undo',
  'redo',
  'reload_shelves',
  'open_panel',
  'later',
  'preset_save',
  'preset_delete',
};

/// Valid built-in light subtypes for `add(kind: "light", file: ...)`.
const motoliiValidLights = {'sun', 'point', 'spot'};

const _colorWordProps = {
  'fill',
  'stroke',
  'background',
  'bevel_color',
  'side_color',
  'back_color',
  'copy_fill',
};

const _propNotes = <String, String>{
  'round': 'fraction of shorter side (0..0.5)',
  'align': '0=left, 0.5=center, 1=right',
  'letter_spacing': 'thousandths of em (e.g. -20 tight, 80 wide)',
  'line_spacing': 'line-height multiplier (default 1.2)',
};

typedef _ParsedEngineSchema = ({
  Map<String, MotoliiPropSpec> props,
  Set<String> kinds,
  Set<String> shapes,
  Set<String> solids,
});

String? _loadedSchemaSource;
_ParsedEngineSchema? _cachedSchema;

Set<String> _splitWords(Object? raw) => raw is String
    ? raw.split(' ').where((s) => s.isNotEmpty).toSet()
    : const <String>{};

_ParsedEngineSchema? _tryParseEngineSchemaJson(String raw) {
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return null;
    final entries = decoded['props'];
    if (entries is! List) return null;
    final out = <String, MotoliiPropSpec>{};
    Set<String> shapes = const {};
    for (final item in entries) {
      if (item is! Map) continue;
      final name = item['name'];
      final kindsRaw = item['kinds'];
      final isWord = item['word'];
      if (name is! String ||
          name.isEmpty ||
          kindsRaw is! String ||
          isWord is! bool) {
        continue;
      }
      final kinds = _splitWords(kindsRaw);
      final wordsRaw = _splitWords(item['words']);
      final words = wordsRaw.isNotEmpty ? wordsRaw : null;
      if (name == 'shape' && kinds.contains('shape') && words != null) {
        shapes = words;
      }
      final lowRaw = item['low'];
      final highRaw = item['high'];
      final low = lowRaw is num && lowRaw.isFinite ? lowRaw.toDouble() : null;
      final high = highRaw is num && highRaw.isFinite
          ? highRaw.toDouble()
          : null;
      final moves = item['moves'] == true;
      final prev = out[name];
      if (prev == null) {
        out[name] = MotoliiPropSpec(
          name,
          isWord: isWord,
          kinds: kinds,
          low: low,
          high: high,
          keyframeable: moves,
          enumWords: name == 'shape' ? null : words,
          note: _propNotes[name] ?? '',
        );
      } else {
        // Merge multi-kind entries from kinds.h (shape, offset, stagger).
        final mergedWords =
            (name == 'shape' || prev.enumWords == null || words == null)
            ? null
            : {...prev.enumWords!, ...words};
        out[name] = MotoliiPropSpec(
          name,
          isWord: prev.isWord && isWord,
          kinds: {...prev.kinds, ...kinds},
          low: prev.low == null
              ? low
              : (low == null ? prev.low : (low < prev.low! ? low : prev.low)),
          high: prev.high == null
              ? high
              : (high == null
                    ? prev.high
                    : (high > prev.high! ? high : prev.high)),
          keyframeable: prev.keyframeable || moves,
          enumWords: mergedWords,
          note: prev.note,
        );
      }
    }
    if (out.isEmpty) return null;
    final parsedKinds = _splitWords(decoded['kinds']);
    final parsedSolids = _splitWords(decoded['solids']);
    return (
      props: out,
      kinds: parsedKinds,
      shapes: shapes,
      solids: parsedSolids,
    );
  } catch (_) {
    return null;
  }
}

_ParsedEngineSchema _loadEngineSchema() {
  final src = Motolii.liveSchemaJson ?? motoliiEngineSchemaJson;
  if (_cachedSchema == null || _loadedSchemaSource != src) {
    _cachedSchema =
        _tryParseEngineSchemaJson(src) ??
        _tryParseEngineSchemaJson(motoliiEngineSchemaJson)!;
    _loadedSchemaSource = src;
  }
  return _cachedSchema!;
}

/// Valid `kind` values for `add`, derived directly from C++ `kinds.h`.
Set<String> get motoliiValidKinds => _loadEngineSchema().kinds;

/// Valid built-in shape subtypes for `add(kind: "shape", file: ...)`, derived from C++ `kinds.h`.
Set<String> get motoliiValidShapes => _loadEngineSchema().shapes;

/// Valid built-in solid subtypes for `add(kind: "solid", file: ...)`, derived from C++ `kinds.h`.
Set<String> get motoliiValidSolids => _loadEngineSchema().solids;

/// Canonical engine properties loaded directly from C++ `kinds.h`
/// (`motolii_schema_json()` at runtime, generated snapshot for headless tests).
Map<String, MotoliiPropSpec> get motoliiPropSpecs => _loadEngineSchema().props;

/// Common CSS / Figma / After Effects / camelCase aliases normalized cleanly.
const _propAliases = <String, String>{
  'tracking': 'letter_spacing',
  'letterSpacing': 'letter_spacing',
  'leading': 'line_spacing',
  'lineHeight': 'line_spacing',
  'line_height': 'line_spacing',
  'lineSpacing': 'line_spacing',
  'fontSize': 'size',
  'font_size': 'size',
  'strokeWidth': 'stroke_width',
  'strokeAlign': 'stroke_align',
  'scaleX': 'scale_x',
  'scaleY': 'scale_y',
  'scaleZ': 'scale_z',
  'rotateX': 'rotate_x',
  'rotateY': 'rotate_y',
  'rotation': 'rotate',
  'angle': 'rotate',
  'anchorX': 'anchor_x',
  'anchorY': 'anchor_y',
  'anchorZ': 'anchor_z',
  'trimBegin': 'trim_begin',
  'trimStart': 'trim_begin',
  'trim_start': 'trim_begin',
  'trimEnd': 'trim',
  'trim_end': 'trim',
  'trimOffset': 'trim_offset',
  'wrapAt': 'wrap_at',
  'cornerRadius': 'round',
  'borderRadius': 'round',
  'radius': 'round',
  'blendMode': 'blend',
  'blend_mode': 'blend',
  'dashGap': 'dash_gap',
  'dashOffset': 'dash_offset',
  'headSize': 'head_size',
  'headShape': 'head_shape',
  'headStart': 'head_start',
  'textAlign': 'align',
  'text_align': 'align',
  'color': 'fill',
  'bg': 'background',
};

/// Dynamic engine props (script params `js_*`, stacked stroke/operator ids
/// `<hex>:stroke_width`) pass through without strict lookup.
bool isDynamicEngineProp(String name) {
  if (name.startsWith('js_')) return true;
  final colon = name.indexOf(':');
  if (colon > 0 && colon < name.length - 1) {
    final suffix = name.substring(colon + 1);
    return motoliiPropSpecs.containsKey(suffix) || suffix.startsWith('js_');
  }
  return false;
}

/// Maps CSS/AE/Figma/camelCase aliases to canonical Motolii engine property names.
String canonicalPropName(String raw, {String? layerKind}) {
  if (motoliiPropSpecs.containsKey(raw) || isDynamicEngineProp(raw)) return raw;
  if (raw.endsWith('_loop') && raw.length > 5 && raw != 'time_remap_loop') {
    final base = canonicalPropName(
      raw.substring(0, raw.length - 5),
      layerKind: layerKind,
    );
    return '${base}_loop';
  }
  if (layerKind == 'text' &&
      (raw == 'font' || raw == 'fontFile' || raw == 'font_file')) {
    return 'file';
  }
  if (_propAliases[raw] case final hit?) return hit;
  // Fall back to lower-cased snake_case check (e.g. `StrokeWidth` -> `stroke_width`).
  final snake = raw
      .replaceAllMapped(RegExp(r'([a-z0-9])([A-Z])'), (m) => '${m[1]}_${m[2]}')
      .toLowerCase();
  if (motoliiPropSpecs.containsKey(snake)) return snake;
  return _propAliases[snake] ?? raw;
}

const _namedCssColors = <String, String>{
  'white': 'ffffff',
  'black': '000000',
  'red': 'ff0000',
  'green': '008000',
  'lime': '00ff00',
  'blue': '0000ff',
  'yellow': 'ffff00',
  'cyan': '00ffff',
  'magenta': 'ff00ff',
  'gray': '808080',
  'grey': '808080',
  'orange': 'ffa500',
};

/// Normalizes a color property word: strips `#`, expands 3-digit CSS hex (`#fff` -> `ffffff`),
/// resolves common CSS color names (`white`, `black`, ...), and maps `transparent` on `fill` to `"none"`.
String normalizePropWord(String canonicalName, String rawWord) {
  final trimmed = rawWord.trim();
  final lower = trimmed.toLowerCase();
  if (canonicalName == 'fill' && lower == 'transparent') {
    return 'none';
  }
  if ((canonicalName == 'stroke' || canonicalName.endsWith(':stroke')) &&
      (lower == 'none' || lower == 'transparent')) {
    return '';
  }
  final isColor =
      _colorWordProps.contains(canonicalName) ||
      canonicalName.endsWith(':stroke');
  if (!isColor) return rawWord;
  if (_namedCssColors[lower] case final named?) return named;
  final tokens = trimmed.split(RegExp(r'\s+'));
  final out = <String>[];
  for (final tok in tokens) {
    if (tok.isEmpty) continue;
    final tLower = tok.toLowerCase();
    if (_namedCssColors[tLower] case final n?) {
      out.add(n);
      continue;
    }
    final hex3 = RegExp(r'^#?([0-9a-fA-F])([0-9a-fA-F])([0-9a-fA-F])(@.*)?$')
        .firstMatch(tok);
    if (hex3 != null) {
      out.add(
        '${hex3[1]}${hex3[1]}${hex3[2]}${hex3[2]}${hex3[3]}${hex3[3]}${hex3[4] ?? ''}',
      );
      continue;
    }
    final hex = RegExp(r'^#([0-9a-fA-F]{6}(?:[0-9a-fA-F]{2})?)(@.*)?$')
        .firstMatch(tok);
    if (hex != null) {
      out.add('${hex[1]}${hex[2] ?? ''}');
      continue;
    }
    out.add(tok);
  }
  return out.isEmpty ? rawWord : out.join(' ');
}

double? parseAlignWord(String raw) => switch (raw.trim().toLowerCase()) {
  'left' || 'start' => 0.0,
  'center' || 'middle' => 0.5,
  'right' || 'end' => 1.0,
  final s => double.tryParse(s),
};

/// Session-level MCP `initialize.instructions` (loaded once by compliant MCP clients).
const motoliiMcpInstructions =
    'Motolii live motion-graphics MCP server.\n'
    '- TOOLS: `get_scene` returns live JSON with stage rects (`rect`) and comp pixels (`pxRect`). '
    '`apply_ops` validates and applies ops atomically in one undo step. '
    '`render_frame` renders PNGs at `at` or `times`. `list_shelves` searches effects/fonts/recipes, '
    '`reload_file` hot-reloads code files, and `analyze_reference` extracts exact HEX palettes '
    'from images OR (for videos/YouTube URLs) caches `videoPath`, builds contact + amplified '
    'frame-diff sheets, and measures cadence, impact spikes, audio onsets, Bloom/Glow, RGB split, '
    'grain, and flashes.\n'
    '- VIDEO REFS: Never guess motion or FX from web search alone. Call '
    '`analyze_reference(url/path, from, duration, fps)` first (overview, then `12..24fps` + `crop` '
    'on hero beats), inspect both `contactSheetPath` & `diffSheetPath` (or `videoPath` directly if '
    'your model accepts video), and recreate BOTH timing/cadence AND optical FX '
    '(`Bloom`/`RGB split`/`grain`/transient slit flashes) measured in `opticalMetrics`.\n'
    '- UNITS: `x`/`y`/`size`/`width`/`height` = stage units (origin `(0,0)` center, `+x` right, '
    '`+y` up); `stroke_width`/`dash`/`dash_gap` = PIXELS (`1..4`); `letter_spacing` = 1/1000 em; '
    '`path` SVG `d` uses `+y` DOWN; `rotate` CCW deg; `fill:"none"` = hollow; `trim` 0=full / '
    '1=hidden; `<prop>_loop` (`none`|`cycle`|`pingpong`|`offset`).\n';

/// Generates a compact property catalog grouped by layer kind for `get_host_reference(topic:"props")`.
String motoliiPropsReferenceByKind() {
  final groups = <String, List<String>>{
    'Transform (all visible)': [
      'x, y, z, rotate, rotate_x, rotate_y, scale_x, scale_y, scale_z, size, anchor_x, anchor_y, anchor_z, opacity (0..1), space ("2d"|"2.5d"|"3d"), post_process (0|1), blend, visible (0|1), start, duration',
    ],
    'Shape & Group (rect|circle|polygon|star|line|null|ring|arc|arrow|squircle|cog|path|spiral|chamfer|wave)':
        [
          'fill (6-hex or "none"), stroke (6-hex), stroke_width (**PIXELS** e.g. 1..4 — NOT stage units!), stroke_align ("center"|"inside"|"outside"), cap ("butt"|"round"|"square"), join ("miter"|"round"|"bevel"), strokes (extra multi-outlines e.g. `"r1 r2"`, configured via `r1:stroke`, `r1:stroke_width`, `r1:dash`, `r1:dash_offset`, `r1:stroke_align`), wide (width/height aspect ratio; uniform-stroke W×H rect = size:H + wide:W/H), tall (Y multiplier, default 1 — stretches stroke vertically), round (0..0.5), points (0.1..360; squircle p = 0.1..40), inner (0..1), path (SVG d in stage units, **+y DOWN**), fill_rule ("nonzero"|"evenodd"), trim (0..1, keyframeable), trim_begin (0..1), trim_offset, dash (**PIXELS** e.g. 8), dash_gap (**PIXELS** e.g. 6), dash_offset (px), heads ("none"|"end"|"start"|"both"), head_size, head_shape, head_start, bloat (-4..4), zigzag, offset, resample, path_smooth (0..1), voxel, rough, boolean ("union"|"subtract"|"intersect"|"exclude"), boolean_with, morph, morph_to, morph_steps, trail, trail_length, copies (1..1000 — pair with `script` `each()` / Cavalry), connect / connect_reach (native plexus lines), group_apply ("composite"|"each"), group_links, group_mask ("none"|"mask"|"exclude"), exposed',
        ],
    'Text (kind:"text", omit file for default font — real vector paths!)': [
      'text, file (font path), text_styles (CSS range/@hiragana/@katakana/@kanji), fill (6-hex or "none"), stroke (6-hex), stroke_width (**PIXELS**), size (stage units: ~0.04..0.06 micro-info, ~0.10 caption, ~0.50 display), align (0=left, 0.5=center, 1=right — or "left"|"center"|"right"), letter_spacing (**thousandths of em**: -20 tight, 80..120 wide — NOT 0.08!), line_spacing (multiplier, default 1.2), italic (-90..90), wrap ("none"|"word"|"smart"|"character"|"ellipsis"|"vertical"), wrap_at, writing ("horizontal"|"vertical"), auto_fit (0|1), split ("none"|"letters"|"words"|"lines"), stagger (seconds per split glyph/word/line), trim (0..1 — path trim draw-on works directly on text!), trim_begin (0..1), trim_offset, dash (**PIXELS**), dash_gap (**PIXELS**), path_ops (round/bloat/zigzag/offset/rough)',
    ],
    'Image & 2D p5.js Sketch (kind:"image", file:.png/.jpg/.webp/.svg/.js)': [
      'file (path to image, SVG, Lottie, or 2D p5.js `.js` sketch), space ("2d"), size (use `3.2154` for a 1:1 1920x1080 p5.js canvas aligned with `layer("Name").bounds`), opacity, blend, crop_left/crop_top/crop_right/crop_bottom, round. Header `// --track@name:Label,min,max,default` in `.js` exposes live Inspector sliders (`js_<name>`) readable in `draw()` via `<name>` or `params.<name>`.',
    ],
    'Video & Audio (kind:"video", file:.mp4/.mov/.mp3/.wav)': [
      'file, begin, speed (-100..100), time_remap, time_remap_loop, volume (0..2), beats (0..60 dB), audio_fx, mosh, mosh_with, mosh_at',
    ],
    'Camera (kind:"camera") & Light (kind:"light", file:"sun"|"point"|"spot")':
        [
          'Camera: x, y, z, rotate, rotate_x, rotate_y, opacity (0..1 blend), target (layer ID, 0=free), distance (0.05..100 frame size), perspective (0..100, 0=flat ortho, 50=standard, 100=ultra-wide dolly-zoom), depth_blur (0..100), focus (legacy: focal_length, projection, aperture, blur_level, shift_x/shift_y)',
          'Light: x, y, z, rotate, rotate_x, rotate_y, fill (color), intensity (0..100), falloff (0.01..1000), cone (1..89), shadows (0|1), shadow_softness (0..1), contact_shadows (0|1), sun_size, sun_halo, light_group (0..7)',
        ],
    'Signals (`signals` pipe)': [
      'Unix signals: set `signals` word on any layer (`<prop> <+|*|=> <lo> <hi> <wave|audio|beat|ref|solved|index|field> ...`).',
    ],
    'Stage (layer: 0) & Environment (kind:"environment")': [
      'behind ("colour"|"image"|"hdr"), background (6-hex or space-separated gradient hexes), background_gradient ("linear"|"radial"), background_angle, background_media, gradient_blend ("rgb"|"oklab"|"hue"|"steps"), room, hdr_file, tone_mapping ("pbr_neutral"|"agx"|"agx_punchy"|"aces"|"linear"), environment, environment_rotate, bpm, bpm_from, frame_rate, layer_length',
    ],
    '3D Materials (solid / extruded sheet)': [
      'shading ("lit"|"glass"|"filament_glass"|"lacquer"|"bubble"|"cloth"|"subsurface"|"shadow_catcher"|"holdout"), metallic, roughness, reflectance, ior (1..3), dispersion (0..0.5), swim, dark, vivid, clear_coat, clear_coat_roughness, sheen, thickness, anisotropy (-1..1), emissive, bevel, bevel_depth, use_scene_lights (0|1), depth_composite ("z_merge"|"layer"), light_group (0..7)',
    ],
  };
  final buf = StringBuffer(
    '# Motolii Exact Properties by Kind (use in `props: {...}`)\n\n',
  );
  for (final e in groups.entries) {
    buf.writeln('## ${e.key}');
    for (final line in e.value) {
      buf.writeln('- $line');
    }
    buf.writeln();
  }
  buf.writeln(
    'All properties are auto-routed between numeric/word engine storage; pre-flight validation catches any typo or range error in 0ms.',
  );
  return buf.toString();
}

/// Full `apply_ops` reference for `get_host_reference(topic:"ops")`.
const motoliiOpsReference = '''
# Motolii MCP `apply_ops` Reference

All ops inside one `apply_ops` call are pre-flight validated in 0ms and executed atomically as a single undo step.
Use `layer: 0` for Stage settings, `layer: -1` for the most recently added layer, or a numeric layer ID from `get_scene` / `created`.

## Recommended 1-Shot Pattern: `import_svg` OR `group` + Unified `props`
For crisp frames, corner crop marks, hairlines, grids, and vector ornament, prefer `op:"import_svg"` (`<svg viewBox="0 0 1920 1080">...</svg>`) with exact pixel strokes (`stroke-width="1.2"`).
For native layers, put ALL numeric & string properties in ONE flat `props` object (note `stroke_width` is in **PIXELS**, and uniform-stroke rectangles use `size: H, wide: W/H` instead of non-uniform `scale_x`/`scale_y`):
```json
{
  "ops": [
    {
      "op": "group",
      "name": "Frame HUD",
      "props": {"space": "2d"},
      "raise": 0,
      "children": [
        {
          "kind": "shape",
          "file": "rect",
          "props": {"name": "Border", "fill": "none", "stroke": "111111", "space": "2d", "size": 2.89, "wide": 1.778, "stroke_width": 1.5},
          "keys": [
            {"name": "trim", "at": 0.0, "value": 1.0, "ease": "Bezier 0.16 1 0.3 1"},
            {"name": "trim", "at": 0.45, "value": 0.0}
          ]
        },
        {
          "kind": "text",
          "props": {"name": "Label", "text": "01/04 · INDEX", "fill": "111111", "space": "2d", "x": -2.42, "y": 1.38, "size": 0.06, "align": "left", "letter_spacing": 80}
        }
      ]
    },
    {
      "op": "update",
      "layer": 2,
      "props": {"opacity": 0.9, "y": 0.1}
    }
  ],
  "previewTimes": [0.2, 0.6],
  "notice": "Added animated HUD"
}
```

## Stage Frame & Units
- Origin `(0, 0)` is center; `+x` RIGHT, `+y` UP.
- Always use exact `comp.left..right`, `comp.bottom..top`, `comp.safeLeft..safeTop`, and each layer's `rect` from the prompt or `get_scene`.
- Unit sizes at `scale_x = 1, scale_y = 1`: `shape` height = `size` (default `1.0`), width = `size * wide` (so a `W×H` rect with uniform stroke is `size: H, wide: W / H`; `scale_x`/`scale_y` or `tall` stretches stroke thickness unevenly); `image`/SVG height = `1.0`, width = `aspect`.
- `stroke_width`, `dash`, `dash_gap` are in **PIXELS** (e.g. `0.8..2` for crisp hairlines/frames, `6..12` for dashes — NEVER stage units like `0.006`).
- `path` (SVG `d` on `shape`) is in stage units around `(0,0)` with **`+y` DOWN** (opposite of layer `y`).
- `letter_spacing` is in **thousandths of an em** (`-20` tight display, `80..120` wide uppercase tracking — NEVER `0.08`). `round` is `0..0.5`.
- Hollow shapes MUST use `fill: "none"` (`""` renders default beige) + `stroke` + `stroke_width` (in px).
- `raise: -10` on a `group` moves the whole group + children behind the hero; `+10` brings forward.

## Supported Ops
`group`, `import_svg`, `add`, `update`, `set`, `say`, `raise`, `key`, `fx`, `create`, `pivot`, `explode`, `outline`, `remove`, `psd`, `select`, `time`, `play`, `undo`, `redo`, `reload_shelves`, `open_panel`, `later`.
Call `get_host_reference(topic:"props")` for the full property table by layer kind.
''';
