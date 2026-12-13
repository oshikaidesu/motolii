// One conversation with an ACP agent (agentclientprotocol.com), backed by Motolii's
// official `agent-client-protocol` Rust SDK sidecar (`app/acp_host/`). Matches Zed's
// ACP thread lifecycle (auth, steering + queue, permissions, tool updates, config options).
import 'dart:async';

import 'package:flutter/foundation.dart' show ChangeNotifier;

import 'package:motolii/storage/agent/acp_host_client.dart';
import 'package:motolii/storage/agent/acp_protocol_types.dart';
import 'package:motolii/storage/agent/agent_files.dart'
    show
        imageMimeForPath,
        readAgentTextFile,
        resolveAgentWorkspacePath,
        tryFileUriToPath,
        writeAgentTextFile;
import 'package:motolii/storage/io/host_platform.dart' show isRooted, slashed;
import 'package:motolii/storage/io/open_in_host.dart' show openInHost;
import 'package:motolii/workspace/agent/agent_login_terminal.dart'
    show extractSignInUrl;
import 'package:motolii/workspace/agent/agent_sign_in.dart';

export 'package:motolii/storage/agent/acp_protocol_types.dart';

part 'acp_chat_auth.dart';
part 'acp_chat_steering.dart';

/// Active embedded PTY sign-in request rendered inline inside the ACP panel.
typedef TerminalAuthRequest = ({
  SignInWay way,
  List<String> words,
  Map<String, String> env,
  int gen,
});

/// Who said a line of the conversation.
enum Said { you, agent, thought, tool, error }

/// Conversation mode: `talk` keeps responses fast like a chatbot (read-only),
/// while `edit` enables direct scene mutations via MCP `apply_ops`.
enum AgentTurnMode { talk, edit }

/// Visual frame or reference image attached to a message or tool observation.
typedef EntryVisual = ({
  String? path,
  String? base64,
  String label,
  String badge,
  List<int> swatches,
});

/// One line of the conversation: [text], or for a tool call its ACP JSON in [call]. A request's [note] says what was
/// sent with it; [visuals] holds user-attached references, stage snapshots, or agent/tool output images.
class Entry {
  Entry(
    this.who,
    this.text, [
    this.call = const {},
    this.note = '',
    this.imageBase64,
    List<EntryVisual>? visuals,
    this.stagePreviewPath,
  ]) : visuals = visuals ?? <EntryVisual>[];
  final Said who;
  String text;
  Map<String, Object?> call;
  final String note;
  final String? imageBase64;
  final List<EntryVisual> visuals;
  final String? stagePreviewPath;
}

class AcpChatSession extends ChangeNotifier {
  AcpChatSession(
    this.agentName,
    this._config,
    this.folder, {
    this.line = const [],
    this.env = const {},
    this.mcpServers = const [],
    this.additionalDirectories = const [],
    bool autoApprove = false,
  }) {
    _autoApprove = autoApprove;
  }

  late bool _autoApprove;

  /// When true, tool permission prompts are approved automatically (interactive
  /// user questions such as AskQuestion still pause for the user). Defaults to
  /// false so only Motolii's built-in non-mutating MCP tools auto-approve unless
  /// the user explicitly opts in via the composer toggle.
  bool get autoApprove => _autoApprove;
  set autoApprove(bool value) {
    if (_autoApprove == value) return;
    _autoApprove = value;
    if (value) {
      final kept =
          <
            ({
              RequestPermissionRequest req,
              Completer<RequestPermissionOutcome> done,
            })
          >[];
      for (final item in _pending) {
        if (_autoApproveOption(item.req) case final optionId?) {
          if (!item.done.isCompleted) {
            item.done.complete(PermissionSelected(optionId: optionId));
          }
        } else {
          kept.add(item);
        }
      }
      _pending
        ..clear()
        ..addAll(kept);
    }
    notifyListeners();
  }

  final String agentName;
  final AcpAgentConfig _config;

  /// The agent's own command and env, as the registry gives them: a terminal sign-in runs it again with more words.
  final List<String> line;
  final Map<String, String> env;

  /// MCP servers injected into `session/new` (e.g., Motolii's built-in loopback MCP server).
  final List<McpServer> mcpServers;

  /// Extra workspace directories visible to the agent (project folder, shelves/).
  final List<String> additionalDirectories;

