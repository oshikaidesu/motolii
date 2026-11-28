// Reference & expression intake for the Agent pane and MCP: resolves direct
// image URLs, Pinterest pins, X/Twitter posts (via FxTwitter JSON / oEmbed),
// GitHub/Gist shader/code links, and creative-coding pages into cached local
// images + structured Markdown context notes for Vision and ACP agents.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha1;

/// Matches common HTTP(S) URLs in free text.
final _urlPattern = RegExp(r'https?://[^\s<>"\)\]]+', caseSensitive: false);
final _imageExtPattern = RegExp(
  r'\.(png|jpe?g|webp|gif)(\?.*)?$',
  caseSensitive: false,
);
final _codeExtPattern = RegExp(
  r'\.(tgpu\.js|wgsl|glsl|frag|vert|fs|vs|js|mjs|ts|css|svg)(\?.*)?$',
  caseSensitive: false,
);
final _pinterestHostPattern = RegExp(
  r'(^|\.)((pinterest\.[a-z.]+)|(pinimg\.com)|(pin\.it))$',
  caseSensitive: false,
);
final _twitterHostPattern = RegExp(
  r'(^|\.)((x\.com)|(twitter\.com)|(fxtwitter\.com)|(vxtwitter\.com)|(fixupx\.com))$',
  caseSensitive: false,
);
final _twitterStatusPathPattern = RegExp(
  r'^/([A-Za-z0-9_]{1,32})/status(?:es)?/(\d+)',
  caseSensitive: false,
);
final _creativeHostPattern = RegExp(
  r'(^|\.)((shadertoy\.com)|(codepen\.io)|(openprocessing\.org)|(typegpu\.com)|(editor\.p5js\.org)|(glslsandbox\.com))$',
  caseSensitive: false,
);
final _githubHostPattern = RegExp(
  r'(^|\.)((github\.com)|(gist\.github\.com)|(raw\.githubusercontent\.com))$',
  caseSensitive: false,
);

/// Result of resolving an external reference / expression URL into local files.
typedef ReferenceIntakeResult = ({
  List<String> imagePaths,
  String? notePath,
  String? summary,
  String? detectedKind,
  List<String> linkedUrls,
  String? resolvedUrl,
  String? error,
});

/// Parses an X/Twitter status URL into `(user, id)`, or null if not a post URL.
({String user, String id})? parseTwitterStatusUrl(String raw) {
  final uri = Uri.tryParse(raw.trim());
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
    return null;
  }
  if (!_twitterHostPattern.hasMatch(uri.host.toLowerCase())) return null;
  final m = _twitterStatusPathPattern.firstMatch(uri.path);
  if (m == null) return null;
  return (user: m.group(1)!, id: m.group(2)!);
}

/// Converts a GitHub `/blob/<ref>/<path>` URL into its direct raw content URL.
String? githubBlobToRawUrl(String raw) {
  final uri = Uri.tryParse(raw.trim());
  if (uri == null || uri.host.toLowerCase() != 'github.com') return null;
  final seg = uri.pathSegments;
  if (seg.length >= 5 && seg[2] == 'blob') {
    final owner = seg[0], repo = seg[1], ref = seg[3];
    final rest = seg.sublist(4).join('/');
    return 'https://raw.githubusercontent.com/$owner/$repo/$ref/$rest';
  }
  return null;
}

/// Extracts `(owner, repo)` from a GitHub repository URL, or null.
({String owner, String repo})? _parseGitHubRepoUrl(String raw) {
  final uri = Uri.tryParse(raw.trim());
  if (uri == null || uri.host.toLowerCase() != 'github.com') return null;
  final seg = uri.pathSegments.where((s) => s.isNotEmpty).toList();
  if (seg.length < 2) return null;
  const reserved = {
    'orgs',
    'topics',
    'search',
    'explore',
    'settings',
    'notifications',
    'marketplace',
    'features',
  };
  if (reserved.contains(seg[0].toLowerCase())) return null;
  if (seg.length >= 3 && seg[2] == 'blob') return null;
  return (owner: seg[0], repo: seg[1].replaceFirst(RegExp(r'\.git$'), ''));
}

/// Extracts a GitHub Gist ID from a `gist.github.com` URL, or null.
String? _parseGistId(String raw) {
  final uri = Uri.tryParse(raw.trim());
  if (uri == null || uri.host.toLowerCase() != 'gist.github.com') return null;
  final seg = uri.pathSegments.where((s) => s.isNotEmpty).toList();
  if (seg.isEmpty) return null;
  final cand = seg.last;
  return RegExp(r'^[0-9a-fA-F]{16,}$').hasMatch(cand) ? cand : null;
}

