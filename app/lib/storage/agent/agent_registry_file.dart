// The agent registry and official monochrome SVG icons: downloaded safely and kept on disk so the list opens offline.
import 'dart:async';
import 'dart:collection' show Queue;
import 'dart:convert' show utf8;
import 'dart:developer' as developer;
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'package:motolii/storage/io/json_file.dart' show fileKeep;
import 'package:motolii/storage/io/safe_http.dart'
    show BoundedHttpResult, fetchBoundedBytes, fetchBoundedText;

const _maxIconBytes = 64 * 1024;
const _iconTimeout = Duration(seconds: 6);
const _maxConcurrentIconFetches = 5;

final _svgOpenRe = RegExp(r'<\s*svg(?:\s|>)', caseSensitive: false);
final _svgCloseRe = RegExp(r'</\s*svg\s*>', caseSensitive: false);
final _unsafeSvgRe = RegExp(
  r'<\s*(?:script|foreignobject|iframe|object|embed)\b'
  r'|<!\s*entity\b'
  r'|javascript\s*:'
  r'|\bon[a-z]+\s*='
  r'''|(?:xlink:)?href\s*=\s*['"]\s*(?:https?:|//|javascript:|data:|file:)''',
  caseSensitive: false,
);
final _unsafeIdCharRe = RegExp(r'[^A-Za-z0-9._-]');

final _iconMemoryCache = <String, String?>{};
final _inFlightIcons = <String, Future<String?>>{};
final _loggedIconErrors = <String>{};
var _activeIconFetches = 0;
final _iconFetchWaiters = Queue<Completer<void>>();

/// Optional test seam for replacing the network call without bypassing validation, dedup, or concurrency limits.
typedef AgentIconFetcher = Future<BoundedHttpResult> Function(Uri uri);

AgentIconFetcher? _iconFetcherOverride;

/// Overrides the icon HTTP fetcher in tests. Pass null to restore [fetchBoundedBytes].
@visibleForTesting
set agentIconFetcherOverride(AgentIconFetcher? fn) => _iconFetcherOverride = fn;

/// Clears all in-memory icon caches and error-log guards (for isolated unit tests).
@visibleForTesting
void clearAgentIconCacheForTest() {
  _iconMemoryCache.clear();
  _inFlightIcons.clear();
  _loggedIconErrors.clear();
}

/// Drops negative (failed) in-memory icon entries so an explicit user refresh can retry offline icons.
void clearFailedAgentIconCache() {
  _iconMemoryCache.removeWhere((_, svg) => svg == null);
  _loggedIconErrors.clear();
}

/// Validates and trims a downloaded or cached SVG icon, returning null if malformed or unsafe.
String? sanitizeAgentIconSvg(String raw) {
  final text = raw.trim();
  if (text.isEmpty || utf8.encode(text).length > _maxIconBytes) return null;
  if (!_svgOpenRe.hasMatch(text) || !_svgCloseRe.hasMatch(text)) return null;
  if (_unsafeSvgRe.hasMatch(text)) return null;
  return text;
}

String? _safeIconId(String agentId) {
  final trimmed = agentId.trim();
  if (trimmed.isEmpty ||
      trimmed == '.' ||
      trimmed.contains('..') ||
      trimmed.contains('/') ||
      trimmed.contains('\\') ||
      trimmed.contains('\x00')) {
    return null;
  }
  final cleaned = trimmed.replaceAll(_unsafeIdCharRe, '_');
  if (cleaned.isEmpty ||
      cleaned == '.' ||
      cleaned == '..' ||
      cleaned.startsWith('.')) {
    return null;
  }
  return cleaned;
}

String _cacheKey(String ownFolder, String safeId) => '$ownFolder\u0000$safeId';

File _iconFile(String ownFolder, String safeId) =>
    File('$ownFolder/agents/icons/$safeId.svg');

void _logIconErrorOnce(String key, String message) {
  if (_loggedIconErrors.add(key)) {
    developer.log(message, name: 'motolii.agent');
  }
}

Future<void> _acquireIconSlot() async {
  if (_activeIconFetches < _maxConcurrentIconFetches) {
    _activeIconFetches++;
    return;
  }
  final waiter = Completer<void>();
  _iconFetchWaiters.addLast(waiter);
  await waiter.future;
}

void _releaseIconSlot() {
  if (_iconFetchWaiters.isNotEmpty) {
    _iconFetchWaiters.removeFirst().complete();
  } else if (_activeIconFetches > 0) {
    _activeIconFetches--;
  }
}

