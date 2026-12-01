// Adding an effect or expression from a layer to the shelf under a name the user chooses ("Add to shelf" on the
// card's code, effect_code.dart), and renaming one added that way from its tile's menu.
// What is added belongs to the user: it goes in their own folder (motoliiOwn), never in the library's (engine/).
// An effect (.fs, .wgsl) goes in effects/, where the Effects shelf reads the user's effects (doc_folders).
// An expression (a .js with each()) goes in expressions/, the Expression group's folder. The engine also reads it
// as a motion, but Create shows it only once, as the user's (dock_make_expressions.dart).
// Nothing is overwritten: a name already on the shelf, or an existing file of that name, is refused.
// A rename writes the name beside the file (<file>.name, as pasted code does: CodeFile.rename in dock/create/code_file.dart).
// The file stays where it is, so documents that use it still find it.
import 'package:motolii/storage/host_platform.dart' show isRooted;
import 'package:motolii/bridge/engine_paths.dart'
    show motoliiOwn, motoliiShelves;
import 'package:motolii/storage/disk.dart' show existsFile;
import 'package:motolii/storage/folder_entries.dart' show folderThere;
import 'package:motolii/storage/folder_files.dart' show filesIn;
import 'package:motolii/storage/script_files.dart' show linesOf, filesUnder;
import 'package:motolii/storage/shelf/shelf_disk.dart';
import 'package:motolii/storage/text_file.dart' show readTextNow;
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/bridge/motolii_shelves.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

String get _ownEffects => '$motoliiOwn/effects';
String get _ownExpressions => '$motoliiOwn/expressions';
String get _ownPrograms => '$motoliiOwn/programs';

/// Returns the file's extension, preserving compound suffixes like `.tgpu.js`.
String _shelfFileExt(String file) {
  final slash = file.lastIndexOf('/');
  final name = slash >= 0 ? file.substring(slash + 1) : file;
  final lower = name.toLowerCase();
  if (lower.endsWith('.tgpu.js')) return name.substring(name.length - 8);
  final dot = name.lastIndexOf('.');
  return dot > 0 ? name.substring(dot) : '';
}

/// A .js with each(), or a pen's CSS. TypeGPU shaders (`.tgpu.js`) are effects, not expressions.
bool shelfIsExpression(String file) {
  final lower = file.toLowerCase();
  if (lower.endsWith('.tgpu.js')) return false;
  return lower.endsWith('.js') || lower.endsWith('.css');
}

/// Destination shelf bucket for a temporary code file:
/// - `'effects'` for shaders (`.fs`, `.wgsl`, `.tgpu.js`)
/// - `'expressions'` for `.css` or `.js` with `function each(...)`
/// - `'code'` for standalone `.js` sketches (e.g. 2D p5.js HUDs)
String shelfBucketForCode(String file, String code) {
  final lower = file.toLowerCase();
  if (lower.endsWith('.tgpu.js')) return 'effects';
  if (lower.endsWith('.css')) return 'expressions';
  if (lower.endsWith('.js')) {
    return RegExp(r'\bfunction\s+each\b').hasMatch(code)
        ? 'expressions'
        : 'code';
  }
  return 'effects';
}

/// Human-readable destination shelf label for [shelfBucketForCode].
String shelfLabelForBucket(String bucket) => switch (bucket) {
  'expressions' => 'Create · Expression',
  'code' => 'Create · Code',
  _ => 'Effects',
};

/// The display name the user gave this file, or null.
String? shelfNamed(String file) {
  if (!shelfAdded(file)) return null;
  return shelfSidecarText(file)?.trim();
}

/// Whether the user added this file (library files cannot be renamed).
bool shelfAdded(String file) =>
    file.startsWith('$_ownEffects/') || file.startsWith('$_ownExpressions/');

/// The .name sidecar path beside [file].
String shelfSidecarPath(String file) {
  final dot = file.lastIndexOf('.');
  final slash = file.lastIndexOf('/');
  return '${dot > slash ? file.substring(0, dot) : file}.name';
}

/// The name kept beside [file], or null when there is none.
String? shelfSidecarText(String file) {
  final p = shelfSidecarPath(file);
  return existsFile(p) ? readTextNow(p) : null;
}

