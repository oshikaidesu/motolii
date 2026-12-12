// Plays a sound file with macOS's afplay, Linux's gst-play-1.0/ffplay/paplay,
// or Windows PowerShell MediaPlayer, for the Media shelf's preview before placement.
import 'dart:async' show unawaited;
import 'dart:io';

import 'package:motolii/storage/io/host_platform.dart' show resolveProgramPath;

class SoundPlay {
  SoundPlay._(this._process) {
    // Drain stdout/stderr so verbose player output never deadlocks 64 KiB pipe buffers.
    unawaited(_process.stdout.drain<void>().catchError((_) {}));
    unawaited(_process.stderr.drain<void>().catchError((_) {}));
  }
  final Process _process;

  /// Stops the sound.
  void kill() => _process.kill();

  /// Completes with the player's exit code when it ends, after a [kill] too.
  Future<int> get exitCode => _process.exitCode;
}

Future<SoundPlay> playSound(String path) async {
  final absPath = File(path).absolute.path;
  if (Platform.isMacOS) {
    final lower = absPath.toLowerCase();
    // macOS afplay does not decode Ogg/Opus/WebM/Matroska; fall back to ffplay/gst-play-1.0.
    const afplayUnsupported = ['.ogg', '.oga', '.opus', '.webm', '.mkv'];
    if (!afplayUnsupported.any(lower.endsWith)) {
      return SoundPlay._(await Process.start('afplay', [absPath]));
    }
    if (resolveProgramPath('ffplay') case final ffplay?) {
      return SoundPlay._(
        await Process.start(ffplay, [
          '-nodisp',
          '-autoexit',
          '-loglevel',
          'quiet',
          '-i',
          absPath,
        ]),
      );
    }
    if (resolveProgramPath('gst-play-1.0') case final gstPlay?) {
      return SoundPlay._(
        await Process.start(gstPlay, ['--no-interactive', '--', absPath]),
      );
    }
    return SoundPlay._(await Process.start('afplay', [absPath]));
  }
  if (Platform.isWindows) {
    return SoundPlay._(
      await Process.start(
        'powershell',
        [
          '-NoProfile',
          '-STA',
          '-Command',
          r'''
Add-Type -AssemblyName presentationCore
$p = New-Object System.Windows.Media.MediaPlayer
$p.Open([Uri]::new($env:MOTOLII_SOUND))
$p.Play()
$waited = 0
while (-not $p.NaturalDuration.HasTimeSpan -and $waited -lt 160) { Start-Sleep -Milliseconds 30; $waited++ }
if ($p.NaturalDuration.HasTimeSpan) {
  Start-Sleep -Milliseconds ([int]$p.NaturalDuration.TimeSpan.TotalMilliseconds + 50)
}
$p.Close()
''',
        ],
        environment: {'MOTOLII_SOUND': Uri.file(absPath).toString()},
      ),
    );
  }
  // Linux: prefer non-pipeline players so filenames containing `!` or `=` can
  // never inject GStreamer pipeline elements into gst-launch-1.0.
  if (resolveProgramPath('gst-play-1.0') case final gstPlay?) {
    return SoundPlay._(
      await Process.start(gstPlay, ['--no-interactive', '--', absPath]),
    );
  }
  if (resolveProgramPath('ffplay') case final ffplay?) {
    return SoundPlay._(
      await Process.start(ffplay, [
        '-nodisp',
        '-autoexit',
        '-loglevel',
        'quiet',
        '-i',
        absPath,
      ]),
    );
  }
  final paplay = resolveProgramPath('paplay') ?? 'paplay';
  return SoundPlay._(await Process.start(paplay, ['--', absPath]));
}
