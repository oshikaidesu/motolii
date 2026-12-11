// The home screen's project card: a rounded picture that fills whatever cell the bento gives it, shaded so that it
// stays quiet until it is pointed at or chosen, with its name on the shade.
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:naked_ui/naked_ui.dart'
    show NakedPopover, OverlayAlignment, OverlayPositionConfig, OverlaySide;

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/overlays/action_hints.dart'
    show ActionHint, ActionHintWidgetExt;
import 'package:motolii/widgets/overlays/tip.dart' show Tip;
import 'package:motolii/widgets/painting/app_glyphs.dart';
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/widgets/primitives/controls.dart'
    show Chip, ChipLook, Pressable;
import 'package:motolii/workspace/window/home_project.dart';
import 'package:motolii/storage/media/picture_files.dart' show imageFile;

/// The width of every outline on the home screen.
const homeEdge = 1.5;

/// How far a bounding box's handles reach outside it.
const homeReach = 5.0;

Widget homeButton(String key, String text, bool on, VoidCallback tap) =>
    Padding(
      padding: EdgeInsets.only(left: Shape.s(4)),
      child: Chip(
        key: ValueKey(key),
        label: text,
        on: on,
        onTap: tap,
        look: ChipLook(
          fill: WindowTokens.card,
          onFill: WindowTokens.accent,
          ink: Grey.g91,
          onInk: WindowTokens.onAccent,
          padX: 8,
          padY: 4,
          radius: WindowTokens.radius,
          text: (c) => TextStyles.label(c),
        ),
      ),
    );

/// Small bold heading/tag label style on the home screen (Title Case, crisp tracking).
TextStyle homeCaps(Color c, [double size = 10]) =>
    TextStyles.name(c, size, FontWeight.w700).copyWith(letterSpacing: 0.2);

/// A flat tag, like the name a design tool hangs beside a cursor: [text] in dark ink on a block of [tone].
Widget homeTag(String text, Color tone) => Container(
  padding: EdgeInsets.symmetric(horizontal: Shape.s(8), vertical: Shape.s(4)),
  decoration: BoxDecoration(color: tone, borderRadius: Shape.round(5)),
  child: Text(text, style: homeCaps(WindowTokens.onAccent)),
);

/// The deep shade of [tone] that the home screen quiets a picture with, in place of black.
Color homeDeep(Color tone) => Color.lerp(tone, Grey.g00, .48)!;

/// A light of [tone] laid over a surface from its top-left corner, so that it reads as raised.
Decoration homeSheen(Color tone) => BoxDecoration(
  gradient: LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [tone.withValues(alpha: .28), tone.withValues(alpha: 0)],
    stops: const [0, .7],
  ),
);

/// A shade of [deep] laid over a picture: nothing at the top, nearly solid at the foot, so words read on it.
Decoration homeShade(Color deep) => BoxDecoration(
  gradient: LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [deep.withValues(alpha: 0), deep.withValues(alpha: .94)],
  ),
);

/// The five flat colours the home screen draws with: the brand's three, then two of the layer tones.
List<Color> homeTones() => [
  WindowTokens.usuki,
  WindowTokens.nadeshiko,
  WindowTokens.seiji,
  WindowTokens.toneShape,
  WindowTokens.toneGroup,
];

/// The four handles of a design tool's bounding box, for a `Stack` that does not clip: one on each corner, reaching
/// [homeReach] outside it.
List<Widget> homeHandles() => [
  for (final (right, bottom) in const [
    (false, false),
    (true, false),
    (false, true),
    (true, true),
  ])
    Positioned(
      left: right ? null : -homeReach + 1,
      right: right ? -homeReach + 1 : null,
      top: bottom ? null : -homeReach + 1,
      bottom: bottom ? -homeReach + 1 : null,
      child: Container(
        width: 9,
        height: 9,
        decoration: BoxDecoration(
          color: Grey.g95,
          border: Border.all(color: WindowTokens.accent, width: homeEdge),
        ),
      ),
    ),
];

