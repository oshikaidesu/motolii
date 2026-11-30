import 'package:flutter/widgets.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/card_meta_row.dart';
import 'package:motolii/inspector/card_words.dart';
import 'package:motolii/inspector/controls/inspector_disclosure.dart';
import 'package:motolii/inspector/controls/inspector_number_field.dart';
import 'package:motolii/inspector/controls/parameter_grid.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart'
    show Parameter;
import 'package:motolii/inspector/custom_card_body.dart';
import 'package:motolii/inspector/effect_drag_ghost.dart';
import 'package:motolii/inspector/host_cards.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/rows/section.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/guide_translator.dart' show GuideTranslator;
import 'package:motolii/storage/shelf/shelf_meta.dart' show shelfMetaByName;
import 'package:motolii/widgets/controls.dart'
    show Chip, ChipLook, Pressable, Segmented;
import 'package:motolii/widgets/glyphs.dart' show Glyph;
import 'package:motolii/widgets/media.dart' show Draw, glyph;
import 'package:motolii/widgets/more_menu.dart';
import 'package:motolii/widgets/text_gestures.dart' show TypedField;
import 'package:motolii/widgets/timeline_painters.dart' show TimelineGlyphs;

/// Draws every card of the panel the same way: one field per Parameter of its declaration, keyed `v_` plus the param name.
class ValuesCard extends StatefulWidget {
  const ValuesCard(this.card, {super.key});
  final CardDeclaration card;
  @override
  State<ValuesCard> createState() => _ValuesCardState();
}

class _ValuesCardState extends State<ValuesCard> {
  bool _savingTemp = false;
  String _saveError = '';
  final _guideLink = LayerLink();
  final _guidePortal = OverlayPortalController();

