// Modern ACP composer: floating surface card with visual attachment thumbnail
// tray (extracted color swatches + click-to-cycle STYLE/DETAIL/LAYOUT badge),
// NakedTextField input with Cmd+V image/Pinterest paste, and compact pill controls.
import 'package:flutter/services.dart'
    show Clipboard, KeyDownEvent, LogicalKeyboardKey, TextInputAction;
import 'package:flutter/widgets.dart';
import 'package:naked_ui/naked_ui.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/agent/agent_files.dart' show imageMimeForPath;
import 'package:motolii/widgets/overlays/context_menu.dart';
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;
import 'package:motolii/widgets/gestures/ime_guard.dart' show ImeGuard;
import 'package:motolii/workspace/agent/acp_chat_session.dart';
import 'package:motolii/workspace/agent/agent_media.dart';
import 'package:motolii/workspace/agent/agent_settings.dart';
import 'package:motolii/workspace/agent/layer_code.dart'
    show ReferenceMode, ReferenceModeX;

class AgentComposer extends StatefulWidget {
  const AgentComposer({
    super.key,
    required this.talk,
    required this.controller,
    required this.onSend,
    this.hint,
    this.attachments = const [],
    this.attachmentSwatches = const {},
    this.attachmentModes = const {},
    this.importingReference = false,
    this.onAttach,
    this.onRemoveAttachment,
    this.onCycleAttachmentMode,
    this.onPasteImageOrUrl,
  });
  final AcpChatSession talk;
  final TextEditingController controller;
  final ValueChanged<String> onSend;
  final String? hint;
  final List<String> attachments;
  final Map<String, List<int>> attachmentSwatches;
  final Map<String, ReferenceMode> attachmentModes;
  final bool importingReference;
  final VoidCallback? onAttach;
  final ValueChanged<String>? onRemoveAttachment;
  final ValueChanged<String>? onCycleAttachmentMode;
  final Future<bool> Function()? onPasteImageOrUrl;

  @override
  State<AgentComposer> createState() => _AgentComposerState();
}

