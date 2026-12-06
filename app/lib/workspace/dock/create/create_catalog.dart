// What the Create shelf offers in a project: the tiles that come from the engine and the user's folders, how many
// tiles are ready, and every name on the shelf.
import 'package:flutter/foundation.dart' show ValueNotifier;

import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/disk.dart' show existsFile;
import 'package:motolii/storage/script_files.dart' show filesUnder, linesOf;
import 'package:motolii/storage/shelf/shelf_disk.dart' show folderAbove;
import 'package:motolii/widgets/app_glyphs.dart';
import 'package:motolii/workspace/dock/create/built_in_tiles.dart';
import 'package:motolii/workspace/dock/create/code_file.dart';
import 'package:motolii/workspace/dock/create/create_tile.dart';
import 'package:motolii/workspace/dock/create/expressions.dart';
import 'package:motolii/workspace/state/extensions/tiles/copies_tiles.dart'
    show CopiesTiles;
import 'package:motolii/workspace/state/extensions/tiles/create_tiles.dart'
    show CreateTiles;
import 'package:motolii/workspace/state/extensions/tiles/effect_tiles.dart'
    show EffectTiles;
import 'package:motolii/workspace/state/document/engine_access.dart';
import 'package:motolii/workspace/state/media/create_service.dart'
    show elementFile;
import 'package:motolii/workspace/state/media/shelf_reads.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

/// The "N ready" count: how many of the Create shelf's tiles can make or lay out something in the project.
String createFact(WorkspaceController ws) {
  // Scripts that are expressions have tiles in the Expression group, so they are counted with the expressions.
  final vectorShapes = vectorShapeGroup(ws).$2.length,
      generators = generatorGroup(ws).$2.length,
      expressions = expressionsOf(ws).length,
      extraSolids = solidGroupOf().$2.length - solidGroup.$2.length,
      extraMaterials = materialGroupOf().$2.length - materialGroup.$2.length;
  // The shelf shows only these tiles.
  return '${layerOfTile.length + shadingOfTile.length + extraSolids + extraMaterials + vectorShapes + generators + expressions} ready';
}

/// Cross-platform check for procedural 3D solid scripts under `solids/`.
bool isSolidFile(String f) => f.replaceAll('\\', '/').contains('/solids/');

String _shelfTitle(String file, String ext) {
  final first = linesOf(file).firstOrNull;
  if (first != null && first.startsWith('// ') && first.contains(':')) {
    return first.substring(3, first.indexOf(':')).trim();
  }
  final base = file.split(RegExp(r'[/\\]')).last;
  final stem = base.substring(0, base.length - ext.length);
  return stem.replaceAll('_', ' ');
}

String _shelfAbout(String file, String fallback) {
  for (final line in linesOf(file).take(12)) {
    if (!line.startsWith('//')) break;
    final i = line.indexOf('--about:');
    if (i >= 0) return line.substring(i + 8).trim();
  }
  final first = linesOf(file).firstOrNull;
  if (first != null && first.startsWith('// ') && first.contains(':')) {
    final rest = first.substring(first.indexOf(':') + 1).trim();
    if (rest.isNotEmpty) return rest;
  }
  return fallback;
}

(String, String)? _solidGroupKey;
(String, List<CreateTile>)? _solidGroupCache;

/// Built-in 3D solids plus every `.js` solid dynamically discovered in `shelves/solids/` and user `solids/`.
(String, List<CreateTile>) solidGroupOf() {
  final key = (shelvesFolder(), EffectTiles.own);
  if (_solidGroupKey == key && _solidGroupCache != null) {
    return _solidGroupCache!;
  }
  final builtInFiles = _solidScriptSource.values.toSet();
  final extra = <CreateTile>[];
  final seen = <String>{};
  for (final dir in ['${key.$1}/solids', '${key.$2}/solids']) {
    for (final f in filesUnder(dir, recursive: false)) {
      if (!f.endsWith('.js')) continue;
      final base = f.split(RegExp(r'[/\\]')).last;
      if (builtInFiles.contains(base) || !seen.add(base)) continue;
      extra.add(
        CreateTile(
          _shelfTitle(f, '.js'),
          AppGlyphs.polygon,
          WindowTokens.toneShape,
          '',
          _shelfAbout(f, 'Procedural 3D solid from shelves/solids/'),
          file: f,
        ),
      );
    }
  }
  extra.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  _solidGroupKey = key;
  return _solidGroupCache = (solidGroup.$1, [...solidGroup.$2, ...extra]);
}

