// Mid-turn steering (`_session/steering`, concurrent `session/prompt` for Antigravity ACP)
// and automatic follow-up queue for AcpChatSession.
part of 'acp_chat_session.dart';

/// How an ACP agent accepts user interjections while a turn is already running.
enum AcpSteeringMode { none, steeringMethod, concurrentPrompt }

/// Follow-up prompt queued while an ACP turn is active, auto-sent once the turn finishes.
class QueuedPrompt {
  QueuedPrompt({
    required this.id,
    required this.text,
    this.more = const [],
    this.note = '',
    this.visuals = const [],
    this.stagePreviewPath,
  });

  final int id;
  final String text;
  final List<ContentBlock> more;
  final String note;
  final List<EntryVisual> visuals;
  final String? stagePreviewPath;
}

bool _flagSupported(Object? raw) =>
    raw == true || (raw is Map && raw['supported'] == true);

AcpSteeringMode _detectSteeringMode(Map<Object?, Object?> said) {
  if (said['_meta'] case final Map meta) {
    if (_flagSupported(meta['steering'])) {
      return AcpSteeringMode.steeringMethod;
    }
  }
  if (said['agentCapabilities'] case final Map ac) {
    if (_flagSupported(ac['steering'])) return AcpSteeringMode.steeringMethod;
    if (ac['_meta'] case final Map acMeta) {
      if (_flagSupported(acMeta['steering'])) {
        return AcpSteeringMode.steeringMethod;
      }
      if (acMeta['antigravity'] is Map) {
        return AcpSteeringMode.concurrentPrompt;
      }
    }
  }
  return AcpSteeringMode.none;
}

List<ContentBlock> _buildPromptBlocks(
  String text,
  List<ContentBlock> more, {
  required bool allowImages,
}) => [
  TextContentBlock(text: text),
  for (final b in more)
    if (allowImages || b is! ImageContent) b,
];

extension AcpChatSteering on AcpChatSession {
  /// True when the agent supports live mid-turn steering (via `_session/steering`
  /// or concurrent `session/prompt`).
  bool get supportsSteering => steeringMode != AcpSteeringMode.none;
  set supportsSteering(bool v) =>
      steeringMode = v ? AcpSteeringMode.steeringMethod : AcpSteeringMode.none;

  /// Sends [text] with [more] (such as the selected layer's files), noted on the
  /// line as [note] and visually displaying any attached [visuals] + [stagePreviewPath].
  Future<void> send(
    String text, {
    List<ContentBlock> more = const [],
    String note = '',
    List<EntryVisual> visuals = const [],
    String? stagePreviewPath,
  }) async {
    if (_client == null || _session == null || text.trim().isEmpty) return;
    signInNotice = null;
    if (stagePreviewPath != null && stagePreviewPath.isNotEmpty) {
      latestVisual = (
        path: stagePreviewPath,
        base64: null,
        label: note.isNotEmpty ? note : 'Current stage',
        badge: 'STAGE',
        swatches: const [],
      );
    }
    entries.add(
      Entry(
        Said.you,
        text,
        const {},
        note,
        null,
        List<EntryVisual>.of(visuals),
        stagePreviewPath,
      ),
    );
    await _prompt(text, more);
  }

  /// Sends [text] immediately when idle; while a turn is running, injects live via
  /// `_session/steering` or concurrent `session/prompt` (Antigravity ACP) when
  /// supported, and otherwise queues for auto-delivery at turn end.
  Future<void> steerOrQueue(
    String text, {
    List<ContentBlock> more = const [],
    String note = '',
    List<EntryVisual> visuals = const [],
    String? stagePreviewPath,
  }) async {
    final client = _client, session = _session;
    if (client == null || session == null || text.trim().isEmpty) return;
    if (!sending) {
      await send(
        text,
        more: more,
        note: note,
        visuals: visuals,
        stagePreviewPath: stagePreviewPath,
      );
      return;
    }
    if (steeringMode == AcpSteeringMode.steeringMethod) {
      final blocks = _buildPromptBlocks(text, more, allowImages: _sendImages);
      try {
        final res = await client.connection.sendRequest(
          '_session/steering',
          params: {
            'sessionId': session,
            'prompt': [for (final b in blocks) b.toJson()],
            'idleBehavior': 'promptRequired',
          },
          mapResult: (r) => r is Map ? r : const {},
        );
        if (_disposed || !identical(_client, client)) return;
        final status = '${res['status'] ?? ''}'.trim();
        if (status != 'promptRequired') {
          _recordSteeredUserEntry(
            text,
            note: note,
            visuals: visuals,
            stagePreviewPath: stagePreviewPath,
          );
          return;
        }
      } on RpcError catch (e) {
        if (_disposed || !identical(_client, client)) return;
        if (e.code == -32601 || e.code == -32600) {
          steeringMode = AcpSteeringMode.none;
        }
      } catch (_) {
        if (_disposed || !identical(_client, client)) return;
      }
      if (!sending) {
        await send(
          text,
          more: more,
          note: note,
          visuals: visuals,
          stagePreviewPath: stagePreviewPath,
        );
        return;
      }
    } else if (steeringMode == AcpSteeringMode.concurrentPrompt &&
        asked == null) {
      await _steerConcurrentPrompt(
        client,
        session,
        text,
        more: more,
        note: note,
        visuals: visuals,
        stagePreviewPath: stagePreviewPath,
      );
      return;
    }
    _enqueuePrompt(
      text,
      more: more,
      note: note,
      visuals: visuals,
      stagePreviewPath: stagePreviewPath,
    );
  }

