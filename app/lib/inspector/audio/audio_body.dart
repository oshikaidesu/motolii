// Audio card body and Audio FX disclosure: flat Volume fader with 100% unity detent,
// Detach Audio action with re-entrancy lock, and per-DSP Audio FX sliders backed by `audio_fx`.
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show kPrimaryButton, kSecondaryButton;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/audio/detach_audio_state.dart'
    show detachingAudioLayers;
import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/controls/inspector_disclosure.dart';
import 'package:motolii/inspector/controls/inspector_number_field.dart'
    show goingPast, parseRelativeNumber, unitMinWidth;
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/rows/row_info.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/context_menu.dart'
    show ContextMenu, ContextMenuItem, ContextMenuState;
import 'package:motolii/widgets/controls.dart' show Pressable;
import 'package:motolii/widgets/media.dart' show Draw;
import 'package:motolii/widgets/number_field.dart';
import 'package:motolii/widgets/number_format.dart';
import 'package:motolii/widgets/text_gestures.dart' show TypedField;
import 'package:motolii/workspace/state/workspace_scope.dart'
    show WorkspaceScope;

const _volId = '${InspectorKey.valuePrefix}volume';
const _fxId = '${InspectorKey.valuePrefix}audio_fx';
const _fxFoldFlag = 'v.Audio.fold.Audio FX';

const _fallbackVolume = Parameter(
  id: 'volume',
  label: 'Volume',
  look: ParameterLook.bar,
  min: 0,
  max: 200,
  def: 100,
  unit: '%',
);

/// Built-in portable DSP definitions understood by `engine/media/audio_fx.cpp`.
class _DspDef {
  const _DspDef({
    required this.label,
    required this.key,
    required this.aliases,
    required this.paramLabel,
    required this.min,
    required this.max,
    required this.def,
    required this.logScale,
  });

  final String label;
  final String key;
  final List<String> aliases;
  final String paramLabel;
  final double min;
  final double max;
  final double def;
  final bool logScale;

  bool matches(String head) => head == key || aliases.contains(head);

  double toNorm(double v) {
    final c = v.clamp(min, max);
    if (logScale) {
      return (math.log(c) - math.log(min)) / (math.log(max) - math.log(min));
    }
    return (c - min) / (max - min);
  }

  double fromNorm(double t) {
    final u = t.clamp(0.0, 1.0);
    if (logScale) {
      return math.exp(math.log(min) + (math.log(max) - math.log(min)) * u);
    }
    return min + (max - min) * u;
  }

  String formatValue(double v) => switch (key) {
    'lowpass' || 'highpass' =>
      v >= 1000
          ? '${(v / 1000).toStringAsFixed(v >= 10000 ? 0 : 1)} kHz'
          : '${v.round()} Hz',
    'reverb' || 'echo' => '${v.round()}%',
    'comp' => '${v.toStringAsFixed(1)}×',
    _ => formatNumber(v, 1),
  };

  /// Reads the primary slider value from a token's `:`-separated numeric arguments.
  double readValue(List<double> nums) => switch (key) {
    'lowpass' ||
    'highpass' => (nums.isNotEmpty ? nums[0] : def).clamp(min, max),
    'reverb' => ((nums.isNotEmpty ? nums[0] : def / 100) * 100).clamp(min, max),
    'echo' => ((nums.length > 1 ? nums[1] : def / 100) * 100).clamp(min, max),
    'comp' => (nums.length > 1 ? nums[1] : def).clamp(min, max),
    _ => def,
  };

  /// Serializes the token back to `audio_fx` syntax while preserving untouched secondary parameters.
  String writeToken(double v, List<double> existingNums) {
    final c = v.clamp(min, max);
    return switch (key) {
      'lowpass' => 'lowpass=${c.round()}',
      'highpass' => 'highpass=${c.round()}',
      'reverb' => () {
        final damp = existingNums.length > 1 ? existingNums[1] : 0.4;
        return 'reverb=${(c / 100).toStringAsFixed(2)}:${_trimNum(damp)}';
      }(),
      'echo' => () {
        final delay = existingNums.isNotEmpty ? existingNums[0] : 220.0;
        return 'echo=${_trimNum(delay)}:${(c / 100).toStringAsFixed(2)}';
      }(),
      'comp' => () {
        final thresh = existingNums.isNotEmpty ? existingNums[0] : 0.4;
        return 'comp=${_trimNum(thresh)}:${_trimNum(double.parse(c.toStringAsFixed(1)))}';
      }(),
      _ => '$key=${_trimNum(c)}',
    };
  }
}