  /// Prompt capabilities advertised by the agent during `initialize`.
  var supportsImage = false;
  var supportsAudio = false;
  var steeringMode = AcpSteeringMode.none;
  bool _steerWhenBusy = true;
  final queuedPrompts = <QueuedPrompt>[];
  int _nextQueueId = 1;
  int _activePrompts = 0;
  bool _stopRequested = false;

  /// Whether stage/preview images are sent as base64 image blocks to the LLM.
  bool _sendImages = false;
  bool get sendImages => _sendImages;
  set sendImages(bool value) {
    if (_sendImages == value) return;
    _sendImages = value;
    onSendImagesChanged?.call(value);
    notifyListeners();
  }

  void Function(bool sendImages)? onSendImagesChanged;

  /// Fast conversational `talk` mode (read-only) vs direct `edit` mode.
  AgentTurnMode _turnMode = AgentTurnMode.talk;
  AgentTurnMode get turnMode => _turnMode;
  set turnMode(AgentTurnMode value) {
    if (_turnMode == value) return;
    _turnMode = value;
    onTurnModeChanged?.call(value);
    notifyListeners();
  }

  void Function(AgentTurnMode mode)? onTurnModeChanged;

  /// Active execution plan streamed via ACP `plan` updates.
  var plan = <PlanEntry>[];

  /// Slash commands advertised by the agent via `available_commands_update`.
  var commands = <AvailableCommand>[];

  /// Sign-in state advertised via ACP `authMethods` and `auth/status_update`.
  var ways = <SignInWay>[];
  var needsSignIn = false, signingIn = false;
  var supportsLogout = false;
  var authStatusLabel = '';
  var signInWhy = '';
  String? signInUrl;
  String? signInNotice;
  SignInWay? signingInWay;
  TerminalAuthRequest? activeTerminalAuth;
  var signInSuccessCount = 0;
  bool _reportedUnauthenticated = false;

  /// The folder the agent works in: the user's own folder, where the code a layer runs is kept.
  final String folder;

  final entries = <Entry>[];
  var starting = true, sending = false;

  /// Latest visual snapshot the agent actually observed.
  EntryVisual? latestVisual;

  /// Visuals emitted by Motolii's MCP bridge before the matching ACP tool-call arrives.
  final _pendingVisuals = <EntryVisual>[];

  void recordVisual(EntryVisual visual, {bool attachToRecentTool = true}) {
    latestVisual = visual;
    if (attachToRecentTool) {
      for (var i = entries.length - 1; i >= 0; i--) {
        final e = entries[i];
        if (e.who == Said.you) break;
        if (e.who == Said.tool) {
          final dup = e.visuals.any(
            (v) => v.path != null && v.path == visual.path,
          );
          if (!dup) e.visuals.add(visual);
          notifyListeners();
          return;
        }
      }
      if (sending) {
        final dup = _pendingVisuals.any(
          (v) => v.path != null && v.path == visual.path,
        );
        if (!dup) _pendingVisuals.add(visual);
      }
    }
    notifyListeners();
  }

  /// Called when a tool call finishes (for live code hot-reload) and when the
  /// agent's turn ends (`turnEnded: true`, when `ops.json` is applied once).
  void Function({required bool turnEnded})? settled;

  /// Session config options declared by the agent (model, effort, mode…).
  var options = <SessionConfigOption>[];

  /// Legacy session mode state when an agent declares `modes` outside `configOptions`.
  SessionModeState? modes;

  /// True when the agent exposed at least one session parameter or usage metric.
  bool get hasSettings =>
      options.isNotEmpty ||
      (modes != null && modes!.availableModes.isNotEmpty) ||
      (used != null && (size ?? 0) > 0);

  /// Context window tokens in use and total size (ACP `usage_update`).
  int? used, size;

  /// Rate limit metadata from `usage_update._meta._claude/rateLimit`.
  Map<String, Object?> limit = const {};

  /// Active pending permission request, or null.
  RequestPermissionRequest? get asked =>
      _pending.isEmpty ? null : _pending.first.req;

  AcpHostClient? _host;
  String? _session;
  bool _disposed = false;
  int _startGen = 0;
  int _signInGen = 0;
  final _toolAt = <String, Entry>{};
  final _pending =
      <
        ({
          RequestPermissionRequest req,
          Completer<RequestPermissionOutcome> done,
        })
      >[];

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  /// Starts the agent through the official Rust ACP SDK host (`motolii_acp_host`).
  Future<void> start({Map<String, String> extraEnv = const {}}) async {
    if (_disposed) return;
    final gen = ++_startGen;
    await _startWithGen(gen, extraEnv: extraEnv);
  }

