// Group host card: Composite vs Each application mode and non-hierarchical linked members.
import 'package:flutter/widgets.dart';
import 'package:naked_ui/naked_ui.dart'
    show OverlayAlignment, OverlayPositionConfig, OverlaySide;

import 'package:motolii/inspector/card_actions.dart' show MacroLayerChoice;
import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/controls/chooser.dart';
import 'package:motolii/inspector/controls/inspector_number_field.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart'
    show Parameter, ParameterLook;
import 'package:motolii/inspector/controls/noise_modulator.dart';
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart' show KeyframeState;
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/rows/row_info.dart';
import 'package:motolii/inspector/signal_pipes.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/layer_colors.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/painting/app_glyphs.dart' show AppGlyphs;
import 'package:motolii/widgets/painting/paint_helpers.dart' show Draw;
import 'package:motolii/widgets/overlays/context_menu.dart'
    show ContextMenuItem, MenuHost;
import 'package:motolii/widgets/overlays/tip.dart' show Tip;
import 'package:motolii/widgets/primitives/controls.dart'
    show IconPress, Pressable, Segmented;
import 'package:motolii/widgets/gestures/gestures.dart' show Gestures;
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;

const _applyId = '${InspectorKey.valuePrefix}group_apply';
const _maskId = '${InspectorKey.valuePrefix}group_mask';
const _linksId = '${InspectorKey.valuePrefix}group_links';
const _signalsId = '${InspectorKey.valuePrefix}signals';
const _staggerId = '${InspectorKey.valuePrefix}stagger';
const _staggerModeId = '${InspectorKey.valuePrefix}stagger_mode';
const _staggerFromId = '${InspectorKey.valuePrefix}stagger_from';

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

  static const drawn = {
    'group_apply',
    'group_mask',
    'group_links',
    'stagger',
    'stagger_mode',
    'stagger_from',
  };

  @override
  State<GroupBody> createState() => _GroupBodyState();
}

class _GroupBodyState extends State<GroupBody> {
  final _linkMenu = MenuController();

  @override
  void dispose() {
    MenuHost.releaseActive(_linkMenu);
    super.dispose();
  }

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

