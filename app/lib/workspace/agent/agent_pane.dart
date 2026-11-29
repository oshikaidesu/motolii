// The Agent pane: any agent of the ACP registry, chosen in a list like a shelf, writing the code a layer runs.
// Zed's agent panel is the model: every agent equal, one dense column of what was said and done.
// It is drawn with the app's own parts: PanelHeader, the shelf's search field (also the message field), DockHover
// rows, the skin's Forms for the agent's questions. A reply is Markdown, laid out by flutter_markdown_plus (BSD-3,
// the Flutter authors' flutter_markdown carried on) in the app's text styles.
import 'dart:async' show unawaited;
import 'dart:convert' show jsonEncode;

import 'package:acpd/acpd.dart'
    show
        ContentBlock,
        ImageContent,
        PlanEntry,
        PlanEntryStatus,
        RequestPermissionRequest,
        ResourceLink;
import 'package:acpd_io/acpd_io.dart' show AcpAgentConfig;
import 'package:flutter/services.dart' show Clipboard;
import 'package:flutter/widgets.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:naked_ui/naked_ui.dart' show NakedDisclosure;

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/agent/agent_files.dart'
    show fileImageProvider, imageMimeForPath, pruneBundledAgentSkills;
import 'package:motolii/storage/disk.dart' show modifiedOf;
import 'package:motolii/storage/folder_files.dart';
import 'package:motolii/storage/open_in_host.dart' show pickFile;
import 'package:motolii/storage/pasteboard_files.dart'
    show
        DroppedPayload,
        clearDropInterceptor,
        clipboardFilePaths,
        setDropInterceptor;
import 'package:motolii/storage/agent/reference_intake.dart'
    show
        extractReferenceUrls,
        fetchReferenceFromUrl,
        isReferenceImageUrl,
        keepReferenceImageCopy;
import 'package:motolii/storage/script_files.dart' show textOf;
import 'package:motolii/storage/shelf/shelf_disk.dart' show writeText;
import 'package:motolii/widgets/controls.dart' show Pressable;
import 'package:motolii/widgets/custom_ui/panel_node.dart'
    show parsePanelOpsJson;
import 'package:motolii/widgets/forms/forms.dart';
import 'package:motolii/widgets/panel_header.dart';
import 'package:motolii/workspace/agent/acp_chat_session.dart';
import 'package:motolii/workspace/agent/agent_media.dart';
import 'package:motolii/workspace/agent/agent_registry.dart';
import 'package:motolii/workspace/agent/agent_composer.dart';
import 'package:motolii/workspace/agent/agent_sign_in.dart' show signInCard;
import 'package:motolii/workspace/agent/layer_code.dart';
import 'package:motolii/workspace/agent/magpie.dart';
import 'package:motolii/workspace/agent/reference_analysis.dart'
    show analyzeReferenceImage;
import 'package:motolii/workspace/dock/common/shelf_search_field.dart';
import 'package:motolii/workspace/shelf/empty_effect.dart' show putEffectFile;
import 'package:motolii/workspace/state/custom_panel/custom_panel_service.dart'
    show
        applyPanelOpsAsync,
        openVismPanelInDock,
        reloadAgentShelves,
        writeAgentSceneSnapshot;
import 'package:motolii/workspace/state/mcp/motolii_mcp_bridge.dart';
import 'package:motolii/workspace/state/engine_access.dart';
import 'package:motolii/workspace/state/document/expression_engine.dart';
import 'package:motolii/workspace/state/layer.dart' show LayerKind;
import 'package:motolii/workspace/state/workspace_aspect.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';

/// Multi-session conversations outlive the pane when docked tabs rebuild.
final _sessions = ValueNotifier<List<AcpChatSession>>([]);
final _activeIndex = ValueNotifier<int>(0);

AcpChatSession? _currentTalk() {
  final list = _sessions.value;
  if (list.isEmpty) return null;
  final idx = _activeIndex.value.clamp(0, list.length - 1);
  return list[idx];
}

class AgentPane extends StatefulWidget {
  const AgentPane({
    super.key,
    this.previewSession,
    this.previewAttachments = const [],
    this.previewSwatches = const {},
    this.previewModes = const {},
    this.previewSituation,
  });