/// What stands in for a project that saved no picture, as a small poster: one flat shape, and over it the project's
/// first letter, very large and cut off by the frame.
class HomeLetter extends StatelessWidget {
  const HomeLetter({super.key, required this.name, required this.index});
  final String name;

  /// The project's place in the list, which picks the poster's colour.
  final int index;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final tones = homeTones(), tall = box.maxHeight;
      final tone = tones[index % tones.length], deep = homeDeep(tone);
      final letter = name.isNotEmpty ? name.characters.first : '?';
      return ColoredBox(
        color: Color.lerp(tone, Grey.g00, .5)!,
        child: Stack(
          clipBehavior: Clip.hardEdge,
          children: [
            Positioned.fill(
              child: CustomPaint(
                painter: _PosterShape(
                  // The shape follows the name, not the place, so the same colour does not always bring the same shape.
                  (name.length + letter.codeUnitAt(0)) % 5,
                  tone,
                ),
              ),
            ),
            Positioned(
              right: tall * .06,
              bottom: -tall * .2,
              child: Text(
                letter.toUpperCase(),
                style: TextStyles.name(
                  Grey.g95,
                  tall * .92,
                  FontWeight.w900,
                ).copyWith(letterSpacing: 0),
              ),
            ),
            // A shade of its own colour from the left, so the poster does not shout.
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      deep.withValues(alpha: .35),
                      deep.withValues(alpha: 0),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    },
  );
}

/// One of five flat shapes, sized by the frame's height and set toward its right side.
class _PosterShape extends CustomPainter {
  _PosterShape(this.kind, this.tone);
  final int kind;
  final Color tone;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, m = size.height, fill = Paint()..color = tone;
    switch (kind) {
      case 0:
        canvas.drawCircle(Offset(w - .5 * m, .58 * m), .48 * m, fill);
      case 1:
        canvas.drawPath(
          Path()
            ..moveTo(w - 1.05 * m, 1.05 * m)
            ..lineTo(w - .02 * m, 1.05 * m)
            ..lineTo(w - .54 * m, .1 * m)
            ..close(),
          fill,
        );
      case 2:
        canvas.drawCircle(Offset(w, m), .96 * m, fill);
      case 3:
        final mid = Offset(w - .52 * m, .54 * m), burst = Path();
        for (var i = 0; i < 20; i++) {
          final a = i * math.pi / 10 - math.pi / 2;
          final o =
              mid +
              Offset(math.cos(a), math.sin(a)) * (i.isEven ? .56 : .42) * m;
          i == 0 ? burst.moveTo(o.dx, o.dy) : burst.lineTo(o.dx, o.dy);
        }
        canvas.drawPath(burst..close(), fill);
      default:
        canvas.save();
        canvas.translate(w - .52 * m, .52 * m);
        canvas.rotate(.22);
        canvas.drawRect(
          Rect.fromCenter(center: Offset.zero, width: .7 * m, height: .7 * m),
          fill,
        );
        canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_PosterShape old) => old.kind != kind || old.tone != tone;
}

class HomeCard extends StatefulWidget {
  const HomeCard(
    this.d, {
    super.key,
    this.index = 0,
    required this.open,
    required this.picked,
    this.selected = false,
    required this.onTap,
    required this.onOpen,
    required this.onSelect,
    required this.onExport,
    required this.onDuplicate,
    required this.onTrash,
  });
  final HomeProject d;
  final int index;

  /// [open] is the project in the editor now; [selected] is the one the home screen previews.
  final bool open, picked, selected;
  final VoidCallback onTap, onOpen, onSelect, onExport, onDuplicate, onTrash;

  @override
  State<HomeCard> createState() => _HomeCardState();
}

class _HomeCardState extends State<HomeCard> {
  final _menu = MenuController();

