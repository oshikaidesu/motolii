// POSIX `df -Pk` available-space parsing, including paths and filesystems with spaces.
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/storage/io/free_space.dart';

void main() {
  test('parses standard POSIX df -Pk output', () {
    const out =
        'Filesystem   1024-blocks      Used Available Capacity  Mounted on\n'
        '/dev/disk3s5   971350180 658274908 300123456    69%    /System/Volumes/Data\n';
    expect(parseDfAvailableKilobytes(out), 300123456);
  });

  test('parses mount paths and filesystem names containing spaces and numbers', () {
    const out =
        'Filesystem           1024-blocks      Used Available Capacity  Mounted on\n'
        '//user@host/My Share   971350180 658274908 123456789    69%    /Volumes/100% Free Drive 1 2 3\n';
    expect(parseDfAvailableKilobytes(out), 123456789);
  });

  test('throws FormatException on empty or malformed output', () {
    expect(() => parseDfAvailableKilobytes(''), throwsFormatException);
    expect(
      () => parseDfAvailableKilobytes('header only\n'),
      throwsFormatException,
    );
    expect(
      () => parseDfAvailableKilobytes('header\nnot a valid row\n'),
      throwsFormatException,
    );
  });
}
