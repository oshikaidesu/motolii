// Window-root host for always-on UX telemetry, live trail/friction overlay,
// and red-pen visual feedback capture (shortcuts: Cmd+Shift+. / F8 for Mark,
// Cmd+Shift+/ / F9 for Live Trail).
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/gestures.dart' show PointerHoverEvent, kPrimaryButton;
import 'package:flutter/services.dart'
    show HardwareKeyboard, KeyDownEvent, KeyEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';
import 'package:naked_ui/naked_ui.dart' show NakedTextField;

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/overlays/modal_card.dart' show ModalCard;
import 'package:motolii/widgets/primitives/controls.dart'
    show IconPress, Pressable;
import 'package:motolii/widgets/gestures/ime_guard.dart'
    show ImeGuard, isAnyImeActive;
import 'package:motolii/workspace/feedback/feedback_controller.dart';
import 'package:motolii/workspace/feedback/trail_painter.dart';
import 'package:motolii/workspace/feedback/ux_telemetry.dart';
import 'package:motolii/workspace/feedback/widget_resolver.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/widgets/painting/paint_helpers.dart';

/// Provides [FeedbackController] and [FeedbackHostState] to top-bar buttons.
class FeedbackScope extends InheritedWidget {
  const FeedbackScope({
    super.key,
    required this.controller,
    required this.openMarkMode,
    required super.child,
  });

  final FeedbackController controller;
  final VoidCallback openMarkMode;

  static FeedbackScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<FeedbackScope>();

  @override
  bool updateShouldNotify(FeedbackScope old) => old.controller != controller;
}

/// Wraps the entire window with zero-overhead pointer telemetry, optional live
/// trail/friction visualization, and instant red-pen capture overlay.
class FeedbackHost extends StatefulWidget {
  const FeedbackHost({
    super.key,
    required this.ws,
    required this.isHome,
    required this.child,
    this.persistTelemetry = true,
  });

  final WorkspaceController ws;
  final bool isHome;
  final Widget child;
  final bool persistTelemetry;

  @override
  State<FeedbackHost> createState() => _FeedbackHostState();
}

class _FeedbackHostState extends State<FeedbackHost> {
  final _captureKey = GlobalKey();
  Size _lastSize = Size.zero;
  late final FeedbackController _ctrl = FeedbackController(
    telemetry: UxTelemetry(
      persist: widget.persistTelemetry,
      onResolveTarget: (pos) {
        if (!kDebugMode || !mounted || _lastSize.isEmpty) {
          return (target: null, source: null);
        }
        final resolved = resolveTargetAt(
          context,
          pos,
          _lastSize,
          rootBox: _captureRootBox(),
        );
        return (
          target: resolved.keyLabel ?? resolved.widgetName,
          source: resolved.primarySource.isEmpty
              ? null
              : resolved.primarySource,
        );
      },
    ),
  );
  Timer? _deadClickTimer;
  Timer? _hudTick;
  int _lastRev = -1;
  int? _lastSelected;
  int _downRev = -1;
  int? _downSelected;
  int _downUiSig = 0;
  FocusNode? _downFocus;
  bool _markModalHeld = false;

  @override
  void initState() {
    super.initState();
    _lastRev = widget.ws.rev;
    _lastSelected = widget.ws.selected;
    HardwareKeyboard.instance.addHandler(_handleGlobalKey);
    widget.ws.on[WorkspaceAspect.document]!.addListener(_onDocChanged);
    widget.ws.on[WorkspaceAspect.picked]!.addListener(_onSelectionChanged);
    _ctrl.addListener(_onCtrlChanged);
  }

  @override
  void dispose() {
    if (_markModalHeld) {
      _markModalHeld = false;
      ModalCard.popModal();
    }
    _deadClickTimer?.cancel();
    _hudTick?.cancel();
    HardwareKeyboard.instance.removeHandler(_handleGlobalKey);
    widget.ws.on[WorkspaceAspect.document]!.removeListener(_onDocChanged);
    widget.ws.on[WorkspaceAspect.picked]!.removeListener(_onSelectionChanged);
    _ctrl
      ..removeListener(_onCtrlChanged)
      ..dispose();
    super.dispose();
  }

