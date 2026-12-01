// Minimal loopback Streamable-HTTP MCP server transport (JSON-RPC 2.0 over
// 127.0.0.1) so any ACP agent can call Motolii tools in real time. Panels and
// bridges import this instead of dart:io.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:motolii/storage/json_file.dart' show fileKeep;

const _maxMcpRequestBytes = 16 * 1024 * 1024;

typedef McpToolHandler = FutureOr<Map<String, Object?>> Function(
  String name,
  Map<String, Object?> arguments,
);

/// Loopback HTTP MCP server authenticated with a per-launch random Bearer token.
class AgentMcpTransport {
  AgentMcpTransport._(this._server, this.url, this.token);

  final HttpServer _server;
  final String url;
  final String token;

  static Future<AgentMcpTransport> start({
    required List<Map<String, Object?>> Function() listTools,
    required McpToolHandler callTool,
    String serverName = 'motolii',
    String serverVersion = '1.0.0',
    String? instructions,
    String? discoveryPath,
  }) async {
    final rng = Random.secure();
    final token = List.generate(
      24,
      (_) => rng.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final url = 'http://127.0.0.1:${server.port}/mcp';
    final transport = AgentMcpTransport._(server, url, token);
    if (discoveryPath != null && discoveryPath.isNotEmpty) {
      fileKeep(
        File(discoveryPath),
        jsonEncode({'url': url, 'token': token, 'pid': pid}),
        ownerOnly: true,
      );
    }
    unawaited(
      transport._serve(
        listTools: listTools,
        callTool: callTool,
        serverName: serverName,
        serverVersion: serverVersion,
        instructions: instructions,
      ),
    );
    return transport;
  }

  Future<void> _serve({
    required List<Map<String, Object?>> Function() listTools,
    required McpToolHandler callTool,
    required String serverName,
    required String serverVersion,
    String? instructions,
  }) async {
    await for (final req in _server) {
      // Handle incoming HTTP requests concurrently so parallel tool calls and
      // health pings never stall behind a long-running render or batch op.
      unawaited(
        _handleRequest(
          req,
          listTools: listTools,
          callTool: callTool,
          serverName: serverName,
          serverVersion: serverVersion,
          instructions: instructions,
        ),
      );
    }
  }

  Future<void> _handleRequest(
    HttpRequest req, {
    required List<Map<String, Object?>> Function() listTools,
    required McpToolHandler callTool,
    required String serverName,
    required String serverVersion,
    String? instructions,
  }) async {
    try {
      final auth = req.headers.value(HttpHeaders.authorizationHeader) ?? '';
      if (auth != 'Bearer $token') {
        req.response
          ..statusCode = HttpStatus.unauthorized
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({'error': 'unauthorized'}));
        await req.response.close();
        return;
      }
      if (req.method == 'DELETE') {
        req.response.statusCode = HttpStatus.noContent;
        await req.response.close();
        return;
      }
      if (req.method != 'POST') {
        req.response.statusCode = HttpStatus.methodNotAllowed;
        await req.response.close();
        return;
      }
      final bytes = BytesBuilder(copy: false);
      var tooLarge = false;
      await for (final chunk in req) {
        if (bytes.length + chunk.length > _maxMcpRequestBytes) {
          tooLarge = true;
          break;
        }
        bytes.add(chunk);
      }
      if (tooLarge) {
        req.response
          ..statusCode = HttpStatus.requestEntityTooLarge
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({'error': 'payload too large'}));
        await req.response.close();
        return;
      }
      final body = utf8.decode(bytes.takeBytes());
      final decoded = jsonDecode(body);
      if (decoded is! Map) {
        await _writeJson(req.response, {
          'jsonrpc': '2.0',
          'id': null,
          'error': {'code': -32600, 'message': 'Invalid request'},
        });
        return;
      }
      final id = decoded['id'];
      final method = '${decoded['method'] ?? ''}';
      final params = decoded['params'] is Map
          ? {
              for (final e in (decoded['params'] as Map).entries)
                '${e.key}': e.value,
            }
          : const <String, Object?>{};
      // Notifications have no id and expect HTTP 202 Accepted with empty body.
      if (id == null) {
        req.response.statusCode = HttpStatus.accepted;
        await req.response.close();
        return;
      }
      final result = await _dispatch(
        method: method,
        params: params,
        listTools: listTools,
        callTool: callTool,
        serverName: serverName,
        serverVersion: serverVersion,
        instructions: instructions,
      );
      await _writeJson(req.response, {'jsonrpc': '2.0', 'id': id, ...result});
    } catch (e) {
      try {
        await _writeJson(req.response, {
          'jsonrpc': '2.0',
          'id': null,
          'error': {'code': -32603, 'message': '$e'},
        });
      } catch (_) {}
    }
  }

  Future<Map<String, Object?>> _dispatch({
    required String method,
    required Map<String, Object?> params,
    required List<Map<String, Object?>> Function() listTools,
    required McpToolHandler callTool,
    required String serverName,
    required String serverVersion,
    String? instructions,
  }) async {
    switch (method) {
      case 'initialize':
        final proto = params['protocolVersion'] is String
            ? params['protocolVersion'] as String
            : '2025-03-26';
        return {
          'result': {
            'protocolVersion': proto,
            'capabilities': {
              'tools': {'listChanged': false},
            },
            'serverInfo': {'name': serverName, 'version': serverVersion},
            if (instructions != null && instructions.isNotEmpty)
              'instructions': instructions,
          },
        };
      case 'ping':
        return {'result': <String, Object?>{}};
      case 'tools/list':
        return {
          'result': {'tools': listTools()},
        };
      case 'tools/call':
        final name = '${params['name'] ?? ''}';
        final rawArgs = params['arguments'];
        final args = rawArgs is Map
            ? {for (final e in rawArgs.entries) '${e.key}': e.value}
            : const <String, Object?>{};
        try {
          final res = await callTool(name, args);
          return {'result': res};
        } catch (e) {
          return {
            'result': {
              'isError': true,
              'content': [
                {'type': 'text', 'text': 'Error in $name: $e'},
              ],
            },
          };
        }
      default:
        return {
          'error': {'code': -32601, 'message': 'Method not found: $method'},
        };
    }
  }

  Future<void> _writeJson(
    HttpResponse response,
    Map<String, Object?> body,
  ) async {
    response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(body));
    await response.close();
  }

  Future<void> close() => _server.close(force: true);
}
