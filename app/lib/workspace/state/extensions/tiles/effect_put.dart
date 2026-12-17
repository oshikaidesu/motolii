// Puts an empty effect, or an empty expression, on the selected layer with its code open on its card. It gives the user
// somewhere to paste code found on the net (an ISF effect, or a .js with each(), see engine/document/scripts/expressions.h).
// The file is written fresh on each press, in the user's programs folder where a layer's own copy lives (effect_code_cards.dart),
// so what is typed belongs to that layer alone.
import 'package:motolii/bridge/engine_paths.dart' show motoliiOwn;
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/inspector/cards/text/text_ranges.dart' show isRegexRule;
import 'package:motolii/inspector/signal_pipes.dart'
    show generateJsFromSignalPipe, parseSignalLines, updateSignalLine;
import 'package:motolii/base/bounded_map.dart' show putBounded;
import 'package:motolii/storage/io/disk.dart' show modifiedOf, readText;
import 'package:motolii/storage/shelf/shelf_disk.dart'
    show makeFolder, writeText;
import 'package:motolii/workspace/state/extensions/tiles/effect_code_cards.dart'
    show codeSource, codeTitleOf, showCodeCell;
import 'package:motolii/workspace/state/effects.dart';
import 'package:motolii/workspace/state/document/engine_access.dart'
    show projectOpen;
import 'package:motolii/workspace/state/extensions/tiles/tile_review.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

// Left as it is, this effect changes nothing.
const _isf = '''/*{
	"DESCRIPTION": "Empty: the picture as it is. Paste an ISF effect over this",
	"ISFVSN": "2",
	"CATEGORIES": ["Custom"],
	"INPUTS": [
		{ "NAME": "inputImage", "TYPE": "image" }
	]
}*/

void main() {
	gl_FragColor = IMG_THIS_PIXEL(inputImage);
}
''';

const _wgsl =
    '''// Shader: GPU pixel shader (WebGPU WGSL — edit knobs in Knobs struct)
struct Knobs {
  @auto resolution: vec2<f32>,
  @auto time: f32,
  @range(0, 1, 0.01, 0.0) amount: f32,
};
@group(0) @binding(0) var srcTex: texture_2d<f32>;
@group(0) @binding(1) var srcSamp: sampler;
@group(0) @binding(2) var<uniform> u: Knobs;

@fragment fn main(@builtin(position) frag: vec4<f32>,
                  @location(0) uv: vec2<f32>) -> @location(0) vec4<f32> {
  let c = textureSampleLevel(srcTex, srcSamp, uv, 0.0);
  return mix(c, vec4<f32>(c.a - c.rgb, c.a), u.amount);
}
''';

const _wgslMesh = '''// Mesh Deform: GPU @compute vertex deformer (auto-subdivides 2D image/video/text)
// --stateful
struct Knobs {
  @auto time: f32,
  @auto dt: f32,
  @auto vertexCount: f32,
  @auto reset: f32,
  @auto audio: vec4f,
  @auto grid: vec2f,
  @range(0, 0.5, 0.005, 0.08) wave: f32,
  @range(0, 6, 0.05, 2.5) speed: f32,
  @range(0, 2, 0.01, 0.3) audioBoost: f32,
};
@group(0) @binding(0) var<uniform> k: Knobs;
@group(0) @binding(2) var<storage, read_write> shape_points: array<f32>;
@group(0) @binding(4) var<storage, read_write> shape_uvs: array<f32>;
@group(0) @binding(6) var<storage, read_write> points: array<f32>;
@group(0) @binding(8) var<storage, read_write> shape_normals: array<f32>;
@group(0) @binding(10) var<storage, read_write> normals: array<f32>;
@group(0) @binding(12) var<storage, read_write> shape_tangents: array<f32>;
@group(0) @binding(14) var<storage, read_write> state: array<vec4f>;
@group(0) @binding(16) var<storage, read_write> prev_state: array<vec4f>;

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) id: vec3u) {
  let i = id.x;
  if (3u * i + 2u >= arrayLength(&points)) { return; }
  let p = vec3f(shape_points[3u * i], shape_points[3u * i + 1u], shape_points[3u * i + 2u]);
  let n = vec3f(shape_normals[3u * i], shape_normals[3u * i + 1u], shape_normals[3u * i + 2u]);
  let uv = vec2f(shape_uvs[2u * i], shape_uvs[2u * i + 1u]);
  let amp = k.wave + k.audio.x * k.audioBoost * 0.15;
  let disp = sin(uv.x * 8.0 + k.time * k.speed) * cos(uv.y * 6.0 - k.time * k.speed * 0.7) * amp;
  let outP = p + n * disp;
  points[3u * i] = outP.x;
  points[3u * i + 1u] = outP.y;
  points[3u * i + 2u] = outP.z;
  normals[3u * i] = n.x;
  normals[3u * i + 1u] = n.y;
  normals[3u * i + 2u] = n.z;
  state[i] = vec4f(disp, prev_state[i].x, 0.0, 0.0);
}
''';

