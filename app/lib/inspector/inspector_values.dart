// The values the panel's cards edit (InspectorValues). The caller supplies them; this file holds none of its own.
import 'package:flutter/foundation.dart'
    show ChangeNotifier, ValueListenable, ValueNotifier;

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/controls/parameter_grid.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/field_selection.dart';
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_state.dart';

/// The values of the selected layer as the inspector edits them: numbers, strings and switches.
/// Keys are `v_` plus the value name as its card declares it ([CardDeclaration]).
/// InspectorValues keeps no values of its own; a card's default comes from its declaration.
class InspectorValues extends ChangeNotifier {
  InspectorValues(this.kind, {this.cards = const []}) {
    for (final f in cards) {
      for (final p in f.params) {
        // Start from the declaration's default until the caller supplies the value.
        paramDefaults(p)
            .forEach((id, x) => numbers[id] = numberDefaults[id] = x);
        if (p.look == ParameterLook.color &&
            p.unit != 'words' &&
            p.unit != 'file' &&
            p.unit != 'numbers') {
          strings.putIfAbsent(InspectorKey.value(p.id), () => p.defaultColor);
        }
      }
    }
  }

  final LayerKind? kind;

  /// The numbers shown, by value id.
  final Map<String, double> numbers = {};

  /// The declared default of each number, by value id.
  final Map<String, double> numberDefaults = {};
  final Map<String, KeyframeState> keys = {};

  /// The words and choices, by value id.
  final Map<String, String> strings = {};

  /// The switches, by value id.
  final Map<String, bool> flags = {};

  /// The cards these values were made for. Each card's params are fields keyed `v_` plus the value name.
  /// They stay as they were when the values were made, while [layer] follows the caller.
  final List<CardDeclaration> cards;

  /// The layer as the caller describes it now: its name, the caller's word for its kind, and which cards move, are off or could be added.
  late InspectedLayer layer = InspectedLayer(kind: kind, cards: cards);

  /// What the buttons and menus on the cards do, as the caller gives them now. Read them when they are used, not before.
  CardActions actions = const CardActions();
  bool animateAll = false;

  bool _disposed = false;

