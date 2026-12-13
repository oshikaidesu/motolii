// Signing in to an agent, as ACP lays it down (agentclientprotocol.com; the auth types of @agentclientprotocol/sdk
// 2.6.0): the agent lists its ways in initialize's authMethods, and answers a session it cannot open with
// auth_required (-32000). A `terminal` way is the agent's own command run again with the way's args and env, in a
// terminal, where the person signs in; exit status 0 is success. An `env_var` way collects session-only variables
// (kept in memory, never written to disk) and restarts the agent with them. Any other way runs `authenticate`.
import 'dart:async' show unawaited;

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter/widgets.dart';
import 'package:naked_ui/naked_ui.dart' show NakedTextField;

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/io/open_in_host.dart' show openInHost;
import 'package:motolii/widgets/painting/app_glyphs.dart' show AppGlyphs;
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/widgets/primitives/controls.dart'
    show IconPress, Pressable;
import 'package:motolii/widgets/primitives/disclosure_triangle.dart'
    show DisclosureTriangle;
import 'package:motolii/workspace/agent/acp_chat_session.dart';
import 'package:motolii/workspace/agent/agent_login_terminal.dart';
import 'package:motolii/workspace/agent/magpie.dart';

/// One way to sign in, as the agent sent it in authMethods.
class SignInWay {
  SignInWay(Map<Object?, Object?> m)
    : id = '${m['id']}',
      name = '${m['name'] ?? _termMeta(m)?['label'] ?? m['id']}',
      about = m['description'] is String ? '${m['description']}'.trim() : '',
      terminal = m['type'] == 'terminal' || _termMeta(m) != null,
      command = _resolvedTermSpec(m).$1,
      args = _resolvedTermSpec(m).$2,
      env = {
        for (final e in (_mapOf(m['env']) ?? const {}).entries)
          if (!_controlChars.hasMatch('${e.key}') &&
              !_controlChars.hasMatch('${e.value}'))
            '${e.key}': '${e.value}',
        for (final e in (_mapOf(_termMeta(m)?['env']) ?? const {}).entries)
          if (!_controlChars.hasMatch('${e.key}') &&
              !_controlChars.hasMatch('${e.value}'))
            '${e.key}': '${e.value}',
      },
      envVars = [
        for (final v in _listOf(m['vars']) ?? const [])
          if (v is Map &&
              v['name'] is String &&
              _validEnvVar.hasMatch('${v['name']}'))
            (
              name: '${v['name']}',
              label: '${v['label'] ?? v['name']}',
              optional: v['optional'] == true,
            ),
      ];

  static final _controlChars = RegExp(r'[\r\n\x00]');
  static final _validEnvVar = RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$');

  static List<Object?>? _listOf(Object? v) => v is List ? v : null;
  static Map<Object?, Object?>? _mapOf(Object? v) => v is Map ? v : null;

  static Map<Object?, Object?>? _termMeta(Map<Object?, Object?> m) {
    final meta = _mapOf(m['_meta']);
    return meta == null ? null : _mapOf(meta['terminal-auth']);
  }

  static String? _cleanCmd(Object? raw) {
    if (raw is String) {
      final trimmed = raw.trim();
      if (trimmed.isNotEmpty && !_controlChars.hasMatch(trimmed)) {
        return trimmed;
      }
    }
    return null;
  }

  static List<String> _cleanArgs(List<Object?>? raw) => [
    for (final a in raw ?? const [])
      if (!_controlChars.hasMatch('$a')) '$a',
  ];

  /// Pairs command and args from the same source so `_meta['terminal-auth'].command`
  /// (e.g. `/usr/local/bin/node`) is never mixed with top-level `args` (e.g. `['--cli']`).
  static (String?, List<String>) _resolvedTermSpec(Map<Object?, Object?> m) {
    final topCmd = _cleanCmd(m['command']);
    if (topCmd != null) {
      return (topCmd, _cleanArgs(_listOf(m['args'])));
    }
    final meta = _termMeta(m);
    final metaCmd = _cleanCmd(meta?['command']);
    if (metaCmd != null) {
      return (metaCmd, _cleanArgs(_listOf(meta?['args'])));
    }
    return (null, _cleanArgs(_listOf(m['args']) ?? _listOf(meta?['args'])));
  }

