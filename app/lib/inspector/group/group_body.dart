// Group host card: Composite vs Each application mode and non-hierarchical linked members.
import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart'
    show Parameter;
import 'package:motolii/inspector/controls/signal_popover.dart';
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/signal_pipes.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/layer_colors.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/app_glyphs.dart' show AppGlyphs;
import 'package:motolii/widgets/context_menu.dart'
    show ContextMenu, ContextMenuItem, ContextMenuState;
import 'package:motolii/widgets/controls.dart' show Pressable, Segmented;
import 'package:motolii/widgets/glyphs.dart' show Glyph;

const _applyId = '${InspectorKey.valuePrefix}group_apply';
const _linksId = '${InspectorKey.valuePrefix}group_links';
const _signalsId = '${InspectorKey.valuePrefix}signals';

/// Parses space-separated positive layer IDs from `group_links`, preserving order without duplicates.
List<int> parseGroupLinks(String raw) {
  final out = <int>[];
  for (final tok in raw.split(RegExp(r'\s+'))) {
    if (tok.isEmpty) continue;
    final id = int.tryParse(tok);
    if (id != null && id > 0 && !out.contains(id)) out.add(id);
  }
  return out;
}

/// Serializes linked layer IDs back into canonical space-separated `group_links` text.
String formatGroupLinks(Iterable<int> ids) => [
  for (final id in ids)
    if (id > 0) '$id',
].join(' ');

/// Body of the `Group` card: Composite/Each segmented switch + linked-layer list.
class GroupBody extends StatefulWidget {
  const GroupBody(this.card, {super.key});
  final CardDeclaration card;

  static const drawn = {'group_apply', 'group_links'};

  @override
  State<GroupBody> createState() => _GroupBodyState();
}

class _GroupBodyState extends State<GroupBody> {
  final _menu = GlobalKey<ContextMenuState>();

