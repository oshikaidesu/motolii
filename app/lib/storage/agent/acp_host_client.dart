// NDJSON bridge to Motolii's official ACP Rust SDK host binary (`motolii_acp_host`).
// Isolates `dart:io` process management inside `storage/agent/` so workspace UI stays pure Dart.
import 'dart:async';
import 'dart:convert' show LineSplitter, Utf8Decoder, jsonDecode, jsonEncode;
import 'dart:io';

import 'package:flutter/foundation.dart' show kReleaseMode;

import 'package:motolii/storage/agent/acp_protocol_types.dart';
import 'package:motolii/storage/media/guide_translator.dart'
    show GuideTranslator;

/// Test override for locating the `motolii_acp_host` binary.
String? acpHostBinaryOverride;

/// Locates the `motolii_acp_host` binary (bundled app Resources or `engine/out/`).
String? findAcpHostBinary() {
  if (acpHostBinaryOverride case final ov? when ov.isNotEmpty) return ov;
  final exe = Platform.isWindows ? 'motolii_acp_host.exe' : 'motolii_acp_host';
  final exeDir = File(Platform.resolvedExecutable).parent.absolute;
  final repoRoot = GuideTranslator.repoRootOverride;
  final candidates = <String>[
    '${exeDir.parent.path}/Resources/engine/out/$exe',
    '${exeDir.path}/engine/out/$exe',
    '${exeDir.path}/$exe',
    if (!kReleaseMode && repoRoot != null) ...[
      '$repoRoot/out/$exe',
      '$repoRoot/engine/out/$exe',
    ],
  ];
  for (final c in candidates) {
    if (File(c).existsSync()) return File(c).absolute.path;
  }
  // Never walk up untrusted working directories in release builds (CWE-426/427).
  if (kReleaseMode) return null;
  for (final start in [Directory.current.absolute, exeDir]) {
    var d = start;
    for (var i = 0; i < 10; i++) {
      final hit = File('${d.path}/engine/out/$exe');
      if (hit.existsSync()) return hit.absolute.path;
      if (d.parent.path == d.path) break;
      d = d.parent;
    }
  }
  return null;
}

typedef AcpNotificationHandler = void Function(
  String method,
  Map<String, Object?> params,
);
typedef AcpInboundRequestHandler = Future<Map<String, Object?>> Function(
  String method,
  Map<String, Object?> params,
);

/// One live `motolii_acp_host` subprocess speaking the official `agent-client-protocol` Rust SDK.
class AcpHostClient {
  AcpHostClient._(
    this._proc, {
    required this.onNotification,
    required this.onInboundRequest,
    this.onStderrLine,
    this.onClosed,
  }) {
    unawaited(_proc.stdin.done.catchError((_) {}));
    _stdoutSub = _proc.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(_onLine, onDone: _onClosed, onError: (_) => _onClosed());
    _stderrSub = _proc.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(_appendStderr, onError: (_) {});
    unawaited(_proc.exitCode.then((_) => _onClosed()));
  }

  final Process _proc;
  final AcpNotificationHandler onNotification;
  final AcpInboundRequestHandler onInboundRequest;
  final void Function(String line)? onStderrLine;
  final void Function()? onClosed;

  late final StreamSubscription<String> _stdoutSub;
  late final StreamSubscription<String> _stderrSub;
  final _pending = <int, Completer<Map<String, Object?>>>{};
  final _stderrBuf = StringBuffer();
  int _nextId = 1;
  bool _closed = false;
  bool _closing = false;

  String get stderrTail => _stderrBuf.toString().trim();

  static Future<({AcpHostClient client, Map<String, Object?> initResult})>
  start(
    AcpAgentConfig config, {
    required bool terminalAuth,
    required AcpNotificationHandler onNotification,
    required AcpInboundRequestHandler onInboundRequest,
    void Function(String line)? onStderrLine,
    void Function()? onClosed,
    void Function(AcpHostClient host)? onSpawned,
  }) async {
    final hostBin = findAcpHostBinary();
    if (hostBin == null) {
      throw StateError(
        'motolii_acp_host binary not found. Run ./app/acp_host/build.sh to build it.',
      );
    }
    final proc = await Process.start(hostBin, const []);
    final client = AcpHostClient._(
      proc,
      onNotification: onNotification,
      onInboundRequest: onInboundRequest,
      onStderrLine: onStderrLine,
      onClosed: onClosed,
    );
    onSpawned?.call(client);
    try {
      final initResult = await client._sendCmd({
        'cmd': 'start',
        'command': config.command,
        'args': config.args,
        'env': config.env,
        'cwd': config.workingDirectory ?? '',
        'client_name': 'Motolii',
        'client_version': '0',
        'terminal_auth': terminalAuth,
      });
      return (client: client, initResult: initResult);
    } catch (_) {
      await client.close();
      rethrow;
    }
  }

  Future<Map<String, Object?>> request(
    String method, [
    Map<String, Object?> params = const {},
  ]) => _sendCmd({'cmd': 'request', 'method': method, 'params': params});

