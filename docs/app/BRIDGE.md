# App ↔ Engine Bridge Contract

Contract between Flutter (`app/`) and C++ (`engine/`, via `engine/entry/motolii.h`).

## Invariants

1. **App never blocks on the engine.** No call waits synchronously on an engine lock from the UI thread.
2. **No engine calls inside `build()`.** Only `app/lib/bridge/`, `app/lib/main.dart`, and `app/lib/workspace/state/` hold the engine handle. Enforced by `ast-grep` rules (`app/tool/rules/import_engine.yml`, `import_disk.yml`, `engine_only_in_state.yml`).
3. **Two immutable, versioned snapshots** built on the render thread and swapped whole:
   - **Document snapshot** (changes on project edits): layer list, per-layer metadata/cards/effects/keys/resting values, project settings, and shared tables. Unchanged layers preserve object identity (`identical`).
   - **Time snapshot** (changes every rendered frame): flat triple-buffered float array read lock-free (`motolii_time_numbers`, `engine/base/triple_buffer.h`) for time, bounds, visible transforms, and render/GPU timings, plus delta JSON detail for selected/watched layers (moving values, points, handles).
4. **One notification channel (`NativeApi.postCObject`):** The engine posts snapshot version notices to a single Dart port (`app/lib/bridge/motolii.dart`). Posting to a closed port fails safely so hot-restart orphans shut down cleanly (never use `NativeCallable` across isolate lifetimes). Multiple notices within one frame coalesce.
5. **Fine-grained listeners:** `WorkspaceController` splits state into targeted `ValueNotifier`s (`document`, `structure`, per-layer, `frame`, UI-only state); no catch-all `notifyListeners`.
   - Number-only edits emit `WorkspaceAspect.document`; structural edits (name/card/range/layer/size/length) also emit `WorkspaceAspect.structure`.
6. **Fire-and-forget writes:** Writes enqueue asynchronously and return immediately; newest write to the same `(layer, property)` coalesces. Inspector holds settled user input until the matching step returns (`InspectorEdits.whenTaken`, `app/lib/inspector/inspector_sync.dart`).
7. **Long/off-time queries return `Future`:** Never awaited in `build()`; only the requesting widget rebuilds on completion.
8. **Startup & shelf data:** Bundled/user shelf discovery runs off the UI thread once at startup; user folder (`$MOTOLII_OWN`) is watched for live hot-reload. Effect preview tiles render in a background isolate into `~/Library/Caches/Motolii/tiles/` (driven by `app/lib/workspace/state/extensions/tiles/effect_tiles.dart` and `visual_sensitivity.dart`).
9. **UI owns playhead, selection, and zoom** and sends them to the engine as writes.
10. **Watchdog must stay 0:** `brokenCount` (`app/lib/bridge/motolii_watch.dart`) and `SnapshotWatch` (`app/lib/bridge/snapshot_watch.dart`) flag any UI-thread wait > 2 ms or over-budget snapshot read.

## Incremental delta protocol

- **Engine side (`engine/entry/snapshot.h`, `engine/base/json_parts.h`):** Tracks per-part versions and returns only parts newer than the app's version (`null` when removed; `-1` for initial full read). SQLite's undo changeset (`doc_note`, `engine/document/undo.cpp`) decides whether a layer rebuilds numbers only or full cards/structure (`motolii_shaping`).
- **App side (`app/lib/bridge/snapshot_parts.dart`, `app/lib/workspace/state/project_reader.dart`):** `snapshotOf` decodes bytes, `merged` overlays deltas immutably, `parsedOnce` parses each changed part once, and `ProjectReader` rebuilds only `layersTaken` (cost scales with what changed, not layer count).
