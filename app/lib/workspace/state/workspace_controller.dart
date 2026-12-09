// The workspace state every panel reads: layers, selection, playhead and view.
import 'dart:developer' show Timeline;

import 'package:flutter/widgets.dart';

import 'package:motolii/bridge/motolii.dart';
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/skin/layer_colors.dart' show bindActiveLabelColors;
import 'package:motolii/workspace/commands/panel_requests.dart'
    show PanelRequests;
import 'package:motolii/workspace/state/activity_log.dart';
import 'package:motolii/workspace/state/effects.dart';
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/layers/drawing_inks.dart';
import 'package:motolii/workspace/state/live_edit.dart';
import 'package:motolii/workspace/state/playhead.dart';
import 'package:motolii/workspace/state/project_reader.dart';
import 'package:motolii/workspace/state/selection.dart';
import 'package:motolii/workspace/state/timeline/row_folds.dart';
import 'package:motolii/workspace/state/timeline/timeline_grid.dart'
    show Beats, SnapTarget;
import 'package:motolii/workspace/state/window/notices.dart';
import 'package:motolii/workspace/state/window/pane.dart';
import 'package:motolii/workspace/state/window/panel_layout.dart';
import 'package:motolii/workspace/state/workspace_scope.dart'
    show WorkspaceAspect;

/// Whether layer [t] is a sound-only video layer.
bool isSoundLayer(Motolii m, int t) => ProjectReader.isSound(m, t);

/// The window's state. Every panel listens to this and nothing else, and never keeps a copy.
/// Nothing ticks while idle; the playhead advances only while [playing].
class WorkspaceController extends ChangeNotifier {
  WorkspaceController() {
    _instances.add(this);
    PanelRequests.bindActiveProvider(
      () => _instances.isNotEmpty ? _instances.last.requests : null,
    );
    bindActiveLabelColors(
      () => _instances.isNotEmpty
          ? _instances.last.project.labelColors
          : const {},
    );
  }

  bool _disposed = false;
  final _ownedServices = <Type, (Object, void Function())>{};

  /// True after [dispose] has run; async tasks check this before mutating controller state.
  bool get isDisposed => _disposed;

  /// Returns the workspace-owned [T], creating it once and disposing registered services in LIFO order on [dispose].
  T ownService<T extends Object>(
    T Function() create,
    void Function(T) onDispose,
  ) {
    final existing = _ownedServices[T];
    if (existing != null) return existing.$1 as T;
    final service = create();
    if (!_disposed) {
      _ownedServices[T] = (service, () => onDispose(service));
    }
    return service;
  }

  /// One counter per aspect, so a listener of one aspect never hears the others.
  late final on = {
    for (final a in WorkspaceAspect.values) a: ValueNotifier<int>(0),
  };
  void _tell(WorkspaceAspect a) {
    if (_disposed) return;
    // What is watched follows the selection and which layers there are, not their numbers.
    if (a == WorkspaceAspect.picked || a == WorkspaceAspect.structure) _watch();
    on[a]!.value++;
    notifyListeners(); // WorkspaceScope passes the aspect on to the widgets below.
  }

  // Tracks live controller instances so legacy static fps/duration/comp getters read
  // the active instance without leaking settings across separate controllers or tests.
  static final List<WorkspaceController> _instances = [];
  static CompositionSettings get _activeComposition => _instances.isNotEmpty
      ? _instances.last.composition
      : CompositionSettings();

  /// This workspace instance's frame rate, length in frames, and pixel size.
  final composition = CompositionSettings();

  /// Cross-panel request channels scoped to this workspace instance.
  final PanelRequests requests = PanelRequests();

  /// The active composition's frame rate and length in frames.
  static int get fps => _activeComposition.frameRate;
  static int get duration => _activeComposition.duration;

  /// The active composition's size in pixels.
  static Size get comp => _activeComposition.size;

  /// What is read from the engine's document, and the gesture in progress.
  late final live = LiveEdit(this);

