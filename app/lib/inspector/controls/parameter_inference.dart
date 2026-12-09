// Parameter metadata, display formatting helpers, and label classification for Inspector cards.
import 'dart:math' as math;

/// How a value is shown and handled. Each look is a different picture of the value, not a different number box.
enum ParameterLook {
  /// No range known: a number you drag.
  scrub,

  /// A range: a number with a fill along its bottom.
  bar,

  /// A range that straddles zero: the fill grows out from the centre.
  bipolar,

  /// A share of a whole (0–100 %), drawn as a pie.
  percent,

  /// A direction or turn, drawn as a dial you turn.
  angle,

  /// A horizontal amount: dragged sideways.
  horizontal,

  /// A vertical amount: pictured as a level (the number still scrubs sideways like every other).
  vertical,

  /// A point (vec2): a pad you place it on, X dragged sideways, Y up and down.
  point,

  /// A size (vec2): width dragged sideways, height up and down, linkable.
  size,

  /// A small whole number: minus, the count, plus.
  stepper,

  /// One of a few named options.
  choice,

  /// On or off.
  toggle,

  /// A colour (vec3 / vec4).
  color,

  /// A random seed: a number with a re-roll.
  seed,
}

/// What the Inspector needs to draw one parameter. Values are kept in display units (degrees, percent).
class Parameter {
  const Parameter({
    required this.id,
    required this.label,
    required this.look,
    this.min,
    this.max,
    this.def = 0,
    this.defY = 0,
    this.unit = '',
    this.dec = 0,
    this.options = const [],
    this.advanced = false,
    this.fold,
    this.open = false,
    this.validMin,
    this.validMax,
    this.weight,
    this.defaultColor = '#FFFFFF',
  });
  final String id, label, unit, defaultColor;
  final ParameterLook look;
  final double? min, max;
  final double def, defY;
  final int dec;
  final List<String> options;
  final bool advanced;

  /// The name of the fold the field sits in, from `// @advanced(Name)`. Null means an unnamed fold, shown as Advanced.
  final String? fold;

  /// Whether [min] and [max] limit only scrubbing. The user can still type a value outside them.
  final bool open;

  /// How strongly this parameter alone changes the result, 0 to 10, from `@weight(7)`. Null means not weighted.
  final double? weight;

  /// The limits of a typed value, from `@valid(lo, hi)`, wider than the slider's [min]/[max].
  final double? validMin, validMax;

  /// Where a typed or turned number may go. Every control that sets this parameter
  /// clamps here, so none keeps a limit of its own.
  double get typedMin => open && (min ?? 0) < 0
      ? double.negativeInfinity
      : validMin ?? min ?? double.negativeInfinity;
  double get typedMax =>
      open ? double.infinity : validMax ?? max ?? double.infinity;
  double typed(double v) => math.min(typedMax, math.max(typedMin, v));

  /// A dragged number: stops at the slider's ends, or at its current value when already past them.
  /// [past] or angle mode allows full typed range.
  double scrubbed(double v, double start, {required bool past}) =>
      look == ParameterLook.angle ||
          past ||
          (!open && validMin == null && validMax == null)
      ? typed(v)
      : math.min(
          math.max(max ?? double.infinity, start),
          math.max(math.min(min ?? double.negativeInfinity, start), v),
        );

  bool get bounded => min != null && max != null;
  double get step => dec == 0 ? 1 : math.pow(10, -dec).toDouble();
  double get perPx =>
      bounded ? (max! - min!) / 200 : (dec == 0 ? 1 : step * 10);
}

/// `blurRadius`, `blur_radius` → [blur, radius]; short forms spelled out.
List<String> paramWords(String name) {
  final spaced = name.replaceAllMapped(
    RegExp(r'([a-z0-9])([A-Z])'),
    (m) => '${m[1]}_${m[2]}',
  );
  return [
    for (final w
        in spaced
            .toLowerCase()
            .split(RegExp(r'[_\s]+'))
            .where((w) => w.isNotEmpty))
      ...(_long[w] ?? [w]),
  ];
}

const _long = {
  'thr': ['threshold'],
  'amt': ['amount'],
  'freq': ['frequency'],
  'oct': ['octaves'],
  'lac': ['lacunarity'],
  'exp': ['exposure'],
  'con': ['contrast'],
  'sat': ['saturation'],
  'temp': ['temperature'],
  'gam': ['gamma'],
  'rad': ['radius'],
  'str': ['strength'],
  'col': ['colour'],
  'color': ['colour'],
  'pos': ['position'],
  'rot': ['rotation'],
  'dx': ['offset', 'x'],
  'dy': ['offset', 'y'],
  'tintc': ['tint'],
  'clampc': ['clamp'],
  'rough': ['roughness'],
  'pin': ['pin', 'edges'],
  'add': ['additive'],
};

String paramLabel(List<String> w) {
  final s = w.map((e) => e.length == 1 ? e.toUpperCase() : e).join(' ');
  return s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);
}

bool _any(List<String> w, Set<String> set) => w.any(set.contains);

const _angleW = {
  'angle',
  'rotation',
  'hue',
  'phase',
  'heading',
  'direction',
  'twist',
  'spin',
  'theta',
  'turn',
};

/// Whether a parameter's label names an angle.
/// It accepts the words [infer] treats as angles plus the ones AviUtl scripts use (角度, 回転).
/// A label for how fast something turns, such as 回転速度 or spin speed, is not an angle: it is a slider
bool angleLabel(String label) =>
    (_any(paramWords(label), _angleW) ||
        RegExp('角度|回転|色相|向き|方向').hasMatch(label)) &&
    !RegExp('速|speed|rate', caseSensitive: false).hasMatch(label);

/// Whether a parameter's label names a random seed (English or AviUtl Japanese),
/// excluding speed, strength, amount, or scale sliders.
bool seedLabel(String label) =>
    (paramWords(label).contains('seed') || RegExp('シード|乱数').hasMatch(label)) &&
    !RegExp(
      '速|speed|rate|量|strength|amount|scale|size|幅|度',
      caseSensitive: false,
    ).hasMatch(label);

/// Decimal precision from type, unit and numeric span.
int inferDecimals({
  required bool whole,
  required String unit,
  double? lo,
  double? hi,
  String? step,
}) {
  if (whole) return 0;
  if (step != null) return step.contains('.') ? step.split('.').last.length : 0;
  // Fixed decimal places per unit: seconds and multipliers get one, pixels and degrees get none.
  if (unit == 's' || unit == '×') return 1;
  if (unit == 'px' || unit == '°') return 0;
  final span = lo != null && hi != null ? hi - lo : 100;
  return span <= 4 ? 2 : (span <= 40 ? 1 : 0);
}