  Future<void> _startWithGen(
    int gen, {
    Map<String, String> extraEnv = const {},
  }) async {
    starting = true;
    notifyListeners();
    AcpHostClient? localHost;
    void closeLocal() {
      final h = localHost;
      if (h != null) {
        if (identical(_host, h)) _host = null;
        unawaited(h.close().catchError((_) {}));
      }
    }

    try {
      final mergedEnv = {..._config.env, ...extraEnv};
      final config = extraEnv.isEmpty
          ? _config
          : AcpAgentConfig(
              command: _config.command,
              args: _config.args,
              env: mergedEnv,
              workingDirectory: _config.workingDirectory,
            );
      final started = await AcpHostClient.start(
        config,
        terminalAuth: line.isNotEmpty,
        onSpawned: (host) {
          localHost = host;
          if (_disposed || gen != _startGen) {
            unawaited(host.close().catchError((_) {}));
          } else {
            final prev = _host;
            _host = host;
            if (prev != null && !identical(prev, host)) {
              unawaited(prev.close().catchError((_) {}));
            }
          }
        },
        onNotification: (method, params) {
          if (_disposed || gen != _startGen) return;
          _handleNotification(method, params);
        },
        onInboundRequest: (method, params) =>
            _handleInboundRequest(gen, method, params),
        onClosed: () {
          if (_disposed || gen != _startGen) return;
          _cancelAllPermissions();
        },
      );
      localHost = started.client;
      if (_disposed || gen != _startGen) {
        closeLocal();
        return;
      }
      _host = started.client;

      final said = started.initResult;
      steeringMode = _detectSteeringMode(said);
      if (said['agentCapabilities'] case final Map ac) {
        if (ac['promptCapabilities'] case final Map pc) {
          supportsImage = pc['image'] == true;
          supportsAudio = pc['audio'] == true;
        }
        if (ac['auth'] case final Map authCaps) {
          supportsLogout = authCaps['logout'] != null;
        }
      }
      ways = [
        for (final m in (said['authMethods'] as List?) ?? const [])
          if (m is Map) SignInWay(m),
      ];
      await _open();
      if (_disposed || gen != _startGen) {
        closeLocal();
        return;
      }
    } catch (e) {
      if (_disposed || gen != _startGen) {
        closeLocal();
        return;
      }
      final tail = e is AcpRpcError ? e.stderrTail : (_host?.stderrTail ?? '');
      final full = '$e\n$tail'.trim();
      if (_looksLikeAuthFailure(full)) {
        needsSignIn = true;
        signInNotice = null;
        signInWhy = _cleanAuthReason(full);
      } else {
        entries.add(Entry(Said.error, '$agentName did not start: $full'));
      }
    }
    if (_disposed || gen != _startGen) return;
    starting = false;
    notifyListeners();
  }

  /// Restarts the agent process (optionally with session-only [extraEnv], e.g. an API key).
  Future<void> retry({Map<String, String> extraEnv = const {}}) =>
      _retryInternal(extraEnv: extraEnv, fromSignIn: false);

  Future<void> _retryInternal({
    Map<String, String> extraEnv = const {},
    required bool fromSignIn,
  }) async {
    if (_disposed) return;
    final wasNeedsSignIn = needsSignIn;
    final gen = ++_startGen;
    if (!fromSignIn) {
      _signInGen++;
      signingIn = false;
      signingInWay = null;
      activeTerminalAuth = null;
    }
    starting = true;
    sending = false;
    needsSignIn = false;
    _reportedUnauthenticated = false;
    authStatusLabel = '';
    supportsLogout = false;
    steeringMode = AcpSteeringMode.none;
    _activePrompts = 0;
    _stopRequested = false;
    if (!fromSignIn) queuedPrompts.clear();
    signInWhy = '';
    signInUrl = null;
    signInNotice = null;
    ways = const [];
    _cancelAllPermissions(notify: false);
    _toolAt.clear();
    _pendingVisuals.clear();
    final oldHost = _host;
    _session = null;
    _host = null;
    notifyListeners();
    try {
      await oldHost?.close();
    } catch (_) {}
    if (_disposed || gen != _startGen) return;
    entries.removeWhere((e) => e.who == Said.error);
    await _startWithGen(gen, extraEnv: extraEnv);
    if (!_disposed &&
        gen == _startGen &&
        !fromSignIn &&
        !needsSignIn &&
        _session != null) {
      if (wasNeedsSignIn) {
        signInSuccessCount++;
        signInNotice = 'Signed in to $agentName';
      }
      final again = _again;
      if (again != null) {
        _again = null;
        unawaited(again());
      }
      notifyListeners();
    }
  }

