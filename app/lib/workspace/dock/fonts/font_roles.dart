// Compact 2-tier Composite Font header for the Fonts shelf, wired to character-class `text_styles` rules.
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/text/text_ranges.dart'
    show
        charMatchesClass,
        cleanFontDisplayName,
        fontFileOf,
        isRegexRule,
        readClassRules;
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/guide_translator.dart' show GuideTranslator;
import 'package:motolii/widgets/app_glyphs.dart';
import 'package:motolii/widgets/controls.dart' show Chip, ChipLook, Pressable;
import 'package:motolii/widgets/glyphs.dart' show Glyph;
import 'package:motolii/widgets/text_gestures.dart'
    show TypedField, textClassPicked, wordsPicked;
import 'package:motolii/workspace/dock/fonts/composite_presets.dart';
import 'package:motolii/workspace/dock/fonts/font_commands.dart';
import 'package:motolii/workspace/dock/fonts/font_file.dart';
import 'package:motolii/workspace/dock/fonts/font_tile.dart';
import 'package:motolii/workspace/dock/fonts/fonts_controller.dart';
import 'package:motolii/workspace/shelf/shelf_context.dart';
import 'package:motolii/workspace/state/layers/layer_reads.dart' show layerWord;
import 'package:motolii/workspace/state/media/fonts_service.dart';

typedef CompositeFontSlot = ({String id, String ja, String en, String sample});

/// The five composite character-class slots shown beside `All` in a fixed 2×3 grid.
const compositeFontSlots = <CompositeFontSlot>[
  (id: 'kanji', ja: '漢字', en: 'Kanji', sample: '表現'),
  (id: 'hiragana', ja: 'かな', en: 'Kana', sample: 'とかな'),
  (id: 'katakana', ja: 'カナ', en: 'Kata', sample: 'モーション'),
  (id: 'latin', ja: '英字', en: 'Latin', sample: 'Aa'),
  (id: 'digit', ja: '数字', en: 'Digit', sample: '24'),
];

const _compositeSlotIds = ['kanji', 'hiragana', 'katakana', 'latin', 'digit'];

/// Whether the app UI language is Japanese.
bool isJapaneseFontUi() => GuideTranslator.targetLanguage() == 'ja';

/// Short display label for a composite slot (`null` = All / Base).
String compositeSlotLabel(String? id, {bool? ja}) {
  final useJa = ja ?? isJapaneseFontUi();
  if (id == null || id.isEmpty) return useJa ? '全体' : 'All';
  final normalized = id == 'upper' ? 'latin' : id;
  for (final s in compositeFontSlots) {
    if (s.id == normalized) return useJa ? s.ja : s.en;
  }
  return id;
}

/// Extracts per-class font paths from a text layer's `text_styles` rules.
/// Maps legacy `@upper` font-family rules onto `'latin'` when `@latin` is absent.
Map<String, String> parseCompositeClassFonts(String raw) {
  if (raw.isEmpty) return const {};
  final out = <String, String>{};
  String? legacyUpper;
  for (final rule in readClassRules(raw)) {
    if (isRegexRule(rule.name)) continue;
    final file = fontFileOf(rule.sets['font-family']);
    if (file == null || file.isEmpty) continue;
    if (rule.name == 'upper') {
      legacyUpper = file;
    } else {
      out[rule.name] = file;
    }
  }
  if (!out.containsKey('latin') && legacyUpper != null) {
    out['latin'] = legacyUpper;
  }
  return out;
}

/// True when [text] contains at least one character belonging to composite class [cls].
bool textContainsCompositeClass(String text, String cls) {
  for (final u in text.runes) {
    if (charMatchesClass(u, cls)) return true;
  }
  return false;
}

