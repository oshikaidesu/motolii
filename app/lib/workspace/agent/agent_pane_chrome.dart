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
                _activeIndex.value = i;
                _syncMcpFor(s);
              },
              builder: (_, hot) {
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

  Widget _link(String label, VoidCallback onTap) => Pressable(
    onTap: onTap,
    builder: (context, h) => Padding(
      padding: EdgeInsets.only(left: Shape.s(10)),
      child: Text(label, style: TextStyles.label(h ? Grey.g95 : Grey.g63)),
    ),
  );

  Widget _list() => FutureBuilder(
    future: _agents,
    builder: (context, list) {
      if (!list.hasData) return _note('Reading the ACP registry');
      final word = _find.text.toLowerCase();
      final shown = [
        for (final a in list.data!)
          if (a.name.toLowerCase().contains(word) ||
              a.description.toLowerCase().contains(word))
            a,
      ];
      if (list.data!.isEmpty) {
        return _note('No agent list: offline, and never read before');
      }
      if (shown.isEmpty) return _note('No matching agents');
      final ready = [
        for (final a in shown)
          if (a.installed) a,
      ];
      final rest = [
        for (final a in shown)
          if (!a.installed) a,
      ];
      final rows = <Object>[
        if (ready.isNotEmpty) ...[('INSTALLED', ready.length), ...ready],
        if (rest.isNotEmpty) ...[
          (ready.isNotEmpty ? 'REGISTRY' : 'ALL AGENTS', rest.length),
          ...rest,
        ],
      ];
      return RawScrollbar(
        controller: _listScroll,
        child: ListView.builder(
          controller: _listScroll,
          primary: false,
          padding: EdgeInsets.symmetric(vertical: Shape.s(2)),
          itemCount: rows.length,
          itemBuilder: (_, i) {
            final row = rows[i];
            if (row is (String, int)) {
              return Padding(
                padding: EdgeInsets.only(top: i > 0 ? Shape.s(6) : 0),
                child: _section(row.$1, row.$2),
              );
            }
            return _agentRow(row as AgentEntry);
          },
        ),
      );
    },
  );

  Widget _section(String title, int count) => Padding(
    padding: EdgeInsets.fromLTRB(
      WindowTokens.inset,
      Shape.s(4),
      WindowTokens.inset,
      Shape.s(2),
    ),
    child: Row(
      children: [
        Text(
          title,
          style: TextStyles.micro(Grey.g56)
              .copyWith(fontWeight: FontWeight.w700, letterSpacing: .4),
        ),
        SizedBox(width: Shape.s(4)),
        Text('$count', style: TextStyles.micro(Grey.g44)),
      ],
    ),
  );

  Widget _agentRow(AgentEntry a) => Pressable(
    onTap: () => _choose(a),
    builder: (context, h) => Container(
      color: h ? WindowTokens.card : null,
      padding: EdgeInsets.symmetric(
        horizontal: WindowTokens.inset,
        vertical: Shape.s(5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: Shape.z(6),
                height: Shape.z(6),
                decoration: BoxDecoration(
                  color: a.installed ? Accent.fill : Grey.g38,
                  shape: BoxShape.circle,
                ),
              ),
              SizedBox(width: Shape.s(6)),
              Expanded(
                child: Text(
                  a.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyles.name(
                    h ? Grey.g100 : Grey.g91,
                  ).copyWith(fontWeight: a.installed ? FontWeight.w600 : null),
                ),
              ),
              if (a.installed || a.method.isNotEmpty) ...[
                SizedBox(width: Shape.s(6)),
                Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: Shape.s(5),
                    vertical: Shape.s(1),
                  ),
                  decoration: BoxDecoration(
                    color: a.installed
                        ? WindowTokens.accent
                        : WindowTokens.well,
                    borderRadius: Shape.round(WindowTokens.chipRadius),
                  ),
                  child: Text(
                    a.installed ? 'ready' : a.method,
                    style:
                        TextStyles.micro(
                          a.installed ? WindowTokens.onAccent : Grey.g56,
                        ).copyWith(
                          fontSize: TextStyles.px(9),
                          fontWeight: a.installed ? FontWeight.w700 : null,
                        ),
                  ),
                ),
              ],
            ],
          ),
          if (a.description.isNotEmpty) ...[
            SizedBox(height: Shape.s(2)),
            Padding(
              padding: EdgeInsets.only(left: Shape.z(6) + Shape.s(6)),
              child: Text(
                a.description,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyles.micro(Grey.g56),
              ),
            ),
          ],
        ],
      ),
    ),
  );

  Widget _note(String s) => Padding(
    padding: EdgeInsets.all(WindowTokens.inset),
    child: Text(s, style: TextStyles.label()),
  );

  /// Modern empty state explaining automatic stage sharing and visual reference intake.
  Widget _intro({bool choose = false}) => Padding(
    padding: EdgeInsets.all(WindowTokens.inset + Shape.s(2)),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Magpie(),
        SizedBox(height: Shape.s(10)),
        Text(
          choose ? 'Choose an ACP Agent' : 'Visual Motion Agent',
          style: TextStyles.name(Grey.g95, 13, FontWeight.w600),
        ),
        SizedBox(height: Shape.s(4)),
        Text(
          choose
              ? 'Every agent in the ACP registry connects directly to your live stage, layers, and preview frames.'
              : 'Selection, playhead, layers, and live stage previews are shared automatically.',
          style: TextStyles.name(Grey.g63, 11, null, 1.45),
        ),
        if (!choose) ...[
          SizedBox(height: Shape.s(10)),
          Container(
            padding: EdgeInsets.all(Shape.s(9)),
            decoration: BoxDecoration(
              color: WindowTokens.card,
              borderRadius: Shape.round(WindowTokens.radius + 2),
              border: Border.all(color: WindowTokens.line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'VISUAL WORKFLOW',
                  style: TextStyles.micro(Accent.ink).copyWith(
                    fontSize: TextStyles.px(9),
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.5,
                  ),
                ),
                SizedBox(height: Shape.s(5)),
                Text(
                  '• Talk（既定）: まずチャットボットのように 1–2 秒で相談（シーンは変更せず安全）\n'
                  '• Edit: 合意した案を 1 ステップで反映（base64 なしの軽量空間マップで高速動作）\n'
                  '• Cmd+V / D&D / X(Twitter)・GitHub・Pinterest URL で参考画像や表現を自動取得',
                  style: TextStyles.micro(Grey.g76).copyWith(height: 1.55),
                ),
              ],
            ),
          ),
        ],
      ],
    ),
  );
}
