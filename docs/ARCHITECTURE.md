# Architecture

Motolii pairs a Flutter desktop frontend (`app/`) with a C++ engine (`engine/`, built as `libmotolii.dylib`) over a single C FFI header (`engine/entry/motolii.h`). A single render thread owns the SQLite project and GPU device (Filament + ThorVG on shared Google Dawn WebGPU). Frames reach Flutter zero-copy via three IOSurface-backed `CVPixelBuffer`s.

> **For code structure, file listings, and call graphs:** query `codebase-memory-mcp` (`get_architecture`, `search_graph`, `trace_path`, `get_code_snippet`). `.cbmignore` scopes the graph to Motolii's own code (`app/`, `engine/`, `shelves/runners/`, `shelves/*.d.ts`). Keep this doc thin: boundaries, contracts, and entry symbols only.

## Core boundaries

1. **Compositing-first shared world:** External formats (WGSL, ISF, Shadertoy, TSL, p5.js, Three.js, AviUtl2, AE, CSS, SVG, Lottie) coexist in one Filament + Dawn world; integration choices (per-object IBL, shading, safety limits) remain user-selectable.
2. **Upstream runtimes own specs:** No `std::regex` shader/code rewriters in production C++. Use `glslang` (`engine/community/glsl/`), Dawn `Tint` (`engine/community/isf/wgsl_frontend.cpp`), QuickJS-ng, LuaJIT, Stylo, ThorVG, and `aexlo`.
3. **One narrow C++ ↔ Dart seam:** `app/` holds no authoritative project state and never touches GPU/SQLite. Every read/write crosses `engine/entry/motolii.h` (bound by `app/ffigen.yaml` → `app/lib/bridge/motolii_bindings.dart`).
4. **Terminology:** Follow After Effects, Filament, Flutter, and Blender, plus **Shelf** (left asset dock) and **Skin** (drop-in theme folder).

## Language & FFI seams

| Seam | Exact files | Ownership & threading contract |
|---|---|---|
| **Dart ↔ C++** (`dart:ffi`) | `engine/entry/motolii.h` → `app/lib/bridge/motolii_bindings.dart` → `app/lib/bridge/motolii.dart` | Single render thread (`engine/entry/render_thread.h`) owns SQLite + GPU. Async write queue + immutable snapshots ([`app/BRIDGE.md`](app/BRIDGE.md)). Zero-copy preview via `engine/stage/live.h` ↔ `app/macos/Runner/MainFlutterWindow.swift`. |
| **C++ ↔ Rust** (staticlib) | **Only** `engine/community/css/`: 3 headers (`css.h`, `svg.h`, `text.h`) ↔ `.rs` (`cargo build --locked`) | Plain C ABI (`*_new` / `*_at` / `*_free`, caller buffers). **Zero Rust→C++ callbacks**, **zero GPU/SQLite access**. Standalone: `cd engine/community/css && cargo test`. |
| **C++ ↔ Rust** (IPC) | `engine/base/worker_proc.h` (`ae_plugin.h`) ↔ `src/main.rs` (`aexlo`) | Out-of-process `motolii_ae_worker` over timed stdin/stdout RGBA8 pipe under shared `WorkerProc` OS sandbox; hard-kill teardown isolates native `.plugin`/`.aex` crashes. |
| **C++ ↔ JS / Lua** | `engine/community/quickjs/`, `engine/community/aviutl/`, `engine/community/worker/` | Per-script `JSRuntime`/`lua_State` with user-configurable limits ([`CODING.md`](CODING.md)); WebGPU/TSL runs via `shelves/runners/dawn_webgpu_runner.mjs` (`dawn.node` zero-copy `IOSurface`). |

## Reusable building-block map (check before writing new code)

Before writing a new control, overlay, gesture handler, card, or disk helper, look in these domain folders first:

| Need | Folder | Reusable entry points |
|---|---|---|
| **Buttons, chips, switches, number fields, search, headers** | `app/lib/widgets/primitives/` | `controls.dart` (`Pressable`, `Chip`, `Segmented`, `IconPress`), `number_field.dart`, `mini_slider.dart`, `search_field.dart`, `grid_columns.dart`, `panel_header.dart`, `tool_strip.dart` |
| **Modals, context menus, popovers, tooltips** | `app/lib/widgets/overlays/` | `modal_card.dart`, `context_menu.dart`, `more_menu.dart`, `tip.dart` |
| **Gestures, trackpad, text & IME guards** | `app/lib/widgets/gestures/` | `gestures.dart`, `two_finger_gestures.dart`, `text_gestures.dart`, `ime_guard.dart` |
| **Glyphs & painters** | `app/lib/widgets/painting/` | `app_glyphs.dart`, `glyphs.dart`, `paint_helpers.dart` |
| **Skinnable forms & JS Custom UI** | `app/lib/widgets/forms/`, `app/lib/widgets/custom_ui/` | `forms.dart`, `panel_renderer.dart`, `error_banner.dart` |
| **Inspector core, reusable controls & cards** | `app/lib/inspector/`, `controls/`, `cards/` | `values_card.dart`, `inspector_number_field.dart`, `controls/chooser.dart`, `noise_modulator.dart`, `parameter_grid.dart` |
| **App base utilities (pure Dart & host OS)** | `app/lib/base/` | `bounded_map.dart`, `host_platform.dart` |
| **Disk, project, media & shelf storage** | `app/lib/storage/{io,project,media,fonts,shelf,agent}/` | `io/disk.dart`, `io/open_in_host.dart`, `io/json_file.dart`, `project/project_files.dart`, `media/picture_files.dart` |
| **C++ engine shared base utilities** | `engine/base/` | `worker_proc.h`, `subprocess.h`, `color.h`, `hash.h`, `text_util.h`, `file_read.h`, `json.h`, `search_path.h` |