  void _onCtrlChanged() {
    if (_ctrl.markMode && !_markModalHeld) {
      _markModalHeld = true;
      ModalCard.pushModal();
    } else if (!_ctrl.markMode && _markModalHeld) {
      _markModalHeld = false;
      ModalCard.popModal();
    }
    if (_ctrl.showLiveTrail && _hudTick == null) {
      _hudTick = Timer.periodic(const Duration(milliseconds: 120), (_) {
        if (mounted && _ctrl.showLiveTrail) setState(() {});
      });
    } else if (!_ctrl.showLiveTrail && _hudTick != null) {
      _hudTick?.cancel();
      _hudTick = null;
    }
    if (mounted) setState(() {});
  }

  void _onDocChanged() {
    final rev = widget.ws.rev;
    if (rev == _lastRev) return;
    _lastRev = rev;
    if (!_ctrl.showLiveTrail && !_ctrl.markMode) return;
    final notice = widget.ws.notice ?? '';
    final low = notice.toLowerCase();
    final isUndo = low.startsWith('undone') || low.startsWith('undid');
    _ctrl.telemetry.recordSemantic(
      isUndo ? 'undo' : 'edit',
      zone: 'Workspace',
      detail: notice.isNotEmpty ? notice : 'rev $rev',
    );
  }

  void _onSelectionChanged() {
    final sel = widget.ws.selected;
    if (sel == _lastSelected) return;
    _lastSelected = sel;
    if (!_ctrl.showLiveTrail && !_ctrl.markMode) return;
    final l = widget.ws.layer;
    _ctrl.telemetry.recordSemantic(
      'select_layer',
      zone: 'Timeline',
      detail: l == null ? 'Stage' : '${l.kind.name} "${l.name}"',
    );
  }

  bool _handleGlobalKey(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    final k = HardwareKeyboard.instance;
    final key = event.logicalKey;
    final primary = k.isMetaPressed || k.isControlPressed;

    // Cmd/Ctrl+Shift+. or F8 toggles red-pen feedback capture from any focus state.
    if (key == LogicalKeyboardKey.f8 ||
        (primary && k.isShiftPressed && key == LogicalKeyboardKey.period)) {
      if (_ctrl.markMode) {
        _ctrl.exitMarkMode();
      } else {
        unawaited(_ctrl.enterMarkMode(_captureKey));
      }
      return true;
    }

    // Cmd/Ctrl+Shift+/ or F9 toggles the live UX trail & friction heatmap.
    if (key == LogicalKeyboardKey.f9 ||
        (primary && k.isShiftPressed && key == LogicalKeyboardKey.slash)) {
      _ctrl.toggleLiveTrail();
      return true;
    }

    if (_ctrl.markMode) {
      if (key == LogicalKeyboardKey.escape && !isAnyImeActive()) {
        if (_ctrl.editingMarkId != null) {
          _ctrl.setEditingMark(null);
        } else {
          _ctrl.exitMarkMode();
        }
        return true;
      }
      if (primary &&
          (key == LogicalKeyboardKey.enter ||
              key == LogicalKeyboardKey.numpadEnter)) {
        final size = MediaQuery.maybeSizeOf(context) ?? Size.zero;
        unawaited(
          _ctrl.exportBundle(
            ws: widget.ws,
            windowSize: size,
            isHome: widget.isHome,
          ),
        );
        return true;
      }
      if (primary &&
          key == LogicalKeyboardKey.keyZ &&
          _ctrl.editingMarkId == null) {
        _ctrl.undoMark();
        return true;
      }
    }
    return false;
  }

  RenderBox? _captureRootBox() {
    final ro = _captureKey.currentContext?.findRenderObject();
    return ro is RenderBox && ro.attached && ro.hasSize ? ro : null;
  }

  void _onPointerDown(PointerDownEvent e, Size size) {
    if (_ctrl.markMode || !_ctrl.showLiveTrail) return;
    _downRev = widget.ws.rev;
    _downSelected = widget.ws.selected;
    _downUiSig = _uiStateSignature();
    _downFocus = FocusManager.instance.primaryFocus;
    final pos = e.localPosition;
    final target = kDebugMode
        ? resolveTargetAt(context, pos, size, rootBox: _captureRootBox())
        : null;
    _ctrl.telemetry.recordPointerDown(
      pos,
      size,
      docRev: widget.ws.rev,
      selectedLayer: widget.ws.selected,
      target: target == null
          ? classifyWindowZone(pos, size)
          : (target.keyLabel ?? target.widgetName),
      source: target == null || target.primarySource.isEmpty
          ? null
          : target.primarySource,
    );
  }

