// Downloads, verifies (SHA-256), and caches ACP registry `binary` archives under `<ownFolder>/agents/bin/`.
// Heavy SHA-256 verification and archive extraction run in a background Isolate using native zlib (`gzip.decode`)
// so large agent binaries (100-300 MB) never freeze the Flutter UI thread.
import 'dart:convert' show utf8;
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:path/path.dart' as p;

import 'package:motolii/storage/io/safe_http.dart' show fetchBoundedBytes;

const _maxBinaryArchiveBytes = 250 * 1024 * 1024;
const _binaryDownloadTimeout = Duration(minutes: 3);
final _safeSegmentRe = RegExp(r'[^A-Za-z0-9._-]');

/// Progress snapshot reported during an ACP binary archive installation.
typedef AgentBinaryProgress = ({String label, double? fraction});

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
    if (entry.isSymbolicLink) {
      continue;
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

void _verifyAndExtractInIsolate({
  required Uint8List bytes,
  required String agentId,
  required String sha256Hex,
  required String lowerUrlPath,
  required String cmd,
  required String stagingPath,
}) {
  if (sha256Hex.trim().isNotEmpty) {
    final actual = sha256.convert(bytes).toString().toLowerCase();
    final expected = sha256Hex.trim().toLowerCase();
    if (actual != expected) {
      throw StateError(
        'SHA-256 mismatch for $agentId (expected $expected, got $actual).',
      );
    }
  }
  Directory(stagingPath).createSync(recursive: true);
  if (lowerUrlPath.endsWith('.zip')) {
    _extractArchiveSafely(ZipDecoder().decodeBytes(bytes), stagingPath);
  } else if (lowerUrlPath.endsWith('.tar.gz') ||
      lowerUrlPath.endsWith('.tgz')) {
    // Use dart:io's native C++ zlib decoder (10-30x faster than pure Dart GZipDecoder).
    final tarBytes = gzip.decode(bytes);
    _extractArchiveSafely(TarDecoder().decodeBytes(tarBytes), stagingPath);
  } else if (lowerUrlPath.endsWith('.tar.bz2') ||
      lowerUrlPath.endsWith('.tbz2')) {
    final tarBytes = BZip2Decoder().decodeBytes(bytes);
    _extractArchiveSafely(TarDecoder().decodeBytes(tarBytes), stagingPath);
  } else {
    final exePath = _safeRelativeExecutable(stagingPath, cmd);
    if (exePath == null) {
      throw StateError('Invalid executable path in registry: $cmd');
    }
    final f = File(exePath)..parent.createSync(recursive: true);
    f.writeAsBytesSync(bytes, flush: true);
  }
  final stagedExe = _safeRelativeExecutable(stagingPath, cmd);
  if (stagedExe == null || !File(stagedExe).existsSync()) {
    throw StateError('Extracted archive for $agentId does not contain $cmd.');
  }
  if (!Platform.isWindows) {
    Process.runSync('chmod', ['755', stagedExe]);
  }
}

String _formatMb(int bytes) =>
    '${(bytes / (1024 * 1024)).toStringAsFixed(0)} MB';

/// Ensures [spec] is downloaded, verified, extracted, and executable; returns the local executable path.
Future<String> ensureAgentBinary(
  String ownFolder,
  AgentBinarySpec spec, {
  void Function(AgentBinaryProgress progress)? onProgress,
  bool Function()? isCancelled,
}) async {
  if (cachedAgentBinaryPath(ownFolder, spec) case final ready?) return ready;
  final uri = Uri.tryParse(spec.archiveUrl);
  if (uri == null || uri.scheme.toLowerCase() != 'https') {
    throw StateError('Agent binary archive URL must use HTTPS.');
  }
  onProgress?.call((label: 'Downloading…', fraction: 0.0));
  final res = await fetchBoundedBytes(
    uri,
    maxBytes: _maxBinaryArchiveBytes,
    timeout: _binaryDownloadTimeout,
    httpsOnly: true,
    headers: const {'User-Agent': 'Motolii/1.0 (ACP Registry)'},
    isCancelled: isCancelled,
    onProgress: (received, total) {
      if (total != null && total > 0) {
        final pct = (received * 100 / total).clamp(0, 100).round();
        onProgress?.call((
          label: 'Downloading $pct%',
          fraction: (received / total).clamp(0.0, 1.0) * 0.85,
        ));
      } else {
        onProgress?.call((
          label: 'Downloading ${_formatMb(received)}',
          fraction: null,
        ));
      }
    },
  );
  if (isCancelled?.call() == true) {
    throw StateError('Cancelled');
  }
  if (res.error != null || res.bytes == null) {
    throw StateError(
      'Failed to download ${spec.agentId}: ${res.error ?? 'empty response'}',
    );
  }
  final Uint8List bytes = res.bytes!;
  final dest = _installDir(ownFolder, spec);
  final stagingPath =
      '${dest.path}.tmp-${DateTime.now().microsecondsSinceEpoch}';
  onProgress?.call((label: 'Extracting…', fraction: 0.92));
  try {
    final agentId = spec.agentId;
    final shaHex = spec.sha256Hex;
    final lowerPath = uri.path.toLowerCase();
    final cmd = spec.cmd;
    await Isolate.run(
      () => _verifyAndExtractInIsolate(
        bytes: bytes,
        agentId: agentId,
        sha256Hex: shaHex,
        lowerUrlPath: lowerPath,
        cmd: cmd,
        stagingPath: stagingPath,
      ),
    );
    if (isCancelled?.call() == true) {
      try {
        final st = Directory(stagingPath);
        if (st.existsSync()) st.deleteSync(recursive: true);
      } catch (_) {}
      throw StateError('Cancelled');
    }
    dest.parent.createSync(recursive: true);
    if (dest.existsSync()) dest.deleteSync(recursive: true);
    Directory(stagingPath).renameSync(dest.path);
    onProgress?.call((label: 'Starting…', fraction: 1.0));
    return _safeRelativeExecutable(dest.path, spec.cmd)!;
  } catch (_) {
    try {
      final st = Directory(stagingPath);
      if (st.existsSync()) st.deleteSync(recursive: true);
    } catch (_) {}
    rethrow;
  }
}