## Code Graph entry map

Start `search_graph` / `trace_path` from these root symbols instead of scanning folders:

| Domain | Start symbol / file | Design contract |
|---|---|---|
| **App root & state** | `Workspace` (`app/lib/workspace/workspace.dart`), `WorkspaceController` (`app/lib/workspace/state/workspace_controller.dart`) | [`app/README.md`](../app/README.md) |
| **App ↔ Engine FFI** | `Motolii` (`app/lib/bridge/motolii.dart`), `ProjectReader` (`app/lib/workspace/state/project_reader.dart`), `snapshot_update` (`engine/entry/snapshot.h`) | [`app/BRIDGE.md`](app/BRIDGE.md) |
| **Gestures & input** | `Gestures` (`app/lib/widgets/gestures/gestures.dart`), `Keymap` (`app/lib/workspace/commands/keymap.dart`) | [`app/GESTURES.md`](app/GESTURES.md) |
| **Document & undo** | `Doc` (`engine/document/document.h`), `doc_match` (`engine/document/match.cpp`), `doc_evaluate` (`engine/document/evaluate/evaluate.h`) | [`design/document_model.md`](design/document_model.md) |
| **Live 60fps drag & deps** | `DocHeld` / `doc_hold` (`engine/document/edit/hold.h`), `DocBuildDeps` (`engine/document/evaluate/evaluate.h`), `LiveEdit` (`app/lib/workspace/state/live_edit.dart`) | [`design/live_updates.md`](design/live_updates.md) |
| **GPU effect pipeline** | `StageFxCache` (`engine/stage/effects/screen_pool.h`), `wgsl_frontend.h`, `screen_fuse.cpp`, `layer_fx.cpp`, `dawn_pass.h` | [`design/effect_pipeline.md`](design/effect_pipeline.md) |
| **Inspector & param ranking** | `ValuesCard` (`app/lib/inspector/values_card.dart`), `ParamWeightAnalyzer` (`app/lib/workspace/state/extensions/tiles/param_weight_analyzer.dart`), `probeEffectSensitivity` (`app/lib/workspace/state/extensions/tiles/visual_sensitivity.dart`) | [`design/custom_panels.md`](design/custom_panels.md) |
| **Vism UI & packs** | `PanelTreeView` (`app/lib/widgets/custom_ui/panel_renderer.dart`), `doc_fx_steps_with_ids`, `shelves/motolii-ui.d.ts` | [`design/vism_pack.md`](design/vism_pack.md), [`design/custom_panels.md`](design/custom_panels.md) |
| **Expressions & AE** | `host_prelude.js`, `lottie_shim.js`, `script_reads.cpp`, `shelves/motolii-host.d.ts` | [`design/expression_host_api.md`](design/expression_host_api.md) |
| **Signals & Morph** | `doc_sample` / `doc_number` (`engine/document/evaluate/value_at.cpp`), `doc_key_word` (`engine/document/edit/keys_put.cpp`) | [`design/signals.md`](design/signals.md) |
| **Camera & Depth** | `doc_view_camera_of` (`engine/document/evaluate/camera.cpp`), `camera_gestures.dart`, `depth.dart` | [`design/camera_target_mode.md`](design/camera_target_mode.md) |
| **ACP & System-1 router** | `AcpChatSession` (`app/lib/workspace/agent/acp_chat_session.dart`), `MotoliiMcpBridge` (`app/lib/workspace/state/extensions/mcp/motolii_mcp_bridge.dart`) | [`design/acp_system1_routing.md`](design/acp_system1_routing.md) |
| **Shelves, packs & credits** | `doc_folders` (`engine/shelf/shelf_folders.h`), `motoliiShelves` (`app/lib/bridge/engine_paths.dart`), `ShelfMeta`, `writeCreditsFile` | [`design/effect_licences.md`](design/effect_licences.md), [`design/motoliipack.md`](design/motoliipack.md) |
| **Upstream patches & release** | `engine/deps/patches/`, `packaging/macos/bundle_app.sh`, `packaging/shelves_manifest.py` | [`design/release_and_delta_updates.md`](design/release_and_delta_updates.md), [`THIRD_PARTY_NOTICES.md`](../THIRD_PARTY_NOTICES.md) |