/// Writes [text] as the name kept beside [file].
void shelfSidecarWrite(String file, String text) =>
    writeText(shelfSidecarPath(file), text);

/// Shelf items matching [query], best first. Items below [least] are dropped.
List<String> nearShelfItems(
  WorkspaceController ws,
  String query,
  Iterable<(String, String, String)> items, {
  double least = 0,
  int limit = 24,
}) => ws.inside?.find(query, items, least: least, limit: limit) ?? const [];

/// Removes the name kept beside [file], if there is one.
void shelfSidecarDelete(String file) {
  final p = shelfSidecarPath(file);
  if (existsFile(p)) deleteFile(p);
}

/// The user's expressions as (name, file), sorted. Name: sidecar → header → filename.
List<(String, String)> shelfExpressions() {
  final dir = _ownExpressions;
  return [
    for (final f in filesIn(dir).where(shelfIsExpression))
      (
        shelfNamed(f) ??
            _headName(f) ??
            f.split('/').last.replaceFirst(RegExp(r'\.js$'), ''),
        f,
      ),
  ]..sort((a, b) => a.$1.toLowerCase().compareTo(b.$1.toLowerCase()));
}

/// The name in the file's first line ("// Repeater: …"), or null if there is none.
String? _headName(String file) {
  try {
    final first = linesOf(file).firstOrNull ?? '';
    return first.startsWith('// ') && first.contains(':')
        ? first.substring(3, first.indexOf(':'))
        : null;
  } catch (_) {
    return null;
  }
}

/// Names already on the Effects shelf. Empty when no project is open.
Set<String> shelfTakenNames(WorkspaceController ws) {
  final m = ws.inside;
  if (m == null) return const {};
  return {
    'Empty',
    for (final l in [m.layerEffects, m.presets]) ...l.map((e) => e.$1),
    for (final (n, f) in m.effects) shelfNamed(f) ?? n,
  };
}

/// Why [name] is invalid, or '' if it can be used.
String _whyNot(String name, Iterable<String> taken) {
  if (name.isEmpty) return 'Give it a name';
  if (name.startsWith('.') || RegExp(r'[/\\:~\t\n]').hasMatch(name)) {
    return 'A name without / \\ : ~ or a leading dot';
  }
  if (taken.any((t) => t.toLowerCase() == name.toLowerCase())) {
    return '"$name" is already on the shelf';
  }
  return '';
}

/// Adds [code] to the shelf as [name]. Returns '' on success or the reason it failed.
String shelfAdd(
  WorkspaceController ws,
  String from,
  String code,
  String name,
  Iterable<String> taken,
) {
  name = name.trim();
  if (_whyNot(name, taken) case final why when why.isNotEmpty) return why;
  final ext = _shelfFileExt(from);
  final expression = shelfIsExpression(from);
  final dir = expression ? _ownExpressions : _ownEffects,
      file = '$dir/$name$ext';
  // Neither the user's folder nor the library is overwritten. Library is searched recursively.
  final library = '$motoliiShelves/effects';
  if (existsFile(file) ||
      (!expression &&
          folderThere(library) &&
          filesUnder(
            library,
            recursive: true,
          ).any((p) => p.endsWith('/$name$ext')))) {
    return '"$name$ext" is already there';
  }
  makeFolder(dir);
  // ISF uses filename; other formats use first-line title.
  if (ext != '.fs') {
    final lines = code.split('\n'), first = lines.first;
    final head =
        first.startsWith('// ') &&
        first.contains(':') &&
        !first.startsWith('// --');
    code = head
        ? [
            '// $name${first.substring(first.indexOf(':'))}',
            ...lines.skip(1),
          ].join('\n')
        : '// $name:\n$code';
  }
  writeText(file, code);
  _beside(from, name + ext, dir);
  ws.inside?.forgetFolders();
  ws.reread();
  return '';
}

