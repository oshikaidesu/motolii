// Offline-first Markdown guide translation with code-span protection, disk caching,
// and Bergamot (Firefox Translations) CLI + Mozilla model auto-download.
import 'dart:async' show TimeoutException;
import 'dart:convert' show ByteConversionSinkBase, jsonDecode, jsonEncode, utf8;
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data' show BytesBuilder, Uint8List;
import 'dart:ui' show PlatformDispatcher;

import 'package:crypto/crypto.dart' show sha256;
import 'package:motolii/storage/io/host_platform.dart' show userCacheFolder;
import 'package:motolii/storage/io/json_file.dart' show fileKeep;
import 'package:motolii/storage/io/safe_http.dart' show fetchBoundedBytes;
import 'package:motolii/storage/project/window_settings.dart' show WindowFile;

/// Result of attempting to translate a Markdown guide.
typedef GuideTranslateResult = ({String? text, String? error, bool needsModel});

/// Pluggable translation backend (defaults to offline Bergamot CLI).
typedef GuideTranslateBackend = Future<GuideTranslateResult> Function(
  String text,
  String fromLang,
  String toLang,
  String modelDir,
);

/// Protects fenced code blocks, inline code spans, and markdown link targets so NMT
/// never corrupts parameter names, identifiers, or URLs.
({String masked, List<String> slots}) protectMarkdown(String md) {
  final slots = <String>[];
  String hold(String raw) {
    final idx = slots.length;
    slots.add(raw);
    return '__C${idx}__';
  }

  // 1. Fenced code blocks (``` ... ```)
  var out = md.replaceAllMapped(
    RegExp(r'```[\s\S]*?```', multiLine: true),
    (m) => hold(m.group(0)!),
  );
  // 2. Inline code (`...`)
  out = out.replaceAllMapped(RegExp(r'`[^`\n]+`'), (m) => hold(m.group(0)!));
  // 3. Link URLs in [label](url) -> keep label translatable, protect (url)
  out = out.replaceAllMapped(
    RegExp(r'\]\(([^)\s]+)\)'),
    (m) => '](${hold(m.group(1)!)})',
  );
  return (masked: out, slots: slots);
}

/// Restores placeholders produced by [protectMarkdown], tolerating minor spacing changes from NMT.
String restoreMarkdown(String text, List<String> slots) {
  if (slots.isEmpty) return text;
  return text.replaceAllMapped(
    RegExp(r'_{1,2}\s*C\s*(\d+)\s*_{1,2}', caseSensitive: false),
    (m) {
      final idx = int.tryParse(m.group(1) ?? '');
      if (idx == null || idx < 0 || idx >= slots.length) return m.group(0)!;
      return slots[idx];
    },
  );
}

/// Fast local heuristic language detection for technical Markdown guides.
String detectGuideLanguage(String text) {
  final cleaned = protectMarkdown(text).masked;
  final jpKana = RegExp(r'[\u3040-\u309F\u30A0-\u30FF]')
      .allMatches(cleaned)
      .length;
  if (jpKana >= 2) return 'ja';
  final hangul = RegExp(r'[\uAC00-\uD7AF]').allMatches(cleaned).length;
  if (hangul >= 2) return 'ko';
  final cjk = RegExp(r'[\u4E00-\u9FFF]').allMatches(cleaned).length;
  if (cjk >= 4) return 'zh';
  return 'en';
}

String _cacheHashHex(String s) =>
    sha256.convert(utf8.encode(s)).toString().substring(0, 24);

final _langCodePattern = RegExp(r'^[a-z]{2,3}$');
final _safeModelFilenamePattern = RegExp(r'^[A-Za-z0-9._-]+$');

String _requireLangCode(String raw) {
  final code = raw.trim().toLowerCase();
  if (!_langCodePattern.hasMatch(code)) {
    throw FormatException('Invalid language code: "$raw"');
  }
  return code;
}

class _BoundedByteSink extends ByteConversionSinkBase {
  _BoundedByteSink(this._maxBytes);

  final int _maxBytes;
  final BytesBuilder _builder = BytesBuilder(copy: false);

  @override
  void add(List<int> chunk) {
    if (_builder.length + chunk.length > _maxBytes) {
      throw FormatException('Decompressed file exceeds $_maxBytes byte limit');
    }
    _builder.add(chunk);
  }

