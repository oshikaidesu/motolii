// The free space of the disk a folder is on, via Win32 GetDiskFreeSpaceExW on Windows
// and POSIX `df -Pk --` on macOS/Linux.
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

typedef _GetDiskFreeSpaceExWNative = Int32 Function(
  Pointer<Utf16> lpDirectoryName,
  Pointer<Uint64> lpFreeBytesAvailableToCaller,
  Pointer<Uint64> lpTotalNumberOfBytes,
  Pointer<Uint64> lpTotalNumberOfFreeBytes,
);
typedef _GetDiskFreeSpaceExWDart = int Function(
  Pointer<Utf16> lpDirectoryName,
  Pointer<Uint64> lpFreeBytesAvailableToCaller,
  Pointer<Uint64> lpTotalNumberOfBytes,
  Pointer<Uint64> lpTotalNumberOfFreeBytes,
);

int _windowsFreeKilobytesOn(String folder) {
  final k32 = DynamicLibrary.open('kernel32.dll');
  final fn = k32
      .lookupFunction<_GetDiskFreeSpaceExWNative, _GetDiskFreeSpaceExWDart>(
        'GetDiskFreeSpaceExW',
      );
  final pathPtr = folder.replaceAll('/', r'\').toNativeUtf16();
  final availPtr = calloc<Uint64>();
  final totalPtr = calloc<Uint64>();
  final freePtr = calloc<Uint64>();
  try {
    final ok = fn(pathPtr, availPtr, totalPtr, freePtr);
    if (ok == 0) {
      throw FileSystemException('GetDiskFreeSpaceExW failed', folder);
    }
    return availPtr.value ~/ 1024;
  } finally {
    calloc.free(pathPtr);
    calloc.free(availPtr);
    calloc.free(totalPtr);
    calloc.free(freePtr);
  }
}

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

/// Available disk space for [folder] in 1024-byte blocks. Throws on OS failure.
int freeKilobytesOn(String folder) {
  if (Platform.isWindows) {
    return _windowsFreeKilobytesOn(folder);
  }
  final res = Process.runSync('df', ['-Pk', '--', folder]);
  if (res.exitCode != 0) {
    throw ProcessException(
      'df',
      ['-Pk', '--', folder],
      '${res.stderr}',
      res.exitCode,
    );
  }
  return parseDfAvailableKilobytes(res.stdout as String);
}

/// Available disk space for [folder] in 1024-byte blocks without blocking the UI thread.
Future<int> freeKilobytesOnAsync(String folder) async {
  if (Platform.isWindows) {
    return Isolate.run(() => _windowsFreeKilobytesOn(folder));
  }
  final res = await Process.run('df', ['-Pk', '--', folder]);
  if (res.exitCode != 0) {
    throw ProcessException(
      'df',
      ['-Pk', '--', folder],
      '${res.stderr}',
      res.exitCode,
    );
  }
  return parseDfAvailableKilobytes(res.stdout as String);
}
