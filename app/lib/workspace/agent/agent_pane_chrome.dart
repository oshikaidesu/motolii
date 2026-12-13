// Session header bar, plan strip, live context chips, and agent picker UI for AgentPane.
part of 'agent_pane.dart';

extension _AgentPaneChrome on _AgentPaneState {
  Widget _sessionBar(List<AcpChatSession> sessions) => Container(
    padding: EdgeInsets.symmetric(
      horizontal: WindowTokens.inset,
      vertical: Shape.s(4),
    ),
    decoration: BoxDecoration(
      color: WindowTokens.body,
      border: Border(bottom: BorderSide(color: WindowTokens.line)),
    ),
    child: SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final (i, s) in sessions.indexed) ...[
            if (i > 0) SizedBox(width: Shape.s(4)),
            Pressable(
              onTap: () {
                _refresh(() => _signInOpenedAtEpoch = null);
                _activeIndex.value = i;
                _syncMcpFor(s);
              },
              builder: (context, hot) {
                final active = i == _activeIndex.value;
                return Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: Shape.s(8),
                    vertical: Shape.s(3),
                  ),
                  decoration: BoxDecoration(
                    color: active
                        ? WindowTokens.card
                        : (hot ? WindowTokens.raised : WindowTokens.well),
                    borderRadius: Shape.round(WindowTokens.chipRadius + 2),
                    border: Border.all(
                      color: active
                          ? WindowTokens.accentInk.withValues(alpha: 0.7)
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
                          color: s.sending
                              ? Accent.fill
                              : (active ? Grey.g76 : Grey.g44),
                        ),
                      ),
                      SizedBox(width: Shape.s(5)),
                      Text(
                        '${s.agentName} #${i + 1}',
                        style: TextStyles.micro(
                          active || hot ? Grey.g95 : Grey.g63,
                        ),
                      ),
                      SizedBox(width: Shape.s(5)),
                      Pressable(
                        onTap: () => _closeSession(i),
                        builder: (_, closeHot) => Text(
                          '×',
                          style: TextStyles.micro(
                            closeHot ? Grey.g95 : Grey.g56,
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ],
        ],
      ),
    ),
  );

