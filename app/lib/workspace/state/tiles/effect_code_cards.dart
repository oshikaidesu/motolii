// A card's code file: which file it is, its title, own-copy status, and the copy-on-first-edit mechanism.
import 'dart:convert' show jsonDecode;

import 'package:motolii/bridge/engine_paths.dart'
    show motoliiOwn, motoliiShelves;
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/storage/disk.dart' show existsFile, modifiedOf;
import 'package:motolii/storage/folder_entries.dart' show folderThere;
import 'package:motolii/storage/script_files.dart' show linesOf, textOf;
import 'package:motolii/storage/shelf/shelf_disk.dart'
    show copyFile, makeFolder, makeFolderOf, writeText;
import 'package:motolii/workspace/state/document/expression_engine.dart'
    show supportedIn;
import 'package:motolii/workspace/state/media/shelf_items.dart'
    show shelfCopyImages;
import 'package:motolii/workspace/state/tiles/tile_review.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

// Any text-editable code/config backing an effect, material, expression, Vision preset, audio FX, or Vism bundle/pack.
final _code = RegExp(
  r'(\.(wgsl|fs|js|mjs|mat|vision|json|css|lua|anm2|obj2|scn2|tra2|af|vism)|/vism\.json|^vism\.json)$',
);

/// Parsed Vism pack (`vism.json`) or `.vism` bundle folder.
typedef VismPackInfo = ({
  String name,
  String? uiFile,
  List<String> steps,
  String? readmeFile,
  String? exampleFile,
});

/// True when [path] names a Vism pack manifest (`vism.json`), a `.vism` bundle folder,
/// or a file inside a `.vism` bundle folder (e.g. `Field.vism/main.js`).
bool isVismPackPath(String path) {
  final src = codeSource(path);
  if (src == 'vism.json' ||
      src.endsWith('/vism.json') ||
      src.endsWith('.vism')) {
    return true;
  }
  final slash = src.lastIndexOf('/');
  return slash > 0 && src.substring(0, slash).endsWith('.vism');
}

/// Returns the root folder of a Vism pack manifest (`vism.json`), `.vism` bundle folder,
/// or file inside a `.vism` bundle folder.
String vismPackDir(String path) {
  final src = codeSource(path);
  if (src.endsWith('.vism')) return src;
  final slash = src.lastIndexOf('/');
  return slash >= 0 ? src.substring(0, slash) : '.';
}

typedef _FileMeta = ({String firstLine, List<String> head, bool isThree});

const _maxCodeCardsCache = 256;
final _vismPackCache = <String, ((int, int), VismPackInfo?)>{};
final _fileMetaCache = <String, (int, _FileMeta)>{};

void _putBounded<K, V>(Map<K, V> cache, K key, V value) {
  if (!cache.containsKey(key) && cache.length >= _maxCodeCardsCache) {
    cache.remove(cache.keys.first);
  }
  cache[key] = value;
}

/// Clears mtime-backed caches for Vism packs and card code file headers.
void clearEffectCodeCardsCache() {
  _vismPackCache.clear();
  _fileMetaCache.clear();
}

int _mtimeUs(String path) => modifiedOf(path)?.microsecondsSinceEpoch ?? -1;

_FileMeta _fileMetaOf(String file) {
  final stamp = _mtimeUs(file);
  if (stamp < 0) return const (firstLine: '', head: [], isThree: false);
  final hit = _fileMetaCache[file];
  if (hit != null && hit.$1 == stamp) return hit.$2;
  try {
    final text = textOf(file);
    final lines = text.split('\n');
    final firstLine = lines.isEmpty ? '' : lines.first.replaceAll('\r', '');
    final head = <String>[];
    for (final raw in lines) {
      final l = raw.replaceAll('\r', '');
      if (l.startsWith('//')) {
        head.add(l);
      } else if (l.trim().isNotEmpty) {
        break;
      }
    }
    // Same test as three_isf.cpp three_is: a .js containing a fragmentShader.
    final meta = (
      firstLine: firstLine,
      head: head,
      isThree: text.contains('fragmentShader'),
    );
    _putBounded(_fileMetaCache, file, (stamp, meta));
    return meta;
  } catch (_) {
    return const (firstLine: '', head: [], isThree: false);
  }
}

