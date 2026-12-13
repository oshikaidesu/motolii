// Embedded cross-platform PTY runner for ACP `terminal-auth` login flows via `flutter_pty2`.
import 'dart:async';
import 'dart:io';

import 'package:flutter_pty2/flutter_pty2.dart';

import 'package:motolii/storage/io/host_platform.dart'
    show posixFallbackPathDirs, resolveProgramPath;

final _validEnvKey = RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$');
final _controlChars = RegExp(r'[\r\n\x00]');
final _blockedPtyEnvKeys = <String>{
  'PATH',
  'ZDOTDIR',
  'BASH_ENV',
  'ENV',
  'IFS',
  'SHELL',
  'SHELLOPTS',
  'BASHOPTS',
  'PS4',
  'LD_PRELOAD',
  'LD_LIBRARY_PATH',
  'LD_AUDIT',
  'NODE_OPTIONS',
  'PYTHONSTARTUP',
  'PYTHONPATH',
  'RUBYOPT',
  'PERL5OPT',
  'CLASSPATH',
  'COMSPEC',
  'PATHEXT',
};

bool _isSafePtyEnvKey(String key) {
  if (!_validEnvKey.hasMatch(key)) return false;
  final upper = key.toUpperCase();
  if (_blockedPtyEnvKeys.contains(upper)) return false;
  if (upper.startsWith('DYLD_') || upper.startsWith('LD_')) return false;
  return true;
}

String _mergedPathEnv() {
  final current = Platform.environment['PATH'] ?? '';
  if (Platform.isWindows) return current;
  final parts = <String>[
    for (final p in current.split(':'))
      if (p.trim().isNotEmpty) p.trim(),
  ];
  final seen = parts.toSet();
  for (final extra in posixFallbackPathDirs()) {
    if (seen.add(extra)) parts.add(extra);
  }
  return parts.join(':');
}

/// Live handle to an embedded PTY process spawned for interactive ACP sign-in.
class AgentPtyHandle {
  AgentPtyHandle._(this._session)
    : output = _session.utf8Output().asBroadcastStream(),
      exitCode = _session.done.then(
        (exit) => switch (exit) {
          PtyExitCode(:final code) => code,
          PtySignalExit(:final signal) => 128 + signal,
        },
      );

  final PtySession _session;
  final Stream<String> output;
  final Future<int> exitCode;
  var _closed = false;

  void write(String text) {
    if (_closed || text.isEmpty) return;
    unawaited(_session.input.writeUtf8(text).catchError((_) {}));
  }

  void resize(int columns, int rows) {
    if (_closed || columns < 2 || rows < 2) return;
    try {
      _session.resize(PtySize(columns: columns, rows: rows));
    } catch (_) {}
  }

  void kill() {
    if (_closed) return;
    try {
      _session.kill();
    } catch (_) {}
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      _session.kill();
    } catch (_) {}
    try {
      await _session.close();
    } catch (_) {}
  }
}

/// Spawns [words] directly inside a native pseudo-terminal (no shell re-parsing)
/// with fallback PATH dirs merged so Finder-launched apps locate Homebrew/npm/user CLIs.
Future<AgentPtyHandle> spawnAgentPty({
  required List<String> words,
  required Map<String, String> env,
  required String folder,
  int columns = 80,
  int rows = 24,
}) async {
  if (words.isEmpty ||
      words.first.trim().isEmpty ||
      words.any(_controlChars.hasMatch) ||
      _controlChars.hasMatch(folder)) {
    throw ArgumentError('Invalid terminal sign-in command.');
  }
  final mergedPath = _mergedPathEnv();
  final resolved =
      resolveProgramPath(words.first, pathEnv: mergedPath) ?? words.first;
  final overrides = <String, String>{
    if (mergedPath.isNotEmpty) 'PATH': mergedPath,
    'TERM': 'xterm-256color',
    'COLORTERM': 'truecolor',
    for (final e in env.entries)
      if (_isSafePtyEnvKey(e.key) && !_controlChars.hasMatch(e.value))
        e.key: e.value,
  };
  // Strip parent launcher/SSH hints so CLI login flows detect the local desktop and open the OS browser.
  const strippedDesktopEnv = <String>{
    'SSH_CONNECTION',
    'SSH_CLIENT',
    'SSH_TTY',
    'NO_OPEN_BROWSER',
    'BROWSER',
  };
  final session = await Pty.spawn(
    PtySpawnOptions(
      executable: resolved,
      arguments: words.skip(1).toList(growable: false),
      workingDirectory: folder.isNotEmpty && Directory(folder).existsSync()
          ? folder
          : null,
      environment: PtyEnvironment.inherit(
        overrides: overrides,
        remove: strippedDesktopEnv,
      ),
      size: PtySize(columns: columns.clamp(20, 400), rows: rows.clamp(6, 200)),
    ),
  );
  return AgentPtyHandle._(session);
}
