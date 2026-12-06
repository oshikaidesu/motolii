// Re-exports shared panel styling tokens from skin/ and adds custom-UI image decoding.
import 'dart:convert';
import 'dart:typed_data';

import 'package:motolii/storage/script_files.dart' show readRelativeBytes;

export 'package:motolii/skin/panel_style.dart';

/// Decodes a `data:image/...` URI or reads an image relative to [baseFile].
Uint8List? decodePanelImageBytes(String src, String baseFile) {
  final trimmed = src.trim();
  if (trimmed.isEmpty) return null;
  if (trimmed.startsWith('data:image/')) {
    final comma = trimmed.indexOf(',');
    if (comma < 0) return null;
    try {
      return base64Decode(trimmed.substring(comma + 1));
    } catch (_) {
      return null;
    }
  }
  return readRelativeBytes(baseFile, trimmed);
}
