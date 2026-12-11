// The top bar's Render button and the dialog it opens: file, folder, format, size, resolution, rate, quality, options.
// The dialog is read top to bottom: a thin outline shows the composition's own shape and size (the only visual anchor,
// so a glance says what is being rendered); under it the file name, chosen format tabs and the destination folder;
// then two ChipGroups for the picture (resolution, rate, quality) and options (motion blur, background); a summary
// line (work area, frame count, rough size) and the Cancel / Render buttons. See [RenderButton] class comment.
import 'package:motolii/storage/io/host_platform.dart' show isRooted;
import 'package:motolii/storage/io/open_in_host.dart' show pickFolder;
import 'package:motolii/widgets/overlays/modal_card.dart';

import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:naked_ui/naked_ui.dart' show NakedTextField;
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/io/free_space.dart';
import 'package:motolii/widgets/painting/app_glyphs.dart' show AppGlyphs;
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/widgets/primitives/controls.dart'
    show IconPress, Pressable, Segmented;
import 'package:motolii/widgets/forms/forms.dart';
import 'package:motolii/widgets/gestures/ime_guard.dart' show ImeGuard;
import 'package:motolii/workspace/commands/panel_requests.dart'
    show PanelRequests;
import 'package:motolii/workspace/state/document/document_writes.dart';
import 'package:motolii/workspace/state/document/render_queue.dart';
import 'package:motolii/workspace/state/layers/layer_reads.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/top_bar/size_chip.dart';
import 'package:motolii/workspace/state/document/engine_access.dart'
    show projectOpen;

/// The one loud action: a flat lime pill with dark ink.
/// Pressing it opens the render dialog. The dialog follows the Mac export panel pattern used by Final Cut Pro and iMovie:
/// an outline of what will be rendered on top, the file name and destination grouped together, then the picture settings
/// and options. The whole dialog is about 430 px wide, so the labels do not need their own column.
class RenderButton extends StatefulWidget {
  const RenderButton({super.key});
  @override
  State<RenderButton> createState() => _RenderState();
}