(String, String)? _materialGroupKey;
(String, List<CreateTile>)? _materialGroupCache;

/// Built-in materials plus every custom `.mat` shader dynamically discovered in `shelves/materials/` and user `materials/`.
(String, List<CreateTile>) materialGroupOf() {
  final key = (shelvesFolder(), EffectTiles.own);
  if (_materialGroupKey == key && _materialGroupCache != null) {
    return _materialGroupCache!;
  }
  final extra = <CreateTile>[];
  final seen = <String>{};
  for (final dir in ['${key.$1}/materials', '${key.$2}/materials']) {
    for (final f in filesUnder(dir, recursive: false)) {
      if (!f.endsWith('.mat')) continue;
      final base = f.split(RegExp(r'[/\\]')).last;
      if (!seen.add(base)) continue;
      extra.add(
        CreateTile(
          _shelfTitle(f, '.mat'),
          AppGlyphs.radial,
          WindowTokens.toneShape,
          '',
          _shelfAbout(f, 'Custom Filament .mat shader (hot-reload)'),
          file: f,
        ),
      );
    }
  }
  extra.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  _materialGroupKey = key;
  return _materialGroupCache = (
    materialGroup.$1,
    [...materialGroup.$2, ...extra],
  );
}

(String, String)? _recipeFilesKey;
Map<String, String>? _recipeFilesCache;

/// Clears cached Create shelf directory scans when shelf folders change on disk.
void forgetRecipeFiles() {
  _recipeFilesKey = null;
  _recipeFilesCache = null;
  _solidGroupKey = null;
  _solidGroupCache = null;
  _materialGroupKey = null;
  _materialGroupCache = null;
  CreateTiles.forgetCache();
  CopiesTiles.forgetCache();
  forgetExpressionRecipes();
  forgetCodeFiles();
}

/// Maps Create recipe names to their backing `.js` files so [CreateTiles] can
/// key caches by modification time and re-render automatically when edited.
/// Cached in memory until [forgetRecipeFiles] is called on folder watch events.
Map<String, String> recipeFiles() {
  final key = (shelvesFolder(), EffectTiles.own);
  if (_recipeFilesKey == key && _recipeFilesCache != null) {
    return _recipeFilesCache!;
  }
  final by = <String, String>{};
  for (final dir in [
    '${key.$1}/create',
    '${key.$2}/recipes',
    '${key.$2}/create',
  ]) {
    for (final f in filesUnder(dir, recursive: true)) {
      if (!f.endsWith('.js')) continue;
      final base = f.split('/').last;
      final stem = base.substring(0, base.length - 3);
      by[stem] = f;
      final first = linesOf(f).firstOrNull;
      if (first != null && first.startsWith('// ') && first.contains(':')) {
        by[first.substring(3, first.indexOf(':'))] = f;
      }
    }
  }
  _recipeFilesKey = key;
  return _recipeFilesCache = by;
}

bool _isVectorShapeFile(String? file) =>
    file != null && file.replaceAll('\\', '/').contains('/create/shapes/');

/// Static vector/SVG shapes from `shelves/create/shapes/`, split out from generative scripts.
(String, List<CreateTile>) vectorShapeGroup(WorkspaceController ws) {
  final expressions = {for (final (name, _) in expressionRecipes()) name};
  final pasted = {for (final p in codeFiles()) p.stem};
  final rFiles = recipeFiles();
  return (
    'Vector Shapes',
    [
      for (final (name, what) in createScriptsOf(ws))
        if (!expressions.contains(name) &&
            !pasted.contains(name) &&
            _isVectorShapeFile(rFiles[name]))
          CreateTile(
            name,
            AppGlyphs.polygon,
            WindowTokens.toneShape,
            '',
            what,
            recipe: true,
          ),
    ],
  );
}

