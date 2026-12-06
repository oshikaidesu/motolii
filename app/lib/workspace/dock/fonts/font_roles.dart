// The Fonts shelf header: Favorites quick-filter and a Clip-Studio-style Composite Font
// preview/editor wired directly to Motolii's character-class `text_styles` rules.
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/controls.dart' show Chip, Pressable;
import 'package:motolii/widgets/text_gestures.dart'
    show textClassPicked, wordsPicked;
import 'package:motolii/workspace/dock/fonts/font_commands.dart';
import 'package:motolii/workspace/dock/fonts/font_file.dart';
import 'package:motolii/workspace/dock/fonts/font_tile.dart';
import 'package:motolii/workspace/dock/fonts/fonts_controller.dart';
import 'package:motolii/workspace/shelf/shelf_context.dart';
import 'package:motolii/workspace/state/layers/layer_reads.dart' show layerWord;
import 'package:motolii/workspace/state/media/fonts_service.dart';

const _compositeSlots = <(String id, String label, String sample)>[
  ('kanji', '漢字', '表現'),
  ('hiragana', 'かな', 'とかな'),
  ('katakana', 'カナ', 'モーション'),
  ('upper', 'ABC', 'Aa'),
  ('digit', '123', '24'),
];

/// Header bar of the Fonts shelf: quick ★ Favorites toggle + Clip-Studio-style Composite Font
/// (`合成フォント`) live mixed-script preview & per-class font selector.
class FontRoles extends StatefulWidget {
  const FontRoles(this.c, this.controller, this.fonts, {super.key});
  final ShelfContext c;
  final FontsController controller;
  final List<FontFile> fonts;

  @override
  State<FontRoles> createState() => _FontRolesState();
}

class _FontRolesState extends State<FontRoles> {
  bool _compositeOpen = false;

  FontFile? _fontByPath(String path) {
    if (path.isEmpty) return null;
    for (final f in widget.fonts) {
      if (f.path == path || f.family == path) return f;
    }
    return FontFile(
      path.split('/').last.replaceFirst(RegExp(r'\.[^.]*$'), ''),
      path: path,
    );
  }

