// Flutter-native FragmentShader widget (`ui.shader`) for 60fps GPU visualizers inside custom cards.
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:motolii/widgets/two_finger_gestures.dart' show pressingDevices;

import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/storage/disk.dart' show putBounded;
import 'package:motolii/widgets/custom_ui/panel_style.dart';
import 'package:motolii/widgets/media.dart' show Draw;

/// Declarative spec for a `ui.shader` GPU visualizer node.
class PanelShaderSpec {
  const PanelShaderSpec({
    this.preset = 'holo',
    this.asset = '',
    this.time = 0.0,
    this.paramA = 0.6,
    this.paramB = 0.45,
    this.mouseX = 0.5,
    this.mouseY = 0.5,
    this.color = '',
    this.color2 = '',
    this.color3 = '',
  });

  final String preset;
  final String asset;
  final double time;
  final double paramA;
  final double paramB;
  final double mouseX;
  final double mouseY;
  final String color;
  final String color2;
  final String color3;

  double get modeIndex => switch (preset) {
    'metaball' => 1.0,
    'vhs' => 2.0,
    'scope' => 3.0,
    'aurora' => 4.0,
    'grid' => 5.0,
    _ => 0.0,
  };

  static PanelShaderSpec fromJson(Map<Object?, Object?> raw) {
    double n(String k, double d) {
      final v = raw[k];
      if (v is! num) return d;
      final f = v.toDouble();
      return f.isFinite ? f : d;
    }

    return PanelShaderSpec(
      preset: raw['preset']?.toString() ?? raw['shader']?.toString() ?? 'holo',
      asset: raw['asset']?.toString() ?? raw['file']?.toString() ?? '',
      time: n('time', 0.0),
      paramA: n('paramA', n('intensity', 0.6)).clamp(0.0, 1.0),
      paramB: n('paramB', n('warp', 0.45)).clamp(0.0, 1.0),
      mouseX: n('mouseX', 0.5).clamp(0.0, 1.0),
      mouseY: n('mouseY', 0.5).clamp(0.0, 1.0),
      color: raw['color']?.toString() ?? '',
      color2: raw['color2']?.toString() ?? '',
      color3: raw['color3']?.toString() ?? '',
    );
  }
}

const int _maxPanelShaderCacheEntries = 32;

final _panelShaderFutures = <String, Future<ui.FragmentProgram?>>{};
final _panelShaderCache = <String, ui.FragmentProgram>{};

Future<ui.FragmentProgram?> _loadPanelShader([String asset = '']) {
  final key = asset.isEmpty ? 'shaders/panel_fx.frag' : asset;
  if (_panelShaderCache[key] case final hit?) {
    putBounded(
      _panelShaderCache,
      key,
      hit,
      maxEntries: _maxPanelShaderCacheEntries,
      refreshOrder: true,
    );
    return Future.value(hit);
  }
  if (_panelShaderFutures[key] case final inFlight?) return inFlight;
  final future = ui.FragmentProgram.fromAsset(key)
      .then<ui.FragmentProgram?>((p) {
        putBounded(
          _panelShaderCache,
          key,
          p,
          maxEntries: _maxPanelShaderCacheEntries,
          refreshOrder: true,
        );
        return p;
      })
      .catchError((_) => null)
      .whenComplete(() => _panelShaderFutures.remove(key));
  putBounded(
    _panelShaderFutures,
    key,
    future,
    maxEntries: _maxPanelShaderCacheEntries,
    refreshOrder: true,
  );
  return future;
}

/// Interactive Flutter `FragmentShader` surface (`ui.shader`) with graceful Canvas fallback.
class PanelShaderView extends StatefulWidget {
  const PanelShaderView({
    required this.spec,
    required this.height,
    required this.interactive,
    this.surfaceKey,
    this.label = '',
    this.framed = true,
    this.style,
    this.onPointer,
    super.key,
  });

  final Key? surfaceKey;
  final PanelShaderSpec spec;
  final double height;
  final bool interactive;
  final String label;
  final bool framed;
  final PanelStyle? style;
  final void Function(double x, double y, String phase, {bool live})? onPointer;

  @override
  State<PanelShaderView> createState() => _PanelShaderViewState();
}

class _PanelShaderViewState extends State<PanelShaderView> {
  ui.FragmentProgram? _program;
  ui.FragmentShader? _shader;
  int _loadGen = 0;
  double? _mx;
  double? _my;
  bool _panning = false;

  void _finishPan() {
    if (!_panning) return;
    _panning = false;
    final x = _mx ?? widget.spec.mouseX;
    final y = _my ?? widget.spec.mouseY;
    widget.onPointer?.call(x, y, 'up');
  }

  void _setProgram(ui.FragmentProgram? program) {
    if (identical(_program, program)) return;
    _shader?.dispose();
    _shader = program?.fragmentShader();
    _program = program;
  }

