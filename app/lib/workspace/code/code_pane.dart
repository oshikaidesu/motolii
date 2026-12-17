// The Code tab: the code of the selected layer, one cell for each of its cards that has code, in the order the cards act.
//
// It opens beside the Timeline, so the preview stays in sight above it and a line of code has the width of the window.
// A cell is the card's own code (EffectCode, shelf/effect_code.dart): the card in the Inspector and its cell here are
// one text, and typing here moves the card's sliders. A cell is as tall as its code and the tab scrolls, as a
// notebook's cells do (Jupyter). Any number of cells stay open; pressing a cell's head folds it.
// "Edit code" on a card in the Inspector unfolds its cell and scrolls to it (EffectCode.show).
// A cell is a card, so its head does what the card's head does in the Inspector: dragging it moves the effect up or
// down the layer's stack (fx_move), the eye switches it off, the bin takes it away. The strip under a cell's code
// makes it taller or shorter; the height is kept with the window's view, as which cells are folded is.
// Pressing a cell's name twice names the card, as a name is changed in Finder. The name is written in the code's first
// line ("// Name: what it does"), where the engine and the shelf read it, so it is kept in one place.
// Beside the cells is the list of what the code may say (functions_panel.dart), for the cell last asked for, or the
// first one open. The word "Functions" in the head hides and shows it.
import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/card_actions.dart' show CardGuide;
import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/card_meta_row.dart';
import 'package:motolii/inspector/values_card.dart' show CardBin, CardGrip;
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/io/open_in_host.dart'
    show externalEditorName, openInEditor;
import 'package:motolii/storage/shelf/shelf_disk.dart' show writeText;
import 'package:motolii/storage/shelf/shelf_meta.dart' show shelfMetaOfFile;
import 'package:motolii/storage/shelf/shelf_tags.dart' show ShelfTags;
import 'package:motolii/storage/io/disk.dart' show readText;
import 'package:motolii/widgets/painting/app_glyphs.dart' show AppGlyphs;
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;
import 'package:motolii/widgets/primitives/disclosure_triangle.dart';
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/widgets/primitives/panel_header.dart';
import 'package:motolii/widgets/painting/timeline_painters.dart'
    show TimelineGlyphs;
import 'package:motolii/widgets/overlays/tip.dart' show Tip;
import 'package:motolii/workspace/code/code_guide_view.dart' show CodeGuideView;
import 'package:motolii/workspace/code/expression_result.dart';
import 'package:motolii/workspace/code/functions_panel.dart';
import 'package:motolii/workspace/inspector_feed/cards.dart';
import 'package:motolii/workspace/code/code_field.dart' show CodeField;
import 'package:motolii/workspace/code/effect_code.dart';
import 'package:motolii/workspace/state/extensions/tiles/effect_put.dart'
    show emptyPut;
import 'package:motolii/workspace/dock/common/shelf_add.dart'
    show ShelfNameField;
import 'package:motolii/workspace/state/extensions/custom_panel/custom_panel_service.dart'
    show reloadAgentShelves;
import 'package:motolii/workspace/timeline/row_flags.dart' show RowFlags;
import 'package:motolii/workspace/state/document/engine_access.dart';
import 'package:motolii/workspace/state/inspector/card_guidance.dart'
    show cardGuideOf;
import 'package:motolii/workspace/state/inspector/inspector_actions.dart'
    show effectTitles, effectsOff, moveEffect, removeCard, toggleEffect;
import 'package:motolii/workspace/state/extensions/tiles/effect_code_cards.dart'
    show
        codeNameRefused,
        codeWritten,
        isVismPackPath,
        readVismPack,
        vismPackCells,
        vismPackDir;
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

/// The Code tab: the selected layer's code, a cell for each card that has code.
class CodePane extends StatefulWidget {
  const CodePane({super.key});
  @override
  State<CodePane> createState() => _CodePaneState();
}

class _CodePaneState extends State<CodePane> {
  /// The view state that keeps the height each cell was dragged to.
  static const _heights = 'code.heights';

  /// The view state that keeps per-file open/folded overrides inside `.vism/` and guided cells.
  static const _subOpen = 'code.subOpen';

  /// One key for each cell on screen, by layer and card, so a cell that was asked for can be scrolled to.
  final _cells = <String, GlobalKey>{};

  /// The request last scrolled to (EffectCode.asked), so each request scrolls once.
  (String, int)? _shown;

  /// Why a new expression was refused, shown under the cells until the next try.
  String _why = '';

  /// The cell whose name is being typed, by layer and card.
  String? _naming;

  /// The `(layerId, cellTitle)` and sub-file last focused by the user, so FunctionsPanel follows active editing.
  (int, String)? _activeCell;
  String? _activeSubPath;

