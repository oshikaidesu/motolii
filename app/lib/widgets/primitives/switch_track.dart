import 'package:flutter/widgets.dart';

import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';

/// The 28x16 on/off track with separated Effects (track tint) and Spatial (spring thumb travel & sizing).
class PopSwitch extends StatelessWidget {
  const PopSwitch({super.key, required this.on});
  final bool on;
  @override
  Widget build(BuildContext context) => AnimatedContainer(
    duration: Motion.durOf(context, Motion.effectsDur),
    curve: Motion.curveOf(context, Motion.effectsCurve),
    width: Shape.z(28),
    height: Shape.z(16),
    padding: EdgeInsets.all(Shape.s(2)),
    decoration: BoxDecoration(
      color: on ? InspectorSkin.accent : Grey.g26,
      borderRadius: Shape.round(WindowTokens.pillRadius),
    ),
    child: AnimatedAlign(
      duration: Motion.durOf(context, Motion.spatialFastDur),
      curve: Motion.curveOf(context, Motion.spatialFastCurve),
      alignment: on ? Alignment.centerRight : Alignment.centerLeft,
      child: AnimatedContainer(
        duration: Motion.durOf(context, Motion.spatialFastDur),
        curve: Motion.curveOf(context, Motion.spatialFastCurve),
        width: Shape.z(on ? 12 : 10),
        height: Shape.z(on ? 12 : 10),
        decoration: BoxDecoration(
          color: on ? InspectorSkin.onAccent : Grey.g76,
          shape: BoxShape.circle,
        ),
      ),
    ),
  );
}
