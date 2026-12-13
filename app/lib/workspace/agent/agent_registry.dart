// The agents that speak ACP, as the ACP registry lists them (github.com/agentclientprotocol/registry, Apache-2.0),
// the list Zed and JetBrains read. A copy is kept as agents/registry.json in the own folder, so the list opens offline.
// Each entry is started as the registry says: `npx <package>` or `uvx <package>` with its args and env, or a binary
// by its command name. The command runs in the login shell, so a Finder-opened app finds npx where a terminal does.
import 'dart:convert';

import 'package:acpd_io/acpd_io.dart' show AcpAgentConfig;

import 'package:motolii/storage/agent/agent_files.dart'
    show readCustomAgentsFile;
import 'package:motolii/storage/agent/agent_registry_file.dart';
import 'package:motolii/storage/io/host_platform.dart';

const _registry =
    'https://cdn.agentclientprotocol.com/registry/v1/latest/registry.json';

class AgentEntry {
  const AgentEntry(
    this.id,
    this.name,
    this.line,
    this.env, {
    this.description = '',
    this.method = '',
    this.installed = false,
    this.iconUrl = '',
  });
  final String id, name, description, method, iconUrl;

  /// True when a native binary for this agent is already present locally.
  final bool installed;

  /// The agent's command, word by word, and its env, as the registry gives them.
  final List<String> line;
  final Map<String, String> env;

  /// How the agent is started: directly on Windows (never `cmd /c` on untrusted args)
  /// or via the user's login shell on POSIX with single-quoted arguments and fallback PATH dirs.
  AcpAgentConfig get config {
    if (hostIsWindows) {
      return buildWindowsAgentConfig(line, env);
    }
    String q(String w) => "'${w.replaceAll("'", r"'\''")}'";
    final extraPath = posixFallbackPathDirs().join(':');
    final quoted = line.map(q).join(' ');
    final pathExport = extraPath.isEmpty
        ? ''
        : 'export PATH="\$PATH:${extraPath.replaceAll('"', r'\"')}"; ';
    return AcpAgentConfig(
      command: loginShell,
      args: ['-lc', '${pathExport}exec $quoted'],
      env: env,
    );
  }
}

final _unsafeWinBatchChars = RegExp(r'["%!&|^<>\r\n\x00]');
final _controlChars = RegExp(r'[\r\n\x00]');

/// Builds a Windows [AcpAgentConfig] without passing untrusted arguments through `cmd /c`.
/// Native executables run directly (`runInShell: false`); `.cmd`/`.bat` shims validate
/// arguments against shell metacharacters and pass them via PowerShell environment variables
/// (matching `open_in_host.dart`).
AcpAgentConfig buildWindowsAgentConfig(
  List<String> line,
  Map<String, String> env, {
  String? resolvedExecutable,
}) {
  if (line.isEmpty || line.first.trim().isEmpty) {
    throw ArgumentError('Agent command line cannot be empty.');
  }
  for (final word in line) {
    if (_controlChars.hasMatch(word)) {
      throw ArgumentError('Agent argument contains illegal control character.');
    }
  }
  final rawCmd = line.first;
  final args = line.skip(1).toList();
  final exe = resolvedExecutable ?? resolveProgramPath(rawCmd) ?? rawCmd;
  final lower = exe.toLowerCase();
  if (!lower.endsWith('.cmd') && !lower.endsWith('.bat')) {
    return AcpAgentConfig(command: exe, args: args, env: env);
  }
  if (_unsafeWinBatchChars.hasMatch(exe)) {
    throw ArgumentError('Unsafe batch executable path for Windows agent.');
  }
  for (final arg in args) {
    if (_unsafeWinBatchChars.hasMatch(arg)) {
      throw ArgumentError('Unsafe argument for Windows batch agent: $arg');
    }
  }
  final mergedEnv = <String, String>{
    ...env,
    'MOTOLII_AGENT_BIN': exe,
    for (var i = 0; i < args.length; i++)
      'MOTOLII_AGENT_ARG_$i': '"${args[i]}"',
  };
  final argExpr = [
    for (var i = 0; i < args.length; i++) '\$env:MOTOLII_AGENT_ARG_$i',
  ].join(', ');
  return AcpAgentConfig(
    command: 'powershell',
    args: [
      '-NoProfile',
      '-Command',
      '& \$env:MOTOLII_AGENT_BIN${argExpr.isEmpty ? '' : ' @($argExpr)'}',
    ],
    env: mergedEnv,
  );
}

