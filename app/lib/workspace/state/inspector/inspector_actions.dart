// What the inspector asks of the engine when the user acts on a card or a keyframe mark: moving, removing, saving and
// copying effects, keyframe marks, and the names and texts the engine keeps for them. Each change is one undo step.
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/bridge/motolii_shelves.dart';
import 'package:motolii/bridge/motolii_watch.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/inspector/inspector_protocol.dart' show InspectorKey;
import 'package:motolii/inspector/inspector_state.dart'
    show KeyframeState, propOf;
import 'package:motolii/storage/io/disk.dart' show existsFile;
import 'package:motolii/workspace/state/inspector/inspector_reads.dart';
import 'package:motolii/workspace/state/inspector/inspector_selection.dart';
import 'package:motolii/workspace/state/layer.dart' show Layer;
import 'package:motolii/workspace/state/workspace_controller.dart';

/// The titles of the effect cards of layer [t], in effect order.
List<String> effectTitles(WorkspaceController ws, int t) =>
    ws.inside?.fxTitles(t) ?? const [];

/// The titles of the cards layer [t] can have but is not showing (the More shelf).
List<String> moreCardTitles(WorkspaceController ws, int t) =>
    ws.inside?.moreCards(t) ?? const [];

/// The effects of layer [t] that are switched off.
List<String> effectsOff(WorkspaceController ws, int t) => [
  for (final e in (ws.inside?.word(t, 'fx_off') ?? '').split(';'))
    if (e.isNotEmpty) e,
];

/// What an effect does, in its maker's words. Empty if none.
String aboutEffect(WorkspaceController ws, String title) =>
    ws.inside?.about(title) ?? '';

/// Evaluates a number typed into a number field (see Motolii.workOut), or null when it is not a valid expression.
double? workOutSum(WorkspaceController ws, String sum) =>
    ws.inside?.workOut(sum);

/// The SVG path of layer [t]'s outline, for the Paths preview (see Motolii.shapeSvg).
String shapeSvgOf(WorkspaceController ws, int t) =>
    ws.inside?.shapeSvg(t) ?? '';

/// OpenType features, variable-font axes, and color-font info of [path] (see Motolii.fontMeta).
String fontMetaOf(WorkspaceController ws, String path) =>
    path.isEmpty ? '' : (ws.inside?.fontMeta(path) ?? '');

/// OpenType GSUB alternate glyphs for [words] in [path] (see Motolii.fontAlternates).
String fontAlternatesOf(WorkspaceController ws, String path, String words) =>
    path.isEmpty || words.isEmpty
    ? ''
    : (ws.inside?.fontAlternates(path, words) ?? '');

/// Paginated font glyphs of [path] (see Motolii.fontGlyphs).
String fontGlyphsOf(
  WorkspaceController ws,
  String path, {
  int offset = 0,
  int limit = 64,
  bool unencodedOnly = false,
}) => path.isEmpty
    ? ''
    : (ws.inside?.fontGlyphs(
            path,
            offset: offset,
            limit: limit,
            unencodedOnly: unencodedOnly,
          ) ??
          '');

/// Unicode character classes present in [words] (see Motolii.textClasses).
String textClassesOf(WorkspaceController ws, String words) =>
    words.isEmpty ? '' : (ws.inside?.textClasses(words) ?? '');

/// Moves the effect card [title] of layer [t] by [by] places in its stack, as one undo step.
void moveEffect(WorkspaceController ws, int t, String title, int by) {
  final m = ws.inside;
  if (m == null) return;
  ws.after(m.later('fx_move', layer: t, word: title, number: by.toDouble()));
}

/// Puts the More card [title] of layer [t] on, and rebuilds the inspector.
void askMoreCard(WorkspaceController ws, int t, String title) {
  final m = ws.inside;
  if (m == null) return;
  m.asked.putIfAbsent(t, () => {}).add(title);
  ws.reread();
}

/// True when [title] was explicitly added via the More menu on layer [t].
bool isMoreCardAsked(WorkspaceController ws, int t, String title) =>
    ws.inside?.asked[t]?.contains(title) ?? false;

/// Hides an optional More card [title] on layer [t] (resetting its values if provided).
void hideMoreCard(
  WorkspaceController ws,
  int t,
  String title,
  List<String> names,
) {
  final m = ws.inside;
  if (m == null) return;
  m.asked[t]?.remove(title);
  if (names.isNotEmpty) {
    resetCardValues(ws, t, names);
  }
  ws.reread();
}

