// Single source of truth for Motolii's engine layer properties (derived from
// engine/document/kinds.h): powers MCP instructions, unified `props` routing,
// CSS/AE/Figma alias normalization, and 0ms pre-flight validation with suggestions.
import 'package:motolii/widgets/custom_ui/panel_node.dart'
    show PanelKeySpec, PanelOp;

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

const _allKinds = {
  'video',
  'image',
  'text',
  'solid',
  'shape',
  'camera',
  'light',
  'environment',
  'behaviour',
};
const _docKinds = {
  'video',
  'image',
  'text',
  'solid',
  'shape',
  'camera',
  'light',
  'environment',
};
const _visibleKinds = {'video', 'image', 'text', 'solid', 'shape'};
const _placedKinds = {
  'video',
  'image',
  'text',
  'solid',
  'shape',
  'camera',
  'light',
  'behaviour',
};
const _sheetKinds = {'text', 'shape', 'image'};
const _videoSheetKinds = {'video', 'image', 'text', 'shape'};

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
  'relate',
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

/// Valid `kind` values for `add`.
const motoliiValidKinds = {
  'shape',
  'text',
  'image',
  'solid',
  'video',
  'sound',
  'camera',
  'light',
  'environment',
  'behaviour',
};

const motoliiValidBehaviours = {
  'oscillator',
  'noise',
  'random',
  'stagger',
  'relate',
};

/// Valid built-in shape subtypes for `add(kind: "shape", file: ...)`.
const motoliiValidShapes = {
  'rect',
  'circle',
  'polygon',
  'star',
  'line',
  'null',
  'ring',
  'arc',
  'arrow',
  'squircle',
  'cog',
  'path',
  'spiral',
  'chamfer',
  'wave',
};

/// Valid built-in solid subtypes for `add(kind: "solid", file: ...)`.
const motoliiValidSolids = {'ring', 'gem', 'cube', 'ball', 'sketch'};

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

const _headShapeWords = {
  'arrow',
  'circle',
  'box',
  'chevron',
  'bar',
  't_line',
  'square',
  'square_filled',
  'diamond',
  'diamond_filled',
  'arrow_hollow',
  'arrow_filled',
  'circle_hollow',
  'circle_filled',
  'teardrop_hollow',
  'teardrop_filled',
};

const _blendWords = {
  'normal',
  'add',
  'multiply',
  'screen',
  'darken',
  'lighten',
  'overlay',
  'soft_light',
  'hard_light',
  'color_dodge',
  'color_burn',
  'difference',
  'exclusion',
  'hue',
  'saturation',
  'color',
  'luminosity',
  'linear_burn',
  'linear_light',
  'vivid_light',
  'pin_light',
  'darker_color',
  'lighter_color',
  'subtract',
  'divide',
};

/// Canonical engine properties mirrored from `engine/document/kinds.h`.
final Map<String, MotoliiPropSpec> motoliiPropSpecs = {
  for (final s in _propSpecList) s.name: s,
};

