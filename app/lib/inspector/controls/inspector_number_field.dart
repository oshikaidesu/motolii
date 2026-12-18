import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'package:motolii/widgets/primitives/picks.dart' show clickKeys;
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/rows/row_info.dart';
import 'package:motolii/inspector/signal_pipes.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/overlays/context_menu.dart'
    show ContextMenu, ContextMenuItem, ContextMenuState;
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;
import 'package:motolii/widgets/primitives/number_field.dart';
import 'package:motolii/widgets/primitives/number_format.dart';

/// A [NumberField] wired to the document, with a caption and an optional glyph.
class InspectorNumberField extends StatefulWidget {
  const InspectorNumberField(
    this.p, {
    super.key,
    required this.id,
    required this.caption,
    this.glyph,
    this.glyphOwnsPointer = false,
    this.glyphTall = false,
    this.compact = false,
    this.showUnitWhenCompact = false,
    this.onSet,
  });

  /// The parameter as its card declares it.
  final Parameter p;

  /// The document id of the number this field edits.
  final String id;

  /// The label shown above the value.
  final String caption;

  /// A picture of the value, drawn in the top-right corner.
  final Widget? glyph;

  /// Whether a press on [glyph] belongs to the glyph instead of starting a drag on the number.
  final bool glyphOwnsPointer;

  /// Whether the glyph spans the block's full height on the right.
  final bool glyphTall;

  /// One row high, the number alone.
  final bool compact;

  /// Keeps the parameter unit visible even in [compact] mode when width allows.
  final bool showUnitWhenCompact;

  /// Sets a new value instead of this field's id alone (for linked axes).
  final ValueChanged<double>? onSet;
  @override
  State<InspectorNumberField> createState() => InspectorNumberFieldState();
}

/// Wraps a card's fields to let values be dragged past the slider's ends.
/// Option-drag goes past for a single gesture (quasimode).
class PastRange extends InheritedWidget {
  const PastRange({
    super.key,
    required this.flag,
    this.defaultOn = false,
    required super.child,
  });

  /// The document flag that allows going past the slider's ends.
  final String flag;

  /// Default when [flag] has not been toggled explicitly (true on built-in host cards).
  final bool defaultOn;

  /// The nearest [PastRange], or null outside one.
  static PastRange? maybeOf(BuildContext c) =>
      c.getInheritedWidgetOfExactType<PastRange>();

  /// The flag of the nearest [PastRange], or null outside one.
  static String? of(BuildContext c) => maybeOf(c)?.flag;

  /// Whether the enclosing [PastRange] currently allows going past slider ends.
  static bool isOn(BuildContext c, InspectorValues doc) => switch (maybeOf(c)) {
    final r? => doc.flags[r.flag] ?? r.defaultOn,
    null => false,
  };

  @override
  bool updateShouldNotify(PastRange o) =>
      o.flag != flag || o.defaultOn != defaultOn;
}

/// Whether a drag under [c] may go past the slider's ends: the card allows it (see [PastRange]), or Option is held.
bool goingPast(BuildContext c, InspectorValues doc) =>
    PastRange.isOn(c, doc) || HardwareKeyboard.instance.isAltPressed;

// Width thresholds shared by the whole panel.
// A cell narrower than unitMinWidth drops its unit. A cell narrower than decimalsMinWidth drops decimals, but never rounds to a false 0.
const unitMinWidth = 72.0, decimalsMinWidth = 60.0;

/// The document side of a number field: read/write, range, multi-select, keyframe mark, right-click menu.
class InspectorNumberFieldState extends State<InspectorNumberField> {
  final _menu = GlobalKey<ContextMenuState>();
  bool _fieldHovered = false;

  InspectorScope get _x => InspectorScope.read(context);
  Parameter get _p => widget.p;

  // Angles past 360° are shown as full turns: 1x 30°.
  bool get _turns => _p.look == ParameterLook.angle;

  // Rebuilds only this field when its value changes, not the whole Inspector.
  ValueListenable<int>? _watch;
  void _retold() {
    if (mounted) setState(() {});
  }

