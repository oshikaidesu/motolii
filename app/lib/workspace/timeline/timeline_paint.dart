// The workspace timeline's drawing: ruler, track rows, playhead, overview strip and the kind chip.
// Every painter takes plain values and repaints only when one of them changes; nothing here ticks.
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/foundation.dart' show listEquals, ValueListenable;
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/primitives/controls.dart' show Badge;
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/timeline/timeline_metrics.dart';
import 'package:motolii/workspace/timeline/timeline_viewport.dart';

/// One child layer's mini-bar drawn inside a Group Track bar (Ableton-style group overview).
typedef GroupPreviewClip = ({
  int id,
  int inF,
  int outF,
  Color color,
  bool dim,
  List<int> keys,
});

/// One enclosing group's vertical bracket rail on a row, ordered outermost to innermost.
typedef GroupRail = ({Color color, bool isLast});

/// One row as drawn: a snapshot of the layer plus how the panel shows it.
@immutable
class TimelineRow {
  const TimelineRow({
    required this.name,
    required this.kind,
    required this.inF,
    required this.outF,
    required this.keys,
    required this.picked,
    this.id = 0,
    this.selected = false,
    this.dim = false,
    this.locked = false,
    this.clipped = false,
    this.hasAudio = false,
    this.audioMuted = false,
    this.wave,
    this.frames,
    this.form,
    this.fill,
    this.outline = false,
    this.tone,
    this.stretches = const [],
    this.lane,
    this.laneWays,
    this.laneOn = const {},
    this.whole,
    this.groupClips = const [],
    this.groupCount = 0,
    this.groupOpen = false,
    this.groupRole = '',
    this.copyBehind = false,
    this.groupRails = const [],
    this.linkedGroupColors = const [],
    this.linkedMemberCount = 0,
    this.linkHighlight,
    this.linkedGhost = false,
    this.fadeIn = 0,
    this.fadeOut = 0,
  });

  final int id;
  final bool hasAudio;

  /// True when an audio layer or video layer's audio track is muted (volume <= 0.001).
  final bool audioMuted;

  final (int, int)? whole; // The whole length of a video as it lies, cut or not: the pale slip-edit bar of After Effects.
  final List<Stretch> stretches; // The easing of each stretch between keyframes, drawn between them.

  /// A property's own lane in place of a bar
  /// Holds each keyframe's frame and where its value stands between the lowest and highest value of the property's
  /// keyframes (0 to 1). Null for a layer's row.
  final List<(int, double)>? lane;
  final List<List<double>>? laneWays; // The easing curve from each keyframe to the next: 0 at the keyframe, 1 at the next.
  final Set<int> laneOn; // Indices of the stretches selected on this lane.
  final Color?
  tone; // The label colour. Null uses the colour of the layer's kind.
  final String name;
  final List<double>? wave; // How loud the sound is at each frame of the bar, in dB. Null if there is no sound.
  final List<ui.Image>? frames; // One image per stretch of a video's bar. Null if not a video or not read yet.
  final String? form; // A shape's form as named by the engine (rect, circle, star...), drawn as a small icon at the row's left.
  final Color? fill;
  final bool
  outline; // True if the shape has no fill; [fill] is then the stroke colour.
  final LayerKind kind;
  final int inF, outF;
  final List<int> keys;
  final Set<int> picked;

  /// [clipped] means the layer is cut to the layer under it; a mark before its name shows this
  final bool selected, dim, locked, clipped;

  /// Child mini-clips shown inside a group's bar, total descendant count, whether unfolded, and ancestor rails.
  final List<GroupPreviewClip> groupClips;
  final int groupCount;
  final bool groupOpen;

  /// Quiet role badge on Group rows (`'Mask'`, `'Excl'`, or `'Each'`) and backdrop-sampling shape flag.
  final String groupRole;
  final bool copyBehind;
  final List<GroupRail> groupRails;

  /// Label tones of linked groups affecting this row, linked member count (for groups), and active link-selection highlight.
  final List<Color> linkedGroupColors;
  final int linkedMemberCount;
  final Color? linkHighlight;

  /// True for a translucent reference bar pulled in under an expanded Group row (edits the real linked layer in sync).
  final bool linkedGhost;

