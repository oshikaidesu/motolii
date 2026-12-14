import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/gestures/gestures.dart';
import 'package:motolii/widgets/gestures/ime_guard.dart' show ImeGuard;
import 'package:motolii/widgets/overlays/action_hints.dart'
    show ActionHint, ActionHintsController;
import 'package:motolii/widgets/primitives/number_field.dart';
import 'package:motolii/widgets/primitives/number_field_look.dart';
import 'package:motolii/widgets/gestures/text_gestures.dart';

/// Shift = coarser (10x), Alt/Option = finer (0.1x). Applies to scrub, wheel, arrows and drag.
double dragRate() {
  final k = HardwareKeyboard.instance;
  if (k.isShiftPressed) return Gestures.coarse;
  if (k.isAltPressed) return Gestures.fine;
  return 1;
}

class NumberFieldState extends State<NumberField> {
  final Object _hintToken = Object();
  final _node = FocusNode(debugLabel: 'num');
  late final FocusNode _ef = FocusNode(
    debugLabel: 'num-edit',
    onKeyEvent: _editKey,
  )..addListener(_editFocus);
  // True while the field receiving focus was reached with Tab. That field opens for typing.
  static bool _tabbed = false;
  final _ctl = TextEditingController();
  late final _ime = ImeGuard(controller: _ctl);
  bool _editing = false,
      _err = false,
      _hover = false,
      _focus = false,
      _drag = false,
      _moved = false,
      _cancelled = false,
      _startedNull = false;
  Offset _down = Offset.zero;
  double _start = 0, _acc = 0, _sum = 0, _w = 0;
  DateTime? _lastUp;
  Timer? _burst;

  bool get _bounded => widget.min != null && widget.max != null;
  double get _zeroAt => _bounded
      ? ((0 - widget.min!) / (widget.max! - widget.min!)).clamp(0.0, 1.0)
      : 0;

  @override
  void initState() {
    super.initState();
    NumberField.asked.addListener(_askedToType);
    _askedToType();
  }

