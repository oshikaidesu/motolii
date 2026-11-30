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

import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/card_meta_row.dart';
import 'package:motolii/inspector/values_card.dart' show CardBin, CardGrip;
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/open_in_host.dart'
    show externalEditorName, openInEditor;
import 'package:motolii/storage/shelf/shelf_disk.dart' show writeText;
import 'package:motolii/storage/shelf/shelf_meta.dart' show shelfMetaOfFile;
import 'package:motolii/storage/text_file.dart' show readText;
import 'package:motolii/widgets/app_glyphs.dart' show AppGlyphs;
import 'package:motolii/widgets/controls.dart' show Pressable;
import 'package:motolii/widgets/disclosure_triangle.dart';
import 'package:motolii/widgets/glyphs.dart' show Glyph;
import 'package:motolii/widgets/panel_header.dart';
import 'package:motolii/widgets/timeline_painters.dart' show TimelineGlyphs;
import 'package:motolii/widgets/tip.dart' show Tip;
import 'package:motolii/workspace/code/expression_result.dart';
import 'package:motolii/workspace/code/functions_panel.dart';
import 'package:motolii/workspace/inspector_feed/cards.dart';
import 'package:motolii/workspace/shelf/code_field.dart' show CodeField;
import 'package:motolii/workspace/shelf/effect_code.dart';
import 'package:motolii/workspace/shelf/empty_effect.dart';
import 'package:motolii/workspace/shelf/shelf_add.dart' show ShelfNameField;
import 'package:motolii/workspace/state/custom_panel/custom_panel_service.dart'
    show reloadAgentShelves;
import 'package:motolii/workspace/state/engine_access.dart';
import 'package:motolii/workspace/state/tiles/effect_code_cards.dart'
    show codeNameRefused, codeWritten, isVismPackPath, vismPackCells;
import 'package:motolii/workspace/state/inspector/inspector_actions.dart'
    show effectTitles, effectsOff, moveEffect, removeCard, toggleEffect;
import 'package:motolii/workspace/state/workspace_aspect.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';

/// The Code tab: the selected layer's code, a cell for each card that has code.
class CodePane extends StatefulWidget {
  const CodePane({super.key});
  @override
  State<CodePane> createState() => _CodePaneState();
}

class _CodePaneState extends State<CodePane> {
  /// The view state that keeps the height each cell was dragged to.
  static const _heights = 'code.heights';

  /// One key for each cell on screen, by layer and card, so a cell that was asked for can be scrolled to.
  final _cells = <String, GlobalKey>{};

  /// The request last scrolled to (EffectCode.asked), so each request scrolls once.
  (String, int)? _shown;

  /// Why a new expression was refused, shown under the cells until the next try.
  String _why = '';

