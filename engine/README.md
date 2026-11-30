# Motolii engine

The C++ / Objective-C++ library behind the app. The app (`../app/`) loads `out/libmotolii.dylib` and reaches it only
through the C API in `entry/motolii.h`. `out/edit_wgpu` is a command-line shell that makes the same calls, one per line.
For the overall design see [`../docs/ARCHITECTURE.md`](../docs/ARCHITECTURE.md).

## Build

macOS on Apple silicon, with the tools in the root `Brewfile`. Run from this folder:

    ./build.sh          # dependencies, materials, then CMake: compiles what changed
    ./build.sh lib      # the same, but only libmotolii.dylib (restart the app afterwards: a native library cannot be hot reloaded)
    ./build.sh test     # the same, then the C++ tests (ctest)

The first build fetches the dependencies and builds Filament from source (about 5 minutes on an M4). Later builds
recompile only what changed. Only one build runs at a time on a machine: `build.sh` takes the lock in
`tools/build_lock.sh` and releases it when it ends. Everything it makes goes to `out/` (not in git).

Once the dependencies exist, CMake can be driven directly: `cmake -S . -B out/cmake -G Ninja && cmake --build out/cmake`.

## Run

    ./edit.sh project.motolii

Builds if needed, opens the project and reads one command per line from standard input (`help` lists them).

## Check and test

- `./check_syntax.sh [path-fragment]` runs `clang++ -fsyntax-only` on every source of ours with CMake's flags. It builds
  nothing, writes nothing and takes no lock. It prints clang's errors, or `ok: <count> sources`.
- `./build.sh test` builds, then runs the C++ tests with ctest (300+ GoogleTest cases across engine modules). A test is a `<name>_test.cpp` file beside the code it tests; CMake discovers it automatically. Each module has its own test program, `motolii_<module>_test`, linked only with that module and its declared dependencies:
  `./build.sh test stage_effects` or `cmake --build out/cmake --target motolii_motion_test && ctest --test-dir out/cmake -R '^Easing'`.
- `./drawings_unchanged.sh <old-commit>` draws every shelf recipe and motion with the engine at that commit and with this
  one, and compares the pictures byte by byte. How tests are run, and what counts as passing, is in
  [`../docs/TESTING.md`](../docs/TESTING.md).

## Editor setup

CMake writes `out/cmake/compile_commands.json` (`CMAKE_EXPORT_COMPILE_COMMANDS`) when it configures, which `./build.sh`
does. There is no `.clangd` file; point clangd at it with `--compile-commands-dir=<this folder>/out/cmake`.

## Layout

| Folder | Responsibility |
|---|---|
| `entry/` | The public surface. `motolii.h` is the whole C API; `render_thread.h` owns the render thread that holds the project and the GPU; `calls*.h` are the API calls grouped by purpose (find, map, sound, files, time); `edit.cpp` is the shell. |
| `base/` | Small helpers used everywhere. `json.h` is the single entry point to rapidjson. |
| `document/` | The project, stored in SQLite. `document.h` defines `Doc`, the open project, as one member for each part, each part a struct in the header that owns it; `kinds.h` lists the kinds of layer and the named values; `undo.h` keeps the change tables and undo; `values.h`, `cards.h` and `marks.h` hold layer values and keys; `match.h` matches items. |
| `document/edit/` | Changes to the project: layers, keys, easings, effects, parents, relations, arrangement and time (`layer_edit.h`, `keys_put.h`, `fx_put.h`). |
| `document/evaluate/` | Computing what a project shows at a given time: the rigid bodies of every copy whose expressions say a mass, stepped frame after frame and kept (`bodies.h`, `kept_frames.h`); values between keys, effect lists, camera, world and materials (`evaluate.h`, `value_at.h`, `world.h`). |
| `document/match/` | Rebuilding the preview stage to match the project, one step at a time: `match_<kind>.cpp` for each kind of layer (video, image, text, shape, models, light), `match_look.cpp`, `match_layers.cpp`, and `match_describe.cpp`, which writes the text that tells whether a layer must be rebuilt. `rebuild.h` holds what one call works out early. The steps are listed in `doc_match` (`document/match.cpp`). |
| `document/scripts/` | Reading the shelves into the project: recipes, expressions and scripts, the adapter to posted code, the shelf folder lists, and what a script may read of other layers: their values, the pixels of their pictures and their sound (`recipes.h`, `scripts.h`, `folders.h`, `script_reads.h`). |
| `shelf/` | Where the shelf folders are: the library's and the user's, and a count of changed files (`shelf_folders.h`). |
| `stage/` | Drawing. `live.h` hands frames to the app. |
| `stage/render/` | Drawing with Filament: engine, camera, lights, layers, glTF models and point clouds (`render.h`, `gltf_model.h`, `point_cloud.h`). |
| `stage/canvas/` | 2D art drawn with ThorVG and placed in the preview as a plane, plus path operations (`canvas.h`, `thorvg_path_operators.cpp`, `skia_path_operations.cpp`). |
| `stage/effects/` | Effects over the whole screen, as one WGSL or ISF file each, and Filament viewer settings (`screen_fx.h`, `viewer_settings.h`). |
| `stage/layer_effects/` | A layer's own effect stack: the layer is drawn alone, then its effects run in order, AviUtl2 scripts and native After Effects plugins among them (`layer_fx.h`); a compute shader file moves the points of the layer's solid (`layer_points.cpp`). It sits above `community/aviutl/` and `community/after_effects_plugin/`, which use `stage/effects/`. |
| `preview/` | Putting a project on the stage: the playback cache (`playback_cache.h`). |
| `media/` | Everything read through GStreamer: video (`video_layer.h`, `video_datamosh.h`, `video_flash_check.h`), sound (`sound_level.h`, `sound_playback.h`), MIDI (`midi_notes.h`, `midi_roll.h`) and `gstreamer_file_source.h`. |
| `motion/` | Motion: easing (`easing_curves.h`, `easing_names.h`, `easing_godot.h`) and Lottie motion solved by ThorVG (`lottie_motion.h`). |
| `materials/` | Filament materials (`.mat`) and the `.glsl` they include, compiled by `materials/build.sh` with Filament's `matc`. |
| `gpu/` | Our code inside Filament's WebGPU (Dawn) backend: the interop files, built within Filament's own build by `gpu/CMakeLists.txt`, and `thorvg_on_dawn.cpp`. |
| `community/` | Adapters that run code from the net unchanged (table below). |
| `deps/` | Scripts that fetch third-party code, and `deps/patches/` (see below). |
| `tools/` | Our own build helpers: `build_lock.sh`, and `bundle_ffmpeg.sh` (the LGPL-only FFmpeg as a folder that runs from anywhere, for the app bundle). |
| `third_party/` | Fetched libraries (not in git) and a few small bundled works (in git). |
| `out/` | Build output (not in git). |

