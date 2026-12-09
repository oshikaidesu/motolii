// Test-only compact fixture builder that turns inline WGSL struct text into
// a production [CardDeclaration.fromParams] so unit/golden tests stay concise.
import 'dart:math' as math;
import 'dart:ui' show Color;

import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/skin/hex_color.dart' show hexOfRgbFloats;

enum _WgslType { f32, i32, u32, boolean, vec2, vec3, vec4 }

final _structRe = RegExp(r'struct\s+\w+\s*\{([\s\S]*?)\}');
final _fieldRe = RegExp(
  r'^\s*(?:@\w+(?:\([^)]*\))?\s*)*((?:[0-9a-f]{6}:)?\w+)\s*:\s*([\w<>]+)\s*,?\s*(?://(.*))?$',
);
final _attrRe = RegExp(r'@(\w+)(?:\(([^)]*)\))?');

_WgslType? _parseType(String t) => switch (t) {
  'f32' || 'f16' => _WgslType.f32,
  'i32' => _WgslType.i32,
  'u32' => _WgslType.u32,
  'bool' => _WgslType.boolean,
  'vec2f' || 'vec2<f32>' || 'vec2h' => _WgslType.vec2,
  'vec3f' || 'vec3<f32>' || 'vec3h' => _WgslType.vec3,
  'vec4f' || 'vec4<f32>' || 'vec4h' => _WgslType.vec4,
  _ => null,
};

double? _num(String? s) => s == null ? null : double.tryParse(s);

String _colorDefault(Map<String, List<String>> a) {
  final c = [
    for (final s in a['default'] ?? const <String>[]) double.tryParse(s) ?? 1,
  ];
  return hexOfRgbFloats(
    c.elementAtOrNull(0) ?? 1,
    c.elementAtOrNull(1) ?? 1,
    c.elementAtOrNull(2) ?? 1,
  );
}

List<Parameter> parseWgslFixtureParams(String src) {
  final body = _structRe.firstMatch(src)?.group(1);
  if (body == null) return const [];
  final out = <Parameter>[];
  var pending = <String, List<String>>{};
  var advanced = false;
  String? fold;
  Map<String, List<String>> attrs(String s) => {
    for (final m in _attrRe.allMatches(s))
      m.group(1)!: (m.group(2) ?? '')
          .split(',')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList(),
  };
  for (final raw in body.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    if (line.startsWith('//')) {
      final a = attrs(line);
      if (a.containsKey('advanced') &&
          a.length == 1 &&
          !line.startsWith('///')) {
        advanced = true;
        fold = a['advanced']!.firstOrNull;
      } else {
        pending.addAll(a);
      }
      continue;
    }
    final m = _fieldRe.firstMatch(line);
    final t = m == null ? null : _parseType(m.group(2)!);
    if (m == null || t == null) continue;
    final name = m.group(1)!;
    final a = {...pending, ...attrs(line), ...attrs(m.group(3) ?? '')};
    final isAdv = advanced || a.containsKey('advanced');
    pending = {};

    final w = paramWords(name);
    final range = a['range'];
    final min = _num(range?.elementAtOrNull(0));
    final max = _num(range?.elementAtOrNull(1));
    final unit = a['unit']?.firstOrNull ?? '';
    final def = a['default'];
    final d0 = _num(def?.elementAtOrNull(0)) ?? 0;
    final d1 = _num(def?.elementAtOrNull(1)) ?? d0;
    final lab = a['label']?.join(', ') ?? paramLabel(w);
    final ui = a['ui']?.firstOrNull;
    final whole = t == _WgslType.i32 || t == _WgslType.u32;

    Parameter make(
      ParameterLook look, {
      double? lo,
      double? hi,
      double scale = 1,
      String? u,
      List<String> opts = const [],
      String defaultColor = '#FFFFFF',
    }) {
      final l = lo ?? min, h = hi ?? max;
      return Parameter(
        id: name,
        label: lab,
        look: look,
        min: l,
        max: h,
        def: d0 / scale,
        defY: d1 / scale,
        unit: u ?? unit,
        dec: scale == 1
            ? inferDecimals(
                whole: whole,
                unit: unit,
                lo: l,
                hi: h,
                step: a['step']?.firstOrNull,
              )
            : (look == ParameterLook.percent || look == ParameterLook.angle
                  ? 0
                  : 1),
        options: opts,
        advanced: isAdv,
        open: a.containsKey('open'),
        validMin: _num(a['valid']?.elementAtOrNull(0)),
        validMax: _num(a['valid']?.elementAtOrNull(1)),
        fold: fold,
        weight: _num(a['weight']?.firstOrNull),
        defaultColor: defaultColor,
      );
    }

    if (a['enum'] case final o? when o.isNotEmpty) {
      out.add(make(ParameterLook.choice, lo: 0, hi: o.length - 1.0, opts: o));
    } else if (ui != null) {
      if (ui == 'onoff' || ui == 'bool') {
        out.add(make(ParameterLook.toggle, lo: 0, hi: 1));
      } else if (ParameterLook.values.where((l) => l.name == ui).firstOrNull
          case final look?) {
        out.add(make(look));
      } else {
        out.add(make(ParameterLook.scrub));
      }
    } else if (t == _WgslType.boolean || a.containsKey('toggle')) {
      out.add(make(ParameterLook.toggle, lo: 0, hi: 1));
    } else if (t == _WgslType.vec3 || t == _WgslType.vec4) {
      out.add(make(ParameterLook.color, defaultColor: _colorDefault(a)));
    } else if (t == _WgslType.vec2) {
      out.add(make(ParameterLook.point, lo: min ?? -1, hi: max ?? 1));
    } else {
      final rad =
          unit == 'rad' ||
          (min != null &&
              max != null &&
              (max - math.pi).abs() < .01 &&
              (min + math.pi).abs() < .01);
      if (unit == '°' || unit == 'deg' || rad) {
        final s = rad ? math.pi / 180 : 1.0;
        out.add(
          make(
            ParameterLook.angle,
            lo: min == null ? -180 : min / s,
            hi: max == null ? 180 : max / s,
            scale: s,
            u: '°',
          ),
        );
      } else if (unit == '%') {
        out.add(make(ParameterLook.percent, lo: min ?? 0, hi: max ?? 100));
      } else if (whole && min != null && max != null && max - min <= 12) {
        out.add(make(ParameterLook.stepper));
      } else if (min != null && max != null) {
        if (min < 0 && max > 0 && (min.abs() - max).abs() <= max * .5) {
          out.add(make(ParameterLook.bipolar));
        } else {
          out.add(make(ParameterLook.bar));
        }
      } else {
        out.add(make(ParameterLook.scrub));
      }
    }
  }
  return out;
}

/// Builds a [CardDeclaration] from compact inline WGSL struct text for tests.
CardDeclaration wgslCard(
  String name,
  String wgsl, {
  required Color Function() toneOf,
}) => CardDeclaration.fromParams(
  name,
  parseWgslFixtureParams(wgsl),
  toneOf: toneOf,
);
