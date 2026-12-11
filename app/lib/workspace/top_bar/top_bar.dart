// The app's top bar: wordmark, project name, selected layer, size, light or dark mode, and the Render button.
import 'package:motolii/workspace/commands/command_keys.dart' show keysOf;
import 'package:motolii/workspace/commands/keymap.dart' show CommandIntent;
import 'package:motolii/workspace/feedback/feedback_overlay.dart'
    show TopBarFeedbackControls;
import 'package:motolii/workspace/top_bar/render_button.dart';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/services.dart' show HardwareKeyboard;
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/skin_parts.dart';
import 'package:motolii/skin/theme.dart' show ColorTheme;
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/io/disk.dart' show modifiedOf;
import 'package:motolii/storage/project/flutter_reload.dart'
    show triggerFlutterReload;
import 'package:motolii/storage/io/window_shade.dart' show syncWindowShade;
import 'package:motolii/widgets/overlays/tip.dart' show Tip;
import 'package:motolii/widgets/painting/app_glyphs.dart';
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/widgets/primitives/controls.dart'
    show Badge, Chip, ChipLook, IconPress, Pressable;
import 'package:motolii/workspace/top_bar/saved_display.dart';
import 'package:motolii/workspace/state/document/document_writes.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/commands/undo_step_name.dart'
    show undoStepName;
import 'package:motolii/workspace/top_bar/size_chip.dart';
import 'package:motolii/workspace/top_bar/workspace_switch.dart';
import 'package:motolii/workspace/top_bar/zoom_readout.dart';
import 'package:motolii/widgets/painting/paint_helpers.dart';
import 'package:motolii/workspace/workspace.dart' show WorkspaceState;

class TopBar extends StatelessWidget {
  const TopBar({super.key, this.settingsOpen});

  /// Optional override for the Settings button's active state (tests/goldens).
  final bool? settingsOpen;

  @override
  Widget build(BuildContext context) {
    // The names and the length it shows are structure: a value dragged leaves the bar alone.
    final ws = WorkspaceScope.of(context, {
      WorkspaceAspect.animating,
      WorkspaceAspect.structure,
      WorkspaceAspect.picked,
    });
    return Container(
      color: WindowTokens.body,
      padding: EdgeInsets.symmetric(horizontal: Shape.s(10)),
      child: Row(
        children: [
          const _Wordmark(),
          SizedBox(width: Shape.s(8)),
          Container(
            width: 1,
            height: Shape.z(14),
            color: WindowTokens.hairline,
          ),
          SizedBox(width: Shape.s(8)),
          IconPress(
            (c) => Glyph(AppGlyphs.plus, size: Shape.z(12), color: c),
            key: const ValueKey('ws-new-project'),
            tip: 'New Project',
            keys: keysOf(context, 'file.new'),
            size: Shape.z(22),
            rest: WindowTokens.well,
            ink: Grey.g76,
            onTap: () => Actions.maybeInvoke(
              context,
              const CommandIntent('file.new', false),
            ),
          ),
          SizedBox(width: Shape.s(6)),
          const _UndoRedo(),
          SizedBox(width: Shape.s(12)),
          Expanded(
            child: LayoutBuilder(
              builder: (_, box) {
                final showFps = box.maxWidth >= Shape.z(260);
                final showDur = box.maxWidth >= Shape.z(330);
                return Row(
                  children: [
                    Flexible(
                      child: Text(
                        ws.document ?? '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyles.name(Grey.g95)
                            .copyWith(fontWeight: FontWeight.w600),
                      ),
                    ), // A long name is cut off with an ellipsis so the bar keeps its layout.
                    SizedBox(width: Shape.s(8)),
                    Glyph(AppGlyphs.chevron, size: Shape.z(9), color: Grey.g44),
                    SizedBox(width: Shape.s(8)),
                    Flexible(
                      child: Text(
                        ws.many.length > 1
                            ? '${ws.many.length} layers'
                            : (ws.layer?.name ?? 'Stage'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyles.name(Grey.g76),
                      ),
                    ),
                    SizedBox(width: Shape.s(10)),
                    const SizeChip(),
                    if (showFps) ...[
                      SizedBox(width: Shape.s(4)),
                      Tip(
                        'Frame rate (Document Settings)',
                        child: Chip(
                          label: '${ws.composition.frameRate} fps',
                          onTap: () =>
                              ws.requests.sizeBoxRequested.value = true,
                          look: ChipLook.readout(ink: Grey.g76),
                        ),
                      ),
                    ],
                    if (showDur) ...[
                      SizedBox(width: Shape.s(4)),
                      Tip(
                        'Composition duration',
                        child: Chip(
                          label: ws.timecode(ws.composition.duration),
                          look: ChipLook.readout(ink: Grey.g76),
                        ),
                      ),
                    ],
                    if (ws.animating) ...[
                      SizedBox(width: Shape.s(8)),
                      Chip(
                        label: box.maxWidth >= Shape.z(440)
                            ? 'REC · Animate all'
                            : 'REC',
                        dot: WindowTokens.alert,
                        onTap: () => ws.animating = false,
                        look: ChipLook.readout(ink: WindowTokens.alert),
                      ),
                    ],
                  ],
                );
              },
            ),
          ),
          SizedBox(width: Shape.s(8)),
          const WorkspaceSwitch(),
          SizedBox(width: Shape.s(10)),
          const ZoomReadout(),
          const _ShadeSwitch(),
          _SettingsButton(openOverride: settingsOpen),
          const TopBarFeedbackControls(),
          if (kDebugMode) const _ReloadButton(),
          SizedBox(width: Shape.s(10)),
          const _Saved(),
          SizedBox(width: Shape.s(12)),
          const RenderButton(),
        ],
      ),
    );
  }
}

/// A square lime block with the wordmark in it: the poster's own manner, used once.
/// Pressing it opens the home screen (file.home).
class _Wordmark extends StatelessWidget {
  const _Wordmark();
  @override
  Widget build(BuildContext context) => Pressable(
    key: const ValueKey('ws-home'),
    tip: 'Projects Home',
    keys: keysOf(context, 'file.home'),
    onTap: () =>
        Actions.maybeInvoke(context, const CommandIntent('file.home', false)),
    builder: (context, hot) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Badge(
          hot ? WindowTokens.accentHot : WindowTokens.accent,
          size: Shape.z(22),
          radius: Radius.zero,
          child: Text(
            'M',
            style: TextStyles.title(WindowTokens.onAccent).copyWith(
              fontSize: TextStyles.px(14),
              fontWeight: FontWeight.w900,
              height: 1,
            ),
          ),
        ),
        SizedBox(width: Shape.s(8)),
        Text(
          'Motolii',
          style: TextStyles.title(hot ? Grey.g100 : Grey.g95).copyWith(
            fontSize: TextStyles.px(14),
            fontWeight: FontWeight.w800,
            letterSpacing: -.2,
          ),
        ),
      ],
    ),
  );
}

