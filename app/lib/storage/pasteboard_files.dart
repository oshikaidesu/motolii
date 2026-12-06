// Reads file paths from the system clipboard (⌘V) and from drops onto the
// Flutter window. The native side (macos/Runner/PasteboardFiles.swift) does
// the pasteboard and NSView drag work; here we just call the channels.
import 'package:flutter/services.dart' show MethodChannel;

const _read = MethodChannel('motolii/pasteboard');
const _drops = MethodChannel('motolii/drops');

/// Payload delivered by a native macOS drop onto the window.
typedef DroppedPayload = ({
  List<String> paths,
  List<String> urls,
  double? x,
  double? y,
});

/// Optional consumer (e.g. the Agent pane) that intercepts drops landing inside
/// its bounds before the workspace places them as stage layers.
typedef DropInterceptor = bool Function(DroppedPayload payload);

DropInterceptor? _dropInterceptor;
final _dropInterceptors = <DropInterceptor>[];

/// Registers (or clears) a focused drop interceptor such as the Agent pane.
void setDropInterceptor(DropInterceptor? handler) {
  _dropInterceptor = handler;
}

/// Clears [handler] only if it is still the active drop interceptor, preventing
/// an older disposing pane from clobbering a newly mounted pane's registration.
void clearDropInterceptor(DropInterceptor handler) {
  if (_dropInterceptor == handler) _dropInterceptor = null;
}

/// Adds a drop interceptor (e.g. Media shelf favorite folder drops) checked
/// alongside any focused pane interceptor before falling through to stage drops.
void addDropInterceptor(DropInterceptor handler) {
  if (!_dropInterceptors.contains(handler)) _dropInterceptors.add(handler);
}

/// Removes a previously added drop interceptor.
void removeDropInterceptor(DropInterceptor handler) {
  _dropInterceptors.remove(handler);
}

/// File paths currently on the clipboard. An image on the clipboard is
/// written to a temp file first and that path is returned. Empty if the
/// clipboard holds neither files nor an image.
Future<List<String>> clipboardFilePaths() async {
  try {
    final raw = await _read.invokeMethod<List<Object?>>('read');
    return [
      for (final e in raw ?? const [])
        if (e is String) e,
    ];
  } catch (_) {
    return const [];
  }
}

/// Drains file paths opened via Finder double-click (`.motolii` / `.vism`)
/// before Dart listeners attached, and marks Dart ready for live open events.
Future<List<String>> drainOpenedFiles() async {
  try {
    final raw = await _read.invokeMethod<List<Object?>>('drainOpened');
    return [
      for (final e in raw ?? const [])
        if (e is String) e,
    ];
  } catch (_) {
    return const [];
  }
}

/// Calls [onPayload] with each drop's files, web URLs, and window coordinates.
/// If a registered [DropInterceptor] claims the drop, [onPayload] is skipped.
void onDroppedPayload(void Function(DroppedPayload payload)? onPayload) {
  if (onPayload == null) {
    _drops.setMethodCallHandler(null);
    return;
  }
  _drops.setMethodCallHandler((call) async {
    if (call.method != 'paths') return;
    final args = call.arguments;
    if (args is! Map) return;
    final rawPaths = args['paths'];
    final rawUrls = args['urls'];
    final payload = (
      paths: [
        if (rawPaths is List)
          for (final e in rawPaths)
            if (e is String) e,
      ],
      urls: [
        if (rawUrls is List)
          for (final e in rawUrls)
            if (e is String) e,
      ],
      x: args['x'] is num ? (args['x'] as num).toDouble() : null,
      y: args['y'] is num ? (args['y'] as num).toDouble() : null,
    );
    if (_dropInterceptor?.call(payload) ?? false) return;
    for (final fn in List<DropInterceptor>.of(_dropInterceptors)) {
      if (fn(payload)) return;
    }
    onPayload(payload);
  });
}

/// Legacy wrapper for callers that only need dropped file paths.
void onDroppedFiles(void Function(List<String> paths) onPaths) {
  onDroppedPayload((p) {
    if (p.paths.isNotEmpty) onPaths(p.paths);
  });
}
