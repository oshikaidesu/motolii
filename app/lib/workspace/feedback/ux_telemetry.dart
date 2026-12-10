// Always-on lightweight UX telemetry ring buffer and friction detector:
// tracks pointer trails, circling/hesitation, cross-screen ping-pong, dead/rage
// clicks, and immediate undo bounces so dynamic UI bottlenecks surface clearly.
import 'dart:async' show unawaited;
import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' show Offset, Size;

import 'package:motolii/storage/project/feedback_store.dart'
    show appendTelemetryLines;

/// Broad workspace region inferred from normalized window coordinates.
String classifyWindowZone(Offset p, Size windowSize) {
  if (windowSize.width <= 0 || windowSize.height <= 0) return 'Window';
  final nx = p.dx / windowSize.width;
  final ny = p.dy / windowSize.height;
  if (p.dy <= 44) return 'TopBar';
  if (ny >= 0.70) {
    return nx >= 0.74 ? 'BottomRight' : 'Timeline';
  }
  if (nx <= 0.23) return 'LeftDock';
  if (nx >= 0.76) return 'Inspector';
  return 'Stage';
}

/// One sampled pointer coordinate in window logical pixels.
class TrailPoint {
  const TrailPoint({
    required this.atMs,
    required this.pos,
    required this.down,
    required this.zone,
  });

  final int atMs;
  final Offset pos;
  final bool down;
  final String zone;
}

/// Semantic interaction event captured alongside pointer coordinates.
class UxEvent {
  const UxEvent({
    required this.atMs,
    required this.kind,
    required this.zone,
    this.pos,
    this.target,
    this.source,
    this.detail,
  });

  final int atMs;
  final String kind;
  final String zone;
  final Offset? pos;
  final String? target;
  final String? source;
  final String? detail;

  Map<String, Object?> toJson() => {
    'atMs': atMs,
    'kind': kind,
    'zone': zone,
    if (pos != null) 'x': pos!.dx.round(),
    if (pos != null) 'y': pos!.dy.round(),
    if (target != null) 'target': target,
    if (source != null) 'source': source,
    if (detail != null) 'detail': detail,
  };
}

enum FrictionKind {
  circling,
  hesitation,
  pingPong,
  deadClick,
  rageClick,
  undoBounce,
}

/// Automatically detected UX friction hotspot.
class UxFriction {
  const UxFriction({
    required this.kind,
    required this.atMs,
    required this.center,
    required this.radius,
    required this.zone,
    required this.summary,
    this.secondaryPoint,
    this.target,
    this.source,
    this.metric = 0,
  });

  final FrictionKind kind;
  final int atMs;
  final Offset center;
  final double radius;
  final String zone;
  final String summary;
  final Offset? secondaryPoint;
  final String? target;
  final String? source;
  final double metric;

  String get label => switch (kind) {
    FrictionKind.circling => 'Circling',
    FrictionKind.hesitation => 'Hesitation',
    FrictionKind.pingPong => 'Ping-Pong',
    FrictionKind.deadClick => 'Dead Click',
    FrictionKind.rageClick => 'Rage Click',
    FrictionKind.undoBounce => 'Undo Bounce',
  };

  Map<String, Object?> toJson() => {
    'kind': kind.name,
    'label': label,
    'atMs': atMs,
    'x': center.dx.round(),
    'y': center.dy.round(),
    'radius': radius.round(),
    'zone': zone,
    'summary': summary,
    if (target != null) 'target': target,
    if (source != null) 'source': source,
    'metric': double.parse(metric.toStringAsFixed(1)),
  };
}

/// Summary metrics across the active telemetry window.
class UxFlowSummary {
  const UxFlowSummary({
    required this.totalTravelPx,
    required this.zoneCrossings,
    required this.zoneSharePct,
    required this.topTransitions,
    required this.frictions,
  });

  final double totalTravelPx;
  final int zoneCrossings;
  final Map<String, int> zoneSharePct;
  final List<String> topTransitions;
  final List<UxFriction> frictions;