  /// Opacity fade-in / fade-out durations in frames derived directly from the
  /// layer's `opacity` keyframes (used for cameras and all visible layers).
  final int fadeIn, fadeOut;
  bool _sameGroupState(TimelineRow other) =>
      other.groupCount == groupCount &&
      other.groupOpen == groupOpen &&
      other.groupRole == groupRole &&
      other.copyBehind == copyBehind &&
      listEquals(other.groupRails, groupRails) &&
      listEquals(other.linkedGroupColors, linkedGroupColors) &&
      other.linkedMemberCount == linkedMemberCount &&
      other.linkHighlight == linkHighlight &&
      other.linkedGhost == linkedGhost;

  @override
  bool operator ==(Object other) =>
      other is TimelineRow &&
      other.id == id &&
      other.name == name &&
      other.kind == kind &&
      other.tone == tone &&
      other.inF == inF &&
      other.outF == outF &&
      other.hasAudio == hasAudio &&
      other.audioMuted == audioMuted &&
      listEquals(other.keys, keys) &&
      setEquals(other.picked, picked) &&
      other.selected == selected &&
      other.dim == dim &&
      other.locked == locked &&
      other.clipped == clipped &&
      other.whole == whole &&
      identical(other.wave, wave) &&
      identical(
        other.frames,
        frames,
      ) && // Read once per change: the same list until the project changes.
      other.form == form &&
      other.fill == fill &&
      other.outline == outline &&
      listEquals(other.lane, lane) &&
      listEquals(other.laneWays, laneWays) &&
      setEquals(other.laneOn, laneOn) &&
      _sameGroupState(other) &&
      other.fadeIn == fadeIn &&
      other.fadeOut == fadeOut &&
      other.groupClips.length == groupClips.length &&
      [
        for (var i = 0; i < groupClips.length; i++)
          other.groupClips[i].id == groupClips[i].id &&
              other.groupClips[i].inF == groupClips[i].inF &&
              other.groupClips[i].outF == groupClips[i].outF &&
              other.groupClips[i].color == groupClips[i].color &&
              other.groupClips[i].dim == groupClips[i].dim &&
              listEquals(other.groupClips[i].keys, groupClips[i].keys),
      ].every((same) => same) &&
      other.stretches.length == stretches.length &&
      [
        for (var i = 0; i < stretches.length; i++)
          other.stretches[i].from == stretches[i].from &&
              other.stretches[i].to == stretches[i].to &&
              other.stretches[i].way == stretches[i].way,
      ].every((same) => same);
  @override
  int get hashCode => Object.hashAll([
    id,
    name,
    kind,
    inF,
    outF,
    Object.hashAll(keys),
    Object.hashAllUnordered(picked),
    Object.hashAllUnordered(laneOn),
    stretches.length,
    selected,
    dim,
    locked,
    audioMuted,
    groupCount,
    groupOpen,
    groupRole,
    copyBehind,
    groupClips.length,
    groupRails.length,
    linkedGhost,
    fadeIn,
    fadeOut,
  ]);
}

/// The width of a marker's flag on the ruler, which holds its name. Used both to draw the flag and to hit-test it.
double markerFlagWidth(String name) =>
    lineText(name, TextStyles.micro(Grey.g13).bold).width + 8;

/// The width of the flag of a marker at [x]: its name's width, cut short where the next marker begins.
/// Logic Pro likewise shows a marker's name only as far as the following marker. [xs] holds the x of every marker.
double markerFlagRoom(String name, double x, Iterable<double> xs) {
  final next = xs
      .where((o) => o > x)
      .fold<double?>(null, (a, o) => a == null || o < a ? o : a);
  final w = markerFlagWidth(name);
  return next == null ? w : math.max(6, math.min(w, next - x - 1));
}

// ---------------------------------------------------------------- tracks

/// Paints the playhead: a thin line with a small head.
/// Repaints from [viewport] and [moment] via [repaint], so a scroll and the advancing playhead repaint without
/// rebuilding the timeline's widgets.
class TimelinePlayheadPainter extends CustomPainter {
  TimelinePlayheadPainter({
    required this.viewport,
    required this.frame,
    required this.headTop,
    this.moment,
  }) : view = viewport.view,
       super(
         repaint: moment == null
             ? viewport as Listenable
             : Listenable.merge([moment, viewport]),
       );
  final TimelineViewport viewport;
  final TimelineView view;
  final int frame;
  final double headTop;
  final ValueListenable<int>? moment; // The current frame, read at paint time, so moving the playhead repaints without rebuilding.