  /// Names the card [was] of layer [t] [to]; null leaves it as it is. What the window keeps by the card's name (its
  /// cell folded, its height, the card switched off) is kept for the new name.
  void _name(
    WorkspaceController ws,
    int t,
    String was,
    EffectCode code,
    String? to,
    Iterable<String> taken,
    bool off,
  ) {
    setState(() => _naming = null);
    final name = to?.trim();
    if (name == null || name == was) return;
    if (codeNameRefused(name, taken) case final why when why.isNotEmpty) {
      ws.notice = why;
      return;
    }
    // The engine knows a card that is off by its name (fx_off): it is put on under the old name and off under the new.
    if (off) toggleEffect(ws, t, was);
    code.rename(name, (done, why) {
      if (!done) {
        ws.notice = why;
        return;
      }
      final folded = ws.viewOf(EffectCode.folded, const <String>{}),
          heights = ws.viewOf(_heights, const <String, double>{}),
          subOpen = ws.viewOf(_subOpen, const <String, bool>{});
      if (folded.contains(was)) {
        ws.setView(EffectCode.folded, {...folded, name}..remove(was));
      }
      if (heights['$t/$was'] case final h?) {
        ws.setView(_heights, {...heights, '$t/$name': h}..remove('$t/$was'));
      }
      final oldPrefix = '$t/$was/';
      if (subOpen.keys.any((k) => k.startsWith(oldPrefix))) {
        final next = {...subOpen};
        for (final e in subOpen.entries) {
          if (e.key.startsWith(oldPrefix)) {
            next['$t/$name/${e.key.substring(oldPrefix.length)}'] = e.value;
            next.remove(e.key);
          }
        }
        ws.setView(_subOpen, next);
      }
      if (_activeCell == (t, was)) {
        setState(() => _activeCell = (t, name));
      }
      if (off) toggleEffect(ws, t, name);
    });
  }

