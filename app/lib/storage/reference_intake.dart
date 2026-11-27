// Reference image intake for the Agent pane and MCP: downloads direct image
// URLs or resolves Pinterest pin pages (`og:image` / `i.pinimg.com`) into a
// local cache directory so reference images flow seamlessly into Vision +
// deterministic design-token extraction.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha1;

/// Matches common direct image extensions or Pinterest pin / CDN hosts.
final _urlPattern = RegExp(r'https?://[^\s<>"\)\]]+', caseSensitive: false);
final _imageExtPattern = RegExp(
  r'\.(png|jpe?g|webp|gif)(\?.*)?$',
  caseSensitive: false,
);
final _pinterestHostPattern = RegExp(
  r'(^|\.)((pinterest\.[a-z.]+)|(pinimg\.com)|(pin\.it))$',
  caseSensitive: false,
);

/// True when [raw] is an HTTP(S) URL pointing to an image or a Pinterest pin.
bool isReferenceImageUrl(String raw) {
  final uri = Uri.tryParse(raw.trim());
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
    return false;
  }
  final host = uri.host.toLowerCase();
  if (_pinterestHostPattern.hasMatch(host)) return true;
  if (_imageExtPattern.hasMatch(uri.path)) return true;
  if (host.contains('unsplash.com') && uri.path.contains('photo')) return true;
  return false;
}

/// Extracts unique candidate reference image / Pinterest URLs from free text.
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

