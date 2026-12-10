// Controller for the in-app red-pen feedback & UX trail system:
// holds active marks, frozen screenshot frame, live trail toggle, and renders
// high-res annotated/trail PNGs plus AI-ready Markdown/JSON bundles.
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/project/feedback_store.dart';
import 'package:motolii/workspace/feedback/trail_painter.dart';
import 'package:motolii/workspace/feedback/ux_telemetry.dart';
import 'package:motolii/workspace/feedback/widget_resolver.dart';
import 'package:motolii/workspace/state/window/window_zoom.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

enum FeedbackTool { circle, box, arrow, pen }

/// One user-drawn red mark paired with its auto-resolved UI target and note.
class FeedbackMark {
  FeedbackMark({
    required this.id,
    required this.tool,
    required this.points,
    required this.target,
    this.note = '',
  });

  final int id;
  final FeedbackTool tool;
  final List<Offset> points;
  final ResolvedTarget target;
  String note;

  /// Representative anchor for the numbered pin badge and inline note bubble.
  Offset get badgeAnchor {
    if (points.isEmpty) return target.point;
    if (tool == FeedbackTool.arrow) return points.first;
    var minX = points.first.dx, minY = points.first.dy;
    for (final p in points) {
      if (p.dx < minX) minX = p.dx;
      if (p.dy < minY) minY = p.dy;
    }
    return Offset(minX, minY);
  }

  Rect get boundingRect {
    if (points.isEmpty) {
      return Rect.fromLTWH(target.point.dx, target.point.dy, 1, 1);
    }
    var minX = points.first.dx, maxX = minX;
    var minY = points.first.dy, maxY = minY;
    for (final p in points) {
      if (p.dx < minX) minX = p.dx;
      if (p.dx > maxX) maxX = p.dx;
      if (p.dy < minY) minY = p.dy;
      if (p.dy > maxY) maxY = p.dy;
    }
    return Rect.fromLTRB(minX, minY, maxX, maxY);
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'tool': tool.name,
    'note': note,
    'rect': {
      'x': boundingRect.left.round(),
      'y': boundingRect.top.round(),
      'w': boundingRect.width.round(),
      'h': boundingRect.height.round(),
    },
    'target': target.toJson(),
  };
}

/// Shared state for both normal background UX telemetry and red-pen capture.
class FeedbackController extends ChangeNotifier {
  FeedbackController({UxTelemetry? telemetry})
    : telemetry = telemetry ?? UxTelemetry();

  final UxTelemetry telemetry;

  bool _markMode = false;
  bool _showLiveTrail = false;
  bool _includeTrailInMark = true;
  bool _exporting = false;
  FeedbackTool _tool = FeedbackTool.circle;
  ui.Image? _frozenFrame;
  double _frozenPixelRatio = 1.0;
  Size _frozenSize = Size.zero;
  int? _markEnteredMs;

  final List<FeedbackMark> _marks = [];
  int? _editingMarkId;
  String generalNote = '';

  bool get markMode => _markMode;
  bool get showLiveTrail => _showLiveTrail;
  bool get includeTrailInMark => _includeTrailInMark;
  bool get exporting => _exporting;
  FeedbackTool get tool => _tool;
  ui.Image? get frozenFrame => _frozenFrame;
  List<FeedbackMark> get marks => List.unmodifiable(_marks);
  int? get editingMarkId => _editingMarkId;

  set tool(FeedbackTool value) {
    if (_tool == value) return;
    _tool = value;
    notifyListeners();
  }

  void toggleLiveTrail() {
    _showLiveTrail = !_showLiveTrail;
    notifyListeners();
  }

  void toggleTrailInMark() {
    _includeTrailInMark = !_includeTrailInMark;
    notifyListeners();
  }

  /// Clears accumulated pointer trail and friction badges immediately.
  void clearTrail() {
    telemetry.clear();
    notifyListeners();
  }