  void _scrollTo(GlobalKey cell) =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (cell.currentContext case final at?) {
          Scrollable.ensureVisible(
            at,
            duration: Motion.durOf(context, Motion.effectsFastDur),
          );
        }
      });

  void _addCode(
    WorkspaceController ws, {
    bool wgsl = false,
    bool mesh = false,
  }) {
    setState(() => _why = '');
    emptyPut(
      ws,
      expression: !wgsl,
      wgsl: wgsl,
      mesh: mesh,
      told: (why) {
        if (mounted) setState(() => _why = why);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    // The cells are the picked layer's cards and their code: words, not numbers.
    final ws = WorkspaceScope.of(context, {
      WorkspaceAspect.structure,
      WorkspaceAspect.picked,
      WorkspaceAspect.view,
    });
    final t = ws.selected ?? 0;
    if (!projectOpen(ws)) {
      return const _Said(
        'Pick a layer. Its code opens here, one cell for each effect and expression.',
      );
    }
    final layer = ws.layers.where((l) => l.id == ws.selected).firstOrNull;
    final isLocked =
        ws.selected != null && RowFlags(ws).isEffectivelyLocked(ws.selected!);
    final multiCount = ws.many.length;
    // The height each cell was dragged to, by layer and card; a cell not in it is as tall as its code.
    final heights = ws.viewOf(_heights, const <String, double>{});
    final cards = valueCards(ws, ws.selected) ?? const <CardDeclaration>[];
    final cells = [
      for (final c in cards)
        if (EffectCode.ofCard(
              ws,
              t,
              c.name,
              [for (final p in c.params) p.id],
              fit: true,
              height: heights['$t/${c.name}'],
              onHeight: (h) => ws.setView(
                _heights,
                h == null
                    ? ({...heights}..remove('$t/${c.name}'))
                    : {...heights, '$t/${c.name}': h},
              ),
            )
            case final code?)
          (c.name, code, [for (final p in c.params) p.id]),
    ];
    final activeCellKeys = {for (final (title, _, _) in cells) '$t/$title'};
    _cells.removeWhere((k, _) => !activeCellKeys.contains(k));
    if (ws.selected == null && cells.isEmpty) {
      return const _Said(
        'Pick a layer. Its code opens here, one cell for each effect and expression.',
      );
    }
    // The layer's effects in the order they act. A cell of one of them can be moved, switched off and taken away,
    // as its card can in the Inspector; the Script card's cell is not among them.
    final stack = effectTitles(ws, t), off = effectsOff(ws, t);
    final folded = ws.viewOf(EffectCode.folded, const <String>{});
    final tabs = ws.viewOf(EffectCode.tab, const <String, String>{});
    final subOpen = ws.viewOf(_subOpen, const <String, bool>{});
    final asked = ws.viewOf<(String, int)?>(EffectCode.asked, null);
    if (asked != null && asked != _shown) {
      _shown = asked;
      if (tabs[asked.$1] == null) {
        if (_cells['$t/${asked.$1}'] case final cell?) _scrollTo(cell);
      }
    }
    // The cell the lists beside the code are for: the active focused cell, else last asked, else first open.
    final open = [
      for (final (title, code, _) in cells)
        if (!folded.contains(title)) (title, code),
    ];
    final activeTitle = _activeCell?.$1 == t ? _activeCell!.$2 : null;
    final beside =
        open.where((c) => c.$1 == activeTitle).firstOrNull ??
        open.where((c) => c.$1 == asked?.$1).firstOrNull ??
        open.firstOrNull;
    final besideFile = () {
      if (beside == null) return null;
      final src = EffectCode.source(beside.$2.word);
      if (!isVismPackPath(src)) return src;
      final packCells = vismPackCells(src);
      if (_activeSubPath != null &&
          packCells.any((c) => c.path == _activeSubPath)) {
        return _activeSubPath!;
      }
      return packCells.where((c) => c.role != 'Vism UI').firstOrNull?.path ??
          packCells.firstOrNull?.path ??
          src;
    }();
    final lists = ws.viewOf('code.functions', false);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PanelHeader(
          layer == null
              ? 'Stage'
              : (multiCount > 1
                    ? '${layer.name} (1 of $multiCount)'
                    : layer.name),
          trailing: [
            if (isLocked) ...[
              Text('Locked', style: TextStyles.micro(Grey.g56)),
              SizedBox(width: Shape.s(8)),
            ],
            Text(switch (cells.length) {
              0 => 'no code yet',
              1 => '1 card with code',
              final n => '$n cards with code',
            }, style: TextStyles.label(Grey.g56)),
            SizedBox(width: Shape.s(10)),
            Pressable(
              key: const ValueKey('code-functions-toggle'),
              tip: lists
                  ? 'Hide Functions Reference'
                  : 'Show Functions Reference',
              onTap: () => ws.setView('code.functions', !lists),
              builder: (_, hot) => Container(
                height: Shape.z(20),
                padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: lists
                      ? WindowTokens.raised
                      : (hot ? WindowTokens.card : null),
                  borderRadius: Shape.round(WindowTokens.chipRadius),
                ),
                child: Text(
                  'Functions',
                  style: TextStyles.label(lists || hot ? Grey.g95 : Grey.g56)
                      .bold,
                ),
              ),
            ),
          ],
        ),
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (cells.isEmpty)
                        const _Said(
                          'Nothing on this layer has code yet. Put an expression or an effect on it from Create or Effects, paste code, or start an empty expression below.',
                        ),
                      // Dragging a cell's head to another's place moves its effect there in the layer's stack.
                      ReorderableList(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        itemCount: cells.length,
                        onReorderItem: (from, to) {
                          final a = stack.indexOf(cells[from].$1),
                              b = stack.indexOf(cells[to].$1);
                          if (a < 0 || b < 0 || a == b) return;
                          moveEffect(ws, t, cells[from].$1, b - a);
                        },
                        itemBuilder: (context, i) {
                          final (title, code, names) = cells[i];
                          final effect = stack.contains(title);
                          final prefix = '$t/$title/';
                          final cellSubOpen = <String, bool>{
                            for (final e in subOpen.entries)
                              if (e.key.startsWith(prefix))
                                e.key.substring(prefix.length): e.value,
                          };
                          final jump =
                              asked != null &&
                                  asked.$1 == title &&
                                  tabs[title] != null
                              ? (tabs[title]!, asked.$2)
                              : null;
                          return Focus(
                            key: _cells.putIfAbsent('$t/$title', GlobalKey.new),
                            canRequestFocus: false,
                            onFocusChange: (has) {
                              // Inner sub-file Focus fires first on bubble and sets _activeCell=(t,title);
                              // only clear _activeSubPath when switching to a different cell.
                              if (has && _activeCell != (t, title)) {
                                setState(() {
                                  _activeCell = (t, title);
                                  _activeSubPath = null;
                                });
                              }
                            },
                            child: _Cell(
                              title,
                              code,
                              open: !folded.contains(title),
                              subOpen: cellSubOpen,
                              onSetSubOpen: (id, openSub) => ws.setView(
                                _subOpen,
                                {...subOpen, '$prefix$id': openSub},
                              ),
                              onFocusFile: (path) {
                                if (_activeCell != (t, title) ||
                                    _activeSubPath != path) {
                                  setState(() {
                                    _activeCell = (t, title);
                                    _activeSubPath = path;
                                  });
                                }
                              },
                              jump: jump,
                              guide: cardGuideOf(ws, t, title, names),
                              onFold: () => ws.setView(
                                EffectCode.folded,
                                folded.contains(title)
                                    ? ({...folded}..remove(title))
                                    : {...folded, title},
                              ),
                              naming: _naming == '$t/$title'
                                  ? ShelfNameField(
                                      title,
                                      (to) => _name(ws, t, title, code, to, [
                                        for (final c in cards) c.name,
                                      ], off.contains(title)),
                                      small: false,
                                    )
                                  : null,
                              onName: !isLocked && code.named
                                  ? () => setState(() => _naming = '$t/$title')
                                  : null,
                              at: !isLocked && effect && stack.length > 1
                                  ? i
                                  : null,
                              off: off.contains(title),
                              onEye: !isLocked && effect
                                  ? () => toggleEffect(ws, t, title)
                                  : null,
                              onRemove: isLocked
                                  ? null
                                  : () => removeCard(ws, t, title, names),
                            ),
                          );
                        },
                      ),
                      if (!isLocked)
                        _AddRow(
                          layer == null ? 'New JS layer' : 'JS Motion',
                          _why,
                          () => _addCode(ws),
                          onAddShader: () => _addCode(ws, wgsl: true),
                          onAddMesh: () => _addCode(ws, wgsl: true, mesh: true),
                        ),
                    ],
                  ),
                ),
              ),
              if (lists) ...[
                Container(width: 1, color: WindowTokens.line),
                SizedBox(
                  width: Shape.z(300),
                  // A press in the list writes into the code, so it does not take the keys from it (CodeField).
                  child: TapRegion(
                    groupId: CodeField,
                    child: FunctionsPanel(besideFile),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// One cell: a head with the card's title and inline file jump buttons, and under it the vertically stacked code/files.
class _Cell extends StatefulWidget {
  const _Cell(
    this.title,
    this.code, {
    required this.open,
    required this.subOpen,
    required this.onSetSubOpen,
    this.onFocusFile,
    required this.jump,
    required this.guide,
    required this.onFold,
    required this.naming,
    required this.onName,
    required this.at,
    required this.off,
    required this.onEye,
    required this.onRemove,
  });
  final String title;
  final EffectCode code;
  final bool open;

  /// Explicit open/folded overrides for sub-files inside this cell; omitted entries use their default (processing steps open, others folded).
  final Map<String, bool> subOpen;
  final void Function(String id, bool open) onSetSubOpen;
  final ValueChanged<String>? onFocusFile;

  /// Pending external jump request `(targetId, seq)` triggered from Inspector (`?` or `</>`).
  final (String, int)? jump;
  final CardGuide? guide;
  final VoidCallback onFold;

  /// The field the name is typed in while the card is being named, and what starts the naming when the name is
  /// pressed twice; null for a card whose name is not the user's to give (an ISF's, the Script card's).
  final Widget? naming;
  final VoidCallback? onName;

  /// The cell's place among the cells when its head can be dragged to another place; null when it cannot.
  final int? at;

  /// Whether the card is switched off, and what switches it on and off; null for a card with no eye (the Script card).
  final bool off;
  final VoidCallback? onEye;
  final VoidCallback? onRemove;

  @override
  State<_Cell> createState() => _CellState();
}

typedef _CellEntry = ({
  String id,
  String label,
  String role,
  String? path,
  bool defaultOpen,
});

class _CellState extends State<_Cell> {
  final Map<String, String> _errors = {};
  final Map<String, GlobalKey> _subKeys = {};
  String? _ownedManifest;
  int? _handledJump;
  String? _focusedFileId;

  @override
  void initState() {
    super.initState();
    _maybeHandleJump();
  }

  @override
  void didUpdateWidget(_Cell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.code.thing != widget.code.thing ||
        oldWidget.code.word != widget.code.word ||
        oldWidget.code.slot != widget.code.slot) {
      _ownedManifest = null;
      _errors.clear();
      _subKeys.clear();
    }
    if (widget.jump != null && widget.jump?.$2 != _handledJump) {
      _maybeHandleJump();
    }
  }

  void _maybeHandleJump() {
    final jump = widget.jump;
    if (jump == null || jump.$2 == _handledJump) return;
    _handledJump = jump.$2;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final resolved = _resolveEntries();
      if (resolved.entries.isEmpty) {
        Scrollable.ensureVisible(
          context,
          duration: const Duration(milliseconds: 160),
          curve: Motion.ease,
        );
        return;
      }
      _jumpTo(jump.$1, resolved.entries);
    });
  }

  String get _manifest => _ownedManifest ?? EffectCode.source(widget.code.word);

  /// What the head says beside the title for single-file code without a guide: the property an After Effects
  /// expression is on, or the language from the file's ending.
  String get _on {
    final src = _manifest;
    if (isVismPackPath(src)) return 'Vism';
    final text = readText(src) ?? '';
    final named = RegExp(r'//\s*--property:\s*(\w+)')
        .firstMatch(text)
        ?.group(1);
    if (named != null && named.isNotEmpty) {
      return 'Expression: ${named[0].toUpperCase()}${named.substring(1)}';
    }
    if (widget.code.word.endsWith('.tgpu.js')) return 'TypeGPU';
    return _kindOf(widget.code.word);
  }

  static String _kindOf(String path) {
    if (path.endsWith('.tgpu.js')) return 'TypeGPU';
    return switch (path.split('.').last.toLowerCase()) {
      'wgsl' => 'WGSL',
      'fs' || 'glsl' => 'GLSL',
      'css' => 'CSS',
      'af' => 'Audio FX',
      'lua' || 'anm2' || 'obj2' => 'Lua',
      'json' => 'JSON',
      'md' => 'README.md',
      _ => 'JavaScript',
    };
  }

  /// Resolves every vertically stacked file section for `.vism/` bundles and guided single-file cards.
  /// Processing steps default to open; auxiliary files (`ui.js`, `example.json`, `Guide`) default to folded.
  ({bool isPack, String? readmeFile, List<_CellEntry> entries})
  _resolveEntries() {
    final src = _manifest;
    if (isVismPackPath(src)) {
      final pack = readVismPack(src);
      if (pack == null) {
        return (isPack: true, readmeFile: null, entries: const []);
      }
      final entries = <_CellEntry>[
        for (final step in pack.steps)
          (
            id: step.split('/').last,
            label: step.split('/').last,
            role: _kindOf(step),
            path: step,
            defaultOpen: true,
          ),
        if (pack.uiFile case final ui?)
          (
            id: ui.split('/').last,
            label: ui.split('/').last,
            role: 'Vism UI',
            path: ui,
            defaultOpen: false,
          ),
        if (pack.exampleFile case final ex?)
          (
            id: ex.split('/').last,
            label: ex.split('/').last,
            role: 'Example',
            path: ex,
            defaultOpen: false,
          ),
        if (widget.guide != null || pack.readmeFile != null)
          (
            id: 'guide',
            label: 'Guide',
            role: 'README.md',
            path: pack.readmeFile,
            defaultOpen: false,
          ),
      ];
      return (isPack: true, readmeFile: pack.readmeFile, entries: entries);
    }

    if (widget.guide != null) {
      return (
        isPack: false,
        readmeFile: null,
        entries: [
          (id: 'code', label: 'Code', role: _on, path: src, defaultOpen: true),
          const (
            id: 'guide',
            label: 'Guide',
            role: 'README.md',
            path: null,
            defaultOpen: false,
          ),
        ],
      );
    }

    return (isPack: false, readmeFile: null, entries: const []);
  }

  bool _isSubOpen(_CellEntry e) => widget.subOpen[e.id] ?? e.defaultOpen;

  void _saveSubFile(String subPath, String text) {
    final c = widget.code;
    final ws = c.ws;
    final fileName = subPath.split('/').last;
    void writeAndReload(String targetPath) {
      writeText(targetPath, text);
      if (targetPath.endsWith('.md') || targetPath.endsWith('.json')) {
        if (mounted) setState(() => _errors.remove(fileName));
        ws.reread();
      } else if (targetPath.endsWith('.ui.js') ||
          targetPath.endsWith('/ui.js')) {
        reloadAgentShelves(ws);
        if (mounted) setState(() => _errors.remove(fileName));
      } else {
        codeWritten(ws, targetPath, (done, why) {
          if (!mounted) return;
          setState(() {
            if (done) {
              _errors.remove(fileName);
            } else {
              _errors[fileName] = why.trim();
            }
          });
        });
      }
    }

    if (EffectCode.alone(ws, c.thing, c.word, c.slot) ||
        _ownedManifest != null) {
      writeAndReload(subPath);
      return;
    }
    final (_, toManifest, read) = EffectCode.copyOwn(
      ws,
      c.thing,
      c.word,
      c.slot,
    );
    _ownedManifest = toManifest;
    final newDir = vismPackDir(toManifest);
    ws.after(read, (_, _) => writeAndReload('$newDir/$fileName'));
  }

  /// Opens [subPath] (or the whole `.vism/` bundle folder / single script when null) in the external IDE,
  /// cloning a layer-local copy first if it is still a shelf original.
  void _openInIde({String? subPath}) {
    final c = widget.code;
    final ws = c.ws;
    final src = _manifest;
    final pack = isVismPackPath(src);
    final target = subPath ?? (pack ? vismPackDir(src) : src);
    if (EffectCode.alone(ws, c.thing, c.word, c.slot) ||
        _ownedManifest != null) {
      openInEditor(target);
      return;
    }
    final (_, to, read) = EffectCode.copyOwn(ws, c.thing, c.word, c.slot);
    if (pack) {
      _ownedManifest = to;
      final newDir = vismPackDir(to);
      final dest = subPath != null
          ? '$newDir/${subPath.split('/').last}'
          : newDir;
      ws.after(read, (_, _) => openInEditor(dest));
    } else {
      ws.after(read, (_, _) => openInEditor(to));
    }
  }

  /// Unfolds the cell and target sub-file without hiding sibling files, then scrolls it into sight.
  void _jumpTo(String id, List<_CellEntry> entries) {
    final targetId = id == 'code'
        ? (entries.where((e) => e.defaultOpen).firstOrNull?.id ??
              entries.firstOrNull?.id)
        : (entries.any((e) => e.id == id) ? id : entries.firstOrNull?.id);
    if (targetId == null) return;
    if (mounted) setState(() => _focusedFileId = targetId);
    if (!widget.open) widget.onFold();
    widget.onSetSubOpen(targetId, true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ctx = _subKeys[targetId]?.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 160),
          curve: Motion.ease,
          alignment: 0.08,
        );
      }
    });
  }

  /// The single-row head: fold/title on the left, scrollable file jump buttons in the middle, IDE/eye/bin/grip on the right.
  Widget _head({required bool isPack, required List<_CellEntry> entries}) {
    final hasFiles = entries.isNotEmpty;
    final files = [for (final e in entries) (id: e.id, label: e.label)];
    final openIds = {
      for (final e in entries)
        if (_isSubOpen(e)) e.id,
    };
    final ideTip = isPack
        ? 'Open ${vismPackDir(_manifest).split('/').last} in ${externalEditorName()}'
        : 'Open in ${externalEditorName()}';

    final titlePart = widget.naming != null
        ? Row(
            key: ValueKey('code-cell-head:${widget.title}'),
            mainAxisSize: hasFiles ? MainAxisSize.min : MainAxisSize.max,
            children: [
              DisclosureTriangle(open: widget.open, hot: false),
              SizedBox(width: Shape.s(6)),
              SizedBox(
                width: Shape.z(180),
                height: Shape.s(18),
                child: widget.naming,
              ),
            ],
          )
        : Pressable(
            onTap: widget.onFold,
            builder: (_, hot) {
              final label = GestureDetector(
                key: ValueKey('code-cell-name:${widget.title}'),
                onDoubleTap: widget.onName,
                child: Text(
                  widget.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyles.name(
                    widget.off ? Grey.g56 : (hot ? Grey.g95 : Grey.g91),
                  ),
                ),
              );
              return Row(
                key: ValueKey('code-cell-head:${widget.title}'),
                mainAxisSize: hasFiles ? MainAxisSize.min : MainAxisSize.max,
                children: [
                  DisclosureTriangle(open: widget.open, hot: hot),
                  SizedBox(width: Shape.s(6)),
                  if (hasFiles)
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: Shape.z(160)),
                      child: label,
                    )
                  else
                    Expanded(child: label),
                  if (!hasFiles) ...[
                    if (!widget.open)
                      ExpressionResult.mark(
                        EffectCode.source(widget.code.word),
                      ),
                    SizedBox(width: Shape.s(8)),
                    Text(_on, style: TextStyles.micro(Grey.g56)),
                    SizedBox(width: Shape.s(10)),
                  ],
                ],
              );
            },
          );

    return Container(
      height: Shape.z(26),
      padding: EdgeInsets.symmetric(horizontal: WindowTokens.inset),
      decoration: BoxDecoration(
        color: WindowTokens.card,
        border: Border(
          top: BorderSide(color: WindowTokens.line),
          bottom: widget.open
              ? BorderSide(color: WindowTokens.line)
              : BorderSide.none,
        ),
      ),
      child: Row(
        children: [
          if (hasFiles) ...[
            titlePart,
            SizedBox(width: Shape.s(10)),
            Expanded(
              child: CodeCellFileStrip(
                files: files,
                openIds: openIds,
                focusId: _focusedFileId,
                open: widget.open,
                onSelect: (id) => _jumpTo(id, entries),
                onBlankTap: widget.onFold,
              ),
            ),
            if (!widget.open)
              ExpressionResult.mark(EffectCode.source(widget.code.word)),
            SizedBox(width: Shape.s(8)),
          ] else
            Expanded(child: titlePart),
          Tip(
            ideTip,
            child: Pressable(
              key: ValueKey('code-cell-ide:${widget.title}'),
              onTap: _openInIde,
              builder: (_, h) => SizedBox(
                width: Shape.z(20),
                height: Shape.z(20),
                child: Center(
                  child: Glyph(
                    AppGlyphs.link,
                    size: 12,
                    color: h ? Grey.g95 : Grey.g56,
                    fade: true,
                  ),
                ),
              ),
            ),
          ),
          if (widget.onEye case final eye?)
            Pressable(
              key: ValueKey(
                'code-cell-${widget.off ? 'show' : 'hide'}:${widget.title}',
              ),
              tip: widget.off ? 'Enable Effect' : 'Bypass Effect',
              onTap: eye,
              builder: (_, h) => SizedBox(
                width: Shape.z(20),
                height: Shape.z(20),
                child: Center(
                  child: Glyph(
                    widget.off ? TimelineGlyphs.eyeOff : TimelineGlyphs.eye,
                    size: 12,
                    color: h ? Grey.g95 : Grey.g56,
                    fade: true,
                  ),
                ),
              ),
            ),
          if (widget.onRemove case final remove?)
            CardBin(remove, key: ValueKey('code-cell-remove:${widget.title}')),
          if (widget.at != null) const CardGrip(),
        ],
      ),
    );
  }

  Widget _subBody(
    _CellEntry e, {
    required bool isPack,
    required String? readmeFile,
  }) {
    if (e.id == 'guide' && widget.guide != null) {
      return CodeGuideView(
        cardName: widget.title,
        guide: widget.guide!,
        readmePath: readmeFile,
        onSaveReadme: isPack && readmeFile != null
            ? (text) => _saveSubFile(readmeFile, text)
            : null,
      );
    }
    final path = e.path;
    if (path == null) return const SizedBox.shrink();
    final err = _errors[e.id] ?? '';
    return Padding(
      padding: EdgeInsets.fromLTRB(
        Shape.s(8),
        Shape.s(6),
        WindowTokens.inset,
        Shape.s(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Focus(
            canRequestFocus: false,
            onFocusChange: (has) {
              if (has) widget.onFocusFile?.call(path);
            },
            child: CodeField(
              path,
              (text) => _saveSubFile(path, text),
              key: ValueKey('vism-subcell-code:$path'),
              fit: true,
            ),
          ),
          if (err.isNotEmpty)
            Padding(
              padding: EdgeInsets.only(top: Shape.s(4)),
              child: Text(err, style: TextStyles.micro(Role.error)),
            ),
        ],
      ),
    );
  }

  Widget _body({
    required bool isPack,
    required String? readmeFile,
    required List<_CellEntry> entries,
  }) {
    if (!isPack) {
      final guideEntry = entries.where((e) => e.id == 'guide').firstOrNull;
      final codeOpen = entries.isEmpty || _isSubOpen(entries.first);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (codeOpen)
            KeyedSubtree(
              key: _subKeys.putIfAbsent('code', GlobalKey.new),
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  WindowTokens.inset,
                  Shape.s(6),
                  WindowTokens.inset,
                  Shape.s(8),
                ),
                child: widget.code,
              ),
            ),
          if (guideEntry != null && widget.guide != null)
            Container(
              margin: EdgeInsets.only(left: WindowTokens.inset + Shape.s(4)),
              decoration: BoxDecoration(
                border: Border(left: BorderSide(color: WindowTokens.line)),
              ),
              child: KeyedSubtree(
                key: _subKeys.putIfAbsent('guide', GlobalKey.new),
                child: CodeSubCell(
                  id: guideEntry.id,
                  label: guideEntry.label,
                  role: guideEntry.role,
                  open: _isSubOpen(guideEntry),
                  topDivider: true,
                  onToggle: () =>
                      widget.onSetSubOpen('guide', !_isSubOpen(guideEntry)),
                  child: CodeGuideView(
                    cardName: widget.title,
                    guide: widget.guide!,
                  ),
                ),
              ),
            ),
        ],
      );
    }

    if (entries.isEmpty) return const SizedBox.shrink();
    return Container(
      margin: EdgeInsets.only(left: WindowTokens.inset + Shape.s(4)),
      decoration: BoxDecoration(
        border: Border(left: BorderSide(color: WindowTokens.line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < entries.length; i++)
            KeyedSubtree(
              key: _subKeys.putIfAbsent(entries[i].id, GlobalKey.new),
              child: CodeSubCell(
                id: entries[i].id,
                label: entries[i].label,
                role: entries[i].role,
                open: _isSubOpen(entries[i]),
                topDivider: i > 0,
                onToggle: () =>
                    widget.onSetSubOpen(entries[i].id, !_isSubOpen(entries[i])),
                onOpenInIde: entries[i].path != null
                    ? () => _openInIde(subPath: entries[i].path)
                    : null,
                child: _subBody(
                  entries[i],
                  isPack: true,
                  readmeFile: readmeFile,
                ),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final resolved = _resolveEntries();
    final validIds = {for (final e in resolved.entries) e.id};
    _subKeys.removeWhere((k, _) => !validIds.contains(k));
    final head = _head(isPack: resolved.isPack, entries: resolved.entries);
    final sm = shelfMetaOfFile(EffectCode.source(widget.code.word));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.at case final i?)
          ReorderableDragStartListener(
            key: ValueKey('code-cell-drag:${widget.title}'),
            index: i,
            child: head,
          )
        else
          head,
        CardMetaRow(
          widget.title,
          meta: sm == null
              ? null
              : CardMetaInfo(
                  author: sm.author,
                  license: sm.license,
                  source: sm.source,
                  origin: sm.origin,
                ),
          tagsListenable: ShelfTags.shared,
          ownTags: (name) => ShelfTags.shared.ownOf('Effects', name),
          onSetTags: (name, tags) =>
              ShelfTags.shared.setOwn('Effects', name, tags),
          completeTags: (q) => ShelfTags.shared.completing('Effects', q),
          license: true,
          padding: EdgeInsets.fromLTRB(
            WindowTokens.inset + Shape.s(18),
            0,
            WindowTokens.inset,
            Shape.s(4),
          ),
          fieldKey: ValueKey('code-cell-tag-input:${widget.title}'),
        ),
        if (widget.open)
          _body(
            isPack: resolved.isPack,
            readmeFile: resolved.readmeFile,
            entries: resolved.entries,
          ),
      ],
    );
  }
}

