# Architecture

Technical overview of Motolii's codebase for contributors.

Motolii pairs a Flutter desktop frontend (`app/`) with a C++ engine (`engine/`, compiled as `libmotolii.dylib`) over a narrow C FFI surface (`engine/entry/motolii.h`). A single render thread in the engine owns both the project database (SQLite) and the GPU device. Filament — built from source with its WebGPU (Dawn) backend and Motolii patches — renders 3D scenes and composites layers, while ThorVG's WebGPU backend draws 2D vector art and text on the same Dawn device. GStreamer decodes video and audio, FFmpeg encodes exports, and finished frames reach Flutter zero-copy via IOSurface-backed `CVPixelBuffer`s.

### Core architectural boundaries

1. **Compositing-first shared world:** Motolii is a compositor, not a closed 3D suite. External creative formats (WGSL, ISF, Shadertoy, Three.js, p5.js, AviUtl2, After Effects, CSS, SVG, Lottie) coexist in the same Filament + Dawn world so they can interact (camera, lighting, physics, relations, masks, depth), while integration choices such as per-object environment maps, shading, and safety limits stay user-selectable.
2. **Delegate specification to upstream runtimes:** Language and shader semantics belong to their upstream specifications and runtimes (`glslang`, Dawn `Tint`, QuickJS-ng, LuaJIT, Stylo, ThorVG, `aexlo`). Production C++ engine code contains **zero `std::regex` shader/code rewriters** — shader preprocessing, AST reflection, and WGSL transforms go through `glslang` (`engine/community/glsl/`) and Dawn `Tint` (`engine/community/isf/wgsl_frontend.cpp`).
3. **One narrow C++ ↔ Dart seam:** `app/` holds no authoritative project state and never touches the GPU directly. Every read and write crosses the single C header `engine/entry/motolii.h` (auto-bound via `ffigen`), so Flutter contributors and C++ contributors can work independently on either side of the seam.