  Future<void> notify(
    String method, [
    Map<String, Object?> params = const {},
  ]) async {
    await _sendCmd({'cmd': 'notify', 'method': method, 'params': params});
  }

  Future<Map<String, Object?>> _sendCmd(Map<String, Object?> payload) {
    if (_closed) {
      return Future.error(
        const AcpRpcError(code: -32000, message: 'ACP host connection closed'),
      );
    }
    final id = _nextId++;
    final completer = Completer<Map<String, Object?>>();
    _pending[id] = completer;
    try {
      _proc.stdin.writeln(jsonEncode({'id': id, ...payload}));
    } catch (e) {
      _pending.remove(id);
      return Future.error(
        AcpRpcError(code: -32000, message: 'Failed writing to ACP host: $e'),
      );
    }
    return completer.future;
  }

  void _onLine(String line) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) return;
    final Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } catch (_) {
      return;
    }
    if (decoded is! Map) return;
    final type = decoded['type'];
    switch (type) {
      case 'response':
        final id = decoded['id'];
        if (id is! int) return;
        final waiter = _pending.remove(id);
        if (waiter == null || waiter.isCompleted) return;
        if (decoded['ok'] == true) {
          final raw = decoded['result'];
          waiter.complete(
            raw is Map ? Map<String, Object?>.from(raw) : const {},
          );
        } else {
          final err = decoded['error'] is Map ? decoded['error'] as Map : null;
          final code = err?['code'] is int ? err!['code'] as int : -32603;
          final message = '${err?['message'] ?? 'ACP request failed'}';
          final tail = '${decoded['stderr_tail'] ?? ''}'.trim();
          waiter.completeError(
            AcpRpcError(
              code: code,
              message: message,
              data: err?['data'],
              stderrTail: tail.isNotEmpty ? tail : stderrTail,
            ),
          );
        }
      case 'notification':
        final method = '${decoded['method'] ?? ''}';
        final rawParams = decoded['params'];
        final params = rawParams is Map
            ? Map<String, Object?>.from(rawParams)
            : const <String, Object?>{};
        onNotification(method, params);
      case 'inbound_request':
        final reqId = decoded['request_id'];
        final method = '${decoded['method'] ?? ''}';
        final rawParams = decoded['params'];
        final params = rawParams is Map
            ? Map<String, Object?>.from(rawParams)
            : const <String, Object?>{};
        if (reqId is int) {
          unawaited(_handleInbound(reqId, method, params));
        }
      case 'stderr':
        final text = '${decoded['line'] ?? ''}';
        if (text.isNotEmpty) {
          _appendStderr(text);
          onStderrLine?.call(text);
        }
      case 'exited':
        _onClosed();
    }
  }

  Future<void> _handleInbound(
    int requestId,
    String method,
    Map<String, Object?> params,
  ) async {
    try {
      final result = await onInboundRequest(method, params);
      if (_closed) return;
      unawaited(
        _sendCmd({
          'cmd': 'respond',
          'request_id': requestId,
          'ok': true,
          'result': result,
        }).catchError((_) => const <String, Object?>{}),
      );
    } on AcpRpcError catch (e) {
      if (_closed) return;
      unawaited(
        _sendCmd({
          'cmd': 'respond',
          'request_id': requestId,
          'ok': false,
          'error': {'code': e.code, 'message': e.message},
        }).catchError((_) => const <String, Object?>{}),
      );
    } catch (e) {
      if (_closed) return;
      unawaited(
        _sendCmd({
          'cmd': 'respond',
          'request_id': requestId,
          'ok': false,
          'error': {'code': -32603, 'message': '$e'},
        }).catchError((_) => const <String, Object?>{}),
      );
    }
  }

  void _appendStderr(String line) {
    if (_stderrBuf.isNotEmpty) _stderrBuf.writeln();
    _stderrBuf.write(line);
    if (_stderrBuf.length > 16384) {
      final s = _stderrBuf.toString();
      _stderrBuf
        ..clear()
        ..write(s.substring(s.length - 16384));
    }
  }

  void _onClosed() {
    if (_closed) return;
    _closed = true;
    final tail = stderrTail;
    final err = AcpRpcError(
      code: -32000,
      message: tail.isNotEmpty ? tail : 'ACP host closed unexpectedly',
      stderrTail: tail,
    );
    final waiters = _pending.values.toList();
    _pending.clear();
    for (final w in waiters) {
      if (!w.isCompleted) w.completeError(err);
    }
    onClosed?.call();
  }

  Future<void> close() async {
    if (_closing) return;
    _closing = true;
    if (!_closed) {
      try {
        await _sendCmd(const {'cmd': 'shutdown'})
            .timeout(const Duration(milliseconds: 800));
      } catch (_) {}
    }
    _onClosed();
    await _stdoutSub.cancel();
    await _stderrSub.cancel();
    try {
      await _proc.stdin.close();
    } catch (_) {}
    _proc.kill();
    try {
      await _proc.exitCode.timeout(const Duration(seconds: 2));
    } catch (_) {
      _proc.kill(ProcessSignal.sigkill);
    }
  }
}
