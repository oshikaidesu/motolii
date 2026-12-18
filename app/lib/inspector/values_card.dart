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
import 'package:motolii/inspector/values_card_chrome.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/overlays/action_hints.dart'
    show ActionHint, ActionHintWidgetExt;
import 'package:motolii/widgets/overlays/more_menu.dart';
import 'package:motolii/widgets/overlays/tip.dart' show Tip;
import 'package:motolii/widgets/painting/app_glyphs.dart' show AppGlyphs;
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/widgets/painting/paint_helpers.dart';
import 'package:motolii/widgets/painting/timeline_painters.dart'
    show TimelineGlyphs;
import 'package:motolii/widgets/primitives/controls.dart'
    show Chip, ChipLook, Pressable;

typedef _CardSignalSummary = ({
  String rawSignals,
  Map<String, Parameter> cardProps,
  List<SignalLine> cardSignals,
  List<SignalLine> footerSignals,
  List<MacroLayerChoice> signalLayers,
  bool hasSignals,
  bool hasActiveSignals,
  bool hasBrokenSignals,
});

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

  _CardSignalSummary _resolveSignals(
    InspectorValues doc,
    CardDeclaration card,
  ) {
    final rawSignals = doc.strings[InspectorKey.value('signals')] ?? '';
    final cardProps = <String, Parameter>{
      for (final p in card.params) ...{
        p.id: p,
        for (final vid in paramDefaults(p).keys)
          ?InspectorKey.stripValue(vid): p,
      },
    };
    Parameter? paramForProp(String prop) {
      if (cardProps[prop] case final p?) return p;
      if (prop.endsWith('.x') || prop.endsWith('.y')) {
        return cardProps[prop.substring(0, prop.length - 2)];
      }
      return null;
    }

    final cardSignals = <SignalLine>[];
    for (final line in parseSignalLines(rawSignals)) {
      final pipe = line.pipe;
      if (pipe == null) continue;
      if (paramForProp(pipe.prop) case final p?) {
        cardProps.putIfAbsent(pipe.prop, () => p);
        cardSignals.add(line);
      }
    }
    // On a Group layer, modulator pipes with amt= live inside the Group card itself.
    final footerSignals = [
      for (final line in cardSignals)
        if (!(doc.kind == LayerKind.group && isGroupModPipe(line.pipe!))) line,
    ];
    final hasSignals = cardSignals.isNotEmpty;
    final signalLayers = hasSignals
        ? (doc.actions.layerChoices?.call() ?? const <MacroLayerChoice>[])
        : const <MacroLayerChoice>[];
    final signalLayerIds = {for (final l in signalLayers) l.id};
    return (
      rawSignals: rawSignals,
      cardProps: cardProps,
      cardSignals: cardSignals,
      footerSignals: footerSignals,
      signalLayers: signalLayers,
      hasSignals: hasSignals,
      hasActiveSignals: cardSignals.any((l) => !l.pipe!.muted),
      hasBrokenSignals: cardSignals.any(
        (l) => l.pipe!.isBroken(signalLayerIds),
      ),
    );
  }

  List<Widget> _buildPinAndStatusIcons(
    InspectorValues doc,
    CardDeclaration card,
    _CardSignalSummary sig, {
    required bool cardHovered,
  }) {
    final isPinned = doc.actions.isCardPinned?.call(card.name) ?? false;
    final onTogglePin = doc.actions.onToggleCardPin;
    final pinnedSource = doc.actions.pinnedSource;
    return [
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
                  TextStyles.micro(c).copyWith(fontSize: TextStyles.px(9.5)),
            ),
            onTap: doc.actions.onSelectLayer == null
                ? null
                : () => doc.actions.onSelectLayer!(pinnedSource.layerId),
          ),
        ),
      if (onTogglePin != null)
        _HoverReveal(
          visible: isPinned || cardHovered,
          child: Padding(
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
                    color: isPinned ? Accent.ink : (h ? Grey.g95 : Grey.g44),
                    fade: !isPinned,
                  ),
                ),
              ),
            ),
          ),
        ),
      if (sig.hasSignals)
        Padding(
          padding: EdgeInsets.only(right: Shape.s(6)),
          child: Pressable(
            tip: sig.hasBrokenSignals
                ? 'Broken signal reference in ${card.name}'
                : '${sig.cardSignals.length} signal pipe${sig.cardSignals.length > 1 ? 's' : ''}',
            builder: (_, _) => Container(
              key: ValueKey('card-signal-dot:${card.name}'),
              width: Shape.z(5),
              height: Shape.z(5),
              decoration: BoxDecoration(
                color: sig.hasBrokenSignals
                    ? DarkGrey.transparent
                    : (sig.hasActiveSignals
                          ? WindowTokens.accent
                          : DarkGrey.transparent),
                border: sig.hasBrokenSignals
                    ? Border.all(color: Role.warning, width: 1.2)
                    : (!sig.hasActiveSignals
                          ? Border.all(color: Grey.g56, width: 1)
                          : null),
                shape: BoxShape.circle,
              ),
            ),
          ),
        ),
    ];
  }

  Widget _buildBuiltinMoreMenu(
    InspectorValues doc,
    CardDeclaration card,
    List<String> paramIds,
    String flagKey,
    bool past,
  ) => CardMore(
    name: card.name,
    items: [
      (
        'past',
        past ? 'Stop at Range Ends' : 'Go Past Range Ends',
        () => doc.flag('$flagKey.past', !past),
      ),
      if (doc.actions.onCardReset case final reset?)
        ('reset', 'Reset to Defaults', () => reset(paramIds)),
      if (doc.actions.onCardCopy case final copy?)
        ('copy', 'Copy', () => copy(paramIds)),
      if (doc.actions.onCardPaste case final paste?) ('paste', 'Paste', paste),
      if (doc.actions.onCardHide case final hide?
          when doc.actions.canHideCard?.call(card.name) ?? false)
        ('hide', 'Reset & Hide Card', () => hide(card.name, paramIds)),
    ],
  );

  List<Widget> _buildEffectTrailingControls({
    required InspectorValues doc,
    required CardDeclaration card,
    required List<String> paramIds,
    required String flagKey,
    required bool past,
    required bool bypassed,
    required VoidCallback? openGuide,
    required CardCustomContent? customContent,
    required bool cardHovered,
  }) => [
    if (doc.actions.onCardEye != null)
      _HoverReveal(
        visible: bypassed || cardHovered,
        child: Pressable(
          key: ValueKey('card-${bypassed ? 'show' : 'hide'}:${card.name}'),
          tip: bypassed ? 'Enable Effect' : 'Bypass Effect',
          onTap: () => doc.actions.onCardEye!(card.name),
          builder: (_, h) => Padding(
            padding: EdgeInsets.only(right: Shape.s(6)),
            child: Glyph(
              bypassed ? TimelineGlyphs.eyeOff : TimelineGlyphs.eye,
              size: 12,
              color: h ? Grey.g95 : (bypassed ? Grey.g76 : Grey.g56),
              fade: true,
            ),
          ),
        ),
      ),
    _HoverReveal(
      visible: cardHovered,
      child: CardMore(
        name: card.name,
        items: [
          (
            'past',
            past ? 'Stop at Range Ends' : 'Go Past Range Ends',
            () => doc.flag('$flagKey.past', !past),
          ),
          if (openGuide != null)
            ('info', 'Open Guide', openGuide)
          else if (doc.actions.onCardInfo case final info?)
            ('info', 'Effect Info', () => info(card.name)),
          if (doc.actions.onCardReset case final reset?)
            ('reset', 'Reset to Defaults', () => reset(paramIds)),
          if (doc.actions.onCardDuplicate case final duplicate?)
            ('duplicate', 'Duplicate', () => duplicate(card.name)),
          if (doc.actions.onCardCopy case final copy?)
            ('copy', 'Copy Effect', () => copy(paramIds)),
          if (doc.actions.onCardPaste case final paste?)
            ('paste', 'Paste Effect Values', paste),
          if (customContent?.onSavePreset case final saveCustom?
              when doc.actions.onCardSave == null)
            ('vism_preset', 'Save as Preset', saveCustom),
          if (doc.actions.onCardSave case final save?)
            ('save', 'Save as Preset', () => save(card.name, paramIds)),
        ],
      ),
    ),
    if (doc.actions.onCardRemove != null)
      _HoverReveal(
        visible: cardHovered,
        child: _bin(doc.actions, card.name, paramIds),
      ),
  ];

  Widget? _buildTrailing({
    required InspectorValues doc,
    required CardDeclaration card,
    required List<String> paramIds,
    required String flagKey,
    required int at,
    required bool past,
    required bool defaultPast,
    required bool bypassed,
    required CardTemporary? temp,
    required VoidCallback? editCode,
    required bool canInlineGuide,
    required VoidCallback? openGuide,
    required CardCustomContent? customContent,
    required _CardSignalSummary sig,
    required bool cardHovered,
  }) {
    final hasAny =
        sig.hasSignals ||
        doc.actions.onToggleCardPin != null ||
        doc.actions.pinnedSource != null ||
        temp != null ||
        editCode != null ||
        canInlineGuide ||
        openGuide != null ||
        (at >= 0 && doc.actions.onCardMove != null) ||
        doc.actions.onCardReset != null ||
        doc.actions.onCardCopy != null;
    if (!hasAny) return null;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ..._buildPinAndStatusIcons(doc, card, sig, cardHovered: cardHovered),
        if (canInlineGuide || openGuide != null)
          _HoverReveal(
            visible: _guideOpen || cardHovered,
            child: Pressable(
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
          ),
        if (editCode != null)
          _HoverReveal(
            visible: cardHovered,
            child: Pressable(
              key: ValueKey('card-code-head:${card.name}'),
              tip: 'Open in Code',
              onTap: editCode,
              builder: (_, h) => Padding(
                padding: EdgeInsets.only(right: Shape.s(6)),
                child: Text(
                  '</>',
                  style: TextStyles.micro(h ? Grey.g95 : Grey.g56).copyWith(
                    fontSize: TextStyles.px(9),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ),
        if (temp != null)
          AgentCodeHeaderControls(
            cardName: card.name,
            temp: temp,
            saving: _savingTemp,
            onToggleSave: () => setState(() => _savingTemp = !_savingTemp),
          ),
        // On effect cards (where slider range defaults locked), show the unlock icon when overridden.
        if (past && !defaultPast)
          Pressable(
            key: ValueKey('card-past:${card.name}'),
            tip: 'Lock Parameter Range',
            onTap: () => doc.flag('$flagKey.past', false),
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
          _HoverReveal(
            visible: cardHovered,
            child: _buildBuiltinMoreMenu(doc, card, paramIds, flagKey, past),
          ),
        if (card.name == 'Script' && doc.actions.onCardRemove != null)
          _HoverReveal(
            visible: cardHovered,
            child: _bin(doc.actions, card.name, paramIds),
          ),
        if (at >= 0)
          ..._buildEffectTrailingControls(
            doc: doc,
            card: card,
            paramIds: paramIds,
            flagKey: flagKey,
            past: past,
            bypassed: bypassed,
            openGuide: openGuide,
            customContent: customContent,
            cardHovered: cardHovered,
          ),
        if (at >= 0 &&
            doc.actions.onCardMove != null &&
            doc.layer.movable.length > 1)
          _HoverReveal(
            visible: cardHovered,
            child: Draggable<String>(
              key: ValueKey('card-drag:${card.name}'),
              data: card.name,
              axis: Axis.vertical,
              feedback: EffectDragGhost(card),
              child: const CardGrip(),
            ),
          ),
      ],
    );
  }

  List<Widget> _buildFoldSections({
    required InspectorValues doc,
    required CardDeclaration card,
    required Widget Function(CardDeclaration)? hostFold,
    required String flagKey,
    required bool adv,
    required List<Parameter> rest,
    required List<Parameter> folded,
  }) {
    if (rest.isEmpty || (folded.isEmpty && hostFold == null)) {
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
              if ((doc.keys[vid] ?? KeyframeState.off) != KeyframeState.off) {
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
                  : (doc.flags['$flagKey.fold.$label'] ?? false),
              onChanged: (v) => doc.flag(
                gi == 0 ? '$flagKey.adv' : '$flagKey.fold.$label',
                v,
              ),
              panel: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (gi == 0) ?hostFold?.call(card),
                  if (items.isNotEmpty) ParameterGrid(items),
                ],
              ),
            );
          },
        ),
    ];
  }

  Widget _wrapReorderTarget(
    InspectorValues doc,
    CardDeclaration card,
    int at,
    Widget child,
  ) {
    if (at < 0 || doc.actions.onCardMove == null) return child;
    return DragTarget<String>(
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
            child,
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

  @override
  Widget build(BuildContext context) {
    final card = widget.card;
    final doc = InspectorScope.of(context).doc;
    final k = 'v.${card.name}';
    final adv = doc.flags['$k.adv'] ?? false;
    final host = hostCards[card.name];
    final at = doc.layer.movable.indexOf(card.name);
    // Built-in host cards scrub freely past display slider ends while still honoring hard valid bounds.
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
    final customContent = host != null
        ? null
        : doc.actions.cardCustomContent?.call(context, card);
    final hostDrawn = host?.drawn ?? const <String>{};
    // Custom card `hide` tucks params into a collapsible `Parameters` fold so keyframes stay reachable.
    final customHidden = customContent?.hiddenParamIds ?? const <String>{};
    final hiddenParams = [
      for (final p in card.params)
        if (customHidden.contains(p.id) && !hostDrawn.contains(p.id)) p,
    ];
    final heroes = [
      for (final p in card.params)
        if (!p.advanced &&
            !hostDrawn.contains(p.id) &&
            !customHidden.contains(p.id))
          p,
    ];
    final rest = [
      for (final p in card.params)
        if (p.advanced && !customHidden.contains(p.id)) p,
    ];
    final folded = [
      for (final p in rest)
        if (!hostDrawn.contains(p.id)) p,
    ];
    final bypassed = at >= 0 && doc.layer.cardsOff.contains(card.name);
    final sig = _resolveSignals(doc, card);
    final hasControls =
        heroes.isNotEmpty || host != null || customContent != null;

    final sect = _wrapDynamicSection(
      doc: doc,
      card: card,
      host: host,
      buildSection: (defaultFolded, collapsedSummary) => Section(
        title: card.name,
        tone: card.tone,
        surface: customContent?.surface,
        leading: doc.actions.cardPreview?.call(card.name, paramIds),
        bypassed: bypassed,
        defaultFolded: defaultFolded,
        collapsedSummary: collapsedSummary,
        trailingBuilder: (cardHovered) => _buildTrailing(
          doc: doc,
          card: card,
          paramIds: paramIds,
          flagKey: k,
          at: at,
          past: past,
          defaultPast: defaultPast,
          bypassed: bypassed,
          temp: temp,
          editCode: editCode,
          canInlineGuide: canInlineGuide,
          openGuide: openGuide,
          customContent: customContent,
          sig: sig,
          cardHovered: cardHovered,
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
            CardHintBar(
              key: ValueKey('card-hint:${card.name}'),
              hint: hint,
              hasControls: hasControls,
            ),
          ?host?.body(card),
          if (customContent != null) customContent.body,
          if (heroes.isNotEmpty) ParameterGrid(heroes),
          if (hint != null && hint.actions.isNotEmpty)
            CardHintBar(
              key: ValueKey('card-hint:${card.name}'),
              hint: hint,
              hasControls: hasControls,
            ),
          if (hiddenParams.isNotEmpty)
            InspectorFold(
              triggerKey: ValueKey('card-params:${card.name}'),
              label: 'Parameters',
              open: doc.flags['$k.params'] ?? false,
              onChanged: (v) => doc.flag('$k.params', v),
              panel: ParameterGrid(hiddenParams),
            ),
          ..._buildFoldSections(
            doc: doc,
            card: card,
            hostFold: host?.fold,
            flagKey: k,
            adv: adv,
            rest: rest,
            folded: folded,
          ),
          if (sig.footerSignals.isNotEmpty)
            CardSignalFooter(
              key: ValueKey('card-signals:${card.name}'),
              rawSignals: sig.rawSignals,
              lines: sig.footerSignals,
              paramsById: sig.cardProps,
              layers: sig.signalLayers,
              doc: doc,
            ),
        ],
      ),
    );
    final shown = PastRange(
      flag: '$k.past',
      defaultOn: defaultPast,
      child: sect,
    );
    return _wrapReorderTarget(doc, card, at, shown);
  }

  Widget _wrapDynamicSection({
    required InspectorValues doc,
    required CardDeclaration card,
    required HostCardSpec? host,
    required Widget Function(bool defaultFolded, Widget? collapsedSummary)
    buildSection,
  }) {
    final foldFn = host?.defaultFolded;
    final summaryFn = host?.collapsedSummary;
    if (foldFn == null && summaryFn == null) {
      return buildSection(false, null);
    }
    return ListenableBuilder(
      listenable: Listenable.merge([
        for (final p in card.params) ...[
          doc.watch(InspectorKey.value(p.id)),
          doc.watch(InspectorKey.keyed(InspectorKey.value(p.id))),
        ],
      ]),
      builder: (_, _) => buildSection(
        foldFn?.call(doc, card) ?? false,
        summaryFn?.call(doc, card),
      ),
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

/// Smoothly hides quiet header utility chrome at rest and reveals it on card hover
/// without shifting header layout or detaching interactive hit targets.
class _HoverReveal extends StatelessWidget {
  const _HoverReveal({required this.visible, required this.child});
  final bool visible;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedOpacity(
    opacity: visible ? 1.0 : 0.0,
    duration: Motion.durOf(context, Motion.effectsFastDur),
    curve: Motion.curveOf(context, Motion.effectsFastCurve),
    child: child,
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