final _propSpecList = <MotoliiPropSpec>[
  // Transform
  MotoliiPropSpec(
    'x',
    isWord: false,
    kinds: _placedKinds,
    low: -1e4,
    high: 1e4,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'y',
    isWord: false,
    kinds: _placedKinds,
    low: -1e4,
    high: 1e4,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'z',
    isWord: false,
    kinds: _allKinds,
    low: -1e4,
    high: 1e4,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'rotate',
    isWord: false,
    kinds: _placedKinds,
    low: -1e6,
    high: 1e6,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'rotate_x',
    isWord: false,
    kinds: _placedKinds,
    low: -1e6,
    high: 1e6,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'rotate_y',
    isWord: false,
    kinds: _placedKinds,
    low: -1e6,
    high: 1e6,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'scale_x',
    isWord: false,
    kinds: _visibleKinds,
    low: -1e4,
    high: 1e4,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'scale_y',
    isWord: false,
    kinds: _visibleKinds,
    low: -1e4,
    high: 1e4,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'scale_z',
    isWord: false,
    kinds: _visibleKinds,
    low: -1e4,
    high: 1e4,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'size',
    isWord: false,
    kinds: {..._visibleKinds, 'behaviour'},
    low: 1e-3,
    high: 1e4,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'anchor_x',
    isWord: false,
    kinds: _visibleKinds,
    low: -100,
    high: 100,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'anchor_y',
    isWord: false,
    kinds: _visibleKinds,
    low: -100,
    high: 100,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'anchor_z',
    isWord: false,
    kinds: _visibleKinds,
    low: -100,
    high: 100,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'opacity',
    isWord: false,
    kinds: {..._visibleKinds, 'behaviour'},
    low: 0,
    high: 1,
    keyframeable: true,
  ),

  // Identity / Hierarchy / Visibility / Blending / Space
  MotoliiPropSpec('name', isWord: true, kinds: _placedKinds),
  MotoliiPropSpec(
    'space',
    isWord: true,
    kinds: _visibleKinds,
    enumWords: {'2d', '2.5d', '3d'},
  ),
  MotoliiPropSpec(
    'blend',
    isWord: true,
    kinds: _visibleKinds,
    enumWords: _blendWords,
  ),
  MotoliiPropSpec(
    'visible',
    isWord: false,
    kinds: _placedKinds,
    low: 0,
    high: 1,
  ),
  MotoliiPropSpec('solo', isWord: false, kinds: _allKinds, low: 0, high: 1),
  MotoliiPropSpec('lock', isWord: false, kinds: _allKinds, low: 0, high: 1),
  MotoliiPropSpec(
    'order',
    isWord: false,
    kinds: _allKinds,
    low: -1e9,
    high: 1e9,
  ),
  MotoliiPropSpec('parent', isWord: false, kinds: _allKinds, low: 0, high: 1e9),
  MotoliiPropSpec(
    'parent_rotate',
    isWord: false,
    kinds: _allKinds,
    low: 0,
    high: 2,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'parent_size',
    isWord: false,
    kinds: _allKinds,
    low: 0,
    high: 2,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'label',
    isWord: true,
    kinds: _allKinds,
    enumWords: {
      'auto',
      'rose',
      'orange',
      'yellow',
      'lime',
      'green',
      'mint',
      'aqua',
      'sky',
      'blue',
      'periwinkle',
      'orchid',
      'magenta',
      'red',
      'tangerine',
      'azure',
      'teal',
    },
  ),

  // Clip / Matte / Crop
  MotoliiPropSpec('clip', isWord: false, kinds: _visibleKinds, low: 0, high: 1),
  MotoliiPropSpec(
    'group_mask',
    isWord: true,
    kinds: {'shape'},
    enumWords: {'none', 'mask', 'exclude'},
  ),
  MotoliiPropSpec(
    'clip_matte',
    isWord: true,
    kinds: _visibleKinds,
    enumWords: {'alpha', 'luma'},
  ),
  MotoliiPropSpec(
    'clip_invert',
    isWord: false,
    kinds: _visibleKinds,
    low: 0,
    high: 1,
  ),
  MotoliiPropSpec(
    'clip_feather',
    isWord: false,
    kinds: _visibleKinds,
    low: 0,
    high: 500,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'crop_left',
    isWord: false,
    kinds: _visibleKinds,
    low: 0,
    high: 0.95,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'crop_top',
    isWord: false,
    kinds: _visibleKinds,
    low: 0,
    high: 0.95,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'crop_right',
    isWord: false,
    kinds: _visibleKinds,
    low: 0,
    high: 0.95,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'crop_bottom',
    isWord: false,
    kinds: _visibleKinds,
    low: 0,
    high: 0.95,
    keyframeable: true,
  ),

  // Timing
  MotoliiPropSpec('start', isWord: false, kinds: _docKinds, low: 0, high: 1e6),
  MotoliiPropSpec(
    'duration',
    isWord: false,
    kinds: _docKinds,
    low: 1e-3,
    high: 1e6,
  ),
  MotoliiPropSpec(
    'begin',
    isWord: false,
    kinds: _videoSheetKinds,
    low: 0,
    high: 1e6,
  ),
  MotoliiPropSpec(
    'speed',
    isWord: false,
    kinds: _visibleKinds,
    low: -100,
    high: 100,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'speed_hold',
    isWord: true,
    kinds: _visibleKinds,
    enumWords: {'start', 'now', 'end'},
  ),
  MotoliiPropSpec(
    'time_remap',
    isWord: false,
    kinds: _visibleKinds,
    low: 0,
    high: 1e6,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'time_remap_loop',
    isWord: true,
    kinds: _visibleKinds,
    enumWords: {'none', 'cycle', 'pingpong', 'offset'},
  ),
  MotoliiPropSpec(
    'frame_rate',
    isWord: false,
    kinds: {..._visibleKinds, 'stage'},
    low: 0,
    high: 240,
  ),

  // Scripts & FX
  MotoliiPropSpec(
    'script',
    isWord: true,
    kinds: {
      'video',
      'image',
      'text',
      'shape',
      'solid',
      'stage',
      'camera',
      'light',
      'behaviour',
    },
  ),
  MotoliiPropSpec(
    'fx',
    isWord: true,
    kinds: {'video', 'image', 'text', 'shape', 'solid', 'camera'},
  ),
  MotoliiPropSpec(
    'fx_off',
    isWord: true,
    kinds: {'video', 'image', 'text', 'shape', 'solid', 'camera'},
  ),
  MotoliiPropSpec(
    'file',
    isWord: true,
    kinds: {'video', 'image', 'solid', 'text'},
  ),

  // Fill / Stroke / Gradient / Arrows / Dash
  MotoliiPropSpec(
    'fill',
    isWord: true,
    kinds: {'text', 'solid', 'shape', 'light'},
  ),
  MotoliiPropSpec('fill_media', isWord: true, kinds: {'shape'}),
  MotoliiPropSpec('stroke', isWord: true, kinds: _sheetKinds),
  MotoliiPropSpec('strokes', isWord: true, kinds: _sheetKinds),
  MotoliiPropSpec(
    'stroke_width',
    isWord: false,
    kinds: _sheetKinds,
    low: 0,
    high: 1000,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'stroke_align',
    isWord: true,
    kinds: _sheetKinds,
    enumWords: {'center', 'inside', 'outside'},
  ),
  MotoliiPropSpec(
    'cap',
    isWord: true,
    kinds: _sheetKinds,
    enumWords: {'butt', 'round', 'square'},
  ),
  MotoliiPropSpec(
    'join',
    isWord: true,
    kinds: _sheetKinds,
    enumWords: {'miter', 'round', 'bevel'},
  ),
  MotoliiPropSpec(
    'dash',
    isWord: false,
    kinds: _sheetKinds,
    low: 0,
    high: 1000,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'dash_gap',
    isWord: false,
    kinds: _sheetKinds,
    low: 0,
    high: 1000,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'dash_offset',
    isWord: false,
    kinds: _sheetKinds,
    low: -1e4,
    high: 1e4,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'gradient',
    isWord: true,
    kinds: {'text', 'shape'},
    enumWords: {'linear', 'radial'},
  ),
  MotoliiPropSpec(
    'gradient_angle',
    isWord: false,
    kinds: {'text', 'shape'},
    low: -1e6,
    high: 1e6,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'gradient_scale',
    isWord: false,
    kinds: {'text', 'shape'},
    low: 0.01,
    high: 100,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'gradient_spread',
    isWord: true,
    kinds: {'text', 'shape'},
    enumWords: {'pad', 'reflect', 'repeat'},
  ),
  MotoliiPropSpec(
    'gradient_blend',
    isWord: true,
    kinds: {'text', 'shape', 'stage', 'environment'},
    enumWords: {'rgb', 'oklab', 'hue', 'steps'},
  ),
  MotoliiPropSpec(
    'heads',
    isWord: true,
    kinds: {'shape'},
    enumWords: {'none', 'end', 'start', 'both'},
  ),
  MotoliiPropSpec(
    'head_size',
    isWord: false,
    kinds: {'shape'},
    low: 0.5,
    high: 40,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'head_shape',
    isWord: true,
    kinds: {'shape'},
    enumWords: _headShapeWords,
  ),
  MotoliiPropSpec(
    'head_start',
    isWord: true,
    kinds: {'shape'},
    enumWords: _headShapeWords,
  ),

  // Shape & Path geometry / operators
  MotoliiPropSpec('shape', isWord: true, kinds: {'shape', 'solid'}),
  MotoliiPropSpec(
    'wide',
    isWord: false,
    kinds: {'shape'},
    low: 1e-3,
    high: 1e3,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'tall',
    isWord: false,
    kinds: _sheetKinds,
    low: 0,
    high: 1e3,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'points',
    isWord: false,
    kinds: {'shape'},
    low: 0.1,
    high: 360,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'inner',
    isWord: false,
    kinds: {'shape'},
    low: 0,
    high: 1,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'round',
    isWord: false,
    kinds: _sheetKinds,
    low: 0,
    high: 0.5,
    keyframeable: true,
    note: 'fraction of shorter side (0..0.5)',
  ),
  MotoliiPropSpec(
    'trim',
    isWord: false,
    kinds: {'shape', 'text'},
    low: 0,
    high: 1,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'trim_begin',
    isWord: false,
    kinds: {'shape', 'text'},
    low: 0,
    high: 1,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'trim_offset',
    isWord: false,
    kinds: {'shape', 'text'},
    low: -1e3,
    high: 1e3,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'bloat',
    isWord: false,
    kinds: {'shape', 'text'},
    low: -4,
    high: 4,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'zigzag',
    isWord: false,
    kinds: {'shape', 'text'},
    low: -10,
    high: 10,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'zigzag_ridges',
    isWord: false,
    kinds: {'shape', 'text'},
    low: 0,
    high: 100,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'zigzag_smooth',
    isWord: false,
    kinds: {'shape', 'text'},
    low: 0,
    high: 1,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'offset',
    isWord: false,
    kinds: {'shape', 'text', 'behaviour'},
    low: -1e6,
    high: 1e6,
    keyframeable: true,
  ),
  MotoliiPropSpec('path', isWord: true, kinds: {'shape'}),
  MotoliiPropSpec('path_ops', isWord: true, kinds: _sheetKinds),
  MotoliiPropSpec(
    'path_smooth',
    isWord: false,
    kinds: _sheetKinds,
    low: 0,
    high: 1,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'resample',
    isWord: false,
    kinds: {'shape'},
    low: 0,
    high: 2048,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'voxel',
    isWord: false,
    kinds: {'shape'},
    low: 0,
    high: 1,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'rough',
    isWord: false,
    kinds: {'shape'},
    low: 0,
    high: 0.5,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'rough_detail',
    isWord: false,
    kinds: {'shape'},
    low: 0.005,
    high: 1,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'fill_rule',
    isWord: true,
    kinds: {'shape'},
    enumWords: {'nonzero', 'evenodd'},
  ),
  MotoliiPropSpec(
    'boolean',
    isWord: true,
    kinds: {'shape'},
    enumWords: {'union', 'subtract', 'intersect', 'exclude'},
  ),
  MotoliiPropSpec(
    'boolean_with',
    isWord: false,
    kinds: {'shape'},
    low: 0,
    high: 1e9,
  ),
  MotoliiPropSpec(
    'morph',
    isWord: false,
    kinds: {'shape'},
    low: 0,
    high: 1,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'morph_to',
    isWord: false,
    kinds: {'shape'},
    low: 0,
    high: 1e9,
  ),
  MotoliiPropSpec(
    'morph_steps',
    isWord: false,
    kinds: {'shape'},
    low: 0,
    high: 512,
    keyframeable: true,
  ),
  MotoliiPropSpec('trail', isWord: false, kinds: {'shape'}, low: 0, high: 1e9),
  MotoliiPropSpec(
    'trail_length',
    isWord: false,
    kinds: {'shape'},
    low: 0.001,
    high: 60,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'connect',
    isWord: false,
    kinds: {'shape'},
    low: 0,
    high: 1e9,
  ),
  MotoliiPropSpec(
    'connect_to',
    isWord: false,
    kinds: {'shape'},
    low: 0,
    high: 1e9,
  ),
  MotoliiPropSpec(
    'connect_reach',
    isWord: false,
    kinds: {'shape'},
    low: 0,
    high: 1e4,
    keyframeable: true,
  ),
  MotoliiPropSpec('drawing', isWord: true, kinds: {'shape'}),

  // Typography
  MotoliiPropSpec('text', isWord: true, kinds: {'text'}),
  MotoliiPropSpec('text_styles', isWord: true, kinds: {'text'}),
  MotoliiPropSpec(
    'align',
    isWord: false,
    kinds: {'text'},
    low: 0,
    high: 1,
    note: '0=left, 0.5=center, 1=right',
  ),
  MotoliiPropSpec(
    'letter_spacing',
    isWord: false,
    kinds: {'text'},
    low: -1000,
    high: 10000,
    keyframeable: true,
    note: 'thousandths of em (e.g. -20 tight, 80 wide)',
  ),
  MotoliiPropSpec(
    'line_spacing',
    isWord: false,
    kinds: {'text'},
    low: 0,
    high: 1e4,
    keyframeable: true,
    note: 'line-height multiplier (default 1.2)',
  ),
  MotoliiPropSpec(
    'italic',
    isWord: false,
    kinds: {'text'},
    low: -90,
    high: 90,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'wrap',
    isWord: true,
    kinds: {'text'},
    enumWords: {'none', 'character', 'word', 'smart', 'ellipsis', 'vertical'},
  ),
  MotoliiPropSpec(
    'wrap_at',
    isWord: false,
    kinds: {'text'},
    low: 0,
    high: 1000,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'writing',
    isWord: true,
    kinds: {'text'},
    enumWords: {'horizontal', 'vertical'},
  ),
  MotoliiPropSpec(
    'metrics',
    isWord: true,
    kinds: {'text'},
    enumWords: {'fixed', 'proportional', 'half_width'},
  ),
  MotoliiPropSpec(
    'kinsoku',
    isWord: true,
    kinds: {'text'},
    enumWords: {'normal', 'strict', 'loose', 'none'},
  ),
  MotoliiPropSpec('hanging', isWord: false, kinds: {'text'}, low: 0, high: 1),
  MotoliiPropSpec('font_features', isWord: true, kinds: {'text'}),
  MotoliiPropSpec(
    'split',
    isWord: true,
    kinds: {'text'},
    enumWords: {'none', 'letters', 'words', 'lines'},
  ),

  // Copies / Repeater
  MotoliiPropSpec(
    'copies',
    isWord: false,
    kinds: _visibleKinds,
    low: 1,
    high: 100000,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'stagger',
    isWord: false,
    kinds: {..._visibleKinds, 'behaviour'},
    low: -1e6,
    high: 1e6,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'stagger_from',
    isWord: true,
    kinds: _visibleKinds,
    enumWords: {'start', 'centre', 'end', 'edges'},
  ),
  MotoliiPropSpec('copy_fill', isWord: true, kinds: _sheetKinds),
  MotoliiPropSpec(
    'copy_fill_way',
    isWord: true,
    kinds: _sheetKinds,
    enumWords: {'ramp', 'cycle'},
  ),
  MotoliiPropSpec('copy_tall', isWord: true, kinds: _visibleKinds),
  MotoliiPropSpec(
    'copy_fill_at',
    isWord: false,
    kinds: _sheetKinds,
    low: 0,
    high: 1,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'copy_opacity_end',
    isWord: false,
    kinds: _sheetKinds,
    low: 0,
    high: 1,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'copy_on',
    isWord: false,
    kinds: _visibleKinds,
    low: 0,
    high: 1e9,
  ),
  MotoliiPropSpec(
    'copy_on_offset',
    isWord: false,
    kinds: _visibleKinds,
    low: -1e4,
    high: 1e4,
    keyframeable: true,
  ),

  // Behaviour & Relation modulators (engine/document/kinds.h)
  MotoliiPropSpec(
    'minimum',
    isWord: false,
    kinds: {'behaviour'},
    low: -1e6,
    high: 1e6,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'maximum',
    isWord: false,
    kinds: {'behaviour'},
    low: -1e6,
    high: 1e6,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'frequency',
    isWord: false,
    kinds: {'behaviour'},
    low: 0,
    high: 1000,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'seed',
    isWord: false,
    kinds: {'behaviour'},
    low: 0,
    high: 1e9,
  ),
  MotoliiPropSpec(
    'step',
    isWord: false,
    kinds: {'behaviour'},
    low: 0,
    high: 1e6,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'region',
    isWord: false,
    kinds: {'behaviour'},
    low: 0,
    high: 1e9,
  ),
  MotoliiPropSpec(
    'falloff_soft',
    isWord: false,
    kinds: {'behaviour'},
    low: 0,
    high: 1e4,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'falloff_invert',
    isWord: false,
    kinds: {'behaviour'},
    low: 0,
    high: 1,
  ),
  MotoliiPropSpec(
    'strength',
    isWord: false,
    kinds: {'behaviour'},
    low: 0,
    high: 1,
    keyframeable: true,
  ),
  MotoliiPropSpec('members', isWord: true, kinds: {'behaviour'}),
  MotoliiPropSpec('under', isWord: true, kinds: {'behaviour'}),
  MotoliiPropSpec('from', isWord: true, kinds: {'behaviour'}),

  // 3D Materials / Extrusion / Bevel
  MotoliiPropSpec(
    'shading',
    isWord: true,
    kinds: _visibleKinds,
    enumWords: {
      'lit',
      'cloth',
      'subsurface',
      'glass',
      'filament_glass',
      'lacquer',
      'bubble',
    },
  ),
  MotoliiPropSpec(
    'metallic',
    isWord: false,
    kinds: _visibleKinds,
    low: 0,
    high: 1,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'roughness',
    isWord: false,
    kinds: _visibleKinds,
    low: 0,
    high: 1,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'reflectance',
    isWord: false,
    kinds: _visibleKinds,
    low: 0,
    high: 1,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'ior',
    isWord: false,
    kinds: _visibleKinds,
    low: 1,
    high: 3,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'dispersion',
    isWord: false,
    kinds: _visibleKinds,
    low: 0,
    high: 0.5,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'swim',
    isWord: false,
    kinds: _visibleKinds,
    low: 0,
    high: 1,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'dark',
    isWord: false,
    kinds: _visibleKinds,
    low: 0,
    high: 20,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'vivid',
    isWord: false,
    kinds: _visibleKinds,
    low: 0,
    high: 3,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'clear_coat',
    isWord: false,
    kinds: _visibleKinds,
    low: 0,
    high: 1,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'clear_coat_roughness',
    isWord: false,
    kinds: _visibleKinds,
    low: 0,
    high: 1,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'emissive',
    isWord: false,
    kinds: _visibleKinds,
    low: 0,
    high: 20,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'sheen',
    isWord: false,
    kinds: _visibleKinds,
    low: 0,
    high: 1,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'thickness',
    isWord: false,
    kinds: _visibleKinds,
    low: 0,
    high: 1,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'anisotropy',
    isWord: false,
    kinds: _visibleKinds,
    low: -1,
    high: 1,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'bevel',
    isWord: true,
    kinds: _sheetKinds,
    enumWords: {'none', 'angular', 'convex', 'concave', 'ogee', 'step'},
  ),
  MotoliiPropSpec(
    'bevel_depth',
    isWord: false,
    kinds: _sheetKinds,
    low: 0,
    high: 4096,
    keyframeable: true,
  ),
  MotoliiPropSpec('bevel_color', isWord: true, kinds: _sheetKinds),
  MotoliiPropSpec(
    'bevel_metallic',
    isWord: false,
    kinds: _sheetKinds,
    low: 0,
    high: 1,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'bevel_roughness',
    isWord: false,
    kinds: _sheetKinds,
    low: 0,
    high: 1,
    keyframeable: true,
  ),
  MotoliiPropSpec('side_color', isWord: true, kinds: _sheetKinds),
  MotoliiPropSpec(
    'side_metallic',
    isWord: false,
    kinds: _sheetKinds,
    low: 0,
    high: 1,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'side_roughness',
    isWord: false,
    kinds: _sheetKinds,
    low: 0,
    high: 1,
    keyframeable: true,
  ),
  MotoliiPropSpec('back_color', isWord: true, kinds: _sheetKinds),
  MotoliiPropSpec(
    'back_metallic',
    isWord: false,
    kinds: _sheetKinds,
    low: 0,
    high: 1,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'back_roughness',
    isWord: false,
    kinds: _sheetKinds,
    low: 0,
    high: 1,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'dissolve',
    isWord: false,
    kinds: {'solid'},
    low: 0,
    high: 100,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'grain',
    isWord: false,
    kinds: {'solid'},
    low: 0.05,
    high: 20,
    keyframeable: true,
  ),
  MotoliiPropSpec('animation', isWord: true, kinds: {'solid'}),

  // Camera & Light
  MotoliiPropSpec(
    'target',
    isWord: false,
    kinds: {'camera'},
    low: 0,
    high: 1e9,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'distance',
    isWord: false,
    kinds: {'camera'},
    low: 0.05,
    high: 100,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'focal_length',
    isWord: false,
    kinds: {'camera'},
    low: 1,
    high: 400,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'focus',
    isWord: false,
    kinds: {'camera'},
    low: 0,
    high: 1e4,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'aperture',
    isWord: false,
    kinds: {'camera'},
    low: 0,
    high: 64,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'blur_level',
    isWord: false,
    kinds: {'camera'},
    low: 0,
    high: 100,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'projection',
    isWord: true,
    kinds: {'camera'},
    enumWords: {'perspective', 'orthographic'},
  ),
  MotoliiPropSpec(
    'shift_x',
    isWord: false,
    kinds: {'camera'},
    low: -2,
    high: 2,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'shift_y',
    isWord: false,
    kinds: {'camera'},
    low: -2,
    high: 2,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'intensity',
    isWord: false,
    kinds: {'light'},
    low: 0,
    high: 100,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'falloff',
    isWord: false,
    kinds: {'light'},
    low: 0.01,
    high: 1000,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'cone',
    isWord: false,
    kinds: {'light'},
    low: 1,
    high: 89,
    keyframeable: true,
  ),
  MotoliiPropSpec('shadows', isWord: false, kinds: {'light'}, low: 0, high: 1),
  MotoliiPropSpec(
    'shadow_softness',
    isWord: false,
    kinds: {'light'},
    low: 0,
    high: 1,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'contact_shadows',
    isWord: false,
    kinds: {'light'},
    low: 0,
    high: 1,
  ),
  MotoliiPropSpec(
    'sun_size',
    isWord: false,
    kinds: {'light'},
    low: 0,
    high: 10,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'sun_halo',
    isWord: false,
    kinds: {'light'},
    low: 0,
    high: 100,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'light_group',
    isWord: false,
    kinds: {'light', 'solid'},
    low: 0,
    high: 7,
  ),

  // Audio / Video / Image / Roll / Macros
  MotoliiPropSpec(
    'volume',
    isWord: false,
    kinds: {'video'},
    low: 0,
    high: 2,
    keyframeable: true,
  ),
  MotoliiPropSpec('beats', isWord: false, kinds: {'video'}, low: 0, high: 60),
  MotoliiPropSpec('audio_fx', isWord: true, kinds: {'video'}),
  MotoliiPropSpec(
    'data_file',
    isWord: true,
    kinds: {..._visibleKinds, 'stage'},
  ),
  MotoliiPropSpec(
    'data_row',
    isWord: false,
    kinds: {..._visibleKinds, 'stage'},
    low: 0,
    high: 1e6,
    keyframeable: true,
  ),
  MotoliiPropSpec('keyed', isWord: false, kinds: {'video'}, low: 0, high: 1),
  MotoliiPropSpec('mosh', isWord: false, kinds: {'video'}, low: 0, high: 1),
  MotoliiPropSpec(
    'mosh_with',
    isWord: false,
    kinds: {'video'},
    low: 0,
    high: 1e9,
  ),
  MotoliiPropSpec(
    'mosh_at',
    isWord: false,
    kinds: {'video'},
    low: 0,
    high: 1e6,
  ),
  MotoliiPropSpec(
    'cel',
    isWord: false,
    kinds: {'image'},
    low: -1,
    high: 1e6,
    keyframeable: true,
  ),
  MotoliiPropSpec('marker', isWord: true, kinds: {'image'}),
  MotoliiPropSpec(
    'roll',
    isWord: true,
    kinds: _allKinds,
    enumWords: {'x', 'y'},
  ),
  MotoliiPropSpec(
    'roll_radius',
    isWord: false,
    kinds: _allKinds,
    low: -1e3,
    high: 1e3,
    keyframeable: true,
  ),
  for (var i = 1; i <= 8; i++)
    MotoliiPropSpec(
      'macro_$i',
      isWord: false,
      kinds: _visibleKinds,
      low: 0,
      high: 1,
      keyframeable: true,
    ),
  MotoliiPropSpec('macro_map', isWord: true, kinds: _visibleKinds),
  MotoliiPropSpec('macro_sources', isWord: true, kinds: _visibleKinds),
  MotoliiPropSpec('macro_names', isWord: true, kinds: _visibleKinds),
  MotoliiPropSpec('macro_vars', isWord: true, kinds: _visibleKinds),

  // Stage (layer 0) & Environment
  MotoliiPropSpec('bpm', isWord: false, kinds: {'stage'}, low: 0, high: 999),
  MotoliiPropSpec(
    'bpm_from',
    isWord: false,
    kinds: {'stage'},
    low: 0,
    high: 1e6,
  ),
  MotoliiPropSpec(
    'layer_length',
    isWord: false,
    kinds: {'stage'},
    low: 0,
    high: 3600,
  ),
  MotoliiPropSpec(
    'poster_at',
    isWord: false,
    kinds: {'stage'},
    low: -1,
    high: 1e6,
  ),
  MotoliiPropSpec('follow', isWord: false, kinds: {'stage'}, low: 0, high: 1e9),
  MotoliiPropSpec(
    'behind',
    isWord: true,
    kinds: {'stage', 'environment'},
    enumWords: {'colour', 'image', 'hdr'},
  ),
  MotoliiPropSpec('background', isWord: true, kinds: {'stage', 'environment'}),
  MotoliiPropSpec(
    'background_gradient',
    isWord: true,
    kinds: {'stage', 'environment'},
    enumWords: {'linear', 'radial'},
  ),
  MotoliiPropSpec(
    'background_angle',
    isWord: false,
    kinds: {'stage', 'environment'},
    low: -1e6,
    high: 1e6,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'background_media',
    isWord: true,
    kinds: {'stage', 'environment'},
  ),
  MotoliiPropSpec(
    'room',
    isWord: true,
    kinds: {'stage', 'environment'},
    enumWords: {
      'small_studio',
      'studio_small_02_2k',
      'lightroom',
      'venetian_crossroads_2k',
      'graffiti_shelter_2k',
      'parking_garage_2k',
      'pillars_2k',
    },
  ),
  MotoliiPropSpec('hdr_file', isWord: true, kinds: {'stage', 'environment'}),
  MotoliiPropSpec(
    'environment',
    isWord: false,
    kinds: {'stage', 'environment'},
    low: 0,
    high: 10,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'environment_rotate',
    isWord: false,
    kinds: {'stage', 'environment'},
    low: -1e6,
    high: 1e6,
    keyframeable: true,
  ),
  // Additional engine properties from engine/document/kinds.h
  MotoliiPropSpec(
    'render_height',
    isWord: false,
    kinds: {'stage'},
    low: 0,
    high: 8640,
  ),
  MotoliiPropSpec(
    'render_rate',
    isWord: false,
    kinds: {'stage'},
    low: 0,
    high: 240,
  ),
  MotoliiPropSpec(
    'render_mbps',
    isWord: false,
    kinds: {'stage'},
    low: 0,
    high: 500,
  ),
  MotoliiPropSpec(
    'render_blur',
    isWord: false,
    kinds: {'stage'},
    low: 0,
    high: 64,
  ),
  MotoliiPropSpec(
    'render_alpha',
    isWord: false,
    kinds: {'stage'},
    low: 0,
    high: 1,
  ),
  MotoliiPropSpec(
    'ae_preview',
    isWord: false,
    kinds: {'stage'},
    low: 0,
    high: 2,
  ),
  MotoliiPropSpec(
    'tone_mapping',
    isWord: true,
    kinds: {..._visibleKinds, 'stage', 'environment'},
    enumWords: {'pbr_neutral', 'agx', 'agx_punchy', 'aces', 'linear'},
  ),
  MotoliiPropSpec(
    'rough_seed',
    isWord: false,
    kinds: {'shape'},
    low: 0,
    high: 1e6,
    keyframeable: true,
  ),
  MotoliiPropSpec(
    'path_falloff',
    isWord: false,
    kinds: {'shape'},
    low: 0,
    high: 1,
  ),
  MotoliiPropSpec('element', isWord: true, kinds: _docKinds),
  MotoliiPropSpec(
    'retime',
    isWord: true,
    kinds: _docKinds,
    enumWords: {'freeze', 'stretch', 'loop', 'loop_stretch', 'blank'},
  ),
  MotoliiPropSpec(
    'retime_in',
    isWord: false,
    kinds: _docKinds,
    low: 0,
    high: 1e6,
  ),
  MotoliiPropSpec(
    'retime_out',
    isWord: false,
    kinds: _docKinds,
    low: 0,
    high: 1e6,
  ),
  MotoliiPropSpec(
    'element_length',
    isWord: false,
    kinds: _docKinds,
    low: 0,
    high: 1e6,
  ),
  MotoliiPropSpec(
    'element_at',
    isWord: false,
    kinds: _docKinds,
    low: -1,
    high: 1e12,
  ),
  MotoliiPropSpec(
    'element_part',
    isWord: false,
    kinds: _docKinds,
    low: 0,
    high: 1e9,
  ),
  MotoliiPropSpec('element_text', isWord: true, kinds: {'text'}),
];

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

