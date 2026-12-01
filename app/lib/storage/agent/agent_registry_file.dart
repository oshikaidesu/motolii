// The agent registry as it is had: downloaded, and kept on disk so that the list opens offline.
import 'dart:io';

import 'package:motolii/storage/json_file.dart' show fileKeep;
import 'package:motolii/storage/safe_http.dart' show fetchBoundedText;

/// The registry's text: downloaded from [url] (kept at [keptPath] when it arrives), else the kept copy, else null.
Future<String?> registryText(String url, String keptPath) async {
  final kept = File(keptPath);
  String? text;
  final uri = Uri.tryParse(url.trim());
  if (uri != null) {
    text = await fetchBoundedText(
      uri,
      maxBytes: 2 * 1024 * 1024,
      timeout: const Duration(seconds: 8),
      httpsOnly: true,
    );
    if (text != null) {
      fileKeep(kept, text);
    }
  }
  if (text == null) {
    try {
      if (kept.existsSync()) text = kept.readAsStringSync();
    } catch (_) {}
  }
  return text;
}