const _js = '''// Motion: procedural JS each(i, n, t, k, at) — audio / stage / layer() available
// --track@amp:Amount,-1,1,0,0.01

// i: copy/child index, n: count, t: seconds, k: knobs. Return x y z size rotate opacity…
function each(i, n, t, k, at) {
  return { y: Math.sin(t * 2 * Math.PI) * k.amp };
}
''';

/// Puts an empty effect (WGSL pixel shader when [wgsl], GPU mesh deformer when
/// [wgsl] && [mesh], else ISF), or an empty JS expression if [expression], with
/// its code open. With no layer selected it goes on a new layer, as the shelf's
/// other effects do. [told] receives the reason it was refused, or '' once it
/// was taken.
void emptyPut(
  WorkspaceController ws, {
  required bool expression,
  bool wgsl = false,
  bool mesh = false,
  void Function(String why)? told,
}) {
  if (!projectOpen(ws)) return;
  final dir =
      '$motoliiOwn/programs/fx/${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
  final file = expression
      ? '$dir/motion.js'
      : (wgsl
            ? '$dir/${mesh ? 'mesh_points.wgsl' : 'shader.wgsl'}'
            : '$dir/Empty.fs');
  makeFolder(dir);
  writeText(
    file,
    expression ? _js : (wgsl ? (mesh ? _wgslMesh : _wgsl) : _isf),
  );
  putEffectFile(ws, file, expression: expression, told: told, open: true);
}

final _textStylesFn = RegExp(r'\bfunction\s+textStyles\s*\(|\btextStyles\s*=');
final _hasTextStylesCache = <String, (int, bool)>{};

bool _fileHasTextStyles(String word) {
  final src = codeSource(word);
  if (!src.endsWith('.js') && !src.endsWith('.mjs')) return false;
  final stamp = modifiedOf(src)?.microsecondsSinceEpoch ?? -1;
  if (stamp < 0) return false;
  final hit = _hasTextStylesCache[src];
  if (hit != null && hit.$1 == stamp) return hit.$2;
  final found = _textStylesFn.hasMatch(readText(src) ?? '');
  putBounded(_hasTextStylesCache, src, (stamp, found), maxEntries: 128);
  return found;
}

String? _existingTextStyleExprTitle(WorkspaceController ws, int layerId) {
  final m = ws.inside;
  if (m == null) return null;
  for (final slot in const ['fx', 'script']) {
    for (final w in WorkspaceController.fxFiles(m.word(layerId, slot))) {
      if (_fileHasTextStyles(w)) {
        return slot == 'script' ? 'Script' : codeTitleOf(w);
      }
    }
  }
  return null;
}

/// True when [layerId] already has an attached JS expression defining `textStyles(...)`.
bool hasTextStyleExpression(WorkspaceController ws, int? layerId) =>
    layerId != null && _existingTextStyleExprTitle(ws, layerId) != null;

/// Opens an existing `textStyles()` expression on the selected text layer in the Code tab,
/// or creates and attaches a concise `styleRule(...)` template seeded with [activeScope].
void textStyleExpressionPut(
  WorkspaceController ws, {
  String? activeScope,
  void Function(String why)? told,
}) {
  if (!projectOpen(ws)) return;
  final t = ws.selected;
  if (t != null) {
    final existing = _existingTextStyleExprTitle(ws, t);
    if (existing != null) {
      showCodeCell(ws, existing, tab: 'code');
      return;
    }
  }
  final scope = activeScope?.trim();
  final targetExpr =
      scope != null &&
          isRegexRule(scope) &&
          !scope.contains('\n') &&
          !scope.contains('\r')
      ? scope
      : (scope != null && scope.isNotEmpty
            ? "'@${scope.replaceAll("'", r"\'")}'"
            : r'/\d+/');
  final template =
      '''// Text Styles: dynamic text_styles rules via textStyles(t, k, value)

// t: seconds, k: knobs (k.text = text), value: existing text_styles
function textStyles(t, k, value) {
  const pulse = Math.round(115 + 15 * Math.sin(t * 4));
  return [
    value,
    styleRule($targetExpr, { size: pulse, color: '#ff8a3d' }),
  ];
}
''';
  final dir =
      '$motoliiOwn/programs/fx/${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
  final file = '$dir/text_styles.js';
  makeFolder(dir);
  writeText(file, template);
  putEffectFile(ws, file, expression: true, told: told, open: true);
}

