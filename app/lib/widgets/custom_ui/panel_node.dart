// Shared declarative JSON model for both Custom Tabs (shelves/panels/*.js) and
// Effect Custom Inspector Cards (<effect>.ui.js / TSL renderCard).
// 詳細: docs/design/custom_panels.md
import 'package:motolii/skin/panel_style.dart';
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/hex_color.dart' show colorOfHex, hexOfColor;
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/custom_ui/panel_interactive_widgets.dart'
    show CurvePoint, GradientStop, PickerPin;
import 'package:motolii/widgets/custom_ui/panel_ops.dart';
import 'package:motolii/widgets/custom_ui/panel_shader.dart'
    show PanelShaderSpec;
import 'package:motolii/widgets/overlays/action_hints.dart' show ActionHint;

export 'package:motolii/widgets/custom_ui/panel_interactive_widgets.dart'
    show CurvePoint, GradientStop, PickerPin;
export 'package:motolii/widgets/custom_ui/panel_ops.dart';
export 'package:motolii/widgets/custom_ui/panel_shader.dart'
    show PanelShaderSpec;
export 'package:motolii/widgets/custom_ui/panel_style.dart';

/// Metadata for one `.js` custom tab discovered under `shelves/panels/` or user `panels/`.
typedef PanelDescriptor = ({
  String name,
  String path,
  String about,
  String acts,
  String tone,
});

/// Parses `motolii_panels()` output (`name\tpath\tabout\tacts\ttone` per line).
List<PanelDescriptor> parsePanelList(String raw) {
  if (raw.trim().isEmpty) return const [];
  final out = <PanelDescriptor>[];
  for (final line in raw.split('\n')) {
    if (line.trim().isEmpty) continue;
    final p = line.split('\t');
    if (p.length < 2 || p[0].isEmpty || p[1].isEmpty) continue;
    out.add((
      name: p[0],
      path: p[1],
      about: p.length > 2 ? p[2] : '',
      acts: p.length > 3 && p[3].isNotEmpty ? p[3] : 'Panel',
      tone: p.length > 4 && p[4].isNotEmpty ? p[4] : 'accent',
    ));
  }
  return out;
}

/// Maps a semantic tone keyword (`accent`, `layout`, `blend`, `place`, `time`, `layer`)
/// to Motolii's skin tokens.
Color panelToneColor(String tone) => switch (tone) {
  'layout' => InspectorSkin.toneLayout,
  'blend' => InspectorSkin.toneBlend,
  'place' => InspectorSkin.tonePlace,
  'time' => InspectorSkin.toneTime,
  'layer' => InspectorSkin.toneLayer,
  'muted' => Grey.g56,
  _ => Accent.fill,
};

/// Parses a `#RGB`, `#RRGGBB`, or `#RRGGBBAA` user-supplied hex color string, or null when invalid.
Color? parseHexColor(String hex) => colorOfHex(hex.trim(), allowShort: true);

/// Maps a semantic tone keyword (`accent`, `layout`, `blend`, `place`, `time`, `layer`,
/// `muted`, `border`, `text`, `surface`) or `#RRGGBB` hex string to a [Color].
Color? resolveCanvasColor(String token) {
  if (token.isEmpty) return null;
  return switch (token) {
    'accent' => Accent.fill,
    'layout' => InspectorSkin.toneLayout,
    'blend' => InspectorSkin.toneBlend,
    'place' => InspectorSkin.tonePlace,
    'time' => InspectorSkin.toneTime,
    'layer' => InspectorSkin.toneLayer,
    'muted' => Grey.g56,
    'border' => Grey.g26,
    'text' => Grey.g91,
    'surface' => Grey.g15,
    'well' => InspectorSkin.well,
    _ => parseHexColor(token),
  };
}

String _hexRgb(Color c) => hexOfColor(c, upper: false);

