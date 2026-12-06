// What the Colors shelf asks the engine to do: give a layer, some letters or the next layer drawn a color or a gradient.
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/hex_color.dart' show colorOfRgb;
import 'package:motolii/inspector/text/text_ranges.dart';
import 'package:motolii/widgets/text_gestures.dart'
    show textClassPicked, wordsPicked;
import 'package:motolii/workspace/dock/colors/color_palette.dart';
import 'package:motolii/workspace/dock/colors/colors_controller.dart';
import 'package:motolii/workspace/dock/colors/gradient_stops.dart';
import 'package:motolii/workspace/shelf/shelf_context.dart';
import 'package:motolii/workspace/state/layers/layer_edits.dart';

class ColorCommands {
  ColorCommands(this.c, this.colors);

  ShelfContext c;
  ColorsController colors;

  /// Updates the current build context without resetting an in-progress drag.
  void sync(ShelfContext nextC, ColorsController nextColors) {
    c = nextC;
    colors = nextColors;
  }

  /// Finishes any open live drag when the shelf unmounts.
  void dispose() {
    if (_dragged) endUndoStep();
  }

  /// The selected letters in the text layer, or null.
  ({int start, int count})? lettersPicked(int? t) {
    if (t == null || wordOf(c.ws, t, 'kind') != 'text') return null;
    return pickedLetters(wordOf(c.ws, t, 'text'), wordsPicked.value);
  }

  /// Active composite character class for the text layer (when no explicit range is selected), or null.
  String? classPicked(int? t) {
    if (t == null || wordOf(c.ws, t, 'kind') != 'text') return null;
    if (lettersPicked(t) != null) return null;
    final cls = textClassPicked.value;
    return (cls != null && cls.isNotEmpty) ? cls : null;
  }

  /// Colors selected letters via text_styles CSS color.
  void _fillLetters(int t, ({int start, int count}) at, String word) {
    final styles = styleRange(
      wordOf(c.ws, t, 'text_styles'),
      at.start,
      at.count,
      'color',
      '#$word',
    );
    c.ws.after(
      sayWord(c.ws, t, 'text_styles', styles),
      (done, why) => c.set(
        () => done ? c.mem.trouble.remove('fill') : c.mem.trouble['fill'] = why,
      ),
    );
  }

  /// Colors a composite character class (`@hiragana`, `@digit`, etc.) via text_styles CSS color.
  void _fillClass(int t, String cls, String word) {
    final styles = styleClass(
      wordOf(c.ws, t, 'text_styles'),
      cls,
      'color',
      '#$word',
    );
    c.ws.after(
      sayWord(c.ws, t, 'text_styles', styles),
      (done, why) => c.set(
        () => done ? c.mem.trouble.remove('fill') : c.mem.trouble['fill'] = why,
      ),
    );
  }