  /// Freezes the current window pixel buffer via [captureKey] and enters
  /// red-pen annotation mode so hover states and popovers stay intact.
  Future<void> enterMarkMode(GlobalKey captureKey) async {
    if (_markMode) return;
    ui.Image? snapshot;
    double ratio = 1.0;
    Size logicalSize = Size.zero;
    try {
      final ctx = captureKey.currentContext;
      final ro = ctx?.findRenderObject();
      if (ro is RenderRepaintBoundary && ro.attached && ro.hasSize) {
        // 1.0x logical window size is already ~1800px wide and encodes ~4x faster.
        logicalSize = ro.size;
        snapshot = await ro.toImage(pixelRatio: 1.0);
        ratio = 1.0;
      }
    } catch (_) {
      snapshot = null;
    }
    _frozenFrame?.dispose();
    _frozenFrame = snapshot;
    _frozenPixelRatio = ratio;
    _frozenSize = logicalSize;
    _markEnteredMs = DateTime.now().millisecondsSinceEpoch;
    _marks.clear();
    _editingMarkId = null;
    generalNote = '';
    _markMode = true;
    notifyListeners();
  }

  void exitMarkMode() {
    if (!_markMode) return;
    _markMode = false;
    _editingMarkId = null;
    _frozenFrame?.dispose();
    _frozenFrame = null;
    notifyListeners();
  }

  FeedbackMark addMark({
    required FeedbackTool tool,
    required List<Offset> points,
    required ResolvedTarget target,
  }) {
    final id = _marks.isEmpty ? 1 : _marks.last.id + 1;
    final mark = FeedbackMark(
      id: id,
      tool: tool,
      points: points,
      target: target,
    );
    _marks.add(mark);
    _editingMarkId = id;
    notifyListeners();
    return mark;
  }

  void setEditingMark(int? id) {
    if (_editingMarkId == id) return;
    _editingMarkId = id;
    notifyListeners();
  }

  void updateMarkNote(int id, String note) {
    for (final m in _marks) {
      if (m.id == id) {
        m.note = note;
        notifyListeners();
        return;
      }
    }
  }

  void undoMark() {
    if (_marks.isEmpty) return;
    final removed = _marks.removeLast();
    if (_editingMarkId == removed.id) _editingMarkId = null;
    notifyListeners();
  }

  void removeMark(int id) {
    _marks.removeWhere((m) => m.id == id);
    if (_editingMarkId == id) _editingMarkId = null;
    notifyListeners();
  }

  /// Renders annotated/trail PNGs, builds AI-ready Markdown + JSON, writes to
  /// `docs/internal/feedback/latest/` (or user cache in release), and copies
  /// the Markdown summary to the system clipboard.
  Future<FeedbackSavedPaths?> exportBundle({
    required WorkspaceController ws,
    required Size windowSize,
    required bool isHome,
  }) async {
    if (_exporting) return null;
    _exporting = true;
    _editingMarkId = null;
    notifyListeners();
    try {
      final size = _frozenSize.isEmpty ? windowSize : _frozenSize;
      final summary = telemetry.summarize(
        windowMs: UxTelemetry.defaultWindowMs,
        untilMs: _markEnteredMs,
      );
      telemetry.flushToDisk();

      final annotatedBytes = await _renderCompositePng(
        size: size,
        includeMarks: true,
        includeTrail: false,
        summary: summary,
      );
      Uint8List? trailBytes;
      if (telemetry.trail.length >= 2 || summary.frictions.isNotEmpty) {
        trailBytes = await _renderCompositePng(
          size: size,
          includeMarks: true,
          includeTrail: true,
          summary: summary,
        );
      }

      final root = feedbackRootFolder();
      final latestAnnotated = '$root/latest/annotated.png';
      final latestTrail = trailBytes == null ? null : '$root/latest/trail.png';

      final reportMd = buildMarkdownReport(
        ws: ws,
        windowSize: size,
        isHome: isHome,
        summary: summary,
        annotatedPngPath: latestAnnotated,
        trailPngPath: latestTrail,
      );
      final reportJson = const JsonEncoder.withIndent('  ').convert(
        buildJsonReport(
          ws: ws,
          windowSize: size,
          isHome: isHome,
          summary: summary,
          annotatedPngPath: latestAnnotated,
          trailPngPath: latestTrail,
        ),
      );

      final saved = saveFeedbackBundle(
        reportMd: reportMd,
        reportJson: reportJson,
        annotatedPng: annotatedBytes,
        trailPng: trailBytes,
      );

      try {
        await Clipboard.setData(ClipboardData(text: reportMd));
      } catch (_) {
        // Headless test environments may not expose a platform clipboard.
      }

      ws.notice = kDebugMode
          ? 'Feedback saved -> docs/internal/feedback/latest (copied)'
          : 'Feedback saved & copied';
      // Clear accumulated trails after export so the next capture starts clean.
      telemetry.clear();
      exitMarkMode();
      return saved;
    } finally {
      _exporting = false;
      notifyListeners();
    }
  }

