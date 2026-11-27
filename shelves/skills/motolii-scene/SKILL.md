---
name: motolii-scene
description: >
  Fast, single-shot Motolii MCP command language (`apply_ops` with compact `group`/`add`),
  animated native shapes (`trim`, `keys`, `each`), full-frame coordinates, and timeline grouping.
  Read before editing any Motolii scene.
---

# Motolii Scene & Fast MCP Workflow

You are co-creating live motion graphics in **Motolii** via MCP (`apply_ops`, `get_scene`, `render_frame`, `read_layer_cards`, `reload_file`). Never output standalone HTML/CSS/PDF pages.

## 1. Fastest Path: Direct SVG Import (`op: "import_svg"`) OR Native `group`

- **SVG-first for multi-element graphics, ornamentation, or complete compositions:** Write ONE clean `1920×1080` `<svg viewBox="0 0 1920 1080">` (or pass any real-world animated `.svg` verbatim via `{"op": "import_svg", "svg": "<svg ...>...</svg>"}` or `"file": "/abs/path.svg"`). Motolii compiles `<g>` (with anatomical `transform-origin` / SMIL rotate pivots) → `group`, `<use>`/`<symbol>` → instances, `<linearGradient>`/`<radialGradient>` → native ramps, `<clipPath>`/`<mask>` → native `group_mask`/`luma` mattes, shapes → editable `shape` (`path`), `<text>` → native `text`, `<image>` → native `image`, and standard CSS (`@keyframes`, `infinite`/`alternate` → native `*_loop`, negative `animation-delay`, `steps()`, `var()`/`calc()`, `:nth-child`/descendant selectors) + SMIL (`<animate>`, `<animateTransform>`, `<animateMotion>` with `<mpath>` & `rotate="auto"`, `calcMode="spline"` + `keySplines`, `repeatCount="indefinite"`) → native looping timeline keyframes automatically!
  - Use `data-place="back"|"front"` on any `<g>` or element for exact depth stacking behind/in front of the hero.
  - Shorthand motion attributes also work alongside CSS `@keyframes` & SMIL: `data-trim="0.15..0.60"` (draws `trim 1→0`), `data-fade="0.20..0.55"`, `data-slide-x="-0.35@0.0..0.6"` (or `"-40px@0.0..0.6"` in SVG px), `data-slide-y="-0.15@0.1..0.55"` (or `"30px@0.1..0.55"`), `data-blend="multiply|screen|difference"`.
- The user's message ALREADY contains **`stage.png`**, **full stage frame bounds**, **every layer's front-to-back stack order (`#1 front` → `#N back`) & bounding box**, and **project `Fonts/` paths**.
- **`apply_ops` automatically returns rendered preview PNG(s)** (`preview: true` by default; pass `previewAt: 0.6` or `previewTimes: [0.25, 0.6]`) AND `created` layer IDs with live `rect`s.
- **Inspect the image freely!** If anything overlaps the hero, sits at the wrong front/back depth, or feels tight, immediately refine with `op: "update"` (which also returns a fresh PNG!) or peek anytime with `render_frame(at / times)` or `get_scene()` (which ALSO returns the live preview PNG!).

## 2. Layer Stacking Order (Front vs. Back — Crucial for Depth!)

- Timeline order is **TOP (`#1 front`) = foreground (in front of hero)**, **BOTTOM (`#N back`) = background (behind hero)**.
- A `2d` group placed **behind** a `2.5d`/`3d` hero renders strictly **behind** the hero (so the hero overlaps or refracts through 3D glass over massive backdrop typography!).
- Use semantic stacking directly on any `group`, `add`, or `update`:
  - `"place": "back"` — moves the whole group + children behind ALL existing layers (ideal for `"Backdrop Type"`!).
  - `"place": "front"` — places the whole group + children in front of ALL existing layers (ideal for `"Frame & HUD"`!).
  - `"behind": <layerId>` / `"above": <layerId>` — places immediately behind or in front of a specific layer!

### Full Stage Frame & Coordinates
- Origin `(0, 0)` is the exact center; `+x` is RIGHT, `+y` is UP.
- On 16:9 (1920×1080): full frame `x = -2.858 .. +2.858` (width `5.716`), `y = -1.608 .. +1.608` (height `3.215`); 5% safe margin `x = -2.572 .. +2.572`, `y = -1.447 .. +1.447`. Always check the exact numbers given in the prompt or `comp` from `get_scene`.

## 3. Keep the Timeline Clean: Always Wrap Ornaments in Group Layers!

Adding 5–15 frame lines, corner ticks, arrows, and micro-labels as top-level layers clogs the user's timeline.
**Always organize related additions into 1–2 named groups** (e.g., `"Frame & HUD"`, `"Backdrop Type"`) using `op: "group"` with nested `children` (or `layers: [id1, id2]` to group existing layers). That way the timeline stays collapsible, tidy, and easy for the human to tweak together.

## 4. Animated Native Primitives First (Better than Static SVG!)

Prefer **animated native Motolii `shape` + `text` layers inside a `group`** over static SVG overlays so everything moves cleanly AND stays editable by the user in the timeline & Inspector:

