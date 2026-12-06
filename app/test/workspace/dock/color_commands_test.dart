// Tests ColorCommands whitelist (engine/document/kinds.h), multi-select peer filtering,
// gradient safety for non-gradient targets, and gradient stop picking vs solid preset replacement.
import 'dart:ffi' hide Size;
import 'dart:typed_data';
import 'dart:ui';

import 'package:ffi/ffi.dart' show StringUtf8Pointer, Utf8, Utf8Pointer, using;
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/bridge/motolii.dart';
import 'package:motolii/bridge/motolii_bindings.dart' as c;
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/workspace/dock/colors/color_commands.dart';
import 'package:motolii/workspace/dock/colors/colors_controller.dart';
import 'package:motolii/workspace/shelf/shelf_context.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

typedef _Call = ({
  String call,
  int layer,
  String name,
  String word,
  double num,
});

class _SpyBindings implements c.MotoliiBindings {
  int _ticket = 0;
  final calls = <_Call>[];

  @override
  // ignore: non_constant_identifier_names
  int motolii_rate(Pointer<c.Motolii> m) => 60;

  @override
  // ignore: non_constant_identifier_names
  int motolii_later(
    Pointer<c.Motolii> m,
    Pointer<Utf8> call,
    int layer,
    Pointer<Utf8> name,
    Pointer<Utf8> word,
    double number,
  ) {
    calls.add((
      call: call == nullptr ? '' : call.toDartString(),
      layer: layer,
      name: name == nullptr ? '' : name.toDartString(),
      word: word == nullptr ? '' : word.toDartString(),
      num: number,
    ));
    return ++_ticket;
  }

  @override
  // ignore: non_constant_identifier_names
  int motolii_answer(Pointer<c.Motolii> m, int ticket) => 1;

  @override
  // ignore: non_constant_identifier_names
  Pointer<Utf8> motolii_answer_why(Pointer<c.Motolii> m) => nullptr;

  @override
  // ignore: non_constant_identifier_names
  Pointer<Utf8> motolii_error(Pointer<c.Motolii> m) => nullptr;

  static final _emptyUtf8 = ''.toNativeUtf8();

