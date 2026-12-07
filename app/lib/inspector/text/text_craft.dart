// Pure typography craft helpers & scoped annotation strip for the Text card:
// - Smart typography auto-replacements (`->` → `→`, `--` → `—`, `...` → `…`, `1/2` → `½`)
//   that only fire on forward insertion so a single Backspace restores raw characters.
// - Witty JP/EN specimen cycler for effortless font & typesetting auditioning.
// - 1-click Japanese/Latin optical balance presets (`Editorial`, `Pop`, `Price`, `縦中横`).
// - Seeded tasteful per-character Jitter (`DicePainter` re-rollable, bounded & non-destructive).
// - Scoped selection decoration strip (`Ruby`, `Emphasis` 傍点, and vertical `縦中横`).
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/controls/well_pill.dart' show maybeTip;
import 'package:motolii/inspector/text/text_marks.dart'
    show drawEmphasisMark, drawRubyMark, drawTatechuyokoMark;
import 'package:motolii/inspector/text/text_ranges.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/controls.dart' show Chip, ChipLook, Pressable;
import 'package:motolii/widgets/dice_painter.dart' show DicePainter;
import 'package:motolii/widgets/media.dart' show Draw;
import 'package:motolii/widgets/text_gestures.dart' show TypedField;

/// Curated witty & stress-testing typography specimens (JP + EN).
const textSpecimens = <String>[
  '「辻」と｜東京《とうきょう》の組版。',
  '¥1,980円 — 2026年 かな漢字',
  'Item\t12.50\nTotal\t48.00',
  'You are avoiding real work by kerning this.',
  'Sphinx of black quartz, judge my vow.',
  'いろはにほへと ちりぬるを',
];

/// Returns the next specimen after [current], cycling smoothly.
String nextTextSpecimen(String current) {
  final idx = textSpecimens.indexOf(current);
  return textSpecimens[(idx + 1) % textSpecimens.length];
}

const _smartRules = <(String, String)>[
  ('...', '…'),
  ('-->', '⟶'),
  ('<--', '⟵'),
  ('—>', '⟶'),
  ('←-', '⟵'),
  ('->', '→'),
  ('<-', '←'),
  ('--', '—'),
  ('<<', '«'),
  ('>>', '»'),
  ('!=', '≠'),
  ('1/2', '½'),
  ('1/4', '¼'),
  ('3/4', '¾'),
];

/// Applies non-intrusive smart typography replacements ONLY on forward insertion
/// (when [next] is longer than [prev]), so hitting Backspace immediately reverts cleanly.
String applySmartTypography(String prev, String next) {
  if (next.length <= prev.length) return next;
  return applySmartTypographyValue(
    TextEditingValue(
      text: prev,
      selection: TextSelection.collapsed(offset: prev.length),
    ),
    TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    ),
  ).text;
}

/// Caret-aware live transformer for [TypedField] that converts only the newly
/// typed suffix right before the cursor on forward insertion, allowing repeated
/// tokens (e.g. two `->` arrows in one text) and keeping controller/model in sync.
TextEditingValue applySmartTypographyValue(
  TextEditingValue prev,
  TextEditingValue next,
) {
  if (next.text.length <= prev.text.length) return next;
  final sel = next.selection;
  final caret = sel.isValid && sel.isCollapsed
      ? sel.baseOffset.clamp(0, next.text.length)
      : next.text.length;
  final head = next.text.substring(0, caret);
  final tail = next.text.substring(caret);
  for (final (from, to) in _smartRules) {
    if (head.endsWith(from)) {
      final replaced = '${head.substring(0, head.length - from.length)}$to';
      return TextEditingValue(
        text: '$replaced$tail',
        selection: TextSelection.collapsed(offset: replaced.length),
      );
    }
  }
  final mul = RegExp(r'(\d)x(\d)$').firstMatch(head);
  if (mul != null) {
    final replaced = '${head.substring(0, mul.start)}${mul[1]}×${mul[2]}';
    return TextEditingValue(
      text: '$replaced$tail',
      selection: TextSelection.collapsed(offset: replaced.length),
    );
  }
  return next;
}