/// Current Motolii skin tokens as `#rrggbb` strings for `ctx.theme` and SVG `var(--token)`.
Map<String, String> panelThemeHexMap() => {
  'accent': _hexRgb(Accent.fill),
  'layout': _hexRgb(InspectorSkin.toneLayout),
  'blend': _hexRgb(InspectorSkin.toneBlend),
  'place': _hexRgb(InspectorSkin.tonePlace),
  'time': _hexRgb(InspectorSkin.toneTime),
  'layer': _hexRgb(InspectorSkin.toneLayer),
  'muted': _hexRgb(Grey.g56),
  'border': _hexRgb(Grey.g26),
  'text': _hexRgb(Grey.g91),
  'surface': _hexRgb(Grey.g15),
  'well': _hexRgb(InspectorSkin.well),
};

final _svgVarPattern = RegExp(r'var\(--([a-zA-Z0-9_-]+)\)');

/// Replaces CSS custom properties like `var(--accent)` in inline SVG markup with the
/// active Motolii skin hex color so standard SVG stays skin-adaptive.
String resolveSvgThemeVars(String svg) {
  if (!svg.contains('var(--')) return svg;
  final map = panelThemeHexMap();
  return svg.replaceAllMapped(_svgVarPattern, (m) {
    final key = m.group(1) ?? '';
    return map[key] ?? m.group(0)!;
  });
}

/// One vector draw command inside a `ui.canvas(height, drawOps)` node.
/// Coordinates are normalized `0..1` relative to the canvas box.
class CanvasDrawOp {
  const CanvasDrawOp({
    required this.op,
    this.x = 0,
    this.y = 0,
    this.x2 = 0,
    this.y2 = 0,
    this.w = 0,
    this.h = 0,
    this.r = 0,
    this.cx1 = 0,
    this.cy1 = 0,
    this.cx2 = 0,
    this.cy2 = 0,
    this.start = 0,
    this.sweep = 0,
    this.strokeWidth = 1.2,
    this.alpha = 1.0,
    this.radius = 0,
    this.fill = '',
    this.stroke = '',
    this.text = '',
    this.align = 'left',
    this.points = const [],
  });

  final String op;
  final double x, y, x2, y2, w, h, r, cx1, cy1, cx2, cy2, start, sweep;
  final double strokeWidth, alpha, radius;
  final String fill, stroke, text, align;
  final List<(double, double)> points;

  static CanvasDrawOp? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final op = raw['op']?.toString() ?? '';
    if (op.isEmpty) return null;
    double numOr(String k, double fallback) => finiteNum(raw[k], fallback);
    final pts = <(double, double)>[];
    if (raw['points'] is List) {
      for (final p in raw['points'] as List) {
        if (p is List && p.length >= 2) {
          final px = finiteDouble(p[0]);
          final py = finiteDouble(p[1]);
          if (px != null && py != null) pts.add((px, py));
        } else if (p is Map) {
          final px = finiteDouble(p['x']);
          final py = finiteDouble(p['y']);
          if (px != null && py != null) pts.add((px, py));
        }
      }
    }
    return CanvasDrawOp(
      op: op,
      x: numOr('x', 0),
      y: numOr('y', 0),
      x2: numOr('x2', 0),
      y2: numOr('y2', 0),
      w: numOr('w', 0),
      h: numOr('h', 0),
      r: numOr('r', 0).clamp(0.0, 100.0).toDouble(),
      cx1: numOr('cx1', 0),
      cy1: numOr('cy1', 0),
      cx2: numOr('cx2', 0),
      cy2: numOr('cy2', 0),
      start: numOr('start', 0),
      sweep: numOr('sweep', 0),
      strokeWidth: numOr('width', 1.2).clamp(0.0, 64.0).toDouble(),
      alpha: numOr('alpha', 1.0).clamp(0.0, 1.0).toDouble(),
      radius: numOr('radius', 0).clamp(0.0, 256.0).toDouble(),
      fill: raw['fill']?.toString() ?? '',
      stroke: raw['stroke']?.toString() ?? '',
      text: raw['text']?.toString() ?? '',
      align: raw['align']?.toString() ?? 'left',
      points: pts,
    );
  }
}