  /// The cell whose name is being typed, by layer and card.
  String? _naming;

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
          heights = ws.viewOf(_heights, const <String, double>{});
      if (folded.contains(was)) {
        ws.setView(EffectCode.folded, {...folded, name}..remove(was));
      }
      if (heights['$t/$was'] case final h?) {
        ws.setView(_heights, {...heights, '$t/$name': h}..remove('$t/$was'));
      }
      if (off) toggleEffect(ws, t, name);
    });
  }

  void _scrollTo(GlobalKey cell) =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (cell.currentContext case final at?) {
          Scrollable.ensureVisible(
            at,
            duration: const Duration(milliseconds: 160),
          );
        }
      });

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
    final asked = ws.viewOf<(String, int)?>(EffectCode.asked, null);
    if (asked != null && asked != _shown) {
      _shown = asked;
      if (_cells['$t/${asked.$1}'] case final cell?) _scrollTo(cell);
    }
    // The cell the lists beside the code are for: the one last asked for if it is open, else the first open one.
    final open = [
      for (final (title, code, _) in cells)
        if (!folded.contains(title)) (title, code),
    ];
    final beside =
        open.where((c) => c.$1 == asked?.$1).firstOrNull ?? open.firstOrNull;
    final besideFile = () {
      if (beside == null) return null;
      final src = EffectCode.source(beside.$2.word);
      if (!isVismPackPath(src)) return src;
      final packCells = vismPackCells(src);
      return packCells.where((c) => c.role != 'Vism UI').firstOrNull?.path ??
          packCells.firstOrNull?.path ??
          src;
    }();
    final lists = ws.viewOf('code.functions', false);
    void add() {
      setState(() => _why = '');
      emptyPut(
        ws,
        expression: true,
        told: (why) {
          if (mounted) setState(() => _why = why);
        },
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PanelHeader(
          layer?.name ?? '',
          trailing: [
            Text(switch (cells.length) {
              0 => 'no code yet',
              1 => '1 card with code',
              final n => '$n cards with code',
            }, style: TextStyles.label(Grey.g56)),
            SizedBox(width: Shape.s(10)),
            Pressable(
              onTap: () => ws.setView('code.functions', !lists),
              builder: (_, hot) => Text(
                'Functions',
                key: const ValueKey('code-functions-toggle'),
                style: TextStyles.label(lists || hot ? Grey.g95 : Grey.g56)
                    .bold,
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
                          return _Cell(
                            title,
                            code,
                            key: _cells.putIfAbsent('$t/$title', GlobalKey.new),
                            open: !folded.contains(title),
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
                            onName: code.named
                                ? () => setState(() => _naming = '$t/$title')
                                : null,
                            at: effect && stack.length > 1 ? i : null,
                            off: off.contains(title),
                            onEye: effect
                                ? () => toggleEffect(ws, t, title)
                                : null,
                            onRemove: () => removeCard(ws, t, title, names),
                          );
                        },
                      ),
                      _AddRow('New expression', _why, add),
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

/// One cell: a head with the card's title and what its code is on or written in, and under it the code, unless folded.
class _Cell extends StatefulWidget {
  const _Cell(
    this.title,
    this.code, {
    super.key,
    required this.open,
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
  final VoidCallback onRemove;

  @override
  State<_Cell> createState() => _CellState();
}

class _CellState extends State<_Cell> {
  /// What the head says beside the title: the property an After Effects expression is on, as After Effects' Timeline
  /// names it under the layer (`// --property:rotation` says Expression: Rotation, read as engine/community/sites/adapter.cpp
  /// reads it); for any other code, what it is written in, said by the file's ending.
  String get _on {
    final src = EffectCode.source(widget.code.word);
    if (isVismPackPath(src)) {
      final n = vismPackCells(src).length;
      return 'Vism Pack · $n ${n == 1 ? 'cell' : 'cells'}';
    }
    final text = readText(src) ?? '';
    final named = RegExp(r'//\s*--property:\s*(\w+)')
        .firstMatch(text)
        ?.group(1);
    if (named != null && named.isNotEmpty) {
      return 'Expression: ${named[0].toUpperCase()}${named.substring(1)}';
    }
    if (widget.code.word.endsWith('.tgpu.js')) return 'TypeGPU';
    return switch (widget.code.word.split('.').last) {
      'wgsl' => 'WGSL',
      'fs' || 'glsl' => 'GLSL',
      'css' => 'CSS',
      'af' => 'Audio FX',
      'lua' || 'anm2' || 'obj2' => 'Lua',
      _ => 'JavaScript',
    };
  }

  /// Opens this cell's file in the detected external IDE, making a layer-local copy first if it is still a shelf original.
  void _openInIde() {
    final c = widget.code;
    final ws = c.ws;
    if (EffectCode.alone(ws, c.thing, c.word, c.slot)) {
      openInEditor(EffectCode.source(c.word));
      return;
    }
    final (_, to, read) = EffectCode.copyOwn(ws, c.thing, c.word, c.slot);
    ws.after(read, (_, _) => openInEditor(to));
  }

  /// The head: a press folds the cell, a drag moves it. Its eye and bin are the card's in the Inspector.
  Widget _head() => Container(
    height: Shape.z(26),
    padding: EdgeInsets.symmetric(horizontal: WindowTokens.inset),
    decoration: BoxDecoration(
      color: WindowTokens.card,
      border: Border(top: BorderSide(color: WindowTokens.line)),
    ),
    child: Row(
      children: [
        Expanded(
          child: Pressable(
            onTap: widget.onFold,
            builder: (_, hot) => Row(
              key: ValueKey('code-cell-head:${widget.title}'),
              children: [
                DisclosureTriangle(open: widget.open, hot: hot),
                SizedBox(width: Shape.s(6)),
                if (widget.naming case final field?)
                  SizedBox(
                    width: Shape.z(180),
                    height: Shape.s(18),
                    child: field,
                  )
                else
                  Flexible(
                    child: GestureDetector(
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
                    ),
                  ),
                const Spacer(),
                if (!widget.open)
                  ExpressionResult.mark(EffectCode.source(widget.code.word)),
                Text(_on, style: TextStyles.micro(Grey.g56)),
                SizedBox(width: Shape.s(10)),
              ],
            ),
          ),
        ),
        Tip(
          'Open in ${externalEditorName()}',
          child: Pressable(
            key: ValueKey('code-cell-ide:${widget.title}'),
            onTap: _openInIde,
            builder: (_, h) => Padding(
              padding: EdgeInsets.only(right: Shape.s(6)),
              child: Glyph(
                AppGlyphs.link,
                size: 12,
                color: h ? Grey.g95 : Grey.g56,
                fade: true,
              ),
            ),
          ),
        ),
        if (widget.onEye case final eye?)
          Pressable(
            key: ValueKey(
              'code-cell-${widget.off ? 'show' : 'hide'}:${widget.title}',
            ),
            onTap: eye,
            builder: (_, h) => Padding(
              padding: EdgeInsets.only(right: Shape.s(6)),
              child: Glyph(
                widget.off ? TimelineGlyphs.eyeOff : TimelineGlyphs.eye,
                size: 12,
                color: h ? Grey.g95 : Grey.g56,
                fade: true,
              ),
            ),
          ),
        CardBin(
          widget.onRemove,
          key: ValueKey('code-cell-remove:${widget.title}'),
        ),
        if (widget.at != null) const CardGrip(),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (widget.at case final i?)
        ReorderableDragStartListener(
          key: ValueKey('code-cell-drag:${widget.title}'),
          index: i,
          child: _head(),
        )
      else
        _head(),
      CardMetaRow(
        widget.title,
        meta: shelfMetaOfFile(EffectCode.source(widget.code.word)),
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
        isVismPackPath(EffectCode.source(widget.code.word))
            ? _PackNestedCells(
                ws: widget.code.ws,
                thing: widget.code.thing,
                manifestWord: widget.code.word,
                slot: widget.code.slot,
              )
            : Padding(
                padding: EdgeInsets.fromLTRB(
                  WindowTokens.inset,
                  Shape.s(4),
                  WindowTokens.inset,
                  Shape.s(8),
                ),
                child: widget.code,
              ),
    ],
  );
}

/// Nested notebook sub-cells for a multi-code Vism pack (`vism.json`):
/// exposes Vism UI (`.ui.js`) and every step (Expression / p5.js / WGSL / ISF)
/// inside the parent pack cell so users can inspect or hack any layer directly.
class _PackNestedCells extends StatefulWidget {
  const _PackNestedCells({
    required this.ws,
    required this.thing,
    required this.manifestWord,
    required this.slot,
  });
  final WorkspaceController ws;
  final int thing;
  final String manifestWord;
  final String slot;

  @override
  State<_PackNestedCells> createState() => _PackNestedCellsState();
}

class _PackNestedCellsState extends State<_PackNestedCells> {
  final Set<String> _closed = {};
  bool _initializedFolds = false;
  final Map<String, String> _errors = {};
  String? _ownedManifest;

  @override
  void didUpdateWidget(_PackNestedCells oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.thing != widget.thing ||
        oldWidget.manifestWord != widget.manifestWord ||
        oldWidget.slot != widget.slot) {
      _ownedManifest = null;
      _errors.clear();
      _closed.clear();
      _initializedFolds = false;
    }
  }

  String get _manifest =>
      _ownedManifest ?? EffectCode.source(widget.manifestWord);

  void _ensureInitialFolds(List<({String role, String path})> cells) {
    if (_initializedFolds) return;
    _initializedFolds = true;
    // Start with the `.ui.js` sub-cell collapsed when executable steps exist so
    // the nested notebook immediately shows every step's code alongside the UI header.
    if (cells.length >= 2) {
      for (final c in cells) {
        if (c.role == 'Vism UI') _closed.add(c.path.split('/').last);
      }
    }
  }

  void _saveSubFile(String subPath, String text) {
    final ws = widget.ws;
    final fileName = subPath.split('/').last;
    void writeAndReload(String targetPath) {
      writeText(targetPath, text);
      if (targetPath.endsWith('.ui.js') || targetPath.endsWith('/ui.js')) {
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

    if (EffectCode.alone(ws, widget.thing, widget.manifestWord, widget.slot) ||
        _ownedManifest != null) {
      writeAndReload(subPath);
      return;
    }
    final (_, toManifest, read) = EffectCode.copyOwn(
      ws,
      widget.thing,
      widget.manifestWord,
      widget.slot,
    );
    _ownedManifest = toManifest;
    final newDir = toManifest.endsWith('.vism')
        ? toManifest
        : toManifest.substring(0, toManifest.lastIndexOf('/'));
    ws.after(read, (_, _) => writeAndReload('$newDir/$fileName'));
  }

  @override
  Widget build(BuildContext context) {
    final cells = vismPackCells(_manifest);
    _ensureInitialFolds(cells);
    return Container(
      margin: EdgeInsets.fromLTRB(
        WindowTokens.inset + Shape.s(8),
        Shape.s(4),
        WindowTokens.inset,
        Shape.s(8),
      ),
      padding: EdgeInsets.only(left: Shape.s(8)),
      decoration: BoxDecoration(
        border: Border(
          left: BorderSide(
            color: Accent.fill.withValues(alpha: 0.45),
            width: 2,
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [for (final c in cells) _subCell(c.role, c.path)],
      ),
    );
  }

  Widget _subCell(String role, String path) {
    final name = path.split('/').last;
    final open = !_closed.contains(name);
    final err = _errors[name] ?? '';
    return Padding(
      padding: EdgeInsets.only(bottom: Shape.s(6)),
      child: Container(
        decoration: BoxDecoration(
          color: WindowTokens.well,
          borderRadius: Shape.round(WindowTokens.radius),
          border: Border.all(color: WindowTokens.line),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              height: Shape.z(22),
              padding: EdgeInsets.symmetric(horizontal: Shape.s(8)),
              child: Row(
                children: [
                  Expanded(
                    child: Pressable(
                      onTap: () => setState(() {
                        if (!_closed.remove(name)) _closed.add(name);
                      }),
                      builder: (_, hot) => Row(
                        key: ValueKey('vism-subcell-head:$name'),
                        children: [
                          DisclosureTriangle(open: open, hot: hot),
                          SizedBox(width: Shape.s(5)),
                          Text(
                            role,
                            style: TextStyles.micro(Accent.ink)
                                .copyWith(fontWeight: FontWeight.w700),
                          ),
                          SizedBox(width: Shape.s(6)),
                          Flexible(
                            child: Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyles.micro(
                                hot ? Grey.g95 : Grey.g76,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  Tip(
                    'Open in ${externalEditorName()}',
                    child: Pressable(
                      onTap: () => openInEditor(path),
                      builder: (_, h) => Glyph(
                        AppGlyphs.link,
                        size: 11,
                        color: h ? Grey.g95 : Grey.g56,
                        fade: true,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (open)
              Padding(
                padding: EdgeInsets.fromLTRB(
                  Shape.s(6),
                  0,
                  Shape.s(6),
                  Shape.s(6),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    CodeField(
                      path,
                      (text) => _saveSubFile(path, text),
                      key: ValueKey('vism-subcell-code:$path'),
                      fit: true,
                    ),
                    if (err.isNotEmpty)
                      Padding(
                        padding: EdgeInsets.only(top: Shape.s(4)),
                        child: Text(err, style: TextStyles.micro(Role.error)),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// The row under the cells that starts an empty expression on the layer; [why] is why the last try was refused.
class _AddRow extends StatelessWidget {
  const _AddRow(this.label, this.why, this.onTap);
  final String label, why;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Pressable(
    onTap: onTap,
    builder: (_, hot) => Container(
      key: const ValueKey('code-new-expression'),
      height: Shape.z(26),
      padding: EdgeInsets.symmetric(horizontal: WindowTokens.inset),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: WindowTokens.line)),
      ),
      child: Row(
        children: [
          Text('+  $label', style: TextStyles.label(hot ? Grey.g95 : Grey.g63)),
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
