// Timeline speed control (AbsentMotion-inspired): compact speed chip in the
// timeline header opening a popover with speed presets, reverse toggle, slider,
// and Start / Now / End hold-point anchor for `doc_time_stretch`.
import 'package:flutter/widgets.dart';
import 'package:naked_ui/naked_ui.dart'
    show
        NakedPopover,
        NakedSlider,
        NakedToggle,
        NakedToggleGroup,
        NakedToggleOption,
        OverlayAlignment,
        OverlayPositionConfig,
        OverlaySide;

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/overlays/tip.dart' show Tip;
import 'package:motolii/widgets/primitives/controls.dart' show Chip, ChipLook;

import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/timeline/timeline_service.dart'
    as timeline_service;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/document/engine_access.dart'
    show projectOpen;

/// Standard playback-speed snaps (matching AbsentMotion's SpeedPanel).
const timelineSpeedPresets = <double>[0.25, 0.5, 0.75, 1.0, 2.0, 3.0];

/// Hold-point anchors accepted by the engine's `doc_time_stretch`.
const timelineSpeedHolds = <({String id, String label})>[
  (id: 'start', label: 'Start'),
  (id: 'now', label: 'Now'),
  (id: 'end', label: 'End'),
];

/// Formats a speed multiplier concisely (e.g. `1×`, `0.5×`, `-1.5×`).
String formatSpeed(double s) {
  final rounded = (s * 100).round() / 100;
  if (rounded == rounded.roundToDouble()) return '${rounded.round()}×';
  final two = rounded.toStringAsFixed(2);
  return '${two.endsWith('0') ? two.substring(0, two.length - 1) : two}×';
}

/// Compact speed readout chip in the timeline header with an interactive
/// AbsentMotion-style speed & hold-anchor popover.
class TimelineSpeedControl extends StatefulWidget {
  const TimelineSpeedControl({
    required this.ws,
    required this.layer,
    super.key,
  });

  final WorkspaceController ws;
  final Layer layer;

  @override
  State<TimelineSpeedControl> createState() => _TimelineSpeedControlState();
}

class _TimelineSpeedControlState extends State<TimelineSpeedControl> {
  final _popover = MenuController();
  double? _draft;

  bool get _canStretch => widget.layer.kind.canTimeStretch;

  double _currentSpeed() => projectOpen(widget.ws)
      ? timeline_service.layerSpeed(widget.ws, widget.layer.id)
      : (widget.layer.media?.speed ?? 1.0);

  String _currentHold() => projectOpen(widget.ws)
      ? timeline_service.layerSpeedHold(widget.ws, widget.layer.id)
      : 'start';

  void _applySpeed(double speed) {
    final ws = widget.ws;
    if (!projectOpen(ws)) return;
    final clean = speed.abs() < 0.05 ? (speed < 0 ? -0.1 : 0.1) : speed;
    final hold = _currentHold();
    ws.after(
      timeline_service.stretchLayerSpeed(
        ws,
        widget.layer.id,
        clean,
        hold,
        ws.frame / ws.composition.frameRate,
      ),
      (_, _) => ws.reread(),
    );
  }

  void _setHold(String hold) {
    final ws = widget.ws;
    if (!projectOpen(ws)) return;
    ws.after(timeline_service.setSpeedHold(ws, widget.layer.id, hold), (_, _) {
      ws.reread();
      if (mounted) setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!_canStretch || !projectOpen(widget.ws)) {
      return const SizedBox.shrink();
    }
    final speed = _draft ?? _currentSpeed();
    final modified = (speed - 1.0).abs() > 0.01;
    final look = ChipLook.readout(
      ink: modified ? WindowTokens.accentInk : Grey.g91,
      size: 10.5,
      radius: WindowTokens.radius,
    );

    return NakedPopover(
      controller: _popover,
      useRootOverlay: true,
      positioning: OverlayPositionConfig(
        side: OverlaySide.bottom,
        alignment: OverlayAlignment.start,
        sideOffset: Shape.s(4),
      ),
      onOpen: () => setState(() => _draft = null),
      onClose: () {
        if (_draft != null) setState(() => _draft = null);
      },
      popoverBuilder: (context, info) => _SpeedPopover(
        speed: _draft ?? _currentSpeed(),
        hold: _currentHold(),
        onPreview: (v) => setState(() => _draft = v),
        onCommit: (v) {
          setState(() => _draft = null);
          _applySpeed(v);
        },
        onHold: _setHold,
      ),
      builder: (_, _, _) => Tip(
        'Layer speed & reverse',
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: Chip(
            key: const ValueKey('ws-tl-speed'),
            label: formatSpeed(speed),
            look: look,
          ),
        ),
      ),
    );
  }
}

class _SpeedPopover extends StatelessWidget {
  const _SpeedPopover({
    required this.speed,
    required this.hold,
    required this.onPreview,
    required this.onCommit,
    required this.onHold,
  });

  final double speed;
  final String hold;
  final ValueChanged<double> onPreview;
  final ValueChanged<double> onCommit;
  final ValueChanged<String> onHold;