/// Parses an ACP `registry.json` string into [AgentEntry] values, skipping any IDs in [excludeIds].
List<AgentEntry> parseAgentRegistryJson(
  String text, {
  Set<String> excludeIds = const {},
}) {
  try {
    final decoded = jsonDecode(text);
    if (decoded is! Map || decoded['agents'] is! List) return const [];
    final agents = decoded['agents'] as List;
    return [
      for (final a in agents)
        if (a is Map && a['distribution'] is Map)
          if (_command(a['distribution'] as Map)
              case (final line, final env, final method)
              when !excludeIds.contains('${a['id']}'))
            AgentEntry(
              '${a['id']}',
              '${a['name'] ?? a['id']}',
              line,
              env,
              description: '${a['description'] ?? ''}'.trim(),
              method: method,
              installed: method == 'binary' && hostHasProgram(line.first),
              iconUrl: a['icon'] is String ? (a['icon'] as String).trim() : '',
            ),
    ];
  } catch (_) {
    return const [];
  }
}

/// Every agent this machine can start: user-defined custom agents in
/// `<ownFolder>/agents/custom.json` first, followed by the ACP registry.
Future<List<AgentEntry>> agentRegistry(String ownFolder) async {
  final custom = customAgents(ownFolder);
  final seenIds = {for (final a in custom) a.id};
  final text = await registryText(_registry, '$ownFolder/agents/registry.json');
  if (text == null) return custom;
  return [...custom, ...parseAgentRegistryJson(text, excludeIds: seenIds)];
}

/// User-defined custom ACP agents from `<ownFolder>/agents/custom.json`.
List<AgentEntry> customAgents(String ownFolder) {
  final out = <AgentEntry>[];
  for (final raw in readCustomAgentsFile(ownFolder)) {
    final cmd = '${raw['command'] ?? ''}'.trim();
    if (cmd.isEmpty) continue;
    final line = [cmd, ..._words(raw['args'])];
    final env = <String, String>{
      if (raw['env'] is Map)
        for (final e in (raw['env'] as Map).entries) '${e.key}': '${e.value}',
    };
    final id = '${raw['id'] ?? cmd}'.trim();
    final name = '${raw['name'] ?? id}'.trim();
    out.add(
      AgentEntry(
        id,
        name,
        line,
        env,
        description: '${raw['description'] ?? 'Custom ACP agent'}'.trim(),
        method: 'custom',
        installed: true,
        iconUrl: raw['icon'] is String ? (raw['icon'] as String).trim() : '',
      ),
    );
  }
  return out;
}

(List<String>, Map<String, String>, String)? _command(Map d) {
  Map<String, String> envOf(Object? env) => {
    if (env is Map)
      for (final e in env.entries) '${e.key}': '${e.value}',
  };
  if (d case {'binary': final Map b} when b[_platform] is Map) {
    final p = b[_platform] as Map;
    final cmd = '${p['cmd'] ?? ''}'.split(RegExp(r'[/\\]')).last.trim();
    if (cmd.isNotEmpty) {
      final line = [cmd, ..._words(p['args'])];
      if (!line.any(_controlChars.hasMatch) && hostHasProgram(line.first)) {
        return (line, envOf(p['env']), 'binary');
      }
    }
  }
  final (List<String> line, Object? env, String method) = switch (d) {
    {'npx': final Map n}
        when n['package'] is String &&
            (n['package'] as String).trim().isNotEmpty &&
            !(n['package'] as String).trim().startsWith('-') =>
      (
        ['npx', '-y', (n['package'] as String).trim(), ..._words(n['args'])],
        n['env'],
        'npx',
      ),
    {'uvx': final Map u}
        when u['package'] is String &&
            (u['package'] as String).trim().isNotEmpty &&
            !(u['package'] as String).trim().startsWith('-') =>
      (
        ['uvx', (u['package'] as String).trim(), ..._words(u['args'])],
        u['env'],
        'uvx',
      ),
    {'binary': final Map b} when b[_platform] is Map => (
      [
        '${(b[_platform] as Map)['cmd'] ?? ''}'
            .split(RegExp(r'[/\\]'))
            .last
            .trim(),
        ..._words((b[_platform] as Map)['args']),
      ],
      (b[_platform] as Map)['env'],
      'binary',
    ),
    _ => (const <String>[], null, ''),
  };
  if (line.isEmpty || line.first.isEmpty || line.any(_controlChars.hasMatch)) {
    return null;
  }
  return (line, envOf(env), method);
}

List<String> _words(Object? args) => [
  if (args is List)
    for (final a in args) '$a',
];

/// The registry's name for this machine, as `darwin-aarch64`.
String get _platform {
  final arm = hostIsArm64;
  return '$hostOperatingSystem-${arm ? 'aarch64' : 'x86_64'}';
}