/// Procedural & code-driven generators (Cavalry curves, generative patterns, footage overlays, and pasted JS/shader sketches).
(String, List<CreateTile>) generatorGroup(WorkspaceController ws) {
  final expressions = {for (final (name, _) in expressionRecipes()) name};
  final pasted = {for (final p in codeFiles()) p.stem};
  final rFiles = recipeFiles();
  return (
    'Generators',
    [
      for (final (name, what) in createScriptsOf(ws))
        if (!expressions.contains(name) &&
            !pasted.contains(name) &&
            !_isVectorShapeFile(rFiles[name]))
          CreateTile(
            name,
            AppGlyphs.copies,
            InspectorSkin.tonePlace,
            '',
            what,
            recipe: true,
          ),
      for (final p in codeFiles())
        CreateTile(
          p.name,
          AppGlyphs.code,
          WindowTokens.toneText,
          '',
          p.first,
          file: p.file,
          pasted: true,
        ),
    ],
  );
}

/// Goes up each time a pasted code file's tile has been drawn, so its tile shows the new picture.
final codeTilesDrawn = ValueNotifier<int>(0);

/// Saved elements (Edit > Save to My Elements). Each is added at the playhead and stays linked to its file, as in
/// Alight Motion (+ > Object / Element > Element) and AbsentMotion's ElementPicker
/// (engine/third_party/AbsentMotion/app/src/main/kotlin/app/absentmotion/ui/editor/ElementUi.kt).
(String, List<CreateTile>) elementGroup(WorkspaceController ws) => (
  'Elements',
  [
    for (final (name, _) in elementsOf(ws))
      CreateTile(
        name,
        AppGlyphs.nullObj,
        Grey.g76,
        '',
        'Element, linked to its file',
      ),
  ],
);

const _materialShaderSource = {
  'lit': 'floor_lit.mat',
  'cloth': 'solid_cloth.mat',
  'subsurface': 'solid_subsurface.mat',
  'glass': 'thick_glass.mat',
  'filament_glass': 'own_glass.mat',
  'lacquer': 'blade.mat',
  'bubble': 'bubble.mat',
};

const _solidScriptSource = {
  'Ring': 'Ring.js',
  'Gem': 'Icosahedron.js',
  'Cube': 'Cube.js',
  'Ball': 'Ellipsoid.js',
};

/// Resolves the backing source file on disk for any Create tile (recipe, expression,
/// relation, pasted code, saved element, material `.mat` shader, or 3D solid `.js`),
/// or null if the tile has no file on disk (e.g. Camera, Null).
String? createTileFile(
  CreateTile m,
  WorkspaceController ws,
  Map<String, String> rFiles,
) {
  if (m.file case final f? when existsFile(f)) return f;
  if (m.recipe) {
    if (rFiles[m.name] case final f? when existsFile(f)) return f;
  }
  if (shadingOfTile[m.name] case final wears?) {
    final mat = _materialShaderSource[wears];
    if (mat != null) {
      final path = '${folderAbove(shelvesFolder())}/engine/materials/$mat';
      if (existsFile(path)) return path;
    }
  }
  if (_solidScriptSource[m.name] case final solidJs?) {
    final path = '${shelvesFolder()}/solids/$solidJs';
    if (existsFile(path)) return path;
  }
  if (!layerOfTile.containsKey(m.name)) {
    if (elementFile(ws, m.name) case final el? when existsFile(el)) return el;
  }
  return null;
}

/// All names on Create, the library's and the user's. An expression cannot be added under one of them (shelf_add.dart).
Set<String> createNames(WorkspaceController ws) => {
  for (final (_, items) in [
    if (projectOpen(ws)) ...[
      vectorShapeGroup(ws),
      generatorGroup(ws),
      elementGroup(ws),
    ],
    ...builtInGroups,
    solidGroupOf(),
    materialGroupOf(),
    lightGroup,
  ])
    ...items.map((m) => m.name),
  for (final m in expressionsOf(ws)) m.name,
};