/// One node in the declarative UI tree returned by `render(ctx)` or `renderCard(ctx)`.
class PanelNode {
  const PanelNode({
    required this.type,
    this.id = '',
    this.label = '',
    this.title = '',
    this.text = '',
    this.tone = '',
    this.unit = '',
    this.placeholder = '',
    this.tip = '',
    this.hints = const [],
    this.color = '',
    this.stringValue = '',
    this.numValue,
    this.boolValue,
    this.x = 0,
    this.y = 0,
    this.min,
    this.max,
    this.step,
    this.dec,
    this.def,
    this.size,
    this.height,
    this.cols = 3,
    this.accent = false,
    this.disabled = false,
    this.muted = false,
    this.bold = false,
    this.active = false,
    this.open = true,
    this.snap9 = false,
    this.multiline = false,
    this.lines = 1,
    this.options = const [],
    this.draw = const [],
    this.svg = '',
    this.src = '',
    this.fit = 'contain',
    this.look = '',
    this.trackColor = '',
    this.capColor = '',
    this.borderColor = '',
    this.align = '',
    this.inset,
    this.framed,
    this.style,
    this.shader,
    this.samples = const [],
    this.strikes = const [],
    this.playhead = 0.5,
    this.threshold,
    this.peakColor = '',
    this.steps = const [],
    this.activeStep = -1,
    this.rightValue,
    this.peak,
    this.segments = 16,
    this.horizontal = true,
    this.grid = true,
    this.curvePoints = const [],
    this.gradientStops = const [],
    this.pins = const [],
    this.children = const [],
  });

  final String type;
  final String id;
  final String label;
  final String title;
  final String text;
  final String tone;
  final String unit;
  final String placeholder;
  final String tip;
  final List<ActionHint> hints;
  final String color;
  final String stringValue;
  final double? numValue;
  final bool? boolValue;
  final double x;
  final double y;
  final double? min;
  final double? max;
  final double? step;
  final int? dec;
  final double? def;
  final double? size;
  final double? height;
  final int cols;
  final bool accent;
  final bool disabled;
  final bool muted;
  final bool bold;
  final bool active;
  final bool open;
  final bool snap9;
  final bool multiline;
  final int lines;
  final List<String> options;
  final List<CanvasDrawOp> draw;
  final String svg;
  final String src;
  final String fit;
  final String look;
  final String trackColor;
  final String capColor;
  final String borderColor;
  final String align;
  final double? inset;
  final bool? framed;
  final PanelStyle? style;
  final PanelShaderSpec? shader;
  final List<double> samples;
  final List<double> strikes;
  final double playhead;
  final double? threshold;
  final String peakColor;
  final List<double> steps;
  final int activeStep;
  final double? rightValue;
  final double? peak;
  final int segments;
  final bool horizontal;
  final bool grid;
  final List<CurvePoint> curvePoints;
  final List<GradientStop> gradientStops;
  final List<PickerPin> pins;
  final List<PanelNode> children;

