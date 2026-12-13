// Embedded interactive PTY terminal rendered inside the ACP panel for `terminal-auth` sign-in (Zed-aligned).
import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:xterm/xterm.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/agent/agent_pty.dart';
import 'package:motolii/storage/io/open_in_host.dart' show openInHost;
import 'package:motolii/widgets/painting/app_glyphs.dart' show AppGlyphs;
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/widgets/primitives/controls.dart'
    show IconPress, Pressable;
import 'package:motolii/workspace/agent/magpie.dart';

final _ansiEscapeRe = RegExp(
  r'\x1B(?:\][^\x07\x1B]*(?:\x07|\x1B\\)|\[[0-?]*[ -/]*[@-~]|[@-Z\\-_])',
);
final _httpsUrlRe = RegExp(r'https://[^\s<>"\x27\x60)\]]+');

/// Extracts the latest `https://` login URL from raw text or ANSI terminal output, or null.
String? extractSignInUrl(String raw) {
  final clean = raw.replaceAll(_ansiEscapeRe, '');
  String? found;
  for (final m in _httpsUrlRe.allMatches(clean)) {
    final u = m.group(0)!.replaceAll(RegExp(r'[.,;:!?]+$'), '');
    final parsed = Uri.tryParse(u);
    if (parsed != null && parsed.scheme == 'https' && parsed.host.isNotEmpty) {
      found = u;
    }
  }
  return found;
}

/// Interactive embedded terminal for running an ACP agent's `terminal-auth` login flow in place.
class AgentLoginTerminal extends StatefulWidget {
  const AgentLoginTerminal({
    super.key,
    required this.words,
    required this.env,
    required this.folder,
    required this.title,
    required this.onComplete,
    required this.onCancel,
    this.onCopyCommand,
    this.copied = false,
  });

  final List<String> words;
  final Map<String, String> env;
  final String folder;
  final String title;
  final void Function(int exitCode, String? detectedUrl) onComplete;
  final VoidCallback onCancel;
  final VoidCallback? onCopyCommand;
  final bool copied;

  @override
  State<AgentLoginTerminal> createState() => _AgentLoginTerminalState();
}

class _AgentLoginTerminalState extends State<AgentLoginTerminal> {
  late final Terminal _terminal;
  final _focus = FocusNode(debugLabel: 'agent-login-terminal');
  AgentPtyHandle? _pty;
  StreamSubscription<String>? _outSub;
  String? _detectedUrl;
  String? _spawnError;
  var _running = true;
  var _completed = false;
  final _recentText = StringBuffer();

  @override
  void initState() {
    super.initState();
    _terminal = Terminal(maxLines: 2000);
    _terminal.onOutput = (data) => _pty?.write(data);
    _terminal.onResize = (w, h, _, _) => _pty?.resize(w, h);
    unawaited(_start());
  }

  Future<void> _start() async {
    try {
      final pty = await spawnAgentPty(
        words: widget.words,
        env: widget.env,
        folder: widget.folder,
        columns: _terminal.viewWidth.clamp(40, 200),
        rows: _terminal.viewHeight.clamp(12, 80),
      );
      if (!mounted) {
        unawaited(pty.close());
        return;
      }
      _pty = pty;
      _outSub = pty.output.listen((chunk) {
        _terminal.write(chunk);
        _recentText.write(chunk);
        if (_recentText.length > 8192) {
          final tail = _recentText.toString().substring(
            _recentText.length - 4096,
          );
          _recentText
            ..clear()
            ..write(tail);
        }
        final url = extractSignInUrl(_recentText.toString());
        if (url != null && url != _detectedUrl && mounted) {
          setState(() => _detectedUrl = url);
        }
      });
      final code = await pty.exitCode;
      if (!mounted || _completed) return;
      _completed = true;
      setState(() => _running = false);
      widget.onComplete(code, _detectedUrl);
    } catch (e) {
      if (!mounted || _completed) return;
      _completed = true;
      setState(() {
        _running = false;
        _spawnError = '$e';
      });
      _terminal.write('\r\n$e\r\n');
      widget.onComplete(-1, _detectedUrl);
    }
  }

  @override
  void dispose() {
    _completed = true;
    unawaited(_outSub?.cancel());
    final pty = _pty;
    _pty = null;
    if (pty != null) unawaited(pty.close());
    _focus.dispose();
    super.dispose();
  }

