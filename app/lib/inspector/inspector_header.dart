import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/controls.dart' show IconPress, Pressable;
import 'package:motolii/widgets/forms/forms.dart';
import 'package:motolii/widgets/glyphs.dart';
import 'package:motolii/widgets/paint_helpers.dart' show paintInk;
import 'package:motolii/widgets/timeline_painters.dart' show TimelineGlyphs;
import 'package:motolii/widgets/tip.dart' show Tip;

/// The Inspector's header: the layer's kind icon, name and kind, and the Animate all switch.
class InspectorHeader extends StatelessWidget {
  const InspectorHeader({super.key});
  @override
  Widget build(BuildContext context) {
    final doc = InspectorScope.of(context).doc;
    final multi = doc.layer.pickedCount > 1;
    // The name the app gives the layer kind, for kinds that have no word of their own.
    final w = doc.layer.kindWord;
    final (word, glyph) = multi
        ? (doc.name, Glyphs.grid)
        : switch (doc.kind) {
            Kind.shape when w != null => (
              w,
              w == 'Film' || w == 'Picture'
                  ? Glyphs.image
                  : w == 'Sound'
                  ? Glyphs.media
                  : Glyphs.shape,
            ),
            Kind.shape => ('Shape', Glyphs.shape),
            Kind.text => ('Text', Glyphs.text),
            Kind.camera => ('Camera', Glyphs.camera),
            Kind.group => ('Group', Glyphs.grid),
            Kind.none => ('', null),
          };
    final title = multi ? '${doc.layer.pickedCount} layers' : doc.name;
    final showWord =
        word.isNotEmpty && word.toLowerCase() != title.toLowerCase();
    final header = Container(
      height: Shape.z(34),
      padding: EdgeInsets.symmetric(horizontal: InspectorSkin.inset),
      color: InspectorSkin.card,
      child: LayoutBuilder(
        builder: (context, box) {
          final compact = box.maxWidth < 260;
          return Row(
            children: [
              Container(
                width: Shape.z(22),
                height: Shape.z(22),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: InspectorSkin.accent,
                  borderRadius: Shape.round(6),
                ),
                child: glyph == null
                    ? null
                    : Glyph(
                        glyph,
                        size: Shape.z(13),
                        color: InspectorSkin.onAccent,
                      ),
              ),
              SizedBox(width: Shape.s(8)),
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Tip(
                        title,
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyles.title(Grey.g100).copyWith(
                            fontSize: TextStyles.px(13),
                            fontWeight: FontWeight.w700,
                            height: 1,
                          ),
                        ),
                      ),
                    ),
                    if (!compact && showWord) ...[
                      SizedBox(width: Shape.s(6)),
                      Text(
                        word,
                        maxLines: 1,
                        style: TextStyles.label(Grey.g56),
                      ),
                    ],
                  ],
                ),
              ),
              SizedBox(width: Shape.s(8)),
              Tip(
                'Animate all',
                keys: defaultTargetPlatform == TargetPlatform.macOS
                    ? '⇧A'
                    : 'Shift+A',
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (doc.animateAll) ...[
                      Container(
                        width: Shape.z(6),
                        height: Shape.z(6),
                        decoration: BoxDecoration(
                          color: InspectorSkin.alert,
                          shape: BoxShape.circle,
                        ),
                      ),
                      SizedBox(width: Shape.s(5)),
                    ],
                    if (!compact) ...[
                      Text(
                        'Animate all',
                        style: doc.animateAll
                            ? TextStyles.label(InspectorSkin.alert)
                                  .copyWith(fontWeight: FontWeight.w600)
                            : TextStyles.label(Grey.g63),
                      ),
                      SizedBox(width: Shape.s(6)),
                    ],
                    Forms.worn.onOff(
                      context,
                      SwitchSpec(
                        on: doc.animateAll,
                        onChanged: (v) {
                          doc.animateAll = v;
                          doc.poke();
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
    final layer = doc.layer;
    final Widget? statusStrip = layer.locked
        ? _InspectorStatusStrip(
            glyph: TimelineGlyphs.lock,
            label: 'Layer is locked',
            actionKey: const ValueKey('inspector-unlock'),
            actionLabel: 'Unlock',
            onAction: doc.actions.onUnlock,
          )
        : layer.hidden
        ? _InspectorStatusStrip(
            glyph: TimelineGlyphs.eyeOff,
            label: 'Hidden on stage',
            actionKey: const ValueKey('inspector-show'),
            actionLabel: 'Show',
            onAction: doc.actions.onShow,
          )
        : layer.soloDimmed
        ? const _InspectorStatusStrip(
            glyph: TimelineGlyphs.solo,
            label: 'Muted by Solo',
          )
        : null;
    if (statusStrip == null) return header;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [header, statusStrip],
    );
  }
}

/// Quiet flat status strip pinned directly under [InspectorHeader] for locked, hidden, or solo-muted layers.
class _InspectorStatusStrip extends StatelessWidget {
  const _InspectorStatusStrip({
    required this.glyph,
    required this.label,
    this.actionKey,
    this.actionLabel,
    this.onAction,
  });

  final TimelineGlyphs glyph;
  final String label;
  final Key? actionKey;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) => Container(
    key: const ValueKey('inspector-status-strip'),
    height: Shape.z(26),
    padding: EdgeInsets.symmetric(horizontal: InspectorSkin.inset),
    decoration: BoxDecoration(
      color: Grey.g10,
      border: Border(top: BorderSide(color: Grey.g20)),
    ),
    child: Row(
      children: [
        Glyph(glyph, size: Shape.z(11), color: Grey.g63),
        SizedBox(width: Shape.s(6)),
        Expanded(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyles.micro(Grey.g76),
          ),
        ),
        if (actionLabel != null && onAction != null) ...[
          SizedBox(width: Shape.s(6)),
          Pressable(
            key: actionKey,
            onTap: onAction,
            builder: (_, hot) => Container(
              padding: EdgeInsets.symmetric(
                horizontal: Shape.s(7),
                vertical: Shape.s(3),
              ),
              decoration: BoxDecoration(
                color: hot ? Grey.g20 : Grey.g15,
                borderRadius: Shape.round(WindowTokens.chipRadius),
                border: Border.all(color: hot ? Grey.g38 : Grey.g26),
              ),
              child: Text(
                actionLabel!,
                maxLines: 1,
                style: TextStyles.micro(hot ? Grey.g100 : Grey.g91),
              ),
            ),
          ),
        ],
      ],
    ),
  );
}

