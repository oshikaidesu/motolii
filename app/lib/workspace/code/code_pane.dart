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
import 'package:motolii/workspace/code/code_guide_view.dart' show CodeGuideView;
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
import 'package:motolii/workspace/state/inspector/card_guidance.dart'
    show cardGuideOf;
import 'package:motolii/workspace/state/inspector/inspector_actions.dart'
    show effectTitles, effectsOff, moveEffect, removeCard, toggleEffect;
import 'package:motolii/workspace/state/tiles/effect_code_cards.dart'
    show
        codeNameRefused,
        codeWritten,
        isVismPackPath,
        readVismPack,
        vismPackCells,
        vismPackDir;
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
    final tabs = ws.viewOf(EffectCode.tab, const <String, String>{});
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
                            activeTab: tabs[title],
                            onTab: (id) => ws.setView(EffectCode.tab, {
                              ...tabs,
                              title: id,
                            }),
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
    required this.activeTab,
    required this.onTab,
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
  final String? activeTab;
  final ValueChanged<String> onTab;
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
  final VoidCallback onRemove;

  @override
  State<_Cell> createState() => _CellState();
}

class _CellState extends State<_Cell> {
  final Map<String, String> _errors = {};
  String? _ownedManifest;

  @override
  void didUpdateWidget(_Cell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.code.thing != widget.code.thing ||
        oldWidget.code.word != widget.code.word ||
        oldWidget.code.slot != widget.code.slot) {
      _ownedManifest = null;
      _errors.clear();
    }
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
    return switch (widget.code.word.split('.').last) {
      'wgsl' => 'WGSL',
      'fs' || 'glsl' => 'GLSL',
      'css' => 'CSS',
      'af' => 'Audio FX',
      'lua' || 'anm2' || 'obj2' => 'Lua',
      _ => 'JavaScript',
    };
  }

  /// Resolves the cell's inline file buttons and active file for both `.vism/` bundles and single-file cards.
  ({
    bool isPack,
    String? readmeFile,
    List<CodeCellFile> files,
    String? activeId,
    String? activePath,
  })
  _resolveFiles() {
    final src = _manifest;
    if (isVismPackPath(src)) {
      final pack = readVismPack(src);
      if (pack == null) {
        return (
          isPack: true,
          readmeFile: null,
          files: const [],
          activeId: null,
          activePath: src,
        );
      }
      final fileMap = <String, String>{};
      final files = <CodeCellFile>[];
      for (final step in pack.steps) {
        final name = step.split('/').last;
        fileMap[name] = step;
        files.add((id: name, label: name));
      }
      if (pack.uiFile case final ui?) {
        final name = ui.split('/').last;
        fileMap[name] = ui;
        files.add((id: name, label: name));
      }
      if (pack.exampleFile case final ex?) {
        final name = ex.split('/').last;
        fileMap[name] = ex;
        files.add((id: name, label: name));
      }
      if (widget.guide != null || pack.readmeFile != null) {
        files.add((id: 'guide', label: 'Guide'));
      }
      if (files.isEmpty) {
        return (
          isPack: true,
          readmeFile: pack.readmeFile,
          files: const [],
          activeId: null,
          activePath: src,
        );
      }
      final firstCodeId = pack.steps.isNotEmpty
          ? pack.steps.first.split('/').last
          : files.first.id;
      final requested = widget.activeTab;
      final activeId = requested == 'code'
          ? firstCodeId
          : (requested != null && files.any((f) => f.id == requested)
                ? requested
                : firstCodeId);
      final activePath = activeId == 'guide'
          ? pack.readmeFile
          : fileMap[activeId];
      return (
        isPack: true,
        readmeFile: pack.readmeFile,
        files: files,
        activeId: activeId,
        activePath: activePath,
      );
    }

    if (widget.guide != null) {
      final activeId = widget.activeTab == 'guide' ? 'guide' : 'code';
      return (
        isPack: false,
        readmeFile: null,
        files: const [
          (id: 'code', label: 'Code'),
          (id: 'guide', label: 'Guide'),
        ],
        activeId: activeId,
        activePath: src,
      );
    }

    return (
      isPack: false,
      readmeFile: null,
      files: const [],
      activeId: null,
      activePath: src,
    );
  }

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

  /// Opens the cell's active file in the detected external IDE, cloning a layer-local copy first if it is still a shelf original.
  void _openInIde(String? activePath) {
    final c = widget.code;
    final ws = c.ws;
    final src = _manifest;
    final target = activePath ?? src;
    if (EffectCode.alone(ws, c.thing, c.word, c.slot) ||
        _ownedManifest != null) {
      openInEditor(target);
      return;
    }
    final (_, to, read) = EffectCode.copyOwn(ws, c.thing, c.word, c.slot);
    if (isVismPackPath(src)) {
      _ownedManifest = to;
      final fileName = target.split('/').last;
      final newDir = vismPackDir(to);
      ws.after(read, (_, _) => openInEditor('$newDir/$fileName'));
    } else {
      ws.after(read, (_, _) => openInEditor(to));
    }
  }

  void _selectFile(String id) {
    widget.onTab(id);
    if (!widget.open) widget.onFold();
  }

  /// The single-row head: fold/title on the left, scrollable inline file buttons in the middle, IDE/eye/bin/grip on the right.
  Widget _head({
    required List<CodeCellFile> files,
    required String? activeId,
    required String? activePath,
  }) {
    final hasFiles = files.isNotEmpty;
    final ideFile = activePath?.split('/').last;
    final ideTip = ideFile != null && hasFiles
        ? 'Open $ideFile in ${externalEditorName()}'
        : 'Open in ${externalEditorName()}';

    final titlePart = Pressable(
      onTap: widget.onFold,
      builder: (_, hot) {
        final label = widget.naming != null
            ? SizedBox(
                width: Shape.z(180),
                height: Shape.s(18),
                child: widget.naming,
              )
            : GestureDetector(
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
                ExpressionResult.mark(EffectCode.source(widget.code.word)),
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
                activeId: activeId,
                open: widget.open,
                onSelect: _selectFile,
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
              onTap: () => _openInIde(activePath),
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
  }

  Widget _body({
    required bool isPack,
    required String? readmeFile,
    required String? activeId,
    required String? activePath,
  }) {
    if (activeId == 'guide' && widget.guide != null) {
      return CodeGuideView(
        cardName: widget.title,
        guide: widget.guide!,
        readmePath: readmeFile,
        onSaveReadme: isPack && readmeFile != null
            ? (text) => _saveSubFile(readmeFile, text)
            : null,
      );
    }
    if (!isPack) {
      return Padding(
        padding: EdgeInsets.fromLTRB(
          WindowTokens.inset,
          Shape.s(6),
          WindowTokens.inset,
          Shape.s(8),
        ),
        child: widget.code,
      );
    }
    if (activePath == null) return const SizedBox.shrink();
    final err = activeId == null ? '' : (_errors[activeId] ?? '');
    return Padding(
      padding: EdgeInsets.fromLTRB(
        WindowTokens.inset,
        Shape.s(6),
        WindowTokens.inset,
        Shape.s(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          CodeField(
            activePath,
            (text) => _saveSubFile(activePath, text),
            key: ValueKey('vism-subcell-code:$activePath'),
            fit: true,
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

  @override
  Widget build(BuildContext context) {
    final resolved = _resolveFiles();
    final head = _head(
      files: resolved.files,
      activeId: resolved.activeId,
      activePath: resolved.activePath,
    );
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
          _body(
            isPack: resolved.isPack,
            readmeFile: resolved.readmeFile,
            activeId: resolved.activeId,
            activePath: resolved.activePath,
          ),
      ],
    );
  }
}

/// One file entry inside a Code cell's single-row header switcher.
typedef CodeCellFile = ({String id, String label});

/// Horizontally scrollable inline file switcher that fits inside a 26px Code cell header.
/// Shows subtle edge fades only when items overflow the available horizontal space.
class CodeCellFileStrip extends StatefulWidget {
  const CodeCellFileStrip({
    super.key,
    required this.files,
    required this.activeId,
    required this.onSelect,
    this.open = true,
    this.onBlankTap,
  });
  final List<CodeCellFile> files;
  final String? activeId;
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
        oldWidget.activeId != widget.activeId) {
      _scheduleCheck(scrollToActive: oldWidget.activeId != widget.activeId);
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _scheduleCheck({bool scrollToActive = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _syncFade(_scroll.position);
      if (scrollToActive && widget.activeId != null) {
        final ctx = _itemKeys[widget.activeId]?.currentContext;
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
          final on = widget.open && f.id == widget.activeId;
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
