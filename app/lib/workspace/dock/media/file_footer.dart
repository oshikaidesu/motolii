// The footer of the Media shelf for the picked file: what it is, how much of it is placed, and its one action.
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/app_glyphs.dart';
import 'package:motolii/widgets/controls.dart' show Pressable;
import 'package:motolii/widgets/media.dart' show MiniSlider;
import 'package:motolii/workspace/dock/common/shelf_footer.dart';
import 'package:motolii/workspace/dock/media/file_node.dart';
import 'package:motolii/workspace/dock/media/file_tile.dart';
import 'package:motolii/workspace/dock/media/media_commands.dart';
import 'package:motolii/workspace/dock/media/media_controller.dart';
import 'package:motolii/workspace/shelf/shelf_context.dart';
import 'package:motolii/storage/sound_play.dart';
import 'package:motolii/workspace/state/document/document_service.dart';
import 'package:motolii/workspace/state/layers/layer_reads.dart' show layerWord;
import 'package:motolii/workspace/state/media/media_service.dart';

/// The footer for the selected file: a file the engine can show is placed, a folder is opened.
class FileFooter extends StatelessWidget {
  /// The footer for the picked file [n] of the shelf [c].
  const FileFooter(this.n, this.c, this.media, {super.key});

  /// The picked file or folder.
  final FileNode n;

  /// The shelf as it is built now.
  final ShelfContext c;

  /// What the shelf keeps between builds: the files picked, and the length and range chosen for the next file.
  final MediaController media;
  @override
  Widget build(BuildContext context) {
    final commands = MediaCommands(c, media);
    // A file the engine can show can be placed any number of times, each as a new layer starting at the current time.
    if (media.picked.length > 1) {
      // Several files are selected: they are placed together.
      return ShelfFooter(
        title: '${media.picked.length} files',
        meta: 'Placed one after another, in the order picked',
        action: 'Place ${media.picked.length}',
        fresh: true,
        onAction: () => commands.placeFiles(media.picked.toList()),
      );
    }
    final layer = media.filesUsed[n.id],
        can = media.kindOf(n.id).isNotEmpty,
        open = documentOpen(c.ws);
    // With a shape layer selected, an image file fills the shape
    final shape = c.ws.selected,
        fileKind = media.kindOf(n.id),
        shapeKind = shape == null ? '' : layerWord(c.ws, shape, 'kind'),
        aim = c.ws.aim,
        aimLayer = shapeKind == 'environment' ? shape! : 0,
        aimsHdr = open && aim == 'hdr_file' && fileKind == 'environment',
        aimsBgImage =
            open &&
            aim == 'background_media' &&
            const {'image', 'picture'}.contains(fileKind),
        aimsMedia = aimsHdr || aimsBgImage,
        fills =
            open &&
            !aimsMedia &&
            shape != null &&
            const {'image', 'picture'}.contains(fileKind) &&
            shapeKind == 'shape' &&
            layerWord(c.ws, shape, 'shape') != 'null';
    // An image or video layer is selected and a file of the same kind chosen: the layer shows that file instead and keeps
    // its position, size, keyframes and effects. This is After Effects' Replace Layer Source and Premiere Pro's Replace With Clip.
    final swaps =
        open &&
        shape != null &&
        !fills &&
        layer != shape &&
        const {'image', 'picture', 'video', 'film'}.contains(shapeKind) &&
        fileKind == shapeKind;
    // The other layers that show the same file, which MediaCommands.replaceAll replaces together with this one.
    final all = swaps
        ? layersShowingFileOf(c.ws, shape)
        : const <(int, String)>[];
    return FutureBuilder<String>(
      // The description comes from GStreamer's discoverer
      key: ValueKey(n.id),
      future: can && open ? mediaInfoFor(c.ws, n.id) : null,
      builder: (context, info) => ShelfFooter(
        preview:
            n.disk &&
                (n.g == AppGlyphs.audio ||
                    n.g == AppGlyphs.video &&
                        (info.data ?? '×').isNotEmpty &&
                        !(info.data ?? '×').contains('×'))
            ? _Listen(n, media)
            : FileArt(n, media),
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
        done: !can && layer == null,
        doneLabel: 'Folder', // Only folders and placeable files are listed, so what cannot be placed is a folder.
        fresh: can && !aimsMedia && !fills && !swaps, // Placing creates a new layer, filling or replacing acts on the selected one.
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
                    'All ${all.length}',
                    style: TextStyles.name(Grey.g91).bold,
                  ),
                ),
              )
            : null,
        lasts: fills || swaps
            ? null
            : switch (fileKind) {
                'image' || 'picture' => _StillSeconds(c, media),
                'video' || 'film' || 'sound' when open => _FilmRange(
                  c,
                  media,
                  n.id,
                  mediaLengthOf(c.ws, n.id),
                ),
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

/// Chooses how long a still image lasts before it is placed, like the ruler under a photo in Alight Motion.
/// The default is 2 seconds, and End lasts to the end of the project. The choice is remembered for the next still image.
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
          s == 0 ? 'End' : '${s % 1 == 0 ? s.round() : s} s',
          key: const ValueKey('media-still-seconds'),
          style: TextStyles.label(Grey.g91),
        ),
        step('more', 1),
      ],
    );
  }
}

