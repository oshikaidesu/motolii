// File helpers for the ACP Agent pane (fs/read_text_file, fs/write_text_file,
// base64 image attachments, and user-defined custom ACP agents). Panels import
// this instead of dart:io.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/painting.dart' show FileImage, ImageProvider;

import 'package:motolii/storage/host_platform.dart' show hostIsWindows;

/// Returns a Flutter [ImageProvider] for a local image file if it exists, or
/// null so UI panes never import `dart:io` directly.
ImageProvider? fileImageProvider(String path) {
  if (path.isEmpty || imageMimeForPath(path) == null) return null;
  final f = File(path);
  return f.existsSync() ? FileImage(f) : null;
}

/// Reads raw bytes from [path] if it exists on disk, or null otherwise.
Future<Uint8List?> readAgentBytes(String path) async {
  if (path.isEmpty) return null;
  final f = File(path);
  if (!f.existsSync()) return null;
  try {
    return await f.readAsBytes();
  } catch (_) {
    return null;
  }
}

/// Writes [bytes] to [path], creating parent directories when needed.
Future<void> writeAgentBytes(
  String path,
  Uint8List bytes, {
  bool flush = false,
}) async {
  final f = File(path);
  f.parent.createSync(recursive: true);
  await f.writeAsBytes(bytes, flush: flush);
}

/// True when [path] points to an existing regular file on disk.
bool fileExistsOnDisk(String path) {
  if (path.isEmpty) return false;
  try {
    return File(path).existsSync();
  } catch (_) {
    return false;
  }
}

/// Default on-disk path for the free MIT multilingual-e5-small INT8 ONNX model
/// exported by `engine/deps/router_model.py` (matches `likeness_models.py`).
String defaultRouterModelPath() {
  final override = Platform.environment['MOTOLII_ROUTER_MODEL']?.trim();
  if (override != null && override.isNotEmpty) return override;
  final home = Platform.environment['HOME'] ?? '';
  if (Platform.isMacOS && home.isNotEmpty) {
    return '$home/Library/Caches/Motolii/models/multilingual_e5_small_int8.onnx';
  }
  if (Platform.isWindows) {
    final local = Platform.environment['LOCALAPPDATA'] ?? home;
    return '$local/Motolii/models/multilingual_e5_small_int8.onnx';
  }
  final xdg = Platform.environment['XDG_CACHE_HOME'] ?? '$home/.cache';
  return '$xdg/motolii/models/multilingual_e5_small_int8.onnx';
}

List<String>? _cachedSystemFonts;

List<String> _listSystemFonts() {
  if (_cachedSystemFonts case final cached?) return cached;
  final dirs = hostIsWindows
      ? ['C:/Windows/Fonts']
      : [
          '/System/Library/Fonts',
          '/System/Library/Fonts/Supplemental',
          '/Library/Fonts',
          if (Platform.environment['HOME'] case final home?
              when home.isNotEmpty)
            '$home/Library/Fonts',
        ];
  // Engine supports .ttf, .otf, and .ttc collections (thorvg_ttc.patch).
  const exts = ['.ttf', '.otf', '.ttc'];
  final out = <String>[];
  for (final d in dirs) {
    final dir = Directory(d);
    if (!dir.existsSync()) continue;
    try {
      for (final e in dir.listSync()) {
        if (e is! File) continue;
        final lower = e.path.toLowerCase();
        if (exts.any(lower.endsWith)) out.add(e.path);
      }
    } catch (_) {}
  }
  out.sort();
  return _cachedSystemFonts = out;
}

/// Resolves a font request (empty, family name like "Helvetica", or path) to a
/// guaranteed-existing font file on disk so text layers never fail with
/// `"there is no such file"`.
String resolveAgentFontFile(
  String? requested, {
  String? documentFolder,
  String? preferredFont,
}) {
  final raw = (requested ?? '').trim();
  if (raw.isNotEmpty && fileExistsOnDisk(raw)) {
    return raw;
  }

  final projectFonts = listProjectFonts(documentFolder);
  if (raw.isNotEmpty) {
    final needle = raw
        .toLowerCase()
        .replaceAll(RegExp(r'\.(ttf|otf|ttc|woff2)$'), '')
        .replaceAll(RegExp(r'[\s_-]+'), '');
    if (needle.isNotEmpty) {
      String? matchIn(List<String> pool) {
        String? partial;
        for (final f in pool) {
          final base = f
              .split(RegExp(r'[/\\]'))
              .last
              .toLowerCase()
              .replaceAll(RegExp(r'\.(ttf|otf|ttc|woff2)$'), '')
              .replaceAll(RegExp(r'[\s_-]+'), '');
          if (base == needle) return f;
          partial ??= base.contains(needle) ? f : null;
        }
        return partial;
      }

      if (matchIn(projectFonts) case final hit?) return hit;
      if (matchIn(_listSystemFonts()) case final hit?) return hit;
    }
  }

  if (preferredFont != null &&
      preferredFont.isNotEmpty &&
      fileExistsOnDisk(preferredFont)) {
    return preferredFont;
  }
  if (projectFonts.isNotEmpty) return projectFonts.first;

  final defaults = hostIsWindows
      ? const ['C:/Windows/Fonts/arial.ttf', 'C:/Windows/Fonts/segoeui.ttf']
      : const [
          '/System/Library/Fonts/Supplemental/Arial Unicode.ttf',
          '/System/Library/Fonts/SFNS.ttf',
          '/System/Library/Fonts/Supplemental/Arial Bold.ttf',
        ];
  for (final d in defaults) {
    if (fileExistsOnDisk(d)) return d;
  }
  final sys = _listSystemFonts();
  return sys.isNotEmpty ? sys.first : defaults.first;
}