/// Dynamic engine props (script params `js_*`, relation links `*_by`, stacked
/// stroke/operator ids `<hex>:stroke_width`) pass through without strict lookup.
bool isDynamicEngineProp(String name) {
  if (name.startsWith('js_') || name.endsWith('_by')) return true;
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

const _flagNumericProps = {
  'keyed',
  'clip',
  'visible',
  'solo',
  'lock',
  'shadows',
  'clip_invert',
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
    final hex3 = RegExp(r'^#?([0-9a-fA-F])([0-9a-fA-F])([0-9a-fA-F])$')
        .firstMatch(tok);
    if (hex3 != null) {
      out.add('${hex3[1]}${hex3[1]}${hex3[2]}${hex3[2]}${hex3[3]}${hex3[3]}');
      continue;
    }
    final hex6 = RegExp(r'^#([0-9a-fA-F]{6})(@.*)?$').firstMatch(tok);
    if (hex6 != null) {
      out.add('${hex6[1]}${hex6[2] ?? ''}');
      continue;
    }
    out.add(tok);
  }
  return out.isEmpty ? rawWord : out.join(' ');
}

String _inferKindFromFile(String file) {
  final f = file.trim();
  if (f.isEmpty) return '';
  if (motoliiValidShapes.contains(f) || f == 'ellipse' || f == 'oval') {
    return 'shape';
  }
  if (motoliiValidSolids.contains(f)) return 'solid';
  if (motoliiValidLights.contains(f)) return 'light';
  final lower = f.toLowerCase();
  if (RegExp(r'\.(ttf|otf|ttc|woff2)$').hasMatch(lower)) return 'text';
  if (RegExp(r'\.(svg|png|jpg|jpeg|webp|gif|json|lot|mid|js)$')
      .hasMatch(lower)) {
    return 'image';
  }
  if (RegExp(r'\.(glb|gltf|ply)$').hasMatch(lower)) return 'solid';
  if (RegExp(r'\.(mp4|mov|m4v|webm|mkv)$').hasMatch(lower)) return 'video';
  if (RegExp(r'\.(mp3|wav|m4a|aac|flac|ogg|opus)$').hasMatch(lower)) {
    return 'sound';
  }
  if (RegExp(r'\.hdr$').hasMatch(lower)) return 'environment';
  return '';
}