  static void _drawCompositeGlyph(Canvas c, Paint p) {
    // One unified frame enclosing stacked sheets.
    c.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(2, 2, 12, 10),
        const Radius.circular(2),
      ),
      p,
    );
    c.drawLine(const Offset(5, 7), const Offset(11, 7), p);
  }

  static void _drawEachGlyph(Canvas c, Paint p) {
    // Independent sibling frames receiving effects/transforms individually.
    c.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(1.5, 3, 5.5, 8),
        const Radius.circular(1.5),
      ),
      p,
    );
    c.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(9, 3, 5.5, 8),
        const Radius.circular(1.5),
      ),
      p,
    );
  }

  Parameter? _findParam(InspectorValues doc, String prop) {
    for (final c in doc.cards) {
      for (final p in c.params) {
        if (p.id == prop) return p;
      }
    }
    return null;
  }

  void _acceptDroppedProp(InspectorValues doc, InspectorPropDrag drag) {
    final raw = doc.strings[_signalsId] ?? '';
    final existing = [
      for (final l in parseSignalLines(raw))
        if (l.pipe != null && isNoiseModPipe(l.pipe!)) l.pipe!,
    ];
    // Already present: simply ensure it is expanded so the user sees it immediately.
    if (existing.any((p) => p.prop == drag.prop)) {
      doc.flag('noise.fold.${drag.prop}', false);
      return;
    }
    final seed = 1.25 + existing.length * 71.3;
    final next = upsertNoiseModPipes(
      rawSignals: raw,
      props: [drag.prop],
      groupKey: drag.prop,
      speed: 0.0,
      seed: seed,
      independentSeeds: false,
    );
    doc.actions.onPreviewSignals?.call(null);
    doc.str(_signalsId, next);
    final amtId = InspectorKey.value(modAmountProp(drag.prop));
    final phaseId = InspectorKey.value(modPhaseProp(drag.prop));
    final curAmt = doc.get(amtId) ?? 0.0;
    if (curAmt.abs() < 1e-6) {
      doc.set(
        amtId,
        defaultModAmountFor(drag.prop, min: drag.min, max: drag.max),
      );
    }
    if (doc.get(phaseId) == null) {
      doc.set(phaseId, 0.0);
    }
    doc.flag('noise.fold.${drag.prop}', false);
  }

  @override
  Widget build(BuildContext context) {
    final doc = InspectorScope.of(context).doc;
    return ListenableBuilder(
      listenable: Listenable.merge([
        doc.watch(_applyId),
        doc.watch(_linksId),
        doc.watch(_signalsId),
      ]),
      builder: (context, _) {
        final applyIdx = (doc.get(_applyId) ?? 0).round().clamp(0, 1);
        final rawLinks = doc.strings[_linksId] ?? '';
        final rawSignals = doc.strings[_signalsId] ?? '';
        final linkedIds = parseGroupLinks(rawLinks);
        final choices = doc.actions.layerChoices?.call() ?? const [];
        final namesById = {for (final c in choices) c.id: c.name};
        final available = [
          for (final c in choices)
            if (!linkedIds.contains(c.id)) c,
        ];
        // Collect unique 1-property Noise modulators in order so each axis/property
        // gets its own collapsible row inside the pinned Group card.
        final noiseProps = <String>[];
        for (final l in parseSignalLines(rawSignals)) {
          final p = l.pipe;
          if (p != null && isNoiseModPipe(p) && !noiseProps.contains(p.prop)) {
            noiseProps.add(p.prop);
          }
        }

        void setLinks(List<int> next, {bool ensureEach = false}) {
          doc.str(_linksId, formatGroupLinks(next));
          if (ensureEach && applyIdx != 1) {
            doc.set(_applyId, 1.0);
          }
        }

        return DragTarget<InspectorPropDrag>(
          key: const ValueKey('group-prop-drop-target'),
          onWillAcceptWithDetails: (_) => true,
          onAcceptWithDetails: (d) => _acceptDroppedProp(doc, d.data),
          builder: (context, candidates, _) {
            final hovered = candidates.isNotEmpty ? candidates.first : null;
            return AnimatedContainer(
              duration: Motion.effectsDur,
              decoration: hovered == null
                  ? null
                  : BoxDecoration(
                      color: Accent.ink.withValues(alpha: 0.08),
                      borderRadius: Shape.round(6),
                      border: Border.all(
                        color: Accent.ink.withValues(alpha: 0.65),
                        width: 1.2,
                      ),
                    ),
              child: ContextMenu(
                key: _menu,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Segmented(
                      items: const ['Composite', 'Each'],
                      glyphs: const [_drawCompositeGlyph, _drawEachGlyph],
                      itemKeys: const [
                        ValueKey('group-apply-composite'),
                        ValueKey('group-apply-each'),
                      ],
                      index: applyIdx,
                      subtle: true,
                      onChanged: (i) {
                        if (i != applyIdx) doc.set(_applyId, i.toDouble());
                      },
                    ),
                    SizedBox(height: Shape.s(6)),
                    for (final id in linkedIds)
                      _LinkedMemberRow(
                        layerId: id,
                        name: namesById[id] ?? 'Layer #$id',
                        missing:
                            choices.isNotEmpty && !namesById.containsKey(id),
                        onSelect: doc.actions.onSelectLayer == null
                            ? null
                            : () => doc.actions.onSelectLayer!(id),
                        onRemove: () => setLinks([
                          for (final other in linkedIds)
                            if (other != id) other,
                        ]),
                      ),
                    Builder(
                      builder: (btnContext) => Pressable(
                        key: const ValueKey('group-link-add'),
                        tip: available.isEmpty
                            ? 'No other layers available to link'
                            : 'Link a layer without moving it into this group',
                        onTap: available.isEmpty
                            ? null
                            : () {
                                final box =
                                    btnContext.findRenderObject() as RenderBox?;
                                final at = box == null
                                    ? Offset.zero
                                    : box.localToGlobal(
                                        Offset(0, box.size.height + 2),
                                      );
                                _menu.currentState?.show(at, [
                                  for (final c in available)
                                    ContextMenuItem(
                                      c.name,
                                      () => setLinks([
                                        ...linkedIds,
                                        c.id,
                                      ], ensureEach: true),
                                      id: 'group-link-pick-${c.id}',
                                    ),
                                ]);
                              },
                        builder: (_, hot) => Container(
                          height: Shape.z(24),
                          padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
                          decoration: BoxDecoration(
                            color: hot && available.isNotEmpty
                                ? Grey.g15
                                : null,
                            border: Border(top: BorderSide(color: Grey.g20)),
                          ),
                          child: Row(
                            children: [
                              Glyph(
                                AppGlyphs.plus,
                                size: Shape.z(10),
                                color: available.isEmpty
                                    ? Grey.g38
                                    : (hot ? Grey.g100 : Grey.g63),
                              ),
                              SizedBox(width: Shape.s(6)),
                              Expanded(
                                child: Text(
                                  linkedIds.isEmpty
                                      ? 'Link layer…'
                                      : 'Link another layer…',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyles.micro(
                                    available.isEmpty
                                        ? Grey.g38
                                        : (hot ? Grey.g100 : Grey.g76),
                                  ),
                                ),
                              ),
                              if (linkedIds.isNotEmpty)
                                Text(
                                  '${linkedIds.length}',
                                  style: TextStyles.micro(Grey.g56),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    // Integrated collapsible 1-property Scatter / Noise modulator rows.
                    if (noiseProps.isNotEmpty) ...[
                      Container(
                        height: 1,
                        color: Grey.g20,
                        margin: EdgeInsets.only(top: Shape.s(2)),
                      ),
                      SizedBox(height: Shape.s(4)),
                      for (final prop in noiseProps)
                        Builder(
                          builder: (_) {
                            final param = _findParam(doc, prop);
                            return InlineNoiseModulator(
                              showTargetLabel: true,
                              target: SignalPopoverTarget(
                                label: propDisplayLabel(
                                  prop,
                                  fallback: param?.label ?? '',
                                ),
                                props: [prop],
                                groupKey: prop,
                                unit: param?.unit ?? '',
                                min: param?.min,
                                max: param?.max,
                              ),
                            );
                          },
                        ),
                    ],
                    // Quiet drop zone / active drop cue for long-pressed numeric blocks.
                    Container(
                      key: const ValueKey('group-mod-drop-hint'),
                      height: Shape.z(hovered != null ? 26 : 22),
                      margin: EdgeInsets.only(top: Shape.s(4)),
                      padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: hovered != null
                            ? Accent.ink.withValues(alpha: 0.16)
                            : Grey.g10,
                        borderRadius: Shape.round(4),
                        border: Border.all(
                          color: hovered != null
                              ? Accent.ink.withValues(alpha: 0.7)
                              : Grey.g20,
                        ),
                      ),
                      child: Text(
                        hovered != null
                            ? '+ Drop "${hovered.label}" to scatter / wiggle'
                            : 'Long-press any value & drop here',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style:
                            TextStyles.micro(
                              hovered != null ? Accent.ink : Grey.g56,
                            ).copyWith(
                              fontWeight: hovered != null
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                            ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}

class _LinkedMemberRow extends StatelessWidget {
  const _LinkedMemberRow({
    required this.layerId,
    required this.name,
    required this.missing,
    required this.onSelect,
    required this.onRemove,
  });

  final int layerId;
  final String name;
  final bool missing;
  final VoidCallback? onSelect;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) => Container(
    key: ValueKey('group-link-row-$layerId'),
    height: Shape.z(24),
    padding: EdgeInsets.only(left: Shape.s(6), right: Shape.s(2)),
    decoration: BoxDecoration(
      border: Border(top: BorderSide(color: Grey.g20)),
    ),
    child: Row(
      children: [
        Container(
          width: Shape.z(6),
          height: Shape.z(6),
          decoration: BoxDecoration(
            color: missing ? InspectorSkin.alert : layerLabelColor(layerId),
            shape: BoxShape.circle,
          ),
        ),
        SizedBox(width: Shape.s(6)),
        Expanded(
          child: Pressable(
            tip: 'Jump to $name',
            onTap: missing ? null : onSelect,
            builder: (_, hot) => Text(
              missing ? '$name (missing)' : name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyles.micro(
                missing ? InspectorSkin.alert : (hot ? Grey.g100 : Grey.g76),
              ),
            ),
          ),
        ),
        Pressable(
          key: ValueKey('group-link-remove-$layerId'),
          tip: 'Unlink $name',
          onTap: onRemove,
          builder: (_, hot) => Container(
            width: Shape.z(20),
            height: Shape.z(20),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: hot ? Grey.g20 : null,
              borderRadius: Shape.round(WindowTokens.chipRadius),
            ),
            child: Glyph(
              AppGlyphs.close,
              size: Shape.z(10),
              color: hot ? Grey.g100 : Grey.g56,
            ),
          ),
        ),
      ],
    ),
  );
}
