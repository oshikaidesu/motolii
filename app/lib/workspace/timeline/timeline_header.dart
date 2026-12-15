// The row above the tracks: project name, transport buttons, playhead time, tempo and zoom controls.
import 'dart:async' show Timer;
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'package:motolii/workspace/commands/command_keys.dart' show keysOf;
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/primitives/controls.dart'
    show Chip, ChipLook, IconPress, Pressable;
import 'package:motolii/widgets/overlays/tip.dart' show Tip;
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/widgets/primitives/number_field.dart';
import 'package:motolii/widgets/primitives/panel_header.dart';
import 'package:motolii/widgets/gestures/text_gestures.dart';
import 'package:motolii/widgets/painting/timeline_painters.dart'
    show TimelineGlyphs;
import 'package:motolii/workspace/state/timeline/timeline_grid.dart';

import 'package:motolii/workspace/state/timeline/timeline_service.dart'
    as timeline_service;
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/timeline_metrics.dart';
import 'package:motolii/workspace/timeline/timeline_paint.dart';
import 'package:motolii/workspace/timeline/timeline_speed.dart';
import 'package:motolii/widgets/primitives/mini_slider.dart';
import 'package:motolii/workspace/state/document/engine_access.dart'
    show projectOpen;

/// The timeline header. Narrow widths drop the total time, then the project name and layer summary, then the zoom slider.
class TimelineHeader extends StatelessWidget {
  const TimelineHeader({
    super.key,
    required this.ws,
    required this.zoom,
    this.pixelsPerFrame,
    required this.onToggle,
    required this.onStep,
    required this.onLoop,
    required this.onZoom,
    required this.onFit,
    required this.onMark,
  });
  final WorkspaceController ws;
  final double zoom;
  final double? pixelsPerFrame;
  final VoidCallback onToggle, onLoop, onFit, onMark;
  final ValueChanged<int> onStep;
  final void Function(double z, {int? anchor, bool animate}) onZoom;

