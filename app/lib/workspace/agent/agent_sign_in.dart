// Signing in to an agent, as ACP lays it down (agentclientprotocol.com; the auth types of @agentclientprotocol/sdk
// 2.6.0): the agent lists its ways in initialize's authMethods, and answers a session it cannot open with
// auth_required (-32000). A `terminal` way is the agent's own command run again with the way's args and env, in a
// terminal, where the person signs in; exit status 0 is success. An `env_var` way collects session-only variables
// (kept in memory, never written to disk) and restarts the agent with them. Any other way runs `authenticate`.
import 'package:flutter/widgets.dart';
import 'package:naked_ui/naked_ui.dart' show NakedTextField;

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/agent/sign_in_script.dart';
import 'package:motolii/widgets/forms/forms.dart';
import 'package:motolii/workspace/agent/acp_chat_session.dart';

/// One way to sign in, as the agent sent it in authMethods.
class SignInWay {
  SignInWay(Map<Object?, Object?> m)
    : id = '${m['id']}',
      name = '${m['name'] ?? _termMeta(m)?['label'] ?? m['id']}',
      about = m['description'] is String ? '${m['description']}'.trim() : '',
      terminal = m['type'] == 'terminal' || _termMeta(m) != null,
      command = _termCommand(m),
      args = [
        for (final a
            in _listOf(m['args']) ?? _listOf(_termMeta(m)?['args']) ?? const [])
          if (!_controlChars.hasMatch('$a')) '$a',
      ],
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

  static String? _termCommand(Map<Object?, Object?> m) {
    final raw = m['command'] ?? _termMeta(m)?['command'];
    if (raw is String) {
      final trimmed = raw.trim();
      if (trimmed.isNotEmpty && !_controlChars.hasMatch(trimmed)) {
        return trimmed;
      }
    }
    return null;
  }

  final String id, name, about;
  final bool terminal;

  /// Explicit executable declared by `_meta['terminal-auth'].command`, if different from the ACP adapter binary.
  final String? command;
  final List<String> args;
  final Map<String, String> env;
  final List<({String name, String label, bool optional})> envVars;
}

/// Runs [way]'s terminal sign-in command (using [way.command] when declared by `_meta['terminal-auth']`,
/// or [line] otherwise) with [way]'s args and env in the system's terminal, and gives its exit
/// status once it ends: null if the terminal could not be opened, or once [waiting] says no one waits any more (the
/// window was closed before it ended).
Future<int?> signInInTerminal(
  List<String> line,
  Map<String, String> env,
  SignInWay way,
  String folder,
  bool Function() waiting,
) {
  final base = way.command != null ? <String>[way.command!] : line;
  if (base.isEmpty) return Future<int?>.value(null);
  return runSignInScript(
    id: way.id,
    words: [...base, ...way.args],
    env: {...env, ...way.env},
    folder: folder,
    waiting: waiting,
  );
}

/// The pane's card while the agent waits for sign-in: clear auth instructions,
/// ACP authMethods buttons (terminal, agent, or inline env_var), and fallback
/// terminal login + Retry so the user is never left at a dead-end error.
Widget signInCard(
  BuildContext context,
  AcpChatSession talk, {
  Key? key,
  VoidCallback? onSwitchAgent,
  VoidCallback? onDismiss,
}) => _SignInCard(
  key: key ?? ValueKey(talk),
  talk: talk,
  onSwitchAgent: onSwitchAgent,
  onDismiss: onDismiss,
);

class _SignInCard extends StatefulWidget {
  const _SignInCard({
    super.key,
    required this.talk,
    this.onSwitchAgent,
    this.onDismiss,
  });
  final AcpChatSession talk;
  final VoidCallback? onSwitchAgent;
  final VoidCallback? onDismiss;
  @override
  State<_SignInCard> createState() => _SignInCardState();
}

class _SignInCardState extends State<_SignInCard> {
  final _values = <String, String>{};
  final _controllers = <String, TextEditingController>{};

