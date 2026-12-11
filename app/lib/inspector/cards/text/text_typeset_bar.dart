// Minimal Text footer (`Bg` toggle + clickable summary + Figma-style `⋯` Type Details
// popover with auto flip) and compact 2-row Backdrop drawer. Balances minimal chrome
// with immediate legibility: labeled 3x2 toggles, shape silhouettes, scrubbable `em`
// tab stops, live OpenType previews, and unified `Colors ↗` backdrop linking.
import 'package:flutter/services.dart' show KeyDownEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/controls/link_line.dart'
    show LinkTo, openPanelLink;
import 'package:motolii/inspector/controls/parameter_inference.dart';

import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/cards/text/text_craft.dart';
import 'package:motolii/inspector/cards/text/text_glyph_picker.dart';
import 'package:motolii/inspector/cards/text/text_marks.dart';
import 'package:motolii/inspector/cards/text/text_meta.dart';
import 'package:motolii/skin/hex_color.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/gestures/ime_guard.dart' show isAnyImeActive;
import 'package:motolii/widgets/painting/app_glyphs.dart' show AppGlyphs;
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/widgets/painting/paint_helpers.dart';
import 'package:motolii/widgets/overlays/tip.dart' show Tip;
import 'package:motolii/widgets/primitives/controls.dart'
    show Chip, ChipLook, IconPress, Pressable, Segmented;
import 'package:motolii/widgets/gestures/text_gestures.dart' show TypedField;
import 'package:motolii/widgets/gestures/two_finger_gestures.dart'
    show pressingDevices;

/// Available tabs inside the floating `Type Details` popover.
enum TextDetailsTab { type, flow, openType, glyphs }

/// Compact 2-row Backdrop drawer shown directly below the `Bg` toggle while active:
/// Row 1 has 4 quick swatches + editable Hex + `Colors ↗` panel link;
/// Row 2 has Block/Line icons + continuous scrub cells for `↔` Pad X / `↕` Pad Y / `╭` Radius.
class TextBackdropStrip extends StatelessWidget {
  const TextBackdropStrip({
    required this.doc,
    required this.layer,
    this.padXCell,
    this.padYCell,
    this.radiusCell,
    super.key,
  });

  final InspectorValues doc;
  final Map<String, Parameter> layer;
  final Widget? padXCell;
  final Widget? padYCell;
  final Widget? radiusCell;

  static const defaultHex = '#16181DE6';
  static const swatches = <(String label, String hex)>[
    ('Ink', '#16181DE6'),
    ('Paper', '#F5F6F8F2'),
    ('Crimson', '#C9364AE6'),
    ('Lime', '#B8E600E6'),
  ];

  @override
  Widget build(BuildContext context) {
    if (!layer.containsKey('text_bg')) return const SizedBox.shrink();
    final bgKey = InspectorKey.value('text_bg');
    final modeKey = InspectorKey.value('text_bg_mode');
    final bgRaw = (doc.strings[bgKey] ?? '').trim();
    if (bgRaw.isEmpty || bgRaw == 'none') return const SizedBox.shrink();
    final mode = (doc.get(modeKey) ?? 0).round().clamp(0, 1);

    return Column(
      key: const ValueKey('text:backdrop:strip'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            for (var i = 0; i < swatches.length; i++) ...[
              if (i > 0) SizedBox(width: Shape.s(4)),
              () {
                final (label, hex) = swatches[i];
                final selected = bgRaw.toUpperCase() == hex.toUpperCase();
                final parsed = colorOfHex(hex);
                return Tip(
                  '$label ($hex)',
                  child: Pressable(
                    key: ValueKey('text:backdrop:swatch:${i + 1}'),
                    onTap: () => doc.str(bgKey, hex),
                    tactile: true,
                    builder: (_, hot) => Container(
                      width: Shape.z(22),
                      height: Shape.z(22),
                      padding: selected
                          ? const EdgeInsets.all(1.5)
                          : EdgeInsets.zero,
                      decoration: BoxDecoration(
                        color: selected ? WindowTokens.card : null,
                        borderRadius: Shape.round(5),
                        border: Border.all(
                          color: selected
                              ? Grey.g95
                              : (hot ? Grey.g44 : Grey.g26),
                          width: selected ? 1.5 : 1,
                        ),
                      ),
                      child: Container(
                        decoration: BoxDecoration(
                          color: parsed ?? InspectorSkin.well,
                          borderRadius: Shape.round(selected ? 3 : 4),
                        ),
                      ),
                    ),
                  ),
                );
              }(),
            ],
            SizedBox(width: Shape.s(6)),
            Expanded(
              child: _InlineField(
                fieldKey: const ValueKey('text:backdrop:hex'),
                value: bgRaw,
                hint: '#RRGGBBAA',
                height: 22,
                onDone: (v) => doc.str(bgKey, v),
              ),
            ),
            SizedBox(width: Shape.s(4)),
            Tip(
              'Pick backdrop color in Colors shelf',
              child: Pressable(
                key: const ValueKey('text:backdrop:colors'),
                tactile: true,
                onTap: () => openPanelLink(doc, bgKey, LinkTo.colors),
                builder: (_, hot) => Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: Shape.s(3),
                    vertical: Shape.s(2),
                  ),
                  child: Text(
                    'Colors ↗',
                    style: TextStyles.micro(hot ? Grey.g95 : Grey.g63),
                  ),
                ),
              ),
            ),
          ],
        ),
        SizedBox(height: Shape.s(4)),
        Row(
          children: [
            _IconTogglePair(
              groupKey: const ValueKey('text:backdrop:mode'),
              index: mode,
              tips: const ['Unified block backdrop', 'Per-line backdrop'],
              painters: [
                (c, s, ink) => drawBackdropMode(c, s, ink, perLine: false),
                (c, s, ink) => drawBackdropMode(c, s, ink, perLine: true),
              ],
              onChanged: (i) => doc.set(modeKey, i.toDouble()),
            ),
            if (padXCell != null) ...[
              SizedBox(width: Shape.s(4)),
              Expanded(child: padXCell!),
            ],
            if (padYCell != null) ...[
              SizedBox(width: Shape.s(4)),
              Expanded(child: padYCell!),
            ],
            if (radiusCell != null) ...[
              SizedBox(width: Shape.s(4)),
              Expanded(child: radiusCell!),
            ],
          ],
        ),
      ],
    );
  }
}

/// Quiet 1-row footer at the bottom of the Text card:
/// left = Backdrop (`Bg`) toggle, middle+right = clickable summary & Figma-style `⋯`
/// trigger opening the single floating `TextDetailsPopover` (auto-flipping above if near bottom).
class TextDetailsFooter extends StatefulWidget {
  const TextDetailsFooter({
    required this.doc,
    required this.layer,
    required this.scoped,
    required this.supportedFeatures,
    required this.featureNames,
    required this.fontFamily,
    required this.fontFile,
    this.slantCell,
    this.avoidPadCell,
    this.palettes = 0,
    this.colorKind = '',
    this.rawFeatures,
    this.scopeLabel,
    this.onWriteFeatures,
    this.onApplyBalance,
    this.onRollJitter,
    this.loadGlyphs,
    this.onInsertGlyph,
    super.key,
  });