  @override
  void paint(Canvas c, Size s) {
    final view = viewport.view;
    final frame = moment?.value ?? this.frame;
    final x = view.x(frame).roundToDouble();
    final w = Shape.z(9);
    final cx = x + .5;
    if (cx + w / 2 < 0 || cx - w / 2 > s.width) return;
    final p = Paint()..color = WindowTokens.playhead;
    final pillH = Shape.z(12);
    final pillCenterY = headTop + pillH / 2 + 1;
    final pill = RRect.fromRectAndRadius(
      Rect.fromCenter(center: Offset(cx, pillCenterY), width: w, height: pillH),
      Shape.r(4),
    );
    c.drawRect(Rect.fromLTWH(x, pillCenterY, 1, s.height - pillCenterY), p);
    p.color = WindowTokens.accent;
    c.drawRRect(pill, p);
    c.drawPath(
      Path()
        ..moveTo(cx - 4, pill.bottom)
        ..lineTo(cx + 4, pill.bottom)
        ..lineTo(cx, pill.bottom + 3.5)
        ..close(),
      p,
    );
  }

  @override
  bool shouldRepaint(TimelinePlayheadPainter o) =>
      o.view != view ||
      o.frame != frame ||
      o.headTop != headTop ||
      o.moment != moment;
}

// ---------------------------------------------------------------- overview (the horizontal scroll strip)

/// Paints the overview strip: the whole project in miniature with layer bars, work range, visible window, and playhead.
class TimelineOverviewPainter extends CustomPainter {
  TimelineOverviewPainter({
    required this.from,
    required this.to,
    required this.total,
    required this.duration,
    required this.frame,
    this.moment,
    required this.hot,
    this.work,
    this.loopNotifier,
  }) : super(repaint: Listenable.merge([?moment, ?loopNotifier]));
  final double from, to, total;
  final int duration, frame;
  final ValueListenable<int>? moment;
  final bool hot;
  final (int, int)? work;
  final ValueListenable<bool>? loopNotifier;

  @override
  void paint(Canvas c, Size s) {
    final p = Paint(), w = s.width - 8, span = math.max(1.0, total);
    double x(double f) => 4 + (f / span).clamp(0.0, 1.0) * w;
    c.drawRect(Offset.zero & s, p..color = WindowTokens.body);
    c.drawRRect(
      RRect.fromLTRBR(4, 3, s.width - 4, s.height - 3, Shape.r(3)),
      p..color = Grey.g13,
    );
    // Active loop-brace range inside the overview strip: accent when Loop is ON and narrowed, muted otherwise.
    if (work case (final wIn, final wOut)? when wOut > wIn) {
      final loopOn = loopNotifier?.value ?? false;
      final narrowed = wIn > 0 || wOut < duration;
      c.drawRect(
        Rect.fromLTRB(x(wIn.toDouble()), 3, x(wOut.toDouble()), s.height - 3),
        p
          ..color = (loopOn && narrowed)
              ? WindowTokens.accent.withValues(alpha: 0.34)
              : Grey.g20.withValues(alpha: 0.7),
      );
    }
    if (duration < span) {
      c.drawRect(
        Rect.fromLTWH(
          x(duration.toDouble()).roundToDouble(),
          3,
          1,
          s.height - 6,
        ),
        p..color = Grey.g38,
      );
    }
    // Viewport window frame (translucent fill + crisp border so miniature clips read through).
    final vx0 = x(from);
    final vx1 = math.max(x(to), vx0 + 12);
    final win = RRect.fromLTRBR(vx0, 3, vx1, s.height - 3, Shape.r(3));
    c.drawRRect(
      win,
      p..color = (hot ? Grey.g56 : Grey.g38).withValues(alpha: 0.35),
    );
    c.drawRRect(
      win,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0
        ..color = hot ? Grey.g76 : Grey.g44,
    );
    final now = moment?.value ?? frame;
    c.drawRect(
      Rect.fromLTWH(x(now.toDouble()).roundToDouble(), 2, 2, s.height - 4),
      p..color = WindowTokens.playhead,
    );
  }

  @override
  bool shouldRepaint(TimelineOverviewPainter o) =>
      o.from != from ||
      o.to != to ||
      o.total != total ||
      o.duration != duration ||
      o.moment != moment ||
      (moment == null && o.frame != frame) ||
      o.hot != hot ||
      o.work != work ||
      o.loopNotifier != loopNotifier;
}