  void _onPointerMove(PointerMoveEvent e, Size size) {
    if (_ctrl.markMode || !_ctrl.showLiveTrail) return;
    _ctrl.telemetry.recordPointerMove(
      e.localPosition,
      size,
      down: e.buttons != 0,
    );
  }

  void _onPointerHover(PointerHoverEvent e, Size size) {
    if (_ctrl.markMode || !_ctrl.showLiveTrail) return;
    _ctrl.telemetry.recordPointerMove(e.localPosition, size, down: false);
  }

  int _uiStateSignature() {
    final ws = widget.ws;
    return Object.hash(
      ws.frame,
      ws.playing,
      ws.selection.revision,
      Object.hashAllUnordered(ws.keys),
      Object.hashAllUnordered(ws.stretches),
      Object.hashAllUnordered(ws.many),
      Object.hashAllUnordered(ws.view.entries.map((e) => (e.key, e.value))),
      Object.hashAllUnordered(
        ws.foldedAway.entries.map((e) => (e.key, e.value)),
      ),
      Object.hashAll([for (final l in ws.layers) ws.lanesOpen(l.id)]),
    );
  }

  void _onPointerUp(PointerUpEvent e, Size size) {
    if (_ctrl.markMode || !_ctrl.showLiveTrail) return;
    final pos = e.localPosition;
    // Compare against the state snapshotted on pointer DOWN so interactions that
    // take effect immediately on pointerDown (ruler seek, keyframe pick, bar select)
    // are never falsely reported as dead clicks.
    final beforeRev = _downRev >= 0 ? _downRev : widget.ws.rev;
    final beforeSel = _downSelected ?? widget.ws.selected;
    final beforeUi = _downUiSig;
    final beforeFocus = _downFocus ?? FocusManager.instance.primaryFocus;
    final wasClick = _ctrl.telemetry.recordPointerUp(
      pos,
      size,
      docRev: widget.ws.rev,
      selectedLayer: widget.ws.selected,
    );
    if (!wasClick) return;
    final target = kDebugMode
        ? resolveTargetAt(context, pos, size, rootBox: _captureRootBox())
        : null;
    // Do not flag the feedback toolbar/toggle buttons themselves as dead clicks.
    final k = target?.keyLabel ?? '';
    if (k == 'ws-ux-trail' ||
        k == 'ws-ux-trail-clear' ||
        k == 'ws-feedback-mark' ||
        k.startsWith('feedback-')) {
      return;
    }
    final zone = classifyWindowZone(pos, size);
    _deadClickTimer?.cancel();
    _deadClickTimer = Timer(const Duration(milliseconds: 240), () {
      if (!mounted || _ctrl.markMode) return;
      _ctrl.telemetry.checkDeadClick(
        pos: pos,
        zone: zone,
        beforeRev: beforeRev,
        afterRev: widget.ws.rev,
        beforeSelected: beforeSel,
        afterSelected: widget.ws.selected,
        focusChanged: FocusManager.instance.primaryFocus != beforeFocus,
        stateChanged: _uiStateSignature() != beforeUi,
        target: target == null ? zone : (target.keyLabel ?? target.widgetName),
        source: target == null || target.primarySource.isEmpty
            ? null
            : target.primarySource,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    return FeedbackScope(
      controller: _ctrl,
      openMarkMode: () => unawaited(_ctrl.enterMarkMode(_captureKey)),
      child: LayoutBuilder(
        builder: (context, box) {
          final size = _lastSize = box.biggest;
          return Stack(
            children: [
              Listener(
                behavior: HitTestBehavior.translucent,
                onPointerDown: (e) => _onPointerDown(e, size),
                onPointerMove: (e) => _onPointerMove(e, size),
                onPointerHover: (e) => _onPointerHover(e, size),
                onPointerUp: (e) => _onPointerUp(e, size),
                child: RepaintBoundary(key: _captureKey, child: widget.child),
              ),
              if (_ctrl.showLiveTrail && !_ctrl.markMode) ...[
                Positioned.fill(
                  child: IgnorePointer(
                    child: CustomPaint(
                      painter: UxTrailPainter(
                        trail: _ctrl.telemetry.trail,
                        frictions: _ctrl.telemetry.summarize().frictions,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: Shape.s(12),
                  bottom: Shape.s(12),
                  child: _LiveTrailHud(
                    controller: _ctrl,
                    onMark: () => unawaited(_ctrl.enterMarkMode(_captureKey)),
                  ),
                ),
              ],
              if (widget.isHome && !_ctrl.markMode)
                Positioned(
                  bottom: Shape.s(14),
                  left: 0,
                  right: 0,
                  child: Center(
                    child: Container(
                      padding: EdgeInsets.symmetric(
                        horizontal: Shape.s(8),
                        vertical: Shape.s(4),
                      ),
                      decoration: BoxDecoration(
                        color: WindowTokens.card.withValues(alpha: 0.94),
                        borderRadius: Shape.round(999),
                        border: Border.all(color: WindowTokens.line),
                        boxShadow: WindowTokens.lift,
                      ),
                      child: const TopBarFeedbackControls(),
                    ),
                  ),
                ),
              if (_ctrl.markMode)
                Positioned.fill(
                  child: _MarkCanvasOverlay(
                    controller: _ctrl,
                    ws: widget.ws,
                    isHome: widget.isHome,
                    windowSize: size,
                    captureRootBox: _captureRootBox,
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

/// Top-bar controls for opening red-pen feedback and toggling live UX trails.
class TopBarFeedbackControls extends StatelessWidget {
  const TopBarFeedbackControls({super.key});

  @override
  Widget build(BuildContext context) {
    final scope = FeedbackScope.maybeOf(context);
    if (scope == null) return const SizedBox.shrink();
    final ctrl = scope.controller;
    return ListenableBuilder(
      listenable: ctrl,
      builder: (context, _) {
        final hasFriction = ctrl.telemetry.frictions.isNotEmpty;
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconPress(
              (c) => glyph(
                13,
                (cv, s) => _drawTrailGlyph(
                  cv,
                  s,
                  ctrl.showLiveTrail ? WindowTokens.accent : c,
                  dot: hasFriction ? WindowTokens.alert : null,
                ),
                (c, ctrl.showLiveTrail, hasFriction),
              ),
              key: const ValueKey('ws-ux-trail'),
              tip: 'UX Trail & Hesitation Heatmap (⌘⇧/ · F9)',
              onTap: ctrl.toggleLiveTrail,
              size: Shape.z(24),
              rest: ctrl.showLiveTrail
                  ? WindowTokens.well
                  : DarkGrey.transparent,
              ink: Grey.g63,
            ),
            if (ctrl.showLiveTrail || hasFriction) ...[
              SizedBox(width: Shape.s(2)),
              Pressable(
                key: const ValueKey('ws-ux-trail-clear'),
                tip: 'UX軌跡と赤丸マーカーを消去',
                onTap: ctrl.clearTrail,
                builder: (_, hot) => Container(
                  height: Shape.z(20),
                  padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: hot ? WindowTokens.raised : WindowTokens.well,
                    borderRadius: Shape.round(999),
                  ),
                  child: Text(
                    '× 軌跡消去',
                    style: TextStyles.micro(hot ? Grey.g95 : Grey.g63),
                  ),
                ),
              ),
            ],
            SizedBox(width: Shape.s(4)),
            Pressable(
              key: const ValueKey('ws-feedback-mark'),
              tip: '赤ペンでUIフィードバックを描く (⌘⇧. · F8)',
              onTap: scope.openMarkMode,
              builder: (_, hot) => Container(
                height: Shape.z(22),
                padding: EdgeInsets.symmetric(horizontal: Shape.s(8)),
                decoration: BoxDecoration(
                  color: ctrl.markMode
                      ? WindowTokens.alert
                      : (hot
                            ? WindowTokens.alert.withValues(alpha: 0.22)
                            : WindowTokens.alert.withValues(alpha: 0.12)),
                  borderRadius: Shape.round(999),
                  border: Border.all(
                    color: ctrl.markMode
                        ? WindowTokens.alert
                        : WindowTokens.alert.withValues(alpha: 0.55),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    glyph(
                      12,
                      (cv, s) => _drawMarkGlyph(
                        cv,
                        s,
                        ctrl.markMode ? DarkGrey.g100 : WindowTokens.alert,
                      ),
                      (ctrl.markMode, hot),
                    ),
                    SizedBox(width: Shape.s(4)),
                    Text(
                      '赤ペン',
                      style: TextStyles.micro(
                        ctrl.markMode ? DarkGrey.g100 : Grey.g95,
                      ).copyWith(fontWeight: FontWeight.w700),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _LiveTrailHud extends StatelessWidget {
  const _LiveTrailHud({required this.controller, required this.onMark});

  final FeedbackController controller;
  final VoidCallback onMark;

  @override
  Widget build(BuildContext context) {
    final s = controller.telemetry.summarize();
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: Shape.s(10),
        vertical: Shape.s(6),
      ),
      decoration: BoxDecoration(
        color: WindowTokens.card.withValues(alpha: 0.94),
        borderRadius: Shape.round(8),
        border: Border.all(color: WindowTokens.line),
        boxShadow: WindowTokens.lift,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              color: s.frictions.isEmpty
                  ? WindowTokens.accent
                  : WindowTokens.alert,
              shape: BoxShape.circle,
            ),
          ),
          SizedBox(width: Shape.s(6)),
          Text(
            'UX Trail · ${(s.totalTravelPx / 1000).toStringAsFixed(1)}k px · '
            '${s.zoneCrossings} jumps · ${s.frictions.length} friction',
            style: TextStyles.micro(Grey.g91),
          ),
          SizedBox(width: Shape.s(8)),
          _HudAction('Mark', onMark, accent: true),
          SizedBox(width: Shape.s(4)),
          _HudAction('Clear', controller.clearTrail),
          SizedBox(width: Shape.s(4)),
          _HudAction('Hide', controller.toggleLiveTrail),
        ],
      ),
    );
  }
}

class _HudAction extends StatelessWidget {
  const _HudAction(this.label, this.onTap, {this.accent = false});

  final String label;
  final VoidCallback onTap;
  final bool accent;

  @override
  Widget build(BuildContext context) => Pressable(
    onTap: onTap,
    builder: (_, hot) => Container(
      padding: EdgeInsets.symmetric(
        horizontal: Shape.s(6),
        vertical: Shape.s(2),
      ),
      decoration: BoxDecoration(
        color: accent
            ? (hot ? WindowTokens.accentHot : WindowTokens.accent)
            : (hot ? WindowTokens.raised : WindowTokens.well),
        borderRadius: Shape.round(4),
      ),
      child: Text(
        label,
        style: TextStyles.micro(
          accent ? WindowTokens.onAccent : (hot ? Grey.g95 : Grey.g76),
        ).copyWith(fontWeight: FontWeight.w600),
      ),
    ),
  );
}

class _MarkCanvasOverlay extends StatefulWidget {
  const _MarkCanvasOverlay({
    required this.controller,
    required this.ws,
    required this.isHome,
    required this.windowSize,
    required this.captureRootBox,
  });

  final FeedbackController controller;
  final WorkspaceController ws;
  final bool isHome;
  final Size windowSize;
  final RenderBox? Function() captureRootBox;

  @override
  State<_MarkCanvasOverlay> createState() => _MarkCanvasOverlayState();
}

class _MarkCanvasOverlayState extends State<_MarkCanvasOverlay> {
  final List<Offset> _draft = [];
  int? _hoveredMarkId;
  ResolvedTarget? _hoverTarget;

  FeedbackController get _ctrl => widget.controller;

  void _onDown(PointerDownEvent e) {
    if (e.buttons != kPrimaryButton) return;
    // Check if user clicked an existing numbered pin badge to edit its note.
    for (final m in _ctrl.marks.reversed) {
      if ((e.localPosition - m.badgeAnchor).distance <= 15) {
        _ctrl.setEditingMark(m.id);
        return;
      }
    }
    _ctrl.setEditingMark(null);
    setState(() {
      _draft
        ..clear()
        ..add(e.localPosition);
    });
  }

  void _onMove(PointerMoveEvent e) {
    if (_draft.isEmpty) return;
    setState(() {
      if (_ctrl.tool == FeedbackTool.pen) {
        if ((e.localPosition - _draft.last).distance >= 2.5) {
          _draft.add(e.localPosition);
        }
      } else {
        if (_draft.length == 1) {
          _draft.add(e.localPosition);
        } else {
          _draft[1] = e.localPosition;
        }
      }
    });
  }

  void _onUp(PointerUpEvent e) {
    if (_draft.isEmpty) return;
    final pts = List<Offset>.of(_draft);
    if (pts.length == 1) pts.add(e.localPosition);
    _draft.clear();

    // Sample the target at the mark's center (or arrowhead tip for arrows).
    final samplePoint = _ctrl.tool == FeedbackTool.arrow
        ? pts.last
        : Rect.fromPoints(pts.first, pts.last).center;
    final target = resolveTargetAt(
      context,
      samplePoint,
      widget.windowSize,
      rootBox: widget.captureRootBox(),
    );
    _ctrl.addMark(tool: _ctrl.tool, points: pts, target: target);
    setState(() {});
  }

  void _onHover(PointerHoverEvent e) {
    int? hit;
    for (final m in _ctrl.marks.reversed) {
      if ((e.localPosition - m.badgeAnchor).distance <= 16) {
        hit = m.id;
        break;
      }
    }
    final target = resolveTargetAt(
      context,
      e.localPosition,
      widget.windowSize,
      rootBox: widget.captureRootBox(),
    );
    if (hit != _hoveredMarkId ||
        target.compactSummary != _hoverTarget?.compactSummary) {
      setState(() {
        _hoveredMarkId = hit;
        _hoverTarget = target;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final summary = _ctrl.telemetry.summarize();
    final editingMark = _ctrl.editingMarkId == null
        ? null
        : _ctrl.marks.where((m) => m.id == _ctrl.editingMarkId).firstOrNull;

    return Stack(
      children: [
        // Frozen snapshot keeps hover menus and transient states intact.
        if (_ctrl.frozenFrame case final img?)
          Positioned.fill(
            child: RawImage(
              image: img,
              fit: BoxFit.fill,
              filterQuality: FilterQuality.medium,
            ),
          ),
        // Subtle red frame around window edge signals active mark mode.
        Positioned.fill(
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border.all(
                  color: WindowTokens.alert.withValues(alpha: 0.75),
                  width: 2,
                ),
              ),
            ),
          ),
        ),
        if (_ctrl.includeTrailInMark)
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(
                painter: UxTrailPainter(
                  trail: _ctrl.telemetry.trail,
                  frictions: summary.frictions,
                ),
              ),
            ),
          ),
        // Drawing surface.
        Positioned.fill(
          child: MouseRegion(
            cursor: SystemMouseCursors.precise,
            onHover: _onHover,
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: _onDown,
              onPointerMove: _onMove,
              onPointerUp: _onUp,
              child: CustomPaint(
                painter: FeedbackMarksPainter(
                  marks: _ctrl.marks,
                  draftTool: _draft.isEmpty ? null : _ctrl.tool,
                  draftPoints: _draft,
                  hoveredMarkId: _hoveredMarkId,
                ),
              ),
            ),
          ),
        ),
        // Floating top toolbar.
        Positioned(
          top: Shape.s(12),
          left: 0,
          right: 0,
          child: Center(
            child: _MarkToolbar(
              controller: _ctrl,
              frictionCount: summary.frictions.length,
              onExport: () => _ctrl.exportBundle(
                ws: widget.ws,
                windowSize: widget.windowSize,
                isHome: widget.isHome,
              ),
            ),
          ),
        ),
        // Bottom live target inspector bar (shows exact widget + source line under cursor).
        if (_hoverTarget case final ht?)
          Positioned(
            bottom: Shape.s(12),
            left: 0,
            right: 0,
            child: Center(
              child: IgnorePointer(
                child: Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: Shape.s(10),
                    vertical: Shape.s(5),
                  ),
                  decoration: BoxDecoration(
                    color: WindowTokens.card.withValues(alpha: 0.94),
                    borderRadius: Shape.round(6),
                    border: Border.all(color: WindowTokens.line),
                  ),
                  child: Text(
                    'Target: ${ht.compactSummary}',
                    style: TextStyles.micro(Grey.g91),
                  ),
                ),
              ),
            ),
          ),
        // Inline note editor anchored beside the active numbered pin.
        if (editingMark != null)
          _MarkNotePopover(
            key: ValueKey('feedback-note-${editingMark.id}'),
            mark: editingMark,
            windowSize: widget.windowSize,
            onChanged: (v) => _ctrl.updateMarkNote(editingMark.id, v),
            onDelete: () => _ctrl.removeMark(editingMark.id),
            onDone: () => _ctrl.setEditingMark(null),
          ),
      ],
    );
  }
}

class _MarkToolbar extends StatelessWidget {
  const _MarkToolbar({
    required this.controller,
    required this.frictionCount,
    required this.onExport,
  });

  final FeedbackController controller;
  final int frictionCount;
  final VoidCallback onExport;

  @override
  Widget build(BuildContext context) {
    Widget toolBtn(FeedbackTool t, String label) {
      final on = controller.tool == t;
      return Pressable(
        key: ValueKey('feedback-tool-${t.name}'),
        onTap: () => controller.tool = t,
        builder: (_, hot) => Container(
          height: Shape.z(24),
          padding: EdgeInsets.symmetric(horizontal: Shape.s(8)),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: on
                ? WindowTokens.alert
                : (hot ? WindowTokens.raised : WindowTokens.well),
            borderRadius: Shape.round(5),
          ),
          child: Text(
            label,
            style: TextStyles.micro(
              on ? DarkGrey.g100 : (hot ? Grey.g95 : Grey.g76),
            ).copyWith(fontWeight: on ? FontWeight.w700 : FontWeight.w500),
          ),
        ),
      );
    }

    return Container(
      key: const ValueKey('feedback-toolbar'),
      padding: EdgeInsets.symmetric(
        horizontal: Shape.s(8),
        vertical: Shape.s(6),
      ),
      decoration: BoxDecoration(
        color: WindowTokens.card.withValues(alpha: 0.96),
        borderRadius: Shape.round(9),
        border: Border.all(color: WindowTokens.line),
        boxShadow: WindowTokens.lift,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          toolBtn(FeedbackTool.circle, 'Circle'),
          SizedBox(width: Shape.s(4)),
          toolBtn(FeedbackTool.box, 'Box'),
          SizedBox(width: Shape.s(4)),
          toolBtn(FeedbackTool.arrow, 'Arrow'),
          SizedBox(width: Shape.s(4)),
          toolBtn(FeedbackTool.pen, 'Pen'),
          SizedBox(width: Shape.s(8)),
          Container(width: 1, height: Shape.z(16), color: WindowTokens.line),
          SizedBox(width: Shape.s(8)),
          Pressable(
            key: const ValueKey('feedback-toggle-trail'),
            onTap: controller.toggleTrailInMark,
            builder: (_, hot) => Container(
              height: Shape.z(24),
              padding: EdgeInsets.symmetric(horizontal: Shape.s(8)),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: controller.includeTrailInMark
                    ? WindowTokens.raised
                    : (hot ? WindowTokens.well : DarkGrey.transparent),
                borderRadius: Shape.round(5),
              ),
              child: Text(
                'Trail${frictionCount > 0 ? ' ($frictionCount)' : ''}',
                style: TextStyles.micro(
                  controller.includeTrailInMark ? Grey.g95 : Grey.g56,
                ),
              ),
            ),
          ),
          SizedBox(width: Shape.s(4)),
          Pressable(
            key: const ValueKey('feedback-clear-trail'),
            onTap: controller.clearTrail,
            builder: (_, hot) => Container(
              height: Shape.z(24),
              padding: EdgeInsets.symmetric(horizontal: Shape.s(7)),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: hot ? WindowTokens.raised : DarkGrey.transparent,
                borderRadius: Shape.round(5),
              ),
              child: Text(
                'Clear Trail',
                style: TextStyles.micro(hot ? Grey.g95 : Grey.g56),
              ),
            ),
          ),
          SizedBox(width: Shape.s(4)),
          Pressable(
            key: const ValueKey('feedback-undo'),
            onTap: controller.marks.isEmpty ? null : controller.undoMark,
            builder: (_, hot) => Container(
              height: Shape.z(24),
              padding: EdgeInsets.symmetric(horizontal: Shape.s(7)),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: hot ? WindowTokens.raised : DarkGrey.transparent,
                borderRadius: Shape.round(5),
              ),
              child: Text(
                'Undo',
                style: TextStyles.micro(
                  controller.marks.isEmpty
                      ? Grey.g38
                      : (hot ? Grey.g95 : Grey.g76),
                ),
              ),
            ),
          ),
          SizedBox(width: Shape.s(6)),
          Pressable(
            key: const ValueKey('feedback-export'),
            onTap: controller.exporting ? null : onExport,
            builder: (_, hot) => Container(
              height: Shape.z(24),
              padding: EdgeInsets.symmetric(horizontal: Shape.s(10)),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: hot ? WindowTokens.accentHot : WindowTokens.accent,
                borderRadius: Shape.round(5),
              ),
              child: Text(
                controller.exporting
                    ? 'Saving…'
                    : 'Copy & Save (${controller.marks.length})',
                style: TextStyles.micro(WindowTokens.onAccent)
                    .copyWith(fontWeight: FontWeight.w700),
              ),
            ),
          ),
          SizedBox(width: Shape.s(4)),
          Pressable(
            key: const ValueKey('feedback-close'),
            onTap: controller.exitMarkMode,
            builder: (_, hot) => Container(
              height: Shape.z(24),
              padding: EdgeInsets.symmetric(horizontal: Shape.s(7)),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: hot ? WindowTokens.raised : DarkGrey.transparent,
                borderRadius: Shape.round(5),
              ),
              child: Text(
                'Esc',
                style: TextStyles.micro(hot ? Grey.g95 : Grey.g56),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MarkNotePopover extends StatefulWidget {
  const _MarkNotePopover({
    super.key,
    required this.mark,
    required this.windowSize,
    required this.onChanged,
    required this.onDelete,
    required this.onDone,
  });

  final FeedbackMark mark;
  final Size windowSize;
  final ValueChanged<String> onChanged;
  final VoidCallback onDelete;
  final VoidCallback onDone;

  @override
  State<_MarkNotePopover> createState() => _MarkNotePopoverState();
}

class _MarkNotePopoverState extends State<_MarkNotePopover> {
  late final TextEditingController _text = TextEditingController(
    text: widget.mark.note,
  );
  late final _ime = ImeGuard(controller: _text);
  late final FocusNode _focus = FocusNode(onKeyEvent: _onKey);

  @override
  void initState() {
    super.initState();
    _text.addListener(() => widget.onChanged(_text.text));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _ime.dispose();
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (_ime.consumeIfActive()) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      widget.onDone();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      widget.onDone();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    const popW = 280.0;
    const popH = 92.0;
    final anchor = widget.mark.badgeAnchor + const Offset(18, -6);
    final left = anchor.dx
        .clamp(10.0, math.max(10.0, widget.windowSize.width - popW - 10))
        .toDouble();
    final top = anchor.dy
        .clamp(54.0, math.max(54.0, widget.windowSize.height - popH - 46))
        .toDouble();
    final t = widget.mark.target;

    return Positioned(
      left: left,
      top: top,
      width: popW,
      child: Container(
        padding: EdgeInsets.all(Shape.s(8)),
        decoration: BoxDecoration(
          color: WindowTokens.card,
          borderRadius: Shape.round(8),
          border: Border.all(color: WindowTokens.alert.withValues(alpha: 0.7)),
          boxShadow: WindowTokens.lift,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '#${widget.mark.id} ${t.compactSummary}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyles.micro(Grey.g63),
                  ),
                ),
                SizedBox(width: Shape.s(6)),
                Pressable(
                  onTap: widget.onDelete,
                  builder: (_, hot) => Text(
                    'Delete',
                    style: TextStyles.micro(
                      hot ? WindowTokens.alert : Grey.g56,
                    ),
                  ),
                ),
              ],
            ),
            SizedBox(height: Shape.s(6)),
            Container(
              padding: EdgeInsets.symmetric(
                horizontal: Shape.s(8),
                vertical: Shape.s(6),
              ),
              decoration: BoxDecoration(
                color: WindowTokens.well,
                borderRadius: Shape.round(5),
                border: Border.all(color: WindowTokens.line),
              ),
              child: NakedTextField(
                key: ValueKey('feedback-note-input-${widget.mark.id}'),
                controller: _text,
                focusNode: _focus,
                style: TextStyles.name(Grey.g95),
                cursorColor: WindowTokens.accent,
                cursorWidth: 1.5,
                maxLines: 2,
                builder: (_, field, editable) => Stack(
                  alignment: Alignment.centerLeft,
                  children: [
                    if (!field.hasText)
                      IgnorePointer(
                        child: Text(
                          '何が変？ (Enterで確定 / ⌘↵で出力)',
                          style: TextStyles.label(Grey.g44),
                        ),
                      ),
                    editable,
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

void _drawMarkGlyph(Canvas canvas, Size s, Color color) {
  final p = Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.4
    ..strokeCap = StrokeCap.round;
  final r = Rect.fromLTWH(1.5, 1.5, s.width - 3, s.height - 3);
  canvas.drawOval(r, p);
  canvas.drawCircle(s.center(Offset.zero), 2.0, Paint()..color = color);
}

void _drawTrailGlyph(Canvas canvas, Size s, Color color, {Color? dot}) {
  final p = Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.4
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;
  final path = Path()
    ..moveTo(1.5, s.height - 2.5)
    ..cubicTo(
      s.width * 0.35,
      1.5,
      s.width * 0.65,
      s.height - 1.5,
      s.width - 2.0,
      2.5,
    );
  canvas.drawPath(path, p);
  if (dot != null) {
    canvas.drawCircle(Offset(s.width - 2, 2), 2.3, Paint()..color = dot);
  }
}