/// Promotes a temporary (agent/session) code file on [layer] (in [slot]:
/// `'fx'`, `'script'`, or `'file'`) to the user's permanent shelf under [name]
/// and rebinds the layer to the saved shelf file so the card is no longer temporary.
/// Returns `''` on success or an error message if refused.
String shelfPromoteTemporary(
  WorkspaceController ws,
  int layer,
  String word,
  String slot,
  String sourceFile,
  String name,
  Iterable<String> taken,
) {
  name = name.trim();
  final code = existsFile(sourceFile) ? readTextNow(sourceFile) : '';
  if (code.isEmpty) return 'File could not be read';
  final bucket = shelfBucketForCode(sourceFile, code);
  final ext = _shelfFileExt(sourceFile);
  String destFile;
  if (bucket == 'code') {
    if (_whyNot(name, taken) case final why when why.isNotEmpty) return why;
    destFile = '$_ownPrograms/$name$ext';
    if (existsFile(destFile)) return '"$name$ext" is already there';
    makeFolder(_ownPrograms);
    writeText(destFile, code);
    shelfSidecarWrite(destFile, name);
    shelfCopyImages(sourceFile, _ownPrograms, overwrite: false);
  } else {
    final why = shelfAdd(ws, sourceFile, code, name, taken);
    if (why.isNotEmpty) return why;
    destFile =
        '${bucket == 'expressions' ? _ownExpressions : _ownEffects}/$name$ext';
  }
  final m = ws.inside;
  if (m != null) {
    if (slot == 'fx') {
      final updated = [
        for (final e in WorkspaceController.fxEntries(m.word(layer, 'fx')))
          WorkspaceController.fxFile(e) == word
              ? '${e.substring(0, e.length - word.length)}$destFile'
              : e,
      ].join(' ');
      m.later('say', layer: layer, name: 'fx', word: updated);
    } else {
      m.later('say', layer: layer, name: slot, word: destFile);
    }
    m.forgetFolders();
  }
  ws.notice = 'Saved "$name" to ${shelfLabelForBucket(bucket)}';
  ws.reread();
  return '';
}

/// Copies `--image@name:path` files from beside [from] to [dir].
void shelfCopyImages(String from, String dir, {bool overwrite = true}) {
  if (!existsFile(from)) return;
  final slash = from.lastIndexOf('/');
  if (slash < 0) return;
  final home = from.substring(0, slash);
  for (final l in linesOf(from)) {
    final image = RegExp(r'^//.*--image@[^:]*:(.+)$').firstMatch(l)?[1]?.trim();
    if (image == null ||
        image.isEmpty ||
        isRooted(image) ||
        image.replaceAll(r'\', '/').split('/').contains('..') ||
        !existsFile('$home/$image') ||
        (!overwrite && existsFile('$dir/$image'))) {
      continue;
    }
    makeFolderOf('$dir/$image');
    copyFile('$home/$image', '$dir/$image');
  }
}

/// Copies the sidecar files the engine reads beside an effect: .vs, first.tsv lines, header images.
void _beside(String from, String to, String dir) {
  final slash = from.lastIndexOf('/');
  if (slash < 0) return;
  final home = from.substring(0, slash),
      name = from
          .split('/')
          .last
          .replaceFirst(RegExp(r'~[0-9]+(?=\.[^.]+$)'), '');
  final toDot = to.lastIndexOf('.');
  final stem = toDot > 0 ? to.substring(0, toDot) : to;
  if (from.endsWith('.fs')) {
    final vs = from.replaceFirst(RegExp(r'\.fs$'), '.vs');
    if (existsFile(vs) && !existsFile('$dir/$stem.vs')) {
      copyFile(vs, '$dir/$stem.vs');
    }
  }
  final first = '$home/first.tsv';
  if (existsFile(first)) {
    final lines = [
      for (final l in linesOf(first))
        if (l.split('\t').first == name)
          [to, ...l.split('\t').skip(1)].join('\t'),
    ];
    if (lines.isNotEmpty) {
      appendText('$dir/first.tsv', '${lines.join('\n')}\n');
    }
  }
  shelfCopyImages(from, dir, overwrite: false);
}

/// Renames a user-added file. Returns '' on success or the reason it failed.
String shelfRename(
  WorkspaceController ws,
  String file,
  String to,
  Iterable<String> taken,
) {
  to = to.trim();
  if (!shelfAdded(file)) return 'Only what you added can be renamed';
  if (_whyNot(to, taken) case final why when why.isNotEmpty) return why;
  shelfSidecarWrite(file, to);
  ws.inside?.forgetFolders();
  ws.reread();
  return '';
}