  void _syncGuidePortal(bool show) {
    if (_guidePortal.isShowing == show) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (show && !_guidePortal.isShowing) {
        _guidePortal.show();
      } else if (!show && _guidePortal.isShowing) {
        _guidePortal.hide();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final card = widget.card;
    final x = InspectorScope.of(context),
        doc = x.doc,
        k = 'v.${card.name}',
        adv = doc.flags['$k.adv'] ?? false,
        past = doc.flags['$k.past'] ?? false,
        guideOpen = doc.flags['$k.guide'] ?? false;
    final paramIds = [for (final p in card.params) p.id];
    final temp = doc.actions.cardTemporary?.call(card.name, paramIds);
    final editCode = doc.actions.cardEdit?.call(card.name, paramIds);
    final guide = doc.actions.cardGuide?.call(card.name, paramIds);
    final hint = doc.actions.cardHint?.call(card.name, paramIds);
    final ioSummary =
        doc.actions.cardIoSummary?.call(card.name, paramIds) ?? '';
    final hasOverlay = Overlay.maybeOf(context) != null;
    final showGuideOverlay = guideOpen && guide != null && hasOverlay;
    _syncGuidePortal(showGuideOverlay);
    if (temp == null && _savingTemp) _savingTemp = false;
    // A card the window draws itself shows its picture first; its values the picture does not hold stay blocks.
    final host = hostCards[card.name];
    final customUi = host != null
        ? null
        : doc.actions.cardCustomUi?.call(card.name, [
            for (final p in card.params) p.id,
          ]);
    final customEval = customUi == null
        ? null
        : evaluateCardCustomUi(doc, card, customUi);
    final hostDrawn = host?.drawn ?? const <String>{};
    // Custom card `hide` tucks params into a collapsible `Parameters` fold instead of
    // removing them completely, so keyframes and Macro plugs stay reachable.
    final customHidden = customEval?.hiddenFullIds ?? const <String>{};
    final hiddenParams = [
      for (final p in card.params)
        if (customHidden.contains(p.id) && !hostDrawn.contains(p.id)) p,
    ];
    final paramsOpen = doc.flags['$k.params'] ?? false;
    final heroes = [
          for (final p in card.params)
            if (!p.advanced &&
                !hostDrawn.contains(p.id) &&
                !customHidden.contains(p.id))
              p,
        ],
        rest = [
          for (final p in card.params)
            if (p.advanced && !customHidden.contains(p.id)) p,
        ],
        folded = [
          for (final p in rest)
            if (!hostDrawn.contains(p.id)) p,
        ];
    // The main params show first. The advanced ones are folded under a row named for what they are.
    // The index of this card among the movable effects, or -1. Effects can be dragged up or down their stack
    final at = doc.layer.movable.indexOf(card.name);
    final sect = Section(
      title: card.name,
      tone: card.tone,
      surface: customEval?.result.surface,
      trailing:
          temp == null &&
              editCode == null &&
              guide == null &&
              (at < 0 || doc.actions.onCardMove == null) &&
              doc.actions.onCardReset == null &&
              doc.actions.onCardCopy == null
          ? null
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (guide != null)
                  OverlayPortal(
                    controller: _guidePortal,
                    overlayChildBuilder: (_) => Stack(
                      children: [
                        Positioned.fill(
                          child: GestureDetector(
                            behavior: HitTestBehavior.translucent,
                            onTap: () {
                              if (_guidePortal.isShowing) _guidePortal.hide();
                              doc.flag('$k.guide', false);
                            },
                          ),
                        ),
                        CompositedTransformFollower(
                          link: _guideLink,
                          showWhenUnlinked: false,
                          targetAnchor: Alignment.bottomRight,
                          followerAnchor: Alignment.topRight,
                          offset: Offset(Shape.s(42), Shape.s(6)),
                          child: SizedBox(
                            width: Shape.z(288),
                            child: _CardGuidePanel(
                              key: ValueKey('card-guide-body:${card.name}'),
                              cardName: card.name,
                              guide: guide,
                              floating: true,
                              onClose: () {
                                if (_guidePortal.isShowing) _guidePortal.hide();
                                doc.flag('$k.guide', false);
                              },
                            ),
                          ),
                        ),
                      ],
                    ),
                    child: CompositedTransformTarget(
                      link: _guideLink,
                      child: Pressable(
                        key: ValueKey('card-guide:${card.name}'),
                        tip: guideOpen ? 'Hide Guide' : 'Guide & Examples',
                        onTap: () {
                          final next = !guideOpen;
                          if (hasOverlay) {
                            if (next && !_guidePortal.isShowing) {
                              _guidePortal.show();
                            } else if (!next && _guidePortal.isShowing) {
                              _guidePortal.hide();
                            }
                          }
                          doc.flag('$k.guide', next);
                        },
                        builder: (_, h) => Padding(
                          padding: EdgeInsets.only(right: Shape.s(6)),
                          child: Text(
                            '?',
                            style: TextStyles.micro(
                              guideOpen
                                  ? WindowTokens.accent
                                  : (h ? Grey.g95 : Grey.g56),
                            ).copyWith(fontWeight: FontWeight.w700),
                          ),
                        ),
                      ),
                    ),
                  ),
                if (editCode != null)
                  Pressable(
                    key: ValueKey('card-code-head:${card.name}'),
                    tip: 'Open in Code',
                    onTap: editCode,
                    builder: (_, h) => Padding(
                      padding: EdgeInsets.only(right: Shape.s(6)),
                      child: Text(
                        '</>',
                        style: TextStyles.micro(h ? Grey.g95 : Grey.g56)
                            .copyWith(
                              fontSize: TextStyles.px(9),
                              fontWeight: FontWeight.w600,
                            ),
                      ),
                    ),
                  ),
                if (temp != null) ...[
                  Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: Shape.s(4),
                      vertical: Shape.s(1),
                    ),
                    margin: EdgeInsets.only(right: Shape.s(4)),
                    decoration: BoxDecoration(
                      color: temp.isAgent
                          ? WindowTokens.accent.withValues(alpha: 0.18)
                          : Grey.g20,
                      borderRadius: Shape.round(3),
                      border: Border.all(
                        color: temp.isAgent
                            ? WindowTokens.accent.withValues(alpha: 0.55)
                            : Grey.g38,
                      ),
                    ),
                    child: Text(
                      temp.isAgent ? 'ACP' : 'TEMP',
                      style:
                          TextStyles.micro(
                            temp.isAgent ? WindowTokens.accent : Grey.g76,
                          ).copyWith(
                            fontSize: TextStyles.px(8),
                            fontWeight: FontWeight.w700,
                          ),
                    ),
                  ),
                  Pressable(
                    key: ValueKey('card-save-shelf:${card.name}'),
                    tip: 'Save to Shelf',
                    onTap: () => setState(() {
                      _savingTemp = !_savingTemp;
                      _saveError = '';
                    }),
                    builder: (_, h) => Padding(
                      padding: EdgeInsets.only(right: Shape.s(6)),
                      child: glyph(
                        Shape.z(12),
                        (c, s) => _drawSaveDisk(
                          c,
                          s,
                          _savingTemp || h ? WindowTokens.accent : Grey.g76,
                        ),
                        h,
                      ),
                    ),
                  ),
                ],
                // The range lock is open, so values may go past the range ends, as with Houdini's range lock. A press closes it.
                if (past)
                  Pressable(
                    key: ValueKey('card-past:${card.name}'),
                    tip: 'Lock Parameter Range',
                    onTap: () => doc.flag('$k.past', false),
                    builder: (_, h) => Padding(
                      padding: EdgeInsets.only(right: Shape.s(6)),
                      child: Glyph(
                        TimelineGlyphs.unlock,
                        size: 12,
                        color: h ? Grey.g95 : Grey.g76,
                        fade: true,
                      ),
                    ),
                  ),
                if (at < 0)
                  CardWords(
                    card.name,
                    [for (final p in card.params) p.id],
                    more: [
                      (
                        'past',
                        past ? 'Stop at Range Ends' : 'Go Past Range Ends',
                        () => doc.flag('$k.past', !past),
                      ),
                    ],
                  ),
                // A script is added like an effect and removed the same way.
                if (card.name == 'Script' && doc.actions.onCardRemove != null)
                  _bin(doc.actions, card.name, [
                    for (final p in card.params) p.id,
                  ]),
                if (at >= 0) ...[
                  // An effect's header has the eye, the ⋮ menu with the rest, and the bin
                  if (doc.actions.onCardEye != null)
                    Pressable(
                      key: ValueKey(
                        'card-${doc.layer.cardsOff.contains(card.name) ? 'show' : 'hide'}:${card.name}',
                      ),
                      tip: doc.layer.cardsOff.contains(card.name)
                          ? 'Enable Effect'
                          : 'Bypass Effect',
                      onTap: () => doc.actions.onCardEye!(card.name),
                      builder: (_, h) => Padding(
                        padding: EdgeInsets.only(right: Shape.s(6)),
                        child: Glyph(
                          doc.layer.cardsOff.contains(card.name)
                              ? TimelineGlyphs.eyeOff
                              : TimelineGlyphs.eye,
                          size: 12,
                          color: h ? Grey.g95 : Grey.g56,
                          fade: true,
                        ),
                      ),
                    ),
                  CardMore(
                    name: card.name,
                    items: [
                      // The items follow AbsentMotion's More menu (Effect Info, Reset to Defaults, Copy Effect, Paste Effect Values),
                      // Alight Motion's Duplicate, and saving the effect as a preset.
                      // The first item does the same as a right click on any of its numbers (PastRange).
                      (
                        'past',
                        past ? 'Stop at Range Ends' : 'Go Past Range Ends',
                        () => doc.flag('$k.past', !past),
                      ),
                      if (guide != null)
                        (
                          'info',
                          guideOpen ? 'Hide Guide' : 'Effect Guide',
                          () => doc.flag('$k.guide', !guideOpen),
                        )
                      else if (doc.actions.onCardInfo case final info?)
                        ('info', 'Effect Info', () => info(card.name)),
                      if (doc.actions.onCardReset case final reset?)
                        (
                          'reset',
                          'Reset to Defaults',
                          () => reset([for (final p in card.params) p.id]),
                        ),
                      if (doc.actions.onCardDuplicate case final duplicate?)
                        ('duplicate', 'Duplicate', () => duplicate(card.name)),
                      if (doc.actions.onCardCopy case final copy?)
                        (
                          'copy',
                          'Copy Effect',
                          () => copy([for (final p in card.params) p.id]),
                        ),
                      if (doc.actions.onCardPaste case final paste?)
                        ('paste', 'Paste Effect Values', paste),
                      if (customEval != null)
                        (
                          'vism_preset',
                          'Save Vism Preset',
                          () => saveVismCardPreset(doc, card, customEval.names),
                        ),
                      if (doc.actions.onCardSave case final save?)
                        (
                          'save',
                          'Save as Preset',
                          () => save(card.name, [
                            for (final p in card.params) p.id,
                          ]),
                        ),
                    ],
                  ),
                  if (doc.actions.onCardRemove != null)
                    _bin(doc.actions, card.name, [
                      for (final p in card.params) p.id,
                    ]),
                ],
                // The ≡ grip drags an effect up or down its stack
                if (at >= 0 &&
                    doc.actions.onCardMove != null &&
                    doc.layer.movable.length > 1)
                  Draggable<String>(
                    key: ValueKey('card-drag:${card.name}'),
                    data: card.name,
                    axis: Axis.vertical,
                    feedback: EffectDragGhost(card),
                    child: const CardGrip(),
                  ),
              ],
            ),
      children: [
        if (temp != null && _savingTemp)
          Padding(
            padding: EdgeInsets.only(bottom: Shape.s(6)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Text(
                      'Save to ${temp.shelfLabel}',
                      style: TextStyles.micro(Grey.g63),
                    ),
                    const Spacer(),
                    Pressable(
                      onTap: () => setState(() {
                        _savingTemp = false;
                        _saveError = '';
                      }),
                      builder: (_, h) => Text(
                        'Cancel',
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
                    color: Grey.g13,
                    borderRadius: Shape.round(4),
                    border: Border.all(color: WindowTokens.accent),
                  ),
                  child: TypedField(
                    text: temp.suggestedName,
                    take: true,
                    escapes: true,
                    style: TextStyles.label(Grey.g95),
                    cursor: WindowTokens.accent,
                    selection: WindowTokens.accent.withValues(alpha: 0.3),
                    onDone: (entered) {
                      if (entered == null) {
                        setState(() {
                          _savingTemp = false;
                          _saveError = '';
                        });
                        return;
                      }
                      final why = temp.saveToShelf(entered);
                      if (!mounted) return;
                      setState(() {
                        _saveError = why;
                        if (why.isEmpty) _savingTemp = false;
                      });
                    },
                  ),
                ),
                if (_saveError.isNotEmpty)
                  Padding(
                    padding: EdgeInsets.only(top: Shape.s(2)),
                    child: Text(
                      _saveError,
                      style: TextStyles.micro(Role.error),
                    ),
                  ),
              ],
            ),
          ),
        CardMetaRow(
          card.name,
          meta: shelfMetaByName(card.name),
          padding: EdgeInsets.fromLTRB(
            InspectorSkin.inset,
            0,
            InspectorSkin.inset,
            InspectorSkin.titleGap,
          ),
          fieldKey: ValueKey('card-meta-tag:${card.name}'),
        ),
        if (ioSummary.isNotEmpty)
          Padding(
            padding: EdgeInsets.fromLTRB(
              InspectorSkin.inset,
              0,
              InspectorSkin.inset,
              Shape.s(4),
            ),
            child: Text(
              ioSummary,
              key: ValueKey('card-io:${card.name}'),
              style: TextStyles.micro(Grey.g56),
            ),
          ),
        // Fallback inline guide only when pumped without an Overlay (e.g. headless unit tests).
        if (guideOpen && guide != null && !hasOverlay)
          _CardGuidePanel(
            key: ValueKey('card-guide-body:${card.name}'),
            cardName: card.name,
            guide: guide,
            floating: false,
            onClose: () => doc.flag('$k.guide', false),
          ),
        if (hint != null && hint.actions.isEmpty)
          _CardHintBar(
            key: ValueKey('card-hint:${card.name}'),
            hint: hint,
            hasControls: heroes.isNotEmpty || host != null || customUi != null,
          ),
        ?host?.body(card),
        if (customUi != null && customEval != null)
          CustomCardBody(
            doc: doc,
            card: card,
            ui: customUi,
            result: customEval.result,
            ctxJson: customEval.ctxJson,
            names: customEval.names,
          ),
        if (heroes.isNotEmpty) ParameterGrid(heroes),
        if (hint != null && hint.actions.isNotEmpty)
          _CardHintBar(
            key: ValueKey('card-hint:${card.name}'),
            hint: hint,
            hasControls: heroes.isNotEmpty || host != null || customUi != null,
          ),
        if (hiddenParams.isNotEmpty)
          InspectorFold(
            triggerKey: ValueKey('card-params:${card.name}'),
            label: 'Parameters',
            open: paramsOpen,
            onChanged: (v) => doc.flag('$k.params', v),
            panel: ParameterGrid(hiddenParams),
          ),
        // Group folded parameters by their fold name in declaration order so
        // distinct folds (e.g. Advanced and Composite) render as separate rows.
        // The first fold reuses `$k.adv` for compatibility with host folds.
        ...() {
          if (rest.isEmpty || (folded.isEmpty && host?.fold == null)) {
            return const <Widget>[];
          }
          final groups = <(String, List<Parameter>)>[];
          for (final p in folded) {
            final label = p.fold ?? 'Advanced';
            final existing = groups.where((g) => g.$1 == label).firstOrNull;
            if (existing != null) {
              existing.$2.add(p);
            } else {
              groups.add((label, [p]));
            }
          }
          if (groups.isEmpty) {
            groups.add((rest.first.fold ?? 'Advanced', const []));
          }
          return [
            for (final (gi, (label, items)) in groups.indexed)
              InspectorFold(
                triggerKey: gi == 0
                    ? null
                    : ValueKey('card-fold:${card.name}:$label'),
                label: label,
                open: gi == 0 ? adv : (doc.flags['$k.fold.$label'] ?? false),
                onChanged: (v) =>
                    doc.flag(gi == 0 ? '$k.adv' : '$k.fold.$label', v),
                panel: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (gi == 0) ?host?.fold?.call(card),
                    if (items.isNotEmpty) ParameterGrid(items),
                  ],
                ),
              ),
          ];
        }(),
      ],
    );
    final shown = PastRange(flag: '$k.past', child: sect);
    if (at < 0 || doc.actions.onCardMove == null) return shown;
    return DragTarget<String>(
      // An effect dropped on this card takes its place. The line shows on which side it lands.
      onWillAcceptWithDetails: (d) =>
          d.data != card.name && doc.layer.movable.contains(d.data),
      onAcceptWithDetails: (d) => doc.actions.onCardMove!(
        d.data,
        at - doc.layer.movable.indexOf(d.data),
      ),
      builder: (context, held, _) {
        final from = held.isEmpty ? -1 : doc.layer.movable.indexOf(held.first!);
        final below = from >= 0 && from < at;
        return Stack(
          clipBehavior: Clip.none,
          children: [
            shown,
            if (from >= 0)
              Positioned(
                left: 0,
                right: 0,
                top: below ? null : 0,
                bottom: below ? 0 : null,
                height: Shape.z(2),
                child: ColoredBox(color: card.tone),
              ),
          ],
        );
      },
    );
  }
}

