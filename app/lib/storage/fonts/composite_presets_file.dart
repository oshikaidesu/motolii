// User-saved Composite Font presets stored in ~/.motolii/composite_presets.json.
import 'dart:convert';
import 'dart:io';

import 'package:motolii/storage/host_platform.dart' show userHomeFolder;
import 'package:motolii/storage/json_file.dart' show fileKeep, fileList;

typedef StoredCompositePreset = ({
  String id,
  String name,
  String base,
  Map<String, String> classes,
});

File _presetsFile = File('$userHomeFolder/.motolii/composite_presets.json');

/// Sets where custom composite font presets are stored. Tests redirect this to a temp file.
void compositePresetsAt(File f) => _presetsFile = f;

/// Reads user-saved composite font presets from disk, ignoring malformed entries.
List<StoredCompositePreset> compositePresetsKept() {
  final out = <StoredCompositePreset>[];
  for (final item in fileList(_presetsFile)) {
    if (item is! Map) continue;
    final id = item['id'];
    final name = item['name'];
    final base = item['base'];
    final rawClasses = item['classes'];
    if (id is! String ||
        id.isEmpty ||
        name is! String ||
        name.trim().isEmpty ||
        base is! String) {
      continue;
    }
    final classes = <String, String>{};
    if (rawClasses is Map) {
      for (final entry in rawClasses.entries) {
        final k = '${entry.key}'.trim();
        final v = entry.value;
        if (k.isNotEmpty && v is String && v.isNotEmpty) {
          classes[k == 'upper' ? 'latin' : k] = v;
        }
      }
    }
    out.add((
      id: id,
      name: name.trim(),
      base: base,
      classes: Map.unmodifiable(classes),
    ));
  }
  return out;
}

/// Persists user-saved composite font presets atomically.
void compositePresetsKeep(List<StoredCompositePreset> presets) => fileKeep(
  _presetsFile,
  jsonEncode([
    for (final p in presets)
      {'id': p.id, 'name': p.name, 'base': p.base, 'classes': p.classes},
  ]),
);
