// Pure-Dart tests for ACP mid-turn steering (`_session/steering`), automatic follow-up queueing,
// Antigravity concurrent prompt steering, and thought language detection.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/workspace/agent/acp_chat_session.dart';
import 'package:motolii/workspace/agent/agent_thought_card.dart'
    show detectThoughtLanguage;

void main() {
  group('ACP mid-turn steering and follow-up queue', () {
    test('advertised _meta.steering injects mid-turn via _session/steering without stopping', () async {
      final tmp = Directory.systemTemp.createTempSync('motolii_acp_steer_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final script = File('${tmp.path}/mock_steer_agent.py')
        ..writeAsStringSync(r'''
import json, sys, threading

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

pending_prompt_id = None
lock = threading.Lock()

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    mid = msg.get("id")
    method = msg.get("method")
    params = msg.get("params") or {}
    if method == "initialize":
        send({
            "jsonrpc": "2.0",
            "id": mid,
            "result": {
                "protocolVersion": 1,
                "agentCapabilities": {},
                "_meta": {"steering": {"supported": True}},
            },
        })
    elif method == "session/new":
        send({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": "s-steer"}})
    elif method == "session/prompt":
        with lock:
            pending_prompt_id = mid
        send({
            "jsonrpc": "2.0",
            "method": "session/update",
            "params": {
                "sessionId": "s-steer",
                "update": {
                    "sessionUpdate": "agent_message_chunk",
                    "content": {"type": "text", "text": "Working on step 1... "},
                },
            },
        })
    elif method == "_session/steering":
        blocks = params.get("prompt") or []
        steered_text = blocks[0].get("text", "") if blocks else ""
        send({"jsonrpc": "2.0", "id": mid, "result": {"status": "injected"}})
        send({
            "jsonrpc": "2.0",
            "method": "session/update",
            "params": {
                "sessionId": "s-steer",
                "update": {
                    "sessionUpdate": "agent_message_chunk",
                    "content": {"type": "text", "text": "Steered: " + steered_text},
                },
            },
        })
        with lock:
            pid = pending_prompt_id
            pending_prompt_id = None
        if pid is not None:
            send({"jsonrpc": "2.0", "id": pid, "result": {"stopReason": "end_turn"}})
''');

      final session = AcpChatSession(
        'SteerMock',
        AcpAgentConfig(
          command: Platform.isWindows ? 'python' : 'python3',
          args: [script.path],
          workingDirectory: tmp.path,
        ),
        tmp.path,
      );
      addTearDown(session.dispose);

      await session.start();
      expect(session.ready, isTrue);
      expect(session.supportsSteering, isTrue);

      // Start a turn that stays open until a steering message arrives.
      final firstTurn = session.send('Start building');
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(session.sending, isTrue);

      // Interject mid-turn without cancelling.
      await session.steerOrQueue('Use purple instead');
      await firstTurn;

      expect(session.sending, isFalse);
      expect(session.queuedPrompts, isEmpty);
      final userEntries = session.entries
          .where((e) => e.who == Said.you)
          .toList();
      expect(userEntries, hasLength(2));
      expect(userEntries[1].text, 'Use purple instead');
      expect(userEntries[1].note, 'Steered');
      final agentText = session.entries
          .where((e) => e.who == Said.agent)
          .map((e) => e.text)
          .join();
      expect(agentText, contains('Steered: Use purple instead'));
    });

    test('non-steering agents queue mid-turn follow-ups, support removal, and auto-send on turn completion', () async {
      final tmp = Directory.systemTemp.createTempSync('motolii_acp_queue_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final script = File('${tmp.path}/mock_queue_agent.py')
        ..writeAsStringSync(r'''
import json, sys, threading, time

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

def handle_prompt(mid, text):
    if text == "turn-1":
        time.sleep(0.25)
    send({
        "jsonrpc": "2.0",
        "method": "session/update",
        "params": {
            "sessionId": "s-queue",
            "update": {
                "sessionUpdate": "agent_message_chunk",
                "content": {"type": "text", "text": "echo:" + text},
            },
        },
    })
    send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    mid = msg.get("id")
    method = msg.get("method")
    params = msg.get("params") or {}
    if method == "initialize":
        send({
            "jsonrpc": "2.0",
            "id": mid,
            "result": {"protocolVersion": 1, "agentCapabilities": {}},
        })
    elif method == "session/new":
        send({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": "s-queue"}})
    elif method == "session/prompt":
        blocks = params.get("prompt") or []
        text = blocks[0].get("text", "") if blocks else ""
        threading.Thread(target=handle_prompt, args=(mid, text), daemon=True).start()
''');

      final session = AcpChatSession(
        'QueueMock',
        AcpAgentConfig(
          command: Platform.isWindows ? 'python' : 'python3',
          args: [script.path],
          workingDirectory: tmp.path,
        ),
        tmp.path,
      );
      addTearDown(session.dispose);

      await session.start();
      expect(session.ready, isTrue);
      expect(session.supportsSteering, isFalse);

      final turn1 = session.send('turn-1');
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(session.sending, isTrue);

      await session.steerOrQueue('skip-me');
      await session.steerOrQueue('turn-2');
      expect(session.queuedPrompts, hasLength(2));
      session.removeQueued(session.queuedPrompts.first.id);
      expect(session.queuedPrompts, hasLength(1));
      expect(session.queuedPrompts.first.text, 'turn-2');

      await turn1;
      // Wait for auto-drained turn-2 to finish.
      final deadline = DateTime.now().add(const Duration(seconds: 3));
      while (DateTime.now().isBefore(deadline)) {
        final done =
            !session.sending &&
            session.entries.any(
              (e) => e.who == Said.agent && e.text.contains('echo:turn-2'),
            );
        if (done) break;
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }

      expect(session.queuedPrompts, isEmpty);
      expect(
        session.entries.any((e) => e.who == Said.you && e.text == 'skip-me'),
        isFalse,
      );
      expect(
        session.entries.any(
          (e) => e.who == Said.agent && e.text.contains('echo:turn-2'),
        ),
        isTrue,
      );
    });

    test('_session/steering -32601 Method Not Found gracefully disables steering and falls back to queue', () async {
      final tmp = Directory.systemTemp.createTempSync('motolii_acp_fb_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final script = File('${tmp.path}/mock_fallback_agent.py')
        ..writeAsStringSync(r'''
import json, sys, threading, time

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

def handle_prompt(mid, text):
    if text == "first":
        time.sleep(0.25)
    send({
        "jsonrpc": "2.0",
        "method": "session/update",
        "params": {
            "sessionId": "s-fb",
            "update": {
                "sessionUpdate": "agent_message_chunk",
                "content": {"type": "text", "text": "reply:" + text},
            },
        },
    })
    send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    mid = msg.get("id")
    method = msg.get("method")
    params = msg.get("params") or {}
    if method == "initialize":
        send({
            "jsonrpc": "2.0",
            "id": mid,
            "result": {
                "protocolVersion": 1,
                "agentCapabilities": {},
                "_meta": {"steering": {"supported": True}},
            },
        })
    elif method == "session/new":
        send({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": "s-fb"}})
    elif method == "_session/steering":
        send({
            "jsonrpc": "2.0",
            "id": mid,
            "error": {"code": -32601, "message": "Method not found"},
        })
    elif method == "session/prompt":
        blocks = params.get("prompt") or []
        text = blocks[0].get("text", "") if blocks else ""
        threading.Thread(target=handle_prompt, args=(mid, text), daemon=True).start()
''');

      final session = AcpChatSession(
        'FallbackMock',
        AcpAgentConfig(
          command: Platform.isWindows ? 'python' : 'python3',
          args: [script.path],
          workingDirectory: tmp.path,
        ),
        tmp.path,
      );
      addTearDown(session.dispose);

      await session.start();
      expect(session.supportsSteering, isTrue);

      final turn1 = session.send('first');
      await Future<void>.delayed(const Duration(milliseconds: 40));
      await session.steerOrQueue('second');
      expect(session.supportsSteering, isFalse);
      expect(session.queuedPrompts, hasLength(1));

      await turn1;
      final deadline = DateTime.now().add(const Duration(seconds: 3));
      while (DateTime.now().isBefore(deadline)) {
        if (!session.sending &&
            session.entries.any(
              (e) => e.who == Said.agent && e.text.contains('reply:second'),
            )) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }

      expect(session.queuedPrompts, isEmpty);
      expect(
        session.entries.any(
          (e) => e.who == Said.agent && e.text.contains('reply:second'),
        ),
        isTrue,
      );
    });

    test('Antigravity ACP (_meta.antigravity) steers via concurrent session/prompt without stopping and falls back to queue on busy error', () async {
      final tmp = Directory.systemTemp.createTempSync('motolii_acp_agy_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final script = File('${tmp.path}/mock_agy_agent.py')
        ..writeAsStringSync(r'''
import json, sys, threading

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

pending = []
lock = threading.Lock()

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    mid = msg.get("id")
    method = msg.get("method")
    params = msg.get("params") or {}
    if method == "initialize":
        send({
            "jsonrpc": "2.0",
            "id": mid,
            "result": {
                "protocolVersion": 1,
                "agentCapabilities": {"_meta": {"antigravity": {"tier": True}}},
            },
        })
    elif method == "session/new":
        send({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": "s-agy"}})
    elif method == "session/prompt":
        blocks = params.get("prompt") or []
        text = blocks[0].get("text", "") if blocks else ""
        with lock:
            if text == "reject-busy":
                send({
                    "jsonrpc": "2.0",
                    "id": mid,
                    "error": {"code": -32603, "message": "waiting for permission"},
                })
                continue
            pending.append((mid, text))
            if len(pending) == 1 and text == "start-task":
                send({
                    "jsonrpc": "2.0",
                    "method": "session/update",
                    "params": {
                        "sessionId": "s-agy",
                        "update": {
                            "sessionUpdate": "agent_message_chunk",
                            "content": {"type": "text", "text": "running... "},
                        },
                    },
                })
            elif len(pending) >= 2:
                # Concurrent prompt arrived while first prompt is still open!
                send({
                    "jsonrpc": "2.0",
                    "method": "session/update",
                    "params": {
                        "sessionId": "s-agy",
                        "update": {
                            "sessionUpdate": "agent_message_chunk",
                            "content": {"type": "text", "text": "steered:" + text},
                        },
                    },
                })
                for pid, _ in pending:
                    send({"jsonrpc": "2.0", "id": pid, "result": {"stopReason": "end_turn"}})
                pending.clear()
            else:
                send({
                    "jsonrpc": "2.0",
                    "method": "session/update",
                    "params": {
                        "sessionId": "s-agy",
                        "update": {
                            "sessionUpdate": "agent_message_chunk",
                            "content": {"type": "text", "text": "done:" + text},
                        },
                    },
                })
                send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
                pending.clear()
''');

      final session = AcpChatSession(
        'Antigravity',
        AcpAgentConfig(
          command: Platform.isWindows ? 'python' : 'python3',
          args: [script.path],
          workingDirectory: tmp.path,
        ),
        tmp.path,
      );
      addTearDown(session.dispose);

      await session.start();
      expect(session.steeringMode, AcpSteeringMode.concurrentPrompt);
      expect(session.supportsSteering, isTrue);

      final turn1 = session.send('start-task');
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(session.sending, isTrue);

      // Concurrent busy rejection rolls back optimistic bubble and queues cleanly.
      await session.steerOrQueue('reject-busy');
      expect(session.sending, isTrue);
      expect(session.queuedPrompts, hasLength(1));
      expect(session.queuedPrompts.first.text, 'reject-busy');
      session.removeQueued(session.queuedPrompts.first.id);

      // Concurrent steering prompt succeeds and resolves both prompts cleanly.
      await session.steerOrQueue('make it purple');
      await turn1;
      expect(session.sending, isFalse);
      expect(
        session.entries.any(
          (e) =>
              e.who == Said.you &&
              e.text == 'make it purple' &&
              e.note == 'Steered',
        ),
        isTrue,
      );
      expect(
        session.entries
            .where((e) => e.who == Said.agent)
            .map((e) => e.text)
            .join(),
        contains('steered:make it purple'),
      );
    });

    test('detectThoughtLanguage treats English thoughts quoting Japanese as en, and real Japanese as ja', () {
      expect(
        detectThoughtLanguage(
          'The user asks about "止めずに横槍". Let me inspect the composer widget and ACP session code first.',
        ),
        'en',
      );
      expect(
        detectThoughtLanguage(
          'まずは agent_composer.dart と acp_chat_session.dart の送信処理を確認しよう。',
        ),
        'ja',
      );
    });
  });
}