String _capitalize(String s) =>
    s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';

String _defaultLayerName(
  String op,
  String kind,
  String file,
  Map<String, String> sayMap,
  int Function() nextGroupNum,
) {
  if (op == 'group') return 'Group ${nextGroupNum()}';
  if (kind == 'text') {
    final body = (sayMap['text'] ?? '').trim().split('\n').first.trim();
    if (body.isNotEmpty) {
      return body.length <= 24 ? body : '${body.substring(0, 24)}…';
    }
    return 'Text';
  }
  if (kind == 'shape') {
    return file.isNotEmpty ? _capitalize(file) : 'Rect';
  }
  if (kind == 'solid') {
    if (file.contains('/') || file.contains('.')) {
      final base = file.split(RegExp(r'[/\\]')).last;
      return base.replaceAll(RegExp(r'\.[^.]+$'), '');
    }
    return file.isNotEmpty ? _capitalize(file) : 'Cube';
  }
  if (kind == 'light') {
    return file.isNotEmpty ? '${_capitalize(file)} Light' : 'Sun Light';
  }
  if (kind == 'camera') return 'Camera';
  if (kind == 'environment') return 'Environment';
  if (file.isNotEmpty) {
    final base = file.split(RegExp(r'[/\\]')).last;
    final stem = base.replaceAll(RegExp(r'\.[^.]+$'), '');
    if (stem.isNotEmpty) return stem;
  }
  return kind.isNotEmpty ? _capitalize(kind) : 'Layer';
}