  TerminalTheme _theme() {
    final light = Grey.light;
    final base = TerminalThemes.defaultTheme;
    final bg = WindowTokens.well;
    final fg = Grey.g95;
    final sel = WindowTokens.accent.withValues(alpha: light ? 0.35 : 0.28);
    return TerminalTheme(
      cursor: WindowTokens.accent,
      selection: sel,
      foreground: fg,
      background: bg,
      black: light ? Grey.g91 : Grey.g10,
      red: Role.error,
      green: WindowTokens.accentInk,
      yellow: Role.warning,
      blue: base.blue,
      magenta: base.magenta,
      cyan: base.cyan,
      white: Grey.g91,
      brightBlack: Grey.g56,
      brightRed: Role.error,
      brightGreen: WindowTokens.accent,
      brightYellow: Role.warning,
      brightBlue: base.brightBlue,
      brightMagenta: base.brightMagenta,
      brightCyan: base.brightCyan,
      brightWhite: Grey.g100,
      searchHitBackground: sel,
      searchHitBackgroundCurrent: WindowTokens.accent,
      searchHitForeground: WindowTokens.onAccent,
    );
  }

  @override
  Widget build(BuildContext context) {
    final url = _detectedUrl;
    return Container(
      key: const ValueKey('agent-login-terminal'),
      decoration: BoxDecoration(
        color: WindowTokens.well,
        borderRadius: Shape.round(WindowTokens.radius + 1),
        border: Border.all(color: WindowTokens.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            height: Shape.z(26),
            padding: EdgeInsets.symmetric(horizontal: Shape.s(8)),
            decoration: BoxDecoration(
              color: WindowTokens.card,
              border: Border(bottom: BorderSide(color: WindowTokens.line)),
            ),
            child: Row(
              children: [
                Magpie(dot: Shape.s(1.6), hopping: _running),
                SizedBox(width: Shape.s(6)),
                Expanded(
                  child: Text(
                    widget.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyles.micro(Grey.g91),
                  ),
                ),
                if (url != null) ...[
                  Pressable(
                    key: const ValueKey('agent-login-terminal-open-url'),
                    tip: 'Open sign-in page in browser',
                    onTap: () => unawaited(openInHost(url)),
                    builder: (_, hot) => Padding(
                      padding: EdgeInsets.symmetric(horizontal: Shape.s(4)),
                      child: Text(
                        'Open URL ↗',
                        style: TextStyles.micro(
                          hot ? Grey.g100 : WindowTokens.accentInk,
                        ).copyWith(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                  SizedBox(width: Shape.s(4)),
                ],
                if (widget.onCopyCommand != null) ...[
                  Pressable(
                    tip: 'Copy terminal command',
                    onTap: widget.onCopyCommand,
                    builder: (_, hot) => Padding(
                      padding: EdgeInsets.symmetric(horizontal: Shape.s(4)),
                      child: Text(
                        widget.copied ? 'Copied' : 'Copy',
                        style: TextStyles.micro(
                          widget.copied
                              ? WindowTokens.accentInk
                              : (hot ? Grey.g95 : Grey.g63),
                        ),
                      ),
                    ),
                  ),
                  SizedBox(width: Shape.s(2)),
                ],
                IconPress(
                  (ink) =>
                      Glyph(AppGlyphs.close, size: Shape.z(10), color: ink),
                  key: const ValueKey('agent-login-terminal-cancel'),
                  tip: 'Close terminal',
                  onTap: widget.onCancel,
                ),
              ],
            ),
          ),
          if (_spawnError != null)
            Padding(
              padding: EdgeInsets.all(Shape.s(8)),
              child: Text(_spawnError!, style: TextStyles.micro(Role.error)),
            )
          else
            SizedBox(
              height: Shape.z(230),
              child: TerminalView(
                _terminal,
                focusNode: _focus,
                autofocus: true,
                theme: _theme(),
                padding: EdgeInsets.all(Shape.s(6)),
                textStyle: TerminalStyle(
                  fontSize: TextStyles.px(11),
                  fontFamily:
                      TextStyles.code(Grey.g95).fontFamily ?? 'monospace',
                ),
                keyboardAppearance: Grey.light
                    ? Brightness.light
                    : Brightness.dark,
              ),
            ),
        ],
      ),
    );
  }
}