  @override
  // ignore: non_constant_identifier_names
  Pointer<Utf8> motolii_kind_of(Pointer<Utf8> file) => _emptyUtf8;

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _FakeEngine implements Motolii {
  _FakeEngine(this.spy);
  final _SpyBindings spy;

  @override
  String get libPath => '';
  @override
  bool get isClosed => false;
  @override
  c.MotoliiBindings get bindings => spy;
  @override
  EngineHandle get handle => nullptr;
  @override
  Map<String, dynamic> documentSnapshot = const {};
  @override
  final layerSnapshots = <int, Map<String, dynamic>>{};
  @override
  bool structureTaken = false;
  @override
  final layersTaken = <int>{};
  @override
  bool layerListTaken = false;
  @override
  final shownOf = <String, Shown?>{};
  @override
  final kindProperties = <String, Set<String>>{};
  @override
  final asked = <int, Set<String>>{};
  @override
  final fontKinds = <String, Set<String>>{};
  @override
  Map<String, dynamic> momentSnapshot = const {'layer': <String, dynamic>{}};
  @override
  String get answerWhy => '';
  @override
  Float64List timeLayout = Float64List(0);
  @override
  final timeIndex = <int, int>{};
  @override
  void takeSnapshots([int taken = 1]) {}
  @override
  final Set<String> shaping = const {};
  @override
  Set<int> watched = const {};
  @override
  void Function({
    required bool document,
    required bool moment,
    required bool cache,
  })?
  listener;
  @override
  List<int> get layers =>
      ((documentSnapshot['layers'] as List<dynamic>?) ?? const []).cast<int>();
  @override
  String whole(String file) => file;

  @override
  T withStrings<T>(List<String> words, T Function(List<Pointer<Utf8>>) call) =>
      using((a) => call([for (final w in words) w.toNativeUtf8(allocator: a)]));

  void seedLayers(Map<int, ({String kind, String name, String fill})> items) {
    put({
      'document': {
        'layers': items.keys.toList(),
        'seconds': 8.0,
        'wide': 1920,
        'high': 1080,
        'work': [0.0, 8.0],
        'marks': '',
        'guides': '',
        'settings': '',
      },
      'layer': {
        '0': {
          'word': {'background': '111111'},
          'value': {'frame_rate': 60, 'bpm': 0},
        },
        for (final e in items.entries)
          '${e.key}': {
            'word': {
              'kind': e.value.kind,
              'name': e.value.name,
              'fill': e.value.fill,
              'stroke': '',
              'label': 'none',
            },
            'value': {
              'start': 0.0,
              'duration': -1.0,
              'visible': 1.0,
              'lock': 0.0,
              'parent': 0.0,
              'stroke_width': 0.0,
            },
            'words': <String, List<String>>{},
            'keys': <double>[],
            'keyTimes': <String, List<double>>{},
            'keyValues': <String, List<double>>{},
            'keyEasings': <String, List<String>>{},
          },
      },
    });
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  test(
    'acceptsColorProp and acceptsGradientBlend match engine/document/kinds.h',
    () {
      // fill: text, solid, shape, light
      for (final k in const ['text', 'solid', 'shape', 'light']) {
        expect(
          ColorCommands.acceptsColorProp(k, 'fill'),
          isTrue,
          reason: '$k fill',
        );
      }
      for (final k in const [
        'video',
        'image',
        'audio',
        'camera',
        'environment',
        'group',
        'behaviour',
        'stage',
        '',
      ]) {
        expect(
          ColorCommands.acceptsColorProp(k, 'fill'),
          isFalse,
          reason: '$k fill',
        );
      }

      // stroke, extra strokes, copy_fill, bevel/side/back_color: text, shape, image
      for (final prop in const [
        'stroke',
        'a1b2c3:stroke',
        'copy_fill',
        'bevel_color',
        'side_color',
        'back_color',
      ]) {
        for (final k in const ['text', 'shape', 'image']) {
          expect(
            ColorCommands.acceptsColorProp(k, prop),
            isTrue,
            reason: '$k $prop',
          );
        }
        for (final k in const [
          'video',
          'solid',
          'light',
          'camera',
          'environment',
          'stage',
        ]) {
          expect(
            ColorCommands.acceptsColorProp(k, prop),
            isFalse,
            reason: '$k $prop',
          );
        }
      }

      // background: stage, environment
      for (final k in const ['stage', 'environment']) {
        expect(ColorCommands.acceptsColorProp(k, 'background'), isTrue);
      }
      for (final k in const [
        'video',
        'image',
        'text',
        'solid',
        'shape',
        'light',
        'camera',
      ]) {
        expect(ColorCommands.acceptsColorProp(k, 'background'), isFalse);
      }

      // effect_background / id:effect_background: visible kinds
      for (final prop in const [
        'effect_background',
        'deadbe:effect_background',
      ]) {
        for (final k in const ['video', 'image', 'text', 'solid', 'shape']) {
          expect(
            ColorCommands.acceptsColorProp(k, prop),
            isTrue,
            reason: '$k $prop',
          );
        }
        for (final k in const [
          'light',
          'camera',
          'environment',
          'stage',
          'behaviour',
        ]) {
          expect(
            ColorCommands.acceptsColorProp(k, prop),
            isFalse,
            reason: '$k $prop',
          );
        }
      }

      // gradient_blend: text, shape, stage, environment
      for (final k in const ['text', 'shape', 'stage', 'environment']) {
        expect(
          ColorCommands.acceptsGradientBlend(k),
          isTrue,
          reason: '$k gradient_blend',
        );
      }
      for (final k in const [
        'solid',
        'light',
        'image',
        'video',
        'camera',
        '',
      ]) {
        expect(
          ColorCommands.acceptsGradientBlend(k),
          isFalse,
          reason: '$k gradient_blend',
        );
      }
    },
  );

  test('light fill and image stroke are accepted; video fill falls back cleanly', () {
    final spy = _SpyBindings();
    final engine = _FakeEngine(spy)
      ..seedLayers({
        1: (kind: 'light', name: 'Sun', fill: 'ffffff'),
        2: (kind: 'image', name: 'Photo', fill: ''),
        3: (kind: 'video', name: 'Clip', fill: ''),
      });
    final ws = WorkspaceController()..project.join(engine);
    final colors = ColorsController();
    addTearDown(ws.dispose);
    addTearDown(colors.dispose);
    final mem = ShelfMemory();
    final ctx = ShelfContext('Colors', mem, '', ws, (fn) => fn(), () {});
    final commands = ColorCommands(ctx, colors);

    // Light accepts fill, rejects gradient_blend.
    ws.select(1);
    expect(commands.colored, 1);
    expect(commands.allowsGradient, isFalse);
    commands.takeColor(const Color(0xFFFFAA00), solid: true);
    expect(
      spy.calls.where(
        (c) => c.call == 'say' && c.layer == 1 && c.name == 'fill',
      ),
      isNotEmpty,
    );

    // Image accepts stroke (auto-sets stroke_width = 6), rejects fill.
    spy.calls.clear();
    ws.select(2);
    ws.aim = 'fill';
    expect(commands.colored, isNull);
    ws.aim = 'stroke';
    expect(commands.colored, 2);
    expect(commands.allowsGradient, isFalse);
    commands.takeColor(const Color(0xFF00CCFF), solid: true);
    expect(
      spy.calls.any(
        (c) =>
            c.call == 'say' &&
            c.layer == 2 &&
            c.name == 'stroke' &&
            c.word == '00ccff',
      ),
      isTrue,
    );
    expect(
      spy.calls.any(
        (c) =>
            c.call == 'set' &&
            c.layer == 2 &&
            c.name == 'stroke_width' &&
            c.num == 6,
      ),
      isTrue,
    );

    // Video fill falls back to ws.ink without sending any layer property write.
    spy.calls.clear();
    ws.select(3);
    ws.aim = 'fill';
    expect(commands.colored, isNull);
    commands.takeColor(const Color(0xFF334455), solid: true);
    expect(ws.ink, '334455');
    expect(spy.calls.where((c) => c.call == 'say'), isEmpty);
  });

  test('mixed multi-select filters unsupported video peers and non-gradient solid peers', () {
    final spy = _SpyBindings();
    final engine = _FakeEngine(spy)
      ..seedLayers({
        1: (kind: 'text', name: 'Title', fill: 'ffffff'),
        2: (kind: 'video', name: 'Clip', fill: ''),
        3: (kind: 'solid', name: 'Cube', fill: 'aaaaaa'),
      });
    final ws = WorkspaceController()..project.join(engine);
    final colors = ColorsController();
    addTearDown(ws.dispose);
    addTearDown(colors.dispose);
    final ctx = ShelfContext(
      'Colors',
      ShelfMemory(),
      '',
      ws,
      (fn) => fn(),
      () {},
    );
    final commands = ColorCommands(ctx, colors);

    // Multi-select Text (1) + Video (2) + Solid (3), keeping primary = Text (1).
    ws.select(1);
    ws.pickMany({1, 2, 3}, lead: 1);

    // Solid color fill -> sent to Text (1) and Solid (3), NEVER Video (2).
    commands.takeColor(const Color(0xFFFF1122), solid: true);
    final fillLayers = spy.calls
        .where((c) => c.call == 'say' && c.name == 'fill')
        .map((c) => c.layer)
        .toSet();
    expect(fillLayers, {1, 3});
    expect(fillLayers.contains(2), isFalse);

    // Gradient -> gradient_blend and gradient fill ONLY sent to Text (1), NEVER Video (2) or Solid (3).
    spy.calls.clear();
    commands.putGradient(const [Color(0xFFFF0000), Color(0xFF0000FF)], 'oklab');
    final gradFillLayers = spy.calls
        .where((c) => c.call == 'say' && c.name == 'fill')
        .map((c) => c.layer)
        .toSet();
    final blendLayers = spy.calls
        .where((c) => c.call == 'say' && c.name == 'gradient_blend')
        .map((c) => c.layer)
        .toSet();
    expect(gradFillLayers, {1});
    expect(blendLayers, {1});

    // Primary Solid (3): gradient click applies leading solid color safely and never sends gradient_blend.
    spy.calls.clear();
    ws.select(3);
    expect(commands.allowsGradient, isFalse);
    commands.putGradient(const [Color(0xFF112233), Color(0xFF445566)], 'oklab');
    expect(spy.calls.any((c) => c.name == 'gradient_blend'), isFalse);
    expect(
      spy.calls.any(
        (c) =>
            c.call == 'say' &&
            c.layer == 3 &&
            c.name == 'fill' &&
            c.word == '112233',
      ),
      isTrue,
    );

    // setBlend on Solid does nothing and never calls engine.
    spy.calls.clear();
    commands.setBlend('fill', 'hue');
    expect(spy.calls, isEmpty);
  });

  test('solid preset replaces gradient unless a gradient stop was explicitly clicked', () {
    final ws = WorkspaceController();
    final colors = ColorsController();
    addTearDown(ws.dispose);
    addTearDown(colors.dispose);

    final ctx = ShelfContext(
      'Colors',
      ShelfMemory(),
      '',
      ws,
      (fn) => fn(),
      () {},
    );
    final commands = ColorCommands(ctx, colors);

    // Start with a 2-stop gradient, no stop explicitly clicked.
    ws.ink = 'ff0000@0.000 0000ff@1.000';
    colors.stop = 0;
    colors.stopPicked = false;

    // Clicking a solid preset without clicking a stop switches to solid.
    commands.takeColor(const Color(0xFF00FF00), solid: true);
    expect(ws.ink, '00ff00');
    expect(colors.stopPicked, isFalse);

    // Put gradient back, then explicitly click stop 1.
    commands.putGradient(const [Color(0xFFFF0000), Color(0xFF0000FF)], 'rgb');
    expect(colors.stopPicked, isFalse);

    colors.stop = 1;
    colors.stopPicked = true;

    // Now clicking a solid preset edits stop 1 instead of replacing with solid.
    commands.takeColor(const Color(0xFF00FF00), solid: true);
    expect(ws.ink, 'ff0000@0.000 00ff00@1.000');
    expect(colors.stopPicked, isTrue);

    // Switching to another gradient preset clears stopPicked.
    commands.putGradient(const [Color(0xFFFFFFFF), Color(0xFF000000)], 'rgb');
    expect(colors.stopPicked, isFalse);
  });
}
