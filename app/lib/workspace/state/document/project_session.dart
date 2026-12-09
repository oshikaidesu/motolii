// The engine calls a window makes to open, save, export and pack its project. The window holds a ProjectSession rather than
// the engine itself, so the panels keep no engine handle; the functions below take the window's controller, as the other
// state services do.
import 'dart:async' show unawaited;

import 'package:motolii/bridge/motolii.dart';
import 'package:motolii/bridge/motolii_moment.dart';
import 'package:motolii/bridge/motolii_questions.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/storage/project/window_settings.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

/// The engine a window has open. It is opened for a document, joined to the window's controller, and closed when another
/// document replaces it.
class ProjectSession {
  Motolii? _engine;

  /// The time of the engine's playhead in seconds, or 0 when none is open.
  double get now => _engine?.now ?? 0;

  /// Closes any engine left alive across a hot restart before opening a new one.
  static Future<void> releaseLeaked() => releaseLeakedStageEngine();

  /// Opens [doc] in the engine, creating it if it does not exist. False when the engine cannot open it.
  bool open(String doc) {
    if (_engine != null) close();
    _engine = Motolii.open(doc);
    if (_engine case final m?) {
      final saved = WindowFile.get('PlaybackLoop');
      if (saved != null) m.looping = saved == 'true';
    }
    return _engine != null;
  }

  /// Stops Flutter stage textures first, then closes the engine once the host has detached its texture.
  void close() {
    final e = _engine;
    _engine = null;
    if (e == null) return;
    unawaited(
      stopStageTextures(e.handle.address)
          .catchError((Object _) {})
          .whenComplete(() => e.close()),
    );
  }

  /// Stops Flutter stage textures first, then closes the engine cleanly (used on project switch & hot restart).
  Future<void> closeAsync() async {
    final e = _engine;
    _engine = null;
    if (e == null) return;
    await stopStageTextures(e.handle.address);
    await e.closeAsync();
  }

  /// Asks the engine to follow the elements as a project opens. It is sent before the controller is joined, so the
  /// controller does not wait for it, as before.
  void followOnOpen(WorkspaceController ws) =>
      ws.after(_engine!.later('follow_elements'));

  /// The id of the texture the stage draws the project on, or a negative number when there is none.
  Future<int> texture() => _engine!.texture();

  /// Connects [ws] to the engine that was opened, so it reads the document.
  void joinInto(WorkspaceController ws, {int? stageTexture}) =>
      ws.join(_engine!, stageTexture: stageTexture);

  /// Moves the engine's playhead to [seconds].
  void seek(double seconds) => _engine?.at(seconds);

  /// Saves the frame the project picture is drawn at to [png]. False if the engine refused it.
  bool keepPoster(String png) => _engine?.poster(png) ?? false;
}

/// The folder of the open project's engine library, the `libmotolii` the project was opened with.
String engineLibPath(WorkspaceController ws) => ws.inside?.libPath ?? '';

/// Exports the project as a video file at [mp4]. False if the engine did not write it.
Future<bool> exportVideoTo(WorkspaceController ws, String mp4) =>
    ws.inside?.exportVideo(mp4) ?? Future.value(false);

/// How far the current export has come, from 0 at the start to 1 at the last frame. Returns 0 when no export is
/// running. Safe to call from the UI thread while [exportVideoTo] runs; the engine updates it per frame.
double exportFractionOf(WorkspaceController ws) =>
    ws.inside?.exportFraction() ?? 0.0;

/// Asks the running export to bail out at the next frame boundary. [exportVideoTo] then resolves false and the
/// partial file on disk is removed.
void cancelExportOf(WorkspaceController ws) => ws.inside?.cancelExport();

/// Checks the video [film] for flashes that may cause seizures: each flash's start and end in seconds, or null if the
/// check could not run.
Future<List<(double, double)>?> flashesIn(WorkspaceController ws, String film) {
  final m = ws.inside;
  return m == null ? Future.value(null) : flashesOf(m.libPath, film);
}

/// Gathers the project and its media into [folder], under the name [name]. Returns how many files were gathered, or
/// a negative number when it failed.
int packProject(WorkspaceController ws, String folder, String name) =>
    ws.inside?.pack(folder, name) ?? -1;

/// Tells the engine the project's size is now [wide] by [high] pixels. The project is reopened when it does not fit.
int resizeProject(WorkspaceController ws, int wide, int high) =>
    ws.inside?.later('size', word: '$wide $high') ?? 0;

/// Sets the frame the project picture is drawn at to [seconds]. False if the engine refused it.
bool setProjectPoster(WorkspaceController ws, double seconds) =>
    ws.inside?.set(0, 'poster_at', seconds) ?? false;

/// Asks the engine to follow the elements again, after an element file was written over.
int followElements(WorkspaceController ws) =>
    ws.inside?.later('follow_elements') ?? 0;

/// Asks the engine to read the code file [file] again, after it was changed.
int codeChanged(WorkspaceController ws, String file) =>
    ws.inside?.later('code', word: file) ?? 0;

/// A saved project's size in pixels, length in seconds, and frame rate, read without opening it.
typedef ProjectFacts = ({int wide, int high, double seconds, double rate});

/// Reads facts and thumbnails for a list of projects in a single worker isolate.
Future<List<ProjectFacts?>> savedProjectFactsBatch(
  String lib,
  List<({String doc, String png})> items,
) => docFactsBatch(lib, items);
