// Ruled notebook text editor for the Text card:
// replaces a toolbar of boxed buttons with the paper itself — horizontal ruled
// lines under the real text, subtle genkouyoushi grid cells when Fixed-width
// metrics are active, a ruler strip at the top for direction/alignment/paper
// metrics, a draggable right margin rail for Wrap/Wrap at, and a clickable
// hanging punctuation mark right across the margin rail.
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:motolii/widgets/gestures/two_finger_gestures.dart'
    show pressingDevices;

import 'package:motolii/inspector/controls/parameter_inference.dart';

import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_state.dart' show KeyframeState;
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/cards/text/text_craft.dart'
    show applySmartTypographyValue;
import 'package:motolii/inspector/cards/text/text_ranges.dart'
    show
        TextCharClass,
        detectedCharClasses,
        hasCjkScript,
        isRegexRule,
        labelForClass,
        normalizeRegexRule,
        styledClasses,
        styledRegexRules;
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/painting/paint_helpers.dart';
import 'package:motolii/widgets/overlays/tip.dart' show Tip;
import 'package:motolii/skin/window_tokens.dart' show WindowTokens;
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;
import 'package:motolii/widgets/gestures/text_gestures.dart'
    show TypedField, textToType, textToTypeRequest;

/// Line height in CSS pixels used for both the real preview text and the ruled
/// notebook lines underneath so each line sits squarely on its rule.
const double notebookFontSize = 14.0;
const double notebookLineHeight = 1.5;
const double notebookRowStep = notebookFontSize * notebookLineHeight; // 21.0 px

/// Ruled notebook editor hosting the real layer text and borderless paper
/// affordances for discrete typesetting settings.
class TextNotebook extends StatefulWidget {
  const TextNotebook({
    required this.doc,
    required this.layer,
    required this.text,
    required this.styles,
    required this.base,
    required this.pickedCount,
    required this.activeClass,
    required this.canClearScope,
    required this.onClearScope,
    required this.onExitScope,
    required this.onSelectClass,
    this.hasStyleExpr = false,
    this.onStyleExpr,
    required this.onNudgeKerning,
    required this.onNudgeBaseline,
    required this.styled,
    required this.onDone,
    required this.onPick,
    super.key,
  });

  final InspectorValues doc;
  final Map<String, Parameter> layer;
  final String text;
  final String styles;
  final TextStyle base;
  final int? pickedCount;
  final String? activeClass;
  final bool canClearScope;
  final VoidCallback onClearScope;
  final VoidCallback onExitScope;
  final ValueChanged<String?> onSelectClass;
  final bool hasStyleExpr;
  final VoidCallback? onStyleExpr;
  final void Function(double deltaEm, int caretUtf16) onNudgeKerning;
  final void Function(double deltaEm, int caretUtf16) onNudgeBaseline;
  final InlineSpan Function(String text, TextStyle style) styled;
  final void Function(String?) onDone;
  final void Function(TextEditingValue) onPick;

  @override
  State<TextNotebook> createState() => _TextNotebookState();
}

class _TextNotebookState extends State<TextNotebook> {
  static const _wrapCycle = [0, 2, 1, 3, 4, 5];

  final _fieldFocus = FocusNode();
  int _takeNonce = 0;
  int _caretUtf16 = 0;
  bool _draggingMargin = false;
  double _dragStartX = 0;
  double _dragStartWrap = 12.0;
  double _dragStartWrapMode = 0.0;