  /// Sets the fill to [word]. During a wheel drag, held in engine memory
  /// (zero SQLite writes) and committed as one undo step on [endUndoStep].
  void fill(String word) {
    final t = colored, prop = c.ws.aim ?? 'fill';
    // Selected letters or composite character class inside a text layer are coloured via text_styles CSS.
    if (prop == 'fill' && RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(word)) {
      if (lettersPicked(t) case final at?) {
        void apply() => _fillLetters(t!, at, word.toLowerCase());
        return _dragged
            ? c.ws.live.move((_) {
                apply();
                return [t!];
              })
            : apply();
      }
      if (classPicked(t) case final cls?) {
        void apply() => _fillClass(t!, cls, word.toLowerCase());
        return _dragged
            ? c.ws.live.move((_) {
                apply();
                return [t!];
              })
            : apply();
      }
    }
    void keepInk() {
      if (prop == 'fill') c.ws.ink = word;
      if (prop == 'stroke') c.ws.edge = word;
    }

    // No layer selected: set the drawing tools' ink/edge directly.
    if (t == null && (prop == 'fill' || prop == 'stroke')) {
      c.set(() {
        c.mem.trouble.remove('fill');
        keepInk();
      });
      c.ws.reread();
      return;
    }
    // A stroke colored while width is 0 gets width 6 automatically.
    final isStroke = prop == 'stroke' || prop.endsWith(':stroke');
    final widthProp = !isStroke
        ? ''
        : prop == 'stroke'
        ? 'stroke_width'
        : '${prop.substring(0, prop.length - 6)}stroke_width';
    final addWidth =
        isStroke &&
        t != null &&
        word.isNotEmpty &&
        word != 'none' &&
        (valueOf(c.ws, t, widthProp, 0) ?? 0) <= 0;
    final peers = t != null && c.ws.many.length > 1 && c.ws.many.contains(t)
        ? [
            for (final other in c.ws.many)
              if (other != t) other,
          ]
        : const <int>[];
    if (_dragged) {
      c.ws.live.hold(t ?? 0, scrub: true, peers: peers);
      if (addWidth) c.ws.live.update(widthProp, 6);
      // Defer persisting ink/edge to endUndoStep so drag frames do zero SQLite writes.
      if (t != null && (prop == 'fill' || prop == 'stroke')) {
        _pendingInk = (prop, word);
      }
      c.ws.live.updateWord(prop, word);
      return;
    }
    final batch = addWidth || peers.isNotEmpty;
    if (batch) groupBegin(c.ws);
    final said = sayWord(c.ws, t ?? 0, prop, word);
    if (addWidth) setNumber(c.ws, t, widthProp, 6);
    for (final o in peers) {
      sayWord(c.ws, o, prop, word);
      if (isStroke &&
          word.isNotEmpty &&
          word != 'none' &&
          (valueOf(c.ws, o, widthProp, 0) ?? 0) <= 0) {
        setNumber(c.ws, o, widthProp, 6);
      }
    }
    c.ws.after(
      batch ? groupEnd(c.ws) : said,
      (done, why) => c.set(() {
        if (done && t != null) keepInk();
        done ? c.mem.trouble.remove('fill') : c.mem.trouble['fill'] = why;
      }),
    );
  }

  /// Layer kinds that have no fill/stroke property (selecting one targets drawing ink for new layers instead).
  static const _noFillKinds = <String>{
    'video',
    'image',
    'audio',
    'camera',
    'light',
    'environment',
    'group',
    'behaviour',
  };

  /// The selected layer when it accepts the aimed color property, or null to color new layers cleanly.
  int? get colored {
    final t = c.ws.selected;
    if (t == null || soundLayer(c.ws, t)) return null;
    final aim = c.ws.aim ?? 'fill';
    if (aim == 'fill' || aim == 'stroke') {
      final kind = wordOf(c.ws, t, 'kind');
      if (_noFillKinds.contains(kind)) return null;
    }
    return t;
  }

  /// Current value of the target property.
  String get paintNow {
    final t = colored, aim = c.ws.aim ?? 'fill';
    if (t != null) return wordOf(c.ws, t, aim);
    if (aim == 'fill' || aim == 'stroke') {
      return aim == 'stroke' ? c.ws.edge : c.ws.ink;
    }
    return wordOf(c.ws, 0, aim);
  }

  /// Applies a color to the target. When [solid] is true (preset/recent click),
  /// replaces a gradient with solid unless the user explicitly clicked a
  /// gradient stop (`colors.stopPicked`), in which case it edits that stop.
  void takeColor(Color col, {bool solid = false}) {
    colors.rememberRecent(col);
    final hex = hexOfColor(col).substring(1).toLowerCase();
    final stops = stopsIn(paintNow);
    if ((solid && !colors.stopPicked) || stops.length < 2) {
      colors.stopPicked = false;
      colors.wheelColor.value = HSVColor.fromColor(col);
      colors.wheelFrom = '';
      return fill(hex);
    }
    final idx = colors.stop.clamp(0, stops.length - 1);
    final next = [...stops];
    next[idx] = (col, stops[idx].$2);
    colors.wheelColor.value = HSVColor.fromColor(col);
    colors.wheelFrom = '';
    fill(wordOfStops(next));
  }