  @override
  Widget build(BuildContext context) {
    final big = TextStyles.value(Grey.g76).copyWith(
      fontSize: TextStyles.px(14),
      fontWeight: FontWeight.w500,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final picked = ws.keys.length, layer = ws.layer;
    return PanelHeader(
      '',
      height: TimelineMetrics.header,
      child: LayoutBuilder(
        builder: (context, box) {
          final roomy = box.maxWidth >= 1060,
              mid = box.maxWidth >= 900,
              slide =
                  box.maxWidth >=
                  820; // Narrower than this, only the zoom buttons remain.
          final narrow = box.maxWidth < 820;
          final row = Row(
            mainAxisSize: narrow ? MainAxisSize.min : MainAxisSize.max,
            children: [
              _RoundButton(
                TimelineGlyphs.toStart,
                key: const ValueKey('ws-tl-start'),
                tip: 'Go to Start',
                keys: keysOf(context, 'frame.first'),
                onTap: () => onStep(-ws.frame),
              ),
              SizedBox(width: Shape.s(2)),
              _RoundButton(
                TimelineGlyphs.stepBack,
                key: const ValueKey('ws-tl-back'),
                tip: 'Step Back',
                keys: keysOf(context, 'frame.previous'),
                onTap: () => onStep(-1),
              ),
              SizedBox(width: Shape.s(2)),
              ValueListenableBuilder<int>(
                // Only the play button listens to playback, so the rest of the row is not rebuilt.
                valueListenable: ws.on[WorkspaceAspect.playing]!,
                builder: (_, _, _) => _RoundButton(
                  ws.playing ? TimelineGlyphs.pause : TimelineGlyphs.play,
                  key: const ValueKey('ws-tl-play'),
                  tip: ws.playing ? 'Pause' : 'Play',
                  keys: keysOf(context, 'play.continue'),
                  width: Shape.z(34),
                  on: ws.playing,
                  rest: WindowTokens.accent,
                  onTap: onToggle,
                ),
              ),
              SizedBox(width: Shape.s(2)),
              _RoundButton(
                TimelineGlyphs.stepFwd,
                key: const ValueKey('ws-tl-fwd'),
                tip: 'Step Forward',
                keys: keysOf(context, 'frame.next'),
                onTap: () => onStep(1),
              ),
              SizedBox(width: Shape.s(2)),
              _RoundButton(
                TimelineGlyphs.toEnd,
                key: const ValueKey('ws-tl-end'),
                tip: 'Go to End',
                keys: keysOf(context, 'frame.last'),
                onTap: () => onStep(ws.composition.duration - ws.frame),
              ),
              SizedBox(width: Shape.s(2)),
              ValueListenableBuilder<bool>(
                valueListenable: ws.loopNotifier,
                builder: (_, loopOn, _) => _RoundButton(
                  TimelineGlyphs.loop,
                  key: const ValueKey('ws-tl-loop'),
                  tip: loopOn ? 'Loop On' : 'Loop Off',
                  keys: keysOf(context, 'loop.toggle'),
                  on: loopOn,
                  onTap: onLoop,
                ),
              ),
              SizedBox(width: Shape.s(2)),
              ValueListenableBuilder<bool>(
                valueListenable: timeline_service.timelineSnapNotifier,
                builder: (_, snapOn, _) => _RoundButton(
                  TimelineGlyphs.snap,
                  key: const ValueKey('ws-tl-snap'),
                  tip: snapOn
                      ? 'Snap On (hold ⌘ to drag freely)'
                      : 'Snap Off (hold ⌘ to snap)',
                  on: snapOn,
                  onTap: timeline_service.toggleTimelineSnap,
                ),
              ),
              SizedBox(width: Shape.s(2)),
              ListenableBuilder(
                // Like the Set button in Ableton Live: adds a marker at the playhead, or removes the one already there.
                listenable: Listenable.merge([
                  ws.moment,
                  ws.on[WorkspaceAspect.document],
                ]),
                builder: (_, _) => _RoundButton(
                  ws.marks.any(
                        (k) =>
                            (k.$1 * ws.composition.frameRate).round() ==
                            ws.frame,
                      )
                      ? TimelineGlyphs.minus
                      : TimelineGlyphs.plus,
                  key: const ValueKey('ws-tl-mark'),
                  tip: 'Add or Remove a Marker at the Playhead',
                  width: Shape.z(66),
                  label: 'Marker',
                  onTap: onMark,
                ),
              ),
              SizedBox(width: Shape.s(12)),
              // The playhead time. Clicking it lets the user type a time, as in the current time display of Premiere Pro and After Effects.
              // Return moves the playhead there; Esc or a click elsewhere leaves it where it was.
              ValueListenableBuilder<int>(
                valueListenable: ws.moment,
                builder: (_, _, _) => NumberField(
                  key: const ValueKey('ws-tl-time'),
                  editorKey: const ValueKey('ws-tl-time-words'),
                  value: () => ws.frame.toDouble(),
                  text: (_, _) => ws.timecode(), // The whole text starts selected, so typing replaces it.
                  style: big.copyWith(color: Grey.g100),
                  accent: WindowTokens.accent,
                  allow: null,
                  parse: (said) => parseTimecode(
                    said,
                    ws.frame,
                    ws.composition.frameRate,
                  )?.toDouble(),
                  sayOnLeave: false,
                  onType: (to) => onStep(math.max(0, to.round()) - ws.frame),
                  paint: (_, shown, typing) => typing
                      ? SizedBox(width: Shape.z(72), child: shown)
                      : Text(
                          ws.timecode(),
                          style: big,
                        ), // One colour and one weight for the whole time.
                ),
              ),
              SizedBox(width: Shape.s(8)),
              if (roomy) ...[
                Tip(
                  'Auto end — grows and shrinks with your timeline',
                  child: Text(
                    '/ ${ws.timecode(ws.composition.duration)}',
                    style: TextStyles.value(Grey.g56),
                  ),
                ),
                SizedBox(width: Shape.s(10)),
              ],
              _PreviewRateChip(ws: ws),
              SizedBox(width: Shape.s(4)),
              _Tempo(ws: ws, pixelsPerFrame: pixelsPerFrame),
              SizedBox(width: Shape.s(12)),
              if (layer != null && layer.kind.canTimeStretch && !mid) ...[
                TimelineSpeedControl(ws: ws, layer: layer),
                SizedBox(width: Shape.s(6)),
              ],
              if (mid && layer != null)
                Flexible(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      layerKindChip(layer.kind, tone: layer.tone),
                      SizedBox(width: Shape.s(6)),
                      Flexible(
                        child: Text(
                          layer.name,
                          style: TextStyles.label(Grey.g76),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      SizedBox(width: Shape.s(5)),
                      Text(
                        picked > 0
                            ? '· $picked key${picked == 1 ? '' : 's'}'
                            : '· ${layer.keys.length} key${layer.keys.length == 1 ? '' : 's'}',
                        style: TextStyles.label(Grey.g56),
                        maxLines: 1,
                      ),
                      SizedBox(width: Shape.s(6)),
                      TimelineSpeedControl(ws: ws, layer: layer),
                    ],
                  ),
                ),
              if (!narrow) const Spacer() else SizedBox(width: Shape.s(8)),
              _RoundButton(
                TimelineGlyphs.minus,
                key: const ValueKey('ws-tl-zoom-out'),
                tip: 'Zoom Out',
                size: Shape.z(22),
                onTap: () => onZoom(zoom / 1.5),
              ),
              SizedBox(width: Shape.s(4)),
              if (slide) ...[
                MiniSlider(
                  key: const ValueKey('ws-tl-zoom'),
                  values: [
                    ((math.log(
                                  zoom.clamp(
                                    TimelineMetrics.minZoom,
                                    TimelineMetrics.maxZoom,
                                  ),
                                ) -
                                math.log(TimelineMetrics.minZoom)) /
                            (math.log(TimelineMetrics.maxZoom) -
                                math.log(TimelineMetrics.minZoom)))
                        .clamp(0.0, 1.0),
                  ],
                  width: Shape.z(96),
                  step: .001,
                  height: 22,
                  groove: 6,
                  well: WindowTokens.well,
                  fill: Grey.g44,
                  thumb: const Size.square(12),
                  thumbColor: Grey.g91,
                  onChanged: (v) => onZoom(
                    TimelineMetrics.minZoom *
                        math
                            .pow(
                              TimelineMetrics.maxZoom / TimelineMetrics.minZoom,
                              v.first,
                            )
                            .toDouble(),
                    animate: false,
                  ),
                ),
                SizedBox(width: Shape.s(4)),
              ],
              _RoundButton(
                TimelineGlyphs.plus,
                key: const ValueKey('ws-tl-zoom-in'),
                tip: 'Zoom In',
                size: Shape.z(22),
                onTap: () => onZoom(zoom * 1.5),
              ),
              SizedBox(width: Shape.s(4)),
              _RoundButton(
                TimelineGlyphs.fit,
                key: const ValueKey('ws-tl-fit'),
                tip: 'Fit the Project',
                size: Shape.z(22),
                width: Shape.z(46),
                label: 'Fit',
                lit: (zoom - 1.0).abs() <= 0.01,
                onTap: onFit,
              ),
            ],
          );
          return narrow
              ? SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: row,
                )
              : row;
        },
      ),
    );
  }
}