/// True when [raw] is a supported reference image, X/Twitter post, GitHub/Gist
/// code/repo, Pinterest pin, or creative-coding URL.
bool isReferenceImageUrl(String raw) {
  final uri = Uri.tryParse(raw.trim());
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
    return false;
  }
  final host = uri.host.toLowerCase();
  if (_pinterestHostPattern.hasMatch(host)) return true;
  if (parseTwitterStatusUrl(raw) != null) return true;
  if (_githubHostPattern.hasMatch(host)) {
    if (host == 'raw.githubusercontent.com') return true;
    if (githubBlobToRawUrl(raw) != null) return true;
    if (_parseGistId(raw) != null) return true;
    if (_parseGitHubRepoUrl(raw) != null) return true;
  }
  if (_creativeHostPattern.hasMatch(host)) return true;
  if (_imageExtPattern.hasMatch(uri.path)) return true;
  if (host.contains('unsplash.com') && uri.path.contains('photo')) return true;
  return false;
}

/// Extracts unique candidate reference / expression URLs from free text.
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

/// Classifies scraped post/code text into the cleanest native Motolii target.
String detectMotoliiTarget(String text) {
  final lower = text.toLowerCase();
  if (lower.contains('typegpu') ||
      lower.contains("'use gpu'") ||
      lower.contains('"use gpu"') ||
      lower.contains('tgpu.computefn') ||
      lower.contains('tgpu.fn(')) {
    return 'TypeGPU (.tgpu.js)';
  }
  if (lower.contains('@compute') ||
      lower.contains('@fragment') ||
      lower.contains('texture_storage_2d') ||
      RegExp(r'\bwgsl\b').hasMatch(lower)) {
    return 'WGSL (.wgsl)';
  }
  if (lower.contains('three/tsl') ||
      lower.contains('three.webgpu') ||
      lower.contains('meshstandardnodematerial') ||
      RegExp(r'\btsl\b').hasMatch(lower)) {
    return 'Three.js TSL (.js)';
  }
  if (lower.contains('isfvsn') ||
      lower.contains('mainimage(') ||
      lower.contains('shadertoy') ||
      lower.contains('gl_fragcolor') ||
      lower.contains('.frag') ||
      lower.contains('.glsl') ||
      RegExp(r'\bglsl\b').hasMatch(lower)) {
    return 'ISF / Shadertoy (.fs)';
  }
  if (lower.contains('createcanvas(') ||
      lower.contains('p5.js') ||
      lower.contains('p5js') ||
      lower.contains('openprocessing')) {
    return 'p5.js 2D Sketch (.js)';
  }
  if (lower.contains('@keyframes') ||
      lower.contains('display: flex') ||
      lower.contains('display: grid')) {
    return 'CSS Layout / Animation (.css)';
  }
  return 'Visual / Motion Reference';
}

/// Parsed fields from an FxTwitter API JSON response.
typedef ParsedTwitterPost = ({
  String authorName,
  String authorHandle,
  String url,
  String text,
  List<String> photoUrls,
  List<String> videoThumbUrls,
  List<String> videoUrls,
  List<String> linkedUrls,
  String? quoteSummary,
});

