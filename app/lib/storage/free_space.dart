// The free space of the disk a folder is on, as POSIX `df -Pk` reports it, or Windows' cmd dir.
import 'dart:io';

/// Parses the Available column (1024-byte blocks) from POSIX `df -Pk` output.
/// Matches the three numeric block columns before `<percent>%` so spaces in filesystem or mount paths do not shift indices.
int parseDfAvailableKilobytes(String output) {
  final lines = output
      .trim()
      .split('\n')
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty)
      .toList();
  if (lines.length < 2) {
    throw const FormatException('df output missing data row');
  }
  final match = RegExp(r'\s+(\d+)\s+(\d+)\s+(\d+)\s+\d+%(?:\s|$)')
      .firstMatch(lines.last);
  if (match == null) {
    throw FormatException('unexpected df output: ${lines.last}');
  }
  return int.parse(match.group(3)!);
}

/// The Available column of `df -Pk` for the disk holding [folder], in 1024-byte blocks. Throws when df fails.
/// On Windows: the last number of `dir`'s last line, the free bytes of its disk.
int freeKilobytesOn(String folder) {
  if (Platform.isWindows) {
    final last =
        (Process.runSync('cmd', [
                  '/c',
                  'dir',
                  '/-c',
                  folder.replaceAll('/', r'\'),
                ]).stdout
                as String)
            .trim()
            .split('\n')
            .last;
    return int.parse(RegExp(r'\d+').allMatches(last).last[0]!) ~/ 1024;
  }
  final res = Process.runSync('df', ['-Pk', folder]);
  if (res.exitCode != 0) {
    throw ProcessException(
      'df',
      ['-Pk', folder],
      '${res.stderr}',
      res.exitCode,
    );
  }
  return parseDfAvailableKilobytes(res.stdout as String);
}
