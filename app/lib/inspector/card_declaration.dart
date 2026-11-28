import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/controls/parameter_inference.dart';

/// A card as the engine declares it, for an effect or a layer's own values: either parsed from a WGSL uniform struct
/// or constructed directly from structured [Parameter] metadata.
class CardDeclaration {
  CardDeclaration(this.name, this.wgsl, {required this.toneOf})
    : _directParams = null;

  /// Direct structured declaration without round-tripping through synthetic WGSL text.
  CardDeclaration.fromParams(
    this.name,
    List<Parameter> params, {
    required this.toneOf,
  }) : wgsl = '',
       _directParams = params;

  final String name, wgsl;
  final List<Parameter>? _directParams;

  /// The skin's colour for this card. It is read when drawn, so a card made before the skin changed shows the new colour.
  final Color Function() toneOf;
  Color get tone => toneOf();
  late final List<FieldDeclaration> decls = _directParams != null
      ? [
          for (final p in _directParams)
            FieldDeclaration(
              p.id,
              p.look == ParameterLook.color ? WgslType.vec3 : WgslType.f32,
              advanced: p.advanced,
              fold: p.fold,
            ),
        ]
      : parseWgsl(wgsl);
  late final List<Parameter> params =
      _directParams ?? [for (final d in decls) infer(d)];

  /// Structural identity excluding default values, used by InspectorHost to detect card layout changes.
  String get shapeKey => _directParams != null
      ? [
          for (final p in _directParams)
            '${p.id}|${p.label}|${p.look.name}|${p.min}|${p.max}|${p.unit}|${p.dec}|'
                '${p.options.join('\x1f')}|${p.advanced}|${p.fold}|${p.open}|'
                '${p.validMin}|${p.validMax}|${p.weight}',
        ].join('\n')
      : wgsl.replaceAll(RegExp(r'@default\([^)]*\)'), '');
}