  bool get ready => !starting && _session != null && !needsSignIn;

  /// A request the agent refused for want of sign-in, sent again once signed in.
  Future<void> Function()? _again;

  Future<void> _prompt(String text, List<ContentBlock> more) async {
    final host = _host, session = _session;
    if (host == null || session == null) return;
    _stopRequested = false;
    _activePrompts++;
    sending = true;
    notifyListeners();
    final hadImages = _sendImages && more.any((b) => b is ImageContent);
    try {
      await host.request('session/prompt', {
        'sessionId': session,
        'prompt': [
          for (final b in _buildPromptBlocks(
            text,
            more,
            allowImages: _sendImages,
          ))
            b.toJson(),
        ],
      });
      if (_disposed || !identical(_host, host)) return;
    } on AcpRpcError catch (e) {
      if (_disposed || !identical(_host, host)) return;
      final reason = _rpcErrorReason(e);
      if (e.code == AcpErrorCode.authRequired.code ||
          _looksLikeAuthFailure(reason)) {
        needsSignIn = true;
        signInNotice = null;
        signInWhy = reason;
        _again = () => _prompt(text, more);
      } else if (hadImages) {
        sendImages = false;
        try {
          await host.request('session/prompt', {
            'sessionId': session,
            'prompt': [
              for (final b in _buildPromptBlocks(
                text,
                more,
                allowImages: false,
              ))
                b.toJson(),
            ],
          });
          if (_disposed || !identical(_host, host)) return;
        } on AcpRpcError catch (e2) {
          if (_disposed || !identical(_host, host)) return;
          final reason2 = _rpcErrorReason(e2);
          if (e2.code == AcpErrorCode.authRequired.code ||
              _looksLikeAuthFailure(reason2)) {
            needsSignIn = true;
            signInNotice = null;
            signInWhy = reason2;
            _again = () => _prompt(text, more);
          } else {
            entries.add(Entry(Said.error, e2.message));
          }
        } catch (e2) {
          if (_disposed || !identical(_host, host)) return;
          entries.add(Entry(Said.error, '$e2'));
        }
      } else {
        entries.add(Entry(Said.error, e.message));
      }
    } catch (e) {
      if (_disposed || !identical(_host, host)) return;
      if (_looksLikeAuthFailure('$e')) {
        needsSignIn = true;
        signInNotice = null;
        signInWhy = _cleanAuthReason('$e');
        _again = () => _prompt(text, more);
      } else {
        entries.add(Entry(Said.error, '$e'));
      }
    }
    if (_disposed || !identical(_host, host)) return;
    final remaining = _activePrompts > 0 ? --_activePrompts : 0;
    if (remaining > 0) {
      notifyListeners();
      return;
    }
    try {
      settled?.call(turnEnded: true);
    } finally {
      if (!_disposed && identical(_host, host)) {
        sending = false;
        notifyListeners();
        _drainNextQueued(host);
      }
    }
  }

  /// Sets the agent's select setting [id] to [value].
  Future<void> choose(String id, String value) async {
    final host = _host, session = _session;
    if (host == null || session == null) return;
    try {
      final res = await host.request('session/set_config_option', {
        'sessionId': session,
        'configId': id,
        'value': value,
      });
      if (_disposed || !identical(_host, host)) return;
      options = SessionConfigOption.parseList(res['configOptions']);
    } catch (e) {
      if (_disposed || !identical(_host, host)) return;
      entries.add(Entry(Said.error, '$e'));
    }
    notifyListeners();
  }

  /// Sets the agent's boolean setting [id] to [value].
  Future<void> chooseBool(String id, bool value) async {
    final host = _host, session = _session;
    if (host == null || session == null) return;
    try {
      final res = await host.request('session/set_config_option', {
        'sessionId': session,
        'configId': id,
        'type': 'boolean',
        'value': value,
      });
      if (_disposed || !identical(_host, host)) return;
      options = SessionConfigOption.parseList(res['configOptions']);
    } catch (e) {
      if (_disposed || !identical(_host, host)) return;
      entries.add(Entry(Said.error, '$e'));
    }
    notifyListeners();
  }