| Element | Best Motolii native build (animated + editable!) |
|---|---|
| Frames, hairlines, dividers | Closed frames: `shape` (`rect`) with `fill: "none"`, `stroke`, `stroke_width` + **`trim` (`1 → 0`, where `1` = hidden, `0` = 100% drawn!)** (`Bezier 0.16 1 0.3 1`). **Crisp 1–2px straight hairlines/arrows**: use `shape` (`path`, e.g. `path: "M -2.2 0 L 2.2 0"`; note SVG `path` uses **`+y` DOWN**, unlike layer `y` which is `+y` UP!) with `fill: "none"`, `stroke`, `stroke_width` (avoid hollow stroked `file: "line"`, which draws a thin capsule outline!). |
| Corner brackets, arrows (`↗`, `↙`), crosshairs (`+`) | `shape` (`path` with SVG path `d` in `say.path`, or `arrow`/`line`) with `fill: "none"`, `stroke`, `stroke_width` + `trim` draw-on or `scale_x`/`scale_y` pop. |
| Titles, inverted black-bar tags, perimeter micro-labels | Native `text` (use a font path from `Project fonts:` if listed, otherwise omit `file` — NEVER search disk with Find/Glob!) + optional `shape` (`rect`) backing bar; animate with staggered `opacity` / `y` / `x` keyframes, `.css` text animation, or `split: "letters"`. |
| Repeating decorative rows / ticks / staggered clusters | Put children inside one `group` (`null`) and stagger their `keys` by `0.04–0.08s` (or attach a group `each(i, n, t, k, at)` expression). |
| Live generative HUD (ticking numbers, reactive wave) | One `.js` p5.js sketch via `add(kind:"image", file:"...js")` — moves every frame! |
| Static `.svg` (`add(kind:"image")`) | Use only for intricate non-animated vector illustrations/barcodes; remember 16:9 full-frame SVG needs `scale_x = comp.fullFrameImageScale`, `scale_y = comp.fullFrameImageScale` (`≈ 3.215`). |

## 5. Exact Compact `apply_ops` Pattern (Unified `props` + Single Atomic Undo Step)

Put ALL numeric & string properties into one flat `props` object (no need to split `set` vs `say` — Motolii pre-flight validates in 0ms, auto-routes types, strips `#` on hex colors, maps `align: "left"|"center"|"right"` to `0|0.5|1`, defaults omitted `start` to `0.0`, resolves verified `.ttf`/`.otf` font names like `"DIN Condensed Bold"` or `"Bodoni 72 Smallcaps Book"`, and assigns clean default names). Use `op: "update"` with `layer` + `props`/`keys` to tweak existing layers, and `previewTimes` (up to 3 timestamps) to verify motion in one shot.

```json
{
  "ops": [
    {
      "op": "group",
      "name": "Backdrop Type",
      "props": {"space": "2d"},
      "place": "back",
      "children": [
        {
          "kind": "text",
          "file": "DIN Condensed Bold",
          "props": {"name": "Headline", "text": "YOUR TITLE", "fill": "111111", "space": "2d", "x": 0, "y": -0.85, "size": 0.95, "align": "center", "letter_spacing": -25},
          "keys": [
            {"name": "y", "at": 0.0, "value": -1.45, "ease": "Bezier 0.16 1 0.3 1"},
            {"name": "y", "at": 0.55, "value": -0.85}
          ]
        }
      ]
    },
    {
      "op": "group",
      "name": "Accent Motion",
      "props": {"space": "2d"},
      "place": "front",
      "children": [
        {
          "kind": "shape",
          "file": "path",
          "props": {"name": "Rule", "path": "M -2.2 0 L 2.2 0", "fill": "none", "stroke": "111111", "stroke_width": 2, "space": "2d", "y": 1.25},
          "keys": [
            {"name": "trim", "at": 0.0, "value": 1.0, "ease": "Bezier 0.16 1 0.3 1"},
            {"name": "trim", "at": 0.45, "value": 0.0}
          ]
        }
      ]
    }
  ],
  "previewTimes": [0.25, 0.7],
  "notice": "Added animated backdrop type and accent group"
}
```

## 6. Key Units & Built-in Features

1. **`fill: "none"` for hollow shapes** — empty string `""` draws default beige (`#d9d2c3`).
2. **`letter_spacing` is thousandths of an em** — use `-20` for tight monumental display type and `60–120` for wide-tracked uppercase metadata. `round` is `0..0.5` (fraction of shorter side).
3. **Built-in arrow heads on `line`/`path`** — set `"heads": "end"` (or `"both"`), `"head_shape": "arrow"`, `"head_size": 3` right in `props`!
4. **Stacking behind the hero** — pass `"place": "back"` on the backdrop `group` (automatically moves the whole group + children behind the hero while staying above any full-frame background wallpaper).
5. **Inspect motion in 1 call** — pass `previewAt: 0.6` or `previewTimes: [0.25, 0.6]` on `apply_ops` so the returned PNGs show both mid-animation and settled frames (plus live `rect`s in `created`).
6. **Live CSS Flexbox / Bento Grid on Groups** — attach `fx: "flex_row.css"`, `"bento_grid.css"`, or any custom `.css` expression (`.group { display: flex|grid; } .item { ... }`) to an `op:"group"` to auto-layout and live-reflow its direct children via Motolii's built-in Blitz/Taffy CSS engine.
7. **Native `<clipPath>` & `<mask>` in `import_svg`** — `<clipPath>` compiles to native `group_mask: "mask"` (alpha matte) and `<mask>` compiles to `group_mask: "mask"` + `clip_matte: "luma"` (including gradient fades and animated masks).
8. **Native infinite keyframe loops (`<prop>_loop`)** — set `"rotate_loop": "cycle"`, `"scale_x_loop": "pingpong"`, `"x_loop": "offset"`, etc. in `props` (valid values: `none`, `cycle`, `pingpong`, `offset`) on any keyframed numeric property; `import_svg` emits these automatically for CSS `infinite` and SMIL `repeatCount="indefinite"`.
