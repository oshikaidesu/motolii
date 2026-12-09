// The folder the home screen writes its project thumbnails into: made in the system's temporary folder, and removed
// again when the screen closes. Panels import this instead of dart:io.
import 'dart:io';

/// Makes a new folder in the system's temporary folder, and returns its path.
String makeThumbnailFolder() {
  final root = Directory.systemTemp;
  if (!root.existsSync()) root.createSync(recursive: true);
  return root.createTempSync('motolii_home').path;
}