/// Parses a typed time the way Premiere Pro's timecode field reads it.
/// Digits are read from the right as frames, seconds and minutes, so 852, 8:52 and 8.52 all mean 8 seconds 52 frames.
/// A leading + or - makes the time relative to [now] (+30 is 30 frames later). Returns null if [said] is not a time.
int? parseTimecode(String said, int now, int fps) {
  final m = RegExp(r'^\s*([+-]?)([\d:.;]+)\s*$').firstMatch(halfWidth(said));
  if (m == null) return null;
  final parts = m[2]!.split(RegExp(r'[:.;]'));
  final fields = parts.length > 1
      ? [for (final p in parts.reversed) int.tryParse(p) ?? 0]
      : [
          for (
            var s = parts.single;
            s.isNotEmpty;
            s = s.length > 2 ? s.substring(0, s.length - 2) : ''
          )
            int.parse(s.length > 2 ? s.substring(s.length - 2) : s),
        ];
  final f =
      fields[0] +
      (fields.length > 1 ? fields[1] * fps : 0) +
      (fields.length > 2 ? fields[2] * 60 * fps : 0);
  return switch (m[1]) {
    '+' => now + f,
    '-' => now - f,
    _ => f,
  };
}

/// A round icon button that lights up on hover. [on] fills it with the accent colour, [lit] raises it in grey.
class _RoundButton extends StatelessWidget {
  const _RoundButton(
    this.g, {
    super.key,
    this.onTap,
    this.on = false,
    this.lit = false,
    this.size = 24,
    this.width,
    this.rest,
    this.label,
    this.tip = '',
    this.keys = '',
  });
  final String tip, keys;
  final TimelineGlyphs g;
  final VoidCallback? onTap;
  final bool on, lit;
  final double size;
  final double? width;
  final Color? rest;
  final String? label;
  @override
  Widget build(BuildContext context) => IconPress(
    (ink) => Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Glyph(g, size: 11, color: ink),
        if (label case final l?) ...[
          SizedBox(width: Shape.s(4)),
          // The button has a fixed width: a label wider than it is cut short
          // instead of overflowing the row.
          Flexible(
            child: Text(
              l,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: TextStyles.micro(ink).bold,
            ),
          ),
        ],
      ],
    ),
    onTap: onTap,
    tip: tip,
    keys: keys,
    on: on,
    lit: lit,
    size: size,
    width: width,
    rest:
        DarkGrey.transparent, // Flat at rest; the button shows itself on hover.
    ink: rest ?? Grey.g56,
  );
}