/// Extracts the best high-resolution image URL from an HTML page (e.g. a
/// Pinterest pin page's `og:image`, `twitter:image`, or `i.pinimg.com` URL).
String? extractImageUrlFromHtml(String html) {
  String? unescape(String s) => s
      .replaceAll('&amp;', '&')
      .replaceAll(r'\u002F', '/')
      .replaceAll(r'\/', '/')
      .trim();

  // Prefer original / 1200x / 736x Pinterest CDN assets embedded in pin markup.
  final pinMatches = RegExp(
    r'https://i\.pinimg\.com/(originals|1200x|736x)/[^\s"<>\\]+?\.(?:jpg|jpeg|png|webp)',
    caseSensitive: false,
  ).allMatches(html);
  String? bestPin;
  var bestRank = -1;
  for (final m in pinMatches) {
    final tier = m.group(1)!.toLowerCase();
    final rank = tier == 'originals' ? 3 : (tier == '1200x' ? 2 : 1);
    if (rank > bestRank) {
      bestRank = rank;
      bestPin = unescape(m.group(0)!);
    }
  }
  if (bestPin != null) return bestPin;

  // Fallback: standard OpenGraph / Twitter card image meta tags.
  final metaPatterns = [
    RegExp(
      r'''<meta[^>]+(?:property|name)=["']og:image["'][^>]+content=["']([^"']+)["']''',
      caseSensitive: false,
    ),
    RegExp(
      r'''<meta[^>]+content=["']([^"']+)["'][^>]+(?:property|name)=["']og:image["']''',
      caseSensitive: false,
    ),
    RegExp(
      r'''<meta[^>]+(?:property|name)=["']twitter:image(?::src)?["'][^>]+content=["']([^"']+)["']''',
      caseSensitive: false,
    ),
  ];
  for (final p in metaPatterns) {
    final m = p.firstMatch(html);
    if (m != null) {
      final candidate = unescape(m.group(1)!);
      if (candidate != null && candidate.startsWith('http')) {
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

/// Downloads an image from [url] (or resolves `og:image` / `i.pinimg.com` from
/// a Pinterest pin page) into [cacheDir] and returns its local file path.
Future<({String? path, String? resolvedUrl, String? error})>
fetchReferenceImageFromUrl(
  String url,
  String cacheDir, {
  int maxBytes = 15 * 1024 * 1024,
  Duration timeout = const Duration(seconds: 12),
}) async {
  final uri = Uri.tryParse(url.trim());
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
    return (path: null, resolvedUrl: null, error: 'Invalid URL: $url');
  }
  final client = HttpClient()..connectionTimeout = timeout;
  try {
    final first = await _getBytes(client, uri, maxBytes, timeout);
    if (first.error != null) {
      return (path: null, resolvedUrl: null, error: first.error);
    }
    var bytes = first.bytes!;
    var mime = first.contentType;
    var finalUri = first.finalUri;

    if (!mime.startsWith('image/')) {
      final html = utf8.decode(bytes, allowMalformed: true);
      final imgUrl = extractImageUrlFromHtml(html);
      if (imgUrl == null) {
        return (
          path: null,
          resolvedUrl: finalUri.toString(),
          error: 'No image found at URL (expected image or og:image page).',
        );
      }
      final imgUri = Uri.tryParse(imgUrl);
      if (imgUri == null) {
        return (path: null, resolvedUrl: imgUrl, error: 'Invalid image URL.');
      }
      final second = await _getBytes(client, imgUri, maxBytes, timeout);
      if (second.error != null) {
        return (path: null, resolvedUrl: imgUrl, error: second.error);
      }
      bytes = second.bytes!;
      mime = second.contentType;
      finalUri = second.finalUri;
    }

    final ext = _extForMimeOrBytes(mime, bytes, finalUri.path);
    if (ext == null) {
      return (
        path: null,
        resolvedUrl: finalUri.toString(),
        error: 'Downloaded resource is not a supported image ($mime).',
      );
    }
    final dir = Directory(cacheDir)..createSync(recursive: true);
    final digest = sha1
        .convert(utf8.encode(url.trim()))
        .toString()
        .substring(0, 12);
    final dst = '${dir.path}/url_$digest.$ext';
    await File(dst).writeAsBytes(bytes, flush: true);
    return (path: dst, resolvedUrl: finalUri.toString(), error: null);
  } catch (e) {
    return (path: null, resolvedUrl: null, error: 'Fetch failed: $e');
  } finally {
    client.close(force: true);
  }
}

Future<({List<int>? bytes, String contentType, Uri finalUri, String? error})>
_getBytes(HttpClient client, Uri uri, int maxBytes, Duration timeout) async {
  try {
    final req = await client.getUrl(uri).timeout(timeout);
    req.followRedirects = true;
    req.maxRedirects = 6;
    req.headers.set(
      HttpHeaders.userAgentHeader,
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
    );
    req.headers.set(
      HttpHeaders.acceptHeader,
      'image/avif,image/webp,image/png,image/jpeg,text/html;q=0.9,*/*;q=0.8',
    );
    final res = await req.close().timeout(timeout);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      return (
        bytes: null,
        contentType: '',
        finalUri: uri,
        error: 'HTTP ${res.statusCode}',
      );
    }
    final buf = <int>[];
    await for (final chunk in res.timeout(timeout)) {
      buf.addAll(chunk);
      if (buf.length > maxBytes) {
        return (
          bytes: null,
          contentType: '',
          finalUri: uri,
          error: 'Image exceeds ${maxBytes ~/ (1024 * 1024)} MiB limit',
        );
      }
    }
    final ct = (res.headers.contentType?.mimeType ?? '').toLowerCase();
    final finalUri = res.redirects.isNotEmpty
        ? uri.resolveUri(res.redirects.last.location)
        : uri;
    return (bytes: buf, contentType: ct, finalUri: finalUri, error: null);
  } catch (e) {
    return (bytes: null, contentType: '', finalUri: uri, error: '$e');
  }
}

String _safeExt(String path) {
  final lower = path.toLowerCase();
  if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'jpg';
  if (lower.endsWith('.webp')) return 'webp';
  if (lower.endsWith('.gif')) return 'gif';
  return 'png';
}

String? _extForMimeOrBytes(String mime, List<int> bytes, String path) {
  if (bytes.length >= 4) {
    if (bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return 'png';
    }
    if (bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF) {
      return 'jpg';
    }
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
    if (bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x38) {
      return 'gif';
    }
  }
  if (mime.contains('png')) return 'png';
  if (mime.contains('jpeg') || mime.contains('jpg')) return 'jpg';
  if (mime.contains('webp')) return 'webp';
  if (mime.contains('gif')) return 'gif';
  if (_imageExtPattern.hasMatch(path)) return _safeExt(path);
  return null;
}
