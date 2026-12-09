// Persists user JSON presets for JS custom panels under ~/.motolii/panel_presets/.
import 'dart:convert';
import 'dart:developer' show log;
import 'dart:io';

import 'package:motolii/storage/io/host_platform.dart' show userHomeFolder;
import 'package:motolii/storage/io/json_file.dart'
    show backupCorruptFile, fileJsonChecked, fileKeep;

/// Optional directory override for tests so preset tests never touch ~/.motolii.
Directory? panelPresetsDirForTest;

File _presetFile(String panelName) {
  final safe = panelName.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
  final base =
      panelPresetsDirForTest?.path ?? '$userHomeFolder/.motolii/panel_presets';
  return File('$base/$safe.json');
}

final _panelPresetsCache = <String, Map<String, Object?>>{};
final _corruptPanelPresets = <String>{};

/// Clears cached panel presets (for one panel or all) after worker-isolate writes or in tests.
void invalidatePanelPresetsCache([String? panelName]) {
  if (panelName == null) {
    _panelPresetsCache.clear();
    _corruptPanelPresets.clear();
  } else {
    _panelPresetsCache.remove(panelName);
    _corruptPanelPresets.remove(panelName);
  }
}

/// Reads saved presets for [panelName] as a map of preset name -> JSON value.
/// Cached in memory and refreshed by [writePanelPresets] so panel builds avoid sync disk I/O.
Map<String, Object?> readPanelPresets(String panelName) {
  if (_panelPresetsCache[panelName] case final cached?) return cached;
  final f = _presetFile(panelName);
  final res = fileJsonChecked(f);
  if (res.missing) {
    _corruptPanelPresets.remove(panelName);
    return _panelPresetsCache[panelName] = const {};
  }
  if (res.corrupt || res.value is! Map) {
    if (!res.corrupt) {
      backupCorruptFile(f, error: 'Expected JSON object');
    }
    _corruptPanelPresets.add(panelName);
    return _panelPresetsCache[panelName] = const {};
  }
  _corruptPanelPresets.remove(panelName);
  final decoded = res.value as Map;
  return _panelPresetsCache[panelName] = Map<String, Object?>.unmodifiable({
    for (final e in decoded.entries) e.key.toString(): e.value,
  });
}

/// Merges [incoming] preset entries into the saved presets for [panelName].
void mergePanelPresets(String panelName, Map<String, Object?> incoming) {
  if (incoming.isEmpty) return;
  final current = Map<String, Object?>.of(readPanelPresets(panelName));
  if (_corruptPanelPresets.contains(panelName)) {
    final f = _presetFile(panelName);
    backupCorruptFile(f);
    log(
      'mergePanelPresets: refusing to overwrite corrupt ${f.path}',
      name: 'motolii',
    );
    return;
  }
  current.addAll(incoming);
  writePanelPresets(panelName, current);
}

/// Writes [presets] for [panelName] atomically to ~/.motolii/panel_presets/.
void writePanelPresets(String panelName, Map<String, Object?> presets) {
  final f = _presetFile(panelName);
  if (!_panelPresetsCache.containsKey(panelName) && f.existsSync()) {
    readPanelPresets(panelName);
  }
  if (_corruptPanelPresets.contains(panelName)) {
    backupCorruptFile(f);
    log(
      'writePanelPresets: refusing to overwrite corrupt ${f.path}',
      name: 'motolii',
    );
    return;
  }
  _panelPresetsCache[panelName] = Map<String, Object?>.unmodifiable(presets);
  fileKeep(f, const JsonEncoder.withIndent('  ').convert(presets));
}
