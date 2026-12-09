// Selection gestures for the app's text fields: a click places the caret, a double-click selects a word, a drag selects a range
// and a Shift-click extends it.
// This wraps Flutter's TextSelectionGestureDetectorBuilder around the field the way TextField wraps its EditableText
// (see material/text_field.dart in Flutter: buildGestureDetector, translucent behavior, EditableText keyed by the delegate,
// rendererIgnoresPointer). A bare EditableText only places the caret and cannot select a word by double-click.
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:naked_ui/naked_ui.dart' show NakedTextField;

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/gestures/ime_guard.dart' show ImeGuard;

/// Gives an [EditableText] Flutter's text selection gestures.
class TextGestures extends StatefulWidget {
  const TextGestures({super.key, required this.field});

  /// Builds the field. It must use the given key and set rendererIgnoresPointer to true, because the pointer is handled here.
  final EditableText Function(GlobalKey<EditableTextState> key) field;

  @override
  State<TextGestures> createState() => _TextGesturesState();
}

class _TextGesturesState extends State<TextGestures>
    implements TextSelectionGestureDetectorBuilderDelegate {
  @override
  final editableTextKey = GlobalKey<EditableTextState>();
  @override
  bool get forcePressEnabled => false;
  @override
  bool get selectionEnabled => true;
  late final _gestures = TextSelectionGestureDetectorBuilder(delegate: this);

  @override
  Widget build(BuildContext context) => _gestures.buildGestureDetector(
    behavior: HitTestBehavior.translucent,
    child: widget.field(editableTextKey),
  );
}

/// The app's single text field for typing.
/// [onDone] is called once when the user leaves the field, with the typed text. Return leaves with the text; Esc cancels,
/// restores the old text and passes null. The field owns its controller and focus node. The caller only decides whether it is shown.
class TypedField extends StatefulWidget {
  const TypedField({
    super.key,
    required this.text,
    required this.style,
    required this.cursor,
    required this.onDone,
    this.selection,
    this.backgroundCursor,
    this.cursorWidth = 2.0,
    this.align = TextAlign.start,
    this.lines = 1,
    this.take = false,
    this.standing = false,
    this.pickOnFocus = false,
    this.sayOnLeave = true,
    this.escapes = true,
    this.escapeCommits = false,
    this.takeNonce = 0,
    this.hold,
    this.onPick,
    this.transform,
    this.styled,
    this.focusNode,
    this.placeholder = '',
    this.placeholderStyle,
  });
  final String text;
  final TextStyle style;
  final Color cursor;
  final Color? selection, backgroundCursor;
  final double cursorWidth;
  final TextAlign align;
  final int lines;

  /// [take]: when built with true, takes focus and selects all the text.
  /// [takeNonce]: incrementing non-zero value triggers focus + select-all again on an already-mounted field.
  /// [standing]: the field is always shown, displays [text] while unfocused, and reports only a changed text.
  /// [pickOnFocus]: selects all the text whenever the field gains focus.
  /// [sayOnLeave]: when false, only Return reports the text.
  /// [escapes]: Esc leaves the field (cancels unless [escapeCommits] is true).
  final bool take, standing, pickOnFocus, sayOnLeave, escapes, escapeCommits;
  final int takeNonce;
  final void Function(String? said) onDone;

  /// When it returns true, leaving the field is ignored.
  final bool Function()? hold;

  /// Called while the field has focus with its text and selection.
  final ValueChanged<TextEditingValue>? onPick;

  /// Optional live text transformer (e.g. opt-in Smart Typography) applied while
  /// focused and outside IME composition so the controller stays in sync.
  final TextEditingValue Function(TextEditingValue prev, TextEditingValue next)?
  transform;

  /// Sets the text in spans of their own styles, as a rich text box does; the text typed stays plain.
  /// With it, Return starts a new line and only leaving the field reports the text.
  final InlineSpan Function(String text, TextStyle style)? styled;

  /// Optional external focus node so enclosing paper/container regions can focus the field.
  final FocusNode? focusNode;

  /// Hint text shown when the field is empty.
  final String placeholder;

  /// Optional style for [placeholder]. Defaults to [style] with muted ink.
  final TextStyle? placeholderStyle;
  @override
  State<TypedField> createState() => TypedFieldState();
}

class TypedFieldState extends State<TypedField> {
  late final TextEditingController _c = _Styled(this, widget.text)
    ..addListener(_onControllerChanged);
  late final _ime = ImeGuard(controller: _c);
  late final FocusNode _f = (widget.focusNode ?? FocusNode())
    ..addListener(_moved);
  late TextEditingValue _lastVal = TextEditingValue(text: widget.text);
  bool _transforming = false;
  // The text when the user entered the field. Null while the field is not focused.
  String? _was;
  bool _took = false;
  int _lastTakeNonce = 0;
  // How the user is leaving: true for Return, false for Esc.
  bool? _end;

  void _onControllerChanged() {
    if (_transforming) return;
    final cur = _c.value;
    if (_f.hasFocus && !_ime.isActive && widget.transform != null) {
      final next = widget.transform!(_lastVal, cur);
      if (next != cur) {
        _transforming = true;
        _lastVal = next;
        _c.value = next;
        _transforming = false;
        widget.onPick?.call(next);
        return;
      }
    }
    _lastVal = cur;
    if (_f.hasFocus) widget.onPick?.call(cur);
  }

