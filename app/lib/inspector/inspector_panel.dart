import 'package:flutter/widgets.dart';
import 'package:motolii/widgets/number_field.dart' show NumberField;

import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/empty_state.dart';
import 'package:motolii/inspector/inspector_header.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/host_cards.dart';
import 'package:motolii/inspector/values_card.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/controls.dart' show Chip, ChipLook, Pressable;
import 'package:motolii/widgets/more_menu.dart';
import 'package:motolii/widgets/text_gestures.dart';

// Every card follows one rule. The engine declares the cards (card_table.h, sent by motolii_cards and
// written as a WGSL uniform struct by workspace/inspector_feed/cards.dart), and [ValuesCard] draws each one the way it draws an effect.
// No card is named in this file.

// Returns all card names absorbed by active host cards (computed once in O(N) instead of O(N^2)).
Set<String> _absorbedNames(List<CardDeclaration> cards) {
  final out = <String>{};
  for (final c in cards) {
    if (hostCards[c.name]?.absorbs case final a?) out.addAll(a);
  }
  return out;
}

int _addAt(InspectorValues doc) {
  final at =
      doc.cards.lastIndexWhere((c) => doc.layer.movable.contains(c.name)) + 1;
  return at > 0 ? at : doc.cards.length;
}

/// The Add Effect row under a layer's effects. It opens the shelf of effects with search ready.
class AddEffectRow extends StatelessWidget {
  const AddEffectRow({super.key});
  @override
  Widget build(BuildContext context) {
    final doc = InspectorScope.of(context).doc;
    final names = [
      'fx',
      'fx_off',
      for (final c in doc.cards)
        if (doc.layer.movable.contains(c.name))
          for (final p in c.params) p.id,
    ];
    Widget word(String key, String word, VoidCallback? does) => Padding(
      padding: EdgeInsets.only(left: Shape.s(10)),
      child: Chip(
        key: ValueKey(key),
        label: word,
        onTap: does,
        look: ChipLook.word,
      ),
    );
    return Padding(
      padding: EdgeInsets.only(bottom: InspectorSkin.gap),
      child: Row(
        children: [
          Expanded(
            child: Pressable(
              key: const ValueKey('add-effect'),
              onTap: doc.actions.onAddEffect,
              builder: (_, h) => Container(
                height: InspectorSkin.cell,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: h ? Grey.g20 : InspectorSkin.well,
                  borderRadius: Shape.round(6),
                ),
                child: Text(
                  '+ Add Effect',
                  style: TextStyles.label(h ? Grey.g95 : Grey.g76),
                ),
              ),
            ),
          ),
          // + Stroke lives inside the Fill card when present; fall back here only
          // for layers that accept strokes without a Fill card.
          if (doc.actions.onAddStroke case final stroke?
              when !doc.cards.any((c) => c.name == 'Fill'))
            word('add-stroke', '+ Stroke', stroke),
          // Copy and paste the whole effect stack with its parameters
          if (doc.layer.movable.isNotEmpty)
            if (doc.actions.onCardCopy case final copy?)
              word('effects-copy', 'Copy all', () => copy(names)),
          if (doc.actions.onCardPaste case final paste?)
            word('effects-paste', 'Paste', paste),
          if (doc.layer.moreCards.isNotEmpty &&
              doc.actions.onMoreCard != null) ...[
            //, only the cards for the layer's kind show by default. The rest are listed by name here.
            SizedBox(width: Shape.s(10)),
            CardMore(
              name: 'More',
              word: 'More',
              items: [
                for (final title in doc.layer.moreCards)
                  (title, title, () => doc.actions.onMoreCard!(title)),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// The Inspector: one scrolling stack of the app's cards. Needs an InspectorHost above it.
class InspectorPanel extends StatefulWidget {
  const InspectorPanel({super.key, required this.width, required this.height});
  final double width, height;
  @override
  State<InspectorPanel> createState() => _InspectorPanelState();
}

class _InspectorPanelState extends State<InspectorPanel> {
  final _node = FocusNode(debugLabel: 'inspector');
  final _scroll = ScrollController();
  String _filter = '';

  @override
  void dispose() {
    _node.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final doc = InspectorScope.of(context).doc, k = doc.kind;
    // Build lightweight item descriptors in O(N) and materialize ValuesCard lazily via ListView.builder.
    final items = <CardDeclaration?>[];
    if (k != Kind.none) {
      final absorbed = _absorbedNames(doc.cards);
      final addAt = doc.actions.onAddEffect != null ? _addAt(doc) : -1;
      final q = _filter.trim().toLowerCase();
      for (final (i, c) in doc.cards.indexed) {
        if (i == addAt && q.isEmpty) items.add(null);
        if (absorbed.contains(c.name)) continue;
        if (q.isNotEmpty) {
          final hit =
              c.name.toLowerCase().contains(q) ||
              c.params.any(
                (p) =>
                    p.label.toLowerCase().contains(q) ||
                    p.id.toLowerCase().contains(q),
              );
          if (!hit) continue;
        }
        items.add(c);
      }
      if (addAt >= doc.cards.length && q.isEmpty) items.add(null);
    }
    final showTools =
        k != Kind.none && (doc.cards.length >= 6 || _filter.isNotEmpty);
    final allFolded =
        doc.cards.isNotEmpty &&
        doc.cards.every((c) => doc.flags['fold.${c.name}'] ?? false);

    final panel = Focus(
      focusNode: _node,
      child: TapRegion(
        onTapInside: (_) => WidgetsBinding.instance.addPostFrameCallback((_) {
          // If the tap landed on a text-editing widget, let it keep focus.
          final target = FocusManager.instance.primaryFocus;
          if (target != null &&
              target.context?.findAncestorStateOfType<EditableTextState>() !=
                  null) {
            return;
          }
          if (mounted && !_node.hasFocus) _node.requestFocus();
        }),
        child: Container(
          width: widget.width,
          height: widget.height,
          color: Grey.g07,
          child: Column(
            children: [
              // The name and Animate button stay put while the cards scroll under them.
              if (k != Kind.none)
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    InspectorSkin.gap,
                    InspectorSkin.gap,
                    InspectorSkin.gap,
                    0,
                  ),
                  child: const InspectorHeader(),
                ),
              if (showTools)
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    InspectorSkin.gap,
                    Shape.s(6),
                    InspectorSkin.gap,
                    0,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Container(
                          height: Shape.z(22),
                          padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
                          alignment: Alignment.centerLeft,
                          decoration: BoxDecoration(
                            color: InspectorSkin.well,
                            borderRadius: Shape.round(4),
                            border: Border.all(
                              color: _filter.isNotEmpty
                                  ? WindowTokens.accent.withValues(alpha: 0.55)
                                  : Grey.g20,
                            ),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: TypedField(
                                  key: const ValueKey('inspector-card-filter'),
                                  text: _filter,
                                  placeholder:
                                      'Filter ${doc.cards.length} cards…',
                                  style: TextStyles.micro(Grey.g95),
                                  cursor: WindowTokens.accent,
                                  escapes: true,
                                  onPick: (v) =>
                                      setState(() => _filter = v.text),
                                  onDone: (v) {
                                    if (v == null) {
                                      setState(() => _filter = '');
                                    }
                                  },
                                ),
                              ),
                              if (_filter.isNotEmpty)
                                Pressable(
                                  onTap: () => setState(() => _filter = ''),
                                  builder: (_, hot) => Text(
                                    '×',
                                    style: TextStyles.label(
                                      hot ? Grey.g95 : Grey.g56,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                      SizedBox(width: Shape.s(6)),
                      Chip(
                        key: const ValueKey('inspector-fold-all'),
                        label: allFolded ? 'Expand' : 'Fold all',
                        look: ChipLook.word,
                        onTap: () {
                          final fold = !allFolded;
                          for (final c in doc.cards) {
                            doc.flag('fold.${c.name}', fold);
                          }
                        },
                      ),
                    ],
                  ),
                ),
              Expanded(
                child: k == Kind.none
                    ? ListView(
                        controller: _scroll,
                        padding: EdgeInsets.all(InspectorSkin.gap),
                        children: const [EmptyState()],
                      )
                    : RawScrollbar(
                        controller: _scroll,
                        child: ListView.builder(
                          controller: _scroll,
                          padding: EdgeInsets.all(InspectorSkin.gap),
                          scrollCacheExtent:
                              textToType || NumberField.asked.value != null
                              ? const ScrollCacheExtent.pixels(4000)
                              : null,
                          itemCount: items.length,
                          itemBuilder: (_, i) {
                            final card = items[i];
                            return card == null
                                ? const AddEffectRow()
                                : ValuesCard(card);
                          },
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
    return panel;
  }
}