  static void _drawMaskOffGlyph(Canvas c, Paint p) {
    c.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(2.5, 2.5, 11, 9),
        const Radius.circular(2),
      ),
      p,
    );
  }

  static void _drawMaskInGlyph(Canvas c, Paint p) {
    // Filled circle clipped inside frame: top child reveals layers below.
    c.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(2, 2.5, 12, 9),
        const Radius.circular(2),
      ),
      p,
    );
    c.drawCircle(
      const Offset(8, 7),
      2.6,
      Paint()
        ..color = p.color
        ..style = PaintingStyle.fill,
    );
  }

  static void _drawMaskOutGlyph(Canvas c, Paint p) {
    // Hollow circle punched out of frame: top child cuts a hole in layers below.
    c.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(2, 2.5, 12, 9),
        const Radius.circular(2),
      ),
      p,
    );
    c.drawCircle(const Offset(8, 7), 2.5, p);
  }

  Parameter? _findParam(InspectorValues doc, String prop) {
    for (final c in doc.cards) {
      for (final p in c.params) {
        if (p.id == prop) return p;
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final doc = InspectorScope.of(context).doc;
    return ListenableBuilder(
      listenable: Listenable.merge([
        doc.watch(_applyId),
        doc.watch(_maskId),
        doc.watch(_linksId),
        doc.watch(_signalsId),
      ]),
      builder: (context, _) {
        final applyIdx = (doc.get(_applyId) ?? 0).round().clamp(0, 1);
        final hasMaskParam = _findParam(doc, 'group_mask') != null;
        final maskIdx = (doc.get(_maskId) ?? 0).round().clamp(0, 2);
        final rawLinks = doc.strings[_linksId] ?? '';
        final rawSignals = doc.strings[_signalsId] ?? '';
        final linkedIds = parseGroupLinks(rawLinks);
        final choices = doc.actions.layerChoices?.call() ?? const [];
        final namesById = {for (final c in choices) c.id: c.name};
        final available = [
          for (final c in choices)
            if (!linkedIds.contains(c.id)) c,
        ];
        // Collect unique 1-property modulators (Noise / Audio / Beat / Field / Index)
        // in order so each axis/property gets its own collapsible row inside the Group card.
        final noiseProps = <String>[];
        for (final l in parseSignalLines(rawSignals)) {
          final p = l.pipe;
          if (p != null && isGroupModPipe(p) && !noiseProps.contains(p.prop)) {
            noiseProps.add(p.prop);
          }
        }
        final picking = doc.actions.pickingProp;

        void setLinks(List<int> next) {
          doc.str(_linksId, formatGroupLinks(next));
        }

        final maskActive = hasMaskParam && maskIdx > 0;
        final showEachTools =
            applyIdx == 1 ||
            linkedIds.isNotEmpty ||
            noiseProps.isNotEmpty ||
            picking;

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Segmented(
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
                ),
                if (hasMaskParam) ...[
                  SizedBox(width: Shape.s(4)),
                  _GroupMaskTrigger(
                    active: maskActive,
                    excluded: maskIdx == 2,
                    onTap: () => doc.set(_maskId, maskActive ? 0.0 : 1.0),
                  ),
                ],
              ],
            ),
            if (maskActive)
              Padding(
                padding: EdgeInsets.only(top: Shape.s(5)),
                child: Tip(
                  'Top child layer masks or excludes layers below inside this group',
                  child: Segmented(
                    items: const ['Off', 'Mask', 'Exclude'],
                    glyphs: const [
                      _drawMaskOffGlyph,
                      _drawMaskInGlyph,
                      _drawMaskOutGlyph,
                    ],
                    itemKeys: const [
                      ValueKey('group-mask-none'),
                      ValueKey('group-mask-mask'),
                      ValueKey('group-mask-exclude'),
                    ],
                    index: maskIdx,
                    subtle: true,
                    onChanged: (i) {
                      if (i != maskIdx) doc.set(_maskId, i.toDouble());
                    },
                  ),
                ),
              ),
            _GroupDelaySection(
              active: applyIdx == 1,
              findParam: (id) => _findParam(doc, id),
            ),
            if (showEachTools)
              _buildEachTools(
                doc: doc,
                applyIdx: applyIdx,
                linkedIds: linkedIds,
                namesById: namesById,
                choices: choices,
                available: available,
                noiseProps: noiseProps,
                picking: picking,
                setLinks: setLinks,
              ),
          ],
        );
      },
    );
  }

  Widget _buildEachTools({
    required InspectorValues doc,
    required int applyIdx,
    required List<int> linkedIds,
    required Map<int, String> namesById,
    required List<MacroLayerChoice> choices,
    required List<MacroLayerChoice> available,
    required List<String> noiseProps,
    required bool picking,
    required void Function(List<int>) setLinks,
  }) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SizedBox(height: Shape.s(6)),
      for (final id in linkedIds)
        _LinkedMemberRow(
          layerId: id,
          name: namesById[id] ?? 'Layer #$id',
          missing: choices.isNotEmpty && !namesById.containsKey(id),
          onSelect: doc.actions.onSelectLayer == null
              ? null
              : () => doc.actions.onSelectLayer!(id),
          onRemove: () => setLinks([
            for (final other in linkedIds)
              if (other != id) other,
          ]),
        ),
      // Anchor the layer picker directly via MenuHost (NakedMenu) so placement and auto-flip need zero manual coordinates.
      MenuHost(
        controller: _linkMenu,
        useRootOverlay: true,
        width: Shape.z(Gestures.menuWidth),
        positioning: OverlayPositionConfig(
          side: OverlaySide.bottom,
          alignment: OverlayAlignment.start,
          sideOffset: Shape.s(2),
        ),
        items: [
          for (final c in available)
            ContextMenuItem(
              c.name,
              () => setLinks([...linkedIds, c.id]),
              id: 'group-link-pick-${c.id}',
            ),
        ],
        child: Pressable(
          key: const ValueKey('group-link-add'),
          tip: available.isEmpty
              ? 'No other layers available to link'
              : 'Link a layer without moving it into this group',
          onTap: available.isEmpty
              ? null
              : () => _linkMenu.isOpen ? _linkMenu.close() : _linkMenu.open(),
          builder: (_, hot) => Container(
            height: Shape.z(24),
            padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
            decoration: BoxDecoration(
              color: hot && available.isNotEmpty ? Grey.g15 : null,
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
                    linkedIds.isEmpty ? 'Link layer…' : 'Link another layer…',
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
      for (final prop in noiseProps)
        Builder(
          builder: (_) {
            final param = _findParam(doc, prop);
            return InlineNoiseModulator(
              prop: prop,
              label: propDisplayLabel(prop, fallback: param?.label ?? ''),
              unit: param?.unit ?? '',
              min: param?.min,
              max: param?.max,
            );
          },
        ),
      // Click-to-Pick property linking trigger (matches AddEffectRow / PathsPicker).
      _GroupPickPropButton(
        picking: picking,
        eachMode: applyIdx == 1,
        onTap: doc.actions.onTogglePickProp,
        onAddJsMotion: doc.actions.onAddGroupMotionJs,
      ),
    ],
  );
}

class _GroupDelaySection extends StatelessWidget {
  const _GroupDelaySection({required this.active, required this.findParam});
  final bool active;
  final Parameter? Function(String id) findParam;

  @override
  Widget build(BuildContext context) {
    if (!active) return const SizedBox.shrink();
    final doc = InspectorScope.of(context).doc;
    return ListenableBuilder(
      listenable: Listenable.merge([
        doc.watch(_staggerId),
        doc.watch(_staggerModeId),
        doc.watch(_staggerFromId),
        doc.watch(InspectorKey.keyed(_staggerId)),
      ]),
      builder: (context, _) {
        final staggerParam =
            findParam('stagger') ??
            const Parameter(
              id: 'stagger',
              label: 'Delay',
              look: ParameterLook.bar,
              min: 0,
              max: 3,
              def: 0,
              dec: 2,
              unit: 's',
              open: true,
            );
        final modeOpts = findParam('stagger_mode')?.options ?? const [];
        final fromOpts = findParam('stagger_from')?.options ?? const [];
        final modeLabels = modeOpts.length == 2
            ? modeOpts
            : const ['Total', 'Step'];
        final fromLabels = fromOpts.isNotEmpty
            ? fromOpts
            : const ['Start', 'Centre', 'End', 'Edges'];
        final modeIdx = (doc.get(_staggerModeId) ?? 0).round().clamp(
          0,
          modeLabels.length - 1,
        );
        return Padding(
          padding: EdgeInsets.only(top: Shape.s(6)),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: RowInfo(
                      keys: doc.keys[_staggerId] ?? KeyframeState.off,
                      child: InspectorNumberField(
                        staggerParam,
                        key: const ValueKey('group-stagger-delay'),
                        id: _staggerId,
                        caption: 'Delay',
                        compact: true,
                        showUnitWhenCompact: true,
                      ),
                    ),
                  ),
                  SizedBox(width: Shape.s(4)),
                  Expanded(
                    child: Segmented(
                      items: modeLabels,
                      itemKeys: const [
                        ValueKey('group-stagger-total'),
                        ValueKey('group-stagger-step'),
                      ],
                      index: modeIdx,
                      subtle: true,
                      onChanged: (i) {
                        if (i != modeIdx) doc.set(_staggerModeId, i.toDouble());
                      },
                    ),
                  ),
                ],
              ),
              SizedBox(height: Shape.s(4)),
              Row(
                children: [
                  Padding(
                    padding: EdgeInsets.only(
                      left: Shape.s(4),
                      right: Shape.s(6),
                    ),
                    child: Text('From', style: TextStyles.micro(Grey.g56)),
                  ),
                  Expanded(
                    child: Chooser(
                      key: const ValueKey('group-stagger-from'),
                      id: _staggerFromId,
                      options: fromLabels,
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

class _GroupPickPropButton extends StatelessWidget {
  const _GroupPickPropButton({
    required this.picking,
    required this.eachMode,
    required this.onTap,
    this.onAddJsMotion,
  });
  final bool picking;
  final bool eachMode;
  final VoidCallback? onTap;
  final VoidCallback? onAddJsMotion;

  @override
  Widget build(BuildContext context) {
    final pickBtn = Pressable(
      key: const ValueKey('group-pick-prop'),
      tactile: true,
      tip: picking
          ? 'Click any numeric property to link (⇧Click for multiple, Esc to cancel)'
          : 'Click, then click any numeric property to add a Scatter / Noise row',
      onTap: onTap,
      builder: (_, hot) => Container(
        height: Shape.z(24),
        margin: EdgeInsets.only(top: Shape.s(4)),
        padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: picking ? Accent.fill : (hot ? Grey.g15 : InspectorSkin.well),
          borderRadius: Shape.round(4),
          border: Border.all(
            color: picking ? Accent.fill : (hot ? Grey.g38 : Grey.g20),
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (!picking) ...[
              Glyph(
                AppGlyphs.plus,
                size: Shape.z(10),
                color: hot ? Grey.g100 : Grey.g63,
              ),
              SizedBox(width: Shape.s(5)),
            ],
            Flexible(
              child: Text(
                picking ? 'Click any property to link · Esc' : 'Link property…',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style:
                    TextStyles.micro(
                      picking ? Accent.on : (hot ? Grey.g100 : Grey.g76),
                    ).copyWith(
                      fontWeight: picking ? FontWeight.w600 : FontWeight.w500,
                    ),
              ),
            ),
          ],
        ),
      ),
    );
    if (!eachMode || onAddJsMotion == null) return pickBtn;
    return Row(
      children: [
        Expanded(child: pickBtn),
        SizedBox(width: Shape.s(4)),
        Pressable(
          key: const ValueKey('group-add-js-motion'),
          tactile: true,
          tip: 'Add procedural JS each() motion for this Group in Code',
          onTap: onAddJsMotion,
          builder: (_, hot) => Container(
            height: Shape.z(24),
            margin: EdgeInsets.only(top: Shape.s(4)),
            padding: EdgeInsets.symmetric(horizontal: Shape.s(8)),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: hot ? Grey.g15 : InspectorSkin.well,
              borderRadius: Shape.round(4),
              border: Border.all(color: hot ? Grey.g38 : Grey.g20),
            ),
            child: Text(
              'JS Motion ↗',
              style: TextStyles.micro(hot ? Grey.g100 : Grey.g76),
            ),
          ),
        ),
      ],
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
        IconPress(
          (ink) => Glyph(AppGlyphs.close, size: Shape.z(10), color: ink),
          key: ValueKey('group-link-remove-$layerId'),
          tip: 'Unlink $name',
          size: Shape.z(20),
          onTap: onRemove,
        ),
      ],
    ),
  );
}

/// Compact Mask toggle sitting beside `Composite | Each`; unfolds `Off | Mask | Exclude` only when active.
class _GroupMaskTrigger extends StatelessWidget {
  const _GroupMaskTrigger({
    required this.active,
    required this.excluded,
    required this.onTap,
  });

  final bool active;
  final bool excluded;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Tip(
    active
        ? 'Disable Group Mask'
        : 'Enable Group Mask (top child masks layers below)',
    child: Pressable(
      key: const ValueKey('group-mask-toggle'),
      onTap: onTap,
      builder: (_, hot) => Container(
        width: Shape.z(28),
        height: Shape.z(24),
        decoration: BoxDecoration(
          color: active ? Grey.g20 : (hot ? Grey.g15 : Grey.g10),
          border: active ? Border.all(color: Grey.g38) : null,
          borderRadius: Shape.round(6),
        ),
        alignment: Alignment.center,
        child: CustomPaint(
          size: const Size(16, 14),
          painter: Draw((c, _) {
            final p = Paint()
              ..color = active ? Grey.g95 : (hot ? Grey.g91 : Grey.g56)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.3;
            if (excluded) {
              _GroupBodyState._drawMaskOutGlyph(c, p);
            } else {
              _GroupBodyState._drawMaskInGlyph(c, p);
            }
          }, (active, excluded, hot)),
        ),
      ),
    ),
  );
}