  @override
  Widget build(BuildContext context) {
    final reversed = speed < 0;
    final mag = speed.abs().clamp(0.1, 4.0);
    final sign = reversed ? -1.0 : 1.0;
    final activePreset = timelineSpeedPresets
        .where((p) => (mag - p).abs() < 0.02)
        .firstOrNull;

    return Container(
      key: const ValueKey('ws-tl-speed-popover'),
      width: Shape.z(236),
      padding: EdgeInsets.all(Shape.s(10)),
      decoration: BoxDecoration(
        color: WindowTokens.card,
        borderRadius: Shape.round(6),
        border: Border.all(color: Grey.g26),
        boxShadow: WindowTokens.lift,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text('Speed', style: TextStyles.micro(Grey.g63)),
              const Spacer(),
              Text(formatSpeed(speed), style: TextStyles.value(Grey.g95).bold),
              SizedBox(width: Shape.s(6)),
              NakedToggle(
                key: const ValueKey('ws-tl-speed-rev'),
                value: reversed,
                enableFeedback: false,
                mouseCursor: SystemMouseCursors.click,
                semanticLabel: 'Reverse',
                onChanged: (_) => onCommit(-speed),
                builder: (_, st, _) => Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: Shape.s(5),
                    vertical: Shape.s(2),
                  ),
                  decoration: BoxDecoration(
                    color: reversed
                        ? WindowTokens.accent
                        : (st.isHovered
                              ? WindowTokens.raised
                              : WindowTokens.well),
                    borderRadius: Shape.round(3),
                  ),
                  child: Text(
                    'Rev',
                    style: TextStyles.micro(
                      reversed ? WindowTokens.onAccent : Grey.g76,
                    ),
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: Shape.s(6)),
          // Magnitude slider (0.1× .. 4.0×), preserving sign; commits on release.
          NakedSlider(
            key: const ValueKey('ws-tl-speed-slider'),
            values: [(mag - 0.1) / 3.9],
            min: 0,
            max: 1,
            step: 0.005,
            mouseCursor: SystemMouseCursors.resizeLeftRight,
            enableFeedback: false,
            onChanged: (v) {
              final next = 0.1 + v.first * 3.9;
              onPreview(sign * (next * 20).round() / 20);
            },
            onChangeEnd: (v) {
              final next = 0.1 + v.first * 3.9;
              onCommit(sign * (next * 20).round() / 20);
            },
            builder: (_, st, _) {
              final width = Shape.z(214);
              final tw = Shape.z(12), pad = tw / 2;
              final x = pad + (width - 2 * pad) * st.visualPercentageAt(0);
              Widget bar(double w, Color c) => Container(
                width: w,
                height: Shape.z(4),
                decoration: BoxDecoration(
                  color: c,
                  borderRadius: Shape.round(2),
                ),
              );
              return SizedBox(
                width: width,
                height: Shape.z(20),
                child: Stack(
                  alignment: Alignment.centerLeft,
                  children: [
                    bar(width, WindowTokens.well),
                    Positioned(left: 0, child: bar(x, WindowTokens.accent)),
                    Positioned(
                      left: x - tw / 2,
                      child: Container(
                        width: tw,
                        height: tw,
                        decoration: BoxDecoration(
                          color: Grey.g95,
                          borderRadius: const BorderRadius.all(
                            Radius.circular(99),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
          SizedBox(height: Shape.s(6)),
          NakedToggleGroup<double>(
            selectedValue: activePreset,
            onChanged: (p) {
              if (p != null) onCommit(sign * p);
            },
            child: Row(
              children: [
                for (final p in timelineSpeedPresets)
                  Expanded(
                    child: Padding(
                      padding: EdgeInsets.symmetric(horizontal: Shape.s(1)),
                      child: NakedToggleOption<double>(
                        key: ValueKey('ws-tl-speed-preset-$p'),
                        value: p,
                        enableFeedback: false,
                        mouseCursor: SystemMouseCursors.click,
                        semanticLabel: formatSpeed(p),
                        builder: (_, st, _) {
                          final on = activePreset == p;
                          return Container(
                            height: Shape.z(20),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: on
                                  ? WindowTokens.accent
                                  : (st.isHovered
                                        ? WindowTokens.raised
                                        : WindowTokens.well),
                              borderRadius: Shape.round(3),
                            ),
                            child: Text(
                              formatSpeed(p),
                              style: TextStyles.micro(
                                on ? WindowTokens.onAccent : Grey.g76,
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
              ],
            ),
          ),
          SizedBox(height: Shape.s(8)),
          Row(
            children: [
              Text('Hold at', style: TextStyles.micro(Grey.g63)),
              SizedBox(width: Shape.s(8)),
              Expanded(
                child: NakedToggleGroup<String>(
                  selectedValue: hold,
                  onChanged: (id) {
                    if (id != null) onHold(id);
                  },
                  child: Row(
                    children: [
                      for (final h in timelineSpeedHolds)
                        Expanded(
                          child: Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: Shape.s(1),
                            ),
                            child: NakedToggleOption<String>(
                              key: ValueKey('ws-tl-speed-hold-${h.id}'),
                              value: h.id,
                              enableFeedback: false,
                              mouseCursor: SystemMouseCursors.click,
                              semanticLabel: h.label,
                              builder: (_, st, _) {
                                final on = hold == h.id;
                                return Container(
                                  height: Shape.z(20),
                                  alignment: Alignment.center,
                                  decoration: BoxDecoration(
                                    color: on
                                        ? WindowTokens.accent
                                        : (st.isHovered
                                              ? WindowTokens.raised
                                              : WindowTokens.well),
                                    borderRadius: Shape.round(3),
                                  ),
                                  child: Text(
                                    h.label,
                                    style: TextStyles.micro(
                                      on ? WindowTokens.onAccent : Grey.g76,
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
