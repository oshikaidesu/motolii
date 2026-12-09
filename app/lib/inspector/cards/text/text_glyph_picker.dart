// Alternate glyph picker strip & embeddable Glyph Palette grid for the Text card.
// Renders real font outlines (`skrifa` normalized SVG paths) identically across
// macOS, Windows, and Linux — including unencoded glyphs with no Unicode codepoint.
import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/controls/well_pill.dart' show maybeTip;
import 'package:motolii/inspector/cards/text/text_meta.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/primitives/controls.dart'
    show Pressable, Segmented;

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

/// Embeddable Glyph Palette body browsing all glyphs and Unicode-unencoded glyphs
/// in the active font for direct GID insertion (hosted inside `TextDetailsPopover`).
class GlyphPaletteBody extends StatefulWidget {
  const GlyphPaletteBody({
    required this.fontFile,
    required this.loadGlyphs,
    required this.onSelect,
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
  final ValueChanged<int> onSelect;

  @override
  State<GlyphPaletteBody> createState() => _GlyphPaletteBodyState();
}

class _GlyphPaletteBodyState extends State<GlyphPaletteBody> {
  static const _pageSize = 36;
  bool _unencodedOnly = true;
  int _offset = 0;

  @override
  void didUpdateWidget(covariant GlyphPaletteBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.fontFile != widget.fontFile) _offset = 0;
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
    return Column(
      key: const ValueKey('text:glyphs:body'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Segmented(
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
            constraints: BoxConstraints(maxHeight: Shape.z(196)),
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
    );
  }
}