  /// Sets the legacy ACP session mode when declared outside `configOptions`.
  Future<void> chooseMode(String modeId) async {
    final host = _host, session = _session;
    if (host == null || session == null) return;
    try {
      await host.request('session/set_mode', {
        'sessionId': session,
        'modeId': modeId,
      });
      if (_disposed || !identical(_host, host)) return;
      if (modes case final cur?) {
        modes = SessionModeState(
          currentModeId: modeId,
          availableModes: cur.availableModes,
          meta: cur.meta,
        );
      }
    } catch (e) {
      if (_disposed || !identical(_host, host)) return;
      entries.add(Entry(Said.error, '$e'));
    }
    notifyListeners();
  }

  void stop() {
    _stopRequested = true;
    if (_session case final s?) {
      final host = _host;
      if (host != null) {
        unawaited(
          host.notify('session/cancel', {'sessionId': s}).catchError((_) {}),
        );
      }
    }
    _cancelAllPermissions();
  }

  /// Answers what the agent asked with one of its options, or cancels it with null.
  void answer(String? optionId) {
    if (_pending.isEmpty) return;
    final current = _pending.removeAt(0);
    if (!current.done.isCompleted) {
      current.done.complete(
        optionId == null
            ? const PermissionCancelled()
            : PermissionSelected(optionId: optionId),
      );
    }
    notifyListeners();
  }

  void _cancelAllPermissions({bool notify = true}) {
    if (_pending.isEmpty) return;
    final all = _pending.toList();
    _pending.clear();
    for (final p in all) {
      if (!p.done.isCompleted) p.done.complete(const PermissionCancelled());
    }
    if (notify) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _startGen++;
    _signInGen++;
    _cancelAllPermissions(notify: false);
    final h = _host;
    _host = null;
    if (h != null) unawaited(h.close().catchError((_) {}));
    super.dispose();
  }

  Future<Map<String, Object?>> _handleInboundRequest(
    int gen,
    String method,
    Map<String, Object?> params,
  ) async {
    if (_disposed || gen != _startGen) {
      if (method == 'session/request_permission') {
        return encodePermissionResponse(const PermissionCancelled());
      }
      throw const AcpRpcError(
        code: -32000,
        message: 'ACP session is no longer active.',
      );
    }
    switch (method) {
      case 'session/request_permission':
        return encodePermissionResponse(
          await _ask(RequestPermissionRequest.fromJson(params)),
        );
      case 'fs/read_text_file':
        final rawPath = '${params['path'] ?? ''}';
        final safePath = resolveAgentWorkspacePath(
          rawPath,
          folder,
          additionalDirectories,
        );
        if (safePath == null) {
          throw const AcpRpcError(
            code: -32603,
            message: 'Access denied: path is outside the allowed workspace directories.',
          );
        }
        return {
          'content': readAgentTextFile(
            safePath,
            line: params['line'] is int ? params['line'] as int : null,
            limit: params['limit'] is int ? params['limit'] as int : null,
          ),
        };
      case 'fs/write_text_file':
        if (turnMode == AgentTurnMode.talk) {
          throw const AcpRpcError(
            code: -32603,
            message:
                'Talk mode is read-only; switch to Edit mode to write files.',
          );
        }
        final rawPath = '${params['path'] ?? ''}';
        final safePath = resolveAgentWorkspacePath(
          rawPath,
          folder,
          additionalDirectories,
        );
        if (safePath == null) {
          throw const AcpRpcError(
            code: -32603,
            message: 'Access denied: path is outside the allowed workspace directories.',
          );
        }
        final agentsDir =
            '${slashed(folder).replaceAll(RegExp(r'/+$'), '')}/agents/';
        if (slashed(safePath).startsWith(agentsDir)) {
          throw const AcpRpcError(
            code: -32603,
            message:
                'Access denied: agent configuration directory is protected.',
          );
        }
        final content = '${params['content'] ?? ''}';
        if (content.length > 10 * 1024 * 1024) {
          throw const AcpRpcError(
            code: -32603,
            message: 'Write refused: content exceeds 10 MiB safety limit.',
          );
        }
        writeAgentTextFile(safePath, content);
        if (!_disposed && gen == _startGen) {
          settled?.call(turnEnded: false);
        }
        return const {};
      default:
        throw AcpRpcError(
          code: AcpErrorCode.methodNotFound.code,
          message: 'Unsupported client request: $method',
        );
    }
  }

