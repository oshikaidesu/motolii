// The Agent pane: any agent of the ACP registry, chosen in a list like a shelf, writing the code a layer runs.
// Zed's agent panel is the model: every agent equal, one dense column of what was said and done.
// It is drawn with the app's own parts: PanelHeader, the shelf's search field (also the message field), DockHover
// rows, the skin's Forms for the agent's questions. A reply is Markdown, laid out by flutter_markdown_plus (BSD-3,
// the Flutter authors' flutter_markdown carried on) in the app's text styles.
import 'dart:async' show unawaited;
import 'dart:convert' show jsonEncode;
import 'dart:ui' show AppExitResponse;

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
import 'package:flutter_svg/flutter_svg.dart' show SvgPicture, SvgTheme;
import 'package:naked_ui/naked_ui.dart' show NakedDisclosure;

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/agent/agent_files.dart'
    show fileImageProvider, imageMimeForPath, tryFileUriToPath;
import 'package:motolii/storage/agent/agent_registry_file.dart'
    show cachedAgentIconSvg, clearFailedAgentIconCache, fetchAgentIconSvg;
import 'package:motolii/storage/io/disk.dart';
import 'package:motolii/storage/io/open_in_host.dart' show pickFile;
import 'package:motolii/storage/io/pasteboard_files.dart'
    show
        DroppedPayload,
        addDropInterceptor,
        clipboardFilePaths,
        removeDropInterceptor;
import 'package:motolii/storage/agent/reference_intake.dart'
    show
        extractReferenceUrls,
        fetchReferenceFromUrl,
        isReferenceImageUrl,
        keepReferenceImageCopy;

import 'package:motolii/storage/shelf/shelf_disk.dart' show writeText;
import 'package:motolii/storage/shelf/shelf_meta.dart' show clearShelfMetaCache;
import 'package:motolii/widgets/painting/app_glyphs.dart' show AppGlyphs;
import 'package:motolii/widgets/primitives/controls.dart'
    show IconPress, Pressable;
import 'package:motolii/widgets/primitives/disclosure_triangle.dart'
    show DisclosureTriangle;
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/widgets/custom_ui/panel_node.dart'
    show parsePanelOpsJson;
import 'package:motolii/widgets/forms/forms.dart';
import 'package:motolii/widgets/primitives/panel_header.dart';
import 'package:motolii/workspace/agent/acp_chat_session.dart';
import 'package:motolii/workspace/agent/agent_media.dart';
import 'package:motolii/workspace/agent/agent_registry.dart';
import 'package:motolii/workspace/agent/agent_composer.dart';
import 'package:motolii/workspace/agent/agent_sign_in.dart' show signInCard;
import 'package:motolii/workspace/agent/layer_code.dart';
import 'package:motolii/workspace/agent/magpie.dart';
import 'package:motolii/workspace/state/extensions/mcp/reference_analysis.dart'
    show analyzeReferenceImage;
import 'package:motolii/widgets/primitives/search_field.dart';
import 'package:motolii/workspace/state/extensions/tiles/effect_put.dart'
    show putEffectFile;
import 'package:motolii/workspace/state/extensions/custom_panel/custom_panel_service.dart'
    show openVismPanelInDock, reloadAgentShelves;
import 'package:motolii/workspace/state/extensions/mcp/agent_scene_snapshot.dart'
    show writeAgentSceneSnapshot;
import 'package:motolii/workspace/state/extensions/custom_panel/panel_ops_async.dart'
    show applyPanelOpsAsync;
import 'package:motolii/workspace/state/extensions/mcp/motolii_mcp_bridge.dart';
import 'package:motolii/workspace/state/document/engine_access.dart';
import 'package:motolii/workspace/state/document/expression_engine.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

part 'agent_pane_chrome.dart';
part 'agent_pane_messages.dart';

typedef _AgentSessionIdentity = ({String id, String iconUrl, bool isCustom});

/// Associates registry identity (id, iconUrl, custom flag) with each session without coupling AcpChatSession.
final _sessionIdentities = Expando<_AgentSessionIdentity>(
  'agent.sessionIdentity',
);

/// Multi-session conversations outlive the pane when docked tabs rebuild.
final _sessions = ValueNotifier<List<AcpChatSession>>([]);
final _activeIndex = ValueNotifier<int>(0);

