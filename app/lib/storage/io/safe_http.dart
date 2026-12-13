// Shared bounded, SSRF-safe HTTP download helpers for Motolii storage modules.
// Centralizes redirect validation, private/loopback IP blocking, overall deadline
// enforcement, Content-Length pre-checks, byte caps, and non-2xx response draining.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Result of a bounded HTTP GET fetch.
typedef BoundedHttpResult = ({
  Uint8List? bytes,
  String contentType,
  Uri finalUri,
  int statusCode,
  String? error,
});

/// True when [addr] is a loopback, private, link-local, CGNAT, ULA, multicast,
/// or unspecified address that must never be reached by outbound URL fetches.
bool isBlockedPrivateAddress(InternetAddress addr) {
  if (addr.isLoopback || addr.isLinkLocal || addr.isMulticast) return true;
  final raw = addr.rawAddress;
  if (addr.type == InternetAddressType.IPv4 && raw.length == 4) {
    final a = raw[0], b = raw[1];
    if (a == 0) return true; // 0.0.0.0/8 unspecified
    if (a == 10) return true; // 10.0.0.0/8 RFC1918
    if (a == 100 && b >= 64 && b <= 127) return true; // 100.64.0.0/10 CGNAT
    if (a == 127) return true; // 127.0.0.0/8 loopback
    if (a == 169 && b == 254) return true; // 169.254.0.0/16 link-local / IMDS
    if (a == 172 && b >= 16 && b <= 31) return true; // 172.16.0.0/12 RFC1918
    if (a == 192 && b == 168) return true; // 192.168.0.0/16 RFC1918
    if (a >= 224) return true; // multicast / reserved
    return false;
  }
  if (addr.type == InternetAddressType.IPv6 && raw.length == 16) {
    final allZero = raw.every((x) => x == 0);
    if (allZero) return true; // ::
    // IPv4-mapped IPv6 ::ffff:a.b.c.d
    var isV4Mapped = true;
    for (var i = 0; i < 10; i++) {
      if (raw[i] != 0) {
        isV4Mapped = false;
        break;
      }
    }
    if (isV4Mapped && raw[10] == 0xFF && raw[11] == 0xFF) {
      final v4 = InternetAddress.fromRawAddress(
        Uint8List.sublistView(raw, 12, 16),
        type: InternetAddressType.IPv4,
      );
      return isBlockedPrivateAddress(v4);
    }
    if ((raw[0] & 0xFE) == 0xFC) return true; // fc00::/7 ULA
    if (raw[0] == 0xFE && (raw[1] & 0xC0) == 0x80) return true; // fe80::/10
    if (raw[0] == 0xFF) return true; // ff00::/8 multicast
    return false;
  }
  return true;
}

Future<({String? error, List<InternetAddress> addresses})> _validateOutboundUri(
  Uri uri, {
  required bool httpsOnly,
  required bool allowPrivateHosts,
}) async {
  final scheme = uri.scheme.toLowerCase();
  if (httpsOnly ? scheme != 'https' : (scheme != 'http' && scheme != 'https')) {
    return (
      error: 'Unsupported URL scheme: ${uri.scheme}',
      addresses: const <InternetAddress>[],
    );
  }
  final host = uri.host.trim();
  if (host.isEmpty) {
    return (error: 'URL missing host', addresses: const <InternetAddress>[]);
  }
  if (allowPrivateHosts) {
    return (error: null, addresses: const <InternetAddress>[]);
  }
  final lower = host.toLowerCase();
  if (lower == 'localhost' ||
      lower.endsWith('.localhost') ||
      lower.endsWith('.local')) {
    return (
      error: 'Blocked local host: $host',
      addresses: const <InternetAddress>[],
    );
  }
  final literal = InternetAddress.tryParse(host);
  if (literal != null) {
    return isBlockedPrivateAddress(literal)
        ? (
            error: 'Blocked private IP address: $host',
            addresses: const <InternetAddress>[],
          )
        : (error: null, addresses: [literal]);
  }
  final resolved = await InternetAddress.lookup(host);
  if (resolved.isEmpty) {
    return (
      error: 'Could not resolve host: $host',
      addresses: const <InternetAddress>[],
    );
  }
  for (final addr in resolved) {
    if (isBlockedPrivateAddress(addr)) {
      return (
        error: 'Blocked private IP resolution for $host',
        addresses: const <InternetAddress>[],
      );
    }
  }
  return (error: null, addresses: resolved);
}

