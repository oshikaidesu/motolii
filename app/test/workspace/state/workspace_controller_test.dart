// WorkspaceController, the window's state, with no engine joined: what each call changes and which aspect it tells (the counters of
// WorkspaceController.on, which decide what rebuilds). The expected values are what the code gave when this was written, so a move or a
// split that changes one fails here. What only the engine answers (stops, marks, guides, the layers read) is not here.
import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/selection.dart';
import 'package:motolii/workspace/state/timeline/row_folds.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

/// How many times each aspect of [ws] was told while [does] ran. An aspect that was not told is left out.
Map<WorkspaceAspect, int> _told(WorkspaceController ws, void Function() does) {
  final before = {for (final a in WorkspaceAspect.values) a: ws.on[a]!.value};
  does();
  return {
    for (final a in WorkspaceAspect.values)
      if (ws.on[a]!.value - before[a]! case final times when times != 0)
        a: times,
  };
}

WorkspaceController _ws() {
  final ws = WorkspaceController();
  addTearDown(ws.dispose);
  return ws;
}

Layer _layer(int id, LayerKind kind, {int? parent}) =>
    Layer(id, 'Layer $id', kind, 0, 240, const [], parent: parent);

/// Group 1 holds group 2, which holds shape 3. Shape 4 is the parent of text 5 without being a group.
WorkspaceController _nested() => _ws()
  ..layers.addAll([
    _layer(1, LayerKind.group),
    _layer(2, LayerKind.group, parent: 1),
    _layer(3, LayerKind.shape, parent: 2),
    _layer(4, LayerKind.shape),
    _layer(5, LayerKind.text, parent: 4),
  ]);

const SelectedKeyframe _a = (layer: 3, frame: 10, property: null),
    _b = (layer: 4, frame: 20, property: null),
    _c = (layer: 3, frame: 30, property: null);

