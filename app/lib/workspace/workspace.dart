// The whole window: top bar, shelves, Stage, Timeline, Inspector and tool panels.
import 'package:motolii/workspace/workspace_panes.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart'
    show Clipboard, LogicalKeyboardKey, MethodChannel;
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/skin_parts.dart';
import 'package:motolii/skin/theme.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/io/host_platform.dart' show hostIsMacOS;
import 'package:motolii/storage/io/open_in_host.dart' show pickFolder;
import 'package:motolii/widgets/gestures/ime_guard.dart'
    show ImeSafeDismissAction;
import 'package:motolii/widgets/overlays/action_hint_bar.dart'
    show ActionHintBar;
import 'package:motolii/widgets/overlays/action_hints.dart'
    show ActionHint, ActionHintsController;
import 'package:motolii/storage/project/flutter_reload.dart'
    show consumeRestartResume, saveRestartResume, triggerFlutterReload;
import 'package:motolii/storage/io/disk.dart' show existsFile, parentFolderOf;
import 'package:motolii/storage/project/motolii_pack.dart'
    show isMotoliiPackPath;
import 'package:motolii/storage/io/pasteboard_files.dart'
    show clipboardFilePaths, drainOpenedFiles, onDroppedPayload;
import 'package:motolii/workspace/state/extensions/pack_service.dart'
    show
        importPacksIntoWorkspace,
        installShelfPluginsIntoWorkspace,
        isDroppedShelfPluginPath;
import 'package:motolii/storage/project/project_files.dart' show projectFilesIn;
import 'package:motolii/storage/project/window_paths.dart';
import 'package:motolii/workspace/commands/keymap.dart';
import 'package:motolii/workspace/commands/menu_bar.dart';
import 'package:motolii/workspace/commands/menu_items.dart';
import 'package:motolii/workspace/commands/menu_shown.dart';
import 'package:motolii/workspace/dock/create/create_catalog.dart'
    show forgetRecipeFiles;
import 'package:motolii/workspace/state/extensions/tiles/effect_tiles.dart';
import 'package:motolii/workspace/state/document/command_writes.dart'
    show copyLayerStyle, copyLayerThing;
import 'package:motolii/workspace/state/document/document_writes.dart'
    show setDocumentNumber;
import 'package:motolii/workspace/state/document/render_queue.dart'
    show RenderJobStatus;
import 'package:motolii/workspace/state/timeline/timeline_service.dart'
    show topLevelIds;
import 'package:motolii/workspace/state/document/engine_access.dart'
    show projectOpen;
import 'package:motolii/workspace/state/layers/layer_edits.dart'
    show groupBegin, groupEnd;
import 'package:motolii/workspace/state/media/create_service.dart'
    show adaptCode;
import 'package:motolii/workspace/state/media/media_service.dart'
    show placeFileLayer;
import 'package:motolii/workspace/state/extensions/mcp/motolii_mcp_bridge.dart'
    show MotoliiMcpBridge;
import 'package:motolii/workspace/state/window/pane.dart';
import 'package:motolii/storage/project/window_settings.dart' show WindowFile;
import 'package:motolii/workspace/state/extensions/effect_credits.dart'
    show writeCreditsFile;
import 'package:motolii/workspace/state/document/project_session.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/state/stage/stage_service.dart'
    show stageError, stageErrorWithHint, stageTakeStill;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/extensions/custom_panel/custom_panel_service.dart'
    show customPanelBodyBuilder;
import 'package:motolii/workspace/tool_panel/js_panel_tool.dart'
    show JsPanelTool;
import 'package:motolii/workspace/feedback/feedback_overlay.dart'
    show FeedbackHost;
import 'package:motolii/workspace/top_bar/top_bar.dart';
import 'package:motolii/workspace/window/home.dart';
import 'package:motolii/workspace/window/panes.dart';
import 'package:motolii/workspace/window/settings/settings_popover.dart';
import 'package:motolii/workspace/window/zoom.dart';

class Workspace extends StatefulWidget {
  const Workspace({
    super.key,
    this.document,
    this.skipHome = false,
    this.extra = const [],
  });

  /// When null, the window opens a new untitled project.
  final String? document;

  /// Bypass the Home screen on launch (e.g. `MOTOLII_DOC` or `MOTOLII_SKIP_HOME=1`).
  final bool skipHome;