Future<ConnectionTask<Socket>> _connectPinned(
  Uri targetUri,
  List<InternetAddress> addresses,
  Duration Function() remaining,
) async {
  final port = targetUri.hasPort
      ? targetUri.port
      : (targetUri.isScheme('https') ? 443 : 80);
  final isHttps = targetUri.isScheme('https');
  var cancelled = false;
  ConnectionTask<Socket>? activeTask;

  Future<Socket> dial() async {
    Object? lastError;
    for (final addr in addresses) {
      if (cancelled) throw const SocketException('Connection cancelled');
      ConnectionTask<Socket>? task;
      try {
        task = await Socket.startConnect(addr, port);
        activeTask = task;
        final raw = await task.socket.timeout(remaining());
        if (cancelled) {
          raw.destroy();
          throw const SocketException('Connection cancelled');
        }
        if (!isHttps) return raw;
        try {
          return await SecureSocket.secure(
            raw,
            host: targetUri.host,
          ).timeout(remaining());
        } catch (_) {
          raw.destroy();
          rethrow;
        }
      } on TimeoutException {
        task?.cancel();
        rethrow;
      } catch (e) {
        task?.cancel();
        lastError = e;
      }
    }
    throw lastError ??
        SocketException('Could not connect to ${targetUri.host}');
  }

  return ConnectionTask.fromSocket(dial(), () {
    cancelled = true;
    activeTask?.cancel();
  });
}