  /// Extracts per-class font paths from the selected text layer's `text_styles` (`@class font-family: ...`).
  Map<String, String> _classFonts(int? layerId) {
    if (layerId == null || !isTextLayer(widget.c.ws, layerId)) return const {};
    final raw = layerWord(widget.c.ws, layerId, 'text_styles');
    if (raw.isEmpty) return const {};
    final out = <String, String>{};
    for (final line in raw.split('\n')) {
      final trimmed = line.trim();
      if (!trimmed.startsWith('@')) continue;
      final sp = trimmed.indexOf(' ');
      if (sp <= 1) continue;
      final cls = trimmed.substring(1, sp).trim();
      final decl = trimmed.substring(sp + 1);
      final m = RegExp(r'''font-family\s*:\s*['"]?([^;'"]+)['"]?''')
          .firstMatch(decl);
      if (m != null) {
        final v = m.group(1)?.trim() ?? '';
        if (v.isNotEmpty) out[cls] = v;
      }
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final commands = FontCommands(c, widget.controller);
    final t = c.ws.selected;
    final onText = t != null && isTextLayer(c.ws, t);
    final starCount = widget.fonts.where((f) => c.starred(f.family)).length;
    final starOn = c.chip == 'Starred';
    final basePath = onText ? layerWord(c.ws, t, 'file') : c.ws.titleFace;
    final baseFont = _fontByPath(basePath);
    final classMap = _classFonts(t);

    return ValueListenableBuilder<String?>(
      valueListenable: textClassPicked,
      builder: (context, pickedClass, _) {
        final activeClass = onText ? pickedClass : null;
        final showComposite =
            _compositeOpen || activeClass != null || classMap.isNotEmpty;
        return Container(
          margin: EdgeInsets.only(bottom: WindowTokens.gutter),
          padding: EdgeInsets.symmetric(
            horizontal: WindowTokens.inset,
            vertical: Shape.s(5),
          ),
          color: WindowTokens.card,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Chip(
                    key: const ValueKey('ws-fonts-favorites'),
                    label: '★ Favorites${starCount > 0 ? ' ($starCount)' : ''}',
                    on: starOn,
                    onTap: () => c.pickChip(starOn ? 'All' : 'Starred'),
                  ),
                  SizedBox(width: Shape.s(4)),
                  Chip(
                    key: const ValueKey('ws-fonts-composite-toggle'),
                    label: showComposite ? '合成フォント ▾' : '合成フォント ▸',
                    on: showComposite,
                    onTap: () {
                      setState(() => _compositeOpen = !showComposite);
                      if (showComposite && activeClass != null) {
                        textClassPicked.value = null;
                      }
                    },
                  ),
                  const Spacer(),
                  Chip(
                    key: const ValueKey('ws-fonts-add-text'),
                    label: '+ Text',
                    onTap: () => commands.addIn(
                      basePath.isNotEmpty ? basePath : c.ws.titleFace,
                    ),
                  ),
                ],
              ),
              if (showComposite) ...[
                SizedBox(height: Shape.s(6)),
                // Live mixed-script Composite Font preview showing each character class in its own face.
                Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: Shape.s(8),
                    vertical: Shape.s(5),
                  ),
                  decoration: BoxDecoration(
                    color: WindowTokens.well,
                    borderRadius: Shape.round(WindowTokens.radius),
                    border: Border.all(color: WindowTokens.line),
                  ),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: RichText(
                      text: TextSpan(
                        children: [
                          for (final (id, _, sample) in _compositeSlots)
                            () {
                              final f =
                                  _fontByPath(classMap[id] ?? '') ?? baseFont;
                              final isActive = activeClass == id;
                              final baseStyle = f != null
                                  ? fontFaceStyle(
                                      f,
                                      16,
                                      isActive
                                          ? WindowTokens.accentInk
                                          : Grey.g95,
                                    )
                                  : TextStyles.name(
                                      isActive
                                          ? WindowTokens.accentInk
                                          : Grey.g95,
                                      16,
                                    );
                              return TextSpan(
                                text: '$sample ',
                                style: baseStyle.copyWith(
                                  decoration: isActive
                                      ? TextDecoration.underline
                                      : TextDecoration.none,
                                ),
                              );
                            }(),
                        ],
                      ),
                    ),
                  ),
                ),
                SizedBox(height: Shape.s(5)),
                Wrap(
                  spacing: Shape.s(4),
                  runSpacing: Shape.s(4),
                  children: [
                    Chip(
                      key: const ValueKey('ws-fonts-class-all'),
                      label: 'All',
                      on: activeClass == null,
                      onTap: () => textClassPicked.value = null,
                    ),
                    for (final (id, label, _) in _compositeSlots)
                      () {
                        final assigned = classMap[id];
                        final on = activeClass == id;
                        return Pressable(
                          key: ValueKey('ws-fonts-class-$id'),
                          tip: onText
                              ? 'Select $label class, then click any font below to assign'
                              : 'Select or add a text layer to assign per-script fonts',
                          onTap: () {
                            if (!onText) {
                              commands.addIn(
                                basePath.isNotEmpty ? basePath : c.ws.titleFace,
                              );
                              return;
                            }
                            wordsPicked.value = null;
                            textClassPicked.value = on ? null : id;
                          },
                          builder: (_, h) => Container(
                            height: Shape.z(18),
                            padding: EdgeInsets.symmetric(
                              horizontal: Shape.s(6),
                            ),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: on
                                  ? WindowTokens.accent
                                  : (h
                                        ? WindowTokens.raised
                                        : WindowTokens.well),
                              borderRadius: Shape.round(
                                WindowTokens.chipRadius,
                              ),
                              border: assigned != null && !on
                                  ? Border.all(
                                      color: WindowTokens.accentInk.withValues(
                                        alpha: 0.5,
                                      ),
                                    )
                                  : null,
                            ),
                            child: Text(
                              label,
                              style:
                                  TextStyles.micro(
                                    on ? WindowTokens.onAccent : Grey.g91,
                                  ).copyWith(
                                    fontWeight: on || assigned != null
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                  ),
                            ),
                          ),
                        );
                      }(),
                  ],
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}
