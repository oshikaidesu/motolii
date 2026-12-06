// Re-exports shared panel styling tokens from skin/ and adds custom-UI image decoding.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/painting.dart' show ImageProvider, MemoryImage;
import 'package:flutter/widgets.dart' show BuildContext;

import 'package:motolii/skin/panel_style.dart';
import 'package:motolii/skin/theme.dart' show ColorTheme;
import 'package:motolii/storage/disk.dart' show putBounded;
import 'package:motolii/storage/script_files.dart'
    show maxRelativeFileBytes, readRelativeBytes, relativeImageProvider;

export 'package:motolii/skin/panel_style.dart';

/// Active custom-UI theme, stripped to neutral defaults when `ColorTheme.customCardSkins` is off.
PanelThemeData effectivePanelTheme(BuildContext context) =>
    ColorTheme.customCardSkins.value
    ? PanelThemeScope.of(context)
    : const PanelThemeData();

/// Node style override, suppressed when `ColorTheme.customCardSkins` is off.
PanelStyle? effectivePanelStyle(PanelStyle? style) =>
    ColorTheme.customCardSkins.value ? style : null;

const int _maxDataImageCacheEntries = 64;
// Base64 expands bytes by 4/3; reject oversized data URIs before decoding.
const int _maxDataImageBase64Chars = ((maxRelativeFileBytes + 2) ~/ 3) * 4 + 64;

final _dataImageBytesCache = <String, Uint8List>{};
final _dataImageProviderCache = <String, MemoryImage>{};

Uint8List? _decodeDataImageUri(String trimmed) {
  if (_dataImageBytesCache[trimmed] case final hit?) {
    putBounded(
      _dataImageBytesCache,
      trimmed,
      hit,
      maxEntries: _maxDataImageCacheEntries,
      refreshOrder: true,
    );
    return hit;
  }
  final comma = trimmed.indexOf(',');
  if (comma < 0) return null;
  final payload = trimmed.substring(comma + 1);
  if (payload.length > _maxDataImageBase64Chars) return null;
  try {
    final bytes = base64Decode(payload);
    if (bytes.length > maxRelativeFileBytes) return null;
    putBounded(
      _dataImageBytesCache,
      trimmed,
      bytes,
      maxEntries: _maxDataImageCacheEntries,
      refreshOrder: true,
    );
    return bytes;
  } catch (_) {
    return null;
  }
}

/// Decodes a `data:image/...` URI or reads an image strictly inside [baseFile]'s folder.
Uint8List? decodePanelImageBytes(String src, String baseFile) {
  final trimmed = src.trim();
  if (trimmed.isEmpty) return null;
  if (trimmed.startsWith('data:image/')) {
    return _decodeDataImageUri(trimmed);
  }
  return readRelativeBytes(baseFile, trimmed);
}

/// Returns a stable, bounded-cached [ImageProvider] for a `data:image/...` URI or
/// relative asset inside [baseFile]'s folder so Flutter's [ImageCache] decodes and
/// caches asynchronously without per-frame allocations or sync file reads.
ImageProvider? resolvePanelImageProvider(String src, String baseFile) {
  final trimmed = src.trim();
  if (trimmed.isEmpty) return null;
  if (trimmed.startsWith('data:image/')) {
    if (_dataImageProviderCache[trimmed] case final hit?) {
      putBounded(
        _dataImageProviderCache,
        trimmed,
        hit,
        maxEntries: _maxDataImageCacheEntries,
        refreshOrder: true,
      );
      return hit;
    }
    final bytes = _decodeDataImageUri(trimmed);
    if (bytes == null) return null;
    final provider = MemoryImage(bytes);
    putBounded(
      _dataImageProviderCache,
      trimmed,
      provider,
      maxEntries: _maxDataImageCacheEntries,
      refreshOrder: true,
    );
    return provider;
  }
  return relativeImageProvider(baseFile, trimmed);
}