  void _syncWatches() {
    final doc = _x.doc;
    // The key watcher makes the keyframe mark follow the document immediately instead of one step behind.
    final w = doc.watch(widget.id),
        k = doc.watch(InspectorKey.keyed(widget.id));
    if (w != _watch) {
      _watch?.removeListener(_retold);
      _watch = w..addListener(_retold);
    }
    if (k != _keyWatch) {
      _keyWatch?.removeListener(_retold);
      _keyWatch = k..addListener(_retold);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncWatches();
  }

  @override
  void didUpdateWidget(InspectorNumberField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id) _syncWatches();
  }

  String? get _propName {
    final name = InspectorKey.stripValue(widget.id);
    if (name == null || name.isEmpty) return null;
    return name;
  }

  ValueListenable<int>? _keyWatch;

  @override
  void dispose() {
    _watch?.removeListener(_retold);
    _keyWatch?.removeListener(_retold);
    super.dispose();
  }

  // Whether the card allows values past the slider's ends. See [PastRange].
  bool get _pastCard => PastRange.isOn(context, _x.doc);

  bool get _going => goingPast(context, _x.doc);

  Parameter? _paramFor(InspectorValues doc, String fieldId) {
    if (fieldId == widget.id) return _p;
    var name = InspectorKey.stripValue(fieldId);
    if (name == null) return null;
    if (name.endsWith('.x') || name.endsWith('.y')) {
      name = name.substring(0, name.length - 2);
    }
    for (final card in doc.cards) {
      for (final p in card.params) {
        if (p.id == name) return p;
      }
    }
    return null;
  }

  // With several fields selected, typing sets them all to the value, while a drag or nudge moves them all by the same amount.
  void _apply(double v, {bool same = false}) {
    final c = _p.typed(v);
    final doc = _x.doc;
    if (doc.fields.isPicked(widget.id)) {
      final d = c - (doc.get(widget.id) ?? c);
      doc.setMany({
        for (final id in doc.fields.picked)
          id: () {
            final raw = id == widget.id || same ? c : (doc.get(id) ?? 0) + d;
            final p = _paramFor(doc, id);
            return p == null ? raw : p.typed(raw);
          }(),
      });
      return;
    }
    if (widget.onSet case final set?) return set(c);
    _x.doc.set(widget.id, c);
  }

