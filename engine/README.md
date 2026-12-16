# Motolii engine

C++ / Objective-C++ library (`out/libmotolii.dylib`) behind `../app/`, exposed solely through `entry/motolii.h`. `out/edit_wgpu` is a CLI shell making the same C calls. Overall boundaries & symbol entry points: [`../docs/ARCHITECTURE.md`](../docs/ARCHITECTURE.md).

> Use `codebase-memory-mcp` to inspect modules, headers, and call paths; no directory or adapter inventory is duplicated here.

## Build & test

Run from `engine/` (one build at a time; `tools/build_lock.sh` serializes builds, all artifacts stay in `out/`):

```bash
./build.sh                 # deps, materials, CMake incremental build
./build.sh lib             # libmotolii.dylib only (restart app afterward)
./build.sh test [module]   # build + parallel ctest (e.g. ./build.sh test stage_effects)
./edit.sh project.motolii  # interactive CLI shell
./check_syntax.sh [path]   # clang++ -fsyntax-only (no lock; --all for full check)
```

- Editor setup: CMake writes `out/cmake/compile_commands.json` (`--compile-commands-dir=engine/out/cmake`).
- Standalone Rust tests (`community/css/`): `cargo test --release --manifest-path engine/community/css/Cargo.toml --target-dir engine/out/cargo_test`.
- Full verification suites (snapshot diff, randomized fuzzing, pixel regression): [`../docs/TESTING.md`](../docs/TESTING.md).

## Module layering

`CMakeLists.txt` enforces strict include visibility via per-module symlink views (`out/cmake/views/<module>/`) derived from `target_link_libraries` (`cmake --graphviz=out/modules.dot out/cmake`). A module may include only modules it links to:

- **Layer 0 (leaf):** `base`, `gpu`, `shelf`, `community/{glsl,quickjs,absent_motion,subtitles,css}`
- **Middle layers (1–7):** `core`, `community/*` adapters, `motion`, `media`, `stage/{render,effects,canvas,layer_effects}`
- **Top layers (8–10):** `document` → `preview` → `entry` (`materials/` holds Filament `.mat` shader sources built via `materials/build.sh`)

## Third-party & conventions

- **Fetched dependencies** (`deps/*.sh` → `third_party/`, gitignored) are never edited in place; patches live in `deps/patches/<lib>/`. Licenses: [`../THIRD_PARTY_NOTICES.md`](../THIRD_PARTY_NOTICES.md).
- **Private boundaries:** Filament private interop is confined to `gpu/*_interop.*`; net-code adapters to `community/sites/adapter*.h` and `document/scripts/import_adapter.h`; in-process Rust to `community/css/` (4 C headers, 0 callbacks into C++).
- **Style:** Google C++ Style Guide (`.clang-format`), self-contained headers with `MOTOLII_<PATH>_<NAME>_H_` guards, `doc_` prefix for document functions, `<name>_test.cpp` GoogleTest beside source.
- **No `<regex>` in production C++** for shader/script parsing or rewriting — use `glslang` (`community/glsl/`), Dawn `Tint` (`community/isf/wgsl_frontend.h`), or deterministic scanners.