/// One vertically stacked file section inside an expanded `.vism/` (or guided) Code cell.
class CodeSubCell extends StatelessWidget {
  const CodeSubCell({
    super.key,
    required this.id,
    required this.label,
    required this.role,
    required this.open,
    required this.onToggle,
    required this.child,
    this.topDivider = false,
    this.onOpenInIde,
  });
  final String id;
  final String label;
  final String role;
  final bool open;
  final VoidCallback onToggle;
  final Widget child;
  final bool topDivider;
  final VoidCallback? onOpenInIde;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        height: Shape.z(22),
        padding: EdgeInsets.fromLTRB(Shape.s(8), 0, WindowTokens.inset, 0),
        decoration: BoxDecoration(
          color: open ? Grey.g10 : null,
          border: Border(
            top: topDivider ? BorderSide(color: Grey.g15) : BorderSide.none,
            bottom: open ? BorderSide(color: Grey.g15) : BorderSide.none,
          ),
        ),
        child: Row(
          children: [
            Expanded(
              child: Pressable(
                key: ValueKey('code-subcell-head:$id'),
                onTap: onToggle,
                builder: (_, hot) => Row(
                  children: [
                    DisclosureTriangle(open: open, hot: hot),
                    SizedBox(width: Shape.s(6)),
                    Expanded(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style:
                            TextStyles.micro(
                              open ? Grey.g91 : (hot ? Grey.g91 : Grey.g63),
                            ).copyWith(
                              fontWeight: open
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                            ),
                      ),
                    ),
                    SizedBox(width: Shape.s(8)),
                    Text(role, style: TextStyles.micro(Grey.g44)),
                  ],
                ),
              ),
            ),
            if (onOpenInIde case final openIde?) ...[
              SizedBox(width: Shape.s(8)),
              Tip(
                'Open $label in ${externalEditorName()}',
                child: Pressable(
                  key: ValueKey('code-subcell-ide:$id'),
                  onTap: openIde,
                  builder: (_, h) => Glyph(
                    AppGlyphs.link,
                    size: 11,
                    color: h ? Grey.g95 : Grey.g44,
                    fade: true,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
      if (open) child,
    ],
  );
}

/// One file entry inside a Code cell's single-row header jump strip.
typedef CodeCellFile = ({String id, String label});

/// Horizontally scrollable inline file jump strip embedded inside a 26px Code cell header.
/// Highlights every currently expanded file and shows subtle edge fades only when overflowing.
class CodeCellFileStrip extends StatefulWidget {
  const CodeCellFileStrip({
    super.key,
    required this.files,
    required this.openIds,
    required this.onSelect,
    this.focusId,
    this.open = true,
    this.onBlankTap,
  });
  final List<CodeCellFile> files;
  final Set<String> openIds;
  final String? focusId;
  final ValueChanged<String> onSelect;
  final bool open;
  final VoidCallback? onBlankTap;

  @override
  State<CodeCellFileStrip> createState() => _CodeCellFileStripState();
}

class _CodeCellFileStripState extends State<CodeCellFileStrip> {
  final _scroll = ScrollController();
  final _itemKeys = <String, GlobalKey>{};
  bool _fadeLeft = false;
  bool _fadeRight = false;

  @override
  void initState() {
    super.initState();
    _scheduleCheck();
  }

  @override
  void didUpdateWidget(CodeCellFileStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    final validIds = {for (final f in widget.files) f.id};
    _itemKeys.removeWhere((k, _) => !validIds.contains(k));
    if (oldWidget.files.length != widget.files.length ||
        oldWidget.focusId != widget.focusId) {
      _scheduleCheck(scrollToFocus: oldWidget.focusId != widget.focusId);
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _scheduleCheck({bool scrollToFocus = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _syncFade(_scroll.position);
      if (scrollToFocus && widget.focusId != null) {
        final ctx = _itemKeys[widget.focusId]?.currentContext;
        if (ctx != null && _scroll.position.maxScrollExtent > 0) {
          Scrollable.ensureVisible(
            ctx,
            duration: Motion.dur,
            curve: Motion.ease,
            alignment: 0.5,
          );
        }
      }
    });
  }

  void _syncFade(ScrollMetrics m) {
    final left = m.pixels > 1.0;
    final right = m.pixels < m.maxScrollExtent - 1.0;
    if (left != _fadeLeft || right != _fadeRight) {
      setState(() {
        _fadeLeft = left;
        _fadeRight = right;
      });
    }
  }

  Widget _fadeWrap(Widget child) {
    if (!_fadeLeft && !_fadeRight) return child;
    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (bounds) {
        final w = bounds.width;
        final edge = w <= 0 ? 0.0 : (14.0 / w).clamp(0.0, 0.25);
        final opaque = Grey.g100;
        final clear = Grey.g100.withValues(alpha: 0);
        return LinearGradient(
          colors: [
            _fadeLeft ? clear : opaque,
            opaque,
            opaque,
            _fadeRight ? clear : opaque,
          ],
          stops: [
            0.0,
            _fadeLeft ? edge : 0.0,
            _fadeRight ? 1.0 - edge : 1.0,
            1.0,
          ],
        ).createShader(bounds);
      },
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final strip = NotificationListener<ScrollNotification>(
      onNotification: (n) {
        _syncFade(n.metrics);
        return false;
      },
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: (n) {
          _syncFade(n.metrics);
          return false;
        },
        child: SingleChildScrollView(
          controller: _scroll,
          scrollDirection: Axis.horizontal,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < widget.files.length; i++) ...[
                if (i > 0) SizedBox(width: Shape.s(2)),
                _fileButton(widget.files[i]),
              ],
            ],
          ),
        ),
      ),
    );
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: widget.onBlankTap,
      child: Align(alignment: Alignment.centerLeft, child: _fadeWrap(strip)),
    );
  }

  Widget _fileButton(CodeCellFile f) {
    final key = _itemKeys.putIfAbsent(f.id, GlobalKey.new);
    return KeyedSubtree(
      key: key,
      child: Pressable(
        key: ValueKey('code-cell-tab:${f.id}'),
        onTap: () => widget.onSelect(f.id),
        builder: (_, hot) {
          final on = widget.open && widget.openIds.contains(f.id);
          return AnimatedContainer(
            duration: Motion.dur,
            curve: Motion.ease,
            height: Shape.z(18),
            padding: EdgeInsets.symmetric(horizontal: Shape.s(7)),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: on ? Grey.g26 : (hot ? Grey.g20 : null),
              borderRadius: Shape.round(WindowTokens.chipRadius),
            ),
            child: Text(
              f.label,
              maxLines: 1,
              softWrap: false,
              style: TextStyles.micro(
                on ? Grey.g95 : (hot ? Grey.g91 : Grey.g63),
              ).copyWith(fontWeight: on ? FontWeight.w600 : FontWeight.w500),
            ),
          );
        },
      ),
    );
  }
}

