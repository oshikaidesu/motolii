// A font's dot on the Fonts shelf's map.
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;
import 'package:motolii/workspace/dock/fonts/font_commands.dart';
import 'package:motolii/workspace/dock/fonts/font_file.dart';
import 'package:motolii/workspace/dock/fonts/fonts_controller.dart';
import 'package:motolii/workspace/dock/map/shelf_map.dart';
import 'package:motolii/workspace/dock/common/shelf_context.dart';
import 'package:motolii/workspace/dock/common/tile_colors.dart';
import 'package:motolii/workspace/state/layer.dart' show LayerKind;

/// A font's dot on the map, inked by where it lies on the [map] (see [ShelfMap.paletteOf]).
/// Unlike the effect thumbnails, a word is a single ink, so colour can tell which island of fonts it belongs to.
/// FontMap colours fonts by category in the same way.
class FontDot extends StatefulWidget {
  /// The dot of the font [f] on the shelf [c].
  const FontDot(this.f, this.c, this.controller, {super.key, this.map});

  /// The font the dot stands for.
  final FontFile f;

  /// The shelf as it is built now.
  final ShelfContext c;

  /// What the shelf keeps between builds: the dots the engine drew and their images.
  final FontsController controller;

  /// The map the dot lies on; its place there gives the dot its colour. Null draws it in one ink.
  final ShelfMap? map;
  @override
  State<FontDot> createState() => _FontDotState();
}

class _FontDotState extends State<FontDot> {
  DateTime? _lastTapAt;

  @override
  void didUpdateWidget(FontDot old) {
    super.didUpdateWidget(old);
    if (old.f.family != widget.f.family || old.f.path != widget.f.path) {
      _lastTapAt = null;
    }
  }

  void _make(String p, Uint8List g) {
    final rgba = Uint8List(g.length * 4);
    for (var i = 0; i < g.length; i++) {
      rgba.setRange(i * 4, i * 4 + 4, [g[i], g[i], g[i], g[i]]); // The pixels are premultiplied white. Without that Flutter showed white boxes.
    }
    ui.decodeImageFromPixels(
      rgba,
      fontDotSize.$1,
      fontDotSize.$2,
      ui.PixelFormat.rgba8888,
      (image) {
        if (widget.controller.isDisposed) {
          image.dispose();
          return;
        }
        // Flutter's own decoder turns the pixels into an image.
        widget.controller.dotImages[p] = image;
        if (mounted) setState(() {});
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final f = widget.f, c = widget.c, sel = c.sel == f.family;
    final controller = widget.controller,
        commands = FontCommands(c, controller);
    if ((f.path, controller.dotsDrawn[f.path]) case (final p?, final g?)
        when controller.dotsMaking.add(p)) {
      _make(p, g);
    }
    final onText = c.ws.layer?.kind == LayerKind.text;
    // Timestamp double-click tracking avoids Flutter's 300ms arena delay on single tap.
    return Pressable(
      onTap: () {
        if (onText) {
          _lastTapAt = null;
          c.pick(f.family);
          commands.setFont(f);
          return;
        }
        final now = DateTime.now();
        final isDouble =
            _lastTapAt != null &&
            now.difference(_lastTapAt!) <= kDoubleTapTimeout;
        if (isDouble) {
          _lastTapAt = null;
          c.pick(f.family);
          commands.setFont(f);
          return;
        }
        _lastTapAt = now;
        c.pick(f.family);
      },
      builder: (context, h) => Container(
        padding: EdgeInsets.symmetric(
          horizontal: Shape.s(2),
          vertical: Shape.s(1),
        ),
        color: dockFill(sel, h, WindowTokens.raised),
        child: switch (widget.map) {
          final map? => ValueListenableBuilder(
            valueListenable: map.places,
            builder: (context, at, _) {
              final raw = map.paletteOf(at)[f.path] ?? Grey.g95;
              // Lift contrast so tiny font dots stay crisp and legible on dark surfaces.
              final bright = Color.lerp(raw, Grey.g95, 0.48)!;
              return RawImage(
                image: controller.dotImages[f.path],
                color: TextStyles.ink(dockInk(sel, bright)),
                colorBlendMode: BlendMode.modulate,
                fit: BoxFit.contain,
              );
            },
          ),
          null => RawImage(
            image: controller.dotImages[f.path],
            color: TextStyles.ink(dockInk(sel, Grey.g95)),
            colorBlendMode: BlendMode.modulate,
            fit: BoxFit.contain,
          ),
        },
      ),
    );
  }
}