  void _askedToType() {
    final asked = NumberField.asked.value, name = widget.name;
    if (asked == null || name == null || asked.$1 != name) return;
    NumberField.asked.value = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Scrollable.ensureVisible(context, alignment: .5);
      _startEdit();
    });
  }

  @override
  void dispose() {
    if (_hover) ActionHintsController.instance.leave(_hintToken);
    final wasHolding = _drag || _burst != null;
    _burst?.cancel();
    _burst = null;
    _drag = false;
    if (wasHolding) widget.onDrop?.call();
    NumberField.asked.removeListener(_askedToType);
    _ime.dispose();
    _ef.dispose();
    _node.dispose();
    _ctl.dispose();
    super.dispose();
  }

  double _tidy(double v) => double.parse(v.toStringAsFixed(6));
  double _reach(double to, [double? from]) =>
      widget.reach?.call(to, from) ?? to;

  // Esc during a drag restores the starting value and ignores the rest of the drag. A pointer cancel does the same.
  void _abort() {
    final oldSum = _sum;
    final wasMoved = _moved;
    _cancelled = true;
    _sum = 0;
    _moved = false;
    if (widget.onCancel != null) {
      if (wasMoved) widget.onCancel!();
    } else {
      _startedNull ? widget.onBy?.call(-oldSum) : widget.onChange?.call(_start);
      if (wasMoved) widget.onDrop?.call();
    }
    setState(() => _drag = false);
  }

  void _onDown(PointerDownEvent e) {
    if (_editing) return;
    final theirs = widget.onPress?.call(e, _w);
    if (theirs == true ||
        (widget.ownsPress?.call(e.localPosition, _w) ?? false) ||
        e.buttons != kPrimaryButton) {
      return;
    }
    if (widget.keys) _node.requestFocus();
    if (theirs == false) return;
    _down = e.position;
    _moved = false;
    _cancelled = false;
    _sum = 0;
    final cur = widget.value();
    _startedNull = cur == null;
    _start = cur ?? 0;
    _acc = _start;
    _drag = true;
  }

  void _onMove(PointerMoveEvent e) {
    if (!_drag || _cancelled || widget.perPx == null) return;
    if (!_moved && (e.position - _down).distance < Gestures.dragSlop) return;
    if (!_moved) {
      // A scrub is a single gesture, so the caller can settle what it shows when the drag ends.
      // If a burst (wheel/arrow) gesture was open, close it first so the drag starts its own.
      if (_burst != null) {
        _burst!.cancel();
        _burst = null;
        widget.onDrop?.call();
      }
      widget.onGrab?.call();
      setState(() => _moved = true);
    }
    final d = e.delta.dx * widget.perPx! * dragRate();
    if (_startedNull || widget.value() == null) {
      _sum += d;
      widget.onBy?.call(d);
    } else {
      _acc = _reach(_acc + d, _start);
      widget.onChange?.call(_acc);
    }
    // The inspector is not rebuilt during a drag, so the field redraws itself with its own number.
    if (mounted) setState(() {});
  }

  void _onUp(PointerUpEvent e) {
    if (!_drag) return;
    _drag = false;
    if (_moved) {
      widget.onDrop?.call();
      setState(() => _moved = false);
      return;
    }
    if ((e.position - _down).distance < Gestures.dragSlop) {
      // Alt/Option + click resets to default everywhere (modern standard, no double-click reset trap).
      if (HardwareKeyboard.instance.isAltPressed && widget.onReset != null) {
        widget.onReset!();
        return;
      }
      if (widget.typeOnTap) return _startEdit();
    }
    final now = DateTime.now(),
        dbl = _lastUp != null && now.difference(_lastUp!) < doubleClickTime;
    _lastUp = dbl ? null : now;
    if (dbl) widget.onReset?.call();
  }

  void _onCancel(PointerCancelEvent e) {
    if (_drag && _moved) _abort();
    _drag = false;
    _moved = false;
  }

  // Horizontal wheel/slide scrubs the value only when focused or a modifier is held
  // so scrolling past an unfocused field never accidentally mutates its value.
  bool get _allowWheelScrub {
    if (_focus) return true;
    final k = HardwareKeyboard.instance;
    return k.isAltPressed || k.isMetaPressed || k.isControlPressed;
  }

  void _onSignal(PointerSignalEvent e) {
    if (e is! PointerScrollEvent ||
        _editing ||
        widget.perPx == null ||
        !_allowWheelScrub) {
      return;
    }
    final d = e.scrollDelta;
    if (d.dx.abs() <= d.dy.abs() * 1.5) return;
    GestureBinding.instance.pointerSignalResolver.register(
      e,
      (ev) => _by(
        (ev as PointerScrollEvent).scrollDelta.dx * widget.perPx! * dragRate(),
      ),
    );
  }

  void _onPan(PointerPanZoomUpdateEvent e) {
    if (_editing || widget.perPx == null || !_allowWheelScrub) return;
    final d = e.localPanDelta;
    if (d.dx.abs() > d.dy.abs() * 1.5) _by(d.dx * widget.perPx! * dragRate());
  }

  void _by(double d) {
    // Grouped into one undo step until the hand rests for burstRest.
    if (_burst == null && !_drag) widget.onGrab?.call();
    _burst?.cancel();
    _burst = Timer(Gestures.burstRest, () {
      _burst = null;
      if (!_drag) widget.onDrop?.call();
    });
    final cur = widget.value();
    cur == null
        ? widget.onBy?.call(d)
        : widget.onChange?.call(_reach(_tidy(cur + d)));
  }

  KeyEventResult _key(FocusNode n, KeyEvent e) {
    if (_editing && !_ef.hasFocus) {
      // The editor receives keys one frame late; insert here so fast typing is not dropped.
      final c = e.character ?? '', at = _ctl.selection;
      if (e is! KeyDownEvent || !RegExp(r'^[0-9.\-+*/=]$').hasMatch(c)) {
        return _editKey(n, e);
      }
      _ctl.value = TextEditingValue(
        text: _ctl.text.replaceRange(at.start, at.end, c),
        selection: TextSelection.collapsed(offset: at.start + 1),
      );
      return KeyEventResult.handled;
    }
    if (_editing) return KeyEventResult.ignored;
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.escape) {
      if (_drag && _moved) {
        _abort();
        return KeyEventResult.handled;
      }
      if (widget.onKey?.call(e) == KeyEventResult.handled) {
        return KeyEventResult.handled;
      }
      _node.unfocus();
      return KeyEventResult.handled;
    }
    if (widget.onKey?.call(e) == KeyEventResult.handled) {
      return KeyEventResult.handled;
    }
    final up =
        k == LogicalKeyboardKey.arrowUp || k == LogicalKeyboardKey.arrowRight;
    if (widget.step case final step?
        when up ||
            k == LogicalKeyboardKey.arrowDown ||
            k == LogicalKeyboardKey.arrowLeft) {
      _by((up ? 1 : -1) * step * dragRate());
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter) {
      _startEdit();
      return KeyEventResult.handled;
    }
    if (widget.onReset case final reset?
        when k == LogicalKeyboardKey.delete ||
            k == LogicalKeyboardKey.backspace) {
      reset();
      return KeyEventResult.handled;
    }
    if (RegExp(r'^[0-9.\-+*/]$').hasMatch(e.character ?? '')) {
      _startEdit(e.character);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _startEdit([String? typed]) {
    if (!mounted || _editing) return;
    final v = widget.value();
    _ctl.text = typed ?? (v == null ? '' : widget.text(v, double.infinity));
    _ctl.selection = typed != null
        ? TextSelection.collapsed(offset: _ctl.text.length)
        : TextSelection(baseOffset: 0, extentOffset: _ctl.text.length);
    setState(() {
      _editing = true;
      _err = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _editing) _ef.requestFocus();
    });
  }

  bool get _composing => _ime.isActive;

  KeyEventResult _editKey(FocusNode n, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.escape) {
      // Let IME cancel composition instead of aborting the edit.
      if (_ime.consumeIfActive()) return KeyEventResult.ignored;
      _close();
      return KeyEventResult.handled;
    }
    if (e is KeyDownEvent &&
        (e.logicalKey == LogicalKeyboardKey.enter ||
            e.logicalKey == LogicalKeyboardKey.numpadEnter)) {
      // Let IME confirm composition before committing the number.
      if (_ime.consumeIfActive()) return KeyEventResult.ignored;
      _commit();
      return KeyEventResult.handled;
    }
    if (e is KeyDownEvent &&
        e.logicalKey == LogicalKeyboardKey.tab &&
        widget.keys) {
      if (_ime.consumeIfActive()) return KeyEventResult.ignored;
      // Tab commits this number and opens the next field for typing.
      if (_commit()) {
        final back = HardwareKeyboard.instance.isShiftPressed;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          // Wait until this field's own editor is gone, because until then it would be the next focus target.
          _tabbed = true;
          back ? _node.previousFocus() : _node.nextFocus();
          // Reset after the next frame, so the receiving field's
          // initState / didChangeDependencies has finished.
          WidgetsBinding.instance.addPostFrameCallback((_) => _tabbed = false);
        });
      }
      return KeyEventResult.handled;
    }
    if (widget.step case final step?
        when e.logicalKey == LogicalKeyboardKey.arrowUp ||
            e.logicalKey == LogicalKeyboardKey.arrowDown) {
      if (_composing) return KeyEventResult.ignored;
      // Arrows move the number typed so far by one step (evaluating expressions too).
      final t = _typed() ?? widget.value();
      if (t == null) return KeyEventResult.handled;
      final up = e.logicalKey == LogicalKeyboardKey.arrowUp ? 1 : -1;
      _ctl.text = widget.text(
        _reach(t + up * step * dragRate()),
        double.infinity,
      );
      _ctl.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _ctl.text.length,
      );
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  double? _typed() =>
      (widget.parse ?? double.tryParse)(halfWidth(_ctl.text).trim());
  void _say(double t) => (widget.onType ?? widget.onChange)?.call(t);

  bool _commit() {
    if (_ctl.text.trim().isEmpty) {
      _close();
      return true;
    }
    final t = _typed();
    if (t == null) {
      // Invalid: keep field open.
      setState(() => _err = true);
      return false;
    }
    _say(t);
    _close();
    return true;
  }

  void _close({bool refocus = true}) {
    if (!_editing) return;
    setState(() => _editing = false);
    // A field that does not keep the keys gives them back to the window.
    if (refocus) widget.keys ? _node.requestFocus() : _ef.unfocus();
  }

  void _editFocus() {
    if (_editing && !_ef.hasFocus) {
      // Leaving the field applies a valid number and discards an invalid one.
      final t = widget.sayOnLeave ? _typed() : null;
      if (t != null) _say(t);
      _close(refocus: false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final v = widget.value(), live = _drag && _moved, accent = widget.accent;
    final style =
        widget.style ??
        (widget.inline
            ? TextStyles.value(Grey.g91).copyWith(fontSize: TextStyles.px(10.5))
            : blockValue(Grey.g95));
    return LayoutBuilder(
      builder: (context, box) {
        final w = _w = box.maxWidth;
        final Widget value = v == null
            ? Text('Mixed', style: TextStyles.label(Grey.g76))
            : FittedBox(
                // Wider numbers are scaled down, never cut off.
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text.rich(
                  TextSpan(
                    children: [
                      // Fixed decimal places so width doesn't jump.
                      TextSpan(text: widget.text(v, w), style: style),
                      if (widget.unit?.call(v, w) case final unit?
                          when unit.isNotEmpty)
                        TextSpan(
                          text: '\u2009$unit',
                          style: TextStyles.label(Grey.g44),
                        ),
                    ],
                  ),
                  maxLines: 1,
                  softWrap: false,
                ),
              );
        final editor = _editing
            ? TextGestures(
                key: widget.editorKey,
                field: (k) => EditableText(
                  key: k,
                  rendererIgnoresPointer: true,
                  controller: _ctl,
                  focusNode: _ef,
                  style: style,
                  cursorColor: accent ?? Grey.g95,
                  backgroundCursorColor: Grey.g20,
                  selectionColor:
                      accent?.withValues(alpha: .3) ??
                      Role.selected.withValues(alpha: .4),
                  textAlign: widget.inline ? TextAlign.right : TextAlign.left,
                  maxLines: 1,
                  // _startEdit sets the selection: all of the number when editing starts by click or Return, and the caret after the first
                  // character when it starts by typing. Flutter's default select-all on desktop focus would make the next key replace it.
                  selectAllOnFocus: false,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                    signed: true,
                  ),
                  inputFormatters: [
                    if (widget.allow case final letters?)
                      TextInputFormatter.withFunction((oldValue, newValue) {
                        // Never strip text during active IME composition (e.g. Japanese full-width digits).
                        if (newValue.composing.isValid &&
                            !newValue.composing.isCollapsed) {
                          return newValue;
                        }
                        final normalized = halfWidth(newValue.text);
                        final re = RegExp(letters);
                        final filtered = [
                          for (final m in re.allMatches(normalized))
                            m.group(0)!,
                        ].join();
                        if (filtered == newValue.text) return newValue;
                        final offset = newValue.selection.extentOffset.clamp(
                          0,
                          filtered.length,
                        );
                        return TextEditingValue(
                          text: filtered,
                          selection: TextSelection.collapsed(offset: offset),
                        );
                      }),
                  ],
                  onChanged: (_) {
                    if (_err) setState(() => _err = false);
                  },
                ),
              )
            : null;
        final body =
            widget.paint?.call(context, editor ?? value, _editing) ??
            paintNumber(
              context,
              NumberSpec(
                value: value,
                editor: editor,
                lead: _err && w >= 150
                    ? Text(
                        'Number required',
                        style: TextStyles.label(Role.error),
                      )
                    : null,
                glyph: widget.glyph,
                caption: widget.caption,
                width: w,
                height: widget.height ?? Shape.z(widget.inline ? 22 : 42),
                fillColor: widget.picked
                    ? Color.alphaBlend(
                        Accent.fill.withValues(alpha: .14),
                        Grey.g15,
                      )
                    : (_hover || live ? Grey.g20 : Grey.g15),
                borderColor: _err
                    ? Role.error
                    : widget.picked
                    ? Accent.ink.withValues(alpha: .7)
                    : (live
                          ? Role.selected.withValues(alpha: .8)
                          : (_focus || _editing
                                ? Grey.g63
                                : DarkGrey.transparent)),
                rangeColor: accent ?? Grey.g56,
                fill: _bounded && v != null
                    ? ((v - widget.min!) / (widget.max! - widget.min!)).clamp(
                        0.0,
                        1.0,
                      )
                    : null,
                baseFill: () {
                  if (!_bounded) return null;
                  final bv = widget.baseValue?.call();
                  if (bv == null) return null;
                  return ((bv - widget.min!) / (widget.max! - widget.min!))
                      .clamp(0.0, 1.0);
                }(),
                modColor: widget.modColor,
                zeroAt: _zeroAt,
                bipolar: _bounded && widget.bipolar,
                editing: _editing,
                glyphTall: widget.glyphTall,
                hot: _hover,
                live: live,
                keyDot: widget.keyDot,
                keyEmpty: widget.keyEmpty,
                pad: widget.pad ?? (widget.inline ? 7 : Shape.s(8)),
                glyphBox: widget.glyphBox ?? Shape.z(20),
                inline: widget.inline,
              ),
            );
        return Actions(
          // and Figma, Cmd+A in a focused field selects its number, not everything in the window.
          actions: {
            if (widget.keys)
              SelectAllTextIntent: CallbackAction<SelectAllTextIntent>(
                onInvoke: (_) => _startEdit(),
              ),
          },
          child: Focus(
            focusNode: _node,
            canRequestFocus: widget.keys,
            skipTraversal: !widget.keys,
            onKeyEvent: _key,
            onFocusChange: (f) {
              setState(() => _focus = f);
              if (f && _tabbed) {
                _tabbed = false;
                _startEdit();
              }
            },
            child: RawGestureDetector(
              // A press that scrubs belongs to the field at once. Otherwise a scroll view around the inspector would also take
              // a vertical drag and carry the field away under the pointer. A press on a glyph that owns it, or while typing, is not claimed.
              gestures: {
                ScrubClaim: GestureRecognizerFactoryWithHandlers<ScrubClaim>(
                  () => ScrubClaim(),
                  (r) => r.takes = (e) =>
                      !_editing &&
                      !(widget.ownsPress?.call(e.localPosition, _w) ?? false),
                ),
              },
              child: Listener(
                onPointerDown: _onDown,
                onPointerMove: _onMove,
                onPointerUp: _onUp,
                onPointerCancel: _onCancel,
                onPointerSignal: _onSignal,
                onPointerPanZoomUpdate: _onPan,
                child: MouseRegion(
                  cursor: _editing || widget.perPx == null
                      ? SystemMouseCursors.text
                      : SystemMouseCursors.resizeLeftRight,
                  onEnter: (_) {
                    setState(() => _hover = true);
                    final custom = widget.hints;
                    ActionHintsController.instance.enter(
                      _hintToken,
                      custom ??
                          [
                            if (widget.perPx != null)
                              const ActionHint.drag('scrub'),
                            if (widget.typeOnTap) const ActionHint.lmb('type'),
                            if (widget.perPx != null) ...const [
                              ActionHint.alt('fine'),
                              ActionHint.shift('coarse'),
                            ],
                            if (widget.onReset != null)
                              widget.typeOnTap
                                  ? const ActionHint.alt('reset')
                                  : const ActionHint.dblClick('reset'),
                            if (widget.keys) const ActionHint.esc('cancel'),
                          ],
                    );
                  },
                  onExit: (_) {
                    setState(() => _hover = false);
                    ActionHintsController.instance.leave(_hintToken);
                  },
                  // Drawn inverted when past the vouched range, or when a drag is taking it there.
                  child: (widget.past?.call(live) ?? false)
                      ? ColorFiltered(colorFilter: pastInk, child: body)
                      : body,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
