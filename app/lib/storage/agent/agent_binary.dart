// Downloads, verifies (SHA-256), and caches ACP registry `binary` archives under `<ownFolder>/agents/bin/`.
import 'dart:convert' show utf8;
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:path/path.dart' as p;

import 'package:motolii/storage/io/safe_http.dart' show fetchBoundedBytes;

const _maxBinaryArchiveBytes = 250 * 1024 * 1024;
const _binaryDownloadTimeout = Duration(minutes: 3);
final _safeSegmentRe = RegExp(r'[^A-Za-z0-9._-]');

/// Platform-specific binary archive entry from the ACP `registry.json`.
class AgentBinarySpec {
  const AgentBinarySpec({
    required this.agentId,
    required this.archiveUrl,
    required this.cmd,
    this.sha256Hex = '',
  });

  final String agentId;
  final String archiveUrl;

  /// Relative executable path inside the extracted archive (e.g. `./opencode` or `./dist-package/cursor-agent`).
  final String cmd;

  /// Optional lowercase SHA-256 hex digest advertised by the registry.
  final String sha256Hex;
}

String _safeDirName(String raw) {
  final cleaned = raw.trim().replaceAll(_safeSegmentRe, '_');
  return cleaned.isEmpty || cleaned == '.' || cleaned == '..'
      ? 'agent'
      : cleaned;
}

String _versionTag(AgentBinarySpec spec) {
  final key = spec.sha256Hex.isNotEmpty ? spec.sha256Hex : spec.archiveUrl;
  return sha256.convert(utf8.encode(key)).toString().substring(0, 16);
}

String? _safeRelativeExecutable(String rootDir, String rawCmd) {
  final norm = rawCmd.trim().replaceAll(r'\', '/');
  if (norm.isEmpty || norm.startsWith('/')) return null;
  final parts = [
    for (final seg in norm.split('/'))
      if (seg.isNotEmpty && seg != '.') seg,
  ];
  if (parts.isEmpty || parts.any((seg) => seg == '..')) return null;
  final candidate = p.normalize(p.joinAll([rootDir, ...parts]));
  if (!p.isWithin(rootDir, candidate)) return null;
  return candidate;
}

Directory _installDir(String ownFolder, AgentBinarySpec spec) => Directory(
  p.join(
    ownFolder,
    'agents',
    'bin',
    _safeDirName(spec.agentId),
    _versionTag(spec),
  ),
);

/// Returns the cached executable path if this binary version is already extracted on disk.
String? cachedAgentBinaryPath(String ownFolder, AgentBinarySpec spec) {
  if (ownFolder.isEmpty || spec.archiveUrl.isEmpty) return null;
  final dir = _installDir(ownFolder, spec);
  final exe = _safeRelativeExecutable(dir.path, spec.cmd);
  if (exe == null) return null;
  final f = File(exe);
  return f.existsSync() ? f.path : null;
}

void _extractArchiveSafely(Archive archive, String targetDir) {
  final root = p.normalize(targetDir);
  for (final entry in archive) {
    final rel = entry.name.replaceAll(r'\', '/');
    if (rel.isEmpty || rel.startsWith('/')) continue;
    final outPath = p.normalize(p.join(root, rel));
    if (!p.isWithin(root, outPath)) {
      throw StateError('Archive contains unsafe path: ${entry.name}');
    }
    if (entry.isFile) {
      final file = File(outPath)..parent.createSync(recursive: true);
      file.writeAsBytesSync(entry.content as List<int>, flush: true);
      if (!Platform.isWindows && (entry.mode & 0x49) != 0) {
        Process.runSync('chmod', ['755', file.path]);
      }
    } else {
      Directory(outPath).createSync(recursive: true);
    }
  }
}

/// Ensures [spec] is downloaded, verified, extracted, and executable; returns the local executable path.
Future<String> ensureAgentBinary(String ownFolder, AgentBinarySpec spec) async {
  if (cachedAgentBinaryPath(ownFolder, spec) case final ready?) return ready;
  final uri = Uri.tryParse(spec.archiveUrl);
  if (uri == null || uri.scheme.toLowerCase() != 'https') {
    throw StateError('Agent binary archive URL must use HTTPS.');
  }
  final res = await fetchBoundedBytes(
    uri,
    maxBytes: _maxBinaryArchiveBytes,
    timeout: _binaryDownloadTimeout,
    httpsOnly: true,
    headers: const {'User-Agent': 'Motolii/1.0 (ACP Registry)'},
  );
  if (res.error != null || res.bytes == null) {
    throw StateError(
      'Failed to download ${spec.agentId}: ${res.error ?? 'empty response'}',
    );
  }
  final Uint8List bytes = res.bytes!;
  if (spec.sha256Hex.trim().isNotEmpty) {
    final actual = sha256.convert(bytes).toString().toLowerCase();
    final expected = spec.sha256Hex.trim().toLowerCase();
    if (actual != expected) {
      throw StateError(
        'SHA-256 mismatch for ${spec.agentId} (expected $expected, got $actual).',
      );
    }
  }
  final dest = _installDir(ownFolder, spec);
  final staging = Directory(
    '${dest.path}.tmp-${DateTime.now().microsecondsSinceEpoch}',
  );
  staging.createSync(recursive: true);
  try {
    final lowerUrl = uri.path.toLowerCase();
    if (lowerUrl.endsWith('.zip')) {
      _extractArchiveSafely(ZipDecoder().decodeBytes(bytes), staging.path);
    } else if (lowerUrl.endsWith('.tar.gz') || lowerUrl.endsWith('.tgz')) {
      final tarBytes = GZipDecoder().decodeBytes(bytes);
      _extractArchiveSafely(TarDecoder().decodeBytes(tarBytes), staging.path);
    } else if (lowerUrl.endsWith('.tar.bz2') || lowerUrl.endsWith('.tbz2')) {
      final tarBytes = BZip2Decoder().decodeBytes(bytes);
      _extractArchiveSafely(TarDecoder().decodeBytes(tarBytes), staging.path);
    } else {
      final exePath = _safeRelativeExecutable(staging.path, spec.cmd);
      if (exePath == null) {
        throw StateError('Invalid executable path in registry: ${spec.cmd}');
      }
      final f = File(exePath)..parent.createSync(recursive: true);
      f.writeAsBytesSync(bytes, flush: true);
    }
    final stagedExe = _safeRelativeExecutable(staging.path, spec.cmd);
    if (stagedExe == null || !File(stagedExe).existsSync()) {
      throw StateError(
        'Extracted archive for ${spec.agentId} does not contain ${spec.cmd}.',
      );
    }
    if (!Platform.isWindows) {
      await Process.run('chmod', ['755', stagedExe]);
    }
    dest.parent.createSync(recursive: true);
    if (dest.existsSync()) dest.deleteSync(recursive: true);
    staging.renameSync(dest.path);
    final finalExe = _safeRelativeExecutable(dest.path, spec.cmd)!;
    return finalExe;
  } catch (_) {
    try {
      if (staging.existsSync()) staging.deleteSync(recursive: true);
    } catch (_) {}
    rethrow;
  }
}