class _AgentComposerState extends State<AgentComposer> {
  late final _ime = ImeGuard(controller: widget.controller);
  late final FocusNode _focus = FocusNode(
    onKeyEvent: (_, event) {
      if (event is KeyDownEvent &&
          event.logicalKey == LogicalKeyboardKey.escape &&
          !_ime.isActive) {
        _focus.unfocus();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    },
  );
  final _cmdMenu = GlobalKey<ContextMenuState>();

  @override
  void initState() {
    super.initState();
    _focus.addListener(_refresh);
    widget.controller.addListener(_refresh);
  }

  @override
  void didUpdateWidget(covariant AgentComposer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_refresh);
      widget.controller.addListener(_refresh);
      _ime.attach(widget.controller);
    }
  }

  @override
  void dispose() {
    _ime.dispose();
    widget.controller.removeListener(_refresh);
    _focus
      ..removeListener(_refresh)
      ..dispose();
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  void _send() {
    // Never submit while an IME is composing or within its post-confirm window.
    if (_ime.consumeIfActive()) return;
    if (widget.importingReference) return;
    widget.onSend(widget.controller.text);
  }

  @override
  Widget build(BuildContext context) {
    final talk = widget.talk;
    final hint = talk.ready
        ? (talk.sending
              ? (talk.supportsSteering && talk.steerWhenBusy
                    ? 'Steer ${talk.agentName} without stopping…'
                    : 'Queue follow-up message…')
              : (widget.hint ?? 'Ask ${talk.agentName}'))
        : talk.needsSignIn
        ? 'Sign in above, then ask'
        : talk.starting
        ? 'Starting ${talk.agentName}'
        : 'Not started';
    final hasQueued = talk.queuedPrompts.isNotEmpty;
    final hasTray = widget.attachments.isNotEmpty || widget.importingReference;
    return TapRegion(
      onTapOutside: (_) {
        if (_focus.hasFocus) _focus.unfocus();
      },
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          WindowTokens.inset,
          Shape.s(5),
          WindowTokens.inset,
          WindowTokens.inset,
        ),
        child: Container(
          padding: EdgeInsets.fromLTRB(
            Shape.s(9),
            Shape.s(8),
            Shape.s(8),
            Shape.s(7),
          ),
          decoration: BoxDecoration(
            color: WindowTokens.card,
            borderRadius: Shape.round(WindowTokens.radius * 2),
            border: Border.all(
              color: _focus.hasFocus
                  ? WindowTokens.accentInk
                  : WindowTokens.line,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (hasQueued) ...[
                _queuedTray(talk),
                SizedBox(height: Shape.s(6)),
              ],
              if (hasTray) ...[_attachmentTray(), SizedBox(height: Shape.s(7))],
              // Shift-Enter inserts a newline; Cmd/Ctrl+V pastes clipboard images/URLs as references.
              Shortcuts(
                shortcuts: const {
                  SingleActivator(LogicalKeyboardKey.enter, shift: true):
                      _NewLine(),
                  SingleActivator(LogicalKeyboardKey.keyV, meta: true):
                      _SmartPaste(),
                  SingleActivator(LogicalKeyboardKey.keyV, control: true):
                      _SmartPaste(),
                },
                child: Actions(
                  actions: {
                    _NewLine: CallbackAction<_NewLine>(
                      onInvoke: (_) => _ime.isActive ? null : _newLine(),
                    ),
                    _SmartPaste: CallbackAction<_SmartPaste>(
                      onInvoke: (_) {
                        _smartPaste();
                        return null;
                      },
                    ),
                  },
                  child: NakedTextField(
                    controller: widget.controller,
                    focusNode: _focus,
                    minLines: 2,
                    maxLines: 8,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => _send(),
                    style: TextStyles.name(Grey.g95, 11.5, null, 1.45),
                    cursorColor: WindowTokens.accent,
                    cursorWidth: 1.5,
                    builder: (context, field, editable) => Stack(
                      children: [
                        if (!field.hasText)
                          IgnorePointer(
                            child: Text(
                              hint,
                              style: TextStyles.name(
                                Grey.g56,
                                11.5,
                                null,
                                1.45,
                              ),
                            ),
                          ),
                        editable,
                      ],
                    ),
                  ),
                ),
              ),
              SizedBox(height: Shape.s(7)),
              if (talk.hasSettings) ...[
                AgentSettings(talk),
                SizedBox(height: Shape.s(6)),
              ],
              ContextMenu(
                key: _cmdMenu,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    _modeSwitch(talk),
                    SizedBox(width: Shape.s(5)),
                    if (widget.onAttach != null)
                      _pillAction(
                        label: '+ Img',
                        onTap: widget.onAttach,
                        marginRight: Shape.s(5),
                      ),
                    if (talk.commands.isNotEmpty)
                      Builder(
                        builder: (b) => _pillAction(
                          label: '/',
                          marginRight: Shape.s(5),
                          onTap: () {
                            final box = b.findRenderObject() as RenderBox?;
                            if (box != null) {
                              _showCommands(box.localToGlobal(Offset.zero));
                            }
                          },
                        ),
                      ),
                    if (talk.turnMode == AgentTurnMode.edit)
                      _pillToggle(
                        key: const ValueKey('agent-auto-approve'),
                        label: talk.autoApprove ? 'Auto' : 'Ask',
                        active: talk.autoApprove,
                        onTap: () => talk.autoApprove = !talk.autoApprove,
                        marginRight: Shape.s(5),
                      ),
                    if (talk.sending && talk.supportsSteering)
                      _pillToggle(
                        key: const ValueKey('agent-busy-delivery-toggle'),
                        label: talk.steerWhenBusy ? 'Steer' : 'Queue',
                        active: talk.steerWhenBusy,
                        onTap: () => talk.steerWhenBusy = !talk.steerWhenBusy,
                        marginRight: Shape.s(5),
                      ),
                    const Spacer(),
                    _button(talk),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _queuedTray(AcpChatSession talk) => Container(
    key: const ValueKey('agent-queued-tray'),
    padding: EdgeInsets.symmetric(horizontal: Shape.s(7), vertical: Shape.s(5)),
    decoration: BoxDecoration(
      color: WindowTokens.well,
      borderRadius: Shape.round(WindowTokens.radius + 1),
      border: Border.all(color: WindowTokens.line),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Text(
              'Queued (${talk.queuedPrompts.length})',
              style: TextStyles.micro(Grey.g63)
                  .copyWith(fontWeight: FontWeight.w600),
            ),
            const Spacer(),
            Text(
              talk.sending ? 'Sends next' : 'Paused',
              style: TextStyles.micro(Grey.g44),
            ),
          ],
        ),
        for (final item in talk.queuedPrompts) ...[
          SizedBox(height: Shape.s(4)),
          Row(
            children: [
              Container(
                width: Shape.z(4),
                height: Shape.z(4),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: talk.sending ? Accent.fill : Grey.g56,
                ),
              ),
              SizedBox(width: Shape.s(5)),
              Expanded(
                child: Text(
                  item.text.replaceAll(RegExp(r'\s+'), ' ').trim(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyles.micro(Grey.g91),
                ),
              ),
              if (talk.sending && talk.supportsSteering) ...[
                SizedBox(width: Shape.s(4)),
                Pressable(
                  key: ValueKey('agent-queue-steer-${item.id}'),
                  onTap: () => talk.steerQueuedNow(item.id),
                  cursor: SystemMouseCursors.click,
                  builder: (_, h) => Padding(
                    padding: EdgeInsets.symmetric(horizontal: Shape.s(3)),
                    child: Text(
                      'Steer',
                      style: TextStyles.micro(h ? Grey.g100 : Accent.ink),
                    ),
                  ),
                ),
              ] else if (!talk.sending) ...[
                SizedBox(width: Shape.s(4)),
                Pressable(
                  key: ValueKey('agent-queue-send-${item.id}'),
                  onTap: () => talk.sendQueuedNow(item.id),
                  cursor: SystemMouseCursors.click,
                  builder: (_, h) => Padding(
                    padding: EdgeInsets.symmetric(horizontal: Shape.s(3)),
                    child: Text(
                      '↑',
                      style: TextStyles.micro(h ? Grey.g100 : Accent.ink),
                    ),
                  ),
                ),
              ],
              SizedBox(width: Shape.s(2)),
              Pressable(
                key: ValueKey('agent-queue-remove-${item.id}'),
                onTap: () => talk.removeQueued(item.id),
                cursor: SystemMouseCursors.click,
                builder: (_, h) => Padding(
                  padding: EdgeInsets.symmetric(horizontal: Shape.s(3)),
                  child: Text(
                    '×',
                    style: TextStyles.micro(h ? Grey.g100 : Grey.g56),
                  ),
                ),
              ),
            ],
          ),
        ],
      ],
    ),
  );

  Widget _attachmentTray() => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    child: Row(
      children: [
        for (final path in widget.attachments) ...[
          Padding(
            padding: EdgeInsets.only(right: Shape.s(6)),
            child: AgentAttachmentCard(
              item: AgentMediaItem(
                path: path,
                label: path.split('/').last,
                badge: imageMimeForPath(path) != null
                    ? (widget.attachmentModes[path] ?? ReferenceMode.style)
                          .badge
                    : 'FILE',
                swatches: widget.attachmentSwatches[path] ?? const [],
              ),
              width: 92,
              height: 68,
              onBadgeTap:
                  imageMimeForPath(path) != null &&
                      widget.onCycleAttachmentMode != null
                  ? () => widget.onCycleAttachmentMode!(path)
                  : null,
              onRemove: widget.onRemoveAttachment != null
                  ? () => widget.onRemoveAttachment!(path)
                  : null,
            ),
          ),
        ],
        if (widget.importingReference)
          Container(
            width: Shape.z(92),
            height: Shape.z(68),
            alignment: Alignment.center,
            padding: EdgeInsets.all(Shape.s(6)),
            decoration: BoxDecoration(
              color: WindowTokens.well,
              borderRadius: Shape.round(WindowTokens.radius + 2),
              border: Border.all(color: WindowTokens.accentInk),
            ),
            child: Text(
              'Fetching…',
              textAlign: TextAlign.center,
              style: TextStyles.micro(Accent.ink),
            ),
          ),
      ],
    ),
  );

  Widget _modeSwitch(AcpChatSession talk) {
    final isTalk = talk.turnMode == AgentTurnMode.talk;
    Widget item(String label, bool active, VoidCallback onTap, Key key) =>
        Pressable(
          key: key,
          onTap: onTap,
          cursor: SystemMouseCursors.click,
          builder: (_, h) => Container(
            padding: EdgeInsets.symmetric(
              horizontal: Shape.s(7),
              vertical: Shape.s(2.5),
            ),
            decoration: BoxDecoration(
              color: active
                  ? (isTalk ? WindowTokens.seiji : WindowTokens.accent)
                  : (h ? WindowTokens.raised : null),
              borderRadius: Shape.round(WindowTokens.chipRadius),
            ),
            child: Text(
              label,
              style: TextStyles.micro(
                active ? WindowTokens.onAccent : (h ? Grey.g95 : Grey.g63),
              ).copyWith(fontWeight: active ? FontWeight.w700 : null),
            ),
          ),
        );
    return Container(
      padding: EdgeInsets.all(Shape.s(1.5)),
      decoration: BoxDecoration(
        color: WindowTokens.well,
        borderRadius: Shape.round(WindowTokens.chipRadius + 2),
        border: Border.all(color: WindowTokens.line),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          item(
            'Talk',
            isTalk,
            () => talk.turnMode = AgentTurnMode.talk,
            const ValueKey('agent-mode-talk'),
          ),
          item(
            'Edit',
            !isTalk,
            () => talk.turnMode = AgentTurnMode.edit,
            const ValueKey('agent-mode-edit'),
          ),
        ],
      ),
    );
  }

  Widget _pillAction({
    required String label,
    required VoidCallback? onTap,
    double marginRight = 0,
  }) => Padding(
    padding: EdgeInsets.only(right: marginRight),
    child: Pressable(
      onTap: onTap,
      cursor: SystemMouseCursors.click,
      builder: (_, h) => Container(
        padding: EdgeInsets.symmetric(
          horizontal: Shape.s(7),
          vertical: Shape.s(3),
        ),
        decoration: BoxDecoration(
          color: h ? WindowTokens.raised : WindowTokens.well,
          borderRadius: Shape.round(WindowTokens.chipRadius + 2),
          border: Border.all(color: h ? Grey.g44 : WindowTokens.line),
        ),
        child: Text(label, style: TextStyles.micro(h ? Grey.g100 : Grey.g76)),
      ),
    ),
  );

  Widget _pillToggle({
    Key? key,
    required String label,
    required bool active,
    required VoidCallback onTap,
    double marginRight = 0,
  }) => Padding(
    padding: EdgeInsets.only(right: marginRight),
    child: Pressable(
      key: key,
      onTap: onTap,
      cursor: SystemMouseCursors.click,
      builder: (_, h) => Container(
        padding: EdgeInsets.symmetric(
          horizontal: Shape.s(7),
          vertical: Shape.s(3),
        ),
        decoration: BoxDecoration(
          color: h ? WindowTokens.raised : WindowTokens.well,
          borderRadius: Shape.round(WindowTokens.chipRadius + 2),
          border: Border.all(
            color: active
                ? WindowTokens.accentInk.withValues(alpha: h ? 0.9 : 0.45)
                : WindowTokens.line,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: Shape.z(5),
              height: Shape.z(5),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: active ? Accent.fill : Grey.g44,
              ),
            ),
            SizedBox(width: Shape.s(4)),
            Text(
              label,
              style: TextStyles.micro(
                active
                    ? (h ? Grey.g100 : Accent.ink)
                    : (h ? Grey.g95 : Grey.g63),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  void _showCommands(Offset global) {
    final box = _cmdMenu.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    _cmdMenu.currentState?.show(box.globalToLocal(global), [
      for (final cmd in widget.talk.commands)
        ContextMenuItem(
          '/${cmd.name}',
          () {
            final prefix = '/${cmd.name} ';
            widget.controller
              ..text = prefix
              ..selection = TextSelection.collapsed(offset: prefix.length);
            _focus.requestFocus();
          },
          why: cmd.description,
          id: 'agent-cmd-${cmd.name}',
        ),
    ]);
  }

  /// Puts a line break where the caret is, as Shift-Enter does in the Claude app.
  void _newLine() {
    final c = widget.controller, at = c.selection;
    if (!at.isValid) return;
    c.value = c.value.replaced(at, '\n');
  }

  Future<void> _smartPaste() async {
    if (widget.onPasteImageOrUrl != null) {
      final consumed = await widget.onPasteImageOrUrl!();
      if (consumed) return;
    }
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text == null || text.isEmpty || !mounted) return;
    final c = widget.controller;
    final sel = c.selection.isValid
        ? c.selection
        : TextSelection.collapsed(offset: c.text.length);
    c.value = c.value.replaced(sel, text);
  }

  /// Send while idle; while working, keeps Stop reachable alongside live Steer / Queue send.
  Widget _button(AcpChatSession talk) {
    final working = talk.sending;
    final hasInput =
        widget.controller.text.trim().isNotEmpty ||
        widget.attachments.isNotEmpty;
    final canSend = talk.ready && !widget.importingReference && hasInput;
    Widget sendCircle({required Key key, required bool enabled}) => Pressable(
      key: key,
      onTap: enabled ? _send : null,
      cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
      builder: (context, h) => Container(
        width: Shape.z(24),
        height: Shape.z(24),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: !enabled
              ? Grey.g26
              : (h ? WindowTokens.accentHot : WindowTokens.accent),
        ),
        child: Text(
          '↑',
          style: TextStyles.name(
            !enabled ? Grey.g56 : WindowTokens.onAccent,
            11.5,
            FontWeight.w700,
          ),
        ),
      ),
    );
    if (!working) {
      return sendCircle(
        key: const ValueKey('agent-send-btn'),
        enabled: canSend,
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (canSend) ...[
          sendCircle(key: const ValueKey('agent-steer-btn'), enabled: true),
          SizedBox(width: Shape.s(5)),
        ],
        Pressable(
          key: const ValueKey('agent-stop-btn'),
          onTap: talk.stop,
          cursor: SystemMouseCursors.click,
          builder: (context, h) => Container(
            width: Shape.z(24),
            height: Shape.z(24),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: h ? Role.error : WindowTokens.raised,
              border: Border.all(color: Role.error),
            ),
            child: Text(
              '■',
              style: TextStyles.name(
                h ? Grey.g100 : Role.error,
                11.5,
                FontWeight.w700,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _NewLine extends Intent {
  const _NewLine();
}

class _SmartPaste extends Intent {
  const _SmartPaste();
}
