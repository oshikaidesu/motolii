// The row of filter chips at the top of a shelf, with a searchable overflow picker when there are many tags/kinds.
import 'package:flutter/widgets.dart';
import 'package:naked_ui/naked_ui.dart'
    show NakedPopover, OverlayAlignment, OverlayPositionConfig, OverlaySide;

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/controls.dart' show Pressable;
import 'package:motolii/widgets/forms/forms.dart';
import 'package:motolii/widgets/text_gestures.dart' show TypedField;

const _maxInlineChips = 14;

/// A row of round filter chips with counts; the active one is the accent.
/// When more than [_maxInlineChips] chips exist (e.g. 100–500 categories/tags), keeps the top chips
/// inline and exposes a searchable virtualized picker pill (`+N`) for instant filtering.
class FilterChips extends StatefulWidget {
  const FilterChips(
    this.chips, {
    super.key,
    required this.active,
    required this.onPick,
  });
  final List<(String, int?)> chips;
  final String active;
  final ValueChanged<String> onPick;

  @override
  State<FilterChips> createState() => _FilterChipsState();
}

class _FilterChipsState extends State<FilterChips> {
  final _moreMenu = MenuController();
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final all = widget.chips;
    if (all.length <= _maxInlineChips + 4) {
      return Forms.worn.chips(
        context,
        ChipsSpec(chips: all, active: widget.active, onPick: widget.onPick),
      );
    }
    final inline = <(String, int?)>[...all.take(_maxInlineChips)];
    if (!inline.any((c) => c.$1 == widget.active)) {
      final activeItem = all.where((c) => c.$1 == widget.active).firstOrNull;
      if (activeItem != null) inline.insert(1, activeItem);
    }
    final overflowCount = all.length - inline.length;
    return Row(
      children: [
        Expanded(
          child: Forms.worn.chips(
            context,
            ChipsSpec(
              chips: inline,
              active: widget.active,
              onPick: widget.onPick,
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.only(
            right: WindowTokens.inset,
            bottom: Shape.s(4),
          ),
          child: NakedPopover(
            controller: _moreMenu,
            positioning: OverlayPositionConfig(
              side: OverlaySide.bottom,
              alignment: OverlayAlignment.end,
              sideOffset: Shape.s(4),
            ),
            popoverBuilder: (context, _) => StatefulBuilder(
              builder: (context, setPop) {
                final q = _query.trim().toLowerCase();
                final shown = q.isEmpty
                    ? all
                    : [
                        for (final c in all)
                          if (c.$1.toLowerCase().contains(q)) c,
                      ];
                return Container(
                  width: Shape.z(210),
                  height: Shape.z(280),
                  padding: EdgeInsets.all(Shape.s(6)),
                  decoration: BoxDecoration(
                    color: WindowTokens.card,
                    borderRadius: Shape.round(6),
                    border: Border.all(color: WindowTokens.line),
                    boxShadow: WindowTokens.lift,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Container(
                        height: Shape.z(24),
                        padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
                        alignment: Alignment.centerLeft,
                        decoration: BoxDecoration(
                          color: WindowTokens.well,
                          borderRadius: Shape.round(4),
                          border: Border.all(color: WindowTokens.line),
                        ),
                        child: TypedField(
                          text: _query,
                          placeholder: 'Filter ${all.length} tags…',
                          style: TextStyles.micro(Grey.g95),
                          cursor: WindowTokens.accent,
                          take: true,
                          escapes: true,
                          onPick: (v) => setPop(() => _query = v.text),
                          onDone: (v) {
                            if (v == null) {
                              _moreMenu.close();
                            } else if (shown.isNotEmpty) {
                              widget.onPick(shown.first.$1);
                              _moreMenu.close();
                            }
                          },
                        ),
                      ),
                      SizedBox(height: Shape.s(4)),
                      Expanded(
                        child: ListView.builder(
                          itemCount: shown.length,
                          itemExtent: Shape.z(24),
                          itemBuilder: (_, i) {
                            final (name, n) = shown[i];
                            final on = name == widget.active;
                            return Pressable(
                              onTap: () {
                                widget.onPick(name);
                                _query = '';
                                _moreMenu.close();
                              },
                              builder: (_, hot) => Container(
                                padding: EdgeInsets.symmetric(
                                  horizontal: Shape.s(6),
                                ),
                                decoration: BoxDecoration(
                                  color: on
                                      ? WindowTokens.accent
                                      : (hot ? WindowTokens.raised : null),
                                  borderRadius: Shape.round(4),
                                ),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style:
                                            TextStyles.micro(
                                              on
                                                  ? WindowTokens.onAccent
                                                  : Grey.g91,
                                            ).copyWith(
                                              fontWeight: on
                                                  ? FontWeight.w700
                                                  : FontWeight.w500,
                                            ),
                                      ),
                                    ),
                                    if (n != null)
                                      Text(
                                        '$n',
                                        style: TextStyles.value(
                                          on ? WindowTokens.onAccent : Grey.g56,
                                        ).copyWith(fontSize: TextStyles.px(10)),
                                      ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
            builder: (_, st, _) => Container(
              height: Shape.z(20),
              padding: EdgeInsets.symmetric(horizontal: Shape.s(7)),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: st.isOpen || st.isHovered
                    ? WindowTokens.raised
                    : WindowTokens.well,
                borderRadius: Shape.round(WindowTokens.radius),
                border: Border.all(color: WindowTokens.line),
              ),
              child: Text(
                '+$overflowCount',
                style: TextStyles.micro(
                  st.isOpen || st.isHovered ? Grey.g95 : Grey.g76,
                ).copyWith(fontWeight: FontWeight.w600),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
