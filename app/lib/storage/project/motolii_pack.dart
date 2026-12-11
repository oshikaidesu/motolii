// Export and import of `.motoliipack` (ZIP) sharing bundles for effects, expressions, .ui.js cards, and custom JS panels.
// 詳細: docs/design/motoliipack.md
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:motolii/storage/io/host_platform.dart'
    show hostIsWindows, slashed;
import 'package:motolii/storage/io/json_file.dart' show fileKeep;
import 'package:motolii/storage/project/panel_presets_file.dart'
    show invalidatePanelPresetsCache, mergePanelPresets, readPanelPresets;
import 'package:motolii/storage/shelf/shelf_meta.dart' show shelfMetaOfFile;
import 'package:path/path.dart' as p;

const _packVersion = 1;
const _vismExtension = '.vism';
const _packExtension = '.motoliipack';
const _allowedRoots = {
  'effects',
  'expressions',
  'panels',
  'create',
  'elements',
  'looks',
};
const _companionSuffixes = [
  '.vs',
  '.ui.js',
  '.png',
  '.webp',
  '.jpg',
  '.glb',
  '.obj',
  '.frag',
];

/// Result of exporting a `.vism` / `.motoliipack` archive.
typedef PackExportResult = ({String path, String name, int fileCount});

/// Result of importing a `.vism` / `.motoliipack` archive or 1-folder Vism bundle into the user's shelf folder.
typedef PackImportResult = ({
  String name,
  String kind,
  List<String> installedPaths,
});

/// True if [path] is a `.vism` archive, OR a dropped 1-folder `.vism/` / Vism
/// bundle containing `vism.json`, `motoliipack.json`, `ui.js`, or `*.ui.js`.
bool isMotoliiPackPath(String path) {
  final lower = path.toLowerCase();
  if (lower.endsWith(_vismExtension) || lower.endsWith(_packExtension)) {
    return true;
  }
  try {
    final dir = Directory(path);
    if (!dir.existsSync()) return false;
    if (File('${dir.path}/vism.json').existsSync() ||
        File('${dir.path}/motoliipack.json').existsSync() ||
        File('${dir.path}/ui.js').existsSync()) {
      return true;
    }
    for (final e in dir.listSync()) {
      if (e is File && e.path.toLowerCase().endsWith('.ui.js')) return true;
    }
  } catch (_) {}
  return false;
}

/// True when [path] is a dropped AviUtl2 script or After Effects plugin binary/bundle.
bool isDroppedShelfPluginPath(String path) {
  final low = path.toLowerCase();
  return RegExp(r'\.(anm2|obj2|scn2|tra2|cam2|mod2|anm|obj|plugin|aex)$')
      .hasMatch(low);
}

