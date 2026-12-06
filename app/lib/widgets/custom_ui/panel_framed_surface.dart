// Shared framed surface container and field label for declarative custom-UI widgets.
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/custom_ui/panel_style.dart';

/// Callback fired whenever a control in the declarative UI tree is interacted with.
typedef PanelActionCallback = void Function(
  String id,
  Object? value, {
  bool live,
});

/// Wraps [child] with an optional micro label header when [label] is non-empty.
class PanelFieldLabel extends StatelessWidget {
  const PanelFieldLabel({
    required this.label,
    required this.child,
    this.color,
    super.key,
  });

  final String label;
  final Color? color;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = effectivePanelTheme(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (label.isNotEmpty) ...[
          Text(
            label,
            style: TextStyles.micro(color ?? theme.muted ?? Grey.g56),
          ),
          SizedBox(height: Shape.s(3)),
        ],
        child,
      ],
    );
  }
}

/// Unified framed-or-unframed surface container (background, border, radius, shadow, clip)
/// with an optional label header, shared across shader, audio, interactive, and canvas widgets.
class PanelFramedSurface extends StatelessWidget {
  const PanelFramedSurface({
    required this.height,
    required this.child,
    this.label = '',
    this.labelColor,
    this.framed = true,
    this.style,
    this.hasBackground = true,
    this.backgroundColor,
    this.borderColor,
    this.defaultRadius = 6.0,
    this.useThemeFrame = true,
    this.padding,
    this.clipFramed = true,
    this.clipUnframedRect = false,
    this.unframedRadius,
    super.key,
  });

  final double height;
  final Widget child;
  final String label;
  final Color? labelColor;
  final bool framed;
  final PanelStyle? style;
  final bool hasBackground;
  final Color? backgroundColor;
  final Color? borderColor;
  final double defaultRadius;
  final bool useThemeFrame;
  final EdgeInsetsGeometry? padding;
  final bool clipFramed;
  final bool clipUnframedRect;
  final double? unframedRadius;

  @override
  Widget build(BuildContext context) {
    final theme = effectivePanelTheme(context);
    final st = effectivePanelStyle(style);
    final rad =
        st?.radius ?? (useThemeFrame ? theme.radius : null) ?? defaultRadius;
    final bw =
        st?.borderWidth ?? (useThemeFrame ? theme.borderWidth : null) ?? 1.0;
    final bg = hasBackground
        ? (backgroundColor ??
              resolvePanelColor(st?.bg ?? '') ??
              (useThemeFrame ? theme.controlBg : null) ??
              InspectorSkin.well)
        : null;
    final border =
        borderColor ??
        resolvePanelColor(st?.border ?? '') ??
        (useThemeFrame ? theme.border : null) ??
        Grey.g26;

    final Widget surface;
    if (framed) {
      final inner = clipFramed
          ? ClipRRect(
              borderRadius: BorderRadius.circular(math.max(0, rad - 1)),
              child: child,
            )
          : child;
      surface = Container(
        height: height,
        padding: padding,
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(rad),
          border: bw > 0 ? Border.all(color: border, width: bw) : null,
          boxShadow: st?.shadow == null ? null : [st!.shadow!.toBoxShadow()],
        ),
        child: inner,
      );
    } else {
      final Widget inner;
      if (unframedRadius != null) {
        inner = ClipRRect(
          borderRadius: BorderRadius.circular(unframedRadius!),
          child: child,
        );
      } else if (clipUnframedRect) {
        inner = ClipRect(child: child);
      } else {
        inner = child;
      }
      surface = SizedBox(height: height, child: inner);
    }
    return label.isEmpty
        ? surface
        : PanelFieldLabel(label: label, color: labelColor, child: surface);
  }
}