/// Synchronous cache read for an agent's official monochrome SVG icon (memory, then disk).
/// Returns null if uncached, invalid, or rejected; does not perform network I/O.
String? cachedAgentIconSvg(String agentId, String ownFolder) {
  final safeId = _safeIconId(agentId);
  if (safeId == null || ownFolder.trim().isEmpty) return null;
  final key = _cacheKey(ownFolder, safeId);
  if (_iconMemoryCache.containsKey(key)) return _iconMemoryCache[key];

  final file = _iconFile(ownFolder, safeId);
  try {
    if (!file.existsSync()) return null;
    if (file.lengthSync() > _maxIconBytes) {
      _logIconErrorOnce(key, 'Cached agent icon exceeds 64KB for $safeId');
      return null;
    }
    final sanitized = sanitizeAgentIconSvg(file.readAsStringSync());
    if (sanitized == null) {
      _logIconErrorOnce(
        key,
        'Cached agent icon failed sanitization for $safeId',
      );
      return null;
    }
    _iconMemoryCache[key] = sanitized;
    return sanitized;
  } catch (e) {
    _logIconErrorOnce(key, 'Failed reading cached agent icon for $safeId: $e');
    return null;
  }
}

/// Fetches, sanitizes, and caches an agent's official monochrome SVG icon via SSRF-safe HTTPS.
/// Deduplicates in-flight requests per agent ID, caps concurrent downloads, and negative-caches failures.
Future<String?> fetchAgentIconSvg(
  String agentId,
  String iconUrl,
  String ownFolder,
) async {
  final safeId = _safeIconId(agentId);
  if (safeId == null || ownFolder.trim().isEmpty) return null;
  final key = _cacheKey(ownFolder, safeId);
  if (_iconMemoryCache.containsKey(key)) return _iconMemoryCache[key];

  final onDisk = cachedAgentIconSvg(agentId, ownFolder);
  if (onDisk != null) return onDisk;

  final trimmedUrl = iconUrl.trim();
  final uri = Uri.tryParse(trimmedUrl);
  if (trimmedUrl.isEmpty ||
      uri == null ||
      !uri.isScheme('https') ||
      uri.host.trim().isEmpty) {
    if (trimmedUrl.isNotEmpty) {
      _logIconErrorOnce(
        key,
        'Rejected agent icon URL for $safeId: $trimmedUrl',
      );
    }
    _iconMemoryCache[key] = null;
    return null;
  }

  final pending = _inFlightIcons[key];
  if (pending != null) return pending;

  final task = _downloadAgentIconSvg(key, safeId, uri, ownFolder);
  _inFlightIcons[key] = task;
  try {
    return await task;
  } finally {
    if (identical(_inFlightIcons[key], task)) {
      _inFlightIcons.remove(key);
    }
  }
}

Future<String?> _downloadAgentIconSvg(
  String key,
  String safeId,
  Uri uri,
  String ownFolder,
) async {
  await _acquireIconSlot();
  try {
    final res = await (_iconFetcherOverride != null
        ? _iconFetcherOverride!(uri)
        : fetchBoundedBytes(
            uri,
            maxBytes: _maxIconBytes,
            timeout: _iconTimeout,
            httpsOnly: true,
          ));
    if (res.error != null || res.bytes == null) {
      _logIconErrorOnce(
        key,
        'Agent icon fetch failed for $safeId ($uri): ${res.error ?? "HTTP ${res.statusCode}"}',
      );
      _iconMemoryCache[key] = null;
      return null;
    }
    if (res.bytes!.length > _maxIconBytes) {
      _logIconErrorOnce(key, 'Agent icon exceeds 64KB for $safeId ($uri)');
      _iconMemoryCache[key] = null;
      return null;
    }
    final sanitized = sanitizeAgentIconSvg(
      utf8.decode(res.bytes!, allowMalformed: true),
    );
    if (sanitized == null) {
      _logIconErrorOnce(
        key,
        'Agent icon SVG rejected by sanitizer for $safeId ($uri)',
      );
      _iconMemoryCache[key] = null;
      return null;
    }
    fileKeep(_iconFile(ownFolder, safeId), sanitized);
    _iconMemoryCache[key] = sanitized;
    return sanitized;
  } catch (e) {
    _logIconErrorOnce(key, 'Agent icon fetch threw for $safeId ($uri): $e');
    _iconMemoryCache[key] = null;
    return null;
  } finally {
    _releaseIconSlot();
  }
}

/// The registry's text: downloaded from [url] (kept at [keptPath] when it arrives), else the kept copy, else null.
Future<String?> registryText(String url, String keptPath) async {
  final kept = File(keptPath);
  String? text;
  final uri = Uri.tryParse(url.trim());
  if (uri != null) {
    text = await fetchBoundedText(
      uri,
      maxBytes: 2 * 1024 * 1024,
      timeout: const Duration(seconds: 8),
      httpsOnly: true,
    );
    if (text != null) {
      fileKeep(kept, text);
    }
  }
  if (text == null) {
    try {
      if (kept.existsSync()) text = kept.readAsStringSync();
    } catch (_) {}
  }
  return text;
}