  // The right-click menu: the keyframe actions match the mark. The rest of the row's menu is on the row's own label.
  List<(String, String, VoidCallback)> _menuItems() {
    final doc = _x.doc, id = widget.id, ks = doc.keys[id] ?? _keys;
    return [
      ('reset', 'Reset', _reset),
      ('randomize', 'Randomize Value', _randomize),
      (
        'copy',
        'Copy',
        () {
          if (doc.get(id) case final v?) {
            Clipboard.setData(ClipboardData(text: formatNumber(v, _p.dec)));
          }
        },
      ),
      (
        'paste',
        'Paste',
        () async {
          final t = double.tryParse(
            (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim() ?? '',
          );
          if (t != null && mounted) _apply(t, same: true);
        },
      ),
      if (PastRange.of(context) case final f?)
        // This toggles the flag for the whole card.
        (
          'past',
          _pastCard ? 'Stop at Range Ends' : 'Go Past Range Ends',
          () => doc.flag(f, !_pastCard),
        ),
      if (ks != KeyframeState.at)
        ('key', 'Key this frame', () => doc.setKey(id, KeyframeState.at)),
      if (ks == KeyframeState.at)
        ('unkey', 'Remove key', () => doc.setKey(id, KeyframeState.anim)),
      if (ks != KeyframeState.off)
        (
          'unanimate',
          'Remove animation',
          () => doc.setKey(id, KeyframeState.off),
        ),
      if (_isPickableProp)
        (
          'signal',
          'Connect Signal…',
          () => _openSignalMenu(Offset(Shape.z(8), Shape.z(22))),
        ),
      if (_isPickableProp &&
          doc.actions.onUnexposeFromGroup != null &&
          (doc.actions.isExposedToGroup?.call(_propName!) ?? false))
        (
          'unexpose',
          'Unexpose from Group',
          () => doc.actions.onUnexposeFromGroup!(_propName!),
        )
      else if (_isPickableProp && doc.actions.onExposeToGroup != null)
        (
          'expose',
          'Expose to Group',
          () => doc.actions.onExposeToGroup!(
            _propName!,
            _p.label.isNotEmpty ? _p.label : _propName!,
          ),
        ),
    ];
  }

  int _randStep = 0;

  void _randomize() {
    final doc = _x.doc, id = widget.id;
    final targets = doc.fields.isPicked(id) ? doc.fields.picked.toList() : [id];
    _randStep++;
    final baseSeed = DateTime.now().microsecondsSinceEpoch ^ (_randStep * 7919);
    if (targets.length > 1) {
      doc.setMany({
        for (var i = 0; i < targets.length; i++)
          targets[i]: randomizedParameterValue(
            _paramFor(doc, targets[i]) ?? _p,
            doc.get(targets[i]),
            baseSeed + i * 104729,
          ),
      });
      return;
    }
    final next = randomizedParameterValue(_p, doc.get(id), baseSeed);
    if (widget.onSet case final set?) {
      set(next);
    } else {
      doc.set(id, next);
    }
  }

  void _reset() {
    final doc = _x.doc, id = widget.id;
    final targets = doc.fields.isPicked(id) ? doc.fields.picked.toList() : [id];
    final cardIds = <String>[];
    final docIds = <String>[];
    for (final t in targets) {
      if (InspectorKey.stripValue(t) case final prop?
          when doc.actions.onCardReset != null) {
        cardIds.add(prop);
      } else {
        docIds.add(t);
      }
    }
    if (cardIds.isNotEmpty) {
      // Use the card's own Reset, which restores the effect's real default.
      doc.actions.onCardReset!(cardIds);
    }
    if (docIds.isNotEmpty) {
      doc.resetIds(docIds);
    }
  }

  bool _inGlyph(Offset p, double w) =>
      widget.glyph != null &&
      widget.glyphOwnsPointer &&
      p.dx > w - InspectorSkin.glyph - InspectorSkin.tilePad &&
      (widget.glyphTall || p.dy < InspectorSkin.glyph + InspectorSkin.tilePad);

  bool _inSignalDot(Offset p) =>
      _isPickableProp &&
      p.dx <= Shape.z(10) &&
      p.dy <= Shape.z(widget.compact ? 24 : 18);

  bool _ownsPointer(Offset p, double w) => _inGlyph(p, w) || _inSignalDot(p);

  List<SignalLine> _signalLines(InspectorValues doc, String prop) => [
    for (final line in parseSignalLines(
      doc.strings[InspectorKey.value('signals')] ?? '',
    ))
      if (line.pipe?.prop == prop) line,
  ];

  void _commitSignals(InspectorValues doc, String next) {
    doc.actions.onPreviewSignals?.call(null);
    doc.str(InspectorKey.value('signals'), next);
  }

  void _quickConnectLastSignal(InspectorValues doc, String prop) {
    final layers = doc.actions.layerChoices?.call() ?? const [];
    final raw = doc.strings[InspectorKey.value('signals')] ?? '';
    final last = SignalPipeMemory.last;
    final (unitScale, unitOffset) =
        doc.actions.unitReadingOf?.call(prop) ?? (1.0, 0.0);
    final SignalPipe pipe;
    final String label;
    if (last != null) {
      final (lo, hi) = defaultSignalRange(
        min: _p.min,
        max: _p.max,
        current: doc.get(widget.id),
        op: last.op,
        unitScale: unitScale,
        unitOffset: unitOffset,
      );
      pipe = buildSignalPipe(
        prop,
        op: last.op,
        lo: lo,
        hi: hi,
        source: last.source,
        args: last.args,
      );
      label = last.label;
    } else {
      final first = signalPresetsFor(
        min: _p.min,
        max: _p.max,
        current: doc.get(widget.id),
        layers: layers,
        unitScale: unitScale,
        unitOffset: unitOffset,
      ).first;
      pipe = pipeFromPreset(prop, first);
      label = first.label;
    }
    SignalPipeMemory.remember(label, pipe);
    _commitSignals(doc, appendSignalPipe(raw, pipe));
  }

  void _openSignalMenu(Offset at) {
    final prop = _propName;
    if (prop == null) return;
    final doc = _x.doc;
    final raw = doc.strings[InspectorKey.value('signals')] ?? '';
    final lines = _signalLines(doc, prop);
    final layers = doc.actions.layerChoices?.call() ?? const [];
    final layerNames = {for (final l in layers) l.id: l.name};
    final existingIds = layerNames.keys.toSet();
    final preview = doc.actions.onPreviewSignals;

    ContextMenuItem previewItem(
      String id,
      String label,
      String candidate,
      VoidCallback commit, {
      String keys = '',
    }) => ContextMenuItem(
      label,
      commit,
      id: id,
      keys: keys,
      onHover: preview == null ? null : (on) => preview(on ? candidate : null),
    );

    final items = <ContextMenuItem>[];
    for (final line in lines) {
      final pipe = line.pipe!;
      final src = pipe.shortSource(layerNames);
      final broken = pipe.isBroken(existingIds);
      if (broken && layers.isNotEmpty) {
        final brokenId = pipe.refLayerId!;
        for (final other in layers.take(3)) {
          final repaired = repairSignalLayerRef(raw, brokenId, other.id);
          items.add(
            previewItem(
              'sig-fix-${line.index}-${other.id}',
              'Fix missing ref → ${other.name}',
              repaired,
              () => _commitSignals(doc, repaired),
            ),
          );
        }
      }
      final toggled = updateSignalLine(
        raw,
        line.index,
        pipe.copyWith(muted: !pipe.muted),
      );
      items.add(
        previewItem(
          'sig-mute-${line.index}',
          '${pipe.muted ? 'Unmute' : 'Mute'} ${pipe.op} $src',
          toggled,
          () => _commitSignals(doc, toggled),
          keys: '${pipe.formatNumber(pipe.lo)}..${pipe.formatNumber(pipe.hi)}',
        ),
      );
      if (pipe.isNumeric) {
        final nextOp = nextSignalOp(pipe.op);
        final cycled = updateSignalLine(
          raw,
          line.index,
          pipe.copyWith(op: nextOp),
        );
        items.add(
          previewItem(
            'sig-op-${line.index}',
            'Mode: ${pipe.op} → $nextOp ($src)',
            cycled,
            () => _commitSignals(doc, cycled),
          ),
        );
      }
      final removed = updateSignalLine(raw, line.index, null);
      items.add(
        previewItem(
          'sig-del-${line.index}',
          'Remove $src',
          removed,
          () => _commitSignals(doc, removed),
        ),
      );
    }

    if (lines.isNotEmpty) items.add(const ContextMenuItem.rule());

    final (unitScale, unitOffset) =
        doc.actions.unitReadingOf?.call(prop) ?? (1.0, 0.0);
    final last = SignalPipeMemory.last;
    if (last != null) {
      final (lo, hi) = defaultSignalRange(
        min: _p.min,
        max: _p.max,
        current: doc.get(widget.id),
        op: last.op,
        unitScale: unitScale,
        unitOffset: unitOffset,
      );
      final pipe = buildSignalPipe(
        prop,
        op: last.op,
        lo: lo,
        hi: hi,
        source: last.source,
        args: last.args,
      );
      final next = appendSignalPipe(raw, pipe);
      items.add(
        previewItem('sig-last:$prop', 'Last used · ${last.label}', next, () {
          SignalPipeMemory.remember(last.label, pipe);
          _commitSignals(doc, next);
        }, keys: '⌥Click'),
      );
      items.add(const ContextMenuItem.rule());
    }

    for (final preset in signalPresetsFor(
      min: _p.min,
      max: _p.max,
      current: doc.get(widget.id),
      layers: layers,
      unitScale: unitScale,
      unitOffset: unitOffset,
    )) {
      final pipe = pipeFromPreset(prop, preset);
      final next = appendSignalPipe(raw, pipe);
      items.add(
        previewItem(
          'sig-add-${preset.id}:$prop',
          '+ ${preset.label}',
          next,
          () {
            SignalPipeMemory.remember(preset.label, pipe);
            _commitSignals(doc, next);
          },
        ),
      );
    }

    _menu.currentState?.show(at, items, onClose: () => preview?.call(null));
  }

  // Whether the keyframe mark is drawn, and its state.
  bool _marked = false;
  bool _dragging = false;
  KeyframeState _keys = KeyframeState.off;

  bool get _isPickableProp {
    final prop = _propName;
    return prop != null &&
        !prop.endsWith('_mod_amount') &&
        !prop.endsWith('_mod_min') &&
        !prop.endsWith('_mod_phase');
  }

  // True = handled here, false = handled as selection, null = leave to the field.
  bool? _press(PointerDownEvent e, double w) {
    final doc = _x.doc;
    if (doc.actions.propPickActive && _isPickableProp) {
      if (e.buttons == kPrimaryButton) {
        doc.actions.onPickProp?.call(
          _propName!,
          min: _p.min,
          max: _p.max,
          keepPicking: HardwareKeyboard.instance.isShiftPressed,
        );
      } else if (e.buttons == kSecondaryButton) {
        doc.actions.onCancelPickProp?.call();
      }
      return true;
    }
    if (e.buttons == kSecondaryButton) {
      _menu.currentState?.show(e.localPosition, [
        for (final (k, l, f) in _menuItems())
          ContextMenuItem(l, f, id: 'num-$k:${widget.id}'),
      ]);
      return true;
    }
    final inKeyZone =
        e.localPosition.dx >= w - _pad - Shape.z(14) &&
        (widget.compact || e.localPosition.dy >= _height - Shape.z(20));
    if (_marked && e.buttons == kPrimaryButton && inKeyZone) {
      // Read the document's current state, because the field may not have been rebuilt since an undo.
      final now = _x.doc.keys[widget.id] ?? _keys;
      // Pressing the mark adds a keyframe at this time or removes it.
      _x.doc.setKey(
        widget.id,
        now == KeyframeState.at ? KeyframeState.anim : KeyframeState.at,
      );
      return true;
    }
    if (e.buttons == kPrimaryButton && _inSignalDot(e.localPosition)) {
      if (HardwareKeyboard.instance.isAltPressed && _propName != null) {
        _quickConnectLastSignal(_x.doc, _propName!);
      } else {
        _openSignalMenu(Offset(Shape.z(8), Shape.z(22)));
      }
      return true;
    }
    if (_inGlyph(e.localPosition, w) || e.buttons != kPrimaryButton) {
      return true;
    }
    final k = clickKeys();
    if (k.add || k.span) {
      // Shift = span, Cmd = toggle (picks.dart).
      doc.fields.pick(widget.id, span: k.span, add: k.add);
      return false;
    }
    if (!doc.fields.isPicked(widget.id)) doc.fields.pick(widget.id);
    return null;
  }

  double get _height =>
      widget.compact ? InspectorSkin.cell : InspectorSkin.tile;
  double get _pad => widget.compact ? 7 : InspectorSkin.tilePad;

  KeyEventResult _key(KeyEvent e) {
    if (e.logicalKey == LogicalKeyboardKey.escape &&
        _x.doc.actions.propPickActive) {
      _x.doc.actions.onCancelPickProp?.call();
      return KeyEventResult.handled;
    }
    if (e.logicalKey != LogicalKeyboardKey.escape ||
        _x.doc.fields.picked.length <= 1) {
      return KeyEventResult.ignored;
    }
    _x.doc.fields.unpick();
    return KeyEventResult.handled;
  }

  // Supports plain numbers, relative operators (+=100, -=20, *=2, /=2), and expressions.
  double? _typed(String said) =>
      parseRelativeNumber(said, _x.doc.get(widget.id), _x.doc.actions.onSum);

  // Whether the value is outside the range the card vouches for, or is being dragged there. It is drawn inverted.
  bool _past(bool live) {
    final v = _x.doc.get(widget.id), min = _p.min, max = _p.max;
    return (!_turns &&
            min != null &&
            max != null &&
            v != null &&
            (v < min || v > max)) ||
        (live &&
            _going &&
            (_p.open || _p.validMin != null || _p.validMax != null));
  }

  @override
  Widget build(BuildContext context) {
    final x = InspectorScope.of(context);
    // Dim dot = animated, lit dot = keyframe at playhead, hollow = can be keyed but has none.
    final ks = _keys = x.doc.keys[widget.id] ?? RowInfo.of(context).keys;
    _marked = ks != KeyframeState.off || x.doc.keys.containsKey(widget.id);
    final curVal = x.doc.get(widget.id);
    final isModified =
        !widget.compact && curVal != null && (curVal - _p.def).abs() > 1e-4;
    final propName = _propName;
    final sigLines = propName == null
        ? const <SignalLine>[]
        : _signalLines(x.doc, propName);
    final hasActiveNumericSignal = sigLines.any(
      (l) => l.pipe != null && !l.pipe!.muted && l.pipe!.isNumeric,
    );
    final hasAnyActiveSignal = sigLines.any(
      (l) => l.pipe != null && !l.pipe!.muted,
    );
    final existingLayerIds = sigLines.isEmpty
        ? const <int>{}
        : <int>{
            for (final other in x.doc.actions.layerChoices?.call() ?? const [])
              other.id,
          };
    final hasBrokenSignal = sigLines.any(
      (l) => l.pipe?.isBroken(existingLayerIds) ?? false,
    );
    final field = ContextMenu(
      key: _menu,
      child: NumberField(
        // Strip the value prefix so the field shows the engine's name.
        name: InspectorKey.rawName(widget.id),
        value: () => _x.doc.get(widget.id),
        text: (v, w) {
          final formatted = formatNumber(
            v,
            _p.dec,
            tight: w < decimalsMinWidth,
          );
          // NumberField passes infinite room when seeding the text editor; keep editor input numeric.
          if (w.isFinite &&
              !_dragging &&
              !_x.doc.inGesture &&
              _x.doc.layer.mixed.contains(widget.id)) {
            return '~$formatted';
          }
          return formatted;
        },
        // A compact field's row names the unit once unless [showUnitWhenCompact] is set.
        unit: (v, w) =>
            w < unitMinWidth || (widget.compact && !widget.showUnitWhenCompact)
            ? ''
            : (_turns && v.abs() >= 360 && w >= 120
                  ? '° ${(v / 360).truncate()}x ${formatNumber(v.remainder(360), 0)}'
                  : _p.unit),
        keys: true,
        typeOnTap: true,
        perPx: _p.perPx,
        step: _p.dec > 0 ? _p.step * 10 : 1,
        reach: (to, from) =>
            from == null ? _p.typed(to) : _p.scrubbed(to, from, past: _going),
        parse: _typed,
        onGrab: () {
          _dragging = true;
          _x.doc.beginGesture();
        },
        onChange: _apply,
        onBy: (d) {
          final cur = _x.doc.get(widget.id);
          if (cur == null) {
            _x.doc.delta(widget.id, d);
          } else {
            _apply(_p.typed(cur + d));
          }
        },
        onType: (v) => _apply(v, same: true),
        onDrop: () {
          if (_dragging) {
            _dragging = false;
            if (mounted) setState(() {});
          }
          _x.doc.endGesture();
        },
        onCancel: () {
          if (_dragging) {
            _dragging = false;
            if (mounted) setState(() {});
          }
          _x.doc.cancelGesture();
        },
        onReset: _reset,
        onPress: _press,
        ownsPress: _ownsPointer,
        onKey: _key,
        past: _past,
        min: _p.min,
        max: _p.max,
        baseValue: hasActiveNumericSignal && propName != null
            ? () => _x.doc.actions.baseValueOf?.call(propName)
            : null,
        modColor: WindowTokens.accent,
        bipolar: _p.look == ParameterLook.bipolar,
        caption: widget.caption.isEmpty ? null : widget.caption,
        inline: widget.compact,
        glyph: widget.glyph,
        glyphTall: widget.glyphTall,
        glyphBox: InspectorSkin.glyph,
        keyDot: !_marked
            ? null
            : (ks == KeyframeState.at
                  ? InspectorSkin.keyDot
                  : (ks == KeyframeState.anim
                        ? InspectorSkin.keyDot.withValues(alpha: .5)
                        : Grey.g56)),
        keyEmpty: ks == KeyframeState.off,
        picked: x.doc.fields.isPicked(widget.id),
        height: _height,
        pad: _pad,
      ),
    );
    final revertRight = widget.glyph != null
        ? InspectorSkin.glyph + _pad
        : _pad - 3;
    final body = _wrapFieldOverlays(
      field: field,
      propName: propName,
      sigLines: sigLines,
      hasAnyActiveSignal: hasAnyActiveSignal,
      hasBrokenSignal: hasBrokenSignal,
      propPickActive: x.doc.actions.propPickActive,
      isModified: isModified,
      revertRight: revertRight,
    );

    // While Click-to-Pick is armed on a Group card, highlight linkable numeric fields cleanly.
    if (!x.doc.actions.propPickActive || !_isPickableProp) return body;
    return _PropPickFrame(
      label: propDisplayLabel(propName!, fallback: _p.label),
      child: body,
    );
  }

  Widget _wrapFieldOverlays({
    required Widget field,
    required String? propName,
    required List<SignalLine> sigLines,
    required bool hasAnyActiveSignal,
    required bool hasBrokenSignal,
    required bool propPickActive,
    required bool isModified,
    required double revertRight,
  }) {
    final showSignalDot = _isPickableProp;
    if (!isModified && !showSignalDot) return field;
    final signalVisible =
        sigLines.isNotEmpty ||
        hasBrokenSignal ||
        _fieldHovered ||
        propPickActive;
    return MouseRegion(
      onEnter: (_) => setState(() => _fieldHovered = true),
      onExit: (_) => setState(() => _fieldHovered = false),
      child: Stack(
        children: [
          field,
          if (showSignalDot && propName != null)
            Positioned(
              top: widget.compact ? Shape.s(2) : Shape.s(1),
              left: -Shape.s(2),
              child: _SignalSocketDot(
                key: ValueKey('signal-dot:${widget.id}'),
                count: sigLines.length,
                active: hasAnyActiveSignal,
                broken: hasBrokenSignal,
                visible: signalVisible,
                onTap: () {
                  if (HardwareKeyboard.instance.isAltPressed) {
                    _quickConnectLastSignal(_x.doc, propName);
                  } else {
                    _openSignalMenu(Offset(Shape.z(8), Shape.z(22)));
                  }
                },
              ),
            ),
          if (isModified)
            Positioned(
              top: 4,
              right: revertRight,
              child: _RevertDot(
                key: ValueKey('revert:${widget.id}'),
                defaultLabel: formatNumber(_p.def, _p.dec),
                onReset: _reset,
              ),
            ),
        ],
      ),
    );
  }
}

/// Hairline click-target outline shown on numeric fields while Click-to-Pick is armed.
class _PropPickFrame extends StatefulWidget {
  const _PropPickFrame({required this.label, required this.child});
  final String label;
  final Widget child;
  @override
  State<_PropPickFrame> createState() => _PropPickFrameState();
}

class _PropPickFrameState extends State<_PropPickFrame> {
  bool _hot = false;
  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: SystemMouseCursors.click,
    onEnter: (_) => setState(() => _hot = true),
    onExit: (_) => setState(() => _hot = false),
    child: DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        borderRadius: Shape.round(4),
        border: Border.all(
          color: _hot
              ? WindowTokens.accent
              : WindowTokens.accent.withValues(alpha: 0.35),
          width: _hot ? 1.5 : 1.0,
        ),
      ),
      child: widget.child,
    ),
  );
}