/// Draws the ≡ grip, three short lines. Dragging an effect card by it moves the effect up or down its stack.
void _drawGrip(Canvas c, Size s, Color ink) {
  final paint = Paint()
    ..color = ink
    ..strokeWidth = 1.4
    ..strokeCap = StrokeCap.round;
  for (final y in const [.32, .5, .68]) {
    c.drawLine(
      Offset(s.width * .25, s.height * y),
      Offset(s.width * .75, s.height * y),
      paint,
    );
  }
}

/// Draws a compact 12x12 save-disk icon for promoting a temporary card to the shelf.
void _drawSaveDisk(Canvas c, Size s, Color color) {
  final p = Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.2
    ..strokeJoin = StrokeJoin.round;
  final w = s.width, h = s.height;
  final body = Path()
    ..moveTo(w * .14, h * .14)
    ..lineTo(w * .72, h * .14)
    ..lineTo(w * .86, h * .28)
    ..lineTo(w * .86, h * .86)
    ..lineTo(w * .14, h * .86)
    ..close();
  c.drawPath(body, p);
  c.drawRect(Rect.fromLTWH(w * .3, h * .14, w * .34, h * .26), p);
  c.drawRect(Rect.fromLTWH(w * .26, h * .56, w * .48, h * .3), p);
}