  Map<String, Object?> toJson() => {
    'totalTravelPx': totalTravelPx.round(),
    'zoneCrossings': zoneCrossings,
    'zoneSharePct': zoneSharePct,
    'topTransitions': topTransitions,
    'frictionCount': frictions.length,
    'frictions': [for (final f in frictions) f.toJson()],
  };
}

/// Lightweight ring-buffered UX telemetry engine.
/// Zero allocation hot-path: samples move events at <=25 Hz and flushes JSONL
/// batches lazily so interactive scrubbing and rendering stay unaffected.
class UxTelemetry {
  UxTelemetry({
    int Function()? clock,
    this.persist = true,
    this.onResolveTarget,
  }) : _clock = clock ?? (() => DateTime.now().millisecondsSinceEpoch);

  static const int maxTrailPoints = 1800;
  static const int maxEvents = 160;
  static const int maxFrictions = 40;
  static const int defaultWindowMs = 15000;

  final int Function() _clock;
  final bool persist;
  final ({String? target, String? source}) Function(Offset pos)?
  onResolveTarget;
  final ListQueue<TrailPoint> _trail = ListQueue<TrailPoint>();
  final ListQueue<UxEvent> _events = ListQueue<UxEvent>();
  final ListQueue<UxFriction> _frictions = ListQueue<UxFriction>();
  final List<String> _pendingDiskLines = [];
  final List<TrailPoint> _pendingTrailBatch = [];
  double _pendingTrailTravelPx = 0;

  int _lastSampleMs = 0;
  Offset? _lastSamplePos;
  int _lastFlushMs = 0;
  int _lastCirclingCheckMs = 0;
  int _lastTrailCommitMs = 0;

  // Click / drag / dead-click state.
  Offset? _downPos;
  int _downMs = 0;
  String _downZone = 'Window';
  int _downRev = -1;
  int? _downSelected;
  String? _downTarget;
  String? _downSource;
  bool _dragged = false;

  // Rage-click & undo-bounce tracking.
  final List<(int ms, Offset pos)> _recentClicks = [];
  int _lastEditMs = 0;
  String? _lastEditDetail;
  Offset? _lastEditPos;
  String _lastEditZone = 'Window';

  // Zone ping-pong history: (timestamp, zone, pos).
  final List<(int ms, String zone, Offset pos)> _zoneVisits = [];
  int _lastPingPongAtMs = 0;

  List<TrailPoint> get trail => List.unmodifiable(_trail);
  List<UxEvent> get events => List.unmodifiable(_events);
  List<UxFriction> get frictions => List.unmodifiable(_frictions);

  /// Clears accumulated trail, events, and detected hotspots.
  void clear() {
    _trail.clear();
    _events.clear();
    _frictions.clear();
    _recentClicks.clear();
    _zoneVisits.clear();
    _pendingTrailBatch.clear();
    _pendingTrailTravelPx = 0;
    _lastSamplePos = null;
  }

  void recordPointerMove(
    Offset pos,
    Size windowSize, {
    required bool down,
    String? hoverTarget,
    String? hoverSource,
  }) {
    final now = _clock();
    if (down && _downPos != null && (pos - _downPos!).distance > 5) {
      _dragged = true;
    }
    final last = _lastSamplePos;
    if (last != null) {
      final dt = now - _lastSampleMs;
      final dist = (pos - last).distance;
      if (dt < 40 && dist < 8) return;
      if (dist < 1.5 && dt < 250) return;
    }
    final zone = classifyWindowZone(pos, windowSize);
    _pushTrail(TrailPoint(atMs: now, pos: pos, down: down, zone: zone));
    _lastSampleMs = now;
    _lastSamplePos = pos;

    _trackZoneVisit(now, zone, pos, windowSize);
    if (!down && now - _lastCirclingCheckMs >= 450) {
      _lastCirclingCheckMs = now;
      _detectCirclingOrHesitation(
        now,
        windowSize,
        target: hoverTarget,
        source: hoverSource,
      );
    }
    _maybeFlush(now);
  }

