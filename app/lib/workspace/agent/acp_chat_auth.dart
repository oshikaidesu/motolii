// ACP authentication lifecycle: auth/status_update, embedded PTY terminal-auth, agent OAuth, env_var restart, and logout.
part of 'acp_chat_session.dart';

final _authFailurePattern = RegExp(
  r'(\b401\b|unauthoriz|unauthenticat|not authenticated|authentication|api[_\s-]?key|oauth|not logged in|logged out|sign[\s-]?in|login|credential|(?:invalid|expired|missing|revoked)\s+(?:access\s+|auth\s+|session\s+)?token)',
  caseSensitive: false,
);

bool _looksLikeAuthFailure(String text) =>
    _authFailurePattern.hasMatch(text) ||
    text.contains('認証') ||
    text.contains('ログイン');

String _cleanAuthReason(String raw) {
  final lines = [
    for (final l in raw.split('\n'))
      if (l.trim().isNotEmpty) l.trim(),
  ];
  return lines.isEmpty ? 'Authentication is required.' : lines.first;
}

String _rpcErrorReason(RpcError e) {
  if (e.data case final Map data) {
    if (data['message'] case final String msg when msg.trim().isNotEmpty) {
      return _cleanAuthReason(msg);
    }
  }
  return _cleanAuthReason(e.message);
}