  /// Builds the terse, source-linked Markdown report designed so an AI agent
  /// can jump straight to the exact file, line, widget, and friction hotspot.
  String buildMarkdownReport({
    required WorkspaceController ws,
    required Size windowSize,
    required bool isHome,
    required UxFlowSummary summary,
    required String annotatedPngPath,
    String? trailPngPath,
  }) {
    final buf = StringBuffer();
    final layer = ws.layer;
    final layerDesc = isHome
        ? 'Home'
        : (layer == null
              ? 'Stage'
              : '${layer.kind.name} "${layer.name}" (#${layer.id})');
    final zoomPct = (WindowZoom.value.value * 100).round();

    buf.writeln('# Motolii Feedback Report');
    buf.writeln(
      '- **Context**: ${windowSize.width.round()}×${windowSize.height.round()} · UI $zoomPct% · $layerDesc · aim=${ws.aim ?? 'fill'} · rev=${ws.rev}',
    );
    buf.writeln('- **Annotated PNG**: `$annotatedPngPath`');
    if (trailPngPath != null) {
      buf.writeln('- **Trail / Heatmap PNG**: `$trailPngPath`');
    }
    if (generalNote.trim().isNotEmpty) {
      buf.writeln('- **Summary Note**: ${generalNote.trim()}');
    }
    buf.writeln();

    if (_marks.isNotEmpty) {
      buf.writeln('## Marks (${_marks.length})');
      for (final m in _marks) {
        final t = m.target;
        final b = t.bounds;
        final sizeStr = b == null
            ? '@ (${t.point.dx.round()}, ${t.point.dy.round()})'
            : '${b.width.round()}×${b.height.round()} @ (${b.left.round()}, ${b.top.round()})';
        buf.writeln(
          '### ${m.id}. `${t.widgetName}`${t.keyLabel != null ? ' (`${t.keyLabel}`)' : ''} · ${t.zone} · $sizeStr',
        );
        if (m.note.trim().isNotEmpty) {
          buf.writeln('- **Note**: ${m.note.trim()}');
        }
        if (kDebugMode && t.sources.isNotEmpty) {
          buf.writeln(
            '- **Source**: ${t.sources.map((s) => '`${s.shortLocation}` (${s.widgetName})').join(' <- ')}',
          );
        }
        if (t.chain.isNotEmpty) {
          buf.writeln('- **Widget Chain**: `${t.chain.join(' > ')}`');
        }
      }
      buf.writeln();
    }

    buf.writeln('## UX Flow & Friction (last 2 min)');
    buf.writeln(
      '- **Pointer Travel**: ${summary.totalTravelPx.round()} px · **Zone Crossings**: ${summary.zoneCrossings}',
    );
    if (summary.zoneSharePct.isNotEmpty) {
      final shares = summary.zoneSharePct.entries
          .map((e) => '${e.key} ${e.value}%')
          .join(', ');
      buf.writeln('- **Time by Zone**: $shares');
    }
    if (summary.topTransitions.isNotEmpty) {
      buf.writeln(
        '- **Top Transitions**: ${summary.topTransitions.join(', ')}',
      );
    }
    if (summary.frictions.isEmpty) {
      buf.writeln('- **Detected Friction**: None');
    } else {
      buf.writeln('- **Detected Friction (${summary.frictions.length})**:');
      for (final f in summary.frictions) {
        final loc = kDebugMode && f.source != null ? ' · `${f.source}`' : '';
        buf.writeln(
          '  - **[${f.label}]** ${f.summary} @ (${f.center.dx.round()}, ${f.center.dy.round()})$loc',
        );
      }
    }

    final recentEv = telemetry.events.length > 15
        ? telemetry.events.sublist(telemetry.events.length - 15)
        : telemetry.events;
    if (recentEv.isNotEmpty) {
      buf.writeln();
      buf.writeln('## Recent Actions (${recentEv.length})');
      final baseMs = recentEv.last.atMs;
      for (final ev in recentEv) {
        final rel = ((ev.atMs - baseMs) / 1000.0).toStringAsFixed(1);
        final tgt = ev.target != null ? ' `${ev.target}`' : '';
        final src = kDebugMode && ev.source != null ? ' (${ev.source})' : '';
        final det = ev.detail != null ? ' — ${ev.detail}' : '';
        buf.writeln('- `${rel}s` **${ev.kind}** [${ev.zone}]$tgt$src$det');
      }
    }

    if (ws.recentActivity.isNotEmpty) {
      buf.writeln();
      buf.writeln('## Recent Workspace Activity');
      for (final line in ws.recentActivity) {
        buf.writeln('- $line');
      }
    }
    return buf.toString();
  }