  @override
  void addSlice(List<int> chunk, int start, int end, bool isLast) {
    final len = end - start;
    if (_builder.length + len > _maxBytes) {
      throw FormatException('Decompressed file exceeds $_maxBytes byte limit');
    }
    if (start == 0 && end == chunk.length) {
      _builder.add(chunk);
    } else {
      _builder.add(chunk.sublist(start, end));
    }
  }

  @override
  void close() {}

  Uint8List takeBytes() => _builder.takeBytes();
}

/// Decodes gzip [compressed] while enforcing an upper bound on expanded bytes
/// mid-stream to prevent OOM from gzip bombs.
List<int> _boundedGunzip(List<int> compressed, {required int maxBytes}) {
  final outSink = _BoundedByteSink(maxBytes);
  final inSink = gzip.decoder.startChunkedConversion(outSink);
  inSink.add(compressed);
  inSink.close();
  return outSink.takeBytes();
}

void _writeDownloadedModelFile(String dest, List<int> rawBytes, bool isGz) {
  final bytes = isGz
      ? _boundedGunzip(rawBytes, maxBytes: 256 * 1024 * 1024)
      : rawBytes;
  final tmp = File('$dest.$pid.part');
  try {
    tmp.writeAsBytesSync(bytes, flush: true);
    tmp.renameSync(dest);
  } finally {
    if (tmp.existsSync()) {
      try {
        tmp.deleteSync();
      } catch (_) {}
    }
  }
}

/// App-wide language options shared by Settings and offline guide translation.
const supportedAppLanguages = <(String code, String label)>[
  ('auto', 'Auto'),
  ('en', 'English'),
  ('ja', '日本語'),
  ('ko', '한국어'),
  ('zh', '中文'),
  ('es', 'Español'),
  ('fr', 'Français'),
  ('de', 'Deutsch'),
];

/// Translates Markdown guides offline using Bergamot with local caching.
class GuideTranslator {
  GuideTranslator._();

  /// Test override for [autoTranslate]. Null reads [WindowFile.autoTranslate].
  static bool? autoTranslateOverride;

  /// When true, guides written in a language other than the configured language translate on open.
  static bool get autoTranslate =>
      autoTranslateOverride ?? WindowFile.autoTranslate;
  static set autoTranslate(bool v) => autoTranslateOverride = v;

  /// Test override for target language (e.g. `'ja'`). Null reads [WindowFile.language] then OS locale.
  static String? targetLocaleOverride;

  /// Pluggable backend (defaults to offline [bergamotBackend]; overrideable in tests).
  static GuideTranslateBackend backend = bergamotBackend;

  /// Current target language code (2-letter ISO 639-1, e.g. `'ja'`, `'en'`).
  static String targetLanguage() {
    final saved = WindowFile.language?.trim();
    final raw =
        targetLocaleOverride ??
        (saved != null && saved.isNotEmpty && saved != 'auto'
            ? saved
            : PlatformDispatcher.instance.locale.languageCode);
    final code = raw.trim().toLowerCase();
    return code.isEmpty ? 'en' : code.split(RegExp(r'[-_]')).first;
  }

  /// Test override for [cacheDir]. Null uses the host user cache folder.
  static String? cacheDirOverride;

  /// Root directory for cached translated Markdown files.
  static String cacheDir() =>
      cacheDirOverride ?? '$userCacheFolder/translations';

  /// Root directory for offline Bergamot language-pair models (`<from>-<to>/`).
  static String modelsDir() => '$userCacheFolder/models/bergamot';

  /// Directory for a specific pair (e.g. `en-ja`).
  static String pairModelDir(String fromLang, String toLang) =>
      '${modelsDir()}/${_requireLangCode(fromLang)}-${_requireLangCode(toLang)}';

  /// Optional engine root directory supplied by the app layer (e.g. parent of shelves).
  static String? repoRootOverride;

  /// Locates the standalone `bergamot` executable built by `engine/deps/bergamot.sh`.
  static String? findBergamotBinary() {
    final exe = Platform.isWindows ? 'bergamot.exe' : 'bergamot';
    final exeDir = File(Platform.resolvedExecutable).parent.absolute;
    final candidates = <String>[
      if (repoRootOverride != null) ...[
        '$repoRootOverride/out/$exe',
        '$repoRootOverride/engine/out/$exe',
      ],
      '${exeDir.parent.path}/Resources/engine/out/$exe',
      '${exeDir.path}/engine/out/$exe',
    ];
    for (final c in candidates) {
      if (File(c).existsSync()) return File(c).absolute.path;
    }
    // Walk up from cwd and the macOS/Windows/Linux executable bundle (e.g. app/build/macos/.../Motolii.app/Contents/MacOS).
    for (final start in [Directory.current.absolute, exeDir]) {
      var d = start;
      for (var i = 0; i < 10; i++) {
        final hit = File('${d.path}/engine/out/$exe');
        if (hit.existsSync()) return hit.absolute.path;
        if (d.parent.path == d.path) break;
        d = d.parent;
      }
    }
    return null;
  }

