// Font files that are not bundled with the app: set text in one, and read the variable-font axes it has.
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueNotifier, visibleForTesting;
import 'package:flutter/services.dart' show FontLoader;
import 'package:motolii/storage/fonts/font_bytes.dart';

/// Font files currently loading, queued, failed, or loaded into Flutter's registry.
final _loading = <String>{};
final _failed = <String>{};
final _ready = <String>{};
final _queue = <String>[];
int _inFlight = 0;
const _maxConcurrentFonts = 2;
Timer? _notifyTimer;

/// Increments whenever one or more external font files finish loading (coalesced to avoid scroll jank).
final fontFilesReady = ValueNotifier<int>(0);

void _scheduleReadyNotify() {
  _notifyTimer ??= Timer(const Duration(milliseconds: 50), () {
    _notifyTimer = null;
    fontFilesReady.value++;
  });
}

void _pumpFontQueue() {
  while (_inFlight < _maxConcurrentFonts && _queue.isNotEmpty) {
    // LIFO so fonts currently scrolled into view load before ones already scrolled past.
    final path = _queue.removeLast();
    if (_ready.contains(path) || _failed.contains(path)) {
      _loading.remove(path);
      continue;
    }
    _inFlight++;
    unawaited(_loadOneFont(path));
  }
}

Future<void> _loadOneFont(String path) async {
  try {
    final bytes = await readFontBytes(path);
    await (FontLoader(
      path,
    )..addFont(Future.value(ByteData.sublistView(bytes)))).load();
    _loading.remove(path);
    if (_ready.add(path)) _scheduleReadyNotify();
  } on Object {
    // Missing or unreadable font keeps the caller's fallback family instead of rendering tofu.
    _loading.remove(path);
    if (_failed.add(path)) _scheduleReadyNotify();
  } finally {
    _inFlight--;
    _pumpFontQueue();
  }
}

/// True once [path] has finished loading (or failed) so per-tile listeners can stop listening.
bool isFontSettled(String path) =>
    path.isEmpty || _ready.contains(path) || _failed.contains(path);

/// True while [path] is actively being read and registered into Flutter's font registry.
bool isFontLoading(String path) =>
    path.isNotEmpty && _loading.contains(path) && !_ready.contains(path);

/// Loads [path] into Flutter's font registry if not already loaded.
Future<void> loadFontFile(String path) async {
  if (path.isEmpty || _ready.contains(path) || _failed.contains(path)) return;
  _loading.add(path);
  try {
    final bytes = await readFontBytes(path);
    await (FontLoader(
      path,
    )..addFont(Future.value(ByteData.sublistView(bytes)))).load();
    _loading.remove(path);
    if (_ready.add(path)) fontFilesReady.value++;
  } on Object {
    // Missing or unreadable font keeps the caller's fallback family instead of rendering tofu.
    _loading.remove(path);
    if (_failed.add(path)) fontFilesReady.value++;
  }
}

/// Drops a queued (not yet started) font file when its tile scrolls off-screen.
void cancelQueuedFontFile(String path) {
  if (path.isEmpty) return;
  final idx = _queue.indexOf(path);
  if (idx >= 0) {
    _queue.removeAt(idx);
    _loading.remove(path);
  }
}

/// Returns the font family for [path] once loaded, or null while loading / if unreadable so the
/// caller's existing fontFamily and fallbacks remain active without falling back to Ahem tofu.
/// When [deferLoad] is true (e.g. during fast scrolling), avoids queuing new disk reads.
String? fontFileFamily(String path, {bool deferLoad = false}) {
  if (path.isEmpty || _failed.contains(path)) return null;
  if (_ready.contains(path)) return path;
  if (deferLoad) return null;
  if (_loading.add(path)) {
    _queue.add(path);
    Zone.root.run(_pumpFontQueue);
  } else {
    // Promote already-queued visible font to the top of the LIFO stack.
    final idx = _queue.indexOf(path);
    if (idx >= 0 && idx != _queue.length - 1) {
      _queue
        ..removeAt(idx)
        ..add(path);
    }
  }
  return null;
}