/// Safely converts a `file://` URI to a local filesystem path, or null on invalid/unsupported URIs.
String? tryFileUriToPath(String? rawUri) {
  if (rawUri == null || !rawUri.startsWith('file://')) return null;
  final uri = Uri.tryParse(rawUri);
  if (uri == null || uri.scheme != 'file') return null;
  try {
    return uri.toFilePath();
  } catch (_) {
    return null;
  }
}

String _canonicalizeForBoundary(String rawPath) {
  final entity = File(rawPath).absolute;
  try {
    return entity.resolveSymbolicLinksSync();
  } catch (_) {
    // Target does not exist yet (e.g. write_text_file): resolve its nearest existing ancestor.
    var dir = entity.parent;
    final tail = <String>[
      entity.uri.pathSegments.lastWhere((s) => s.isNotEmpty, orElse: () => ''),
    ];
    while (!dir.existsSync()) {
      final parent = dir.parent;
      if (parent.path == dir.path) break;
      final seg = dir.uri.pathSegments.lastWhere(
        (s) => s.isNotEmpty,
        orElse: () => '',
      );
      if (seg.isNotEmpty) tail.add(seg);
      dir = parent;
    }
    var base = dir.path;
    try {
      if (dir.existsSync()) base = dir.resolveSymbolicLinksSync();
    } catch (_) {}
    final normalizedTail = <String>[];
    for (final seg in tail.reversed) {
      if (seg.isEmpty || seg == '.') continue;
      if (seg == '..') {
        if (normalizedTail.isNotEmpty) normalizedTail.removeLast();
      } else {
        normalizedTail.add(seg);
      }
    }
    final sep = Platform.pathSeparator;
    final cleanBase = base.endsWith(sep)
        ? base.substring(0, base.length - 1)
        : base;
    return normalizedTail.isEmpty
        ? cleanBase
        : '$cleanBase$sep${normalizedTail.join(sep)}';
  }
}

/// Resolves [rawPath] (absolute or relative to [cwd]) and returns it only if
/// it resides within [cwd] or one of [additionalRoots]; otherwise returns null.
String? resolveAgentWorkspacePath(
  String rawPath,
  String cwd,
  Iterable<String> additionalRoots,
) {
  final trimmed = rawPath.trim();
  if (trimmed.isEmpty) return null;
  final isAbs =
      trimmed.startsWith('/') ||
      trimmed.startsWith('\\') ||
      RegExp(r'^[A-Za-z]:[/\\]').hasMatch(trimmed);
  final candidate = isAbs ? trimmed : '$cwd${Platform.pathSeparator}$trimmed';
  final canonical = _canonicalizeForBoundary(candidate);
  final sep = Platform.pathSeparator;
  final normCand = hostIsWindows ? canonical.toLowerCase() : canonical;
  for (final root in [cwd, ...additionalRoots]) {
    if (root.trim().isEmpty) continue;
    final rawRoot = _canonicalizeForBoundary(root);
    final normRoot = hostIsWindows ? rawRoot.toLowerCase() : rawRoot;
    final prefix = normRoot.endsWith(sep) ? normRoot : '$normRoot$sep';
    if (normCand == normRoot || normCand.startsWith(prefix)) {
      return canonical;
    }
  }
  return null;
}

/// Reads [path] as UTF-8 text, optionally sliced to 1-based [line] and [limit] lines
/// as required by ACP `fs/read_text_file`.
String readAgentTextFile(
  String path, {
  int? line,
  int? limit,
  int maxBytes = 10 * 1024 * 1024,
}) {
  final file = File(path);
  final len = file.lengthSync();
  if (len > maxBytes) {
    throw StateError(
      'File too large to read as text ($len bytes > $maxBytes).',
    );
  }
  final raw = file.readAsStringSync();
  if (line == null && limit == null) return raw;
  final lines = raw.split('\n');
  final start = ((line ?? 1) - 1).clamp(0, lines.length);
  final end = limit == null
      ? lines.length
      : (start + limit).clamp(start, lines.length);
  return lines.sublist(start, end).join('\n');
}

/// Writes UTF-8 [content] to [path], creating parent directories when needed.
void writeAgentTextFile(String path, String content) {
  final file = File(path);
  file.parent.createSync(recursive: true);
  file.writeAsStringSync(content);
}

/// Returns the MIME type for a common image extension, or null if not an image.
String? imageMimeForPath(String path) {
  final lower = path.toLowerCase();
  if (lower.endsWith('.png')) return 'image/png';
  if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
  if (lower.endsWith('.webp')) return 'image/webp';
  if (lower.endsWith('.gif')) return 'image/gif';
  return null;
}