double? parseAlignWord(String raw) => switch (raw.trim().toLowerCase()) {
  'left' || 'start' => 0.0,
  'center' || 'middle' => 0.5,
  'right' || 'end' => 1.0,
  final s => double.tryParse(s),
};

/// Result of pre-flight validation and Poka-Yoke normalization of an op batch.
typedef OpsValidationResult = ({
  List<PanelOp> ops,
  List<String> errors,
  List<String> normalized,
  List<String> warnings,
});

/// Validates and normalizes an entire `apply_ops` batch in <1ms before touching
/// the C++ engine, auto-filling safe defaults (default font, default shape/solid/light
/// subtype, default layer name, CSS colors/aliases) and returning actionable errors.
OpsValidationResult validateAndNormalizeOps(
  List<PanelOp> ops, {
  Map<int, String> existingLayerKinds = const {},
  String Function(String? requested)? resolveFont,
  bool Function(String path)? fileExists,
}) {
  final errors = <String>[];
  final normalized = <String>{};
  final warnings = <String>{};
  var unnamedGroups = 0;

  String? kindForLayer(int layer, String? fallback) {
    if (layer == 0) return 'stage';
    if (layer > 0) return existingLayerKinds[layer];
    return fallback;
  }

  void routeEntry({
    required String path,
    required String rawKey,
    required Object? rawValue,
    required String? layerKind,
    required Map<String, double> outSet,
    required Map<String, String> outSay,
  }) {
    final prop = canonicalPropName(rawKey, layerKind: layerKind);
    if (prop != rawKey) normalized.add('$rawKey->$prop');

    if (isDynamicEngineProp(prop)) {
      if (rawValue is num) {
        outSet[prop] = rawValue.toDouble();
      } else if (rawValue is bool) {
        outSet[prop] = rawValue ? 1.0 : 0.0;
      } else if (rawValue != null) {
        outSay[prop] = normalizePropWord(prop, rawValue.toString());
      }
      return;
    }

    // Native engine per-property keyframe loop mode (`<prop>_loop`: none|cycle|pingpong|offset).
    if (prop.endsWith('_loop') &&
        prop.length > 5 &&
        prop != 'time_remap_loop') {
      final base = prop.substring(0, prop.length - 5);
      final baseSpec = motoliiPropSpecs[base];
      if (baseSpec != null &&
          !baseSpec.isWord &&
          baseSpec.keyframeable &&
          (layerKind == null || baseSpec.kinds.contains(layerKind))) {
        final word = (rawValue?.toString() ?? '').trim().toLowerCase();
        const validLoops = {'none', 'cycle', 'pingpong', 'offset'};
        if (word.isNotEmpty && !validLoops.contains(word)) {
          errors.add(
            '$path.$prop: invalid loop mode "$word". Valid values: cycle, none, offset, pingpong.',
          );
          return;
        }
        outSay[prop] = word;
        return;
      }
    }

    final spec = motoliiPropSpecs[prop];
    if (spec == null) {
      final hint = _closestMatch(
        prop,
        layerKind == null
            ? motoliiPropSpecs.keys
            : motoliiPropSpecs.values
                  .where((s) => s.kinds.contains(layerKind))
                  .map((s) => s.name),
      );
      final suggest = hint != null ? ' Did you mean "$hint"?' : '';
      errors.add('$path.$rawKey: unknown property "$rawKey".$suggest');
      return;
    }

    if (layerKind != null && !spec.kinds.contains(layerKind)) {
      errors.add(
        '$path.$prop: property "$prop" is not valid on kind "$layerKind" '
        '(valid kinds: ${(spec.kinds.toList()..sort()).join(", ")}).',
      );
      return;
    }

    if (spec.isWord) {
      final rawStr = rawValue?.toString() ?? '';
      var word = normalizePropWord(prop, rawStr);
      // Guardrail: setting `file` on a text layer to empty/family/missing path
      // would roll back in C++ (`there is no such file`). Resolve it to a real font!
      if (prop == 'file' && layerKind == 'text' && resolveFont != null) {
        final resolved = resolveFont(word);
        if (resolved != word) {
          normalized.add('text.file:"$word"->"${resolved.split('/').last}"');
          word = resolved;
        }
      }
      if (word != rawStr) normalized.add('$prop:"$rawStr"->"$word"');
      if (spec.enumWords != null &&
          word.isNotEmpty &&
          !spec.enumWords!.contains(word)) {
        final hint = _closestMatch(word, spec.enumWords!);
        final suggest = hint != null ? ' Did you mean "$hint"?' : '';
        errors.add(
          '$path.$prop: invalid value "$word".$suggest '
          'Valid values: ${(spec.enumWords!.toList()..sort()).join(", ")}.',
        );
        return;
      }
      outSay[prop] = word;
    } else {
      double? numVal;
      if (rawValue is num) {
        numVal = rawValue.toDouble();
      } else if (rawValue is bool) {
        numVal = rawValue ? 1.0 : 0.0;
      } else if (rawValue is String) {
        if (prop == 'align') {
          numVal = parseAlignWord(rawValue);
          if (numVal != null) normalized.add('align:"$rawValue"->$numVal');
        } else {
          numVal = double.tryParse(rawValue.trim());
        }
      }
      if (numVal == null || numVal.isNaN || numVal.isInfinite) {
        errors.add(
          '$path.$prop: expected a number${spec.note.isNotEmpty ? " (${spec.note})" : ""}, got "$rawValue".',
        );
        return;
      }
      if (_flagNumericProps.contains(prop)) {
        final coerced = numVal > 0.5 ? 1.0 : 0.0;
        if (coerced != numVal) {
          normalized.add('$prop:$numVal->$coerced');
          numVal = coerced;
        }
      }
      if (prop == 'opacity' || prop == 'copy_opacity_end') {
        if (numVal > 1.0 && numVal <= 100.0) {
          final frac = double.parse((numVal / 100.0).toStringAsFixed(4));
          normalized.add('$prop:$numVal->$frac');
          numVal = frac;
        } else if (numVal < 0 && numVal > -1e-3) {
          numVal = 0.0;
        } else if (numVal > 1 && numVal < 1 + 1e-3) {
          numVal = 1.0;
        }
      }
      // Match C++ doc_knows (engine/document/edit/layer_edit.cpp): only non-finite
      // values, strict 0..1 opacity, and 0/1 boolean flags are hard errors.
      // Other slider ranges emit a warning without blocking valid expressions.
      const strictRangeProps = {
        'opacity',
        'copy_opacity_end',
        'visible',
        'clip_invert',
        'zigzag_smooth',
        'falloff_invert',
        'hanging',
        'shadows',
        'contact_shadows',
        'keyed',
        'mosh',
        'render_alpha',
      };
      if (!numVal.isFinite) {
        errors.add('$path.$prop: value must be finite.');
        return;
      }
      if ((spec.low != null && numVal < spec.low!) ||
          (spec.high != null && numVal > spec.high!)) {
        final msg =
            '$path.$prop: value $numVal is outside usual range [${spec.low}..${spec.high}]'
            '${spec.note.isNotEmpty ? " (${spec.note})" : ""}.';
        if (strictRangeProps.contains(prop)) {
          errors.add(msg);
          return;
        }
        warnings.add(msg);
      }
      // Unit-confusion guidance (warnings only so valid engine values are never blocked).
      if ((prop == 'stroke_width' || prop.endsWith(':stroke_width')) &&
          numVal > 0 &&
          numVal < 0.25) {
        warnings.add(
          '$path.$prop: stroke_width is in PIXELS (e.g. 1..4), not stage units — '
          '${numVal}px is sub-pixel and nearly invisible.',
        );
      } else if ((prop == 'dash' || prop == 'dash_gap') &&
          numVal > 0 &&
          numVal < 0.5) {
        warnings.add(
          '$path.$prop: $prop is in PIXELS (e.g. 6..16), not stage units — '
          '${numVal}px will not render visible dashes.',
        );
      } else if (prop == 'letter_spacing' &&
          numVal != 0 &&
          numVal.abs() < 1.0) {
        warnings.add(
          '$path.$prop: letter_spacing is in thousandths of an em (e.g. 80 = +0.08em, -20 tight), '
          'not em — $numVal has virtually no visible effect.',
        );
      }
      outSet[prop] = numVal;
    }
  }

  PanelOp normalizeOp(PanelOp o, String path, {String? lastAddedKind}) {
    var nextOp = o.op;
    var nextKind = o.kind.trim();
    var nextFile = o.file.trim();

    if (!motoliiValidOps.contains(nextOp)) {
      final hint = _closestMatch(nextOp, motoliiValidOps);
      errors.add(
        '$path: unknown op "$nextOp".'
        '${hint != null ? ' Did you mean "$hint"?' : ''} '
        'Valid ops: group, add, update, set, say, raise, key, fx, remove, ...',
      );
      return o;
    }

    String? opLayerKind;
    if (nextOp == 'group') {
      opLayerKind = 'shape';
    } else if (nextOp == 'relate') {
      opLayerKind = 'behaviour';
      final script = nextFile.isNotEmpty
          ? nextFile
          : (o.word.trim().isNotEmpty
                ? o.word.trim()
                : (o.sayMap['script'] ?? '').trim());
      if (script.isEmpty) {
        errors.add(
          '$path: `relate` requires "file" or "word" (e.g. "Around.js", "Follow.js", "spring.js").',
        );
        return o;
      }
      if (o.layers.isEmpty) {
        errors.add(
          '$path: `relate` requires non-empty "layers": [id1, id2, ...].',
        );
        return o;
      }
      nextFile = script;
    } else if (nextOp == 'add') {
      if (nextKind.isEmpty && nextFile.isNotEmpty) {
        nextKind = _inferKindFromFile(nextFile);
        if (nextKind.isNotEmpty) normalized.add('inferred kind "$nextKind"');
      }
      if (nextKind.isEmpty && o.sayMap.containsKey('text')) {
        nextKind = 'text';
        normalized.add('inferred kind "text"');
      }
      if (nextKind.isEmpty && o.sayMap.containsKey('path')) {
        nextKind = 'shape';
        nextFile = 'path';
        normalized.add('inferred kind "shape" file "path"');
      }
      if (nextKind.isEmpty) {
        errors.add(
          '$path: `add` requires "kind" (e.g. shape, text, image, solid).',
        );
        return o;
      }
      if (!motoliiValidKinds.contains(nextKind)) {
        final hint = _closestMatch(nextKind, motoliiValidKinds);
        errors.add(
          '$path: unknown layer kind "$nextKind".'
          '${hint != null ? ' Did you mean "$hint"?' : ''} '
          'Valid kinds: ${(motoliiValidKinds.toList()..sort()).join(", ")}.',
        );
        return o;
      }
      opLayerKind = nextKind == 'sound' ? 'video' : nextKind;

      // Guardrails: auto-fill safe defaults whenever subtype/font `file` is omitted!
      if (nextKind == 'text') {
        if (resolveFont != null) {
          final resolved = resolveFont(nextFile);
          if (resolved != nextFile) {
            normalized.add(
              nextFile.isEmpty
                  ? 'text default font -> ${resolved.split('/').last}'
                  : 'text font "$nextFile" -> ${resolved.split('/').last}',
            );
            nextFile = resolved;
          }
        }
      } else if (nextKind == 'shape') {
        if (nextFile.isEmpty) {
          nextFile = o.sayMap.containsKey('path') ? 'path' : 'rect';
          normalized.add('shape default file -> "$nextFile"');
        } else if (nextFile == 'ellipse' || nextFile == 'oval') {
          normalized.add('shape "$nextFile" -> "circle"');
          nextFile = 'circle';
        } else if (!motoliiValidShapes.contains(nextFile)) {
          final hint = _closestMatch(nextFile, motoliiValidShapes);
          errors.add(
            '$path: unknown shape "$nextFile".'
            '${hint != null ? ' Did you mean "$hint"?' : ''} '
            'Valid shapes: ${(motoliiValidShapes.toList()..sort()).join(", ")}.',
          );
          return o;
        }
      } else if (nextKind == 'solid') {
        if (nextFile.isEmpty) {
          nextFile = 'cube';
          normalized.add('solid default file -> "cube"');
        } else if (!nextFile.contains('/') &&
            !nextFile.contains('.') &&
            !motoliiValidSolids.contains(nextFile)) {
          final hint = _closestMatch(nextFile, motoliiValidSolids);
          errors.add(
            '$path: unknown solid "$nextFile".'
            '${hint != null ? ' Did you mean "$hint"?' : ''} '
            'Valid built-ins: cube, ball, ring, gem, sketch (or a .glb/.gltf path).',
          );
          return o;
        } else if ((nextFile.contains('/') || nextFile.contains('.')) &&
            fileExists != null &&
            !fileExists(nextFile)) {
          errors.add('$path: 3D file not found on disk: "$nextFile".');
          return o;
        }
      } else if (nextKind == 'light') {
        if (nextFile.isEmpty) {
          nextFile = 'sun';
          normalized.add('light default file -> "sun"');
        } else if (!motoliiValidLights.contains(nextFile)) {
          errors.add(
            '$path: unknown light "$nextFile". Valid lights: sun, point, spot.',
          );
          return o;
        }
      } else if (nextKind == 'environment') {
        if (nextFile.isEmpty) nextFile = 'small_studio';
      } else if (nextKind == 'behaviour') {
        if (nextFile.isEmpty) {
          nextFile = 'oscillator';
          normalized.add('behaviour default file -> "oscillator"');
        } else if (!nextFile.contains('/') &&
            !nextFile.contains('.') &&
            !motoliiValidBehaviours.contains(nextFile) &&
            !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(nextFile)) {
          errors.add(
            '$path: invalid behaviour "$nextFile" (use a shelves/behaviours/<name>.js stem or "relate").',
          );
          return o;
        }
      } else if ((nextKind == 'image' ||
              nextKind == 'video' ||
              nextKind == 'sound') &&
          fileExists != null) {
        if (nextFile.isEmpty) {
          errors.add(
            '$path: kind "$nextKind" requires an existing "file" path on disk.',
          );
          return o;
        }
        if (!fileExists(nextFile)) {
          errors.add(
            '$path: file not found on disk: "$nextFile" (write the file first or use native shape/text layers).',
          );
          return o;
        }
      }
    } else {
      opLayerKind = kindForLayer(o.layer, lastAddedKind);
    }

    // Normalize inline maps (`props` + `set` + `say`).
    final nextSet = <String, double>{};
    final nextSay = <String, String>{};
    double? shapeWidthArg;
    double? shapeHeightArg;
    double? toDim(Object? v) => v is num
        ? v.toDouble()
        : (v is String ? double.tryParse(v.trim()) : null);
    for (final e in o.sayMap.entries) {
      if (opLayerKind == 'shape' && (e.key == 'width' || e.key == 'height')) {
        final d = toDim(e.value);
        if (d != null && d > 0) {
          if (e.key == 'width') shapeWidthArg = d;
          if (e.key == 'height') shapeHeightArg = d;
          continue;
        }
      }
      routeEntry(
        path: '$path.props',
        rawKey: e.key,
        rawValue: e.value,
        layerKind: opLayerKind,
        outSet: nextSet,
        outSay: nextSay,
      );
    }
    for (final e in o.setMap.entries) {
      if (opLayerKind == 'shape' && (e.key == 'width' || e.key == 'height')) {
        if (e.value > 0) {
          if (e.key == 'width') shapeWidthArg = e.value;
          if (e.key == 'height') shapeHeightArg = e.value;
          continue;
        }
      }
      routeEntry(
        path: '$path.props',
        rawKey: e.key,
        rawValue: e.value,
        layerKind: opLayerKind,
        outSet: nextSet,
        outSay: nextSay,
      );
    }
    if (opLayerKind == 'shape' &&
        (shapeWidthArg != null || shapeHeightArg != null)) {
      final h = shapeHeightArg ?? nextSet['size'] ?? 1.0;
      if (h > 0) {
        if (shapeHeightArg != null) {
          nextSet['size'] = h;
          normalized.add('height->$h (size)');
        }
        if (shapeWidthArg != null) {
          final ratio = double.parse((shapeWidthArg / h).toStringAsFixed(4));
          nextSet['wide'] = ratio;
          normalized.add('width->$shapeWidthArg (wide=$ratio)');
        }
      }
    }

    // Guardrail: `fill: ""` on a stroked shape draws default beige; auto-switch to `"none"`.
    if (opLayerKind == 'shape' &&
        nextSay['fill'] == '' &&
        nextSay.containsKey('stroke')) {
      nextSay['fill'] = 'none';
      normalized.add('fill:""->"none"');
      warnings.add(
        '$path: auto-converted fill:"" to fill:"none" for hollow stroked shape.',
      );
    }
    // Warn when a hollow shape starts with no visible stroke (allowed for later keys/fx).
    if (nextOp == 'add' &&
        opLayerKind == 'shape' &&
        nextFile != 'null' &&
        nextSay['fill'] == 'none') {
      final hasStrokeColor = (nextSay['stroke'] ?? '').trim().isNotEmpty;
      final sw = nextSet['stroke_width'] ?? 0.0;
      if (!hasStrokeColor || sw < 0.25) {
        warnings.add(
          '$path: hollow shape (fill:"none") needs both stroke (6-hex) and '
          'stroke_width in PIXELS (>= 0.5, e.g. 1.5) to be visible.',
        );
      }
    }
    // Guardrail: non-uniform scale_x/scale_y or tall stretches stroke_width unevenly.
    if (opLayerKind == 'shape' && (nextSet['stroke_width'] ?? 0.0) >= 0.25) {
      final sx = (nextSet['scale_x'] ?? 1.0).abs();
      final sy = ((nextSet['scale_y'] ?? 1.0) * (nextSet['tall'] ?? 1.0)).abs();
      if (sx > 0 && sy > 0 && (sx / sy > 1.35 || sy / sx > 1.35)) {
        warnings.add(
          '$path: non-uniform scale_x/scale_y/tall (${sx.toStringAsFixed(2)} vs ${sy.toStringAsFixed(2)}) '
          'stretches stroke_width unevenly; use size:H + wide:W/H (or op:"import_svg") for uniform borders.',
        );
      }
    }

    if (nextOp == 'add' && nextKind == 'text' && nextSay['file'] == nextFile) {
      nextSay.remove('file');
    }

    // Guardrail: ALWAYS assign a clean default layer/object name when omitted!
    var nextName = o.name.trim();
    if (nextOp == 'group' || nextOp == 'add') {
      final explicitName = (nextSay['name'] ?? '').trim();
      if (explicitName.isNotEmpty) {
        nextName = explicitName;
      } else if (nextName.isEmpty) {
        nextName = _defaultLayerName(
          nextOp,
          nextKind,
          nextFile,
          nextSay,
          () => ++unnamedGroups,
        );
        nextSay['name'] = nextName;
      } else {
        nextSay['name'] = nextName;
      }
      // Guardrail: C++ doc_add defaults `start` to the current playhead, which
      // hides newly created layers at t=0 if the playhead was parked later.
      // Default omitted `start` to 0.0 for timeline layers (behaviours have no `start`).
      if (nextKind != 'behaviour' && !nextSet.containsKey('start')) {
        nextSet['start'] = 0.0;
      }
    }

    // Normalize inline `keys`.
    final nextKeys = <PanelKeySpec>[];
    for (var i = 0; i < o.keys.length; i++) {
      final k = o.keys[i];
      final prop = canonicalPropName(k.name, layerKind: opLayerKind);
      if (prop != k.name) normalized.add('${k.name}->$prop');
      var keyVal = k.value;
      if (!isDynamicEngineProp(prop)) {
        final spec = motoliiPropSpecs[prop];
        if (spec == null) {
          final hint = _closestMatch(prop, motoliiPropSpecs.keys);
          errors.add(
            '$path.keys[$i]: unknown property "${k.name}".'
            '${hint != null ? ' Did you mean "$hint"?' : ''}',
          );
          continue;
        }
        if (spec.isWord) {
          errors.add(
            '$path.keys[$i]: string property "$prop" cannot be keyframed (set it in props instead).',
          );
          continue;
        }
        if (!spec.keyframeable) {
          errors.add(
            '$path.keys[$i]: property "$prop" is not keyframeable (set it in props instead).',
          );
          continue;
        }
        if (opLayerKind != null && !spec.kinds.contains(opLayerKind)) {
          errors.add(
            '$path.keys[$i]: property "$prop" is not valid on kind "$opLayerKind".',
          );
          continue;
        }
        if ((prop == 'opacity' || prop == 'copy_opacity_end') &&
            keyVal > 1.0 &&
            keyVal <= 100.0) {
          keyVal = double.parse((keyVal / 100.0).toStringAsFixed(4));
          normalized.add('$prop:${k.value}->$keyVal');
        }
        if ((spec.low != null && keyVal < spec.low!) ||
            (spec.high != null && keyVal > spec.high!)) {
          final msg =
              '$path.keys[$i]: value $keyVal for "$prop" is outside usual range [${spec.low}..${spec.high}].';
          if (prop == 'opacity' || prop == 'copy_opacity_end') {
            errors.add(msg);
            continue;
          }
          warnings.add(msg);
        }
      }
      nextKeys.add(
        PanelKeySpec(name: prop, at: k.at, value: keyVal, ease: k.ease),
      );
    }

    // Normalize flat `set` / `say` / `key` ops.
    var nextWord = o.word;
    var nextValue = o.value;
    if ((nextOp == 'set' || nextOp == 'say') && o.name.isNotEmpty) {
      final flatSet = <String, double>{};
      final flatSay = <String, String>{};
      final rawVal = o.value ?? o.word;
      routeEntry(
        path: path,
        rawKey: o.name,
        rawValue: rawVal,
        layerKind: opLayerKind,
        outSet: flatSet,
        outSay: flatSay,
      );
      if (flatSet.isNotEmpty) {
        nextOp = 'set';
        nextName = flatSet.keys.first;
        nextValue = flatSet.values.first;
        nextWord = '';
      } else if (flatSay.isNotEmpty) {
        nextOp = 'say';
        nextName = flatSay.keys.first;
        nextWord = flatSay.values.first;
        nextValue = null;
      }
    } else if (nextOp == 'key' && o.name.isNotEmpty) {
      final prop = canonicalPropName(o.name, layerKind: opLayerKind);
      if (prop != o.name) normalized.add('${o.name}->$prop');
      nextName = prop;
      if (!isDynamicEngineProp(prop)) {
        final spec = motoliiPropSpecs[prop];
        if (spec == null) {
          final hint = _closestMatch(prop, motoliiPropSpecs.keys);
          errors.add(
            '$path: unknown keyframe property "${o.name}".'
            '${hint != null ? ' Did you mean "$hint"?' : ''}',
          );
        } else if (spec.isWord || !spec.keyframeable) {
          errors.add(
            '$path: property "$prop" is not keyframeable (use set/props instead).',
          );
        } else if (o.value != null &&
            ((spec.low != null && o.value! < spec.low!) ||
                (spec.high != null && o.value! > spec.high!))) {
          final msg =
              '$path: value ${o.value} for "$prop" is outside usual range [${spec.low}..${spec.high}].';
          if (prop == 'opacity' || prop == 'copy_opacity_end') {
            errors.add(msg);
          } else {
            warnings.add(msg);
          }
        }
      }
    }

    final nextChildren = <PanelOp>[
      for (var i = 0; i < o.children.length; i++)
        normalizeOp(o.children[i], '$path.children[$i]'),
    ];

    return PanelOp(
      op: nextOp,
      layer: o.layer,
      name: nextName,
      word: nextWord,
      kind: nextKind,
      file: nextFile,
      ease: o.ease,
      mode: o.mode,
      value: nextValue,
      at: o.at,
      x: o.x,
      y: o.y,
      layers: o.layers,
      setMap: nextSet,
      sayMap: nextSay,
      fxFiles: o.fxFiles,
      keys: nextKeys,
      raiseBy: o.raiseBy,
      place: o.place,
      behindLayer: o.behindLayer,
      aboveLayer: o.aboveLayer,
      children: nextChildren,
    );
  }

  final out = <PanelOp>[];
  String? lastAddedKind;
  for (var i = 0; i < ops.length; i++) {
    final o = ops[i];
    if (o.op == 'update' && o.layers.isNotEmpty) {
      for (var j = 0; j < o.layers.length; j++) {
        final targetId = o.layers[j];
        final dt = o.stagger * j;
        final shiftedKeys = dt == 0
            ? o.keys
            : [
                for (final k in o.keys)
                  PanelKeySpec(
                    name: k.name,
                    at:
                        ((k.at + dt) < 0 ? 0.0 : (k.at + dt) * 1000).round() /
                        1000.0,
                    value: k.value,
                    ease: k.ease,
                  ),
              ];
        final single = PanelOp(
          op: 'update',
          layer: targetId,
          name: o.name,
          word: o.word,
          svg: o.svg,
          kind: o.kind,
          file: o.file,
          ease: o.ease,
          mode: o.mode,
          value: o.value,
          at: o.at,
          x: o.x,
          y: o.y,
          setMap: o.setMap,
          sayMap: o.sayMap,
          fxFiles: o.fxFiles,
          keys: shiftedKeys,
          raiseBy: o.raiseBy,
          place: o.place,
          behindLayer: o.behindLayer,
          aboveLayer: o.aboveLayer,
          children: o.children,
        );
        out.add(
          normalizeOp(
            single,
            'ops[$i].layers[$j]',
            lastAddedKind: lastAddedKind,
          ),
        );
      }
      continue;
    }
    final norm = normalizeOp(o, 'ops[$i]', lastAddedKind: lastAddedKind);
    if (norm.op == 'group') {
      lastAddedKind = 'shape';
    } else if (norm.op == 'add' && norm.kind.isNotEmpty) {
      lastAddedKind = norm.kind == 'sound' ? 'video' : norm.kind;
    }
    out.add(norm);
  }

  return (
    ops: out,
    errors: errors,
    normalized: normalized.toList()..sort(),
    warnings: warnings.toList(),
  );
}

