// The notice (Notices): the one line the window tells the user, how long it stays, and an optional progress fraction.
import 'dart:async' show Timer;

import 'package:flutter/foundation.dart' show VoidCallback;

/// The one line of text the window tells the user, such as why a change was not taken. May also carry a progress
/// fraction from 0 to 1 that the top bar draws as a slim bar under the text (for exports and other long work).
class Notices {
  /// Creates it with no notice shown. [onChanged] is called when the text or the progress changes.
  Notices({required this._onChanged});

  final VoidCallback _onChanged;

  String? _notice;
  double? _progress;
  Timer? _noticeEnds;

  /// What clicking the notice does while it is shown. A time in it is a place to go to, like a YouTube timestamp.
  void Function()? noticeGo;

  /// The text shown, or null for none. Setting another text forgets [noticeGo] and [progress].
  /// While an active progress operation is running, ordinary non-progress messages are ignored unless
  /// cleared via [clearProgress] or [reset] so slow renders cannot lose their progress bar / cancel action.
  String? get notice => _notice;
  set notice(String? said) {
    if (said == _notice) return;
    if (_progress != null && said != null) return;
    _notice = said;
    _progress = null;
    noticeGo = null;
    _noticeEnds?.cancel();
    _noticeEnds = null;
    // Disappears after ten seconds like a Material snackbar, unless it ends in "…" (work still going on).
    if (said != null && !said.endsWith('…')) {
      _noticeEnds = Timer(const Duration(seconds: 10), () => notice = null);
    }
    _onChanged();
  }

  /// Updates an in-flight progress notice atomically without arming the 10-second auto-clear timer.
  void setProgress(String said, double fraction, {VoidCallback? onTap}) {
    _noticeEnds?.cancel();
    _noticeEnds = null;
    final clamped = fraction.clamp(0.0, 1.0);
    if (_notice == said && _progress == clamped && noticeGo == onTap) return;
    _notice = said;
    _progress = clamped;
    noticeGo = onTap;
    _onChanged();
  }

  /// Finishes an in-flight progress operation and replaces it with [finalNotice] (or clears if null).
  void finishProgress(String? finalNotice) {
    _progress = null;
    noticeGo = null;
    _notice = null;
    notice = finalNotice;
  }

  /// The progress fraction from 0 to 1, or null for no bar. The top bar draws a slim bar under [notice] when it is set.
  double? get progress => _progress;
  set progress(double? f) {
    if (f == _progress) return;
    _progress = f;
    if (f != null) {
      _noticeEnds?.cancel();
      _noticeEnds = null;
    }
    _onChanged();
  }

  /// Clears any active notice, progress bar, and pending auto-clear timer.
  void reset() {
    _noticeEnds?.cancel();
    _noticeEnds = null;
    final had = _notice != null || _progress != null || noticeGo != null;
    _notice = null;
    _progress = null;
    noticeGo = null;
    if (had) _onChanged();
  }

  /// Stops the timer that would clear the notice.
  void dispose() => _noticeEnds?.cancel();
}