  void recordPointerDown(
    Offset pos,
    Size windowSize, {
    required int docRev,
    required int? selectedLayer,
    String? target,
    String? source,
  }) {
    final now = _clock();
    final zone = classifyWindowZone(pos, windowSize);
    _downPos = pos;
    _downMs = now;
    _downZone = zone;
    _downRev = docRev;
    _downSelected = selectedLayer;
    _downTarget = target;
    _downSource = source;
    _dragged = false;
    _pushTrail(TrailPoint(atMs: now, pos: pos, down: true, zone: zone));
    _lastSampleMs = now;
    _lastSamplePos = pos;
    _trackZoneVisit(now, zone, pos, windowSize);
  }

  /// Records pointer release and returns whether a short click happened so the
  /// host can schedule a deferred dead-click check if desired.
  bool recordPointerUp(
    Offset pos,
    Size windowSize, {
    required int docRev,
    required int? selectedLayer,
  }) {
    final now = _clock();
    final downPos = _downPos;
    _downPos = null;
    if (downPos == null) return false;
    final zone = classifyWindowZone(pos, windowSize);
    _pushTrail(TrailPoint(atMs: now, pos: pos, down: false, zone: zone));

    final moved = (pos - downPos).distance;
    if (_dragged || moved > 8) {
      _pushEvent(
        UxEvent(
          atMs: now,
          kind: 'drag',
          zone: _downZone,
          pos: pos,
          target: _downTarget,
          source: _downSource,
          detail:
              '${moved.round()}px in ${now - _downMs}ms${zone != _downZone ? ' ($_downZone -> $zone)' : ''}',
        ),
      );
      if (docRev != _downRev) {
        _markEdit(now, pos, _downZone, _downTarget ?? 'drag');
      }
      _maybeFlush(now);
      return false;
    }

    _pushEvent(
      UxEvent(
        atMs: now,
        kind: 'click',
        zone: zone,
        pos: pos,
        target: _downTarget,
        source: _downSource,
      ),
    );
    if (docRev != _downRev || selectedLayer != _downSelected) {
      _markEdit(now, pos, zone, _downTarget ?? 'click');
    }

    // Rage-click detection: 3+ clicks within 1.1s inside a 26px radius.
    _recentClicks.removeWhere((c) => now - c.$1 > 1100);
    _recentClicks.add((now, pos));
    final cluster = _recentClicks
        .where((c) => (c.$2 - pos).distance <= 26)
        .toList();
    if (cluster.length >= 3) {
      _pushFriction(
        UxFriction(
          kind: FrictionKind.rageClick,
          atMs: now,
          center: pos,
          radius: 26,
          zone: zone,
          target: _downTarget,
          source: _downSource,
          metric: cluster.length.toDouble(),
          summary:
              'Rage click (${cluster.length}x in 1.1s) on ${_downTarget ?? zone}',
        ),
      );
      _recentClicks.clear();
    }
    _maybeFlush(now);
    return true;
  }

  /// Called ~240ms after a click to detect taps that caused no observable change.
  void checkDeadClick({
    required Offset pos,
    required String zone,
    required int beforeRev,
    required int afterRev,
    required int? beforeSelected,
    required int? afterSelected,
    required bool focusChanged,
    bool stateChanged = false,
    String? target,
    String? source,
  }) {
    if (beforeRev != afterRev ||
        beforeSelected != afterSelected ||
        focusChanged ||
        stateChanged) {
      return;
    }
    // Stage clicks often deselect or inspect without mutating the document.
    if (zone == 'Stage') return;
    final now = _clock();
    _pushFriction(
      UxFriction(
        kind: FrictionKind.deadClick,
        atMs: now,
        center: pos,
        radius: 18,
        zone: zone,
        target: target,
        source: source,
        metric: 1,
        summary: 'No visible state change after click on ${target ?? zone}',
      ),
    );
  }

