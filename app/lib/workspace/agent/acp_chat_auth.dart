// ACP authentication lifecycle: auth/status_update, terminal & agent auth, env_var restart, and logout.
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

  /// Opens a terminal running the agent's CLI login command so the user can authenticate interactively,
  /// then retries the ACP session once the terminal exits.
  Future<void> signInWithTerminalFallback() {
    final words = terminalFallbackWords;
    if (words.isEmpty) return Future.value();
    return _runSignIn(
      terminalWay: SignInWay({
        'id': 'cli-login',
        'name': 'Open Terminal',
        'type': 'terminal',
        'command': words.first,
        'args': words.skip(1).toList(),
      }),
      closedMessage: 'The terminal window was closed or could not be opened.',
      exitMessage: (status) =>
          'Terminal sign-in exited with status $status. Try again or retry after signing in.',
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
      }
      notifyListeners();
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
      activeWay: way,
      authMethodId: way.id,
      retrySession: false,
    );
  }

  /// Shared sign-in lifecycle: guards `_signInGen`/`signingIn`, runs terminal or ACP auth,
  /// retries or opens the session, clears stale errors, and replays any deferred prompt.
  Future<void> _runSignIn({
    ClientConnection? client,
    SignInWay? terminalWay,
    SignInWay? activeWay,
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
    signingInWay = terminalWay ?? activeWay;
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
        _reportedUnauthenticated = false;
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
      signInWhy = e is RpcError ? _rpcErrorReason(e) : _cleanAuthReason('$e');
    } finally {
      if (!_disposed && signGen == _signInGen) {
        signingIn = false;
        signingInWay = null;
        notifyListeners();
      }
    }
  }

  /// Stops waiting for a sign-in in a terminal, as when its window was closed before it ended.
  void stopSignIn() {
    _signInGen++;
    signingIn = false;
    signingInWay = null;
    notifyListeners();
  }
}