/// Removes the card [title] of layer [t], whose parameters are [names]. A Stroke card's ids name the stroke they belong to,
/// which the bin takes out; a Script card's script is cleared.
void removeCard(
  WorkspaceController ws,
  int t,
  String title,
  List<String> names,
) {
  final m = ws.inside;
  if (m == null) return;
  // A Stroke card's parameter ids read as "<6-hex>:stroke" and
  // "<6-hex>:stroke_width"; the id in front of the colon is the
  // instance's handle. The bin takes that one slot out.
  if (title == 'Stroke' && names.isNotEmpty) {
    final head = names.first.split(':');
    if (head.length == 2 && head[0].length == 6) {
      ws.after(
        m.later('stroke_out', layer: t, word: head[0]),
        (_, _) => ws.reread(),
      );
      return;
    }
  }
  ws.after(
    title == 'Script'
        ? m.sayLater(t, 'script', '')
        : m.later('fx_out', layer: t, word: title),
    (_, _) => ws.reread(),
  );
}

/// Adds a stroke to layer [t] (a text, a shape or an image).
void addStroke(WorkspaceController ws, int t) {
  final m = ws.inside;
  if (m == null) return;
  ws.after(m.later('stroke_add', layer: t), (_, _) => ws.reread());
}

/// Switches the effect card [title] of layer [t] on or off, which the document keeps as bypass.
void toggleEffect(WorkspaceController ws, int t, String title) {
  final m = ws.inside;
  if (m == null) return;
  ws.after(m.later('fx_visible', layer: t, word: title), (_, _) => ws.reread());
}

/// Puts the effect [title] of layer [t] on again after itself, with its values.
void duplicateEffect(WorkspaceController ws, int t, String title) {
  final m = ws.inside;
  if (m == null) return;
  ws.after(
    m.later('fx_duplicate', layer: t, word: title),
    (done, why) => done ? ws.reread() : ws.notice = why,
  );
}

/// Keeps the values and keys of card [title] of layer [t], whose parameters are [names], as a look on the Effects shelf.
void keepCardPreset(
  WorkspaceController ws,
  int t,
  String title,
  List<String> names,
) {
  final m = ws.inside;
  if (m == null) return;
  ws.after(
    m.later('keep_preset', layer: t, name: names.join(' '), word: title),
    (done, why) {
      // (that effect's values and keys a look on the Effects shelf, by its name and a number the inside gives it)
      m.forgetFolders();
      ws.notice = done ? 'Preset kept: $title' : 'Not kept: $why';
      ws.reread();
    },
  );
}

/// Sets the values of [names] back to their defaults on [t] (or all unlocked
/// layers in [ws.many] as one undo step during multi-selection).
void resetCardValues(WorkspaceController ws, int t, List<String> names) {
  final m = ws.inside;
  if (m == null || names.isEmpty) return;
  final targets = activeUnlockedTargets(ws, t);
  if (targets.isEmpty) return;
  if (targets.length == 1) {
    ws.after(
      m.later('reset', layer: targets.first, word: names.join(' ')),
      (_, _) => ws.reread(),
    );
    return;
  }
  m.beginUndoGroup();
  for (final target in targets) {
    final known = {
      for (final (_, cardNames) in layerCardsOf(ws, target)) ...cardNames,
    };
    final valid = known.isEmpty
        ? names
        : [
            for (final n in names)
              if (known.contains(n)) n,
          ];
    if (valid.isNotEmpty) {
      m.later('reset', layer: target, word: valid.join(' '));
    }
  }
  ws.after(m.endUndoGroup(), (_, _) => ws.reread());
}

/// Collects every layer in [ids] and any ancestor group carrying the flag matched by [hasFlag].
Set<int> flagClearTargets(
  Iterable<int> ids,
  Map<int, Layer> byId, {
  required bool Function(Layer layer) hasFlag,
}) {
  final targets = <int>{};
  for (final id in ids) {
    final layer = byId[id];
    if (layer == null) continue;
    if (hasFlag(layer)) targets.add(layer.id);
    for (final ancestor in layer.ancestors(byId)) {
      if (hasFlag(ancestor)) targets.add(ancestor.id);
    }
  }
  return targets;
}