/// Parses an FxTwitter `/status/<id>` JSON payload deterministically.
ParsedTwitterPost? parseFxTwitterResponse(Map<String, dynamic> root) {
  final tweet = root['tweet'];
  if (tweet is! Map<String, dynamic>) return null;
  final photos = <String>[];
  final videoThumbs = <String>[];
  final videoUrls = <String>[];
  final linked = <String>[];
  final seenLinks = <String>{};

  void addLink(String? raw) {
    if (raw == null) return;
    final clean = raw.trim().replaceFirst(RegExp(r'[.,;:!?]+$'), '');
    if (!clean.startsWith('http')) return;
    final u = Uri.tryParse(clean);
    if (u == null) return;
    final h = u.host.toLowerCase();
    if (h == 't.co' || h == 'x.com' || h == 'twitter.com') return;
    if (seenLinks.add(clean)) linked.add(clean);
  }

  void collectTweet(Map<String, dynamic> t) {
    final text = '${t['text'] ?? ''}';
    for (final m in _urlPattern.allMatches(text)) {
      addLink(m.group(0));
    }
    final rawText = t['raw_text'];
    if (rawText is Map<String, dynamic> && rawText['facets'] is List) {
      for (final f in rawText['facets'] as List) {
        if (f is Map<String, dynamic>) {
          addLink(f['replacement'] as String?);
          addLink(f['original'] as String?);
        }
      }
    }
    final media = t['media'];
    if (media is Map<String, dynamic>) {
      if (media['photos'] is List) {
        for (final p in media['photos'] as List) {
          if (p is Map<String, dynamic> && p['url'] is String) {
            final u = p['url'] as String;
            if (!photos.contains(u)) photos.add(u);
          }
        }
      }
      if (media['videos'] is List) {
        for (final v in media['videos'] as List) {
          if (v is Map<String, dynamic>) {
            final thumb = v['thumbnail_url'] as String?;
            if (thumb != null &&
                thumb.isNotEmpty &&
                !videoThumbs.contains(thumb)) {
              videoThumbs.add(thumb);
            }
            final vu = v['url'] as String?;
            if (vu != null && vu.isNotEmpty && !videoUrls.contains(vu)) {
              videoUrls.add(vu);
            }
          }
        }
      }
    }
  }

  collectTweet(tweet);
  String? quoteSummary;
  final quote = tweet['quote'];
  if (quote is Map<String, dynamic>) {
    collectTweet(quote);
    final qa = quote['author'] as Map<String, dynamic>?;
    final qHandle = qa?['screen_name'] ?? '';
    final qText = '${quote['text'] ?? ''}'.trim();
    if (qText.isNotEmpty) {
      quoteSummary = qHandle.toString().isNotEmpty
          ? '@$qHandle: $qText'
          : qText;
    }
  }

  final author = tweet['author'] as Map<String, dynamic>?;
  return (
    authorName: '${author?['name'] ?? ''}'.trim(),
    authorHandle: '${author?['screen_name'] ?? ''}'.trim(),
    url: '${tweet['url'] ?? ''}'.trim(),
    text: '${tweet['text'] ?? ''}'.trim(),
    photoUrls: photos,
    videoThumbUrls: videoThumbs,
    videoUrls: videoUrls,
    linkedUrls: linked,
    quoteSummary: quoteSummary,
  );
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

String? _extractMetaTag(String html, String prop) {
  for (final p in [
    RegExp(
      '''<meta[^>]+(?:property|name)=["']$prop["'][^>]+content=["']([^"']+)["']''',
      caseSensitive: false,
    ),
    RegExp(
      '''<meta[^>]+content=["']([^"']+)["'][^>]+(?:property|name)=["']$prop["']''',
      caseSensitive: false,
    ),
  ]) {
    final m = p.firstMatch(html);
    if (m != null) {
      return m
          .group(1)!
          .replaceAll('&amp;', '&')
          .replaceAll('&quot;', '"')
          .replaceAll('&#39;', "'")
          .replaceAll('&lt;', '<')
          .replaceAll('&gt;', '>')
          .trim();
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

/// Resolves [url] (X/Twitter post, GitHub/Gist code/repo, Pinterest pin,
/// Shadertoy/CodePen/TypeGPU page, or direct image) into cached local image(s)
/// and/or a structured Markdown context note with auto-detected Motolii target.
Future<ReferenceIntakeResult> fetchReferenceFromUrl(
  String url,
  String cacheDir, {
  int maxBytes = 15 * 1024 * 1024,
  Duration timeout = const Duration(seconds: 12),
}) async {
  final trimmed = url.trim();
  final uri = Uri.tryParse(trimmed);
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
    return (
      imagePaths: const <String>[],
      notePath: null,
      summary: null,
      detectedKind: null,
      linkedUrls: const <String>[],
      resolvedUrl: null,
      error: 'Invalid URL: $url',
    );
  }
  final client = HttpClient()..connectionTimeout = timeout;
  try {
    // 1. X / Twitter post URL -> FxTwitter JSON API (fallback: Twitter oEmbed)
    if (parseTwitterStatusUrl(trimmed) case final tw?) {
      return await _fetchTwitterPost(
        client,
        tw.user,
        tw.id,
        trimmed,
        cacheDir,
        maxBytes,
        timeout,
      );
    }

    // 2. GitHub / Gist / raw code URL -> fetch source + detect Motolii target
    if (_githubHostPattern.hasMatch(uri.host.toLowerCase())) {
      final codeRes = await _fetchCodeSource(
        client,
        trimmed,
        cacheDir,
        timeout,
      );
      if (codeRes != null) return codeRes;
    }

    // 3. Direct image or HTML page (Pinterest, Shadertoy, CodePen, etc.)
    final first = await _getBytes(client, uri, maxBytes, timeout);
    if (first.error != null) {
      return (
        imagePaths: const <String>[],
        notePath: null,
        summary: null,
        detectedKind: null,
        linkedUrls: const <String>[],
        resolvedUrl: null,
        error: first.error,
      );
    }
    var bytes = first.bytes!;
    var mime = first.contentType;
    var finalUri = first.finalUri;
    String? notePath;
    String? summary;
    String? detectedKind;

    if (!mime.startsWith('image/')) {
      final html = utf8.decode(bytes, allowMalformed: true);
      final title = _extractMetaTag(html, 'og:title');
      final desc =
          _extractMetaTag(html, 'og:description') ??
          _extractMetaTag(html, 'description');
      final imgUrl = extractImageUrlFromHtml(html);

      if (_creativeHostPattern.hasMatch(finalUri.host.toLowerCase()) ||
          title != null ||
          desc != null) {
        final combined = '$trimmed\n${title ?? ''}\n${desc ?? ''}';
        detectedKind = detectMotoliiTarget(combined);
        final md = StringBuffer()
          ..writeln('# Web Expression Reference')
          ..writeln('- URL: $finalUri')
          ..writeln('- Detected Motolii target: $detectedKind');
        if (title != null && title.isNotEmpty) md.writeln('- Title: $title');
        if (desc != null && desc.isNotEmpty) {
          md.writeln('\n## Description\n$desc');
        }
        notePath = await _writeNote(cacheDir, 'web', trimmed, md.toString());
        summary = '${title ?? finalUri.host} -> $detectedKind';
      }

      if (imgUrl == null) {
        if (notePath != null) {
          return (
            imagePaths: const <String>[],
            notePath: notePath,
            summary: summary,
            detectedKind: detectedKind,
            linkedUrls: const <String>[],
            resolvedUrl: finalUri.toString(),
            error: null,
          );
        }
        return (
          imagePaths: const <String>[],
          notePath: null,
          summary: null,
          detectedKind: null,
          linkedUrls: const <String>[],
          resolvedUrl: finalUri.toString(),
          error: 'No image found at URL (expected image or og:image page).',
        );
      }
      final imgUri = Uri.tryParse(imgUrl);
      if (imgUri == null) {
        return (
          imagePaths: const <String>[],
          notePath: notePath,
          summary: summary,
          detectedKind: detectedKind,
          linkedUrls: const <String>[],
          resolvedUrl: imgUrl,
          error: 'Invalid image URL.',
        );
      }
      final second = await _getBytes(client, imgUri, maxBytes, timeout);
      if (second.error != null) {
        return (
          imagePaths: const <String>[],
          notePath: notePath,
          summary: summary,
          detectedKind: detectedKind,
          linkedUrls: const <String>[],
          resolvedUrl: imgUrl,
          error: second.error,
        );
      }
      bytes = second.bytes!;
      mime = second.contentType;
      finalUri = second.finalUri;
    }

    final saved = await _saveImageBytes(
      cacheDir,
      trimmed,
      bytes,
      mime,
      finalUri.path,
    );
    if (saved == null) {
      return (
        imagePaths: const <String>[],
        notePath: notePath,
        summary: summary,
        detectedKind: detectedKind,
        linkedUrls: const <String>[],
        resolvedUrl: finalUri.toString(),
        error: 'Downloaded resource is not a supported image ($mime).',
      );
    }
    return (
      imagePaths: [saved],
      notePath: notePath,
      summary: summary,
      detectedKind: detectedKind,
      linkedUrls: const <String>[],
      resolvedUrl: finalUri.toString(),
      error: null,
    );
  } catch (e) {
    return (
      imagePaths: const <String>[],
      notePath: null,
      summary: null,
      detectedKind: null,
      linkedUrls: const <String>[],
      resolvedUrl: null,
      error: 'Fetch failed: $e',
    );
  } finally {
    client.close(force: true);
  }
}

Future<ReferenceIntakeResult> _fetchTwitterPost(
  HttpClient client,
  String user,
  String id,
  String originalUrl,
  String cacheDir,
  int maxBytes,
  Duration timeout,
) async {
  ParsedTwitterPost? parsed;
  final fxUri = Uri.parse('https://api.fxtwitter.com/$user/status/$id');
  final fxRes = await _getBytes(client, fxUri, 2 * 1024 * 1024, timeout);
  if (fxRes.error == null && fxRes.bytes != null) {
    try {
      final decoded = jsonDecode(utf8.decode(fxRes.bytes!));
      if (decoded is Map<String, dynamic>) {
        parsed = parseFxTwitterResponse(decoded);
      }
    } catch (_) {}
  }

  // Fallback to official public Twitter oEmbed API if FxTwitter is unreachable.
  if (parsed == null) {
    final oembedUri = Uri.https('publish.twitter.com', '/oembed', {
      'url': 'https://twitter.com/$user/status/$id',
      'omit_script': '1',
    });
    final oeRes = await _getBytes(client, oembedUri, 512 * 1024, timeout);
    if (oeRes.error == null && oeRes.bytes != null) {
      try {
        final j = jsonDecode(utf8.decode(oeRes.bytes!)) as Map<String, dynamic>;
        final html = '${j['html'] ?? ''}';
        final plain = html
            .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
            .replaceAll(RegExp(r'<[^>]+>'), ' ')
            .replaceAll('&amp;', '&')
            .replaceAll('&quot;', '"')
            .replaceAll('&lt;', '<')
            .replaceAll('&gt;', '>')
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();
        final links =
            [
                  for (final m in _urlPattern.allMatches(html))
                    m.group(0)!.replaceFirst(RegExp(r'[.,;:!?"]+$'), ''),
                ]
                .where(
                  (u) => !u.contains('twitter.com/') && !u.contains('t.co/'),
                )
                .toSet()
                .toList();
        parsed = (
          authorName: '${j['author_name'] ?? user}',
          authorHandle: user,
          url: originalUrl,
          text: plain,
          photoUrls: const [],
          videoThumbUrls: const [],
          videoUrls: const [],
          linkedUrls: links,
          quoteSummary: null,
        );
      } catch (_) {}
    }
  }

  if (parsed == null) {
    return (
      imagePaths: const <String>[],
      notePath: null,
      summary: null,
      detectedKind: null,
      linkedUrls: const <String>[],
      resolvedUrl: originalUrl,
      error: 'Could not resolve X/Twitter post @$user/$id.',
    );
  }

  // Download attached photos (up to 4) or video thumbnails so Vision + palette
  // analysis sees the exact visual immediately.
  final mediaCandidates = parsed.photoUrls.isNotEmpty
      ? parsed.photoUrls.take(4).toList()
      : parsed.videoThumbUrls.take(2).toList();
  final imagePaths = <String>[];
  for (var i = 0; i < mediaCandidates.length; i++) {
    final mu = Uri.tryParse(mediaCandidates[i]);
    if (mu == null) continue;
    final imgRes = await _getBytes(client, mu, maxBytes, timeout);
    if (imgRes.error == null && imgRes.bytes != null) {
      final saved = await _saveImageBytes(
        cacheDir,
        'x_${id}_$i',
        imgRes.bytes!,
        imgRes.contentType,
        imgRes.finalUri.path,
      );
      if (saved != null) imagePaths.add(saved);
    }
  }

  // Follow linked GitHub / Gist / raw code URLs mentioned in the post (max 2).
  // Many X creators put "link in thread" instead of a URL in tweet #1; when no
  // code link is present, check the author's recent public GitHub repos for a
  // strong name match against the post text.
  final allLinkedUrls = [...parsed.linkedUrls];
  final hasCodeLink = allLinkedUrls.any((u) {
    final lu = Uri.tryParse(u);
    return lu != null &&
        (_githubHostPattern.hasMatch(lu.host.toLowerCase()) ||
            _codeExtPattern.hasMatch(lu.path));
  });
  if (!hasCodeLink && parsed.authorHandle.isNotEmpty) {
    final discovered = await _discoverAuthorGitHubRepo(
      client,
      parsed.authorHandle,
      '${parsed.text}\n${parsed.quoteSummary ?? ''}',
      timeout,
    );
    if (discovered != null && !allLinkedUrls.contains(discovered)) {
      allLinkedUrls.add(discovered);
    }
  }

  final codeSnippets = <String>[];
  for (final link in allLinkedUrls.take(2)) {
    final lu = Uri.tryParse(link);
    if (lu == null) continue;
    final host = lu.host.toLowerCase();
    if (_githubHostPattern.hasMatch(host) ||
        _codeExtPattern.hasMatch(lu.path)) {
      final snippet = await _fetchCodeSnippetText(client, link, timeout);
      if (snippet != null && snippet.isNotEmpty) {
        codeSnippets.add('### Linked Source: $link\n$snippet');
      }
    }
  }

  final corpus = [
    parsed.text,
    ?parsed.quoteSummary,
    ...allLinkedUrls,
    ...codeSnippets,
  ].join('\n');
  final detectedKind = detectMotoliiTarget(corpus);

  final md = StringBuffer()
    ..writeln('# X/Twitter Reference (@${parsed.authorHandle})')
    ..writeln('- URL: ${parsed.url.isNotEmpty ? parsed.url : originalUrl}')
    ..writeln('- Author: ${parsed.authorName} (@${parsed.authorHandle})')
    ..writeln('- Detected Motolii target: $detectedKind');
  if (parsed.videoUrls.isNotEmpty) {
    md.writeln('- Video URL: ${parsed.videoUrls.first}');
  }
  if (allLinkedUrls.isNotEmpty) {
    md.writeln('- Linked URLs:');
    for (final l in allLinkedUrls) {
      md.writeln('  - $l');
    }
  }
  md.writeln('\n## Post Text\n${parsed.text}');
  if (parsed.quoteSummary != null) {
    md.writeln('\n## Quoted Post\n${parsed.quoteSummary}');
  }
  if (codeSnippets.isNotEmpty) {
    md.writeln('\n## Fetched Linked Code / Repo\n${codeSnippets.join('\n\n')}');
  }
  md.writeln(
    '\n## Motolii Import Hint\n'
    'Translate or bring this expression directly into Motolii using the detected target ($detectedKind): '
    'TypeGPU `.tgpu.js` (`\'use gpu\'` compute/fragment shaders), `.wgsl`, `.fs` (ISF/Shadertoy), '
    'Three.js TSL `.js`, 2D p5.js `.js`, `.css`, or native layers/keyframes.',
  );

  final notePath = await _writeNote(
    cacheDir,
    'x_$id',
    originalUrl,
    md.toString(),
  );
  final shortText = parsed.text.replaceAll('\n', ' ');
  final preview = shortText.length > 80
      ? '${shortText.substring(0, 80)}…'
      : shortText;
  return (
    imagePaths: imagePaths,
    notePath: notePath,
    summary: '@${parsed.authorHandle} ($detectedKind): $preview',
    detectedKind: detectedKind,
    linkedUrls: allLinkedUrls,
    resolvedUrl: parsed.url.isNotEmpty ? parsed.url : originalUrl,
    error: null,
  );
}

Future<ReferenceIntakeResult?> _fetchCodeSource(
  HttpClient client,
  String url,
  String cacheDir,
  Duration timeout,
) async {
  final snippet = await _fetchCodeSnippetText(client, url, timeout);
  if (snippet == null || snippet.isEmpty) return null;
  final detectedKind = detectMotoliiTarget('$url\n$snippet');
  final md = StringBuffer()
    ..writeln('# Code / Shader Reference')
    ..writeln('- URL: $url')
    ..writeln('- Detected Motolii target: $detectedKind')
    ..writeln('\n$snippet');
  final notePath = await _writeNote(cacheDir, 'code', url, md.toString());
  return (
    imagePaths: const <String>[],
    notePath: notePath,
    summary: '${Uri.parse(url).pathSegments.take(2).join('/')} ($detectedKind)',
    detectedKind: detectedKind,
    linkedUrls: [url],
    resolvedUrl: url,
    error: null,
  );
}

Future<String?> _fetchCodeSnippetText(
  HttpClient client,
  String url,
  Duration timeout,
) async {
  // 1. Direct GitHub blob or raw content URL
  final rawUrl =
      githubBlobToRawUrl(url) ??
      (Uri.tryParse(url)?.host.toLowerCase() == 'raw.githubusercontent.com'
          ? url
          : null);
  if (rawUrl != null) {
    final res = await _getBytes(client, Uri.parse(rawUrl), 512 * 1024, timeout);
    if (res.error == null && res.bytes != null) {
      final text = utf8.decode(res.bytes!, allowMalformed: true);
      final trimmed = text.length > 16000
          ? '${text.substring(0, 16000)}\n// ...(truncated)'
          : text;
      return '```\n$trimmed\n```';
    }
  }

  // 2. GitHub Gist API
  if (_parseGistId(url) case final gistId?) {
    final res = await _getBytes(
      client,
      Uri.parse('https://api.github.com/gists/$gistId'),
      512 * 1024,
      timeout,
    );
    if (res.error == null && res.bytes != null) {
      try {
        final j = jsonDecode(utf8.decode(res.bytes!)) as Map<String, dynamic>;
        final files = j['files'] as Map<String, dynamic>?;
        if (files != null && files.isNotEmpty) {
          final buf = StringBuffer();
          if ('${j['description'] ?? ''}'.isNotEmpty) {
            buf.writeln('Description: ${j['description']}\n');
          }
          var total = 0;
          for (final entry in files.entries) {
            final f = entry.value as Map<String, dynamic>;
            final content = '${f['content'] ?? ''}';
            if (content.isEmpty) continue;
            final slice = content.length > 8000
                ? '${content.substring(0, 8000)}\n// ...(truncated)'
                : content;
            buf.writeln('#### ${entry.key}\n```\n$slice\n```\n');
            total += slice.length;
            if (total > 16000) break;
          }
          return buf.toString();
        }
      } catch (_) {}
    }
  }

  // 3. GitHub Repository URL -> metadata + top-level shader/code files
  if (_parseGitHubRepoUrl(url) case final repo?) {
    final metaRes = await _getBytes(
      client,
      Uri.parse('https://api.github.com/repos/${repo.owner}/${repo.repo}'),
      256 * 1024,
      timeout,
    );
    if (metaRes.error == null && metaRes.bytes != null) {
      try {
        final m =
            jsonDecode(utf8.decode(metaRes.bytes!)) as Map<String, dynamic>;
        final buf = StringBuffer()
          ..writeln('Repo: ${m['full_name'] ?? '${repo.owner}/${repo.repo}'}')
          ..writeln('Description: ${m['description'] ?? ''}')
          ..writeln('Language: ${m['language'] ?? ''}');
        final branch = '${m['default_branch'] ?? 'main'}';
        final treeRes = await _getBytes(
          client,
          Uri.parse(
            'https://api.github.com/repos/${repo.owner}/${repo.repo}/git/trees/$branch?recursive=1',
          ),
          512 * 1024,
          timeout,
        );
        if (treeRes.error == null && treeRes.bytes != null) {
          final t =
              jsonDecode(utf8.decode(treeRes.bytes!)) as Map<String, dynamic>;
          final items = (t['tree'] as List? ?? const []);
          final shaderFiles = <String>[];
          final otherCodeFiles = <String>[];
          String? docFile;
          final shaderPriority = RegExp(
            r'\.(tgpu\.js|wgsl|glsl|frag|vert|fs|tsl)$',
            caseSensitive: false,
          );
          for (final it in items) {
            if (it is Map<String, dynamic> && it['type'] == 'blob') {
              final p = '${it['path'] ?? ''}';
              if (p == 'AGENTS.md' || p == 'README.md') {
                if (docFile == null || p == 'README.md') docFile = p;
              }
              if (_codeExtPattern.hasMatch(p) &&
                  !p.contains('node_modules/') &&
                  !p.contains('dist/')) {
                if (shaderPriority.hasMatch(p)) {
                  shaderFiles.add(p);
                } else {
                  otherCodeFiles.add(p);
                }
              }
            }
          }
          final prioritized = [...shaderFiles, ...otherCodeFiles];
          if (prioritized.isNotEmpty) {
            buf.writeln('\nCandidate shader/code files:');
            for (final f in prioritized.take(25)) {
              buf.writeln(
                '- https://raw.githubusercontent.com/${repo.owner}/${repo.repo}/$branch/$f',
              );
            }
          }
          if (docFile != null) {
            final docRes = await _getBytes(
              client,
              Uri.parse(
                'https://raw.githubusercontent.com/${repo.owner}/${repo.repo}/$branch/$docFile',
              ),
              128 * 1024,
              timeout,
            );
            if (docRes.error == null && docRes.bytes != null) {
              final txt = utf8
                  .decode(docRes.bytes!, allowMalformed: true)
                  .trim();
              if (txt.isNotEmpty) {
                final slice = txt.length > 3500
                    ? '${txt.substring(0, 3500)}\n...(truncated)'
                    : txt;
                buf.writeln('\n#### $docFile\n$slice');
              }
            }
          }
        }
        return buf.toString();
      } catch (_) {}
    }
  }
  return null;
}

/// Matches a tweet's text against an author's public GitHub repositories
/// (used when a tweet says "link in thread" without embedding the repo URL).
String? matchAuthorGitHubRepo(
  String postText,
  List<Map<String, dynamic>> repos,
) {
  final lowerText = postText.toLowerCase();
  final textTokens = RegExp(r'[a-z0-9][a-z0-9_-]{2,}')
      .allMatches(lowerText)
      .map((m) => m.group(0)!)
      .toSet();
  String? bestUrl;
  var bestScore = 0;
  for (final r in repos) {
    final name = '${r['name'] ?? ''}'.toLowerCase();
    final url = '${r['html_url'] ?? ''}';
    if (name.length < 3 || url.isEmpty) continue;
    var score = 0;
    if (textTokens.contains(name)) {
      score += 100 + name.length;
    } else if (lowerText.contains(name) && name.length >= 5) {
      score += 80 + name.length;
    } else {
      final parts = name.split(RegExp(r'[-_.]')).where((p) => p.length >= 4);
      for (final p in parts) {
        if (textTokens.contains(p)) score += 30;
      }
    }
    if (score > bestScore) {
      bestScore = score;
      bestUrl = url;
    }
  }
  return bestScore >= 60 ? bestUrl : null;
}

/// Extracts likely OSS project/repository name candidates from a post
/// (e.g. hyphenated names like `VFX-JS` or specific project hashtags).
List<String> extractProjectNameCandidates(String postText) {
  const genericTags = {
    'webgl',
    'webgpu',
    'glsl',
    'wgsl',
    'shader',
    'shaders',
    'threejs',
    'creativecoding',
    'generativeart',
    'vfx',
    'design',
    'motion',
    'opensource',
    'javascript',
    'typescript',
    'css',
    'html',
    'ai',
  };
  final out = <String>[];
  final seen = <String>{};
  void add(String raw) {
    final clean = raw.trim().toLowerCase();
    if (clean.length < 3 || genericTags.contains(clean)) return;
    if (seen.add(clean)) out.add(clean);
  }

  // 1. Hyphenated project names like "VFX-JS", "p5-easing", "shader-park"
  for (final m in RegExp(
    r'\b([A-Za-z][A-Za-z0-9]{1,}(?:-[A-Za-z0-9]+)+)\b',
  ).allMatches(postText)) {
    add(m.group(1)!);
  }
  // 2. Non-generic hashtags like #VFXJS or #TypeGPU
  for (final m in RegExp(
    r'#([A-Za-z][A-Za-z0-9_-]{3,})\b',
  ).allMatches(postText)) {
    add(m.group(1)!);
  }
  return out;
}

Future<String?> _discoverAuthorGitHubRepo(
  HttpClient client,
  String authorHandle,
  String postText,
  Duration timeout,
) async {
  // 1. First check the author's own GitHub account (matches X handle == GH user).
  final res = await _getBytes(
    client,
    Uri.parse(
      'https://api.github.com/users/$authorHandle/repos?sort=updated&per_page=15',
    ),
    256 * 1024,
    timeout,
  );
  if (res.error == null && res.bytes != null) {
    try {
      final decoded = jsonDecode(utf8.decode(res.bytes!));
      if (decoded is List) {
        final repos = [
          for (final item in decoded)
            if (item is Map<String, dynamic>) item,
        ];
        final matched = matchAuthorGitHubRepo(postText, repos);
        if (matched != null) return matched;
      }
    } catch (_) {}
  }

  // 2. Fallback: GitHub handle often differs from X handle (e.g. @amagitakayosi -> fand/vfx-js).
  // Search public repos by strong project-name candidates from the post text.
  String norm(String s) => s.toLowerCase().replaceAll(RegExp(r'[-_.\s]'), '');
  for (final candidate in extractProjectNameCandidates(postText).take(2)) {
    final searchUri = Uri.https('api.github.com', '/search/repositories', {
      'q': '$candidate in:name',
      'sort': 'stars',
      'per_page': '5',
    });
    final sRes = await _getBytes(client, searchUri, 256 * 1024, timeout);
    if (sRes.error != null || sRes.bytes == null) continue;
    try {
      final j = jsonDecode(utf8.decode(sRes.bytes!)) as Map<String, dynamic>;
      final items = j['items'];
      if (items is! List) continue;
      final wantNorm = norm(candidate);
      for (final it in items) {
        if (it is! Map<String, dynamic>) continue;
        final name = '${it['name'] ?? ''}';
        final url = '${it['html_url'] ?? ''}';
        final stars = (it['stargazers_count'] as num?)?.toInt() ?? 0;
        if (url.isNotEmpty && stars >= 20 && norm(name) == wantNorm) {
          return url;
        }
      }
    } catch (_) {}
  }
  return null;
}

Future<String> _writeNote(
  String cacheDir,
  String prefix,
  String key,
  String content,
) async {
  final dir = Directory(cacheDir)..createSync(recursive: true);
  final digest = sha1.convert(utf8.encode(key)).toString().substring(0, 10);
  final dst = '${dir.path}/${prefix}_$digest.md';
  await File(dst).writeAsString(content, flush: true);
  return dst;
}

Future<String?> _saveImageBytes(
  String cacheDir,
  String key,
  List<int> bytes,
  String mime,
  String path,
) async {
  final ext = _extForMimeOrBytes(mime, bytes, path);
  if (ext == null) return null;
  final dir = Directory(cacheDir)..createSync(recursive: true);
  final digest = sha1.convert(utf8.encode(key)).toString().substring(0, 12);
  final dst = '${dir.path}/url_$digest.$ext';
  await File(dst).writeAsBytes(bytes, flush: true);
  return dst;
}

/// Legacy single-image entry point (delegates to [fetchReferenceFromUrl]).
Future<({String? path, String? resolvedUrl, String? error})>
fetchReferenceImageFromUrl(
  String url,
  String cacheDir, {
  int maxBytes = 15 * 1024 * 1024,
  Duration timeout = const Duration(seconds: 12),
}) async {
  final res = await fetchReferenceFromUrl(
    url,
    cacheDir,
    maxBytes: maxBytes,
    timeout: timeout,
  );
  return (
    path: res.imagePaths.isNotEmpty ? res.imagePaths.first : null,
    resolvedUrl: res.resolvedUrl,
    error: res.error,
  );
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
      'application/json,image/avif,image/webp,image/png,image/jpeg,text/html;q=0.9,*/*;q=0.8',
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
          error: 'Resource exceeds ${maxBytes ~/ (1024 * 1024)} MiB limit',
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
  if (mime.contains('png')) return 'png';
  if (mime.contains('jpeg') || mime.contains('jpg')) return 'jpg';
  if (mime.contains('webp')) return 'webp';
  if (mime.contains('gif')) return 'gif';
  final m = _imageExtPattern.firstMatch(path);
  if (m != null) {
    final e = m.group(1)!.toLowerCase();
    return e == 'jpeg' ? 'jpg' : e;
  }
  return null;
}