String _trimNum(double v) {
  final s = v.toStringAsFixed(2);
  if (!s.contains('.')) return s;
  return s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
}

const _audioFxDefs = <_DspDef>[
  _DspDef(
    label: 'Lowpass',
    key: 'lowpass',
    aliases: ['lpf'],
    paramLabel: 'Cutoff',
    min: 200,
    max: 16000,
    def: 1200,
    logScale: true,
  ),
  _DspDef(
    label: 'Highpass',
    key: 'highpass',
    aliases: ['hpf'],
    paramLabel: 'Cutoff',
    min: 40,
    max: 2000,
    def: 250,
    logScale: true,
  ),
  _DspDef(
    label: 'Reverb',
    key: 'reverb',
    aliases: [],
    paramLabel: 'Room',
    min: 0,
    max: 100,
    def: 65,
    logScale: false,
  ),
  _DspDef(
    label: 'Echo',
    key: 'echo',
    aliases: [],
    paramLabel: 'Mix',
    min: 0,
    max: 95,
    def: 40,
    logScale: false,
  ),
  _DspDef(
    label: 'Comp',
    key: 'comp',
    aliases: ['compress'],
    paramLabel: 'Ratio',
    min: 1,
    max: 12,
    def: 4,
    logScale: false,
  ),
];

List<String> _fxTokens(String spec) => [
  for (final t in spec.split(RegExp(r'[\s,;]+')))
    if (t.trim().isNotEmpty) t.trim(),
];

List<double> _parseNums(String token) {
  final eq = token.indexOf('=');
  if (eq < 0) return const [];
  final out = <double>[];
  for (final part in token.substring(eq + 1).split(':')) {
    final n = double.tryParse(part.trim());
    if (n != null && n.isFinite) out.add(n);
  }
  return out;
}

/// Returns a concise collapsed summary of active FX (e.g. `Lowpass · Reverb`), or null when empty.
String? audioFxSummary(String spec) {
  final tokens = _fxTokens(spec);
  if (tokens.isEmpty) return null;
  final labels = <String>[];
  var hasCustom = false;
  for (final t in tokens) {
    final head = t.split('=').first.toLowerCase();
    final def = _audioFxDefs.where((d) => d.matches(head)).firstOrNull;
    if (def != null) {
      if (!labels.contains(def.label)) labels.add(def.label);
    } else {
      hasCustom = true;
    }
  }
  if (hasCustom) labels.add('Custom');
  return labels.isEmpty ? null : labels.join(' · ');
}

/// Primary Audio card body: Volume row (Mute + Unity fader + % readout), optional Detach Audio row,
/// and the collapsible Audio FX disclosure with active summary.
/// Beat Detection stays outside [drawn] so [ValuesCard] renders it in its own collapsed fold.
class AudioBody extends StatefulWidget {
  const AudioBody(this.card, {super.key});
  final CardDeclaration card;

  static const drawn = <String>{'volume', 'audio_fx'};

  @override
  State<AudioBody> createState() => _AudioBodyState();
}

class _AudioBodyState extends State<AudioBody> {
  double? _lastAudible;