/// The project's tempo, shown beside the frame rate Control Bar.
/// Clicking it lets the user type a value. Tap sets it from presses made in time with the beat; more presses give a more
/// accurate value (see "Tapping the Tempo" in the Live manual). With no tempo set, no beats are shown.
class _Tempo extends StatefulWidget {
  const _Tempo({required this.ws, this.pixelsPerFrame});
  final WorkspaceController ws;
  final double? pixelsPerFrame;
  @override
  State<_Tempo> createState() => _TempoState();
}

class _TempoState extends State<_Tempo> {
  final _taps = <DateTime>[];
  final _field = GlobalKey<TypedFieldState>();
  bool _typing = false;
  bool _tapping = false; // True while Tap is pressed. Tap takes keyboard focus from the field, so the field stays open until the taps stop.
  Timer? _tapped;

  // Called when editing ends. [said] is the typed text, or null if the user cancelled with Esc.
  void _left(String? said) {
    setState(() => _typing = false);
    final bpm = parseNumber(said ?? '') ?? 0; // An empty field means no tempo.
    if (said != null && bpm != widget.ws.bpm) _set(bpm);
  }

  @override
  void dispose() {
    _tapped?.cancel();
    super.dispose();
  }

  static String _said(double bpm) =>
      bpm == bpm.roundToDouble() ? '${bpm.round()}' : bpm.toStringAsFixed(1);

  void _set(double bpm) {
    final ws = widget.ws;
    ws.after(
      timeline_service.setTempo(ws, bpm.clamp(0, 999)),
      (_, _) => ws.reread(),
    );
  }

  void _tap() {
    final now = DateTime.now();
    _tapped?.cancel();
    _tapped = Timer(const Duration(milliseconds: 2500), () {
      _tapping = false;
      if (mounted && _field.currentState?.focused != true) {
        setState(() => _typing = false);
      }
    });
    if (_taps.isNotEmpty && now.difference(_taps.last).inMilliseconds > 2000) {
      _taps.clear();
    }
    _taps.add(now);
    if (_taps.length < 2) return;
    final bpm =
        (60000 *
                (_taps.length - 1) /
                now.difference(_taps.first).inMilliseconds)
            .clamp(20.0, 999.0);
    _field.currentState?.put(_said((bpm * 10).roundToDouble() / 10));
    _set((bpm * 10).roundToDouble() / 10);
  }

