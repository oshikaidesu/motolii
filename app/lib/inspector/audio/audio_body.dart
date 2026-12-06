// The Audio card's inside: Mute toggle, Volume slider + exact numeric field, quick Audio FX
// DSP chips backed directly by `audio_fx`, Beat sensitivity, and Detach Audio for video layers.
import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/controls/inspector_number_field.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/rows/row_info.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/app_glyphs.dart';
import 'package:motolii/widgets/controls.dart' show Chip, Pressable;
import 'package:motolii/widgets/glyphs.dart' show Glyph;
import 'package:motolii/widgets/media.dart' show MiniSlider;
import 'package:motolii/widgets/text_gestures.dart' show TypedField;

const _volId = 'v_volume';
const _beatsId = 'v_beats';
const _fxId = 'v_audio_fx';

const _fallbackVolume = Parameter(
  id: 'volume',
  label: 'Volume',
  look: ParameterLook.bar,
  min: 0,
  max: 200,
  def: 100,
  unit: '%',
);

const _fallbackBeats = Parameter(
  id: 'beats',
  label: 'Beats',
  look: ParameterLook.bar,
  min: 0,
  max: 30,
  def: 0,
  unit: 'dB',
);

/// Built-in portable DSP effects understood by `engine/media/audio_fx.cpp`.
const _audioFxPresets = <(String label, String key, String spec)>[
  ('Lowpass', 'lowpass', 'lowpass=1200'),
  ('Highpass', 'highpass', 'highpass=250'),
  ('Reverb', 'reverb', 'reverb=0.65:0.4'),
  ('Echo', 'echo', 'echo=220:0.4'),
  ('Comp', 'comp', 'comp=0.4:4'),
];

/// Redesigned Audio card body: immediate Mute + Volume slider, one-click Audio FX DSP chips
/// backed directly by `audio_fx`, Beat detection threshold, and Detach Audio for video layers.
class AudioBody extends StatefulWidget {
  const AudioBody(this.card, {super.key});
  final CardDeclaration card;

  static const drawn = <String>{'volume', 'beats', 'audio_fx'};

  @override
  State<AudioBody> createState() => _AudioBodyState();
}

class _AudioBodyState extends State<AudioBody> {
  double? _lastAudible;

  List<String> _tokens(String spec) => [
    for (final t in spec.split(RegExp(r'[\s,;]+')))
      if (t.trim().isNotEmpty) t.trim(),
  ];

  bool _hasOp(List<String> tokens, String key) {
    final lo = key.toLowerCase();
    for (final t in tokens) {
      final head = t.split('=').first.toLowerCase();
      if (head == lo ||
          (lo == 'lowpass' && head == 'lpf') ||
          (lo == 'highpass' && head == 'hpf') ||
          (lo == 'comp' && head == 'compress')) {
        return true;
      }
    }
    return false;
  }

  void _toggleOp(InspectorValues doc, String key, String spec) {
    final cur = doc.strings[_fxId] ?? '';
    final tokens = _tokens(cur);
    final lo = key.toLowerCase();
    final has = _hasOp(tokens, key);
    final next = has
        ? [
            for (final t in tokens)
              if (t.split('=').first.toLowerCase() != lo &&
                  !(lo == 'lowpass' &&
                      t.split('=').first.toLowerCase() == 'lpf') &&
                  !(lo == 'highpass' &&
                      t.split('=').first.toLowerCase() == 'hpf') &&
                  !(lo == 'comp' &&
                      t.split('=').first.toLowerCase() == 'compress'))
                t,
          ]
        : [...tokens, spec];
    doc.str(_fxId, next.join(' '));
  }