  @override
  Widget build(BuildContext context) {
    final doc = InspectorScope.of(context).doc;
    final byId = {for (final p in widget.card.params) p.id: p};
    final volParam = byId['volume'] ?? _fallbackVolume;
    final hasFxParam = byId.containsKey('audio_fx');
    final detach = doc.actions.onDetachAudio;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Row 1: Mute toggle + Unity-ticked flat fader + numeric % readout with keyframe diamond.
        ListenableBuilder(
          listenable: Listenable.merge([
            doc.watch(_volId),
            doc.watch(InspectorKey.keyed(_volId)),
          ]),
          builder: (context, _) {
            final minV = volParam.min ?? 0.0;
            final rawMax = volParam.max ?? 200.0;
            final maxV = rawMax > minV ? rawMax : 200.0;
            final unity = maxV > 10 ? 100.0 : 1.0;
            final eps = maxV > 10 ? 0.5 : 0.005;
            final vol = (doc.get(_volId) ?? unity).clamp(minV, maxV);
            if (vol > eps) _lastAudible = vol;
            final muted = vol <= eps;
            return Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                _MuteButton(
                  muted: muted,
                  onTap: () =>
                      doc.set(_volId, muted ? (_lastAudible ?? unity) : 0.0),
                ),
                SizedBox(width: Shape.s(8)),
                Expanded(
                  child: _UnityFader(
                    key: const ValueKey('ws-audio-volume-slider'),
                    value: vol,
                    min: minV,
                    max: maxV,
                    unity: unity,
                    muted: muted,
                    onStart: () {
                      if (!doc.inGesture) doc.beginGesture();
                    },
                    onChanged: (v) => doc.set(_volId, v),
                    onEnd: () {
                      if (doc.inGesture) doc.endGesture();
                    },
                    onReset: () => doc.set(_volId, unity),
                  ),
                ),
                SizedBox(width: Shape.s(8)),
                SizedBox(
                  width: Shape.z(76),
                  child: RowInfo(
                    keys: doc.keys[_volId] ?? KeyframeState.off,
                    child: _VolumeReadout(param: volParam, unity: unity),
                  ),
                ),
              ],
            );
          },
        ),
        // Row 2: Detach Audio button (video layers only), matching FillBody._AddStrokeButton.
        if (detach != null) ...[
          SizedBox(height: Shape.s(6)),
          ValueListenableBuilder<Set<int>>(
            valueListenable: detachingAudioLayers,
            builder: (context, busy, _) {
              final sel = WorkspaceScope.maybeRead(context)?.selected;
              final detaching = sel != null
                  ? busy.contains(sel)
                  : busy.isNotEmpty;
              return _DetachAudioButton(
                detaching: detaching,
                onTap: detaching ? null : detach,
              );
            },
          ),
        ],
        // Collapsible Audio FX fold with collapsed active-FX summary.
        if (hasFxParam || (doc.strings[_fxId] ?? '').isNotEmpty)
          ListenableBuilder(
            listenable: doc,
            builder: (context, _) {
              final fxSpec = doc.strings[_fxId] ?? '';
              final open = doc.flags[_fxFoldFlag] ?? false;
              return InspectorFold(
                triggerKey: const ValueKey('ws-audio-fx-fold'),
                label: 'Audio FX',
                summary: audioFxSummary(fxSpec),
                open: open,
                onChanged: (v) => doc.flag(_fxFoldFlag, v),
                panel: AudioFold(widget.card),
              );
            },
          ),
      ],
    );
  }
}

/// Flat 24×24 monochrome Mute toggle with custom speaker-wave / slashed-speaker painter.
class _MuteButton extends StatelessWidget {
  const _MuteButton({required this.muted, required this.onTap});
  final bool muted;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Pressable(
    key: const ValueKey('ws-audio-mute'),
    tip: muted ? 'Unmute' : 'Mute',
    onTap: onTap,
    builder: (_, hot) {
      final bg = hot ? Grey.g15 : Grey.g10;
      final ink = muted ? Grey.g44 : (hot ? Grey.g95 : Grey.g76);
      return Container(
        width: Shape.z(24),
        height: Shape.z(24),
        alignment: Alignment.center,
        decoration: BoxDecoration(color: bg, borderRadius: Shape.round(6)),
        child: CustomPaint(
          size: Size.square(Shape.z(14)),
          painter: Draw((c, s) => _paintSpeakerGlyph(c, s, ink, muted: muted), (
            ink,
            muted,
          )),
        ),
      );
    },
  );
}

void _paintSpeakerGlyph(Canvas c, Size s, Color color, {required bool muted}) {
  final w = s.width, h = s.height;
  // Speaker cone + body.
  final body = Path()
    ..moveTo(w * 0.14, h * 0.38)
    ..lineTo(w * 0.34, h * 0.38)
    ..lineTo(w * 0.56, h * 0.19)
    ..lineTo(w * 0.56, h * 0.81)
    ..lineTo(w * 0.34, h * 0.62)
    ..lineTo(w * 0.14, h * 0.62)
    ..close();
  c.drawPath(body, Paint()..color = color);

  final stroke = Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.25
    ..strokeCap = StrokeCap.round;

  if (muted) {
    c.drawLine(
      Offset(w * 0.16, h * 0.84),
      Offset(w * 0.86, h * 0.16),
      stroke..strokeWidth = 1.35,
    );
  } else {
    // Inner + outer sound waves.
    c.drawArc(
      Rect.fromCircle(center: Offset(w * 0.54, h * 0.5), radius: w * 0.19),
      -math.pi * 0.32,
      math.pi * 0.64,
      false,
      stroke,
    );
    c.drawArc(
      Rect.fromCircle(center: Offset(w * 0.54, h * 0.5), radius: w * 0.33),
      -math.pi * 0.34,
      math.pi * 0.68,
      false,
      stroke,
    );
  }
}