/// Reads an image at [path] as base64 + MIME type (capped at 8 MiB to protect
/// RPC frames), or null when unreadable / not an image.
({String data, String mimeType})? readBase64Image(
  String path, {
  int maxBytes = 8 * 1024 * 1024,
}) {
  final mime = imageMimeForPath(path);
  if (mime == null) return null;
  try {
    final file = File(path);
    if (!file.existsSync()) return null;
    final len = file.lengthSync();
    if (len <= 0 || len > maxBytes) return null;
    return (data: base64Encode(file.readAsBytesSync()), mimeType: mime);
  } catch (_) {
    return null;
  }
}

/// Reads a UTF-8 file if it exists, or returns null.
String? readOptionalTextFile(String path) {
  try {
    final f = File(path);
    return f.existsSync() ? f.readAsStringSync() : null;
  } catch (_) {
    return null;
  }
}

/// Reads user-defined custom ACP agents from `<ownFolder>/agents/custom.json`.
/// Accepts either a JSON array or `{ "agents": [...] }`.
List<Map<String, Object?>> readCustomAgentsFile(String ownFolder) {
  final text = readOptionalTextFile('$ownFolder/agents/custom.json');
  if (text == null || text.trim().isEmpty) return const [];
  try {
    final decoded = jsonDecode(text);
    final list = switch (decoded) {
      final List l => l,
      {'agents': final List l} => l,
      _ => const <Object?>[],
    };
    return [
      for (final item in list)
        if (item is Map) {for (final e in item.entries) '${e.key}': e.value},
    ];
  } catch (_) {
    return const [];
  }
}

/// Lists font files (`.ttf`, `.otf`, `.ttc`, `.woff2`) in `<documentFolder>/Fonts/`.
List<String> listProjectFonts(String? documentFolder) {
  if (documentFolder == null || documentFolder.isEmpty) return const [];
  final dir = Directory('$documentFolder/Fonts');
  if (!dir.existsSync()) return const [];
  const exts = ['.ttf', '.otf', '.ttc', '.woff2'];
  final found = <String>[];
  for (final e in dir.listSync(recursive: true)) {
    if (e is! File) continue;
    final lower = e.path.toLowerCase();
    if (exts.any(lower.endsWith)) found.add(e.path);
  }
  found.sort();
  return found;
}

/// Copies bundled skills from `<shelvesDir>/skills/` into the standard
/// discovery directories inside [ownDir] (`.agents/skills`, `.claude/skills`,
/// `.cursor/skills`) so any ACP agent sees them automatically. Previously
/// bundled skills removed from `<shelvesDir>/skills/` are cleaned up via a
/// manifest, while user-authored skills are never touched.
void syncAgentSkills(String shelvesDir, String ownDir) {
  final source = Directory('$shelvesDir/skills');
  if (!source.existsSync()) return;
  final current = <String>{
    for (final e in source.listSync())
      if (e is Directory) e.uri.pathSegments.where((s) => s.isNotEmpty).last,
  };
  final targets = [
    '$ownDir/.agents/skills',
    '$ownDir/.claude/skills',
    '$ownDir/.cursor/skills',
  ];
  for (final root in targets) {
    final manifest = File('$root/.motolii-bundled');
    if (manifest.existsSync()) {
      for (final old in manifest.readAsLinesSync()) {
        final name = old.trim();
        if (name.isEmpty || current.contains(name)) continue;
        final stale = Directory('$root/$name');
        if (stale.existsSync()) stale.deleteSync(recursive: true);
      }
    }
    Directory(root).createSync(recursive: true);
    manifest.writeAsStringSync('${(current.toList()..sort()).join('\n')}\n');
  }
  for (final entity in source.listSync(recursive: true)) {
    if (entity is! File) continue;
    final rel = entity.path.substring(source.path.length);
    final srcStat = entity.statSync();
    for (final root in targets) {
      final dst = File('$root$rel');
      if (dst.existsSync()) {
        final dstStat = dst.statSync();
        if (dstStat.size == srcStat.size &&
            !dstStat.modified.isBefore(srcStat.modified)) {
          continue;
        }
      }
      dst.parent.createSync(recursive: true);
      entity.copySync(dst.path);
    }
  }
}

/// Removes previously bundled prose skills tracked in `.motolii-bundled` across
/// agent discovery roots while preserving any user-authored skills intact.
void pruneBundledAgentSkills(String ownDir) {
  final targets = [
    '$ownDir/.agents/skills',
    '$ownDir/.claude/skills',
    '$ownDir/.cursor/skills',
  ];
  for (final root in targets) {
    final manifest = File('$root/.motolii-bundled');
    if (!manifest.existsSync()) continue;
    try {
      for (final old in manifest.readAsLinesSync()) {
        final name = old.trim();
        if (name.isEmpty) continue;
        final stale = Directory('$root/$name');
        if (stale.existsSync()) stale.deleteSync(recursive: true);
      }
      manifest.deleteSync();
    } catch (_) {}
  }
}