class _RenderState extends State<RenderButton> {
  final _open = OverlayPortalController(),
      _name = TextEditingController(),
      _focus = FocusNode();
  late final _ime = ImeGuard(controller: _name);
  PanelRequests? _requests;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = WorkspaceScope.maybeRead(context)?.requests;
    if (next != _requests) {
      _requests?.renderRequested.removeListener(_ask);
      _requests = next;
      _requests?.renderRequested.addListener(_ask);
    }
  }

  @override
  void dispose() {
    _requests?.renderRequested.removeListener(_ask);
    _ime.dispose();
    _name.dispose();
    _focus.dispose();
    super.dispose();
  }

  // Free space of the folder's disk, read asynchronously when the dialog opens.
  String _free = '';

  /// Free space on the folder's disk, as the Mac's df reports it (the Available column, in 1024-byte blocks).
  static Future<String> _room(String? folder) async {
    try {
      final kb = await freeKilobytesOnAsync(folder ?? '.');
      return '${(kb / (1024 * 1024)).toStringAsFixed(1)} GB free';
    } catch (_) {
      return '';
    }
  }

  void _ask() {
    if (!mounted || _open.isShowing) return;
    final ws = WorkspaceScope.read(context),
        doc = ws.document ?? 'film.motolii';
    _free = '';
    final folder = _targetFolder(ws);
    _room(folder).then((label) {
      if (mounted && _open.isShowing && label != _free) {
        setState(() => _free = label);
      }
    });
    final ext = ws.viewOf<String>('render.ext', '.mp4');
    _name.text = '${doc.replaceFirst(RegExp(r'\.motolii$'), '')}$ext';
    _open.show();
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => mounted ? _focus.requestFocus() : null,
    );
  }

  String _targetFolder(WorkspaceController ws) {
    final chosen = ws.viewOf<String>('render.folder', '');
    return chosen.isNotEmpty ? chosen : (ws.documentFolder ?? '.');
  }

  Future<void> _pickOutputFolder(WorkspaceController ws) async {
    final picked = await pickFolder(prompt: 'Export folder');
    if (picked == null || picked.isEmpty || !mounted) return;
    ws.view['render.folder'] = picked;
    final label = await _room(picked);
    if (mounted) setState(() => _free = label);
  }

  // The export formats the engine writes, chosen by file extension (see render_draw.h).
  static const _formats = [
    ('MP4', '.mp4', "H.264, with the film's sound"),
    ('MOV', '.mov', 'HEVC (Solid) or ProRes 4444 alpha + PCM (Clear)'),
    ('APNG', '.apng', 'Animated PNG (lossless alpha), no sound'),
    ('WebM', '.webm', 'VP9 (supports alpha with Clear), Opus sound'),
    ('WebP', '.webp', 'Animated WebP (supports alpha), no sound'),
    ('GIF', '.gif', 'Palette GIF (supports Clear alpha), respects rate'),
    ('PNG', '.png', 'a picture each, name_0001.png on'),
    ('JPEG', '.jpg', 'a JPEG each, name_0001.jpg on'),
    ('WAV', '.wav', 'Uncompressed PCM audio only (no video)'),
    ('M4A', '.m4a', 'AAC 256k audio only (no video)'),
  ];
  String get _ending => _formats
      .map((f) => f.$2)
      .firstWhere(
        (e) => _name.text.trim().toLowerCase().endsWith(e),
        orElse: () => '.mp4',
      );
  void _as(String ending) => setState(
    () => _name.text =
        '${_name.text.trim().replaceFirst(RegExp(r'\.(mp4|mov|apng|webm|webp|gif|png|jpg|jpeg|wav|m4a|m4v|mp3)$', caseSensitive: false), '')}$ending',
  );

  String? _resolvedOutputPath(WorkspaceController ws) {
    var name = _name.text.trim();
    if (name.isEmpty) return null;
    if (!_formats.any((f) => name.toLowerCase().endsWith(f.$2))) {
      name = '$name.mp4';
    }
    return isRooted(name) ? name : '${_targetFolder(ws)}/$name';
  }

  void _go(WorkspaceController ws) {
    if (ws.noticeProgress != null) return;
    final outPath = _resolvedOutputPath(ws);
    if (outPath == null) return;
    ws.view['render.ext'] = _ending;
    ws.renderTo = outPath;
    _open.hide();
    if (!_supportsAlpha && (layerValue(ws, 0, 'render_alpha', 0) ?? 0) > 0.5) {
      setDocumentNumber(ws, 'render_alpha', 0, (_, _) => ws.onRender?.call());
      return;
    }
    ws.onRender?.call();
  }

  void _addToQueue(WorkspaceController ws) {
    final outPath = _resolvedOutputPath(ws);
    if (outPath == null) return;
    ws.view['render.ext'] = _ending;
    ws.renderQueue.enqueue(
      outputPath: outPath,
      height: (layerValue(ws, 0, 'render_height', 0) ?? 0).round(),
      rate: (layerValue(ws, 0, 'render_rate', 0) ?? 0).round(),
      mbps: (layerValue(ws, 0, 'render_mbps', 0) ?? 0).round(),
      blur: (layerValue(ws, 0, 'render_blur', 0) ?? 0).round(),
      alpha: _supportsAlpha
          ? (layerValue(ws, 0, 'render_alpha', 0) ?? 0).round()
          : 0,
    );
    ws.notice = 'Added to Render Queue: ${outPath.split('/').last}';
  }

  bool get _isAudioOnly => _ending == '.wav' || _ending == '.m4a';
  bool get _supportsAlpha =>
      _ending != '.mp4' && _ending != '.jpg' && !_isAudioOnly;

  @override
  Widget build(BuildContext context) {
    final ws = WorkspaceScope.of(context, {
      WorkspaceAspect.structure,
      WorkspaceAspect.notice,
    });
    final busy = ws.noticeProgress != null;
    final label = busy && ws.renderQueue.running ? 'Queue…' : 'Render';
    return OverlayPortal(
      controller: _open,
      overlayChildBuilder: (_) => _dialog(ws),
      child: Forms.worn.action(
        context,
        // Keep dialog accessible while queue is running so users can monitor or stop after current job.
        ActionSpec(label, busy && !ws.renderQueue.running ? null : _ask),
      ),
    );
  }

  Widget _dialog(WorkspaceController ws) {
    final (from, to) = ws.work;
    final frames = ((to - from) * ws.composition.frameRate).round();
    final w = ws.composition.size.width, h = ws.composition.size.height;
    return ModalCard(
      title: 'Render',
      width: 460,
      onClose: _open.hide,
      across: CrossAxisAlignment.stretch,
      children: [
        _header(w, h, from, to, frames),
        SizedBox(height: Shape.s(14)),
        _formatTabs(),
        SizedBox(height: Shape.s(14)),
        _fileBlock(),
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: _name,
          builder: (_, _, _) => _isAudioOnly
              ? const SizedBox.shrink()
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(height: Shape.s(14)),
                    _imageGroup(ws, w, h, from, to),
                    SizedBox(height: Shape.s(10)),
                    _optionsGroup(ws),
                  ],
                ),
        ),
        _queueSection(ws),
        SizedBox(height: Shape.s(16)),
        _actions(ws),
      ],
    );
  }

  /// A thin outline at the composition's own aspect ratio, labelled with its size and the chosen range. The user sees
  /// at a glance what shape and length they are about to render. The outline is bounded so a very wide or very tall
  /// composition still fits in the header's 56 px band.
  Widget _header(double w, double h, double from, double to, int frames) =>
      RenderHeader(w: w, h: h, from: from, to: to, frames: frames);

  /// Format tabs: the chosen format (which is what the file name ends with) is highlighted. Clicking a tab rewrites the
  /// extension of the file name, and the description line under the tabs updates.
  Widget _formatTabs() {
    const split =
        6; // Video/animation (6) on row 1; stills & audio (4) on row 2.
    final row1 = _formats.sublist(0, split);
    final row2 = _formats.sublist(split);
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: _name,
      builder: (context, _, _) {
        final idx = _formats
            .indexWhere((f) => f.$2 == _ending)
            .clamp(0, _formats.length - 1);
        final chosen = _formats[idx];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Segmented(
              items: [for (final f in row1) f.$1],
              index: idx < split ? idx : -1,
              onChanged: (i) => _as(row1[i].$2),
            ),
            SizedBox(height: Shape.s(4)),
            Segmented(
              subtle: true,
              items: [for (final f in row2) f.$1],
              index: idx >= split ? idx - split : -1,
              onChanged: (i) => _as(row2[i].$2),
            ),
            SizedBox(height: Shape.s(6)),
            Text(
              chosen.$3,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyles.label(Grey.g76),
            ),
          ],
        );
      },
    );
  }

  /// The file name input is the big input on the dialog (it is what the user changes most often). The destination
  /// folder, and how much room is on its disk, sit under it as a muted subtitle.
  Widget _fileBlock() {
    final ws = WorkspaceScope.read(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        NakedTextField(
          controller: _name,
          focusNode: _focus,
          style: TextStyles.value(Grey.g95),
          cursorColor: WindowTokens.accent,
          cursorWidth: 1.5,
          maxLines: 1,
          onSubmitted: (_) {
            if (!_ime.consumeIfActive()) _go(ws);
          },
          builder: (context, field, editable) => Container(
            padding: EdgeInsets.symmetric(
              horizontal: Shape.s(10),
              vertical: Shape.s(8),
            ),
            decoration: BoxDecoration(
              color: WindowTokens.well,
              borderRadius: Shape.round(WindowTokens.wellRadius),
              border: Border.all(
                color: field.isFocused
                    ? WindowTokens.accentInk
                    : WindowTokens.hairline,
                width: field.isFocused ? 1.2 : 0.5,
              ),
            ),
            child: editable,
          ),
        ),
        SizedBox(height: Shape.s(4)),
        Padding(
          padding: EdgeInsets.only(left: Shape.s(2)),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '${_targetFolder(ws)}${_free.isEmpty ? '' : '  ·  $_free'}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyles.label(Grey.g56),
                ),
              ),
              SizedBox(width: Shape.s(8)),
              Pressable(
                cursor: SystemMouseCursors.click,
                onTap: () => _pickOutputFolder(ws),
                builder: (_, hot) => Container(
                  height: Shape.z(20),
                  padding: EdgeInsets.symmetric(horizontal: Shape.s(4)),
                  alignment: Alignment.center,
                  child: Text(
                    'Folder…',
                    style: TextStyles.label(
                      hot ? WindowTokens.accentInk : Grey.g76,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// Resolution, Rate and Quality: the three picture knobs. One ChipGroup each. For Quality the estimated file size is
  /// added as a trailing label when the bitrate is set.
  Widget _imageGroup(
    WorkspaceController ws,
    double w,
    double h,
    double from,
    double to,
  ) {
    final resolutions = [
      (0, 'Full'),
      for (final p in sizeResolutions)
        if (p < math.min(w, h)) (p, '${p}p'),
    ];
    final fps = ws.composition.frameRate;
    final rates = [
      (0, '$fps'),
      for (final r in const [120, 60, 30, 24, 15])
        if (r != fps) (r, '$r'),
    ];
    final qualities = [
      (0, 'Auto'),
      for (final b in const [4, 8, 16, 32]) (b, '$b Mbps'),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _chipRow(ws, 'Resolution', 'render_height', resolutions),
        SizedBox(height: Shape.s(10)),
        _chipRow(ws, 'Rate', 'render_rate', rates),
        SizedBox(height: Shape.s(10)),
        _chipRow(
          ws,
          'Quality',
          'render_mbps',
          qualities,
          trailing: (now) => now > 0
              ? 'about ${(now * (to - from) / 8).toStringAsFixed(1)} MB'
              : null,
        ),
      ],
    );
  }

  /// Motion blur and background: the two on/off options.
  Widget _optionsGroup(WorkspaceController ws) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _chipRow(ws, 'Motion blur', 'render_blur', const [
          (0, 'Off'),
          (8, 'On'),
        ]), // Eight samples per frame, like After Effects' 180° shutter.
        SizedBox(height: Shape.s(10)),
        // Clear leaves empty areas transparent; hide/explain when chosen format is opaque-only.
        if (_supportsAlpha)
          _chipRow(ws, 'Background', 'render_alpha', const [
            (0, 'Solid'),
            (1, 'Clear'),
          ])
        else
          Row(
            children: [
              SizedBox(
                width: Shape.z(76),
                child: Text('Background', style: TextStyles.label(Grey.g56)),
              ),
              Expanded(
                child: Text(
                  'Solid only (${_ending.toUpperCase().substring(1)} does not support alpha)',
                  style: TextStyles.micro(Grey.g56),
                ),
              ),
            ],
          ),
      ],
    );
  }

  /// One label with a wrap of chips to its right. The chips are kept in the engine's project store under [name].
  Widget _chipRow(
    WorkspaceController ws,
    String label,
    String name,
    List<(int, String)> choices, {
    String? Function(int now)? trailing,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: Shape.z(76),
          child: Padding(
            padding: EdgeInsets.only(top: Shape.s(4)),
            child: Text(label, style: TextStyles.label(Grey.g56)),
          ),
        ),
        Expanded(
          child: StatefulBuilder(
            builder: (context, again) {
              final now = (layerValue(ws, 0, name, 0) ?? 0).round(),
                  tail = trailing?.call(now),
                  idx = choices.indexWhere((c) => c.$1 == now);
              return Row(
                children: [
                  Expanded(
                    child: Segmented(
                      subtle: true,
                      items: [for (final (_, said) in choices) said],
                      itemKeys: [
                        for (final (v, _) in choices)
                          ValueKey('render-$name-$v'),
                      ],
                      index: idx < 0 ? 0 : idx,
                      onChanged: !projectOpen(ws)
                          ? null
                          : (i) => setDocumentNumber(
                              ws,
                              name,
                              choices[i].$1.toDouble(),
                              (_, _) => mounted ? again(() {}) : null,
                            ),
                    ),
                  ),
                  if (tail != null)
                    Padding(
                      padding: EdgeInsets.only(left: Shape.s(8)),
                      child: Text(
                        tail,
                        key: const ValueKey('render-estimate'),
                        style: TextStyles.label(Grey.g76),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _queueSection(WorkspaceController ws) => ListenableBuilder(
    listenable: ws.renderQueue,
    builder: (context, _) {
      final items = ws.renderQueue.items;
      if (items.isEmpty) return const SizedBox.shrink();
      final pending = ws.renderQueue.pendingCount;
      return Padding(
        padding: EdgeInsets.only(top: Shape.s(12)),
        child: Container(
          padding: EdgeInsets.all(Shape.s(8)),
          decoration: BoxDecoration(
            color: WindowTokens.well,
            borderRadius: Shape.round(WindowTokens.wellRadius),
            border: Border.all(color: WindowTokens.hairline, width: 0.5),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Text(
                    'Render Queue (${items.length})',
                    style: TextStyles.label(Grey.g76).bold,
                  ),
                  const Spacer(),
                  if (items.any((e) => e.status != RenderJobStatus.pending))
                    Pressable(
                      cursor: SystemMouseCursors.click,
                      onTap: ws.renderQueue.clearFinished,
                      builder: (_, hot) => Text(
                        'Clear',
                        style: TextStyles.label(hot ? Grey.g95 : Grey.g56),
                      ),
                    ),
                  if (ws.renderQueue.running) ...[
                    SizedBox(width: Shape.s(10)),
                    Pressable(
                      cursor: SystemMouseCursors.click,
                      tip: 'Stop queue after current file finishes',
                      onTap: ws.renderQueue.stopAfterCurrent,
                      builder: (_, hot) => Text(
                        'Stop After Current',
                        style: TextStyles.label(
                          hot ? Grey.g95 : WindowTokens.alert,
                        ).bold,
                      ),
                    ),
                  ] else if (pending > 0) ...[
                    SizedBox(width: Shape.s(10)),
                    Pressable(
                      cursor: SystemMouseCursors.click,
                      onTap: () {
                        _open.hide();
                        ws.onRunRenderQueue?.call();
                      },
                      builder: (_, hot) => Text(
                        'Run Queue ($pending)',
                        style: TextStyles.label(
                          hot ? Grey.g95 : WindowTokens.accentInk,
                        ).bold,
                      ),
                    ),
                  ],
                ],
              ),
              SizedBox(height: Shape.s(6)),
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: Shape.z(160)),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final item in items)
                        Padding(
                          padding: EdgeInsets.symmetric(vertical: Shape.s(2)),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      item.fileName,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyles.label(Grey.g95),
                                    ),
                                  ),
                                  SizedBox(width: Shape.s(6)),
                                  Text(
                                    switch (item.status) {
                                      RenderJobStatus.pending => 'Pending',
                                      RenderJobStatus.running => 'Writing…',
                                      RenderJobStatus.done => 'Done',
                                      RenderJobStatus.failed => 'Failed',
                                      RenderJobStatus.cancelled => 'Cancelled',
                                    },
                                    style: TextStyles.micro(
                                      item.status == RenderJobStatus.done
                                          ? WindowTokens.accentInk
                                          : item.status ==
                                                RenderJobStatus.failed
                                          ? WindowTokens.alert
                                          : Grey.g56,
                                    ),
                                  ),
                                  if (item.status == RenderJobStatus.failed ||
                                      item.status ==
                                          RenderJobStatus.cancelled) ...[
                                    SizedBox(width: Shape.s(6)),
                                    Pressable(
                                      cursor: SystemMouseCursors.click,
                                      onTap: () =>
                                          ws.renderQueue.retry(item.id),
                                      builder: (_, hot) => Container(
                                        height: Shape.z(20),
                                        padding: EdgeInsets.symmetric(
                                          horizontal: Shape.s(4),
                                        ),
                                        alignment: Alignment.center,
                                        child: Text(
                                          'Retry',
                                          style: TextStyles.micro(
                                            hot ? Grey.g95 : Grey.g76,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                  if (item.status !=
                                      RenderJobStatus.running) ...[
                                    SizedBox(width: Shape.s(2)),
                                    IconPress(
                                      (ink) => Glyph(
                                        AppGlyphs.close,
                                        size: Shape.z(9),
                                        color: ink,
                                      ),
                                      tip: 'Remove from queue',
                                      size: Shape.z(20),
                                      onTap: () =>
                                          ws.renderQueue.remove(item.id),
                                    ),
                                  ],
                                ],
                              ),
                              if (item.status == RenderJobStatus.failed &&
                                  item.error.isNotEmpty)
                                Padding(
                                  padding: EdgeInsets.only(top: Shape.s(2)),
                                  child: Text(
                                    item.error,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyles.micro(WindowTokens.alert),
                                  ),
                                ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );

  Widget _actions(WorkspaceController ws) =>
      ValueListenableBuilder<TextEditingValue>(
        valueListenable: _name,
        builder: (context, _, _) {
          final hasName = _name.text.trim().isNotEmpty;
          final canRender = hasName && ws.noticeProgress == null;
          return Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              Pressable(
                cursor: SystemMouseCursors.click,
                onTap: _open.hide,
                builder: (_, hot) => Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: Shape.s(10),
                    vertical: Shape.s(6),
                  ),
                  child: Text(
                    'Cancel',
                    style: TextStyles.name(hot ? Grey.g95 : Grey.g76),
                  ),
                ),
              ),
              SizedBox(width: Shape.s(6)),
              Pressable(
                cursor: hasName
                    ? SystemMouseCursors.click
                    : SystemMouseCursors.basic,
                onTap: hasName ? () => _addToQueue(ws) : null,
                builder: (_, hot) => Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: Shape.s(10),
                    vertical: Shape.s(6),
                  ),
                  child: Text(
                    'Add to Queue',
                    style: TextStyles.name(
                      hasName ? (hot ? Grey.g95 : Grey.g76) : Grey.g44,
                    ),
                  ),
                ),
              ),
              SizedBox(width: Shape.s(6)),
              Forms.worn.action(
                context,
                ActionSpec('Render', canRender ? () => _go(ws) : null),
              ),
            ],
          );
        },
      );
}

/// The outline thumbnail + size label at the top of the render dialog.
/// Extracted so the golden test can pump it without a WorkspaceController.
class RenderHeader extends StatelessWidget {
  const RenderHeader({
    super.key,
    required this.w,
    required this.h,
    required this.from,
    required this.to,
    required this.frames,
  });

  final double w, h, from, to;
  final int frames;

  @override
  Widget build(BuildContext context) {
    const bandHigh = 56.0, bandWide = 120.0;
    final box = w >= h
        ? (bandWide, bandWide * h / w).clamp(min: 12.0, max: bandHigh)
        : (bandHigh * w / h, bandHigh).clamp(min: 12.0, max: bandWide);
    final (boxW, boxH) = box;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Container(
          width: Shape.z(boxW),
          height: Shape.z(boxH),
          decoration: BoxDecoration(
            borderRadius: Shape.round(WindowTokens.radius),
            border: Border.all(color: WindowTokens.hairline, width: 0.5),
            color: WindowTokens.well,
          ),
        ),
        SizedBox(width: Shape.s(14)),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${w.round()} × ${h.round()}',
                style: TextStyles.value(Grey.g95).bold
                    .copyWith(fontSize: TextStyles.px(13)),
              ),
              SizedBox(height: Shape.s(3)),
              Text(
                'Work area ${_fmtSeconds(from)} – ${_fmtSeconds(to)} · $frames frames',
                style: TextStyles.label(Grey.g76),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Formats [s] seconds as a short "0.00 s" label for the header.
String _fmtSeconds(double s) => '${s.toStringAsFixed(2)} s';

extension on (double, double) {
  /// Clamps each side of the tuple so neither is below [min] nor above [max]. Keeps the rendered thumbnail readable
  /// for extreme aspect ratios.
  (double, double) clamp({required double min, required double max}) =>
      ($1.clamp(min, max), $2.clamp(min, max));
}