String? _closestMatch(String target, Iterable<String> candidates) {
  final lower = target.toLowerCase();
  String? best;
  var bestDist = 4; // only suggest genuinely close matches (edit distance <= 3)
  for (final c in candidates) {
    final d = _levenshtein(lower, c.toLowerCase());
    if (d < bestDist) {
      bestDist = d;
      best = c;
    }
  }
  return best;
}

int _levenshtein(String a, String b) {
  if (a == b) return 0;
  if (a.isEmpty) return b.length;
  if (b.isEmpty) return a.length;
  var prev = List<int>.generate(b.length + 1, (i) => i);
  var curr = List<int>.filled(b.length + 1, 0);
  for (var i = 1; i <= a.length; i++) {
    curr[0] = i;
    for (var j = 1; j <= b.length; j++) {
      final cost = a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1) ? 0 : 1;
      final del = prev[j] + 1;
      final ins = curr[j - 1] + 1;
      final sub = prev[j - 1] + cost;
      var m = del < ins ? del : ins;
      if (sub < m) m = sub;
      curr[j] = m;
    }
    final tmp = prev;
    prev = curr;
    curr = tmp;
  }
  return prev[b.length];
}

/// Session-level MCP `initialize.instructions` (loaded once by compliant MCP clients).
const motoliiMcpInstructions = '''
Motolii live motion-graphics MCP server.
- PRESERVE & VERIFY: Keep existing layout, colors, and structure unless asked to change them. Prefer real vector/kinetic craft over lazy `opacity: 0->1` fades: `text` layers are vector paths (`trim`/`trim_begin`/`trim_offset` `1->0`, `split: "letters"|"words"|"lines"` + `stagger`, `writing: "vertical"`, `group_mask: "mask"` track mattes, `path_ops`, `<prop>_loop` `cycle`|`pingpong`|`offset`). Keep static additions visible at the current playhead (`0.00s`) and delete any failed retry layers.
- TOOLS FIRST: `get_scene` and the scene outline provide BOTH stage units (`rect`) and exact comp pixels (`pxRect`, matching `<svg viewBox="0 0 compW compH">`). Use `analyze_reference(path|url)` when given a reference image or Pinterest URL to extract exact HEX palette, contrast, margins, and focal zone deterministically.
- CREATION & BATCHING: For procedural/reactive HUDs, concentric ticks, callout lines tracking existing objects, grids, waveforms, or particles, write ONE 2D p5.js sketch `.js` (`createCanvas(1920,1080)`, `clear()`, `layer("Name").bounds`, `stage.time`, `audio.bass`, `drawingContext.setLineDash([6,4])`) and attach via `{"op":"add","kind":"image","file":"<abs>.js","props":{"name":"HUD","space":"2d","size":3.2154}}` (hot-reload with `reload_file`). Use `op:"import_svg"` (`<svg viewBox="0 0 1920 1080">...`) for bespoke static/editorial vector marks & SMIL/CSS graphics, or native `op:"group"` with UNIFIED `props`. Use `op:"update"` with `layers:[...]` + `stagger:<sec>` for multi-layer edits. Animated edits auto-return a 2x2 sheet + 5f ONION-SKIN + `motionMetrics`.
- UNITS (ENFORCED): `x`/`y`/`size`/`width`/`height` = stage units (origin `(0,0)` center, `+x` right, `+y` up); `stroke_width`/`dash`/`dash_gap` = **PIXELS** (`1..4`; `< 0.25` is rejected!); `letter_spacing` = **1/1000 em** (`-20` tight, `80..120` wide); `path` SVG `d` uses **`+y` DOWN**. `rotate` CCW deg, `fill:"none"` = hollow (requires `stroke` + `stroke_width >= 0.5`), `trim` 0=full / 1=hidden (shape & text).
''';