  static bool _isSecretEnv(String name) => !RegExp(
    r'(url|host|endpoint|region|org|project|account|email|user)$',
    caseSensitive: false,
  ).hasMatch(name.trim());

  TextEditingController _controllerFor(String name) => _controllers.putIfAbsent(
    name,
    () => TextEditingController(text: _values[name] ?? ''),
  );

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final talk = widget.talk;
    return Container(
      margin: EdgeInsets.all(WindowTokens.inset),
      padding: EdgeInsets.all(Shape.s(8)),
      decoration: BoxDecoration(
        color: WindowTokens.card,
        borderRadius: Shape.round(WindowTokens.radius),
        border: Border.all(color: WindowTokens.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  talk.signingIn
                      ? 'Signing in to ${talk.agentName}…'
                      : 'Sign in to ${talk.agentName}',
                  style: TextStyles.name(Grey.g95).bold,
                ),
              ),
              Container(
                padding: EdgeInsets.symmetric(
                  horizontal: Shape.s(6),
                  vertical: Shape.s(1.5),
                ),
                decoration: BoxDecoration(
                  color: WindowTokens.well,
                  borderRadius: Shape.round(WindowTokens.chipRadius),
                  border: Border.all(
                    color: talk.signingIn
                        ? Role.warning.withValues(alpha: 0.55)
                        : talk.starting
                        ? WindowTokens.line
                        : talk.ready
                        ? WindowTokens.accentInk.withValues(alpha: 0.55)
                        : Role.error.withValues(alpha: 0.55),
                  ),
                ),
                child: Text(
                  talk.signingIn
                      ? 'Waiting'
                      : talk.starting
                      ? 'Connecting'
                      : talk.ready
                      ? 'Signed in'
                      : talk.needsSignIn
                      ? 'Not signed in'
                      : 'Disconnected',
                  style: TextStyles.micro(
                    talk.signingIn
                        ? Role.warning
                        : talk.starting
                        ? Grey.g63
                        : talk.ready
                        ? WindowTokens.accentInk
                        : Role.error,
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: Shape.s(4)),
          Text(
            talk.signingIn
                ? 'Finish signing in in the window that opened. Motolii will reconnect automatically.'
                : talk.ways.isEmpty
                ? (talk.needsSignIn
                      ? '${talk.agentName} needs authentication before starting a session. '
                            'Sign in with its CLI in Terminal, then click Retry.'
                      : 'Sign in or switch accounts for ${talk.agentName} in Terminal, then click Retry.')
                : 'Choose how to authenticate with ${talk.agentName}:',
            style: TextStyles.name(Grey.g76, 11, null, 1.4),
          ),
          if (!talk.signingIn && talk.signInWhy.isNotEmpty) ...[
            SizedBox(height: Shape.s(4)),
            Text(
              talk.signInWhy,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyles.label(Grey.g56),
            ),
          ],
          SizedBox(height: Shape.s(8)),
          if (talk.signingIn)
            Align(
              alignment: Alignment.centerLeft,
              child: Forms.worn.action(
                context,
                ActionSpec('Cancel', talk.stopSignIn),
              ),
            )
          else ...[
            for (final w in talk.ways) _wayRow(context, talk, w),
            if (talk.ways.isEmpty && talk.line.isNotEmpty)
              Padding(
                padding: EdgeInsets.only(bottom: Shape.s(6)),
                child: Row(
                  children: [
                    Forms.worn.action(
                      context,
                      ActionSpec(
                        'Open Terminal',
                        talk.starting ? null : talk.signInWithTerminalFallback,
                      ),
                    ),
                    SizedBox(width: Shape.s(8)),
                    Expanded(
                      child: Text(
                        'Runs ${talk.line.first} so you can log in.',
                        style: TextStyles.label(Grey.g56),
                      ),
                    ),
                  ],
                ),
              ),
            Wrap(
              spacing: Shape.s(6),
              runSpacing: Shape.s(4),
              children: [
                Forms.worn.action(
                  context,
                  ActionSpec(
                    'Retry',
                    talk.starting ? null : () => talk.retry(),
                  ),
                ),
                if (widget.onSwitchAgent != null)
                  Forms.worn.action(
                    context,
                    ActionSpec('Switch Agent', widget.onSwitchAgent!),
                  ),
                if (widget.onDismiss != null)
                  Forms.worn.action(
                    context,
                    ActionSpec('Close', widget.onDismiss!),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _wayRow(BuildContext context, AcpChatSession talk, SignInWay w) {
    if (w.envVars.isNotEmpty) {
      return Padding(
        padding: EdgeInsets.only(bottom: Shape.s(8)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(w.name, style: TextStyles.name(Grey.g91, 11)),
            if (w.about.isNotEmpty)
              Padding(
                padding: EdgeInsets.only(top: Shape.s(2)),
                child: Text(w.about, style: TextStyles.label(Grey.g56)),
              ),
            SizedBox(height: Shape.s(4)),
            for (final v in w.envVars)
              Padding(
                padding: EdgeInsets.only(bottom: Shape.s(6)),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      v.optional ? '${v.label} (optional)' : v.label,
                      style: TextStyles.label(Grey.g63),
                    ),
                    SizedBox(height: Shape.s(2)),
                    Container(
                      padding: EdgeInsets.symmetric(
                        horizontal: Shape.s(6),
                        vertical: Shape.s(4),
                      ),
                      decoration: BoxDecoration(
                        color: WindowTokens.well,
                        borderRadius: Shape.round(WindowTokens.chipRadius),
                        border: Border.all(color: WindowTokens.line),
                      ),
                      child: TapRegion(
                        onTapOutside: (_) =>
                            FocusManager.instance.primaryFocus?.unfocus(),
                        child: NakedTextField(
                          controller: _controllerFor(v.name),
                          obscureText: _isSecretEnv(v.name),
                          autocorrect: false,
                          enableSuggestions: false,
                          maxLines: 1,
                          style: TextStyles.value(Grey.g95),
                          cursorColor: WindowTokens.accent,
                          cursorWidth: 1.5,
                          onChanged: (val) =>
                              setState(() => _values[v.name] = val),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            Forms.worn.action(
              context,
              ActionSpec(
                'Connect',
                talk.starting ||
                        w.envVars.any(
                          (v) =>
                              !v.optional &&
                              (_values[v.name] ?? '').trim().isEmpty,
                        )
                    ? null
                    : () {
                        final values = <String, String>{
                          for (final v in w.envVars)
                            if ((_values[v.name] ?? '').trim().isNotEmpty)
                              v.name: _values[v.name]!.trim(),
                        };
                        if (values.isNotEmpty) {
                          talk.signIn(w, envValues: values);
                        }
                      },
              ),
            ),
          ],
        ),
      );
    }
    final cmdPreview = w.terminal
        ? [
            if (w.command case final cmd?)
              cmd.split('/').last
            else if (talk.line.isNotEmpty)
              talk.line.first.split('/').last,
            ...w.args,
          ].join(' ')
        : '';
    return Padding(
      padding: EdgeInsets.only(bottom: Shape.s(6)),
      child: Row(
        children: [
          Forms.worn.action(
            context,
            ActionSpec(w.name, talk.starting ? null : () => talk.signIn(w)),
          ),
          SizedBox(width: Shape.s(8)),
          Expanded(
            child: Text(
              [
                if (w.about.isNotEmpty)
                  RegExp(r'[.!?]$').hasMatch(w.about) ? w.about : '${w.about}.',
                if (w.terminal)
                  cmdPreview.isNotEmpty
                      ? 'Runs `$cmdPreview` in Terminal.'
                      : 'Opens a terminal.',
              ].join(' '),
              style: TextStyles.label(Grey.g56),
            ),
          ),
        ],
      ),
    );
  }
}