  /// True when the Bergamot model files and `config.yml` for [fromLang]→[toLang] are on disk.
  static bool hasLocalModel(String fromLang, String toLang) {
    final dir = Directory(pairModelDir(fromLang, toLang));
    if (!dir.existsSync()) return false;
    return File('${dir.path}/config.yml').existsSync();
  }

  /// Default offline Bergamot CLI translation backend.
  static Future<GuideTranslateResult> bergamotBackend(
    String text,
    String fromLang,
    String toLang,
    String modelDir,
  ) async {
    final bin = findBergamotBinary();
    if (bin == null) {
      return (
        text: null,
        error: 'Run ./engine/deps/bergamot.sh to enable offline translation.',
        needsModel: false,
      );
    }
    final config = File('$modelDir/config.yml');
    if (!config.existsSync()) {
      return (text: null, error: null, needsModel: true);
    }
    try {
      // Preserve Markdown structure: headings, bullet/numbered prefixes, and
      // `- **Param Name**: ` parameter labels stay aligned with Inspector slider names.
      final lines = text.replaceAll('\r\n', '\n').split('\n');
      final prefixes = <String>[];
      final bodies = <String>[];
      final paramLine = RegExp(r'^(\s*[-*+]\s+\*\*[^*\n]+\*\*:\s*)');
      final linePrefix = RegExp(r'^(\s*(?:#{1,6}\s+|[-*+]\s+|\d+\.\s+))');
      for (final line in lines) {
        final pm = paramLine.firstMatch(line);
        if (pm != null) {
          prefixes.add(pm.group(1)!);
          bodies.add(line.substring(pm.end).replaceAll('**', ''));
          continue;
        }
        final m = linePrefix.firstMatch(line);
        if (m != null) {
          prefixes.add(m.group(1)!);
          bodies.add(line.substring(m.end).replaceAll('**', ''));
        } else {
          prefixes.add('');
          bodies.add(line.replaceAll('**', ''));
        }
      }
      final nonEmptyIdx = <int>[
        for (var i = 0; i < bodies.length; i++)
          if (bodies[i].trim().isNotEmpty &&
              !RegExp(r'^__C\d+__$').hasMatch(bodies[i].trim()))
            i,
      ];
      if (nonEmptyIdx.isEmpty) {
        return (text: text, error: null, needsModel: false);
      }
      final proc = await Process.start(bin, [
        '--model-config-paths',
        config.path,
      ]);
      // Drain stdout and stderr concurrently while writing stdin so a verbose
      // stderr or large payload can never deadlock pipe buffers.
      final stdoutFuture = utf8.decodeStream(proc.stdout);
      final stderrFuture = utf8.decodeStream(proc.stderr);
      final payload = [for (final i in nonEmptyIdx) bodies[i]].join('\n');
      try {
        proc.stdin.writeln(payload);
        await proc.stdin.close();
      } catch (_) {}
      const runTimeout = Duration(seconds: 60);
      final List<String> streams;
      final int code;
      try {
        streams = await Future.wait([stdoutFuture, stderrFuture])
            .timeout(runTimeout);
        code = await proc.exitCode.timeout(const Duration(seconds: 5));
      } on TimeoutException {
        proc.kill(ProcessSignal.sigkill);
        return (
          text: null,
          error: 'bergamot timed out after ${runTimeout.inSeconds}s',
          needsModel: false,
        );
      }
      final [stdoutText, stderrText] = streams;
      if (code != 0) {
        return (
          text: null,
          error: stderrText.trim().isNotEmpty
              ? stderrText.trim()
              : 'bergamot exited with code $code',
          needsModel: false,
        );
      }
      final translatedLines = stdoutText
          .replaceAll('\r\n', '\n')
          .trimRight()
          .split('\n');
      final outLines = List<String>.of(lines);
      for (
        var k = 0;
        k < nonEmptyIdx.length && k < translatedLines.length;
        k++
      ) {
        final i = nonEmptyIdx[k];
        outLines[i] = '${prefixes[i]}${translatedLines[k]}';
      }
      return (text: outLines.join('\n'), error: null, needsModel: false);
    } catch (e) {
      return (
        text: null,
        error: 'Offline translation failed: $e',
        needsModel: false,
      );
    }
  }