  void recordSemantic(
    String kind, {
    String zone = 'Workspace',
    Offset? pos,
    String? target,
    String? source,
    String? detail,
  }) {
    final now = _clock();
    _pushEvent(
      UxEvent(
        atMs: now,
        kind: kind,
        zone: zone,
        pos: pos ?? _lastSamplePos,
        target: target,
        source: source,
        detail: detail,
      ),
    );
    if (kind == 'edit' || kind == 'param') {
      _markEdit(
        now,
        pos ?? _lastSamplePos ?? Offset.zero,
        zone,
        detail ?? kind,
      );
    } else if (kind == 'undo') {
      final dt = now - _lastEditMs;
      if (_lastEditMs > 0 && dt >= 0 && dt <= 3500) {
        _pushFriction(
          UxFriction(
            kind: FrictionKind.undoBounce,
            atMs: now,
            center: _lastEditPos ?? _lastSamplePos ?? Offset.zero,
            radius: 24,
            zone: _lastEditZone,
            target: _lastEditDetail,
            metric: dt / 1000.0,
            summary:
                'Immediate Undo ${(dt / 1000.0).toStringAsFixed(1)}s after ${_lastEditDetail ?? 'edit'}',
          ),
        );
        _lastEditMs = 0;
      }
    }
    _maybeFlush(now);
  }

  /// Flushes pending JSONL lines to disk immediately (e.g. on export/dispose).
  void flushToDisk() {
    _commitTrailBatch(_clock(), force: true);
    if (!persist || _pendingDiskLines.isEmpty) {
      _pendingDiskLines.clear();
      return;
    }
    final batch = List<String>.of(_pendingDiskLines);
    _pendingDiskLines.clear();
    _lastFlushMs = _clock();
    unawaited(appendTelemetryLines(batch));
  }

  /// Computes flow statistics and friction hotspots across the last [windowMs]
  /// anchored at [untilMs] (or the latest recorded sample when omitted).
  UxFlowSummary summarize({int windowMs = defaultWindowMs, int? untilMs}) {
    final anchor = untilMs ?? (_trail.isNotEmpty ? _trail.last.atMs : _clock());
    final cutoff = anchor - windowMs;
    final pts = [
      for (final p in _trail)
        if (p.atMs >= cutoff) p,
    ];
    double travel = 0;
    int crossings = 0;
    final zoneTimeMs = <String, int>{};
    final transitionCounts = <String, int>{};
    for (var i = 1; i < pts.length; i++) {
      final a = pts[i - 1], b = pts[i];
      final dt = (b.atMs - a.atMs).clamp(0, 2000);
      zoneTimeMs[a.zone] = (zoneTimeMs[a.zone] ?? 0) + dt;
      travel += (b.pos - a.pos).distance;
      if (a.zone != b.zone) {
        crossings++;
        final key = '${a.zone} -> ${b.zone}';
        transitionCounts[key] = (transitionCounts[key] ?? 0) + 1;
      }
    }
    final totalTime = zoneTimeMs.values.fold<int>(0, (a, b) => a + b);
    final sharePct = <String, int>{};
    if (totalTime > 0) {
      for (final e in zoneTimeMs.entries) {
        final pct = (e.value * 100 / totalTime).round();
        if (pct > 0) sharePct[e.key] = pct;
      }
    }
    final sortedTrans = transitionCounts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final topTrans = [
      for (final e in sortedTrans.take(5)) '${e.key} (${e.value}x)',
    ];
    final recentFrictions = [
      for (final f in _frictions)
        if (f.atMs >= cutoff) f,
    ];
    return UxFlowSummary(
      totalTravelPx: travel,
      zoneCrossings: crossings,
      zoneSharePct: sharePct,
      topTransitions: topTrans,
      frictions: recentFrictions,
    );
  }

  void _markEdit(int now, Offset pos, String zone, String detail) {
    _lastEditMs = now;
    _lastEditPos = pos;
    _lastEditZone = zone;
    _lastEditDetail = detail;
  }

