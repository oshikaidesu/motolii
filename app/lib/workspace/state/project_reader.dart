// Reads the engine's document for the window: layers, marks, guides, tempo.
import 'dart:developer' show Timeline, TimelineTask;
import 'dart:math' as math;
import 'dart:ui' show Color, Size;

import 'package:flutter/foundation.dart'
    show ValueNotifier, VoidCallback, listEquals, mapEquals, setEquals;

import 'package:motolii/bridge/motolii.dart';
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/bridge/motolii_moment.dart';
import 'package:motolii/bridge/motolii_questions.dart';
import 'package:motolii/bridge/motolii_shelves.dart';
import 'package:motolii/bridge/motolii_watch.dart';
import 'package:motolii/inspector/signal_pipes.dart' show formatModLaneLabel;
import 'package:motolii/skin/hex_color.dart';
import 'package:motolii/storage/project/window_settings.dart' show WindowFile;
import 'package:motolii/workspace/state/ease/ease_curves.dart';
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/layers/keyframe_moves.dart'
    show frameRateOf;
import 'package:motolii/workspace/state/playhead.dart';
import 'package:motolii/workspace/state/timeline/timeline_grid.dart'
    show BeatDivision, Beats, SnapKind, SnapTarget;

/// The composition's frame rate, length and size.
/// Starts from saved Project Defaults and updates from the document when opened.
class CompositionSettings {
  static const int defaultFrameRate = 30;
  static const int defaultDuration = 240;
  static const Size defaultSize = Size(1920, 1080);

  CompositionSettings() {
    reset();
  }

  late int frameRate;
  late int duration;
  late Size size;

  /// Restores frame rate, duration, and size to saved Project Defaults.
  void reset() {
    frameRate =
        int.tryParse(WindowFile.get('DefaultFrameRate') ?? '') ??
        defaultFrameRate;
    duration =
        int.tryParse(WindowFile.get('DefaultDuration') ?? '') ??
        defaultDuration;
    size = Size(
      double.tryParse(WindowFile.get('DefaultWidth') ?? '') ??
          defaultSize.width,
      double.tryParse(WindowFile.get('DefaultHeight') ?? '') ??
          defaultSize.height,
    );
  }
}

typedef _Listed = ({
  List<(double, String)> marks,
  (double, double) work,
  Map<double, int> markColors,
  double bpm,
  int duration,
  int frameRate,
  int labels,
});

class ProjectReader {
  ProjectReader({
    required this._composition,
    required this._playhead,
    required this._onLayersRead,
    required this._onChanged,
    required this._onStructure,
    required this._onListed,
    required this._onStageTextureChanged,
    this._onRuntimeError,
  });

  final CompositionSettings _composition;
  final Playhead _playhead;
  final VoidCallback _onLayersRead,
      _onChanged,
      _onStructure,
      _onListed,
      _onStageTextureChanged;
  final void Function(String message)? _onRuntimeError;
  int _seenRuntimeErrorSeq = 0;

  int get _frameRate => _composition.frameRate;

  /// Whether layer [t] is a sound-only video layer (audio file or extracted sound track).
  static bool isSound(Motolii m, int t) {
    if (m.word(t, 'kind') != 'video') return false;
    if (m.kindOf(m.word(t, 'file')) == 'sound') return true;
    return (m.value(t, 'visible', 0) ?? 1) < .5 &&
        m.word(t, 'name').endsWith(' (sound)');
  }

  final layers = <Layer>[];
  final _labelColors = <int, int>{};

  /// Chosen label colour index (0..15) per layer id for this project instance.
  Map<int, int> get labelColors => Map.unmodifiable(_labelColors);

  bool _setLabelColor(int id, int? colorIndex) {
    if (_labelColors[id] == colorIndex) return false;
    if (colorIndex == null) {
      _labelColors.remove(id);
    } else {
      _labelColors[id] = colorIndex;
    }
    return true;
  }

  bool _replaceLabelColors(Map<int, int> colors) {
    if (mapEquals(colors, _labelColors)) return false;
    _labelColors
      ..clear()
      ..addAll(colors);
    return true;
  }

  Motolii? _inside;

  Motolii? get inside => _inside;

  /// Clears the open engine reference and cached document state before closing it so no widget reads stale/freed buffers.
  void detach() {
    _inside?.listener = null;
    _inside = null;
    _afters = 0;
    stageTexture = null;
    layers.clear();
    _lastSnap.clear();
    _place.clear();
    _byId.clear();
    _holding = const {};
    _listed = null;
    lastChange = null;
    _labelColors.clear();
    _seenRuntimeErrorSeq = 0;
    rev++;
    if (!_gone) kept.value = const [];
  }