  /// True after [dispose] has run so late async callbacks never touch disposed notifiers.
  bool get isDisposed => _disposed;

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final w in _watched.values) {
      w.dispose();
    }
    super.dispose();
  }

  /// The selected layer's name, or '' when the caller does not know it.
  String get name => layer.title ?? '';

  double? get(String id) => numbers[id];

  final Set<String> _forcedNumbers = {};
  final Set<String> _forcedStrings = {};

  /// True when a Mixed numeric field was explicitly edited (even to the lead's value).
  bool isForcedNumber(String id) => _forcedNumbers.contains(id);

  /// True when a Mixed string field was explicitly edited (even to the lead's value).
  bool isForcedString(String id) => _forcedStrings.contains(id);

  /// Clears explicit Mixed-edit markers after [InspectorSync] settles them.
  void clearForced({bool numbers = false, bool strings = false}) {
    if (numbers) _forcedNumbers.clear();
    if (strings) _forcedStrings.clear();
  }

  /// A typed, dragged or reset value: notifies both the field's watcher (when changed) and listeners.
  void set(String id, double x) {
    final changed = numbers[id] != x;
    numbers[id] = x;
    if (layer.mixed.contains(id)) _forcedNumbers.add(id);
    if (changed) _watched[id]?.value++;
    notifyListeners();
  }

  void delta(String id, double dx) {
    final next = (numbers[id] ?? 0) + dx;
    final changed = numbers[id] != next;
    numbers[id] = next;
    if (changed) _watched[id]?.value++;
    notifyListeners();
  }

  Map<String, double>? _gesture;
  Map<String, String>? _gestureStrings;

  /// Whether a drag is in progress, between [beginGesture] and [endGesture]. The values shown are not final yet.
  bool get inGesture => _gesture != null;

  /// Starting value of [id] when the current drag began, or null outside a gesture.
  double? gestureStart(String id) => _gesture?[id];

  void beginGesture() {
    if (_gesture != null) return;
    _gesture = Map.of(numbers);
    _gestureStrings = Map.of(strings);
  }

  void endGesture() {
    final before = _gesture;
    _gesture = null;
    _gestureStrings = null;
    // The drag ended. Listeners are notified, but the inspector does not rebuild: the field being dragged already shows its value.
    // Only the rows of changed values are notified, and the caller then reads the document back.
    ending = true;
    notifyListeners();
    ending = false;
    for (final e in numbers.entries) {
      if (before?[e.key] != e.value) _watched[e.key]?.value++;
    }
  }

  /// Restores all values captured at [beginGesture] and ends the drag without committing.
  void cancelGesture() {
    final before = _gesture;
    final beforeStr = _gestureStrings;
    if (before == null) return;
    _gesture = null;
    _gestureStrings = null;
    _forcedNumbers.clear();
    _forcedStrings.clear();
    final touched = <String>{};
    for (final k in numbers.keys.toList()) {
      if (!before.containsKey(k)) {
        numbers.remove(k);
        touched.add(k);
      }
    }
    for (final e in before.entries) {
      if (numbers[e.key] != e.value) {
        numbers[e.key] = e.value;
        touched.add(e.key);
      }
    }
    if (beforeStr != null) {
      for (final k in strings.keys.toList()) {
        if (!beforeStr.containsKey(k)) {
          strings.remove(k);
          touched.add(k);
        }
      }
      for (final e in beforeStr.entries) {
        if (strings[e.key] != e.value) {
          strings[e.key] = e.value;
          touched.add(e.key);
        }
      }
    }
    ending = true;
    notifyListeners();
    ending = false;
    for (final k in touched) {
      _watched[k]?.value++;
    }
  }

  /// True while the end of a drag is being notified (see [endGesture]).
  bool ending = false;

  /// Shows the caller's values at a new time without treating them as an edit: no key and no undo step.
  /// Only the fields whose value or key mark changed are notified, since each watches its own; the inspector does not rebuild.
  /// Returns true when a changed value has no watching field, such as a choice or a switch, so the caller must rebuild the panel.
  bool showAt(Map<String, double> values, Map<String, KeyframeState> marks) {
    if (_disposed) return false;
    var unwatched = false;
    for (final e in values.entries) {
      if (numbers[e.key] == e.value) continue;
      numbers[e.key] = e.value;
      final w = _watched[e.key];
      if (w == null) {
        unwatched = true;
      } else {
        w.value++;
      }
    }
    for (final e in marks.entries) {
      if (keys[e.key] == e.value) continue;
      keys[e.key] = e.value;
      _watched[InspectorKey.keyed(e.key)]?.value++;
    }
    return unwatched;
  }

  /// One notifier per value id, or `key:` plus the property name for a key mark. [showAt] and [setKey] bump them.
  final _watched = <String, ValueNotifier<int>>{};
  ValueListenable<int> watch(String id) =>
      _watched.putIfAbsent(id, () => ValueNotifier(0));

  /// Sets [xs] and tells the fields that show them, so a field follows a value moved from elsewhere (the Transform
  /// preview, the other picked fields) while the drag goes on.
  void setMany(Map<String, double> xs) {
    for (final e in xs.entries) {
      if (layer.mixed.contains(e.key)) _forcedNumbers.add(e.key);
      if (numbers[e.key] == e.value) continue;
      numbers[e.key] = e.value;
      _watched[e.key]?.value++;
    }
    notifyListeners();
  }

  /// Reset writes the default value. On an animated row it also writes a key at the playhead (so the arrow drops: value == default).
  void resetIds(Iterable<String> ids) {
    if (_disposed) return;
    for (final i in ids) {
      final dv = numberDefaults[i] ?? 0;
      final changed = numbers[i] != dv;
      numbers[i] = dv;
      if (layer.mixed.contains(i)) _forcedNumbers.add(i);
      if (changed) _watched[i]?.value++;
      final p = propOf(i);
      if (animateAll || (keys[p] ?? KeyframeState.off) != KeyframeState.off) {
        final keyChanged = keys[p] != KeyframeState.at;
        keys[p] = KeyframeState.at;
        if (keyChanged) _watched[InspectorKey.keyed(p)]?.value++;
      }
    }
    notifyListeners();
  }

  void setKey(String prop, KeyframeState s) {
    keys[prop] = s;
    // Notify the field that draws this key mark.
    _watched[InspectorKey.keyed(prop)]?.value++;
    // Keep linked scale axes synchronized while Constrain Proportions (transform.link) is active.
    final scaleX = InspectorKey.value('scale_x');
    final scaleY = InspectorKey.value('scale_y');
    final scaleZ = InspectorKey.value('scale_z');
    final linkZ = layer.pickedCount <= 1 && (numberDefaults[scaleZ] ?? 0) > 0;
    final linkedAxes = linkZ ? [scaleX, scaleY, scaleZ] : [scaleX, scaleY];
    if ((flags['transform.link'] ?? true) && linkedAxes.contains(prop)) {
      for (final twin in linkedAxes) {
        if (twin != prop && numbers.containsKey(twin) && keys[twin] != s) {
          keys[twin] = s;
          _watched[InspectorKey.keyed(twin)]?.value++;
        }
      }
    }
    notifyListeners();
  }

  /// Bumps the per-key watcher for [id] if any widget is listening to it.
  void notifyWatched(String id) {
    _watched[id]?.value++;
  }

  void str(String id, String x) {
    final changed = strings[id] != x;
    strings[id] = x;
    if (layer.mixed.contains(id)) _forcedStrings.add(id);
    if (changed) _watched[id]?.value++;
    notifyListeners();
  }

  void flag(String id, bool x) {
    final changed = flags[id] != x;
    flags[id] = x;
    if (changed) _watched[id]?.value++;
    notifyListeners();
  }

  /// Updates several flags in one notification (e.g. Fold all / Expand).
  void setFlags(Map<String, bool> next) {
    if (next.isEmpty) return;
    for (final e in next.entries) {
      if (flags[e.key] != e.value) {
        flags[e.key] = e.value;
        _watched[e.key]?.value++;
      }
    }
    notifyListeners();
  }

  void poke() => notifyListeners();

  /// The fields selected together, so that an edit of one changes them all. A change of it notifies this object's listeners.
  late final FieldSelection fields = FieldSelection(
    rows: () => [
      for (final f in cards)
        [for (final p in f.params) ...paramDefaults(p).keys],
    ],
    onChanged: notifyListeners,
  );
}
