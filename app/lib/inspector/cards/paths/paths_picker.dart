// The "+ Operator" button and grouped popover picker on the Paths card.
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:naked_ui/naked_ui.dart'
    show NakedPopover, OverlayAlignment, OverlayPositionConfig, OverlaySide;

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart' show WindowTokens;
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;

/// The "+ Operator" button and the grouped popover picker anchored to it.
class PathsPicker extends StatefulWidget {
  const PathsPicker({
    required this.available,
    required this.isSub,
    required this.onAdd,
    super.key,
  });

  /// Operator property IDs supported by the current layer's card.
  final Set<String> available;
  final bool Function(String id) isSub;
  final void Function(String id) onAdd;

  // Grouped path operators; fill_rule lives inside PathsPreview, and
  // Morph/Trail need another layer so they stay off the picker.
  static const _groups = [
    ('Deform', ['path_smooth', 'round', 'bloat', 'offset', 'zigzag']),
    ('Texture', ['rough', 'resample', 'voxel']),
    ('Animate', ['trim']),
  ];

  static const _labels = <String, String>{
    'path_smooth': 'Smooth',
    'round': 'Round',
    'bloat': 'Bloat',
    'offset': 'Offset',
    'zigzag': 'Zig zag',
    'rough': 'Rough',
    'resample': 'Points',
    'voxel': 'Squares',
    'trim': 'Trim',
  };

  @override
  State<PathsPicker> createState() => _PathsPickerState();
}

class _PathsPickerState extends State<PathsPicker> {
  final _menu = MenuController();

  void _add(String id) {
    _menu.close();
    widget.onAdd(id);
  }

  @override
  Widget build(BuildContext context) {
    final hasAny = PathsPicker._groups.any(
      (g) =>
          g.$2.any((id) => widget.available.contains(id) && !widget.isSub(id)),
    );
    if (!hasAny) return const SizedBox.shrink();
    return NakedPopover(
      controller: _menu,
      useRootOverlay: true,
      positioning: OverlayPositionConfig(
        side: OverlaySide.bottom,
        alignment: OverlayAlignment.start,
        sideOffset: Shape.s(4),
      ),
      popoverBuilder: (context, info) => Container(
        width: math.max(info.anchorRect.width, Shape.z(160)),
        constraints: BoxConstraints(maxHeight: info.overlaySize.height * 0.5),
        padding: EdgeInsets.all(Shape.s(4)),
        decoration: BoxDecoration(
          color: Grey.g10,
          borderRadius: Shape.round(8),
          border: Border.all(color: Grey.g20),
          boxShadow: WindowTokens.lift,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (group, ids) in PathsPicker._groups)
                ..._buildGroup(group, ids),
            ],
          ),
        ),
      ),
      builder: (_, st, _) {
        final hot = st.isHovered || st.isPressed;
        return Container(
          key: const ValueKey('paths-add-operator'),
          height: Shape.z(28),
          decoration: BoxDecoration(
            color: hot ? Grey.g15 : Grey.g13,
            borderRadius: Shape.round(6),
            border: Border.all(
              color: st.isOpen ? Grey.g38 : Grey.g20,
              strokeAlign: BorderSide.strokeAlignInside,
            ),
          ),
          alignment: Alignment.center,
          child: Text(
            '+ Operator',
            style: TextStyles.label(st.isOpen || hot ? Grey.g76 : Grey.g44),
          ),
        );
      },
    );
  }

  List<Widget> _buildGroup(String group, List<String> ids) {
    final available = [
      for (final id in ids)
        if (widget.available.contains(id) && !widget.isSub(id)) id,
    ];
    if (available.isEmpty) return [];
    return [
      Padding(
        padding: EdgeInsets.symmetric(
          horizontal: Shape.s(6),
          vertical: Shape.s(3),
        ),
        child: Text(group, style: TextStyles.label(Grey.g44)),
      ),
      for (final id in available)
        Pressable(
          key: ValueKey('paths-pick:$id'),
          onTap: () => _add(id),
          builder: (_, hot) => Container(
            height: Shape.z(26),
            padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
            decoration: BoxDecoration(
              color: hot ? Grey.g20 : Grey.g10,
              borderRadius: Shape.round(5),
            ),
            alignment: Alignment.centerLeft,
            child: Text(
              PathsPicker._labels[id] ?? id.replaceAll('_', ' '),
              style: TextStyles.name(hot ? Grey.g91 : Grey.g76),
            ),
          ),
        ),
    ];
  }
}