  void join(Motolii inside, {int? stageTexture}) {
    detach();
    _inside = inside;
    this.stageTexture = stageTexture;
    inside.shaping; // Read once at opening: it decides how cards are built.
    inside.listener = ({required document, required moment, required cache}) {
      // The engine has a new snapshot, see docs/app/BRIDGE.md.
      if (_gone || !identical(_inside, inside)) return;
      if (cache) kept.value = inside.cache;
      if (document) reread();
      if (moment) seen.value++;
    };
    _composition.frameRate = _frameRateOf(inside);
    _composition.size = Size(
      inside.size.$1.toDouble(),
      inside.size.$2.toDouble(),
    );
    _playhead.moment.value = (inside.now * _frameRate).round();
    reread();
  }

  VoidCallback? refit;

  int rev = 0;

  /// Like [rev] but without drags. Structure-dependent panels rebuild on this.
  int reads = 0;

  // Every layer has a finite positive duration (opentime::TimeRange SSOT);
  // never couple layer ends to _composition.duration (auto-end).
  int _outF(int from, double lasts) =>
      math.max(from + 1, from + (lasts * _frameRate).round());

  bool _gone = false;

  final seen = ValueNotifier<int>(0);

  /// Frame ranges cached on disk for playback.
  final kept = ValueNotifier<List<(int, int)>>(const []);

  void dispose() {
    _gone = true;
    _inside?.listener = null;
    _inside = null;
    _labelColors.clear();
    seen.dispose();
    kept.dispose();
  }

  /// Notifies panels after a visual change that is not an undo step (e.g. a drag).
  void shown() {
    lastChange = null; // This is not an undo step, so what changed is unknown.
    rev++;
    _onListed();
    _onChanged();
  }

  double get bpm => _inside?.value(0, 'bpm', _inside?.now ?? 0) ?? 0;

  BeatDivision _beatDivision = BeatDivision.quarter;
  BeatDivision get beatDivision => _beatDivision;
  void setBeatDivision(BeatDivision div) {
    if (_beatDivision == div) return;
    _beatDivision = div;
    rev++;
    _onListed();
    _onChanged();
  }

  Beats? get beats => bpm > 0
      ? Beats(
          (_inside?.value(0, 'bpm_from', 0) ?? 0) * _frameRate,
          60 / bpm * _frameRate,
          subdivision: _beatDivision.divisor,
        )
      : null;

  static int _frameRateOf(Motolii m) => frameRateOf(m, null);

  // Kept between reads: each layer's snapshot as it was read, where each layer is in [layers], and the layers
  // that are parents.
  final _lastSnap = <int, Map<String, dynamic>>{};
  final _place = <int, int>{};
  Set<int> _holding = const {};
  // Counts the reads that changed a layer's label colour.
  int _labels = 0;

  static int? _labelOf(Motolii m, int t) =>
      switch (m.words(t, 'label').indexOf(m.word(t, 'label'))) {
        > 0 && final i => i - 1,
        _ => null,
      };

  void reread() => Timeline.timeSync('ws reread', _reread);
  void _reread() {
    final m = _inside;
    if (m == null) return;
    // Size changed: the host reopens the document.
    if (!m.fits && refit != null) return refit!();
    lastChange = m.changes();
    final errSeq = m.runtimeErrorSeq;
    if (errSeq > _seenRuntimeErrorSeq) {
      _seenRuntimeErrorSeq = errSeq;
      final errMsg = m.runtimeError;
      if (errMsg.isNotEmpty) _onRuntimeError?.call(errMsg);
    }
    var frameRateChanged = false;
    if (_frameRateOf(m) != _frameRate) {
      frameRateChanged = true;
      // Keep the playhead at the same time.
      final at = _playhead.moment.value / _frameRate;
      _composition.frameRate = _frameRateOf(m);
      _playhead.moment.value = (at * _frameRate).round();
    }
    rev++;
    reads++;
    final wasListed = _listed;
    _composition.duration = Timeline.timeSync(
      'MARK seconds',
      () => (m.seconds * _frameRate).round().clamp(1, 1 << 20),
    );
    final tl = TimelineTask()..start('MARK layers');
    final timesKept = !frameRateChanged;
    // With the list of layers and their parents as they were, only the layers that came are made again: a read
    // costs what changed, not how many layers there are.
    final same =
        wasListed != null &&
            timesKept &&
            !m.layerListTaken &&
            m.layersTaken.every(
              (t) =>
                  t == 0 ||
                  _place[t] != null &&
                      layers[_place[t]!].parent == _parentOf(m, t),
            )
        ? _rereadTaken(m)
        : _rereadAll(m, timesKept);
    m.layersTaken.clear();
    m.layerListTaken = false;
    _listed = (
      marks: m.marks,
      work: m.work,
      markColors: m.markColors,
      bpm: bpm,
      duration: _composition.duration,
      frameRate: _frameRate,
      labels: _labels,
    );
    _onLayersRead();
    tl.finish();
    if (!same || !_sameListed(wasListed, _listed)) _onListed();
    if (m.structureTaken) {
      m.structureTaken = false;
      _onStructure();
    }
    _onChanged();
  }

