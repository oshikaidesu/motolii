# Testing

All commands run from the repository root unless noted.

## Quick command matrix

| Scope | Command | Notes |
|---|---|---|
| **Dart static** | `cd app && dart analyze lib` | Fast type/lint check |
| **C++ syntax** | `./engine/check_syntax.sh [path \| --all]` | `clang++ -fsyntax-only` on changed files + `.o.d` dependents |
| **Doc & shelf paths** | `python3 .githooks/path_check.py --all` | Verifies every path/link in tracked `.md` and `shelves/` |
| **Flutter (affected)** | `./app/tool/test.sh [filter]` | Import-graph targeted, `--no-pub` (~2–4 s) |
| **Flutter (commit gate)** | `./app/tool/test.sh --main` | All specification-backed tests (~16 s) |
| **Flutter (full)** | `./app/tool/test.sh --all` | Includes `skipUnlessEveryTest()` characterization tests (`MOTOLII_RUN_EVERY_TEST=yes`) |
| **Flutter (single file)** | `cd app && flutter test --no-pub test/...` | Always pass `--no-pub` |
| **C++ unit (`ctest`)** | `engine/build.sh test [module]` | Auto-discovers `<name>_test.cpp`; filter cases via `ctest --test-dir engine/out/cmake -R '<regex>'` |
| **GPU Invariant Police** | `engine/build.sh test InvariantPolice` | Schema-driven `doc_values[]` GPU continuity, non-clipping, and 2.5D Billboard invariance |
| **Static Police & Gate** | `./tools/gate.sh` | Runs `ast-grep`, `path_check`, `tools/invariant_police.py --ratchet`, structural ratchets, `dart analyze` |
| **Rust CSS crate** | `cargo test --release --manifest-path engine/community/css/Cargo.toml --target-dir engine/out/cargo_test` | Not invoked by CMake |
| **Snapshot diff** | `engine/snapshot_parts_check.sh` | Verifies incremental deltas match [`app/BRIDGE.md`](app/BRIDGE.md) |
| **Edit fuzzer** | `engine/random_edits_check.sh` | Random edits/undo/redo (`SEED=40 STEPS=1000 RUNS=10`); auto-minimizes failures |
| **Visual regression** | `engine/drawings_unchanged.sh <old-commit>` | Byte-for-byte PNG diff vs `<old-commit>` (`DRAWINGS_LIMIT=2` for smoke) |
| **Mutation test** | `cd app && mutation_test -b <xml>` | Requires `dart pub global activate mutation_test` |

## Frame timing (macOS GUI required)

```bash
cd app && FLUTTER_TEST_OUTPUTS_DIR=build/test_output flutter drive --profile -d macos \
  --driver=test_driver/frame_timing_driver.dart --target=integration_test/frame_timing_test.dart
```

Scrolls the Timeline 120 wheel notches and fails if any frame exceeds the ~16 ms (60 fps) budget; outputs `app/build/test_output/frame_timing.timeline_summary.json`.

## Rules & pitfalls

- **Never pass `--run-skipped` to `flutter test`**: it runs `app/test/skin_folders_test.dart` against your real `~/.motolii`. Test it isolated with `MOTOLII_OWN=$(mktemp -d) flutter test --no-pub test/skin_folders_test.dart`.
- **Specification vs. characterization**: Main tests assert external specs, fixtures, or math invariants. Characterization tests that pin current values call `skipUnlessEveryTest()` ([`app/test/main_tests_only.dart`](../app/test/main_tests_only.dart)).
- **Engine-backed UI tests**: `app/test/accessibility_guidelines_test.dart` opts in with `--dart-define=MOTOLII_RUN_A11Y=yes` when `engine/out/libmotolii.dylib` is built.
- **Goldens**: `app/test/golden/` renders PNGs without the engine or screen access; inspect visually with `read_file`.
- **Engine build cache**: `engine/build.sh` auto-uses `sccache`/`ccache` (`MOTOLII_NO_CACHE=1` to disable, `MOTOLII_FORCE_BUILD=1` to force).
- **CI workflows**: `.github/workflows/checks.yml` (Dart format/analyze/test + `ast-grep`), `.github/workflows/build.yml` (macOS engine + app build & checks).