  @override
  Widget build(BuildContext context) {
    final doc = InspectorScope.of(context).doc;
    final byId = {for (final p in widget.card.params) p.id: p};
    final volParam = byId['volume'] ?? _fallbackVolume;
    final beatsParam = byId['beats'] ?? _fallbackBeats;
    final detach = doc.actions.onDetachAudio;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Row 1: Volume label + Mute toggle + interactive Volume slider + exact numeric readout.
        ListenableBuilder(
          listenable: doc.watch(_volId),
          builder: (context, _) {
            final minV = volParam.min ?? 0.0;
            final rawMax = volParam.max ?? 200.0;
            final maxV = rawMax > minV ? rawMax : 200.0;
            final unity = maxV > 10 ? 100.0 : 1.0;
            final eps = maxV > 10 ? 0.5 : 0.005;
            final vol = (doc.get(_volId) ?? unity).clamp(minV, maxV);
            if (vol > eps) _lastAudible = vol;
            final muted = vol <= eps;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(volParam.label, style: TextStyles.micro(Grey.g63)),
                SizedBox(height: Shape.s(4)),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Pressable(
                      key: const ValueKey('ws-audio-mute'),
                      tip: muted ? 'Unmute' : 'Mute',
                      onTap: () => doc.set(
                        _volId,
                        muted ? (_lastAudible ?? unity) : 0.0,
                      ),
                      builder: (_, h) => Container(
                        width: Shape.z(24),
                        height: Shape.z(24),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: muted
                              ? WindowTokens.alert.withValues(alpha: 0.16)
                              : (h ? WindowTokens.raised : WindowTokens.well),
                          borderRadius: Shape.round(WindowTokens.radius),
                          border: Border.all(
                            color: muted
                                ? WindowTokens.alert.withValues(alpha: 0.5)
                                : WindowTokens.line,
                          ),
                        ),
                        child: Glyph(
                          AppGlyphs.audio,
                          size: Shape.z(12),
                          color: muted
                              ? WindowTokens.alert
                              : (h ? Grey.g95 : Grey.g76),
                        ),
                      ),
                    ),
                    SizedBox(width: Shape.s(8)),
                    Expanded(
                      child: LayoutBuilder(
                        builder: (_, box) => MiniSlider(
                          key: const ValueKey('ws-audio-volume-slider'),
                          values: [vol],
                          min: minV,
                          max: maxV,
                          width: box.maxWidth,
                          onChanged: (v) {
                            if (!doc.inGesture) doc.beginGesture();
                            doc.set(_volId, v.first);
                          },
                          onChangeEnd: (_) => doc.endGesture(),
                        ),
                      ),
                    ),
                    SizedBox(width: Shape.s(8)),
                    SizedBox(
                      width: Shape.z(64),
                      child: RowInfo(
                        keys: doc.keys[_volId] ?? KeyframeState.off,
                        child: InspectorNumberField(
                          volParam,
                          id: _volId,
                          caption: '',
                          compact: true,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            );
          },
        ),
        SizedBox(height: Shape.s(8)),
        // Row 2: One-click Audio FX presets + inline DSP chain input.
        Builder(
          builder: (context) {
            final fxSpec = doc.strings[_fxId] ?? '';
            final tokens = _tokens(fxSpec);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Text('Audio FX', style: TextStyles.micro(Grey.g63)),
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
                SizedBox(height: Shape.s(4)),
                Wrap(
                  spacing: Shape.s(4),
                  runSpacing: Shape.s(4),
                  children: [
                    for (final (label, key, spec) in _audioFxPresets)
                      Chip(
                        key: ValueKey('ws-audio-fx-$key'),
                        label: label,
                        on: _hasOp(tokens, key),
                        onTap: () => _toggleOp(doc, key, spec),
                      ),
                  ],
                ),
                SizedBox(height: Shape.s(5)),
                Container(
                  height: Shape.z(22),
                  padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
                  alignment: Alignment.centerLeft,
                  decoration: BoxDecoration(
                    color: WindowTokens.well,
                    borderRadius: Shape.round(WindowTokens.radius),
                    border: Border.all(color: WindowTokens.line),
                  ),
                  child: TypedField(
                    key: ValueKey('ws-audio-fx-input:$fxSpec'),
                    text: fxSpec,
                    placeholder: 'lowpass=1200 reverb=0.5 …',
                    style: TextStyles.label(Grey.g91),
                    cursor: WindowTokens.accent,
                    onDone: (to) {
                      if (to != null && to.trim() != fxSpec.trim()) {
                        doc.str(_fxId, to.trim());
                      }
                    },
                  ),
                ),
              ],
            );
          },
        ),
        SizedBox(height: Shape.s(8)),
        // Row 3: Beat detection sensitivity + Detach Audio action (video layers).
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Text(beatsParam.label, style: TextStyles.micro(Grey.g63)),
            SizedBox(width: Shape.s(6)),
            Expanded(
              child: RowInfo(
                keys: doc.keys[_beatsId] ?? KeyframeState.off,
                child: InspectorNumberField(
                  beatsParam,
                  id: _beatsId,
                  caption: '',
                  compact: true,
                ),
              ),
            ),
            if (detach != null) ...[
              SizedBox(width: Shape.s(8)),
              Pressable(
                key: const ValueKey('ws-audio-detach'),
                tip: 'Extract audio into its own timeline track and mute video',
                onTap: detach,
                builder: (_, h) => Container(
                  height: Shape.z(24),
                  padding: EdgeInsets.symmetric(horizontal: Shape.s(8)),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: h ? WindowTokens.raised : WindowTokens.well,
                    borderRadius: Shape.round(WindowTokens.radius),
                    border: Border.all(
                      color: h ? WindowTokens.accentInk : WindowTokens.line,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Glyph(
                        AppGlyphs.audio,
                        size: Shape.z(11),
                        color: h ? Grey.g95 : WindowTokens.toneAudio,
                      ),
                      SizedBox(width: Shape.s(5)),
                      Text(
                        'Detach Audio',
                        style: TextStyles.label(h ? Grey.g95 : Grey.g91),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }
}