  KeyEventResult _handleProNudge(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final k = HardwareKeyboard.instance;
    // Cmd+Opt+Arrow (macOS) / Ctrl+Alt+Arrow: manual pair kerning & baseline nudge
    // without clashing with OS word-jump (Opt+Arrow) or selection (Shift+Opt+Arrow).
    final chord = k.isAltPressed && (k.isMetaPressed || k.isControlPressed);
    if (!chord) return KeyEventResult.ignored;
    final fine = k.isShiftPressed;
    if (e.logicalKey == LogicalKeyboardKey.arrowLeft) {
      widget.onNudgeKerning(fine ? -0.005 : -0.02, _caretUtf16);
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.arrowRight) {
      widget.onNudgeKerning(fine ? 0.005 : 0.02, _caretUtf16);
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.arrowUp) {
      widget.onNudgeBaseline(fine ? 0.01 : 0.05, _caretUtf16);
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.arrowDown) {
      widget.onNudgeBaseline(fine ? -0.01 : -0.05, _caretUtf16);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  void initState() {
    super.initState();
    _fieldFocus.onKeyEvent = _handleProNudge;
    _fieldFocus.addListener(_onFocusChanged);
    textToTypeRequest.addListener(_onTextToTypeRequest);
  }

  void _onFocusChanged() {
    if (mounted) setState(() {});
  }

  void _onTextToTypeRequest() {
    if (!mounted || !textToType) return;
    setState(() {});
  }

  void _scrollIntoView() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Scrollable.ensureVisible(
        context,
        alignment: 0.12,
        duration: const Duration(milliseconds: 140),
        curve: Curves.easeOutCubic,
      );
    });
  }

  @override
  void dispose() {
    textToTypeRequest.removeListener(_onTextToTypeRequest);
    _fieldFocus
      ..removeListener(_onFocusChanged)
      ..dispose();
    super.dispose();
  }

  ({double min, double max, double def}) _wrapBounds() {
    final p = widget.layer['wrap_at'];
    final rawMin = p?.min;
    final rawMax = p?.max;
    final min = (rawMin != null && rawMin > 0) ? rawMin : 1.0;
    final max = (rawMax != null && rawMax > min) ? rawMax : 40.0;
    final def = (p?.def ?? 12.0).clamp(min, max);
    return (min: min, max: max, def: def);
  }

  double _marginX(double width, bool wrapOn, double wrapAt) {
    final maxX = width - 22.0;
    if (!wrapOn) return maxX;
    final b = _wrapBounds();
    final minX = math.max(96.0, width * 0.44);
    final t = ((wrapAt - b.min) / math.max(1.0, b.max - b.min)).clamp(0.0, 1.0);
    return minX + t * math.max(0.0, maxX - minX);
  }

  void _startMarginDrag(DragStartDetails d) {
    if (!widget.layer.containsKey('wrap_at')) return;
    final b = _wrapBounds();
    _draggingMargin = true;
    _dragStartX = d.localPosition.dx;
    _dragStartWrap = (widget.doc.get(InspectorKey.value('wrap_at')) ?? b.def)
        .clamp(b.min, b.max);
    _dragStartWrapMode = widget.doc.get(InspectorKey.value('wrap')) ?? 0;
    widget.doc.beginGesture();
    if (_dragStartWrapMode.round() == 0 && widget.layer.containsKey('wrap')) {
      widget.doc.set(InspectorKey.value('wrap'), 2);
    }
    setState(() {});
  }

  void _updateMarginDrag(DragUpdateDetails d, double width) {
    if (!_draggingMargin) return;
    final b = _wrapBounds();
    final minX = math.max(96.0, width * 0.44);
    final maxX = width - 22.0;
    final span = math.max(1.0, maxX - minX);
    final dx = d.localPosition.dx - _dragStartX;
    final next = (_dragStartWrap + (dx / span) * (b.max - b.min)).clamp(
      b.min,
      b.max,
    );
    widget.doc.setMany({InspectorKey.value('wrap_at'): next});
  }

  void _endMarginDrag({bool cancel = false}) {
    if (!_draggingMargin) return;
    _draggingMargin = false;
    if (cancel) {
      final restore = <String, double>{
        InspectorKey.value('wrap_at'): _dragStartWrap,
      };
      if (widget.layer.containsKey('wrap')) {
        restore[InspectorKey.value('wrap')] = _dragStartWrapMode;
      }
      widget.doc.setMany(restore);
    }
    widget.doc.endGesture();
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final take = textToType;
    if (take) {
      textToType = false;
      _takeNonce++;
      _scrollIntoView();
    }
    final doc = widget.doc;
    final layer = widget.layer;
    final scoped = widget.pickedCount != null || widget.activeClass != null;
    final vertical =
        layer.containsKey('writing') &&
        (doc.get(InspectorKey.value('writing')) ?? 0).round() == 1;
    final align = doc.get(InspectorKey.value('align')) ?? 0.5;
    final alignIdx = align < 0.25 ? 0 : (align > 0.75 ? 2 : 1);
    final textAlign = switch (alignIdx) {
      0 => TextAlign.left,
      2 => TextAlign.right,
      _ => TextAlign.center,
    };
    final kinsoku = (doc.get(InspectorKey.value('kinsoku')) ?? 0).round().clamp(
      0,
      3,
    );
    final hanging = (doc.get(InspectorKey.value('hanging')) ?? 0) > 0.5;
    final wrap = (doc.get(InspectorKey.value('wrap')) ?? 0).round().clamp(0, 5);
    final wrapOn = wrap != 0;
    final wb = _wrapBounds();
    final wrapAt = (doc.get(InspectorKey.value('wrap_at')) ?? wb.def).clamp(
      wb.min,
      wb.max,
    );

    final detected = detectedCharClasses(
      widget.text,
      widget.styles,
      detect: doc.actions.textClasses,
    );
    final scopeLabel = widget.pickedCount != null
        ? '${widget.pickedCount} ch'
        : (widget.activeClass != null
              ? labelForClass(widget.activeClass!, detected)
              : null);
    final hasRuler =
        doc.keys.containsKey(InspectorKey.value('text')) ||
        layer.containsKey('writing') ||
        layer.containsKey('align') ||
        layer.containsKey('wrap') ||
        scoped;

    return ClipRRect(
      borderRadius: Shape.round(6),
      child: Container(
        decoration: BoxDecoration(
          color: InspectorSkin.well,
          borderRadius: Shape.round(6),
          border: Border.all(
            color: _fieldFocus.hasFocus
                ? WindowTokens.accent.withValues(alpha: 0.8)
                : (scoped ? Accent.fill.withValues(alpha: 0.45) : Grey.g20),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (hasRuler)
              _NotebookRuler(
                doc: doc,
                layer: layer,
                vertical: vertical,
                alignIdx: alignIdx,
                wrap: wrap,
                wrapCycle: _wrapCycle,
                scopeLabel: scopeLabel,
                canClearScope: widget.canClearScope,
                onClearScope: widget.onClearScope,
                onExitScope: widget.onExitScope,
              ),
            LayoutBuilder(
              builder: (context, box) {
                final w = box.maxWidth;
                final marginX = _marginX(w, wrapOn, wrapAt);
                final showMargin =
                    (wrapOn || _draggingMargin) && layer.containsKey('wrap');
                final showHangingMark =
                    layer.containsKey('hanging') &&
                    !scoped &&
                    (hanging || (wrapOn && hasCjkScript(widget.text)));
                final rightPad = showMargin
                    ? math.max(22.0, w - marginX + 6.0)
                    : Shape.s(10);

                return Stack(
                  children: [
                    // Calm ruled notebook lines and right wrap margin rail (shown only when wrapping).
                    Positioned.fill(
                      child: IgnorePointer(
                        child: CustomPaint(
                          painter: _NotebookPaperPainter(
                            rowStep: notebookRowStep,
                            topInset: Shape.s(6),
                            marginX: showMargin ? marginX : null,
                            wrapOn: wrapOn,
                            kinsoku: kinsoku,
                            draggingMargin: _draggingMargin,
                          ),
                        ),
                      ),
                    ),
                    // Real editable horizontal text resting directly on the ruled lines.
                    // Tapping anywhere in the padded paper area focuses the field.
                    GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: () {
                        if (!_fieldFocus.hasFocus) _fieldFocus.requestFocus();
                      },
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          Shape.s(10),
                          Shape.s(6),
                          rightPad,
                          Shape.s(7),
                        ),
                        child: ClipRect(
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              minHeight: notebookRowStep * 2,
                              maxHeight: notebookRowStep * 5,
                            ),
                            child: TypedField(
                              key: const ValueKey('text:box'),
                              focusNode: _fieldFocus,
                              text: widget.text,
                              standing: true,
                              take: take,
                              takeNonce: _takeNonce,
                              escapes: true,
                              escapeCommits: true,
                              align: layer.containsKey('align')
                                  ? textAlign
                                  : TextAlign.start,
                              style: widget.base,
                              cursor: Grey.g95,
                              selection: Role.selected.withValues(alpha: .4),
                              styled: widget.styled,
                              transform: (doc.flags['text.smart'] ?? false)
                                  ? applySmartTypographyValue
                                  : null,
                              onDone: widget.onDone,
                              onPick: (v) {
                                if (v.selection.isValid) {
                                  _caretUtf16 = v.selection.baseOffset;
                                }
                                widget.onPick(v);
                              },
                            ),
                          ),
                        ),
                      ),
                    ),
                    // Direct drag hit strip on the margin rail while Wrap is active.
                    if (showMargin)
                      Positioned(
                        left: (marginX - 7).clamp(0.0, math.max(0.0, w - 14)),
                        top: 0,
                        bottom: 0,
                        width: 14,
                        child: Tip(
                          'Drag margin to adjust Wrap at — tap to cycle wrap mode',
                          child: MouseRegion(
                            cursor: SystemMouseCursors.resizeColumn,
                            child: GestureDetector(
                              supportedDevices: pressingDevices,
                              behavior: HitTestBehavior.translucent,
                              onTap: () {
                                final at = _wrapCycle.indexOf(wrap);
                                final next =
                                    _wrapCycle[(at + 1) % _wrapCycle.length];
                                widget.doc.set(
                                  InspectorKey.value('wrap'),
                                  next.toDouble(),
                                );
                              },
                              onHorizontalDragStart: _startMarginDrag,
                              onHorizontalDragUpdate: (d) =>
                                  _updateMarginDrag(d, w),
                              onHorizontalDragEnd: (_) => _endMarginDrag(),
                              onHorizontalDragCancel: () =>
                                  _endMarginDrag(cancel: true),
                            ),
                          ),
                        ),
                      ),
                    // Hanging punctuation mark on the margin rail only when active or CJK-wrapping.
                    if (showHangingMark)
                      Positioned(
                        left: (hanging ? marginX + 1 : marginX - 15).clamp(
                          0.0,
                          math.max(0.0, w - 18),
                        ),
                        top: Shape.s(6) + notebookRowStep - 15,
                        child: Tip(
                          hanging
                              ? 'Hanging punctuation ON (、。，． hang past margin)'
                              : 'Hanging punctuation OFF — click to hang 、。，． past margin',
                          child: Pressable(
                            onTap: () => doc.set(
                              InspectorKey.value('hanging'),
                              hanging ? 0 : 1,
                            ),
                            builder: (_, hot) => SizedBox(
                              width: 16,
                              height: 16,
                              child: Center(
                                child: CustomPaint(
                                  size: const Size(10, 10),
                                  painter: Draw(
                                    (c, s) => _drawPeriodMark(
                                      c,
                                      s,
                                      hanging
                                          ? Accent.ink
                                          : (hot ? Grey.g91 : Grey.g63),
                                      filled: hot,
                                    ),
                                    (hanging, hot),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
            // Borderless scope footer: All, detected character classes, regex
            // match rules (+ /…/), and a quiet `fx` expression entry on the right.
            if (widget.pickedCount == null)
              _ClassScopeFooter(
                classes: detected,
                regexRules: styledRegexRules(widget.styles),
                activeClass: widget.activeClass,
                customized: styledClasses(widget.styles),
                onSelect: widget.onSelectClass,
                hasStyleExpr: widget.hasStyleExpr,
                onStyleExpr: widget.onStyleExpr,
              ),
          ],
        ),
      ),
    );
  }
}

/// Quiet 20px borderless footer along the notebook's bottom edge for composite
/// character-class scopes, regex match scopes (`+/…/`), and `textStyles()` `fx`.
class _ClassScopeFooter extends StatefulWidget {
  const _ClassScopeFooter({
    required this.classes,
    required this.regexRules,
    required this.activeClass,
    required this.customized,
    required this.onSelect,
    required this.hasStyleExpr,
    required this.onStyleExpr,
  });

  final List<TextCharClass> classes;
  final List<String> regexRules;
  final String? activeClass;
  final Set<String> customized;
  final ValueChanged<String?> onSelect;
  final bool hasStyleExpr;
  final VoidCallback? onStyleExpr;

  @override
  State<_ClassScopeFooter> createState() => _ClassScopeFooterState();
}

class _ClassScopeFooterState extends State<_ClassScopeFooter> {
  bool _addingRegex = false;
  bool _regexInvalid = false;
  String _draft = '';

  void _commitRegex(String? said) {
    if (said == null) {
      setState(() {
        _addingRegex = false;
        _regexInvalid = false;
        _draft = '';
      });
      return;
    }
    final trimmed = said.trim();
    if (trimmed.isEmpty) {
      setState(() {
        _addingRegex = false;
        _regexInvalid = false;
        _draft = '';
      });
      return;
    }
    final normalized = normalizeRegexRule(trimmed);
    if (normalized == null) {
      setState(() {
        _draft = trimmed;
        _regexInvalid = true;
      });
      return;
    }
    setState(() {
      _addingRegex = false;
      _regexInvalid = false;
      _draft = '';
    });
    widget.onSelect(normalized);
  }

  @override
  Widget build(BuildContext context) {
    final active = widget.activeClass;
    final shownRegex = <String>[
      ...widget.regexRules,
      if (active != null &&
          isRegexRule(active) &&
          !widget.regexRules.contains(active))
        active,
    ];

    Widget item(
      String? id,
      String label,
      String tip, {
      bool mono = false,
      Key? key,
    }) {
      final selected = active == id;
      final hasRule = id != null && widget.customized.contains(id);
      return Tip(
        tip,
        child: Pressable(
          key: key ?? ValueKey('text:class:${id ?? 'all'}'),
          onTap: () => widget.onSelect(selected && id != null ? null : id),
          builder: (_, hot) {
            final col = selected
                ? Accent.ink
                : (hot ? Grey.g95 : (hasRule ? Grey.g76 : Grey.g63));
            final style = mono
                ? TextStyles.micro(col).copyWith(fontFamily: TextStyles.mono)
                : TextStyles.micro(col);
            return Padding(
              padding: EdgeInsets.symmetric(
                horizontal: Shape.s(3),
                vertical: Shape.s(2),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(label, style: style),
                  if (hasRule)
                    Padding(
                      padding: EdgeInsets.only(left: Shape.s(2)),
                      child: Container(
                        width: 3,
                        height: 3,
                        decoration: BoxDecoration(
                          color: Accent.fill,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      );
    }

    return Container(
      height: Shape.z(20),
      padding: EdgeInsets.symmetric(horizontal: Shape.s(5)),
      decoration: BoxDecoration(
        color: Grey.g10.withValues(alpha: 0.45),
        border: Border(top: BorderSide(color: Grey.g20)),
      ),
      child: Row(
        children: [
          if (_addingRegex)
            Expanded(
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: Shape.s(3)),
                child: TypedField(
                  key: const ValueKey('text:regex:field'),
                  text: _draft,
                  placeholder: r'/\d+/  (Enter / Esc)',
                  style: TextStyles.micro(_regexInvalid ? Role.error : Grey.g95)
                      .copyWith(fontFamily: TextStyles.mono),
                  placeholderStyle: TextStyles.micro(Grey.g44)
                      .copyWith(fontFamily: TextStyles.mono),
                  cursor: WindowTokens.accent,
                  take: true,
                  sayOnLeave: false,
                  escapes: true,
                  onPick: (v) {
                    _draft = v.text;
                    if (_regexInvalid) {
                      setState(() => _regexInvalid = false);
                    }
                  },
                  onDone: _commitRegex,
                ),
              ),
            )
          else ...[
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    item(null, 'All', 'Edit whole layer'),
                    for (final cls in widget.classes)
                      item(cls.id, cls.label, 'Composite rule: ${cls.tip}'),
                    for (final rx in shownRegex)
                      item(
                        rx,
                        rx,
                        'Regex rule: $rx',
                        mono: true,
                        key: ValueKey('text:regex:$rx'),
                      ),
                  ],
                ),
              ),
            ),
            SizedBox(width: Shape.s(4)),
            Tip(
              'Add regex style rule (e.g. /\\d+/ or /sale/i)',
              child: Pressable(
                key: const ValueKey('text:regex:add'),
                onTap: () => setState(() {
                  _addingRegex = true;
                  _regexInvalid = false;
                  _draft = '';
                }),
                builder: (_, hot) => Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: Shape.s(4),
                    vertical: Shape.s(2),
                  ),
                  child: Text(
                    '+ /…/',
                    style: TextStyles.micro(hot ? Grey.g95 : Grey.g63)
                        .copyWith(fontFamily: TextStyles.mono),
                  ),
                ),
              ),
            ),
          ],
          if (widget.onStyleExpr != null) ...[
            SizedBox(width: Shape.s(2)),
            Tip(
              widget.hasStyleExpr
                  ? 'Open textStyles() expression in Code'
                  : 'Drive text_styles with a JS expression',
              child: Pressable(
                key: const ValueKey('text:style:fx'),
                onTap: widget.onStyleExpr,
                builder: (_, hot) {
                  final col = widget.hasStyleExpr
                      ? Accent.ink
                      : (hot ? Grey.g95 : Grey.g63);
                  return Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: Shape.s(3),
                      vertical: Shape.s(2),
                    ),
                    child: Text(
                      'fx',
                      style: TextStyles.micro(col).copyWith(
                        fontFamily: TextStyles.mono,
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Minimal 22px top ruler strip on the notebook: writing direction + alignment on the left,
/// and either the active scope badge + Reset or the universal Wrap control on the right.
class _NotebookRuler extends StatelessWidget {
  const _NotebookRuler({
    required this.doc,
    required this.layer,
    required this.vertical,
    required this.alignIdx,
    required this.wrap,
    required this.wrapCycle,
    required this.scopeLabel,
    required this.canClearScope,
    required this.onClearScope,
    required this.onExitScope,
  });

  final InspectorValues doc;
  final Map<String, Parameter> layer;
  final bool vertical;
  final int alignIdx;
  final int wrap;
  final List<int> wrapCycle;
  final String? scopeLabel;
  final bool canClearScope;
  final VoidCallback onClearScope;
  final VoidCallback onExitScope;

  @override
  Widget build(BuildContext context) {
    final scoped = scopeLabel != null;
    return Container(
      height: Shape.z(22),
      padding: EdgeInsets.symmetric(horizontal: Shape.s(7)),
      decoration: BoxDecoration(
        color: Grey.g10.withValues(alpha: 0.6),
        border: Border(bottom: BorderSide(color: Grey.g20)),
      ),
      child: Row(
        children: [
          if (doc.keys.containsKey(InspectorKey.value('text')) && !scoped) ...[
            _TextKeyframeMark(doc: doc),
            SizedBox(width: Shape.s(6)),
          ],
          if (layer.containsKey('writing') && !scoped)
            _RulerMark(
              key: const ValueKey('text:writing'),
              tip: vertical
                  ? 'Vertical-rl writing — click for horizontal'
                  : 'Horizontal writing — click for vertical-rl',
              active: vertical,
              label: vertical ? 'Vert' : 'Horiz',
              icon: (c, s, col) => _writingArrow(c, s, col, vertical),
              onTap: () =>
                  doc.set(InspectorKey.value('writing'), vertical ? 0 : 1),
            ),
          if (layer.containsKey('align') && !scoped) ...[
            SizedBox(width: Shape.s(6)),
            _AlignRuler(
              alignIdx: alignIdx,
              vertical: vertical,
              onSelect: (i) => doc.set(
                InspectorKey.value('align'),
                const [0.0, 0.5, 1.0][i],
              ),
            ),
          ],
          const Spacer(),
          if (scoped) ...[
            if (canClearScope) ...[
              Tip(
                'Clear style overrides for $scopeLabel',
                child: Pressable(
                  key: const ValueKey('text:scope:reset'),
                  onTap: onClearScope,
                  builder: (_, hot) => Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: Shape.s(4),
                      vertical: Shape.s(1),
                    ),
                    child: Text(
                      'Reset',
                      style: TextStyles.micro(hot ? Grey.g95 : Grey.g63),
                    ),
                  ),
                ),
              ),
              SizedBox(width: Shape.s(4)),
            ],
            Tip(
              'Click to return to whole layer',
              child: Pressable(
                key: const ValueKey('text:scope:exit'),
                tactile: true,
                onTap: onExitScope,
                builder: (_, hot) => Container(
                  key: const ValueKey('text:scope'),
                  padding: EdgeInsets.symmetric(
                    horizontal: Shape.s(5),
                    vertical: Shape.s(1),
                  ),
                  decoration: BoxDecoration(
                    color: Grey.light
                        ? (hot ? Grey.g20 : Grey.g13)
                        : (hot ? Grey.g26 : WindowTokens.raised),
                    borderRadius: Shape.round(3),
                    border: Border.all(
                      color: WindowTokens.segmentEdge,
                      width: 0.5,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        scopeLabel!,
                        style: TextStyles.micro(hot ? Grey.g95 : Accent.ink)
                            .copyWith(fontWeight: FontWeight.w600),
                      ),
                      SizedBox(width: Shape.s(3)),
                      Text(
                        '×',
                        style: TextStyles.micro(hot ? Grey.g95 : Accent.ink),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ] else if (layer.containsKey('wrap'))
            _RulerMark(
              key: const ValueKey('text:wrap'),
              tip: wrap == 0
                  ? 'Wrap: Off — click for Word (keep-all), Char, or Smart wrap'
                  : 'Wrap: ${const ['None', 'Char', 'Word (keep-all)', 'Smart', 'Clip', 'Col'][wrap]} — click to cycle',
              active: wrap != 0,
              label: const [
                'Wrap',
                'Char',
                'Word',
                'Smart',
                'Clip',
                'Col',
              ][wrap],
              icon: (c, s, col) => _marginMarkIcon(c, s, col, wrap != 0),
              onTap: () {
                final at = wrapCycle.indexOf(wrap);
                final next = wrapCycle[(at + 1) % wrapCycle.length];
                doc.set(InspectorKey.value('wrap'), next.toDouble());
              },
            ),
        ],
      ),
    );
  }
}

/// Borderless interactive ruler mark (text + optional tiny vector glyph).
class _TextKeyframeMark extends StatelessWidget {
  const _TextKeyframeMark({required this.doc});

  final InspectorValues doc;

  static final _textId = InspectorKey.value('text');

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
    valueListenable: doc.watch(InspectorKey.keyed(_textId)),
    builder: (context, _, _) {
      final ks = doc.keys[_textId] ?? KeyframeState.off;
      final keyed = ks != KeyframeState.off;
      final atKey = ks == KeyframeState.at;
      return Tip(
        atKey ? 'Remove text keyframe' : 'Keyframe text',
        child: Pressable(
          key: const ValueKey('text:key'),
          onTap: () => doc.setKey(
            _textId,
            atKey ? KeyframeState.anim : KeyframeState.at,
          ),
          builder: (_, hot) => Padding(
            padding: EdgeInsets.symmetric(
              horizontal: Shape.s(2),
              vertical: Shape.s(2),
            ),
            child: Transform.rotate(
              angle: math.pi / 4,
              child: Container(
                width: Shape.z(6),
                height: Shape.z(6),
                decoration: BoxDecoration(
                  color: atKey
                      ? Accent.fill
                      : keyed
                      ? Accent.fill.withValues(alpha: 0.45)
                      : null,
                  border: Border.all(
                    color: atKey || keyed
                        ? Accent.fill
                        : (hot ? Grey.g95 : Grey.g63),
                    width: 1.1,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

class _RulerMark extends StatelessWidget {
  const _RulerMark({
    required this.tip,
    required this.active,
    required this.label,
    required this.onTap,
    this.icon,
    super.key,
  });

  final String tip;
  final bool active;
  final String label;
  final VoidCallback onTap;
  final void Function(Canvas, Size, Color)? icon;

  @override
  Widget build(BuildContext context) => Tip(
    tip,
    child: Pressable(
      onTap: onTap,
      builder: (_, hot) {
        final col = active ? Accent.ink : (hot ? Grey.g95 : Grey.g63);
        return Padding(
          padding: EdgeInsets.symmetric(
            horizontal: Shape.s(2),
            vertical: Shape.s(2),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                CustomPaint(
                  size: const Size(9, 9),
                  painter: Draw((c, s) => icon!(c, s, col), (
                    active,
                    hot,
                    label,
                  )),
                ),
                SizedBox(width: Shape.s(3)),
              ],
              Text(label, style: TextStyles.micro(col)),
            ],
          ),
        );
      },
    ),
  );
}

/// Three direct ruler positions (left / center / right) — tap where you expect
/// the lines to align instead of cycling a button.
class _AlignRuler extends StatelessWidget {
  const _AlignRuler({
    required this.alignIdx,
    required this.vertical,
    required this.onSelect,
  });

  final int alignIdx;
  final bool vertical;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) => Row(
    key: const ValueKey('text:align'),
    mainAxisSize: MainAxisSize.min,
    children: [
      for (var i = 0; i < 3; i++)
        Tip(
          vertical
              ? const ['Align top', 'Align middle', 'Align bottom'][i]
              : const ['Align left', 'Align center', 'Align right'][i],
          child: Pressable(
            key: ValueKey('text:align:$i'),
            onTap: () => onSelect(i),
            builder: (_, hot) {
              final on = i == alignIdx;
              final col = on ? Accent.ink : (hot ? Grey.g91 : Grey.g63);
              return SizedBox(
                width: Shape.z(14),
                height: Shape.z(16),
                child: Center(
                  child: CustomPaint(
                    size: const Size(8, 8),
                    painter: Draw((c, s) => _alignTick(c, s, col, i, on), (
                      on,
                      hot,
                      i,
                    )),
                  ),
                ),
              );
            },
          ),
        ),
    ],
  );
}

/// Draws calm ruled horizontal lines aligned to text rows, plus the right-hand
/// wrap margin rail when Wrap is active.
class _NotebookPaperPainter extends CustomPainter {
  const _NotebookPaperPainter({
    required this.rowStep,
    required this.topInset,
    required this.marginX,
    required this.wrapOn,
    required this.kinsoku,
    required this.draggingMargin,
  });

  final double rowStep;
  final double topInset;
  final double? marginX;
  final bool wrapOn;
  final int kinsoku;
  final bool draggingMargin;

  @override
  void paint(Canvas c, Size s) {
    final rulePaint = Paint()
      ..color = Grey.g26.withValues(alpha: 0.48)
      ..strokeWidth = 0.75;

    // Horizontal notebook lines seated under each text line.
    for (var y = topInset + rowStep - 1.5; y < s.height - 2; y += rowStep) {
      c.drawLine(Offset(6, y), Offset(s.width - 6, y), rulePaint);
    }

    // Right margin rail (shown only when Wrap is active or dragging).
    if (marginX case final mx?) {
      final railCol = draggingMargin
          ? Accent.fill
          : Accent.fill.withValues(alpha: 0.65);
      final p = Paint()
        ..color = railCol
        ..strokeWidth = draggingMargin ? 1.4 : 1.0;
      c.drawLine(Offset(mx, 0), Offset(mx, s.height), p);
      // Subtle kinsoku guard bar near the top of the margin rail.
      if (kinsoku == 1) {
        c.drawLine(
          Offset(mx - 2.5, 4),
          Offset(mx - 2.5, 13),
          Paint()
            ..color = Accent.fill.withValues(alpha: 0.7)
            ..strokeWidth = 1.4
            ..strokeCap = StrokeCap.round,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_NotebookPaperPainter o) =>
      rowStep != o.rowStep ||
      topInset != o.topInset ||
      marginX != o.marginX ||
      wrapOn != o.wrapOn ||
      kinsoku != o.kinsoku ||
      draggingMargin != o.draggingMargin;
}

void _drawPeriodMark(Canvas c, Size s, Color col, {required bool filled}) {
  final center = Offset(s.width * 0.5, s.height * 0.5);
  if (filled) {
    c.drawCircle(center, 4.2, Paint()..color = col.withValues(alpha: 0.16));
  }
  c.drawCircle(
    center,
    2.5,
    Paint()
      ..color = col
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.35,
  );
}

void _writingArrow(Canvas c, Size s, Color col, bool vertical) {
  final p = Paint()
    ..color = col
    ..strokeWidth = 1.15
    ..strokeCap = StrokeCap.round;
  if (!vertical) {
    c
      ..drawLine(
        Offset(1, s.height * 0.5),
        Offset(s.width - 1.2, s.height * 0.5),
        p,
      )
      ..drawLine(
        Offset(s.width - 3.2, s.height * 0.25),
        Offset(s.width - 1, s.height * 0.5),
        p,
      )
      ..drawLine(
        Offset(s.width - 3.2, s.height * 0.75),
        Offset(s.width - 1, s.height * 0.5),
        p,
      );
  } else {
    c
      ..drawLine(
        Offset(s.width * 0.5, 1),
        Offset(s.width * 0.5, s.height - 1.2),
        p,
      )
      ..drawLine(
        Offset(s.width * 0.25, s.height - 3.2),
        Offset(s.width * 0.5, s.height - 1),
        p,
      )
      ..drawLine(
        Offset(s.width * 0.75, s.height - 3.2),
        Offset(s.width * 0.5, s.height - 1),
        p,
      );
  }
}

void _alignTick(Canvas c, Size s, Color col, int idx, bool on) {
  final p = Paint()
    ..color = col
    ..strokeWidth = on ? 1.3 : 1.0
    ..strokeCap = StrokeCap.round;
  if (on) {
    // Small downward tab triangle on the ruler pointing at the chosen edge.
    final path = Path()
      ..moveTo(s.width * 0.2, 1.5)
      ..lineTo(s.width * 0.8, 1.5)
      ..lineTo(s.width * 0.5, s.height - 1.5)
      ..close();
    c.drawPath(path, Paint()..color = col);
    return;
  }
  // Subtle alignment bar preview for inactive ruler stops.
  final x = idx == 0 ? 1.0 : (idx == 1 ? s.width * 0.25 : s.width * 0.45);
  c
    ..drawLine(Offset(1, 2.2), Offset(s.width - 1, 2.2), p)
    ..drawLine(
      Offset(x, s.height - 2.2),
      Offset(x + s.width * 0.45, s.height - 2.2),
      p,
    );
}

void _marginMarkIcon(Canvas c, Size s, Color col, bool on) {
  final p = Paint()
    ..color = col
    ..strokeWidth = 1.1
    ..strokeCap = StrokeCap.round;
  c.drawLine(Offset(s.width - 1.5, 1), Offset(s.width - 1.5, s.height - 1), p);
  if (on) {
    c
      ..drawLine(
        Offset(1, s.height * 0.35),
        Offset(s.width - 3.2, s.height * 0.35),
        p,
      )
      ..drawLine(
        Offset(1, s.height * 0.7),
        Offset(s.width * 0.5, s.height * 0.7),
        p,
      );
  }
}
