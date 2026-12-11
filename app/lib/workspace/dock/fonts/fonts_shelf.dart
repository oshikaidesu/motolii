// The Fonts shelf: each font is shown set in its own face with composite-font routing and full-width related fonts.
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/io/disk.dart' show existsFile;
import 'package:motolii/storage/io/disk.dart' show parentFolderOf;
import 'package:motolii/storage/media/picture_files.dart' show likenessModel;
import 'package:motolii/storage/io/open_in_host.dart';
import 'package:motolii/widgets/painting/app_glyphs.dart';
import 'package:motolii/widgets/overlays/action_hints.dart'
    show ActionHint, ActionHintWidgetExt;
import 'package:motolii/widgets/overlays/context_menu.dart';
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/widgets/gestures/text_gestures.dart'
    show TypedField, textClassPicked;
import 'package:motolii/workspace/dock/common/empty_shelf.dart';
import 'package:motolii/workspace/dock/common/filter_chips.dart';
import 'package:motolii/workspace/dock/common/shelf_reveal.dart';
import 'package:motolii/storage/shelf/shelf_tags.dart';
import 'package:motolii/workspace/dock/fonts/font_commands.dart';
import 'package:motolii/workspace/dock/fonts/font_dot.dart';
import 'package:motolii/workspace/dock/fonts/font_file.dart';
import 'package:motolii/workspace/dock/fonts/font_map.dart';
import 'package:motolii/workspace/dock/fonts/font_roles.dart';
import 'package:motolii/workspace/dock/fonts/font_tile.dart';
import 'package:motolii/workspace/dock/fonts/fonts_controller.dart';
import 'package:motolii/workspace/dock/map/image_features.dart';
import 'package:motolii/workspace/dock/map/shelf_map_view.dart';
import 'package:motolii/workspace/dock/common/shelf_context.dart';
import 'package:motolii/workspace/dock/common/shelf_tile.dart';
import 'package:motolii/workspace/state/document/engine_access.dart';
import 'package:motolii/workspace/state/layer.dart'
    show LayerKind, layerKindColor;
import 'package:motolii/workspace/state/layers/layer_reads.dart' show layerWord;
import 'package:motolii/workspace/state/media/fonts_service.dart';
import 'package:motolii/workspace/state/media/pictures_service.dart';

/// The Fonts shelf: a grid, list or map of available fonts with a compact 2-tier Composite Font header.
class FontsShelf extends StatefulWidget {
  const FontsShelf(this.c, this.controller, {super.key});
  final ShelfContext c;

  /// What the shelf keeps between builds: the font files read, the fonts used lately, the dots of the map.
  final FontsController controller;
  @override
  State<FontsShelf> createState() => _FontsShelfState();
}

class _FontsShelfState extends State<FontsShelf> {
  final _menu = GlobalKey<ContextMenuState>();
  String? _tagging;
  bool _similarOpen = false;
  int _revealVersion = 0;
  bool _previewLayerText = false;

  late Listenable _listenable = _makeListenable();

  Listenable _makeListenable() =>
      Listenable.merge([widget.controller.reads, textClassPicked]);

