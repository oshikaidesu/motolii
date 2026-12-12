import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/agent_code_badge.dart';
import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/card_meta_row.dart';
import 'package:motolii/inspector/controls/inspector_disclosure.dart';
import 'package:motolii/inspector/controls/inspector_number_field.dart';
import 'package:motolii/inspector/controls/parameter_grid.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart'
    show Parameter;
import 'package:motolii/inspector/effect_drag_ghost.dart';
import 'package:motolii/inspector/host_cards.dart';
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart'
    show KeyframeState, LayerKind;
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/rows/section.dart';
import 'package:motolii/inspector/signal_pipes.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/overlays/action_hints.dart'
    show ActionHint, ActionHintWidgetExt;
import 'package:motolii/widgets/painting/app_glyphs.dart' show AppGlyphs;
import 'package:motolii/widgets/overlays/context_menu.dart'
    show ContextMenu, ContextMenuItem, ContextMenuState;
import 'package:motolii/widgets/primitives/controls.dart'
    show Chip, ChipLook, Pressable;
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/widgets/overlays/more_menu.dart';
import 'package:motolii/widgets/overlays/tip.dart' show Tip;
import 'package:motolii/widgets/painting/paint_helpers.dart';
import 'package:motolii/widgets/painting/timeline_painters.dart'
    show TimelineGlyphs;