/// Flat horizontal volume fader with a 100% unity detent tick, ±3% snap, double-click reset,
/// and macOS HIG vertical lozenge thumb (6×14px).
class _UnityFader extends StatefulWidget {
  const _UnityFader({
    super.key,
    required this.value,
    required this.min,
    required this.max,
    required this.unity,
    required this.muted,
    required this.onStart,
    required this.onChanged,
    required this.onEnd,
    required this.onReset,
  });

  final double value;
  final double min;
  final double max;
  final double unity;
  final bool muted;
  final VoidCallback onStart;
  final ValueChanged<double> onChanged;
  final VoidCallback onEnd;
  final VoidCallback onReset;

  @override
  State<_UnityFader> createState() => _UnityFaderState();
}

class _UnityFaderState extends State<_UnityFader> {
  bool _hot = false;
  bool _dragging = false;
  DateTime? _lastTapAt;
  double? _lastTapX;

  double _valueAt(double localX, double width) {
    final thumbW = Shape.z(6);
    final pad = thumbW / 2;
    final travel = math.max(1.0, width - 2 * pad);
    final t = ((localX - pad) / travel).clamp(0.0, 1.0);
    final raw = widget.min + (widget.max - widget.min) * t;
    final snapTol = widget.unity * 0.03;
    if ((raw - widget.unity).abs() <= snapTol) return widget.unity;
    return raw;
  }

  void _handleDown(double dx, double w) {
    final now = DateTime.now();
    final isDouble =
        _lastTapAt != null &&
        _lastTapX != null &&
        now.difference(_lastTapAt!) < const Duration(milliseconds: 320) &&
        (dx - _lastTapX!).abs() <= 8.0;
    if (isDouble) {
      _lastTapAt = null;
      _lastTapX = null;
      setState(() => _dragging = false);
      widget.onReset();
      return;
    }
    _lastTapAt = now;
    _lastTapX = dx;
    setState(() => _dragging = true);
    widget.onStart();
    widget.onChanged(_valueAt(dx, w));
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final w = box.maxWidth;
      final span = math.max(1e-6, widget.max - widget.min);
      final frac = ((widget.value - widget.min) / span).clamp(0.0, 1.0);
      final unityFrac = ((widget.unity - widget.min) / span).clamp(0.0, 1.0);
      return MouseRegion(
        cursor: SystemMouseCursors.resizeLeftRight,
        onEnter: (_) => setState(() => _hot = true),
        onExit: (_) => setState(() => _hot = false),
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (e) {
            if (e.buttons == kPrimaryButton) {
              _handleDown(e.localPosition.dx, w);
            }
          },
          onPointerMove: (e) {
            if (_dragging) {
              widget.onChanged(_valueAt(e.localPosition.dx, w));
            }
          },
          onPointerUp: (_) {
            if (_dragging) {
              setState(() => _dragging = false);
              widget.onEnd();
            }
          },
          onPointerCancel: (_) {
            if (_dragging) {
              setState(() => _dragging = false);
              widget.onEnd();
            }
          },
          child: SizedBox(
            height: Shape.z(24),
            width: w,
            child: CustomPaint(
              painter: _UnityFaderPainter(
                frac: frac,
                unityFrac: unityFrac,
                muted: widget.muted,
                hot: _hot || _dragging,
                grooveColor: Grey.g20,
                fillColor: widget.muted ? Grey.g38 : Grey.g76,
                tickColor: Grey.g44,
                thumbColor: widget.muted
                    ? Grey.g56
                    : (_hot || _dragging ? Grey.g100 : Grey.g95),
                thumbEdge: Grey.g20,
              ),
            ),
          ),
        ),
      );
    },
  );
}

class _UnityFaderPainter extends CustomPainter {
  const _UnityFaderPainter({
    required this.frac,
    required this.unityFrac,
    required this.muted,
    required this.hot,
    required this.grooveColor,
    required this.fillColor,
    required this.tickColor,
    required this.thumbColor,
    required this.thumbEdge,
  });