extension AcpChatAuth on AcpChatSession {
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
      if (!_reportedUnauthenticated) {
        needsSignIn = false;
        signInWhy = '';
        signInUrl = null;
      }
      entries.removeWhere((e) => e.who == Said.error);
    } on RpcError catch (e) {
      if (_disposed || !identical(_client, client)) return;
      final reason = _rpcErrorReason(e);
      if (e.code != ErrorCode.authRequired.code &&
          !_looksLikeAuthFailure(reason)) {
        rethrow;
      }
      needsSignIn = true;
      signInNotice = null;
      signInWhy = reason;
      signInUrl = extractSignInUrl(reason);
    }
  }

  /// Dismisses the temporary sign-in confirmation banner.
  void clearSignInNotice() {
    if (signInNotice == null) return;
    signInNotice = null;
    notifyListeners();
  }

  /// Best-effort CLI login command when an agent does not advertise a `terminal`
  /// authMethod (e.g., `cursor-agent acp` -> `cursor-agent login`).
  List<String> get terminalFallbackWords {
    if (line.isEmpty) return const [];
    final stripped = [
      for (final w in line)
        if (w != 'acp' && w != '--acp') w,
    ];
    if (stripped.isEmpty) return line;
    final bin = stripped.first.split(RegExp(r'[/\\]')).last.toLowerCase();
    if (bin == 'npx' || bin == 'uvx') return stripped;
    if (stripped.length < line.length) return [...stripped, 'login'];
    return stripped;
  }

  /// Starts an embedded PTY login session running the agent's CLI login command,
  /// then retries the ACP session once it exits with status 0.
  Future<void> signInWithTerminalFallback() {
    final words = terminalFallbackWords;
    if (words.isEmpty) return Future.value();
    return _startEmbeddedTerminalAuth(
      SignInWay({
        'id': 'cli-login',
        'name': 'Open Terminal',
        'type': 'terminal',
        'command': words.first,
        'args': words.skip(1).toList(),
      }),
    );
  }

  /// Signs out via ACP `logout` when advertised in `agentCapabilities.auth.logout`,
  /// then resets into the sign-in flow.
  Future<void> signOut() async {
    final client = _client;
    if (_disposed ||
        signingIn ||
        starting ||
        client == null ||
        !supportsLogout) {
      return;
    }
    try {
      await client.client.logout();
    } catch (_) {}
    if (_disposed) return;
    authStatusLabel = '';
    signInNotice = null;
    await retry();
  }

  void _takeAuthStatus(Map<String, Object?> params) {
    final state = params['state'];
    final nested = params['authStatus'];
    bool? authed;
    String? label;
    if (state is String) {
      if (state == 'unauthenticated') authed = false;
      if (state == 'authenticated') authed = true;
    }
    if (params['label'] is String) {
      label = (params['label'] as String).trim();
    }
    if (nested is Map) {
      final kind = nested['kind'];
      if (kind is String) {
        authed = kind != 'none' && kind != 'unauthenticated';
      }
      if (nested['label'] is String &&
          (nested['label'] as String).trim().isNotEmpty) {
        label = (nested['label'] as String).trim();
      }
    }
    if (label != null && label.isNotEmpty) {
      authStatusLabel = label;
    }
    if (authed == false) {
      _reportedUnauthenticated = true;
      needsSignIn = true;
      signInNotice = null;
      if (signInWhy.isEmpty && label != null && label.isNotEmpty) {
        signInWhy = label;
      }
      notifyListeners();
    } else if (authed == true) {
      _reportedUnauthenticated = false;
      if (needsSignIn) {
        needsSignIn = false;
        signInWhy = '';
        signInUrl = null;
      }
      notifyListeners();
    }
  }

  /// Signs in by [way]: terminal ways open an embedded PTY inside the ACP panel;
  /// `env_var` ways restart the process with session-only env; other ways run ACP `authenticate`.
  Future<void> signIn(SignInWay way, {Map<String, String>? envValues}) {
    if (way.envVars.isNotEmpty && envValues != null && envValues.isNotEmpty) {
      return _runSignIn(extraEnv: envValues);
    }
    if (way.terminal) {
      return _startEmbeddedTerminalAuth(way);
    }
    final client = _client;
    if (client == null) return Future.value();
    return _runSignIn(
      client: client,
      activeWay: way,
      authMethodId: way.id,
      retrySession: false,
    );
  }

  Future<void> _startEmbeddedTerminalAuth(SignInWay way) async {
    if (_disposed || signingIn) return;
    final words = way.resolvedTerminalWords(line);
    if (words.isEmpty) {
      signInWhy = 'No terminal command available for ${way.name}.';
      notifyListeners();
      return;
    }
    final gen = ++_signInGen;
    signingIn = true;
    signingInWay = way;
    signInWhy = '';
    signInUrl = null;
    signInNotice = null;
    activeTerminalAuth = (
      way: way,
      words: words,
      env: {...env, ...way.env},
      gen: gen,
    );
    notifyListeners();
  }

  /// Called by [AgentLoginTerminal] when the embedded PTY exits.
  Future<void> finishTerminalSignIn(
    int gen,
    int exitCode, {
    String? detectedUrl,
  }) async {
    if (_disposed || gen != _signInGen) return;
    if (exitCode != 0) {
      activeTerminalAuth = null;
      signingIn = false;
      signingInWay = null;
      signInUrl = detectedUrl;
      signInWhy = exitCode < 0
          ? 'Could not start the login terminal. Try copying the command or retry.'
          : 'Terminal sign-in exited with status $exitCode. Try again or retry after signing in.';
      notifyListeners();
      return;
    }
    activeTerminalAuth = null;
    notifyListeners();
    try {
      await _retryInternal(fromSignIn: true);
      if (_disposed || gen != _signInGen) return;
      if (!needsSignIn && _session != null) {
        signInWhy = '';
        signInUrl = null;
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
      if (_disposed || gen != _signInGen) return;
      signInNotice = null;
      signInWhy = e is RpcError ? _rpcErrorReason(e) : _cleanAuthReason('$e');
      signInUrl = extractSignInUrl(signInWhy);
    } finally {
      if (!_disposed && gen == _signInGen) {
        signingIn = false;
        signingInWay = null;
        notifyListeners();
      }
    }
  }

  /// Shared sign-in lifecycle for ACP `authenticate` and `env_var` session restart.
  Future<void> _runSignIn({
    ClientConnection? client,
    SignInWay? activeWay,
    String? authMethodId,
    Map<String, String>? extraEnv,
    bool retrySession = true,
  }) async {
    if (_disposed || signingIn) return;
    final signGen = ++_signInGen;
    bool stale() =>
        _disposed ||
        signGen != _signInGen ||
        (client != null && !identical(_client, client));

    signingIn = true;
    signingInWay = activeWay;
    activeTerminalAuth = null;
    signInWhy = '';
    signInUrl = null;
    signInNotice = null;
    notifyListeners();
    try {
      if (authMethodId != null && client != null) {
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
        _reportedUnauthenticated = false;
        needsSignIn = false;
        signInWhy = '';
        signInUrl = null;
        entries.removeWhere((e) => e.who == Said.error);
      }
      if (stale()) return;
      if (!needsSignIn && _session != null) {
        signInWhy = '';
        signInUrl = null;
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
      signInWhy = e is RpcError ? _rpcErrorReason(e) : _cleanAuthReason('$e');
      signInUrl = extractSignInUrl(signInWhy);
      if (signInUrl != null &&
          signInWhy.toLowerCase().contains('failed to open browser')) {
        unawaited(openInHost(signInUrl!).then((_) {}, onError: (_) {}));
      }
    } finally {
      if (!_disposed && signGen == _signInGen) {
        signingIn = false;
        signingInWay = null;
        notifyListeners();
      }
    }
  }

  /// Stops waiting for sign-in and closes any active embedded PTY terminal.
  void stopSignIn() {
    _signInGen++;
    activeTerminalAuth = null;
    signingIn = false;
    signingInWay = null;
    notifyListeners();
  }
}
