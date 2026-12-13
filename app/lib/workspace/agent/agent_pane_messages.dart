// Conversation timeline, user/agent bubbles, tool cards, diffs, and approval UI for AgentPane.
part of 'agent_pane.dart';

extension _AgentPaneMessages on _AgentPaneState {
  Widget _conversation(AcpChatSession talk) => talk.entries.isEmpty
      ? SingleChildScrollView(
          controller: _chatScroll,
          primary: false,
          child: Align(alignment: Alignment.topLeft, child: _intro()),
        )
      : SelectableRegion(
          focusNode: _selectionFocus,
          selectionControls: emptyTextSelectionControls,
          child: RawScrollbar(
            controller: _chatScroll,
            child: ListView.builder(
              controller: _chatScroll,
              primary: false,
              reverse: true,
              padding: EdgeInsets.fromLTRB(
                WindowTokens.inset,
                Shape.s(8),
                WindowTokens.inset,
                Shape.s(8),
              ),
              itemCount: talk.entries.length,
              itemBuilder: (_, revIdx) {
                final i = talk.entries.length - 1 - revIdx;
                return Padding(
                  padding: EdgeInsets.only(top: Shape.s(8)),
                  child: _line(talk, i, talk.entries[i]),
                );
              },
            ),
          ),
        );

