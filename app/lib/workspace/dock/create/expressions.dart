// The Expression group of the Create shelf: which files are expressions, and their tiles.
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/storage/script_files.dart'
    show filesUnder, linesOf, textOf;
import 'package:motolii/widgets/app_glyphs.dart';
import 'package:motolii/workspace/dock/create/create_tile.dart';
import 'package:motolii/workspace/state/extensions/tiles/effect_tiles.dart'
    show EffectTiles;
import 'package:motolii/workspace/state/media/shelf_items.dart'
    show shelfAdded, shelfExpressions;
import 'package:motolii/workspace/state/extensions/custom_panel/custom_panel_service.dart'
    show hasCustomCardUi;
import 'package:motolii/workspace/state/document/engine_access.dart';
import 'package:motolii/workspace/state/media/shelf_reads.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

// ---- The Expression group: every JS file that goes on a layer and moves its values (docs/design/create_and_program_shelves.md).
// It gathers four kinds in one place:
// - scripts with each(): the Repeater, After Effects expressions, Maze, Sunflower and others
// - motions: Cavalry's Animators, in expressions/
// - relations, in relations/: on a group or on layers picked together they move those layers as one
// - the user's own, added with Add to shelf (shelf_add.dart)
// Each is added to the picked layer as a card of its own, as many times as wanted (fx_file, empty_effect.dart putEffectFile).
// With nothing picked, a script creates its own layer as its head says, and the others go on a new layer.

(String, String)? _exprRecipesKey;
List<(String, String)>? _exprRecipesCache;

/// Clears cached expression recipe scans when shelf folders change on disk.
void forgetExpressionRecipes() {
  _exprRecipesKey = null;
  _exprRecipesCache = null;
}

/// The create scripts that are expressions, as (name from the file's head, file path).
/// A user's file replaces a library file of the same name, as the engine's doc_folders does.
List<(String, String)> expressionRecipes() {
  final key = (shelvesFolder(), EffectTiles.own);
  if (_exprRecipesKey == key && _exprRecipesCache != null) {
    return _exprRecipesCache!;
  }
  final by = <String, String>{};
  for (final dir in [
    '${key.$1}/create',
    '${key.$2}/recipes',
    '${key.$2}/create',
  ]) {
    // recipes/ is the user's folder under its former name, which doc_folders still reads.
    for (final f in filesUnder(dir, recursive: true)) {
      // Subfolders: shapes/, cavalry/, repeats/, over_footage/.
      final n = f.split('/').last;
      if (n.endsWith('.js') &&
          textOf(f).contains(RegExp(r'function\s+each\b'))) {
        by[n] = f;
      }
    }
  }
  final result = [
    for (final f in by.values)
      if (linesOf(f).firstOrNull case final first?
          when first.startsWith('// ') && first.contains(':'))
        (first.substring(3, first.indexOf(':')), f),
  ]..sort((a, b) => a.$1.toLowerCase().compareTo(b.$1.toLowerCase()));
  _exprRecipesKey = key;
  return _exprRecipesCache = result;
}

/// The tiles of the Expression group: scripts that are expressions, then the engine's motions, then the user's own.
List<CreateTile> expressionsOf(WorkspaceController ws) => [
  for (final (name, file) in expressionRecipes())
    CreateTile(
      name,
      AppGlyphs.copies,
      InspectorSkin.tonePlace,
      '',
      'On the picked thing, a card of its own (nothing picked: makes its own thing)',
      file: file,
      made: true,
      customUi: hasCustomCardUi(ws, file),
    ),
  for (final (name, file) in animatorsOf(ws))
    // A motion the user added is also in expressions/, the engine's motions folder. Its tile is the one below, with its own name.
    if (!shelfAdded(file))
      CreateTile(
        name,
        AppGlyphs.copies,
        InspectorSkin.tonePlace,
        '',
        'A motion, on the picked thing, a card of its own (nothing picked: on a new board)',
        file: file,
        customUi: hasCustomCardUi(ws, file),
      ),
  for (final (name, file) in relationsOf(ws))
    CreateTile(
      name,
      AppGlyphs.copies,
      InspectorSkin.tonePlace,
      '',
      'On a group, or on layers picked together, moves them as one (one picked layer: its copies or letters)',
      file: file,
      customUi: hasCustomCardUi(ws, file),
    ),
  for (final (name, file) in shelfExpressions())
    CreateTile(
      name,
      AppGlyphs.copies,
      InspectorSkin.tonePlace,
      '',
      'Your expression, on the picked thing (nothing picked: on a new board); its knobs are on its card',
      file: file,
      customUi: hasCustomCardUi(ws, file),
    ),
];
