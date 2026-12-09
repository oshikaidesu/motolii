// Unit tests for cross-platform Flutter VM Service reload/restart trigger and restart resume persistence.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/storage/project/flutter_reload.dart';

void main() {
  test('saveRestartResume and consumeRestartResume round-trip once', () {
    saveRestartResume(doc: '/tmp/sample.motolii', home: false);
    final first = consumeRestartResume();
    expect(first, (doc: '/tmp/sample.motolii', home: false));
    // Consumed once so normal launches are unaffected.
    expect(consumeRestartResume(), isNull);
  });

  test('triggerFlutterReload invokes registered reloadSources and hotRestart via VM Service', () async {
    final received = <Map<String, dynamic>>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);

    server.transform(WebSocketTransformer()).listen((ws) {
      ws.listen((raw) {
        final msg = jsonDecode(raw as String) as Map<String, dynamic>;
        received.add(msg);
        final method = msg['method'] as String?;
        final id = msg['id'];
        if (method == 'streamListen') {
          ws.add(
            jsonEncode({
              'jsonrpc': '2.0',
              'method': 'streamNotify',
              'params': {
                'streamId': 'Service',
                'event': {
                  'kind': 'ServiceRegistered',
                  'service': 'reloadSources',
                  'method': 's0.reloadSources',
                },
              },
            }),
          );
          ws.add(
            jsonEncode({
              'jsonrpc': '2.0',
              'method': 'streamNotify',
              'params': {
                'streamId': 'Service',
                'event': {
                  'kind': 'ServiceRegistered',
                  'service': 'hotRestart',
                  'method': 's0.hotRestart',
                },
              },
            }),
          );
          ws.add(
            jsonEncode({
              'jsonrpc': '2.0',
              'id': id,
              'result': {'type': 'Success'},
            }),
          );
        } else if (method == 's0.reloadSources' || method == 's0.hotRestart') {
          ws.add(
            jsonEncode({
              'jsonrpc': '2.0',
              'id': id,
              'result': {'type': 'Success'},
            }),
          );
        }
      });
    });

    final uri = Uri.parse('ws://127.0.0.1:${server.port}/ws');

    final reloadOk = await triggerFlutterReload(
      restart: false,
      vmServiceWsUri: uri,
      isolateId: 'isolates/123',
    );
    expect(reloadOk, isTrue);
    expect(
      received.any(
        (m) =>
            m['method'] == 's0.reloadSources' &&
            (m['params'] as Map)['isolateId'] == 'isolates/123',
      ),
      isTrue,
    );

    received.clear();
    final restartOk = await triggerFlutterReload(
      restart: true,
      vmServiceWsUri: uri,
    );
    expect(restartOk, isTrue);
    expect(
      received.any(
        (m) =>
            m['method'] == 's0.hotRestart' &&
            (m['params'] as Map)['pause'] == false,
      ),
      isTrue,
    );
  });

  test(
    'triggerFlutterReload returns false cleanly when no service is registered',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.transform(WebSocketTransformer()).listen((ws) {
        ws.listen((raw) {
          final msg = jsonDecode(raw as String) as Map<String, dynamic>;
          ws.add(
            jsonEncode({
              'jsonrpc': '2.0',
              'id': msg['id'],
              'result': {'type': 'Success'},
            }),
          );
        });
      });

      final ok = await triggerFlutterReload(
        restart: false,
        vmServiceWsUri: Uri.parse('ws://127.0.0.1:${server.port}/ws'),
        isolateId: 'isolates/123',
      );
      expect(ok, isFalse);
    },
  );
}
