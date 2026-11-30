# Coding & Shader Reference

[日本語](CODING.ja.md)

Motolii does not reinvent language specifications. **For every external format, the upstream specification and repository are the authority** — read upstream docs for syntax and APIs. This page documents only:
1. Which upstream runtime executes each format (and where a translation/shim layer still exists in Motolii), and
2. Motolii-only glue (UI attributes, pipeline/safety directives, and external IDE workflow).

---

## 1. Upstream runtimes & remaining translation layers

All formats coexist in the same Filament + Dawn compositing world. **Direct** means upstream code runs with no syntax translation; **Bridge** marks the remaining translation/shim layers Motolii still maintains to land external formats on Dawn or the shared 3D world.

| Format | Upstream spec / repo | Runtime in Motolii | Translation / shim in Motolii |
|---|---|---|---|
| **WGSL** (`.wgsl`) | [W3C WGSL](https://www.w3.org/TR/WGSL/) · [WESL `wgsl-play`](https://wesl-lang.dev/docs/wgsl-play) | [Dawn](https://dawn.googlesource.com/dawn) (via [Filament](https://github.com/google/filament)) | **Direct.** UI attributes (`@range` etc.) are blanked to spaces before Dawn; non-UI uniform types pass through untouched. |
| **CSS `@keyframes` & SVG** | [W3C CSS](https://www.w3.org/Style/CSS/) · [Blitz](https://github.com/DioxusLabs/blitz) | [Stylo](https://github.com/servo/stylo) (Rust) + [ThorVG](https://github.com/thorvg/thorvg) | **Direct.** Standard CSS rules and custom properties evaluate natively. |
| **Lottie** (`.json`) | [Lottie Spec](https://lottie.github.io/lottie-spec/) | [ThorVG](https://github.com/thorvg/thorvg) (+ JerryScript) | **Direct.** Expressions evaluate at runtime without baking. |
| **AE plugins** (`.plugin`, `.aex`) | [potistudio/aexlo](https://github.com/potistudio/aexlo) | Isolated `motolii_ae_worker` | **Direct (IPC).** Unmodified binaries run out-of-process with RGBA8 pipes + optional FSR 1.0 Half preview. See [`AFTER_EFFECTS.md`](AFTER_EFFECTS.md). |
| **AE expressions** | [Adobe AE Expressions](https://helpx.adobe.com/after-effects/using/expression-basics.html) · [lottie-web](https://github.com/airbnb/lottie-web) | `lottie-web` bytecode in [QuickJS-ng](https://github.com/quickjs-ng/quickjs) | **Direct + host bindings.** Real `lottie-web` `ExpressionManager` wired to project layers/audio. |
| **Motolii JS** (`expressions/`, `relations/`, `solids/`) | [leva](https://github.com/pmndrs/leva) · [Jolt](https://github.com/jrouwe/JoltPhysics) · [d3-force-3d](https://github.com/vasturiano/d3-force-3d) · [three.js](https://github.com/mrdoob/three.js) | [QuickJS-ng](https://github.com/quickjs-ng/quickjs) | **Direct.** Uses upstream property names (`leva` knobs, Jolt `mass`/`force`/`friction`, `BufferGeometry`). Host API types: [`shelves/motolii-host.d.ts`](../shelves/motolii-host.d.ts). |
| **Subtitles** (`.ass`, `.srt`, `.vtt`, `.lrc`) | [libass](https://github.com/libass/libass) · [FFmpeg](https://ffmpeg.org/) | FFmpeg → libass | **Direct.** |
| **ISF (`.fs`) & Web GLSL** (Shadertoy, GLSL Sandbox, twigl, Bonzomatic) | [Vidvox ISF](https://docs.isf.video/) · [Khronos GLSL](https://github.com/KhronosGroup/glslang) | `glslang` → SPIR-V → Dawn `Tint` → WGSL | **Bridge (GPU target).** Compiles GLSL/ISF inputs & passes to WGSL on Dawn (`engine/community/isf/`, `engine/community/sites/`). |
| **AviUtl2** (`.anm2`, `.obj2`) | AviUtl2 LuaJIT + HLSL | [LuaJIT](https://luajit.org/) + `glslang` (HLSL) → `Tint` → WGSL | **Bridge.** Implements AviUtl2 `obj` APIs on Motolii textures and compiles embedded HLSL to WGSL (`engine/community/aviutl/`). |
| **p5.js / Three.js / Paper.js / Two.js / Hydra / TSL** | [p5.js](https://github.com/processing/p5.js) · [three.js](https://github.com/mrdoob/three.js) · [Hydra](https://github.com/hydra-synth/hydra) | Upstream JS in QuickJS-ng + `glslang` AST → Filament `matc` | **Bridge (headless shared world).** Headless DOM/Canvas/Mesh shims (`engine/third_party/js/p5/stand/`) place 2D/3D output inside Motolii's shared Filament scene rather than an isolated browser canvas. |

---

## 2. Motolii-only surface

### Native WGSL UI attributes & pipeline directives

Declare UI controls directly on your `var<uniform>` struct following [WESL `wgsl-play`](https://wesl-lang.dev/docs/wgsl-play):
- `@range(min, max[, step[, init...]])` (`f32`/`i32`/`u32`/`vec2`/`vec3`/`vec4`)
- `@toggle([init])`, `@color(r, g, b[, a])`, `@point(x, y)`
- `@group("Name")` / `@group()`, `@label("Text")` (does not collide with WGSL `@group(0)` bindings)
- `@auto` — marks engine-supplied fields (`time`, `frame`, `aspect`, `resolution`, `frameRect`, `passRect`, `passindex`, `screen`, `layer`, `duration`)

Pipeline-level comment directives (top of file):
- `// Name: description`, `// --label:Category`, `// --about:Description`, `// --tag:tag1 tag2`
- `// --spill` (unbounded draw area) / `// --alpha` (alpha override) / `// --pad:<spec>` / `// --bypass:<param>`
- `// --pass@target:persistent,fine,w,h` (multi-pass targets; `fine=1` = RGBA16F; `s0.5` = relative scale; empty target = final output)
- `// --picture@name:Label`, `// --image@name:file`, `// --history@frames:share`, `// --sound@audioLink:AudioLink,audiolink,128`
- `// --compute[:N]` (compute pass; for mesh-deforming `@compute` buffer bindings see [`shelves/README.md`](../shelves/README.md))

Example: [`shelves/effects/stylize/halo_glow.wgsl`](../shelves/effects/stylize/halo_glow.wgsl). Legacy `// --track@` headers remain supported.

### Native JS (`leva`) & user-selectable safety directives

Declare parameters with standard [`leva`](https://github.com/pmndrs/leva) (`const knobs = { ... }`) in `expressions/`, `relations/`, and `solids/`. See [`shelves/README.md`](../shelves/README.md) for `each`/`relate`/`force`/`solid` contracts and [`shelves/motolii-host.d.ts`](../shelves/motolii-host.d.ts) for host APIs.

Safety defaults in JS/p5/Three.js sketches are never hard walls — override any of them with top-of-file comments (`0` = unlimited):
- `// --shader_material:keep` (default) or `// --shader_material:skip`
- `// --max_parts:N` (`48`), `// --max_points:N` (`20000`), `// --max_copies:N` (`1000`)
- `// --max_history_mb:N` (`400`), `// --max_bitmap_mb:N` (`300`), `// --memory_limit_mb:N` (`2048`)
- `// --timeout_ms:N` (`2000`; `0` = unlimited), `// --video_width:N` (`0` = native)

---

## 3. Code tab & external IDE workflow

- **Header folding:** 3+ leading `// --` directives fold into one bar; saving always writes the full file.
- **Open in IDE (`🔗`):** Uses `$VISUAL`/`$EDITOR` → Cursor/VS Code/Zed/Windsurf/Antigravity → OS default. Bundled/shared files are copy-on-write duplicated per layer before opening; external saves hot-reload the Stage.
- **Native AE plugin hot-reload:** Rebuilding a `.plugin`/`.aex` binary externally automatically restarts its worker and refreshes the Stage.