AppLifecycleListener? _sessionsLifecycle;
WorkspaceController? _sessionsWorkspace;
(String?, String?)? _sessionsProject;

void _onSessionsDocumentChanged() {
  final ws = _sessionsWorkspace;
  if (ws == null || _sessions.value.isEmpty) return;
  final next = (ws.documentFolder, ws.document);
  if (_sessionsProject != null &&
      (next.$1 != null || next.$2 != null) &&
      next != _sessionsProject) {
    disposeAllAgentSessions();
  }
}

void _detachWorkspaceSessionHook() {
  final ws = _sessionsWorkspace;
  _sessionsWorkspace = null;
  _sessionsProject = null;
  if (ws == null) return;
  try {
    ws.on[WorkspaceAspect.document]!.removeListener(_onSessionsDocumentChanged);
  } catch (_) {}
}

void _attachSessionCleanupHooks(WorkspaceController ws) {
  _sessionsLifecycle ??= AppLifecycleListener(
    onDetach: disposeAllAgentSessions,
    onExitRequested: () async {
      disposeAllAgentSessions();
      return AppExitResponse.exit;
    },
  );
  if (!identical(_sessionsWorkspace, ws)) {
    _detachWorkspaceSessionHook();
    _sessionsWorkspace = ws;
    ws.on[WorkspaceAspect.document]!.addListener(_onSessionsDocumentChanged);
  }
  _sessionsProject = (ws.documentFolder, ws.document);
}

void _detachSessionCleanupHooksIfEmpty() {
  if (_sessions.value.isNotEmpty) return;
  _detachWorkspaceSessionHook();
  _sessionsLifecycle?.dispose();
  _sessionsLifecycle = null;
}

/// Disposes all active ACP agent sessions and stops their child processes.
/// Call on app shutdown or project switch; hiding the Agent tab keeps sessions alive.
void disposeAllAgentSessions() {
  final list = _sessions.value;
  _sessions.value = const [];
  _activeIndex.value = 0;
  _detachSessionCleanupHooksIfEmpty();
  for (final s in list) {
    s.dispose();
  }
}

/// Exposes the shared session list for unit tests verifying lifecycle cleanup.
@visibleForTesting
ValueNotifier<List<AcpChatSession>> get debugAgentSessions => _sessions;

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
    this.previewAgents,
    this.previewChoosing = false,
    this.previewOwnFolder,
  });

  /// Optional injected session for isolated widget/golden previews (null in production).
  final AcpChatSession? previewSession;
  final List<String> previewAttachments;
  final Map<String, List<int>> previewSwatches;
  final Map<String, ReferenceMode> previewModes;
  final String? previewSituation;
  final List<AgentEntry>? previewAgents;
  final bool previewChoosing;
  final String? previewOwnFolder;

  /// View-state key carrying external prompt requests `(prompt, seq)` into the Agent pane.
  static const askKey = 'agent.ask';

  /// Brings the Agent pane forward and queues [prompt] into the active session (or composer when no agent is chosen yet).
  static void ask(WorkspaceController ws, String prompt) {
    final prev = ws.viewOf<(String, int)?>(askKey, null)?.$2 ?? 0;
    ws.setView(askKey, (prompt, prev + 1));
    ws.front('Agent');
  }

  @override
  State<AgentPane> createState() => _AgentPaneState();
}

class _AgentPaneState extends State<AgentPane> {
  late Future<List<AgentEntry>> _agents;
  List<AgentEntry> _loadedAgents = const [];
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
  int? _signInOpenedAtEpoch;
  String? _installingAgentId;
  String _installLabel = '';
  double? _installFraction;
  int _installGen = 0;
  String? _installError;
  var _importingReference = false;

  bool _isSignInOpen(AcpChatSession talk) =>
      talk.needsSignIn ||
      (_signInOpenedAtEpoch != null &&
          _signInOpenedAtEpoch == talk.signInSuccessCount);
  var _sendingPending = false;
  AcpChatSession? _lastMcpSession;
  int? _handledAskSeq;

  bool get _isPreview =>
      widget.previewSession != null || widget.previewAgents != null;

  String get _iconFolder =>
      widget.previewOwnFolder ??
      (widget.previewSession != null
          ? widget.previewSession!.folder
          : ownFolder());