  final String id, name, about;
  final bool terminal;

  /// Explicit executable declared by `command` or `_meta['terminal-auth'].command`, paired with [args].
  final String? command;
  final List<String> args;
  final Map<String, String> env;
  final List<({String name, String label, bool optional})> envVars;

  /// Full argv executed in the embedded PTY terminal (using [command] when declared, else [agentLine]).
  List<String> resolvedTerminalWords(List<String> agentLine) {
    final base = command != null ? <String>[command!] : agentLine;
    if (base.isEmpty) return const [];
    return [...base, ...args];
  }
}

/// The pane's sign-in surface while the agent waits for authentication or the
/// user opens account options: renders as a focused gate when the conversation
/// is empty and blocked by auth, or as a compact inline sheet otherwise.
Widget signInCard(
  BuildContext context,
  AcpChatSession talk, {
  Key? key,
  Widget? icon,
  bool fullFocus = false,
  VoidCallback? onSwitchAgent,
  VoidCallback? onDismiss,
}) => _SignInCard(
  key: key ?? ValueKey(talk),
  talk: talk,
  icon: icon,
  fullFocus: fullFocus,
  onSwitchAgent: onSwitchAgent,
  onDismiss: onDismiss,
);

class _SignInCard extends StatefulWidget {
  const _SignInCard({
    super.key,
    required this.talk,
    this.icon,
    this.fullFocus = false,
    this.onSwitchAgent,
    this.onDismiss,
  });

  final AcpChatSession talk;
  final Widget? icon;
  final bool fullFocus;
  final VoidCallback? onSwitchAgent;
  final VoidCallback? onDismiss;

  @override
  State<_SignInCard> createState() => _SignInCardState();
}

class _SignInCardState extends State<_SignInCard> {
  final _values = <String, String>{};
  final _controllers = <String, TextEditingController>{};
  final _focusNodes = <String, FocusNode>{};
  final _revealed = <String>{};
  final _expandedEnvWays = <String>{};
  String? _copiedCmd;

  static bool _isSecretEnv(String name) => !RegExp(
    r'(url|host|endpoint|region|org|project|account|email|user)$',
    caseSensitive: false,
  ).hasMatch(name.trim());

  TextEditingController _controllerFor(String name) => _controllers.putIfAbsent(
    name,
    () => TextEditingController(text: _values[name] ?? ''),
  );

  FocusNode _focusFor(String name) => _focusNodes.putIfAbsent(name, () {
    final node = FocusNode(debugLabel: 'agent-signin-env-$name');
    node.addListener(_onFocusChanged);
    return node;
  });