  // Makes again the layers that came. Whether each is as it was.
  bool _rereadTaken(Motolii m) {
    var same = true;
    for (final t in m.layersTaken) {
      if (t == 0) continue;
      final i = _place[t]!, l = _layerOf(m, t);
      same &= layers[i].same(l);
      layers[i] = l;
      _byId[t] = l;
      final label = _labelOf(m, t);
      if (_setLabelColor(t, label)) {
        _labels++;
      }
    }
    return same;
  }

  // Makes the list again, each layer whose snapshot is the one last read kept. Whether the list is as it was.
  bool _rereadAll(Motolii m, bool timesKept) {
    final was = List.of(layers);
    final labels = <int, int>{for (final t in m.layers) t: ?_labelOf(m, t)};
    if (_replaceLabelColors(labels)) {
      _labels++;
    }
    final holding = {for (final t in m.layers) m.parentOf(t)};
    final canReuse = timesKept && setEquals(holding, _holding);
    _holding = holding;
    final wasById = canReuse
        ? <int, Layer>{for (final l in was) l.id: l}
        : const <int, Layer>{};
    layers
      ..clear()
      ..addAll([
        for (final t
            in m
                .layers
                .reversed) // The topmost layer comes first, as in the sample.
          if (identical(m.layerSnapshot(t), _lastSnap[t]) &&
              wasById.containsKey(t))
            wasById[t]!
          else
            _layerOf(m, t),
      ]);
    _place
      ..clear()
      ..addAll({for (final (i, l) in layers.indexed) l.id: i});
    _byId.clear();
    _lastSnap.removeWhere((t, _) => !_place.containsKey(t));
    return was.length == layers.length &&
        [for (var i = 0; i < was.length; i++) was[i].same(layers[i])]
            .every((same) => same);
  }

  static int? _parentOf(Motolii m, int t) => switch (m.parentOf(t)) {
    > 0 && final p => p,
    _ => null,
  };

  Layer _layerOf(Motolii m, int t) {
    _lastSnap[t] = m.layerSnapshot(t);
    final kind = m.word(t, 'kind'),
        from = ((m.value(t, 'start', 0) ?? 0) * _frameRate).round(),
        lasts = m.lasts(t);
    final keys = <int>{
      for (final s in m.layerKeyTimes(t)) (s * _frameRate).round(),
    }.toList()..sort();
    final groupLinks = m.groupLinks(t);
    final groupEach = m.isGroupEach(t);
    final resolvedKind = switch (kind) {
      'text' => LayerKind.text,
      'camera' => LayerKind.camera,
      'environment' => LayerKind.environment,
      'solid' => LayerKind.solid,
      'light' => LayerKind.light,
      'video' when isSound(m, t) => LayerKind.audio,
      'video' => LayerKind.video,
      'image' => LayerKind.image,
      'shape'
          when m.word(t, 'shape') == 'null' &&
              (_holding.contains(t) || groupEach || groupLinks.isNotEmpty) =>
        LayerKind.group,
      _ => LayerKind.shape,
    };
    return Layer(
      t,
      m.word(t, 'name'),
      resolvedKind,
      from,
      _outF(from, lasts),
      keys,
      parent: _parentOf(m, t),
      label: _labelOf(m, t),
      lined:
          (kind == 'image' || kind == 'solid') &&
          m.values(t).any((n) => n.startsWith('js_line_')),
      hidden: (m.value(t, 'visible', 0) ?? 1) < .5,
      muted:
          resolvedKind == LayerKind.audio &&
          (m.value(t, 'volume', m.now) ?? 1) < 0.001,
      solo: (m.value(t, 'solo', 0) ?? 0) > .5,
      locked: (m.value(t, 'lock', 0) ?? 0) > .5,
      clipped: (m.value(t, 'clip', 0) ?? 0) > .5,
      stretches: [
        for (final (a, b, way) in m.layerStretches(t))
          (
            from: (a * _frameRate).round(),
            to: (b * _frameRate).round(),
            way: way,
            shape: easeCurve(way, m),
          ),
      ],
      form: _formOf(m, t),
      links: _linksOf(m, t, groupLinks),
      groupLinks: groupLinks,
      groupEach: groupEach,
      lanes: _lanesOf(m, t),
      retimed: _retimedMarksOf(m, t),
      media: switch (kind) {
        'video' => (
          file: m.whole(m.word(t, 'file')),
          begin: m.value(t, 'begin', 0) ?? 0,
          speed: m.value(t, 'speed', m.now) ?? 1,
          still: false,
        ),
        'image' => (
          file: m.whole(m.word(t, 'file')),
          begin: 0.0,
          speed: 1.0,
          still: true,
        ),
        _ => null,
      },
    );
  }