  Widget _planBar(List<PlanEntry> entries) => Container(
    margin: EdgeInsets.fromLTRB(
      WindowTokens.inset,
      Shape.s(6),
      WindowTokens.inset,
      0,
    ),
    padding: EdgeInsets.symmetric(horizontal: Shape.s(8), vertical: Shape.s(6)),
    decoration: BoxDecoration(
      color: WindowTokens.card,
      borderRadius: Shape.round(WindowTokens.radius + 2),
      border: Border.all(color: WindowTokens.line),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final p in entries.take(6))
          Padding(
            padding: EdgeInsets.only(bottom: Shape.s(2)),
            child: Row(
              children: [
                Text(
                  switch (p.status) {
                    PlanEntryStatus.completed => '✓ ',
                    PlanEntryStatus.inProgress => '● ',
                    PlanEntryStatus.pending => '○ ',
                  },
                  style: TextStyles.micro(
                    p.status == PlanEntryStatus.completed
                        ? Accent.ink
                        : p.status == PlanEntryStatus.inProgress
                        ? Accent.fill
                        : Grey.g56,
                  ),
                ),
                Expanded(
                  child: Text(
                    p.content,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyles.micro(
                      p.status == PlanEntryStatus.completed
                          ? Grey.g56
                          : Grey.g91,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    ),
  );

  AgentMediaItem _toMedia(EntryVisual v) => AgentMediaItem(
    path: v.path,
    base64: v.base64,
    label: v.label,
    badge: v.badge,
    swatches: v.swatches,
  );

  /// Live View & editing context strip above the composer: shows the exact stage /
  /// 2x2 sheet / reference the agent is currently looking at, plus selection & playhead.
  Widget _with(BuildContext context, AcpChatSession talk) {
    Widget strip(String summary) {
      final latest = talk.latestVisual;
      final latestItem = latest != null ? _toMedia(latest) : null;
      final hasThumb =
          latestItem != null && resolveAgentMediaProvider(latestItem) != null;
      return Padding(
        padding: EdgeInsets.fromLTRB(
          WindowTokens.inset,
          Shape.s(6),
          WindowTokens.inset,
          0,
        ),
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: Shape.s(8),
            vertical: Shape.s(5),
          ),
          decoration: BoxDecoration(
            color: WindowTokens.card,
            borderRadius: Shape.round(WindowTokens.radius + 2),
            border: Border.all(
              color: talk.sending
                  ? WindowTokens.accentInk.withValues(alpha: 0.45)
                  : WindowTokens.line,
            ),
          ),
          child: Row(
            children: [
              if (hasThumb) ...[
                AgentLiveViewThumb(item: latestItem),
                SizedBox(width: Shape.s(8)),
              ] else ...[
                Magpie(dot: Shape.s(2), hopping: talk.sending),
                SizedBox(width: Shape.s(7)),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        if (hasThumb) ...[
                          Magpie(dot: Shape.s(1.6), hopping: talk.sending),
                          SizedBox(width: Shape.s(5)),
                        ],
                        Expanded(
                          child: Text(
                            summary,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyles.micro(Grey.g91),
                          ),
                        ),
                      ],
                    ),
                    if (hasThumb) ...[
                      SizedBox(height: Shape.s(2)),
                      Pressable(
                        onTap: () =>
                            showAgentImageLightbox(context, latestItem),
                        cursor: SystemMouseCursors.click,
                        builder: (_, h) => Row(
                          children: [
                            if (latestItem.badge.isNotEmpty) ...[
                              Text(
                                latestItem.badge,
                                style: TextStyles.micro(Accent.ink).copyWith(
                                  fontSize: TextStyles.px(8.5),
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              SizedBox(width: Shape.s(4)),
                            ],
                            Expanded(
                              child: Text(
                                'Viewing: ${latestItem.displayName}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyles.micro(
                                  h ? Grey.g95 : Grey.g56,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (talk.sending) ...[
                SizedBox(width: Shape.s(6)),
                Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: Shape.s(5),
                    vertical: Shape.s(1.5),
                  ),
                  decoration: BoxDecoration(
                    color: WindowTokens.well,
                    borderRadius: Shape.round(WindowTokens.chipRadius),
                    border: Border.all(
                      color: WindowTokens.accentInk.withValues(alpha: 0.55),
                    ),
                  ),
                  child: Text(
                    'LIVE',
                    style: TextStyles.micro(Accent.ink).copyWith(
                      fontSize: TextStyles.px(8.5),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    }

    if (widget.previewSituation case final preset?) {
      return strip(preset);
    }
    final ws = WorkspaceScope.of(context, {
      WorkspaceAspect.picked,
      WorkspaceAspect.document,
      WorkspaceAspect.layers,
      WorkspaceAspect.structure,
      WorkspaceAspect.view,
    });
    // Precompute layer/card prefix outside the 60fps playhead listener so playback does zero FFI/disk I/O.
    final prefix = situationPrefix(ws);
    return ListenableBuilder(
      listenable: ws.playhead.moment,
      builder: (context, _) => strip(formatSituation(prefix, ws)),
    );
  }

  /// Subtle 0ms context chips above the composer — short labels only, never raw prompt templates.
  Widget _contextChips(BuildContext context, AcpChatSession talk) {
    final ws = WorkspaceScope.of(context, {
      WorkspaceAspect.picked,
      WorkspaceAspect.document,
      WorkspaceAspect.layers,
      WorkspaceAspect.structure,
      WorkspaceAspect.view,
    });
    final chips = contextChipsFor(
      ws,
      talkMode: talk.turnMode == AgentTurnMode.talk,
    );
    if (chips.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.fromLTRB(
        WindowTokens.inset,
        Shape.s(5),
        WindowTokens.inset,
        Shape.s(2),
      ),
      child: Wrap(
        spacing: Shape.s(5),
        runSpacing: Shape.s(4),
        children: [
          for (final c in chips)
            Pressable(
              key: ValueKey('agent-chip-${c.id}'),
              onTap: () {
                if (talk.ready && !talk.sending) {
                  _send(talk, c.prompt);
                } else {
                  _say.text = c.label;
                  _say.selection = TextSelection.collapsed(
                    offset: c.label.length,
                  );
                }
              },
              builder: (context, h) => Container(
                padding: EdgeInsets.symmetric(
                  horizontal: Shape.s(7),
                  vertical: Shape.s(3),
                ),
                decoration: BoxDecoration(
                  color: h ? WindowTokens.well : WindowTokens.card,
                  borderRadius: Shape.round(WindowTokens.chipRadius),
                  border: Border.all(
                    color: h ? Accent.fill : WindowTokens.line,
                  ),
                ),
                child: Text(
                  c.label,
                  style: TextStyles.micro(h ? Grey.g100 : Grey.g76),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget Function(Color) _headerGlyph(AppGlyphs g) =>
      (ink) => Glyph(g, size: Shape.z(11), color: ink);

  _AgentSessionIdentity _sessionIdentity(AcpChatSession talk) {
    if (_sessionIdentities[talk] case final cached?) return cached;
    final lowerName = talk.agentName.trim().toLowerCase();
    for (final a in _loadedAgents) {
      if (a.name == talk.agentName || a.id.toLowerCase() == lowerName) {
        return (id: a.id, iconUrl: a.iconUrl, isCustom: a.method == 'custom');
      }
    }
    return (id: lowerName, iconUrl: '', isCustom: false);
  }

  bool _isActiveAgent(AcpChatSession? talk, AgentEntry a) {
    if (talk == null) return false;
    if (_sessionIdentities[talk] case final meta?) return meta.id == a.id;
    return talk.agentName == a.name ||
        talk.agentName.trim().toLowerCase() == a.id.toLowerCase();
  }

  Widget _sessionIcon(
    AcpChatSession talk, {
    required double size,
    double? fallbackSize,
    required Color color,
  }) {
    final meta = _sessionIdentity(talk);
    return AgentIcon(
      agentId: meta.id,
      iconUrl: meta.iconUrl,
      ownFolder: _iconFolder,
      isCustom: meta.isCustom,
      size: size,
      slotSize: size,
      fallbackSize: fallbackSize ?? Shape.z(13),
      color: color,
    );
  }

  Widget _header(AcpChatSession? talk, bool listing) {
    if (listing && talk != null) {
      return PanelHeader(
        _addingThread ? 'New Thread' : 'Switch Agent',
        leading: IconPress(
          _headerGlyph(AppGlyphs.back),
          key: const ValueKey('agent-picker-back'),
          tip: 'Back to ${talk.agentName}',
          onTap: () => _refresh(() {
            _addingThread = false;
            _choosing = false;
          }),
        ),
        trailing: [
          IconPress(
            _headerGlyph(AppGlyphs.reload),
            key: const ValueKey('agent-refresh'),
            tip: 'Refresh agents',
            onTap: _reloadAgents,
          ),
        ],
      );
    }
    if (listing) {
      return PanelHeader(
        'Agent',
        trailing: [
          IconPress(
            _headerGlyph(AppGlyphs.reload),
            key: const ValueKey('agent-refresh'),
            tip: 'Refresh agents',
            onTap: _reloadAgents,
          ),
        ],
      );
    }
    return PanelHeader(
      talk!.agentName,
      leading: _sessionIcon(talk, size: Shape.z(14), color: Grey.g91),
      trailing: [
        if (talk.line.isNotEmpty ||
            talk.ways.isNotEmpty ||
            talk.needsSignIn) ...[
          _authTrigger(talk),
          SizedBox(width: Shape.s(4)),
        ],
        IconPress(
          _headerGlyph(AppGlyphs.plus),
          key: const ValueKey('agent-new-thread'),
          tip: 'New thread',
          onTap: () => _refresh(() {
            _signInOpenedAtEpoch = null;
            _addingThread = true;
            _choosing = true;
          }),
        ),
        SizedBox(width: Shape.s(2)),
        _switchTrigger(
          onTap: () => _refresh(() {
            _signInOpenedAtEpoch = null;
            _addingThread = false;
            _choosing = true;
          }),
        ),
      ],
    );
  }

  Widget _authTrigger(AcpChatSession talk) {
    final open = _isSignInOpen(talk);
    final disconnected = !talk.ready && !talk.starting && !talk.signingIn;
    final String? label;
    final Color dot;
    final Color textColor;
    if (talk.signingIn) {
      label = 'Waiting';
      dot = Role.warning;
      textColor = Grey.g76;
    } else if (talk.starting) {
      label = 'Connecting';
      dot = Grey.g56;
      textColor = Grey.g63;
    } else if (talk.needsSignIn) {
      label = 'Sign in';
      dot = Role.error;
      textColor = Role.error;
    } else if (disconnected) {
      label = 'Disconnected';
      dot = Role.error;
      textColor = Role.error;
    } else {
      label = null;
      dot = WindowTokens.accentInk;
      textColor = open ? Grey.g95 : Grey.g76;
    }
    final locked = talk.needsSignIn || talk.signingIn;
    return Pressable(
      key: const ValueKey('agent-sign-in'),
      tactile: true,
      tip: talk.ready
          ? (talk.authStatusLabel.isNotEmpty
                ? 'Signed in (${talk.authStatusLabel}) · Account options'
                : 'Signed in · Account & sign-in options')
          : 'Sign in to ${talk.agentName}',
      onTap: locked
          ? null
          : () => _refresh(() {
              if (!open) {
                talk.clearSignInNotice();
                _signInOpenedAtEpoch = talk.signInSuccessCount;
              } else {
                _signInOpenedAtEpoch = null;
              }
            }),
      builder: (context, hot) => AnimatedContainer(
        duration: Motion.durOf(context, Motion.effectsFastDur),
        curve: Motion.curveOf(context, Motion.effectsFastCurve),
        constraints: BoxConstraints(
          minWidth: Shape.z(20),
          minHeight: Shape.z(20),
        ),
        height: Shape.z(20),
        padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
        decoration: BoxDecoration(
          color: (open && !locked) || hot
              ? WindowTokens.card
              : DarkGrey.transparent,
          borderRadius: Shape.round(WindowTokens.chipRadius),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: Shape.z(6),
              height: Shape.z(6),
              decoration: BoxDecoration(shape: BoxShape.circle, color: dot),
            ),
            if (label != null) ...[
              SizedBox(width: Shape.s(5)),
              Text(
                label,
                style: TextStyles.micro(
                  hot && !locked ? Grey.g95 : textColor,
                ).copyWith(fontWeight: disconnected ? FontWeight.w600 : null),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _signInNoticeBanner(AcpChatSession talk, String notice) => Container(
    key: const ValueKey('agent-sign-in-notice'),
    padding: EdgeInsets.fromLTRB(
      WindowTokens.inset,
      Shape.s(4),
      Shape.s(6),
      Shape.s(4),
    ),
    decoration: BoxDecoration(
      color: WindowTokens.card,
      border: Border(bottom: BorderSide(color: WindowTokens.line)),
    ),
    child: Row(
      children: [
        Glyph(
          AppGlyphs.check,
          size: Shape.z(11),
          color: WindowTokens.accentInk,
        ),
        SizedBox(width: Shape.s(6)),
        Expanded(
          child: Text(
            notice,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyles.micro(Grey.g91),
          ),
        ),
        IconPress(
          _headerGlyph(AppGlyphs.close),
          key: const ValueKey('agent-sign-in-notice-close'),
          tip: 'Dismiss',
          onTap: talk.clearSignInNotice,
        ),
      ],
    ),
  );

  Widget _switchTrigger({required VoidCallback onTap}) => Pressable(
    key: const ValueKey('agent-switch-trigger'),
    tip: 'Switch agent',
    onTap: onTap,
    builder: (_, hot) {
      final ink = hot ? Grey.g95 : Grey.g63;
      return AnimatedContainer(
        duration: Motion.dur,
        curve: Motion.ease,
        height: Shape.z(20),
        padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
        decoration: BoxDecoration(
          color: hot ? WindowTokens.card : DarkGrey.transparent,
          borderRadius: Shape.round(WindowTokens.chipRadius),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Switch', style: TextStyles.micro(ink)),
            SizedBox(width: Shape.s(3)),
            DisclosureTriangle(open: true, color: ink, size: 9),
          ],
        ),
      );
    },
  );

  Widget _list(AcpChatSession? talk) => FutureBuilder<List<AgentEntry>>(
    future: _agents,
    initialData: widget.previewAgents,
    builder: (context, list) {
      if (!list.hasData) return _note('Loading agents…');
      final word = _find.text.trim().toLowerCase();
      bool isLegacy(AgentEntry a) {
        final lo = a.name.toLowerCase();
        return lo.contains('(legacy') || lo.contains('legacy id');
      }

      final shown = [
        for (final a in list.data!)
          if ((word.isNotEmpty || !isLegacy(a)) &&
              (a.name.toLowerCase().contains(word) ||
                  a.description.toLowerCase().contains(word)))
            a,
      ];
      if (list.data!.isEmpty) {
        return _note('No agent list: offline, and never read before');
      }
      if (shown.isEmpty) return _note('No matching agents');
      final installed = [
        for (final a in shown)
          if (a.installed) a,
      ];
      final registry = [
        for (final a in shown)
          if (!a.installed) a,
      ];
      final rows = <Object>[
        if (installed.isNotEmpty) ...[
          ('Installed', installed.length, false),
          ...installed,
        ],
        if (registry.isNotEmpty) ...[
          ('Registry', registry.length, installed.isNotEmpty),
          ...registry,
        ],
      ];
      return RawScrollbar(
        controller: _listScroll,
        child: ListView.builder(
          controller: _listScroll,
          primary: false,
          padding: EdgeInsets.fromLTRB(
            WindowTokens.inset,
            Shape.s(4),
            WindowTokens.inset,
            Shape.s(12),
          ),
          itemCount: rows.length,
          itemBuilder: (_, i) {
            final row = rows[i];
            if (row is (String, int, bool)) {
              return _section(row.$1, row.$2, divider: row.$3);
            }
            final entry = row as AgentEntry;
            return _agentRow(entry, active: _isActiveAgent(talk, entry));
          },
        ),
      );
    },
  );

  Widget _section(String title, int count, {bool divider = false}) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (divider)
        Padding(
          padding: EdgeInsets.symmetric(vertical: Shape.s(6)),
          child: Container(height: 1, color: WindowTokens.line),
        ),
      Padding(
        padding: EdgeInsets.fromLTRB(
          Shape.s(8),
          divider ? Shape.s(2) : Shape.s(4),
          Shape.s(8),
          Shape.s(4),
        ),
        child: Text(
          '$title · $count',
          style: TextStyles.micro(Grey.g63)
              .copyWith(fontWeight: FontWeight.w600),
        ),
      ),
    ],
  );

  Widget _agentRow(AgentEntry a, {required bool active}) => Padding(
    padding: EdgeInsets.symmetric(vertical: Shape.s(1)),
    child: Pressable(
      key: ValueKey('agent-row-${a.id}'),
      onTap: () => _choose(a),
      builder: (context, hot) {
        final installing = _installingAgentId == a.id;
        final bg = active || installing || hot
            ? WindowTokens.card
            : DarkGrey.transparent;
        final iconInk = active || installing || hot
            ? Grey.g95
            : (a.installed ? Grey.g91 : Grey.g76);
        return AnimatedContainer(
          duration: Motion.durOf(context, Motion.effectsFastDur),
          curve: Motion.curveOf(context, Motion.effectsFastCurve),
          constraints: BoxConstraints(minHeight: Shape.z(36)),
          padding: EdgeInsets.symmetric(
            horizontal: Shape.s(8),
            vertical: Shape.s(5),
          ),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: Shape.round(WindowTokens.radius),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  AgentIcon(
                    agentId: a.id,
                    iconUrl: a.iconUrl,
                    ownFolder: _iconFolder,
                    isCustom: a.method == 'custom',
                    size: Shape.z(16),
                    slotSize: Shape.z(20),
                    fallbackSize: Shape.z(13),
                    color: iconInk,
                  ),
                  SizedBox(width: Shape.s(8)),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          a.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style:
                              TextStyles.name(
                                active || installing || hot || a.installed
                                    ? Grey.g95
                                    : Grey.g91,
                              ).copyWith(
                                fontWeight: active || installing || a.installed
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                              ),
                        ),
                        if (installing) ...[
                          SizedBox(height: Shape.s(1)),
                          Text(
                            _installLabel.isNotEmpty
                                ? _installLabel
                                : 'Installing…',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyles.micro(WindowTokens.accentInk),
                          ),
                        ] else if (a.description.isNotEmpty) ...[
                          SizedBox(height: Shape.s(1)),
                          Text(
                            a.description,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyles.micro(
                              active || hot ? Grey.g63 : Grey.g56,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (installing) ...[
                    SizedBox(width: Shape.s(6)),
                    IconPress(
                      _headerGlyph(AppGlyphs.close),
                      tip: 'Cancel install',
                      onTap: _cancelInstall,
                    ),
                  ] else if (active) ...[
                    SizedBox(width: Shape.s(8)),
                    Glyph(
                      AppGlyphs.check,
                      size: Shape.z(11),
                      color: WindowTokens.accentInk,
                    ),
                  ] else if (a.installed && hot) ...[
                    SizedBox(width: Shape.s(8)),
                    DisclosureTriangle(open: false, color: Grey.g63, size: 10),
                  ] else if (!a.installed && hot) ...[
                    SizedBox(width: Shape.s(8)),
                    Text(
                      a.binarySpec != null ? 'Install' : 'Connect',
                      style: TextStyles.micro(Grey.g63)
                          .copyWith(fontWeight: FontWeight.w500),
                    ),
                  ],
                ],
              ),
              if (installing) ...[
                SizedBox(height: Shape.s(5)),
                ClipRRect(
                  borderRadius: Shape.round(1),
                  child: Container(
                    height: Shape.z(2),
                    color: WindowTokens.well,
                    alignment: Alignment.centerLeft,
                    child: FractionallySizedBox(
                      widthFactor: (_installFraction ?? 0.35).clamp(0.05, 1.0),
                      child: Container(color: WindowTokens.accent),
                    ),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    ),
  );

  Widget _note(String s) => Padding(
    padding: EdgeInsets.all(WindowTokens.inset),
    child: Text(s, style: TextStyles.label()),
  );

  /// Clean empty state introducing the connected agent workspace.
  Widget _intro({bool choose = false}) => Padding(
    padding: EdgeInsets.fromLTRB(
      WindowTokens.inset,
      Shape.s(12),
      WindowTokens.inset,
      Shape.s(8),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Magpie(),
            SizedBox(width: Shape.s(10)),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    choose ? 'Choose an Agent' : 'Visual Motion Agent',
                    style: TextStyles.name(Grey.g95, 13, FontWeight.w600),
                  ),
                  SizedBox(height: Shape.s(2)),
                  Text(
                    choose
                        ? 'Connects directly to your stage, layers, and preview.'
                        : 'Selection, playhead, layers, and live stage previews stay in sync.',
                    style: TextStyles.micro(Grey.g56),
                  ),
                ],
              ),
            ),
          ],
        ),
      ],
    ),
  );
}

/// Official monochrome ACP agent SVG icon drawn directly without a badge box,
/// falling back to a quiet monochrome glyph while loading or unavailable.
class AgentIcon extends StatefulWidget {
  const AgentIcon({
    super.key,
    required this.agentId,
    required this.ownFolder,
    this.iconUrl = '',
    this.isCustom = false,
    this.size,
    this.slotSize,
    this.fallbackSize,
    this.color,
    this.fallbackColor,
  });

  final String agentId;
  final String iconUrl;
  final String ownFolder;
  final bool isCustom;
  final double? size;
  final double? slotSize;
  final double? fallbackSize;
  final Color? color;
  final Color? fallbackColor;

  @override
  State<AgentIcon> createState() => _AgentIconState();
}

class _AgentIconState extends State<AgentIcon> {
  String? _svg;
  int _loadGen = 0;

  @override
  void initState() {
    super.initState();
    _syncOrFetch();
  }

  @override
  void didUpdateWidget(AgentIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.agentId != widget.agentId ||
        oldWidget.iconUrl != widget.iconUrl ||
        oldWidget.ownFolder != widget.ownFolder) {
      _syncOrFetch();
    }
  }

  void _syncOrFetch() {
    final gen = ++_loadGen;
    final cached = cachedAgentIconSvg(widget.agentId, widget.ownFolder);
    _svg = cached;
    if (cached != null || widget.iconUrl.trim().isEmpty) return;
    unawaited(
      fetchAgentIconSvg(widget.agentId, widget.iconUrl, widget.ownFolder).then((
        fetched,
      ) {
        if (!mounted || gen != _loadGen || fetched == null) return;
        setState(() => _svg = fetched);
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final iconSize = widget.size ?? Shape.z(16);
    final slot = widget.slotSize ?? Shape.z(20);
    final fbSize = widget.fallbackSize ?? Shape.z(13);
    final ink = widget.color ?? Grey.g91;
    final fallback = Glyph(
      widget.isCustom ? AppGlyphs.code : AppGlyphs.sparkle,
      size: fbSize,
      color: widget.fallbackColor ?? Grey.g44,
    );
    final svg = _svg;
    return SizedBox(
      width: slot,
      height: slot,
      child: Center(
        child: svg != null
            ? SvgPicture.string(
                svg,
                width: iconSize,
                height: iconSize,
                fit: BoxFit.contain,
                theme: SvgTheme(currentColor: ink),
                colorFilter: ColorFilter.mode(ink, BlendMode.srcIn),
                placeholderBuilder: (_) => fallback,
                errorBuilder: (_, _, _) => fallback,
              )
            : fallback,
      ),
    );
  }
}
