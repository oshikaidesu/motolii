// Editorial Markdown guide viewer and inline README editor for the Code tab.
// Follows the app-wide Language / AutoTranslate preference in WindowFile without per-card EN/JA clutter.
import 'package:flutter/widgets.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';

import 'package:motolii/inspector/card_actions.dart' show CardGuide;
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/media/guide_translator.dart'
    show GuideTranslator, supportedAppLanguages;
import 'package:motolii/storage/project/window_settings.dart' show WindowFile;
import 'package:motolii/widgets/painting/app_glyphs.dart' show AppGlyphs;
import 'package:motolii/widgets/primitives/controls.dart'
    show Chip, ChipLook, Pressable;
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/workspace/shelf/code_field.dart' show CodeField;

/// Full-width Markdown documentation view inside a Code tab cell, with automatic
/// app-language translation (Bergamot) and optional live `README.md` editing.
class CodeGuideView extends StatefulWidget {
  const CodeGuideView({
    super.key,
    required this.cardName,
    required this.guide,
    this.readmePath,
    this.onSaveReadme,
    this.compact = false,
    this.onOpenInCode,
  });
  final String cardName;
  final CardGuide guide;
  final String? readmePath;
  final ValueChanged<String>? onSaveReadme;
  final bool compact;
  final VoidCallback? onOpenInCode;

  @override
  State<CodeGuideView> createState() => _CodeGuideViewState();
}

class _CodeGuideViewState extends State<CodeGuideView> {
  String? _translated;
  String? _translatedForLang;
  String? _error;
  bool _busy = false;
  bool _needsModel = false;
  bool _showOriginal = false;
  bool _editing = false;

  @override
  void initState() {
    super.initState();
    WindowFile.revision.addListener(_onPrefsChanged);
    _maybeTranslate();
  }

  @override
  void dispose() {
    WindowFile.revision.removeListener(_onPrefsChanged);
    super.dispose();
  }