  static PanelNode? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final type = raw['type']?.toString() ?? '';
    if (type.isEmpty) return null;
    final val = raw['value'];
    // Allow shorthand visual properties directly on `box` / controls as well as nested `style: { ... }`.
    final style =
        PanelStyle.fromJson(raw['style']) ??
        (type == 'box' ? PanelStyle.fromJson(raw) : null);
    final childList = <PanelNode>[
      if (raw['children'] is List)
        for (final c in raw['children'] as List) ?PanelNode.fromJson(c),
      if (raw['child'] is Map) ?PanelNode.fromJson(raw['child']),
    ];
    List<double> numList(Object? v) => [
      if (v is List)
        for (final item in v)
          if (finiteDouble(item) case final d?)
            d
          else if (item is bool)
            (item ? 1.0 : 0.0),
    ];
    final curvePts = <CurvePoint>[
      if (raw['points'] is List)
        for (final p in raw['points'] as List)
          if (p is Map)
            if ((finiteDouble(p['x']), finiteDouble(p['y'])) case (
              final px?,
              final py?,
            ))
              (x: px, y: py, label: p['label']?.toString() ?? '')
            else
              ...const <CurvePoint>[]
          else if (p is List && p.length >= 2)
            if ((finiteDouble(p[0]), finiteDouble(p[1])) case (
              final px?,
              final py?,
            ))
              (x: px, y: py, label: ''),
    ];
    final gradStops = <GradientStop>[
      if (raw['stops'] is List)
        for (final s in raw['stops'] as List)
          if (s is Map)
            if (finiteDouble(s['pos']) case final pos?)
              (pos: pos, color: s['color']?.toString() ?? '#ffffff'),
    ];
    final pinList = <PickerPin>[
      if (raw['pins'] is List)
        for (final p in raw['pins'] as List)
          if (p is Map)
            if ((finiteDouble(p['x']), finiteDouble(p['y'])) case (
              final px?,
              final py?,
            ))
              (
                id: p['id']?.toString() ?? p['label']?.toString() ?? '',
                label: p['label']?.toString() ?? '',
                x: px,
                y: py,
                color: p['color']?.toString() ?? '',
                active: p['active'] == true,
              ),
    ];
    final (minVal, maxVal) = normalizeMinMax(raw['min'], raw['max']);
    return PanelNode(
      type: type,
      id: raw['id']?.toString() ?? '',
      label: raw['label']?.toString() ?? '',
      title: raw['title']?.toString() ?? '',
      text: raw['text']?.toString() ?? '',
      tone: raw['tone']?.toString() ?? '',
      unit: raw['unit']?.toString() ?? '',
      placeholder: raw['placeholder']?.toString() ?? '',
      tip: raw['tip']?.toString() ?? '',
      hints: ActionHint.parseNodeHints(raw),
      color: raw['color']?.toString() ?? (val is String ? val : ''),
      stringValue: val is String ? val : '',
      numValue: finiteDouble(val),
      boolValue: val is bool ? val : null,
      x: finiteNum(raw['x'], 0.0),
      y: finiteNum(raw['y'], 0.0),
      min: minVal,
      max: maxVal,
      step: finiteDouble(raw['step']),
      dec: finiteIntOpt(raw['dec'])?.clamp(0, 6),
      def: finiteDouble(raw['def']),
      size: finiteDouble(raw['size'])?.clamp(0.0, 1000.0).toDouble(),
      height: positiveHeight(raw['height']),
      cols: finiteInt(
        raw['cols'],
        type == 'sequencer' ? 8 : 3,
        min: 1,
        max: 16,
      ),
      accent: raw['accent'] == true,
      disabled: raw['disabled'] == true,
      muted: raw['muted'] == true,
      bold: raw['bold'] == true,
      active: raw['active'] == true,
      open: raw['open'] != false,
      snap9: raw['snap9'] == true,
      multiline: raw['multiline'] == true,
      lines: finiteInt(raw['lines'], 1, min: 1, max: 20),
      options: [
        if (raw['options'] is List)
          for (final o in raw['options'] as List) o.toString(),
      ],
      draw: [
        if (raw['draw'] is List)
          for (final d in raw['draw'] as List) ?CanvasDrawOp.fromJson(d),
      ],
      svg: raw['svg']?.toString() ?? '',
      src: raw['src']?.toString() ?? '',
      fit: raw['fit']?.toString() ?? 'contain',
      look: raw['look']?.toString() ?? '',
      trackColor: raw['trackColor']?.toString() ?? '',
      capColor: raw['capColor']?.toString() ?? '',
      borderColor: raw['borderColor']?.toString() ?? '',
      align: raw['align']?.toString() ?? '',
      inset: finiteDouble(raw['inset'])?.clamp(0.0, 200.0).toDouble(),
      framed: raw['framed'] is bool ? raw['framed'] as bool : null,
      style: style,
      shader: type == 'shader' ? PanelShaderSpec.fromJson(raw) : null,
      samples: numList(raw['samples']),
      strikes: numList(raw['strikes']),
      playhead: finiteNum(raw['playhead'], 0.5),
      threshold: finiteDouble(raw['threshold']),
      peakColor: raw['peakColor']?.toString() ?? '',
      steps: numList(raw['steps']),
      activeStep: finiteInt(raw['activeStep'], -1),
      rightValue: finiteDouble(raw['right']),
      peak: finiteDouble(raw['peak']),
      segments: finiteInt(raw['segments'], 16, min: 6, max: 32),
      horizontal: raw['horizontal'] != false,
      grid: raw['grid'] != false,
      curvePoints: curvePts,
      gradientStops: gradStops,
      pins: pinList,
      children: childList,
    );
  }
}

