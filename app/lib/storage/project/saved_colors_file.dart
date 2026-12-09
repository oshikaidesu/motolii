// The Colors shelf's saved colors on disk (~/.motolii/colors.json) and the photos its palettes were taken from.
// Panels import this instead of dart:io.
import 'dart:io';
import 'dart:typed_data';

import 'package:motolii/storage/io/host_platform.dart' show userHomeFolder;
import 'package:motolii/storage/io/json_file.dart' show fileJson, fileKeep;

File _saved = File('$userHomeFolder/.motolii/colors.json');

/// Optional directory override for reference photo copies in tests.
Directory? referencesDirForTest;

/// Sets where the saved colors are stored. A test points it at a file of its own before it opens a window.
void colorsAt(String path) => _saved = File(path);

/// The saved colors as JSON, or null when there is no file or it is not JSON.
Object? savedColorsJson() => fileJson(_saved);

/// Writes [text] as the saved colors.
void keepSavedColors(String text) => fileKeep(_saved, text);

/// The bytes of the photo at [path].
Future<Uint8List> photoBytes(String path) => File(path).readAsBytes();

/// Copies the photo at [path] beside the user's palettes, as ~/.motolii/references/<time>_<[name]>. Returns the copy's path.
String keepReference(String path, String name) {
  final trimmed = name.trim();
  if (trimmed.isEmpty ||
      trimmed == '.' ||
      trimmed == '..' ||
      trimmed.contains('/') ||
      trimmed.contains(r'\') ||
      trimmed.contains('..') ||
      trimmed.contains('\x00')) {
    throw ArgumentError.value(
      name,
      'name',
      'Reference name must be a plain filename without path separators or ..',
    );
  }
  final kept =
      (referencesDirForTest ?? Directory('$userHomeFolder/.motolii/references'))
        ..createSync(recursive: true);
  final copy = '${kept.path}/${DateTime.now().millisecondsSinceEpoch}_$trimmed';
  File(path).copySync(copy);
  return copy;
}