  @override
  Widget build(BuildContext context) {
    final d = widget.d;
    final f = d.facts;
    return GestureDetector(
      onSecondaryTapDown: (_) => _menu.isOpen ? _menu.close() : _menu.open(),
      child: Pressable(
        key: ValueKey('home-doc:${d.path}'),
        onTap: widget.onTap,
        builder: (context, hot) {
          final h = hot || _menu.isOpen;
          // A card is quiet until it is pointed at or chosen; then its picture shows at full strength.
          final lit = h || widget.selected;
          final tones = homeTones(),
              deep = homeDeep(tones[widget.index % tones.length]);
          return AnimatedContainer(
            duration: Motion.dur,
            curve: Motion.ease,
            decoration: BoxDecoration(
              color: Grey.g10,
              borderRadius: Shape.round(14),
            ),
            // No outline at rest: the card shows by its own colour. One appears when it is pointed at or chosen.
            foregroundDecoration: BoxDecoration(
              borderRadius: Shape.round(14),
              border: Border.all(
                width: homeEdge,
                color: widget.selected
                    ? WindowTokens.accent
                    : Grey.g100.withValues(alpha: h ? .3 : 0),
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (d.picture != null)
                  Image(image: imageFile(d.picture!), fit: BoxFit.cover)
                else
                  HomeLetter(name: d.name, index: widget.index),

                // The card's own colour, deep, laid over the picture until it is lit.
                AnimatedContainer(
                  duration: Motion.dur,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        deep.withValues(alpha: lit ? 0 : .18),
                        deep.withValues(alpha: lit ? 0 : .0),
                      ],
                    ),
                  ),
                ),

                // The shade the name stands on.
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: 104,
                  child: DecoratedBox(decoration: homeShade(deep)),
                ),
                Positioned(
                  left: Shape.s(14),
                  right: Shape.s(14),
                  bottom: Shape.s(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        d.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyles.name(Grey.g95, 12, FontWeight.w700),
                      ),
                      SizedBox(height: Shape.s(5)),
                      Text(
                        [
                          homeAge(d.changed),
                          if (f != null && f.seconds > 0) homeLength(f.seconds),
                        ].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyles.micro(Grey.g76),
                      ),
                    ],
                  ),
                ),

                if (widget.open)
                  Positioned(
                    left: Shape.s(10),
                    top: Shape.s(10),
                    child: homeTag('Open', WindowTokens.usuki),
                  ),

                if (widget.picked)
                  Positioned(
                    left: Shape.s(10),
                    top: Shape.s(widget.open ? 36 : 10),
                    child: Container(
                      width: Shape.z(20),
                      height: Shape.z(20),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: WindowTokens.accent,
                        shape: BoxShape.circle,
                      ),
                      child: Glyph(
                        AppGlyphs.check,
                        size: Shape.z(12),
                        color: WindowTokens.onAccent,
                      ),
                    ),
                  ),

                Positioned(
                  right: Shape.s(8),
                  top: Shape.s(8),
                  child: HomeProjectMenu(
                    path: d.path,
                    open: widget.open,
                    controller: _menu,
                    visible: h,
                    onOpen: widget.onOpen,
                    onSelect: widget.onSelect,
                    onExport: widget.onExport,
                    onDuplicate: widget.onDuplicate,
                    onTrash: widget.onTrash,
                    onStateChange: () => setState(() {}),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    ).withHints(const [
      ActionHint.lmb('select'),
      ActionHint.dblClick('open'),
      ActionHint.cmd('multiselect'),
      ActionHint.shift('rangeselect'),
      ActionHint.rmb('menu'),
    ]);
  }
}

/// Shared project actions popover (`Open`, `Select`, `Export…`, `Duplicate`, `Trash`)
/// used by both Bento cards and List rows on Home.
class HomeProjectMenu extends StatefulWidget {
  const HomeProjectMenu({
    super.key,
    required this.path,
    required this.open,
    required this.onOpen,
    required this.onSelect,
    required this.onExport,
    required this.onDuplicate,
    required this.onTrash,
    this.controller,
    this.visible = true,
    this.onStateChange,
  });

  final String path;
  final bool open;
  final bool visible;
  final MenuController? controller;
  final VoidCallback onOpen, onSelect, onExport, onDuplicate, onTrash;
  final VoidCallback? onStateChange;

