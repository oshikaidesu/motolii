// Cross-platform Hot Reload / Hot Restart trigger via Flutter's standard Dart VM Service protocol.
// Works on macOS, Windows, and Linux whenever the app is launched with `flutter run` (or an IDE debug session).
import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:isolate';

import 'package:motolii/storage/io/host_platform.dart' show userCacheFolder;
import 'package:motolii/storage/io/json_file.dart'
    show ensurePrivateDir, fileKeep;

const _resumeFileName = 'restart_resume.txt';

File _resumeFile({bool createDir = false}) => File(
  '${(createDir ? ensurePrivateDir(userCacheFolder).path : userCacheFolder)}/$_resumeFileName',
);

/// Persists the open document & home flag across a Hot Restart so work resumes in place.
void saveRestartResume({String? doc, required bool home}) {
  fileKeep(
    _resumeFile(createDir: true),
    '${home ? '1' : '0'}\n${doc ?? ''}\n',
    ownerOnly: true,
  );
}

/// Reads and deletes the one-shot restart resume marker, or returns null on normal launch.
({String? doc, bool home})? consumeRestartResume() {
  final f = _resumeFile();
  if (!f.existsSync()) return null;
  try {
    final lines = f.readAsLinesSync();
    f.deleteSync();
    final home = lines.isNotEmpty && lines[0].trim() == '1';
    final doc = lines.length > 1 && lines[1].trim().isNotEmpty
        ? lines[1].trim()
        : null;
    return (doc: doc, home: home);
  } catch (_) {
    return null;
  }
}

/// Triggers Flutter's `reloadSources` (Hot Reload) or `hotRestart` (Hot Restart) over the active VM Service WebSocket.
/// Returns true if a `flutter run` client handled the request, false when not attached or unreachable.
Future<bool> triggerFlutterReload({
  bool restart = false,
  Uri? vmServiceWsUri,
  String? isolateId,
  Duration timeout = const Duration(seconds: 4),
}) async {
  final uri = vmServiceWsUri ?? await _resolveVmServiceWsUri();
  if (uri == null) return false;
  final isoId = isolateId ?? developer.Service.getIsolateId(Isolate.current);
  if (!restart && isoId == null) return false;

  WebSocket? ws;
  StreamSubscription<dynamic>? sub;
  try {
    ws = await WebSocket.connect(uri.toString()).timeout(timeout);
    final wantService = restart ? 'hotRestart' : 'reloadSources';
    String? serviceMethod;
    final listened = Completer<void>();
    final invoked = Completer<bool>();

    sub = ws.listen(
      (raw) {
        if (raw is! String) return;
        final Object? decoded;
        try {
          decoded = jsonDecode(raw);
        } catch (_) {
          return;
        }
        if (decoded is! Map<String, dynamic>) return;

        // Collect registered Flutter Tool services delivered on the 'Service' stream.
        if (decoded['method'] == 'streamNotify') {
          final params = decoded['params'];
          if (params is Map<String, dynamic> &&
              params['streamId'] == 'Service') {
            final event = params['event'];
            if (event is Map<String, dynamic> &&
                event['kind'] == 'ServiceRegistered' &&
                event['service'] == wantService &&
                event['method'] is String) {
              serviceMethod = event['method'] as String;
            }
          }
          return;
        }

        final id = decoded['id'];
        if (id == '1' && !listened.isCompleted) {
          listened.complete();
        } else if (id == '2' && !invoked.isCompleted) {
          invoked.complete(decoded['error'] == null);
        }
      },
      onDone: () {
        if (!listened.isCompleted) listened.complete();
        // Hot Restart may tear down the socket mid-call; treat a clean close after send as success.
        if (!invoked.isCompleted) invoked.complete(restart);
      },
      onError: (_) {
        if (!listened.isCompleted) listened.complete();
        if (!invoked.isCompleted) invoked.complete(false);
      },
    );

    ws.add(
      jsonEncode({
        'jsonrpc': '2.0',
        'id': '1',
        'method': 'streamListen',
        'params': {'streamId': 'Service'},
      }),
    );
    await listened.future.timeout(timeout);

    // Allow a brief microtask/event turn in case ServiceRegistered arrives immediately after streamListen ack.
    if (serviceMethod == null) {
      await Future<void>.delayed(const Duration(milliseconds: 30));
    }
    final method = serviceMethod;
    if (method == null) return false;

    ws.add(
      jsonEncode({
        'jsonrpc': '2.0',
        'id': '2',
        'method': method,
        'params': restart
            ? {'pause': false}
            : {'isolateId': isoId, 'force': false, 'pause': false},
      }),
    );
    return await invoked.future.timeout(timeout, onTimeout: () => restart);
  } catch (_) {
    return false;
  } finally {
    await sub?.cancel();
    try {
      await ws?.close();
    } catch (_) {}
  }
}

Future<Uri?> _resolveVmServiceWsUri() async {
  try {
    final info = await developer.Service.getInfo();
    final wsUri = info.serverWebSocketUri;
    if (wsUri != null) return wsUri;
    final httpUri = info.serverUri;
    if (httpUri == null) return null;
    final path = httpUri.path.endsWith('/')
        ? '${httpUri.path}ws'
        : '${httpUri.path}/ws';
    return httpUri.replace(
      scheme: httpUri.scheme == 'https' ? 'wss' : 'ws',
      path: path,
    );
  } catch (_) {
    return null;
  }
}