  @override
  void didUpdateWidget(FontsShelf oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.controller != oldWidget.controller) {
      _listenable = _makeListenable();
    }
  }

  void _tagged(String family, String? to) {
    setState(() => _tagging = null);
    if (to != null) {
      widget.controller.tags.setOwn('Fonts', family, to.split(RegExp(r'\s+')));
    }
  }

  void _showMenu(Offset at, List<ContextMenuItem> items) {
    final box = _menu.currentContext?.findRenderObject() as RenderBox?;
    _menu.currentState?.show(box?.globalToLocal(at) ?? Offset.zero, items);
  }

  bool _sameFont(ShelfContext c, FontFile f, String pathOrFamily) {
    if (pathOrFamily.isEmpty) return false;
    if (f.path == pathOrFamily || f.family == pathOrFamily) return true;
    final whole = wholeFontPath(c.ws, pathOrFamily);
    return whole.isNotEmpty && f.path == whole;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    // Rebuild on font discovery or composite slot change; individual tiles listen to fontFilesReady.
    listenable: _listenable,
    builder: (context, _) => _shelf(context),
  );

  Widget _shelf(BuildContext context) {
    final c = widget.c, controller = widget.controller;
    if (!projectOpen(c.ws)) return const SizedBox.shrink();
    final fonts = controller.fontsOf(c.ws);
    final commands = FontCommands(c, controller);
    final ja = isJapaneseFontUi();

    // Hoist per-frame layer and composite-slot state once instead of recomputing per tile.
    final selLayer = c.ws.selected;
    final onText = selLayer != null && isTextLayer(c.ws, selLayer);
    final liveText = onText
        ? layerWord(
            c.ws,
            selLayer,
            'text',
          ).replaceAll(RegExp(r'\s+'), ' ').trim()
        : '';
    final activeClass = textClassPicked.value;
    final classMap = onText
        ? parseCompositeClassFonts(layerWord(c.ws, selLayer, 'text_styles'))
        : controller.pendingClassFonts;
    final basePath = onText ? layerWord(c.ws, selLayer, 'file') : '';
    final activeSlotPath = onText
        ? (activeClass != null && activeClass.isNotEmpty
              ? (classMap[activeClass] ?? basePath)
              : basePath)
        : (activeClass != null && activeClass.isNotEmpty
              ? (classMap[activeClass] ?? '')
              : '');

    // Maps each font file to the text layer that uses it.
    final setIn = textLayersByFile(c.ws);
    bool used(FontFile f) => setIn.containsKey(f.path);
    Set<String> tagsOf(FontFile f) => controller.tagsOf(f, c.ws);

    var hits = fonts
        .where((f) => ShelfTags.hit(c.query, f.family, tagsOf(f)))
        .toList();
    final qTrim = c.query.trim();
    if (qTrim.isNotEmpty &&
        (hits.isEmpty || (qTrim.length >= 2 && hits.length < 8))) {
      final seenFamilies = {for (final f in hits) f.family};
      final ascii = qTrim.runes.every((r) => r < 128);
      final near = c.near(
        [
          for (final f in fonts)
            if (!seenFamilies.contains(f.family))
              (f.family, '${f.family} ${tagsOf(f).join(' ')}', ''),
        ],
        least: ascii ? (hits.isEmpty ? 55 : 70) : 0,
        limit: 24,
      );
      hits = [
        ...hits,
        for (final id in near) ...fonts.where((f) => f.family == id).take(1),
      ];
    }

    final vocab = <String, int>{};
    for (final f in hits) {
      for (final t in tagsOf(f)) {
        vocab[t] = (vocab[t] ?? 0) + 1;
      }
    }
    final top = sortFontFilterTags(vocab);
    final activeChip = c.chip;

    bool keep(FontFile f) => switch (activeChip) {
      'All' => true,
      '★' => c.starred(f.family),
      'Used' => used(f),
      'Recent' => controller.recent.contains(f.family),
      final tag => tagsOf(f).contains(tag),
    };
    final list = hits.where(keep).toList();
    if (activeChip == 'Recent') {
      list.sort(
        (a, b) => controller.recent
            .indexOf(a.family)
            .compareTo(controller.recent.indexOf(b.family)),
      );
    }

    List<String> slotMarksOf(FontFile f) {
      final marks = <String>[];
      if (onText &&
          activeClass != null &&
          activeClass.isNotEmpty &&
          _sameFont(c, f, basePath)) {
        marks.add(compositeSlotLabel(null, ja: ja));
      }
      for (final slot in compositeFontSlots) {
        if (slot.id == activeClass) continue;
        final assigned = classMap[slot.id];
        if (assigned != null && _sameFont(c, f, assigned)) {
          marks.add(compositeSlotLabel(slot.id, ja: ja));
        }
      }
      return marks;
    }

    bool isPickedTile(FontFile f) {
      if (activeSlotPath.isNotEmpty) {
        return _sameFont(c, f, activeSlotPath);
      }
      return c.sel == f.family;
    }

    final sel = fonts.where((f) => f.family == c.sel).firstOrNull;
    final footerInUse =
        sel != null &&
        onText &&
        activeSlotPath.isNotEmpty &&
        _sameFont(c, sel, activeSlotPath);
    final showPreviewToggle =
        onText && liveText.isNotEmpty && activeClass == null;

    return ContextMenu(
      key: _menu,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FontRoles(c, controller, fonts),
          Row(
            children: [
              Expanded(
                child: FilterChips(
                  [
                    ('All', hits.length),
                    ('★', hits.where((f) => c.starred(f.family)).length),
                    ('Used', hits.where(used).length),
                    (
                      'Recent',
                      hits
                          .where((f) => controller.recent.contains(f.family))
                          .length,
                    ),
                    for (final t in top) (t.key, t.value),
                  ],
                  active: activeChip,
                  onPick: c.pickChip,
                ),
              ),
              if (showPreviewToggle)
                Padding(
                  padding: EdgeInsets.only(
                    right: WindowTokens.inset,
                    bottom: Shape.s(4),
                  ),
                  child: _PreviewModeToggle(
                    layerText: _previewLayerText,
                    onChanged: (v) => setState(() => _previewLayerText = v),
                  ),
                ),
            ],
          ),
          Expanded(
            child: list.isEmpty
                ? EmptyShelf(
                    c.query,
                    loading: controller.offered == null,
                    said: controller.offered == null ? 'Loading fonts…' : null,
                  )
                : LayoutBuilder(
                    builder: (context, box) {
                      String? usedBy(FontFile f) => setIn[f.path]?.name;
                      if (c.mem.mapped.contains('Fonts')) {
                        return _mapView(
                          c: c,
                          controller: controller,
                          commands: commands,
                          fonts: fonts,
                          list: list,
                          onText: onText,
                          activeClass: activeClass,
                          tagsOf: tagsOf,
                        );
                      }
                      final notHere =
                          activeChip == 'All' &&
                              c.query.trim().isEmpty &&
                              controller.unoffered > 0
                          ? Padding(
                              key: const ValueKey('ws-fonts-unoffered'),
                              padding: EdgeInsets.fromLTRB(
                                WindowTokens.inset,
                                Shape.s(8),
                                WindowTokens.inset,
                                Shape.s(8),
                              ),
                              child: Text(
                                '${controller.unoffered} fonts here are not offered: they have no letters of any language (symbols, maths, emoji), or use an unsupported format',
                                style: TextStyles.label(Grey.g56),
                              ),
                            )
                          : null;
                      final isList = box.maxWidth < 440;
                      final fontLook = fontShelfLook(c.mem.fxTileSize);
                      final zoomScale = fontZoomScale(c.mem.fxTileSize);
                      final footerOpen =
                          sel != null && !c.mem.mapped.contains('Fonts');
                      return ShelfGrid(
                        fontLook,
                        list: isList,
                        count: list.length,
                        footer: notHere,
                        tile: (i) {
                          final font = list[i];
                          final starred = c.starred(font.family);
                          final editingTags = _tagging == font.family;
                          return ShelfScrollReveal(
                            selected: c.sel == font.family,
                            footerOpen: footerOpen,
                            revealVersion: _revealVersion,
                            identity: font.family,
                            child: fontTile(
                              font,
                              c,
                              controller,
                              list: isList,
                              commands: commands,
                              onText: onText,
                              picked: isPickedTile(font),
                              look: fontLook,
                              zoomScale: zoomScale,
                              activeClass: activeClass,
                              liveText: liveText,
                              previewLayerText: _previewLayerText,
                              slotMarks: slotMarksOf(font),
                              usedBy: usedBy(font),
                              naming: editingTags
                                  ? TypedField(
                                      text: controller.tags
                                          .ownOf('Fonts', font.family)
                                          .join(' '),
                                      placeholder: 'tags separated by spaces',
                                      style: TextStyles.name(Grey.g95, 11),
                                      cursor: WindowTokens.accent,
                                      take: true,
                                      pickOnFocus: true,
                                      onDone: (to) => _tagged(font.family, to),
                                    )
                                  : null,
                              onMenu: (at) => _showMenu(at, [
                                ContextMenuItem(
                                  onText ? 'Apply' : 'Place',
                                  () => onText
                                      ? commands.setFont(font)
                                      : (font.path != null
                                            ? commands.addIn(font.path!)
                                            : null),
                                ),
                                ContextMenuItem(
                                  starred ? 'Remove Star' : 'Star',
                                  () => c.star(font.family),
                                ),
                                ContextMenuItem(
                                  'Tags…',
                                  () => setState(() => _tagging = font.family),
                                ),
                                if (font.path case final p?
                                    when existsFile(p)) ...[
                                  const ContextMenuItem.rule(),
                                  ContextMenuItem(
                                    revealLabel,
                                    () => revealFile(p),
                                  ),
                                ],
                              ]),
                            ),
                          );
                        },
                      );
                    },
                  ),
          ),
          if (sel != null)
            _FontFooter(
              font: sel,
              meta:
                  c.mem.trouble[sel.family] ??
                  switch (sel.path) {
                    final path? =>
                      '${path.split('.').last.toUpperCase()} · ${parentFolderOf(path).split('/').last}',
                    null => 'System font',
                  },
              hasTrouble: c.mem.trouble.containsKey(sel.family),
              layerName: onText ? (c.ws.layer?.name ?? 'Text') : null,
              layerKind: onText ? c.ws.layer?.kind : null,
              slotLabel: activeClass != null && activeClass.isNotEmpty
                  ? compositeSlotLabel(activeClass, ja: ja)
                  : null,
              inUse: footerInUse,
              onText: onText,
              tags: sortFontFilterTags({for (final t in tagsOf(sel)) t: 1})
                  .map((e) => e.key)
                  .take(6)
                  .toList(),
              activeChip: activeChip,
              onPickTag: (tag) => c.pickChip(activeChip == tag ? 'All' : tag),
              onAction: () {
                if (onText || (activeClass != null && activeClass.isNotEmpty)) {
                  commands.setFont(sel);
                } else if (sel.path != null) {
                  commands.addIn(sel.path!);
                }
              },
              similarOpen: _similarOpen,
              onToggleSimilar: () => setState(() {
                _similarOpen = !_similarOpen;
                if (_similarOpen) _revealVersion++;
              }),
              onOpenMap: c.mem.mapped.contains('Fonts')
                  ? null
                  : () => c.toggle(c.mem.mapped, 'Fonts'),
              similar: _similarOpen
                  ? controller.similarFonts(sel, fonts, c.ws, limit: 8)
                  : const <FontFile>[],
              tagsOf: tagsOf,
              onPickSimilar: (f) {
                c.pick(f.family);
                if (onText || (activeClass != null && activeClass.isNotEmpty)) {
                  commands.setFont(f);
                }
              },
            ),
        ],
      ),
    );
  }

  Widget _mapView({
    required ShelfContext c,
    required FontsController controller,
    required FontCommands commands,
    required List<FontFile> fonts,
    required List<FontFile> list,
    required bool onText,
    required String? activeClass,
    required Set<String> Function(FontFile) tagsOf,
  }) {
    final map = controller.map, files = [for (final f in fonts) ?f.path];
    final clip = likenessModel('fontclip_b32');
    map.need(
      (points) => layOutMap(c.ws, points),
      [for (final f in files) (f, f)],
      (from) async {
        final List<Float32List?> look;
        if (clip != null) {
          look = await fontClipLooks(c.ws, clip, from, controller.wordOf);
        } else {
          await controller.drawDots(c.ws, files);
          look = [
            for (final f in from)
              if (controller.dotsDrawn[f] case final g?) halvedDot(g) else null,
          ];
        }
        final kinds = [for (final f in from) fontKindOf(c.ws, f)],
            all = kinds.toSet().toList();
        final byFile = {for (final f in fonts) ?f.path: f};
        return joinFeatures(
          [
            look,
            [
              for (final k in kinds)
                Float32List(all.length)..[all.indexOf(k)] = 1,
            ],
            [
              for (final f in from)
                byFile[f] != null
                    ? controller.styleVectorOf(byFile[f]!, c.ws)
                    : null,
            ],
          ],
          const [1, 0.22, 0.45],
        );
      },
      also: '${clip ?? ''} openworld2',
    );
    final byPath = {for (final f in list) ?f.path: f};
    String fontGroupOf(FontFile f) {
      if (f.script case final s? when s.isNotEmpty) return s;
      final tags = tagsOf(f);
      for (final g in const [
        'japanese',
        'korean',
        'chinese',
        'serif',
        'sans',
        'mono',
        'script',
        'italic',
        'bold',
        'light',
        'arabic',
        'hebrew',
      ]) {
        if (tags.contains(g)) {
          return g[0].toUpperCase() + g.substring(1);
        }
      }
      return tags.isNotEmpty
          ? tags.first[0].toUpperCase() + tags.first.substring(1)
          : 'Other';
    }

    return ShelfMapView(
      map,
      [
        for (final MapEntry(key: p, value: f) in byPath.entries)
          (p, FontDot(f, c, controller, map: map)),
      ],
      aspect: fontDotSize.$1 / fontDotSize.$2,
      picked: list.where((f) => f.family == c.sel).firstOrNull?.path,
      names: {
        for (final MapEntry(key: p, value: f) in byPath.entries) p: f.family,
      },
      groups: {
        for (final MapEntry(key: p, value: f) in byPath.entries)
          p: fontGroupOf(f),
      },
      peek: (p) {
        final f = byPath[p];
        if (f == null) return const SizedBox.shrink();
        return Container(
          color: WindowTokens.body,
          alignment: Alignment.center,
          padding: EdgeInsets.symmetric(
            horizontal: Shape.s(8),
            vertical: Shape.s(6),
          ),
          child: Text(
            nativeFontSample(f, tagsOf(f), list: false),
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.fade,
            style: fontFaceStyle(f, 22, Grey.g95),
          ),
        );
      },
      detailBuilder: (p, tint, isPicked, _) {
        final f = byPath[p];
        if (f == null) return const SizedBox.shrink();
        final bright = Color.lerp(tint, Grey.g95, 0.55)!;
        return Container(
          color: isPicked ? WindowTokens.raised : WindowTokens.card,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 1),
          child: Text(
            nativeFontSample(f, tagsOf(f), list: false),
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.fade,
            style: fontFaceStyle(f, 16, isPicked ? Grey.g100 : bright),
          ),
        );
      },
      actionLabel: (_) => onText ? 'Apply' : 'Place',
      onApply: (p) {
        if (byPath[p] case final f?) {
          c.pick(f.family);
          if (onText) {
            commands.setFont(f);
          } else if (f.path != null) {
            commands.addIn(f.path!);
          }
        }
      },
      press: (p) {
        if (byPath[p] case final f?) {
          c.pick(f.family);
          if (onText || (activeClass != null && activeClass.isNotEmpty)) {
            commands.setFont(f);
          }
        }
      },
    );
  }
}

