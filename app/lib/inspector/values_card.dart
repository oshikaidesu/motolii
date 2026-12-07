import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/agent_code_badge.dart';
import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/card_meta_row.dart';
import 'package:motolii/inspector/card_words.dart';
import 'package:motolii/inspector/controls/inspector_disclosure.dart';
import 'package:motolii/inspector/controls/inspector_number_field.dart';
import 'package:motolii/inspector/controls/parameter_grid.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart'
    show Parameter;
import 'package:motolii/inspector/controls/signal_pipe_parser.dart';
import 'package:motolii/inspector/effect_drag_ghost.dart';
import 'package:motolii/inspector/host_cards.dart';
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/rows/section.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/app_glyphs.dart' show AppGlyphs;
import 'package:motolii/widgets/controls.dart' show Pressable;
import 'package:motolii/widgets/glyphs.dart' show Glyph;
import 'package:motolii/widgets/media.dart' show Draw, glyph;
import 'package:motolii/widgets/more_menu.dart';
import 'package:motolii/widgets/path_morph_shapes.dart'
    show PathMorphBadge, PathMorphShape;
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
  bool _guideOpen = false;

  @override
  Widget build(BuildContext context) {
    final card = widget.card;
    final x = InspectorScope.of(context),
        doc = x.doc,
        k = 'v.${card.name}',
        adv = doc.flags['$k.adv'] ?? false,
        past = doc.flags['$k.past'] ?? false;
    final paramIds = [for (final p in card.params) p.id];
    final temp = doc.actions.cardTemporary?.call(card.name, paramIds);
    final editCode = doc.actions.cardEdit?.call(card.name, paramIds);
    final guide = doc.actions.cardGuide?.call(card.name, paramIds);
    final guideView = doc.actions.cardGuideView;
    final canInlineGuide = guide != null && guideView != null;
    final openGuide = doc.actions.cardOpenGuide?.call(card.name, paramIds);
    final hint = doc.actions.cardHint?.call(card.name, paramIds);
    final ioSummary =
        doc.actions.cardIoSummary?.call(card.name, paramIds) ?? '';
    // Tactile 1-line visual patch strip shown only when this card owns active
    // signals, Temporal memory, or a Field Bus deposit (0px at rest).
    final rawSig = doc.strings[InspectorKey.value('signals')] ?? '';
    final cardPipes = [
      for (final p in parseSignalPipes(rawSig))
        if (paramIds.contains(p.prop)) p,
    ];
    final depField = card.name == 'Field Bus'
        ? (doc.strings[InspectorKey.value('deposit_field')] ?? '')
        : '';
    final depHide =
        card.name == 'Field Bus' &&
        (doc.get(InspectorKey.value('deposit_hide')) ?? 0) > 0.5;
    final tmpMode = card.name == 'Temporal'
        ? () {
            final idx = (doc.get(InspectorKey.value('temporal_mode')) ?? 0)
                .round();
            const modes = ['', 'Feedback', 'Slitscan', 'Datamosh'];
            return (idx >= 0 && idx < modes.length) ? modes[idx] : '';
          }()
        : '';
    final cleanDepField = depField == '—' ? '' : depField;
    final hasFlow =
        cardPipes.isNotEmpty || cleanDepField.isNotEmpty || tmpMode.isNotEmpty;
    final flowLayerNames = <int, String>{
      for (final c in doc.actions.layerChoices?.call() ?? const [])
        c.id: c.name,
    };
    if (temp == null && _savingTemp) _savingTemp = false;
    if (!canInlineGuide && _guideOpen) _guideOpen = false;
    // A card the window draws itself shows its picture first; its values the picture does not hold stay blocks.
    final host = hostCards[card.name];
    final customContent = host != null
        ? null
        : doc.actions.cardCustomContent?.call(context, card);
    final hostDrawn = host?.drawn ?? const <String>{};
    // Custom card `hide` tucks params into a collapsible `Parameters` fold instead of
    // removing them completely, so keyframes and Macro plugs stay reachable.
    final customHidden = customContent?.hiddenParamIds ?? const <String>{};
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
    final bypassed = at >= 0 && doc.layer.cardsOff.contains(card.name);
    final sect = Section(
      title: card.name,
      tone: card.tone,
      surface: customContent?.surface,
      leading: doc.actions.cardPreview?.call(card.name, paramIds),
      collapsedSummary: hasFlow
          ? Padding(
              padding: EdgeInsets.fromLTRB(
                InspectorSkin.inset,
                0,
                InspectorSkin.inset,
                Shape.s(5),
              ),
              child: _CardFlowStrip(
                key: ValueKey('card-flow:${card.name}'),
                pipes: cardPipes,
                layerNames: flowLayerNames,
                temporalMode: tmpMode,
                depositField: cleanDepField,
                depositHide: depHide,
              ),
            )
          : null,
      bypassed: bypassed,
      trailing:
          temp == null &&
              editCode == null &&
              !canInlineGuide &&
              openGuide == null &&
              (at < 0 || doc.actions.onCardMove == null) &&
              doc.actions.onCardReset == null &&
              doc.actions.onCardCopy == null
          ? null
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (canInlineGuide || openGuide != null)
                  Pressable(
                    key: ValueKey('card-guide:${card.name}'),
                    tip: canInlineGuide
                        ? (_guideOpen ? 'Hide Guide' : 'Show Guide')
                        : 'Open Guide in Code',
                    onTap: canInlineGuide
                        ? () => setState(() => _guideOpen = !_guideOpen)
                        : openGuide!,
                    builder: (_, h) => Padding(
                      padding: EdgeInsets.only(right: Shape.s(6)),
                      child: Glyph(
                        AppGlyphs.guideBook,
                        size: 13,
                        color: _guideOpen || h ? Grey.g95 : Grey.g56,
                        fade: true,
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
                if (temp != null)
                  AgentCodeHeaderControls(
                    cardName: card.name,
                    temp: temp,
                    saving: _savingTemp,
                    onToggleSave: () =>
                        setState(() => _savingTemp = !_savingTemp),
                  ),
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
                        'card-${bypassed ? 'show' : 'hide'}:${card.name}',
                      ),
                      tip: bypassed ? 'Enable Effect' : 'Bypass Effect',
                      onTap: () => doc.actions.onCardEye!(card.name),
                      builder: (_, h) => Padding(
                        padding: EdgeInsets.only(right: Shape.s(6)),
                        child: Glyph(
                          bypassed ? TimelineGlyphs.eyeOff : TimelineGlyphs.eye,
                          size: 12,
                          color: h
                              ? Grey.g95
                              : (bypassed ? Grey.g76 : Grey.g56),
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
                      if (openGuide != null)
                        ('info', 'Open Guide', openGuide)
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
                      if (customContent?.onSavePreset case final saveCustom?
                          when doc.actions.onCardSave == null)
                        ('vism_preset', 'Save as Preset', saveCustom),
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
          AgentCodeSaveForm(
            temp: temp,
            onDismiss: () => setState(() => _savingTemp = false),
          ),
        CardMetaRow(
          card.name,
          meta: doc.actions.cardMeta?.call(card.name),
          tagsListenable: doc.actions.cardTagsListenable,
          ownTags: doc.actions.cardOwnTags,
          onSetTags: doc.actions.onSetCardTags,
          completeTags: doc.actions.completeCardTags,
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
        if (_guideOpen && canInlineGuide)
          Container(
            key: ValueKey('card-guide-panel:${card.name}'),
            margin: EdgeInsets.fromLTRB(
              InspectorSkin.inset,
              Shape.s(2),
              InspectorSkin.inset,
              Shape.s(6),
            ),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: Grey.g20)),
            ),
            child: guideView(
              card.name,
              guide,
              onOpenInCode: openGuide == null
                  ? null
                  : () {
                      setState(() => _guideOpen = false);
                      openGuide();
                    },
            ),
          ),
        if (hint != null && hint.actions.isEmpty)
          _CardHintBar(
            key: ValueKey('card-hint:${card.name}'),
            hint: hint,
            hasControls:
                heroes.isNotEmpty || host != null || customContent != null,
          ),
        ?host?.body(card),
        if (customContent != null) customContent.body,
        if (heroes.isNotEmpty) ParameterGrid(heroes),
        if (hint != null && hint.actions.isNotEmpty)
          _CardHintBar(
            key: ValueKey('card-hint:${card.name}'),
            hint: hint,
            hasControls:
                heroes.isNotEmpty || host != null || customContent != null,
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

/// Compact non-verbal patch strip shown under card headers only when signals,
/// temporal memory, or Field Bus routing are active.
class _CardFlowStrip extends StatelessWidget {
  const _CardFlowStrip({
    super.key,
    required this.pipes,
    required this.layerNames,
    required this.temporalMode,
    required this.depositField,
    required this.depositHide,
  });

  final List<SignalPipeSpec> pipes;
  final Map<int, String> layerNames;
  final String temporalMode;
  final String depositField;
  final bool depositHide;

  @override
  Widget build(BuildContext context) {
    final items = <Widget>[];
    for (final p in pipes.take(3)) {
      final token = p.pillLabel(layerNames: layerNames);
      items.add(
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            PathMorphBadge(
              shape: p.badgeShape,
              color: p.muted ? Grey.g56 : Accent.ink,
              size: 8.5,
              active: !p.muted,
              hollow: p.muted,
            ),
            SizedBox(width: Shape.s(3.5)),
            Text(token, style: TextStyles.micro(p.muted ? Grey.g56 : Grey.g76)),
          ],
        ),
      );
    }
    if (pipes.length > 3) {
      items.add(
        Text('+${pipes.length - 3}', style: TextStyles.micro(Grey.g63)),
      );
    }
    if (temporalMode.isNotEmpty) {
      items.add(
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            PathMorphBadge(
              shape: PathMorphShape.squircle,
              color: Accent.ink,
              size: 8.5,
            ),
            SizedBox(width: Shape.s(4)),
            Text(temporalMode, style: TextStyles.micro(Grey.g76)),
          ],
        ),
      );
    }
    if (depositField.isNotEmpty) {
      items.add(
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            PathMorphBadge(
              shape: PathMorphShape.wavyBus,
              color: Accent.ink,
              size: 10,
            ),
            SizedBox(width: Shape.s(4)),
            Text(depositField, style: TextStyles.micro(Grey.g76)),
            if (depositHide) ...[
              SizedBox(width: Shape.s(5)),
              Glyph(TimelineGlyphs.eyeOff, size: 11, color: Grey.g63),
            ],
          ],
        ),
      );
    }
    return Wrap(
      spacing: Shape.s(8),
      runSpacing: Shape.s(3),
      crossAxisAlignment: WrapCrossAlignment.center,
      children: items,
    );
  }
}