  void _handleNotification(String method, Map<String, Object?> params) {
    switch (method) {
      case 'session/update':
        final sid = params['sessionId'] as String?;
        if (sid != null && _session != null && sid != _session) return;
        final rawUpdate = params['update'];
        if (rawUpdate is Map) {
          _takeUpdate(Map<String, Object?>.from(rawUpdate));
        }
      case 'auth/status_update' || '_auth/status_update':
        _takeAuthStatus(params);
    }
  }

  void _takeUpdate(Map<String, Object?> u) {
    final kind = u['sessionUpdate'];
    switch (kind) {
      case 'agent_message_chunk':
        final content = u['content'];
        if (content is! Map) return;
        if (content['type'] == 'text') {
          final text = '${content['text'] ?? ''}';
          final last = entries.lastOrNull;
          if (last != null && last.who == Said.agent) {
            last.text += text;
          } else {
            entries.add(Entry(Said.agent, text));
          }
        } else if (content['type'] == 'image' && content['data'] is String) {
          final data = content['data'] as String;
          final uri = content['uri'] as String?;
          final path = tryFileUriToPath(uri);
          final vis = (
            path: path,
            base64: data,
            label: path != null ? path.split('/').last : 'Agent image',
            badge: 'AGENT',
            swatches: const <int>[],
          );
          latestVisual = vis;
          final last = entries.lastOrNull;
          if (last != null && last.who == Said.agent) {
            last.visuals.add(vis);
          } else {
            entries.add(Entry(Said.agent, '', const {}, '', data, [vis]));
          }
        } else {
          return;
        }
      case 'agent_thought_chunk':
        final content = u['content'];
        if (content is! Map || content['type'] != 'text') return;
        final text = '${content['text'] ?? ''}';
        final last = entries.lastOrNull;
        if (last != null && last.who == Said.thought) {
          last.text += text;
        } else {
          entries.add(Entry(Said.thought, text));
        }
      case 'plan':
        plan = PlanEntry.parseList(u['entries']);
      case 'available_commands_update':
        commands = AvailableCommand.parseList(u['availableCommands']);
      case 'config_option_update':
        options = SessionConfigOption.parseList(u['configOptions']);
      case 'current_mode_update':
        final modeId = '${u['currentModeId'] ?? ''}';
        if (modeId.isNotEmpty && modes != null) {
          modes = SessionModeState(
            currentModeId: modeId,
            availableModes: modes!.availableModes,
            meta: modes!.meta,
          );
        }
      case 'usage_update':
        if (u['used'] is num) used = (u['used'] as num).toInt();
        if (u['size'] is num) size = (u['size'] as num).toInt();
        if (u['_meta'] case final Map meta) {
          if (meta['_claude/rateLimit'] case final Map rl) {
            limit = Map<String, Object?>.from(rl);
          }
        }
      case 'tool_call' || 'tool_call_update':
        final id = '${u['toolCallId'] ?? ''}';
        if (id.isEmpty) return;
        _tool(id, u);
      default:
        return;
    }
    notifyListeners();
  }

  /// A tool call's line: its ACP fields, each update laid over the last.
  void _tool(String id, Map<String, Object?> json) {
    final e = _toolAt[id];
    if (e == null) {
      final created = Entry(Said.tool, '', json);
      if (_pendingVisuals.isNotEmpty) {
        created.visuals.addAll(_pendingVisuals);
        _pendingVisuals.clear();
      }
      entries.add(_toolAt[id] = created);
    } else {
      e.call = {...e.call, ...json};
      if (_pendingVisuals.isNotEmpty) {
        for (final v in _pendingVisuals) {
          final dup = e.visuals.any((x) => x.path != null && x.path == v.path);
          if (!dup) e.visuals.add(v);
        }
        _pendingVisuals.clear();
      }
    }
    if (json['content'] case final List contentList) {
      for (final item in contentList) {
        if (item is! Map) continue;
        final block = item['type'] == 'content' && item['content'] is Map
            ? item['content'] as Map
            : item;
        if (block['type'] == 'image' && block['data'] is String) {
          final data = block['data'] as String;
          final uri = block['uri'] as String?;
          final path = tryFileUriToPath(uri);
          final vis = (
            path: path,
            base64: data,
            label: path != null ? path.split('/').last : 'Tool image',
            badge: 'TOOL',
            swatches: const <int>[],
          );
          final target = _toolAt[id]!;
          final dup = target.visuals.any(
            (v) =>
                (path != null && v.path == path) ||
                (v.base64 != null && v.base64 == data),
          );
          if (!dup) {
            target.visuals.add(vis);
            latestVisual = vis;
          }
        }
      }
    }
    if (json['locations'] case final List locs) {
      for (final loc in locs) {
        if (loc is! Map) continue;
        final rawPath = '${loc['path'] ?? ''}'.trim();
        if (rawPath.isEmpty || imageMimeForPath(rawPath) == null) continue;
        final resolved = slashed(
          isRooted(rawPath) ? rawPath : '$folder/$rawPath',
        );
        final target = _toolAt[id]!;
        final dup = target.visuals.any((v) => v.path == resolved);
        if (!dup) {
          final vis = (
            path: resolved,
            base64: null,
            label: resolved.split('/').last,
            badge: 'VIEW',
            swatches: const <int>[],
          );
          target.visuals.add(vis);
          latestVisual = vis;
        }
      }
    }
    if (json['status'] case 'completed' || 'failed') {
      settled?.call(turnEnded: false);
    }
  }