// ---------------------------------------------------------------- kind chip

/// A row's small thumbnail
/// (screenshots 95 and 106 in docs/design/alight_motion_ui.md).
/// An image or video layer shows its image, a shape shows its form in its own fill, and other kinds show the mark of
/// their kind. Alight Motion's camera and audio are marks too. Its screenshots show no text thumbnail, so text keeps its mark.
class TimelineThumbnail extends StatelessWidget {
  const TimelineThumbnail(this.row, {super.key});
  final TimelineRow row;
  @override
  Widget build(BuildContext context) {
    final r = row;
    if (r.frames case final f? when f.isNotEmpty) {
      return ClipRRect(
        borderRadius: Shape.round(3),
        child: SizedBox.square(
          dimension: TimelineMetrics.chip,
          child: RawImage(
            image: f.first,
            fit: BoxFit.cover,
            opacity: AlwaysStoppedAnimation(r.dim ? .35 : 1),
          ),
        ),
      );
    }
    if (r.form case final form?
        when r.kind == LayerKind.shape && form != 'null') {
      return Container(
        width: TimelineMetrics.chip,
        height: TimelineMetrics.chip,
        decoration: BoxDecoration(
          color: Grey.g20,
          borderRadius: Shape.round(3),
        ),
        child: CustomPaint(
          painter: _FormPainter(
            form,
            (r.fill ?? layerKindColor(r.kind)).withValues(
              alpha: r.dim ? .35 : 1,
            ),
            outline: r.outline,
            copyBehind: r.copyBehind,
          ),
        ),
      );
    }
    return layerKindChip(r.kind, dim: r.dim, tone: r.tone);
  }
}

class _FormPainter extends CustomPainter {
  const _FormPainter(
    this.form,
    this.ink, {
    this.outline = false,
    this.copyBehind = false,
  });
  final String form;
  final Color ink;
  final bool outline;
  final bool copyBehind;
  @override
  void paint(Canvas c, Size s) {
    if (copyBehind) {
      final back = Paint()
        ..color = Grey.g63.withValues(alpha: 0.55)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1;
      final front = Paint()
        ..color = Grey.g91
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.25;
      c
        ..drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(
              s.width * 0.14,
              s.height * 0.14,
              s.width * 0.50,
              s.height * 0.50,
            ),
            const Radius.circular(1.8),
          ),
          back,
        )
        ..drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(
              s.width * 0.36,
              s.height * 0.36,
              s.width * 0.50,
              s.height * 0.50,
            ),
            const Radius.circular(1.8),
          ),
          front,
        );
      return;
    }
    final b = (Offset.zero & s).deflate(s.width * .16),
        st = Paint()
          ..color = ink
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4
          ..strokeCap = StrokeCap.round;
    final f = outline ? st : (Paint()..color = ink);
    Path round(int n, double inner) => Path()
      ..addPolygon([
        for (var i = 0; i < n * (inner < 1 ? 2 : 1); i++)
          b.center +
              Offset.fromDirection(
                -math.pi / 2 + i * math.pi * 2 / (n * (inner < 1 ? 2 : 1)),
                b.width / 2 * (inner < 1 && i.isOdd ? inner : 1),
              ),
      ], true);
    switch (form) {
      case 'rect' || 'solid':
        c.drawRect(b, f);
      case 'squircle' || 'chamfer':
        c.drawRRect(
          RRect.fromRectAndRadius(b, Radius.circular(b.width * .3)),
          f,
        );
      case 'polygon':
        c.drawPath(round(6, 1), f);
      case 'star':
        c.drawPath(round(5, .45), f);
      case 'line':
        c.drawLine(b.bottomLeft, b.topRight, st);
      case 'ring':
        c.drawOval(b.deflate(1), st);
      default: // Circle, and any form without a small mark of its own: a round shape in its fill.
        c.drawOval(b, f);
    }
  }

  @override
  bool shouldRepaint(_FormPainter o) =>
      o.form != form ||
      o.ink != ink ||
      o.outline != outline ||
      o.copyBehind != copyBehind;
}

/// A layer's kind: a small square of its colour with the kind's mark drawn in dark ink.
Widget layerKindChip(LayerKind kind, {bool dim = false, Color? tone}) => Badge(
  dim ? Grey.g26 : tone ?? layerKindColor(kind),
  size: TimelineMetrics.chip,
  radius: Shape.r(3),
  mark: _KindPainter(kind, dim ? Grey.g56 : WindowTokens.onAccent),
);