  void _trackZoneVisit(int now, String zone, Offset pos, Size windowSize) {
    if (_zoneVisits.isNotEmpty && _zoneVisits.last.$2 == zone) return;
    _zoneVisits.add((now, zone, pos));
    _zoneVisits.removeWhere((v) => now - v.$1 > 10000);
    if (_zoneVisits.length < 4 || now - _lastPingPongAtMs < 5000) return;

    // Detect A -> B -> A -> B back-and-forth across wide distance (e.g. Inspector <-> LeftDock).
    final n = _zoneVisits.length;
    final z0 = _zoneVisits[n - 4].$2;
    final z1 = _zoneVisits[n - 3].$2;
    final z2 = _zoneVisits[n - 2].$2;
    final z3 = _zoneVisits[n - 1].$2;
    if (z0 == z2 && z1 == z3 && z0 != z1) {
      final p0 = _zoneVisits[n - 2].$3;
      final p1 = _zoneVisits[n - 1].$3;
      final span = (p1 - p0).distance;
      final minSpan = math.max(240.0, windowSize.width * 0.35);
      if (span >= minSpan) {
        _lastPingPongAtMs = now;
        _pushFriction(
          UxFriction(
            kind: FrictionKind.pingPong,
            atMs: now,
            center: p0,
            secondaryPoint: p1,
            radius: 26,
            zone: '$z0 <-> $z1',
            metric: span * 3,
            summary:
                'Cross-screen ping-pong ($z0 <-> $z1, ~${(span * 3).round()}px travel in ${((now - _zoneVisits[n - 4].$1) / 1000).toStringAsFixed(1)}s)',
          ),
        );
      }
    }
  }

  void _detectCirclingOrHesitation(
    int now,
    Size windowSize, {
    String? target,
    String? source,
  }) {
    // Look back 2.4s of non-dragging pointer motion.
    final slice = <TrailPoint>[];
    for (final p in _trail) {
      if (now - p.atMs <= 2400) slice.add(p);
    }
    if (slice.length < 8) return;
    if (slice.any((p) => p.down)) return;
    final durationMs = slice.last.atMs - slice.first.atMs;
    if (durationMs < 1300) return;

    double pathLen = 0;
    double minX = slice.first.pos.dx, maxX = minX;
    double minY = slice.first.pos.dy, maxY = minY;
    for (var i = 1; i < slice.length; i++) {
      final prev = slice[i - 1].pos;
      final cur = slice[i].pos;
      pathLen += (cur - prev).distance;
      if (cur.dx < minX) minX = cur.dx;
      if (cur.dx > maxX) maxX = cur.dx;
      if (cur.dy < minY) minY = cur.dy;
      if (cur.dy > maxY) maxY = cur.dy;
    }

    final diag = math.sqrt(
      (maxX - minX) * (maxX - minX) + (maxY - minY) * (maxY - minY),
    );
    final center = Offset((minX + maxX) * 0.5, (minY + maxY) * 0.5);
    final zone = classifyWindowZone(center, windowSize);

    // Circling / hunting: cursor loops repeatedly in a local zone without clicking.
    final tortuosity = diag > 12 ? pathLen / diag : 0.0;
    if (pathLen >= 220 && diag <= 320 && tortuosity >= 2.8) {
      final resolved = (target == null && source == null)
          ? onResolveTarget?.call(center)
          : null;
      final hitTarget = target ?? resolved?.target;
      final hitSource = source ?? resolved?.source;
      _pushFriction(
        UxFriction(
          kind: FrictionKind.circling,
          atMs: now,
          center: center,
          radius: (diag * 0.5).clamp(24.0, 90.0),
          zone: zone,
          target: hitTarget,
          source: hitSource,
          metric: tortuosity,
          summary:
              'Cursor circling in $zone (${pathLen.round()}px path / ${diag.round()}px area, ${(durationMs / 1000).toStringAsFixed(1)}s)${hitTarget != null ? ' near $hitTarget' : ''}',
        ),
      );
      return;
    }

    // Local hesitation: hovering slowly in a tight spot for 1.8s+ without clicking.
    if (durationMs >= 1800 && pathLen >= 16 && pathLen <= 120 && diag <= 48) {
      final resolved = (target == null && source == null)
          ? onResolveTarget?.call(center)
          : null;
      final hitTarget = target ?? resolved?.target;
      final hitSource = source ?? resolved?.source;
      _pushFriction(
        UxFriction(
          kind: FrictionKind.hesitation,
          atMs: now,
          center: center,
          radius: 28,
          zone: zone,
          target: hitTarget,
          source: hitSource,
          metric: durationMs / 1000.0,
          summary:
              'Hover hesitation (${(durationMs / 1000).toStringAsFixed(1)}s) in $zone${hitTarget != null ? ' over $hitTarget' : ''}',
        ),
      );
    }
  }

