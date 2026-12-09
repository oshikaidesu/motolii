// The metadata line under a card's Section head: author · licence, and user tags as editable chips.
// Shared by ValuesCard (Inspector) and the Code tab's cells.
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;
import 'package:motolii/widgets/gestures/text_gestures.dart' show TypedField;

/// Attribution metadata rendered under a card's heading (injected from shelf `meta.yaml`).
class CardMetaInfo {
  const CardMetaInfo({
    this.author = '',
    this.license = '',
    this.source = '',
    this.origin = '',
  });

  final String author;
  final String license;
  final String source;
  final String origin;

  bool get isEmpty =>
      author.isEmpty && license.isEmpty && source.isEmpty && origin.isEmpty;
}

class CardMetaRow extends StatefulWidget {
  const CardMetaRow(
    this.name, {
    super.key,
    required this.meta,
    this.tagsListenable,
    this.ownTags,
    this.onSetTags,
    this.completeTags,
    this.license = false,
    required this.padding,
    required this.fieldKey,
  });
  final String name;

  /// Attribution metadata for the card, and whether the licence is shown after the author.
  final CardMetaInfo? meta;
  final Listenable? tagsListenable;
  final Set<String> Function(String cardName)? ownTags;
  final void Function(String cardName, Iterable<String> tags)? onSetTags;
  final List<String> Function(String query)? completeTags;
  final bool license;
  final EdgeInsets padding;

  /// The key of the field a new tag is typed in.
  final Key fieldKey;
  @override
  State<CardMetaRow> createState() => _CardMetaRowState();
}

class _CardMetaRowState extends State<CardMetaRow> {
  bool _tagging = false;
  String _typed = '';

  void _tagsChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    widget.tagsListenable?.addListener(_tagsChanged);
  }

  @override
  void didUpdateWidget(covariant CardMetaRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tagsListenable != widget.tagsListenable) {
      oldWidget.tagsListenable?.removeListener(_tagsChanged);
      widget.tagsListenable?.addListener(_tagsChanged);
    }
  }

  @override
  void dispose() {
    widget.tagsListenable?.removeListener(_tagsChanged);
    super.dispose();
  }

  Set<String> _userTags() => widget.ownTags?.call(widget.name) ?? const {};

  @override
  Widget build(BuildContext context) {
    final meta = widget.meta;
    final userTags = _userTags();
    if ((meta == null || meta.isEmpty) && userTags.isEmpty && !_tagging) {
      return const SizedBox.shrink();
    }
    final parts = <String>[
      if (meta != null && meta.author.isNotEmpty) 'by ${meta.author}',
      if (widget.license && meta != null && meta.license.isNotEmpty)
        meta.license,
    ];
    final canEditTags = widget.onSetTags != null;
    return Padding(
      padding: widget.padding,
      child: Wrap(
        spacing: Shape.s(4),
        runSpacing: Shape.s(2),
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (parts.isNotEmpty)
            Text(parts.join(' · '), style: TextStyles.label(Grey.g44)),
          for (final t in userTags) _chip(t, canEdit: canEditTags),
          if (canEditTags) (_tagging ? _field() : _add()),
        ],
      ),
    );
  }

  Widget _chip(String tag, {required bool canEdit}) => Container(
    padding: EdgeInsets.symmetric(horizontal: Shape.s(5), vertical: Shape.s(1)),
    decoration: BoxDecoration(
      color: Grey.g20,
      borderRadius: Shape.round(WindowTokens.chipRadius),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('#$tag', style: TextStyles.label(Grey.g63)),
        if (canEdit) ...[
          SizedBox(width: Shape.s(2)),
          Pressable(
            onTap: () => setState(() {
              widget.onSetTags?.call(
                widget.name,
                {..._userTags()}..remove(tag),
              );
            }),
            builder: (_, hot) =>
                Text('×', style: TextStyles.label(hot ? Grey.g91 : Grey.g44)),
          ),
        ],
      ],
    ),
  );

  Widget _add() => Pressable(
    onTap: () => setState(() => _tagging = true),
    builder: (_, hot) => Padding(
      padding: EdgeInsets.symmetric(
        horizontal: Shape.s(5),
        vertical: Shape.s(1),
      ),
      child: Text('+', style: TextStyles.label(hot ? Grey.g76 : Grey.g44)),
    ),
  );

  void _addTag(String text) {
    final tag = text.trim().toLowerCase().replaceFirst(RegExp(r'^#'), '');
    if (tag.isNotEmpty) {
      widget.onSetTags?.call(widget.name, {..._userTags(), tag});
    }
    setState(() {
      _tagging = false;
      _typed = '';
    });
  }

  Widget _field() {
    final done = widget.completeTags?.call(_typed) ?? const <String>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: Shape.z(100),
          height: Shape.s(16),
          child: TypedField(
            key: widget.fieldKey,
            text: '',
            style: TextStyles.label(Grey.g91),
            cursor: Grey.g76,
            take: true,
            escapes: true,
            onPick: (v) => setState(() => _typed = v.text),
            onDone: (said) =>
                said != null ? _addTag(said) : setState(() => _tagging = false),
          ),
        ),
        if (done.isNotEmpty)
          Padding(
            padding: EdgeInsets.only(top: Shape.s(2)),
            child: Wrap(
              spacing: Shape.s(3),
              runSpacing: Shape.s(2),
              children: [
                for (final t in done)
                  Pressable(
                    onTap: () => _addTag(t),
                    builder: (_, h) => Container(
                      padding: EdgeInsets.symmetric(
                        horizontal: Shape.s(5),
                        vertical: Shape.s(1),
                      ),
                      decoration: BoxDecoration(
                        color: h ? Grey.g26 : Grey.g20,
                        borderRadius: Shape.round(WindowTokens.chipRadius),
                      ),
                      child: Text(t, style: TextStyles.label(Grey.g63)),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}
