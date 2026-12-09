// Shared shimmer placeholder for ungenerated or decoding shelf thumbnails.
// Uses one process-wide clock and renders statically in tests or hidden tabs
// so widget tests using pumpAndSettle() never stall.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/painting/app_glyphs.dart';
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;

class _ShimmerClock {
  static final phase = ValueNotifier<double>(0);
  static int _users = 0;
  static Timer? _timer;

  static void join() {
    if (_users++ == 0) {
      _timer = Timer.periodic(const Duration(milliseconds: 50), (_) {
        final hidden = switch (WidgetsBinding.instance.lifecycleState) {
          AppLifecycleState.hidden || AppLifecycleState.paused => true,
          _ => false,
        };
        if (hidden) return;
        phase.value = (phase.value + 0.04) % 1.0;
      });
    }
  }

  static void leave() {
    if (--_users <= 0) {
      _users = 0;
      _timer?.cancel();
      _timer = null;
    }
  }
}

/// Animated shimmer surface for shelf tiles while thumbnails render or decode.
class TileLoading extends StatefulWidget {
  const TileLoading({super.key, this.child, this.glyph, this.glyphSize = 22});

  /// Optional dimmed foreground (e.g. a placeholder mark) shown above the shimmer.
  final Widget? child;

  /// Optional centered glyph shown dimmed when [child] is omitted.
  final AppGlyphs? glyph;

  /// Size of [glyph] in logical pixels before UI scaling.
  final double glyphSize;

  @override
  State<TileLoading> createState() => _TileLoadingState();
}

class _TileLoadingState extends State<TileLoading> {
  bool _clocked = false;
  bool _awake = true;

  static bool get _isTestBinding =>
      WidgetsBinding.instance.runtimeType.toString().contains('Test');

  void _syncClock() {
    final go = _awake && !_isTestBinding;
    if (go == _clocked) return;
    _clocked = go;
    if (go) {
      _ShimmerClock.join();
      _ShimmerClock.phase.addListener(_tick);
    } else {
      _ShimmerClock.phase.removeListener(_tick);
      _ShimmerClock.leave();
    }
  }

  void _tick() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _syncClock();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _awake = TickerMode.valuesOf(context).enabled;
    _syncClock();
  }

  @override
  void dispose() {
    if (_clocked) {
      _ShimmerClock.phase.removeListener(_tick);
      _ShimmerClock.leave();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = _clocked ? _ShimmerClock.phase.value : 0.35;
    final sweep = -1.4 + p * 2.8;
    final hi = WindowTokens.raised.withValues(
      alpha: 0.72 + 0.28 * math.sin(p * math.pi),
    );
    final overlay =
        widget.child ??
        (widget.glyph != null
            ? Center(
                child: Glyph(
                  widget.glyph!,
                  size: Shape.z(widget.glyphSize),
                  color: Grey.g44,
                ),
              )
            : null);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment(sweep - 0.65, -0.35),
          end: Alignment(sweep + 0.65, 0.35),
          colors: [WindowTokens.card, hi, WindowTokens.card],
          stops: const [0.0, 0.5, 1.0],
        ),
      ),
      child: overlay == null
          ? const SizedBox.expand()
          : Opacity(opacity: 0.45, child: overlay),
    );
  }
}