/// Draws the bin that removes an effect
void _drawBin(Canvas c, Size s, Color color) {
  final p = Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.2;
  final w = s.width;
  c.drawLine(Offset(w * .15, w * .25), Offset(w * .85, w * .25), p);
  c.drawLine(Offset(w * .4, w * .12), Offset(w * .6, w * .12), p);
  c.drawPath(
    Path()
      ..moveTo(w * .25, w * .3)
      ..lineTo(w * .3, w * .9)
      ..lineTo(w * .7, w * .9)
      ..lineTo(w * .75, w * .3),
    p,
  );
}

/// The bin at the head of an effect's card: a press takes the card away.
Widget _bin(CardActions actions, String name, List<String> params) => CardBin(
  () => actions.onCardRemove!(name, params),
  key: ValueKey('card-remove:$name'),
);

/// The bin at the head of a card, or of its code's cell in the Code tab: a press takes the card away.
class CardBin extends StatelessWidget {
  const CardBin(this.onTap, {super.key});
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Pressable(
    onTap: onTap,
    builder: (_, h) => Padding(
      padding: EdgeInsets.only(right: Shape.s(6)),
      child: glyph(
        Shape.z(12),
        (c, s) => _drawBin(c, s, h ? Grey.g95 : Grey.g56),
        h,
      ),
    ),
  );
}