  late final project = ProjectReader(
    composition: composition,
    playhead: playhead,
    onLayersRead: () {
      selection.syncWithLayers();
      folds.syncWithLayers();
    },
    onChanged: () => _tell(WorkspaceAspect.document),
    onStructure: () {
      recordActivity('scene updated (${layers.length} layers)');
      _tell(WorkspaceAspect.structure);
    },
    onListed: () => _tell(WorkspaceAspect.layers),
    onStageTextureChanged: () => _tell(WorkspaceAspect.stage),
  );

  /// Bounded observer log of recent workspace actions.
  final activity = ActivityLog();
  List<String> get recentActivity => activity.entries;
  void addActivityListener(ActivityListener listener) =>
      activity.addListener(listener);
  void removeActivityListener(ActivityListener listener) =>
      activity.removeListener(listener);
  void recordActivity(String entry) => activity.record(entry);

  List<Layer> get layers => project.layers;
  Map<int, int> get labelColors => project.labelColors;
  Color labelColorOf(int id) => project.labelColorOf(id);
  Motolii? get inside => project.inside;
  VoidCallback? get refit => project.refit;
  set refit(VoidCallback? reopen) => project.refit = reopen;
  int get rev => project.rev;
  int get reads => project.reads;

  ValueNotifier<int> get seen => project.seen;
  ValueNotifier<List<(int, int)>> get kept => project.kept;
  void shown() => project.shown();
  double get bpm => project.bpm;
  Beats? get beats => project.beats;
  void reread() => project.reread();
  int? get stageTexture => project.stageTexture;
  set stageTexture(int? id) => project.stageTexture = id;
  List<String> fxOf(int? id) => project.fxOf(id);
  (double, double) get work => project.work;
  List<(double, String)> get marks => project.marks;
  Set<int> stops({Set<int> skip = const {}}) => project.stops(skip: skip);
  List<SnapTarget> snapTargets({Set<int> skip = const {}}) =>
      project.snapTargets(skip: skip);
  Map<double, int> get markColors => project.markColors;
  List<(String, double)> get guides => project.guides;
  List<int> under(int id) => project.under(id);
  int depth(Layer l) => project.depth(l);
  ({bool layers, Set<(int, String)> values})? get lastChange =>
      project.lastChange;
  set lastChange(({bool layers, Set<(int, String)> values})? changed) =>
      project.lastChange = changed;
  bool get waiting => project.waiting;
  void after(
    int ticket, [
    void Function(bool done, String why)? then,
    void Function(int answer)? got,
  ]) => project.after(ticket, then, got);

  void _resetSession({bool keepPendingDialogs = false}) {
    cancelTryOn();
    composition.reset();
    playhead.playing = false;
    playhead.rate = 1.0;
    playhead.strikes = const [];
    trying = false;
    activity.clear();
    layout.view.remove('stage.isolate');
    live.reset();
    selection.reset();
    folds.reset();
    notices.reset();
    requests.reset(keepPendingDialogs: keepPendingDialogs);
  }

  /// Detaches the current engine before closing it so widgets stop reading it across async project switches.
  void detach() {
    _resetSession();
    project.detach();
    _tell(WorkspaceAspect.layers);
    _tell(WorkspaceAspect.structure);
    _tell(WorkspaceAspect.document);
    _tell(WorkspaceAspect.view);
  }

  /// Connects the window to the engine [inside], resetting session-scoped state from any prior project.
  void join(Motolii inside, {int? stageTexture}) {
    _resetSession(keepPendingDialogs: true);
    project.join(inside, stageTexture: stageTexture);
    inks.restore(inside.settings);
  }

  String? document;

  /// The folder holding the document's file.
  String? documentFolder;

  /// Host callbacks: resize, export, and debug Flutter hot reload / restart.
  void Function(int wide, int high)? onSize;
  VoidCallback? onRender;
  Future<void> Function({bool restart})? onReload;

  /// Where the next export is written. Null = default beside the project.
  String? renderTo;

  /// The inks and fonts a new layer is given. Saved with the document but not undo steps.
  late final inks = DrawingInks(engine: () => inside);
  String get ink => inks.ink;
  set ink(String v) => inks.ink = v;
  String get edge => inks.edge;
  set edge(String v) => inks.edge = v;
  String get inkBlend => inks.inkBlend;
  set inkBlend(String v) => inks.inkBlend = v;
  String get titleFont => inks.titleFont;
  set titleFont(String v) => inks.titleFont = v;
  String get bodyFont => inks.bodyFont;
  set bodyFont(String v) => inks.bodyFont = v;
  String get bodyFace => inks.bodyFace;
  String get titleFace => inks.titleFace;