void main() {
  test('a new state has nothing selected, the playhead at frame 0 and a document of 240 frames at 30 a second', () {
    final ws = _ws();
    expect((ws.composition.frameRate, ws.composition.duration), (30, 240));
    expect(
      (ws.selected, ws.layer, ws.stretch, ws.aim, ws.fronted, ws.inside),
      (null, null, null, null, null, null),
    );
    expect(
      (ws.frame, ws.playing, ws.animating, ws.rev, ws.reads),
      (0, false, false, 0, 0),
    );
    expect(ws.many, isEmpty);
    expect(ws.keys, isEmpty);
    expect([
      for (final a in WorkspaceAspect.values) ws.on[a]!.value,
    ], everyElement(0));
  });

  group('the selection', () {
    test('select tells picked once, and nothing when that layer is already the only one selected', () {
      final ws = _ws()..layers.add(_layer(3, LayerKind.shape));
      var heard = 0;
      ws.addListener(() => heard++);
      expect(_told(ws, () => ws.select(3)), {WorkspaceAspect.picked: 1});
      expect((ws.selected, ws.layer?.id, heard), (3, 3, 1));
      expect(_told(ws, () => ws.select(3)), isEmpty);
      expect(_told(ws, () => ws.select(null)), {WorkspaceAspect.picked: 1});
      expect((ws.selected, ws.layer, heard), (null, null, 2));
    });

    test('select clears the layers picked together, the keyframes, and the colour aim while keeping manual tool panel', () {
      final ws = _ws()
        ..pickMany([3, 4], inOrder: true)
        ..pickKey(_a)
        ..aim = 'stroke'
        ..openToolPanel('Ease');
      // Layer 3 is already the selected one, but others are picked with it.
      expect(_told(ws, () => ws.select(3)), {WorkspaceAspect.picked: 1});
      expect(ws.many, isEmpty);
      expect(ws.keys, isEmpty);
      expect(
        (ws.aim, ws.toolPanelManual, ws.toolPanel),
        (null, 'Ease', 'Ease'),
      );
    });

    test('pickMany keeps selected consistent, clears keyframes, and resets cleanly when empty', () {
      final ws = _ws()
        ..select(9)
        ..pickKey(_a); // _a is on layer 3, so selected is 3
      expect(_told(ws, () => ws.pickMany([4, 5])), {WorkspaceAspect.picked: 1});
      expect(ws.many, {4, 5});
      expect((ws.manyInOrder, ws.selected), (false, 5));
      expect(ws.keys, isEmpty);
      // When selected is already in many, pickMany preserves it.
      ws.select(3);
      expect(_told(ws, () => ws.pickMany([3, 4], inOrder: true, lead: 3)), {
        WorkspaceAspect.picked: 1,
      });
      expect(ws.many, {3, 4});
      expect((ws.manyInOrder, ws.selected, ws.lead), (true, 3, 3));
      // Empty pickMany clears stale selected/lead/manyInOrder state.
      expect(_told(ws, () => ws.pickMany(const [])), {
        WorkspaceAspect.picked: 1,
      });
      expect(ws.many, isEmpty);
      expect((ws.manyInOrder, ws.selected, ws.lead), (false, null, null));
    });

    test(
      'syncWithLayers prunes deleted layer ids from many, lead, and selected',
      () {
        final ws = _ws()
          ..layers.addAll([
            _layer(1, LayerKind.shape),
            _layer(2, LayerKind.shape),
            _layer(3, LayerKind.shape),
          ])
          ..select(2)
          ..pickMany([1, 2, 3], inOrder: true, lead: 2);
        // Remove layer 2 (both selected and lead).
        ws.layers.removeWhere((l) => l.id == 2);
        ws.selection.syncWithLayers();
        expect(ws.many, {1, 3});
        expect(ws.selected, 3);
        expect(ws.lead, 3);
        expect(ws.manyInOrder, isTrue);

        // Remove remaining selected layers 1 and 3.
        ws.layers.clear();
        ws.selection.syncWithLayers();
        expect(ws.many, isEmpty);
        expect(ws.selected, isNull);
        expect(ws.lead, isNull);
        expect(ws.manyInOrder, isFalse);
      },
    );

    test('session reset helpers clear selection, folds, notices, and live state cleanly', () {
      final ws = _ws()
        ..layers.addAll([
          _layer(1, LayerKind.group),
          _layer(2, LayerKind.shape),
        ])
        ..select(2)
        ..pickMany([1, 2], inOrder: true, lead: 1)
        ..aim = 'stroke'
        ..turnGroup(1)
        ..notice = 'Saved…';
      ws.live.scrubbing.value = true;

      expect(_told(ws, ws.selection.reset), {WorkspaceAspect.picked: 1});
      expect(ws.selected, isNull);
      expect(ws.many, isEmpty);
      expect(ws.lead, isNull);
      expect(ws.aim, isNull);
      // Second reset is a no-op with no extra notification.
      expect(_told(ws, ws.selection.reset), isEmpty);

      expect(_told(ws, ws.folds.reset), {WorkspaceAspect.animating: 1});
      expect(ws.groupOpen(1), isFalse);
      expect(ws.lanesOpen(1), isFalse);
      expect(_told(ws, ws.folds.reset), isEmpty);

      expect(_told(ws, ws.notices.reset), {WorkspaceAspect.notice: 1});
      expect(ws.notice, isNull);
      expect(_told(ws, ws.notices.reset), isEmpty);

      ws.live.reset();
      expect(ws.live.isOpen, isFalse);
      expect(ws.live.scrubbing.value, isFalse);
    });

    test('pickKey selects the keyframe and its layer, and with add keeps the keyframes already selected', () {
      final ws = _ws()..toolPanelManual = 'Ease';
      expect(_told(ws, () => ws.pickKey(_a)), {WorkspaceAspect.picked: 1});
      expect(ws.keys, {_a});
      expect((ws.selected, ws.toolPanelManual), (3, 'Ease'));
      ws.pickKey(_b, add: true);
      expect(ws.keys, {_a, _b});
      expect(ws.selected, 4);
      ws.pickKey(_c);
      expect(ws.keys, {_c});
      expect(ws.selected, 3);
    });

    test('pickKeys selects exactly these keyframes and the layer of the first; with none, the layer stays', () {
      final ws = _ws()..select(9);
      expect(_told(ws, () => ws.pickKeys([_b, _a])), {
        WorkspaceAspect.picked: 1,
      });
      expect(ws.keys, {_a, _b});
      expect(ws.selected, 4);
      expect(_told(ws, () => ws.pickKeys([])), {WorkspaceAspect.picked: 1});
      expect(ws.keys, isEmpty);
      expect(ws.selected, 4);
    });

    test('clearKeys tells picked only when a keyframe was selected, and the layer stays', () {
      final ws = _ws();
      expect(_told(ws, ws.clearKeys), isEmpty);
      ws.pickKey(_a);
      expect(_told(ws, ws.clearKeys), {WorkspaceAspect.picked: 1});
      expect(ws.keys, isEmpty);
      expect(ws.selected, 3);
    });

    test('with no engine, pickStretch selects the layer, finds no stretch and fronts nothing', () {
      final ws = _ws()..pickKey(_a);
      expect(_told(ws, () => ws.pickStretch(4, 'opacity', 10)), {
        WorkspaceAspect.picked: 1,
      });
      expect(ws.keys, isEmpty);
      expect((ws.selected, ws.stretch, ws.fronted), (4, null, null));
    });

    test('aim tells picked when it changes', () {
      final ws = _ws();
      expect(_told(ws, () => ws.aim = 'stroke'), {WorkspaceAspect.picked: 1});
      expect(_told(ws, () => ws.aim = 'stroke'), isEmpty);
      expect(ws.aim, 'stroke');
    });

    test(
      'Selection.revision increments even when lead and count stay identical',
      () {
        final sel = Selection(
          engine: () => null,
          layers: () => const [],
          composition: CompositionSettings(),
          onChanged: () {},
          onLayerSelected: () {},
          onStretchSelected: () {},
        );
        sel.select(1);
        sel.pickMany([1, 2], lead: 1);
        final revA = sel.revision;
        sel.pickMany([1, 3], lead: 1);
        expect(sel.selected, 1);
        expect(sel.many.length, 2);
        expect(sel.revision, greaterThan(revA));
      },
    );
  });

  group('the playhead', () {
    test('frame moves the playhead (clamped at 0, unbounded forward), and tells no aspect', () {
      final ws = _ws();
      var moved = 0, heard = 0;
      ws.moment.addListener(() => moved++);
      ws.addListener(() => heard++);
      expect(_told(ws, () => ws.frame = 50), isEmpty);
      expect((ws.frame, ws.moment.value, moved, heard), (50, 50, 1, 0));
      ws.frame = 50;
      expect(moved, 1);
      ws.frame = -5;
      expect(ws.frame, 0);
      ws.frame = 9999;
      expect((ws.frame, moved), (9999, 3));
    });

    test('playing tells playing when it changes', () {
      final ws = _ws();
      expect(_told(ws, () => ws.playing = true), {WorkspaceAspect.playing: 1});
      expect(_told(ws, () => ws.playing = true), isEmpty);
      expect(_told(ws, () => ws.playing = false), {WorkspaceAspect.playing: 1});
      expect(ws.playing, isFalse);
    });

    test('timecode writes a frame as minutes, seconds and frames', () {
      final ws = _ws();
      expect(ws.timecode(), '00:00:00');
      ws.frame = 112;
      expect(ws.timecode(), '00:03:22');
      expect(ws.timecode(0), '00:00:00');
      expect(ws.timecode(1830), '01:01:00');
      expect(ws.timecode(109829), '61:00:29');
    });
  });

  group('the panels', () {
    test(
      'setView keeps a value under a name and tells view when it changes',
      () {
        final ws = _ws();
        expect(ws.viewOf('stage.tool', 'select'), 'select');
        expect(_told(ws, () => ws.setView('stage.tool', 'pen')), {
          WorkspaceAspect.view: 1,
        });
        expect(_told(ws, () => ws.setView('stage.tool', 'pen')), isEmpty);
        expect(ws.viewOf('stage.tool', 'select'), 'pen');
        expect(_told(ws, () => ws.setView('never.set', null)), isEmpty);
        expect(ws.eye, [0.0, 0.0, 1.0]);
      },
    );

    test('overview (freeEye) works with or without a camera, defaults on (Boxcam), and toggles on demand', () {
      final ws = _ws();
      expect(ws.hasCamera, isFalse);
      expect(ws.freeEye, isTrue);
      // Boxcam overview is the default even before any Camera layer exists.
      ws.setOverview(false);
      expect(ws.freeEye, isFalse);
      ws.setOverview(true);
      expect(ws.freeEye, isTrue);
      ws.layers.add(_layer(1, LayerKind.camera));
      expect(ws.hasCamera, isTrue);
      // Adding a camera keeps the user's current view mode.
      expect(ws.freeEye, isTrue);
      ws.setOverview(false);
      expect(ws.freeEye, isFalse);
      ws.setOverview(true);
      expect(ws.freeEye, isTrue);
    });

    test('front tells fronted every time and counts up, so fronting the same panel again is heard', () {
      final ws = _ws();
      expect(_told(ws, () => ws.front('Fonts')), {WorkspaceAspect.fronted: 1});
      expect(ws.fronted, ('Fonts', 1));
      expect(_told(ws, () => ws.front('Fonts')), {WorkspaceAspect.fronted: 1});
      expect(ws.fronted, ('Fonts', 2));
    });

    test('route fronts the panel a link names last', () {
      final ws = _ws()..route('Dock › Colors');
      expect(ws.fronted, ('Colors', 1));
      ws.route('Ease');
      expect(ws.fronted, ('Ease', 2));
    });

    test('openToolPanel names the tool and fronts the Tool Panel', () {
      final ws = _ws();
      expect(ws.toolPanel, 'Tools');
      expect(_told(ws, () => ws.openToolPanel('Ease')), {
        WorkspaceAspect.fronted: 1,
      });
      expect(
        (ws.toolPanelManual, ws.toolPanel, ws.fronted),
        ('Ease', 'Ease', ('Tool Panel', 1)),
      );
    });

    test('notice tells notice when the text changes, and forgets what clicking the old one did', () {
      final ws = _ws();
      expect(_told(ws, () => ws.notice = 'Rendering…'), {
        WorkspaceAspect.notice: 1,
      });
      ws.noticeGo = () {};
      expect(_told(ws, () => ws.notice = 'Rendering…'), isEmpty);
      expect(ws.noticeGo, isNotNull);
      expect(_told(ws, () => ws.notice = null), {WorkspaceAspect.notice: 1});
      expect((ws.notice, ws.noticeGo), (null, null));
    });

    test('stageTexture tells stage when the texture changes', () {
      final ws = _ws();
      expect(_told(ws, () => ws.stageTexture = 7), {WorkspaceAspect.stage: 1});
      expect(_told(ws, () => ws.stageTexture = 7), isEmpty);
      expect(ws.stageTexture, 7);
    });
  });

  group('the rows', () {
    test('twirl opens the lanes of the layers when none of them is open, else shuts them all, and tells animating', () {
      final ws = _ws();
      expect(_told(ws, () => ws.twirl([3, 4])), {WorkspaceAspect.animating: 1});
      expect(
        (ws.lanesOpen(3), ws.lanesOpen(4), ws.lanesOpen(3)),
        (true, true, true),
      );
      ws.twirl([3]);
      expect((ws.lanesOpen(3), ws.lanesOpen(4)), (false, true));
      ws.twirl([3, 4]);
      expect((ws.lanesOpen(3), ws.lanesOpen(4)), (false, false));
    });

    test('turnGroup opens or closes a group and its own lanes with it, and tells animating', () {
      final ws = _ws();
      expect(ws.groupOpen(1), isFalse);
      expect(_told(ws, () => ws.turnGroup(1)), {WorkspaceAspect.animating: 1});
      expect((ws.groupOpen(1), ws.lanesOpen(1)), (true, true));
      expect(_told(ws, () => ws.turnGroup(1)), {WorkspaceAspect.animating: 1});
      expect((ws.groupOpen(1), ws.lanesOpen(1)), (false, false));
    });

    test(
      'RowFolds keeps lanes closed initially and toggles with turnGroup',
      () {
        var changes = 0;
        final folds = RowFolds(
          layers: () => const [],
          onChanged: () => changes++,
        );
        expect(folds.lanesOpen(1), isFalse);
        folds.turnGroup(1);
        expect((folds.groupOpen(1), folds.lanesOpen(1)), (true, true));
        folds.turnGroup(1);
        expect((folds.groupOpen(1), folds.lanesOpen(1)), (false, false));
        folds.turnGroup(1);
        expect((folds.groupOpen(1), folds.lanesOpen(1)), (true, true));
        expect(changes, 3);
      },
    );

    test('RowFolds.syncWithLayers seeds baseline on first read and auto-opens layers when a new animated lane appears', () {
      Lane lane(String name) => Lane(
        name: name,
        label: name,
        card: null,
        at: const [0.0, 1.0],
        values: const [0.0, 10.0],
        curves: const [
          [0.0, 1.0],
        ],
      );

      var current = [
        Layer(
          1,
          'Existing Animated',
          LayerKind.shape,
          0,
          90,
          const [0, 30],
          lanes: [lane('x')],
        ),
        Layer(2, 'Static Shape', LayerKind.shape, 0, 90, const []),
        Layer(3, 'Group', LayerKind.group, 0, 90, const []),
      ];
      var changes = 0;
      final folds = RowFolds(layers: () => current, onChanged: () => changes++);

      // Initial read must not expand pre-existing animated layers.
      folds.syncWithLayers();
      expect(
        (folds.lanesOpen(1), folds.lanesOpen(2), folds.lanesOpen(3)),
        (false, false, false),
      );
      expect(changes, 0);

      // Adding a first keyframed property on layer 2 opens only layer 2.
      current = [
        current[0],
        Layer(
          2,
          'Static Shape',
          LayerKind.shape,
          0,
          90,
          const [0, 30],
          lanes: [lane('opacity')],
        ),
        current[2],
      ];
      folds.syncWithLayers();
      expect(
        (folds.lanesOpen(1), folds.lanesOpen(2), folds.lanesOpen(3)),
        (false, true, false),
      );
      expect(changes, 1);

      // Manually folding layer 2 stays folded while editing the same lane.
      folds.twirl([2]);
      expect(folds.lanesOpen(2), isFalse);
      folds.syncWithLayers();
      expect(folds.lanesOpen(2), isFalse);

      // Adding a second newly animated property on layer 2 re-opens it; animating a group opens group+lanes.
      current = [
        current[0],
        Layer(
          2,
          'Static Shape',
          LayerKind.shape,
          0,
          90,
          const [0, 30],
          lanes: [lane('opacity'), lane('x')],
        ),
        Layer(
          3,
          'Group',
          LayerKind.group,
          0,
          90,
          const [0, 30],
          lanes: [lane('scale_x')],
        ),
      ];
      folds.syncWithLayers();
      expect(
        (folds.lanesOpen(2), folds.lanesOpen(3), folds.groupOpen(3)),
        (true, true, true),
      );

      // Clearing all keys on layer 2 folds its empty lanes cleanly.
      current = [
        current[0],
        Layer(2, 'Static Shape', LayerKind.shape, 0, 90, const []),
        current[2],
      ];
      folds.syncWithLayers();
      expect(folds.lanesOpen(2), isFalse);
    });

    test('under lists everything a group holds, however deep, and nothing for another kind of layer', () {
      final ws = _nested();
      expect(ws.under(1), [2, 3]);
      expect(ws.under(2), [3]);
      expect(ws.under(4), isEmpty);
      expect(ws.under(-1), isEmpty);
    });

    test('depth counts the groups around a layer', () {
      final ws = _nested();
      expect([for (final l in ws.layers) ws.depth(l)], [0, 1, 2, 0, 0]);
    });

    test('foldedAway maps each layer a closed group hides to the outermost closed group above it', () {
      final ws = _nested();
      expect(ws.foldedAway, {2: 1, 3: 1});
      ws.turnGroup(1);
      expect(ws.foldedAway, {3: 2});
      ws.turnGroup(2);
      expect(ws.foldedAway, isEmpty);
      ws.turnGroup(1);
      expect(ws.foldedAway, {2: 1, 3: 1});
    });
  });

  group('the document', () {
    test('shown counts one more look at the document, forgets what changed and tells document and layers', () {
      final ws = _ws()..lastChange = (layers: true, values: const {});
      expect(_told(ws, ws.shown), {
        WorkspaceAspect.document: 1,
        WorkspaceAspect.layers: 1,
      });
      expect((ws.rev, ws.reads, ws.lastChange), (1, 0, null));
    });

    test('with no engine, reread reads nothing and tells nothing, and Animate stays off though it tells animating', () {
      final ws = _ws();
      expect(_told(ws, ws.reread), isEmpty);
      expect((ws.rev, ws.waiting), (0, false));
      expect(_told(ws, () => ws.animating = true), {
        WorkspaceAspect.animating: 1,
      });
      expect(ws.animating, isFalse);
    });

    test('fxFiles splits an effect list into its files, keeping the spaces inside a path that starts with /', () {
      expect(WorkspaceController.fxFiles(''), isEmpty);
      expect(WorkspaceController.fxFiles('none'), isEmpty);
      expect(WorkspaceController.fxFiles('blur.wgsl glow.fs'), [
        'blur.wgsl',
        'glow.fs',
      ]);
      expect(
        WorkspaceController.fxFiles(
          '/Users/me/My Effects/soft glow.wgsl /lib/tint.fs',
        ),
        ['/Users/me/My Effects/soft glow.wgsl', '/lib/tint.fs'],
      );
      expect(WorkspaceController.fxFiles('none /a b/c.json'), ['/a b/c.json']);
      expect(WorkspaceController.fxFiles('/lib/helper.mjs'), [
        '/lib/helper.mjs',
      ]);
      expect(WorkspaceController.fxFiles('/x/script.anm2@Track1 /y/z.js'), [
        '/x/script.anm2@Track1',
        '/y/z.js',
      ]);
    });

    // The two lists are what the engine wrote as a layer's fx after `fx_file` (edit.sh's `list`, 2026-11-14): each use of
    // a file has six hex digits and a colon in front of it.
    test('fxFiles gives the files of a list whose entries carry IDs, and fxEntries the entries as they are', () {
      const one =
          'b8222e:/Users/me/motolii/shelves/effects/distort/am_reorient360.wgsl';
      const two =
          '22b5b4:/Users/me/motolii/shelves/effects/stylize/ASCII Art.fs '
          'aaaaaa:/lib/am_halftone.wgsl /lib/am_halftone~2.wgsl';
      expect(WorkspaceController.fxFiles(one), [
        '/Users/me/motolii/shelves/effects/distort/am_reorient360.wgsl',
      ]);
      expect(WorkspaceController.fxFiles(two), [
        '/Users/me/motolii/shelves/effects/stylize/ASCII Art.fs',
        '/lib/am_halftone.wgsl',
        '/lib/am_halftone~2.wgsl',
      ]);
      expect(WorkspaceController.fxEntries(two), [
        '22b5b4:/Users/me/motolii/shelves/effects/stylize/ASCII Art.fs',
        'aaaaaa:/lib/am_halftone.wgsl',
        '/lib/am_halftone~2.wgsl',
      ]);
    });
  });

  test('dispose shuts the playhead and the counter of every aspect', () {
    final ws = WorkspaceController()..dispose();
    expect(() => ws.moment.addListener(() {}), throwsFlutterError);
    for (final a in WorkspaceAspect.values) {
      expect(
        () => ws.on[a]!.addListener(() {}),
        throwsFlutterError,
        reason: a.name,
      );
    }
  });

  test('composition settings are per-instance and never leak across controllers or detach', () {
    final ws1 = WorkspaceController();
    ws1.composition.frameRate = 60;
    ws1.composition.duration = 600;
    ws1.composition.size = const Size(3840, 2160);

    final ws2 = WorkspaceController();
    expect(ws2.composition.frameRate, 30);
    expect(ws2.composition.duration, 240);
    expect(ws2.composition.size, const Size(1920, 1080));

    ws2.dispose();
    expect(ws1.composition.frameRate, 60);

    ws1.detach();
    expect(ws1.composition.frameRate, 30);
    expect(ws1.composition.duration, 240);
    ws1.dispose();
  });

  test('activity log notifies observers without coupling WorkspaceController to ACP', () {
    final ws = _ws();
    final seen = <String>[];
    ws.addActivityListener(seen.add);
    ws.setView('workspace', 'Code');
    ws.recordActivity('switched to Code workspace'); // duplicate ignored
    expect(seen, ['switched to Code workspace']);
    expect(ws.recentActivity, ['switched to Code workspace']);

    ws.removeActivityListener(seen.add);
    ws.setView('workspace', 'Edit');
    expect(seen, ['switched to Code workspace']);
    expect(ws.recentActivity, [
      'switched to Code workspace',
      'switched to Edit workspace',
    ]);
  });

  test(
    'PanelRequests is per-instance, resets on detach, and disposes cleanly',
    () {
      final ws1 = WorkspaceController();
      ws1.requests.selectedMarker.value = (1.5, 'M1');
      ws1.requests.askDockSearch();
      ws1.requests.sizeBoxRequested.value = true;
      ws1.requests.requestTimeline('fit');

      final ws2 = WorkspaceController();
      expect(ws2.requests.selectedMarker.value, isNull);
      expect(ws2.requests.dockSearchAwaited, isFalse);
      expect(ws2.requests.sizeBoxRequested.value, isFalse);
      expect(ws2.requests.timelineRequest.value, ('', 0));
      ws2.requests.askDockSearch();
      expect(ws2.requests.dockSearchAwaited, isTrue);
      expect(ws1.requests.dockSearchAsked.value, 1);
      expect(ws2.requests.dockSearchAsked.value, 1);

      ws2.dispose();
      expect(
        () => ws2.requests.timelineRequest.addListener(() {}),
        throwsFlutterError,
      );

      ws1.detach();
      expect(ws1.requests.selectedMarker.value, isNull);
      expect(ws1.requests.dockSearchAwaited, isFalse);
      expect(ws1.requests.sizeBoxRequested.value, isFalse);

      ws1.dispose();
      expect(
        () => ws1.requests.renameRequested.addListener(() {}),
        throwsFlutterError,
      );
    },
  );
}
