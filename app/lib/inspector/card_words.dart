import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/widgets/overlays/more_menu.dart';

/// Overflow ⋮ menu in the head of a layer's built-in card, matching effect cards so headers stay calm.
class CardWords extends StatelessWidget {
  const CardWords(this.name, this.ids, {super.key, this.more = const []});
  final String name;
  final List<String> ids;

  /// Extra items listed under the card's ⋮ menu.
  final List<(String, String, VoidCallback)> more;
  @override
  Widget build(BuildContext context) {
    final doc = InspectorScope.of(context).doc;
    final items = <(String, String, VoidCallback)>[
      ...more,
      if (doc.actions.onCardReset case final reset?)
        ('reset', 'Reset to Defaults', () => reset(ids)),
      if (doc.actions.onCardCopy case final copy?)
        ('copy', 'Copy', () => copy(ids)),
      if (doc.actions.onCardPaste case final paste?) ('paste', 'Paste', paste),
    ];
    if (items.isEmpty) return const SizedBox.shrink();
    return CardMore(name: name, items: items);
  }
}