  Future<List<AgentEntry>> _loadAgents() {
    if (widget.previewAgents case final preset?) {
      _loadedAgents = preset;
      return Future<List<AgentEntry>>.value(preset);
    }
    if (widget.previewSession != null) {
      return Future<List<AgentEntry>>.value(const []);
    }
    return agentRegistry(ownFolder()).then((items) {
      if (mounted) _loadedAgents = items;
      return items;
    });
  }

  void _reloadAgents() {
    clearFailedAgentIconCache();
    setState(() {
      _agents = _loadAgents();
    });
  }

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
    _choosing = widget.previewChoosing;
    _agents = _loadAgents();
    if (widget.previewAttachments.isNotEmpty) {
      _attachments.addAll(widget.previewAttachments);
      _attachmentSwatches.addAll(widget.previewSwatches);
      _attachmentModes.addAll(widget.previewModes);
    }
    if (!_isPreview) {
      addDropInterceptor(_handleDroppedPayload);
      MotoliiMcpBridge.instance.onVisualEvent = _handleMcpVisualEvent;
    }
  }

  void _checkExternalAsk(WorkspaceController ws) {
    final req = ws.viewOf<(String, int)?>(AgentPane.askKey, null);
    if (req == null || req.$2 == _handledAskSeq) return;
    _handledAskSeq = req.$2;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final talk = _currentTalk();
      if (talk != null && !_choosing && !talk.sending && !talk.needsSignIn) {
        _send(talk, req.$1);
      } else {
        _say.text = req.$1;
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    if (!_isPreview) {
      removeDropInterceptor(_handleDroppedPayload);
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
        if (addedAny) {
          addedTotal = true;
        } else if (fetched.error != null) {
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

  void _cancelInstall() {
    if (_installingAgentId == null) return;
    _installGen++;
    setState(() {
      _installingAgentId = null;
      _installLabel = '';
      _installFraction = null;
    });
  }

  Future<void> _choose(AgentEntry a) async {
    if (_installingAgentId != null) return;
    final active = _currentTalk();
    if (!_addingThread &&
        active != null &&
        _sessionIdentities[active]?.id == a.id) {
      setState(() => _choosing = false);
      return;
    }
    var launchEntry = a;
    if (!a.installed && a.binarySpec != null) {
      final gen = ++_installGen;
      setState(() {
        _installingAgentId = a.id;
        _installLabel = 'Downloading…';
        _installFraction = 0.0;
        _installError = null;
      });
      try {
        launchEntry = await a.resolveForLaunch(
          ownFolder(),
          isCancelled: () => !mounted || gen != _installGen,
          onProgress: (p) {
            if (!mounted || gen != _installGen) return;
            setState(() {
              _installLabel = p.label;
              _installFraction = p.fraction;
            });
          },
        );
      } catch (e) {
        if (!mounted || gen != _installGen) return;
        final msg = '$e';
        setState(() {
          _installingAgentId = null;
          _installLabel = '';
          _installFraction = null;
          if (!msg.contains('Cancelled')) _installError = msg;
        });
        return;
      }
      if (!mounted || gen != _installGen) return;
      setState(() {
        _installingAgentId = null;
        _installLabel = '';
        _installFraction = null;
      });
    }
    final ws = WorkspaceScope.read(context);
    final mcp = await MotoliiMcpBridge.instance.ensureServer(ws);
    if (!mounted) return;
    final c = launchEntry.config;
    final extraDirs = <String>[
      if (ws.documentFolder case final df? when df.isNotEmpty) df,
      shelvesFolder(),
    ];
    late final AcpChatSession session;
    session =
        AcpChatSession(
            launchEntry.name,
            AcpAgentConfig(
              command: c.command,
              args: c.args,
              env: c.env,
              workingDirectory: ownFolder(),
            ),
            ownFolder(),
            line: launchEntry.line,
            env: launchEntry.env,
            mcpServers: [?mcp],
            additionalDirectories: extraDirs,
          )
          ..onSendImagesChanged = (on) {
            if (identical(_currentTalk(), session)) {
              MotoliiMcpBridge.instance.includeImages = on;
            }
          }
          ..onTurnModeChanged = (mode) {
            if (identical(_currentTalk(), session)) {
              MotoliiMcpBridge.instance.readOnlyMode =
                  mode == AgentTurnMode.talk;
            }
          }
          ..start();
    _sessionIdentities[session] = (
      id: a.id,
      iconUrl: a.iconUrl,
      isCustom: a.method == 'custom',
    );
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
    _attachSessionCleanupHooks(ws);
    setState(() {
      _choosing = false;
      _addingThread = false;
      _signInOpenedAtEpoch = null;
    });
  }

  void _closeSession(int idx) {
    final list = [..._sessions.value];
    if (idx < 0 || idx >= list.length) return;
    list.removeAt(idx).dispose();
    _sessions.value = list;
    if (list.isEmpty) {
      _activeIndex.value = 0;
      _detachSessionCleanupHooksIfEmpty();
    } else if (_activeIndex.value >= list.length) {
      _activeIndex.value = list.length - 1;
    }
    setState(() {
      _signInOpenedAtEpoch = null;
    });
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
    final seen = <String, DateTime?>{};
    for (final b in more) {
      if (b is ResourceLink) {
        final path = tryFileUriToPath(b.uri);
        if (path != null) seen[path] = time(path);
      }
    }
    final originDoc = ws.document;
    talk.settled = ({required bool turnEnded}) {
      if (isTalk || !mounted || ws.document != originDoc) return;
      // Apply ops.json only once at turn end (never mid-turn on incremental edits,
      // which previously duplicated `add` layers across repeated file writes).
      if (turnEnded && time(opsFile) != null && time(opsFile) != opsSeen) {
        opsSeen = time(opsFile);
        try {
          final raw = readTextNow(opsFile);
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
                final fps = ws.composition.frameRate > 0
                    ? ws.composition.frameRate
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
      // Refresh shelf metadata cache so newly written `meta.yaml` guides show up immediately.
      clearShelfMetaCache();
      ws.reread();
    };
    String? stagePreviewPath;
    for (final b in more) {
      if (b is ImageContent && b.uri != null && b.uri!.endsWith('/stage.png')) {
        stagePreviewPath = tryFileUriToPath(b.uri);
        break;
      }
      if (b is ResourceLink && b.name == 'stage.png') {
        stagePreviewPath = tryFileUriToPath(b.uri);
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
    if (!_isPreview) {
      final ws = WorkspaceScope.of(context, {WorkspaceAspect.view});
      if (_sessions.value.isNotEmpty &&
          _sessionsWorkspace != null &&
          !identical(_sessionsWorkspace, ws)) {
        disposeAllAgentSessions();
      }
      MotoliiMcpBridge.instance.attach(ws);
      _checkExternalAsk(ws);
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
                  _header(talk, listing),
                  if (sessions.length > 1 && !listing) _sessionBar(sessions),
                  if (listing) ...[
                    if (talk == null) _intro(choose: true),
                    if (_installError case final err?)
                      Padding(
                        padding: EdgeInsets.fromLTRB(
                          WindowTokens.inset,
                          0,
                          WindowTokens.inset,
                          Shape.s(4),
                        ),
                        child: Text(
                          err,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyles.micro(Role.error),
                        ),
                      ),
                    ShelfSearchField(controller: _find, hint: 'Search agents'),
                    Expanded(child: _list(talk)),
                  ] else ...[
                    if (_isSignInOpen(talk) &&
                        talk.needsSignIn &&
                        talk.entries.isEmpty)
                      Expanded(
                        child: signInCard(
                          context,
                          talk,
                          icon: _sessionIcon(
                            talk,
                            size: Shape.z(16),
                            color: Grey.g95,
                          ),
                          fullFocus: true,
                          onSwitchAgent: () => setState(() {
                            _signInOpenedAtEpoch = null;
                            _addingThread = false;
                            _choosing = true;
                          }),
                        ),
                      )
                    else ...[
                      if (_isSignInOpen(talk))
                        signInCard(
                          context,
                          talk,
                          icon: _sessionIcon(
                            talk,
                            size: Shape.z(14),
                            color: Grey.g91,
                          ),
                          onSwitchAgent: () => setState(() {
                            _signInOpenedAtEpoch = null;
                            _addingThread = false;
                            _choosing = true;
                          }),
                          onDismiss: talk.needsSignIn || talk.signingIn
                              ? null
                              : () =>
                                    setState(() => _signInOpenedAtEpoch = null),
                        ),
                      if (talk.signInNotice case final notice?
                          when !talk.needsSignIn)
                        _signInNoticeBanner(talk, notice),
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
                ],
              ),
            );
          },
        );
      },
    );
  }

  void _refresh(VoidCallback fn) => setState(fn);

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