/// One-click optical balance recipe written directly into `text_styles` (`@class` / regex rules).
typedef BalanceRecipe = ({
  String id,
  String label,
  String tip,
  List<(String scope, String prop, String val)> rules,
});

const balanceRecipes = <BalanceRecipe>[
  (
    id: 'editorial',
    label: 'Editorial',
    tip: 'Optical JP balance: Hiragana 90%, Katakana 94%, Latin 96% (+0.03em)',
    rules: [
      ('hiragana', 'font-size', '90%'),
      ('katakana', 'font-size', '94%'),
      ('latin', 'font-size', '96%'),
      ('latin', 'baseline-shift', '0.03em'),
    ],
  ),
  (
    id: 'pop',
    label: 'Pop',
    tip: 'Variety telop pop: Hiragana 84%, Digits 116%, Punctuation 86%',
    rules: [
      ('hiragana', 'font-size', '84%'),
      ('digit', 'font-size', '116%'),
      ('punct', 'font-size', '86%'),
    ],
  ),
  (
    id: 'price',
    label: 'Price',
    tip: 'Price typography (¥1,980円): bold digits 132%, lifted currency symbol',
    rules: [
      ('digit', 'font-size', '132%'),
      ('punct', 'font-size', '78%'),
      ('punct', 'baseline-shift', '0.08em'),
      (r'/[¥$€£]/', 'font-size', '74%'),
      (r'/[¥$€£]/', 'baseline-shift', '0.14em'),
    ],
  ),
  (
    id: 'tcy',
    label: '縦中横',
    tip: 'Auto vertical 2-digit tatechuyoko (`@/\\d{1,2}/ tatechuyoko: 1`)',
    rules: [(r'/\d{1,2}/', 'tatechuyoko', '1')],
  ),
];

/// Applies [recipe] onto [styles] while preserving unrelated rules.
String applyBalanceRecipe(String styles, BalanceRecipe recipe) {
  var next = styles;
  for (final (scope, prop, val) in recipe.rules) {
    next = styleClass(next, scope, prop, val);
  }
  return next;
}

/// Applies tasteful, bounded per-character jitter (`font-size` 90–112%, `baseline-shift` ±0.06em)
/// driven deterministically by [seed] so users can re-roll organic playful rhythm in one click.
String applyPlayfulJitter(String text, String styles, int seed) {
  final runes = text.runes.toList();
  if (runes.isEmpty) return styles;
  // Clear prior positional font-size/baseline-shift jitter before re-rolling cleanly.
  var next = styleRange(styles, 0, runes.length, 'font-size', null);
  next = styleRange(next, 0, runes.length, 'baseline-shift', null);
  final rng = math.Random(seed);
  for (var i = 0; i < runes.length; i++) {
    final ch = runes[i];
    if (ch <= 0x20 || ch == 0x3000) continue;
    final sz = (90 + (rng.nextDouble() * 22)).round(); // 90% .. 112%
    final base = ((rng.nextDouble() * 0.12) - 0.06); // -0.06em .. +0.06em
    next = styleRange(next, i, 1, 'font-size', '$sz%');
    if (base.abs() >= 0.01) {
      next = styleRange(
        next,
        i,
        1,
        'baseline-shift',
        '${base.toStringAsFixed(2)}em',
      );
    }
  }
  return next;
}

/// Emphasis mark (圏点/傍点) cycle options for scoped selections.
const emphasisCycle = <(String? value, String label, String tip)>[
  (null, 'Off', 'Emphasis marks OFF — click to add ﹅ sesame dots'),
  ('sesame', '﹅', 'Emphasis: Sesame dots (﹅) — click to cycle'),
  ('dot', '•', 'Emphasis: Bullet dots (•) — click to cycle'),
  ('circle', '○', 'Emphasis: Open circles (○) — click to cycle'),
  ('double-circle', '◎', 'Emphasis: Double circles (◎) — click to cycle'),
  ('triangle', '▲', 'Emphasis: Triangles (▲) — click to turn off'),
];