  _Listed? _listed;
  static bool _sameListed(_Listed? a, _Listed? b) =>
      a != null &&
      b != null &&
      listEquals(a.marks, b.marks) &&
      a.work == b.work &&
      mapEquals(a.markColors, b.markColors) &&
      a.bpm == b.bpm &&
      a.duration == b.duration &&
      a.frameRate == b.frameRate &&
      a.labels == b.labels;

  static ({String shape, Color? colour, bool outline})? _formOf(
    Motolii m,
    int t,
  ) {
    if (m.word(t, 'kind') != 'shape') return null;
    final outline = m.word(t, 'fill') == 'none';
    final raw = m.word(t, outline ? 'stroke' : 'fill');
    return (
      shape: m.word(t, 'shape'),
      colour: colorOfHex(raw.split(' ').first.split('@').first),
      outline: outline,
    );
  }

  static List<(String, int)> _linksOf(Motolii m, int t, List<int> groupLinks) =>
      [
        for (final n in m.values(t))
          if (m.shown(n) case final s? when s.look == 'thing')
            if (m.keyTimes(t, n).isEmpty)
              if ((m.value(t, n, 0) ?? 0).round() case final o when m.has(o))
                (s.label, o),
        for (final o in groupLinks)
          if (o > 0 && o != t && m.has(o)) ('Linked', o),
      ];

  // Properties with keyframes (and a sketch's lines), in the layer's own order.
  static List<Lane> _lanesOf(Motolii m, int t) {
    final moving = m.moving(t).toSet();
    final names = [
      for (final n in m.values(t))
        if (n.startsWith('js_line_') ||
            moving.contains(n) && m.keyTimes(t, n).isNotEmpty)
          n,
    ];
    if (names.isEmpty) return const [];
    final cards = m.cards(t);
    return [
      for (final n in names)
        () {
          final at = m.keyTimes(t, n),
              vs = m.keyValues(t, n),
              k = math.min(at.length, vs.length);
          return Lane(
            name: n,
            label: m.shown(n)?.label ?? formatModLaneLabel(n),
            card: [
              for (final (title, held) in cards)
                if (held.contains(n)) title,
            ].firstOrNull,
            at: at.take(k).toList(),
            values: vs.take(k).toList(),
            curves: [
              for (var i = 0; i + 1 < k; i++)
                switch (m.easingOf(t, n, at[i])) {
                  '' => const [0.0, 1.0],
                  final way => easeCurve(way, m),
                },
            ],
          );
        }(),
    ];
  }

  int? _stageTexture;

  int? get stageTexture => _stageTexture;
  set stageTexture(int? id) {
    if (id == _stageTexture) return;
    _stageTexture = id;
    _onStageTextureChanged();
  }

  /// Active shelf effects on layer [id].
  List<String> fxOf(int? id) {
    final m = _inside, t = id;
    if (m == null || t == null) return const [];
    final shown = {for (final (title, _) in m.cards(t)) title};
    return [
      for (final (name, _) in m.layerEffects)
        if (shown.contains(name)) name,
    ];
  }

  (double, double) get work =>
      _inside?.work ?? (0.0, _composition.duration / _frameRate);

  List<(double, String)> get marks => _inside?.marks ?? const [];

  /// Frames that J and K jump to.
  Set<int> stops({Set<int> skip = const {}}) => {
    for (final (at, _) in marks) (at * _frameRate).round(),
    for (final l in layers)
      if (!skip.contains(l.id)) ...[l.inF, l.outF, ...l.keys],
    ..._playhead.strikes,
  };