/// Segments [layerText] into contiguous composite-class runs when it mixes at least
/// two composite character classes; otherwise returns the standard 5-script specimen.
({List<({String? slotId, String text})> runs, bool fromLayer})
segmentCompositePreview(String layerText) {
  final cleaned = layerText.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (cleaned.isNotEmpty) {
    final runes = cleaned.runes.take(28).toList();
    final found = <String>{};
    final runs = <({String? slotId, String text})>[];
    String? curSlot;
    final buf = StringBuffer();
    void flush() {
      if (buf.isNotEmpty) {
        runs.add((slotId: curSlot, text: buf.toString()));
        buf.clear();
      }
    }

    for (final u in runes) {
      String? cls;
      for (final id in _compositeSlotIds) {
        if (charMatchesClass(u, id)) {
          cls = id;
          found.add(id);
          break;
        }
      }
      if (runs.isEmpty && buf.isEmpty) {
        curSlot = cls;
      } else if (cls != curSlot) {
        flush();
        curSlot = cls;
      }
      buf.writeCharCode(u);
    }
    flush();
    if (found.length >= 2) {
      return (runs: runs, fromLayer: true);
    }
  }
  return (
    runs: [for (final s in compositeFontSlots) (slotId: s.id, text: s.sample)],
    fromLayer: false,
  );
}