  @override
  State<HomeProjectMenu> createState() => _HomeProjectMenuState();
}

class _HomeProjectMenuState extends State<HomeProjectMenu> {
  late final MenuController _ownMenu = MenuController();
  MenuController get _menu => widget.controller ?? _ownMenu;
  bool _asking = false;

  void _run(VoidCallback action) {
    _menu.close();
    action();
  }

  Widget _menuItem(
    String key,
    String label,
    VoidCallback onTap, {
    bool accent = false,
  }) => Pressable(
    key: ValueKey(key),
    onTap: onTap,
    builder: (_, hot) => Container(
      height: Shape.z(24),
      padding: EdgeInsets.symmetric(horizontal: Shape.s(8)),
      alignment: Alignment.centerLeft,
      decoration: BoxDecoration(
        color: accent
            ? WindowTokens.accent
            : (hot ? WindowTokens.raised : null),
        borderRadius: Shape.round(4),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyles.name(
          accent ? WindowTokens.onAccent : (hot ? Grey.g100 : Grey.g91),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final path = widget.path;
    return NakedPopover(
      controller: _menu,
      positioning: OverlayPositionConfig(
        side: OverlaySide.bottom,
        alignment: OverlayAlignment.end,
        sideOffset: Shape.s(4),
      ),
      onOpen: () {
        setState(() {});
        widget.onStateChange?.call();
      },
      onClose: () {
        setState(() => _asking = false);
        widget.onStateChange?.call();
      },
      popoverBuilder: (context, _) => StatefulBuilder(
        builder: (context, again) => Container(
          width: Shape.z(152),
          padding: EdgeInsets.all(Shape.s(4)),
          decoration: BoxDecoration(
            color: WindowTokens.card,
            borderRadius: Shape.round(8),
            border: Border.all(color: Grey.g26),
            boxShadow: WindowTokens.lift,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: _asking
                ? [
                    Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: Shape.s(8),
                        vertical: Shape.s(4),
                      ),
                      child: Text(
                        'Trash this project?',
                        style: TextStyles.label(Grey.g91),
                      ),
                    ),
                    _menuItem(
                      'home-trash-yes:$path',
                      'Trash',
                      () => _run(widget.onTrash),
                      accent: true,
                    ),
                    _menuItem(
                      'home-trash-no:$path',
                      'Cancel',
                      () => again(() => _asking = false),
                    ),
                  ]
                : [
                    _menuItem(
                      'home-open:$path',
                      'Open',
                      () => _run(widget.onOpen),
                    ),
                    _menuItem(
                      'home-select:$path',
                      'Select',
                      () => _run(widget.onSelect),
                    ),
                    _menuItem(
                      'home-export:$path',
                      'Export…',
                      () => _run(widget.onExport),
                    ),
                    _menuItem(
                      'home-duplicate:$path',
                      'Duplicate',
                      () => _run(widget.onDuplicate),
                    ),
                    if (!widget.open) ...[
                      Padding(
                        padding: EdgeInsets.symmetric(vertical: Shape.s(3)),
                        child: SizedBox(
                          height: 1,
                          child: ColoredBox(color: WindowTokens.line),
                        ),
                      ),
                      _menuItem(
                        'home-trash:$path',
                        'Trash',
                        () => again(() => _asking = true),
                      ),
                    ],
                  ],
          ),
        ),
      ),
      builder: (_, st, _) => Opacity(
        opacity: widget.visible || st.isOpen ? 1 : 0,
        child: IgnorePointer(
          ignoring: !widget.visible && !st.isOpen,
          child: Tip(
            'Project actions',
            child: Semantics(
              label: 'Project actions',
              button: true,
              child: Container(
                width: Shape.z(26),
                height: Shape.z(26),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: Grey.g00.withValues(
                    alpha: st.isHovered || st.isOpen ? .8 : .6,
                  ),
                  shape: BoxShape.circle,
                ),
                child: Glyph(
                  AppGlyphs.more,
                  size: Shape.z(12),
                  color: Grey.g91,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
