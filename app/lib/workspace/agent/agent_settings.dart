// Exposes every session parameter an ACP agent declares (model, effort/thought_level,
// mode, custom select/boolean options, legacy session modes, and context usage) as
// individual 1-click chips with dedicated scrollable menus. Motolii keeps no hardcoded
// model or effort list: everything shown comes directly from the ACP session.
import 'dart:math' as math;

import 'package:acpd/acpd.dart'
    show
        SessionConfigBooleanOption,
        SessionConfigGroupedOptions,
        SessionConfigOption,
        SessionConfigOptionCategory,
        SessionConfigSelectOptionValue,
        SessionConfigUngroupedOptions,
        SessionModeState;
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/overlays/context_menu.dart';
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;
import 'package:motolii/workspace/agent/acp_chat_session.dart';

class AgentSettings extends StatefulWidget {
  const AgentSettings(this.talk, {super.key});
  final AcpChatSession talk;

  @override
  State<AgentSettings> createState() => _AgentSettingsState();
}

class _AgentSettingsState extends State<AgentSettings> {
  final _menu = GlobalKey<ContextMenuState>();

  static int _rank(SessionConfigOption o) {
    final cat = o.category;
    final lowId = o.id.toLowerCase();
    if (cat == SessionConfigOptionCategory.model || lowId == 'model') return 0;
    if (cat == SessionConfigOptionCategory.thoughtLevel ||
        lowId.contains('effort') ||
        lowId.contains('thought') ||
        lowId.contains('reason')) {
      return 1;
    }
    if (cat == SessionConfigOptionCategory.mode || lowId == 'mode') return 2;
    return 3;
  }

  List<SessionConfigOption> get _ordered {
    final list = [...widget.talk.options];
    list.sort((a, b) => _rank(a).compareTo(_rank(b)));
    return list;
  }

  bool get _hasModeOption => widget.talk.options.any(
    (o) =>
        o.category == SessionConfigOptionCategory.mode ||
        o.id.toLowerCase() == 'mode',
  );

  static List<({String value, String name, String? about})> _choices(
    SessionConfigSelectOptionValue o,
  ) => [
    for (final c in switch (o.options) {
      SessionConfigUngroupedOptions(:final options) => options,
      SessionConfigGroupedOptions(:final groups) => [
        for (final g in groups) ...g.options,
      ],
    })
      (value: c.value, name: c.name, about: c.description),
  ];

  static String _currentLabel(SessionConfigSelectOptionValue o) =>
      _choices(o).where((c) => c.value == o.currentValue).firstOrNull?.name ??
      o.currentValue;

  static String _chipLabel(SessionConfigSelectOptionValue o) {
    final val = _currentLabel(o);
    if (o.category == SessionConfigOptionCategory.model ||
        o.id.toLowerCase() == 'model') {
      return val;
    }
    return '${o.name}: $val';
  }

  void _openSelect(Offset global, SessionConfigSelectOptionValue o) {
    final box = _menu.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    final items = <ContextMenuItem>[
      ContextMenuItem(o.name, null, id: 'agent-${o.id}'),
      const ContextMenuItem.rule(),
    ];
    switch (o.options) {
      case SessionConfigUngroupedOptions(:final options):
        for (final c in options) {
          items.add(
            ContextMenuItem(
              c.name,
              () => widget.talk.choose(o.id, c.value),
              keys: c.value == o.currentValue ? '✓' : '',
              why: c.description ?? '',
              id: 'agent-${o.id}-${c.value}',
            ),
          );
        }
      case SessionConfigGroupedOptions(:final groups):
        for (final (gi, g) in groups.indexed) {
          if (gi > 0) items.add(const ContextMenuItem.rule());
          items.add(ContextMenuItem(g.name, null, id: 'agent-${o.id}-g-$gi'));
          for (final c in g.options) {
            items.add(
              ContextMenuItem(
                '  ${c.name}',
                () => widget.talk.choose(o.id, c.value),
                keys: c.value == o.currentValue ? '✓' : '',
                why: c.description ?? '',
                id: 'agent-${o.id}-${c.value}',
              ),
            );
          }
        }
    }
    _menu.currentState?.show(box.globalToLocal(global), items);
  }

  void _openLegacyModes(Offset global, SessionModeState modes) {
    final box = _menu.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    _menu.currentState?.show(box.globalToLocal(global), [
      const ContextMenuItem('Mode', null, id: 'agent-legacy-mode'),
      const ContextMenuItem.rule(),
      for (final m in modes.availableModes)
        ContextMenuItem(
          m.name,
          () => widget.talk.chooseMode(m.id),
          keys: m.id == modes.currentModeId ? '✓' : '',
          why: m.description ?? '',
          id: 'agent-mode-${m.id}',
        ),
    ]);
  }

  void _openUsage(Offset global, List<(String, String)> rows) {
    final box = _menu.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    _menu.currentState?.show(box.globalToLocal(global), [
      for (final (name, said) in rows)
        ContextMenuItem(name, null, why: said, id: 'agent-usage-$name'),
    ]);
  }

