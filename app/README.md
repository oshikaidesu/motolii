# Motolii app

Flutter desktop UI (`app/`). Holds no authoritative project state and never touches GPU/SQLite directly; every read/write crosses `lib/bridge/` into `libmotolii.dylib` ([`../docs/app/BRIDGE.md`](../docs/app/BRIDGE.md)).

> Use `codebase-memory-mcp` (and [`../docs/ARCHITECTURE.md`](../docs/ARCHITECTURE.md)) to inspect folders and symbols; no directory table is duplicated here.

## Run & build

- Prerequisite: Flutter 3.50.0 ([`.fvmrc`](.fvmrc)) and built engine (`../engine/build.sh`).
- Run: `cd app && flutter run -d macos` (`MOTOLII_DOC=/path/to.motolii`, `MOTOLII_DIR=/path/to/engine`, `MOTOLII_OWN=/path/to/user_shelves`).
- Build release/profile bundle: `flutter build macos --profile` → copies `app/build/Motolii.app` (integration tests build `MotoliiTest.app` instead).
- Regenerate FFI bindings after editing `../engine/entry/motolii.h` (never hand-edit `lib/bridge/motolii_bindings.dart`):
  `cd app && dart run ffigen --config ffigen.yaml`

## Checks & tests

See [`../docs/TESTING.md`](../docs/TESTING.md) for full commands. Everyday checks:

```bash
cd app && dart analyze lib
./app/tool/test.sh          # affected tests only (--no-pub)
./app/tool/test.sh --main   # specification suite before commit
```

Enforced static rules:
- `analysis_options.yaml` (`always_use_package_imports`, `dart_code_linter` bans Flutter Material / Cupertino imports in `lib/`).
- `ast-grep scan` (`tool/rules/`): bans raw colors outside `lib/skin/`, raw `EditableText`/`NakedButton`, direct engine/disk imports outside `lib/bridge/` & `lib/workspace/state/`, and rule suppressions.
- `npx jscpd@4.3.0 lib --format dart --formats-exts "dart:dart" --ignore "**/motolii_bindings.dart" --threshold 0.5`.

## Dependency direction

Dependencies flow strictly downward toward `bridge/`. Folders may import themselves; `export` is allowed only in `lib/panel.dart`; never use `part`.

| Folder (`lib/`) | May import |
|---|---|
| `bridge/`, `storage/` | Nothing else in `app` |
| `skin/` | `bridge/engine_paths.dart`, `storage/` |
| `widgets/` | `skin/` |
| `inspector/` | `skin/`, `widgets/` (never `bridge/` or `workspace/`) |
| `workspace/easing/` | `bridge/` |
| `workspace/state/` | `bridge/`, `storage/`, `skin/`, `widgets/glyphs.dart`, `workspace/easing/` |
| `workspace/edits/` | `workspace/state/` (and its allowed imports) |
| `workspace/commands/` | `workspace/edits/`, `widgets/` |
| `workspace/shelf/` | `workspace/commands/` (never `inspector/`) |
| `workspace/inspector_feed/` | `workspace/shelf/`, `inspector/` |
| `workspace/{dock,code,stage,timeline,tool_panel,top_bar,window}/` | `workspace/inspector_feed/` (these 7 never import each other; share state via `WorkspaceController`) |
| `workspace/*.dart` / `main.dart` | Top-level window wiring |

## Adding a panel & look rules

- Import `package:flutter/widgets.dart` and `package:motolii/panel.dart` (see [`example/my_panel.dart`](example/my_panel.dart)), then register a `Pane(...)` in `Workspace(extra: [...])`.
- Read state via `WorkspaceScope.of(context, {WorkspaceAspect.picked})` / `WorkspaceScope.frameOf(context)`; mutate via services in `lib/workspace/state/`, never the engine handle directly.
- Use tokens (`WindowTokens`, `InspectorSkin`, `Grey`, `TextStyles`) and shared primitives in `lib/widgets/` ([`../docs/app/GESTURES.md`](../docs/app/GESTURES.md)). Surfaces are flat and opaque; boxes are square edge-to-edge, interactive controls are rounded. Theme-aware `Grey.*` colors cannot be `const`.