class _UndoRedo extends StatelessWidget {
  const _UndoRedo();
  @override
  Widget build(BuildContext context) {
    final ws = WorkspaceScope.of(context, const {WorkspaceAspect.document});
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final flip in [false, true])
          IconPress(
            (c) => Transform.flip(
              flipX: flip,
              child: CustomPaint(
                size: const Size(12, 10),
                painter: Draw((cv, s) => _drawUndo(cv, s, c), c),
              ),
            ),
            key: ValueKey(flip ? 'ws-redo' : 'ws-undo'),
            tip: flip ? 'Redo' : undoStepName(ws, 'Undo'),
            keys: keysOf(context, flip ? 'edit.redo' : 'edit.undo'),
            size: Shape.z(24),
            rest: DarkGrey.transparent,
            ink: Grey.g63,
            onTap: () {
              final cur = WorkspaceScope.read(context);
              requestUndo(
                cur,
                redo: flip,
                then: (done, why) {
                  if (done) {
                    cur.notice = undoStepName(cur, flip ? 'Redone' : 'Undone');
                  } else if (why.isNotEmpty) {
                    cur.notice = why;
                  }
                },
              ); // The app does not wait for the step to finish.
            },
          ),
      ],
    );
  }
}

void _drawUndo(Canvas canvas, Size s, Color c) {
  if (SkinParts.draw(canvas, s, 'undo', c)) {
    return; // The skin's own icon, if any.
  }
  final p = Paint()
    ..color = c
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.4
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;
  canvas
    ..drawPath(
      Path()
        ..moveTo(1, 4)
        ..lineTo(8, 4)
        ..arcToPoint(Offset(8, s.height - 1), radius: Shape.r(3.2))
        ..lineTo(4, s.height - 1),
      p,
    )
    ..drawPath(
      Path()
        ..moveTo(4, 1)
        ..lineTo(1, 4)
        ..lineTo(4, 7),
      p,
    );
}

/// Triggers Flutter Hot Reload (click) or Hot Restart (Shift+click) over the cross-platform VM Service.
class _ReloadButton extends StatelessWidget {
  const _ReloadButton();

