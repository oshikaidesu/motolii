// ACP permission handling: nested outcome JSON (spec-compliant), parallel request queuing, and built-in Motolii MCP auto-approval.
import 'package:acpd/acpd.dart';
import 'package:acpd_io/acpd_io.dart' show AcpAgentConfig;
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/workspace/agent/acp_chat_session.dart';

RequestPermissionRequest _permReq(String id, String title) =>
    RequestPermissionRequest(
      sessionId: 's1',
      toolCall: ToolCallUpdate(toolCallId: id, title: title),
      options: const [
        PermissionOption(
          optionId: 'allow-once',
          name: 'Allow once',
          kind: PermissionOptionKind.allowOnce,
        ),
        PermissionOption(
          optionId: 'allow-always',
          name: 'Allow always',
          kind: PermissionOptionKind.allowAlways,
        ),
        PermissionOption(
          optionId: 'reject-once',
          name: 'Reject',
          kind: PermissionOptionKind.rejectOnce,
        ),
      ],
    );

void main() {
  test('encodePermissionResponse nests outcome per ACP spec', () {
    expect(
      encodePermissionResponse(
        const PermissionSelected(optionId: 'allow-once'),
      ),
      {
        'outcome': {'outcome': 'selected', 'optionId': 'allow-once'},
      },
    );
    expect(encodePermissionResponse(const PermissionCancelled()), {
      'outcome': {'outcome': 'cancelled'},
    });
  });

  test(
    'parallel permission requests queue instead of cancelling earlier ones',
    () async {
      final session = AcpChatSession(
        'Cursor',
        const AcpAgentConfig(command: 'true'),
        '/tmp',
      );
      final first = session.handlePermissionRequest(
        _permReq('t1', 'Write foo.js'),
      );
      final second = session.handlePermissionRequest(
        _permReq('t2', 'Write bar.js'),
      );

      expect(session.asked?.toolCall.toolCallId, 't1');
      session.answer('allow-once');
      expect(
        await first,
        isA<PermissionSelected>().having(
          (o) => o.optionId,
          'optionId',
          'allow-once',
        ),
      );

      expect(session.asked?.toolCall.toolCallId, 't2');
      session.answer('reject-once');
      expect(
        await second,
        isA<PermissionSelected>().having(
          (o) => o.optionId,
          'optionId',
          'reject-once',
        ),
      );
      expect(session.asked, isNull);
    },
  );

  test('auto-approves built-in motolii MCP tools only when injected', () async {
    final session = AcpChatSession(
      'Cursor',
      const AcpAgentConfig(command: 'true'),
      '/tmp',
      mcpServers: const [
        McpServerHttp(name: 'motolii', url: 'http://127.0.0.1:9/mcp'),
      ],
    );

    for (final title in [
      'motolii-list_shelves: list_shelves',
      'motolii: get_scene',
      'mcp__motolii__apply_ops',
    ]) {
      final outcome = await session.handlePermissionRequest(
        _permReq('m', title),
      );
      expect(
        outcome,
        isA<PermissionSelected>().having(
          (o) => o.optionId,
          'optionId',
          'allow-always',
        ),
      );
      expect(session.asked, isNull);
    }

    // Non-Motolii tools still wait for explicit user approval.
    final external = session.handlePermissionRequest(
      _permReq('ext', 'other-mcp: run'),
    );
    expect(session.asked?.toolCall.toolCallId, 'ext');
    session.answer(null);
    expect(await external, isA<PermissionCancelled>());
  });
}