/// Reads a `vism.json` pack manifest or `.vism` bundle folder and resolves its UI, steps, README, and example.
VismPackInfo? readVismPack(String path) {
  final src = codeSource(path);
  if (!isVismPackPath(src)) return null;
  final isManifest = src == 'vism.json' || src.endsWith('/vism.json');
  final dir = vismPackDir(src);
  final manifest = isManifest ? src : '$dir/vism.json';
  final stamp = (_mtimeUs(dir), _mtimeUs(manifest));
  final cached = _vismPackCache[dir];
  if (cached != null && cached.$1 == stamp) return cached.$2;
  final hasManifest = stamp.$2 >= 0;
  if (!hasManifest && !folderThere(dir)) {
    _putBounded(_vismPackCache, dir, (stamp, null));
    return null;
  }
  final folder = dir.split('/').last;
  final folderStem = folder.endsWith('.vism')
      ? folder.substring(0, folder.length - 5)
      : folder;
  String? resolve(String rel) {
    final norm = rel.replaceAll(r'\', '/');
    if (norm.isEmpty ||
        norm.startsWith('/') ||
        RegExp(r'^[A-Za-z]:').hasMatch(norm) ||
        norm.split('/').contains('..')) {
      return null;
    }
    return '$dir/$norm';
  }

  var name = folderStem;
  String? uiFile;
  final steps = <String>[];

  if (hasManifest) {
    try {
      final decoded = jsonDecode(textOf(manifest));
      if (decoded is! Map) return null;
      final rawName = decoded['name'] is String
          ? (decoded['name'] as String).trim()
          : '';
      if (rawName.isNotEmpty) name = rawName;
      if (decoded['ui'] is String &&
          (decoded['ui'] as String).trim().isNotEmpty) {
        final cand = resolve((decoded['ui'] as String).trim());
        if (cand != null && existsFile(cand)) uiFile = cand;
      }
      if (decoded['steps'] is List) {
        for (final s in decoded['steps'] as List) {
          if (s is String && s.trim().isNotEmpty) {
            final cand = resolve(s.trim());
            if (cand != null && existsFile(cand)) steps.add(cand);
          }
        }
      }
    } catch (_) {
      return null;
    }
  }
  uiFile ??= [
    '$dir/ui.js',
    '$dir/$folderStem.ui.js',
    '$dir/$folder.ui.js',
    '$dir/card.ui.js',
  ].where(existsFile).firstOrNull;
  if (steps.isEmpty) {
    for (final candName in [
      'main.js',
      'main.fs',
      'main.wgsl',
      'main.css',
      '$folderStem.js',
      '$folderStem.fs',
      '$folderStem.wgsl',
      '$folderStem.css',
    ]) {
      final cand = '$dir/$candName';
      if (existsFile(cand)) {
        steps.add(cand);
        break;
      }
    }
  }
  final readmeFile = [
    '$dir/README.md',
    '$dir/readme.md',
  ].where(existsFile).firstOrNull;
  final exampleFile = existsFile('$dir/example.json')
      ? '$dir/example.json'
      : null;
  final info = (
    name: name,
    uiFile: uiFile,
    steps: steps,
    readmeFile: readmeFile,
    exampleFile: exampleFile,
  );
  _putBounded(_vismPackCache, dir, (stamp, info));
  return info;
}

/// Ordered sub-cells of a Vism pack for the nested Code notebook: UI first, then each step.
List<({String role, String path})> vismPackCells(String manifestPath) {
  final pack = readVismPack(manifestPath);
  if (pack == null) return const [];
  final out = <({String role, String path})>[
    if (pack.uiFile case final ui?) (role: 'Vism UI', path: ui),
  ];
  for (final (i, step) in pack.steps.indexed) {
    final ext = step.split('.').last.toLowerCase();
    final kind = switch (ext) {
      'wgsl' => 'WGSL',
      'fs' || 'glsl' => 'ISF',
      'css' => 'CSS',
      _ => 'JS',
    };
    out.add((role: 'Step ${i + 1} · $kind', path: step));
  }
  return out;
}

/// True when [file] lives in the ACP agent's scratch directory (`programs/agent/`).
bool isAgentCodeFile(String file) =>
    codeSource(file).startsWith('$motoliiOwn/programs/agent/');

/// True when [file] is a temporary session/agent code file not yet saved to a shelf
/// (`programs/agent/`, `programs/fx/`, or `programs/script/`).
bool isTemporaryCodeFile(String file) {
  final src = codeSource(file);
  return src.startsWith('$motoliiOwn/programs/agent/') ||
      src.startsWith('$motoliiOwn/programs/fx/') ||
      src.startsWith('$motoliiOwn/programs/script/');
}

/// The code file and slot for the card [title] on layer [thing]. Null when the card has no code.
/// Matched by parameter names (`js_<stem>_<param>`), not by title alone (two cards can share a title).
({String word, String slot})? codeOfCard(
  WorkspaceController ws,
  int thing,
  String title,
  List<String> names,
) {
  final m = ws.inside;
  if (m == null) return null;
  if (title == 'Script') {
    final script = m.word(thing, 'script');
    if (_code.hasMatch(script) && existsFile(codeSource(script))) {
      return (word: script, slot: 'script');
    }
    // Stage script can list several space-separated shader/JSON files.
    for (final w in WorkspaceController.fxFiles(script)) {
      if (_code.hasMatch(w)) return (word: w, slot: 'script');
    }
    final file = m.word(thing, 'file');
    return _code.hasMatch(file) ? (word: file, slot: 'file') : null;
  }
  if (title == 'Behaviour' && m.word(thing, 'kind') == 'behaviour') {
    final b = m.word(thing, 'file');
    if (b.isNotEmpty && b != 'relate') {
      for (final p in [
        '$motoliiOwn/behaviours/$b.js',
        '$motoliiShelves/behaviours/$b.js',
      ]) {
        if (existsFile(p)) return (word: p, slot: 'file');
      }
    }
  }
  if (title == 'Audio') {
    final af = m.word(thing, 'audio_fx');
    if (af.endsWith('.af') && existsFile(codeSource(af))) {
      return (word: af, slot: 'audio_fx');
    }
  }
  final word = codeFileOf(m.word(thing, 'fx'), title, names);
  if (word != null) return (word: word, slot: 'fx');
  // 2D p5.js sketch layers (`kind: image`, `file: .../hud.js`) expose their own
  // header sliders on a card named after the sketch.
  final file = m.word(thing, 'file');
  if (file.endsWith('.js') &&
      (codeTitleOf(file) == title ||
          names.any((n) => n.replaceFirst(_useId, '').startsWith('js_')))) {
    return (word: file, slot: 'file');
  }
  return null;
}

final _useId = RegExp(r'^[0-9a-f]{6}:');

/// The file in a layer's [fx] that the card belongs to, or null if there is none or it is not code.
String? codeFileOf(String fx, String title, List<String> names) {
  (String, int)? best;
  for (final w in WorkspaceController.fxFiles(fx)) {
    if (!_code.hasMatch(w)) continue;
    final file = codeSource(w),
        stem = TileReview.knobStem(w),
        titled = codeTitleOf(w) == title;
    if (isVismPackPath(file)) {
      if (titled) return w;
      continue;
    }
    // A three.js effect is run as a scene once saved (doc_three_saved).
    if (w.endsWith('.js') && _three(file)) continue;
    // A card's own parameters begin with js_. The first card with code on a layer also shows values of the layer
    // itself (How many copies), which no file declares, so those do not decide.
    final own = [
      for (final n in names)
        if (n.replaceFirst(_useId, '') case final base
            when base.startsWith('js_'))
          base,
    ];
    if (own.isEmpty) {
      if (titled) return w;
      continue;
    }
    // Leva-format .js expressions declare `const knobs = {...}` rather than `// --track@` headers;
    // fall back to stem prefix or title match when no header knobs exist.
    final headKnobs = w.endsWith('.js') && file == w
        ? _knobs(_head(file))
        : const <String>[];
    final fits = w.endsWith('.js') && file == w
        ? (headKnobs.isNotEmpty
              ? own.every({for (final k in headKnobs) 'js_$k'}.contains)
              : (own.every((n) => n.startsWith('js_${stem}_')) || titled))
        : own.every((n) => n.startsWith('js_${stem}_'));
    if (!fits) continue;
    final score = (titled ? 1000 : 0) + stem.length;
    if (best == null || score > best.$2) best = (w, score);
  }
  return best?.$1;
}

/// Extracts the card/shelf title from a code file's first line (`// Title: …`),
/// ignoring parameter directives (`// --...`). Returns null when absent.
String? codeHeadTitleOf(String firstLine) {
  if (firstLine.startsWith('// ') &&
      !firstLine.startsWith('// --') &&
      firstLine.contains(':')) {
    return firstLine.substring(3, firstLine.indexOf(':'));
  }
  return null;
}

/// The card title for an effect file (matches doc_fx_title).
/// First-line name ("// Repeater: …"), else filename with _ → space.
String codeTitleOf(String w) {
  final file = codeSource(w),
      stem = w.split('/').last.replaceFirst(RegExp(r'\.[^.]*$'), '');
  if (isVismPackPath(file)) {
    final packRoot = vismPackDir(file);
    final fallback = packRoot.split('/').last;
    return readVismPack(file)?.name ?? fallback;
  }
  if (file != w) {
    return '${codeTitleOf(file)} ${stem.substring(stem.lastIndexOf('~') + 1)}';
  }
  if (w.endsWith('.fs')) return stem;
  final head = codeHeadTitleOf(_fileMetaOf(file).firstLine);
  if (head != null) return head;
  final t = stem.replaceAll('_', ' ');
  return t.isEmpty ? t : t[0].toUpperCase() + t.substring(1);
}

final _copySuffix = RegExp(r'~[0-9]+(\.[^./]+)$');

/// The file to read for an effect [w]. An effect applied again ("Glow~2.fs") reads its original's file (fx_source, isf.h).
String codeSource(String w) {
  // Fast path: without `~` there is no duplicate suffix, so avoid a redundant stat().
  if (!w.contains('~') || existsFile(w)) return w;
  return w.replaceFirstMapped(_copySuffix, (x) => x[1]!);
}

/// Whether [word] is the user's own copy, used by no other card on any layer.
bool codeAlone(WorkspaceController ws, int thing, String word, String slot) {
  final m = ws.inside;
  if (m == null) return false;
  final file = codeSource(word);
  if (!file.startsWith('$motoliiOwn/programs/$slot/')) return false;
  for (final t in m.layers) {
    for (final w in WorkspaceController.fxFiles(m.word(t, slot))) {
      if (!(t == thing && w == word) && codeSource(w) == file) return false;
    }
  }
  return true;
}

/// Copies the card's file and its companions to `programs/<slot>/<stamp>/`.
/// Returns the slot name, the copied file path, and the engine's read ticket.
(String, String, int) codeCopyOwn(
  WorkspaceController ws,
  int thing,
  String word,
  String slot,
) {
  final m = ws.inside;
  if (m == null) {
    throw StateError('Cannot copy effect file without an open project');
  }
  final file = codeSource(word);
  final dir =
      '$motoliiOwn/programs/$slot/${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
  late final String to, said;
  if (isVismPackPath(file)) {
    final packRoot = vismPackDir(file);
    final packName = packRoot.split('/').last;
    final destPack = packRoot.endsWith('.vism') ? '$dir/$packName' : dir;
    makeFolder(destPack);
    codeBeside(file, word, destPack);
    if (existsFile('$packRoot/vism.json')) {
      copyFile('$packRoot/vism.json', '$destPack/vism.json');
    }
    if (file == packRoot) {
      to = destPack;
      said = destPack;
    } else {
      final leaf = file.split('/').last;
      to = '$destPack/$leaf';
      said = '$destPack/$leaf';
    }
  } else {
    to = '$dir/${file.split('/').last}';
    said = '$dir/${word.split('/').last}';
    makeFolder(dir);
    codeBeside(file, word, dir);
    copyFile(file, to);
  }
  // Single-file slots (`file`, e.g. Behaviour stem like "wiggle" -> full path)
  // replace the slot directly; multi-entry slots (`fx`, `script`, `audio_fx`)
  // preserve sibling entries and any 6-hex instance ID prefix.
  if (slot == 'file') {
    m.later('say', layer: thing, name: slot, word: said);
  } else {
    final fx = WorkspaceController.replaceSlotEntry(
      m.word(thing, slot),
      word,
      said,
    );
    m.later('say', layer: thing, name: slot, word: fx);
  }
  return (said, to, m.later('code', word: to));
}

const _slashTitleExts = {
  '.wgsl',
  '.js',
  '.mjs',
  '.ts',
  '.glsl',
  '.frag',
  '.vert',
};

/// Whether [file] uses `//` line comments and can store a first-line `// Name:` title.
bool codeHasSlashTitle(String file) {
  final lower = codeSource(file).toLowerCase();
  final dot = lower.lastIndexOf('.');
  return dot >= 0 && _slashTitleExts.contains(lower.substring(dot));
}

/// Whether the card's title comes from the code's first line (and can therefore be renamed).
bool codeNamedInText(String word, String slot) =>
    slot == 'fx' &&
    codeHasSlashTitle(word) &&
    !isVismPackPath(word) &&
    codeSource(word) == word;

/// [text] with the first-line name changed to [name]. The file keeps its name so values and keys stay.
String codeRenamed(String text, String name) {
  final end = text.indexOf('\n'),
      first = end < 0 ? text : text.substring(0, end);
  if (codeHeadTitleOf(first) != null) {
    return '// $name${text.substring(first.indexOf(':'))}';
  }
  return '// $name:\n$text';
}

/// Why [name] cannot be the name of a card beside the cards [taken], or '' if it can.
String codeNameRefused(String name, Iterable<String> taken) {
  final n = name.trim();
  if (n.isEmpty) return 'A card needs a name';
  if (n.contains(':') || n.contains('\n') || n.startsWith('--')) {
    return 'A name has no colon and does not begin with --';
  }
  return taken.contains(n) ? 'Another card of this layer is named $n' : '';
}

/// Renames the card by writing [name] in the code's first line, copy-on-write if needed.
void codeRename(
  WorkspaceController ws,
  int thing,
  String word,
  String slot,
  String name,
  void Function(bool done, String why) told,
) {
  if (ws.inside == null) {
    told(false, 'No project open');
    return;
  }
  final file = codeSource(word), text = codeRenamed(textOf(file), name.trim());
  if (codeAlone(ws, thing, word, slot)) {
    writeText(file, text);
    return codeWritten(ws, file, told);
  }
  final (_, to, read) = codeCopyOwn(ws, thing, word, slot);
  ws.after(read, (done, why) {
    if (!done) {
      told(false, why);
      return;
    }
    writeText(to, text);
    codeWritten(ws, to, told);
  });
}

/// Copies companion files (ISF .vs, Vism pack ui & steps, first.tsv, images) to [dir].
void codeBeside(String from, String word, String dir) {
  final slash = from.lastIndexOf('/');
  if (slash < 0) return;
  final isPack = isVismPackPath(from);
  final home = isPack ? vismPackDir(from) : from.substring(0, slash);
  if (isPack) {
    final pack = readVismPack(from);
    if (pack != null) {
      final rootPrefix = home.endsWith('/') ? home : '$home/';
      void copyRelative(String src) {
        final rel = src.startsWith(rootPrefix)
            ? src.substring(rootPrefix.length)
            : src.split('/').last;
        final dest = '$dir/$rel';
        makeFolderOf(dest);
        copyFile(src, dest);
      }

      if (pack.uiFile case final ui?) {
        copyRelative(ui);
      }
      if (pack.readmeFile case final md?) {
        copyRelative(md);
      }
      if (pack.exampleFile case final ex?) {
        copyRelative(ex);
      }
      for (final step in pack.steps) {
        copyRelative(step);
        if (step.endsWith('.fs')) {
          final vs = step.replaceFirst(RegExp(r'\.fs$'), '.vs');
          if (existsFile(vs)) copyRelative(vs);
        }
        shelfCopyImages(step, dir);
      }
    }
  }
  if (from.endsWith('.fs')) {
    final vs = from.replaceFirst(RegExp(r'\.fs$'), '.vs');
    if (existsFile(vs)) copyFile(vs, '$dir/${vs.split('/').last}');
  }
  final first = '$home/first.tsv', name = word.split('/').last;
  if (existsFile(first)) {
    final lines = [
      for (final l in linesOf(first))
        if (l.split('\t').first == name) l,
    ];
    if (lines.isNotEmpty) {
      writeText('$dir/first.tsv', '${lines.join('\n')}\n');
    }
  }
  if (!isPack) shelfCopyImages(from, dir);
}

/// View state for the Code tab: folded cell titles, active sub-tabs, and the last-requested card.
const codeFolded = 'code.folded',
    codeAsked = 'code.asked',
    codeTab = 'code.tab';

/// Opens the Code tab on the card [title]: its cell is unfolded, optionally switched to [tab]
/// (`'guide'`, `'code'`, or a filename inside a `.vism/` bundle), and scrolled into sight.
void showCodeCell(WorkspaceController ws, String title, {String? tab}) {
  ws.setView(
    codeFolded,
    {...ws.viewOf(codeFolded, const <String>{})}..remove(title),
  );
  if (tab != null) {
    final tabs = {...ws.viewOf(codeTab, const <String, String>{})};
    tabs[title] = tab;
    ws.setView(codeTab, tabs);
  }
  ws.setView(codeAsked, (
    title,
    (ws.viewOf<(String, int)?>(codeAsked, null)?.$2 ?? 0) + 1,
  ));
  ws.front('Code');
}

/// The expression prompts the running expression in [file] supports, asked of the engine (null when it is not a script).
Future<Map<String, String>?> codeSupport(WorkspaceController ws, String file) =>
    supportedIn(ws, file);

/// Tells [told] what the engine said of the code [file] it was written as (the last one it accepted stays shown if not),
/// then reads the workspace again.
void codeWritten(
  WorkspaceController ws,
  String file,
  void Function(bool done, String why) told,
) {
  final m = ws.inside;
  if (m == null) {
    told(false, 'No project open');
    return;
  }
  ws.after(m.later('code', word: file), (done, why) {
    told(done, why);
    ws.reread();
  });
}

List<String> _head(String file) => _fileMetaOf(file).head;

/// The parameter names declared in [head], such as "// --track@StepX:Step X,…" (script_knobs).
List<String> _knobs(List<String> head) => [
  for (final l in head)
    if ((l.indexOf('--'), l.indexOf('@'), l.indexOf(':'))
        case (final d, final a, final c)
        when d >= 0 && d < a && a < c && c > a + 1)
      l.substring(a + 1, c),
];

bool _three(String file) => _fileMetaOf(file).isThree;