  /// Replaces the text. For the caller to use while the field stays shown.
  void put(String text) => _c.text = text;

  /// Moves keyboard focus into this field.
  void focus() {
    if (!_f.hasFocus) _f.requestFocus();
  }

  /// Whether the field has focus.
  bool get focused => _f.hasFocus;

  void _take() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted) return;
    _c.selection = TextSelection(baseOffset: 0, extentOffset: _c.text.length);
    _f.requestFocus();
  });

  void _leave(bool returned) {
    _end = returned;
    _f.unfocus();
  }

  void _moved() {
    if (_f.hasFocus) {
      _was = _c.text;
      if (widget.pickOnFocus) _take();
      return;
    }
    final was = _was;
    if (was == null || (widget.hold?.call() ?? false)) return;
    final said =
        _end != false &&
            (widget.sayOnLeave || _end == true) &&
            (!widget.standing || _c.text != was)
        ? _c.text
        : null;
    if (_end == false) _c.text = was;
    _was = _end = null;
    widget.onDone(said);
  }

  @override
  void dispose() {
    _ime.dispose();
    _f.removeListener(_moved);
    if (widget.focusNode == null) _f.dispose();
    _c.dispose();
    super.dispose();
  }

  bool get _composing => _ime.isActive;

  @override
  Widget build(BuildContext context) {
    final w = widget;
    // Once for each request.
    if (w.take != _took && (_took = w.take)) _take();
    if (w.takeNonce > 0 && w.takeNonce != _lastTakeNonce) {
      _lastTakeNonce = w.takeNonce;
      _take();
    }
    // Without focus the field shows the caller's current text.
    if (w.standing && !_f.hasFocus && _c.text != w.text) _c.text = w.text;
    Widget field = NakedTextField(
      controller: _c,
      focusNode: _f,
      style: w.style,
      cursorColor: w.cursor,
      cursorWidth: w.cursorWidth,
      textAlign: w.align,
      minLines: w.lines,
      maxLines: w.styled == null ? w.lines : null,
      keyboardType: w.styled == null ? null : TextInputType.multiline,
      enableInteractiveSelection: Overlay.maybeOf(context) != null,
      onSubmitted: w.styled == null
          ? (_) => _ime.consumeIfActive() ? null : _leave(true)
          : null,
      builder: (context, state, editable) {
        if (w.placeholder.isEmpty) return editable;
        return Stack(
          alignment: AlignmentDirectional.centerStart,
          children: [
            if (!state.hasText)
              IgnorePointer(
                child: Text(
                  w.placeholder,
                  maxLines: w.lines,
                  overflow: TextOverflow.ellipsis,
                  textAlign: w.align,
                  style:
                      w.placeholderStyle ?? w.style.copyWith(color: Grey.g56),
                ),
              ),
            editable,
          ],
        );
      },
    );
    if (w.selection != null) {
      field = DefaultSelectionStyle(
        selectionColor: w.selection,
        cursorColor: w.cursor,
        child: field,
      );
    }
    // Let IME handle Escape while composing instead of leaving the edit.
    return w.escapes
        ? Focus(
            skipTraversal: true,
            onKeyEvent: (_, event) {
              if (event is KeyDownEvent && !_composing) {
                if (event.logicalKey == LogicalKeyboardKey.escape) {
                  _leave(w.escapeCommits);
                  return KeyEventResult.handled;
                }
                if (w.styled != null &&
                    event.logicalKey == LogicalKeyboardKey.enter &&
                    (HardwareKeyboard.instance.isMetaPressed ||
                        HardwareKeyboard.instance.isControlPressed)) {
                  _leave(true);
                  return KeyEventResult.handled;
                }
              }
              return KeyEventResult.ignored;
            },
            child: field,
          )
        : field;
  }
}

/// The field's text, set in the spans [TypedField.styled] gives.
class _Styled extends TextEditingController {
  _Styled(this.of, String text) : super(text: text);
  final TypedFieldState of;
  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) => switch (of.widget.styled) {
    final styled? when !value.composing.isValid || !withComposing => TextSpan(
      style: style,
      children: [styled(text, style ?? const TextStyle())],
    ),
    _ => super.buildTextSpan(
      context: context,
      style: style,
      withComposing: withComposing,
    ),
  };
}

/// The selection in an item's text, kept after the field loses focus so a colour can be applied to it.
/// Figma and Canva also keep the text selection while a colour is chosen.
/// Holds the text and the start and end of the selection, or null when nothing is selected.
final wordsPicked = ValueNotifier<({String text, int start, int end})?>(null);

/// Active composite character-class scope (e.g. `hiragana`, `hangul`, `digit`) in the Text card,
/// shared with Colors and Fonts shelves so class overrides work consistently across panels.
final textClassPicked = ValueNotifier<String?>(null);

/// Fires whenever [textToType] is armed so mounted text editors can scroll into view and focus immediately.
final textToTypeRequest = ValueNotifier<int>(0);

bool _textToType = false;

/// Whether the next text-content field should take keyboard focus with all its text selected.
bool get textToType => _textToType;
set textToType(bool value) {
  _textToType = value;
  if (value) textToTypeRequest.value++;
}
