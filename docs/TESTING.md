# Testing

All commands run from the repository root unless noted.

## Quick command matrix

| Scope | Command | Notes |
|---|---|---|
| **Dart static** | `cd app && dart analyze lib` | Fast type/lint check |
| **C++ syntax** | `./engine/check_syntax.sh [path \| --all]` | `clang++ -fsyntax-only` on changed files + `.o.d` dependents |
| **Doc & shelf paths** | `python3 .githooks/path_check.py --all` | Verifies every path/link in tracked `.md` and `shelves/` |
| **Flutter (affected)** | `./app/tool/test.sh [filter]` | Import-graph targeted, `--no-pub` (~2–4 s) |
| **Flutter (commit gate)** | `./app/tool/test.sh --main` | All standard unit, widget, and invariant tests (excludes real-engine a11y) |
| **Flutter (full)** | `./app/tool/test.sh --all` | Includes real-engine accessibility test (`MOTOLII_RUN_A11Y=yes`) |
| **Flutter (single file)** | `cd app && flutter test --no-pub test/...` | Always pass `--no-pub` |
| **UI visual snap (disposable)** | `./app/tool/snap.sh [filter]` | Headless Retina PNGs → gitignored `app/build/snap/` (real fonts, Dark/Light, never committed) |
| **C++ unit (`ctest`)** | `engine/build.sh test [module]` | Auto-discovers `<name>_test.cpp`; filter cases via `ctest --test-dir engine/out/cmake -R '<regex>'` |
| **GPU invariants** | `engine/build.sh test InvariantPolice` | Schema-driven `doc_values[]` GPU continuity, non-clipping, and 2.5D Billboard invariance |
| **Static lint & gate** | `./tools/gate.sh` | Runs `ast-grep`, `path_check`, `tools/invariant_police.py --ratchet`, structural ratchets, `dart analyze` |
| **Windows release & audit** | `pwsh tools/win_build.ps1 -Target all` | Windows MSVC/MSYS2/Flutter/bundle + PE32+ & GStreamer plugin audit (`-Target lib\|test\|app\|bundle\|deps`) |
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

## Test policy (what belongs in this repo)

Write only tests that protect fatal PV-production contracts:

1. **Differential & Invariant**: cross-path equivalence (`live_draw` ≡ export, Pure Dawn ≡ Filament, live drag ≡ committed, save ≡ reload, undo/redo, 4 rendering invariants, `kinds.h` ↔ Dart schema sync).
2. **Fuzz, Real Corpus & Security Boundaries**: stateful random edits (`StatefulFuzz`, `random_edits_check.sh`), real `shelves/` compile/render sweeps, sandbox and malformed-input resilience.
3. **Core Logic & Interaction Contracts**: pure state/math/sync rules and user-interaction state contracts (not pixel layout snapshots).

**Prohibited in committed tests**:
- CI-skipped or permanently disabled tests (no `DISABLED_`, no hidden skip gates — either run in CI or delete).
- Static PNG golden baselines, one-off screenshot scripts, or tests writing artifacts into `docs/internal/`.
- Grab-bag files (`*_fixes_test.*`, `audit_*`, `dogfood_*`) — add one regression case to the owning domain test instead.
- Wall-clock timing assertions (`EXPECT_LT(ms, ...)` / `Stopwatch` thresholds) — protect performance with **deterministic counters** (`sqliteScanCount == 0`, `filamentRenderCount == 0`, `cacheHits`, `idleWakeups == 0`, `rebuildCount <= 1`).
- Mock tautologies, third-party library re-tests, or tests whose contract cannot be stated in one sentence.

## Rules & pitfalls

- **Never pass `--run-skipped` to `flutter test`**: it runs `app/test/skin_folders_test.dart` against your real `~/.motolii`. Test it isolated with `MOTOLII_OWN=$(mktemp -d) flutter test --no-pub test/skin_folders_test.dart`.
- **Engine-backed UI tests**: `app/test/accessibility_guidelines_test.dart` opts in with `--dart-define=MOTOLII_RUN_A11Y=yes` when `engine/out/libmotolii.dylib` is built.
- **UI verification & visual feedback**: Use `./app/tool/test.sh --main` for automated contract checks, `./app/tool/snap.sh [filter]` for fast disposable headless PNGs (`app/build/snap/`), and `marionette_flutter` (`marionette_mcp`: `get_interactive_elements`, `tap`, `take_screenshots`, `get_logs`, `hot_reload`) / `cua-driver` (OS-native dialogs & drag) for live desktop app inspection.
- **Engine build cache**: `engine/build.sh` auto-uses `sccache`/`ccache` (`MOTOLII_NO_CACHE=1` to disable, `MOTOLII_FORCE_BUILD=1` to force).
- **CI workflows**: `.github/workflows/checks.yml` (Dart format/analyze/test + `ast-grep`), `.github/workflows/build.yml` (macOS engine + app build & checks).
