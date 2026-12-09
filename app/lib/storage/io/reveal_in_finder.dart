// Shows a file or folder in the system's file manager (Finder on macOS, Explorer on Windows,
// default file manager on Linux). Panels import this instead of dart:io.
import 'dart:io';

import 'package:motolii/storage/io/host_platform.dart'
    show hostIsLinux, hostIsMacOS, hostIsWindows;

/// The menu entry that shows a file or folder in the system's file manager.
String get revealLabel => revealLabelForOs(
  hostIsWindows
      ? 'windows'
      : hostIsMacOS
      ? 'macos'
      : hostIsLinux
      ? 'linux'
      : Platform.operatingSystem,
);

/// Pure helper for [revealLabel], testable across platforms.
String revealLabelForOs(String os) => switch (os) {
  'windows' => 'Show in Explorer',
  'macos' => 'Show in Finder',
  _ => 'Show in Files',
};

/// Resolves the executable and arguments to reveal [path] on [os].
/// When [isDirectory] is true, opens the folder directly; otherwise highlights the file.
(String, List<String>) revealCommandFor(
  String path, {
  required String os,
  bool isDirectory = false,
}) {
  if (os == 'windows') {
    final win = path.replaceAll('/', r'\');
    return ('explorer', isDirectory ? [win] : ['/select,$win']);
  }
  if (os == 'macos') {
    return ('open', isDirectory ? [path] : ['-R', path]);
  }
  // Linux / BSD: open the directory directly, or highlight via xdg-open on parent when dbus fails.
  final dir = isDirectory ? path : File(path).parent.path;
  return ('xdg-open', [dir]);
}

/// Shows [path] in the system's file manager across macOS, Windows, and Linux.
Future<ProcessResult> revealFile(String path) async {
  final absPath = File(path).absolute.path;
  final isDir = FileSystemEntity.isDirectorySync(absPath);
  if (hostIsLinux && !isDir) {
    // Prefer freedesktop FileManager1 so the file itself is highlighted when supported.
    // Encode commas because dbus-send splits `array:string:` items on literal `,`.
    try {
      final uri = Uri.file(absPath).toString().replaceAll(',', '%2C');
      final res = await Process.run('dbus-send', [
        '--session',
        '--dest=org.freedesktop.FileManager1',
        '--type=method_call',
        '/org/freedesktop/FileManager1',
        'org.freedesktop.FileManager1.ShowItems',
        'array:string:$uri',
        'string:',
      ]);
      if (res.exitCode == 0) return res;
    } catch (_) {}
  }
  final (exe, args) = revealCommandFor(
    absPath,
    os: hostIsWindows
        ? 'windows'
        : hostIsMacOS
        ? 'macos'
        : Platform.operatingSystem,
    isDirectory: isDir,
  );
  return Process.run(exe, args);
}