class _KindPainter extends CustomPainter {
  const _KindPainter(this.kind, this.ink);
  final LayerKind kind;
  final Color ink;
  @override
  void paint(Canvas c, Size s) {
    final w = s.width,
        f = Paint()..color = ink,
        st = Paint()
          ..color = ink
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.3
          ..strokeCap = StrokeCap.round;
    Offset o(double x, double y) => Offset(x * w, y * w);
    switch (kind) {
      case LayerKind.shape:
        c.drawCircle(o(.5, .5), w * .27, f);
      case LayerKind.text:
        c.drawRect(Rect.fromLTRB(w * .24, w * .22, w * .76, w * .34), f);
        c.drawRect(Rect.fromLTRB(w * .43, w * .22, w * .57, w * .8), f);
      case LayerKind.image:
        c.drawPath(
          Path()
            ..moveTo(w * .18, w * .76)
            ..lineTo(w * .42, w * .4)
            ..lineTo(w * .58, w * .6)
            ..lineTo(w * .66, w * .5)
            ..lineTo(w * .84, w * .76)
            ..close(),
          f,
        );
        c.drawCircle(o(.68, .28), w * .09, f);
      case LayerKind.video:
        c.drawRRect(
          RRect.fromLTRBR(w * .16, w * .24, w * .84, w * .76, Shape.r(1.5)),
          st,
        );
        c.drawPath(
          Path()
            ..moveTo(w * .42, w * .36)
            ..lineTo(w * .66, w * .5)
            ..lineTo(w * .42, w * .64)
            ..close(),
          f,
        );
      case LayerKind.solid:
        c.drawPath(
          Path()
            ..moveTo(w * .5, w * .16)
            ..lineTo(w * .82, w * .34)
            ..lineTo(w * .82, w * .66)
            ..lineTo(w * .5, w * .84)
            ..lineTo(w * .18, w * .66)
            ..lineTo(w * .18, w * .34)
            ..close(),
          st,
        );
        c.drawLine(o(.5, .5), o(.5, .84), st);
        c.drawLine(o(.5, .5), o(.82, .34), st);
        c.drawLine(o(.5, .5), o(.18, .34), st);
      case LayerKind.light:
        c.drawCircle(o(.5, .5), w * .18, f);
        for (final (x1, y1, x2, y2) in const [
          (.5, .14, .5, .24),
          (.5, .76, .5, .86),
          (.14, .5, .24, .5),
          (.76, .5, .86, .5),
        ]) {
          c.drawLine(o(x1, y1), o(x2, y2), st);
        }
      case LayerKind.camera:
        c.drawRRect(
          RRect.fromLTRBR(w * .16, w * .32, w * .64, w * .7, Shape.r(1.5)),
          f,
        );
        c.drawPath(
          Path()
            ..moveTo(w * .66, w * .51)
            ..lineTo(w * .86, w * .34)
            ..lineTo(w * .86, w * .68)
            ..close(),
          f,
        );
      case LayerKind.environment:
        // Globe / HDR sphere icon for timeline environment objects.
        c.drawCircle(o(.5, .5), w * .34, st);
        c.drawOval(
          Rect.fromCenter(center: o(.5, .5), width: w * .32, height: w * .68),
          st,
        );
        c.drawLine(o(.18, .5), o(.82, .5), st);
      case LayerKind.group:
        c.drawRect(Rect.fromLTRB(w * .2, w * .2, w * .62, w * .62), st);
        c.drawRect(Rect.fromLTRB(w * .4, w * .4, w * .8, w * .8), f);
      case LayerKind.particles:
        for (final (x, y, r) in const [
          (.3, .32, .1),
          (.68, .3, .07),
          (.5, .56, .12),
          (.26, .74, .07),
          (.74, .72, .09),
        ]) {
          c.drawCircle(o(x, y), w * r, f);
        }
      case LayerKind.audio:
        for (final (x, h) in const [
          (.24, .2),
          (.38, .4),
          (.52, .28),
          (.66, .44),
          (.8, .16),
        ]) {
          c.drawLine(o(x, .5 - h / 2 - .04), o(x, .5 + h / 2 + .04), st);
        }
    }
  }

  @override
  bool shouldRepaint(_KindPainter o) => o.kind != kind || o.ink != ink;
}
