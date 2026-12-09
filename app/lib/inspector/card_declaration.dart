import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/controls/parameter_inference.dart';

/// A card as the engine declares it, for an effect or a layer's own values,
/// constructed from structured [Parameter] metadata.
class CardDeclaration {
  const CardDeclaration.fromParams(
    this.name,
    this.params, {
    required this.toneOf,
  });

  final String name;
  final List<Parameter> params;

  /// The skin's colour for this card. It is read when drawn, so a card made before the skin changed shows the new colour.
  final Color Function() toneOf;
  Color get tone => toneOf();

  /// Structural identity excluding default values, used by InspectorHost to detect card layout changes.
  String get shapeKey => [
    for (final p in params)
      '${p.id}|${p.label}|${p.look.name}|${p.min}|${p.max}|${p.unit}|${p.dec}|'
          '${p.options.join('\x1f')}|${p.advanced}|${p.fold}|${p.open}|'
          '${p.validMin}|${p.validMax}|${p.weight}',
  ].join('\n');
}
