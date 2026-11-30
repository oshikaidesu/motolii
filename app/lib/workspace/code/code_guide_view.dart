// Editorial Markdown guide viewer and inline README editor for the Code tab.
// Follows the app-wide Language / AutoTranslate preference in WindowFile without per-card EN/JA clutter.
import 'package:flutter/widgets.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';

import 'package:motolii/inspector/card_actions.dart' show CardGuide;
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/guide_translator.dart' show GuideTranslator;
import 'package:motolii/storage/window_settings.dart' show WindowFile;
import 'package:motolii/widgets/controls.dart' show Chip, ChipLook, Pressable;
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
  });
  final String cardName;
  final CardGuide guide;
  final String? readmePath;
  final ValueChanged<String>? onSaveReadme;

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

    final target = GuideTranslator.targetLanguage().toUpperCase();
    final source = guide.sourceLang.toUpperCase();
    final hasTranslation = _translated != null && !_showOriginal;
    final activeMarkdown = _trimTitleHeading(
      hasTranslation ? _translated! : guide.markdown,
    );
    final bodyStyle = TextStyles.label(Grey.g76)
        .copyWith(fontSize: TextStyles.px(12.5), height: 1.68);
    final codeStyle = TextStyles.micro(Grey.g95).copyWith(
      fontFamily: TextStyles.mono,
      fontSize: TextStyles.px(11),
      backgroundColor: Grey.g20,
    );

    final showTranslateLink =
        _differsFromTarget && guide.onTranslate != null && !_needsModel;
    final showTopBar = showTranslateLink || canEdit || _busy;

    return Padding(
      padding: EdgeInsets.fromLTRB(
        Shape.s(14),
        Shape.s(10),
        Shape.s(14),
        Shape.s(12),
      ),
      child: Align(
        alignment: Alignment.topLeft,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: Shape.z(680)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (showTopBar)
                Padding(
                  padding: EdgeInsets.only(bottom: Shape.s(8)),
                  child: Row(
                    children: [
                      if (_busy)
                        Text('Translating…', style: TextStyles.micro(Grey.g56))
                      else if (showTranslateLink)
                        Pressable(
                          key: const ValueKey('code-guide-translate'),
                          onTap: () {
                            if (hasTranslation) {
                              setState(() => _showOriginal = true);
                            } else if (_translated != null) {
                              setState(() => _showOriginal = false);
                            } else {
                              _translate();
                            }
                          },
                          builder: (_, hot) => Text(
                            hasTranslation
                                ? 'Show original ($source)'
                                : 'Translate ($target)',
                            style: TextStyles.micro(hot ? Grey.g95 : Grey.g56),
                          ),
                        ),
                      const Spacer(),
                      if (canEdit)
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
                    pPadding: EdgeInsets.only(bottom: Shape.s(8)),
                    strong: bodyStyle.copyWith(
                      color: Grey.g95,
                      fontWeight: FontWeight.w600,
                    ),
                    h1: TextStyles.title(Grey.g95).copyWith(
                      fontSize: TextStyles.px(15),
                      fontWeight: FontWeight.w700,
                      height: 1.4,
                    ),
                    h1Padding: EdgeInsets.only(
                      top: Shape.s(6),
                      bottom: Shape.s(6),
                    ),
                    h2: TextStyles.label(Grey.g95).copyWith(
                      fontSize: TextStyles.px(13),
                      fontWeight: FontWeight.w700,
                      height: 1.4,
                    ),
                    h2Padding: EdgeInsets.only(
                      top: Shape.s(14),
                      bottom: Shape.s(6),
                    ),
                    h3: TextStyles.label(Grey.g91).copyWith(
                      fontSize: TextStyles.px(12.5),
                      fontWeight: FontWeight.w600,
                    ),
                    h3Padding: EdgeInsets.only(
                      top: Shape.s(10),
                      bottom: Shape.s(4),
                    ),
                    listBullet: bodyStyle.copyWith(color: Grey.g56),
                    listIndent: Shape.s(18),
                    listBulletPadding: EdgeInsets.only(right: Shape.s(6)),
                    code: codeStyle,
                    codeblockPadding: EdgeInsets.all(Shape.s(12)),
                    codeblockDecoration: BoxDecoration(
                      color: Grey.g07,
                      borderRadius: Shape.round(6),
                      border: Border.all(color: Grey.g20),
                    ),
                    blockSpacing: Shape.s(8),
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