/// Parsed result of `motolii_panel_render`.
/// `liveFrame` / `liveDrag` indicate whether the panel wants automatic rebuilds
/// during playback or live stage/inspector drags (zero-cost when false).
typedef PanelRenderResult = ({
  PanelNode? root,
  Object? about,
  bool liveFrame,
  bool liveDrag,
  String? error,
});

bool _hasLiveVisualNode(PanelNode node) {
  if (node.type == 'waveform' ||
      node.type == 'vu' ||
      node.type == 'meter' ||
      node.type == 'shader') {
    return true;
  }
  for (final child in node.children) {
    if (_hasLiveVisualNode(child)) return true;
  }
  return false;
}

PanelRenderResult parsePanelRenderResponse(String rawJson) {
  final env = decodePanelRpcEnvelope(
    rawJson,
    invalidMessage: 'Invalid panel response',
    failedMessage: 'Panel render failed',
    parseErrorPrefix: 'Panel JSON parse error',
  );
  if (env.error != null || env.body == null) {
    return (
      root: null,
      about: null,
      liveFrame: false,
      liveDrag: false,
      error: env.error,
    );
  }
  final decoded = env.body!;
  final uiRaw = decoded['ui'];
  final root = PanelNode.fromJson(uiRaw);
  if (root == null) {
    return (
      root: null,
      about: null,
      liveFrame: false,
      liveDrag: false,
      error: 'render(ctx) must return a UI node object',
    );
  }
  final uiMap = uiRaw is Map ? uiRaw : const <Object?, Object?>{};
  final aboutRaw = decoded['about'] ?? uiMap['about'];
  final liveFlag = decoded['live'] == true || uiMap['live'] == true;
  final watchRaw = decoded['watch'] ?? uiMap['watch'];
  final watches = <String>{
    if (watchRaw is List)
      for (final w in watchRaw) w.toString().toLowerCase(),
  };
  final liveFrame =
      liveFlag ||
      watches.contains('frame') ||
      watches.contains('time') ||
      watches.contains('audio') ||
      _hasLiveVisualNode(root);
  final liveDrag =
      liveFlag || watches.contains('drag') || watches.contains('live');
  return (
    root: root,
    about: aboutRaw,
    liveFrame: liveFrame,
    liveDrag: liveDrag,
    error: null,
  );
}

/// Parsed result of `motolii_panel_action`.
typedef PanelActionResult = ({
  Map<String, Object?>? state,
  List<PanelOp> ops,
  String? notice,
  String? error,
});