  /// Snap targets for drags.
  List<SnapTarget> snapTargets({Set<int> skip = const {}}) => [
    SnapTarget(_playhead.moment.value, SnapKind.playhead),
    for (final (at, _) in marks)
      SnapTarget((at * _frameRate).round(), SnapKind.marker),
    for (final l in layers)
      if (!skip.contains(l.id)) ...[
        SnapTarget(l.inF, SnapKind.layerIn),
        SnapTarget(l.outF, SnapKind.layerOut),
        for (final k in l.keys) SnapTarget(k, SnapKind.keyframe),
      ],
    for (final s in _playhead.strikes) SnapTarget(s, SnapKind.beat),
    if (_inside != null) ...[
      SnapTarget((_inside!.work.$1 * _frameRate).round(), SnapKind.workArea),
      SnapTarget((_inside!.work.$2 * _frameRate).round(), SnapKind.workArea),
    ],
  ];

  Map<double, int> get markColors => _inside?.markColors ?? const {};

  List<(String, double)> get guides => _inside?.guides ?? const [];

  final _byId = <int, Layer>{};

  /// Each layer by its id. A read keeps it; it is made here only for a list filled without one.
  Map<int, Layer> get byId {
    if (_byId.length != layers.length) {
      _byId
        ..clear()
        ..addAll({for (final l in layers) l.id: l});
    }
    return _byId;
  }

  /// All descendant layer ids of a group, however deep.
  List<int> under(int id) {
    final of = byId;
    if (of[id]?.kind != LayerKind.group) return const [];
    return [
      for (final l in layers)
        if (l.ancestors(of).any((p) => p.id == id)) l.id,
    ];
  }

  /// Nesting depth (indent level) of layer [l].
  int depth(Layer l) =>
      l.ancestors(byId).where((p) => p.kind == LayerKind.group).length;

  /// Element intro/outro retiming marks in timeline frames, matching C++
  /// `doc_element_clock` (`outro_start = layer_end - (scene_end - outro)`).
  List<int> _retimedMarksOf(Motolii m, int t) {
    final origin = m.value(t, 'start', 0) ?? 0.0;
    final retimeIn = m.value(t, 'retime_in', 0) ?? 0.0;
    final retimeOut = m.value(t, 'retime_out', 0) ?? 0.0;
    if (retimeIn <= 0.0 && retimeOut <= 0.0) return const [];
    final sceneEnd = m.value(t, 'element_length', 0) ?? 0.0;
    final lasts = m.value(t, 'duration', 0) ?? 0.0;
    final layerEnd = lasts > 0.0 ? lasts : sceneEnd;
    final marks = <int>[];
    if (sceneEnd > 0.0) {
      final intro = retimeIn.clamp(0.0, sceneEnd).toDouble();
      if (retimeIn > 0.0) marks.add(((origin + intro) * _frameRate).round());
      if (retimeOut > 0.0) {
        final outro = retimeOut.clamp(intro, sceneEnd).toDouble();
        final outroStart = layerEnd - (sceneEnd - outro);
        marks.add(((origin + outroStart) * _frameRate).round());
      }
    } else {
      if (retimeIn > 0.0) marks.add(((origin + retimeIn) * _frameRate).round());
      if (retimeOut > 0.0) {
        marks.add(((origin + retimeOut) * _frameRate).round());
      }
    }
    return marks;
  }

  /// What the undo steps changed (null after a drag). Panels use this to skip rebuilds.
  ({bool layers, Set<(int, String)> values})? lastChange;

  int _afters = 0;

  bool get waiting => _afters > 0;

  /// Awaits the engine's answer to [ticket]. [got] receives the answer (e.g. new layer id).
  void after(
    int ticket, [
    void Function(bool done, String why)? then,
    void Function(int answer)? got,
  ]) {
    final m = _inside;
    if (m == null) {
      then?.call(false, 'closed');
      return;
    }
    _afters++;
    m.answered(ticket).then((r) {
      if (_gone) {
        _afters = math.max(0, _afters - 1);
        then?.call(false, 'closed');
        return;
      }
      if (!identical(_inside, m)) {
        // detach() already zeroed _afters for the previous engine; do not decrement the new engine's count.
        then?.call(false, 'detached');
        return;
      }
      final (a, why) = r;
      try {
        then?.call(a >= 1, why);
        if (a >= 1) got?.call(a);
      } finally {
        _afters = math.max(0, _afters - 1);
      }
    });
  }
}