  final double frac;
  final double unityFrac;
  final bool muted;
  final bool hot;
  final Color grooveColor;
  final Color fillColor;
  final Color tickColor;
  final Color thumbColor;
  final Color thumbEdge;

  @override
  void paint(Canvas c, Size s) {
    final thumbW = Shape.z(6);
    final thumbH = Shape.z(14);
    final grooveH = Shape.z(3);
    final pad = thumbW / 2;
    final travel = math.max(0.0, s.width - 2 * pad);
    final cy = s.height / 2;
    final thumbX = pad + travel * frac;
    final unityX = (pad + travel * unityFrac).roundToDouble();

    // 100% unity detent tick (1×8px) behind the groove.
    c.drawRect(
      Rect.fromCenter(center: Offset(unityX, cy), width: 1, height: Shape.z(8)),
      Paint()..color = tickColor,
    );

    // Groove background.
    c.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(0, cy - grooveH / 2, s.width, grooveH),
        Radius.circular(grooveH / 2),
      ),
      Paint()..color = grooveColor,
    );

    // Active fill up to thumb center.
    if (thumbX > 0) {
      c.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(0, cy - grooveH / 2, thumbX, grooveH),
          Radius.circular(grooveH / 2),
        ),
        Paint()..color = fillColor,
      );
    }

    // Vertical lozenge thumb (6×14px, radius 3).
    final thumbRect = RRect.fromRectAndRadius(
      Rect.fromCenter(
        center: Offset(thumbX, cy),
        width: thumbW,
        height: thumbH,
      ),
      Shape.r(3),
    );
    c.drawRRect(thumbRect, Paint()..color = thumbColor);
    c.drawRRect(
      thumbRect,
      Paint()
        ..color = thumbEdge
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.5,
    );
  }

  @override
  bool shouldRepaint(_UnityFaderPainter o) =>
      o.frac != frac ||
      o.unityFrac != unityFrac ||
      o.muted != muted ||
      o.hot != hot ||
      o.grooveColor != grooveColor ||
      o.fillColor != fillColor ||
      o.tickColor != tickColor ||
      o.thumbColor != thumbColor ||
      o.thumbEdge != thumbEdge;
}

/// Compact 24px volume numeric readout keeping `%` unit visible alongside the keyframe diamond.
class _VolumeReadout extends StatefulWidget {
  const _VolumeReadout({required this.param, required this.unity});
  final Parameter param;
  final double unity;

  @override
  State<_VolumeReadout> createState() => _VolumeReadoutState();
}

class _VolumeReadoutState extends State<_VolumeReadout> {
  final _menu = GlobalKey<ContextMenuState>();

