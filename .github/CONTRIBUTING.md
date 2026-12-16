# Contributing to Motolii

[日本語](CONTRIBUTING.ja.md)

## Ways to contribute

- **Issues & PRs:** Welcome in English or Japanese. Dual-licensed under Apache-2.0 or MIT.
- **Bundled-work authors:** Open an issue for attribution updates or removal ([`THIRD_PARTY_NOTICES.md`](../THIRD_PARTY_NOTICES.md)).
- Follow the [Code of Conduct](CODE_OF_CONDUCT.md); report security issues privately ([`.github/SECURITY.md`](SECURITY.md)).

## Setup & verification

Follow [`README.md`](../README.md#build-and-run) ([`docs/GUIDE.md`](../docs/GUIDE.md) for usage) and enable hooks once per clone:

```bash
git config core.hooksPath .githooks
```

Start codebase exploration from [`docs/ARCHITECTURE.md`](../docs/ARCHITECTURE.md) (and `codebase-memory-mcp` or [DeepWiki](https://deepwiki.com/oshikaidesu/motolii) for interactive Q&A), [`app/README.md`](../app/README.md), and [`engine/README.md`](../engine/README.md).

Run before opening a PR (see [`docs/TESTING.md`](../docs/TESTING.md) for all suites):

```bash
./tools/gate.sh                                      # ast-grep, path_check, invariant_police, boundary/complexity ratchets, jscpd, dart analyze
cd app && dart format --output=none --set-exit-if-changed . && ../app/tool/test.sh --main
./engine/check_syntax.sh && engine/build.sh test     # when touching engine/
```

## Principles & guidelines

Non-negotiable engineering principles (same as [`AGENTS.md`](../AGENTS.md)):
1. **Run upstream formats natively** — reuse real runtimes (QuickJS-ng, LuaJIT, glslang, Dawn Tint, Stylo, ThorVG, `aexlo`) instead of reimplementing in C++.
2. **Never hardcode arbitrary limits** — slider ranges are display ergonomics; strict caps must cite an upstream spec.
3. **No WebViews, no duplicated truth** — UI reads from and writes back to source code (`ValuesCard` is the single card primitive).
4. **Keep third-party boundaries clean** — unmodified vendor files with `LICENSE` + `SOURCE.txt` (never bundle works without explicit license text); upstream modifications live in `engine/deps/patches/<lib>/`; update [`THIRD_PARTY_NOTICES.md`](../THIRD_PARTY_NOTICES.md).
5. **Commit messages:** Subject ≤ 72 chars; body explains *why*, verification run, and upstream citations.
6. **Terminology:** Use After Effects, Filament, Flutter, and Blender terms plus `Shelf` and `Skin`.

## Good first tasks

| Task | Starting points | Difficulty |
|---|---|---|
| Implement remaining AviUtl2 script APIs (`obj.computeshader`, built-ins) | `engine/community/aviutl/aviutl.cpp` | Medium–Hard |
| Expand TSL / WebGPU effects on the Effects shelf | `shelves/effects/`, `shelves/runners/dawn_webgpu_runner.mjs` | Medium |
| Linux desktop runner & zero-copy DMA-BUF/Vulkan frame sharing | `engine/stage/live.h`, `app/` | Hard |
