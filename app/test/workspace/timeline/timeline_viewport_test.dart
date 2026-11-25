// characterization: TimelineView and TimelineViewport, the timeline's frame-to-pixel mapping and its zoom and scroll.
// Each expected value is worked out by hand from the formulas the classes document, and the arithmetic is written
// beside it. Needs no engine.
//
// With the default skin the track area has 10 px of padding at the left and 14 px at the right, and a row is 24 px
// high. A track area 984 px wide over a project of 240 frames therefore gives (984 - 10 - 14) / 240 = 4 px per frame.
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/workspace/timeline/timeline_metrics.dart';
import 'package:motolii/workspace/timeline/timeline_rows.dart';
import 'package:motolii/workspace/timeline/timeline_viewport.dart';

import '../../main_tests_only.dart';

/// A viewport over 240 frames whose track area is 984 px wide and whose rows have 100 px, holding [rows] rows.
TimelineViewport viewportOf({int rows = 10}) =>
    TimelineViewport(() => 240)
      ..layout(trackWidth: 984, rowsHeight: 100, rows: rows);

void main() {
  if (skipUnlessEveryTest()) return;
  test('the default skin gives the sizes these tests count with', () {
    expect(TimelineMetrics.padL, 10);
    expect(TimelineMetrics.padR, 14);
    expect(TimelineMetrics.row, 24);
    expect(TimelineMetrics.maxZoom, 16);
  });

  group('TimelineView', () {
    test('x puts the scrolled-to frame just after the left padding', () {
      const view = TimelineView(4, 30);
      expect(view.x(30), 10); // 10 + (30 - 30) * 4
      expect(view.x(40), 50); // 10 + (40 - 30) * 4
      expect(view.x(0), -110); // 10 + (0 - 30) * 4
      expect(view.x(30.5), 12); // 10 + 0.5 * 4
    });

    test('frameAt is the inverse of x and keeps the fraction', () {
      const view = TimelineView(4, 30);
      expect(view.frameAt(10), 30); // (10 - 10) / 4 + 30
      expect(view.frameAt(50), 40); // (50 - 10) / 4 + 30
      expect(view.frameAt(13), 30.75); // (13 - 10) / 4 + 30
      expect(view.frameAt(view.x(123)), 123);
    });

    test('two views are equal when their scale and scroll are', () {
      expect(const TimelineView(4, 30), const TimelineView(4, 30));
      expect(const TimelineView(4, 30), isNot(const TimelineView(8, 30)));
      expect(const TimelineView(4, 30), isNot(const TimelineView(4, 31)));
    });
  });

  group('TimelineViewport', () {
    test('starts at zoom 1 with nothing scrolled', () {
      final viewport = TimelineViewport(() => 240);
      expect(viewport.zoom, 1);
      expect(viewport.scroll, 0);
      expect(viewport.verticalScroll, 0);
    });

    test('fit is the frame width at which the whole project fills the '
        'track area between its paddings', () {
      final viewport = viewportOf();
      expect(viewport.fit, 4); // (984 - 10 - 14) / 240
      expect(viewport.view, const TimelineView(4, 0));
      expect(viewport.view.x(0), 10);
      expect(viewport.view.x(240), 970); // 10 + 240 * 4 = 984 - 14
    });

    test('fit is never under a tenth of a pixel per frame', () {
      final viewport = TimelineViewport(() => 240)
        ..layout(trackWidth: 30, rowsHeight: 100, rows: 1);
      expect(viewport.fit, .1); // (30 - 10 - 14) / 240 = 0.025, raised to 0.1
    });

    test('the project length is read each time it is needed', () {
      var frames = 240;
      final viewport = TimelineViewport(() => frames)
        ..layout(trackWidth: 984, rowsHeight: 100, rows: 1);
      expect(viewport.fit, 4); // 960 / 240
      frames = 480;
      expect(viewport.duration, 480);
      expect(viewport.fit, 2); // 960 / 480
    });

    test('visible is the number of frames shown at the present zoom', () {
      final viewport = viewportOf();
      expect(viewport.visible, 240); // 240 / 1
      viewport.setZoom(4, anchor: 0);
      expect(viewport.visible, 60); // 240 / 4
    });

    test('setZoom keeps the anchor frame where it is on screen', () {
      final viewport = viewportOf();
      expect(viewport.view.x(120), 490); // 10 + 120 * 4
      viewport.setZoom(2, anchor: 120);
      expect(viewport.zoom, 2);
      // A frame is now 4 * 2 = 8 px wide, so frame 120 stays at 490 when
      // the scroll is 120 - (490 - 10) / 8 = 60.
      expect(viewport.scroll, 60);
      expect(viewport.view, const TimelineView(8, 60));
      expect(viewport.view.x(120), 490); // 10 + (120 - 60) * 8
    });

    test('setZoom keeps the scroll inside the project at either end', () {
      final start = viewportOf()..setZoom(2, anchor: 0);
      expect(start.scroll, 0); // 0 - (10 - 10) / 8
      final end = viewportOf()..setZoom(2, anchor: 240);
      // Frame 240 is at 10 + 240 * 4 = 970; 240 - (970 - 10) / 8 = 120,
      // which is also the furthest scroll: 240 - 240 / 2.
      expect(end.scroll, 120);
    });

    test('setZoom keeps the zoom between minZoom and the largest zoom', () {
      final viewport = viewportOf();
      viewport.setZoom(100, anchor: 0);
      expect(viewport.zoom, 16);
      viewport.setZoom(.05, anchor: 0);
      expect(viewport.zoom, TimelineMetrics.minZoom);
    });

    test('zooming out below 1 stays zoomed out without forcing Fit, while fitToSpan resets to 1 and scroll 0', () {
      final viewport = viewportOf()..setZoom(4, anchor: 120);
      // 16 px per frame: 120 - (490 - 10) / 16 = 90.
      expect(viewport.scroll, 90);
      viewport.setZoom(0.5, anchor: 120);
      expect(viewport.zoom, 0.5);
      expect(viewport.visible, 480);
      viewport.fitToSpan();
      expect(viewport.scroll, 0);
      expect(viewport.zoom, 1);
      final withFloor = TimelineViewport(() => 240, minSpan: () => 300)
        ..layout(trackWidth: 984, rowsHeight: 100, rows: 10)
        ..setZoom(2, anchor: 120)
        ..scrollTo(150)
        ..fitToSpan();
      expect(withFloor.scroll, 0);
      expect(withFloor.zoom, 1);
    });

    test('clampScroll keeps a scroll between the start and the last full '
        'view plus horizontal headroom', () {
      final viewport = viewportOf();
      // Zoom 1 shows 240 frames; 25% headroom allows scrolling up to 60 frames past the end.
      expect(viewport.clampScroll(50), 50);
      expect(viewport.clampScroll(90), 60);
      viewport.setZoom(4, anchor: 0);
      // Zoom 4 shows 60 frames, so furthest scroll is (240 - 60) + 60 * 0.25 = 195.
      expect(viewport.clampScroll(-5), 0);
      expect(viewport.clampScroll(90), 90);
      expect(viewport.clampScroll(200), 195);
      final withFloor = TimelineViewport(() => 240, minSpan: () => 300)
        ..layout(trackWidth: 984, rowsHeight: 100, rows: 10);
      // 10 s floor (300 frames at 30 fps) sets the initial span to 300 frames and adds 300 frames of headroom.
      expect(withFloor.span, 300);
      expect(withFloor.visible, 300);
      expect(withFloor.clampScroll(500), 300);
    });

    test(
      'freezeScale keeps pixelsPerFrame fixed when duration grows past minSpan',
      () {
        var frames = 240;
        final viewport = TimelineViewport(() => frames, minSpan: () => 300)
          ..layout(trackWidth: 984, rowsHeight: 100, rows: 10);
        expect(viewport.pixelsPerFrame, 3.2); // 960 / 300
        viewport.freezeScale();
        frames = 480;
        expect(viewport.span, 480);
        // Scale stays at 3.2 px/frame instead of shrinking to 2.0 px/frame.
        expect(viewport.pixelsPerFrame, 3.2);
        expect(viewport.visible, 300);
        expect(viewport.overviewSpan, 480);
        // Explicit Fit (zoom 1) refits to the grown span.
        viewport.setZoom(1, anchor: 0);
        expect(viewport.pixelsPerFrame, 2.0);
      },
    );

    test('scrollTo scrolls to a frame, kept inside the project headroom', () {
      final viewport = viewportOf()..setZoom(4, anchor: 0);
      viewport.scrollTo(42.5);
      expect(viewport.scroll, 42.5);
      viewport.scrollTo(999);
      expect(viewport.scroll, 195); // (240 - 60) + 60 * 0.25
      viewport.scrollTo(-1);
      expect(viewport.scroll, 0);
    });

    test('scrollBy turns pixels of track into frames', () {
      final viewport = viewportOf()..setZoom(4, anchor: 0);
      viewport.scrollBy(32);
      expect(viewport.scroll, 2); // 32 px / (4 * 4 px per frame)
      viewport.scrollBy(-8);
      expect(viewport.scroll, 1.5); // 2 - 8 / 16
      viewport.scrollBy(-1000);
      expect(viewport.scroll, 0);
    });

    test('follow does nothing at zoom 1, where everything is in sight', () {
      final viewport = TimelineViewport(() => 240)
        ..layout(trackWidth: 100, rowsHeight: 100, rows: 1);
      var told = 0;
      viewport.addListener(() => told++);
      viewport.follow(240);
      expect(viewport.scroll, 0);
      expect(told, 0);
    });

    test('rows include 3 rows of vertical headroom below the last row', () {
      final viewport = viewportOf(rows: 3)..scrollRowsBy(50);
      // 3 rows (72 px) + 3-row headroom (72 px) - 100 px height = 44 px max scroll.
      expect(viewport.clampVerticalScroll(3), 44);
      final few = viewportOf(rows: 1)..scrollRowsBy(50);
      // 1 row (24 px) + 72 px headroom = 96 px <= 100 px height -> 0.
      expect(few.clampVerticalScroll(1), 0);
    });

    test('layout keeps the scroll inside a project that became shorter', () {
      var frames = 240;
      final viewport = TimelineViewport(() => frames)
        ..layout(trackWidth: 984, rowsHeight: 100, rows: 1)
        ..setZoom(4, anchor: 0)
        ..scrollTo(180);
      frames = 120;
      viewport.layout(trackWidth: 984, rowsHeight: 100, rows: 1);
      // Scale stays at 16 px/frame (visible = 60), so max scroll is (120 - 60) + 60 * 0.25.
      expect(viewport.scroll, 75);
    });

    test('a gesture tells the listeners once, laying out does not', () {
      final viewport = TimelineViewport(() => 240);
      var told = 0;
      viewport.addListener(() => told++);
      viewport.layout(trackWidth: 984, rowsHeight: 100, rows: 10);
      expect(told, 0);
      viewport.setZoom(4, anchor: 0);
      expect(told, 1);
      viewport.scrollTo(10);
      expect(told, 2);
      viewport.scrollBy(16);
      expect(told, 3);
      viewport.scrollRowsBy(5);
      expect(told, 4);
      viewport.follow(200); // off the right edge
      expect(told, 5);
      viewport.follow(200); // now in sight
      expect(told, 5);
    });
  });

  group('TimelineRows.edgeScrollSpeed', () {
    test(
      'returns 0 in the middle and ramps quadratically near top/bottom edges',
      () {
        expect(TimelineRows.edgeScrollSpeed(150, 300), 0);
        final topGentle = TimelineRows.edgeScrollSpeed(40, 300);
        final topFast = TimelineRows.edgeScrollSpeed(0, 300);
        expect(topGentle, lessThan(0));
        expect(topFast, lessThan(topGentle));
        expect(topFast, closeTo(-TimelineMetrics.row * 12.0, 1e-6));
        final bottomGentle = TimelineRows.edgeScrollSpeed(260, 300);
        final bottomFast = TimelineRows.edgeScrollSpeed(300, 300);
        expect(bottomGentle, greaterThan(0));
        expect(bottomFast, greaterThan(bottomGentle));
        expect(bottomFast, closeTo(TimelineMetrics.row * 12.0, 1e-6));
      },
    );
  });

  group('TimelineViewport.revealRow', () {
    test(
      'scrolls out-of-view rows into view and leaves visible rows untouched',
      () {
        final viewport = viewportOf(rows: 20);
        viewport.revealRow(2, 20);
        expect(viewport.verticalScroll, 0);
        viewport.revealRow(10, 20);
        expect(viewport.verticalScroll, 202);
        viewport.revealRow(10, 20);
        expect(viewport.verticalScroll, 202);
      },
    );
  });
}
