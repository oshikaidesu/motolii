# `shelves/` — Bundled & User Content

[日本語](README.ja.md)

Motolii loads bundled assets from `shelves/` and user assets from your **user folder** (hot-reloaded immediately; user files override bundled ones of the same name):
- **macOS:** `~/Library/Application Support/Motolii/`
- **Windows:** `%APPDATA%\Motolii\`
- **Override:** `MOTOLII_OWN` environment variable

External formats follow their upstream specifications — see [`docs/CODING.md`](../docs/CODING.md) for upstream links and [`docs/design/expression_host_api.md`](../docs/design/expression_host_api.md) + [`motolii-host.d.ts`](motolii-host.d.ts) for host APIs (`layer()`, `stage`, `audio`, `midi`). This page covers only folder placement and Motolii-native script contracts.

## Folder & placement reference

| Folder | Appears in | File types & formats | Display name |
|---|---|---|---|
| `effects/` | Effects tab | `.wgsl`, `.fs` (ISF), `*.tgpu.js`, `.js` (three.js), `.mjs`, `.json` (Filament settings). Subfolders are organizational only (mirrored from AE categories: `blur/`, `color/`, `distort/`, `generate/`, `stylize/`, `transition/`, `key/`, `utility/`, `move/`, `geometry/`, `glitch/`; do not rename `sources/`). | `// Name:` or filename (`.fs` always uses filename) |
| `ae_plugins/` | Effects tab (subfolders → Packs) | User-placed or symlinked `.plugin` (macOS) / `.aex` (Windows); never bundled. See [`docs/AFTER_EFFECTS.md`](../docs/AFTER_EFFECTS.md). | Filename stem (`_` → space) |
| `aviutl_scripts/` | Effects tab (package → Pack) | Unmodified AviUtl2 packages (`.anm2`, `.obj2`, `@` files) in `<author>__<package>/` + `LICENSE` & `SOURCE.txt`. | Script name & `--label:`; pack after `__` |
| `create/` | Create tab (Recipes; `function each` also in Expression) | `// make` recipes, Cavalry point scripts, bare p5.js sketches (`.js`). Subfolders: `shapes/`, `cavalry/`, `repeats/`, `over_footage/`. | `// Name:` (bare p5 uses filename) |
| `expressions/` | Create tab (Expression) | `function each` (`.js`), bare AE expressions (`.js`, optional `// --property:position\|rotation\|scale\|opacity`), CodePen CSS `@keyframes` (`.css` + optional `.html`). | `// Name:` |
| `relations/` | Create tab (Expression) | Multi-layer `function relate` / `function force` (`.js`). | `// Name:` or filename |
| `looks/` | Effects / Looks tab | Saved `.motolii` + `.png` thumbnail. | Exact filename |
| `solids/` | 3D solid shapes | `.js` exporting `export function solid(k)` returning a three.js `BufferGeometry` (`k.w`, `k.h` + params). | `// Name:` |
| `ease/` | Ease shelf | `.way` easing formula (line 1 `// Name:`, body uses `a`, `b`, `u`, `p1`–`p4`, `bezier()`, `way()`). | `// Name:` or filename |
| `workspaces/` | Top-bar workspace switcher | `code.layout`. | `Code` |
| `skins/` | `View › Skin` menu | Theme folder (`theme.xml`, assets, fonts; see [`skins/README.md`](skins/README.md)). | Folder name |
| `extensions/` | Not a shelf | `hydra/get.sh` (fetches AGPL-3.0 `hydra-synth` into user `extensions/hydra/`). | — |

- **Paste instead of files (`⌘V`):** Shadertoy, GLSL Sandbox, twigl, Bonzomatic, p5.js, three.js TSL, Paper.js, Two.js, Dwitter, tixy, Turtletoy, Hydra, CSS `@keyframes`, and bare AE expressions can be pasted straight onto the Stage/Layer.
- Legacy user folders (`recipes/`, `animators/`, `ways/`) remain supported.

---

## Motolii-native script contracts