/// Compact 2-tier Fonts shelf header: target layer + Base font + Mix/合成 toggle + `+ Text`,
/// expanding into a live mixed-script preview and a fixed 2×3 composite slot grid.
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
  bool _savingPreset = false;
  String _presetDraft = '';
  int? _lastLayerId;

  Map<String, String> _readClassMap() {
    final c = widget.c;
    final t = c.ws.selected;
    if (t != null && isTextLayer(c.ws, t)) {
      return parseCompositeClassFonts(layerWord(c.ws, t, 'text_styles'));
    }
    return widget.controller.pendingClassFonts;
  }

  @override
  void initState() {
    super.initState();
    _lastLayerId = widget.c.ws.selected;
    if (_readClassMap().isNotEmpty || textClassPicked.value != null) {
      _compositeOpen = true;
    }
    textClassPicked.addListener(_onPickedClassChanged);
  }

  @override
  void didUpdateWidget(FontRoles old) {
    super.didUpdateWidget(old);
    final t = widget.c.ws.selected;
    if (t != _lastLayerId) {
      _lastLayerId = t;
      if (t != null && _readClassMap().isNotEmpty) {
        _compositeOpen = true;
      }
    }
  }

  @override
  void dispose() {
    textClassPicked.removeListener(_onPickedClassChanged);
    super.dispose();
  }

  void _onPickedClassChanged() {
    if (textClassPicked.value != null && !_compositeOpen && mounted) {
      setState(() => _compositeOpen = true);
    }
  }

  FontFile? _fontByPath(String path) {
    if (path.isEmpty) return null;
    for (final f in widget.fonts) {
      if (f.path == path || f.family == path) return f;
    }
    return FontFile(cleanFontDisplayName(path), path: path);
  }

  String _displayNameForPath(String path) {
    if (path.isEmpty) return 'Default';
    for (final f in widget.fonts) {
      if (f.path == path || f.family == path) return f.family;
    }
    return cleanFontDisplayName(path);
  }

  String _selectedFallbackPath(ShelfContext c) {
    final pendingBase = widget.controller.pendingBaseFont;
    if (pendingBase != null && pendingBase.isNotEmpty) return pendingBase;
    final selName = c.sel;
    if (selName != null && selName.isNotEmpty) {
      for (final f in widget.fonts) {
        if (f.family == selName && f.path != null && f.path!.isNotEmpty) {
          return f.path!;
        }
      }
    }
    return c.ws.titleFace;
  }

  void _commitPresetSave(
    String? rawName, {
    required String basePath,
    required Map<String, String> classMap,
  }) {
    final name = (rawName ?? '').trim();
    if (name.isNotEmpty && basePath.isNotEmpty) {
      widget.controller.saveCustomPreset(
        name: name,
        base: basePath,
        classes: classMap,
      );
    }
    setState(() {
      _savingPreset = false;
      _presetDraft = '';
    });
    widget.c.set(() {});
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final commands = FontCommands(c, widget.controller);
    final ja = isJapaneseFontUi();
    final t = c.ws.selected;
    final onText = t != null && isTextLayer(c.ws, t);
    final layerName = onText
        ? (c.ws.layer?.name ?? 'Text')
        : (ja ? '新規テキスト' : 'New text');
    final basePath = onText
        ? layerWord(c.ws, t, 'file')
        : _selectedFallbackPath(c);
    final baseFont = _fontByPath(basePath);
    final baseDisplay = _displayNameForPath(basePath);
    final classMap = _readClassMap();
    final ruleCount = _compositeSlotIds
        .where((id) => classMap.containsKey(id))
        .length;
    final liveText = onText ? layerWord(c.ws, t, 'text') : '';

    return ValueListenableBuilder<String?>(
      valueListenable: textClassPicked,
      builder: (context, pickedClass, _) {
        final activeClass = pickedClass == 'upper' ? 'latin' : pickedClass;
        final showComposite = _compositeOpen;
        final mixPrefix = ja ? '合成' : 'Mix';
        final mixLabel = '$mixPrefix${ruleCount > 0 ? ' $ruleCount' : ''}';
        final missingClassHint =
            onText &&
                activeClass != null &&
                activeClass.isNotEmpty &&
                !textContainsCompositeClass(liveText, activeClass)
            ? (ja
                  ? '"$layerName" に${compositeSlotLabel(activeClass, ja: true)}未入力（入力時に反映）'
                  : 'No ${compositeSlotLabel(activeClass, ja: false).toLowerCase()} in "$layerName" yet — applies as you type')
            : null;

        return Container(
          key: const ValueKey('ws-fonts-header'),
          margin: EdgeInsets.only(bottom: WindowTokens.gutter),
          padding: EdgeInsets.symmetric(
            horizontal: WindowTokens.inset,
            vertical: Shape.s(4),
          ),
          color: WindowTokens.card,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              // Compact single-row target bar (~28px total header height when collapsed).
              SizedBox(
                height: Shape.z(20),
                child: Row(
                  children: [
                    Container(
                      width: Shape.z(6),
                      height: Shape.z(6),
                      decoration: BoxDecoration(
                        color: onText ? WindowTokens.toneText : Grey.g56,
                        borderRadius: Shape.round(1.5),
                      ),
                    ),
                    SizedBox(width: Shape.s(5)),
                    Flexible(
                      flex: 2,
                      child: Text(
                        layerName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyles.micro(onText ? Grey.g91 : Grey.g63)
                            .copyWith(fontWeight: FontWeight.w600),
                      ),
                    ),
                    Padding(
                      padding: EdgeInsets.symmetric(horizontal: Shape.s(4)),
                      child: Text('·', style: TextStyles.micro(Grey.g56)),
                    ),
                    Expanded(
                      flex: 3,
                      child: Text(
                        baseDisplay,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyles.micro(Grey.g63),
                      ),
                    ),
                    SizedBox(width: Shape.s(6)),
                    Chip(
                      key: const ValueKey('ws-fonts-composite-toggle'),
                      label: mixLabel,
                      on: showComposite,
                      look: ChipLook.tool,
                      glyph: (ink) => Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            mixLabel,
                            style: TextStyles.micro(ink).copyWith(
                              fontWeight: showComposite
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                            ),
                          ),
                          SizedBox(width: Shape.s(2)),
                          Transform.rotate(
                            angle: showComposite ? math.pi / 2 : 0,
                            child: Glyph(
                              AppGlyphs.chevron,
                              size: Shape.z(9),
                              color: ink,
                            ),
                          ),
                        ],
                      ),
                      onTap: () {
                        final closing = _compositeOpen;
                        setState(() => _compositeOpen = !closing);
                        if (closing && textClassPicked.value != null) {
                          textClassPicked.value = null;
                        }
                      },
                    ),
                    SizedBox(width: Shape.s(4)),
                    Chip(
                      key: const ValueKey('ws-fonts-add-text'),
                      label: '+ Text',
                      look: ChipLook.tool,
                      onTap: () => commands.addIn(
                        basePath.isNotEmpty ? basePath : c.ws.titleFace,
                      ),
                    ),
                  ],
                ),
              ),
              if (showComposite) ...[
                SizedBox(height: Shape.s(4)),
                _previewStrip(
                  liveText: liveText,
                  baseFont: baseFont,
                  classMap: classMap,
                  activeClass: activeClass,
                  hasRules: ruleCount > 0,
                  ja: ja,
                  onSelectSlot: (slotId) {
                    wordsPicked.value = null;
                    textClassPicked.value = slotId;
                  },
                  onReset: () {
                    commands.clearAllClasses(_compositeSlotIds);
                    textClassPicked.value = null;
                  },
                ),
                if (missingClassHint != null)
                  Padding(
                    padding: EdgeInsets.only(top: Shape.s(3)),
                    child: Text(
                      missingClassHint,
                      key: const ValueKey('ws-fonts-class-missing-hint'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyles.micro(Grey.g63),
                    ),
                  ),
                SizedBox(height: Shape.s(4)),
                _presetStrip(
                  ja: ja,
                  basePath: basePath,
                  classMap: classMap,
                  commands: commands,
                ),
                SizedBox(height: Shape.s(4)),
                _slotGrid(
                  ja: ja,
                  baseDisplay: baseDisplay,
                  classMap: classMap,
                  activeClass: activeClass,
                  commands: commands,
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _previewStrip({
    required String liveText,
    required FontFile? baseFont,
    required Map<String, String> classMap,
    required String? activeClass,
    required bool hasRules,
    required bool ja,
    required ValueChanged<String> onSelectSlot,
    required VoidCallback onReset,
  }) {
    final segmented = segmentCompositePreview(liveText);
    return Container(
      key: const ValueKey('ws-fonts-composite-preview'),
      padding: EdgeInsets.symmetric(
        horizontal: Shape.s(8),
        vertical: Shape.s(4),
      ),
      decoration: BoxDecoration(
        color: WindowTokens.well,
        borderRadius: Shape.round(WindowTokens.radius),
        border: Border.all(color: WindowTokens.line),
      ),
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < segmented.runs.length; i++) ...[
                    if (i > 0 && !segmented.fromLayer)
                      SizedBox(width: Shape.s(5)),
                    _previewRun(
                      slotId: segmented.runs[i].slotId,
                      text: segmented.runs[i].text,
                      baseFont: baseFont,
                      classMap: classMap,
                      activeClass: activeClass,
                      onSelectSlot: onSelectSlot,
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (hasRules) ...[
            SizedBox(width: Shape.s(6)),
            Pressable(
              key: const ValueKey('ws-fonts-composite-reset'),
              onTap: onReset,
              builder: (_, h) => Text(
                ja ? 'リセット' : 'Reset',
                style: TextStyles.micro(h ? Grey.g95 : Grey.g63)
                    .copyWith(fontWeight: FontWeight.w500),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _previewRun({
    required String? slotId,
    required String text,
    required FontFile? baseFont,
    required Map<String, String> classMap,
    required String? activeClass,
    required ValueChanged<String> onSelectSlot,
  }) {
    final f =
        (slotId != null ? _fontByPath(classMap[slotId] ?? '') : null) ??
        baseFont;
    final isActive = slotId != null && activeClass == slotId;
    final baseStyle = f != null
        ? fontFaceStyle(f, 15, isActive ? WindowTokens.accentInk : Grey.g95)
        : TextStyles.name(isActive ? WindowTokens.accentInk : Grey.g95, 15);
    final child = Text(
      text,
      maxLines: 1,
      softWrap: false,
      style: baseStyle.copyWith(
        decoration: isActive ? TextDecoration.underline : TextDecoration.none,
        decorationColor: WindowTokens.accentInk,
      ),
    );
    if (slotId == null) return child;
    return Pressable(
      key: ValueKey('ws-fonts-preview-$slotId'),
      onTap: () => onSelectSlot(slotId),
      builder: (_, _) => child,
    );
  }

  Widget _presetStrip({
    required bool ja,
    required String basePath,
    required Map<String, String> classMap,
    required FontCommands commands,
  }) {
    final c = widget.c;
    final ctrl = widget.controller;
    if (_savingPreset) {
      return SizedBox(
        key: const ValueKey('ws-fonts-preset-strip'),
        height: Shape.z(22),
        child: Row(
          children: [
            Expanded(
              child: Container(
                height: Shape.z(20),
                padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
                alignment: Alignment.centerLeft,
                decoration: BoxDecoration(
                  color: WindowTokens.well,
                  borderRadius: Shape.round(WindowTokens.chipRadius),
                  border: Border.all(color: WindowTokens.line),
                ),
                child: TypedField(
                  key: const ValueKey('ws-fonts-preset-name-field'),
                  text: _presetDraft,
                  placeholder: ja ? 'プリセット名…' : 'Preset name…',
                  style: TextStyles.micro(Grey.g95),
                  placeholderStyle: TextStyles.micro(Grey.g56),
                  cursor: WindowTokens.accent,
                  take: true,
                  pickOnFocus: true,
                  sayOnLeave: false,
                  onPick: (v) => _presetDraft = v.text,
                  onDone: (said) {
                    if (said == null) {
                      setState(() {
                        _savingPreset = false;
                        _presetDraft = '';
                      });
                    } else {
                      _commitPresetSave(
                        said,
                        basePath: basePath,
                        classMap: classMap,
                      );
                    }
                  },
                ),
              ),
            ),
            SizedBox(width: Shape.s(4)),
            Pressable(
              key: const ValueKey('ws-fonts-preset-save-confirm'),
              onTap: () => _commitPresetSave(
                _presetDraft,
                basePath: basePath,
                classMap: classMap,
              ),
              builder: (_, h) => Container(
                height: Shape.z(20),
                padding: EdgeInsets.symmetric(horizontal: Shape.s(7)),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: h ? Grey.g95 : Grey.g91,
                  borderRadius: Shape.round(WindowTokens.chipRadius),
                ),
                child: Text(
                  ja ? '保存' : 'Save',
                  style: TextStyles.micro(Grey.g07)
                      .copyWith(fontWeight: FontWeight.w600),
                ),
              ),
            ),
            SizedBox(width: Shape.s(3)),
            Pressable(
              key: const ValueKey('ws-fonts-preset-save-cancel'),
              onTap: () => setState(() {
                _savingPreset = false;
                _presetDraft = '';
              }),
              builder: (_, h) => Container(
                width: Shape.z(20),
                height: Shape.z(20),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: h ? WindowTokens.raised : WindowTokens.well,
                  borderRadius: Shape.round(WindowTokens.chipRadius),
                ),
                child: Glyph(
                  AppGlyphs.close,
                  size: Shape.z(8),
                  color: h ? Grey.g95 : Grey.g63,
                ),
              ),
            ),
          ],
        ),
      );
    }

    final custom = ctrl.customPresets;
    final builtIn = ctrl.builtInPresets(widget.fonts, c.ws);
    final allPresets = [...custom, ...builtIn];
    String normalizePath(String p) => wholeFontPath(c.ws, p);

    return SizedBox(
      key: const ValueKey('ws-fonts-preset-strip'),
      height: Shape.z(22),
      child: Row(
        children: [
          Expanded(
            child: allPresets.isEmpty
                ? Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      ja ? 'プリセット未登録' : 'No presets yet',
                      style: TextStyles.micro(Grey.g56),
                    ),
                  )
                : SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var i = 0; i < allPresets.length; i++) ...[
                          if (i > 0) SizedBox(width: Shape.s(4)),
                          _CompositePresetChip(
                            preset: allPresets[i],
                            label: allPresets[i].label(ja: ja),
                            matched: presetMatchesComposite(
                              allPresets[i],
                              basePath: basePath,
                              classMap: classMap,
                              normalize: normalizePath,
                            ),
                            deleteTip: ja ? 'プリセットを削除' : 'Delete preset',
                            onApply: () {
                              wordsPicked.value = null;
                              commands.applyPreset(allPresets[i]);
                            },
                            onDelete: allPresets[i].builtIn
                                ? null
                                : () {
                                    ctrl.deleteCustomPreset(allPresets[i].id);
                                    c.set(() {});
                                  },
                          ),
                        ],
                      ],
                    ),
                  ),
          ),
          SizedBox(width: Shape.s(5)),
          Pressable(
            key: const ValueKey('ws-fonts-preset-save'),
            tip: ja ? '現在の合成構成をプリセット保存' : 'Save current composite preset',
            onTap: basePath.isEmpty
                ? null
                : () => setState(() {
                    _savingPreset = true;
                    _presetDraft = '';
                  }),
            builder: (_, h) => Container(
              height: Shape.z(20),
              padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: h ? WindowTokens.raised : WindowTokens.well,
                borderRadius: Shape.round(WindowTokens.chipRadius),
              ),
              child: Text(
                ja ? '+ 保存' : '+ Save',
                style: TextStyles.micro(h ? Grey.g95 : Grey.g76)
                    .copyWith(fontWeight: FontWeight.w500),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _slotGrid({
    required bool ja,
    required String baseDisplay,
    required Map<String, String> classMap,
    required String? activeClass,
    required FontCommands commands,
  }) {
    Widget cell(String? id) => Expanded(
      child: _CompositeSlotCell(
        id: id,
        label: compositeSlotLabel(id, ja: ja),
        fontName: id == null
            ? baseDisplay
            : (classMap[id] != null
                  ? _displayNameForPath(classMap[id]!)
                  : (ja ? '= 全体' : '= Base')),
        isActive: id == null ? activeClass == null : activeClass == id,
        hasOverride: id != null && classMap.containsKey(id),
        onSelect: () {
          wordsPicked.value = null;
          if (id == null) {
            textClassPicked.value = null;
          } else {
            textClassPicked.value = activeClass == id ? null : id;
          }
        },
        onClear: id != null && classMap.containsKey(id)
            ? () => commands.clearClass(id)
            : null,
        clearTip: ja ? '全体フォントに戻す' : 'Inherit Base font',
      ),
    );

    final gap = SizedBox(width: Shape.s(4));
    final vGap = SizedBox(height: Shape.s(4));
    return Column(
      key: const ValueKey('ws-fonts-composite-grid'),
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(children: [cell(null), gap, cell('kanji')]),
        vGap,
        Row(children: [cell('hiragana'), gap, cell('katakana')]),
        vGap,
        Row(children: [cell('latin'), gap, cell('digit')]),
      ],
    );
  }
}

class _CompositePresetChip extends StatelessWidget {
  const _CompositePresetChip({
    required this.preset,
    required this.label,
    required this.matched,
    required this.deleteTip,
    required this.onApply,
    required this.onDelete,
  });

  final CompositeFontPreset preset;
  final String label;
  final bool matched;
  final String deleteTip;
  final VoidCallback onApply;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final radius = Shape.round(WindowTokens.chipRadius);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: matched ? Grey.g91 : WindowTokens.well,
        borderRadius: radius,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Pressable(
            key: ValueKey('ws-fonts-preset-${preset.id}'),
            onTap: onApply,
            builder: (_, h) => Container(
              height: Shape.z(20),
              padding: EdgeInsets.only(
                left: Shape.s(6),
                right: onDelete != null ? Shape.s(3) : Shape.s(6),
              ),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: !matched && h ? WindowTokens.raised : null,
                borderRadius: radius,
              ),
              child: Text(
                label,
                maxLines: 1,
                style:
                    TextStyles.micro(
                      matched ? Grey.g07 : (h ? Grey.g95 : Grey.g76),
                    ).copyWith(
                      fontWeight: matched ? FontWeight.w600 : FontWeight.w400,
                    ),
              ),
            ),
          ),
          if (onDelete != null)
            Pressable(
              key: ValueKey('ws-fonts-preset-delete-${preset.id}'),
              tip: deleteTip,
              onTap: onDelete,
              builder: (_, h) => SizedBox(
                width: Shape.z(16),
                height: Shape.z(20),
                child: Center(
                  child: Glyph(
                    AppGlyphs.close,
                    size: Shape.z(7),
                    color: matched ? Grey.g07 : (h ? Grey.g95 : Grey.g56),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _CompositeSlotCell extends StatelessWidget {
  const _CompositeSlotCell({
    required this.id,
    required this.label,
    required this.fontName,
    required this.isActive,
    required this.hasOverride,
    required this.onSelect,
    required this.onClear,
    required this.clearTip,
  });

  final String? id;
  final String label;
  final String fontName;
  final bool isActive;
  final bool hasOverride;
  final VoidCallback onSelect;
  final VoidCallback? onClear;
  final String clearTip;

  @override
  Widget build(BuildContext context) {
    final radius = Shape.round(WindowTokens.chipRadius);
    final showBar = hasOverride && !isActive;
    final labelColor = isActive
        ? WindowTokens.onAccent
        : (id == null ? Grey.g91 : Grey.g76);
    final fontColor = isActive
        ? (hasOverride || id == null
              ? WindowTokens.onAccent
              : WindowTokens.onAccent.withValues(alpha: 0.78))
        : (hasOverride ? Grey.g95 : (id == null ? Grey.g76 : Grey.g56));

    return SizedBox(
      height: Shape.z(22),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: isActive
              ? WindowTokens.accent
              : (hasOverride ? WindowTokens.raised : WindowTokens.well),
          borderRadius: radius,
        ),
        child: Row(
          children: [
            if (showBar)
              Container(
                width: Shape.z(2),
                height: Shape.z(12),
                margin: EdgeInsets.only(left: Shape.s(3)),
                decoration: BoxDecoration(
                  color: WindowTokens.accentInk,
                  borderRadius: Shape.round(1),
                ),
              ),
            Expanded(
              child: Pressable(
                key: ValueKey('ws-fonts-class-${id ?? 'all'}'),
                onTap: onSelect,
                builder: (_, h) => Container(
                  height: Shape.z(22),
                  padding: EdgeInsets.only(
                    left: showBar ? Shape.s(5) : Shape.s(6),
                    right: onClear != null ? Shape.s(2) : Shape.s(6),
                  ),
                  alignment: Alignment.centerLeft,
                  decoration: BoxDecoration(
                    color: !isActive && h ? WindowTokens.raised : null,
                    borderRadius: radius,
                  ),
                  child: Row(
                    children: [
                      Text(
                        label,
                        style: TextStyles.micro(labelColor).copyWith(
                          fontWeight: isActive || hasOverride || id == null
                              ? FontWeight.w600
                              : FontWeight.w500,
                        ),
                      ),
                      SizedBox(width: Shape.s(4)),
                      Expanded(
                        child: Text(
                          fontName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyles.micro(fontColor).copyWith(
                            fontWeight: isActive || hasOverride
                                ? FontWeight.w500
                                : FontWeight.w400,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (onClear != null)
              Pressable(
                key: ValueKey('ws-fonts-class-clear-$id'),
                tip: clearTip,
                onTap: onClear,
                builder: (_, h) => SizedBox(
                  width: Shape.z(18),
                  height: Shape.z(22),
                  child: Center(
                    child: Glyph(
                      AppGlyphs.close,
                      size: Shape.z(7.5),
                      color: isActive
                          ? WindowTokens.onAccent
                          : (h ? Grey.g95 : Grey.g63),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
