// Signing in to an agent in a terminal: a script that runs the agent's own command with the way's args and env, and
// writes its exit status to a file, which is read until it appears.
import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io';

import 'package:motolii/storage/io/host_platform.dart' show resolveProgramPath;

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
  // createTempSync uses mkdtemp (0700 on POSIX), preventing shared-/tmp symlink races and secret leaks.
  final dir = Directory.systemTemp.createTempSync('motolii-sign-in-');
  final rawStem = id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
  final stem = rawStem.isEmpty ? 'sign-in' : rawStem;
  final status = File('${dir.path}/$stem.status');
  final validEnvKey = RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$');
  final safeEnv = <String, String>{
    for (final e in env.entries)
      if (validEnvKey.hasMatch(e.key)) e.key: e.value,
  };
  try {
    final File script;
    final List<String> open;
    if (Platform.isWindows) {
      // PowerShell treats ASCII `'` and Unicode single-quote variants as string delimiters.
      String psQuote(String s) =>
          "'${s.replaceAll(RegExp(r'[\r\n]'), '').replaceAllMapped(RegExp("['\u2018\u2019\u201A\u201B]"), (m) => '${m[0]}${m[0]}')}'";
      final cmdArgs = words.skip(1).map(psQuote).join(', ');
      final psBody = [
        'Set-Location -LiteralPath ${psQuote(folder)}',
        for (final e in safeEnv.entries) '\$env:${e.key} = ${psQuote(e.value)}',
        if (words.isNotEmpty)
          '& ${psQuote(words.first)}${cmdArgs.isEmpty ? '' : ' @($cmdArgs)'}',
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
      final shell = Platform.environment['SHELL'] ?? '/bin/sh';
      script = File('${dir.path}/$stem.command')
        ..writeAsStringSync(
          [
            '#!/bin/sh',
            'cd ${q(folder)}',
            for (final e in safeEnv.entries) 'export ${e.key}=${q(e.value)}',
            // The login shell, so npx is found as when the agent was started.
            '${q(shell)} -lc ${q('exec ${words.map(q).join(' ')}')}',
            'echo \$? > ${q(status.path)}',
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