  /// The Mac's eyedropper (NSColorSampler).
  Future<void> sample() async {
    final hex = await const MethodChannel('motolii/sampler')
        .invokeMethod<String>('sample');
    final parsed = hex == null ? null : int.tryParse(hex, radix: 16);
    if (parsed == null) return;
    final col = colorOfRgb(parsed);
    colors.wheelColor.value = HSVColor.fromColor(col);
    takeColor(col);
  }

  static bool _usesGradientBlend(String name) =>
      name == 'fill' ||
      name == 'stroke' ||
      name == 'background' ||
      name.endsWith(':stroke');

  int? _blendLayer(String name) => !_usesGradientBlend(name)
      ? null
      : name == 'background'
      ? colored ?? 0
      : colored;

  /// Puts a gradient on the target. One undo step.
  void putGradient(List<Color> cs, String blend, [List<double>? at]) {
    colors.stopPicked = false;
    final t = _blendLayer(c.ws.aim ?? 'fill');
    final word = at != null && at.length == cs.length
        ? wordOfStops([for (var i = 0; i < cs.length; i++) (cs[i], at[i])])
        : [for (final k in cs) hexOfColor(k).substring(1).toLowerCase()]
              .join(' ');
    if (t == null) {
      c.ws.inkBlend = blend;
      return fill(word);
    }
    groupBegin(c.ws);
    fill(word);
    sayWord(c.ws, t, 'gradient_blend', blend);
    c.ws.after(groupEnd(c.ws));
  }

  /// Current gradient_blend. Unset = 'rgb'.
  String get blendNow {
    final t = _blendLayer(c.ws.aim ?? 'fill'),
        w = t != null ? wordOf(c.ws, t, 'gradient_blend') : c.ws.inkBlend;
    return w.isEmpty ? 'rgb' : w;
  }

  /// Saves the current color (or gradient) to the user's palette.
  void keepNow() {
    final stops = stopsIn(paintNow);
    stops.length > 1
        ? colors.saved.gradients.insert(
            0,
            ShelfGradient(
              'Gradient ${colors.saved.gradients.length + 1}',
              [for (final s in stops) s.$1],
              at: [for (final s in stops) s.$2],
              blend: blendNow,
              saved: true,
            ),
          )
        : colors.saved.colors.insert(
            0,
            colors.wheelColor.value.toColor(),
          ); // At the top, as the newest.
    colors.saved.keep();
    c.ws.notice = stops.length > 1 ? 'Saved gradient' : 'Saved color';
  }

  // Whether a drag on the wheel or a gradient stop is in progress.
  bool _dragged = false;
  (String, String)? _pendingInk;

  /// Starts a live-drag. Colours until [endUndoStep] are one undo step.
  void beginUndoStep() => _dragged = true;

  /// Cancels an active live-drag, reverting to pre-drag state.
  void cancelUndoStep() {
    _dragged = false;
    _pendingInk = null;
    c.ws.live.cancel();
  }

  /// Ends the live-drag (commits carry or live-writes as one undo step).
  void endUndoStep() {
    _dragged = false;
    final ink = _pendingInk;
    _pendingInk = null;
    if (c.ws.live.isCarry) {
      c.ws.live.letGo(
        then: (done, why) => c.set(() {
          if (done && ink != null) {
            if (ink.$1 == 'fill') c.ws.ink = ink.$2;
            if (ink.$1 == 'stroke') c.ws.edge = ink.$2;
          }
          done ? c.mem.trouble.remove('fill') : c.mem.trouble['fill'] = why;
        }),
      );
    } else {
      c.ws.live.done();
    }
  }

  /// Sets the gradient blend mode.
  void setBlend(String name, String blend) {
    final t = _blendLayer(name);
    t != null
        ? c.ws.after(sayWord(c.ws, t, 'gradient_blend', blend))
        : c.set(() => c.ws.inkBlend = blend);
  }
}
