// The Fonts shelf: each font is shown set in its own face.
import 'package:motolii/workspace/shelf/shelf_looks.dart';

import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/disk.dart' show existsFile;
import 'package:motolii/storage/picture_files.dart' show likenessModel;
import 'package:motolii/storage/reveal_in_finder.dart';
import 'package:motolii/widgets/context_menu.dart';
import 'package:motolii/widgets/controls.dart' show Pressable;
import 'package:motolii/widgets/text_gestures.dart' show TypedField;
import 'package:motolii/workspace/dock/common/empty_shelf.dart';
import 'package:motolii/workspace/dock/common/filter_chips.dart';
import 'package:motolii/workspace/dock/common/shelf_footer.dart';
import 'package:motolii/workspace/dock/common/shelf_tags.dart';
import 'package:motolii/workspace/dock/fonts/font_commands.dart';
import 'package:motolii/workspace/dock/fonts/font_dot.dart';
import 'package:motolii/workspace/dock/fonts/font_file.dart';
import 'package:motolii/workspace/dock/fonts/font_map.dart';
import 'package:motolii/workspace/dock/fonts/font_roles.dart';
import 'package:motolii/workspace/dock/fonts/font_tile.dart';
import 'package:motolii/workspace/dock/fonts/fonts_controller.dart';
import 'package:motolii/storage/parent_folder.dart' show parentFolderOf;
import 'package:motolii/workspace/dock/map/image_features.dart';
import 'package:motolii/workspace/dock/map/shelf_map_view.dart';
import 'package:motolii/workspace/shelf/shelf_context.dart';
import 'package:motolii/workspace/shelf/shelf_tile.dart';
import 'package:motolii/workspace/state/document/document_service.dart';
import 'package:motolii/workspace/state/layer.dart' show LayerKind;
import 'package:motolii/workspace/state/layers/layer_reads.dart' show layerWord;
import 'package:motolii/workspace/state/media/fonts_service.dart';
import 'package:motolii/workspace/state/media/pictures_service.dart';