  /// Extra panes that join the Inspector's tabs.
  final List<Pane> extra;
  @override
  State<Workspace> createState() => WorkspaceState();
}

class WorkspaceState extends State<Workspace> {
  late final ws = WorkspaceController()
    ..panes = [...workspacePanes, ...widget.extra];
  final _session = ProjectSession();
  // Watches the user's own effects folder.
  StreamSubscription<String>? _own;

  // Monotonic navigation epoch: supersedes overlapping open()/_join() calls across awaits.
  int _openEpoch = 0;

  String? documentPath;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_keepKeys);
    // Rebuild the window in place whenever the theme file is written.
    ColorTheme.watch(ColorTheme.rebuildTree);
    SkinParts.follow();
    ActionHintsController.instance.setBaseline(const [
      ActionHint.space('play'),
      ActionHint.lmb('select'),
      ActionHint.scroll('zoom'),
      ActionHint.rmb('menu'),
    ]);
    // The menu bar's enabled states and undo label follow document, selection, tabs, and marker state.
    ws.on[WorkspaceAspect.document]!.addListener(_rebuildMenus);
    ws.on[WorkspaceAspect.picked]!.addListener(_rebuildMenus);
    ws.on[WorkspaceAspect.fronted]!.addListener(_rebuildMenus);
    ws.requests.selectedMarker.addListener(_rebuildMenus);
    ws.onReload = reloadApp;
    MotoliiMcpBridge.instance.attach(ws);
    customPanelBodyBuilder = JsPanelTool.new;
    onDroppedPayload((p) {
      if (p.paths.isNotEmpty) _addDroppedPaths(p.paths);
    });
    final resumed = consumeRestartResume();
    final startup = WindowFile.startupAction;
    final String doc;
    if (resumed != null) {
      home = resumed.home;
      doc = resumed.doc ?? widget.document ?? untitledProjectPath();
    } else if (widget.skipHome) {
      home = false;
      doc = widget.document ?? untitledProjectPath();
    } else if (startup == 'last') {
      home = false;
      final last = WindowFile.lastProject;
      doc = (last != null && existsFile(last))
          ? last
          : (widget.document ?? untitledProjectPath());
    } else if (startup == 'new') {
      home = false;
      doc = untitledProjectPath();
    } else {
      home = true;
      doc = widget.document ?? untitledProjectPath();
    }
    _join(doc);
    drainOpenedFiles().then((paths) {
      if (mounted && paths.isNotEmpty) _addDroppedPaths(paths);
    });
  }

  void _addDroppedPaths(List<String> paths) {
    if (paths.isEmpty) return;
    final projects = [
      for (final p in paths)
        if (p.toLowerCase().endsWith('.motolii')) p,
    ];
    final packs = [
      for (final p in paths)
        if (!p.toLowerCase().endsWith('.motolii') && isMotoliiPackPath(p)) p,
    ];
    final shelfPlugins = [
      for (final p in paths)
        if (!p.toLowerCase().endsWith('.motolii') &&
            !isMotoliiPackPath(p) &&
            isDroppedShelfPluginPath(p))
          p,
    ];
    final workerScripts = [
      for (final p in paths)
        if (!p.toLowerCase().endsWith('.motolii') &&
            !isMotoliiPackPath(p) &&
            !shelfPlugins.contains(p) &&
            RegExp(
              r'\.(blend|blend\.py|tsl\.js|webgpu\.js|webgl\.js|py|ts)$',
              caseSensitive: false,
            ).hasMatch(p))
          p,
    ];
    final media = [
      for (final p in paths)
        if (!p.toLowerCase().endsWith('.motolii') &&
            !isMotoliiPackPath(p) &&
            !shelfPlugins.contains(p) &&
            !workerScripts.contains(p))
          p,
    ];
    if (projects.isNotEmpty) {
      setState(() => home = false);
      open(projects.first);
    }
    if (packs.isNotEmpty) {
      if (home) setState(() => home = false);
      importPacksIntoWorkspace(ws, packs);
      if (mounted) setState(() {});
    }
    if (shelfPlugins.isNotEmpty) {
      installShelfPluginsIntoWorkspace(ws, shelfPlugins);
      if (mounted) setState(() {});
    }
    if (projectOpen(ws) && workerScripts.isNotEmpty) {
      for (final p in workerScripts) {
        adaptCode(ws, 0, p);
      }
    }
    if (!projectOpen(ws) || media.isEmpty) return;
    groupBegin(ws);
    for (final p in media) {
      placeFileLayer(
        ws,
        file: p,
        verb: 'add',
        fit: false,
        stillSeconds: null,
        cut: null,
        settled: (done, why) {
          if (!done && why.isNotEmpty) {
            ws.notice = 'Not taken: ${why.split(':').first}';
          }
        },
      );
    }
    ws.after(groupEnd(ws));
  }

  // The menus as last made, whose actions are the ones run; the list the menu bar was handed, which runs them
  // (menu_shown.dart); and what that list shows.
  List<PlatformMenuItem> _menusNow = const [], _menusHanded = const [];
  String _menusShown = '';
  // What the last build showed of what a read of the document can change. Null: no project was open.
  (String?, String)? _framed;

  // A read of the document comes with every step of a drag: the window is built again only when what it shows
  // of the document differs. Skip menu construction during active live scrubbing; the settled commit updates it.
  void _rebuildMenus() {
    if (!mounted) return;
    final open = projectOpen(ws);
    if (open && ws.live.scrubbing.value && _framed != null) return;
    if (open) _menusNow = menus();
    final frame = open ? (ws.document, menusShown(_menusNow)) : null;
    if (frame != _framed) setState(() {});
  }

  /// Opens another project in place of the current one.
  Future<void> open(String doc) async {
    if (ws.noticeProgress != null) {
      // Do not silently destroy the engine while a video export is writing to disk.
      return;
    }
    final epoch = ++_openEpoch;
    _own?.cancel();
    _own = null;
    ws.detach();
    await _session.closeAsync();
    if (!mounted || epoch != _openEpoch) return;
    _overlayGen++;
    _entry = _newEntry();
    return _join(doc, epoch: epoch);
  }

  /// Triggers Flutter's cross-platform Hot Reload (default) or Hot Restart (`restart: true`) via VM Service.
  Future<void> reloadApp({bool restart = false}) async {
    if (restart) {
      saveRestartResume(doc: documentPath, home: home);
      _own?.cancel();
      _own = null;
      ws.detach();
      await _session.closeAsync();
    }
    final ok = await triggerFlutterReload(restart: restart);
    if (!ok && mounted) {
      ws.notice = 'flutter run not attached';
    }
  }

  /// Saves the project's thumbnail. Not called when switching projects (the old session's requests would go unanswered).
  void keepPoster() => _session.keepPoster(posterPath());

  bool home = false;
  bool settings = false;
  bool _openFailed = false;

  /// Switches to the Projects Home overlay after stopping playback and capturing the poster.
  void openHome() => setState(() {
    ws.playing = false;
    keepPoster();
    settings = false;
    home = true;
  });

  /// Dismisses the Projects Home overlay if currently shown.
  void closeHome() {
    if (home) setState(() => home = false);
  }

  final _homeKey = GlobalKey<HomeWindowState>();

  /// Toggles the workspace Settings popover (or Home's Settings when Home is active).
  void toggleSettings() {
    if (home) {
      _homeKey.currentState?.toggleSettings();
      return;
    }
    setState(() => settings = !settings);
  }

  /// Applies [skin] (or the default skin when null) and rebuilds the menus.
  void wearSkin(String? skin) => setState(() => ColorTheme.wear(skin));

  /// The other projects in the same folder.
  List<String> beside = const [];
  List<String> _documents() =>
      [for (final f in projectFilesIn(parentFolderOf(documentPath!))) f.path]
        ..sort();

  /// The file where a copied layer or preset is kept between windows.
  static String clipboard(String what) => clipboardFile(what);

  List<int> pickedLayers() => [
    ...ws.many.isNotEmpty ? ws.many : {?ws.selected},
  ];

  /// Applies [tell] to each selected layer, as a single undo step.
  void eachPicked(int Function(int) tell) {
    final all = pickedLayers();
    if (!projectOpen(ws) || all.isEmpty) return;
    groupBegin(ws);
    for (final t in all) {
      tell(t);
    }
    ws.after(groupEnd(ws));
  }

  /// The system clipboard text and file paths at the time of our last in-app copy,
  /// so Paste detects whether the OS clipboard changed since our copy.
  String? textWhenCopied;
  List<String>? filesWhenCopied;

  void snapshotOsClipboard() {
    Clipboard.getData(Clipboard.kTextPlain)
        .then((said) => textWhenCopied = said?.text);
    clipboardFilePaths().then((paths) => filesWhenCopied = paths);
  }

  /// Clipboard slot names populated by the last in-app layer copy/cut (supports multi-select).
  List<String> copiedThingSlots = const [];

  void copy({bool style = false}) {
    snapshotOsClipboard();
    if (!projectOpen(ws)) return;
    if (style) {
      final t = ws.selected;
      if (t == null) return;
      copyLayerStyle(ws, t);
      return;
    }
    final picked = topLevelIds(ws, {...ws.many, ?ws.selected});
    if (picked.isEmpty) return;
    if (picked.length == 1) {
      copiedThingSlots = const ['thing'];
      copyLayerThing(ws, picked.single);
    } else {
      final slots = <String>[];
      for (var i = 0; i < picked.length; i++) {
        final slot = i == 0 ? 'thing' : 'thing_$i';
        slots.add(slot);
        copyLayerThing(ws, picked[i], slot: slot);
      }
      copiedThingSlots = slots;
    }
  }

  /// Forwards [act] to the focused text field if it handles that intent, so the field keeps its own keys.
  bool typed<T extends Intent>(T act) {
    final box = primaryFocus?.context;
    if (box == null || Actions.maybeFind<T>(box, intent: act) == null) {
      return false;
    }
    Actions.maybeInvoke(box, act);
    return true;
  }

  String fresh() => freeUntitledPath(parentFolderOf(documentPath!));

  /// Exports the project as a video file beside it.
  Future<bool> _render() async {
    final doc = documentPath;
    if (!projectOpen(ws) || doc == null) return false;
    final dot = doc.lastIndexOf('.');
    final slash = doc.lastIndexOf('/');
    final base = dot > slash ? doc.substring(0, dot) : doc;
    final mp4 = ws.renderTo ?? '$base.mp4';
    ws.renderTo = null;
    final name = mp4.split('/').last;
    ws.playing = false;
    ws.notices.setProgress(
      'Writing $name · Cancel …',
      0,
      onTap: () => cancelExportOf(ws),
    );
    final poll = Timer.periodic(const Duration(milliseconds: 200), (_) {
      if (!mounted) return;
      final f = exportFractionOf(ws);
      if (f > 0 && f < 1) {
        ws.notices.setProgress(
          'Writing $name · ${(f * 100).round()}%  ·  Cancel …',
          f,
          onTap: () => cancelExportOf(ws),
        );
      }
    });
    late final bool done;
    try {
      done = await exportVideoTo(ws, mp4);
    } finally {
      poll.cancel();
    }
    if (mounted) {
      final cancelled = !done && stageError(ws) == 'cancelled';
      ws.notices.finishProgress(
        done
            ? 'Written: $name'
            : cancelled
            ? 'Cancelled writing $name'
            : 'Not written: ${stageErrorWithHint(ws)}',
      );
    }
    if (done) {
      writeCreditsFile(ws, mp4);
      if (RegExp(r'\.(mp4|mov|m4v)$').hasMatch(mp4)) {
        unawaited(_checkFlashes(mp4));
      }
    }
    return done;
  }

  /// Checks a newly exported video for flashes that may cause seizures.
  Future<void> _checkFlashes(String film) async {
    final written = 'Written: ${film.split('/').last}',
        checking = '$written · Checking flashes…';
    ws.notice = checking;
    final fails = await flashesIn(ws, film);
    // If the notice changed in the meantime, the newer notice stays.
    if (!mounted || ws.notice != checking) return;
    String clock(double s) =>
        '${s ~/ 60}:${(s % 60).toStringAsFixed(1).padLeft(4, '0')}';
    final name = film.split('/').last;
    ws.notice = switch (fails) {
      null => written,
      [] => 'Flash check: no issues found · $name',
      _ =>
        'Flash check: too many flashes at ${fails.map((f) => '${clock(f.$1)}–${clock(f.$2)}').join(', ')} · $name',
    };
    if (fails case [(final from, _), ...]) {
      ws.noticeGo = () => ws.frame = (from * ws.composition.frameRate).floor();
    }
  }

  Future<void> _runRenderQueue() async {
    if (!projectOpen(ws) || ws.renderQueue.running) return;
    final done = await ws.renderQueue.runAll((item) async {
      if (!mounted || !projectOpen(ws)) {
        return (ok: false, cancelled: true, error: 'Project closed');
      }
      final applied = Completer<void>();
      setDocumentNumber(ws, 'render_height', item.height.toDouble());
      setDocumentNumber(ws, 'render_rate', item.rate.toDouble());
      setDocumentNumber(ws, 'render_mbps', item.mbps.toDouble());
      setDocumentNumber(ws, 'render_blur', item.blur.toDouble());
      setDocumentNumber(ws, 'render_alpha', item.alpha.toDouble(), (_, _) {
        if (!applied.isCompleted) applied.complete();
      });
      await applied.future.timeout(
        const Duration(seconds: 2),
        onTimeout: () {},
      );
      ws.renderTo = item.outputPath;
      final ok = await _render();
      final err = stageError(ws);
      return (ok: ok, cancelled: !ok && err == 'cancelled', error: err);
    });
    if (mounted) {
      final failed = ws.renderQueue.items
          .where((e) => e.status == RenderJobStatus.failed)
          .length;
      if (done > 0 && failed > 0) {
        ws.notice = 'Render queue finished: $done done, $failed failed';
      } else if (done > 0) {
        ws.notice =
            'Render queue finished: $done ${done == 1 ? 'file' : 'files'}';
      } else if (failed > 0) {
        ws.notice =
            'Render queue failed ($failed ${failed == 1 ? 'file' : 'files'})';
      }
    }
  }

  /// Exports the listed projects, one after another. The project that was open is reopened at the end.
  Future<void> _exportFrom(List<String> docs) async {
    setState(() => home = false);
    if (docs.length == 1) {
      if (docs.first != documentPath) await open(docs.first);
      ws.requests.renderRequested.value++;
      return;
    }
    final back = documentPath;
    var written = 0;
    for (final d in docs) {
      if (d != documentPath) await open(d);
      if (mounted && documentPath == d && await _render()) written++;
    }
    if (back != null && back != documentPath) await open(back);
    if (mounted) {
      ws.notice =
          'Written: $written of ${docs.length} films, each beside its document';
    }
  }

  /// Gathers the project and its media into `<name> package` beside it.
  void package() {
    final doc = documentPath;
    if (!projectOpen(ws) || doc == null) return;
    final name = doc.split('/').last.replaceFirst(RegExp(r'\.motolii$'), ''),
        folder = '${parentFolderOf(doc)}/$name package';
    final n = packProject(ws, folder, name);
    ws.notice = n < 0
        ? 'Not packaged: ${stageErrorWithHint(ws)}'
        : 'Packaged with $n ${n == 1 ? 'file' : 'files'}: $name package';
  }

  /// Exports the frame at the playhead as a PNG beside the project.
  void exportFrame() {
    final doc = documentPath;
    if (!projectOpen(ws) || doc == null) return;
    final dot = doc.lastIndexOf('.');
    final slash = doc.lastIndexOf('/');
    final base = dot > slash ? doc.substring(0, dot) : doc;
    final png = '${base}_${ws.frame}.png';
    ws.notice = stageTakeStill(ws, png)
        ? 'Written: ${png.split('/').last}'
        : 'Not written: ${stageErrorWithHint(ws)}';
  }

  /// Holds the focus when nothing else in the window does (a field was left or a pane closed), so the window's keys still work.
  final _windowFocus = FocusNode(debugLabel: 'window');
  void _keepKeys() {
    bool fallen() {
      // True when the focus is outside the window.
      final now = FocusManager.instance.primaryFocus;
      return now == null ||
          (now is FocusScopeNode && _windowFocus.ancestors.contains(now));
    }

    // If a text field or code editor has focus, leave it alone.
    if (isTextInputFocused()) return;
    if (!mounted || !fallen() || _windowFocus.context == null) return;
    // Wait until the frame's own focus requests are done. A field built in this frame requests focus after it, and would lose it to us.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => scheduleMicrotask(() {
        if (mounted && fallen()) _windowFocus.requestFocus();
      }),
    );
  }

  late final keymap = Keymap.load();
  Future<void> _join(String doc, {int? epoch}) async {
    final myEpoch = epoch ?? ++_openEpoch;
    // Ensure any native engine left running across an external hot restart is shut down before opening a new one.
    await ProjectSession.releaseLeaked();
    if (!mounted || myEpoch != _openEpoch) return;
    if (!_session.open(doc)) {
      // Never strand the user on a dead blank canvas if opening a project fails.
      if (mounted && myEpoch == _openEpoch) {
        ws.notice = 'Could not open ${doc.split('/').last}';
        setState(() {
          _openFailed = true;
          home = true;
        });
      }
      return;
    }
    _openFailed = false;
    _session.followOnOpen(ws);
    documentPath = doc;
    beside = _documents();
    const MethodChannel('motolii/recent')
        .invokeMethod<void>('note', doc)
        .catchError((_) {});
    final id = await _session.texture();
    if (!mounted || myEpoch != _openEpoch) {
      if (!mounted) _session.close();
      return;
    }
    ws
      ..document = doc.split('/').last
      ..documentFolder = parentFolderOf(doc)
      ..notice = null
      ..onRender = _render
      ..onRunRenderQueue = _runRenderQueue
      ..onSize = (wide, high) {
        // Not awaited: the project's image then reports that it does not fit, and the project is reopened.
        ws.after(resizeProject(ws, wide, high));
      }
      ..refit = () async {
        // The stage was opened at a new size: close the project and reopen it at the current time.
        final at = _session.now;
        final keepSizeBox = ws.requests.sizeBoxOpen;
        await open(doc);
        if (mounted) {
          _session.seek(at);
          if (keepSizeBox) ws.requests.sizeBoxRequested.value = true;
        }
      };
    _session.joinInto(ws, stageTexture: id >= 0 ? id : null);
    MotoliiMcpBridge.instance.attach(ws);
    // Live-reload when the user's effects folder or an element file changes.
    _own?.cancel();
    _own = EffectTiles.watch(
      ws,
      () {
        forgetRecipeFiles();
        if (mounted) {
          ws.after(followElements(ws), (_, _) => ws.reread());
        }
      },
      codeFile: (file) {
        forgetRecipeFiles();
        if (mounted) {
          ws.after(codeChanged(ws, file), (_, _) => ws.reread());
        }
      },
    );
    if (!home) WindowFile.lastProject = doc;
    // The menus belong to the open project.
    setState(() {});
  }

  @override
  void dispose() {
    _openEpoch++;
    keepPoster();
    onDroppedPayload(null);
    MotoliiMcpBridge.instance.detach(ws);
    FocusManager.instance.removeListener(_keepKeys);
    ws.on[WorkspaceAspect.document]!.removeListener(_rebuildMenus);
    ws.on[WorkspaceAspect.picked]!.removeListener(_rebuildMenus);
    ws.on[WorkspaceAspect.fronted]!.removeListener(_rebuildMenus);
    ws.requests.selectedMarker.removeListener(_rebuildMenus);
    _windowFocus.dispose();
    _own?.cancel();
    _session.close();
    ws.dispose();
    super.dispose();
  }

  int _overlayGen = 0;

  /// The panes drag their tabs on an overlay. The window provides its own so this works under any host.
  late OverlayEntry _entry = _newEntry();

  OverlayEntry _newEntry() => OverlayEntry(
    maintainState: true,
    builder: (context) => LayoutBuilder(
      builder: (context, box) {
        const window = _Window();
        if (box.maxWidth >= WindowTokens.minWindow.width &&
            box.maxHeight >= WindowTokens.minWindow.height) {
          return window;
        }
        return FittedBox(
          // Laid out at no less than the minimum window size and shrunk only as far as needed, so a zoomed window stays zoomed.
          child: SizedBox(
            width: math.max(box.maxWidth, WindowTokens.minWindow.width),
            height: math.max(box.maxHeight, WindowTokens.minWindow.height),
            child: window,
          ),
        );
      },
    ),
  );

  @override
  Widget build(BuildContext context) {
    final window = WorkspaceScope(
      ws: ws,
      child: Focus(
        focusNode: _windowFocus,
        autofocus: true,
        child: ColoredBox(
          color: WindowTokens.ground,
          child: Stack(
            children: [
              if (projectOpen(ws))
                Overlay(key: ValueKey(_overlayGen), initialEntries: [_entry]),
              if (home)
                Positioned.fill(
                  child: Overlay.wrap(
                    child: HomeWindow(
                      key: _homeKey,
                      folder:
                          WindowFile.projectsFolder ??
                          (documentPath != null
                              ? parentFolderOf(documentPath!)
                              : '.'),
                      lib: projectOpen(ws) ? engineLibPath(ws) : '',
                      open: documentPath ?? '',
                      lastProject: WindowFile.lastProject,
                      onOpen: (d) {
                        setState(() => home = false);
                        if (d != documentPath || !projectOpen(ws)) {
                          open(d);
                        } else {
                          WindowFile.lastProject = d;
                        }
                      },
                      onExport: _exportFrom,
                      onNew: () {
                        setState(() => home = false);
                        commands()['file.new']!();
                      },
                      onClose: projectOpen(ws)
                          ? () => setState(() => home = false)
                          : null,
                      onFolder: (folder) {
                        WindowFile.projectsFolder = folder;
                        setState(() {});
                      },
                    ),
                  ),
                ),
              if (settings && !home)
                Positioned.fill(
                  child: Overlay.wrap(
                    child: Shortcuts(
                      shortcuts: {
                        const SingleActivator(LogicalKeyboardKey.escape):
                            const DismissIntent(),
                        SingleActivator(
                          LogicalKeyboardKey.period,
                          meta: hostIsMacOS,
                          control: !hostIsMacOS,
                        ): const DismissIntent(),
                      },
                      child: Actions(
                        actions: {
                          DismissIntent: ImeSafeDismissAction(
                            () => setState(() => settings = false),
                          ),
                        },
                        child: FocusScope(
                          autofocus: true,
                          child: Stack(
                            children: [
                              Positioned.fill(
                                child: ExcludeFocus(
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () =>
                                        setState(() => settings = false),
                                    child: ColoredBox(
                                      color: Grey.g00.withValues(alpha: .45),
                                    ),
                                  ),
                                ),
                              ),
                              Center(
                                child: HomeSettingsPopover(
                                  folder:
                                      WindowFile.projectsFolder ??
                                      (documentPath != null
                                          ? parentFolderOf(documentPath!)
                                          : '.'),
                                  onFolder: () async {
                                    final folder = await pickFolder(
                                      prompt: 'Choose projects folder',
                                    );
                                    if (folder != null && mounted) {
                                      WindowFile.projectsFolder = folder;
                                      setState(() {});
                                    }
                                  },
                                  onSkin: (name) =>
                                      setState(() => ColorTheme.wear(name)),
                                  onClose: () =>
                                      setState(() => settings = false),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    // The project is still opening, so no panel is built yet (unless opening failed and Home took over).
    if (!projectOpen(ws)) {
      _framed = null;
      return home && _openFailed
          ? WindowZoomed(
              child: FeedbackHost(ws: ws, isHome: home, child: window),
            )
          : ColoredBox(color: WindowTokens.ground);
    }
    _menusNow = menus();
    if (menusShown(_menusNow) case final shown when shown != _menusShown) {
      _menusShown = shown;
      _menusHanded = menusCalling(_menusNow, () => _menusNow);
    }
    _framed = (ws.document, _menusShown);
    return Title(
      title: ws.document ?? 'Motolii',
      color: WindowTokens.ground,
      child: PlatformMenuBar(
        menus: _menusHanded,
        child: KeymapShortcuts(
          keymap: keymap,
          commands: commands(),
          enabled: !home && !settings,
          child: WindowZoomed(
            child: FeedbackHost(ws: ws, isHome: home, child: window),
          ),
        ),
      ),
    );
  }
}

class _Window extends StatelessWidget {
  const _Window();
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SizedBox(height: WindowTokens.topBar, child: TopBar()),
      const SizedBox(height: WindowTokens.gutter),
      Expanded(
        child: Panes(
          panes: WorkspaceScope.read(context).panes,
          workspaces: workspaces,
          persist: true,
        ),
      ),
      const ActionHintBar(),
    ],
  );
}
