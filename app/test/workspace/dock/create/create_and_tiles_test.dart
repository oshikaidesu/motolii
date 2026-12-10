// Tests TileMoving VSync-aligned 24fps/12fps math, tileMoments (32 frames),
// EffectTiles library folders, isSolidFile cross-platform helper, and CreateCommands fx_file path.
import 'dart:ffi' hide Size;
import 'dart:typed_data';

import 'package:ffi/ffi.dart' show StringUtf8Pointer, Utf8, Utf8Pointer, using;
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/bridge/motolii.dart';
import 'package:motolii/bridge/motolii_bindings.dart' as c;
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/painting/app_glyphs.dart';
import 'package:motolii/workspace/dock/create/create_catalog.dart'
    show isSolidFile;
import 'package:motolii/workspace/dock/create/create_commands.dart';
import 'package:motolii/workspace/dock/create/create_tile.dart';
import 'package:motolii/workspace/dock/common/shelf_context.dart';
import 'package:motolii/workspace/dock/common/tile_moving.dart';
import 'package:motolii/workspace/state/extensions/tiles/effect_tiles.dart';
import 'package:motolii/workspace/state/extensions/tiles/tile_frames.dart';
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
  Map<String, dynamic> documentSnapshot = const {'layers': <int>[]};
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
  List<int> get layers => const [];
  @override
  String whole(String file) => file;

  @override
  T withStrings<T>(List<String> words, T Function(List<Pointer<Utf8>>) call) =>
      using((a) => call([for (final w in words) w.toNativeUtf8(allocator: a)]));

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  test('tileMoments uses 32 frames at 24 fps (~1.33s) with still at 20', () {
    expect(tileMoments.length, 32);
    expect(tileStill, 20);
    expect(tileMoments.first, closeTo(0.1, 1e-9));
    expect(tileMoments.last, closeTo(0.1 + 31 / 24, 1e-9));
  });

  test('TileMoving selects 12fps for 16-frame caches and 24fps for 32-frame caches with drift-free VSync math', () {
    expect(TileMoving.targetFpsFor(16), 12);
    expect(TileMoving.targetFpsFor(24), 24);
    expect(TileMoving.targetFpsFor(32), 24);

    // Exact 24fps step progression over 120Hz VSyncs (rounded timestamps) -> flips every 5 VSyncs with zero drift.
    final steps120 = [
      for (var vsync = 0; vsync < 120; vsync++)
        TileMoving.stepForElapsed(
          Duration(microseconds: (vsync * 1000000 / 120).round()),
          targetFps: 24,
          phaseOffsetUs: 0,
        ),
    ];
    expect(steps120.first, 0);
    expect(steps120[5], 1);
    expect(steps120[15], 3);
    expect(steps120[30], 6);
    expect(steps120.last, 23);
    // Exact 24 transitions in 1 second (steps 0..23 -> 24 unique values) with zero cumulative drift.
    expect(steps120.toSet().length, 24);

    // Exact 12fps step progression over 60Hz VSyncs (rounded timestamps) -> 12 unique steps in 1 second.
    final steps60 = [
      for (var vsync = 0; vsync < 60; vsync++)
        TileMoving.stepForElapsed(
          Duration(microseconds: (vsync * 1000000 / 60).round()),
          targetFps: 12,
          phaseOffsetUs: 0,
        ),
    ];
    expect(steps60.toSet().length, 12);

    // 3 phase offsets are strictly distinct within one frame interval.
    final offsets = {
      for (var i = 0; i < 30; i++)
        TileMoving.phaseOffsetUsFor('tile_$i.png', 24),
    };
    expect(offsets.length, 3);
    for (final off in offsets) {
      expect(off, inInclusiveRange(0, 1000000 ~/ 24));
    }

    // Ping-pong indexing for both 16-frame and 32-frame sequences.
    expect(TileMoving.pingPongFrame(0, 16), 0);
    expect(TileMoving.pingPongFrame(15, 16), 15);
    expect(TileMoving.pingPongFrame(16, 16), 14);
    expect(TileMoving.pingPongFrame(30, 16), 0);

    expect(TileMoving.pingPongFrame(0, 32), 0);
    expect(TileMoving.pingPongFrame(31, 32), 31);
    expect(TileMoving.pingPongFrame(32, 32), 30);
    expect(TileMoving.pingPongFrame(62, 32), 0);
  });

  test('EffectTiles.library includes solids and materials; isSolidFile handles Windows and POSIX paths', () {
    final dirs = EffectTiles.library;
    expect(dirs.any((d) => d.endsWith('/solids')), isTrue);
    expect(dirs.any((d) => d.endsWith('/materials')), isTrue);

    expect(isSolidFile('/Users/me/shelves/solids/Tunnel.js'), isTrue);
    expect(isSolidFile(r'C:\motolii\shelves\solids\Tunnel.js'), isTrue);
    expect(isSolidFile('/Users/me/shelves/materials/glass.mat'), isFalse);
  });

  test('CreateCommands uses fx_file (not raw say fx) for new .mat and solids/*.js layers', () {
    final spy = _SpyBindings();
    final engine = _FakeEngine(spy);
    final ws = WorkspaceController()..project.join(engine);
    addTearDown(ws.dispose);
    final ctx = ShelfContext(
      'Create',
      ShelfMemory(),
      '',
      ws,
      (fn) => fn(),
      () {},
    );
    final commands = CreateCommands(ctx);

    // Custom .mat with nothing selected -> creates solid ball + attaches via fx_file.
    commands.make(
      CreateTile(
        'Liquid Metal',
        AppGlyphs.radial,
        WindowTokens.toneShape,
        '',
        'Custom material',
        file: '/shelves/materials/liquid_metal.mat',
      ),
    );
    expect(
      spy.calls.any(
        (c) =>
            c.call == 'fx_file' &&
            c.layer == -1 &&
            c.word == '/shelves/materials/liquid_metal.mat',
      ),
      isTrue,
    );
    expect(spy.calls.any((c) => c.call == 'say' && c.name == 'fx'), isFalse);

    // Procedural solids/*.js (Windows backslash path!) with nothing selected -> creates solid cube + attaches via fx_file.
    spy.calls.clear();
    commands.make(
      CreateTile(
        'Tunnel',
        AppGlyphs.polygon,
        WindowTokens.toneShape,
        '',
        'Procedural solid',
        file: r'C:\shelves\solids\Tunnel.js',
      ),
    );
    expect(
      spy.calls.any(
        (c) =>
            c.call == 'fx_file' &&
            c.layer == -1 &&
            c.word == r'C:\shelves\solids\Tunnel.js',
      ),
      isTrue,
    );
    expect(spy.calls.any((c) => c.call == 'say' && c.name == 'fx'), isFalse);
  });
}