/// Promotes the signal pipe at [lineIndex] on the selected layer into a clean JS `each()` cell,
/// mutes the original signal line non-destructively, and opens the new cell in the Code tab.
void promoteSignalToJs(
  WorkspaceController ws,
  int lineIndex,
  String rawSignals, {
  void Function(String why)? told,
}) {
  if (!projectOpen(ws)) return;
  final m = ws.inside;
  final t = ws.selected;
  if (m == null || t == null) return;
  final lines = parseSignalLines(rawSignals);
  final match = lines.where((l) => l.index == lineIndex).firstOrNull;
  final pipe = match?.pipe;
  if (pipe == null) return;
  final layerNames = {for (final l in ws.layers) l.id: l.name};
  final code = generateJsFromSignalPipe(pipe, layerNames: layerNames);
  final slug = pipe.prop.replaceAll(RegExp(r'[^a-zA-Z0-9_]+'), '_');
  final dir =
      '$motoliiOwn/programs/fx/${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
  final file = '$dir/signal_$slug.js';
  makeFolder(dir);
  writeText(file, code);
  final muted = updateSignalLine(
    rawSignals,
    lineIndex,
    pipe.copyWith(muted: true),
  );
  m.later('say', layer: t, name: 'signals', word: muted);
  putEffectFile(ws, file, expression: true, told: told, open: true);
}

/// Attaches a Group(Each) procedural JS motion template on the selected group and opens it in Code.
void groupMotionExpressionPut(
  WorkspaceController ws, {
  void Function(String why)? told,
}) {
  if (!projectOpen(ws)) return;
  const template =
      '''// Group Motion: procedural each(i, n, t, k, at) over child layers
// --track@amp:Amount,-1,1,0.18,0.01
// --track@step:Step,0,2,0.15,0.01
// --track@speed:Speed,0,4,1.0,0.05

function each(i, n, t, k, at) {
  const phase = t * k.speed - i * k.step;
  const wave = Math.sin(2 * Math.PI * phase);
  return {
    y: wave * k.amp,
    rotate: wave * 8,
  };
}
''';
  final dir =
      '$motoliiOwn/programs/fx/${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
  final file = '$dir/group_motion.js';
  makeFolder(dir);
  writeText(file, template);
  putEffectFile(ws, file, expression: true, told: told, open: true);
}

/// Puts an effect file (an expression file if [expression]) on the selected layer. [open] opens its code in the Code tab.
/// With no layer selected, an effect goes on a new adjustment layer and an expression on a new layer of its own.
/// [told] receives the reason it was refused, or '' once it was taken.
void putEffectFile(
  WorkspaceController ws,
  String file, {
  required bool expression,
  void Function(String why)? told,
  bool open = false,
}) {
  final m = ws.inside;
  if (m == null) return;
  final t = ws.selected;
  final (word, title) = _said(t == null ? '' : m.word(t, 'fx'), file);
  if (open) showCodeCell(ws, title); // (its cell in the Code tab)
  if (t == null) {
    return expression
        ? ws.whole('rect', (m) => m.later('fx_file', layer: -1, word: word))
        : ws.adjustment(word);
  }
  ws.after(m.later('fx_file', layer: t, word: word), (done, why) {
    told?.call(done ? '' : why);
    ws.reread();
  });
}

/// Returns the file name to use among the layer's effects [fx], and the title of its card.
/// If the layer already has an effect of that name, it is renamed as the engine's Duplicate does ("Empty~2.fs",
/// doc_fx_duplicate). That happens for the same file, and for an empty effect beside an empty expression, which are
/// both titled Empty. Its values and title are then its own, because the engine finds a card by its title
/// (doc_fx_eye), and fx_file would otherwise remove the existing effect of the same name.
(String, String) _said(String fx, String file) {
  final title = codeTitleOf(file),
      stem = TileReview.knobStem(file).toLowerCase();
  final stems = {
    for (final w in WorkspaceController.fxFiles(fx))
      TileReview.knobStem(w).toLowerCase(),
  };
  if (!stems.contains(stem)) return (file, title);
  var n = 2;
  while (stems.contains('${stem}_$n')) {
    n++;
  }
  final dot = file.lastIndexOf('.');
  return ('${file.substring(0, dot)}~$n${file.substring(dot)}', '$title $n');
}