  /// Optional injected session for isolated widget/golden previews (null in production).
  final AcpChatSession? previewSession;
  final List<String> previewAttachments;
  final Map<String, List<int>> previewSwatches;
  final Map<String, ReferenceMode> previewModes;
  final String? previewSituation;

  @override
  State<AgentPane> createState() => _AgentPaneState();
}

class _AgentPaneState extends State<AgentPane> {
  late final _agents = widget.previewSession != null
      ? Future<List<AgentEntry>>.value(const [])
      : agentRegistry(ownFolder());
  final _paneKey = GlobalKey();
  final _find = TextEditingController(), _say = TextEditingController();
  final _listScroll = ScrollController(), _chatScroll = ScrollController();
  final _selectionFocus = FocusNode(debugLabel: 'agent-selection');
  final _attachments = <String>[];
  final _attachmentSwatches = <String, List<int>>{};
  final _attachmentModes = <String, ReferenceMode>{};
  final _expandedThoughts = <(int, int)>{};
  final _collapsedTools = <(int, int)>{};
  var _choosing = false;
  var _addingThread = false;
  var _importingReference = false;
  var _sendingPending = false;
  AcpChatSession? _lastMcpSession;

  void _syncMcpFor(AcpChatSession? session) {
    if (session == null) return;
    _lastMcpSession = session;
    MotoliiMcpBridge.instance
      ..includeImages = session.sendImages
      ..supportsVision = session.supportsImage
      ..readOnlyMode = session.turnMode == AgentTurnMode.talk;
  }

  @override
  void initState() {
    super.initState();
    if (widget.previewAttachments.isNotEmpty) {
      _attachments.addAll(widget.previewAttachments);
      _attachmentSwatches.addAll(widget.previewSwatches);
      _attachmentModes.addAll(widget.previewModes);
    }
    if (widget.previewSession == null) {
      setDropInterceptor(_handleDroppedPayload);
      MotoliiMcpBridge.instance.onVisualEvent = _handleMcpVisualEvent;
    }
  }

  @override
  void dispose() {
    if (widget.previewSession == null) {
      clearDropInterceptor(_handleDroppedPayload);
      if (MotoliiMcpBridge.instance.onVisualEvent == _handleMcpVisualEvent) {
        MotoliiMcpBridge.instance.onVisualEvent = null;
      }
    }
    _find.dispose();
    _say.dispose();
    _listScroll.dispose();
    _chatScroll.dispose();
    _selectionFocus.dispose();
    super.dispose();
  }

  void _handleMcpVisualEvent(McpVisualEvent ev) {
    final talk = widget.previewSession ?? _lastMcpSession ?? _currentTalk();
    talk?.recordVisual((
      path: ev.path,
      base64: null,
      label: ev.title,
      badge: ev.badge,
      swatches: ev.swatches,
    ));
  }

