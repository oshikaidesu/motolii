// Window settings that persist between runs (the zoom and the skin), stored in ~/.motolii/window.xml like this:
//   <Motolii><Window><Zoom Value="1.17"/><Skin Value="labs"/></Window></Motolii>

import 'dart:io';

import 'package:flutter/foundation.dart' show ValueNotifier, visibleForTesting;
import 'package:motolii/storage/host_platform.dart' show userHomeFolder;
import 'package:motolii/storage/json_file.dart' show fileKeep;

/// Reads and writes the window settings file, backed by an in-memory cache to avoid per-frame disk I/O.
abstract final class WindowFile {
  /// Increments on every [set], allowing listeners to react without polling disk.
  static final revision = ValueNotifier<int>(0);

  @visibleForTesting
  static File? fileForTest;

  static Map<String, String>? _cache;
  static String? _cachedPath;
  static DateTime? _cachedModified;

  static File get _file =>
      fileForTest ?? File('$userHomeFolder/.motolii/window.xml');

  @visibleForTesting
  static void resetCacheForTest() {
    _cache = null;
    _cachedPath = null;
    _cachedModified = null;
  }

  static String _escapeXml(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('"', '&quot;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');

  static final _xmlEntity = RegExp(r'&(amp|quot|lt|gt|apos);');

  static String _unescapeXml(String s) => s.replaceAllMapped(
    _xmlEntity,
    (m) => switch (m.group(1)) {
      'amp' => '&',
      'quot' => '"',
      'lt' => '<',
      'gt' => '>',
      'apos' => "'",
      _ => m.group(0)!,
    },
  );

  static Map<String, String> _all({bool checkDisk = false}) {
    final file = _file;
    final path = file.path;
    DateTime? modified;
    if (checkDisk) {
      try {
        modified = file.statSync().modified;
      } catch (_) {}
    }
    if (_cache != null &&
        _cachedPath == path &&
        (!checkDisk || _cachedModified == modified)) {
      return _cache!;
    }
    _cachedPath = path;
    try {
      modified ??= file.statSync().modified;
      _cachedModified = modified;
      return _cache = {
        for (final m in RegExp(
          r'<(\w+)\s+Value="([^"]*)"\s*/>',
        ).allMatches(file.readAsStringSync()))
          m.group(1)!: _unescapeXml(m.group(2)!),
      };
    } catch (_) {
      _cachedModified = null;
      return _cache = {};
    }
  }

  /// The saved value for [name], or null if none is saved.
  static String? get(String name) => _all()[name];

  /// The folder the home screen lists projects from, or null to use the default (~/Movies/Motolii).
  static String? get projectsFolder => get('ProjectsFolder');
  static set projectsFolder(String? v) => set('ProjectsFolder', v);

  /// The last project the user opened, so the home screen can show "continue from here".
  static String? get lastProject => get('LastProject');
  static set lastProject(String? v) => set('LastProject', v);

  /// Preferred app language (`'auto'`/null follows OS locale, or ISO 639-1 like `'en'`, `'ja'`).
  static String? get language => get('Language');
  static set language(String? v) =>
      set('Language', v == null || v == 'auto' ? null : v);

  /// Whether guides written in another language translate offline automatically.
  static bool get autoTranslate => (get('AutoTranslate') ?? 'true') == 'true';
  static set autoTranslate(bool v) => set('AutoTranslate', '$v');

  /// Saves [value] for [name] and leaves the other settings as they were. A null [value] removes the setting.
  static void set(String name, String? value) {
    final all = _all(checkDisk: true);
    value == null ? all.remove(name) : all[name] = value;
    final file = _file;
    fileKeep(
      file,
      '<?xml version="1.0" encoding="UTF-8"?>\n<Motolii>\n\t<Window>\n${[for (final e in all.entries) '\t\t<${e.key} Value="${_escapeXml(e.value)}"/>'].join('\n')}\n\t</Window>\n</Motolii>\n',
    );
    try {
      _cachedModified = file.statSync().modified;
    } catch (_) {}
    revision.value++;
  }
}