  /// Translates [markdown] from [fromLang] to [toLang], preserving code spans and caching on disk.
  static Future<GuideTranslateResult> translateMarkdown(
    String markdown, {
    String? fromLang,
    String? toLang,
  }) async {
    final rawSrc = (fromLang ?? detectGuideLanguage(markdown))
        .trim()
        .toLowerCase();
    final rawDst = (toLang ?? targetLanguage()).trim().toLowerCase();
    if (!_langCodePattern.hasMatch(rawSrc) ||
        !_langCodePattern.hasMatch(rawDst)) {
      return (
        text: null,
        error: 'Invalid language pair: $rawSrc->$rawDst',
        needsModel: false,
      );
    }
    final src = rawSrc;
    final dst = rawDst;
    if (markdown.trim().isEmpty || src == dst) {
      return (text: markdown, error: null, needsModel: false);
    }

    final key = _cacheHashHex('$src->$dst\n$markdown');
    final cacheFile = File('${cacheDir()}/${src}_$dst/$key.md');
    if (cacheFile.existsSync()) {
      try {
        return (
          text: cacheFile.readAsStringSync(),
          error: null,
          needsModel: false,
        );
      } catch (_) {}
    }

    final modelDir = pairModelDir(src, dst);
    final protected = protectMarkdown(markdown);
    final res = await backend(protected.masked, src, dst, modelDir);
    if (res.text == null || res.text!.isEmpty) return res;

    final restored = restoreMarkdown(res.text!, protected.slots);
    try {
      fileKeep(cacheFile, restored);
    } catch (_) {}
    return (text: restored, error: null, needsModel: false);
  }

  static const _mozillaRegistryUrl =
      'https://storage.googleapis.com/moz-fx-translations-data--303e-prod-translations-data/db/models.json';
  static const _mozillaBucketBase =
      'https://storage.googleapis.com/moz-fx-translations-data--303e-prod-translations-data/';

  /// Downloads and gunzips a Mozilla Firefox Translations (Bergamot) model pair and writes `config.yml`.
  static Future<String?> downloadModel(String fromLang, String toLang) async {
    final src = fromLang.trim().toLowerCase();
    final dst = toLang.trim().toLowerCase();
    if (!_langCodePattern.hasMatch(src) || !_langCodePattern.hasMatch(dst)) {
      return 'Invalid language pair: $fromLang-$toLang';
    }
    final pair = '$src-$dst';
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    try {
      final regRes = await fetchBoundedBytes(
        Uri.parse(_mozillaRegistryUrl),
        client: client,
        maxBytes: 8 * 1024 * 1024,
        timeout: const Duration(seconds: 30),
        httpsOnly: true,
      );
      if (regRes.error != null || regRes.bytes == null) {
        return 'Model registry fetch failed: ${regRes.error}';
      }
      final decoded = jsonDecode(utf8.decode(regRes.bytes!));
      final parsed = extractPairModelSpec(decoded, src, dst);
      if (parsed == null) {
        return 'No offline Bergamot model found for $pair';
      }
      final baseUri = Uri.tryParse(parsed.baseUrl);
      if (baseUri == null || baseUri.scheme.toLowerCase() != 'https') {
        return 'Invalid model base URL: ${parsed.baseUrl}';
      }
      final outDir = Directory(pairModelDir(src, dst))
        ..createSync(recursive: true);
      final saved = <String, String>{};
      for (final entry in parsed.files.entries) {
        final role = entry.key;
        final relUrl = entry.value;
        final uri =
            relUrl.startsWith('http://') || relUrl.startsWith('https://')
            ? Uri.tryParse(relUrl)
            : baseUri.resolve(relUrl);
        if (uri == null || uri.scheme.toLowerCase() != 'https') {
          return 'Invalid download URL for $role';
        }
        final res = await fetchBoundedBytes(
          uri,
          client: client,
          maxBytes: 120 * 1024 * 1024,
          timeout: const Duration(seconds: 120),
          httpsOnly: true,
        );
        if (res.error != null || res.bytes == null) {
          return 'Failed downloading $role (${res.error})';
        }
        final rawName = uri.pathSegments.isNotEmpty
            ? uri.pathSegments.last
            : '';
        final isGz = rawName.endsWith('.gz');
        final outName = isGz
            ? rawName.substring(0, rawName.length - 3)
            : rawName;
        if (outName.isEmpty ||
            outName == '.' ||
            outName == '..' ||
            !_safeModelFilenamePattern.hasMatch(outName)) {
          return 'Unsafe model filename for $role: "$rawName"';
        }
        final dest = '${outDir.path}/$outName';
        final rawBytes = res.bytes!;
        await Isolate.run(
          () => _writeDownloadedModelFile(dest, rawBytes, isGz),
        );
        saved[role] = dest;
      }
      final modelPath = saved['model'];
      final srcVocab = saved['srcVocab'] ?? saved['vocab'];
      final trgVocab = saved['trgVocab'] ?? saved['vocab'];
      final shortlist = saved['lexicalShortlist'];
      if (modelPath == null || srcVocab == null || trgVocab == null) {
        return 'Incomplete model files for $pair';
      }
      final yml = StringBuffer()
        ..writeln('bergamot-mode: native')
        ..writeln('models:')
        ..writeln('  - ${jsonEncode(modelPath)}')
        ..writeln('vocabs:')
        ..writeln('  - ${jsonEncode(srcVocab)}')
        ..writeln('  - ${jsonEncode(trgVocab)}')
        ..writeln('beam-size: 1')
        ..writeln('normalize: 1.0')
        ..writeln('word-penalty: 0')
        ..writeln('max-length-break: 128')
        ..writeln('mini-batch-words: 1024')
        ..writeln('workspace: 128')
        ..writeln('max-length-factor: 2.0')
        ..writeln('skip-cost: true')
        ..writeln('cpu-threads: 2')
        ..writeln('quiet: true')
        ..writeln('quiet-translation: true')
        ..writeln('gemm-precision: int8shiftAlphaAll')
        ..writeln('alignment: soft');
      if (shortlist != null) {
        yml
          ..writeln('shortlist:')
          ..writeln('  - ${jsonEncode(shortlist)}')
          ..writeln('  - false');
      }
      fileKeep(File('${outDir.path}/config.yml'), yml.toString());
      return null;
    } catch (e) {
      return 'Model download failed: $e';
    } finally {
      client.close(force: true);
    }
  }

