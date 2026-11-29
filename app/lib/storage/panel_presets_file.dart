// Persists user JSON presets for JS custom panels under ~/.motolii/panel_presets/.
import 'dart:convert';
import 'dart:io';

import 'package:motolii/storage/host_platform.dart' show homeFolder;

File _presetFile(String panelName) {
  final safe = panelName.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
  return File('$homeFolder/.motolii/panel_presets/$safe.json');
}

final _panelPresetsCache = <String, Map<String, Object?>>{};

/// Reads saved presets for [panelName] as a map of preset name -> JSON value.
/// Cached in memory and refreshed by [writePanelPresets] so panel builds avoid sync disk I/O.
Map<String, Object?> readPanelPresets(String panelName) {
  if (_panelPresetsCache[panelName] case final cached?) return cached;
  try {
    final f = _presetFile(panelName);
    if (!f.existsSync()) return _panelPresetsCache[panelName] = const {};
    final decoded = jsonDecode(f.readAsStringSync());
    if (decoded is Map) {
      return _panelPresetsCache[panelName] = Map<String, Object?>.unmodifiable({
        for (final e in decoded.entries) e.key.toString(): e.value,
      });
    }
  } catch (_) {}
  return _panelPresetsCache[panelName] = const {};
}

/// Merges [incoming] preset entries into the saved presets for [panelName].
void mergePanelPresets(String panelName, Map<String, Object?> incoming) {
  if (incoming.isEmpty) return;
  final current = Map<String, Object?>.of(readPanelPresets(panelName));
  current.addAll(incoming);
  writePanelPresets(panelName, current);
}

/// Writes [presets] for [panelName] atomically to ~/.motolii/panel_presets/.
void writePanelPresets(String panelName, Map<String, Object?> presets) {
  _panelPresetsCache[panelName] = Map<String, Object?>.unmodifiable(presets);
  try {
    final f = _presetFile(panelName);
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(presets));
  } catch (_) {}
}
