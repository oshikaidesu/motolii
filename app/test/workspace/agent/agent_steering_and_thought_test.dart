// Tests for ACP mid-turn steering (`_session/steering`), automatic follow-up queueing,
// composer busy-state UX, and offline auto-translation of `Said.thought` cards.
import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/storage/media/guide_translator.dart'
    show GuideTranslateBackend, GuideTranslator;
import 'package:motolii/workspace/agent/acp_chat_session.dart';
import 'package:motolii/workspace/agent/agent_composer.dart';
import 'package:motolii/workspace/agent/agent_pane.dart';
import 'package:motolii/workspace/agent/agent_thought_card.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';

Widget _wrap(Widget child, {double width = 360, double height = 480}) =>
    Directionality(
      textDirection: TextDirection.ltr,
      child: Overlay(
        initialEntries: [
          OverlayEntry(
            builder: (_) => Align(
              alignment: Alignment.topLeft,
              child: SizedBox(width: width, height: height, child: child),
            ),
          ),
        ],
      ),
    );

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

    testWidgets(
      'AgentComposer keeps both Stop and Steer/Queue buttons reachable while sending and renders queued tray',
      (tester) async {
        final session =
            AcpChatSession(
                'Claude Agent',
                const AcpAgentConfig(command: 'echo'),
                Directory.systemTemp.path,
              )
              ..starting = false
              ..sending = true
              ..supportsSteering = true;
        // Simulate an active session via a mock queued item and ready check bypass:
        // Use a real started mock session so `session.ready` is genuinely true.
        final tmp = Directory.systemTemp.createTempSync('motolii_acp_ui_');
        addTearDown(() => tmp.deleteSync(recursive: true));
        final script = File('${tmp.path}/mock_ui.py')
          ..writeAsStringSync(r'''
import json, sys
def send(o):
    sys.stdout.write(json.dumps(o) + "\n")
    sys.stdout.flush()
for line in sys.stdin:
    if not line.strip(): continue
    m = json.loads(line)
    if m.get("method") == "initialize":
        send({"jsonrpc":"2.0","id":m["id"],"result":{"protocolVersion":1,"agentCapabilities":{},"_meta":{"steering":{"supported":True}}}})
    elif m.get("method") == "session/new":
        send({"jsonrpc":"2.0","id":m["id"],"result":{"sessionId":"s-ui"}})
''');
        session.dispose();
        final live = AcpChatSession(
          'Claude Agent',
          AcpAgentConfig(
            command: Platform.isWindows ? 'python' : 'python3',
            args: [script.path],
            workingDirectory: tmp.path,
          ),
          tmp.path,
        );
        addTearDown(live.dispose);
        await tester.runAsync(() => live.start());
        live
          ..sending = true
          ..queuedPrompts.add(QueuedPrompt(id: 7, text: 'Queued follow-up'));

        final ctrl = TextEditingController();
        addTearDown(ctrl.dispose);
        String? sentText;

        await tester.pumpWidget(
          _wrap(
            ListenableBuilder(
              listenable: live,
              builder: (_, _) => AgentComposer(
                talk: live,
                controller: ctrl,
                onSend: (t) => sentText = t,
              ),
            ),
          ),
        );

        // Busy hint + queued tray + Stop button + Zed-style Steer/Queue toggle.
        expect(
          find.text('Steer Claude Agent without stopping…'),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('agent-queued-tray')), findsOneWidget);
        expect(find.text('Queued follow-up'), findsOneWidget);
        expect(find.byKey(const ValueKey('agent-stop-btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('agent-steer-btn')), findsNothing);
        expect(
          find.byKey(const ValueKey('agent-busy-delivery-toggle')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('agent-queue-steer-7')),
          findsOneWidget,
        );

        // Toggling to Queue switches hint to queue follow-up mode (like Zed).
        await tester.tap(
          find.byKey(const ValueKey('agent-busy-delivery-toggle')),
        );
        await tester.pump();
        expect(live.steerWhenBusy, isFalse);
        expect(find.text('Queue follow-up message…'), findsOneWidget);

        // Toggle back to Steer.
        await tester.tap(
          find.byKey(const ValueKey('agent-busy-delivery-toggle')),
        );
        await tester.pump();
        expect(live.steerWhenBusy, isTrue);

        // Typing mid-turn reveals the Steer/Queue send button alongside Stop.
        ctrl.text = 'Change accent color';
        await tester.pump();
        expect(find.byKey(const ValueKey('agent-steer-btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('agent-stop-btn')), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('agent-steer-btn')));
        await tester.pump();
        expect(sentText, 'Change accent color');

        // Removing the queued item hides the queued tray.
        await tester.tap(find.byKey(const ValueKey('agent-queue-remove-7')));
        await tester.pump();
        expect(find.byKey(const ValueKey('agent-queued-tray')), findsNothing);
      },
    );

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

    testWidgets(
      'AgentPane _send does not stay blocked by _sendingPending while first turn is running',
      (tester) async {
        final tmp = Directory.systemTemp.createTempSync('motolii_acp_pane_');
        addTearDown(() => tmp.deleteSync(recursive: true));
        final script = File('${tmp.path}/mock_pane_steer.py')
          ..writeAsStringSync(r'''
import json, sys, threading

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

pending_pid = None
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
        send({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": "s-pane"}})
    elif method == "session/prompt":
        blocks = params.get("prompt") or []
        text = blocks[0].get("text", "") if blocks else ""
        with lock:
            if pending_pid is None:
                pending_pid = mid
            else:
                first = pending_pid
                pending_pid = None
                send({
                    "jsonrpc": "2.0",
                    "method": "session/update",
                    "params": {
                        "sessionId": "s-pane",
                        "update": {
                            "sessionUpdate": "agent_message_chunk",
                            "content": {"type": "text", "text": "got:" + text},
                        },
                    },
                })
                send({"jsonrpc": "2.0", "id": first, "result": {"stopReason": "end_turn"}})
                send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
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
        await tester.runAsync(() => session.start());

        final ws = WorkspaceController();
        addTearDown(ws.dispose);

        await tester.pumpWidget(
          _wrap(
            WorkspaceScope(
              ws: ws,
              child: AgentPane(previewSession: session),
            ),
          ),
        );
        await tester.pump();

        // Send first prompt through AgentPane._send (not directly on session).
        await tester.enterText(find.byType(EditableText).first, 'first turn');
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('agent-send-btn')));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 80)),
        );
        await tester.pump();
        expect(session.sending, isTrue);

        // Immediately interject mid-turn through AgentPane._send!
        await tester.enterText(
          find.byType(EditableText).first,
          'mid-turn steer',
        );
        await tester.pump();
        expect(find.byKey(const ValueKey('agent-steer-btn')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('agent-steer-btn')));
        await tester.runAsync(() async {
          final deadline = DateTime.now().add(const Duration(seconds: 3));
          while (DateTime.now().isBefore(deadline) && session.sending) {
            await Future<void>.delayed(const Duration(milliseconds: 25));
          }
        });
        await tester.pump();

        expect(session.sending, isFalse);
        expect(
          session.entries.any(
            (e) => e.who == Said.agent && e.text.contains('got:mid-turn steer'),
          ),
          isTrue,
        );
      },
    );
  });

  group('AgentThoughtCard automatic app-language translation', () {
    late GuideTranslateBackend prevBackend;
    late bool? prevAuto;
    late String? prevLocale;
    late String? prevCacheDir;
    late Duration prevDebounce;
    late Directory tmpCache;

    setUp(() {
      prevBackend = GuideTranslator.backend;
      prevAuto = GuideTranslator.autoTranslateOverride;
      prevLocale = GuideTranslator.targetLocaleOverride;
      prevCacheDir = GuideTranslator.cacheDirOverride;
      prevDebounce = thoughtTranslationDebounce;
      tmpCache = Directory.systemTemp.createTempSync('motolii_thought_cache_');
      GuideTranslator.cacheDirOverride = tmpCache.path;
      clearThoughtTranslationCache();
      thoughtTranslationDebounce = const Duration(milliseconds: 40);
    });

    tearDown(() {
      GuideTranslator.backend = prevBackend;
      GuideTranslator.autoTranslateOverride = prevAuto;
      GuideTranslator.targetLocaleOverride = prevLocale;
      GuideTranslator.cacheDirOverride = prevCacheDir;
      thoughtTranslationDebounce = prevDebounce;
      clearThoughtTranslationCache();
      if (tmpCache.existsSync()) tmpCache.deleteSync(recursive: true);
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

    testWidgets(
      'auto-translates English thought into configured language, shows collapsed preview, and toggles Original/Translated',
      (tester) async {
        final calls = <(String, String, String)>[];
        GuideTranslator.autoTranslateOverride = true;
        GuideTranslator.targetLocaleOverride = 'ja';
        GuideTranslator.backend = (text, from, to, _) async {
          calls.add((from, to, text));
          return (
            text: 'コンポーザーとセッションを確認しています。',
            error: null,
            needsModel: false,
          );
        };

        var expanded = false;
        const uniqueEn =
            'Inspecting composer and session state uniquely for test 98172.';

        await tester.pumpWidget(
          _wrap(
            StatefulBuilder(
              builder: (_, setState) => AgentThoughtCard(
                text: uniqueEn,
                expanded: expanded,
                onExpandedChanged: (v) => setState(() => expanded = v),
              ),
            ),
          ),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();

        expect(calls, hasLength(1));
        expect(calls.first.$1, 'en');
        expect(calls.first.$2, 'ja');
        // Collapsed state already displays the translated Japanese preview.
        expect(find.text('コンポーザーとセッションを確認しています。'), findsOneWidget);

        // Expand to view body and quiet 原文 toggle.
        await tester.tap(find.text('Thinking'));
        await tester.pump();
        expect(
          find.byKey(const ValueKey('agent-thought-toggle-original')),
          findsOneWidget,
        );
        expect(find.text('原文'), findsOneWidget);

        // Toggle to original English and back to translated Japanese.
        await tester.tap(
          find.byKey(const ValueKey('agent-thought-toggle-original')),
        );
        await tester.pump();
        expect(find.text(uniqueEn), findsOneWidget);
        expect(find.text('翻訳'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('agent-thought-toggle-original')),
        );
        await tester.pump();
        expect(find.text('コンポーザーとセッションを確認しています。'), findsOneWidget);
      },
    );

    testWidgets('skips translation when autoTranslate is disabled', (
      tester,
    ) async {
      var called = 0;
      GuideTranslator.autoTranslateOverride = false;
      GuideTranslator.targetLocaleOverride = 'ja';
      GuideTranslator.backend = (_, _, _, _) async {
        called++;
        return (text: 'should not run', error: null, needsModel: false);
      };

      await tester.pumpWidget(
        _wrap(
          AgentThoughtCard(
            text: 'Checking scene graph layers uniquely for test 44123.',
            expanded: true,
            onExpandedChanged: (_) {},
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 80));

      expect(called, 0);
      expect(
        find.text('Checking scene graph layers uniquely for test 44123.'),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('agent-thought-toggle-original')),
        findsNothing,
      );
    });
  });
}
