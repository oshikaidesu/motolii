// The dock's painted icons: shelf and panel tabs, effect families, things the user can create, and files.
// All use one stroke weight and are filled only where a solid shape reads better.
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart' show TextStyles;
import 'package:motolii/widgets/painting/glyphs.dart' show GlyphKind;

enum AppGlyphs implements GlyphKind {
  media,
  effects,
  fonts,
  colors,
  files,
  create,
  code,
  search,
  close,
  check,
  chevron,
  grid,
  list,
  plus,
  more,
  light,
  copies,
  text,
  particles,
  time,
  shape,
  camera,
  nullObj,
  adjustment,
  rect,
  ellipse,
  polygon,
  star,
  line,
  radial,
  folder,
  comp,
  image,
  audio,
  video,
  font,
  link,
  stage,
  inspector,
  timeline,
  toolPanel,
  blend,
  align,
  tools,
  gear,
  back,
  reload,
  person,
  guideBook,
  translate,
  sparkle,
  pin;

  @override
  String get skin => 'dock.$name';
  @override
  double stroke(double w) => math.max(1.2, w * .1);
  @override
  void draw(Canvas cv, Size s, Paint st, Paint fl) {
    final w = s.width;
    Offset p(double x, double y) => Offset(x * w, y * w);
    Rect r(double l, double t, double rw, double rh) =>
        Rect.fromLTWH(l * w, t * w, rw * w, rh * w);
    RRect rr(double l, double t, double rw, double rh, [double rad = .1]) =>
        RRect.fromRectAndRadius(r(l, t, rw, rh), Radius.circular(rad * w));
    Path poly(List<Offset> pts, {bool close = true}) =>
        Path()..addPolygon(pts.map((o) => p(o.dx, o.dy)).toList(), close);
    Path ngon(
      int n,
      double rad, {
      double inner = 0,
      double rot = -math.pi / 2,
    }) {
      final pts = <Offset>[];
      final k = inner > 0 ? n * 2 : n;
      for (var i = 0; i < k; i++) {
        final a = rot + i * 2 * math.pi / k,
            rv = inner > 0 && i.isOdd ? inner : rad;
        pts.add(Offset(.5 + math.cos(a) * rv, .5 + math.sin(a) * rv));
      }
      return poly(pts);
    }

    switch (this) {
      case AppGlyphs.media || AppGlyphs.video:
        cv.drawRRect(rr(.1, .2, .8, .6, .12), st);
        cv.drawPath(
          poly(const [Offset(.42, .36), Offset(.64, .5), Offset(.42, .64)]),
          fl,
        );
      // "fx" is the mark After Effects and Premiere Pro use for a layer's effects. A sparkle was tried but looked like a +.
      case AppGlyphs.effects:
        final t = TextPainter(
          text: TextSpan(
            text: 'fx',
            style: TextStyle(
              fontFamily: TextStyles.sans,
              color: fl.color,
              fontSize: w * .8,
              fontStyle: FontStyle.italic,
              fontWeight: FontWeight.w700,
              height: 1,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        t.paint(cv, Offset((w - t.width) / 2, (s.height - t.height) / 2));
        t.dispose();
      case AppGlyphs.fonts || AppGlyphs.font:
        cv.drawPath(
          Path()
            ..moveTo(w * .14, w * .84)
            ..lineTo(w * .4, w * .16)
            ..lineTo(w * .66, w * .84),
          st,
        );
        cv.drawLine(p(.24, .6), p(.56, .6), st);
        cv.drawCircle(p(.8, .7), w * .13, st);
      case AppGlyphs.colors:
        cv.drawCircle(p(.38, .38), w * .22, fl);
        cv.drawCircle(p(.62, .38), w * .22, st);
        cv.drawCircle(p(.5, .64), w * .22, st);
      case AppGlyphs.files || AppGlyphs.folder:
        cv.drawPath(
          Path()
            ..moveTo(w * .1, w * .24)
            ..lineTo(w * .4, w * .24)
            ..lineTo(w * .5, w * .34)
            ..lineTo(w * .9, w * .34)
            ..lineTo(w * .9, w * .8)
            ..lineTo(w * .1, w * .8)
            ..close(),
          this == AppGlyphs.folder ? fl : st,
        );
      case AppGlyphs.create || AppGlyphs.plus:
        if (this == AppGlyphs.create) {
          cv.drawRRect(rr(.12, .12, .76, .76, .18), st);
        }
        final k = this == AppGlyphs.create ? .3 : .2;
        cv.drawLine(p(.5, k), p(.5, 1 - k), st);
        cv.drawLine(p(k, .5), p(1 - k, .5), st);
      // The round arrow of a browser's reload button.
      case AppGlyphs.reload:
        cv.drawArc(
          r(.14, .14, .72, .72),
          -math.pi * .3,
          math.pi * 1.65,
          false,
          st,
        );
        cv.drawLine(p(.84, .1), p(.82, .34), st);
        cv.drawLine(p(.82, .34), p(.58, .3), st);
      // A person: head circle and shoulder arc, as macOS Contacts uses.
      case AppGlyphs.person:
        cv.drawCircle(p(.5, .32), w * .16, st);
        cv.drawArc(r(.16, .56, .68, .52), -math.pi, math.pi, false, st);
      // Code's angle brackets with a slash.
      case AppGlyphs.code:
        cv.drawLine(p(.34, .3), p(.12, .5), st);
        cv.drawLine(p(.12, .5), p(.34, .7), st);
        cv.drawLine(p(.66, .3), p(.88, .5), st);
        cv.drawLine(p(.88, .5), p(.66, .7), st);
        cv.drawLine(p(.56, .22), p(.44, .78), st);
      case AppGlyphs.search:
        cv.drawCircle(p(.43, .43), w * .26, st);
        cv.drawLine(p(.63, .63), p(.86, .86), st);
      // Three dots: a menu of actions for the item.
      case AppGlyphs.more:
        for (final x in const [.2, .5, .8]) {
          cv.drawCircle(p(x, .5), w * .07, fl);
        }
      case AppGlyphs.close:
        cv.drawLine(p(.28, .28), p(.72, .72), st);
        cv.drawLine(p(.72, .28), p(.28, .72), st);
      // Two strokes, a short one up-left and a long one up-right, like the macOS check mark.
      case AppGlyphs.check:
        cv.drawPath(
          poly(const [
            Offset(.22, .52),
            Offset(.44, .72),
            Offset(.78, .32),
          ], close: false),
          st,
        );
      case AppGlyphs.chevron:
        cv.drawPath(
          poly(const [Offset(.30, .22), Offset(.70, .5), Offset(.30, .78)]),
          fl,
        );
      case AppGlyphs.stage:
        cv.drawRRect(rr(.08, .2, .84, .6, .08), st);
        cv.drawCircle(p(.5, .5), w * .1, fl);
      case AppGlyphs.inspector:
        for (final (i, x) in const [.34, .66, .46].indexed) {
          cv.drawLine(p(.12, .24 + i * .26), p(.88, .24 + i * .26), st);
          cv.drawCircle(p(x, .24 + i * .26), w * .1, fl);
        }
      case AppGlyphs.timeline:
        cv.drawRRect(rr(.08, .2, .46, .14, .04), fl);
        cv.drawRRect(rr(.26, .43, .5, .14, .04), fl);
        cv.drawRRect(rr(.16, .66, .38, .14, .04), fl);
        cv.drawLine(p(.86, .12), p(.86, .88), st);
      case AppGlyphs.toolPanel:
        cv.drawRRect(rr(.12, .12, .34, .34, .08), fl);
        cv.drawRRect(rr(.54, .12, .34, .34, .08), st);
        cv.drawRRect(rr(.12, .54, .34, .34, .08), st);
        cv.drawRRect(rr(.54, .54, .34, .34, .08), st);
      case AppGlyphs.blend:
        cv.drawCircle(p(.4, .5), w * .225, fl);
        cv.drawCircle(p(.625, .5), w * .225, st..strokeWidth = w * .075);
      case AppGlyphs.align:
        cv.drawLine(p(.225, .175), p(.225, .825), st..strokeWidth = w * .09);
        cv.drawRRect(rr(.325, .25, .45, .15, .05), fl);
        cv.drawRRect(rr(.325, .575, .3, .15, .05), fl);
      case AppGlyphs.tools:
        for (var i = 0; i < 4; i++) {
          cv.drawRRect(
            rr(.2 + (i % 2) * .325, .2 + (i ~/ 2) * .325, .275, .275, .05),
            fl,
          );
        }
      case AppGlyphs.gear:
        // Solid 8-tooth trapezoidal cog with an open center bore so 11–14px reads cleanly as a gear.
        const teeth = 8;
        const rOut = .46, rRoot = .33, rHole = .17;
        const tipHalf = .14, baseHalf = .21;
        const step = 2 * math.pi / teeth;
        final gear = Path()..fillType = PathFillType.evenOdd;
        for (var i = 0; i < teeth; i++) {
          final a = i * step;
          final x0 = (.5 + math.cos(a - baseHalf) * rRoot) * w;
          final y0 = (.5 + math.sin(a - baseHalf) * rRoot) * w;
          if (i == 0) {
            gear.moveTo(x0, y0);
          } else {
            gear.lineTo(x0, y0);
          }
          gear
            ..lineTo(
              (.5 + math.cos(a - tipHalf) * rOut) * w,
              (.5 + math.sin(a - tipHalf) * rOut) * w,
            )
            ..lineTo(
              (.5 + math.cos(a + tipHalf) * rOut) * w,
              (.5 + math.sin(a + tipHalf) * rOut) * w,
            )
            ..lineTo(
              (.5 + math.cos(a + baseHalf) * rRoot) * w,
              (.5 + math.sin(a + baseHalf) * rRoot) * w,
            );
        }
        gear
          ..close()
          ..addOval(Rect.fromCircle(center: p(.5, .5), radius: w * rHole));
        cv.drawPath(gear, fl);
      case AppGlyphs.back:
        cv.drawLine(p(.22, .5), p(.8, .5), st);
        cv.drawPath(
          Path()
            ..moveTo(w * .48, w * .24)
            ..lineTo(w * .22, w * .5)
            ..lineTo(w * .48, w * .76),
          st,
        );
      case AppGlyphs.grid:
        for (var i = 0; i < 2; i++) {
          for (var j = 0; j < 2; j++) {
            cv.drawRRect(rr(.14 + i * .4, .14 + j * .4, .32, .32, .06), fl);
          }
        }
      case AppGlyphs.list:
        for (var i = 0; i < 3; i++) {
          cv.drawRRect(rr(.12, .18 + i * .26, .14, .14, .04), fl);
          cv.drawLine(p(.38, .25 + i * .26), p(.88, .25 + i * .26), st);
        }

      case AppGlyphs.light:
        cv.drawCircle(p(.5, .5), w * .18, fl);
        for (var i = 0; i < 8; i++) {
          final a = i * math.pi / 4;
          cv.drawLine(
            p(.5 + math.cos(a) * .3, .5 + math.sin(a) * .3),
            p(.5 + math.cos(a) * .44, .5 + math.sin(a) * .44),
            st,
          );
        }

      case AppGlyphs.copies:
        cv.drawRRect(rr(.12, .12, .46, .46), st);
        cv.drawRRect(rr(.27, .27, .46, .46), st);
        cv.drawRRect(rr(.42, .42, .46, .46), fl);

      case AppGlyphs.text:
        cv.drawLine(p(.18, .2), p(.82, .2), st);
        cv.drawLine(p(.5, .2), p(.5, .84), st);
      case AppGlyphs.particles:
        const dots = [
          (.2, .3, .08),
          (.46, .18, .06),
          (.74, .3, .1),
          (.3, .62, .1),
          (.6, .56, .07),
          (.82, .74, .06),
          (.5, .84, .08),
        ];
        for (final (x, y, rad) in dots) {
          cv.drawCircle(p(x, y), w * rad, fl);
        }

      case AppGlyphs.time:
        cv.drawCircle(p(.5, .5), w * .36, st);
        cv.drawLine(p(.5, .5), p(.5, .28), st);
        cv.drawLine(p(.5, .5), p(.66, .58), st);
      case AppGlyphs.shape:
        cv.drawRect(r(.12, .36, .46, .46), fl);
        cv.drawCircle(p(.64, .38), w * .24, st);
      case AppGlyphs.camera:
        cv.drawRRect(rr(.08, .3, .6, .44, .1), fl);
        cv.drawPath(
          poly(const [Offset(.72, .52), Offset(.92, .34), Offset(.92, .7)]),
          fl,
        );
      case AppGlyphs.nullObj:
        cv.drawRect(r(.18, .18, .64, .64), st);
        cv.drawLine(p(.5, .3), p(.5, .7), st);
        cv.drawLine(p(.3, .5), p(.7, .5), st);
      // Half-filled circle: standard adjustment-layer contrast icon across AE, Photoshop, and Final Cut.
      case AppGlyphs.adjustment:
        cv.drawCircle(p(.5, .5), w * .34, st);
        cv.drawArc(r(.16, .16, .68, .68), math.pi / 2, math.pi, true, fl);

      case AppGlyphs.rect:
        cv.drawRRect(rr(.14, .22, .72, .56, .06), fl);
      case AppGlyphs.ellipse:
        cv.drawOval(r(.12, .2, .76, .6), fl);
      case AppGlyphs.polygon:
        cv.drawPath(ngon(6, .4, rot: 0), fl);
      case AppGlyphs.star:
        cv.drawPath(ngon(5, .44, inner: .19), fl);
      case AppGlyphs.line:
        cv.drawLine(p(.16, .84), p(.84, .16), st);
        cv.drawCircle(p(.16, .84), w * .08, fl);
        cv.drawCircle(p(.84, .16), w * .08, fl);

      case AppGlyphs.radial:
        for (var i = 0; i < 8; i++) {
          final a = i * math.pi / 4;
          cv.drawCircle(
            p(.5 + math.cos(a) * .34, .5 + math.sin(a) * .34),
            w * .08,
            fl,
          );
        }
      case AppGlyphs.comp:
        cv.drawRect(r(.1, .22, .8, .56), st);
        for (var i = 0; i < 4; i++) {
          cv.drawRect(r(.18 + i * .18, .3, .1, .08), fl);
          cv.drawRect(r(.18 + i * .18, .62, .1, .08), fl);
        }
      case AppGlyphs.image:
        cv.drawRect(r(.1, .2, .8, .6), st);
        cv.drawPath(
          poly(const [
            Offset(.18, .74),
            Offset(.42, .44),
            Offset(.6, .64),
            Offset(.7, .54),
            Offset(.84, .74),
          ]),
          fl,
        );
        cv.drawCircle(p(.68, .36), w * .07, fl);
      case AppGlyphs.audio:
        const hs = [.2, .5, .34, .7, .44, .26];
        for (var i = 0; i < hs.length; i++) {
          final x = .14 + i * .144;
          cv.drawLine(p(x, .5 - hs[i] / 2), p(x, .5 + hs[i] / 2), st);
        }

      case AppGlyphs.link:
        cv.drawRRect(rr(.08, .34, .5, .32, .16), st);
        cv.drawRRect(rr(.42, .34, .5, .32, .16), st);
      case AppGlyphs.guideBook:
        // Closed book cover + spine crease + question mark centered on the cover.
        cv.drawRRect(rr(.14, .1, .72, .8, .1), st);
        cv.drawLine(p(.29, .11), p(.29, .89), st);
        cv.drawPath(
          Path()
            ..moveTo(w * .47, w * .38)
            ..cubicTo(w * .47, w * .27, w * .68, w * .27, w * .68, w * .39)
            ..cubicTo(w * .68, w * .48, w * .575, w * .49, w * .575, w * .58),
          st,
        );
        cv.drawCircle(p(.575, .71), w * .05, fl);
      case AppGlyphs.translate:
        // Compact 文 + A glyph for offline guide translation toggle.
        cv.drawLine(p(.32, .11), p(.32, .22), st);
        cv.drawLine(p(.1, .23), p(.54, .23), st);
        cv.drawPath(
          Path()
            ..moveTo(w * .44, w * .23)
            ..quadraticBezierTo(w * .38, w * .44, w * .13, w * .56),
          st,
        );
        cv.drawPath(
          Path()
            ..moveTo(w * .22, w * .32)
            ..quadraticBezierTo(w * .32, w * .45, w * .48, w * .55),
          st,
        );
        cv.drawPath(
          Path()
            ..moveTo(w * .54, w * .88)
            ..lineTo(w * .72, w * .42)
            ..lineTo(w * .9, w * .88),
          st,
        );
        cv.drawLine(p(.6, .73), p(.84, .73), st);
      case AppGlyphs.sparkle:
        // Four-point star + small satellite dot for ACP agent guide authoring.
        final star = Path()
          ..moveTo(w * .44, w * .1)
          ..quadraticBezierTo(w * .46, w * .44, w * .78, w * .46)
          ..quadraticBezierTo(w * .46, w * .48, w * .44, w * .84)
          ..quadraticBezierTo(w * .42, w * .48, w * .1, w * .46)
          ..quadraticBezierTo(w * .42, w * .44, w * .44, w * .1)
          ..close();
        cv.drawPath(star, st);
        cv.drawCircle(p(.8, .22), w * .065, fl);
      case AppGlyphs.pin:
        // Tilted push-pin for pinning any Inspector card to the top dock across layers.
        final head = Path()
          ..moveTo(w * .54, w * .14)
          ..lineTo(w * .86, w * .46)
          ..lineTo(w * .74, w * .56)
          ..lineTo(w * .62, w * .54)
          ..lineTo(w * .46, w * .38)
          ..lineTo(w * .44, w * .26)
          ..close();
        cv.drawPath(head, st);
        cv.drawLine(p(.35, .65), p(.14, .86), st);
        cv.drawLine(p(.28, .44), p(.56, .72), st);
    }
  }
}