@visibleForTesting
int get queuedFontFileCountForTest => _queue.length;

@visibleForTesting
bool isFontQueuedForTest(String path) => _queue.contains(path);

@visibleForTesting
void resetFontFileQueueForTest() {
  _notifyTimer?.cancel();
  _notifyTimer = null;
  _queue.clear();
  _loading.clear();
  _failed.clear();
  _ready.clear();
  _inFlight = 0;
}

/// One variable-font axis: its four-letter tag (wght, wdth, slnt, GRAD, ...), the name the font gives it, and its
/// range and default.
typedef FontAxis = ({
  String tag,
  String name,
  double min,
  double def,
  double max,
});

final _axes = <String, Future<List<FontAxis>>>{};

/// The variable-font axes of the font file [path] that a font shows to people, as its fvar table lists them; empty
/// for a font that has none or a file that cannot be read. In a collection (.ttc) the first font's. The layout is the
/// OpenType specification's: the table directory (offset 4 numTables, records of 16 bytes from 12 with the offset at
/// +8), the TTC header (offset 12, the first font's offset), fvar (axesArrayOffset at 4, axisCount at 8, axisSize at
/// 10; each axis a tag, min, default and max as 16.16 Fixed, flags at 16 and axisNameID at 18; an axis flagged
/// HIDDEN_AXIS, 0x0001, is one the specification says not to show) and name (count at 2, stringOffset at 4, records
/// of 12 bytes from 6: platformID, encodingID, languageID, nameID, length, offset). An axis without a name keeps its
/// tag.
Future<List<FontAxis>> fontFileAxes(String path) =>
    _axes[path] ??= readFontBytes(path)
        .then(_readAxes, onError: (Object _) => const <FontAxis>[]);

List<FontAxis> _readAxes(Uint8List bytes) {
  try {
    final b = ByteData.sublistView(bytes);
    String tag(int at) => String.fromCharCodes(bytes.sublist(at, at + 4));
    final font = tag(0) == 'ttcf' ? b.getUint32(12) : 0;
    final tables = {
      for (var i = 0, n = b.getUint16(font + 4); i < n; i++)
        tag(font + 12 + 16 * i): b.getUint32(font + 12 + 16 * i + 8),
    };
    final fvar = tables['fvar'];
    if (fvar == null) return const [];
    final size = b.getUint16(fvar + 10);
    double fixed(int at) => b.getInt32(at) / 65536;
    return [
      for (
        var a = 0, at = fvar + b.getUint16(fvar + 4);
        a < b.getUint16(fvar + 8);
        a++, at += size
      )
        if (b.getUint16(at + 16) & 1 == 0)
          (
            tag: tag(at),
            name:
                _name(bytes, b, tables['name'], b.getUint16(at + 18)) ??
                tag(at),
            min: fixed(at + 4),
            def: fixed(at + 8),
            max: fixed(at + 12),
          ),
    ];
  } on RangeError {
    // A damaged file lists no axes.
  }
  return const [];
}

/// The string [id] of the name table at [table]: Windows' US English first, then any Windows one (UTF-16BE), then a
/// Macintosh one (Roman, read as Latin-1).
String? _name(Uint8List bytes, ByteData b, int? table, int id) {
  if (table == null) return null;
  final strings = table + b.getUint16(table + 4);
  String? windows, english, mac;
  for (var i = 0, n = b.getUint16(table + 2); i < n; i++) {
    final r = table + 6 + 12 * i;
    if (b.getUint16(r + 6) != id) continue;
    final from = strings + b.getUint16(r + 10), length = b.getUint16(r + 8);
    switch (b.getUint16(r)) {
      case 3:
        final s = String.fromCharCodes([
          for (var k = 0; k + 1 < length; k += 2) b.getUint16(from + k),
        ]);
        windows ??= s;
        if (b.getUint16(r + 4) == 0x409) english ??= s;
      case 1:
        mac ??= String.fromCharCodes(bytes.sublist(from, from + length));
    }
  }
  return english ?? windows ?? mac;
}