  void _syncProgram() {
    final gen = ++_loadGen;
    final key = widget.spec.asset.isEmpty
        ? 'shaders/panel_fx.frag'
        : widget.spec.asset;
    _setProgram(_panelShaderCache[key]);
    if (_program == null) {
      _loadPanelShader(widget.spec.asset).then((p) {
        if (!mounted || gen != _loadGen || p == null) return;
        setState(() => _setProgram(p));
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _syncProgram();
  }

  @override
  void didUpdateWidget(covariant PanelShaderView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.spec.asset != widget.spec.asset) _syncProgram();
  }

  @override
  void dispose() {
    _loadGen++;
    _shader?.dispose();
    _shader = null;
    _program = null;
    super.dispose();
  }

  (double, double) _norm(Offset local, Size size) {
    final nx = (local.dx / math.max(1.0, size.width)).clamp(0.0, 1.0);
    final ny = (local.dy / math.max(1.0, size.height)).clamp(0.0, 1.0);
    _mx = nx;
    _my = ny;
    return (nx, ny);
  }

  @override
  Widget build(BuildContext context) {
    final theme = effectivePanelTheme(context);
    final st = effectivePanelStyle(widget.style);
    final h = Shape.z(
      (widget.height.isFinite ? widget.height : 100.0).clamp(32.0, 360.0),
    );
    final rad = st?.radius ?? theme.radius ?? 8.0;
    final borderCol =
        resolvePanelColor(st?.border ?? '') ?? theme.border ?? Grey.g26;
    final bw = st?.borderWidth ?? theme.borderWidth ?? 1.0;

    final colA =
        resolvePanelColor(widget.spec.color) ?? theme.accent ?? Accent.fill;
    final colB =
        resolvePanelColor(widget.spec.color2) ?? InspectorSkin.toneLayout;
    final colC =
        resolvePanelColor(widget.spec.color3) ?? InspectorSkin.toneTime;
    final mx = _mx ?? widget.spec.mouseX;
    final my = _my ?? widget.spec.mouseY;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.label.isNotEmpty) ...[
          Text(
            widget.label,
            style: TextStyles.micro(
              resolvePanelColor(st?.muted ?? '') ?? theme.muted ?? Grey.g56,
            ),
          ),
          SizedBox(height: Shape.s(3)),
        ],
        LayoutBuilder(
          builder: (context, box) {
            final size = Size(box.maxWidth, h);
            final painter = Draw(
              (c, s) {
                final sh = _shader;
                if (sh != null) {
                  sh
                    ..setFloat(0, s.width)
                    ..setFloat(1, s.height)
                    ..setFloat(2, widget.spec.time)
                    ..setFloat(3, widget.spec.modeIndex)
                    ..setFloat(4, widget.spec.paramA)
                    ..setFloat(5, widget.spec.paramB)
                    ..setFloat(6, mx)
                    ..setFloat(7, my)
                    ..setFloat(8, colA.r)
                    ..setFloat(9, colA.g)
                    ..setFloat(10, colA.b)
                    ..setFloat(11, colB.r)
                    ..setFloat(12, colB.g)
                    ..setFloat(13, colB.b)
                    ..setFloat(14, colC.r)
                    ..setFloat(15, colC.g)
                    ..setFloat(16, colC.b);
                  c.drawRect(Offset.zero & s, Paint()..shader = sh);
                } else {
                  _paintShaderFallback(c, s, widget.spec, colA, colB, colC);
                }
              },
              (
                _shader,
                widget.spec.preset,
                widget.spec.time,
                widget.spec.paramA,
                widget.spec.paramB,
                mx,
                my,
                colA,
                colB,
                colC,
              ),
            );
            final child = CustomPaint(size: size, painter: painter);
            final surface = widget.framed
                ? Container(
                    height: h,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(rad),
                      border: bw > 0
                          ? Border.all(color: borderCol, width: bw)
                          : null,
                      boxShadow: st?.shadow == null
                          ? null
                          : [st!.shadow!.toBoxShadow()],
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(math.max(0, rad - 1)),
                      child: child,
                    ),
                  )
                : SizedBox(
                    height: h,
                    child: ClipRect(child: child),
                  );
            if (!widget.interactive || widget.onPointer == null) return surface;
            return GestureDetector(
              key: widget.surfaceKey,
              supportedDevices: pressingDevices,
              behavior: HitTestBehavior.opaque,
              onTapDown: (d) {
                final (x, y) = _norm(d.localPosition, size);
                setState(() {});
                widget.onPointer!(x, y, 'down');
              },
              onPanStart: (d) {
                _panning = true;
                final (x, y) = _norm(d.localPosition, size);
                setState(() {});
                widget.onPointer!(x, y, 'down', live: true);
              },
              onPanUpdate: (d) {
                final (x, y) = _norm(d.localPosition, size);
                setState(() {});
                widget.onPointer!(x, y, 'drag', live: true);
              },
              onPanEnd: (_) => _finishPan(),
              onPanCancel: _finishPan,
              child: surface,
            );
          },
        ),
      ],
    );
  }
}

void _paintShaderFallback(
  Canvas c,
  Size s,
  PanelShaderSpec spec,
  Color colA,
  Color colB,
  Color colC,
) {
  final rect = Offset.zero & s;
  c.drawRect(
    rect,
    Paint()
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [colA, colB, colC],
      ).createShader(rect),
  );
}