PanelActionResult parsePanelActionResponse(String rawJson) {
  final env = decodePanelRpcEnvelope(
    rawJson,
    invalidMessage: 'Invalid panel action response',
    failedMessage: 'Panel action failed',
    parseErrorPrefix: 'Panel action JSON parse error',
  );
  if (env.error != null || env.body == null) {
    return (state: null, ops: const [], notice: null, error: env.error);
  }
  final res = env.body!['result'];
  if (res is! Map) {
    return (state: null, ops: const [], notice: null, error: null);
  }
  final stRaw = res['state'];
  final Map<String, Object?>? st = stRaw is Map
      ? {for (final e in stRaw.entries) e.key.toString(): e.value}
      : null;
  final ops = <PanelOp>[
    if (res['ops'] is List)
      for (final item in res['ops'] as List) ?PanelOp.fromJson(item),
  ];
  return (state: st, ops: ops, notice: res['notice']?.toString(), error: null);
}

/// Parsed result of `motolii_card_ui_render`: supports `{ hide?, surface?, ui }`
/// or a bare `PanelNode` directly.
typedef CardUiRenderResult = ({
  PanelNode? root,
  Set<String> hide,
  PanelStyle? surface,
  String? error,
});

CardUiRenderResult parseCardUiRenderResponse(String rawJson) {
  final env = decodePanelRpcEnvelope(
    rawJson,
    invalidMessage: 'Invalid card UI response',
    failedMessage: 'Card UI render failed',
    parseErrorPrefix: 'Card UI JSON error',
  );
  if (env.error != null || env.body == null) {
    return (root: null, hide: const {}, surface: null, error: env.error);
  }
  final payload = env.body!['ui'];
  if (payload is Map && payload.containsKey('ui')) {
    final hide = <String>{
      if (payload['hide'] is List)
        for (final h in payload['hide'] as List) h.toString(),
    };
    final surface = PanelStyle.fromJson(payload['surface']);
    final root = PanelNode.fromJson(payload['ui']);
    return (
      root: root,
      hide: hide,
      surface: surface,
      error: root == null ? 'Card UI `ui` field must be a UI node' : null,
    );
  }
  final root = PanelNode.fromJson(payload);
  return (
    root: root,
    hide: const {},
    surface: null,
    error: root == null ? 'renderCard(ctx) must return a UI node' : null,
  );
}

/// Parsed result of `motolii_card_ui_action`:
/// `{ set?: { param: num }, say?: { param: word }, state?: { key: val }, ops?: PanelOp[], notice?: string }`.
typedef CardUiActionResult = ({
  Map<String, double> set,
  Map<String, String> say,
  Map<String, Object?>? state,
  List<PanelOp> ops,
  String? notice,
  String? error,
});

CardUiActionResult parseCardUiActionResponse(String rawJson) {
  final env = decodePanelRpcEnvelope(
    rawJson,
    invalidMessage: 'Invalid card action',
    failedMessage: 'Card action failed',
    parseErrorPrefix: 'Card action JSON error',
  );
  if (env.error != null || env.body == null) {
    return (
      set: const {},
      say: const {},
      state: null,
      ops: const [],
      notice: null,
      error: env.error,
    );
  }
  final res = env.body!['result'];
  if (res is! Map) {
    return (
      set: const {},
      say: const {},
      state: null,
      ops: const [],
      notice: null,
      error: null,
    );
  }
  final setMap = <String, double>{};
  if (res['set'] is Map) {
    for (final e in (res['set'] as Map).entries) {
      if (finiteDouble(e.value) case final d?) {
        setMap[e.key.toString()] = d;
      }
    }
  }
  final sayMap = <String, String>{};
  if (res['say'] is Map) {
    for (final e in (res['say'] as Map).entries) {
      sayMap[e.key.toString()] = e.value?.toString() ?? '';
    }
  }
  Map<String, Object?>? st;
  if (res['state'] is Map) {
    st = {
      for (final e in (res['state'] as Map).entries) e.key.toString(): e.value,
    };
  }
  final ops = <PanelOp>[
    if (res['ops'] is List)
      for (final item in res['ops'] as List) ?PanelOp.fromJson(item),
  ];
  return (
    set: setMap,
    say: sayMap,
    state: st,
    ops: ops,
    notice: res['notice']?.toString(),
    error: null,
  );
}