Terminology follows After Effects, Filament, Flutter, and Blender, with two Motolii-specific terms:
- **Shelf:** Left-dock asset tabs displaying bundled and user-supplied items (following Blender's Asset Shelf).
- **Skin:** A drop-in theme folder customizing UI colors, metrics, fonts, and SVG parts.

See [`design/renamed_words.md`](design/renamed_words.md) for historical symbol/name mappings.

## System overview

```mermaid
flowchart TB
  subgraph App["App (app/, Flutter, macOS)"]
    UI["Timeline, Inspector, Shelves"]
    FFI["bridge/motolii.dart (dart:ffi)"]
  end
  subgraph Engine["Engine (engine/, libmotolii.dylib)"]
    API["entry/motolii.h (C API)"]
    Thread["entry/render_thread.h (single render thread owning project + GPU)"]
    Doc["document/ (SQLite project, undo)"]
    Render["stage/render, stage/canvas (frame rendering)"]
    FX["stage/effects, community/ (effects & plugins)"]
    Script["community/quickjs, aviutl (QuickJS-ng, LuaJIT)"]
  end
  subgraph Libs["Libraries"]
    Filament["Filament 1.77.2 (WebGPU backend, patched)"]
    ThorVG["ThorVG (WebGPU backend, patched)"]
    Dawn["Dawn (WebGPU)"]
    Gst["GStreamer (media decode & audio playback)"]
    FF["FFmpeg (video/image export)"]
    SQLite["SQLite"]
  end
  UI --> FFI --> API --> Thread
  Thread --> Doc --> SQLite
  Thread --> Render --> Filament --> Dawn
  Render --> ThorVG --> Dawn
  Thread --> FX
  Thread --> Script
  Render --> Gst
  Render --> FF
  Render -- "3 IOSurface CVPixelBuffers (zero-copy)" --> UI
```

## Process & module boundaries

| Boundary | Location | Contract |
|---|---|---|
| App entry | `app/lib/main.dart` → `app/lib/workspace/workspace.dart` (`Workspace`) and `app/lib/workspace/state/workspace_controller.dart` (`WorkspaceController`) | See [`app/README.md`](../app/README.md). Custom panels register through `Workspace`'s `extra` `Pane` list. |
| App ↔ Engine FFI | `engine/entry/motolii.h` (~490 lines); Dart bindings in `app/lib/bridge/motolii.dart` and ffigen-generated `motolii_bindings.dart` | The UI holds no authoritative project state. All reads and writes go through the C API ([`app/BRIDGE.md`](app/BRIDGE.md)). |
| Render thread | `engine/entry/render_thread.h` | Only the render thread touches the SQLite project and GPU. Writes enqueue asynchronously and return immediately; reads consume immutable snapshots built on the render thread ([`app/BRIDGE.md`](app/BRIDGE.md) rules 1, 3, 6). |
| Zero-copy preview frames | `engine/stage/live.h` | Renders into three IOSurface-backed `CVPixelBuffer`s imported into Dawn as Filament render targets and exposed to Flutter as an external texture (`app/macos/Runner/MainFlutterWindow.swift`). |
| Upstream patches | `engine/deps/patches/<library>/` | Third-party dependencies are never edited in place; pinned versions are fetched and patched at build time ([`THIRD_PARTY_NOTICES.md`](../THIRD_PARTY_NOTICES.md) §2). |

## Language & FFI boundaries

Motolii combines Dart (Flutter), C++/Objective-C++, Rust, JavaScript (QuickJS-ng), and Lua (LuaJIT), **but every cross-language seam is confined to a small, explicit file set with plain C ABIs or process pipes**. There are no hidden callbacks across languages and no shared mutable state across FFI boundaries.

| Boundary | Exact seam files | Build / link | Ownership & threading rules |
|---|---|---|---|
| **Dart ↔ C++** (`dart:ffi`) | `engine/entry/motolii.h` → auto-generated `app/lib/bridge/motolii_bindings.dart` (`app/ffigen.yaml`) → `app/lib/bridge/motolii.dart` | Dynamic library `libmotolii.dylib`. Regenerate Dart bindings with `cd app && dart run ffigen --config ffigen.yaml` (never hand-edit `motolii_bindings.dart`). | Dart holds no GPU or SQLite handles. Writes enqueue onto the single render thread (`engine/entry/render_thread.h`); reads take immutable snapshots. Preview frames cross zero-copy via IOSurface-backed `CVPixelBuffer`s (`engine/stage/live.h` ↔ `app/macos/Runner/MainFlutterWindow.swift`). |
| **C++ ↔ Rust (in-process staticlib)** | **Only** `engine/community/css/`: 4 C headers (`css.h`, `svg.h`, `text.h`, `sys_load.h`) declaring all **22 `extern "C"` functions** implemented in `css.rs`, `svg.rs`, `text.rs`, `sys_load.rs`. | Cargo crate `engine/community/css/Cargo.toml` imported by CMake via **Corrosion** (`CRATE_TYPES staticlib LOCKED`, pinned `Cargo.lock`, patched Stylo from `engine/deps/stylo.sh`). Linked statically as layer-0 module `motolii_community_css`. | Plain C ABI (`const char*`, `float*`, `double*`, opaque `MotoliiCss*` / `MotoliiCssGroup*` / `MotoliiSvg*` / `MotoliiText*`). Strict `*_new` → `*_at` / getters → `*_free` ownership; flat caller-allocated buffers for arrays/strings; borrowed pointers (`motolii_svg_at`, `motolii_text_path`) remain valid until the next call or `*_free`. **Zero Rust callbacks into C++** and **zero GPU/SQLite access**. |
| **C++ ↔ Rust (out-of-process IPC)** | `engine/community/after_effects_plugin/ae_worker_proc.h` (C++) ↔ `engine/community/after_effects_plugin/src/main.rs` (Rust + `aexlo`) | Standalone binary `engine/out/motolii_ae_worker` built by `engine/deps/aexlo.sh` (`engine/community/after_effects_plugin/Cargo.toml`). **Not linked into `libmotolii.dylib`** (no in-process FFI). | Timed binary stdin/stdout pipe IPC with hard-kill teardown. Raw RGBA8 pixel buffers cross the pipe so crashing or hanging native `.plugin`/`.aex` binaries cannot take down Motolii. |
| **C++ ↔ JavaScript** (QuickJS-ng) | Confined to `engine/community/quickjs/` and adapters built on it (`script_runner/`, `p5js/`, `three/`, `after_effects/`, `hydra/`, `playcanvas/`). | Standard QuickJS-ng C API linked into `motolii_community_quickjs`. | Isolated per-script `JSRuntime` / `JSContext` with user-configurable `--memory_limit_mb` and `--timeout_ms` directives ([`CODING.md`](CODING.md)). |
| **C++ ↔ Lua** (LuaJIT) | Confined to `engine/community/aviutl/` (`aviutl_run.cpp`, `aviutl_obj*.cpp`). | Standard LuaJIT C API linked into `motolii_community_aviutl`. | Per-script `lua_State` exposing AviUtl2 `obj` APIs; embedded HLSL compiles via `glslang` → SPIR-V → Dawn `Tint` → WGSL. |

### Inside the Rust staticlib boundary (`engine/community/css/`)

`engine/community/css/` is the **only** Rust crate linked into `libmotolii.dylib`. Every exported symbol has a matching C header in that folder:

| Header / Rust source | Exported C symbols | Purpose |
|---|---|---|
| `css.h` / `css.rs` | `motolii_css_new`, `motolii_css_letters`, `motolii_css_at`, `motolii_css_free`, `motolii_css_group_new`, `motolii_css_group_at`, `motolii_css_group_free` | Evaluates CSS `@keyframes` and Flexbox/Grid layouts via Blitz + Firefox Stylo, writing flat `double*` transform arrays into caller buffers. |
| `svg.h` / `svg.rs` | `motolii_svg_new`, `motolii_svg_at`, `motolii_svg_free` | Evaluates CSS animations inside an SVG and returns animated SVG text for ThorVG to draw. |
| `text.h` / `text.rs` | `motolii_text_new`, `motolii_text_path`, `motolii_text_lines`, `motolii_text_letters`, `motolii_text_colors`, `motolii_text_font`, `motolii_text_free`, `motolii_font_meta_read`, `motolii_font_lacks_read`, `motolii_font_tags_read`, `motolii_text_classes_read` | Rich text layout, OpenType shaping, glyph outlines, font metadata, and Unicode segmentation via Blitz, Parley, HarfRust, skrifa, and ICU4X. |
| `sys_load.h` / `sys_load.rs` | `motolii_sys_load_raw` | Cross-platform process CPU, busiest-core CPU, and system RAM percentages via `sysinfo` (called only from `engine/entry/window.cpp`). |

Contributors working on Flutter UI (`app/`) or C++ rendering/effects (`engine/stage/`, `engine/document/`) never need to touch Rust unless changing one of those 4 headers; conversely, Rust changes in `engine/community/css/` can be tested standalone with `cd engine/community/css && cargo test`.

## Rendering pipeline

- **Filament v1.77.2** is compiled from source with the WebGPU (Dawn) backend (`engine/deps/filament.sh`). Patches under `engine/deps/patches/filament/`:
  - `filament_dawn_compute.patch`: adds a compute dispatch entry point, exposes the Dawn device, and adds `Texture::Builder::import` for external textures.
  - `filament_webgpu_viewport.patch` & `filament_webgpu_depth_fragment.patch`: align Filament's viewport origin with WebGPU's top-left origin and adjust WebGPU pipeline cache depth/fragment state.
  - `engine/deps/patches/glslang/glslang_hlsl.patch`: enables glslang's HLSL frontend required by AviUtl2 shaders.
- **ThorVG** runs its WebGPU engine on Filament's shared Dawn device (`engine/deps/thorvg.sh`, `engine/gpu/thorvg_on_dawn.cpp`, `engine/stage/canvas/canvas.h`). 2D vector drawings composite as planes inside Filament, inheriting masks, glass materials, and keying.
- **Skia** (path operations only, `engine/deps/skia.sh`) performs boolean path ops; **libtess2** triangulates 2D shapes.
- **Frame pacing** uses Thermion's `FrameScheduler` driven by `CVDisplayLink` (`engine/third_party/thermion_frame/`).

### Effect & creative runtimes

Each external format runs on its upstream compiler or runtime; specification authority lives upstream (see [`CODING.md`](CODING.md) for user-selectable safety directives):

| Format | Execution path | Location |
|---|---|---|
| WGSL (`.wgsl`) | Parsed, rebound, analyzed, and fused via Dawn `Tint` AST/Sem, then executed natively on WebGPU. Non-UI uniform types (`mat4x4`, arrays, nested structs) pass straight through to Dawn. | `engine/community/isf/wgsl_frontend.cpp`, `engine/stage/effects/screen_read.cpp`, `engine/stage/effects/screen_fuse.cpp` |
| ISF (`.fs`) & Web GLSL (Shadertoy, GLSL Sandbox, twigl, Bonzomatic) | Compiled via Filament's bundled `glslang` → SPIR-V → Dawn `Tint` → WGSL. | `engine/community/isf/`, `engine/community/sites/` |
| p5.js (2D & WEBGL) & Three.js scenes | Executed in QuickJS-ng on upstream `p5.min.js` / `three.core.js`. Custom GLSL (`shader()`, `ShaderMaterial` / Three.js effects) is reflected via `glslang` AST (`glsl_frontend`, `p5_material`, `three_isf`) and compiled by Filament `matc` or Dawn. | `engine/community/glsl/`, `engine/community/p5js/`, `engine/community/three/`, `engine/third_party/js/p5/stand/` |
| three.js solids & TSL (`shelves/solids/*.js`) | Evaluated in QuickJS-ng (`solid_three.cpp`); TSL converted to WGSL via Three.js `WGSLNodeBuilder`. | `engine/community/three/`, `engine/community/three_shading_language_to_shelf/` |
| AviUtl2 (`.anm2`, `.obj2`) | Lua runs in LuaJIT with engine-backed `obj` APIs; embedded HLSL compiles via `glslang` (HLSL) → SPIR-V → Dawn `Tint` AST → WGSL. | `engine/community/aviutl/` |
| After Effects expressions & plugins (`.plugin`, `.aex`) | Expressions run on precompiled `lottie-web` bytecode in QuickJS-ng; native plugins run out-of-process via `motolii_ae_worker` ([aexlo](https://github.com/potistudio/aexlo)). | `engine/community/after_effects/`, `engine/community/after_effects_plugin/` |
| CSS `@keyframes` & Animated SVG | Evaluated natively by Firefox's **Stylo** engine (via Blitz in Rust) and drawn by **ThorVG** on Dawn. | `engine/community/css/` |
| PlayCanvas Splat / Hydra / Subtitles | PlayCanvas splat shaders compile via `filamat`; Hydra compiles via Hydra JS → ISF; ASS/SRT/LRC/VTT render via FFmpeg + `libass`. | `engine/community/playcanvas/`, `engine/community/hydra/`, `engine/community/subtitles/` |
| Recipes & Expressions (`shelves/create/`, `expressions/`, `relations/`) | Executed in QuickJS-ng (with `d3-force-3d` and Jolt Physics where referenced). | `engine/community/script_runner/`, `engine/community/jolt/` |

## Media I/O

- **Decode:** GStreamer decodes video into plane textures (`engine/media/video_layer.h`, `gstreamer_file_source.h`).
- **Audio playback:** GStreamer `playbin` (`engine/media/sound_playback.h`).
- **Export:** Renders at the target frame rate and pipes frames and mixed audio to FFmpeg (`engine/stage/render/render_draw.h`).

## Project storage

- `.motolii` files are SQLite databases storing layers, properties, keyframes, and easing expressions (evaluated via custom SQLite functions `bezier()` and `anime()` in `engine/document/undo.cpp`).
- Undo history is recorded in `undo_step` (`engine/document/undo.h`).
- Layer types: `video`, `image`, `text`, `solid`, `shape`, `camera`, `light`, and `behaviour` (`engine/document/kinds.h`).
- `engine/document/edit/` mutates project state; `engine/document/evaluate/` evaluates the scene at any timestamp.

## Where the shelves are read

Both bundled (`shelves/`) and user folders are resolved through `doc_folders` (`engine/shelf/shelf_folders.h`) on the engine side, and `motoliiShelves` / `motoliiOwn` (`app/lib/bridge/engine_paths.dart`) on the Flutter side. Legacy user folders (`recipes/`, `animators/`, `ways/`) remain supported, and `script_shelf_file` (`engine/community/quickjs/script.cpp`) transparently remaps old saved paths.

| Folder | Engine | App (`app/lib/`) |
|---|---|---|
| `effects/` | `document/scripts/recipes.h` (`doc_folder_names`) | `workspace/state/tiles/effect_tiles.dart` |
| `aviutl_scripts/` | `document/scripts/recipes.h` (`doc_aviutl_names`) | `workspace/state/tiles/effect_decks_store.dart` (`effectPack`) |
| `ae_plugins/` | `document/scripts/recipes.h` (`doc_ae_plugin_names`) | `workspace/state/tiles/effect_tiles.dart`, `workspace/state/tiles/effect_decks_store.dart` (`effectPack`) |
| `create/` | `document/scripts/recipes.h` (`doc_recipes_read`) | `workspace/dock/create/create_shelf.dart`, `workspace/dock/create/expressions.dart` |
| `expressions/` | `entry/calls_shelf.cpp` (`motolii_animators`) | `workspace/dock/create/expressions.dart`, `workspace/shelf/shelf_add.dart` |
| `relations/` | `entry/calls_shelf.cpp` (`motolii_relations`) | `workspace/edits/make_relation.dart` |
| `looks/` | `document/edit/presets.h` | `bridge/motolii_shelves.dart` |
| `solids/` | `community/three/solid_three.cpp` | — |
| `ease/` | `document/scripts/recipes.h` (`doc_own_easings`) | `workspace/tool_panel/ease/ease_shelf.dart` |
| `skins/` | — | `skin/theme.dart` (`ColorTheme.skinNames`) |
| `behaviours/` | `document/scripts/recipes.h` | — |
| `workspaces/` | — | `workspace/workspace.dart` |
| `extensions/hydra/` | `document/scripts/import_adapter.h`, `community/hydra/hydra_isf.cpp` | — |
| `engine/third_party/wordnet_ja/` | `entry/calls_find.cpp` (`find_english`) | — |
| `engine/third_party/noto_sans_jp/` | `stage/canvas/canvas_renderables.h` (`type_fallback`) | `workspace/dock/fonts/fonts_shelf.dart` |
| `engine/third_party/gflanguages/` | — | `workspace/dock/fonts/fonts_controller.dart` (`samples.json`) |

## Metadata, user tags, and credits

- Shelf folders may include a `meta.yaml` mapping effect names to `author`, `license`, and `source` (`app/lib/storage/shelf_meta.dart`). ISF effects derive metadata from `CREDIT` headers; AviUtl2 packages from `SOURCE.txt`.
- In the UI, `CardMetaRow` (Inspector) and `_metaRow` (`code_pane.dart`) display attribution and editable tag chips.
- User tags persist in `~/.motolii/tags.json` via `ShelfTags.shared` (`app/lib/workspace/dock/common/shelf_tags.dart`).
- The Effects shelf's **Mine** place (`app/lib/workspace/dock/effects/effect_places.dart`) filters to items under `ownFolder()`.
- On export, `writeCreditsFile` (`app/lib/workspace/state/effect_credits.dart`) writes a credits text file beside the output video listing every effect used, grouped by license.

## Home screen & settings

`app/lib/workspace/window/home.dart` opens as an overlay on launch, listing projects from `WindowFile.projectsFolder` with a **Continue** card (`WindowFile.lastProject`) and **New Project** action. Window preferences persist in `~/.motolii/window.xml` (`app/lib/storage/window_settings.dart`).

## Top-level directories

| Directory | Contents |
|---|---|
| `app/` | Flutter desktop app ([`app/README.md`](../app/README.md)) |
| `engine/` | C++ engine ([`engine/README.md`](../engine/README.md)) |
| `shelves/` | Bundled effects, scripts, presets, and skins ([`shelves/README.md`](../shelves/README.md)) |
| `docs/` | Project documentation ([`docs/README.md`](README.md)) |