  Widget _pill({
    required Key key,
    required String label,
    required VoidCallback onTap,
    bool active = false,
  }) => Pressable(
    key: key,
    onTap: onTap,
    builder: (context, h) => Container(
      constraints: const BoxConstraints(maxWidth: 200),
      padding: EdgeInsets.symmetric(
        horizontal: Shape.s(6),
        vertical: Shape.s(2),
      ),
      decoration: BoxDecoration(
        color: active ? WindowTokens.raised : WindowTokens.card,
        borderRadius: Shape.round(WindowTokens.chipRadius),
        border: Border.all(
          color: active ? Accent.fill : (h ? Grey.g44 : WindowTokens.line),
        ),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyles.micro(
          active ? Accent.ink : (h ? Grey.g95 : Grey.g76),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final talk = widget.talk;
    final ordered = _ordered;
    final legacyModes = !_hasModeOption ? talk.modes : null;
    final usageRows = _usage(talk);
    final share = (talk.used != null && (talk.size ?? 0) > 0)
        ? talk.used! / talk.size!
        : null;
    return ContextMenu(
      key: _menu,
      child: Wrap(
        spacing: Shape.s(4),
        runSpacing: Shape.s(4),
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          for (final o in ordered)
            switch (o) {
              SessionConfigSelectOptionValue() => Builder(
                builder: (b) => _pill(
                  key: ValueKey('agent-opt-${o.id}'),
                  label: '${_chipLabel(o)} ▾',
                  onTap: () {
                    final box = b.findRenderObject() as RenderBox?;
                    if (box != null) {
                      _openSelect(box.localToGlobal(Offset.zero), o);
                    }
                  },
                ),
              ),
              SessionConfigBooleanOption() => _pill(
                key: ValueKey('agent-bool-${o.id}'),
                label: '${o.name}: ${o.currentValue ? 'On' : 'Off'}',
                active: o.currentValue,
                onTap: () => talk.chooseBool(o.id, !o.currentValue),
              ),
            },
          if (legacyModes != null && legacyModes.availableModes.isNotEmpty)
            Builder(
              builder: (b) {
                final cur = legacyModes.availableModes
                    .where((m) => m.id == legacyModes.currentModeId)
                    .firstOrNull;
                return _pill(
                  key: const ValueKey('agent-opt-mode'),
                  label: 'Mode: ${cur?.name ?? legacyModes.currentModeId} ▾',
                  onTap: () {
                    final box = b.findRenderObject() as RenderBox?;
                    if (box != null) {
                      _openLegacyModes(
                        box.localToGlobal(Offset.zero),
                        legacyModes,
                      );
                    }
                  },
                );
              },
            ),
          if (share != null)
            Builder(
              builder: (b) => Pressable(
                key: const ValueKey('agent-usage-ring'),
                onTap: usageRows.isEmpty
                    ? null
                    : () {
                        final box = b.findRenderObject() as RenderBox?;
                        if (box != null) {
                          _openUsage(box.localToGlobal(Offset.zero), usageRows);
                        }
                      },
                builder: (_, _) => Padding(
                  padding: EdgeInsets.symmetric(horizontal: Shape.s(2)),
                  child: CustomPaint(
                    size: Size.square(Shape.z(12)),
                    painter: _Ring(share),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// The usage the agent reported, as rows of the menu: the context in use, then each limit window.
List<(String, String)> _usage(AcpChatSession talk) {
  final (used, size) = (talk.used, talk.size);
  final windows = talk.limit['unifiedWindows'];
  return [
    if (used != null && size != null && size > 0)
      (
        'Context',
        '${_tokens(used)} of ${_tokens(size)} · ${(used * 100 / size).round()}%',
      ),
    if (windows is Map)
      for (final MapEntry(:key, :value) in windows.entries)
        if (value is Map && value['utilization'] is num)
          (
            '${_window('$key')} limit',
            '${((value['utilization'] as num) * 100).round()}% used',
          ),
  ];
}

String _tokens(int n) => n >= 1000000
    ? '${(n / 1000000).toStringAsFixed(n % 1000000 == 0 ? 0 : 1)}M'
    : n >= 1000
    ? '${(n / 1000).round()}k'
    : '$n';

/// A limit window's name as people say it: `seven_day` is 7-day, `five_hour` is 5-hour.
String _window(String key) {
  const numbers = {'one': '1', 'five': '5', 'seven': '7'};
  final parts = key.split('_');
  return parts.length == 2 && numbers[parts[0]] != null
      ? '${numbers[parts[0]]}-${parts[1]}'
      : key.replaceAll('_', ' ');
}

/// How much of the context is in use, as a ring that fills clockwise from the top.
class _Ring extends CustomPainter {
  _Ring(this.share);
  final double share;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = size.width / 6;
    final box = (Offset.zero & size).deflate(stroke / 2);
    canvas.drawCircle(
      box.center,
      box.width / 2,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..color = Grey.g38,
    );
    canvas.drawArc(
      box,
      -math.pi / 2,
      2 * math.pi * share.clamp(0, 1),
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeCap = StrokeCap.round
        ..color = WindowTokens.accent,
    );
  }

  @override
  bool shouldRepaint(_Ring old) => old.share != share;
}