/// Generates a compact property catalog grouped by layer kind for `get_host_reference(topic:"props")`.
String motoliiPropsReferenceByKind() {
  final groups = <String, List<String>>{
    'Transform (all visible)': [
      'x, y, z, rotate, rotate_x, rotate_y, scale_x, scale_y, scale_z, size, anchor_x, anchor_y, anchor_z, opacity (0..1), space ("2d"|"2.5d"|"3d"), blend, visible (0|1), start, duration',
    ],
    'Shape (rect|circle|polygon|star|line|null|ring|arc|arrow|squircle|cog|path|spiral|chamfer)':
        [
          'fill (6-hex or "none"), stroke (6-hex), stroke_width (**PIXELS** e.g. 1..4 — NOT stage units!), stroke_align ("center"|"inside"|"outside"), cap ("butt"|"round"|"square"), join ("miter"|"round"|"bevel"), strokes (extra multi-outlines e.g. `"r1 r2"`, configured via `r1:stroke`, `r1:stroke_width`, `r1:dash`, `r1:dash_offset`, `r1:stroke_align`), wide (width/height aspect ratio; uniform-stroke W×H rect = size:H + wide:W/H), tall (Y multiplier, default 1 — stretches stroke vertically), round (0..0.5), points (0.1..360; squircle p = 0.1..40), inner (0..1), path (SVG d in stage units, **+y DOWN**), trim (0..1, keyframeable), trim_begin (0..1), trim_offset, dash (**PIXELS** e.g. 8), dash_gap (**PIXELS** e.g. 6), dash_offset (px), heads ("none"|"end"|"start"|"both"), head_size, head_shape, head_start, bloat (-4..4), zigzag, offset, boolean, morph, trail, copies (1..1000 — pair with `script` `each()` / Cavalry), connect / connect_reach (native plexus lines)',
        ],
    'Text (kind:"text", omit file for default font — real vector paths!)': [
      'text, file (font path), text_styles (CSS range/@hiragana/@katakana/@kanji), fill (6-hex or "none"), stroke (6-hex), stroke_width (**PIXELS**), size (stage units: ~0.04..0.06 micro-info, ~0.10 caption, ~0.50 display), align (0=left, 0.5=center, 1=right — or "left"|"center"|"right"), letter_spacing (**thousandths of em**: -20 tight, 80..120 wide — NOT 0.08!), line_spacing (multiplier, default 1.2), italic (-90..90), wrap ("none"|"word"|"smart"|"character"|"ellipsis"|"vertical"), wrap_at, writing ("horizontal"|"vertical"), split ("none"|"letters"|"words"|"lines"), stagger (seconds per split glyph/word/line), trim (0..1 — path trim draw-on works directly on text!), trim_begin (0..1), trim_offset, dash (**PIXELS**), dash_gap (**PIXELS**), path_ops (round/bloat/zigzag/offset/rough)',
    ],
    'Image & 2D p5.js Sketch (kind:"image", file:.png/.jpg/.webp/.svg/.js)': [
      'file (path to image, SVG, Lottie, or 2D p5.js `.js` sketch), space ("2d"), size (use `3.2154` for a 1:1 1920x1080 p5.js canvas aligned with `layer("Name").bounds`), opacity, blend, crop_left/crop_top/crop_right/crop_bottom, round. Header `// --track@name:Label,min,max,default` in `.js` exposes live Inspector sliders (`js_<name>`) readable in `draw()` via `<name>` or `params.<name>`.',
    ],
    'Behaviour & Relation (kind:"behaviour" or op:"relate")': [
      'Modulators: `{"op":"add","kind":"behaviour","file":"oscillator|noise|random|stagger","props":{"minimum":-0.2,"maximum":0.2,"frequency":1.2}}` then wire `<prop>_by: <id>` on any target layer. Relations: `{"op":"relate","file":"Around.js|Follow.js|spring.js|wave.js","layers":[1,2],"layer":1,"value":1.0}` (search via `list_shelves(kind:"relations")`).',
    ],
    'Stage (layer: 0) & Environment': [
      'behind ("colour"|"image"|"hdr"), background (6-hex or space-separated gradient hexes), background_gradient ("linear"|"radial"), background_angle, background_media, room, hdr_file, environment, environment_rotate, bpm, bpm_from, frame_rate, layer_length',
    ],
    '3D Materials (solid / extruded sheet)': [
      'shading ("lit"|"glass"|"filament_glass"|"lacquer"|"bubble"|"cloth"|"subsurface"), metallic, roughness, reflectance, ior (1..3), dispersion (0..0.5), swim, dark, vivid, clear_coat, emissive, bevel, bevel_depth',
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
`group`, `import_svg`, `add`, `update`, `set`, `say`, `raise`, `key`, `fx`, `relate`, `create`, `pivot`, `explode`, `outline`, `remove`, `psd`, `select`, `time`, `play`, `undo`, `redo`, `reload_shelves`, `open_panel`, `later`.
Call `get_host_reference(topic:"props")` for the full property table by layer kind.
''';
