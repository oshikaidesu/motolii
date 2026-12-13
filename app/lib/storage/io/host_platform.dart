// What the host is: its system, its processor, its login shell and its environment. Panels import this instead of
// dart:io and dart:ffi.
import 'dart:ffi' show Abi;
import 'dart:io';

bool get hostIsWindows => Platform.isWindows;

bool get hostIsMacOS => Platform.isMacOS;

bool get hostIsLinux => Platform.isLinux;

/// The system's name, as a registry spells it: `darwin` on macOS, else Dart's own name.
String get hostOperatingSystem =>
    Platform.isMacOS ? 'darwin' : Platform.operatingSystem;

/// Whether the processor is arm64.
bool get hostIsArm64 => '${Abi.current()}'.contains('arm64');

/// The login shell, or /bin/sh when the launch has none.
String get loginShell => Platform.environment['SHELL'] ?? '/bin/sh';

/// The user's home folder, from the launch's environment: HOME, or USERPROFILE on Windows, where HOME is usually not
/// set. With forward slashes ([slashed]).
String? get homeFolder {
  final home =
      Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'];
  return home == null || home.isEmpty ? null : slashed(home);
}

/// Non-null home folder fallback (falls back to system temp when HOME/USERPROFILE is unset).
String get userHomeFolder => homeFolder ?? slashed(Directory.systemTemp.path);

/// OS-appropriate per-user cache folder for Motolii (forward-slashed).
String get userCacheFolder {
  if (Platform.isMacOS) return '$userHomeFolder/Library/Caches/Motolii';
  if (Platform.isWindows) {
    final local =
        Platform.environment['LOCALAPPDATA'] ?? Platform.environment['APPDATA'];
    final base = (local != null && local.isNotEmpty)
        ? slashed(local)
        : userHomeFolder;
    return '$base/Motolii/Cache';
  }
  final xdg = Platform.environment['XDG_CACHE_HOME'];
  final base = (xdg != null && xdg.isNotEmpty)
      ? slashed(xdg)
      : '$userHomeFolder/.cache';
  return '$base/motolii';
}

/// [path] with forward slashes, as the engine writes every path (generic_string) and as Windows takes them too. Paths
/// the system gives (environment variables, the temp folder, a folder's listing) come through this, so the rest of the
/// app can cut and join paths at '/' on either system.
String slashed(String path) =>
    Platform.isWindows ? path.replaceAll(r'\', '/') : path;

/// Whether [path] starts at the root of a disk: /… on the Mac, C:/… or C:\… on Windows.
bool isRooted(String path) =>
    path.startsWith('/') ||
    (Platform.isWindows && RegExp(r'^[A-Za-z]:[/\\]').hasMatch(path));

/// The folders Windows keeps fonts in: the system's, and the user's own. None elsewhere.
List<String> get windowsFontFolders => Platform.isWindows
    ? [
        if (Platform.environment['WINDIR'] case final windir?
            when windir.isNotEmpty)
          slashed('$windir/Fonts'),
        if (Platform.environment['LOCALAPPDATA'] case final local?
            when local.isNotEmpty)
          slashed('$local/Microsoft/Windows/Fonts'),
      ]
    : const [];

/// Standard OS system and per-user font directories (forward-slashed).
List<String> get systemFontFolders {
  final home = homeFolder;
  if (Platform.isWindows) {
    return windowsFontFolders.isNotEmpty
        ? windowsFontFolders
        : const ['C:/Windows/Fonts'];
  }
  if (Platform.isLinux) {
    return [
      '/usr/share/fonts',
      '/usr/local/share/fonts',
      if (home != null) ...['$home/.local/share/fonts', '$home/.fonts'],
    ];
  }
  return [
    '/System/Library/Fonts',
    '/System/Library/Fonts/Supplemental',
    '/Library/Fonts',
    if (home != null) '$home/Library/Fonts',
  ];
}

/// The system's temporary folder.
String get tempFolder => Directory.systemTemp.path;

/// Common user/Homebrew tool directories on POSIX that may be absent from Finder's minimal PATH.
List<String> posixFallbackPathDirs({String? home}) {
  if (Platform.isWindows) return const <String>[];
  final h = home ?? homeFolder;
  return <String>[
    '/opt/homebrew/bin',
    '/opt/homebrew/sbin',
    '/usr/local/bin',
    if (h != null && h.isNotEmpty) ...[
      '$h/.local/bin',
      '$h/.npm-global/bin',
      '$h/.bun/bin',
      '$h/.cargo/bin',
      '$h/.volta/bin',
      '$h/.asdf/shims',
      '$h/.asdf/bin',
    ],
  ];
}

/// Resolves [name] to an existing executable path in PATH or common user tool folders, or null.
/// On Windows, probes `.exe`, `.cmd`, and `.bat` when [name] has no extension.
String? resolveProgramPath(
  String name, {
  String? pathEnv,
  List<String>? fallbacks,
}) {
  if (name.isEmpty) return null;
  bool isRunnable(String candidate) {
    final s = FileStat.statSync(candidate);
    return s.type == FileSystemEntityType.file &&
        (Platform.isWindows || s.mode & 0x49 != 0);
  }

  List<String> winCandidates(String base) {
    final lower = base.toLowerCase();
    if (lower.endsWith('.exe') ||
        lower.endsWith('.cmd') ||
        lower.endsWith('.bat') ||
        lower.endsWith('.com')) {
      return [base];
    }
    return ['$base.exe', '$base.cmd', '$base.bat', base];
  }

  if (name.contains('/') || name.contains(r'\')) {
    final probes = Platform.isWindows ? winCandidates(name) : [name];
    for (final p in probes) {
      if (isRunnable(p)) return p;
    }
    return null;
  }
  final sep = Platform.isWindows ? ';' : ':';
  final dirs = <String>[
    ...(pathEnv ?? Platform.environment['PATH'] ?? '').split(sep),
    ...(fallbacks ?? posixFallbackPathDirs()),
  ];
  final names = Platform.isWindows ? winCandidates(name) : [name];
  for (final rawDir in dirs) {
    var d = rawDir.trim();
    if (Platform.isWindows &&
        d.length >= 2 &&
        d.startsWith('"') &&
        d.endsWith('"')) {
      d = d.substring(1, d.length - 1);
    }
    if (d.isEmpty) continue;
    final cleanDir = d.endsWith('/') || d.endsWith(r'\')
        ? d.substring(0, d.length - 1)
        : d;
    for (final n in names) {
      final candidate = '$cleanDir/$n';
      if (isRunnable(candidate)) return candidate;
    }
  }
  return null;
}

/// Whether [name] exists as an executable in PATH or common user tool folders.
bool hostHasProgram(String name) => resolveProgramPath(name) != null;
