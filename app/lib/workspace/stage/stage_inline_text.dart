// Lightweight floating inline text editor anchored directly below the active text layer on the Stage.
// Lets the user type on-canvas while watching the engine's real rendering (vertical, RTL, effects, 3D) live.
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/text/text_ranges.dart' show shiftRanges;
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/controls.dart' show Pressable;
import 'package:motolii/widgets/text_gestures.dart' show TypedField;
import 'package:motolii/workspace/stage/stage_viewport.dart';
import 'package:motolii/workspace/state/art_scene.dart';
import 'package:motolii/workspace/state/inspector/inspector_values.dart'
    show writeWords;
import 'package:motolii/workspace/state/layers/layer_reads.dart' show layerWord;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';

/// Floating inline editor positioned directly under a text layer on the Stage.
class StageInlineTextEditor extends StatefulWidget {
  const StageInlineTextEditor({
    super.key,
    required this.layerId,
    required this.scene,
    required this.viewport,
    required this.canvasSize,
    required this.ruler,
    required this.onClose,
  });

  final int layerId;
  final ArtScene scene;
  final StageViewport viewport;
  final Size canvasSize;
  final double ruler;
  final VoidCallback onClose;

  @override
  State<StageInlineTextEditor> createState() => _StageInlineTextEditorState();
}

class _StageInlineTextEditorState extends State<StageInlineTextEditor> {
  WorkspaceController? _ws;
  String _initial = '';
  String _sent = '';
  String _styles = '';
  bool _dirty = false;
  bool _closed = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _ws = WorkspaceScope.read(context);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncInitial());
  }

  void _syncInitial() {
    if (!mounted) return;
    final ws = WorkspaceScope.read(context);
    final t = layerWord(ws, widget.layerId, 'text');
    final s = layerWord(ws, widget.layerId, 'text_styles');
    if (t != _initial || s != _styles) {
      setState(() {
        _initial = t;
        _sent = t;
        _styles = s;
      });
    }
  }

  String _shiftedStyles(String was, String now) {
    if (_styles.isEmpty) return '';
    final a = was.runes.toList(), b = now.runes.toList();
    var head = 0;
    while (head < a.length && head < b.length && a[head] == b[head]) {
      head++;
    }
    var tail = 0;
    while (tail < a.length - head &&
        tail < b.length - head &&
        a[a.length - 1 - tail] == b[b.length - 1 - tail]) {
      tail++;
    }
    return shiftRanges(
      _styles,
      head,
      a.length - head - tail,
      b.length - head - tail,
    );
  }

  void _push(String now, {required bool live}) {
    final ws = WorkspaceScope.read(context);
    final shifted = _shiftedStyles(_sent, now);
    final changed = <String, String>{
      'v_text': now,
      if (shifted != _styles) 'v_text_styles': shifted,
    };
    _styles = shifted;
    _sent = now;
    writeWords(ws, widget.layerId, changed, live: live);
  }

  void _onPick(TextEditingValue v) {
    if (_closed || v.text == _sent) return;
    _dirty = true;
    _push(v.text, live: true);
  }

  void _finish(String? said) {
    if (_closed) return;
    _closed = true;
    final finalText = said ?? _sent;
    if (_dirty || finalText != _initial) {
      _push(finalText, live: false);
    }
    widget.onClose();
  }

  @override
  void dispose() {
    if (!_closed && _dirty && _ws != null) {
      writeWords(_ws!, widget.layerId, {
        'v_text': _sent,
        if (_styles.isNotEmpty) 'v_text_styles': _styles,
      }, live: false);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ws = WorkspaceScope.read(context);
    final liveText = _dirty ? _sent : layerWord(ws, widget.layerId, 'text');
    if (!_dirty && liveText != _initial) {
      _initial = liveText;
      _sent = liveText;
      _styles = layerWord(ws, widget.layerId, 'text_styles');
    }

    final box = ArtGeometry.boxOf(widget.scene, widget.layerId);
    final minLeft = widget.ruler + Shape.s(12);
    final maxW = math.max(
      180.0,
      widget.canvasSize.width - minLeft - Shape.s(12),
    );
    final width = math.min(340.0, maxW);

    double left = (widget.canvasSize.width - width) * 0.5;
    double top = widget.canvasSize.height * 0.62;

    if (box != null) {
      final pts = [for (final p in box.corners) widget.viewport.toScreen(p)];
      var minX = pts.first.dx, maxX = pts.first.dx;
      var minY = pts.first.dy, maxY = pts.first.dy;
      for (final p in pts) {
        if (p.dx < minX) minX = p.dx;
        if (p.dx > maxX) maxX = p.dx;
        if (p.dy < minY) minY = p.dy;
        if (p.dy > maxY) maxY = p.dy;
      }
      final centerX = (minX + maxX) * 0.5;
      left = (centerX - width * 0.5).clamp(
        minLeft,
        math.max(minLeft, widget.canvasSize.width - width - Shape.s(12)),
      );
      final belowY = maxY + Shape.s(14);
      final aboveY = minY - Shape.z(56);
      final maxTop = math.max(
        widget.ruler + Shape.s(12),
        widget.canvasSize.height - Shape.z(116),
      );
      if (belowY <= maxTop) {
        top = belowY;
      } else if (aboveY >= widget.ruler + Shape.s(12)) {
        top = aboveY;
      } else {
        top = maxTop;
      }
    }

    return Positioned(
      left: left,
      top: top,
      width: width,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        child: Container(
          key: const ValueKey('stage:inline-text'),
          padding: EdgeInsets.fromLTRB(
            Shape.s(10),
            Shape.s(6),
            Shape.s(6),
            Shape.s(6),
          ),
          decoration: BoxDecoration(
            color: WindowTokens.card,
            borderRadius: Shape.round(8),
            border: Border.all(
              color: WindowTokens.accent.withValues(alpha: 0.85),
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minHeight: Shape.z(22),
                    maxHeight: Shape.z(88),
                  ),
                  child: TypedField(
                    key: ValueKey('stage:inline-text:field:${widget.layerId}'),
                    text: liveText,
                    standing: true,
                    take: true,
                    escapes: true,
                    escapeCommits: true,
                    style: TextStyles.name(Grey.g95)
                        .copyWith(fontSize: 13, height: 1.4),
                    cursor: WindowTokens.accent,
                    backgroundCursor: Grey.g20,
                    selection: Role.selected.withValues(alpha: 0.4),
                    styled: (t, s) => TextSpan(text: t, style: s),
                    onPick: _onPick,
                    onDone: _finish,
                  ),
                ),
              ),
              SizedBox(width: Shape.s(6)),
              Pressable(
                key: const ValueKey('stage:inline-text:done'),
                onTap: () => _finish(_sent),
                builder: (_, hot) => Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: Shape.s(6),
                    vertical: Shape.s(3),
                  ),
                  child: Text(
                    'Done',
                    style: TextStyles.micro(
                      hot ? Grey.g95 : WindowTokens.accentInk,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