  @override
  Widget build(BuildContext context) {
    final ws = widget.ws, bpm = ws.bpm;
    if (!projectOpen(ws)) return const SizedBox.shrink();
    if (!_typing) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Pressable(
            key: const ValueKey('ws-tl-bpm'),
            cursor: SystemMouseCursors.text,
            onTap: () {
              _taps.clear();
              setState(() => _typing = true);
            },
            builder: (_, _) => Chip(
              label: bpm > 0 ? '${_said(bpm)} BPM' : 'BPM',
              look: _readout(),
            ),
          ),
          if (bpm > 0) ...[
            SizedBox(width: Shape.s(4)),
            () {
              final beats = ws.beats;
              final ppf = widget.pixelsPerFrame;
              final folded =
                  beats != null && ppf != null && beats.step * ppf < 8;
              final divLabel = ws.beatDivision.label;
              return Tip(
                folded
                    ? '$divLabel snap active · zoom in to show sub-beat grid lines'
                    : 'Beat grid subdivision ($divLabel)',
                child: Pressable(
                  key: const ValueKey('ws-tl-bpm-div'),
                  onTap: () => ws.setBeatDivision(ws.beatDivision.next),
                  builder: (_, _) => Chip(
                    label: folded ? '$divLabel·' : divLabel,
                    look: _readout(muted: folded),
                  ),
                ),
              );
            }(),
          ],
        ],
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          key: const ValueKey('ws-tl-bpm-words'),
          width: Shape.z(42),
          child: TypedField(
            key: _field,
            text: bpm > 0 ? _said(bpm) : '',
            take: true,
            escapes: true,
            hold: () => _tapping,
            style: TextStyles.value(Grey.g95)
                .copyWith(fontSize: TextStyles.px(10.5)),
            cursor: WindowTokens.accent,
            selection: WindowTokens.accent.withValues(alpha: .3),
            onDone: _left,
          ),
        ),
        SizedBox(width: Shape.s(4)),
        Listener(
          onPointerDown: (_) => _tapping = true,
          child: Pressable(
            key: const ValueKey('ws-tl-bpm-tap'),
            onTap: _tap,
            builder: (_, _) => Chip(label: 'Tap', look: _readout(mono: false)),
          ),
        ),
      ],
    );
  }
}

/// Non-destructive preview speed toggle (1x / 0.5x / 0.25x) for slow-motion inspection.
class _PreviewRateChip extends StatelessWidget {
  const _PreviewRateChip({required this.ws});
  final WorkspaceController ws;

  static String _label(double r) => r == r.roundToDouble()
      ? '${r.round()}×'
      : '${r.toStringAsFixed(r == 0.25 ? 2 : 1)}×';

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<double>(
    valueListenable: ws.previewRateListenable,
    builder: (context, rate, _) {
      final slow = (rate - 1.0).abs() >= 0.01;
      final tip = slow
          ? 'Preview Speed ${_label(rate)} · Click to cycle, right-click for 1×'
          : 'Preview Speed 1× · Click for Slow Motion';
      return GestureDetector(
        onSecondaryTap: slow ? () => ws.previewRate = 1.0 : null,
        child: Tip(
          tip,
          keys: keysOf(context, 'play.slowMotion'),
          child: Chip(
            key: const ValueKey('ws-tl-preview-rate'),
            label: _label(rate),
            on: slow,
            onTap: ws.playhead.cyclePreviewRate,
            look: ChipLook(
              height: 20,
              padX: 7,
              radius: WindowTokens.radius,
              center: true,
              fill: WindowTokens.well,
              hoverFill: WindowTokens.raised,
              onFill: Grey.g91,
              ink: Grey.g76,
              hoverInk: Grey.g95,
              onInk: Grey.g07,
              onWeight: FontWeight.w600,
              text: (c) =>
                  TextStyles.value(c).copyWith(fontSize: TextStyles.px(10.5)),
            ),
          ),
        ),
      );
    },
  );
}

/// Chip style of the header's readouts: well background, Grey.g91 text, and the same corner radius as the buttons.
ChipLook _readout({bool mono = true, bool muted = false}) => ChipLook.readout(
  ink: muted ? Grey.g56 : Grey.g91,
  size: 10.5,
  radius: WindowTokens.radius,
  mono: mono,
);
