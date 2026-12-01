// What the Media shelf asks of the engine: what a file makes, the files the layers use, a file's length and info, and
// placing files, levels and timesheets as layers, and replacing what a layer shows.
import 'dart:async';

import 'package:motolii/bridge/motolii.dart' show mediaInfoOf, mediaSecondsOf;
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/bridge/motolii_questions.dart';
import 'package:motolii/bridge/motolii_shelves.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

typedef SheetColumn = ({
  String name,
  List<(int, int)> keys,
  List<(int, String)>? drawings,
});

String mediaKindOf(WorkspaceController ws, String file) =>
    ws.inside?.kindOf(file) ?? '';

Future<String?> mediaThumbnail(
  WorkspaceController ws,
  String film,
  int step,
  int steps,
) => ws.inside?.thumbnailAt(film, step, steps) ?? Future.value(null);

Future<String> mediaInfoFor(WorkspaceController ws, String file) {
  final m = ws.inside;
  return m == null ? Future.value('') : mediaInfoOf(m.libPath, file);
}

Future<double> mediaLengthOf(WorkspaceController ws, String file) {
  final m = ws.inside;
  return m == null ? Future.value(0.0) : mediaSecondsOf(m.libPath, file);
}

Future<List<double>> mediaLengthsOf(
  WorkspaceController ws,
  List<String> files,
) => Future.wait([for (final f in files) mediaLengthOf(ws, f)]);

Map<String, int> filesOfLayers(WorkspaceController ws) {
  final m = ws.inside;
  if (m == null) return const {};
  return {
    for (final l in ws.layers.reversed)
      if (m.word(l.id, 'file') case final f
          when f.isNotEmpty &&
              !const {
                'behaviour',
                'camera',
                'light',
              }.contains(m.word(l.id, 'kind')))
        m.whole(f): l.id,
  };
}

List<(int, String)> layersShowingFileOf(WorkspaceController ws, int shape) {
  final m = ws.inside;
  if (m == null) return const [];
  final file = m.whole(m.word(shape, 'file'));
  return [
    for (final t in m.layers)
      for (final w in const ['file', 'fill_media'])
        if (m.word(t, w) case final f when f.isNotEmpty && m.whole(f) == file)
          (t, w),
  ];
}

void layFilesInOrder(
  WorkspaceController ws,
  List<String> files,
  List<double> lengths,
  List<bool> fits, {
  required void Function(String file, String why) refused,
  required void Function(List<int> placed) placed,
}) {
  final m = ws.inside;
  if (m == null || files.isEmpty) return;
  m.later('together', number: 1);
  final made = <Future<int>>[];
  for (final (i, f) in files.indexed) {
    final asked = Completer<int>();
    ws.after(m.later('add', word: f), (done, why) {
      if (done) return;
      refused(f, why);
      asked.complete(0);
    }, asked.complete);
    if (fits[i]) m.later('fit', layer: -1, word: 'fit');
    if (lengths[i] > 0) {
      m.later(
        'set',
        layer: -1,
        name: 'duration',
        number: lengths[i],
      ); // Applies to the layer just added.
    }
    made.add(asked.future);
  }
  ws.after(m.later('together'));
  Future.wait(made).then((ids) {
    if (!identical(ws.inside, m) || m.isClosed) return;
    final all = [
      for (final i in ids)
        if (i > 0) i,
    ];
    if (all.length > 1 && lengths.every((s) => s > 0)) {
      ws.after(
        m.later('time_align', word: 'stagger ${all.join(' ')}'),
        (_, _) => ws.reread(),
      );
    }
    placed(all);
  });
}

void placeLevel(
  WorkspaceController ws,
  List<(int, String)> drawings,
  double from, {
  required void Function(String file, String why) refused,
}) {
  final m = ws.inside;
  if (m == null || drawings.isEmpty) return;
  final first = drawings.first.$1;
  m.later('together', number: 1);
  ws.after(m.later('add', word: drawings.first.$2), (done, why) {
    if (!done) refused(drawings.first.$2, why);
  }, (made) => ws.select(made));
  m.later('fit', layer: -1, word: 'fit');
  m.later(
    'set',
    layer: -1,
    name: 'duration',
    number: (drawings.last.$1 - first + 1) / 24,
  );
  for (final (n, _) in drawings) {
    final at = '${from + (n - first) / 24}';
    m.later('key', layer: -1, name: 'cel', word: at, number: n.toDouble());
    m.later(
      'easing',
      layer: -1,
      name: 'cel',
      number: double.parse(at),
      word: 'hold',
    );
  }
  ws.after(m.later('together'), (_, _) => ws.reread());
}

