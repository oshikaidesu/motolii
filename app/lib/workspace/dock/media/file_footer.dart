// The footer of the Media shelf for the picked file: what it is, how much of it is placed, and its one action.
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/media/sound_play.dart';
import 'package:motolii/widgets/painting/app_glyphs.dart';
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;
import 'package:motolii/workspace/dock/common/shelf_footer.dart';
import 'package:motolii/workspace/dock/media/file_node.dart';
import 'package:motolii/workspace/dock/media/file_tile.dart';
import 'package:motolii/workspace/dock/media/media_commands.dart';
import 'package:motolii/workspace/dock/media/media_controller.dart';
import 'package:motolii/workspace/dock/common/shelf_context.dart';
import 'package:motolii/workspace/state/document/engine_access.dart';
import 'package:motolii/workspace/state/layers/layer_reads.dart' show layerWord;
import 'package:motolii/workspace/state/media/media_service.dart';

/// The footer for the selected file: a file the engine can show is placed, a folder is opened.
class FileFooter extends StatefulWidget {
  /// The footer for the picked file [n] of the shelf [c].
  const FileFooter(this.n, this.c, this.media, {super.key});

  /// The picked file or folder.
  final FileNode n;

  /// The shelf as it is built now.
  final ShelfContext c;

  /// What the shelf keeps between builds: the files picked, and the length chosen for the next still image.
  final MediaController media;

  @override
  State<FileFooter> createState() => _FileFooterState();
}

class _FileFooterState extends State<FileFooter> {
  Future<String>? _infoFuture;
  String? _infoForId;
  bool _infoForOpen = false;

  void _syncInfoFuture() {
    final can = widget.media.kindOf(widget.n.id).isNotEmpty;
    final open = projectOpen(widget.c.ws);
    final want = can && open;
    if (_infoForId == widget.n.id && _infoForOpen == want) return;
    _infoForId = widget.n.id;
    _infoForOpen = want;
    _infoFuture = want ? mediaInfoFor(widget.c.ws, widget.n.id) : null;
  }

  @override
  void initState() {
    super.initState();
    _syncInfoFuture();
  }

  @override
  void didUpdateWidget(FileFooter oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncInfoFuture();
  }

  @override
  Widget build(BuildContext context) {
    final n = widget.n, c = widget.c, media = widget.media;
    final commands = MediaCommands(c, media);
    // A file the engine can show can be placed any number of times, each as a new layer starting at the current time.
    if (media.picked.length > 1) {
      // Several files are selected: keep the batch placement button because double-click acts on one item.
      return ShelfFooter(
        title: '${media.picked.length} files',
        meta: 'In selection order',
        action: 'Place ${media.picked.length}',
        fresh: true,
        showActionButton: true,
        onAction: () => commands.placeFiles(media.picked.toList()),
      );
    }
    final layer = media.filesUsed[n.id],
        can = media.kindOf(n.id).isNotEmpty,
        open = projectOpen(c.ws);
    // With a shape layer selected, an image file fills the shape
    final shape = c.ws.selected,
        fileKind = media.kindOf(n.id),
        shapeKind = shape == null ? '' : layerWord(c.ws, shape, 'kind'),
        aim = c.ws.aim,
        aimLayer = shapeKind == 'environment' ? shape! : 0,
        aimsHdr = open && aim == 'hdr_file' && fileKind == 'environment',
        aimsBgImage = open && aim == 'background_media' && fileKind == 'image',
        aimsMedia = aimsHdr || aimsBgImage,
        fills =
            open &&
            !aimsMedia &&
            shape != null &&
            fileKind == 'image' &&
            shapeKind == 'shape' &&
            layerWord(c.ws, shape, 'shape') != 'null';
    // An image or video layer is selected and a file of the same kind chosen: the layer shows that file instead and keeps
    // its position, size, keyframes and effects.
    final swaps =
        open &&
        shape != null &&
        !fills &&
        layer != shape &&
        (shapeKind == 'image' || shapeKind == 'video') &&
        fileKind == shapeKind;
    // The other layers that show the same file, which MediaCommands.replaceAll replaces together with this one.
    final all = swaps
        ? layersShowingFileOf(c.ws, shape)
        : const <(int, String)>[];
    return FutureBuilder<String>(
      key: ValueKey(n.id),
      future: _infoFuture,
      builder: (context, info) => ShelfFooter(
        preview:
            n.disk &&
                (n.g == AppGlyphs.audio ||
                    n.g == AppGlyphs.video &&
                        (info.data ?? '×').isNotEmpty &&
                        !(info.data ?? '×').contains('×'))
            ? _Listen(n, media)
            : (n.disk && n.g == AppGlyphs.video
                  ? AutoPlayFileArt(n, media, playing: true)
                  : FileArt(n, media)),
        title: n.name,
        meta:
            c.mem.trouble[n.id] ??
            [
              if (layer != null) 'In use',
              if (info.data case final i? when i.isNotEmpty) i,
              media.metaOf(n),
            ].join(' · '),
        action: aimsHdr
            ? 'Use HDR'
            : aimsBgImage
            ? 'Set background'
            : fills
            ? 'Fill shape'
            : swaps
            ? 'Replace'
            : can
            ? 'Place'
            : 'Select',
        // Context-specific replacements/fills/HDR actions stay visible because double-clicking a Media tile always places a new layer.
        showActionButton: aimsMedia || fills || swaps,
        done: !can && layer == null,
        doneLabel: 'Folder',
        fresh: can && !aimsMedia && !fills && !swaps,
        more: all.length > 1
            ? Pressable(
                key: const ValueKey('files-replace-all'),
                onTap: () => commands.replaceAll(all, n.id),
                builder: (context, h) => Container(
                  height: Shape.z(24),
                  margin: EdgeInsets.only(right: Shape.s(6)),
                  padding: EdgeInsets.symmetric(horizontal: Shape.s(10)),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: WindowTokens.raised,
                    borderRadius: Shape.round(WindowTokens.radius),
                    border: Border.all(
                      color: h ? Grey.g95 : DarkGrey.transparent,
                    ),
                  ),
                  child: Text(
                    'Replace all ${all.length}',
                    style: TextStyles.name(Grey.g91).bold,
                  ),
                ),
              )
            : null,
        lasts: fills || swaps
            ? null
            : switch (fileKind) {
                'image' => _StillSeconds(c, media),
                _ => null,
              },
        onAction: () => aimsMedia
            ? commands.applyAimed(aimLayer, aim!, n.id)
            : fills
            ? commands.fillShape(shape, n.id)
            : swaps
            ? commands.replaceSource(shape, n.id)
            : can
            ? commands.placeFile(n)
            : c.ws.select(layer),
      ),
    );
  }
}