  Map<String, Object?> buildJsonReport({
    required WorkspaceController ws,
    required Size windowSize,
    required bool isHome,
    required UxFlowSummary summary,
    required String annotatedPngPath,
    String? trailPngPath,
  }) => {
    'timestamp': DateTime.now().toIso8601String(),
    'debug': kDebugMode,
    'window': {'w': windowSize.width.round(), 'h': windowSize.height.round()},
    'uiScale': WindowZoom.value.value,
    'isHome': isHome,
    'document': kDebugMode ? ws.document : null,
    'layer': ws.layer == null
        ? null
        : {
            'id': ws.layer!.id,
            'kind': ws.layer!.kind.name,
            if (kDebugMode) 'name': ws.layer!.name,
          },
    'aim': ws.aim,
    'rev': ws.rev,
    'generalNote': generalNote.trim(),
    'annotatedPng': annotatedPngPath,
    'trailPng': ?trailPngPath,
    'marks': [for (final m in _marks) m.toJson()],
    'flow': summary.toJson(),
    'recentEvents': [
      for (final e in telemetry.events.reversed.take(25)) e.toJson(),
    ],
  };

  Future<Uint8List> _renderCompositePng({
    required Size size,
    required bool includeMarks,
    required bool includeTrail,
    required UxFlowSummary summary,
  }) async {
    final ratio = _frozenPixelRatio;
    final pw = math.max(1, (size.width * ratio).round());
    final ph = math.max(1, (size.height * ratio).round());
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(
      recorder,
      Rect.fromLTWH(0, 0, pw.toDouble(), ph.toDouble()),
    );
    canvas.scale(ratio, ratio);

    if (_frozenFrame case final img?) {
      paintImage(
        canvas: canvas,
        rect: Offset.zero & size,
        image: img,
        fit: BoxFit.fill,
        filterQuality: FilterQuality.medium,
      );
    } else {
      canvas.drawRect(Offset.zero & size, Paint()..color = WindowTokens.ground);
    }

    if (includeTrail) {
      UxTrailPainter(
        trail: telemetry.trail,
        frictions: summary.frictions,
      ).paint(canvas, size);
    }
    if (includeMarks) {
      FeedbackMarksPainter(marks: _marks).paint(canvas, size);
    }

    final picture = recorder.endRecording();
    final image = await picture.toImage(pw, ph);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      return data!.buffer.asUint8List();
    } finally {
      image.dispose();
      picture.dispose();
    }
  }

  @override
  void dispose() {
    telemetry.flushToDisk();
    _frozenFrame?.dispose();
    _frozenFrame = null;
    super.dispose();
  }
}