/// Quiet single-row strip shown ONLY when characters are selected (`picked != null`),
/// exposing 1-click Ruby (ふりがな), Emphasis marks (圏点), and vertical Tatechuyoko (縦中横).
class TextSelectionDecorStrip extends StatefulWidget {
  const TextSelectionDecorStrip({
    required this.ruby,
    required this.emphasis,
    required this.tatechuyoko,
    required this.vertical,
    required this.onRuby,
    required this.onEmphasis,
    required this.onTatechuyoko,
    super.key,
  });

  final String? ruby;
  final String? emphasis;
  final bool tatechuyoko;
  final bool vertical;
  final ValueChanged<String?> onRuby;
  final ValueChanged<String?> onEmphasis;
  final ValueChanged<bool> onTatechuyoko;

  @override
  State<TextSelectionDecorStrip> createState() =>
      _TextSelectionDecorStripState();
}

class _TextSelectionDecorStripState extends State<TextSelectionDecorStrip> {
  bool _editingRuby = false;

  @override
  void didUpdateWidget(covariant TextSelectionDecorStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ruby != widget.ruby) _editingRuby = false;
  }

  int _emphasisIndex() {
    final cur = widget.emphasis?.trim().toLowerCase();
    if (cur == null || cur.isEmpty) return 0;
    final hit = emphasisCycle.indexWhere((e) => e.$1 == cur);
    return hit >= 0 ? hit : 1;
  }

  @override
  Widget build(BuildContext context) {
    final hasRuby = (widget.ruby ?? '').trim().isNotEmpty;
    final empIdx = _emphasisIndex();
    final emp = emphasisCycle[empIdx];

    return Row(
      key: const ValueKey('text:decor:strip'),
      children: [
        Expanded(
          child: _editingRuby
              ? Container(
                  height: Shape.z(22),
                  padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
                  decoration: BoxDecoration(
                    color: InspectorSkin.well,
                    borderRadius: Shape.round(5),
                    border: Border.all(color: Accent.ink),
                  ),
                  alignment: Alignment.centerLeft,
                  child: TypedField(
                    key: const ValueKey('text:ruby:input'),
                    text: widget.ruby ?? '',
                    take: true,
                    standing: true,
                    placeholder: 'ふりがな',
                    placeholderStyle: TextStyles.micro(Grey.g63),
                    style: TextStyles.micro(Grey.g95),
                    cursor: Grey.g95,
                    backgroundCursor: Grey.g20,
                    selection: Role.selected.withValues(alpha: 0.4),
                    onDone: (said) {
                      if (said != null) {
                        final clean = said.trim();
                        widget.onRuby(clean.isEmpty ? null : clean);
                      }
                      if (mounted) setState(() => _editingRuby = false);
                    },
                  ),
                )
              : maybeTip(
                  context,
                  hasRuby
                      ? 'Ruby reading: ${widget.ruby} — click to edit or clear'
                      : 'Add Ruby (furigana) above/beside selected characters',
                  _DecorIconPill(
                    key: const ValueKey('text:ruby:btn'),
                    icon: drawRubyMark,
                    text: hasRuby ? widget.ruby! : 'Ruby',
                    active: hasRuby,
                    onTap: () => setState(() => _editingRuby = true),
                  ),
                ),
        ),
        SizedBox(width: Shape.s(4)),
        maybeTip(
          context,
          emp.$3,
          _DecorIconButton(
            key: const ValueKey('text:emphasis:btn'),
            active: empIdx != 0,
            onTap: () {
              final next = emphasisCycle[(empIdx + 1) % emphasisCycle.length];
              widget.onEmphasis(next.$1);
            },
            child: (ink) => empIdx == 0
                ? CustomPaint(
                    size: const Size(12, 12),
                    painter: Draw((c, s) => drawEmphasisMark(c, s, ink), ink),
                  )
                : Text(
                    emp.$2,
                    style: TextStyles.micro(ink)
                        .copyWith(fontWeight: FontWeight.w600),
                  ),
          ),
        ),
        if (widget.vertical) ...[
          SizedBox(width: Shape.s(4)),
          maybeTip(
            context,
            widget.tatechuyoko
                ? 'Tatechuyoko ON (縦中横) — click to disable'
                : 'Tatechuyoko (縦中横) — set 1–4 selected chars horizontally',
            _DecorIconButton(
              key: const ValueKey('text:tcy:btn'),
              active: widget.tatechuyoko,
              onTap: () => widget.onTatechuyoko(!widget.tatechuyoko),
              child: (ink) => CustomPaint(
                size: const Size(12, 12),
                painter: Draw((c, s) => drawTatechuyokoMark(c, s, ink), (
                  ink,
                  widget.tatechuyoko,
                )),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _DecorIconPill extends StatelessWidget {
  const _DecorIconPill({
    required this.icon,
    required this.text,
    required this.active,
    required this.onTap,
    super.key,
  });

  final void Function(Canvas, Size, Color) icon;
  final String text;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Pressable(
    onTap: onTap,
    tactile: true,
    builder: (_, hot) {
      // Editable value pill: stays in a calm recessed well (matching Hex input)
      // with an accent icon and crisp ink when populated.
      final bg = hot ? Grey.g20 : InspectorSkin.well;
      final iconInk = active ? Accent.ink : (hot ? Grey.g95 : Grey.g63);
      final textInk = active ? Grey.g95 : (hot ? Grey.g95 : Grey.g63);
      return Container(
        height: Shape.z(22),
        padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: Shape.round(5),
          border: active || hot
              ? Border.all(
                  color: hot
                      ? Grey.g38
                      : (Grey.light ? WindowTokens.bezelEdge : Grey.g26),
                  width: 0.75,
                )
              : null,
        ),
        child: Row(
          children: [
            CustomPaint(
              size: const Size(11, 11),
              painter: Draw((c, s) => icon(c, s, iconInk), (iconInk, active)),
            ),
            SizedBox(width: Shape.s(5)),
            Expanded(
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyles.micro(textInk)
                    .copyWith(fontWeight: active ? FontWeight.w500 : null),
              ),
            ),
          ],
        ),
      );
    },
  );
}

class _DecorIconButton extends StatelessWidget {
  const _DecorIconButton({
    required this.active,
    required this.onTap,
    required this.child,
    super.key,
  });

  final bool active;
  final VoidCallback onTap;
  final Widget Function(Color ink) child;

  @override
  Widget build(BuildContext context) => Pressable(
    onTap: onTap,
    tactile: true,
    builder: (_, hot) {
      final darkOn = active && !Grey.light;
      final lightOn = active && Grey.light;
      final bg = lightOn
          ? (hot ? Grey.g100 : Grey.g91)
          : darkOn
          ? (hot ? Grey.g38 : Grey.g26)
          : (hot ? Grey.g20 : InspectorSkin.well);
      final ink = lightOn
          ? Grey.g07
          : darkOn
          ? Accent.ink
          : (hot ? Grey.g95 : Grey.g63);
      return Container(
        width: Shape.z(28),
        height: Shape.z(22),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: bg,
          borderRadius: Shape.round(5),
          border: darkOn
              ? Border.all(color: WindowTokens.segmentEdge, width: 0.75)
              : null,
        ),
        child: child(ink),
      );
    },
  );
}

/// Compact 1-click dice chip using Motolii's `ChipLook.tool` and `DicePainter` for playful Jitter.
class JitterDiceButton extends StatelessWidget {
  const JitterDiceButton({required this.face, required this.onRoll, super.key});

  final int face;
  final VoidCallback onRoll;

  @override
  Widget build(BuildContext context) => maybeTip(
    context,
    'Playful Jitter — roll tasteful per-character size & baseline rhythm',
    Chip(
      key: const ValueKey('text:jitter:roll'),
      label: 'Jitter',
      look: ChipLook.tool,
      onTap: onRoll,
      glyph: (ink) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: Shape.z(12),
            height: Shape.z(12),
            child: FittedBox(
              child: SizedBox(
                width: Shape.z(16),
                height: Shape.z(16),
                child: CustomPaint(
                  painter: DicePainter(ink, face.clamp(1, 6), filled: true),
                ),
              ),
            ),
          ),
          SizedBox(width: Shape.s(4)),
          Text(
            'Jitter',
            style: TextStyles.micro(ink).copyWith(fontWeight: FontWeight.w500),
          ),
        ],
      ),
    ),
  );
}