  static Future<void> _reload(BuildContext context) async {
    final ws = WorkspaceScope.read(context);
    final restart = HardwareKeyboard.instance.isShiftPressed;
    if (ws.onReload case final run?) {
      await run(restart: restart);
      return;
    }
    final ok = await triggerFlutterReload(restart: restart);
    if (!ok) {
      ws.notice = 'flutter run not attached';
    }
  }

  @override
  Widget build(BuildContext context) => IconPress(
    (c) => glyph(Shape.z(12), (cv, s) => _drawReload(cv, s, c), c),
    key: const ValueKey('ws-hot-reload'),
    tip: 'Hot Reload (Shift: Hot Restart)',
    onTap: () => _reload(context),
    size: Shape.z(24),
    rest: DarkGrey.transparent,
    ink: Grey.g63,
  );
}

void _drawReload(Canvas canvas, Size s, Color c) {
  final p = Paint()
    ..color = c
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.4
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;
  final r = Rect.fromLTWH(1.2, 1.2, s.width - 2.4, s.height - 2.4);
  canvas
    ..drawArc(r, -0.4, 5.1, false, p)
    ..drawPath(
      Path()
        ..moveTo(s.width - 3.6, 1.2)
        ..lineTo(s.width - 1.2, 1.2)
        ..lineTo(s.width - 1.2, 3.8),
      p,
    );
}

/// Switches between dark and light by flipping [Grey.shade] and rebuilding the whole app in place, keeping every State.
class _ShadeSwitch extends StatelessWidget {
  const _ShadeSwitch();
  static void flip() {
    Grey.shade.value = Grey.light ? Shade.dark : Shade.light;
    syncWindowShade(Grey.light);
    ColorTheme.rebuildTree();
  }

  @override
  Widget build(BuildContext context) => IconPress(
    (c) => glyph(Shape.z(12), (cv, s) => _drawShade(cv, s, c), c),
    key: const ValueKey('ws-shade'),
    tip: 'Light or Dark',
    onTap: flip,
    size: Shape.z(24),
    rest: DarkGrey.transparent,
    ink: Grey.g63,
  );
}

class _SettingsButton extends StatefulWidget {
  const _SettingsButton({this.openOverride});
  final bool? openOverride;

  @override
  State<_SettingsButton> createState() => _SettingsButtonState();
}

class _SettingsButtonState extends State<_SettingsButton> {
  bool _open = false;

  bool _readOpen() =>
      widget.openOverride ??
      (context.findAncestorStateOfType<WorkspaceState>()?.settings ?? false);

  void _sync() {
    if (!mounted) return;
    final next = _readOpen();
    if (next != _open) setState(() => _open = next);
  }

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_sync);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _open = _readOpen();
  }

  @override
  void didUpdateWidget(_SettingsButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    _open = _readOpen();
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_sync);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IconPress(
    (c) => Glyph(AppGlyphs.gear, size: Shape.z(14), color: c),
    key: const ValueKey('ws-settings'),
    tip: 'Settings',
    keys: keysOf(context, 'file.settings'),
    lit: _open,
    onTap: () => Actions.maybeInvoke(
      context,
      const CommandIntent('file.settings', false),
    ),
    size: Shape.z(24),
    rest: DarkGrey.transparent,
    ink: Grey.g63,
  );
}

/// A ring with its left half filled: the usual sign for "light or dark".
void _drawShade(Canvas canvas, Size s, Color c) {
  if (SkinParts.draw(canvas, s, 'shade', c)) {
    return; // The skin's own icon, if any.
  }
  final r = Rect.fromLTWH(.7, .7, s.width - 1.4, s.height - 1.4);
  canvas
    ..drawOval(
      r,
      Paint()
        ..color = c
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4,
    )
    ..drawArc(r, 1.5708, 3.14159, true, Paint()..color = c);
}

/// When the project file was last written. Every change is written as it is made.
String _savedAt(WorkspaceController ws) {
  final t = modifiedOf('${ws.documentFolder}/${ws.document}');
  if (ws.document == null || t == null) return 'Saved';
  return 'Saved ${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
}

class _Saved extends StatelessWidget {
  const _Saved();
  @override
  Widget build(BuildContext context) {
    final ws = WorkspaceScope.of(context, {
      WorkspaceAspect.document,
      WorkspaceAspect.notice,
    });
    return SavedDisplay(
      label: ws.notice ?? _savedAt(ws),
      progress: ws.noticeProgress,
      onGo: ws.noticeGo,
    );
  }
}