/// Quiet left-edge signal socket inside the 8px tile margin; never overlaps caption or right-edge marks.
class _SignalSocketDot extends StatelessWidget {
  const _SignalSocketDot({
    super.key,
    required this.count,
    required this.active,
    required this.broken,
    required this.visible,
    required this.onTap,
  });

  final int count;
  final bool active;
  final bool broken;
  final bool visible;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tip = broken
        ? 'Broken signal reference · Click to fix'
        : count == 0
        ? 'Connect signal · ⌥Click for last used'
        : active
        ? '$count active signal${count > 1 ? 's' : ''} · Click to edit'
        : '$count muted signal${count > 1 ? 's' : ''} · Click to edit';
    return AnimatedOpacity(
      opacity: visible ? 1.0 : 0.0,
      duration: Motion.durOf(context, Motion.effectsFastDur),
      curve: Motion.curveOf(context, Motion.effectsFastCurve),
      child: Pressable(
        tip: tip,
        onTap: onTap,
        builder: (_, hot) {
          final d = Shape.z(hot ? 5.0 : (count > 0 ? 4.0 : 3.5));
          final Color fill;
          final Border? border;
          if (broken) {
            fill = DarkGrey.transparent;
            border = Border.all(color: Role.warning, width: 1.3);
          } else if (active) {
            fill = WindowTokens.accent;
            border = count > 1
                ? Border.all(color: Grey.g95.withValues(alpha: .75), width: 1)
                : null;
          } else if (count > 0) {
            fill = DarkGrey.transparent;
            border = Border.all(color: hot ? Grey.g95 : Grey.g56, width: 1.1);
          } else {
            // Subtle hollow ring shown on field hover / pick mode so the entry point stays calm at rest.
            fill = DarkGrey.transparent;
            border = Border.all(
              color: hot
                  ? WindowTokens.accent
                  : Grey.g56.withValues(alpha: .48),
              width: 1.0,
            );
          }
          return SizedBox(
            width: Shape.z(14),
            height: Shape.z(20),
            child: Center(
              child: AnimatedContainer(
                duration: Motion.durOf(context, Motion.effectsDur),
                width: d,
                height: d,
                decoration: BoxDecoration(
                  color: fill,
                  border: border,
                  shape: BoxShape.circle,
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Quiet modified-value indicator in the corner of a property block; 1 click reverts to default.
class _RevertDot extends StatelessWidget {
  const _RevertDot({
    super.key,
    required this.defaultLabel,
    required this.onReset,
  });

  final String defaultLabel;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) => Pressable(
    tip: 'Modified · Click to revert ($defaultLabel)',
    onTap: onReset,
    builder: (_, hot) => SizedBox.square(
      dimension: Shape.z(12),
      child: Center(
        child: AnimatedContainer(
          duration: Motion.effectsDur,
          width: Shape.z(hot ? 6 : 4),
          height: Shape.z(hot ? 6 : 4),
          decoration: BoxDecoration(
            color: hot ? Grey.g95 : Grey.g56,
            shape: BoxShape.circle,
          ),
        ),
      ),
    ),
  );
}

/// Generates a deterministic randomized value within [p]'s natural range (or around [current] when unbounded).
double randomizedParameterValue(Parameter p, double? current, int seed) {
  final rng = math.Random(seed);
  final lo =
      p.min ??
      ((current ?? p.def) - math.max(10.0, (current ?? p.def).abs() * 0.5));
  final hi =
      p.max ??
      ((current ?? p.def) + math.max(10.0, (current ?? p.def).abs() * 0.5));
  final span = hi - lo;
  final raw = span.abs() < 1e-6 ? lo : lo + rng.nextDouble() * span;
  final factor = math.pow(10, p.dec).toDouble();
  final rounded = (raw * factor).roundToDouble() / factor;
  return p.typed(rounded);
}

final _relativeOp = RegExp(r'^([+\-*/])=\s*(.+)$');
final _shorthandMulDiv = RegExp(r'^([*/])\s*(.+)$');

/// Parses plain numbers, relative operators (`+=100`, `-=20`, `*=2`, `/=2`),
/// shorthand (`*2`, `/2`), and expressions via [onSum].
double? parseRelativeNumber(
  String said,
  double? cur,
  double? Function(String)? onSum,
) {
  final trimmed = said.trim();
  if (trimmed.isEmpty) return null;
  if (_relativeOp.firstMatch(trimmed) case final m? when cur != null) {
    final op = m.group(1)!;
    final rhsText = m.group(2)!.trim();
    final rhs = double.tryParse(rhsText) ?? onSum?.call(rhsText);
    if (rhs == null || !rhs.isFinite) return null;
    return switch (op) {
      '+' => cur + rhs,
      '-' => cur - rhs,
      '*' => cur * rhs,
      '/' => rhs == 0 ? null : cur / rhs,
      _ => null,
    };
  }
  if (_shorthandMulDiv.firstMatch(trimmed) case final m? when cur != null) {
    final op = m.group(1)!;
    final rhsText = m.group(2)!.trim();
    final rhs = double.tryParse(rhsText) ?? onSum?.call(rhsText);
    if (rhs != null && rhs.isFinite) {
      return op == '*' ? cur * rhs : (rhs == 0 ? null : cur / rhs);
    }
    return onSum?.call('$cur$trimmed');
  }
  return double.tryParse(trimmed) ?? onSum?.call(trimmed);
}
