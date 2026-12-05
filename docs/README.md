# Documentation

Start with [`README.md`](../README.md) ([日本語](../README.ja.md)) for overview & build steps, and [`shelves/README.md`](../shelves/README.md) ([日本語](../shelves/README.ja.md)) for shelf folder layouts & shader/script directives.

## Users

| Document | Summary |
|---|---|
| [`TABS.md`](TABS.md) ([日本語](TABS.ja.md)) | Visual overview of every tab and panel |
| [`GUIDE.md`](GUIDE.md) | Concise end-to-end operation & shortcut reference (JA) |
| [`CAMERA.ja.md`](CAMERA.ja.md) | Boxcam 3D camera, Z-target lock-on, Match View, and Depth radar (JA) |
| [`AFTER_EFFECTS.md`](AFTER_EFFECTS.md) ([日本語](AFTER_EFFECTS.ja.md)) | Native AE plugins, expressions, and Lottie compatibility |
| [`ACP_TUTORIAL.ja.md`](ACP_TUTORIAL.ja.md) | ACP Agent workflows: PSD auto-rigging, Group Focus, URL intake (JA) |

## Shader, Script & Vism Authors

| Document | Summary |
|---|---|
| [`CODING.md`](CODING.md) ([日本語](CODING.ja.md)) | Upstream runtimes, WESL WGSL attributes, safety directives, IDE workflow |
| [`VISM_QUICKSTART.ja.md`](VISM_QUICKSTART.ja.md) | 5-minute Vism custom panel / card quickstart (JA) |
| [`CUSTOM_CARDS.md`](CUSTOM_CARDS.md) ([日本語](CUSTOM_CARDS.ja.md)) | Vism `*.ui.js` Custom Inspector Card specification |
| [`GUIDE_VISM_AND_INSPECTOR.md`](GUIDE_VISM_AND_INSPECTOR.md) | `.vism/` bundles, Inspector hints, and Code ↔ Inspector loop (JA) |

## Developers & Contributors

> Code structure, file trees, and call paths live in the **Code Graph (`codebase-memory-mcp`)** — start from [`ARCHITECTURE.md`](ARCHITECTURE.md).

| Document | Summary |
|---|---|
| [`ARCHITECTURE.md`](ARCHITECTURE.md) | System boundaries, FFI/Rust/IPC seams, and Code Graph entry symbols |
| [`app/README.md`](../app/README.md) / [`engine/README.md`](../engine/README.md) | Build commands, module layering, and lint rules |
| [`app/BRIDGE.md`](app/BRIDGE.md) | Flutter ↔ C++ FFI, threading, and incremental snapshot contract |
| [`app/GESTURES.md`](app/GESTURES.md) | Unified input, modifier, IME/modal, and panel interaction invariants |
| [`TESTING.md`](TESTING.md) | Static checks, Flutter/C++/Rust tests, fuzzing, and visual regression |
| [`design/`](design/) | Thin domain contracts (document model, live updates, GPU effect pipeline, Vism packs, macros, camera, ACP routing, licences, packaging) |
| [`.github/CONTRIBUTING.md`](../.github/CONTRIBUTING.md) ([日本語](../.github/CONTRIBUTING.ja.md)) | Contribution guidelines and engineering philosophy |