/// The Fonts shelf: a grid, list or map of the available fonts, with the title and body roles above.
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

  Widget? _similarFontsStrip(
    FontFile sel,
    List<FontFile> fonts,
    ShelfContext c,
    FontsController controller,
    FontCommands commands,
  ) {
    // Only score all 337 fonts when the user expands Similar fonts (zero work while collapsed).
    final similar = _similarOpen
        ? controller.similarFonts(sel, fonts, c.ws, limit: 8)
        : const <FontFile>[];
    final onText = c.ws.layer?.kind == LayerKind.text;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: Pressable(
            key: const ValueKey('ws-fonts-similar-toggle'),
            onTap: () => setState(() => _similarOpen = !_similarOpen),
            builder: (_, h) => Text(
              _similarOpen ? 'Similar fonts ▾' : 'Similar fonts ▸',
              style: TextStyles.micro(h ? Grey.g95 : WindowTokens.seiji)
                  .copyWith(fontWeight: FontWeight.w600),
            ),
          ),
        ),
        if (_similarOpen && similar.isNotEmpty) ...[
          SizedBox(height: Shape.s(5)),
          SizedBox(
            height: Shape.z(44),
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: similar.length,
              separatorBuilder: (_, _) => SizedBox(width: Shape.s(5)),
              itemBuilder: (_, i) {
                final f = similar[i];
                final badge = nativeFontBadge(f, controller.tagsOf(f, c.ws));
                return Pressable(
                  key: ValueKey('ws-fonts-similar-${f.family}'),
                  tip: f.family,
                  onTap: () {
                    c.pick(f.family);
                    if (onText) {
                      commands.setFont(f);
                    } else {
                      commands.toRole(f);
                    }
                  },
                  builder: (_, h) => Container(
                    width: Shape.z(88),
                    padding: EdgeInsets.symmetric(
                      horizontal: Shape.s(6),
                      vertical: Shape.s(3),
                    ),
                    decoration: BoxDecoration(
                      color: h ? WindowTokens.raised : WindowTokens.well,
                      borderRadius: Shape.round(WindowTokens.radius),
                      border: Border.all(
                        color: h ? WindowTokens.accentInk : WindowTokens.line,
                      ),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '$badge Motion',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: fontFaceStyle(f, 13, Grey.g95),
                        ),
                        SizedBox(height: Shape.s(1)),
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
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    // Only rebuild the whole shelf when font discovery changes; individual tiles listen to fontFilesReady.
    listenable: widget.controller.reads,
    builder: (context, _) => _shelf(context),
  );

  Widget _shelf(BuildContext context) {
    final c = widget.c, controller = widget.controller;
    if (!documentOpen(c.ws)) return const SizedBox.shrink();
    final fonts = controller.fontsOf(c.ws);
    final commands = FontCommands(c, controller);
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
      // Append rough/fuzzy & Japanese-mood font matches after exact hits.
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
    final top = vocab.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    bool keep(FontFile f) => switch (c.chip) {
      'All' => true,
      'Used' => used(f),
      'Recent' => controller.recent.contains(f.family),
      'Starred' => c.starred(f.family),
      // A tag chip: the fonts that have the tag.
      final tag => tagsOf(f).contains(tag),
    };
    final list = hits.where(keep).toList();
    // Newest first.
    if (c.chip == 'Recent') {
      list.sort(
        (a, b) => controller.recent
            .indexOf(a.family)
            .compareTo(controller.recent.indexOf(b.family)),
      );
    }
    final sel = fonts.where((f) => f.family == c.sel).firstOrNull;
    final picked = sel == null ? null : setIn[sel.path],
        onText = picked != null && picked.id == c.ws.selected;
    return ContextMenu(
      key: _menu,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FontRoles(c, controller, fonts),
          FilterChips(
            [
              ('All', hits.length),
              ('Used', hits.where(used).length),
              (
                'Recent',
                hits.where((f) => controller.recent.contains(f.family)).length,
              ),
              ('Starred', hits.where((f) => c.starred(f.family)).length),
              // All tags, most common first. The chip row scrolls.
              for (final t in top) (t.key, t.value),
            ],
            active: c.chip,
            onPick: c.pickChip,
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
                        // Map view: each font is placed by how its letters look when drawn by ThorVG.
                        final map = controller.map,
                            files = [for (final f in fonts) ?f.path];
                        // Place fonts by how FontCLIP sees them once the model is available, otherwise by a small drawing of the sample.
                        final clip = likenessModel('fontclip_b32');
                        map.need(
                          (points) => layOutMap(c.ws, points),
                          [for (final f in files) (f, f)],
                          (from) async {
                            // Keyed by file, because two files can share one family name.
                            final List<Float32List?> look;
                            if (clip != null) {
                              look = await fontClipLooks(
                                c.ws,
                                clip,
                                from,
                                controller.wordOf,
                              );
                            } else {
                              await controller.drawDots(c.ws, files);
                              look = [
                                for (final f in from)
                                  if (controller.dotsDrawn[f] case final g?)
                                    halvedDot(g)
                                  else
                                    null,
                              ];
                            }
                            final kinds = [
                                  for (final f in from) fontKindOf(c.ws, f),
                                ],
                                all = kinds.toSet().toList();
                            final byFile = {for (final f in fonts) ?f.path: f};
                            return joinFeatures(
                              [
                                look,
                                [
                                  for (final k in kinds)
                                    Float32List(all.length)
                                      ..[all.indexOf(k)] = 1,
                                ],
                                [
                                  for (final f in from)
                                    byFile[f] != null
                                        ? controller.styleVectorOf(
                                            byFile[f]!,
                                            c.ws,
                                          )
                                        : null,
                                ],
                              ],
                              const [1, 0.22, 0.45],
                            ); // Visual + script/style traits cluster similar fonts accurately.
                          },
                          also: '${clip ?? ''} openworld2',
                        );
                        final byPath = {for (final f in list) ?f.path: f};
                        String fontGroupOf(FontFile f) {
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
                            'greek',
                            'russian',
                          ]) {
                            if (tags.contains(g)) {
                              return g[0].toUpperCase() + g.substring(1);
                            }
                          }
                          return tags.isNotEmpty
                              ? tags.first[0].toUpperCase() +
                                    tags.first.substring(1)
                              : 'Other';
                        }

                        return ShelfMapView(
                          map,
                          [
                            for (final MapEntry(key: p, value: f)
                                in byPath.entries)
                              (p, FontDot(f, c, controller, map: map)),
                          ],
                          aspect: fontDotSize.$1 / fontDotSize.$2,
                          picked: list
                              .where((f) => f.family == c.sel)
                              .firstOrNull
                              ?.path,
                          names: {
                            for (final MapEntry(key: p, value: f)
                                in byPath.entries)
                              p: f.family,
                          },
                          groups: {
                            for (final MapEntry(key: p, value: f)
                                in byPath.entries)
                              p: fontGroupOf(f),
                          },
                          peek: (p) {
                            final f = byPath[p];
                            if (f == null) return const SizedBox.shrink();
                            final jp = tagsOf(f).contains('japanese');
                            return Container(
                              color: WindowTokens.body,
                              alignment: Alignment.center,
                              padding: EdgeInsets.symmetric(
                                horizontal: Shape.s(8),
                                vertical: Shape.s(6),
                              ),
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  jp ? 'あア 永 Aa' : 'Aa Bb Motion',
                                  style: fontFaceStyle(f, 24, Grey.g95),
                                ),
                              ),
                            );
                          },
                          // Crisp vector font preview when zoomed in on the map (replaces blurry 96x32 dot bitmap).
                          detailBuilder: (p, tint, isPicked, _) {
                            final f = byPath[p];
                            if (f == null) return const SizedBox.shrink();
                            final jp = tagsOf(f).contains('japanese');
                            final bright = Color.lerp(tint, Grey.g95, 0.55)!;
                            return Container(
                              color: isPicked
                                  ? WindowTokens.raised
                                  : WindowTokens.card,
                              alignment: Alignment.center,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 3,
                                vertical: 1,
                              ),
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  jp ? 'あアAa' : 'Aa Bb',
                                  style: fontFaceStyle(
                                    f,
                                    18,
                                    isPicked ? Grey.g100 : bright,
                                  ),
                                ),
                              ),
                            );
                          },
                          actionLabel: (_) => c.ws.layer?.kind == LayerKind.text
                              ? 'Apply'
                              : 'Place',
                          onApply: (p) {
                            if (byPath[p] case final f?) {
                              c.pick(f.family);
                              commands.setFont(f);
                            }
                          },
                          press: (p) {
                            if (byPath[p] case final f?) {
                              // Match Grid/List: apply immediately on a text layer, else set the role's font.
                              c.pick(f.family);
                              if (c.ws.layer?.kind == LayerKind.text) {
                                commands.setFont(f);
                              } else {
                                commands.toRole(f);
                              }
                            }
                          },
                        );
                      }
                      final notHere =
                          c.chip == 'All' &&
                              c.query.trim().isEmpty &&
                              controller.unoffered > 0
                          ? Padding(
                              // Explains why some fonts are missing instead of hiding them silently.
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
                      return ShelfGrid(
                        // Only visible tiles are built, so only their font files are read (see _own).
                        shelfLooks['Fonts']!,
                        list: box.maxWidth < 440,
                        count: list.length,
                        footer: notHere,
                        tile: (i) {
                          final font = list[i];
                          final starred = c.starred(font.family);
                          final editingTags = _tagging == font.family;
                          return fontTile(
                            font,
                            c,
                            controller,
                            list: box.maxWidth < 440,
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
                                layerWord(c.ws, c.ws.selected ?? 0, 'kind') ==
                                        'text'
                                    ? 'Apply'
                                    : 'Place',
                                () => commands.setFont(font),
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
                          );
                        },
                      );
                    },
                  ),
          ),
          if (sel != null)
            ShelfFooter(
              preview: Container(
                color: WindowTokens.toneText,
                alignment: Alignment.center,
                child: Text(
                  nativeFontBadge(sel, tagsOf(sel)),
                  style: fontFaceStyle(sel, 15, WindowTokens.onAccent),
                ),
              ),
              title: sel.family,
              meta:
                  c.mem.trouble[sel.family] ??
                  switch (sel.path) {
                    final path? =>
                      '${path.split('.').last.toUpperCase()} · ${parentFolderOf(path).split('/').last}',
                    null => 'System font',
                  },
              // Applies to the selected text layer, or places a new text layer when none is selected.
              action: layerWord(c.ws, c.ws.selected ?? 0, 'kind') != 'text'
                  ? 'Place'
                  : 'Apply',
              done: onText,
              doneLabel: 'In use',
              fresh: layerWord(c.ws, c.ws.selected ?? 0, 'kind') != 'text',
              onAction: () => commands.setFont(sel),
              extra: _similarFontsStrip(sel, fonts, c, controller, commands),
            ),
        ],
      ),
    );
  }
}