Every `.js` file may start with leading `//` comment lines (see [Header directives](#header-directives)) or a `const knobs = { ... }` [`leva`](https://github.com/pmndrs/leva) block.

### `expressions/` — `function each(i, n, t, k[, at])`
Runs per copy/character (`i` = 0-based index, `n` = count, `t` = seconds since layer start, `k` = params + `duration`, `round`, `px`, `wide`, `high`, `id`, `time`; optional `at` = accumulated `{ x, y, z }`).
- **Return:** `{ x, y, z, size, scale_x, scale_y, scale_z, rotate, rotate_x, rotate_y, opacity, colour }`. Positions/rotations add across stacked expressions; scales/opacity multiply.
- **Rigid bodies (Jolt):** Returning `mass` (`0` = kinematic) enables 2D Jolt Physics (`force: [x, y]`, `gravityFactor`, `restitution`, `friction`; `1 m = 100 px`).
- **Helpers:** `ease(name, u)`, `animate(i, n, t, k, a)` (Cavalry style), `cavalry.random(...)`, `AE.compile` / `AE.run`, plus host APIs in [`motolii-host.d.ts`](motolii-host.d.ts). (No p5 globals — use `Math.*`.)

### `relations/` — `function relate(things, t, k[, was])` / `function force(things, t, k)`
Runs across selected/grouped layers (`things`) with p5 math helpers (`sin`, `TWO_PI`, `lerp`, `noise`, `createVector`, `ease`) and `d3-force-3d` (enabled when referencing `d3.`).
- Each item has `i`, `id`, `w`, `h`, `near` (Falloff `0..1`), `from` (`{ x, y }`), `x`, `y`, `z`, `size`, `rotate`, `rotate_x`, `rotate_y`, `opacity` (`force` adds `vx`, `vy`, `vz`, `home`, `index`).
- `relate`: returns `[{ i, ...changes }]` or mutates in place. 3 args auto-weight deltas by `near`; 4th arg `was` passes previous frame state (60 fps sequential, manual `near`). A `lag` track staggers Strength by `lag` seconds per layer.
- `force`: mutates velocities/positions in place at 60 fps; custom properties persist across frames.

### `create/` — `// make` recipes & p5.js sketches
- Comment directives: `make <kind> <value>` (first layer: `shape rect|circle|polygon|star|line|ring|arc|arrow|squircle|cog|path|spiral|chamfer|null`, `solid ring|gem|cube|ball|sketch`, `picture <path>`), `then <kind> <value>`, `set <prop> <val>` (`first`/`before`/`behind`), `say <prop> <text>` (`script this|<Recipe>|<path>`), `here`, `fit fit|fill|stretch`, `key <prop> <sec> <val>`.
- Bare p5.js sketches run on upstream p5.js in QuickJS-ng at 60 fps (`loadImage` resolves sibling `<SketchName>/`; optional `p5.sound.min.js` under `engine/third_party/js/p5/addons/`).

### `@compute` mesh modifiers (`effects/*.wgsl`)
Deforms a layer's `solids/` mesh (`solids/Plane.js` for flat layers) with `@compute @workgroup_size(64)` (`global_invocation_id.x` = vertex index). Declare only used Group 0 bindings: `0` uniform struct (`time`, then params), `2` source positions (`array<f32>`, xyz), `4` UVs, `6` output positions, `8` source normals, `10` output normals, `12` source tangents (xyzw). See `effects/geometry/tg_simple_points.wgsl`.

---

## Header directives

Line 1: `// Name: description`. Parameters (`// --<kind>@<name>:<Label>,...`, read as `k.<name>`):

| Directive | Meaning |
|---|---|
| `// --track@name:Label,min,max,default[,step]` | Numeric slider |
| `// --check@name:Label,default` | Boolean toggle (`0`/`1`) |
| `// --select@name:Label,opt1,opt2,...` | Dropdown (`opt1` default) |
| `// --picture@name:Label` | Layer image input |
| `// --sound@name:Label,fft,512` / `audiolink,128` | Audio layer input or stage-shared `128×8` R16F AudioLink bus |
| `// --pad:spec` / `// --bypass:param` | Bounded spill margin (`0`, `<px>`, `<param>*<scale>+<base>:<cap>`) / skip GPU pass when `<= 0` (ISF JSON: `"PAD"`, `"BYPASS"`) |
| `// --compute[:N]` | WebGPU compute pass (`:N` = persistent `vec4f` state slots) |
| `// --group:Name` … `// --group` | Collapsible parameter group |
| `// --macro@name:Label,default -> param min max, ...` | Single `0..1` macro driving multiple params |
| `// --label:Cat` / `// --about:Desc` / `// --tag:t1 t2` | Shelf metadata & search tags |

For WESL WGSL UI attributes (`@range`, `@color`, etc.) and script safety directives (`--max_parts`, `--timeout_ms`, `--shader_material`, etc.), see [`docs/CODING.md`](../docs/CODING.md).

## Naming rules & external data
- **Never rename shipped files** — saved projects resolve shelf items by filename (moving between subfolders is safe).
- Keep internal helper modules in `engine/community/`, not `shelves/`.
- Fallback fonts, `gflanguages`, and WordNet live under `engine/third_party/` (extendable via user `fonts/` and `words/`). Code wiring: [`docs/ARCHITECTURE.md#where-the-shelves-are-read`](../docs/ARCHITECTURE.md#where-the-shelves-are-read).