/// Compact 2-state toggle (`Aa` native specimens vs `Text` selected layer text).
class _PreviewModeToggle extends StatelessWidget {
  const _PreviewModeToggle({required this.layerText, required this.onChanged});

  final bool layerText;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => Container(
    key: const ValueKey('ws-fonts-preview-mode'),
    height: Shape.z(20),
    padding: EdgeInsets.all(Shape.s(1.5)),
    decoration: BoxDecoration(
      color: WindowTokens.well,
      borderRadius: Shape.round(WindowTokens.chipRadius),
      border: Border.all(color: WindowTokens.line, width: 0.5),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _seg('Aa', !layerText, () => onChanged(false), 'ws-fonts-mode-native'),
        _seg('Text', layerText, () => onChanged(true), 'ws-fonts-mode-layer'),
      ],
    ),
  );

  Widget _seg(String label, bool on, VoidCallback onTap, String keyName) =>
      Pressable(
        key: ValueKey(keyName),
        onTap: onTap,
        builder: (_, h) => Container(
          padding: EdgeInsets.symmetric(horizontal: Shape.s(5)),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: on ? WindowTokens.raised : null,
            borderRadius: Shape.round(3),
          ),
          child: Text(
            label,
            style: TextStyles.micro(on ? Grey.g95 : (h ? Grey.g91 : Grey.g56))
                .copyWith(fontWeight: on ? FontWeight.w600 : FontWeight.w400),
          ),
        ),
      );
}