  Future<void> _steerConcurrentPrompt(
    ClientConnection client,
    String session,
    String text, {
    required List<ContentBlock> more,
    required String note,
    required List<EntryVisual> visuals,
    required String? stagePreviewPath,
  }) async {
    final bubble = _recordSteeredUserEntry(
      text,
      note: note,
      visuals: visuals,
      stagePreviewPath: stagePreviewPath,
    );
    _activePrompts++;
    sending = true;
    notifyListeners();
    var fellBack = false;
    try {
      await client.client.prompt(
        PromptRequest(
          sessionId: session,
          prompt: _buildPromptBlocks(text, more, allowImages: _sendImages),
        ),
      );
      if (_disposed || !identical(_client, client)) return;
    } on RpcError catch (e) {
      if (_disposed || !identical(_client, client)) return;
      final reason = _rpcErrorReason(e);
      if (e.code == ErrorCode.authRequired.code ||
          _looksLikeAuthFailure(reason)) {
        needsSignIn = true;
        signInNotice = null;
        signInWhy = reason;
        _again = () => _prompt(text, more);
      } else {
        // Agent refused concurrent prompt (e.g. awaiting permission or busy):
        // roll back the optimistic bubble if untouched and queue for turn end.
        fellBack = true;
        if (entries.isNotEmpty && identical(entries.last, bubble)) {
          entries.removeLast();
        }
        _enqueuePrompt(
          text,
          more: more,
          note: note,
          visuals: visuals,
          stagePreviewPath: stagePreviewPath,
        );
      }
    } catch (_) {
      if (_disposed || !identical(_client, client)) return;
      fellBack = true;
      if (entries.isNotEmpty && identical(entries.last, bubble)) {
        entries.removeLast();
      }
      _enqueuePrompt(
        text,
        more: more,
        note: note,
        visuals: visuals,
        stagePreviewPath: stagePreviewPath,
      );
    } finally {
      if (!_disposed && identical(_client, client)) {
        final remaining = _activePrompts > 0 ? --_activePrompts : 0;
        if (remaining == 0) {
          try {
            if (!fellBack) settled?.call(turnEnded: true);
          } finally {
            if (!_disposed && identical(_client, client)) {
              sending = false;
              notifyListeners();
              _drainNextQueued(client);
            }
          }
        } else {
          notifyListeners();
        }
      }
    }
  }

  Entry _recordSteeredUserEntry(
    String text, {
    required String note,
    required List<EntryVisual> visuals,
    required String? stagePreviewPath,
  }) {
    signInNotice = null;
    if (stagePreviewPath != null && stagePreviewPath.isNotEmpty) {
      latestVisual = (
        path: stagePreviewPath,
        base64: null,
        label: note.isNotEmpty ? note : 'Current stage',
        badge: 'STAGE',
        swatches: const [],
      );
    }
    final bubble = Entry(
      Said.you,
      text,
      const {},
      note.isEmpty ? 'Steered' : 'Steered · $note',
      null,
      List<EntryVisual>.of(visuals),
      stagePreviewPath,
    );
    entries.add(bubble);
    notifyListeners();
    return bubble;
  }

  void _enqueuePrompt(
    String text, {
    required List<ContentBlock> more,
    required String note,
    required List<EntryVisual> visuals,
    required String? stagePreviewPath,
  }) {
    queuedPrompts.add(
      QueuedPrompt(
        id: _nextQueueId++,
        text: text,
        more: more,
        note: note,
        visuals: List<EntryVisual>.of(visuals),
        stagePreviewPath: stagePreviewPath,
      ),
    );
    notifyListeners();
  }

  /// Removes a pending queued follow-up prompt by [id].
  void removeQueued(int id) {
    final before = queuedPrompts.length;
    queuedPrompts.removeWhere((q) => q.id == id);
    if (queuedPrompts.length != before) notifyListeners();
  }

  /// Sends a specific queued follow-up prompt immediately when the session is idle.
  Future<void> sendQueuedNow(int id) async {
    if (sending) return;
    final idx = queuedPrompts.indexWhere((q) => q.id == id);
    if (idx < 0) return;
    final item = queuedPrompts.removeAt(idx);
    notifyListeners();
    await send(
      item.text,
      more: item.more,
      note: item.note,
      visuals: item.visuals,
      stagePreviewPath: item.stagePreviewPath,
    );
  }

  void _drainNextQueued(ClientConnection expectedClient) {
    if (_disposed ||
        !identical(_client, expectedClient) ||
        needsSignIn ||
        _stopRequested ||
        sending ||
        queuedPrompts.isEmpty) {
      return;
    }
    final next = queuedPrompts.removeAt(0);
    notifyListeners();
    unawaited(
      send(
        next.text,
        more: next.more,
        note: next.note,
        visuals: next.visuals,
        stagePreviewPath: next.stagePreviewPath,
      ),
    );
  }
}
