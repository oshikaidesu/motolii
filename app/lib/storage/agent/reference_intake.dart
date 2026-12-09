// Reference image intake for the Agent pane and MCP: downloads direct image
// URLs (or generic OpenGraph `og:image` pages via `package:html`) into a local
// cache folder with magic-byte verification, and persists pasted local images.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha1;
import 'package:html/parser.dart' as html_parser;
import 'package:motolii/storage/io/safe_http.dart' show fetchBoundedBytes;

final _urlPattern = RegExp(r'https?://[^\s<>"\)\]]+', caseSensitive: false);
final _imageExtPattern = RegExp(
  r'\.(png|jpe?g|webp|gif)(\?.*)?$',
  caseSensitive: false,
);

/// Result of resolving a reference image URL into a cached local file.
typedef ReferenceIntakeResult = ({
  List<String> imagePaths,
  String? resolvedUrl,
  String? error,
});

ReferenceIntakeResult _refResult({
  List<String> imagePaths = const <String>[],
  String? resolvedUrl,
  String? error,
}) => (imagePaths: imagePaths, resolvedUrl: resolvedUrl, error: error);

/// True when [raw] is a direct HTTP(S) image URL.
bool isReferenceImageUrl(String raw) {
  final uri = Uri.tryParse(raw.trim());
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
    return false;
  }
  return _imageExtPattern.hasMatch(uri.path);
}

/// Extracts unique direct image URLs from free text.
List<String> extractReferenceUrls(String text) {
  final out = <String>[];
  final seen = <String>{};
  for (final m in _urlPattern.allMatches(text)) {
    final cleaned = m.group(0)!.replaceFirst(RegExp(r'[.,;:!?]+$'), '');
    if (isReferenceImageUrl(cleaned) && seen.add(cleaned)) {
      out.add(cleaned);
    }
  }
  return out;
}

/// Extracts the primary OpenGraph / Twitter card image URL from an HTML page.
String? extractImageUrlFromHtml(String html) {
  final doc = html_parser.parse(html);
  for (final want in const ['og:image', 'twitter:image', 'twitter:image:src']) {
    for (final el in doc.querySelectorAll('meta')) {
      final p = (el.attributes['property'] ?? el.attributes['name'] ?? '')
          .trim()
          .toLowerCase();
      if (p != want) continue;
      final candidate = (el.attributes['content'] ?? '').trim();
      final parsed = Uri.tryParse(candidate);
      if (parsed != null &&
          (parsed.scheme == 'http' || parsed.scheme == 'https')) {
        return candidate;
      }
    }
  }
  return null;
}

/// Copies a local (possibly temporary pasted) image into [cacheDir] so it
/// outlives OS temp cleanups. Returns the cached path or [sourcePath] on error.
String keepReferenceImageCopy(String sourcePath, String cacheDir) {
  try {
    final src = File(sourcePath);
    if (!src.existsSync()) return sourcePath;
    final dir = Directory(cacheDir)..createSync(recursive: true);
    final ext = _safeExt(sourcePath);
    final stamp = DateTime.now().millisecondsSinceEpoch.toRadixString(36);
    final hash = sha1
        .convert(utf8.encode('$sourcePath:$stamp'))
        .toString()
        .substring(0, 8);
    final dst = '${dir.path}/ref_${stamp}_$hash.$ext';
    src.copySync(dst);
    return dst;
  } catch (_) {
    return sourcePath;
  }
}

/// Downloads a direct image URL (or an HTML page's `og:image`) into [cacheDir].
Future<ReferenceIntakeResult> fetchReferenceFromUrl(
  String url,
  String cacheDir, {
  int maxBytes = 15 * 1024 * 1024,
  Duration timeout = const Duration(seconds: 12),
}) async {
  final trimmed = url.trim();
  final uri = Uri.tryParse(trimmed);
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
    return _refResult(error: 'Invalid URL: $url');
  }
  try {
    final first = await _getBytes(uri, maxBytes, timeout);
    if (first.error != null) return _refResult(error: first.error);
    var bytes = first.bytes!;
    var mime = first.contentType;
    var finalUri = first.finalUri;

    if (!mime.startsWith('image/')) {
      final html = utf8.decode(bytes, allowMalformed: true);
      final imgUrl = extractImageUrlFromHtml(html);
      if (imgUrl == null) {
        return _refResult(
          resolvedUrl: finalUri.toString(),
          error: 'No image found at URL (expected image or og:image page).',
        );
      }
      final imgUri = Uri.tryParse(imgUrl);
      if (imgUri == null) {
        return _refResult(resolvedUrl: imgUrl, error: 'Invalid image URL.');
      }
      final second = await _getBytes(imgUri, maxBytes, timeout);
      if (second.error != null) {
        return _refResult(resolvedUrl: imgUrl, error: second.error);
      }
      bytes = second.bytes!;
      mime = second.contentType;
      finalUri = second.finalUri;
    }

    final saved = await _saveImageBytes(cacheDir, trimmed, bytes);
    if (saved == null) {
      return _refResult(
        resolvedUrl: finalUri.toString(),
        error: 'Downloaded resource is not a supported image ($mime).',
      );
    }
    return _refResult(imagePaths: [saved], resolvedUrl: finalUri.toString());
  } catch (e) {
    return _refResult(error: 'Fetch failed: $e');
  }
}

Future<String?> _saveImageBytes(
  String cacheDir,
  String key,
  List<int> bytes,
) async {
  final ext = _extForImageBytes(bytes);
  if (ext == null) return null;
  final dir = Directory(cacheDir)..createSync(recursive: true);
  final digest = sha1.convert(utf8.encode(key)).toString().substring(0, 12);
  final dst = '${dir.path}/url_$digest.$ext';
  await File(dst).writeAsBytes(bytes, flush: true);
  return dst;
}

Future<({List<int>? bytes, String contentType, Uri finalUri, String? error})>
_getBytes(Uri uri, int maxBytes, Duration timeout) async {
  final res = await fetchBoundedBytes(
    uri,
    maxBytes: maxBytes,
    timeout: timeout,
    headers: const {
      HttpHeaders.acceptHeader: 'image/avif,image/webp,image/png,image/jpeg,text/html;q=0.9,*/*;q=0.8',
    },
  );
  return (
    bytes: res.bytes,
    contentType: res.contentType,
    finalUri: res.finalUri,
    error: res.error,
  );
}

String _safeExt(String path) {
  final lower = path.toLowerCase();
  if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'jpg';
  if (lower.endsWith('.webp')) return 'webp';
  if (lower.endsWith('.gif')) return 'gif';
  return 'png';
}

/// Requires valid image magic bytes so HTML/error payloads are never saved as images.
String? _extForImageBytes(List<int> bytes) {
  if (bytes.length >= 4) {
    if (bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return 'png';
    }
    if (bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF) return 'jpg';
    if (bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46) return 'gif';
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return 'webp';
    }
  }
  return null;
}