/// Chooses which part of a video is used before it is placed, like the band under a video in Alight Motion.
/// The label shows the range in minutes and seconds. It is remembered for that file while the shelf is open.
class _FilmRange extends StatelessWidget {
  const _FilmRange(this.c, this.media, this.file, this.seconds);
  final ShelfContext c;
  final MediaController media;
  final String file;
  final Future<double> seconds;
  @override
  Widget build(BuildContext context) => FutureBuilder<double>(
    future: seconds,
    builder: (context, got) {
      final len = got.data ?? 0;
      if (len <= 0) return const SizedBox.shrink(); // Without a known length the whole video is used.
      final (a, b) = media.filmRanges[file] ?? (0.0, 1.0);
      final w = Shape.z(84);
      String t(double f) =>
          '${(f * len ~/ 60)}:${(f * len % 60).toStringAsFixed(1).padLeft(4, '0')}';
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('use', style: TextStyles.label(Grey.g56)),
          SizedBox(width: Shape.s(4)),
          MiniSlider(
            // The whole video is a dim track, and the part used is bright between the two handles.
            key: const ValueKey('media-film-range'),
            values: [a, b],
            width: w,
            step: .001,
            gap: .01,
            height: 10,
            groove: 4,
            fill: WindowTokens.accent,
            thumb: const Size(3, 10),
            thumbRadius: 1,
            inset: 0,
            cursor: MouseCursor.defer,
            onChanged: (v) =>
                c.set(() => media.filmRanges[file] = (v[0], v[1])),
          ),
          SizedBox(width: Shape.s(4)),
          Text(
            '${t(a)}–${t(b)}',
            key: const ValueKey('media-film-said'),
            style: TextStyles.label(Grey.g91),
          ),
        ],
      );
    },
  );
}

const _stillSteps = [
  0.5,
  1.0,
  2.0,
  3.0,
  5.0,
  10.0,
  0.0,
]; // Seconds. 0 means until the end of the project.

/// Plays a sound file before it is placed
/// afplay. Clicking again, or selecting another file, stops it.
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
    if (old.n.id != widget.n.id) _playing?.kill();
  }

  @override
  void dispose() {
    _playing?.kill();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Pressable(
    key: const ValueKey('media-listen'),
    onTap: _toggle,
    builder: (_, _) => Stack(
      fit: StackFit.expand,
      children: [
        FileArt(widget.n, widget.media),
        Center(
          child: Text(
            _playing == null ? '▶' : '■',
            style: TextStyles.name(Grey.g95),
          ),
        ),
      ],
    ),
  );
}
