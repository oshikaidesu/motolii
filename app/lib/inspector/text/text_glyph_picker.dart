// Alternate glyph picker strip & floating Glyph Palette popover for the Text card.
// Renders real font outlines (`skrifa` normalized SVG paths) identically across
// macOS, Windows, and Linux — including unencoded glyphs with no Unicode codepoint.
import 'package:flutter/services.dart' show KeyDownEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/controls/well_pill.dart' show maybeTip;
import 'package:motolii/inspector/text/text_meta.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/controls.dart'
    show IconPress, Pressable, Segmented;
import 'package:motolii/widgets/disclosure_triangle.dart';

/// Parses a normalized `[0, 1000]` `M / L / Q / C / Z` SVG outline emitted by
/// `engine/community/css/text_glyphs.rs` into a Flutter [Path].
Path parseNormalizedGlyphPath(String svg) {
  final path = Path();
  if (svg.isEmpty) return path;
  final tokens = RegExp(r'[MLQCZ]|[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?')
      .allMatches(svg)
      .map((m) => m[0]!)
      .toList();
  var i = 0;
  double num() => i < tokens.length ? (double.tryParse(tokens[i++]) ?? 0) : 0;
  while (i < tokens.length) {
    final cmd = tokens[i++];
    switch (cmd) {
      case 'M':
        path.moveTo(num(), num());
      case 'L':
        path.lineTo(num(), num());
      case 'Q':
        path.quadraticBezierTo(num(), num(), num(), num());
      case 'C':
        path.cubicTo(num(), num(), num(), num(), num(), num());
      case 'Z':
        path.close();
      default:
        break;
    }
  }
  return path;
}

/// Paints a normalized `[0, 1000]` glyph outline cleanly scaled to the widget box.
class SvgGlyphPainter extends CustomPainter {
  SvgGlyphPainter(this.svgPath, this.color);

  final String svgPath;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (svgPath.isEmpty || size.isEmpty) return;
    final path = parseNormalizedGlyphPath(svgPath);
    final side = size.shortestSide;
    final scale = side / 1000.0;
    canvas.save();
    canvas.translate((size.width - side) * 0.5, (size.height - side) * 0.5);
    canvas.scale(scale, scale);
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.fill
        ..isAntiAlias = true,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(SvgGlyphPainter old) =>
      old.svgPath != svgPath || old.color != color;
}

/// Quiet single-row strip shown below the Font row whenever the selected
/// character(s) have OpenType alternate glyphs (`aalt`/`salt`/`ssXX`/`cvXX`/`jpXX`/`dlig`).
class TextAlternatesStrip extends StatelessWidget {
  const TextAlternatesStrip({
    required this.alternates,
    required this.activeCss,
    required this.onPick,
    super.key,
  });

  final List<FontAlternate> alternates;
  final String? activeCss;
  final ValueChanged<FontAlternate> onPick;

  bool _isSelected(FontAlternate alt) {
    final css = activeCss ?? '';
    final tokens = parseFeatureTokens(css);
    if (alt.tag == 'default') {
      final altTags = {
        for (final a in alternates)
          if (a.tag != 'default') a.tag,
      };
      return tokens.every((t) => !altTags.contains(featureTagOf(t)));
    }
    final want = alt.index <= 1 ? alt.tag : '${alt.tag}=${alt.index}';
    return tokens.contains(want) ||
        (alt.index == 1 && tokens.contains('${alt.tag}=1'));
  }