void _copyPluginDirSync(Directory src, Directory dst) {
  dst.createSync(recursive: true);
  for (final entity in src.listSync(followLinks: false)) {
    final name = entity.path.replaceAll(r'\', '/').split('/').last;
    if (entity is File) {
      entity.copySync('${dst.path}/$name');
    } else if (entity is Directory) {
      _copyPluginDirSync(entity, Directory('${dst.path}/$name'));
    }
  }
}

/// Copies a dropped AviUtl2 script or After Effects plugin into `$ownFolder/aviutl_scripts` or `$ownFolder/ae_plugins`.
/// Returns the installed file/bundle basename, or null if [rawPath] does not exist.
String? copyShelfPluginToOwn(String rawPath, {required String ownFolder}) {
  final clean = rawPath.replaceAll(r'\', '/');
  final low = clean.toLowerCase();
  final base = clean.split('/').last;
  final isAe = low.endsWith('.plugin') || low.endsWith('.aex');
  final sub = isAe ? 'ae_plugins' : 'aviutl_scripts';
  final dstDir = Directory('$ownFolder/$sub')..createSync(recursive: true);
  final dstPath = '${dstDir.path}/$base';
  if (FileSystemEntity.isDirectorySync(rawPath)) {
    _copyPluginDirSync(Directory(rawPath), Directory(dstPath));
    return base;
  }
  if (File(rawPath).existsSync()) {
    File(rawPath).copySync(dstPath);
    return base;
  }
  return null;
}

/// Ensures IDE TypeScript IntelliSense (`motolii-ui.d.ts` + `jsconfig.json`) exists in [ownFolder]
/// and scaffolds a ready-to-run starter Vism panel under `ownFolder/panels/`.
/// Returns `(name, path)` of the newly created `.js` file.
({String name, String path}) createVismPanelStarter({
  required String ownFolder,
  String shelvesFolder = '',
}) {
  final panelsDir = Directory('$ownFolder/panels')..createSync(recursive: true);
  // Copy `motolii-ui.d.ts` and `motolii-host.d.ts` and ensure `jsconfig.json`
  // includes both so VS Code / Cursor autocomplete works across Vism UI and expressions.
  if (shelvesFolder.isNotEmpty) {
    for (final dts in const ['motolii-ui.d.ts', 'motolii-host.d.ts']) {
      final srcDts = File('$shelvesFolder/$dts');
      final dstDts = File('$ownFolder/$dts');
      if (srcDts.existsSync()) {
        try {
          srcDts.copySync(dstDts.path);
        } catch (_) {}
      }
    }
  }
  final jsconfig = File('$ownFolder/jsconfig.json');
  if (!jsconfig.existsSync()) {
    jsconfig.writeAsStringSync(
      '{\n  "compilerOptions": { "checkJs": false },\n  "include": ["**/*.js", "motolii-ui.d.ts", "motolii-host.d.ts"]\n}\n',
    );
  }

  var index = 1;
  var name = 'My Vism';
  var target = File('${panelsDir.path}/$name.js');
  while (target.existsSync()) {
    index++;
    name = 'My Vism $index';
    target = File('${panelsDir.path}/$name.js');
  }
  target.writeAsStringSync(
    _vismStarterTemplate(name, shelvesFolder: shelvesFolder),
  );
  return (name: name, path: slashed(target.path));
}

String _vismStarterTemplate(String title, {String shelvesFolder = ''}) {
  if (shelvesFolder.isNotEmpty) {
    final tmpl = File('$shelvesFolder/templates/vism_starter.js');
    if (tmpl.existsSync()) {
      return tmpl.readAsStringSync().replaceAll('{{TITLE}}', title);
    }
  }
  return '''
// --title: $title
// --about: Custom Vism panel starter
// --acts: Selection
// --tone: accent
function render(ctx) {
  return ui.column([
    ui.shader(118, "metaball", { id: "canvas", time: ctx.time || 0, paramA: 0.65, paramB: 0.45 }),
    ui.button("Apply", "apply", { accent: true }),
  ]);
}
function onAction(action, ctx) { return {}; }
''';
}

/// Target shelf subfolder for a pack [kind].
String _rootForKind(String kind) => switch (kind) {
  'panel' => 'panels',
  'expression' => 'expressions',
  'create' => 'create',
  _ => 'effects',
};

/// Companion sidecar files beside [mainFile] (same stem: `.vs`, `.ui.js`, `.png`, `.webp`, `.jpg`, `.glb`, `.obj`, `.frag`).
List<File> companionFilesOf(String mainFile) {
  final file = File(mainFile);
  final dir = file.parent;
  final base = slashed(mainFile).split('/').last;
  final dot = base.lastIndexOf('.');
  final stem = dot > 0 ? base.substring(0, dot) : base;
  final companions = <File>[];
  for (final suffix in _companionSuffixes) {
    final candidate = File('${dir.path}/$stem$suffix');
    if (candidate.existsSync() &&
        slashed(candidate.path) != slashed(mainFile)) {
      companions.add(candidate);
    }
  }
  return companions;
}

/// Validates a relative path from a pack manifest (rejects traversal or unknown roots).
bool _isSafePackRelPath(String rel) {
  final norm = slashed(rel);
  if (norm.isEmpty || norm.startsWith('/') || norm.contains(':')) return false;
  final parts = norm.split('/');
  if (parts.length < 2) return false;
  if (!_allowedRoots.contains(parts.first)) return false;
  for (final seg in parts) {
    if (seg.isEmpty || seg == '.' || seg == '..') return false;
  }
  return true;
}

/// Creates a `.motoliipack` ZIP archive from [sourceFile] plus companion `.vs`/`.ui.js`/`.png` files and credits.
PackExportResult exportMotoliiPack({
  required String sourceFile,
  required String kind,
  required String outPath,
  String? name,
  String? author,
  String? license,
  String? source,
}) {
  final main = File(sourceFile);
  if (!main.existsSync()) {
    throw FileSystemException('Source file not found', sourceFile);
  }
  final destPath = isMotoliiPackPath(outPath)
      ? outPath
      : '$outPath$_vismExtension';
  final root = _rootForKind(kind);
  final mainBase = slashed(main.path).split('/').last;
  final stem = mainBase.contains('.')
      ? mainBase.substring(0, mainBase.lastIndexOf('.'))
      : mainBase;
  final packName = (name != null && name.trim().isNotEmpty)
      ? name.trim()
      : stem;
  final meta = shelfMetaOfFile(sourceFile);

  final stage = Directory.systemTemp.createTempSync('motolii_pack_out_');
  try {
    final targetDir = Directory('${stage.path}/$root')
      ..createSync(recursive: true);
    final relFiles = <String>[];
    for (final f in [main, ...companionFilesOf(sourceFile)]) {
      final fname = slashed(f.path).split('/').last;
      f.copySync('${targetDir.path}/$fname');
      relFiles.add('$root/$fname');
    }
    final presets = readPanelPresets(packName);
    if (presets.isNotEmpty) {
      File(
        '${stage.path}/presets.json',
      ).writeAsStringSync(const JsonEncoder.withIndent('  ').convert(presets));
    }
    final manifest = <String, Object?>{
      'version': _packVersion,
      'kind': kind,
      'name': packName,
      'author': author ?? meta?.author ?? '',
      'license': license ?? meta?.license ?? '',
      'source': source ?? meta?.source ?? '',
      'files': relFiles,
      if (presets.isNotEmpty) 'hasPresets': true,
    };
    File(
      '${stage.path}/motoliipack.json',
    ).writeAsStringSync(const JsonEncoder.withIndent('  ').convert(manifest));

    final destFile = File(destPath);
    if (FileSystemEntity.isDirectorySync(destPath)) {
      throw FileSystemException(
        'Export destination is an existing directory',
        destPath,
      );
    }
    destFile.parent.createSync(recursive: true);
    final tmpZip = File(
      '${destFile.path}.$pid.${DateTime.now().microsecondsSinceEpoch}.${identityHashCode(stage)}.part',
    );
    try {
      _zipDirectory(stage.path, tmpZip.path);
      tmpZip.renameSync(destFile.path);
    } catch (_) {
      try {
        if (tmpZip.existsSync()) tmpZip.deleteSync();
      } catch (_) {}
      rethrow;
    }
    return (
      path: slashed(destFile.path),
      name: packName,
      fileCount: relFiles.length,
    );
  } finally {
    try {
      stage.deleteSync(recursive: true);
    } catch (_) {}
  }
}

/// Imports a `.vism` / `.motoliipack` archive or a dropped 1-folder `.vism/` bundle
/// into [ownFolder] (`effects/`, `expressions/`, `panels/`, `create/`).
PackImportResult importMotoliiPack(
  String packPath, {
  required String ownFolder,
}) {
  final asDir = Directory(packPath);
  if (asDir.existsSync()) {
    return _importFolderBundle(asDir, ownFolder: ownFolder);
  }
  final packFile = File(packPath);
  if (!packFile.existsSync()) {
    throw FileSystemException('Pack file not found', packPath);
  }
  final stage = Directory.systemTemp.createTempSync('motolii_pack_in_');
  try {
    _unzipArchive(packFile.path, stage.path);
    return _importFolderBundle(
      stage,
      ownFolder: ownFolder,
      fallbackName: packPath,
    );
  } finally {
    try {
      stage.deleteSync(recursive: true);
    } catch (_) {}
  }
}

/// Offloads [exportMotoliiPack] (ZIP compression & file copying) to a worker isolate.
Future<PackExportResult> exportMotoliiPackAsync({
  required String sourceFile,
  required String kind,
  required String outPath,
  String? name,
  String? author,
  String? license,
  String? source,
}) => Isolate.run(
  () => exportMotoliiPack(
    sourceFile: sourceFile,
    kind: kind,
    outPath: outPath,
    name: name,
    author: author,
    license: license,
    source: source,
  ),
);

/// Offloads [importMotoliiPack] (ZIP extraction & file copying) to a worker isolate.
Future<PackImportResult> importMotoliiPackAsync(
  String packPath, {
  required String ownFolder,
}) async {
  final res = await Isolate.run(
    () => importMotoliiPack(packPath, ownFolder: ownFolder),
  );
  // Worker isolate may have merged panel presets on disk; drop main-isolate cache.
  invalidatePanelPresetsCache(res.name);
  return res;
}

bool _isInsideStageRoot(String realPath, String stageRoot) {
  final rootPrefix = stageRoot.endsWith('/') ? stageRoot : '$stageRoot/';
  final normReal = hostIsWindows ? realPath.toLowerCase() : realPath;
  final normPrefix = hostIsWindows ? rootPrefix.toLowerCase() : rootPrefix;
  return normReal.startsWith(normPrefix);
}

String _assertSafeStageFile(File file, String stageRoot, String label) {
  if (FileSystemEntity.isLinkSync(file.path)) {
    throw FormatException('Symlinks are not allowed for $label');
  }
  final real = slashed(file.resolveSymbolicLinksSync());
  if (!_isInsideStageRoot(real, stageRoot)) {
    throw FormatException('Unsafe path escaping pack root: $label');
  }
  return real;
}

String _sanitizePackBucketName(String raw) {
  final clean = raw
      .replaceAll(RegExp(r'[/\\:*?"<>|\r\n]+'), '_')
      .replaceAll('..', '_')
      .trim();
  return clean.isEmpty ? 'Pack' : clean;
}

PackImportResult _importFolderBundle(
  Directory stage, {
  required String ownFolder,
  String? fallbackName,
}) {
  final stageRoot = slashed(stage.resolveSymbolicLinksSync());
  final stagePrefixLen = stageRoot.endsWith('/')
      ? stageRoot.length
      : stageRoot.length + 1;
  final manifestFile = File('${stage.path}/motoliipack.json');
  if (!manifestFile.existsSync()) {
    // Plain 1-folder VST drop: infer kind and copy all bundled code + assets together.
    // Never follow symlinks so untrusted bundles cannot read arbitrary host files.
    final entries = <File>[];
    for (final e in stage.listSync(recursive: true, followLinks: false)) {
      if (e is Link) {
        throw FormatException('Symlinks are not allowed in bundle: ${e.path}');
      }
      if (e is! File) continue;
      if (slashed(e.path).split('/').last.startsWith('.')) continue;
      final real = slashed(e.resolveSymbolicLinksSync());
      if (!_isInsideStageRoot(real, stageRoot)) {
        throw FormatException('Unsafe path escaping bundle root: ${e.path}');
      }
      entries.add(e);
    }
    if (entries.isEmpty) {
      throw const FormatException('Invalid bundle folder: empty');
    }
    final hasShader = entries.any(
      (f) =>
          f.path.endsWith('.fs') ||
          f.path.endsWith('.wgsl') ||
          f.path.endsWith('.mat') ||
          f.path.endsWith('.vision') ||
          f.path.endsWith('.onnx') ||
          f.path.endsWith('.mjs'),
    );
    final hasUiCard = entries.any(
      (f) => f.path.endsWith('.ui.js') || slashed(f.path).endsWith('/ui.js'),
    );
    final isVismBundleDir =
        stage.path.toLowerCase().endsWith(_vismExtension) ||
        File('${stage.path}/vism.json').existsSync();
    final kind = hasShader ? 'effect' : (hasUiCard ? 'expression' : 'panel');
    final root = _rootForKind(kind);
    final rawName = slashed(fallbackName ?? stage.path).split('/').last;
    final bundleName =
        isVismBundleDir && !rawName.toLowerCase().endsWith(_vismExtension)
        ? '$rawName$_vismExtension'
        : rawName;
    final baseDestDir = isVismBundleDir
        ? '$ownFolder/$root/${_sanitizePackBucketName(bundleName)}'
        : '$ownFolder/$root';
    final installed = <String>[];
    for (final f in entries) {
      final real = slashed(f.resolveSymbolicLinksSync());
      final rel = real.substring(stagePrefixLen);
      if (rel.isEmpty ||
          rel.startsWith('/') ||
          rel.contains('..') ||
          rel.contains(':')) {
        continue;
      }
      final dest = File('$baseDestDir/$rel');
      dest.parent.createSync(recursive: true);
      f.copySync(dest.path);
      installed.add(slashed(dest.path));
    }
    return (name: bundleName, kind: kind, installedPaths: installed);
  }
  _assertSafeStageFile(manifestFile, stageRoot, 'motoliipack.json');
  final decoded = jsonDecode(manifestFile.readAsStringSync());
  if (decoded is! Map<String, dynamic>) {
    throw const FormatException('Invalid pack: manifest is not an object');
  }
  final version = decoded['version'];
  if (version is! int || version > _packVersion) {
    throw FormatException('Unsupported pack version: $version');
  }
  final rawFiles = decoded['files'];
  if (rawFiles is! List || rawFiles.isEmpty) {
    throw const FormatException('Invalid pack: no files listed');
  }
  final kind = '${decoded['kind'] ?? 'effect'}';
  final name = '${decoded['name'] ?? ''}'.trim();
  final installed = <String>[];
  String? creditRoot;
  for (final entry in rawFiles) {
    final rel = '$entry';
    if (!_isSafePackRelPath(rel)) {
      throw FormatException('Unsafe path in pack: $rel');
    }
    final src = File('${stage.path}/$rel');
    if (!src.existsSync()) {
      throw FormatException('Missing file in pack: $rel');
    }
    _assertSafeStageFile(src, stageRoot, rel);
    final dest = File('$ownFolder/$rel');
    dest.parent.createSync(recursive: true);
    src.copySync(dest.path);
    installed.add(slashed(dest.path));
    creditRoot ??= rel.split('/').first;
  }

  final author = '${decoded['author'] ?? ''}'.trim();
  final license = '${decoded['license'] ?? ''}'.trim();
  final source = '${decoded['source'] ?? ''}'.trim();
  if (creditRoot != null &&
      (author.isNotEmpty || license.isNotEmpty || source.isNotEmpty)) {
    _appendMetaCredit(
      '$ownFolder/$creditRoot/meta.yaml',
      name: name.isEmpty ? 'Pack' : name,
      author: author,
      license: license,
      source: source,
    );
  }
  final presetsFile = File('${stage.path}/presets.json');
  final resolvedName = _sanitizePackBucketName(
    name.isEmpty ? slashed(fallbackName ?? stage.path).split('/').last : name,
  );
  if (presetsFile.existsSync()) {
    _assertSafeStageFile(presetsFile, stageRoot, 'presets.json');
    try {
      final rawPresets = jsonDecode(presetsFile.readAsStringSync());
      if (rawPresets is Map) {
        mergePanelPresets(resolvedName, {
          for (final e in rawPresets.entries) e.key.toString(): e.value,
        });
      }
    } catch (_) {}
  }
  return (name: resolvedName, kind: kind, installedPaths: installed);
}

void _appendMetaCredit(
  String metaPath, {
  required String name,
  required String author,
  required String license,
  required String source,
}) {
  final file = File(metaPath);
  final existing = file.existsSync() ? file.readAsStringSync() : '';
  final key = '${_yamlQuote(name)}:';
  if (existing.contains(key)) return;
  final buf = StringBuffer(existing);
  if (existing.isNotEmpty && !existing.endsWith('\n')) buf.writeln();
  buf.writeln(key);
  if (author.isNotEmpty) buf.writeln('  author: ${_yamlQuote(author)}');
  if (license.isNotEmpty) buf.writeln('  license: ${_yamlQuote(license)}');
  if (source.isNotEmpty) buf.writeln('  source: ${_yamlQuote(source)}');
  buf.writeln('  origin: community');
  fileKeep(file, buf.toString());
}

String _yamlQuote(String s) => jsonEncode(s);

const _maxPackZipEntries = 2000;
const _maxPackUncompressedBytes = 256 * 1024 * 1024;

void _zipDirectory(String sourceDir, String zipPath) {
  final srcDir = Directory(sourceDir).absolute;
  final absZip = File(zipPath).absolute.path;
  final archive = Archive();
  for (final entity in srcDir.listSync(recursive: true, followLinks: false)) {
    if (entity is! File) continue;
    final rel = slashed(p.relative(entity.path, from: srcDir.path));
    archive.addFile(ArchiveFile.bytes(rel, entity.readAsBytesSync()));
  }
  final out = OutputFileStream(absZip);
  try {
    ZipEncoder().encodeStream(archive, out);
  } finally {
    out.closeSync();
  }
}

class _BoundedZipOutput extends OutputFileStream {
  _BoundedZipOutput(String path, this._totalOut, this._onBytes)
    : super.withFileHandle(FileHandle(path, mode: FileAccess.write));

  final int Function() _totalOut;
  final void Function(int delta) _onBytes;
  int crc32 = 0;

  void _account(int n) {
    if (n <= 0) return;
    if (_totalOut() + n > _maxPackUncompressedBytes) {
      throw const FormatException('Zip pack uncompressed size exceeds limit');
    }
    _onBytes(n);
  }

  @override
  void writeByte(int value) {
    _account(1);
    crc32 = getCrc32([value], crc32);
    super.writeByte(value);
  }

  @override
  void writeRange(Uint8List bytes, int start, int end) {
    final len = end - start;
    _account(len);
    if (len > 0) {
      crc32 = getCrc32(Uint8List.sublistView(bytes, start, end), crc32);
    }
    super.writeRange(bytes, start, end);
  }

  @override
  void writeBytes(List<int> bytes, {int? length}) {
    final len = length ?? bytes.length;
    _account(len);
    if (len > 0) {
      final slice = (len == bytes.length)
          ? bytes
          : (bytes is Uint8List
                ? Uint8List.sublistView(bytes, 0, len)
                : bytes.sublist(0, len));
      crc32 = getCrc32(slice, crc32);
    }
    super.writeBytes(bytes, length: len);
  }

  @override
  void writeZeros(int count) {
    _account(count);
    if (count > 0) {
      final zeros = Uint8List(count < 65536 ? count : 65536);
      var rem = count;
      while (rem > 0) {
        final step = rem < zeros.length ? rem : zeros.length;
        crc32 = getCrc32(
          step == zeros.length ? zeros : Uint8List.sublistView(zeros, 0, step),
          crc32,
        );
        rem -= step;
      }
    }
    super.writeZeros(count);
  }
}

/// Extracts [zipPath] into [destDir] using `package:archive`, enforcing entry-count,
/// symlink, Zip-Slip, streaming CRC32, and streaming real decompressed byte limits identically across OSes.
void _unzipArchive(String zipPath, String destDir) {
  final file = File(zipPath).absolute;
  if (file.lengthSync() > _maxPackUncompressedBytes) {
    throw const FormatException('Zip pack exceeds maximum allowed size');
  }
  final absDest = Directory(destDir).absolute;
  absDest.createSync(recursive: true);
  final destRoot = p.normalize(absDest.path);

  final input = InputFileStream(file.path);
  try {
    final Archive archive;
    try {
      // verify: false avoids full-archive RAM decompression before our entry-count
      // and streaming byte caps run; CRC32 is verified per-entry while streaming below.
      archive = ZipDecoder().decodeStream(input, verify: false);
    } on ArchiveException catch (e) {
      throw FormatException('Invalid zip pack: $e');
    }
    if (archive.length > _maxPackZipEntries) {
      throw const FormatException('Too many entries in zip pack');
    }
    var totalOut = 0;
    for (final entry in archive) {
      final rawName = entry.name;
      if (entry.isSymbolicLink || ((entry.mode & 0xF000) == 0xA000)) {
        throw FormatException('Symlinks are not allowed in pack: $rawName');
      }
      final norm = rawName.replaceAll(r'\', '/');
      if (norm.contains('\x00') ||
          norm.startsWith('/') ||
          RegExp(r'^[A-Za-z]:').hasMatch(norm)) {
        throw FormatException('Unsafe zip entry: $rawName');
      }
      final segments = <String>[];
      for (final seg in norm.split('/')) {
        if (seg.isEmpty || seg == '.') continue;
        if (seg == '..') {
          throw FormatException('Unsafe zip entry: $rawName');
        }
        segments.add(seg);
      }
      if (segments.isEmpty) continue;
      final targetPath = p.normalize(p.joinAll([destRoot, ...segments]));
      if (!p.isWithin(destRoot, targetPath)) {
        throw FormatException('Unsafe zip entry: $rawName');
      }
      if (entry.isDirectory || norm.endsWith('/')) {
        Directory(targetPath).createSync(recursive: true);
        continue;
      }
      File(targetPath).parent.createSync(recursive: true);
      final out = _BoundedZipOutput(
        targetPath,
        () => totalOut,
        (delta) => totalOut += delta,
      );
      try {
        entry.writeContent(out);
        if (entry.crc32 != null && out.crc32 != entry.crc32) {
          throw FormatException('Corrupt zip entry "$rawName": CRC32 mismatch');
        }
      } on ArchiveException catch (e) {
        throw FormatException('Corrupt zip entry "$rawName": $e');
      } finally {
        out.closeSync();
      }
    }
  } finally {
    input.closeSync();
  }
}
