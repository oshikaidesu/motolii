// Signing in to an agent in a terminal: a script that runs the agent's own command with the way's args and env, and
// writes its exit status to a file, which is read until it appears.
import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io';

import 'package:motolii/storage/io/host_platform.dart'
    show posixFallbackPathDirs, resolveProgramPath;

List<String> _linuxTerminalCommand(String scriptPath) {
  const candidates = <(String, List<String>)>[
    ('x-terminal-emulator', ['-e']),
    ('gnome-terminal', ['--']),
    ('konsole', ['-e']),
    ('xfce4-terminal', ['-x']),
    ('alacritty', ['-e']),
    ('kitty', ['-e']),
    ('xterm', ['-e']),
  ];
  for (final (bin, args) in candidates) {
    if (resolveProgramPath(bin) case final full?) {
      return [full, ...args, scriptPath];
    }
  }
  return const [];
}

final _validEnvKey = RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$');
final _blockedSignInEnvKeys = <String>{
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
final _controlChars = RegExp(r'[\r\n\x00]');

bool _isSafeSignInEnvKey(String key) {
  if (!_validEnvKey.hasMatch(key)) return false;
  final upper = key.toUpperCase();
  if (_blockedSignInEnvKeys.contains(upper)) return false;
  if (upper.startsWith('DYLD_') || upper.startsWith('LD_')) return false;
  return true;
}

String _safePosixShell() {
  final raw = (Platform.environment['SHELL'] ?? '').trim();
  if (raw.isNotEmpty && !_controlChars.hasMatch(raw)) {
    final base = raw.split('/').last;
    if (const {'zsh', 'bash', 'sh', 'dash', 'ksh'}.contains(base) &&
        File(raw).existsSync()) {
      return raw;
    }
  }
  return '/bin/sh';
}

/// Runs [words] (the agent's command and the way's args), with [env] set, in [folder], in the system's terminal, and
/// gives its exit status once it ends: null if the terminal could not be opened, or once [waiting] says no one waits
/// any more (the window was closed before it ended).
Future<int?> runSignInScript({
  required String id,
  required List<String> words,
  required Map<String, String> env,
  required String folder,
  required bool Function() waiting,
}) async {
  if (words.isEmpty ||
      words.first.trim().isEmpty ||
      words.any(_controlChars.hasMatch) ||
      _controlChars.hasMatch(folder)) {
    return null;
  }
  // createTempSync uses mkdtemp (0700 on POSIX), preventing shared-/tmp symlink races and secret leaks.
  final dir = Directory.systemTemp.createTempSync('motolii-sign-in-');
  final rawStem = id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
  final stem = rawStem.isEmpty ? 'sign-in' : rawStem;
  final status = File('${dir.path}/$stem.status');
  final safeEnv = <String, String>{
    for (final e in env.entries)
      if (_isSafeSignInEnvKey(e.key) && !_controlChars.hasMatch(e.value))
        e.key: e.value,
  };
  try {
    final File script;
    final List<String> open;
    if (Platform.isWindows) {
      // PowerShell treats ASCII `'` and Unicode single-quote variants as string delimiters.
      String psQuote(String s) =>
          "'${s.replaceAll(_controlChars, '').replaceAllMapped(RegExp("['\u2018\u2019\u201A\u201B]"), (m) => '${m[0]}${m[0]}')}'";
      final cmdArgs = words.skip(1).map(psQuote).join(', ');
      final psBody = [
        'Set-Location -LiteralPath ${psQuote(folder)}',
        for (final e in safeEnv.entries) '\$env:${e.key} = ${psQuote(e.value)}',
        '\$__args = @($cmdArgs)',
        '& ${psQuote(words.first)} @__args',
        '\$code = if (\$null -eq \$LASTEXITCODE) { if (\$?) { 0 } else { 1 } } else { \$LASTEXITCODE }',
        'Set-Content -LiteralPath ${psQuote(status.path)} -Value "\$code" -NoNewline',
      ].join('\r\n');
      // Write UTF-8 with BOM so Windows PowerShell 5.1 does not misread non-ASCII paths as ANSI.
      script = File('${dir.path}/$stem.ps1')
        ..writeAsBytesSync(<int>[0xEF, 0xBB, 0xBF, ...utf8.encode(psBody)]);
      // Quote $env:MOTOLII_SCRIPT explicitly because Start-Process -ArgumentList joins elements without quoting spaces.
      open = [
        'powershell',
        '-NoProfile',
        '-Command',
        r'''$f = '"' + ($env:MOTOLII_SCRIPT -replace '"', '\"') + '"'; Start-Process -FilePath powershell -ArgumentList @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $f)''',
      ];
    } else {
      String q(String w) => "'${w.replaceAll("'", r"'\''")}'";
      final shell = _safePosixShell();
      final extraPath = posixFallbackPathDirs().join(':');
      final quotedWords = words.map(q).join(' ');
      script = File('${dir.path}/$stem.command')
        ..writeAsStringSync(
          [
            '#!/bin/sh',
            'STATUS=${q(status.path)}',
            'trap \'rc=\$?; [ -s "\$STATUS" ] || echo "\${rc:-1}" > "\$STATUS"\' EXIT HUP INT TERM',
            'cd ${q(folder)}',
            for (final e in safeEnv.entries) 'export ${e.key}=${q(e.value)}',
            // Pass fallback PATH and argv positionally to a verified POSIX login shell so words are never re-parsed.
            '${q(shell)} -lc \'[ -n "\$1" ] && export PATH="\$PATH:\$1"; shift; exec -- "\$@"\' -- ${q(extraPath)} $quotedWords',
            'echo \$? > "\$STATUS"',
          ].join('\n'),
        );
      await Process.run('chmod', ['700', script.path]);
      if (Platform.isMacOS) {
        open = ['open', '-a', 'Terminal', script.path];
      } else {
        open = _linuxTerminalCommand(script.path);
        if (open.isEmpty) return null;
      }
    }
    try {
      final r = await Process.run(
        open.first,
        open.skip(1).toList(),
        environment: Platform.isWindows
            ? {'MOTOLII_SCRIPT': script.path}
            : null,
      );
      if (r.exitCode != 0) return null;
    } catch (_) {
      return null;
    }
    while (!status.existsSync() || status.readAsStringSync().trim().isEmpty) {
      if (!waiting()) return null;
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    return int.tryParse(status.readAsStringSync().trim()) ?? 1;
  } finally {
    try {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    } catch (_) {}
  }
}