  @override
  Widget build(BuildContext context) {
    if (alternates.length < 2) return const SizedBox.shrink();
    return SizedBox(
      key: const ValueKey('text:alternates'),
      height: Shape.z(30),
      child: Row(
        children: [
          SizedBox(
            width: Shape.z(24),
            child: Text('Alt', style: TextStyles.micro(Grey.g63)),
          ),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (var i = 0; i < alternates.length; i++) ...[
                    if (i > 0) SizedBox(width: Shape.s(3)),
                    _AlternateTile(
                      alt: alternates[i],
                      selected: _isSelected(alternates[i]),
                      onTap: () => onPick(alternates[i]),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AlternateTile extends StatelessWidget {
  const _AlternateTile({
    required this.alt,
    required this.selected,
    required this.onTap,
  });

  final FontAlternate alt;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tip = alt.tag == 'default'
        ? 'Default glyph (GID #${alt.gid})'
        : '${alt.tag}=${alt.index} (GID #${alt.gid})';
    return maybeTip(
      context,
      tip,
      Pressable(
        key: ValueKey('text:alt:${alt.tag}:${alt.index}'),
        onTap: onTap,
        tactile: true,
        builder: (_, hot) => Container(
          width: Shape.z(28),
          height: Shape.z(28),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected
                ? (Grey.light ? Grey.g13 : WindowTokens.raised)
                : (hot ? Grey.g20 : null),
            borderRadius: Shape.round(5),
            border: selected ? Border.all(color: Accent.ink) : null,
          ),
          child: SizedBox(
            width: Shape.z(20),
            height: Shape.z(20),
            child: CustomPaint(
              painter: SvgGlyphPainter(
                alt.svgPath,
                selected ? Grey.g100 : (hot ? Grey.g100 : Grey.g76),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Quiet `Glyphs` action button that opens a floating Popover browsing all glyphs
/// and Unicode-unencoded glyphs in the active font for direct GID insertion.
class GlyphPaletteTrigger extends StatefulWidget {
  const GlyphPaletteTrigger({
    required this.fontFile,
    required this.loadGlyphs,
    required this.onInsertGlyph,
    super.key,
  });

  final String fontFile;
  final String Function(
    String path, {
    int offset,
    int limit,
    bool unencodedOnly,
  })
  loadGlyphs;
  final ValueChanged<int> onInsertGlyph;

  @override
  State<GlyphPaletteTrigger> createState() => _GlyphPaletteTriggerState();
}

class _GlyphPaletteTriggerState extends State<GlyphPaletteTrigger> {
  final _link = LayerLink();
  OverlayEntry? _entry;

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
            targetAnchor: Alignment.bottomRight,
            followerAnchor: Alignment.topRight,
            offset: Offset(0, Shape.s(4)),
            child: _GlyphPalettePopover(
              fontFile: widget.fontFile,
              loadGlyphs: widget.loadGlyphs,
              onSelect: (gid) {
                widget.onInsertGlyph(gid);
                _close();
              },
              onClose: _close,
            ),
          ),
        ],
      ),
    );
    overlay.insert(_entry!);
    setState(() {});
  }

  @override
  void didUpdateWidget(covariant GlyphPaletteTrigger oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.fontFile != widget.fontFile) _close();
  }

  @override
  void dispose() {
    _entry?.remove();
    _entry = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CompositedTransformTarget(
    link: _link,
    child: maybeTip(
      context,
      'Glyph Palette — browse & insert unencoded glyphs by GID',
      Pressable(
        key: const ValueKey('text:glyphs:open'),
        onTap: _toggle,
        tactile: true,
        builder: (_, hot) => Padding(
          padding: EdgeInsets.symmetric(
            horizontal: Shape.s(4),
            vertical: Shape.s(2),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Glyphs',
                style: TextStyles.micro(
                  hot || _entry != null ? Grey.g95 : Grey.g63,
                ),
              ),
              SizedBox(width: Shape.s(2)),
              DisclosureTriangle(
                open: _entry != null,
                hot: hot || _entry != null,
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _GlyphPalettePopover extends StatefulWidget {
  const _GlyphPalettePopover({
    required this.fontFile,
    required this.loadGlyphs,
    required this.onSelect,
    required this.onClose,
  });

  final String fontFile;
  final String Function(
    String path, {
    int offset,
    int limit,
    bool unencodedOnly,
  })
  loadGlyphs;
  final ValueChanged<int> onSelect;
  final VoidCallback onClose;

  @override
  State<_GlyphPalettePopover> createState() => _GlyphPalettePopoverState();
}

class _GlyphPalettePopoverState extends State<_GlyphPalettePopover> {
  static const _pageSize = 36;
  final _focus = FocusNode();
  bool _unencodedOnly = true;
  int _offset = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void didUpdateWidget(covariant _GlyphPalettePopover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.fontFile != widget.fontFile) _offset = 0;
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  FontGlyphPage _readPage() => parseFontGlyphs(
    widget.loadGlyphs(
      widget.fontFile,
      offset: _offset,
      limit: _pageSize,
      unencodedOnly: _unencodedOnly,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final page = _readPage();
    final hasPrev = _offset > 0;
    final hasNext = _offset + _pageSize < page.total;
    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: (_, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape) {
          widget.onClose();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Container(
        key: const ValueKey('text:glyphs:popover'),
        width: Shape.z(248),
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
                    key: const ValueKey('text:glyphs:mode'),
                    items: ['Unencoded (${page.unencoded})', 'All'],
                    index: _unencodedOnly ? 0 : 1,
                    subtle: true,
                    compact: true,
                    onChanged: (i) => setState(() {
                      _unencodedOnly = i == 0;
                      _offset = 0;
                    }),
                  ),
                ),
                SizedBox(width: Shape.s(4)),
                IconPress(
                  (ink) => Text('×', style: TextStyles.name(ink)),
                  key: const ValueKey('text:glyphs:close'),
                  onTap: widget.onClose,
                  tip: 'Close (Esc)',
                ),
              ],
            ),
            SizedBox(height: Shape.s(6)),
            if (page.glyphs.isEmpty)
              Padding(
                padding: EdgeInsets.symmetric(vertical: Shape.s(18)),
                child: Text(
                  _unencodedOnly
                      ? 'No unencoded glyphs in this font'
                      : 'No drawable glyphs found',
                  textAlign: TextAlign.center,
                  style: TextStyles.micro(Grey.g63),
                ),
              )
            else
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: Shape.z(200)),
                child: GridView.builder(
                  padding: EdgeInsets.zero,
                  shrinkWrap: true,
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 6,
                    mainAxisSpacing: 2,
                    crossAxisSpacing: 2,
                  ),
                  itemCount: page.glyphs.length,
                  itemBuilder: (_, i) {
                    final g = page.glyphs[i];
                    final tip = g.codepointHex != null
                        ? 'U+${g.codepointHex} · GID #${g.gid}'
                        : 'Unencoded · GID #${g.gid}';
                    return maybeTip(
                      context,
                      tip,
                      Pressable(
                        key: ValueKey('text:glyph:${g.gid}'),
                        onTap: () => widget.onSelect(g.gid),
                        tactile: true,
                        builder: (_, hot) => Container(
                          padding: EdgeInsets.all(Shape.s(5)),
                          decoration: BoxDecoration(
                            color: hot ? WindowTokens.raised : null,
                            borderRadius: Shape.round(4),
                          ),
                          child: CustomPaint(
                            painter: SvgGlyphPainter(
                              g.svgPath,
                              hot ? Grey.g100 : Grey.g91,
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            if (hasPrev || hasNext) ...[
              SizedBox(height: Shape.s(6)),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Pressable(
                    key: const ValueKey('text:glyphs:prev'),
                    tactile: true,
                    onTap: hasPrev
                        ? () => setState(
                            () => _offset = (_offset - _pageSize).clamp(
                              0,
                              page.total,
                            ),
                          )
                        : null,
                    builder: (_, hot) => Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: Shape.s(6),
                        vertical: Shape.s(3),
                      ),
                      child: Text(
                        '← Prev',
                        style: TextStyles.micro(
                          hasPrev ? (hot ? Grey.g95 : Grey.g63) : Grey.g44,
                        ),
                      ),
                    ),
                  ),
                  Text(
                    '${_offset + 1}–${(_offset + page.glyphs.length).clamp(0, page.total)} / ${page.total}',
                    style: TextStyles.micro(Grey.g63),
                  ),
                  Pressable(
                    key: const ValueKey('text:glyphs:next'),
                    tactile: true,
                    onTap: hasNext
                        ? () => setState(() => _offset += _pageSize)
                        : null,
                    builder: (_, hot) => Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: Shape.s(6),
                        vertical: Shape.s(3),
                      ),
                      child: Text(
                        'Next →',
                        style: TextStyles.micro(
                          hasNext ? (hot ? Grey.g95 : Grey.g63) : Grey.g44,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