  /// Parses Mozilla's `models.json` registry (`baseUrl` + `models["en-ja"]` list), preferring `Release` builds.
  static ({String baseUrl, Map<String, String> files})? extractPairModelSpec(
    Object? registry,
    String fromLang,
    String toLang,
  ) {
    if (registry is! Map) return null;
    final rawBase =
        registry['baseUrl'] is String &&
            (registry['baseUrl'] as String).isNotEmpty
        ? registry['baseUrl'] as String
        : _mozillaBucketBase;
    final baseUrl = rawBase.endsWith('/') ? rawBase : '$rawBase/';
    final pair = '${fromLang.toLowerCase()}-${toLang.toLowerCase()}';
    final models = registry['models'];
    List<dynamic>? candidates;
    if (models is Map && models[pair] is List) {
      candidates = models[pair] as List;
    } else if (models is List) {
      candidates = [
        for (final m in models)
          if (m is Map &&
              '${m['sourceLanguage'] ?? m['fromLang'] ?? ''}'.toLowerCase() ==
                  fromLang.toLowerCase() &&
              '${m['targetLanguage'] ?? m['toLang'] ?? ''}'.toLowerCase() ==
                  toLang.toLowerCase())
            m,
      ];
    }
    if (candidates == null || candidates.isEmpty) return null;
    Map<dynamic, dynamic>? chosen;
    for (final c in candidates) {
      if (c is Map && c['releaseStatus'] == 'Release') {
        chosen = c;
        break;
      }
    }
    chosen ??= candidates.whereType<Map>().firstOrNull;
    final files = chosen?['files'];
    if (files is! Map) return null;
    final out = <String, String>{};
    for (final role in const [
      'model',
      'lexicalShortlist',
      'vocab',
      'srcVocab',
      'trgVocab',
    ]) {
      final entry = files[role];
      if (entry is Map &&
          entry['path'] is String &&
          (entry['path'] as String).isNotEmpty) {
        out[role] = entry['path'] as String;
      } else if (entry is String && entry.isNotEmpty) {
        out[role] = entry;
      }
    }
    if (!out.containsKey('model')) return null;
    return (baseUrl: baseUrl, files: out);
  }
}