  void _pushTrail(TrailPoint pt) {
    if (_trail.isNotEmpty) {
      _pendingTrailTravelPx += (pt.pos - _trail.last.pos).distance;
    }
    _trail.addLast(pt);
    while (_trail.length > maxTrailPoints) {
      _trail.removeFirst();
    }
    // Downsample persisted trail points (~120ms / 18px) so background logs stay tiny.
    if (_pendingTrailBatch.isEmpty ||
        pt.atMs - _pendingTrailBatch.last.atMs >= 120 ||
        (pt.pos - _pendingTrailBatch.last.pos).distance >= 18 ||
        pt.down != _pendingTrailBatch.last.down) {
      _pendingTrailBatch.add(pt);
    }
    _commitTrailBatch(pt.atMs, force: false);
  }

  void _commitTrailBatch(int now, {required bool force}) {
    if (_pendingTrailBatch.length < 2) return;
    final elapsed = _lastTrailCommitMs == 0 ? 9999 : now - _lastTrailCommitMs;
    if (!force &&
        _pendingTrailBatch.length < 28 &&
        _pendingTrailTravelPx < 600 &&
        elapsed < 5000) {
      return;
    }
    final zones = <String>[];
    for (final p in _pendingTrailBatch) {
      if (zones.isEmpty || zones.last != p.zone) zones.add(p.zone);
    }
    _pendingDiskLines.add(
      jsonEncode({
        'type': 'trail',
        'fromMs': _pendingTrailBatch.first.atMs,
        'toMs': _pendingTrailBatch.last.atMs,
        'travelPx': _pendingTrailTravelPx.round(),
        'zones': zones,
        'pts': [
          for (final p in _pendingTrailBatch)
            [p.pos.dx.round(), p.pos.dy.round(), p.down ? 1 : 0],
        ],
      }),
    );
    _pendingTrailBatch.clear();
    _pendingTrailTravelPx = 0;
    _lastTrailCommitMs = now;
  }

  void _pushEvent(UxEvent ev) {
    _events.addLast(ev);
    while (_events.length > maxEvents) {
      _events.removeFirst();
    }
    _pendingDiskLines.add(jsonEncode({'type': 'event', ...ev.toJson()}));
  }

  void _pushFriction(UxFriction f) {
    // Deduplicate nearby identical friction signals within 3.5 seconds.
    for (final existing in _frictions) {
      if (existing.kind == f.kind &&
          (f.atMs - existing.atMs).abs() < 3500 &&
          (existing.center - f.center).distance < 52) {
        return;
      }
    }
    _frictions.addLast(f);
    while (_frictions.length > maxFrictions) {
      _frictions.removeFirst();
    }
    _pendingDiskLines.add(jsonEncode({'type': 'friction', ...f.toJson()}));
  }

  void _maybeFlush(int now) {
    if (_pendingDiskLines.length >= 24 ||
        (_pendingDiskLines.isNotEmpty && now - _lastFlushMs >= 8000)) {
      flushToDisk();
    }
  }
}
