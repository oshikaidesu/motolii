// Mid-turn steering (`_session/steering`) and automatic follow-up queue for AcpChatSession.
part of 'acp_chat_session.dart';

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

bool _detectSteeringSupport(Map<Object?, Object?> said) {
  if (said['_meta'] case final Map meta) {
    if (_flagSupported(meta['steering'])) return true;
  }
  if (said['agentCapabilities'] case final Map ac) {
    if (_flagSupported(ac['steering'])) return true;
    if (ac['_meta'] case final Map acMeta) {
      if (_flagSupported(acMeta['steering'])) return true;
    }
  }
  return false;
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
  /// Sends [text] immediately when idle; while a turn is running, injects via ACP
  /// `_session/steering` when advertised and otherwise queues for auto-delivery at turn end.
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
    if (supportsSteering) {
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
              note.isEmpty ? 'Steered' : 'Steered · $note',
              null,
              List<EntryVisual>.of(visuals),
              stagePreviewPath,
            ),
          );
          notifyListeners();
          return;
        }
      } on RpcError catch (e) {
        if (_disposed || !identical(_client, client)) return;
        if (e.code == -32601 || e.code == -32600) {
          supportsSteering = false;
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
    }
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