  @override
  void didUpdateWidget(CodeGuideView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.guide.markdown != widget.guide.markdown ||
        oldWidget.readmePath != widget.readmePath) {
      _translated = null;
      _translatedForLang = null;
      _error = null;
      _needsModel = false;
      _showOriginal = false;
      _maybeTranslate();
    }
  }

  void _onPrefsChanged() {
    if (!mounted) return;
    final target = GuideTranslator.targetLanguage();
    if (_translatedForLang != target) {
      setState(() {
        _translated = null;
        _translatedForLang = null;
        _needsModel = false;
        _error = null;
        _showOriginal = false;
      });
      _maybeTranslate();
    } else {
      setState(() {});
    }
  }

  bool get _differsFromTarget =>
      widget.guide.sourceLang.toLowerCase() !=
      GuideTranslator.targetLanguage().toLowerCase();

  void _maybeTranslate() {
    if (_editing || !_differsFromTarget) return;
    if (GuideTranslator.autoTranslate && widget.guide.onTranslate != null) {
      _translate();
    }
  }

  Future<void> _translate() async {
    final fn = widget.guide.onTranslate;
    if (fn == null || _busy) return;
    final target = GuideTranslator.targetLanguage();
    setState(() {
      _busy = true;
      _error = null;
      _needsModel = false;
    });
    final res = await fn(target);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (res.text != null) {
        _translated = res.text;
        _translatedForLang = target;
        _showOriginal = false;
      } else {
        _needsModel = res.needsModel;
        _error = res.error;
      }
    });
  }

  Future<void> _downloadAndTranslate() async {
    final dl = widget.guide.onDownloadModel;
    if (dl == null || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await dl(GuideTranslator.targetLanguage());
    if (!mounted) return;
    if (err != null) {
      setState(() {
        _busy = false;
        _error = err;
      });
      return;
    }
    setState(() {
      _busy = false;
      _needsModel = false;
    });
    await _translate();
  }

  /// Strips a leading `# <cardName>` heading that merely repeats the cell title.
  String _trimTitleHeading(String md) {
    final trimmed = md.trimLeft();
    final firstNl = trimmed.indexOf('\n');
    final firstLine = firstNl < 0 ? trimmed : trimmed.substring(0, firstNl);
    if (firstLine.startsWith('# ')) {
      final h = firstLine.substring(2).trim().toLowerCase();
      if (h == widget.cardName.trim().toLowerCase() && firstNl >= 0) {
        return trimmed.substring(firstNl + 1).trimLeft();
      }
    }
    return trimmed;
  }

  @override
  Widget build(BuildContext context) {
    final guide = widget.guide;
    final canEdit = widget.readmePath != null && widget.onSaveReadme != null;
    if (_editing && canEdit) {
      return Padding(
        padding: EdgeInsets.fromLTRB(
          WindowTokens.inset,
          Shape.s(6),
          WindowTokens.inset,
          Shape.s(8),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Text(
                  widget.readmePath!.split('/').last,
                  style: TextStyles.micro(Grey.g56),
                ),
                const Spacer(),
                Pressable(
                  key: const ValueKey('code-guide-preview-toggle'),
                  onTap: () => setState(() => _editing = false),
                  builder: (_, hot) => Text(
                    'Preview',
                    style: TextStyles.micro(hot ? Grey.g95 : Grey.g76)
                        .copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
            SizedBox(height: Shape.s(6)),
            CodeField(
              widget.readmePath!,
              widget.onSaveReadme!,
              key: ValueKey('code-guide-editor:${widget.readmePath}'),
              fit: true,
            ),
          ],
        ),
      );
    }

    final targetCode = GuideTranslator.targetLanguage();
    final target = targetCode.toUpperCase();
    final targetLabel =
        supportedAppLanguages
            .where((e) => e.$1 == targetCode)
            .map((e) => e.$2)
            .firstOrNull ??
        target;
    final source = guide.sourceLang.toUpperCase();
    final hasHandLocalized =
        guide.originalMarkdown != null && guide.originalMarkdown!.isNotEmpty;
    final showingLocalized = hasHandLocalized && !_showOriginal;
    final hasTranslation = _translated != null && !_showOriginal;
    final showingTranslatedOrLocalized = showingLocalized || hasTranslation;
    final activeMarkdown = _trimTitleHeading(
      hasHandLocalized
          ? (_showOriginal ? guide.originalMarkdown! : guide.markdown)
          : (hasTranslation ? _translated! : guide.markdown),
    );
    final compact = widget.compact;
    final bodyStyle = TextStyles.label(Grey.g76).copyWith(
      fontSize: TextStyles.px(compact ? 11.5 : 12.5),
      height: compact ? 1.55 : 1.68,
    );
    final codeStyle = TextStyles.micro(Grey.g95).copyWith(
      fontFamily: TextStyles.mono,
      fontSize: TextStyles.px(compact ? 10.5 : 11),
      backgroundColor: Grey.g20,
    );

    final showTranslateLink =
        hasHandLocalized ||
        (_differsFromTarget && guide.onTranslate != null && !_needsModel);
    final showRewriteAgent = guide.onRewriteWithAgent != null;
    final showOpenInCode = widget.onOpenInCode != null;
    final showTopBar =
        showTranslateLink ||
        showRewriteAgent ||
        canEdit ||
        showOpenInCode ||
        _busy;

    return Padding(
      padding: compact
          ? EdgeInsets.fromLTRB(0, Shape.s(4), 0, Shape.s(8))
          : EdgeInsets.fromLTRB(
              Shape.s(14),
              Shape.s(10),
              Shape.s(14),
              Shape.s(12),
            ),
      child: Align(
        alignment: Alignment.topLeft,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: compact ? double.infinity : Shape.z(680),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (showTopBar)
                Padding(
                  padding: EdgeInsets.only(bottom: Shape.s(compact ? 5 : 8)),
                  child: Row(
                    children: [
                      if (_busy)
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Glyph(
                              AppGlyphs.translate,
                              size: 13,
                              color: Grey.g56,
                            ),
                            SizedBox(width: Shape.s(4)),
                            Text('…', style: TextStyles.micro(Grey.g56)),
                          ],
                        )
                      else if (showTranslateLink)
                        Pressable(
                          key: const ValueKey('code-guide-translate'),
                          tip: hasHandLocalized
                              ? (_showOriginal
                                    ? 'Show $targetLabel guide'
                                    : 'Show original')
                              : (hasTranslation
                                    ? 'Show original ($source)'
                                    : 'Translate ($target)'),
                          onTap: () {
                            if (hasHandLocalized) {
                              setState(() => _showOriginal = !_showOriginal);
                            } else if (hasTranslation) {
                              setState(() => _showOriginal = true);
                            } else if (_translated != null) {
                              setState(() => _showOriginal = false);
                            } else {
                              _translate();
                            }
                          },
                          builder: (_, hot) => Glyph(
                            AppGlyphs.translate,
                            size: 13,
                            color: showingTranslatedOrLocalized
                                ? (hot ? Grey.g100 : WindowTokens.accentInk)
                                : (hot ? Grey.g95 : Grey.g56),
                            fade: true,
                          ),
                        ),
                      if (showRewriteAgent) ...[
                        if (_busy || showTranslateLink)
                          SizedBox(width: Shape.s(8)),
                        Pressable(
                          key: const ValueKey('code-guide-rewrite-agent'),
                          tip: hasHandLocalized
                              ? 'Refine $targetLabel guide with Agent'
                              : 'Rewrite guide in $targetLabel with Agent',
                          onTap: guide.onRewriteWithAgent!,
                          builder: (_, hot) => Glyph(
                            AppGlyphs.sparkle,
                            size: 13,
                            color: hot ? Grey.g95 : Grey.g56,
                            fade: true,
                          ),
                        ),
                      ],
                      const Spacer(),
                      if (showOpenInCode)
                        Pressable(
                          key: const ValueKey('card-guide-open-code'),
                          onTap: widget.onOpenInCode!,
                          builder: (_, hot) => Text(
                            'Open in Code ↗',
                            style: TextStyles.micro(hot ? Grey.g95 : Grey.g56),
                          ),
                        )
                      else if (canEdit)
                        Pressable(
                          key: const ValueKey('code-guide-edit-toggle'),
                          onTap: () => setState(() => _editing = true),
                          builder: (_, hot) => Text(
                            'Edit README',
                            style: TextStyles.micro(hot ? Grey.g95 : Grey.g56),
                          ),
                        ),
                    ],
                  ),
                ),
              if (_needsModel && guide.onDownloadModel != null)
                Padding(
                  padding: EdgeInsets.only(bottom: Shape.s(10)),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Offline $source→$target translation model not installed.',
                          style: TextStyles.micro(Grey.g63),
                        ),
                      ),
                      Chip(
                        key: const ValueKey('code-guide-download-model'),
                        label: 'Download',
                        look: ChipLook.action,
                        onTap: _busy ? null : _downloadAndTranslate,
                      ),
                    ],
                  ),
                )
              else if (_error != null)
                Padding(
                  padding: EdgeInsets.only(bottom: Shape.s(8)),
                  child: Text(_error!, style: TextStyles.micro(Role.warning)),
                ),
              if (activeMarkdown.isNotEmpty)
                MarkdownBody(
                  data: activeMarkdown,
                  softLineBreak: true,
                  styleSheet: MarkdownStyleSheet(
                    p: bodyStyle,
                    pPadding: EdgeInsets.only(bottom: Shape.s(compact ? 5 : 8)),
                    strong: bodyStyle.copyWith(
                      color: Grey.g95,
                      fontWeight: FontWeight.w600,
                    ),
                    h1: TextStyles.title(Grey.g95).copyWith(
                      fontSize: TextStyles.px(compact ? 12.5 : 15),
                      fontWeight: FontWeight.w700,
                      height: 1.4,
                    ),
                    h1Padding: EdgeInsets.only(
                      top: Shape.s(compact ? 4 : 6),
                      bottom: Shape.s(compact ? 4 : 6),
                    ),
                    h2: TextStyles.label(Grey.g95).copyWith(
                      fontSize: TextStyles.px(compact ? 11.5 : 13),
                      fontWeight: FontWeight.w700,
                      height: 1.4,
                    ),
                    h2Padding: EdgeInsets.only(
                      top: Shape.s(compact ? 8 : 14),
                      bottom: Shape.s(compact ? 4 : 6),
                    ),
                    h3: TextStyles.label(Grey.g91).copyWith(
                      fontSize: TextStyles.px(compact ? 11.5 : 12.5),
                      fontWeight: FontWeight.w600,
                    ),
                    h3Padding: EdgeInsets.only(
                      top: Shape.s(compact ? 6 : 10),
                      bottom: Shape.s(compact ? 3 : 4),
                    ),
                    listBullet: bodyStyle.copyWith(color: Grey.g56),
                    listIndent: Shape.s(compact ? 14 : 18),
                    listBulletPadding: EdgeInsets.only(right: Shape.s(6)),
                    code: codeStyle,
                    codeblockPadding: EdgeInsets.all(Shape.s(compact ? 8 : 12)),
                    codeblockDecoration: BoxDecoration(
                      color: Grey.g07,
                      borderRadius: Shape.round(6),
                      border: Border.all(color: Grey.g20),
                    ),
                    blockSpacing: Shape.s(compact ? 5 : 8),
                  ),
                ),
              if (guide.onTryExample case final tryEx?)
                Container(
                  margin: EdgeInsets.only(top: Shape.s(12)),
                  padding: EdgeInsets.only(top: Shape.s(10)),
                  decoration: BoxDecoration(
                    border: Border(top: BorderSide(color: Grey.g20)),
                  ),
                  child: Row(
                    children: [
                      Pressable(
                        key: const ValueKey('code-guide-try-example'),
                        onTap: tryEx,
                        builder: (_, hot) => Text(
                          '${guide.exampleLabel ?? 'Try Example'} →',
                          style: TextStyles.label(
                            hot ? Grey.g100 : WindowTokens.accentInk,
                          ).copyWith(fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
