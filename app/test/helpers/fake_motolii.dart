// Shared fake Motolii engine and MotoliiBindings spy for Dart unit/widget tests.
import 'dart:ffi' hide Size;
import 'dart:typed_data';

import 'package:ffi/ffi.dart' show StringUtf8Pointer, Utf8, Utf8Pointer, using;
import 'package:motolii/bridge/motolii.dart';
import 'package:motolii/bridge/motolii_bindings.dart' as c;

typedef FakeLaterCall = ({
  String call,
  int layer,
  String name,
  String word,
  double number,
});

typedef FakeDragUpdateCall = ({String by, double a, double b});

class FakeMotoliiBindings implements c.MotoliiBindings {
  int _ticket = 0;
  final calls = <FakeLaterCall>[];
  final dragUpdates = <FakeDragUpdateCall>[];
  void Function(FakeLaterCall call)? onLater;

  static final _emptyUtf8 = ''.toNativeUtf8();

  void clear() {
    calls.clear();
    dragUpdates.clear();
  }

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
    final entry = (
      call: call == nullptr ? '' : call.toDartString(),
      layer: layer,
      name: name == nullptr ? '' : name.toDartString(),
      word: word == nullptr ? '' : word.toDartString(),
      number: number,
    );
    calls.add(entry);
    onLater?.call(entry);
    return ++_ticket;
  }

  @override
  // ignore: non_constant_identifier_names
  int motolii_drag_update(
    Pointer<c.Motolii> m,
    Pointer<Utf8> by,
    double a,
    double b,
  ) {
    dragUpdates.add((by: by == nullptr ? '' : by.toDartString(), a: a, b: b));
    return 1;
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
  // ignore: non_constant_identifier_names
  Pointer<Utf8> motolii_kind_of(Pointer<Utf8> file) => _emptyUtf8;

  @override
  // ignore: non_constant_identifier_names
  Pointer<Utf8> motolii_effects(Pointer<c.Motolii> m) => _emptyUtf8;

  @override
  // ignore: non_constant_identifier_names
  int motolii_sound_spectrum(
    Pointer<c.Motolii> m,
    int layer,
    double at,
    Pointer<Float> out,
    int bands,
  ) => 0;

  @override
  // ignore: non_constant_identifier_names
  int motolii_loudness_over(
    Pointer<c.Motolii> m,
    int layer,
    double from,
    double to,
    int count,
    Pointer<Float> out,
  ) => 0;

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class FakeMotolii implements Motolii {
  FakeMotolii([FakeMotoliiBindings? bindings])
    : spy = bindings ?? FakeMotoliiBindings();

  final FakeMotoliiBindings spy;

  @override
  String get libPath => '';
  @override
  bool get isClosed => false;
  @override
  FakeMotoliiBindings get bindings => spy;
  @override
  EngineHandle get handle => nullptr;
  @override
  Map<String, dynamic> documentSnapshot = const {'layers': <int>[]};
  @override
  final layerSnapshots = <int, Map<String, dynamic>>{};
  @override
  final folders = <String, List<(String, String)>>{};
  @override
  final shelfItems = <String, ShelfItem>{};
  @override
  final shelfListings = <String, List<ShelfItem>>{};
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

  void setWord(int id, String name, String value) {
    final snap = layerSnapshots[id];
    if (snap == null) return;
    final words = Map<String, dynamic>.from((snap['word'] as Map?) ?? const {});
    words[name] = value;
    layerSnapshots[id] = {...snap, 'word': words};
  }

  void setValue(int id, String name, double value) {
    final snap = layerSnapshots[id];
    if (snap == null) return;
    final vals = Map<String, dynamic>.from((snap['value'] as Map?) ?? const {});
    vals[name] = value;
    layerSnapshots[id] = {...snap, 'value': vals};
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}