  @override
  Widget build(BuildContext context) {
    final doc = InspectorScope.of(context).doc;
    final p = widget.param;
    final ks = doc.keys[_volId] ?? RowInfo.of(context).keys;
    final marked = ks != KeyframeState.off || doc.keys.containsKey(_volId);
    const pad = 6.0;

    bool? onPress(PointerDownEvent e, double w) {
      if (e.buttons == kSecondaryButton) {
        final now = doc.keys[_volId] ?? ks;
        _menu.currentState?.show(e.localPosition, [
          ContextMenuItem('Reset', () => doc.set(_volId, widget.unity)),
          ContextMenuItem('Copy', () {
            if (doc.get(_volId) case final v?) {
              Clipboard.setData(ClipboardData(text: formatNumber(v, p.dec)));
            }
          }),
          ContextMenuItem('Paste', () async {
            final t = double.tryParse(
              (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim() ??
                  '',
            );
            if (t != null && mounted) doc.set(_volId, p.typed(t));
          }),
          if (now != KeyframeState.at)
            ContextMenuItem(
              'Key this frame',
              () => doc.setKey(_volId, KeyframeState.at),
            ),
          if (now == KeyframeState.at)
            ContextMenuItem(
              'Remove key',
              () => doc.setKey(_volId, KeyframeState.anim),
            ),
          if (now != KeyframeState.off)
            ContextMenuItem(
              'Remove animation',
              () => doc.setKey(_volId, KeyframeState.off),
            ),
        ]);
        return true;
      }
      if (marked &&
          e.buttons == kPrimaryButton &&
          e.localPosition.dx >= w - pad - Shape.z(14)) {
        final now = doc.keys[_volId] ?? ks;
        doc.setKey(
          _volId,
          now == KeyframeState.at ? KeyframeState.anim : KeyframeState.at,
        );
        return true;
      }
      if (e.buttons != kPrimaryButton) return true;
      return null;
    }

    return ContextMenu(
      key: _menu,
      child: NumberField(
        name: 'volume',
        value: () => doc.get(_volId) ?? widget.unity,
        text: (v, _) => formatNumber(v, p.dec),
        unit: (_, w) => w < unitMinWidth ? '' : p.unit,
        keys: true,
        typeOnTap: true,
        perPx: p.perPx,
        step: 1,
        reach: (to, from) => from == null
            ? p.typed(to)
            : p.scrubbed(to, from, past: goingPast(context, doc)),
        parse: (said) =>
            parseRelativeNumber(said, doc.get(_volId), doc.actions.onSum),
        onGrab: () => doc.beginGesture(),
        onChange: (v) => doc.set(_volId, p.typed(v)),
        onType: (v) => doc.set(_volId, p.typed(v)),
        onDrop: () => doc.endGesture(),
        onReset: () => doc.set(_volId, widget.unity),
        onPress: onPress,
        inline: true,
        height: Shape.z(24),
        pad: pad,
        keyDot: !marked
            ? null
            : (ks == KeyframeState.at
                  ? InspectorSkin.keyDot
                  : (ks == KeyframeState.anim
                        ? InspectorSkin.keyDot.withValues(alpha: .5)
                        : Grey.g56)),
        keyEmpty: ks == KeyframeState.off,
      ),
    );
  }
}

/// Full-width hairline action button matching FillBody._AddStrokeButton, locked while detaching.
class _DetachAudioButton extends StatelessWidget {
  const _DetachAudioButton({required this.detaching, required this.onTap});
  final bool detaching;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Pressable(
    key: const ValueKey('ws-audio-detach'),
    tip: detaching
        ? 'Audio extraction is running'
        : 'Extract audio into its own timeline track and mute video',
    onTap: detaching ? null : onTap,
    builder: (_, hot) {
      final bg = hot ? Grey.g15 : null;
      final ink = detaching ? Grey.g44 : (hot ? Grey.g95 : Grey.g76);
      return Container(
        height: Shape.z(28),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: Shape.round(6),
          border: Border.all(
            color: Grey.g20,
            strokeAlign: BorderSide.strokeAlignInside,
          ),
        ),
        alignment: Alignment.center,
        child: Text(
          detaching ? 'Detaching Audio…' : 'Detach Audio',
          style: TextStyles.label(ink),
        ),
      );
    },
  );
}

/// Collapsible Audio FX panel: 5 clean built-in DSP toggle rows (each expanding one slider
/// directly beneath when active) plus a quiet raw filter chain field at the bottom.
class AudioFold extends StatelessWidget {
  const AudioFold(this.card, {super.key});
  final CardDeclaration card;

  int _findTokenIndex(List<String> tokens, _DspDef def) {
    for (var i = 0; i < tokens.length; i++) {
      final head = tokens[i].split('=').first.toLowerCase();
      if (def.matches(head)) return i;
    }
    return -1;
  }

  void _toggleDsp(InspectorValues doc, _DspDef def) {
    final tokens = _fxTokens(doc.strings[_fxId] ?? '');
    final idx = _findTokenIndex(tokens, def);
    final next = idx >= 0
        ? [
            for (final t in tokens)
              if (!def.matches(t.split('=').first.toLowerCase())) t,
          ]
        : [...tokens, def.writeToken(def.def, const [])];
    doc.str(_fxId, next.join(' '));
  }

  void _updateDspValue(InspectorValues doc, _DspDef def, double value) {
    final tokens = _fxTokens(doc.strings[_fxId] ?? '');
    final idx = _findTokenIndex(tokens, def);
    final existing = idx >= 0 ? _parseNums(tokens[idx]) : const <double>[];
    final written = def.writeToken(value, existing);
    final next = List<String>.of(tokens);
    if (idx >= 0) {
      next[idx] = written;
    } else {
      next.add(written);
    }
    doc.str(_fxId, next.join(' '));
  }