/// The row under the cells that starts Motolii's two native code pillars (JS Motion + WGSL Shader); [why] is why the last try was refused.
class _AddRow extends StatelessWidget {
  const _AddRow(
    this.label,
    this.why,
    this.onTap, {
    this.onAddShader,
    this.onAddMesh,
  });
  final String label, why;
  final VoidCallback onTap;
  final VoidCallback? onAddShader;
  final VoidCallback? onAddMesh;

  @override
  Widget build(BuildContext context) => Container(
    height: Shape.z(26),
    padding: EdgeInsets.symmetric(horizontal: WindowTokens.inset),
    decoration: BoxDecoration(
      border: Border(top: BorderSide(color: WindowTokens.line)),
    ),
    child: Row(
      children: [
        Pressable(
          key: const ValueKey('code-new-expression'),
          tip: 'Attach a procedural JS each() motion cell',
          onTap: onTap,
          builder: (_, hot) => Padding(
            padding: EdgeInsets.symmetric(vertical: Shape.s(4)),
            child: Text(
              '+  $label',
              style: TextStyles.label(hot ? Grey.g95 : Grey.g63),
            ),
          ),
        ),
        if (onAddShader != null) ...[
          SizedBox(width: Shape.s(14)),
          Pressable(
            key: const ValueKey('code-new-shader'),
            tip: 'Attach a native WebGPU WGSL pixel shader cell',
            onTap: onAddShader,
            builder: (_, hot) => Padding(
              padding: EdgeInsets.symmetric(vertical: Shape.s(4)),
              child: Text(
                '+  WGSL Shader',
                style: TextStyles.label(hot ? Grey.g95 : Grey.g63),
              ),
            ),
          ),
        ],
        if (onAddMesh != null) ...[
          SizedBox(width: Shape.s(14)),
          Pressable(
            key: const ValueKey('code-new-mesh'),
            tip: 'Attach a GPU @compute WGSL vertex deformer (auto-subdivides 2D layers into a mesh)',
            onTap: onAddMesh,
            builder: (_, hot) => Padding(
              padding: EdgeInsets.symmetric(vertical: Shape.s(4)),
              child: Text(
                '+  WGSL Mesh',
                style: TextStyles.label(hot ? Grey.g95 : Grey.g63),
              ),
            ),
          ),
        ],
        if (why.isNotEmpty) ...[
          SizedBox(width: Shape.s(8)),
          Expanded(
            child: Text(
              why,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyles.label(Role.error),
            ),
          ),
        ],
      ],
    ),
  );
}

/// A line that says what is empty here and what to do.
class _Said extends StatelessWidget {
  const _Said(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.all(Shape.s(24)),
    child: Text(
      text,
      textAlign: TextAlign.center,
      style: TextStyles.label(Grey.g63),
    ),
  );
}