  Widget _line(AcpChatSession talk, int index, Entry e) => switch (e.who) {
    Said.you => _userBubble(e),
    Said.agent => _agentReply(talk, index, e),
    Said.thought => AgentThoughtCard(
      key: ValueKey('agent-thought-${identityHashCode(talk)}-$index'),
      text: e.text,
      streaming: talk.sending && index == talk.entries.length - 1,
      expanded: _expandedThoughts.contains((identityHashCode(talk), index)),
      onExpandedChanged: (open) => _refresh(() {
        final key = (identityHashCode(talk), index);
        if (open) {
          _expandedThoughts.add(key);
        } else {
          _expandedThoughts.remove(key);
        }
      }),
    ),
    Said.tool => _toolCard(talk, index, e),
    Said.error => Container(
      padding: EdgeInsets.all(Shape.s(9)),
      decoration: BoxDecoration(
        color: WindowTokens.card,
        borderRadius: Shape.round(WindowTokens.radius + 2),
        border: Border.all(color: Role.error.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(e.text, style: TextStyles.name(Role.error, 11, null, 1.45)),
          SizedBox(height: Shape.s(6)),
          Wrap(
            spacing: Shape.s(6),
            runSpacing: Shape.s(6),
            children: [
              if (talk.ready && !talk.sending)
                Forms.worn.action(
                  context,
                  ActionSpec(
                    'Fix with agent',
                    () => _send(
                      talk,
                      'Motolii reported an error — please inspect and fix it:\n${e.text}',
                    ),
                  ),
                ),
              if (!talk.ready && !talk.starting && !talk.signingIn) ...[
                if (!_isSignInOpen(talk) &&
                    (talk.line.isNotEmpty || talk.ways.isNotEmpty))
                  Forms.worn.action(
                    context,
                    ActionSpec(
                      'Sign in',
                      () => _refresh(() {
                        talk.clearSignInNotice();
                        _signInOpenedAtEpoch = talk.signInSuccessCount;
                      }),
                    ),
                  ),
                Forms.worn.action(
                  context,
                  ActionSpec('Retry', () => talk.retry()),
                ),
                Forms.worn.action(
                  context,
                  ActionSpec(
                    'Switch Agent',
                    () => _refresh(() {
                      _signInOpenedAtEpoch = null;
                      _addingThread = false;
                      _choosing = true;
                    }),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    ),
  };

  Widget _userBubble(Entry e) {
    final stagePath = e.stagePreviewPath;
    final stageImg = (stagePath != null && stagePath.isNotEmpty)
        ? fileImageProvider(stagePath)
        : null;
    return Container(
      padding: EdgeInsets.all(Shape.s(9)),
      decoration: BoxDecoration(
        color: WindowTokens.raised,
        borderRadius: Shape.round(WindowTokens.radius + 4),
        border: Border.all(color: WindowTokens.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (e.visuals.isNotEmpty) ...[
            Wrap(
              spacing: Shape.s(6),
              runSpacing: Shape.s(6),
              children: [
                for (final v in e.visuals)
                  AgentAttachmentCard(item: _toMedia(v), width: 96, height: 70),
              ],
            ),
            SizedBox(height: Shape.s(7)),
          ],
          Text(e.text, style: TextStyles.name(Grey.g95, 11.5, null, 1.45)),
          if (e.note.isNotEmpty || stageImg != null) ...[
            SizedBox(height: Shape.s(6)),
            Row(
              children: [
                if (e.note.isNotEmpty)
                  Expanded(
                    child: Text(
                      e.note,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyles.micro(Grey.g56),
                    ),
                  )
                else
                  const Spacer(),
                if (stageImg != null && stagePath != null) ...[
                  SizedBox(width: Shape.s(6)),
                  Pressable(
                    onTap: () => showAgentImageLightbox(
                      context,
                      AgentMediaItem(
                        path: stagePath,
                        label: e.note.isNotEmpty ? e.note : 'Stage snapshot',
                        badge: 'STAGE',
                      ),
                    ),
                    cursor: SystemMouseCursors.click,
                    builder: (_, h) => Container(
                      padding: EdgeInsets.fromLTRB(
                        Shape.s(3),
                        Shape.s(2),
                        Shape.s(6),
                        Shape.s(2),
                      ),
                      decoration: BoxDecoration(
                        color: WindowTokens.card,
                        borderRadius: Shape.round(WindowTokens.chipRadius),
                        border: Border.all(
                          color: h ? WindowTokens.accentInk : WindowTokens.line,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          ClipRRect(
                            borderRadius: Shape.round(2),
                            child: Image(
                              image: stageImg,
                              width: Shape.z(22),
                              height: Shape.z(13),
                              fit: BoxFit.cover,
                            ),
                          ),
                          SizedBox(width: Shape.s(4)),
                          Text(
                            'Stage',
                            style: TextStyles.micro(h ? Grey.g100 : Grey.g63),
                          ),
                        ],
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

  Widget _agentReply(AcpChatSession talk, int index, Entry e) {
    final prevWho = index > 0 ? talk.entries[index - 1].who : null;
    final showSpeaker = prevWho != Said.agent;
    final visuals = <AgentMediaItem>[
      for (final v in e.visuals) _toMedia(v),
      if (e.visuals.isEmpty &&
          e.imageBase64 != null &&
          e.imageBase64!.isNotEmpty)
        AgentMediaItem(
          base64: e.imageBase64,
          label: 'Agent image',
          badge: 'AGENT',
        ),
    ];
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: Shape.s(2)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (showSpeaker) ...[
            Row(
              children: [
                _sessionIcon(
                  talk,
                  size: Shape.z(12),
                  fallbackSize: Shape.z(11),
                  color: Grey.g63,
                ),
                SizedBox(width: Shape.s(5)),
                Text(
                  talk.agentName,
                  style: TextStyles.micro(Grey.g63)
                      .copyWith(fontWeight: FontWeight.w600),
                ),
              ],
            ),
            SizedBox(height: Shape.s(4)),
          ],
          if (e.text.isNotEmpty)
            MarkdownBody(
              data: e.text,
              styleSheet: _markdown,
              imageBuilder: (uri, title, alt) =>
                  _markdownImage(uri, title, alt),
            ),
          for (final item in visuals)
            Padding(
              padding: EdgeInsets.only(top: Shape.s(6)),
              child: AgentInlinePreview(item: item, maxHeight: 204),
            ),
        ],
      ),
    );
  }

  Widget _markdownImage(Uri uri, String? title, String? alt) {
    final path = uri.scheme == 'file'
        ? tryFileUriToPath(uri.toString())
        : (uri.scheme.isEmpty ? uri.path : null);
    if (path != null && path.isNotEmpty) {
      final item = AgentMediaItem(
        path: path,
        label: (alt != null && alt.isNotEmpty)
            ? alt
            : (title ?? path.split('/').last),
        badge: 'IMAGE',
      );
      if (resolveAgentMediaProvider(item) != null) {
        return Padding(
          padding: EdgeInsets.symmetric(vertical: Shape.s(4)),
          child: AgentInlinePreview(item: item, maxHeight: 204),
        );
      }
    }
    return Text(
      alt?.isNotEmpty == true ? '[Image: $alt]' : '[Image: $uri]',
      style: TextStyles.micro(Grey.g56),
    );
  }

  /// Modern collapsible tool card showing status dot, title, touched files,
  /// inline visual previews (2x2 contact sheet, onion-skin, Read PNG, reference),
  /// and styled code diffs.
  Widget _toolCard(AcpChatSession talk, int index, Entry e) {
    final call = e.call;
    final status = '${call['status'] ?? ''}';
    final dot = switch (status) {
      'completed' => Accent.fill,
      'failed' => Role.error,
      _ => WindowTokens.usuki,
    };
    final files = {
      for (final l in (call['locations'] as List?) ?? const [])
        if (l is Map && l['path'] != null) '${l['path']}'.split('/').last,
    }.toList();
    final diffs = [
      for (final c in (call['content'] as List?) ?? const [])
        if (c is Map && c['type'] == 'diff') c,
    ];
    final visuals = [
      for (final v in e.visuals)
        if (resolveAgentMediaProvider(_toMedia(v)) != null) _toMedia(v),
    ];
    final hasBody = visuals.isNotEmpty || diffs.isNotEmpty;
    final toolKey = (identityHashCode(talk), index);
    final collapsed = _collapsedTools.contains(toolKey);
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: Shape.s(8),
        vertical: Shape.s(6),
      ),
      decoration: BoxDecoration(
        color: WindowTokens.card,
        borderRadius: Shape.round(WindowTokens.radius + 2),
        border: Border.all(
          color: status == 'failed'
              ? Role.error.withValues(alpha: 0.45)
              : WindowTokens.line,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Pressable(
            onTap: hasBody
                ? () => _refresh(() {
                    if (collapsed) {
                      _collapsedTools.remove(toolKey);
                    } else {
                      _collapsedTools.add(toolKey);
                    }
                  })
                : null,
            cursor: hasBody ? SystemMouseCursors.click : MouseCursor.defer,
            builder: (_, h) => Row(
              children: [
                Container(
                  width: Shape.z(6),
                  height: Shape.z(6),
                  decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
                ),
                SizedBox(width: Shape.s(6)),
                Expanded(
                  child: Text(
                    '${call['title'] ?? call['kind'] ?? 'Tool'}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyles.name(
                      h ? Grey.g100 : Grey.g91,
                      11,
                      FontWeight.w500,
                    ),
                  ),
                ),
                if (files.isNotEmpty) ...[
                  SizedBox(width: Shape.s(6)),
                  Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: Shape.s(5),
                      vertical: Shape.s(1),
                    ),
                    decoration: BoxDecoration(
                      color: WindowTokens.well,
                      borderRadius: Shape.round(WindowTokens.chipRadius),
                    ),
                    child: Text(
                      files.take(2).join(', '),
                      style: TextStyles.micro(Grey.g63),
                    ),
                  ),
                ],
                if (hasBody) ...[
                  SizedBox(width: Shape.s(5)),
                  if (collapsed && visuals.isNotEmpty) ...[
                    Text(
                      '${visuals.length} img',
                      style: TextStyles.micro(h ? Grey.g95 : Grey.g56),
                    ),
                    SizedBox(width: Shape.s(3)),
                  ],
                  DisclosureTriangle(
                    open: !collapsed,
                    color: h ? Grey.g95 : Grey.g56,
                  ),
                ],
              ],
            ),
          ),
          if (hasBody && !collapsed) ...[
            for (final item in visuals)
              Padding(
                padding: EdgeInsets.only(top: Shape.s(6)),
                child: AgentInlinePreview(item: item, maxHeight: 196),
              ),
            for (final d in diffs)
              _diff('${d['oldText'] ?? ''}', '${d['newText'] ?? ''}'),
          ],
        ],
      ),
    );
  }

  /// The lines a diff took out and put in, at most twelve. Lines are compared as sets, not in order.
  Widget _diff(String was, String now) {
    final before = was.split('\n').toSet(), after = now.split('\n').toSet();
    final lines = [
      for (final l in before.difference(after)) ('- ', l, Role.error),
      for (final l in after.difference(before)) ('+ ', l, Accent.ink),
    ];
    return Container(
      margin: EdgeInsets.only(top: Shape.s(6)),
      padding: EdgeInsets.all(Shape.s(6)),
      decoration: BoxDecoration(
        color: WindowTokens.well,
        borderRadius: Shape.round(WindowTokens.radius),
        border: Border.all(color: WindowTokens.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final (mark, l, c) in lines.take(12))
            Text(
              '$mark$l',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyles.value(c),
            ),
          if (lines.length > 12)
            Text('${lines.length - 12} more lines', style: TextStyles.label()),
        ],
      ),
    );
  }

  /// What the agent asks leave for, with its own answers as the skin's buttons.
  Widget _question(
    BuildContext context,
    AcpChatSession talk,
    RequestPermissionRequest r,
  ) => Container(
    margin: EdgeInsets.fromLTRB(
      WindowTokens.inset,
      Shape.s(6),
      WindowTokens.inset,
      0,
    ),
    padding: EdgeInsets.all(Shape.s(9)),
    decoration: BoxDecoration(
      color: WindowTokens.card,
      borderRadius: Shape.round(WindowTokens.radius + 2),
      border: Border.all(color: WindowTokens.accentInk.withValues(alpha: 0.6)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          r.toolCall.title ?? 'The agent asks',
          style: TextStyles.name(Grey.g95, 11, FontWeight.w600),
        ),
        SizedBox(height: Shape.s(6)),
        Wrap(
          spacing: Shape.s(6),
          runSpacing: Shape.s(6),
          children: [
            for (final o in r.options)
              Forms.worn.action(
                context,
                ActionSpec(o.name, () => talk.answer(o.optionId)),
              ),
          ],
        ),
      ],
    ),
  );

  MarkdownStyleSheet get _markdown {
    final body = TextStyles.name(Grey.g91, 11.5, null, 1.5);
    final block = BoxDecoration(
      color: WindowTokens.well,
      borderRadius: Shape.round(WindowTokens.radius),
      border: Border.all(color: WindowTokens.line),
    );
    return MarkdownStyleSheet(
      p: body,
      listBullet: body,
      tableBody: body,
      tableHead: body.bold,
      h1: TextStyles.title(),
      h2: TextStyles.title(),
      h3: TextStyles.name(Grey.g95, 11.5, FontWeight.w700),
      strong: const TextStyle(fontWeight: FontWeight.w700),
      em: const TextStyle(fontStyle: FontStyle.italic),
      a: TextStyle(color: Accent.ink),
      code: TextStyles.code(Grey.g95)
          .copyWith(backgroundColor: WindowTokens.well),
      codeblockDecoration: block,
      codeblockPadding: EdgeInsets.all(Shape.s(7)),
      blockquoteDecoration: block,
      blockquotePadding: EdgeInsets.all(Shape.s(7)),
      blockSpacing: Shape.s(6),
    );
  }

  /// Handles a newly written file without mis-attaching `.ui.js` cards or Vism panels.
  void _handleNewFile(
    WorkspaceController ws,
    AcpChatSession talk,
    bool hasLayer,
    String file,
  ) {
    if (file.endsWith('.ui.js') || file.endsWith('.way')) {
      reloadAgentShelves(ws);
      return;
    }
    if (file.contains('/panels/') && file.endsWith('.js')) {
      openVismPanelInDock(ws, path: file);
      ws.reread();
      return;
    }
    if (hasLayer) _put(ws, talk, file);
  }

  /// Puts a new file the agent wrote on the selected layer, as the Effects shelf puts an empty one (empty_effect.dart).
  void _put(WorkspaceController ws, AcpChatSession talk, String file) {
    final isPack = file.endsWith('/vism.json') || file == 'vism.json';
    if (!isPack &&
        !RegExp(r'\.(wgsl|fs|glsl|js|mjs|css|am|lua|anm2|obj2|scn2|tra2|af)$')
            .hasMatch(file)) {
      return;
    }
    putEffectFile(
      ws,
      file,
      expression: !isPack && (file.endsWith('.js') || file.endsWith('.css')),
      told: (why) {
        if (why.isNotEmpty) {
          talk.tell(
            '${file.split('/').last} was not put on the layer: ${why.trim()}',
          );
        }
      },
    );
  }

  /// Has the engine read a file the agent wrote, including `.ui.js` cards and Vism panels.
  void _read(WorkspaceController ws, AcpChatSession talk, String file) {
    if (file.endsWith('.ui.js') ||
        file.endsWith('.way') ||
        (file.contains('/panels/') && file.endsWith('.js'))) {
      reloadAgentShelves(ws);
      return;
    }
    if (!RegExp(r'\.(wgsl|fs|glsl|js|mjs|css|am|lua|anm2|obj2|scn2|tra2|af)$')
        .hasMatch(file)) {
      return;
    }
    readCodeFile(ws, file, (done, why) {
      if (!done) {
        talk.tell('${file.split('/').last} does not run: ${why.trim()}');
      }
      ws.reread();
    });
  }
}