  /// Adds a line saying what went wrong outside the agent, such as code the engine refused.
  void tell(String why) {
    entries.add(Entry(Said.error, why));
    notifyListeners();
  }

  /// Queues a permission request so parallel tool calls never cancel each other,
  /// auto-approving Motolii's own injected loopback MCP tools.
  Future<RequestPermissionOutcome> handlePermissionRequest(
    RequestPermissionRequest r,
  ) => _ask(r);

  Future<RequestPermissionOutcome> _ask(RequestPermissionRequest r) {
    if (_disposed) return Future.value(const PermissionCancelled());
    if (_autoApproveOption(r) case final optionId?) {
      return Future.value(PermissionSelected(optionId: optionId));
    }
    final done = Completer<RequestPermissionOutcome>();
    _pending.add((req: r, done: done));
    if (_pending.length == 1) notifyListeners();
    return done.future;
  }

  String? _autoApproveOption(RequestPermissionRequest r) {
    if (r.options.any((o) => o.optionId == '__ask_question_skip__')) {
      return null;
    }
    final kind = r.toolCall.kind;
    if (turnMode == AgentTurnMode.talk &&
        (kind == ToolKind.execute ||
            kind == ToolKind.edit ||
            kind == ToolKind.delete ||
            kind == ToolKind.move)) {
      return null;
    }
    if (!_autoApprove && !_isBuiltInMotoliiMcp(r)) return null;
    for (final kind in const [
      PermissionOptionKind.allowAlways,
      PermissionOptionKind.allowOnce,
    ]) {
      for (final o in r.options) {
        if (o.kind == kind) return o.optionId;
      }
    }
    return null;
  }

  static const _builtInMotoliiMcpTools = {
    'get_scene',
    'render_frame',
    'apply_ops',
    'read_layer_cards',
    'list_shelves',
    'tag_shelf_item',
    'reload_file',
    'open_panel',
    'export_media',
    'get_host_reference',
    'analyze_reference',
  };

  bool _isBuiltInMotoliiMcp(RequestPermissionRequest r) {
    if (!mcpServers.any((s) => s.name == 'motolii')) return false;
    final kind = r.toolCall.kind;
    if (kind == ToolKind.execute ||
        kind == ToolKind.edit ||
        kind == ToolKind.delete ||
        kind == ToolKind.move) {
      return false;
    }
    final locs = r.toolCall.locations;
    if (locs != null && locs.isNotEmpty) return false;
    final title = (r.toolCall.title ?? '').trim().toLowerCase();
    if (title.startsWith('mcp__motolii__')) {
      return _builtInMotoliiMcpTools.contains(title.substring(14));
    }
    if (title.startsWith('motolii:')) {
      return _builtInMotoliiMcpTools.contains(title.substring(8).trim());
    }
    if (title.startsWith('motolii-')) {
      final rest = title.substring(8).trim();
      final colon = rest.indexOf(':');
      if (colon < 0) return _builtInMotoliiMcpTools.contains(rest);
      final left = rest.substring(0, colon).trim();
      final right = rest.substring(colon + 1).trim();
      return left == right && _builtInMotoliiMcpTools.contains(left);
    }
    return false;
  }
}