/// The ≡ grip at the head of a card, or of its code's cell: dragging by it moves the effect up or down its stack.
class CardGrip extends StatelessWidget {
  const CardGrip({super.key});
  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: SystemMouseCursors.grab,
    child: SizedBox(
      width: Shape.z(16),
      height: Shape.z(16),
      child: CustomPaint(
        painter: Draw((c, s) => _drawGrip(c, s, Grey.g56), Grey.g56),
      ),
    ),
  );
}

class _CardHintBar extends StatelessWidget {
  const _CardHintBar({
    super.key,
    required this.hint,
    required this.hasControls,
  });
  final CardHint hint;
  final bool hasControls;

  @override
  Widget build(BuildContext context) {
    // Empty code card: match Motolii's Fill (+ Stroke) / Paths (+ Operator) full-width quiet bar.
    if (!hasControls && hint.actions.length == 1) {
      final a = hint.actions.first;
      return Padding(
        padding: EdgeInsets.fromLTRB(
          InspectorSkin.inset,
          Shape.s(2),
          InspectorSkin.inset,
          Shape.s(8),
        ),
        child: Pressable(
          onTap: a.run,
          builder: (_, hot) => Container(
            height: Shape.z(28),
            decoration: BoxDecoration(
              color: hot ? Grey.g15 : null,
              borderRadius: Shape.round(6),
              border: Border.all(
                color: hot ? Grey.g26 : Grey.g20,
                strokeAlign: BorderSide.strokeAlignInside,
              ),
            ),
            alignment: Alignment.center,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  a.label,
                  style: TextStyles.label(hot ? Grey.g95 : Grey.g76),
                ),
                SizedBox(width: Shape.s(4)),
                Text('↗', style: TextStyles.micro(hot ? Grey.g95 : Grey.g56)),
              ],
            ),
          ),
        ),
      );
    }

    // Caption-only guidance (e.g. Follow waiting for a Leader): one quiet line, zero chrome.
    if (hint.actions.isEmpty) {
      return Padding(
        padding: EdgeInsets.fromLTRB(
          InspectorSkin.inset,
          0,
          InspectorSkin.inset,
          Shape.s(6),
        ),
        child: Text(
          hint.message,
          style: TextStyles.micro(Grey.g56).copyWith(height: 1.35),
        ),
      );
    }

    // Card with sliders + quick-fix actions: quiet hairline footer with boxless inline links.
    return Container(
      margin: EdgeInsets.only(top: Shape.s(4)),
      padding: EdgeInsets.fromLTRB(
        InspectorSkin.inset,
        Shape.s(6),
        InspectorSkin.inset,
        Shape.s(7),
      ),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: Grey.g20)),
      ),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: Shape.s(10),
        runSpacing: Shape.s(4),
        children: [
          Text(
            hint.message,
            style: TextStyles.micro(Grey.g56).copyWith(height: 1.35),
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (i, a) in hint.actions.indexed) ...[
                if (i > 0)
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
                    child: Text('·', style: TextStyles.micro(Grey.g44)),
                  ),
                Pressable(
                  onTap: a.run,
                  builder: (_, hot) => Text(
                    a.label,
                    style:
                        TextStyles.micro(
                          i == 0
                              ? (hot ? Grey.g100 : WindowTokens.accentInk)
                              : (hot ? Grey.g100 : Grey.g76),
                        ).copyWith(
                          fontWeight: i == 0
                              ? FontWeight.w600
                              : FontWeight.w500,
                        ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

class _CardGuidePanel extends StatefulWidget {
  const _CardGuidePanel({
    super.key,
    required this.cardName,
    required this.guide,
    required this.floating,
    required this.onClose,
  });
  final String cardName;
  final CardGuide guide;
  final bool floating;
  final VoidCallback onClose;

  @override
  State<_CardGuidePanel> createState() => _CardGuidePanelState();
}

class _CardGuidePanelState extends State<_CardGuidePanel> {
  String? _translated;
  String? _error;
  bool _busy = false;
  bool _needsModel = false;
  bool _showTranslated = false;

  @override
  void initState() {
    super.initState();
    if (GuideTranslator.autoTranslate && widget.guide.onTranslate != null) {
      _translate();
    }
  }

  @override
  void didUpdateWidget(_CardGuidePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.guide.markdown != widget.guide.markdown) {
      _translated = null;
      _error = null;
      _needsModel = false;
      _showTranslated = false;
      if (GuideTranslator.autoTranslate && widget.guide.onTranslate != null) {
        _translate();
      }
    }
  }

  Future<void> _translate() async {
    final fn = widget.guide.onTranslate;
    if (fn == null || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _needsModel = false;
    });
    final res = await fn(GuideTranslator.targetLanguage());
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (res.text != null) {
        _translated = res.text;
        _showTranslated = true;
        GuideTranslator.autoTranslate = true;
      } else {
        _needsModel = res.needsModel;
        _error = res.error;
      }
    });
  }

  Future<void> _downloadAndTranslate() async {
    final dl = widget.guide.onDownloadModel;
    if (dl == null || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await dl(GuideTranslator.targetLanguage());
    if (!mounted) return;
    if (err != null) {
      setState(() {
        _busy = false;
        _error = err;
      });
      return;
    }
    setState(() {
      _busy = false;
      _needsModel = false;
    });
    await _translate();
  }

  /// Strips a leading `# <cardName>` heading that merely repeats the card's own title.
  String _trimTitleHeading(String md) {
    final trimmed = md.trimLeft();
    final firstNl = trimmed.indexOf('\n');
    final firstLine = firstNl < 0 ? trimmed : trimmed.substring(0, firstNl);
    if (firstLine.startsWith('# ')) {
      final h = firstLine.substring(2).trim().toLowerCase();
      if (h == widget.cardName.trim().toLowerCase() && firstNl >= 0) {
        return trimmed.substring(firstNl + 1).trimLeft();
      }
    }
    return trimmed;
  }

  @override
  Widget build(BuildContext context) {
    final guide = widget.guide;
    final targetLang = GuideTranslator.targetLanguage().toUpperCase();
    final sourceLang = guide.sourceLang.toUpperCase();
    final canTranslate = guide.onTranslate != null;
    final rawMarkdown = (_showTranslated && _translated != null)
        ? _translated!
        : guide.markdown;
    final activeMarkdown = _trimTitleHeading(rawMarkdown);
    final bodyStyle = TextStyles.label(Grey.g76)
        .copyWith(fontSize: TextStyles.px(11), height: 1.55);
    final codeStyle = TextStyles.micro(Grey.g91).copyWith(
      fontFamily: TextStyles.mono,
      fontSize: TextStyles.px(10),
      backgroundColor: Grey.g20,
    );
    final floating = widget.floating;
    final padX = Shape.s(12);
    return Container(
      margin: floating ? null : EdgeInsets.only(bottom: Shape.s(8)),
      decoration: BoxDecoration(
        color: floating ? (Grey.light ? Grey.g13 : Grey.g15) : Grey.g10,
        borderRadius: floating ? Shape.round(9) : null,
        border: floating
            ? Border.all(color: Grey.g100.withValues(alpha: 0.15), width: 0.5)
            : Border.symmetric(horizontal: BorderSide(color: Grey.g20)),
        boxShadow: floating ? WindowTokens.lift : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(padX, Shape.s(10), padX, Shape.s(4)),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    widget.cardName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyles.label(Grey.g95)
                        .copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
                if (canTranslate) ...[
                  SizedBox(width: Shape.s(8)),
                  Segmented(
                    subtle: true,
                    compact: true,
                    expand: false,
                    items: [sourceLang, _busy ? '…' : targetLang],
                    itemKeys: const [
                      ValueKey('card-guide-original'),
                      ValueKey('card-guide-translate'),
                    ],
                    index: _showTranslated ? 1 : 0,
                    onChanged: _busy
                        ? null
                        : (i) {
                            if (i == 0) {
                              setState(() {
                                _showTranslated = false;
                                GuideTranslator.autoTranslate = false;
                              });
                            } else if (_translated != null) {
                              setState(() {
                                _showTranslated = true;
                                GuideTranslator.autoTranslate = true;
                              });
                            } else {
                              _translate();
                            }
                          },
                  ),
                ],
              ],
            ),
          ),
          if (_needsModel && guide.onDownloadModel != null)
            Padding(
              padding: EdgeInsets.fromLTRB(padX, Shape.s(4), padX, Shape.s(4)),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Offline $sourceLang→$targetLang model not installed.',
                      style: TextStyles.micro(Grey.g63),
                    ),
                  ),
                  Chip(
                    key: const ValueKey('card-guide-download-model'),
                    label: 'Download',
                    look: ChipLook.action,
                    onTap: _busy ? null : _downloadAndTranslate,
                  ),
                ],
              ),
            )
          else if (_error != null)
            Padding(
              padding: EdgeInsets.fromLTRB(padX, Shape.s(4), padX, 0),
              child: Text(_error!, style: TextStyles.micro(Role.warning)),
            ),
          if (activeMarkdown.isNotEmpty)
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: Shape.z(240)),
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(
                  padX,
                  Shape.s(4),
                  padX,
                  Shape.s(10),
                ),
                child: MarkdownBody(
                  data: activeMarkdown,
                  softLineBreak: true,
                  styleSheet: MarkdownStyleSheet(
                    p: bodyStyle,
                    pPadding: EdgeInsets.only(bottom: Shape.s(4)),
                    strong: bodyStyle.copyWith(
                      color: Grey.g95,
                      fontWeight: FontWeight.w600,
                    ),
                    h1: TextStyles.label(Grey.g95).copyWith(
                      fontSize: TextStyles.px(12),
                      fontWeight: FontWeight.w600,
                      height: 1.4,
                    ),
                    h1Padding: EdgeInsets.only(
                      top: Shape.s(4),
                      bottom: Shape.s(4),
                    ),
                    h2: TextStyles.label(Grey.g95).copyWith(
                      fontSize: TextStyles.px(11),
                      fontWeight: FontWeight.w600,
                      height: 1.4,
                    ),
                    h2Padding: EdgeInsets.only(
                      top: Shape.s(8),
                      bottom: Shape.s(3),
                    ),
                    h3: TextStyles.label(Grey.g91).copyWith(
                      fontSize: TextStyles.px(11),
                      fontWeight: FontWeight.w600,
                    ),
                    h3Padding: EdgeInsets.only(
                      top: Shape.s(6),
                      bottom: Shape.s(2),
                    ),
                    listBullet: bodyStyle.copyWith(color: Grey.g56),
                    listIndent: Shape.s(14),
                    listBulletPadding: EdgeInsets.only(right: Shape.s(4)),
                    code: codeStyle,
                    codeblockPadding: EdgeInsets.all(Shape.s(7)),
                    codeblockDecoration: BoxDecoration(
                      color: Grey.g07,
                      borderRadius: Shape.round(4),
                    ),
                    blockSpacing: Shape.s(6),
                  ),
                ),
              ),
            ),
          if (guide.onTryExample != null)
            Pressable(
              key: const ValueKey('card-guide-try-example'),
              onTap: () {
                guide.onTryExample!();
                if (floating) widget.onClose();
              },
              builder: (_, hot) => Container(
                padding: EdgeInsets.symmetric(
                  horizontal: padX,
                  vertical: Shape.s(8),
                ),
                decoration: BoxDecoration(
                  color: hot ? Grey.g20 : null,
                  borderRadius: floating
                      ? BorderRadius.vertical(bottom: Shape.r(9))
                      : null,
                  border: Border(
                    top: BorderSide(
                      color: Grey.g100.withValues(alpha: 0.10),
                      width: 0.5,
                    ),
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        guide.exampleLabel ?? 'Try Example',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyles.micro(
                          hot ? Grey.g100 : WindowTokens.accentInk,
                        ).copyWith(fontWeight: FontWeight.w600),
                      ),
                    ),
                    Text(
                      '→',
                      style: TextStyles.micro(
                        hot ? Grey.g100 : WindowTokens.accentInk,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