Each folder under `community/` runs code from one outside tool or site, as it is posted.

| Folder | Runs |
|---|---|
| `quickjs/` | The groundwork the adapters below build on: a script's parameters and copies as types, its header of AviUtl2-style or leva-style parameters, shelf files, and anime.js's easings on QuickJS-ng (`script.h`). It includes no other adapter. |
| `script_runner/` | The JavaScript of the shelves (recipes, expressions, relations, sketches) on QuickJS-ng, in whichever dialect it is written (`script_runner.h`), the functions it reads the rest of the project with (`project_reads.h`), and the parameters of a script of any dialect (`script_parameters.h`). It sits above the adapters it hands the code to. |
| `after_effects/` | After Effects expressions and the slots of Lottie files exported from After Effects (`lottie_slots.h`). |
| `after_effects_plugin/` | Native After Effects plugins (`.plugin` / `.aex`) placed by the user in `ae_plugins/`, probed and rendered through an isolated `motolii_ae_worker` process backed by `aexlo` (`ae_plugin.h`, `ae_plugin_fx.h`, `ae_worker_proc.h`). |
| `jolt/` | Rigid bodies moved by Jolt Physics as it is: boxes in one plane, told a mass and a force before each step of 1/60 s, with Jolt's own saved state to go on from any frame (`rigid_bodies.h`). |
| `glsl/` | Shared real GLSL preprocessor (`#include`, `#if/#ifdef`) and AST reflector backed by Filament's bundled `glslang` (`glsl_frontend.h`). |
| `p5js/` | p5.js shader compilation to ISF (`adapter_p5_shader.h`) and Filament `.mat` (`p5_material.h`) using `glsl_frontend`. The JS runtime shims live beside `p5.min.js` in `third_party/js/p5/stand/`. |
| `three/` | three.js: solid shapes (`solid_three.h`), screen effects turned into ISF via `glsl_frontend` (`three_isf.h`), and pasted three.js Shading Language written as shelf files (`tsl_shelf.h`). |
| `isf/` | ISF effects (`.fs`) compiled via `glslang` → SPIR-V → Dawn `Tint` → WGSL, plus the shared Dawn `Tint` WGSL AST/Sem frontend (`wgsl_frontend.h`) used for binding normalization, `frameRect` wrapping, fusion, and static analysis. |
| `hydra/` | Hydra code, turned into GLSL by Hydra itself, then run as an ISF effect. |
| `playcanvas/` | PlayCanvas Gaussian-splat effects (`splatfx.h`). |
| `sites/` | Code in the form it was posted on Dwitter, tixy.land, Turtletoy, Shadertoy, GLSL Sandbox or OpenProcessing, and subtitle files (ASS, SRT, LRC, WebVTT): recognised and handed to one of the above (`adapter_net.h`). |
| `aviutl/` | AviUtl2 scripts, Lua and HLSL (`aviutl.h`). |
| `subtitles/` | Subtitles and timed lyrics as they are written: FFmpeg tells them and writes SRT, LRC, WebVTT and the rest as ASS; libass draws ASS, karaoke and override tags included (`subtitles.h`). The sites adapter wraps a pasted file into a sketch that draws the moment asked. |
| `css/` | The **only** Rust crate linked into `libmotolii.dylib` (built as a locked `staticlib` via Corrosion). Exposes 22 `extern "C"` functions across 4 C headers — `css.h` (Blitz/Stylo letter & Flexbox/Grid animations), `svg.h` (CSS-animated SVG for ThorVG), `text.h` (Parley/HarfRust/skrifa text layout & font metadata), and `sys_load.h` (`sysinfo` CPU/RAM load) — with zero callbacks into C++ and zero GPU/SQLite state. See [`../docs/ARCHITECTURE.md#language--ffi-boundaries`](../docs/ARCHITECTURE.md#language--ffi-boundaries). |
| `absent_motion/` | AbsentMotion motion and text effects (`absent_motion.h`). |
| `three_shading_language_to_shelf/` | Not C++: Node tools that fetch three.js Shading Language works, convert them to WGSL with three.js and write them as files under `../shelves/effects/`. Not part of the build. Its plain `.js` files (`three_builder.js`, `write_shelf_file.js`, `write_shelf_points.js`, `from_page.js`) are also read as they are by `three/tsl_shelf.cpp` when TSL is pasted in the app. |

## Layer order

A module may include only the modules it links to, and theirs (see Conventions). So the modules fall into layers, lowest first. A module's layer is one above the highest module it links to, so modules in the same row never depend on each other. `community/` is not one layer: its adapters sit in rows 0 to 5, each above the adapters and the drawing it hands code to. `document` is above all of `stage/`, because it builds the stage to match the project.

| Layer | Modules | What they are |
|---|---|---|
| 0 | `base`, `gpu`, `shelf`, `community/glsl`, `community/quickjs`, `community/absent_motion`, `community/hydra`, `community/subtitles`, `community/css` | Link to no other module. |
| 1 | `community/after_effects`, `community/playcanvas`, `community/sites`, `community/three`, `motion` | Adapters and motion built on layer-0 modules. |
| 2 | `community/isf`, `community/p5js`, `stage/render` | The ISF/WGSL and p5.js adapters; drawing with Filament. |
| 3 | `media`, `stage/effects` | Video, sound and MIDI; effects over the whole screen. |
| 4 | `community/aviutl`, `community/after_effects_plugin`, `stage` | The AviUtl2 and After Effects plugin adapters; the frame handed to the app. |
| 5 | `community/script_runner` | The shelves' JavaScript, above every adapter it hands code to. |
| 6 | `stage/canvas` | 2D art, which runs its sketches through the script runner. |
| 7 | `stage/layer_effects` | A layer's own effect stack. |
| 8 | `document` | The project. |
| 9 | `preview` | The playback cache. |
| 10 | `entry` | The C API. |

The rows come from the `target_link_libraries` lines in `CMakeLists.txt` and change when those lines do; `cmake --graphviz=out/modules.dot out/cmake` draws the exact graph.

## Third-party code

- **Fetched libraries** (Filament, ThorVG, Skia, libtess2, curve_fit_nd, IRIS, AbsentMotion and others): one script
  each under `deps/`, pinned to a commit. Each script fetches into `third_party/` and builds with the library's own build
  system. They are not in git and not built by our CMake.
- **Changes to them** are patches in `deps/patches/<library>/`, one folder per patched library, applied on top of the fetched source.
  Nothing in `third_party/` is edited by hand.
- **Small bundled works** (`anime/`, `godot_easing/`, `js/`, `leva/`, `midi_roll/`, `qdtsne/`, `rapidfuzz/`,
  `thermion_frame/`, `ymm4-luascript/` and the data folders `wordnet_ja/`, `noto_sans_jp/`, `gflanguages/`) are in git, with
  their licence files. `.gitignore` in this folder lists exactly which ones.
- Licences of everything are listed in [`../THIRD_PARTY_NOTICES.md`](../THIRD_PARTY_NOTICES.md).

Two kinds of boundary with other people's code, each confined to a few files so that a change on the other side is fixed
in one place. An **interop** reaches into Filament's or Dawn's private internals: only `gpu/*_interop.*`. An **adapter**
runs code from the net unchanged: only `community/sites/adapter*.h`, `community/p5js/adapter_p5_shader.h` and
`document/scripts/import_adapter.h`.

## Conventions

- [Google C++ Style Guide](https://google.github.io/styleguide/cppguide.html), formatted with the root `.clang-format`.
- Every header is self-contained, has an include guard named `MOTOLII_<PATH>_<NAME>_H_`
  (`MOTOLII_DOCUMENT_DOCUMENT_H_` for `document/document.h`), and has its source file beside it.
- A module includes only the headers of the modules it links to, and theirs. `CMakeLists.txt` compiles each module with
  a folder of links to exactly those headers (`out/cmake/views/<module>/`), so an include of a module it did not declare
  stops with "file not found" (`./check_syntax.sh` shows it at once). To use another module, add it to the module's
  `target_link_libraries`.
- Production C++ sources do not use `<regex>` (`std::regex`) to parse or rewrite shader/script code — use `glslang` (`community/glsl/`), Dawn `Tint` (`community/isf/wgsl_frontend.h`), or deterministic token scanners.
- Functions of the document module start with `doc_`; the file names do not repeat it.
- Tests are `<name>_test.cpp` beside the code, written with GoogleTest.