/// Compact top-of-Inspector Align & Distribute strip (single layer aligns to canvas, multi aligns to selection).
class InspectorAlignBar extends StatelessWidget {
  const InspectorAlignBar({super.key});

  static const _aligns = [
    ('left', 'Align Left'),
    ('centre', 'Align Horizontal Centers'),
    ('right', 'Align Right'),
    ('top', 'Align Top'),
    ('middle', 'Align Vertical Centers'),
    ('bottom', 'Align Bottom'),
  ];

  static const _spreads = [
    ('across', 'Distribute Horizontally'),
    ('down', 'Distribute Vertically'),
  ];

  @override
  Widget build(BuildContext context) {
    final doc = InspectorScope.of(context).doc;
    final onAlign = doc.actions.onAlign;
    if (onAlign == null) return const SizedBox.shrink();
    final canSpread = doc.layer.pickedCount >= 3;
    return Container(
      height: Shape.z(26),
      padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
      decoration: BoxDecoration(
        color: InspectorSkin.card,
        border: Border(top: BorderSide(color: Grey.g20)),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          for (final (how, tip) in _aligns)
            IconPress(
              paintInk((ink) => _AlignGlyph(how, ink)),
              key: ValueKey('inspector-align-$how'),
              tip: tip,
              size: Shape.z(22),
              ink: Grey.g76,
              onTap: () => onAlign(how),
            ),
          Container(width: 1, height: Shape.z(12), color: Grey.g20),
          for (final (how, tip) in _spreads)
            Opacity(
              opacity: canSpread ? 1.0 : 0.32,
              child: IconPress(
                paintInk((ink) => _AlignGlyph(how, ink)),
                key: ValueKey('inspector-align-$how'),
                tip: canSpread ? tip : '$tip (select 3+ layers)',
                size: Shape.z(22),
                ink: Grey.g76,
                onTap: canSpread ? () => onAlign(how) : null,
              ),
            ),
        ],
      ),
    );
  }
}

class _AlignGlyph extends CustomPainter {
  const _AlignGlyph(this.how, this.ink);
  final String how;
  final Color ink;

  @override
  void paint(Canvas c, Size s) {
    final line = Paint()
      ..color = ink
      ..strokeWidth = 1.25
      ..strokeCap = StrokeCap.round;
    final bar = Paint()..color = ink.withValues(alpha: 0.72);
    final w = s.width, h = s.height;
    final pad = w * 0.22;
    final r = Shape.r(1);

    if (how == 'across') {
      c.drawLine(Offset(pad, h * 0.2), Offset(pad, h * 0.8), line);
      c.drawLine(Offset(w - pad, h * 0.2), Offset(w - pad, h * 0.8), line);
      c.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset(w * 0.5, h * 0.5),
            width: w * 0.16,
            height: h * 0.42,
          ),
          r,
        ),
        bar,
      );
      return;
    }
    if (how == 'down') {
      c.drawLine(Offset(w * 0.2, pad), Offset(w * 0.8, pad), line);
      c.drawLine(Offset(w * 0.2, h - pad), Offset(w * 0.8, h - pad), line);
      c.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset(w * 0.5, h * 0.5),
            width: w * 0.42,
            height: h * 0.16,
          ),
          r,
        ),
        bar,
      );
      return;
    }

    final horiz = how == 'left' || how == 'centre' || how == 'right';
    final pos = (how == 'left' || how == 'top')
        ? 0
        : (how == 'centre' || how == 'middle')
        ? 1
        : 2;
    final edge = pos == 0
        ? pad
        : pos == 1
        ? (horiz ? w : h) * 0.5
        : (horiz ? w : h) - pad;

    if (horiz) {
      c.drawLine(Offset(edge, h * 0.18), Offset(edge, h * 0.82), line);
      final bw1 = w * 0.40, bw2 = w * 0.24, bh = h * 0.16;
      double xOf(double bw) => pos == 0
          ? edge + 1.5
          : pos == 1
          ? edge - bw / 2
          : edge - bw - 1.5;
      c.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(xOf(bw1), h * 0.28, bw1, bh), r),
        bar,
      );
      c.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(xOf(bw2), h * 0.56, bw2, bh), r),
        bar,
      );
    } else {
      c.drawLine(Offset(w * 0.18, edge), Offset(w * 0.82, edge), line);
      final bh1 = h * 0.40, bh2 = h * 0.24, bw = w * 0.16;
      double yOf(double bh) => pos == 0
          ? edge + 1.5
          : pos == 1
          ? edge - bh / 2
          : edge - bh - 1.5;
      c.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(w * 0.28, yOf(bh1), bw, bh1), r),
        bar,
      );
      c.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(w * 0.56, yOf(bh2), bw, bh2), r),
        bar,
      );
    }
  }

  @override
  bool shouldRepaint(_AlignGlyph old) => old.how != how || old.ink != ink;
}