/// Chooses how long a still image lasts before it is placed.
/// The default is 2 seconds, and End lasts to the end of the project.
class _StillSeconds extends StatelessWidget {
  const _StillSeconds(this.c, this.media);
  final ShelfContext c;
  final MediaController media;
  @override
  Widget build(BuildContext context) {
    final at = _stillSteps.indexOf(media.stillSeconds), s = media.stillSeconds;
    Widget step(String word, int by) {
      final enabled = at + by >= 0 && at + by < _stillSteps.length;
      return Pressable(
        key: ValueKey('media-still-$word'),
        cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
        onTap: enabled
            ? () => c.set(() => media.stillSeconds = _stillSteps[at + by])
            : null,
        builder: (_, h) => Padding(
          padding: EdgeInsets.symmetric(horizontal: Shape.s(3)),
          child: Text(
            word == 'less' ? '−' : '+',
            style: TextStyles.label(h && enabled ? Grey.g95 : Grey.g63),
          ),
        ),
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('for', style: TextStyles.label(Grey.g56)),
        step('less', -1),
        Text(
          '${s % 1 == 0 ? s.round() : s} s',
          key: const ValueKey('media-still-seconds'),
          style: TextStyles.label(Grey.g91),
        ),
        step('more', 1),
      ],
    );
  }
}

const _stillSteps = [0.5, 1.0, 2.0, 3.0, 5.0, 10.0, 15.0, 30.0];

/// Circular 22x22 scrim badge for play/stop over an audio waveform preview.
class AudioPlayScrim extends StatelessWidget {
  const AudioPlayScrim({
    super.key,
    required this.playing,
    this.hovered = false,
  });

  final bool playing;
  final bool hovered;

  @override
  Widget build(BuildContext context) => Container(
    width: Shape.z(22),
    height: Shape.z(22),
    decoration: BoxDecoration(
      color: WindowTokens.scrim,
      shape: BoxShape.circle,
      border: Border.all(
        color: playing ? WindowTokens.accent : (hovered ? Grey.g63 : Grey.g38),
        width: playing ? 1.0 : 0.5,
      ),
    ),
    child: Center(
      child: CustomPaint(
        size: Size.square(Shape.z(10)),
        painter: _TransportGlyphPainter(
          playing: playing,
          color: playing ? WindowTokens.accent : DarkGrey.g100,
        ),
      ),
    ),
  );
}

class _TransportGlyphPainter extends CustomPainter {
  const _TransportGlyphPainter({required this.playing, required this.color});
  final bool playing;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    final w = size.width;
    final h = size.height;
    if (playing) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(w * 0.2, h * 0.2, w * 0.6, h * 0.6),
          Radius.circular(w * 0.1),
        ),
        paint,
      );
    } else {
      final path = Path()
        ..moveTo(w * 0.28, h * 0.14)
        ..lineTo(w * 0.84, h * 0.50)
        ..lineTo(w * 0.28, h * 0.86)
        ..close();
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(_TransportGlyphPainter old) =>
      old.playing != playing || old.color != color;
}

/// Plays a sound file before it is placed. Clicking again, or selecting another file, stops it.
class _Listen extends StatefulWidget {
  const _Listen(this.n, this.media);
  final FileNode n;
  final MediaController media;
  @override
  State<_Listen> createState() => _ListenState();
}

class _ListenState extends State<_Listen> {
  SoundPlay? _playing;

  Future<void> _toggle() async {
    if (_playing case final p?) {
      p.kill();
      return setState(() => _playing = null);
    }
    final p = await playSound(widget.n.id);
    if (!mounted) {
      p.kill();
      return;
    }
    setState(() => _playing = p);
    p.exitCode.then(
      (_) => mounted && identical(_playing, p)
          ? setState(() => _playing = null)
          : null,
    );
  }

  @override
  void didUpdateWidget(_Listen old) {
    super.didUpdateWidget(old);
    if (old.n.id != widget.n.id) {
      _playing?.kill();
      _playing = null;
    }
  }

  @override
  void dispose() {
    _playing?.kill();
    _playing = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Pressable(
    key: const ValueKey('media-listen'),
    onTap: _toggle,
    builder: (_, h) => Stack(
      fit: StackFit.expand,
      children: [
        FileArt(widget.n, widget.media),
        Center(
          child: AudioPlayScrim(playing: _playing != null, hovered: h),
        ),
      ],
    ),
  );
}