/// Full-width Fonts footer without a redundant 60x34 badge box:
/// Row 1: Font name + meta/target + Apply/Place/In use button.
/// Row 2: Clickable filter tags + Similar toggle.
/// Expanded: Related fonts header + Map link + full-width horizontal cards.
class _FontFooter extends StatelessWidget {
  const _FontFooter({
    required this.font,
    required this.meta,
    required this.hasTrouble,
    required this.layerName,
    required this.layerKind,
    required this.slotLabel,
    required this.inUse,
    required this.onText,
    required this.tags,
    required this.activeChip,
    required this.onPickTag,
    required this.onAction,
    required this.similarOpen,
    required this.onToggleSimilar,
    required this.onOpenMap,
    required this.similar,
    required this.tagsOf,
    required this.onPickSimilar,
  });

  final FontFile font;
  final String meta;
  final bool hasTrouble;
  final String? layerName;
  final LayerKind? layerKind;
  final String? slotLabel;
  final bool inUse;
  final bool onText;
  final List<String> tags;
  final String activeChip;
  final ValueChanged<String> onPickTag;
  final VoidCallback onAction;
  final bool similarOpen;
  final VoidCallback onToggleSimilar;
  final VoidCallback? onOpenMap;
  final List<FontFile> similar;
  final Set<String> Function(FontFile) tagsOf;
  final ValueChanged<FontFile> onPickSimilar;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('ws-fonts-footer'),
      padding: EdgeInsets.fromLTRB(
        WindowTokens.inset,
        Shape.s(7),
        WindowTokens.inset,
        Shape.s(7),
      ),
      decoration: BoxDecoration(
        color: WindowTokens.card,
        border: Border(
          top: BorderSide(
            color: WindowTokens.ground,
            width: WindowTokens.gutter,
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Row 1: Font name + format/target readout (double-click to apply) + primary action button.
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child:
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onDoubleTap: inUse ? null : onAction,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            font.family,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyles.name(Grey.g95)
                                .copyWith(fontWeight: FontWeight.w600),
                          ),
                          SizedBox(height: Shape.s(2)),
                          Row(
                            children: [
                              Flexible(
                                flex: 2,
                                child: Text(
                                  meta,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyles.micro(
                                    hasTrouble ? Role.error : Grey.g63,
                                  ),
                                ),
                              ),
                              Padding(
                                padding: EdgeInsets.symmetric(
                                  horizontal: Shape.s(4),
                                ),
                                child: Text(
                                  '·',
                                  style: TextStyles.micro(Grey.g56),
                                ),
                              ),
                              Text('to ', style: TextStyles.micro(Grey.g56)),
                              if (layerName != null) ...[
                                Container(
                                  width: Shape.z(5),
                                  height: Shape.z(5),
                                  margin: EdgeInsets.only(right: Shape.s(3)),
                                  decoration: BoxDecoration(
                                    color: layerKindColor(
                                      layerKind ?? LayerKind.text,
                                    ),
                                    borderRadius: Shape.round(1),
                                  ),
                                ),
                                Flexible(
                                  flex: 2,
                                  child: Text(
                                    slotLabel != null
                                        ? '$layerName › $slotLabel'
                                        : layerName!,
                                    key: const ValueKey(
                                      'ws-fonts-footer-target',
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyles.micro(Grey.g91),
                                  ),
                                ),
                              ] else
                                Flexible(
                                  flex: 2,
                                  child: Text(
                                    slotLabel != null
                                        ? 'new text › $slotLabel'
                                        : 'new text',
                                    key: const ValueKey(
                                      'ws-fonts-footer-target',
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyles.micro(Grey.g91),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ).withHints([
                      if (!inUse && (onText || font.path != null))
                        onText
                            ? const ActionHint.dblClick('apply')
                            : ActionHint.dblClick(
                                slotLabel != null ? 'assign' : 'place',
                              ),
                    ]),
              ),
              if (inUse) ...[
                SizedBox(width: Shape.s(6)),
                Container(
                  key: const ValueKey('ws-fonts-footer-in-use'),
                  height: Shape.z(18),
                  padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: WindowTokens.raised,
                    borderRadius: Shape.round(WindowTokens.chipRadius),
                  ),
                  child: Text(
                    'In use',
                    style: TextStyles.micro(Grey.g76)
                        .copyWith(fontWeight: FontWeight.w500),
                  ),
                ),
              ],
            ],
          ),
          SizedBox(height: Shape.s(6)),
          // Row 2: Clickable tag filter chips + Similar toggle on the right.
          Row(
            children: [
              Expanded(
                child: tags.isEmpty
                    ? const SizedBox.shrink()
                    : SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (var i = 0; i < tags.length; i++) ...[
                              if (i > 0) SizedBox(width: Shape.s(4)),
                              _tagButton(tags[i]),
                            ],
                          ],
                        ),
                      ),
              ),
              SizedBox(width: Shape.s(6)),
              Pressable(
                key: const ValueKey('ws-fonts-similar-toggle'),
                onTap: onToggleSimilar,
                builder: (_, h) => Container(
                  height: Shape.z(18),
                  padding: EdgeInsets.symmetric(horizontal: Shape.s(5)),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: similarOpen || h ? WindowTokens.raised : null,
                    borderRadius: Shape.round(WindowTokens.chipRadius),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Similar',
                        style: TextStyles.micro(
                          similarOpen || h ? Grey.g95 : Grey.g76,
                        ).copyWith(fontWeight: FontWeight.w500),
                      ),
                      SizedBox(width: Shape.s(2)),
                      Transform.rotate(
                        angle: similarOpen ? math.pi / 2 : 0,
                        child: Glyph(
                          AppGlyphs.chevron,
                          size: Shape.z(8.5),
                          color: similarOpen || h ? Grey.g95 : Grey.g76,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          if (similarOpen) ...[
            SizedBox(height: Shape.s(6)),
            Container(height: 1, color: WindowTokens.line),
            SizedBox(height: Shape.s(5)),
            Row(
              children: [
                Text(
                  'Related fonts',
                  style: TextStyles.micro(Grey.g63)
                      .copyWith(fontWeight: FontWeight.w600),
                ),
                const Spacer(),
                if (onOpenMap != null)
                  Pressable(
                    key: const ValueKey('ws-fonts-open-map'),
                    onTap: onOpenMap,
                    builder: (_, h) => Text(
                      'Map ↗',
                      style: TextStyles.micro(h ? Grey.g95 : Grey.g76)
                          .copyWith(fontWeight: FontWeight.w500),
                    ),
                  ),
              ],
            ),
            SizedBox(height: Shape.s(5)),
            if (similar.isEmpty)
              Text('No close matches', style: TextStyles.micro(Grey.g56))
            else
              SizedBox(
                height: Shape.z(46),
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: similar.length,
                  separatorBuilder: (_, _) => SizedBox(width: Shape.s(5)),
                  itemBuilder: (_, i) {
                    final f = similar[i];
                    final specimen = nativeFontSample(
                      f,
                      tagsOf(f),
                      list: false,
                    );
                    return Pressable(
                      key: ValueKey('ws-fonts-similar-${f.family}'),
                      tip: f.family,
                      onTap: () => onPickSimilar(f),
                      builder: (_, h) => Container(
                        width: Shape.z(108),
                        padding: EdgeInsets.symmetric(
                          horizontal: Shape.s(7),
                          vertical: Shape.s(4),
                        ),
                        decoration: BoxDecoration(
                          color: h ? WindowTokens.raised : WindowTokens.well,
                          borderRadius: Shape.round(WindowTokens.radius),
                          border: Border.all(
                            color: h ? Grey.g38 : WindowTokens.line,
                          ),
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              specimen,
                              maxLines: 1,
                              softWrap: false,
                              overflow: TextOverflow.fade,
                              style: fontFaceStyle(f, 14, Grey.g95),
                            ),
                            SizedBox(height: Shape.s(2)),
                            Text(
                              f.family,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyles.micro(Grey.g63),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _tagButton(String tag) {
    final on = activeChip == tag;
    return Pressable(
      key: ValueKey('ws-fonts-footer-tag-$tag'),
      onTap: () => onPickTag(tag),
      builder: (_, h) => Container(
        height: Shape.z(18),
        padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: on ? Grey.g91 : (h ? WindowTokens.raised : WindowTokens.well),
          borderRadius: Shape.round(WindowTokens.chipRadius),
        ),
        child: Text(
          tag,
          style: TextStyles.micro(on ? Grey.g07 : (h ? Grey.g95 : Grey.g76))
              .copyWith(fontWeight: on ? FontWeight.w600 : FontWeight.w400),
        ),
      ),
    );
  }
}