/// Unlocks every locked layer (and any locking ancestor group) across [ids] as one undo step.
void unlockLayers(WorkspaceController ws, Iterable<int> ids) {
  final m = ws.inside;
  if (m == null) return;
  final targets = flagClearTargets(
    ids,
    ws.project.byId,
    hasFlag: (l) => l.locked,
  );
  if (targets.isEmpty) return;
  if (targets.length == 1) {
    ws.after(m.setLater(targets.first, 'lock', 0));
    return;
  }
  m.beginUndoGroup();
  for (final id in targets) {
    m.setLater(id, 'lock', 0);
  }
  ws.after(m.endUndoGroup());
}

/// Makes every hidden layer (and any hiding ancestor group) across [ids] visible as one undo step.
void showLayers(WorkspaceController ws, Iterable<int> ids) {
  final m = ws.inside;
  if (m == null) return;
  final targets = flagClearTargets(
    ids,
    ws.project.byId,
    hasFlag: (l) => l.hidden,
  );
  if (targets.isEmpty) return;
  if (targets.length == 1) {
    ws.after(m.setLater(targets.first, 'visible', 1));
    return;
  }
  m.beginUndoGroup();
  for (final id in targets) {
    m.setLater(id, 'visible', 1);
  }
  ws.after(m.endUndoGroup());
}

/// Copies the values of the cards [names] of layer [t] to the clipboard file [file]. Returns the ticket.
int copyCardValues(
  WorkspaceController ws,
  int t,
  List<String> names,
  String file,
) =>
    ws.inside?.later(
      'copy_style',
      layer: t,
      name: names.join(' '),
      word: file,
    ) ??
    0;

/// Pastes the card values in the clipboard file [file] onto layer [t], when that file is there.
void pasteCardValues(WorkspaceController ws, int t, String file) {
  final m = ws.inside;
  if (m == null || !existsFile(file)) return;
  ws.after(m.later('paste_style', layer: t, word: file), (_, _) => ws.reread());
}

/// Puts down a value the user has dragged, unchanged, without waiting for the engine.
void putDownValue(WorkspaceController ws) {
  ws.live.cancel();
  ws.live.scrubbing.value = false;
}

/// Applies a keyframe mark chosen in the inspector: a keyframe at the playhead, that keyframe removed, or no keyframes at all.
/// When [singleTarget] is true (e.g. editing a pinned foreign Group card), only [id] is keyed instead of fanning out to multi-selection.
void applyKeyframeMark(
  WorkspaceController ws,
  int? id,
  String prop,
  KeyframeState mark, {
  bool singleTarget = false,
}) {
  final m = ws.inside;
  if (m == null) return;
  final t = id ?? 0;
  if (ws.playing) ws.playing = false;
  final at = ws.frame / ws.composition.frameRate;
  final targets = singleTarget
      ? [t]
      : () {
          final scope = activeInspectorScope(ws, t);
          return scope.targets.isNotEmpty ? scope.targets : [t];
        }();
  // Only values each layer has are keyed. A flat layer has no scale_z, and asking for a key on it was refused,
  // which rolled back the whole undo step including the number just released.
  m.beginUndoGroup();
  for (final target in targets) {
    final has = m.values(target).toSet();
    final matched = <String>[
      for (final MapEntry(:key, :value) in keyableValuesOf(ws, target).entries)
        if ((key == prop || propOf(key) == prop) &&
            (has.contains(value) || m.isMoving(target, value)))
          value,
    ];
    if (matched.isEmpty) {
      final raw = InspectorKey.stripValue(prop);
      if (raw != null &&
          (m.isMoving(target, raw) ||
              raw.endsWith('_mod_amount') ||
              raw.endsWith('_mod_min') ||
              raw.endsWith('_mod_phase'))) {
        matched.add(raw);
      }
    }
    for (final n in matched) {
      m.later(
        switch (mark) {
          KeyframeState.at => 'key_here',
          KeyframeState.anim => 'unkey',
          KeyframeState.off => 'stay',
        },
        layer: target,
        name: n,
        number: at,
      );
    }
  }
  ws.after(m.endUndoGroup(), (done, why) {
    if (!done && why.isNotEmpty) {
      ws.notice = 'Not taken: ${why.split(':').first}';
    }
  });
}