  final InspectorValues doc;
  final Map<String, Parameter> layer;
  final bool scoped;
  final Set<String> supportedFeatures;
  final Map<String, String> featureNames;
  final String? fontFamily;
  final String fontFile;
  final Widget? slantCell;
  final Widget? avoidPadCell;
  final int palettes;
  final String colorKind;
  final String? rawFeatures;
  final String? scopeLabel;
  final ValueChanged<String>? onWriteFeatures;
  final ValueChanged<BalanceRecipe>? onApplyBalance;
  final ValueChanged<int>? onRollJitter;
  final String Function(
    String path, {
    int offset,
    int limit,
    bool unencodedOnly,
  })?
  loadGlyphs;
  final ValueChanged<int>? onInsertGlyph;

  @override
  State<TextDetailsFooter> createState() => _TextDetailsFooterState();
}

class _TextDetailsFooterState extends State<TextDetailsFooter> {
  final _link = LayerLink();
  OverlayEntry? _entry;

  @override
  void didUpdateWidget(covariant TextDetailsFooter oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.doc != widget.doc && _entry != null) {
      // Defer OverlayEntry removal past the current build phase to avoid markNeedsBuild during build.
      WidgetsBinding.instance.addPostFrameCallback((_) => _close());
    }
  }

  void _close() {
    if (_entry == null) return;
    _entry?.remove();
    _entry = null;
    if (mounted) setState(() {});
  }

  void _toggle() {
    if (_entry != null) {
      _close();
      return;
    }
    final overlay = Overlay.maybeOf(context);
    if (overlay == null) return;
    // Flip popover upward automatically when the Text card sits near the window bottom.
    var openAbove = false;
    final box = context.findRenderObject();
    final mq = MediaQuery.maybeOf(context);
    if (box is RenderBox && mq != null && box.hasSize) {
      final bottomY = box.localToGlobal(Offset(0, box.size.height)).dy;
      openAbove = (mq.size.height - bottomY) < 320.0 && bottomY > 320.0;
    }
    _entry = OverlayEntry(
      builder: (_) => Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: _close,
            ),
          ),
          CompositedTransformFollower(
            link: _link,
            showWhenUnlinked: false,
            targetAnchor: openAbove
                ? Alignment.topRight
                : Alignment.bottomRight,
            followerAnchor: openAbove
                ? Alignment.bottomRight
                : Alignment.topRight,
            offset: Offset(0, openAbove ? -Shape.s(4) : Shape.s(4)),
            child: ListenableBuilder(
              listenable: widget.doc,
              builder: (_, _) => TextDetailsPopover(
                doc: widget.doc,
                layer: widget.layer,
                scoped: widget.scoped,
                supportedFeatures: widget.supportedFeatures,
                featureNames: widget.featureNames,
                fontFamily: widget.fontFamily,
                fontFile: widget.fontFile,
                slantCell: widget.slantCell,
                avoidPadCell: widget.avoidPadCell,
                palettes: widget.palettes,
                colorKind: widget.colorKind,
                rawFeatures: widget.rawFeatures,
                scopeLabel: widget.scopeLabel,
                onWriteFeatures: widget.onWriteFeatures,
                onApplyBalance: widget.onApplyBalance,
                onRollJitter: widget.onRollJitter,
                loadGlyphs: widget.loadGlyphs,
                onInsertGlyph: widget.onInsertGlyph == null
                    ? null
                    : (gid) {
                        widget.onInsertGlyph!(gid);
                        _close();
                      },
                onClose: _close,
              ),
            ),
          ),
        ],
      ),
    );
    overlay.insert(_entry!);
    setState(() {});
  }

  @override
  void dispose() {
    _entry?.remove();
    _entry = null;
    super.dispose();
  }

  List<String> _activeSummary() {
    final doc = widget.doc;
    final layer = widget.layer;
    final out = <String>[];
    if (widget.scoped) {
      final feats = parseFeatureTokens(widget.rawFeatures ?? '');
      if (feats.isNotEmpty) out.add(feats.take(3).join(' '));
      return out;
    }
    final slant = doc.get(InspectorKey.value('italic')) ?? 0.0;
    final split = (doc.get(InspectorKey.value('split')) ?? 0).round();
    final metrics = (doc.get(InspectorKey.value('metrics')) ?? 0).round();
    final kinsoku = (doc.get(InspectorKey.value('kinsoku')) ?? 0).round();
    final hanging = (doc.get(InspectorKey.value('hanging')) ?? 0) > 0.5;
    final hyphens = (doc.get(InspectorKey.value('hyphens')) ?? 0) > 0.5;
    final autoFit = (doc.get(InspectorKey.value('auto_fit')) ?? 0) > 0.5;
    final locale = (doc.get(InspectorKey.value('text_locale')) ?? 0).round();
    final boxRaw = (doc.strings[InspectorKey.value('box_shape')] ?? '').trim();
    final avoidRaw = (doc.strings[InspectorKey.value('avoid_shape')] ?? '')
        .trim();
    final tabs = parseTabStops(
      doc.strings[InspectorKey.value('tab_stops')] ?? '',
    );
    final feats = parseFeatureTokens(
      doc.strings[InspectorKey.value('font_features')] ?? '',
    );

    if (slant.abs() >= 0.1) out.add('${slant.round()}°');
    if (layer.containsKey('split') && split > 0 && split < 4) {
      out.add(const ['', 'Letters', 'Words', 'Lines'][split]);
    }
    if (layer.containsKey('metrics') && metrics > 0 && metrics < 3) {
      out.add(const ['', 'palt', 'halt'][metrics]);
    }
    if (layer.containsKey('kinsoku') && kinsoku > 0 && kinsoku < 4) {
      out.add(const ['', 'Strict', 'Loose', 'No break'][kinsoku]);
    }
    if (layer.containsKey('hanging') && hanging) out.add('Hang');
    if (layer.containsKey('hyphens') && hyphens) out.add('Hyphen');
    if (layer.containsKey('auto_fit') && autoFit) out.add('Fit');
    if (layer.containsKey('text_locale') && locale > 0 && locale < 6) {
      out.add(const ['Auto', 'JP', 'SC', 'TC', 'KR', 'EN'][locale]);
    }
    if (boxRaw.isNotEmpty && boxRaw != 'rect' && boxRaw != 'none') {
      out.add(boxRaw.length <= 8 ? boxRaw : 'Path');
    }
    if (avoidRaw.isNotEmpty && avoidRaw != 'none') out.add('Avoid');
    if (tabs.isNotEmpty) out.add('${tabs.length}T');
    if (feats.isNotEmpty) out.add(feats.first);
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final doc = widget.doc;
    final hasBg = !widget.scoped && widget.layer.containsKey('text_bg');
    final bgKey = InspectorKey.value('text_bg');
    final bgRaw = (doc.strings[bgKey] ?? '').trim();
    final bgOn = hasBg && bgRaw.isNotEmpty && bgRaw != 'none';
    final bgColor = bgOn ? colorOfHex(bgRaw) : null;
    final summary = _activeSummary();
    final open = _entry != null;

    return Padding(
      padding: EdgeInsets.only(top: Shape.s(5)),
      child: Container(
        height: Shape.z(24),
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(color: const InspectorHairline().rule),
          ),
        ),
        padding: EdgeInsets.only(top: Shape.s(3)),
        child: Row(
          children: [
            if (hasBg)
              Tip(
                bgOn
                    ? 'Backdrop ON ($bgRaw) — click to turn off'
                    : 'Add auto-sizing Backdrop box behind text',
                child: Pressable(
                  key: const ValueKey('text:backdrop:toggle'),
                  tactile: true,
                  onTap: () =>
                      doc.str(bgKey, bgOn ? '' : TextBackdropStrip.defaultHex),
                  builder: (_, hot) {
                    final bg = bgOn
                        ? (hot ? Grey.g100 : Grey.g91)
                        : (hot ? Grey.g20 : null);
                    final ink = bgOn ? Grey.g07 : (hot ? Grey.g95 : Grey.g63);
                    return Container(
                      height: Shape.z(20),
                      padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
                      decoration: BoxDecoration(
                        color: bg,
                        borderRadius: Shape.round(4),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (bgColor != null)
                            Container(
                              width: Shape.z(8),
                              height: Shape.z(8),
                              decoration: BoxDecoration(
                                color: bgColor,
                                borderRadius: Shape.round(2),
                                border: Border.all(
                                  color: Grey.g07.withValues(alpha: 0.45),
                                  width: 0.5,
                                ),
                              ),
                            )
                          else
                            CustomPaint(
                              size: const Size(12, 12),
                              painter: Draw(
                                (c, s) => drawBackdropMark(c, s, ink),
                                ink,
                              ),
                            ),
                          SizedBox(width: Shape.s(4)),
                          Text(
                            'Bg',
                            style: TextStyles.micro(ink).copyWith(
                              fontWeight: bgOn ? FontWeight.w600 : null,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            SizedBox(width: Shape.s(6)),
            Expanded(
              child: CompositedTransformTarget(
                link: _link,
                child: Tip(
                  widget.scoped
                      ? 'OpenType & Glyphs for selection'
                      : 'Type Details — Typesetting, Flow, OpenType & Glyphs',
                  child: Pressable(
                    key: const ValueKey('text:details:open'),
                    tactile: true,
                    onTap: _toggle,
                    builder: (_, hot) => Container(
                      height: Shape.z(20),
                      padding: EdgeInsets.symmetric(horizontal: Shape.s(4)),
                      decoration: BoxDecoration(
                        color: open
                            ? (hot ? Grey.g100 : Grey.g91)
                            : (hot ? Grey.g20 : null),
                        borderRadius: Shape.round(4),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: summary.isEmpty
                                ? (widget.scoped
                                      ? Text(
                                          'OpenType · Glyphs',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyles.micro(
                                            open
                                                ? Grey.g07
                                                : (hot ? Grey.g95 : Grey.g63),
                                          ),
                                        )
                                      : const SizedBox.shrink())
                                : Text(
                                    summary.take(4).join(' · '),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyles.micro(
                                      open
                                          ? Grey.g07
                                          : (hot ? Grey.g95 : Grey.g63),
                                    ),
                                  ),
                          ),
                          SizedBox(width: Shape.s(4)),
                          CustomPaint(
                            size: const Size(14, 14),
                            painter: Draw(
                              (c, s) => drawMoreDots(
                                c,
                                s,
                                open ? Grey.g07 : (hot ? Grey.g95 : Grey.g63),
                              ),
                              (open, hot),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Single Figma-style floating Type Details popover hosting all advanced typography
/// controls in compact, clearly legible tabs (`Type`, `Flow`, `OT`/`OpenType`, `Glyphs`).
class TextDetailsPopover extends StatefulWidget {
  const TextDetailsPopover({
    required this.doc,
    required this.layer,
    required this.scoped,
    required this.supportedFeatures,
    required this.featureNames,
    required this.fontFamily,
    required this.fontFile,
    required this.onClose,
    this.initialTab,
    this.slantCell,
    this.avoidPadCell,
    this.palettes = 0,
    this.colorKind = '',
    this.rawFeatures,
    this.scopeLabel,
    this.onWriteFeatures,
    this.onApplyBalance,
    this.onRollJitter,
    this.loadGlyphs,
    this.onInsertGlyph,
    super.key,
  });

  final InspectorValues doc;
  final Map<String, Parameter> layer;
  final bool scoped;
  final Set<String> supportedFeatures;
  final Map<String, String> featureNames;
  final String? fontFamily;
  final String fontFile;
  final VoidCallback onClose;
  final TextDetailsTab? initialTab;
  final Widget? slantCell;
  final Widget? avoidPadCell;
  final int palettes;
  final String colorKind;
  final String? rawFeatures;
  final String? scopeLabel;
  final ValueChanged<String>? onWriteFeatures;
  final ValueChanged<BalanceRecipe>? onApplyBalance;
  final ValueChanged<int>? onRollJitter;
  final String Function(
    String path, {
    int offset,
    int limit,
    bool unencodedOnly,
  })?
  loadGlyphs;
  final ValueChanged<int>? onInsertGlyph;

  @override
  State<TextDetailsPopover> createState() => _TextDetailsPopoverState();
}

class _TextDetailsPopoverState extends State<TextDetailsPopover> {
  final _focus = FocusNode();
  int _jitterSeed = 5;
  bool _addingTag = false;
  late TextDetailsTab _tab;

  List<TextDetailsTab> _tabs() {
    final hasOt =
        widget.layer.containsKey('font_features') &&
        (exposedOpenTypeTags(widget.supportedFeatures).isNotEmpty ||
            parseFeatureTokens(
              widget.rawFeatures ??
                  widget.doc.strings[InspectorKey.value('font_features')] ??
                  '',
            ).isNotEmpty);
    final hasGlyphs =
        widget.loadGlyphs != null &&
        widget.onInsertGlyph != null &&
        widget.fontFile.isNotEmpty;
    if (widget.scoped) {
      return [
        if (hasOt) TextDetailsTab.openType,
        if (hasGlyphs) TextDetailsTab.glyphs,
        if (!hasOt && !hasGlyphs) TextDetailsTab.openType,
      ];
    }
    return [
      TextDetailsTab.type,
      TextDetailsTab.flow,
      if (hasOt || widget.layer.containsKey('font_features'))
        TextDetailsTab.openType,
      if (hasGlyphs) TextDetailsTab.glyphs,
    ];
  }

  @override
  void initState() {
    super.initState();
    final tabs = _tabs();
    _tab = widget.initialTab != null && tabs.contains(widget.initialTab)
        ? widget.initialTab!
        : tabs.first;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  String _tabLabel(TextDetailsTab t, int count) => switch (t) {
    TextDetailsTab.type => 'Type',
    TextDetailsTab.flow => 'Flow',
    TextDetailsTab.openType => count <= 2 ? 'OpenType' : 'OT',
    TextDetailsTab.glyphs => 'Glyphs',
  };

  @override
  Widget build(BuildContext context) {
    final tabs = _tabs();
    if (!tabs.contains(_tab)) _tab = tabs.first;
    final tabIdx = tabs.indexOf(_tab);

    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: (_, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape &&
            !isAnyImeActive()) {
          widget.onClose();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Container(
        key: const ValueKey('text:details:popover'),
        width: Shape.z(288),
        padding: EdgeInsets.all(Shape.s(8)),
        decoration: BoxDecoration(
          color: WindowTokens.card,
          borderRadius: Shape.round(8),
          border: Border.all(color: Grey.g26),
          boxShadow: WindowTokens.lift,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Segmented(
                    key: const ValueKey('text:details:tabs'),
                    items: [for (final t in tabs) _tabLabel(t, tabs.length)],
                    itemKeys: [
                      for (final t in tabs)
                        ValueKey('text:details:tab:${t.name}'),
                    ],
                    index: tabIdx,
                    subtle: true,
                    compact: true,
                    onChanged: (i) => setState(() => _tab = tabs[i]),
                  ),
                ),
                SizedBox(width: Shape.s(4)),
                IconPress(
                  (ink) =>
                      Glyph(AppGlyphs.close, size: Shape.z(10), color: ink),
                  key: const ValueKey('text:details:close'),
                  onTap: widget.onClose,
                  tip: 'Close (Esc)',
                ),
              ],
            ),
            SizedBox(height: Shape.s(8)),
            switch (_tab) {
              TextDetailsTab.type => _buildTypeTab(context),
              TextDetailsTab.flow => _buildFlowTab(context),
              TextDetailsTab.openType => _buildOpenTypeTab(context),
              TextDetailsTab.glyphs => GlyphPaletteBody(
                fontFile: widget.fontFile,
                loadGlyphs: widget.loadGlyphs!,
                onSelect: widget.onInsertGlyph!,
              ),
            },
          ],
        ),
      ),
    );
  }

  Widget _buildTypeTab(BuildContext context) {
    final doc = widget.doc;
    final layer = widget.layer;
    final hasMetrics = layer.containsKey('metrics');
    final hasKinsoku = layer.containsKey('kinsoku');
    final hasHanging = layer.containsKey('hanging');
    final hasHyphens = layer.containsKey('hyphens');
    final hasAutoFit = layer.containsKey('auto_fit');
    final hasLocale = layer.containsKey('text_locale');
    final hasSplit = layer.containsKey('split');
    final hasPalette = widget.palettes > 1 && layer.containsKey('font_palette');

    final metrics = (doc.get(InspectorKey.value('metrics')) ?? 0).round().clamp(
      0,
      2,
    );
    final kinsoku = (doc.get(InspectorKey.value('kinsoku')) ?? 0).round().clamp(
      0,
      3,
    );
    final hanging = (doc.get(InspectorKey.value('hanging')) ?? 0) > 0.5;
    final hyphens = (doc.get(InspectorKey.value('hyphens')) ?? 0) > 0.5;
    final autoFit = (doc.get(InspectorKey.value('auto_fit')) ?? 0) > 0.5;
    final smartType = doc.flags['text.smart'] ?? false;
    final split = (doc.get(InspectorKey.value('split')) ?? 0).round().clamp(
      0,
      3,
    );
    final locale = (doc.get(InspectorKey.value('text_locale')) ?? 0)
        .round()
        .clamp(0, 5);
    final palette = (doc.get(InspectorKey.value('font_palette')) ?? 0)
        .round()
        .clamp(0, widget.palettes > 0 ? widget.palettes - 1 : 0);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        // 1. 3x2 icon + concise label/state toggles (readable without hover, clear ON/OFF).
        Row(
          children: [
            if (hasMetrics)
              Expanded(
                child: _LabeledToggleTile(
                  key: const ValueKey('text:metrics'),
                  label: const ['Fixed', 'palt', 'halt'][metrics],
                  active: metrics != 0,
                  tip: const [
                    'Metrics: Fixed width (click for proportional palt)',
                    'Metrics: Proportional palt (click for half-width halt)',
                    'Metrics: Half-width halt (click for fixed)',
                  ][metrics],
                  painter: (c, s, ink) => drawMetricsMark(c, s, ink, metrics),
                  onTap: () => doc.set(
                    InspectorKey.value('metrics'),
                    ((metrics + 1) % 3).toDouble(),
                  ),
                ),
              ),
            if (hasKinsoku) ...[
              SizedBox(width: Shape.s(4)),
              Expanded(
                child: _LabeledToggleTile(
                  key: const ValueKey('text:kinsoku'),
                  label: const [
                    'Kinsoku',
                    'Strict',
                    'Loose',
                    'No brk',
                  ][kinsoku],
                  active: kinsoku != 0,
                  tip: const [
                    'Line break (kinsoku): Normal',
                    'Line break (kinsoku): Strict',
                    'Line break (kinsoku): Loose',
                    'Line break (kinsoku): Off',
                  ][kinsoku],
                  painter: drawKinsokuMark,
                  onTap: () => doc.set(
                    InspectorKey.value('kinsoku'),
                    ((kinsoku + 1) % 4).toDouble(),
                  ),
                ),
              ),
            ],
            if (hasHanging) ...[
              SizedBox(width: Shape.s(4)),
              Expanded(
                child: _LabeledToggleTile(
                  key: const ValueKey('text:hanging'),
                  label: 'Hang',
                  active: hanging,
                  tip: hanging
                      ? 'Hanging punctuation ON (、。 hang past margin)'
                      : 'Hanging punctuation OFF',
                  painter: drawHangingMark,
                  onTap: () =>
                      doc.set(InspectorKey.value('hanging'), hanging ? 0 : 1),
                ),
              ),
            ],
          ],
        ),
        SizedBox(height: Shape.s(4)),
        Row(
          children: [
            if (hasHyphens)
              Expanded(
                child: _LabeledToggleTile(
                  key: const ValueKey('text:hyphens'),
                  label: 'Hyphen',
                  active: hyphens,
                  tip: hyphens ? 'Auto hyphenation ON' : 'Auto hyphenation OFF',
                  painter: drawHyphenMark,
                  onTap: () =>
                      doc.set(InspectorKey.value('hyphens'), hyphens ? 0 : 1),
                ),
              ),
            if (hasAutoFit) ...[
              SizedBox(width: Shape.s(4)),
              Expanded(
                child: _LabeledToggleTile(
                  key: const ValueKey('text:auto_fit'),
                  label: 'Auto-fit',
                  active: autoFit,
                  tip: autoFit
                      ? 'Auto-fit ON — shrinks to fit box'
                      : 'Auto-fit OFF — shrink overflowing text to fit box',
                  painter: drawAutoFitMark,
                  onTap: () =>
                      doc.set(InspectorKey.value('auto_fit'), autoFit ? 0 : 1),
                ),
              ),
            ],
            SizedBox(width: Shape.s(4)),
            Expanded(
              child: _LabeledToggleTile(
                key: const ValueKey('text:smart_type'),
                label: 'Smart',
                active: smartType,
                tip: smartType
                    ? 'Smart typography ON (-> →, -- —, --> ⟶, ... …, 1/2 ½)'
                    : 'Smart typography OFF — convert ->, --, ..., 1/2 while typing',
                painter: drawSmartArrowMark,
                onTap: () => doc.flag('text.smart', !smartType),
              ),
            ),
          ],
        ),
        if (widget.slantCell != null) ...[
          SizedBox(height: Shape.s(6)),
          widget.slantCell!,
        ],
        if (hasSplit) ...[
          SizedBox(height: Shape.s(6)),
          Row(
            children: [
              SizedBox(
                width: Shape.z(40),
                child: Text('Split', style: TextStyles.micro(Grey.g63)),
              ),
              Expanded(
                child: _IconBar(
                  groupKey: const ValueKey('text:split'),
                  itemKeyPrefix: 'text:split',
                  index: split,
                  tips: const [
                    'Split: Whole text',
                    'Split: Letters',
                    'Split: Words',
                    'Split: Lines',
                  ],
                  painters: [
                    for (var i = 0; i < 4; i++)
                      (c, s, ink) => drawSplitMark(c, s, ink, i),
                  ],
                  onChanged: (i) =>
                      doc.set(InspectorKey.value('split'), i.toDouble()),
                ),
              ),
            ],
          ),
        ],
        if (hasLocale) ...[
          SizedBox(height: Shape.s(6)),
          Row(
            children: [
              SizedBox(
                width: Shape.z(40),
                child: Text('Locale', style: TextStyles.micro(Grey.g63)),
              ),
              Expanded(
                child: Segmented(
                  key: const ValueKey('text:locale'),
                  items: const ['Auto', 'JP', 'SC', 'TC', 'KR', 'EN'],
                  index: locale,
                  subtle: true,
                  compact: true,
                  onChanged: (i) =>
                      doc.set(InspectorKey.value('text_locale'), i.toDouble()),
                ),
              ),
            ],
          ),
        ],
        if (hasPalette) ...[
          SizedBox(height: Shape.s(6)),
          Tip(
            widget.colorKind.isEmpty
                ? 'Color font palette (OpenType CPAL)'
                : 'Color font palette (${widget.colorKind.toUpperCase()} CPAL)',
            child: Row(
              children: [
                SizedBox(
                  width: Shape.z(40),
                  child: Text('Palette', style: TextStyles.micro(Grey.g63)),
                ),
                Expanded(
                  child: Segmented(
                    key: const ValueKey('text:palette'),
                    items: [
                      for (var i = 0; i < widget.palettes.clamp(2, 6); i++)
                        '${i + 1}',
                    ],
                    index: palette.clamp(0, widget.palettes.clamp(2, 6) - 1),
                    subtle: true,
                    compact: true,
                    onChanged: (i) => doc.set(
                      InspectorKey.value('font_palette'),
                      i.toDouble(),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        if (widget.onApplyBalance != null || widget.onRollJitter != null) ...[
          // Hairline separates persistent state toggles above from one-shot style commands below.
          Container(
            margin: EdgeInsets.symmetric(vertical: Shape.s(7)),
            height: 1,
            color: const InspectorHairline().rule,
          ),
          Wrap(
            spacing: Shape.s(4),
            runSpacing: Shape.s(4),
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (widget.onApplyBalance case final onBal?)
                for (final r in balanceRecipes)
                  Tip(
                    r.tip,
                    child: Chip(
                      key: ValueKey('text:balance:${r.id}'),
                      label: r.label,
                      look: ChipLook.tool,
                      onTap: () => onBal(r),
                    ),
                  ),
              if (widget.onRollJitter case final onJit?)
                JitterDiceButton(
                  face: ((_jitterSeed - 1) % 6) + 1,
                  onRoll: () {
                    final next = _jitterSeed + 1;
                    setState(() => _jitterSeed = next);
                    onJit(next);
                  },
                ),
            ],
          ),
        ],
      ],
    );
  }

  static const _boxPresets = ['', 'circle', 'diamond', 'arch'];
  static const _avoidPresets = ['', 'circle', 'left', 'right'];
  static const _leaderCycle = <String?>[null, '.', '-', '_', '・'];

  static int _presetIndex(String raw, List<String> presets) {
    final s = raw.trim();
    if (s.isEmpty || s.toLowerCase() == 'rect' || s.toLowerCase() == 'none') {
      return 0;
    }
    final hit = presets.indexOf(s.toLowerCase());
    return hit >= 0 ? hit : presets.length;
  }

  static String _leaderDisplay(String? ch) => switch (ch) {
    null || '' => '—',
    '.' => '...',
    '-' => '---',
    '_' => '___',
    '・' => '・・・',
    final c => '$c$c$c',
  };

  Widget _buildFlowTab(BuildContext context) {
    final doc = widget.doc;
    final layer = widget.layer;
    final boxKey = InspectorKey.value('box_shape');
    final avoidKey = InspectorKey.value('avoid_shape');
    final tabsKey = InspectorKey.value('tab_stops');

    final boxRaw = doc.strings[boxKey] ?? '';
    final avoidRaw = doc.strings[avoidKey] ?? '';
    final stops = parseTabStops(doc.strings[tabsKey] ?? '');
    final boxIdx = _presetIndex(boxRaw, _boxPresets);
    final avoidIdx = _presetIndex(avoidRaw, _avoidPresets);

    void writeStops(List<TabStopSpec> next) =>
        doc.str(tabsKey, formatTabStops(next));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (layer.containsKey('box_shape')) ...[
          Row(
            children: [
              SizedBox(
                width: Shape.z(40),
                child: Text('Box', style: TextStyles.micro(Grey.g63)),
              ),
              Expanded(
                child: _IconBar(
                  groupKey: const ValueKey('text:box_shape'),
                  itemKeyPrefix: 'text:box_shape',
                  index: boxIdx,
                  tips: const [
                    'Rectangle box',
                    'Circle box',
                    'Diamond box',
                    'Arch box',
                    'Custom SVG path box',
                  ],
                  painters: [
                    for (var i = 0; i < 5; i++)
                      (c, s, ink) => drawBoxShapeMark(c, s, ink, i),
                  ],
                  onChanged: (i) {
                    if (i < _boxPresets.length) {
                      doc.str(boxKey, _boxPresets[i]);
                    } else if (boxIdx < _boxPresets.length) {
                      doc.str(boxKey, 'M 50 0 L 100 50 L 50 100 L 0 50 Z');
                    }
                  },
                ),
              ),
            ],
          ),
          if (boxIdx == _boxPresets.length) ...[
            SizedBox(height: Shape.s(4)),
            _InlineField(
              fieldKey: const ValueKey('text:box_shape:path'),
              value: boxRaw,
              hint: 'SVG path (M... Z)',
              onDone: (v) => doc.str(boxKey, v),
            ),
          ],
          SizedBox(height: Shape.s(6)),
        ],
        if (layer.containsKey('avoid_shape')) ...[
          Row(
            children: [
              SizedBox(
                width: Shape.z(40),
                child: Text('Avoid', style: TextStyles.micro(Grey.g63)),
              ),
              Expanded(
                child: _IconBar(
                  groupKey: const ValueKey('text:avoid_shape'),
                  itemKeyPrefix: 'text:avoid_shape',
                  index: avoidIdx,
                  tips: const [
                    'No obstacle',
                    'Center circle obstacle',
                    'Left margin obstacle',
                    'Right margin obstacle',
                    'Custom SVG exclusion path',
                  ],
                  painters: [
                    for (var i = 0; i < 5; i++)
                      (c, s, ink) => drawAvoidShapeMark(c, s, ink, i),
                  ],
                  onChanged: (i) {
                    if (i < _avoidPresets.length) {
                      doc.str(avoidKey, _avoidPresets[i]);
                    } else if (avoidIdx < _avoidPresets.length) {
                      doc.str(avoidKey, 'M 30 20 L 70 20 L 70 60 L 30 60 Z');
                    }
                  },
                ),
              ),
            ],
          ),
          if (avoidIdx == _avoidPresets.length) ...[
            SizedBox(height: Shape.s(4)),
            _InlineField(
              fieldKey: const ValueKey('text:avoid_shape:path'),
              value: avoidRaw,
              hint: 'Exclusion SVG path (M... Z)',
              onDone: (v) => doc.str(avoidKey, v),
            ),
          ],
          if (avoidIdx != 0 && widget.avoidPadCell != null) ...[
            SizedBox(height: Shape.s(4)),
            widget.avoidPadCell!,
          ],
          SizedBox(height: Shape.s(8)),
        ],
        if (layer.containsKey('tab_stops')) ...[
          for (var i = 0; i < stops.length; i++) ...[
            if (i > 0) SizedBox(height: Shape.s(3)),
            _TabStopRow(
              index: i,
              stop: stops[i],
              leaderLabel: _leaderDisplay(stops[i].leader),
              onPosChanged: (pos) {
                final next = List<TabStopSpec>.of(stops);
                next[i] = (
                  posEm: pos,
                  align: stops[i].align,
                  leader: stops[i].leader,
                );
                writeStops(next);
              },
              onAlignChanged: (align) {
                final next = List<TabStopSpec>.of(stops);
                next[i] = (
                  posEm: stops[i].posEm,
                  align: align,
                  leader: stops[i].leader,
                );
                writeStops(next);
              },
              onCycleLeader: () {
                final cur = _leaderCycle.indexOf(stops[i].leader);
                final nextLeader =
                    _leaderCycle[(cur + 1) % _leaderCycle.length];
                final next = List<TabStopSpec>.of(stops);
                next[i] = (
                  posEm: stops[i].posEm,
                  align: stops[i].align,
                  leader: nextLeader,
                );
                writeStops(next);
              },
              onRemove: () {
                final next = List<TabStopSpec>.of(stops)..removeAt(i);
                writeStops(next);
              },
            ),
          ],
          SizedBox(height: Shape.s(4)),
          _QuietAddRow(
            key: const ValueKey('text:tabs:add'),
            label: '+ Tab',
            onTap: () {
              final nextPos = stops.isEmpty
                  ? 8.0
                  : (stops.last.posEm + 4.0).clamp(1.0, 60.0);
              writeStops([...stops, (posEm: nextPos, align: 'R', leader: '.')]);
            },
          ),
        ],
      ],
    );
  }

  Widget _buildOpenTypeTab(BuildContext context) {
    final doc = widget.doc;
    final fontFeaturesKey = InspectorKey.value('font_features');
    final raw = widget.rawFeatures ?? doc.strings[fontFeaturesKey] ?? '';
    void write(String next) {
      if (widget.onWriteFeatures case final cb?) {
        cb(next);
      } else {
        doc.str(fontFeaturesKey, next);
      }
    }

    final activeTokens = parseFeatureTokens(raw);
    final activeByTag = {for (final t in activeTokens) featureTagOf(t): t};
    final exposed = exposedOpenTypeTags(widget.supportedFeatures);
    final custom = [
      for (final t in activeTokens)
        if (!exposed.contains(featureTagOf(t))) t,
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.scopeLabel != null) ...[
          Text(
            widget.scopeLabel!,
            style: TextStyles.micro(Accent.ink)
                .copyWith(fontWeight: FontWeight.w600),
          ),
          SizedBox(height: Shape.s(4)),
        ],
        if (exposed.isEmpty && custom.isEmpty)
          Padding(
            padding: EdgeInsets.symmetric(vertical: Shape.s(10)),
            child: Text(
              'No OpenType features in this font',
              textAlign: TextAlign.center,
              style: TextStyles.micro(Grey.g63),
            ),
          )
        else
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: Shape.z(220)),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final tag in exposed)
                    _FeatureCompareRow(
                      key: ValueKey('text:ot:$tag'),
                      tag: tag,
                      token: activeByTag[tag],
                      spec: resolveOtFeatureSpec(tag, widget.featureNames),
                      fontFamily: widget.fontFamily,
                      onTap: () => write(toggleFeatureToken(raw, tag)),
                      onCycleVariant: isMultiVariantFeature(tag)
                          ? () => write(cycleFeatureVariant(raw, tag))
                          : null,
                    ),
                  for (final tok in custom)
                    _FeatureCompareRow(
                      key: ValueKey('text:ot:${featureTagOf(tok)}'),
                      tag: featureTagOf(tok),
                      token: tok,
                      spec: resolveOtFeatureSpec(
                        featureTagOf(tok),
                        widget.featureNames,
                      ),
                      fontFamily: widget.fontFamily,
                      onTap: () =>
                          write(toggleFeatureToken(raw, featureTagOf(tok))),
                      onCycleVariant: isMultiVariantFeature(featureTagOf(tok))
                          ? () => write(
                              cycleFeatureVariant(raw, featureTagOf(tok)),
                            )
                          : null,
                    ),
                ],
              ),
            ),
          ),
        SizedBox(height: Shape.s(4)),
        if (_addingTag)
          Container(
            height: Shape.z(22),
            padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
            decoration: BoxDecoration(
              color: InspectorSkin.well,
              borderRadius: Shape.round(4),
              border: Border.all(color: Accent.ink),
            ),
            alignment: Alignment.centerLeft,
            child: TypedField(
              key: const ValueKey('text:ot:input'),
              text: '',
              take: true,
              standing: true,
              placeholder: 'ss05, -kern, salt=2',
              placeholderStyle: TextStyles.micro(Grey.g63),
              style: TextStyles.micro(Grey.g95),
              cursor: Grey.g95,
              selection: Role.selected.withValues(alpha: 0.4),
              onDone: (said) {
                if (said != null && said.trim().isNotEmpty) {
                  write(addFeatureToken(raw, said));
                }
                if (mounted) setState(() => _addingTag = false);
              },
            ),
          )
        else
          Tip(
            'Add any OpenType tag (e.g. ss05, -kern, cv01=2, salt=3)',
            child: _QuietAddRow(
              key: const ValueKey('text:ot:add'),
              label: '+ Tag',
              onTap: () => setState(() => _addingTag = true),
            ),
          ),
      ],
    );
  }
}

Color _segmentedActiveBg(bool hot) => Grey.light
    ? (hot ? Grey.g10 : Grey.g13)
    : (hot ? Grey.g26 : WindowTokens.raised);

/// Standalone toggle with icon + concise label/state, using monochrome inverted ON fill
/// (matching `ChipLook.tool`) so active vs inactive is unmistakable in both Dark & Light modes.
class _LabeledToggleTile extends StatelessWidget {
  const _LabeledToggleTile({
    required this.label,
    required this.active,
    required this.tip,
    required this.painter,
    required this.onTap,
    super.key,
  });

  final String label;
  final bool active;
  final String tip;
  final void Function(Canvas, Size, Color) painter;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Tip(
    tip,
    child: Pressable(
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
        final iconInk = lightOn
            ? Grey.g07
            : darkOn
            ? Accent.ink
            : (hot ? Grey.g95 : Grey.g56);
        final textInk = lightOn
            ? Grey.g07
            : darkOn
            ? Grey.g95
            : (hot ? Grey.g95 : Grey.g56);
        return Container(
          height: Shape.z(22),
          padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: Shape.round(5),
            border: darkOn
                ? Border.all(color: WindowTokens.segmentEdge, width: 0.75)
                : null,
          ),
          child: Row(
            children: [
              CustomPaint(
                size: const Size(12, 12),
                painter: Draw((c, s) => painter(c, s, iconInk), (
                  iconInk,
                  active,
                )),
              ),
              SizedBox(width: Shape.s(4)),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyles.micro(textInk).copyWith(
                    fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    ),
  );
}

class _IconBar extends StatelessWidget {
  const _IconBar({
    required this.groupKey,
    required this.itemKeyPrefix,
    required this.index,
    required this.tips,
    required this.painters,
    required this.onChanged,
  });

  final Key groupKey;
  final String itemKeyPrefix;
  final int index;
  final List<String> tips;
  final List<void Function(Canvas, Size, Color)> painters;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) => Container(
    key: groupKey,
    height: Shape.z(24),
    padding: const EdgeInsets.all(2),
    decoration: BoxDecoration(
      color: InspectorSkin.well,
      borderRadius: Shape.round(6),
    ),
    child: Row(
      children: [
        for (var i = 0; i < painters.length; i++)
          Expanded(
            child: Tip(
              tips[i],
              child: Pressable(
                key: ValueKey('$itemKeyPrefix:$i'),
                tactile: true,
                onTap: () => onChanged(i),
                builder: (_, hot) {
                  final on = i == index;
                  final ink = on ? Grey.g95 : (hot ? Grey.g95 : Grey.g63);
                  return Container(
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: on
                          ? _segmentedActiveBg(hot)
                          : (hot ? Grey.g20 : null),
                      borderRadius: Shape.round(4),
                      border: on
                          ? Border.all(
                              color: WindowTokens.segmentEdge,
                              width: 0.5,
                              strokeAlign: BorderSide.strokeAlignInside,
                            )
                          : null,
                      boxShadow: on && Grey.light
                          ? [
                              BoxShadow(
                                color: WindowTokens.segmentShadow,
                                offset: const Offset(0, 1),
                                blurRadius: 2,
                              ),
                            ]
                          : null,
                    ),
                    child: CustomPaint(
                      size: const Size(13, 13),
                      painter: Draw((c, s) => painters[i](c, s, ink), (
                        ink,
                        on,
                      )),
                    ),
                  );
                },
              ),
            ),
          ),
      ],
    ),
  );
}

class _IconTogglePair extends StatelessWidget {
  const _IconTogglePair({
    required this.groupKey,
    required this.index,
    required this.tips,
    required this.painters,
    required this.onChanged,
  });

  final Key groupKey;
  final int index;
  final List<String> tips;
  final List<void Function(Canvas, Size, Color)> painters;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: Shape.z(48),
    child: _IconBar(
      groupKey: groupKey,
      itemKeyPrefix: 'text:backdrop:mode',
      index: index,
      tips: tips,
      painters: painters,
      onChanged: onChanged,
    ),
  );
}

class _InlineField extends StatelessWidget {
  const _InlineField({
    required this.fieldKey,
    required this.value,
    required this.hint,
    required this.onDone,
    this.height = 20,
  });

  final Key fieldKey;
  final String value;
  final String hint;
  final double height;
  final ValueChanged<String> onDone;

  @override
  Widget build(BuildContext context) => Container(
    height: Shape.z(height),
    padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
    decoration: BoxDecoration(
      color: InspectorSkin.well,
      borderRadius: Shape.round(4),
      border: Border.all(color: Grey.g26),
    ),
    alignment: Alignment.centerLeft,
    child: TypedField(
      key: fieldKey,
      text: value,
      standing: true,
      placeholder: hint,
      placeholderStyle: TextStyles.micro(Grey.g63),
      style: TextStyles.micro(Grey.g91),
      cursor: Grey.g95,
      selection: Role.selected.withValues(alpha: 0.4),
      onDone: (said) {
        if (said != null) onDone(said.trim());
      },
    ),
  );
}

class _QuietAddRow extends StatelessWidget {
  const _QuietAddRow({required this.label, required this.onTap, super.key});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Pressable(
    onTap: onTap,
    tactile: true,
    builder: (_, hot) => Container(
      height: Shape.z(22),
      alignment: Alignment.centerLeft,
      padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
      decoration: BoxDecoration(
        color: hot ? Grey.g20 : null,
        borderRadius: Shape.round(4),
        border: Border.all(color: hot ? Grey.g38 : Grey.g20),
      ),
      child: Text(label, style: TextStyles.micro(hot ? Grey.g95 : Grey.g63)),
    ),
  );
}

/// Scrubbable + directly editable tab stop position (`8em`):
/// drag horizontally for 0.5em precision or click to type an exact value.
class _TabPosField extends StatefulWidget {
  const _TabPosField({required this.posEm, required this.onChanged, super.key});

  final double posEm;
  final ValueChanged<double> onChanged;

  @override
  State<_TabPosField> createState() => _TabPosFieldState();
}

class _TabPosFieldState extends State<_TabPosField> {
  bool _editing = false;
  double _dragStart = 0;
  double _dragAccum = 0;

  @override
  Widget build(BuildContext context) {
    final numStr = widget.posEm == widget.posEm.roundToDouble()
        ? '${widget.posEm.round()}'
        : widget.posEm.toStringAsFixed(1);
    if (_editing) {
      return Container(
        width: Shape.z(36),
        height: Shape.z(20),
        padding: EdgeInsets.symmetric(horizontal: Shape.s(4)),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: InspectorSkin.well,
          borderRadius: Shape.round(4),
          border: Border.all(color: Accent.ink),
        ),
        child: TypedField(
          text: numStr,
          take: true,
          standing: true,
          align: TextAlign.center,
          style: TextStyles.micro(Grey.g95),
          cursor: Grey.g95,
          selection: Role.selected.withValues(alpha: 0.4),
          onDone: (said) {
            if (said != null) {
              final cleaned = said.trim().replaceAll(RegExp(r'[^0-9.]'), '');
              final parsed = double.tryParse(cleaned);
              if (parsed != null && parsed.isFinite) {
                widget.onChanged(parsed.clamp(0.5, 60.0));
              }
            }
            if (mounted) setState(() => _editing = false);
          },
        ),
      );
    }
    return Tip(
      'Tab position in em — drag horizontally to scrub or click to type',
      child: MouseRegion(
        cursor: SystemMouseCursors.resizeLeftRight,
        child: GestureDetector(
          supportedDevices: pressingDevices,
          onHorizontalDragStart: (_) {
            _dragStart = widget.posEm;
            _dragAccum = 0;
          },
          onHorizontalDragUpdate: (d) {
            _dragAccum += d.delta.dx;
            final stepped = ((_dragStart + _dragAccum * 0.08) * 2).round() / 2;
            widget.onChanged(stepped.clamp(0.5, 60.0));
          },
          onHorizontalDragCancel: () => _dragAccum = 0,
          onTap: () => setState(() => _editing = true),
          child: Container(
            width: Shape.z(36),
            height: Shape.z(20),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: InspectorSkin.well,
              borderRadius: Shape.round(4),
            ),
            child: Text(
              '${numStr}em',
              maxLines: 1,
              overflow: TextOverflow.clip,
              style: TextStyles.micro(Grey.g91),
            ),
          ),
        ),
      ),
    );
  }
}

class _TabStopRow extends StatelessWidget {
  const _TabStopRow({
    required this.index,
    required this.stop,
    required this.leaderLabel,
    required this.onPosChanged,
    required this.onAlignChanged,
    required this.onCycleLeader,
    required this.onRemove,
  });

  final int index;
  final TabStopSpec stop;
  final String leaderLabel;
  final ValueChanged<double> onPosChanged;
  final ValueChanged<String> onAlignChanged;
  final VoidCallback onCycleLeader;
  final VoidCallback onRemove;

  static const _alignCodes = ['L', 'C', 'R', 'D'];
  static const _alignLabels = ['L', 'C', 'R', '.'];

  @override
  Widget build(BuildContext context) {
    final alignIdx = _alignCodes.indexOf(stop.align).clamp(0, 3);
    final hasLeader = stop.leader != null;
    return Row(
      children: [
        _TabPosField(
          key: ValueKey('text:tab:$index:pos'),
          posEm: stop.posEm,
          onChanged: onPosChanged,
        ),
        SizedBox(width: Shape.s(4)),
        Expanded(
          child: Segmented(
            key: ValueKey('text:tab:$index:align'),
            items: _alignLabels,
            index: alignIdx,
            subtle: true,
            compact: true,
            onChanged: (i) => onAlignChanged(_alignCodes[i]),
          ),
        ),
        SizedBox(width: Shape.s(4)),
        Tip(
          'Tab leader — click to cycle (None / ... / --- / ___ / ・・・)',
          child: Pressable(
            key: ValueKey('text:tab:$index:leader'),
            onTap: onCycleLeader,
            tactile: true,
            builder: (_, hot) {
              final darkOn = hasLeader && !Grey.light;
              final lightOn = hasLeader && Grey.light;
              return Container(
                width: Shape.z(36),
                height: Shape.z(20),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: lightOn
                      ? (hot ? Grey.g100 : Grey.g91)
                      : darkOn
                      ? (hot ? Grey.g38 : Grey.g26)
                      : (hot ? Grey.g20 : InspectorSkin.well),
                  borderRadius: Shape.round(4),
                  border: darkOn
                      ? Border.all(color: WindowTokens.segmentEdge, width: 0.75)
                      : null,
                ),
                child: Text(
                  leaderLabel,
                  maxLines: 1,
                  overflow: TextOverflow.clip,
                  style: TextStyles.micro(
                    lightOn
                        ? Grey.g07
                        : darkOn
                        ? Grey.g95
                        : (hot ? Grey.g95 : Grey.g63),
                  ).copyWith(fontWeight: hasLeader ? FontWeight.w600 : null),
                ),
              );
            },
          ),
        ),
        SizedBox(width: Shape.s(2)),
        IconPress(
          (ink) => Text('×', style: TextStyles.micro(ink)),
          key: ValueKey('text:tab:$index:remove'),
          onTap: onRemove,
          tip: 'Remove tab stop',
        ),
      ],
    );
  }
}

class _FeatureCompareRow extends StatelessWidget {
  const _FeatureCompareRow({
    required this.tag,
    required this.token,
    required this.spec,
    required this.fontFamily,
    required this.onTap,
    this.onCycleVariant,
    super.key,
  });

  final String tag;
  final String? token;
  final OtFeatureSpec spec;
  final String? fontFamily;
  final VoidCallback onTap;
  final VoidCallback? onCycleVariant;

  @override
  Widget build(BuildContext context) {
    final active = token != null;
    final offFeatures = [
      FontFeature.disable(tag),
      if (spec.contrastOff case final c?) FontFeature.enable(c),
    ];
    final activeIdx = token != null && token!.contains('=')
        ? (int.tryParse(token!.substring(token!.indexOf('=') + 1)) ?? 1)
        : 1;
    final onFeatures = [
      FontFeature(tag, active ? activeIdx : 1),
      if (spec.contrastOff case final c?) FontFeature.disable(c),
    ];
    final base = TextStyles.name(Grey.g95).copyWith(
      fontFamily: fontFamily,
      fontSize: TextStyles.px(12),
      fontWeight: FontWeight.w400,
      height: 1.1,
    );

    return Pressable(
      onTap: onTap,
      tactile: true,
      builder: (_, hot) => Container(
        height: Shape.z(22),
        padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
        margin: EdgeInsets.only(top: Shape.s(1)),
        decoration: BoxDecoration(
          color: active
              ? (Grey.light
                    ? (hot ? Grey.g20 : InspectorSkin.well)
                    : (hot ? Grey.g26 : WindowTokens.raised))
              : (hot ? Grey.g20 : null),
          borderRadius: Shape.round(4),
        ),
        child: Row(
          children: [
            SizedBox(
              width: Shape.z(56),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      spec.sample,
                      style: base.copyWith(
                        color: Grey.g63,
                        fontFeatures: offFeatures,
                      ),
                    ),
                    Padding(
                      padding: EdgeInsets.symmetric(horizontal: Shape.s(3)),
                      child: Text('→', style: TextStyles.micro(Grey.g63)),
                    ),
                    Text(
                      spec.sample,
                      style: base.copyWith(
                        color: active ? Grey.g100 : Grey.g76,
                        fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                        fontFeatures: onFeatures,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            SizedBox(width: Shape.s(6)),
            Expanded(
              child: Text(
                spec.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyles.micro(
                  active ? Grey.g95 : (hot ? Grey.g91 : Grey.g63),
                ).copyWith(fontWeight: active ? FontWeight.w600 : null),
              ),
            ),
            if (active && onCycleVariant != null)
              Tip(
                'Step alternate variant index (1 → 2 → 3…)',
                child: Pressable(
                  key: ValueKey('text:ot:$tag:step'),
                  tactile: true,
                  onTap: onCycleVariant,
                  builder: (_, h) => Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: Shape.s(5),
                      vertical: Shape.s(1),
                    ),
                    decoration: BoxDecoration(
                      color: Grey.light
                          ? (h ? Grey.g20 : Grey.g13)
                          : (h ? Grey.g38 : InspectorSkin.well),
                      borderRadius: Shape.round(3),
                      border: Border.all(
                        color: WindowTokens.segmentEdge,
                        width: 0.5,
                      ),
                    ),
                    child: Text(
                      token ?? tag,
                      style: TextStyles.micro(h ? Grey.g100 : Accent.ink),
                    ),
                  ),
                ),
              )
            else if (active || hot)
              Text(
                token ?? tag,
                style: TextStyles.micro(active ? Accent.ink : Grey.g63),
              ),
          ],
        ),
      ),
    );
  }
}
