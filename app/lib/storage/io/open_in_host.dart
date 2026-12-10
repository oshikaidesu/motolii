// Opens a file or a folder as the system's file manager does, and delegates OS file/folder pickers to `file_selector`.
import 'dart:io';

import 'package:file_selector/file_selector.dart';

import 'package:motolii/storage/io/host_platform.dart'
    show
        homeFolder,
        hostIsLinux,
        hostIsMacOS,
        hostIsWindows,
        resolveProgramPath,
        slashed;

String _normalizeLocalPath(String path) {
  final trimmed = path.trim();
  if (trimmed.isEmpty) return trimmed;
  if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
    return trimmed;
  }
  return File(trimmed).absolute.path;
}

/// Opens [path] in the app that owns it across macOS, Windows, and Linux.
Future<ProcessResult> openInHost(String path) {
  final resolved = _normalizeLocalPath(path);
  if (hostIsWindows) {
    final isWeb =
        resolved.startsWith('http://') || resolved.startsWith('https://');
    return Process.run('explorer', [
      isWeb ? resolved : resolved.replaceAll('/', r'\'),
    ]);
  }
  if (hostIsLinux) {
    return Process.run('xdg-open', [resolved]);
  }
  return Process.run('open', [resolved]);
}

List<String> _splitCommandWords(String raw) {
  final out = <String>[];
  final buf = StringBuffer();
  String? quote;
  for (var i = 0; i < raw.length; i++) {
    final ch = raw[i];
    if (quote != null) {
      if (ch == quote) {
        quote = null;
      } else {
        buf.write(ch);
      }
    } else if (ch == '"' || ch == "'") {
      quote = ch;
    } else if (ch.trim().isEmpty) {
      if (buf.isNotEmpty) {
        out.add(buf.toString());
        buf.clear();
      }
    } else {
      buf.write(ch);
    }
  }
  if (buf.isNotEmpty) out.add(buf.toString());
  return out;
}

bool _editorChecked = false;
({String name, List<String> command})? _cachedEditor;

({String name, List<String> command})? _detectEditorOnce() {
  final env =
      (Platform.environment['VISUAL'] ?? Platform.environment['EDITOR'] ?? '')
          .trim();
  if (env.isNotEmpty) {
    final parts = _splitCommandWords(env);
    if (parts.isNotEmpty) {
      final exe = resolveProgramPath(parts.first);
      if (exe != null) {
        final base = slashed(parts.first).split('/').last;
        return (name: base, command: [exe, ...parts.skip(1)]);
      }
    }
  }
  if (hostIsMacOS) {
    final home = homeFolder;
    const apps = [
      ('Cursor', 'Cursor.app'),
      ('VS Code', 'Visual Studio Code.app'),
      ('Zed', 'Zed.app'),
      ('Windsurf', 'Windsurf.app'),
      ('Antigravity', 'Antigravity.app'),
    ];
    for (final (name, bundle) in apps) {
      for (final root in [
        '/Applications',
        if (home != null) '$home/Applications',
      ]) {
        if (Directory('$root/$bundle').existsSync()) {
          return (name: name, command: ['open', '-a', '$root/$bundle']);
        }
      }
    }
  }
  const clis = [
    ('Cursor', 'cursor'),
    ('VS Code', 'code'),
    ('Zed', 'zed'),
    ('Windsurf', 'windsurf'),
  ];
  for (final (name, bin) in clis) {
    if (resolveProgramPath(bin) case final exe?) {
      return (name: name, command: [exe]);
    }
  }
  return null;
}

({String name, List<String> command})? _detectedEditor() {
  if (!_editorChecked) {
    _editorChecked = true;
    _cachedEditor = _detectEditorOnce();
  }
  return _cachedEditor;
}

/// Display name of the external IDE detected on this machine (e.g. `Cursor`, `VS Code`, `Zed`).
String externalEditorName() => _detectedEditor()?.name ?? 'Editor';

/// Opens [path] in the detected external IDE, falling back to the OS default app.
Future<ProcessResult> openInEditor(String path) async {
  final ed = _detectedEditor();
  if (ed == null) return openInHost(path);
  final resolved = File(path).absolute.path;
  final args = [...ed.command.skip(1), resolved];
  if (hostIsWindows) {
    var exe = resolveProgramPath(ed.command.first) ?? ed.command.first;
    var lower = exe.toLowerCase();
    // Prefer the real native `.exe` beside VS Code / Cursor `.cmd` shims so
    // `cmd.exe` never touches arguments at all.
    if (lower.endsWith('.cmd') || lower.endsWith('.bat')) {
      final normalized = exe.replaceAll(r'\', '/');
      final binIdx = normalized.toLowerCase().lastIndexOf('/bin/');
      if (binIdx > 0) {
        final stem = normalized
            .substring(binIdx + 5)
            .replaceFirst(RegExp(r'\.(cmd|bat)$', caseSensitive: false), '');
        final parent = normalized.substring(0, binIdx);
        for (final cand in [
          '$parent/$stem.exe',
          '$parent/${stem[0].toUpperCase()}${stem.substring(1)}.exe',
        ]) {
          if (File(cand).existsSync()) {
            exe = cand;
            lower = exe.toLowerCase();
            break;
          }
        }
      }
    }
    if (lower.endsWith('.cmd') || lower.endsWith('.bat')) {
      // Reject characters that cmd.exe interprets even inside double quotes (`%`, `"`, CR/LF, NUL),
      // and wrap every argument in quotes so `&`, `|`, `^`, `<`, `>` cannot split commands.
      for (final arg in args) {
        if (arg.contains('"') ||
            arg.contains('%') ||
            arg.contains('\r') ||
            arg.contains('\n') ||
            arg.contains('\x00')) {
          return openInHost(path);
        }
      }
      final env = <String, String>{
        'MOTOLII_ED_BIN': exe,
        for (var i = 0; i < args.length; i++)
          'MOTOLII_ED_ARG_$i': '"${args[i]}"',
      };
      final argExpr = [
        for (var i = 0; i < args.length; i++) '\$env:MOTOLII_ED_ARG_$i',
      ].join(', ');
      final proc = await Process.start(
        'powershell',
        [
          '-NoProfile',
          '-Command',
          '& \$env:MOTOLII_ED_BIN${argExpr.isEmpty ? '' : ' @($argExpr)'}',
        ],
        environment: env,
        mode: ProcessStartMode.detached,
      );
      return ProcessResult(proc.pid, 0, '', '');
    }
    final proc = await Process.start(
      exe,
      args,
      mode: ProcessStartMode.detached,
    );
    return ProcessResult(proc.pid, 0, '', '');
  }
  final proc = await Process.start(
    ed.command.first,
    args,
    mode: ProcessStartMode.detached,
  );
  return ProcessResult(proc.pid, 0, '', '');
}

/// Opens the folder [path] in the Finder (Explorer on Windows), making it, and any folder above it, first if it is not
/// there.
Future<ProcessResult> openFolderInHost(String path) async {
  final folder = Directory(path)..createSync(recursive: true);
  return openInHost(folder.path);
}

/// Asks the user to pick a folder with the system dialog. Returns the path, or null if cancelled.
Future<String?> pickFolder({String prompt = 'Choose a folder'}) async {
  final raw = await getDirectoryPath(confirmButtonText: prompt);
  if (raw == null) return null;
  final path = slashed(raw.trim());
  if (path.isEmpty) return null;
  if (path == '/' || RegExp(r'^[A-Za-z]:/$').hasMatch(path)) return path;
  return path.replaceFirst(RegExp(r'/$'), '');
}

/// Asks the user to pick an existing file with the system dialog. Returns the path, or null if cancelled.
Future<String?> pickFile({
  String prompt = 'Choose a file',
  List<String> extensions = const [],
}) async {
  final file = await openFile(
    confirmButtonText: prompt,
    acceptedTypeGroups: [
      if (extensions.isNotEmpty) XTypeGroup(extensions: extensions),
    ],
  );
  if (file == null) return null;
  final path = slashed(file.path.trim());
  return path.isEmpty ? null : path;
}

/// Asks the user for a destination file path with the system save dialog. Returns the path, or null if cancelled.
Future<String?> saveFile({
  String prompt = 'Save file',
  String defaultName = 'export',
}) async {
  final loc = await getSaveLocation(
    confirmButtonText: prompt,
    suggestedName: defaultName,
  );
  if (loc == null) return null;
  final path = slashed(loc.path.trim());
  return path.isEmpty ? null : path;
}

/// The menu entry that shows a file or folder in the system's file manager.
String get revealLabel => revealLabelForOs(Platform.operatingSystem);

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
    os: Platform.operatingSystem,
    isDirectory: isDir,
  );
  return Process.run(exe, args);
}