  @override
  Widget build(BuildContext context) {
    final doc = InspectorScope.of(context).doc;
    return ListenableBuilder(
      listenable: doc,
      builder: (context, _) {
        final fxSpec = doc.strings[_fxId] ?? '';
        final tokens = _fxTokens(fxSpec);
        return Padding(
          padding: EdgeInsets.only(top: Shape.s(4), bottom: Shape.s(2)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final def in _audioFxDefs) ...[
                () {
                  final idx = _findTokenIndex(tokens, def);
                  final active = idx >= 0;
                  final val = active
                      ? def.readValue(_parseNums(tokens[idx]))
                      : def.def;
                  return _DspRow(
                    def: def,
                    active: active,
                    value: val,
                    onToggle: () => _toggleDsp(doc, def),
                    onChanged: (v) => _updateDspValue(doc, def, v),
                  );
                }(),
              ],
              SizedBox(height: Shape.s(6)),
              Row(
                children: [
                  Text('Custom filter', style: TextStyles.micro(Grey.g56)),
                  const Spacer(),
                  if (fxSpec.trim().isNotEmpty)
                    Pressable(
                      key: const ValueKey('ws-audio-fx-clear'),
                      onTap: () => doc.str(_fxId, ''),
                      builder: (_, h) => Text(
                        'Clear',
                        style: TextStyles.micro(h ? Grey.g95 : Grey.g56),
                      ),
                    ),
                ],
              ),
              SizedBox(height: Shape.s(3)),
              Container(
                height: Shape.z(22),
                padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
                alignment: Alignment.centerLeft,
                decoration: BoxDecoration(
                  color: Grey.g10,
                  borderRadius: Shape.round(4),
                  border: Border.all(color: Grey.g20),
                ),
                child: TypedField(
                  key: ValueKey('ws-audio-fx-input:$fxSpec'),
                  text: fxSpec,
                  placeholder: 'lowpass=1200 reverb=0.65:0.4',
                  style: TextStyles.micro(Grey.g76),
                  cursor: WindowTokens.accent,
                  onDone: (to) {
                    if (to != null && to.trim() != fxSpec.trim()) {
                      doc.str(_fxId, to.trim());
                    }
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// One built-in DSP toggle row: flat checkbox + name + active value readout,
/// revealing a single intuitive parameter slider directly beneath when enabled.
class _DspRow extends StatelessWidget {
  const _DspRow({
    required this.def,
    required this.active,
    required this.value,
    required this.onToggle,
    required this.onChanged,
  });

  final _DspDef def;
  final bool active;
  final double value;
  final VoidCallback onToggle;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Pressable(
        key: ValueKey('ws-audio-fx-${def.key}'),
        onTap: onToggle,
        builder: (_, hot) => Container(
          height: Shape.z(24),
          padding: EdgeInsets.symmetric(horizontal: Shape.s(2)),
          decoration: BoxDecoration(
            color: hot ? Grey.g15 : null,
            borderRadius: Shape.round(4),
          ),
          child: Row(
            children: [
              _FlatCheckBox(checked: active),
              SizedBox(width: Shape.s(7)),
              Text(
                def.label,
                style: TextStyles.label(active || hot ? Grey.g95 : Grey.g63),
              ),
              const Spacer(),
              if (active)
                Text(
                  def.formatValue(value),
                  style: TextStyles.value(Grey.g76)
                      .copyWith(fontSize: TextStyles.px(10.5)),
                ),
            ],
          ),
        ),
      ),
      if (active)
        Padding(
          padding: EdgeInsets.fromLTRB(
            Shape.s(21),
            Shape.s(2),
            Shape.s(2),
            Shape.s(6),
          ),
          child: Row(
            children: [
              SizedBox(
                width: Shape.z(40),
                child: Text(def.paramLabel, style: TextStyles.micro(Grey.g56)),
              ),
              Expanded(
                child: _DspSlider(
                  key: ValueKey('ws-audio-fx-slider-${def.key}'),
                  norm: def.toNorm(value),
                  onNormChanged: (t) => onChanged(def.fromNorm(t)),
                  onReset: () => onChanged(def.def),
                ),
              ),
            ],
          ),
        ),
    ],
  );
}

class _FlatCheckBox extends StatelessWidget {
  const _FlatCheckBox({required this.checked});
  final bool checked;

  @override
  Widget build(BuildContext context) => Container(
    width: Shape.z(13),
    height: Shape.z(13),
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: checked ? Grey.g91 : Grey.g10,
      borderRadius: Shape.round(3),
      border: checked ? null : Border.all(color: Grey.g26),
    ),
    child: checked
        ? CustomPaint(
            size: Size.square(Shape.z(9)),
            painter: Draw((c, s) {
              final p = Paint()
                ..color = Grey.g07
                ..style = PaintingStyle.stroke
                ..strokeWidth = 1.5
                ..strokeCap = StrokeCap.round
                ..strokeJoin = StrokeJoin.round;
              c.drawPath(
                Path()
                  ..moveTo(s.width * 0.16, s.height * 0.52)
                  ..lineTo(s.width * 0.42, s.height * 0.78)
                  ..lineTo(s.width * 0.84, s.height * 0.24),
                p,
              );
            }, Grey.g07),
          )
        : null,
  );
}

class _DspSlider extends StatefulWidget {
  const _DspSlider({
    super.key,
    required this.norm,
    required this.onNormChanged,
    required this.onReset,
  });

  final double norm;
  final ValueChanged<double> onNormChanged;
  final VoidCallback onReset;

  @override
  State<_DspSlider> createState() => _DspSliderState();
}

class _DspSliderState extends State<_DspSlider> {
  bool _hot = false;
  bool _dragging = false;
  DateTime? _lastTapAt;
  double? _lastTapX;

  double _normAt(double localX, double width) {
    final thumbW = Shape.z(5);
    final pad = thumbW / 2;
    final travel = math.max(1.0, width - 2 * pad);
    return ((localX - pad) / travel).clamp(0.0, 1.0);
  }

  void _handleDown(double dx, double w) {
    final now = DateTime.now();
    final isDouble =
        _lastTapAt != null &&
        _lastTapX != null &&
        now.difference(_lastTapAt!) < const Duration(milliseconds: 320) &&
        (dx - _lastTapX!).abs() <= 8.0;
    if (isDouble) {
      _lastTapAt = null;
      _lastTapX = null;
      setState(() => _dragging = false);
      widget.onReset();
      return;
    }
    _lastTapAt = now;
    _lastTapX = dx;
    setState(() => _dragging = true);
    widget.onNormChanged(_normAt(dx, w));
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final w = box.maxWidth;
      return MouseRegion(
        cursor: SystemMouseCursors.resizeLeftRight,
        onEnter: (_) => setState(() => _hot = true),
        onExit: (_) => setState(() => _hot = false),
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (e) {
            if (e.buttons == kPrimaryButton) {
              _handleDown(e.localPosition.dx, w);
            }
          },
          onPointerMove: (e) {
            if (_dragging) {
              widget.onNormChanged(_normAt(e.localPosition.dx, w));
            }
          },
          onPointerUp: (_) {
            if (_dragging) setState(() => _dragging = false);
          },
          onPointerCancel: (_) {
            if (_dragging) setState(() => _dragging = false);
          },
          child: SizedBox(
            height: Shape.z(18),
            width: w,
            child: CustomPaint(
              painter: Draw((c, s) {
                final thumbW = Shape.z(5);
                final thumbH = Shape.z(12);
                final grooveH = Shape.z(2.5);
                final pad = thumbW / 2;
                final travel = math.max(0.0, s.width - 2 * pad);
                final cy = s.height / 2;
                final x = pad + travel * widget.norm.clamp(0.0, 1.0);
                c.drawRRect(
                  RRect.fromRectAndRadius(
                    Rect.fromLTWH(0, cy - grooveH / 2, s.width, grooveH),
                    Radius.circular(grooveH / 2),
                  ),
                  Paint()..color = Grey.g20,
                );
                if (x > 0) {
                  c.drawRRect(
                    RRect.fromRectAndRadius(
                      Rect.fromLTWH(0, cy - grooveH / 2, x, grooveH),
                      Radius.circular(grooveH / 2),
                    ),
                    Paint()..color = Grey.g63,
                  );
                }
                final thumb = RRect.fromRectAndRadius(
                  Rect.fromCenter(
                    center: Offset(x, cy),
                    width: thumbW,
                    height: thumbH,
                  ),
                  Shape.r(2.5),
                );
                c.drawRRect(
                  thumb,
                  Paint()..color = _hot || _dragging ? Grey.g100 : Grey.g91,
                );
                c.drawRRect(
                  thumb,
                  Paint()
                    ..color = Grey.g20
                    ..style = PaintingStyle.stroke
                    ..strokeWidth = 0.5,
                );
              }, (widget.norm, _hot, _dragging, Grey.g20, Grey.g63, Grey.g91)),
            ),
          ),
        ),
      );
    },
  );
}