  void _onFocusChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    for (final f in _focusNodes.values) {
      f
        ..removeListener(_onFocusChanged)
        ..dispose();
    }
    super.dispose();
  }

  bool _canSubmitEnv(AcpChatSession talk, SignInWay w) =>
      !talk.starting &&
      !w.envVars.any(
        (v) => !v.optional && (_values[v.name] ?? '').trim().isEmpty,
      );

  void _submitEnv(AcpChatSession talk, SignInWay w) {
    if (!_canSubmitEnv(talk, w)) return;
    final values = <String, String>{
      for (final v in w.envVars)
        if ((_values[v.name] ?? '').trim().isNotEmpty)
          v.name: _values[v.name]!.trim(),
    };
    if (values.isNotEmpty) {
      FocusManager.instance.primaryFocus?.unfocus();
      talk.signIn(w, envValues: values);
    }
  }

  String _formatShellWords(List<String> words) {
    String q(String w) => RegExp(r'''[\s'"\\$`]''').hasMatch(w)
        ? "'${w.replaceAll("'", r"'\''")}'"
        : w;
    return words.map(q).join(' ');
  }

  String _shortCommandLabel(List<String> words) {
    if (words.isEmpty) return '';
    final bin = words.first.split(RegExp(r'[/\\]')).last;
    if (words.length >= 2 &&
        (bin == 'node' || bin == 'python' || bin == 'python3')) {
      final script = words[1].split(RegExp(r'[/\\]')).last;
      return [script, ...words.skip(2)].join(' ');
    }
    return [bin, ...words.skip(1)].join(' ');
  }

  void _copyCommand(List<String> words) {
    final full = _formatShellWords(words);
    if (full.isEmpty) return;
    Clipboard.setData(ClipboardData(text: full));
    setState(() => _copiedCmd = full);
    Future<void>.delayed(const Duration(seconds: 2), () {
      if (mounted && _copiedCmd == full) setState(() => _copiedCmd = null);
    });
  }

  String? _statusNote(AcpChatSession talk) {
    if (talk.signingIn) return null;
    if (talk.needsSignIn) {
      return talk.authStatusLabel.isNotEmpty ? talk.authStatusLabel : null;
    }
    if (talk.starting) return 'Connecting';
    if (talk.ready) {
      return talk.authStatusLabel.isNotEmpty
          ? 'Signed in · ${talk.authStatusLabel}'
          : 'Signed in';
    }
    return 'Disconnected';
  }

  Color _statusDot(AcpChatSession talk) {
    if (talk.starting) return Grey.g56;
    if (talk.ready) return WindowTokens.accentInk;
    return Role.error;
  }

  static bool _isGenericAuthPrompt(String why) {
    final lo = why.trim().toLowerCase().replaceAll(RegExp(r'[.!]+$'), '');
    return lo == 'authentication required' ||
        lo == 'authentication is required' ||
        lo == 'not logged in' ||
        lo == 'not authenticated';
  }

  String _subtitle(AcpChatSession talk) {
    if (talk.signingIn) {
      final inTerm = talk.signingInWay?.terminal ?? true;
      return inTerm
          ? 'Complete sign-in in Terminal. Motolii will reconnect automatically.'
          : 'Finish signing in in the browser window that opened. Motolii will reconnect automatically.';
    }
    if (talk.ways.isEmpty) {
      return talk.needsSignIn
          ? '${talk.agentName} requires authentication before starting a session.'
          : 'Sign in or switch accounts for ${talk.agentName} in Terminal, then retry.';
    }
    return talk.ways.length == 1
        ? 'Authenticate to start using ${talk.agentName}.'
        : 'Choose how to authenticate with ${talk.agentName}.';
  }

  @override
  Widget build(BuildContext context) {
    final talk = widget.talk;
    final primaryIdx = talk.ways.indexWhere((w) => w.envVars.isEmpty);
    final hasNonEnvWay = primaryIdx >= 0;
    final statusText = _statusNote(talk);
    final showWhy =
        !talk.signingIn &&
        talk.signInWhy.isNotEmpty &&
        !(talk.needsSignIn && _isGenericAuthPrompt(talk.signInWhy));
    final signInUrl = !talk.signingIn ? talk.signInUrl : null;
    final activeTerm = talk.activeTerminalAuth;

    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _headerRow(context, talk, statusText),
        SizedBox(height: Shape.s(6)),
        Text(
          _subtitle(talk),
          style: TextStyles.micro(Grey.g63).copyWith(height: 1.45),
        ),
        if (showWhy) ...[
          SizedBox(height: Shape.s(6)),
          Text(
            talk.signInWhy,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: TextStyles.micro(Role.error).copyWith(height: 1.4),
          ),
        ],
        if (signInUrl != null) ...[
          SizedBox(height: Shape.s(8)),
          _actionButton(
            context,
            label: 'Open Login Page ↗',
            detail: signInUrl,
            monoDetail: true,
            copyWords: [signInUrl],
            primary: true,
            bottomGap: 4,
            onTap: () => unawaited(openInHost(signInUrl)),
          ),
        ],
        SizedBox(height: Shape.s(12)),
        if (activeTerm != null) ...[
          AgentLoginTerminal(
            key: ValueKey('agent-login-term-${activeTerm.gen}'),
            words: activeTerm.words,
            env: activeTerm.env,
            folder: talk.folder,
            title: _shortCommandLabel(activeTerm.words),
            copied: _copiedCmd == _formatShellWords(activeTerm.words),
            onCopyCommand: () => _copyCommand(activeTerm.words),
            onCancel: talk.stopSignIn,
            onComplete: (code, url) => talk.finishTerminalSignIn(
              activeTerm.gen,
              code,
              detectedUrl: url,
            ),
          ),
          SizedBox(height: Shape.s(8)),
          Align(
            alignment: Alignment.centerLeft,
            child: Wrap(
              spacing: Shape.s(14),
              children: [
                _quietLink('Cancel', talk.stopSignIn),
                _quietLink('Retry', () => talk.retry()),
              ],
            ),
          ),
        ] else if (talk.signingIn)
          _waitingSection(context, talk)
        else ...[
          for (final (i, w) in talk.ways.indexed)
            _waySection(
              context,
              talk,
              w,
              primary:
                  signInUrl == null &&
                  (i == primaryIdx || (!hasNonEnvWay && i == 0)),
              collapsibleEnv: hasNonEnvWay && w.envVars.isNotEmpty,
            ),
          if ((talk.ways.isEmpty ||
                  (!talk.ways.any((w) => w.terminal) &&
                      talk.signInWhy.isNotEmpty)) &&
              talk.terminalFallbackWords.isNotEmpty)
            _actionButton(
              context,
              label: 'Open Terminal',
              detail: _shortCommandLabel(talk.terminalFallbackWords),
              monoDetail: true,
              copyWords: talk.terminalFallbackWords,
              primary: talk.ways.isEmpty && signInUrl == null,
              onTap: talk.starting ? null : talk.signInWithTerminalFallback,
            ),
          SizedBox(height: Shape.s(4)),
          Container(height: 1, color: WindowTokens.line),
          SizedBox(height: Shape.s(6)),
          _footerActions(talk),
        ],
      ],
    );

    if (widget.fullFocus) {
      return SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          Shape.s(14),
          Shape.s(20),
          Shape.s(14),
          Shape.s(16),
        ),
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: Shape.z(activeTerm != null ? 520 : 340),
            ),
            child: body,
          ),
        ),
      );
    }

    return Container(
      margin: EdgeInsets.fromLTRB(
        WindowTokens.inset,
        Shape.s(6),
        WindowTokens.inset,
        0,
      ),
      padding: EdgeInsets.all(Shape.s(10)),
      decoration: BoxDecoration(
        color: WindowTokens.card,
        borderRadius: Shape.round(WindowTokens.radius + 2),
        border: Border.all(color: WindowTokens.line),
      ),
      child: body,
    );
  }

  Widget _headerRow(
    BuildContext context,
    AcpChatSession talk,
    String? statusText,
  ) => Row(
    crossAxisAlignment: CrossAxisAlignment.center,
    children: [
      if (talk.signingIn) ...[
        Magpie(dot: Shape.s(2), hopping: true),
        SizedBox(width: Shape.s(8)),
      ] else if (widget.icon case final ic?) ...[
        ic,
        SizedBox(width: Shape.s(7)),
      ],
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              talk.signingIn
                  ? 'Signing in to ${talk.agentName}…'
                  : 'Sign in to ${talk.agentName}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyles.name(
                Grey.g95,
                widget.fullFocus ? 13 : 12,
                FontWeight.w600,
              ),
            ),
            if (statusText != null) ...[
              SizedBox(height: Shape.s(2)),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: Shape.z(5),
                    height: Shape.z(5),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: _statusDot(talk),
                    ),
                  ),
                  SizedBox(width: Shape.s(5)),
                  Text(statusText, style: TextStyles.micro(Grey.g63)),
                ],
              ),
            ],
          ],
        ),
      ),
      if (widget.onDismiss != null)
        IconPress(
          (ink) => Glyph(AppGlyphs.close, size: Shape.z(10), color: ink),
          key: const ValueKey('agent-sign-in-close-icon'),
          tip: 'Close sign-in',
          onTap: widget.onDismiss,
        ),
    ],
  );

  Widget _waitingSection(BuildContext context, AcpChatSession talk) {
    final activeWay = talk.signingInWay;
    final words = activeWay != null && activeWay.terminal
        ? activeWay.resolvedTerminalWords(talk.line)
        : const <String>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (words.isNotEmpty) ...[
          _commandStrip(context, words),
          SizedBox(height: Shape.s(8)),
        ],
        Row(
          children: [
            Expanded(
              child: _actionButton(
                context,
                label: 'Cancel',
                primary: false,
                bottomGap: 0,
                onTap: talk.stopSignIn,
              ),
            ),
            SizedBox(width: Shape.s(6)),
            Expanded(
              child: _actionButton(
                context,
                label: 'Retry',
                primary: false,
                bottomGap: 0,
                onTap: () => talk.retry(),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _footerActions(AcpChatSession talk) => Align(
    alignment: Alignment.centerLeft,
    child: Wrap(
      spacing: Shape.s(14),
      runSpacing: Shape.s(4),
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        _quietLink('Retry', talk.starting ? null : () => talk.retry()),
        if (talk.ready && talk.supportsLogout)
          _quietLink('Sign out', talk.starting ? null : () => talk.signOut()),
        if (widget.onSwitchAgent != null)
          _quietLink('Switch Agent', widget.onSwitchAgent),
        if (widget.onDismiss != null) _quietLink('Close', widget.onDismiss),
      ],
    ),
  );

  Widget _quietLink(String label, VoidCallback? onTap) => Pressable(
    onTap: onTap,
    builder: (_, hot) => Padding(
      padding: EdgeInsets.symmetric(vertical: Shape.s(3)),
      child: Text(
        label,
        style: TextStyles.micro(
          onTap == null ? Grey.g44 : (hot ? Grey.g95 : Grey.g63),
        ),
      ),
    ),
  );

  Widget _waySection(
    BuildContext context,
    AcpChatSession talk,
    SignInWay w, {
    required bool primary,
    required bool collapsibleEnv,
  }) {
    if (w.envVars.isNotEmpty) {
      return _envWaySection(
        context,
        talk,
        w,
        primary: primary,
        collapsible: collapsibleEnv,
      );
    }
    final termWords = w.terminal
        ? w.resolvedTerminalWords(talk.line)
        : const <String>[];
    final cmdShort = _shortCommandLabel(termWords);
    final detail = w.about.isNotEmpty
        ? w.about
        : (cmdShort.isNotEmpty
              ? cmdShort
              : (w.terminal ? 'Opens Terminal' : null));
    return _actionButton(
      context,
      label: w.name,
      detail: detail,
      monoDetail: w.about.isEmpty && cmdShort.isNotEmpty,
      copyWords: termWords.isNotEmpty ? termWords : null,
      primary: primary,
      onTap: talk.starting ? null : () => talk.signIn(w),
    );
  }

  Widget _envWaySection(
    BuildContext context,
    AcpChatSession talk,
    SignInWay w, {
    required bool primary,
    required bool collapsible,
  }) {
    final open = !collapsible || _expandedEnvWays.contains(w.id);
    final canSubmit = _canSubmitEnv(talk, w);
    return Padding(
      padding: EdgeInsets.only(bottom: Shape.s(8)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (collapsible)
            Pressable(
              key: ValueKey('agent-sign-in-env-toggle-${w.id}'),
              tactile: true,
              onTap: () => setState(() {
                if (!_expandedEnvWays.add(w.id)) {
                  _expandedEnvWays.remove(w.id);
                }
              }),
              builder: (context, hot) => AnimatedContainer(
                duration: Motion.durOf(context, Motion.effectsFastDur),
                curve: Motion.curveOf(context, Motion.effectsFastCurve),
                constraints: BoxConstraints(minHeight: Shape.z(28)),
                padding: EdgeInsets.symmetric(
                  horizontal: Shape.s(8),
                  vertical: Shape.s(5),
                ),
                decoration: BoxDecoration(
                  color: open || hot ? WindowTokens.raised : WindowTokens.well,
                  borderRadius: Shape.round(WindowTokens.radius),
                  border: Border.all(
                    color: hot ? Grey.g44 : WindowTokens.bezelEdge,
                    width: 0.5,
                  ),
                ),
                child: Row(
                  children: [
                    DisclosureTriangle(
                      open: open,
                      color: open || hot ? Grey.g95 : Grey.g63,
                    ),
                    SizedBox(width: Shape.s(6)),
                    Expanded(
                      child: Text(
                        w.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyles.micro(
                          open || hot ? Grey.g95 : Grey.g91,
                        ).copyWith(fontWeight: FontWeight.w500),
                      ),
                    ),
                  ],
                ),
              ),
            )
          else ...[
            Text(w.name, style: TextStyles.name(Grey.g91, 11, FontWeight.w600)),
            if (w.about.isNotEmpty)
              Padding(
                padding: EdgeInsets.only(top: Shape.s(2)),
                child: Text(w.about, style: TextStyles.micro(Grey.g63)),
              ),
          ],
          if (open) ...[
            SizedBox(height: Shape.s(8)),
            if (collapsible && w.about.isNotEmpty) ...[
              Text(w.about, style: TextStyles.micro(Grey.g63)),
              SizedBox(height: Shape.s(6)),
            ],
            for (final (idx, v) in w.envVars.indexed)
              _envField(
                context,
                talk,
                w,
                v,
                isLast: idx == w.envVars.length - 1,
              ),
            Text(
              'Kept in memory for this session only.',
              style: TextStyles.micro(Grey.g56),
            ),
            SizedBox(height: Shape.s(8)),
            _actionButton(
              context,
              label: 'Connect',
              primary: primary || !collapsible,
              bottomGap: 0,
              onTap: canSubmit ? () => _submitEnv(talk, w) : null,
            ),
          ],
        ],
      ),
    );
  }

  Widget _envField(
    BuildContext context,
    AcpChatSession talk,
    SignInWay w,
    ({String name, String label, bool optional}) v, {
    required bool isLast,
  }) {
    final secret = _isSecretEnv(v.name);
    final shown = _revealed.contains(v.name);
    final focus = _focusFor(v.name);
    return Padding(
      padding: EdgeInsets.only(bottom: Shape.s(7)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  v.optional ? '${v.label} (optional)' : v.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyles.micro(Grey.g76),
                ),
              ),
              if (secret)
                Pressable(
                  key: ValueKey('agent-sign-in-reveal-${v.name}'),
                  tip: shown ? 'Hide value' : 'Show value',
                  onTap: () => setState(() {
                    if (!_revealed.add(v.name)) _revealed.remove(v.name);
                  }),
                  builder: (_, hot) => Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: Shape.s(4),
                      vertical: Shape.s(2),
                    ),
                    child: Text(
                      shown ? 'Hide' : 'Show',
                      style: TextStyles.micro(hot ? Grey.g95 : Grey.g63),
                    ),
                  ),
                ),
            ],
          ),
          SizedBox(height: Shape.s(3)),
          TapRegion(
            onTapOutside: (_) {
              if (focus.hasFocus) focus.unfocus();
            },
            child: NakedTextField(
              key: ValueKey('agent-sign-in-field-${v.name}'),
              controller: _controllerFor(v.name),
              focusNode: focus,
              obscureText: secret && !shown,
              autocorrect: false,
              enableSuggestions: false,
              maxLines: 1,
              style: TextStyles.value(Grey.g95),
              cursorColor: WindowTokens.accent,
              cursorWidth: 1.5,
              onChanged: (val) => setState(() => _values[v.name] = val),
              onSubmitted: (_) {
                if (isLast || _canSubmitEnv(talk, w)) {
                  _submitEnv(talk, w);
                }
              },
              builder: (context, field, editable) => AnimatedContainer(
                duration: Motion.durOf(context, Motion.effectsFastDur),
                curve: Motion.curveOf(context, Motion.effectsFastCurve),
                padding: EdgeInsets.symmetric(
                  horizontal: Shape.s(8),
                  vertical: Shape.s(5),
                ),
                decoration: BoxDecoration(
                  color: WindowTokens.well,
                  borderRadius: Shape.round(WindowTokens.wellRadius),
                  border: Border.all(
                    color: field.isFocused
                        ? WindowTokens.accentInk
                        : WindowTokens.line,
                  ),
                ),
                child: Stack(
                  alignment: Alignment.centerLeft,
                  children: [
                    if (!field.hasText)
                      IgnorePointer(
                        child: Text(
                          v.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyles.value(Grey.g44),
                        ),
                      ),
                    editable,
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _commandStrip(BuildContext context, List<String> words) {
    final full = _formatShellWords(words);
    final copied = _copiedCmd == full;
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: Shape.s(7),
        vertical: Shape.s(4),
      ),
      decoration: BoxDecoration(
        color: WindowTokens.well,
        borderRadius: Shape.round(WindowTokens.wellRadius),
        border: Border.all(color: WindowTokens.line),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              _shortCommandLabel(words),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyles.code(Grey.g76)
                  .copyWith(fontSize: TextStyles.px(10)),
            ),
          ),
          SizedBox(width: Shape.s(6)),
          Pressable(
            tip: 'Copy terminal command',
            onTap: () => _copyCommand(words),
            builder: (_, hot) => Text(
              copied ? 'Copied' : 'Copy',
              style: TextStyles.micro(
                copied ? WindowTokens.accentInk : (hot ? Grey.g95 : Grey.g63),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _actionButton(
    BuildContext context, {
    required String label,
    String? detail,
    bool monoDetail = false,
    List<String>? copyWords,
    required bool primary,
    double bottomGap = 11,
    required VoidCallback? onTap,
  }) {
    final enabled = onTap != null;
    final fullCopy = copyWords != null ? _formatShellWords(copyWords) : null;
    final copied = fullCopy != null && _copiedCmd == fullCopy;
    return Padding(
      padding: EdgeInsets.only(bottom: Shape.s(bottomGap)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Pressable(
            tactile: true,
            onTap: onTap,
            builder: (context, hot) {
              final Color bg;
              final Color fg;
              final Color? edge;
              if (primary) {
                bg = !enabled
                    ? WindowTokens.raised
                    : (hot ? WindowTokens.accentHot : WindowTokens.accent);
                fg = !enabled ? Grey.g56 : WindowTokens.onAccent;
                edge = !enabled ? WindowTokens.line : null;
              } else {
                bg = !enabled
                    ? WindowTokens.well
                    : (hot
                          ? (Grey.light ? Grey.g10 : Grey.g26)
                          : WindowTokens.raised);
                fg = !enabled ? Grey.g56 : (hot ? Grey.g100 : Grey.g95);
                edge = hot && enabled ? Grey.g44 : WindowTokens.bezelEdge;
              }
              return AnimatedContainer(
                duration: Motion.durOf(context, Motion.effectsFastDur),
                curve: Motion.curveOf(context, Motion.effectsFastCurve),
                constraints: BoxConstraints(minHeight: Shape.z(28)),
                padding: EdgeInsets.symmetric(
                  horizontal: Shape.s(10),
                  vertical: Shape.s(5),
                ),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: Shape.round(WindowTokens.radius),
                  border: edge != null
                      ? Border.all(
                          color: edge,
                          width: primary ? 1 : 0.5,
                          strokeAlign: BorderSide.strokeAlignInside,
                        )
                      : null,
                  boxShadow: !primary && enabled
                      ? [
                          BoxShadow(
                            color: WindowTokens.bezelShadow,
                            offset: const Offset(0, 0.5),
                            blurRadius: Grey.light ? 1.0 : 0.5,
                          ),
                        ]
                      : null,
                ),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyles.name(
                    fg,
                    11,
                    primary ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
              );
            },
          ),
          if ((detail != null && detail.isNotEmpty) || copyWords != null) ...[
            SizedBox(height: Shape.s(3)),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (detail != null && detail.isNotEmpty)
                  Expanded(
                    child: Text(
                      detail,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: monoDetail
                          ? TextStyles.code(Grey.g63)
                                .copyWith(fontSize: TextStyles.px(10))
                          : TextStyles.micro(Grey.g56).copyWith(height: 1.35),
                    ),
                  )
                else
                  const Spacer(),
                if (copyWords != null) ...[
                  SizedBox(width: Shape.s(6)),
                  Pressable(
                    key: ValueKey('agent-sign-in-copy-$label'),
                    tip: 'Copy terminal command',
                    onTap: () => _copyCommand(copyWords),
                    builder: (_, hot) => Text(
                      copied ? 'Copied' : 'Copy',
                      style: TextStyles.micro(
                        copied
                            ? WindowTokens.accentInk
                            : (hot ? Grey.g95 : Grey.g63),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ],
      ),
    );
  }
}
