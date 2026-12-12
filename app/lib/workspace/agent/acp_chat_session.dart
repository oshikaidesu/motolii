// One conversation with an agent that speaks the Agent Client Protocol (agentclientprotocol.com), as Zed's agent panel
// holds one. acpd_io starts the agent and acpd speaks the protocol (fluttercandies/acpd, Apache-2.0). A tool call is
// kept as the ACP JSON it came as (title, status, kind, content with diffs, locations); the pane reads those fields.
import 'dart:async';

import 'package:acpd/acpd.dart';
import 'package:acpd_io/acpd_io.dart';
import 'package:flutter/foundation.dart' show ChangeNotifier;

import 'package:motolii/storage/agent/agent_files.dart'
    show
        imageMimeForPath,
        readAgentTextFile,
        resolveAgentWorkspacePath,
        tryFileUriToPath,
        writeAgentTextFile;
import 'package:motolii/storage/io/host_platform.dart' show isRooted, slashed;
import 'package:motolii/workspace/agent/agent_sign_in.dart';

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
      // Drain any already-queued tool permissions that are now auto-approvable.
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

  /// Whether stage/preview images are sent as base64 image blocks to the LLM.
  /// Defaults to false so turns stay fast using deterministic spatial grids +
  /// HEX tokens; local PNG previews still render in the ACP panel.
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

  /// The ways to sign in the agent offered (ACP authMethods), shown while [needsSignIn]; [signInWhy] says what the
  /// agent or the last try said, [signInNotice] shows the latest sign-in confirmation, and [signingIn] is true while a way is under way.
  var ways = <SignInWay>[];
  var needsSignIn = false, signingIn = false;
  var signInWhy = '';
  String? signInNotice;
  var signInSuccessCount = 0;

  /// The folder the agent works in: the user's own folder, where the code a layer runs is kept.
  final String folder;

  final entries = <Entry>[];
  var starting = true, sending = false;

  /// Latest visual snapshot the agent actually observed (stage.png, 2x2 contact
  /// sheet, onion-skin trajectory, or analyzed reference image).
  EntryVisual? latestVisual;

  /// Visuals emitted by Motolii's MCP bridge before the matching ACP tool-call
  /// entry arrives; attached automatically as soon as the next tool entry opens.
  final _pendingVisuals = <EntryVisual>[];

  /// Records a visual observation emitted by Motolii's MCP bridge or prompt
  /// snapshot so the user sees what the agent sees in real time.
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

  /// The settings the agent offers for this session (ACP session config options: model, effort, mode…), as it
  /// declared them; each [choose] / [chooseBool] sends one back. Motolii keeps no list of its own.
  var options = <SessionConfigOption>[];

  /// Legacy session mode state when an agent declares `modes` outside `configOptions`.
  SessionModeState? modes;

  /// True when the agent exposed at least one session parameter or usage metric.
  bool get hasSettings =>
      options.isNotEmpty ||
      (modes != null && modes!.availableModes.isNotEmpty) ||
      (used != null && (size ?? 0) > 0);

  /// The session's context as the agent last told it (ACP usage_update): tokens in use and the window's size.
  int? used, size;

  /// What the agent said of its usage limit, as it sent it in usage_update's free-form _meta (Claude Agent:
  /// `_claude/rateLimit` with each window's utilization); empty when it said nothing.
  Map<String, Object?> limit = const {};

  /// What the agent asks leave for, and the answers it offers; null when it asks nothing.
  RequestPermissionRequest? get asked =>
      _pending.isEmpty ? null : _pending.first.req;

  AcpAgent? _agent;
  ClientConnection? _client;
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

  /// Starts the agent and opens a session in [folder]. Auth failures open the
  /// guided sign-in card instead of dumping raw errors.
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
    AcpAgent? localAgent;
    ClientConnection? localClient;
    void closeLocal() {
      final c = localClient;
      final a = localAgent;
      if (c != null) {
        if (identical(_client, c)) _client = null;
        unawaited(c.close().catchError((_) {}));
      }
      if (a != null) {
        if (identical(_agent, a)) _agent = null;
        unawaited(a.close().catchError((_) => 0));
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
      final agent = await AcpAgent.start(config);
      localAgent = agent;
      if (_disposed || gen != _startGen) {
        closeLocal();
        return;
      }
      final prevClient = _client;
      final prevAgent = _agent;
      _agent = agent;
      final client = localClient = _client =
          (ClientRole()
                ..handleNotification('session/update', (p, _) {
                  if (_disposed || gen != _startGen) return;
                  final n = SessionUpdateNotification.fromJson(p);
                  if (n.sessionId == _session || _session == null) {
                    _take(n.update);
                  }
                })
                ..handleRequest(RequestPermissionRequest.methodName, (
                  p,
                  _,
                ) async {
                  if (_disposed || gen != _startGen) {
                    return encodePermissionResponse(
                      const PermissionCancelled(),
                    );
                  }
                  return encodePermissionResponse(
                    await _ask(RequestPermissionRequest.fromJson(p)),
                  );
                })
                ..onReadTextFile((_, r, _) async {
                  if (_disposed || gen != _startGen) {
                    throw StateError('ACP session is no longer active.');
                  }
                  final safePath = resolveAgentWorkspacePath(
                    r.path,
                    folder,
                    additionalDirectories,
                  );
                  if (safePath == null) {
                    throw StateError(
                      'Access denied: path is outside the allowed workspace directories.',
                    );
                  }
                  return ReadTextFileResponse(
                    content: readAgentTextFile(
                      safePath,
                      line: r.line,
                      limit: r.limit,
                    ),
                  );
                })
                ..onWriteTextFile((_, r, _) async {
                  if (_disposed || gen != _startGen) {
                    throw StateError('ACP session is no longer active.');
                  }
                  if (turnMode == AgentTurnMode.talk) {
                    throw StateError(
                      'Talk mode is read-only; switch to Edit mode to write files.',
                    );
                  }
                  final safePath = resolveAgentWorkspacePath(
                    r.path,
                    folder,
                    additionalDirectories,
                  );
                  if (safePath == null) {
                    throw StateError(
                      'Access denied: path is outside the allowed workspace directories.',
                    );
                  }
                  writeAgentTextFile(safePath, r.content);
                  if (!_disposed && gen == _startGen) {
                    settled?.call(turnEnded: false);
                  }
                  return const WriteTextFileResponse();
                }))
              .connect(agent.transport);
      if (prevClient != null) unawaited(prevClient.close().catchError((_) {}));
      if (prevAgent != null) unawaited(prevAgent.close().catchError((_) => 0));
      // Sent as JSON so authMethods keep their type/args and Motolii advertises
      // full FS + terminal-auth capabilities to any ACP agent.
      final hello = const InitializeRequest(
        protocolVersion: ProtocolVersion.v1,
        clientInfo: Implementation(name: 'Motolii', version: '0'),
        clientCapabilities: ClientCapabilities(
          fs: FileSystemCapabilities(readTextFile: true, writeTextFile: true),
        ),
      ).toJson();
      final said = await client.connection.sendRequest(
        InitializeRequest.methodName,
        params: {
          ...hello,
          'clientCapabilities': {
            ...?hello['clientCapabilities'] as Map<String, Object?>?,
            'auth': {'terminal': line.isNotEmpty},
            '_meta': {'terminal-auth': line.isNotEmpty},
          },
        },
        mapResult: (r) => r is Map ? r : const {},
      );
      if (_disposed || gen != _startGen) {
        closeLocal();
        return;
      }
      if (said['agentCapabilities'] case final Map ac) {
        if (ac['promptCapabilities'] case final Map pc) {
          supportsImage = pc['image'] == true;
          supportsAudio = pc['audio'] == true;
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
      final tail = _agent?.stderrTail ?? '';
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
    }
    starting = true;
    sending = false;
    needsSignIn = false;
    signInWhy = '';
    signInNotice = null;
    ways = const [];
    _cancelAllPermissions(notify: false);
    _toolAt.clear();
    _pendingVisuals.clear();
    final oldClient = _client;
    final oldAgent = _agent;
    _session = null;
    _client = null;
    _agent = null;
    notifyListeners();
    try {
      await oldClient?.close();
    } catch (_) {}
    try {
      await oldAgent?.close();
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

  /// Dismisses the temporary sign-in confirmation banner.
  void clearSignInNotice() {
    if (signInNotice == null) return;
    signInNotice = null;
    notifyListeners();
  }

  /// Opens a terminal running the agent's CLI command so the user can authenticate interactively,
  /// then retries the ACP session once the terminal exits.
  Future<void> signInWithTerminalFallback() => line.isEmpty
      ? Future.value()
      : _runSignIn(
          terminalWay: SignInWay({
            'id': 'cli-login',
            'name': 'Terminal',
            'type': 'terminal',
          }),
          closedMessage:
              'The terminal window was closed or could not be opened.',
          exitMessage: (status) =>
              'Terminal sign-in exited with status $status. Try again or retry after signing in.',
        );

  static final _authFailurePattern = RegExp(
    r'(\b401\b|unauthoriz|unauthenticat|not authenticated|authentication|api[_\s-]?key|oauth|not logged in|logged out|sign[\s-]?in|login|credential|(?:invalid|expired|missing|revoked)\s+(?:access\s+|auth\s+|session\s+)?token)',
    caseSensitive: false,
  );

  static bool _looksLikeAuthFailure(String text) =>
      _authFailurePattern.hasMatch(text) ||
      text.contains('認証') ||
      text.contains('ログイン');

  static String _cleanAuthReason(String raw) {
    final lines = [
      for (final l in raw.split('\n'))
        if (l.trim().isNotEmpty) l.trim(),
    ];
    return lines.isEmpty ? 'Authentication is required.' : lines.first;
  }

  bool get ready => !starting && _session != null && !needsSignIn;

  /// Opens the session; an agent that wants sign-in first answers auth_required, and the pane offers its ways.
  Future<void> _open() async {
    final client = _client;
    if (client == null) return;
    try {
      final session = await client.client.newSession(
        NewSessionRequest(
          cwd: folder,
          additionalDirectories: additionalDirectories,
          mcpServers: mcpServers,
        ),
      );
      if (_disposed || !identical(_client, client)) return;
      _session = session.sessionId;
      options = session.configOptions;
      modes = session.modes;
      needsSignIn = false;
      signInWhy = '';
      entries.removeWhere((e) => e.who == Said.error);
    } on RpcError catch (e) {
      if (_disposed || !identical(_client, client)) return;
      if (e.code != ErrorCode.authRequired.code &&
          !_looksLikeAuthFailure(e.message)) {
        rethrow;
      }
      needsSignIn = true;
      signInNotice = null;
      signInWhy = _cleanAuthReason(e.message);
    }
  }

  /// Signs in by [way], then restarts or opens the session so fresh credentials take effect.
  Future<void> signIn(SignInWay way, {Map<String, String>? envValues}) {
    if (way.envVars.isNotEmpty && envValues != null && envValues.isNotEmpty) {
      return _runSignIn(extraEnv: envValues);
    }
    final client = _client;
    if (client == null || way.terminal) {
      // Terminal sign-in writes credentials outside the running agent process, so always restart the session.
      return way.terminal ? _runSignIn(terminalWay: way) : Future.value();
    }
    return _runSignIn(
      client: client,
      authMethodId: way.id,
      retrySession: false,
    );
  }

  /// Shared sign-in lifecycle: guards `_signInGen`/`signingIn`, runs terminal or ACP auth,
  /// retries or opens the session, clears stale errors, and replays any deferred prompt.
  Future<void> _runSignIn({
    ClientConnection? client,
    SignInWay? terminalWay,
    String? authMethodId,
    Map<String, String>? extraEnv,
    bool retrySession = true,
    String closedMessage = 'The sign-in window was closed or did not open.',
    String Function(int status)? exitMessage,
  }) async {
    if (_disposed || signingIn) return;
    final signGen = ++_signInGen;
    bool stale() =>
        _disposed ||
        signGen != _signInGen ||
        (client != null && !identical(_client, client));

    signingIn = true;
    signInWhy = '';
    signInNotice = null;
    notifyListeners();
    try {
      if (terminalWay != null) {
        final status = await signInInTerminal(
          line,
          env,
          terminalWay,
          folder,
          () => signingIn && !_disposed && signGen == _signInGen,
        );
        if (stale()) return;
        if (status != 0) {
          signInWhy = status == null
              ? closedMessage
              : (exitMessage?.call(status) ??
                    'Sign-in ended without signing in (exit status $status).');
          return;
        }
      } else if (authMethodId != null && client != null) {
        await client.client.authenticate(
          AuthenticateRequest(methodId: authMethodId),
        );
        if (stale()) return;
      }
      if (retrySession) {
        await _retryInternal(extraEnv: extraEnv ?? const {}, fromSignIn: true);
      } else if (_session == null) {
        await _open();
      } else {
        needsSignIn = false;
        signInWhy = '';
        entries.removeWhere((e) => e.who == Said.error);
      }
      if (stale()) return;
      if (!needsSignIn && _session != null) {
        signInWhy = '';
        entries.removeWhere((e) => e.who == Said.error);
        signInSuccessCount++;
        signInNotice = 'Signed in to $agentName';
        final again = _again;
        if (again != null) {
          _again = null;
          unawaited(again());
        }
      }
    } catch (e) {
      if (stale()) return;
      signInNotice = null;
      signInWhy = _cleanAuthReason(e is RpcError ? e.message : '$e');
    } finally {
      if (!_disposed && signGen == _signInGen) {
        signingIn = false;
        notifyListeners();
      }
    }
  }

  /// Stops waiting for a sign-in in a terminal, as when its window was closed before it ended.
  void stopSignIn() {
    _signInGen++;
    signingIn = false;
    notifyListeners();
  }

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

  /// A request the agent refused for want of sign-in, sent again once signed in.
  Future<void> Function()? _again;

  Future<void> _prompt(String text, List<ContentBlock> more) async {
    final client = _client, session = _session;
    if (client == null || session == null) return;
    sending = true;
    notifyListeners();
    List<ContentBlock> buildBlocks({required bool allowImages}) => [
      TextContentBlock(text: text),
      for (final b in more)
        if (allowImages || b is! ImageContent) b,
    ];
    final hadImages = _sendImages && more.any((b) => b is ImageContent);
    try {
      await client.client.prompt(
        PromptRequest(
          sessionId: session,
          prompt: buildBlocks(allowImages: _sendImages),
        ),
      );
      if (_disposed || !identical(_client, client)) return;
    } on RpcError catch (e) {
      if (_disposed || !identical(_client, client)) return;
      // Not signed in, or the sign-in ran out: the pane offers the ways, and the request goes again after.
      if (e.code == ErrorCode.authRequired.code ||
          _looksLikeAuthFailure(e.message)) {
        needsSignIn = true;
        signInNotice = null;
        signInWhy = _cleanAuthReason(e.message);
        _again = () => _prompt(text, more);
      } else if (hadImages) {
        // Text-only models behind an image-capable ACP proxy reject image blocks
        // (often with a generic -32603); auto-fallback to text-only and retry once.
        sendImages = false;
        try {
          await client.client.prompt(
            PromptRequest(
              sessionId: session,
              prompt: buildBlocks(allowImages: false),
            ),
          );
          if (_disposed || !identical(_client, client)) return;
        } on RpcError catch (e2) {
          if (_disposed || !identical(_client, client)) return;
          if (e2.code == ErrorCode.authRequired.code ||
              _looksLikeAuthFailure(e2.message)) {
            needsSignIn = true;
            signInNotice = null;
            signInWhy = _cleanAuthReason(e2.message);
            _again = () => _prompt(text, more);
          } else {
            entries.add(Entry(Said.error, e2.message));
          }
        } catch (e2) {
          if (_disposed || !identical(_client, client)) return;
          entries.add(Entry(Said.error, '$e2'));
        }
      } else {
        entries.add(Entry(Said.error, e.message));
      }
    } catch (e) {
      if (_disposed || !identical(_client, client)) return;
      if (_looksLikeAuthFailure('$e')) {
        needsSignIn = true;
        signInNotice = null;
        signInWhy = _cleanAuthReason('$e');
        _again = () => _prompt(text, more);
      } else {
        entries.add(Entry(Said.error, '$e'));
      }
    }
    if (_disposed || !identical(_client, client)) return;
    try {
      settled?.call(turnEnded: true);
    } finally {
      if (!_disposed && identical(_client, client)) {
        sending = false;
        notifyListeners();
      }
    }
  }

  /// Sets the agent's select setting [id] to [value]; the agent answers with all its settings as they now are.
  Future<void> choose(String id, String value) async {
    final client = _client, session = _session;
    if (client == null || session == null) return;
    try {
      final res = await client.client.setSessionConfigOption(
        SetValueIdConfigOption(sessionId: session, configId: id, value: value),
      );
      if (_disposed || !identical(_client, client)) return;
      options = res.configOptions;
    } catch (e) {
      if (_disposed || !identical(_client, client)) return;
      entries.add(Entry(Said.error, '$e'));
    }
    notifyListeners();
  }

  /// Sets the agent's boolean setting [id] to [value]; the agent answers with all its settings as they now are.
  Future<void> chooseBool(String id, bool value) async {
    final client = _client, session = _session;
    if (client == null || session == null) return;
    try {
      final res = await client.client.setSessionConfigOption(
        SetBooleanConfigOption(sessionId: session, configId: id, value: value),
      );
      if (_disposed || !identical(_client, client)) return;
      options = res.configOptions;
    } catch (e) {
      if (_disposed || !identical(_client, client)) return;
      entries.add(Entry(Said.error, '$e'));
    }
    notifyListeners();
  }

  /// Sets the legacy ACP session mode when declared outside `configOptions`.
  Future<void> chooseMode(String modeId) async {
    final client = _client, session = _session;
    if (client == null || session == null) return;
    try {
      await client.client.setSessionMode(
        SetSessionModeRequest(sessionId: session, modeId: modeId),
      );
      if (_disposed || !identical(_client, client)) return;
      if (modes case final cur?) {
        modes = SessionModeState(
          currentModeId: modeId,
          availableModes: cur.availableModes,
          meta: cur.meta,
        );
      }
    } catch (e) {
      if (_disposed || !identical(_client, client)) return;
      entries.add(Entry(Said.error, '$e'));
    }
    notifyListeners();
  }

  void stop() {
    if (_session case final s?) _client?.client.cancel(s);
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
    final c = _client;
    final a = _agent;
    _client = null;
    _agent = null;
    if (c != null) unawaited(c.close().catchError((_) {}));
    if (a != null) unawaited(a.close().catchError((_) => 0));
    super.dispose();
  }

  void _take(SessionUpdate u) {
    switch (u) {
      case AgentMessageChunk(
        chunk: ContentChunk(content: TextContentBlock(:final text)),
      ):
        final last = entries.lastOrNull;
        if (last != null && last.who == Said.agent) {
          last.text += text;
        } else {
          entries.add(Entry(Said.agent, text));
        }
      case AgentMessageChunk(
        chunk: ContentChunk(content: ImageContent(:final data, :final uri)),
      ):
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
      case AgentThoughtChunk(
        chunk: ContentChunk(content: TextContentBlock(:final text)),
      ):
        final last = entries.lastOrNull;
        if (last != null && last.who == Said.thought) {
          last.text += text;
        } else {
          entries.add(Entry(Said.thought, text));
        }
      case PlanUpdate(plan: final p):
        plan = p.entries;
      case AvailableCommandsSessionUpdate(update: final up):
        commands = up.availableCommands;
      case ConfigOptionSessionUpdate(:final configOptions):
        options = configOptions;
      case CurrentModeSessionUpdate(:final currentModeId):
        if (modes case final cur?) {
          modes = SessionModeState(
            currentModeId: currentModeId,
            availableModes: cur.availableModes,
            meta: cur.meta,
          );
        }
      case UsageSessionUpdate(used: final u, size: final z, :final meta):
        used = u ?? used;
        size = z ?? size;
        if (meta['_claude/rateLimit'] case final Map<String, Object?> l) {
          limit = l;
        }
      case ToolCallUpdateSession(:final toolCall):
        _tool(toolCall.toolCallId, toolCall.toJson());
      case ToolCallStatusUpdate(:final update):
        _tool(update.toolCallId, update.toJson());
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
    // Also surface any image content blocks embedded directly in ACP tool output.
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
    // Never auto-answer interactive multiple-choice user questions (e.g. Cursor AskQuestion).
    if (r.options.any((o) => o.optionId == '__ask_question_skip__')) {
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

/// Encodes `session/request_permission` results per the ACP spec (nested `outcome`).
/// acpd 1.0.0's `RequestPermissionResponse.toJson()` flattens `outcome`, which agents reject as "Unknown response".
Map<String, Object?> encodePermissionResponse(
  RequestPermissionOutcome outcome,
) => {'outcome': outcome.toJson()};