void placeFileLayer(
  WorkspaceController ws, {
  required String file,
  required String verb,
  required bool fit,
  required double? stillSeconds,
  required (double, double)? cut,
  required void Function(bool done, String why) settled,
}) {
  final m = ws.inside;
  if (m == null) return;
  void place({double? cutLen}) {
    // Re-check that the same engine is still attached after awaiting mediaSecondsOf.
    if (!identical(ws.inside, m)) return;
    final grouped = stillSeconds != null || cut != null || fit;
    if (grouped) {
      m.later(
        'together',
        number: 1,
      ); // Adding, fitting and setting the length are one undo step.
    }
    ws.after(m.later(verb, word: file), settled, (made) => ws.select(made));
    if (fit) m.later('fit', layer: -1, word: 'fit');
    if (stillSeconds case final seconds?) {
      m.later(
        'set',
        layer: -1,
        name: 'duration',
        number: seconds,
      ); // Applies to the layer just added.
    }
    if (cut case (final a, final b)) {
      final len = cutLen ?? 0.0;
      m.later('set', layer: -1, name: 'begin', number: a * len);
      m.later('set', layer: -1, name: 'duration', number: (b - a) * len);
    }
    if (grouped) {
      ws.after(m.later('together'), (_, _) => ws.reread());
    }
  }

  if (cut != null) {
    // Await GStreamer duration before opening a `together` transaction so no undo group spans an async gap.
    mediaSecondsOf(
      m.libPath,
      file,
    ).then((len) => place(cutLen: len), onError: (_, _) => place(cutLen: 0.0));
  } else {
    place();
  }
}

Future<List<int>> layOutSheet(
  WorkspaceController ws, {
  required double from,
  required int frames,
  required List<SheetColumn> columns,
}) async {
  final m = ws.inside;
  if (m == null) return const [];
  final made = <Future<int>>[];
  m.later('together', number: 1);
  for (final column in columns) {
    if (column.drawings case final drawings? when drawings.isNotEmpty) {
      final asked = Completer<int>();
      ws.after(m.later('add', word: drawings.first.$2), (done, why) {
        if (!done) asked.complete(0);
      }, asked.complete);
      m.later('fit', layer: -1, word: 'fit');
      m.later('say', layer: -1, name: 'name', word: column.name);
      m.later('set', layer: -1, name: 'duration', number: frames / 24);
      for (final (f, n) in column.keys) {
        final at = '${from + f / 24}';
        m.later('key', layer: -1, name: 'cel', word: at, number: n.toDouble());
        m.later(
          'easing',
          layer: -1,
          name: 'cel',
          number: double.parse(at),
          word: 'hold',
        );
      }
      made.add(asked.future);
    }
  }
  ws.after(m.later('together'), (_, _) => ws.reread());
  return [
    for (final i in await Future.wait(made))
      if (i > 0) i,
  ];
}

void replaceSourcesIn(
  WorkspaceController ws,
  List<(int, String)> all,
  String file, {
  required void Function(String why) refused,
}) {
  final m = ws.inside;
  if (m == null) return;
  m.later('together', number: 1);
  for (final (t, w) in all) {
    ws.after(m.later('say', layer: t, name: w, word: file), (done, why) {
      if (!done) refused(why);
    });
  }
  ws.after(m.later('together'), (_, _) => ws.reread());
}

void fillShapeWith(WorkspaceController ws, int shape, String file) {
  final m = ws.inside;
  if (m == null) return;
  ws.after(m.later('say', layer: shape, name: 'fill_media', word: file));
}

/// Applies a media file to an aimed stage/environment file parameter
/// (`hdr_file` or `background_media`), auto-selecting the matching `behind` mode.
void applyAimedMedia(
  WorkspaceController ws,
  int targetLayer,
  String prop,
  String file,
) {
  final m = ws.inside;
  if (m == null) return;
  m.later('together', number: 1);
  m.later('say', layer: targetLayer, name: prop, word: file);
  if (prop == 'background_media') {
    m.later('say', layer: targetLayer, name: 'behind', word: 'image');
  } else if (prop == 'hdr_file') {
    m.later('say', layer: targetLayer, name: 'behind', word: 'hdr');
  }
  ws.after(m.later('together'), (_, _) {
    ws.aim = null;
    ws.reread();
  });
}

void replaceLayerSource(
  WorkspaceController ws,
  int layer,
  String file, {
  required void Function(String why) refused,
}) {
  final m = ws.inside;
  if (m == null) return;
  ws.after(m.later('say', layer: layer, name: 'file', word: file), (done, why) {
    if (done) {
      ws.reread();
    } else {
      refused(why);
    }
  });
}
