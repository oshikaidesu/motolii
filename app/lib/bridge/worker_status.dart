// Status and runtime control of sandboxed external workers (Blender, Dawn WebGPU, Python).
import 'dart:convert' show jsonDecode;
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

import 'package:motolii/bridge/engine_paths.dart'
    show bundledEngineLibrary, libraryExtension, motoliiDir;
import 'package:motolii/bridge/motolii_bindings.dart' as c;
import 'package:motolii/storage/window_settings.dart' show WindowFile;

class WorkerStatus {
  const WorkerStatus({
    required this.id,
    required this.extensions,
    required this.env,
    required this.multiplex,
    required this.executable,
    required this.overridePath,
    required this.available,
    required this.active,
    required this.pids,
  });

  final String id;
  final List<String> extensions;
  final String env;
  final bool multiplex;
  final String executable;
  final String overridePath;
  final bool available;
  final int active;
  final List<int> pids;

  String get displayName => switch (id) {
    'blender' => 'Blender',
    'dawn_webgpu' => 'Dawn WebGPU (Node)',
    'python' => 'Python',
    _ => id,
  };

  bool get isRunning => active > 0;

  static WorkerStatus fromJson(Map<String, dynamic> j) {
    final state = (j['state'] as String?) ?? '';
    final exe = (j['executable'] as String?) ?? '';
    final active = ((j['activeCount'] ?? j['active']) as num?)?.toInt() ?? 0;
    final available =
        (j['available'] as bool?) ?? (state != 'missing' && exe.isNotEmpty);
    return WorkerStatus(
      id: (j['id'] as String?) ?? '',
      extensions: [
        for (final e in (j['extensions'] as List? ?? const [])) '$e',
      ],
      env: (j['env'] as String?) ?? '',
      multiplex: (j['multiplex'] as bool?) ?? false,
      executable: exe,
      overridePath: (j['override'] as String?) ?? '',
      available: available,
      active: active,
      pids: [
        for (final p in (j['pids'] as List? ?? const []))
          if (p is num) p.toInt(),
      ],
    );
  }
}

abstract class WorkerStatusBackend {
  List<WorkerStatus> list();
  int stop(String runnerId);
  bool setPath(String runnerId, String exePath);
}

class ExternalWorkers {
  ExternalWorkers._();

  static c.MotoliiBindings? _bindings;
  static bool _triedOpen = false;
  static bool _syncedSaved = false;

  @visibleForTesting
  static WorkerStatusBackend? testBackend;

  static c.MotoliiBindings? _ensureBindings() {
    if (_triedOpen) return _bindings;
    _triedOpen = true;
    final path =
        bundledEngineLibrary ?? '$motoliiDir/out/libmotolii.$libraryExtension';
    if (!File(path).existsSync()) return null;
    try {
      _bindings = c.MotoliiBindings(DynamicLibrary.open(path));
    } catch (_) {
      _bindings = null;
    }
    return _bindings;
  }

  /// Applies saved per-worker executable overrides from WindowFile to the engine once.
  static void syncSavedOverrides() {
    if (_syncedSaved || testBackend != null) return;
    _syncedSaved = true;
    final b = _ensureBindings();
    if (b == null) return;
    for (final w in list()) {
      final saved = WindowFile.get('WorkerPath:${w.id}') ?? '';
      if (saved.isNotEmpty && saved != w.overridePath) {
        using((a) {
          b.motolii_worker_set_path(
            w.id.toNativeUtf8(allocator: a),
            saved.toNativeUtf8(allocator: a),
          );
        });
      }
    }
  }

  static List<WorkerStatus> list() {
    if (testBackend case final fake?) return fake.list();
    final b = _ensureBindings();
    if (b == null) return const [];
    try {
      final raw = b.motolii_workers_status().toDartString();
      if (raw.isEmpty) return const [];
      final decoded = jsonDecode(raw);
      final List<dynamic>? items = switch (decoded) {
        final List<dynamic> list => list,
        final Map<String, dynamic> map when map['workers'] is List =>
          map['workers'] as List<dynamic>,
        _ => null,
      };
      if (items == null) return const [];
      return [
        for (final item in items)
          if (item is Map<String, dynamic>) WorkerStatus.fromJson(item),
      ];
    } catch (_) {
      return const [];
    }
  }

  static int stop(String runnerId) {
    if (testBackend case final fake?) return fake.stop(runnerId);
    final b = _ensureBindings();
    if (b == null) return 0;
    return using(
      (a) => b.motolii_worker_stop(runnerId.toNativeUtf8(allocator: a)),
    );
  }

  static bool setPath(String runnerId, String exePath) {
    final trimmed = exePath.trim();
    WindowFile.set('WorkerPath:$runnerId', trimmed);
    if (testBackend case final fake?) return fake.setPath(runnerId, trimmed);
    final b = _ensureBindings();
    if (b == null) return false;
    return using(
          (a) => b.motolii_worker_set_path(
            runnerId.toNativeUtf8(allocator: a),
            trimmed.toNativeUtf8(allocator: a),
          ),
        ) !=
        0;
  }
}