/// Downloads up to [maxBytes] from [uri] with manual redirect validation,
/// SSRF protection, overall [timeout] deadline, and guaranteed draining.
Future<BoundedHttpResult> fetchBoundedBytes(
  Uri uri, {
  HttpClient? client,
  int maxBytes = 15 * 1024 * 1024,
  Duration timeout = const Duration(seconds: 15),
  bool httpsOnly = false,
  bool allowPrivateHosts = false,
  Map<String, String> headers = const {},
  int maxRedirects = 6,
  void Function(int receivedBytes, int? totalBytes)? onProgress,
  bool Function()? isCancelled,
}) async {
  // Always own a pinned HttpClient when SSRF protection is active so callers
  // passing a shared HttpClient cannot bypass DNS-rebinding IP pinning.
  final usePinnedClient = !allowPrivateHosts;
  final ownsClient = client == null || usePinnedClient;
  final http = ownsClient
      ? (HttpClient()..connectionTimeout = timeout)
      : client;
  final deadline = DateTime.now().add(timeout);
  Duration remaining() {
    final left = deadline.difference(DateTime.now());
    if (left <= Duration.zero) {
      throw TimeoutException('HTTP request timed out', timeout);
    }
    return left;
  }

  // Pin each hop to its validated IP(s) so DNS rebinding between lookup and connect cannot reach private networks.
  var pinnedAddresses = const <InternetAddress>[];
  if (usePinnedClient) {
    http.connectionFactory =
        (Uri targetUri, String? proxyHost, int? proxyPort) {
          if (proxyHost != null) {
            return Socket.startConnect(proxyHost, proxyPort ?? 80);
          }
          if (pinnedAddresses.isEmpty) {
            return Future<ConnectionTask<Socket>>.error(
              const SocketException('No validated IP addresses for request'),
            );
          }
          return _connectPinned(targetUri, pinnedAddresses, remaining);
        };
  }

  var current = uri;
  final originScheme = uri.scheme.toLowerCase();
  final originHost = uri.host.toLowerCase();
  final originPort = uri.hasPort
      ? uri.port
      : (originScheme == 'https' ? 443 : 80);
  try {
    for (var hop = 0; hop <= maxRedirects; hop++) {
      final check = await _validateOutboundUri(
        current,
        httpsOnly: httpsOnly,
        allowPrivateHosts: allowPrivateHosts,
      ).timeout(remaining());
      if (check.error != null) {
        return (
          bytes: null,
          contentType: '',
          finalUri: current,
          statusCode: 0,
          error: check.error,
        );
      }
      pinnedAddresses = check.addresses;

      final req = await http.getUrl(current).timeout(remaining());
      req.followRedirects = false;
      final curScheme = current.scheme.toLowerCase();
      final curPort = current.hasPort
          ? current.port
          : (curScheme == 'https' ? 443 : 80);
      final sameOrigin =
          curScheme == originScheme &&
          current.host.toLowerCase() == originHost &&
          curPort == originPort;
      for (final e in headers.entries) {
        if (!sameOrigin) {
          final k = e.key.toLowerCase();
          if (k == 'authorization' ||
              k == 'cookie' ||
              k == 'proxy-authorization') {
            continue;
          }
        }
        req.headers.set(e.key, e.value);
      }
      final res = await req.close().timeout(remaining());
      final status = res.statusCode;

      if (status >= 300 && status < 400) {
        final loc = res.headers.value(HttpHeaders.locationHeader);
        try {
          await res.drain<void>().timeout(remaining());
        } catch (_) {}
        if (loc == null || loc.trim().isEmpty) {
          return (
            bytes: null,
            contentType: '',
            finalUri: current,
            statusCode: status,
            error: 'HTTP $status redirect missing Location header',
          );
        }
        current = current.resolve(loc.trim());
        continue;
      }

      if (status < 200 || status >= 300) {
        try {
          await res.drain<void>().timeout(const Duration(seconds: 2));
        } catch (_) {}
        return (
          bytes: null,
          contentType: '',
          finalUri: current,
          statusCode: status,
          error: 'HTTP $status',
        );
      }

      if (res.contentLength > maxBytes) {
        try {
          await res.drain<void>().timeout(const Duration(seconds: 2));
        } catch (_) {}
        return (
          bytes: null,
          contentType: '',
          finalUri: current,
          statusCode: status,
          error: 'Resource exceeds $maxBytes byte limit',
        );
      }

      final builder = BytesBuilder(copy: false);
      final totalBytes = res.contentLength > 0 ? res.contentLength : null;
      var lastReportMs = 0;
      final it = StreamIterator<List<int>>(res);
      try {
        while (await it.moveNext().timeout(remaining())) {
          if (isCancelled?.call() == true) {
            return (
              bytes: null,
              contentType: '',
              finalUri: current,
              statusCode: 0,
              error: 'Cancelled',
            );
          }
          final chunk = it.current;
          if (builder.length + chunk.length > maxBytes) {
            return (
              bytes: null,
              contentType: '',
              finalUri: current,
              statusCode: status,
              error: 'Resource exceeds $maxBytes byte limit',
            );
          }
          builder.add(chunk);
          if (onProgress != null) {
            final nowMs = DateTime.now().millisecondsSinceEpoch;
            if (nowMs - lastReportMs >= 80 ||
                (totalBytes != null && builder.length >= totalBytes)) {
              lastReportMs = nowMs;
              onProgress(builder.length, totalBytes);
            }
          }
        }
      } finally {
        await it.cancel();
      }
      final ct = (res.headers.contentType?.mimeType ?? '').toLowerCase();
      return (
        bytes: builder.takeBytes(),
        contentType: ct,
        finalUri: current,
        statusCode: status,
        error: null,
      );
    }
    return (
      bytes: null,
      contentType: '',
      finalUri: current,
      statusCode: 0,
      error: 'Too many redirects (>$maxRedirects)',
    );
  } catch (e) {
    return (
      bytes: null,
      contentType: '',
      finalUri: current,
      statusCode: 0,
      error: '$e',
    );
  } finally {
    if (ownsClient) http.close(force: true);
  }
}

/// Downloads bounded UTF-8 text via [fetchBoundedBytes], returning null on failure.
Future<String?> fetchBoundedText(
  Uri uri, {
  HttpClient? client,
  int maxBytes = 4 * 1024 * 1024,
  Duration timeout = const Duration(seconds: 10),
  bool httpsOnly = false,
  bool allowPrivateHosts = false,
  Map<String, String> headers = const {},
}) async {
  final res = await fetchBoundedBytes(
    uri,
    client: client,
    maxBytes: maxBytes,
    timeout: timeout,
    httpsOnly: httpsOnly,
    allowPrivateHosts: allowPrivateHosts,
    headers: headers,
  );
  if (res.error != null || res.bytes == null) return null;
  return utf8.decode(res.bytes!, allowMalformed: true);
}