  /// The notice line and its tap action.
  late final notices = Notices(onChanged: () => _tell(WorkspaceAspect.notice));
  String? get notice => notices.notice;
  set notice(String? said) {
    if (_disposed) return;
    notices.notice = said;
    if (said != null && said.trim().isNotEmpty) {
      recordActivity('notice: ${said.trim()}');
    }
  }

  void Function()? get noticeGo => notices.noticeGo;
  set noticeGo(void Function()? go) {
    if (_disposed) return;
    notices.noticeGo = go;
  }

  double? get noticeProgress => notices.progress;
  set noticeProgress(double? f) {
    if (_disposed) return;
    notices.progress = f;
  }

  static T timed<T>(String name, T Function() does) =>
      Timeline.timeSync(name, does);

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _instances.remove(this);
    // Dispose workspace-owned services in reverse registration order before tearing down core notifiers.
    for (final entry in _ownedServices.values.toList().reversed) {
      entry.$2();
    }
    _ownedServices.clear();
    cancelTryOn();
    live.cancel();
    live.dispose();
    activity.dispose();
    project.dispose();
    notices.dispose();
    playhead.dispose();
    requests.dispose();
    for (final n in on.values) {
      n.dispose();
    }
    super.dispose();
  }

  /// Tells the engine which layers' changing values to report.
  void _watch() {
    final m = inside;
    if (m == null) return;
    final sel = selected;
    m.subscribe({
      ?sel,
      ...many,
      for (final l in layers)
        if (l.kind == LayerKind.camera) l.id,
      for (final l in layers)
        if (m.word(l.id, 'kind') == 'behaviour') l.id,
      if (sel != null && m.word(sel, 'kind') == 'behaviour')
        for (final w in m.word(sel, 'members').split(' ')) ?int.tryParse(w),
    });
  }

  /// Selection: layer(s), keyframes and a stretch between two keyframes.
  late final selection = Selection(
    engine: () => inside,
    layers: () => layers,
    composition: composition,
    onChanged: () => _tell(WorkspaceAspect.picked),
    onLayerSelected: () => layout.toolPanelManual = null,
    onStretchSelected: () => layout.front('Ease'),
  );
  int? get selected => selection.selected;
  Layer? get layer => selection.layer;
  Set<int> get many => selection.many;
  bool get manyInOrder => selection.manyInOrder;
  int? get lead => selection.lead;
  Set<SelectedKeyframe> get keys => selection.keys;
  Set<StretchPicked> get stretches => selection.stretches;
  StretchPicked? get stretch => selection.stretch;
  void select(int? id) {
    selection.select(id);
    if (id == null) {
      recordActivity('cleared selection');
    } else {
      final name = layers.where((l) => l.id == id).firstOrNull?.name ?? '#$id';
      recordActivity('selected "$name" (id $id)');
    }
  }

  void pickMany(Iterable<int> ids, {bool inOrder = false, int? lead}) {
    selection.pickMany(ids, inOrder: inOrder, lead: lead);
    final count = selection.many.length;
    if (count > 1) recordActivity('selected $count layers');
  }

  void pickKey(SelectedKeyframe k, {bool add = false}) =>
      selection.pickKey(k, add: add);
  void pickKeys(Iterable<SelectedKeyframe> ks, {SelectedKeyframe? lead}) =>
      selection.pickKeys(ks, lead: lead);
  void clearKeys() => selection.clearKeys();
  void clearStretch() => selection.clearStretch();
  StretchPicked? stretchAt(int layer, String name, int from) =>
      selection.stretchAt(layer, name, from);
  void pickStretch(int layer, String name, int from, {bool add = false}) {
    selection.pickStretch(layer, name, from, add: add);
    recordActivity('picked ease stretch "$name" on layer $layer');
  }

  void pickStretches(Iterable<StretchPicked> items, {StretchPicked? lead}) {
    selection.pickStretches(items, lead: lead);
    if (selection.stretches.isNotEmpty) {
      recordActivity('picked ${selection.stretches.length} ease stretch(es)');
    }
  }

  String? get aim => selection.aim;
  set aim(String? to) => selection.aim = to;

  /// The playhead.
  late final Playhead playhead = Playhead(
    engine: () => inside,
    composition: composition,
    onPlayingChanged: () {
      if (!playhead.playing) {
        final rate = composition.frameRate > 0 ? composition.frameRate : 60;
        final sec = playhead.frame / rate;
        recordActivity('paused at ${sec.toStringAsFixed(2)}s');
      }
      _tell(WorkspaceAspect.playing);
    },
  );
  ValueNotifier<int> get moment => playhead.moment;
  ValueNotifier<double> get previewRateListenable => playhead.previewRate;
  double get previewRate => playhead.rate;
  set previewRate(double v) => playhead.rate = v;
  int get frame => playhead.frame;
  set frame(int f) => playhead.frame = f;
  bool get playing => playhead.playing;
  set playing(bool p) {
    if (p && !playhead.playing) {
      final (wFrom, wTo) = work;
      final rate = composition.frameRate;
      final total = composition.duration;
      final wIn = (wFrom * rate).round().clamp(0, total);
      final wOut = (wTo * rate).round().clamp(0, total);
      final hasWork = wOut > wIn;
      final looping = inside?.looping ?? true;
      if (looping) {
        if (hasWork && (frame >= wOut || frame < wIn)) {
          playhead.frame = wIn;
        } else if (!hasWork && frame >= total) {
          playhead.frame = 0;
        }
      } else if (frame >= total) {
        playhead.frame = hasWork && wOut >= total ? wIn : 0;
      } else if (hasWork && frame == wOut) {
        playhead.frame = wIn;
      }
    }
    playhead.playing = p;
  }

  List<int> get strikes => playhead.strikes;
  set strikes(List<int> frames) => playhead.strikes = frames;
  String timecode([int? f]) => playhead.timecode(f);

  /// Panel layout and per-panel view state.
  late final layout = PanelLayout(
    layers: () => layers,
    onViewChanged: () => _tell(WorkspaceAspect.view),
    onFronted: () => _tell(WorkspaceAspect.fronted),
  );
  Map<String, Object?> get view => layout.view;
  T viewOf<T>(String name, T otherwise) => layout.viewOf(name, otherwise);
  void setView(String name, Object? value) {
    final prev = layout.view[name];
    layout.setView(name, value);
    if (name == 'workspace' && prev != value && value is String) {
      recordActivity('switched to $value workspace');
    }
  }

  bool get hasCamera => layout.hasCamera;
  bool get freeEye => layout.freeEye;
  void setOverview(bool on) => layout.setOverview(on);
  int? get isolatedGroup => layout.isolatedGroup;
  void isolateGroup(int? id) {
    final next = (id != null && id > 0 && layers.any((l) => l.id == id))
        ? id
        : null;
    layout.setIsolatedGroup(next);
    if (next != null && !groupOpen(next)) turnGroup(next);
    final m = inside;
    if (m != null) after(m.later('isolate', layer: next ?? 0));
  }

  List<double> get eye => layout.eye;
  String? get toolPanelManual => layout.toolPanelManual;
  set toolPanelManual(String? name) => layout.toolPanelManual = name;
  List<Pane> get panes => layout.panes;
  set panes(List<Pane> all) => layout.panes = all;
  List<Pane> get tools => layout.tools;
  void openToolPanel(String? name) => layout.openToolPanel(name);
  void openDockTab(Pane pane, {String? onPane}) =>
      layout.openDockTab(pane, onPane: onPane);
  void front(String pane) => layout.front(pane);
  (String, int)? get fronted => layout.fronted;
  int get layoutResetCount => layout.layoutResetCount;
  void resetLayout() => layout.resetLayout();

  /// The last custom tab requested to open via [openDockTab].
  (Pane, String?, int)? get dockOpened => layout.dockOpened;
  Set<String> get openTabs => layout.openTabs;
  void syncOpenTabs(Set<String> ids) => layout.syncOpenTabs(ids);
  String get toolPanel => layout.toolPanel;
  void route(String to) => layout.route(to);

  /// Whether every change the user makes is keyframed. Engine-owned.
  bool get animating => inside?.keyingNow ?? false;
  set animating(bool on) {
    inside?.keying(on);
    if (!on) folds.forgetShut();
    _tell(WorkspaceAspect.animating);
  }

  /// Which timeline rows are expanded.
  late final folds = RowFolds(
    animating: () => animating,
    layers: () => layers,
    onChanged: () => _tell(WorkspaceAspect.animating),
  );
  bool lanesOpen(int id) => folds.lanesOpen(id);
  bool aimsOpen(int id) => folds.aimsOpen(id);
  void twirl(Iterable<int> ids) => folds.twirl(ids);
  bool groupOpen(int id) => folds.groupOpen(id);
  void turnGroup(int id) {
    folds.turnGroup(id);
    if (!folds.groupOpen(id)) {
      // If a folded child layer or its keys/stretches remain selected, promote selection to the parent group.
      final folded = folds.foldedAway;
      final selFolded = selected != null && folded[selected] == id;
      final manyFolded = many.any((m) => folded[m] == id);
      final keysFolded = keys.any((k) => folded[k.layer] == id);
      final stretchFolded = stretches.any((s) => folded[s.layer] == id);
      if (selFolded || manyFolded || keysFolded || stretchFolded) {
        select(id);
      }
    }
  }

  Map<int, int> get foldedAway => folds.foldedAway;

  // Splits an effect list entry into (id, path). Format: "a1b2c3:/…/blur.wgsl" or "a1b2c3:C:/…/blur.wgsl".
  static final _files = RegExp(
    r'(?:[0-9a-f]{6}:)?(?:[A-Za-z]:)?[/\\][^\t\n\r\x0B\x0C]*?\.(?:(?:wgsl|fs|js|mjs|json|am|css|vism|lua|scn2|tra2|mat|vision|onnx|af|plugin|aex)(?=\s|$)|(?:anm2|obj2)[^\s]*)|[^\s]+',
    caseSensitive: false,
  );
  static final _useId = RegExp(r'^[0-9a-f]{6}:(?=.)');

  /// The entries of an effect list, each with its ID where it has one.
  static List<String> fxEntries(String fx) => [
    for (final f in _files.allMatches(fx).map((m) => m[0]!))
      if (f != 'none') f,
  ];

  /// The file an entry names, without its ID (fx_entry_path).
  static String fxFile(String entry) => entry.replaceFirst(_useId, '');

  /// The files of an effect list, in order. The same file put on twice is here twice.
  static List<String> fxFiles(String fx) => [
    for (final e in fxEntries(fx)) fxFile(e),
  ];

  /// Replaces [oldWord] with [newWord] inside a multi-entry slot (`fx`, `script`, `audio_fx`),
  /// preserving sibling entries and any 6-hex instance ID prefix.
  static String replaceSlotEntry(
    String currentSlot,
    String oldWord,
    String newWord,
  ) => [
    for (final e in fxEntries(currentSlot))
      fxFile(e) == oldWord
          ? '${e.substring(0, e.length - oldWord.length)}$newWord'
          : e,
  ].join(' ');

  // Whether an effect is being previewed on the selected layer while hovering its tile.
  // Not part of the document; ends when the pointer leaves or before any apply.
  bool trying = false;

  /// Optional Stage hook called by `play.continue` when Space is pressed while paused:
  /// returns true if Stage claimed Space (mid-drag swallow or hover hold-to-pan).
  bool Function()? onStageSpaceHold;
}

/// Default font for new text layers (platform-universal).
final defaultTextFont = DrawingInks.defaultTextFont;

/// Applies the chosen inks to the layer just added (layer -1), wherever it was added from, including the Fonts and Create shelves.
/// A text or a flat shape takes all the inks, because the preview draws only those. A line takes its colour only.
void applyChosenInks(WorkspaceController ws, String kind, String shape) =>
    ws.inks.applyToNewLayer(kind, shape);