import 'package:motolii/widgets/gestures/two_finger_gestures.dart'
    show pressingDevices;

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
        adv = doc.flags['$k.adv'] ?? false;
    final host = hostCards[card.name];
    final at = doc.layer.movable.indexOf(card.name);
    // Built-in host cards scrub freely past display slider ends while still honoring hard valid bounds (e.g. Opacity 0..100%).
    final defaultPast = host != null || at < 0;
    final past = doc.flags['$k.past'] ?? defaultPast;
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
    if (temp == null && _savingTemp) _savingTemp = false;
    if (!canInlineGuide && _guideOpen) _guideOpen = false;
    // A card the window draws itself shows its picture first; its values the picture does not hold stay blocks.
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
    // Effects can be dragged up or down their stack (`at >= 0`).
    final bypassed = at >= 0 && doc.layer.cardsOff.contains(card.name);
    final rawSignals = doc.strings[InspectorKey.value('signals')] ?? '';
    final cardProps = <String, Parameter>{
      for (final p in card.params) ...{
        p.id: p,
        for (final vid in paramDefaults(p).keys)
          ?InspectorKey.stripValue(vid): p,
      },
    };
    final cardSignals = [
      for (final line in parseSignalLines(rawSignals))
        if (line.pipe != null && cardProps.containsKey(line.pipe!.prop)) line,
    ];
    // On a Group layer, modulator pipes with amt= live inside the Group card itself.
    final footerSignals = [
      for (final line in cardSignals)
        if (!(doc.kind == LayerKind.group && isGroupModPipe(line.pipe!))) line,
    ];
    final hasSignals = cardSignals.isNotEmpty;
    final hasActiveSignals = cardSignals.any((l) => !l.pipe!.muted);
    final signalLayers = hasSignals
        ? (doc.actions.layerChoices?.call() ?? const <MacroLayerChoice>[])
        : const <MacroLayerChoice>[];
    final signalLayerIds = {for (final l in signalLayers) l.id};
    final hasBrokenSignals = cardSignals.any(
      (l) => l.pipe!.isBroken(signalLayerIds),
    );
    final isPinned = doc.actions.isCardPinned?.call(card.name) ?? false;
    final onTogglePin = doc.actions.onToggleCardPin;
    final pinnedSource = doc.actions.pinnedSource;
    final sect = Section(
      title: card.name,
      tone: card.tone,
      surface: customContent?.surface,
      leading: doc.actions.cardPreview?.call(card.name, paramIds),
      bypassed: bypassed,
      trailing:
          !hasSignals &&
              onTogglePin == null &&
              pinnedSource == null &&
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
                if (pinnedSource != null)
                  Padding(
                    padding: EdgeInsets.only(right: Shape.s(6)),
                    child: Chip(
                      key: ValueKey(
                        'card-pinned-source:${pinnedSource.layerId}:${card.name}',
                      ),
                      label: pinnedSource.name,
                      dot: pinnedSource.color,
                      look: ChipLook(
                        height: 17,
                        padX: 5,
                        radius: 4,
                        fill: Grey.g15,
                        hoverFill: Grey.g20,
                        ink: Grey.g76,
                        hoverInk: Grey.g100,
                        edge: Grey.g26,
                        hoverEdge: Grey.g38,
                        text: (c) =>
                            TextStyles.micro(c)
                                .copyWith(fontSize: TextStyles.px(9.5)),
                      ),
                      onTap: doc.actions.onSelectLayer == null
                          ? null
                          : () => doc.actions.onSelectLayer!(
                              pinnedSource.layerId,
                            ),
                    ),
                  ),
                if (onTogglePin != null)
                  Padding(
                    padding: EdgeInsets.only(right: Shape.s(2)),
                    child: Pressable(
                      key: ValueKey('card-pin:${card.name}'),
                      tip: isPinned
                          ? 'Unpin ${card.name} from top'
                          : 'Pin ${card.name} to top (stays visible across layers)',
                      onTap: () => onTogglePin(card.name),
                      builder: (_, h) => SizedBox(
                        width: Shape.z(20),
                        height: Shape.z(20),
                        child: Center(
                          child: Glyph(
                            AppGlyphs.pin,
                            size: 12,
                            color: isPinned
                                ? Accent.ink
                                : (h ? Grey.g95 : Grey.g44),
                            fade: !isPinned,
                          ),
                        ),
                      ),
                    ),
                  ),
                if (hasSignals)
                  Padding(
                    padding: EdgeInsets.only(right: Shape.s(6)),
                    child: Pressable(
                      tip: hasBrokenSignals
                          ? 'Broken signal reference in ${card.name}'
                          : '${cardSignals.length} signal pipe${cardSignals.length > 1 ? 's' : ''}',
                      builder: (_, _) => Container(
                        key: ValueKey('card-signal-dot:${card.name}'),
                        width: Shape.z(5),
                        height: Shape.z(5),
                        decoration: BoxDecoration(
                          color: hasBrokenSignals
                              ? DarkGrey.transparent
                              : (hasActiveSignals
                                    ? WindowTokens.accent
                                    : DarkGrey.transparent),
                          border: hasBrokenSignals
                              ? Border.all(color: Role.warning, width: 1.2)
                              : (!hasActiveSignals
                                    ? Border.all(color: Grey.g56, width: 1)
                                    : null),
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                  ),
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
                // On effect cards (where slider range defaults locked), show the unlock icon when overridden.
                if (past && !defaultPast)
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
                  CardMore(
                    name: card.name,
                    items: [
                      (
                        'past',
                        past ? 'Stop at Range Ends' : 'Go Past Range Ends',
                        () => doc.flag('$k.past', !past),
                      ),
                      if (doc.actions.onCardReset case final reset?)
                        (
                          'reset',
                          'Reset to Defaults',
                          () => reset([for (final p in card.params) p.id]),
                        ),
                      if (doc.actions.onCardCopy case final copy?)
                        (
                          'copy',
                          'Copy',
                          () => copy([for (final p in card.params) p.id]),
                        ),
                      if (doc.actions.onCardPaste case final paste?)
                        ('paste', 'Paste', paste),
                      if (doc.actions.onCardHide case final hide?
                          when doc.actions.canHideCard?.call(card.name) ??
                              false)
                        (
                          'hide',
                          'Reset & Hide Card',
                          () => hide(card.name, [
                            for (final p in card.params) p.id,
                          ]),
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
              ListenableBuilder(
                listenable: Listenable.merge([
                  for (final p in items) ...[
                    doc.watch(InspectorKey.value(p.id)),
                    doc.watch(InspectorKey.keyed(InspectorKey.value(p.id))),
                  ],
                ]),
                builder: (_, _) {
                  final hasActive = items.any((p) {
                    final vid = InspectorKey.value(p.id);
                    if ((doc.keys[vid] ?? KeyframeState.off) !=
                        KeyframeState.off) {
                      return true;
                    }
                    final cur = doc.get(vid);
                    return cur != null && (cur - p.def).abs() > 1e-4;
                  });
                  return InspectorFold(
                    triggerKey: gi == 0
                        ? null
                        : ValueKey('card-fold:${card.name}:$label'),
                    label: label,
                    active: hasActive,
                    open: gi == 0
                        ? adv
                        : (doc.flags['$k.fold.$label'] ?? false),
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
                  );
                },
              ),
          ];
        }(),
        if (footerSignals.isNotEmpty)
          _CardSignalFooter(
            key: ValueKey('card-signals:${card.name}'),
            rawSignals: rawSignals,
            lines: footerSignals,
            paramsById: cardProps,
            layers: signalLayers,
            doc: doc,
          ),
      ],
    );
    final shown = PastRange(
      flag: '$k.past',
      defaultOn: defaultPast,
      child: sect,
    );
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
    tip: 'Remove',
    tactile: true,
    onTap: onTap,
    builder: (_, h) => SizedBox(
      width: Shape.z(20),
      height: Shape.z(20),
      child: Center(
        child: glyph(
          Shape.z(12),
          (c, s) => _drawBin(c, s, h ? Grey.g95 : Grey.g56),
          h,
        ),
      ),
    ),
  );
}

/// The ≡ grip at the head of a card, or of its code's cell: dragging by it moves the effect up or down its stack.
class CardGrip extends StatelessWidget {
  const CardGrip({super.key});
  @override
  Widget build(BuildContext context) => Tip(
    'Reorder',
    child: MouseRegion(
      cursor: SystemMouseCursors.grab,
      child: SizedBox(
        width: Shape.z(20),
        height: Shape.z(20),
        child: Center(
          child: SizedBox(
            width: Shape.z(14),
            height: Shape.z(14),
            child: CustomPaint(
              painter: Draw((c, s) => _drawGrip(c, s, Grey.g56), Grey.g56),
            ),
          ),
        ),
      ),
    ),
  ).withHints(const [ActionHint.drag('reorder')]);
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

/// Quiet 1-line hairline signal summary at the bottom of a card when 1+ pipes target its parameters.
/// Click toggles `!` mute (or opens Fix for broken layer refs); horizontal drag scrubs amplitude live; right-click edits/removes.
class _CardSignalFooter extends StatefulWidget {
  const _CardSignalFooter({
    super.key,
    required this.rawSignals,
    required this.lines,
    required this.paramsById,
    required this.layers,
    required this.doc,
  });

  final String rawSignals;
  final List<SignalLine> lines;
  final Map<String, Parameter> paramsById;
  final List<MacroLayerChoice> layers;
  final InspectorValues doc;

  @override
  State<_CardSignalFooter> createState() => _CardSignalFooterState();
}

class _CardSignalFooterState extends State<_CardSignalFooter> {
  final _menu = GlobalKey<ContextMenuState>();
  String? _draft;
  int? _draggingLine;
  double _dragHi = 0;

  void _commit(String next) {
    widget.doc.actions.onPreviewSignals?.call(null);
    widget.doc.str(InspectorKey.value('signals'), next);
  }

  void _openLineMenu(Offset at, SignalLine line, Map<int, String> layerNames) {
    final pipe = line.pipe!;
    final raw = widget.rawSignals;
    final preview = widget.doc.actions.onPreviewSignals;
    final existingIds = layerNames.keys.toSet();
    final broken = pipe.isBroken(existingIds);

    ContextMenuItem item(
      String id,
      String label,
      String candidate,
      VoidCallback run,
    ) => ContextMenuItem(
      label,
      run,
      id: id,
      onHover: preview == null ? null : (on) => preview(on ? candidate : null),
    );

    final items = <ContextMenuItem>[];
    if (broken && widget.layers.isNotEmpty) {
      final brokenId = pipe.refLayerId!;
      for (final other in widget.layers.take(4)) {
        final repaired = repairSignalLayerRef(raw, brokenId, other.id);
        items.add(
          item(
            'footer-fix-${line.index}-${other.id}',
            'Fix missing ref → ${other.name}',
            repaired,
            () => _commit(repaired),
          ),
        );
      }
      items.add(const ContextMenuItem.rule());
    }
    final toggled = updateSignalLine(
      raw,
      line.index,
      pipe.copyWith(muted: !pipe.muted),
    );
    items.add(
      item(
        'footer-mute-${line.index}',
        pipe.muted ? 'Unmute' : 'Mute (!)',
        toggled,
        () => _commit(toggled),
      ),
    );
    if (pipe.isNumeric) {
      final nextOp = nextSignalOp(pipe.op);
      final cycled = updateSignalLine(
        raw,
        line.index,
        pipe.copyWith(op: nextOp),
      );
      items.add(
        item(
          'footer-op-${line.index}',
          'Mode: ${pipe.op} → $nextOp',
          cycled,
          () => _commit(cycled),
        ),
      );
    }
    final removed = updateSignalLine(raw, line.index, null);
    items.add(
      item(
        'footer-del-${line.index}',
        'Remove signal',
        removed,
        () => _commit(removed),
      ),
    );
    _menu.currentState?.show(at, items, onClose: () => preview?.call(null));
  }

  @override
  Widget build(BuildContext context) {
    final layerNames = {for (final l in widget.layers) l.id: l.name};
    final existingIds = layerNames.keys.toSet();
    return ContextMenu(
      key: _menu,
      child: Container(
        margin: EdgeInsets.only(top: Shape.s(4)),
        padding: EdgeInsets.fromLTRB(
          InspectorSkin.inset,
          Shape.s(5),
          InspectorSkin.inset,
          Shape.s(6),
        ),
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: Grey.g20)),
        ),
        child: Wrap(
          spacing: Shape.s(8),
          runSpacing: Shape.s(3),
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final line in widget.lines)
              _buildChip(line, layerNames, existingIds),
          ],
        ),
      ),
    );
  }

  Widget _buildChip(
    SignalLine line,
    Map<int, String> layerNames,
    Set<int> existingIds,
  ) {
    final pipe = line.pipe!;
    final param = widget.paramsById[pipe.prop];
    final propLabel = param?.label ?? pipe.prop;
    final broken = pipe.isBroken(existingIds);
    final isDragging = _draggingLine == line.index;
    final shownHi = isDragging ? _dragHi : pipe.hi;
    final src = pipe.shortSource(layerNames);
    final range =
        '${pipe.formatNumber(pipe.lo)}..${pipe.formatNumber(shownHi)}';
    final label = broken
        ? '⚠ $propLabel · $src (Fix)'
        : '${pipe.muted ? '!' : ''}$propLabel ${pipe.op}$src $range';

    return Listener(
      onPointerDown: (e) {
        if (e.buttons == kSecondaryButton) {
          final box = _menu.currentContext?.findRenderObject() as RenderBox?;
          final local = box?.globalToLocal(e.position) ?? Offset.zero;
          _openLineMenu(local, line, layerNames);
        }
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        supportedDevices: pressingDevices,
        onTap: () {
          if (broken) {
            _openLineMenu(Offset(Shape.s(8), Shape.s(18)), line, layerNames);
            return;
          }
          _commit(
            updateSignalLine(
              widget.rawSignals,
              line.index,
              pipe.copyWith(muted: !pipe.muted),
            ),
          );
        },
        onHorizontalDragStart: !pipe.isNumeric || broken
            ? null
            : (_) {
                setState(() {
                  _draggingLine = line.index;
                  _dragHi = pipe.hi;
                  _draft = widget.rawSignals;
                });
              },
        onHorizontalDragUpdate: !pipe.isNumeric || broken
            ? null
            : (d) {
                final step = param?.perPx ?? 0.5;
                final nextHi = _dragHi + d.delta.dx * step;
                final rounded = ((nextHi * 100).roundToDouble() / 100) + 0;
                final nextText = updateSignalLine(
                  widget.rawSignals,
                  line.index,
                  pipe.copyWith(hi: rounded),
                );
                setState(() {
                  _dragHi = rounded;
                  _draft = nextText;
                });
                widget.doc.actions.onPreviewSignals?.call(nextText);
              },
        onHorizontalDragEnd: !pipe.isNumeric || broken
            ? null
            : (_) {
                final done = _draft;
                setState(() {
                  _draggingLine = null;
                  _draft = null;
                });
                if (done != null && done != widget.rawSignals) {
                  _commit(done);
                } else {
                  widget.doc.actions.onPreviewSignals?.call(null);
                }
              },
        onHorizontalDragCancel: !pipe.isNumeric || broken
            ? null
            : () {
                setState(() {
                  _draggingLine = null;
                  _draft = null;
                });
                widget.doc.actions.onPreviewSignals?.call(null);
              },
        child:
            Pressable(
              cursor: pipe.isNumeric && !broken
                  ? SystemMouseCursors.resizeLeftRight
                  : SystemMouseCursors.click,
              tip: broken ? 'Referenced layer missing' : label,
              builder: (_, hot) => Text(
                label,
                key: ValueKey('card-signal-chip:${pipe.prop}:${line.index}'),
                style:
                    TextStyles.micro(
                      broken
                          ? Role.warning
                          : pipe.muted
                          ? (hot ? Grey.g76 : Grey.g44)
                          : (hot ? Grey.g95 : WindowTokens.accentInk),
                    ).copyWith(
                      decoration: pipe.muted
                          ? TextDecoration.lineThrough
                          : null,
                      fontWeight: broken || isDragging ? FontWeight.w600 : null,
                    ),
              ),
            ).withHints(
              broken
                  ? const [ActionHint.lmb('menu'), ActionHint.rmb('menu')]
                  : [
                      const ActionHint.lmb('mute'),
                      if (pipe.isNumeric) const ActionHint.drag('scrub'),
                      const ActionHint.rmb('menu'),
                    ],
            ),
      ),
    );
  }
}