  bool _handleDroppedPayload(DroppedPayload payload) {
    if (!mounted) return false;
    final box = _paneKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || payload.x == null || payload.y == null) {
      return false;
    }
    final topLeft = box.localToGlobal(Offset.zero);
    final rect = topLeft & box.size;
    if (!rect.contains(Offset(payload.x!, payload.y!))) return false;
    if (payload.paths.isNotEmpty) {
      _attachLocalPaths(payload.paths);
      return true;
    }
    if (payload.urls.isNotEmpty) {
      unawaited(_attachReferenceUrls(payload.urls));
      return true;
    }
    return false;
  }

  void _attachLocalPaths(List<String> paths) {
    final refDir = '${ownFolder()}/references';
    var added = false;
    for (final raw in paths) {
      final path =
          imageMimeForPath(raw) != null && raw.contains('motolii_pasted_')
          ? keepReferenceImageCopy(raw, refDir)
          : raw;
      if (!_attachments.contains(path)) {
        _attachments.add(path);
        added = true;
        unawaited(_warmReferenceAnalysis(path));
      }
    }
    if (added && mounted) setState(() {});
  }

  Future<void> _warmReferenceAnalysis(String path, {String? sourceUrl}) async {
    final analysis = await analyzeReferenceImage(path, sourceUrl: sourceUrl);
    if (analysis == null || !mounted) return;
    setState(() {
      _attachmentSwatches[path] = [
        for (final s in analysis.palette.take(4)) s.argb,
      ];
    });
  }

  Future<bool> _attachReferenceUrls(List<String> urls) async {
    if (urls.isEmpty) return false;
    if (mounted) setState(() => _importingReference = true);
    final refDir = '${ownFolder()}/references';
    var addedTotal = false;
    try {
      for (final u in urls) {
        final fetched = await fetchReferenceFromUrl(u, refDir);
        if (!mounted) return addedTotal;
        var addedAny = false;
        for (final p in fetched.imagePaths) {
          if (!_attachments.contains(p)) {
            setState(() => _attachments.add(p));
            unawaited(
              _warmReferenceAnalysis(p, sourceUrl: fetched.resolvedUrl ?? u),
            );
            addedAny = true;
          }
        }
        if (fetched.notePath case final np? when !_attachments.contains(np)) {
          setState(() => _attachments.add(np));
          addedAny = true;
        }
        if (addedAny) addedTotal = true;
        if (addedAny && fetched.detectedKind != null) {
          WorkspaceScope.read(context).notice =
              'Imported reference → ${fetched.detectedKind}';
        } else if (!addedAny && fetched.error != null) {
          WorkspaceScope.read(context).notice =
              'Reference URL: ${fetched.error}';
        }
      }
    } finally {
      if (mounted) setState(() => _importingReference = false);
    }
    return addedTotal;
  }

  Future<bool> _pasteImageOrUrl() async {
    final clipPaths = await clipboardFilePaths();
    if (clipPaths.isNotEmpty) {
      _attachLocalPaths(clipPaths);
      return true;
    }
    final clipText = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    final trimmed = clipText?.trim() ?? '';
    if (trimmed.isNotEmpty &&
        !trimmed.contains(RegExp(r'\s')) &&
        isReferenceImageUrl(trimmed)) {
      return _attachReferenceUrls([trimmed]);
    }
    return false;
  }

  Future<void> _choose(AgentEntry a) async {
    final ws = WorkspaceScope.read(context);
    pruneBundledAgentSkills(ownFolder());
    final mcp = await MotoliiMcpBridge.instance.ensureServer(ws);
    if (!mounted) return;
    final c = a.config;
    final extraDirs = <String>[
      if (ws.documentFolder case final df? when df.isNotEmpty) df,
      shelvesFolder(),
    ];
    final session =
        AcpChatSession(
            a.name,
            AcpAgentConfig(
              command: c.command,
              args: c.args,
              env: c.env,
              workingDirectory: ownFolder(),
            ),
            ownFolder(),
            line: a.line,
            env: a.env,
            mcpServers: [?mcp],
            additionalDirectories: extraDirs,
          )
          ..onSendImagesChanged = (on) {
            if (_currentTalk() == _lastMcpSession) {
              MotoliiMcpBridge.instance.includeImages = on;
            }
          }
          ..onTurnModeChanged = (mode) {
            if (_currentTalk() == _lastMcpSession) {
              MotoliiMcpBridge.instance.readOnlyMode =
                  mode == AgentTurnMode.talk;
            }
          }
          ..start();
    _syncMcpFor(session);
    final list = [..._sessions.value];
    if (_addingThread || list.isEmpty) {
      list.add(session);
      _sessions.value = list;
      _activeIndex.value = list.length - 1;
    } else {
      final idx = _activeIndex.value.clamp(0, list.length - 1);
      list[idx].dispose();
      list[idx] = session;
      _sessions.value = list;
    }
    setState(() {
      _choosing = false;
      _addingThread = false;
    });
  }

  void _closeSession(int idx) {
    final list = [..._sessions.value];
    if (idx < 0 || idx >= list.length) return;
    list.removeAt(idx).dispose();
    _sessions.value = list;
    if (list.isEmpty) {
      _activeIndex.value = 0;
    } else if (_activeIndex.value >= list.length) {
      _activeIndex.value = list.length - 1;
    }
    setState(() {});
  }

  Future<void> _pickAttachment() async {
    final path = await pickFile(prompt: 'Attach file or reference image');
    if (path != null && mounted) {
      _attachLocalPaths([path]);
    }
  }

  /// Sends [rawText] with the full scene snapshot (`scene.json` + `stage.png`),
  /// user-attached images/files (plus deterministic palette/layout tokens and
  /// per-reference STYLE/DETAIL/LAYOUT directives), and any Pinterest/image URLs.
  Future<void> _send(AcpChatSession talk, String rawText) async {
    final trimmed = rawText.trim();
    if (!talk.ready ||
        talk.sending ||
        _sendingPending ||
        _importingReference ||
        (trimmed.isEmpty && _attachments.isEmpty)) {
      return;
    }
    _sendingPending = true;
    try {
      await _sendImpl(talk, rawText, trimmed);
    } finally {
      _sendingPending = false;
    }
  }

  Future<void> _sendImpl(
    AcpChatSession talk,
    String rawText,
    String trimmed,
  ) async {
    final hasUrlNote = _attachments.any((p) => p.endsWith('.md'));
    final text = trimmed.isNotEmpty
        ? rawText
        : (hasUrlNote
              ? 'このリンク先の表現を特定して、Motolii のネイティブ機能（TypeGPU `.tgpu.js` / WGSL / ISF / Three.js TSL / p5.js / レイヤー表現）でそのまま再現・持ち込んで'
              : 'このリファレンス画像の雰囲気を今のシーンに活かして（元の構図・レイヤーは保って）');
    _say.clear();
    final inlineUrls = extractReferenceUrls(text);
    if (inlineUrls.isNotEmpty) {
      await _attachReferenceUrls(inlineUrls);
      if (!mounted) return;
    }
    final attachments = [..._attachments];
    final swatchesSnap = Map<String, List<int>>.of(_attachmentSwatches);
    final modesSnap = Map<String, ReferenceMode>.of(_attachmentModes);
    if (_attachments.isNotEmpty) {
      setState(() {
        _attachments.clear();
        _attachmentSwatches.clear();
        _attachmentModes.clear();
      });
    }
    final ws = WorkspaceScope.read(context), code = layerCode(ws);
    final isTalk = talk.turnMode == AgentTurnMode.talk;
    MotoliiMcpBridge.instance.attach(ws);
    _syncMcpFor(talk);
    final fresh = newFolder();
    final isFirstEdit = !isTalk && !talk.entries.any((e) => e.who == Said.tool);
    final more = projectOpen(ws)
        ? await ownedFor(
            ws,
            code,
            fresh,
            supportsImage: talk.supportsImage,
            sendStageImage: talk.sendImages,
            hasMcp: talk.mcpServers.isNotEmpty,
            includeGuide: !isTalk && (isFirstEdit || talk.mcpServers.isEmpty),
            talkMode: isTalk,
            attachments: attachments,
            referenceModes: modesSnap,
            userPrompt: text,
          )
        : const <ContentBlock>[];
    DateTime? time(String f) => modifiedOf(f);
    final opsFile = '$fresh/ops.json';
    final opsResultFile = '$fresh/ops_result.json';
    final sceneFile = '$fresh/scene.json';
    final stageFile = '$fresh/stage.png';
    DateTime? opsSeen = time(opsFile);
    String? opsAppliedRaw;
    final opsOwnedFiles = <String>{};
    final seen = <String, DateTime?>{
      for (final b in more)
        if (b is ResourceLink)
          Uri.parse(b.uri).toFilePath(): time(Uri.parse(b.uri).toFilePath()),
    };
    talk.settled = ({required bool turnEnded}) {
      if (isTalk) return;
      // Apply ops.json only once at turn end (never mid-turn on incremental edits,
      // which previously duplicated `add` layers across repeated file writes).
      if (turnEnded && time(opsFile) != null && time(opsFile) != opsSeen) {
        opsSeen = time(opsFile);
        try {
          final raw = textOf(opsFile);
          if (raw != opsAppliedRaw) {
            opsAppliedRaw = raw;
            final parsed = parsePanelOpsJson(raw);
            if (parsed.error != null) {
              writeText(
                opsResultFile,
                jsonEncode({'ok': false, 'error': parsed.error}),
              );
              talk.tell('ops.json error: ${parsed.error}');
            } else if (parsed.ops.isNotEmpty) {
              for (final o in parsed.ops) {
                if (o.op == 'fx' && o.file.isNotEmpty) {
                  opsOwnedFiles.add(o.file);
                  seen[o.file] = time(o.file);
                }
              }
              applyPanelOpsAsync(ws, parsed.ops).then((res) {
                final done = res.ok, why = res.error;
                final fps = WorkspaceController.fps > 0
                    ? WorkspaceController.fps
                    : 60;
                writeText(
                  opsResultFile,
                  jsonEncode({
                    'ok': done,
                    'applied': done ? parsed.ops.length : 0,
                    if (res.created.isNotEmpty) 'created': res.created,
                    if (!done)
                      'error': why.trim().isEmpty
                          ? 'Operation refused by engine (undo group rolled back).'
                          : why.trim(),
                    'layerCount': ws.layers.length,
                    'frame': ws.frame,
                    'time': ws.frame / fps,
                  }),
                );
                if (!done) {
                  talk.tell(
                    'ops.json refused (all ops rolled back): '
                    '${why.trim().isEmpty ? 'invalid property or value' : why.trim()}',
                  );
                  return;
                }
                if (parsed.notice != null && parsed.notice!.isNotEmpty) {
                  ws.notice = parsed.notice;
                }
                if (!mounted) return;
                Future<void>.delayed(const Duration(milliseconds: 120), () {
                  if (!mounted) return;
                  writeAgentSceneSnapshot(ws, fresh);
                  seen[sceneFile] = time(sceneFile);
                  seen[stageFile] = time(stageFile);
                });
              });
            }
          }
        } catch (e) {
          talk.tell('ops.json could not be read: $e');
        }
      }
      for (final f in filesIn(fresh)) {
        if (f == opsFile ||
            f == opsResultFile ||
            f == sceneFile ||
            f == stageFile) {
          continue;
        }
        if (opsOwnedFiles.contains(f)) continue;
        if (!seen.containsKey(f)) {
          seen[f] = time(f);
          _handleNewFile(ws, talk, code != null, f);
        }
      }
      for (final f in seen.keys.toList()) {
        if (f == sceneFile ||
            f == stageFile ||
            f == opsFile ||
            f == opsResultFile) {
          continue;
        }
        if (time(f) case final t when t != seen[f]) {
          seen[f] = t;
          _read(ws, talk, f);
        }
      }
    };
    String? stagePreviewPath;
    for (final b in more) {
      if (b is ImageContent && b.uri != null && b.uri!.endsWith('/stage.png')) {
        stagePreviewPath = Uri.tryParse(b.uri!)?.toFilePath();
        break;
      }
      if (b is ResourceLink && b.name == 'stage.png') {
        stagePreviewPath = Uri.tryParse(b.uri)?.toFilePath();
        break;
      }
    }
    final userVisuals = <EntryVisual>[
      for (final p in attachments)
        (
          path: p,
          base64: null,
          label: p.split('/').last,
          badge: imageMimeForPath(p) != null
              ? (modesSnap[p] ?? ReferenceMode.style).badge
              : 'FILE',
          swatches: swatchesSnap[p] ?? const <int>[],
        ),
    ];
    talk.send(
      text,
      more: more,
      note: situationSummary(ws),
      visuals: userVisuals,
      stagePreviewPath: stagePreviewPath,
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

  @override
  Widget build(BuildContext context) {
    if (widget.previewSession == null) {
      MotoliiMcpBridge.instance.attach(WorkspaceScope.read(context));
    }
    return ListenableBuilder(
      listenable: Listenable.merge([_sessions, _activeIndex]),
      builder: (context, _) {
        final preview = widget.previewSession;
        final sessions = preview != null ? [preview] : _sessions.value;
        final talk = preview ?? _currentTalk();
        return ListenableBuilder(
          listenable: Listenable.merge([?talk, _find]),
          builder: (context, _) {
            final listing = talk == null || _choosing;
            return ColoredBox(
              color: WindowTokens.body,
              child: Column(
                key: _paneKey,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  PanelHeader(
                    talk?.agentName ?? 'Agent',
                    trailing: [
                      if (talk != null && !_choosing && preview == null)
                        _link('+ New', () {
                          setState(() {
                            _addingThread = true;
                            _choosing = true;
                          });
                        }),
                      if (talk != null && preview == null)
                        _link(_choosing ? 'Back' : 'Agents', () {
                          setState(() {
                            _addingThread = false;
                            _choosing = !_choosing;
                          });
                        }),
                    ],
                  ),
                  if (sessions.length > 1 && !listing) _sessionBar(sessions),
                  if (listing) ...[
                    if (talk == null) _intro(choose: true),
                    ShelfSearchField(controller: _find, hint: 'Search agents'),
                    Expanded(child: _list()),
                  ] else ...[
                    if (talk.needsSignIn)
                      signInCard(
                        context,
                        talk,
                        onSwitchAgent: () => setState(() => _choosing = true),
                      ),
                    if (talk.plan.isNotEmpty) _planBar(talk.plan),
                    Expanded(child: _conversation(talk)),
                    if (talk.asked case final r?) _question(context, talk, r),
                    _with(context, talk),
                    if (talk.entries.isEmpty &&
                        !talk.sending &&
                        preview == null)
                      _contextChips(context, talk),
                    Builder(
                      builder: (context) {
                        final hint = preview != null
                            ? (talk.turnMode == AgentTurnMode.talk
                                  ? 'まずはチャットで相談（例:「この色どう？」「どう動かそう？」）'
                                  : '例:「ここ物足りない」「この色で仕上げて」…')
                            : composerHintFor(
                                WorkspaceScope.of(context, {
                                  WorkspaceAspect.picked,
                                  WorkspaceAspect.structure,
                                  WorkspaceAspect.view,
                                }),
                                talk.agentName,
                                talkMode: talk.turnMode == AgentTurnMode.talk,
                              );
                        return AgentComposer(
                          talk: talk,
                          controller: _say,
                          hint: hint,
                          attachments: _attachments,
                          attachmentSwatches: _attachmentSwatches,
                          attachmentModes: _attachmentModes,
                          importingReference: _importingReference,
                          onAttach: preview == null ? _pickAttachment : () {},
                          onRemoveAttachment: (p) => setState(() {
                            _attachments.remove(p);
                            _attachmentSwatches.remove(p);
                            _attachmentModes.remove(p);
                          }),
                          onCycleAttachmentMode: (p) => setState(() {
                            final cur =
                                _attachmentModes[p] ?? ReferenceMode.style;
                            _attachmentModes[p] = cur.next;
                          }),
                          onPasteImageOrUrl: preview == null
                              ? _pasteImageOrUrl
                              : null,
                          onSend: (t) => _send(talk, t),
                        );
                      },
                    ),
                  ],
                ],
              ),
            );
          },
        );
      },
    );
  }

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
    Said.thought => Container(
      padding: EdgeInsets.symmetric(
        horizontal: Shape.s(8),
        vertical: Shape.s(5),
      ),
      decoration: BoxDecoration(
        color: WindowTokens.well,
        borderRadius: Shape.round(WindowTokens.radius + 1),
        border: Border.all(color: WindowTokens.line),
      ),
      child: NakedDisclosure(
        expanded: _expandedThoughts.contains((identityHashCode(talk), index)),
        onExpandedChanged: (open) => setState(() {
          final key = (identityHashCode(talk), index);
          if (open) {
            _expandedThoughts.add(key);
          } else {
            _expandedThoughts.remove(key);
          }
        }),
        enableFeedback: false,
        builder: (_, state, _) => Row(
          children: [
            AgentChevron(
              expanded: state.isExpanded,
              color: state.isHovered ? Grey.g91 : Grey.g56,
            ),
            SizedBox(width: Shape.s(4)),
            Text(
              'Thinking',
              style: TextStyles.micro(state.isHovered ? Grey.g91 : Grey.g56),
            ),
          ],
        ),
        panel: Padding(
          padding: EdgeInsets.only(top: Shape.s(5)),
          child: Text(
            e.text,
            style: TextStyles.micro(Grey.g63).copyWith(height: 1.45),
          ),
        ),
      ),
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
              if (!talk.ready && !talk.starting) ...[
                Forms.worn.action(
                  context,
                  ActionSpec('Retry', () => talk.retry()),
                ),
                Forms.worn.action(
                  context,
                  ActionSpec(
                    'Switch Agent',
                    () => setState(() => _choosing = true),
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
                Container(
                  width: Shape.z(5),
                  height: Shape.z(5),
                  decoration: BoxDecoration(
                    color: Accent.fill,
                    shape: BoxShape.circle,
                  ),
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
        ? uri.toFilePath()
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
        '${(l as Map)['path']}'.split('/').last,
    }.toList();
    final diffs = [
      for (final c in (call['content'] as List?) ?? const [])
        if ((c as Map)['type'] == 'diff') c,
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
                ? () => setState(() {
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
                  AgentChevron(
                    expanded: !collapsed,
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
      code: TextStyles.value(Grey.g95)
          .copyWith(backgroundColor: WindowTokens.well),
      codeblockDecoration: block,
      codeblockPadding: EdgeInsets.all(Shape.s(7)),
      blockquoteDecoration: block,
      blockquotePadding: EdgeInsets.all(Shape.s(7)),
      blockSpacing: Shape.s(6),
    );
  }
}

/// Starter prompts shown before the first message so a new user can try Motolii's ACP workflow in one click.
typedef AgentStarter = ({String id, String title, String prompt});

const agentStarterPrompts = <AgentStarter>[
  (
    id: 'jp-wave',
    title: '波打つ日本語タイトル',
    prompt: '選択中レイヤーのテキストが1文字ずつ波打つエクスプレッションを作って',
  ),
  (
    id: 'custom-card',
    title: 'カスタムカード付きエフェクト',
    prompt: '選択中レイヤーにグリッチ風シェーダー（.fs）とカスタム操作カード（.ui.js）を作って',
  ),
  (
    id: 'audio-bounce',
    title: '音に反応して弾む動き',
    prompt: '音声の音量に合わせて選択中レイヤーが弾むエクスプレッションを作って',
  ),
  (
    id: 'tool-panel',
    title: 'Tool Panel 用ツール',
    prompt: '選択中レイヤーを整列・複製する QuickJS ツールパネル（shelves/panels/）を作って',
  ),
];

/// Returns context-aware starter prompts tailored to what the user is editing right now.
List<AgentStarter> startersFor(WorkspaceController ws) {
  if (!projectOpen(ws) || ws.layers.isEmpty) {
    return const [
      (
        id: 'empty-brainstorm',
        title: '作品の方向性を相談する',
        prompt: 'これから作る映像の構成や演出の方向性を一緒に壁打ちしたい。いくつか面白そうな切り口を提案して（まだシーンは作らなくてOK）',
      ),
      (
        id: 'empty-title',
        title: 'タイトル演出をゼロから組む',
        prompt: '今いる時刻から4秒の日本語タイトルイントロを、背景・光・気持ちいい登場モーション付きで作って',
      ),
      (
        id: 'empty-3d-phys',
        title: '3D＋物理で弾むシーン',
        prompt: '3Dガラスオブジェクトとライト・カメラを置いて、ビートに合わせて物理で弾むシーンを作って',
      ),
      (
        id: 'empty-audio',
        title: '音・ビートに反応する演出',
        prompt: '音やビートに合わせてシェイプや光が気持ちよく反応するシーンを組んで',
      ),
    ];
  }
  if (ws.stretches.isNotEmpty) {
    return const [
      (
        id: 'ease-overshoot',
        title: 'この動きを気持ちよく弾ませる',
        prompt: '今選んでいる区間の動きに、キレのあるオーバーシュートと余韻を付けて',
      ),
      (
        id: 'ease-follow',
        title: '他レイヤーを遅延追従させる',
        prompt: 'この動きに合わせて関連レイヤーが少し遅れて追従する式を付けて',
      ),
      ...agentStarterPrompts,
    ].take(4).toList();
  }
  if (ws.isolatedGroup != null) {
    return const [
      (
        id: 'focus-rig',
        title: 'このグループを自動リグ',
        prompt: 'フォーカス中のグループ内のパーツに適切な pivot と親子関係、遅延揺れエクスプレッションを組んで',
      ),
      (
        id: 'focus-look',
        title: 'グループの色と光を整える',
        prompt: 'このグループ内の色バランス・グロー・質感を見やすく一体感のある見た目に整えて',
      ),
      (
        id: 'focus-motion',
        title: '自然な待機＆反応モーション',
        prompt: 'このグループに呼吸や揺れなどの自然なループモーションを付けて',
      ),
      (
        id: 'focus-check',
        title: 'パーツのズレを視覚チェック',
        prompt: '複数フレームを描画して、関節のズレや重なり順の破綻があれば直して',
      ),
    ];
  }
  if (ws.many.length > 1) {
    return const [
      (
        id: 'multi-stagger',
        title: '順番にずらして登場させる',
        prompt: '選択中のレイヤーを今の再生位置から順番に気持ちよくスタガー登場させて',
      ),
      (
        id: 'multi-rig',
        title: '親子＆連動リグを組む',
        prompt: '選択中のレイヤーを先頭リーダーに連動する親子・遅延追従リグにして',
      ),
      (
        id: 'multi-array',
        title: 'グループ化して配列アニメ',
        prompt: '選択中のレイヤー群をグループ化して配列モーション（each）で動かして',
      ),
      (
        id: 'multi-layout',
        title: 'レイアウトと重なりを整える',
        prompt: '選択中のレイヤーの配置・サイズ・バランスを画面に気持ちよく整えて',
      ),
    ];
  }
  final sel = ws.layer;
  if (sel != null && sel.kind == LayerKind.text) {
    return const [
      (
        id: 'text-critique',
        title: 'この文字の演出を相談する',
        prompt: '今のテキストの見た目・配置・視認性を見て、もっと映える演出案を3つ提案して（まだ変更しないで）',
      ),
      (
        id: 'text-wave',
        title: '1文字ずつ波打つ演出',
        prompt: 'このテキストが今の再生位置から1文字ずつ波打って登場する式を付けて',
      ),
      (
        id: 'text-gg',
        title: 'GG 輪郭分解×ビート登場',
        prompt: 'このテキストを strokes で輪郭パーツ分解して、リズムに合わせて弾け飛ぶ登場演出にして',
      ),
      (
        id: 'text-fx',
        title: '質感・グロー演出を足す',
        prompt: 'このテキストに映えるグローや質感エフェクトを重ねて',
      ),
    ];
  }
  return const [
    (
      id: 'scene-critique',
      title: '今のカットを相談・講評してもらう',
      prompt: '今のシーンの見た目・テンポ・構成を見て、良くなっている点ともう一段良くする具体的な演出案を3つ提案して（まだ変更しないで）',
    ),
    (
      id: 'scene-next-cut',
      title: 'ここからの展開を一緒に考える',
      prompt: '今の再生位置から次にどう繋ぐと気持ちいいか、Motoliiの表現を活かした展開案を一緒に考えて',
    ),
    (
      id: 'shader-fx',
      title: 'グリッチ・質感シェーダーを足す',
      prompt: '選択中レイヤーに映えるグリッチや質感シェーダー（.fs / .wgsl）を付けて',
    ),
    (
      id: 'audio-bounce',
      title: '音に反応して弾む動き',
      prompt: '音声の音量に合わせて選択中レイヤーが弾むエクスプレッションを作って',
    ),
  ];
}

/// Clickable starter prompt cards under the empty-conversation intro.
class AgentStarterPrompts extends StatelessWidget {
  const AgentStarterPrompts({super.key, required this.onPick, this.prompts});

  final void Function(String prompt) onPick;
  final List<AgentStarter>? prompts;

  @override
  Widget build(BuildContext context) {
    final items = prompts ?? agentStarterPrompts;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        WindowTokens.inset,
        0,
        WindowTokens.inset,
        WindowTokens.inset,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'TRY ASKING',
            style: TextStyles.micro(Grey.g56)
                .copyWith(fontWeight: FontWeight.w700, letterSpacing: .4),
          ),
          SizedBox(height: Shape.s(6)),
          for (final s in items)
            Padding(
              padding: EdgeInsets.only(bottom: Shape.s(6)),
              child: Pressable(
                key: ValueKey('agent-starter-${s.id}'),
                onTap: () => onPick(s.prompt),
                builder: (context, h) => Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: Shape.s(8),
                    vertical: Shape.s(6),
                  ),
                  decoration: BoxDecoration(
                    color: h ? WindowTokens.well : WindowTokens.card,
                    borderRadius: Shape.round(WindowTokens.radius),
                    border: Border.all(
                      color: h ? Accent.fill : WindowTokens.line,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        s.title,
                        style: TextStyles.name(
                          h ? Grey.g100 : Grey.g91,
                          11,
                          FontWeight.w600,
                        ),
                      ),
                      SizedBox(height: Shape.s(2)),
                      Text(
                        s.prompt,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyles.micro(Grey.g63),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
