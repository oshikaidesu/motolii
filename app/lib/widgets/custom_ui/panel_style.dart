// Custom-UI theme resolution and bounded data-URI image decoding.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/painting.dart' show ImageProvider, MemoryImage;
import 'package:flutter/widgets.dart' show BuildContext;

import 'package:motolii/base/bounded_map.dart' show putBounded;
import 'package:motolii/skin/panel_style.dart';
import 'package:motolii/skin/theme.dart' show ColorTheme;

const int _maxDataImageBytes = 16 * 1024 * 1024;
ImageProvider? Function(String baseFile, String src)? _relativeImageLoader;

/// Binds the storage-layer safe relative image resolver (called once at app startup).
void bindRelativePanelImageLoader(
  ImageProvider? Function(String baseFile, String src) loader,
) => _relativeImageLoader = loader;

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
const int _maxDataImageBase64Chars = ((_maxDataImageBytes + 2) ~/ 3) * 4 + 64;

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
    if (bytes.length > _maxDataImageBytes) return null;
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
  return _relativeImageLoader?.call(baseFile, trimmed);
}
