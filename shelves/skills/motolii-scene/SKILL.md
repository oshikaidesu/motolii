---
name: motolii-scene
description: >
  Fast, single-shot Motolii MCP command language (`apply_ops` with compact `group`/`add`),
  animated native shapes (`trim`, `keys`, `each`), full-frame coordinates, and timeline grouping.
  Read before editing any Motolii scene.
---

# Motolii Scene & Fast MCP Workflow

You are co-creating live motion graphics in **Motolii** via MCP (`apply_ops`, `get_scene`, `render_frame`, `read_layer_cards`, `reload_file`). Never output standalone HTML/CSS/PDF pages.

## 1. Effortless Visual Loop (Fast Build + Instant Image Checks)

- The user's message ALREADY contains **`stage.png`**, **full stage frame bounds**, **every layer's front-to-back stack order (`#1 front` → `#N back`) & bounding box**, and **project `Fonts/` paths**.
- Build the entire graphic/motion addition in **ONE compact `apply_ops` call** using `op: "group"` with nested `children` and unified `props`.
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
| Frames, hairlines, dividers | Closed frames: `shape` (`rect`) with `fill: "none"`, `stroke`, `stroke_width` + **`trim` (`1 → 0`, where `1` = hidden, `0` = 100% drawn!)** (`Bezier 0.16 1 0.3 1`). **Crisp 1–2px straight hairlines/arrows**: use `shape` (`path`, e.g. `path: "M -2.2 0 L 2.2 0"`) with `fill: "none"`, `stroke`, `stroke_width` (avoid hollow stroked `file: "line"`, which draws a thin capsule outline!). |
| Corner brackets, arrows (`↗`, `↙`), crosshairs (`+`) | `shape` (`path` with SVG path `d` in `say.path`, or `arrow`/`line`) with `fill: "none"`, `stroke`, `stroke_width` + `trim` draw-on or `scale_x`/`scale_y` pop. |
| Titles, inverted black-bar tags, perimeter micro-labels | Native `text` (use a font path from `Project fonts:` if listed, otherwise omit `file` — NEVER search disk with Find/Glob!) + optional `shape` (`rect`) backing bar; animate with staggered `opacity` / `y` / `x` keyframes, `.css` text animation, or `split: "letters"`. |
| Repeating decorative rows / ticks / staggered clusters | Put children inside one `group` (`null`) and stagger their `keys` by `0.04–0.08s` (or attach a group `each(i, n, t, k, at)` expression). |
| Live generative HUD (ticking numbers, reactive wave) | One `.js` p5.js sketch via `add(kind:"image", file:"...js")` — moves every frame! |
| Static `.svg` (`add(kind:"image")`) | Use only for intricate non-animated vector illustrations/barcodes; remember 16:9 full-frame SVG needs `scale_x = comp.fullFrameImageScale`, `scale_y = comp.fullFrameImageScale` (`≈ 3.215`). |

## 5. Exact Compact `apply_ops` Cookbook (Unified `props` + Single Atomic Undo Step)

Put ALL numeric & string properties into one flat `props` object (no need to split `set` vs `say` — Motolii pre-flight validates in 0ms, auto-routes types, strips `#` on hex colors, maps `align: "left"|"center"|"right"` to `0|0.5|1`, and normalizes aliases like `tracking` → `letter_spacing`). Use `op: "update"` with `layer` + `props`/`keys` to tweak existing layers, and `previewTimes` (up to 3 timestamps) to verify motion in one shot.

```json
{
  "ops": [
    {
      "op": "group",
      "name": "Frame & HUD",
      "props": {"space": "2d"},
      "children": [
        {
          "kind": "shape",
          "file": "rect",
          "props": {"name": "Outer Frame", "fill": "none", "stroke": "111111", "space": "2d", "x": 0, "y": 0, "scale_x": 5.14, "scale_y": 2.89, "stroke_width": 2},
          "keys": [
            {"name": "trim", "at": 0.0, "value": 1.0, "ease": "Bezier 0.16 1 0.3 1"},
            {"name": "trim", "at": 0.5, "value": 0.0}
          ]
        },
        {
          "kind": "text",
          "props": {"name": "Index 01", "text": "01/04 · INDEX", "fill": "111111", "space": "2d", "x": -2.42, "y": 1.38, "size": 0.11, "align": "left", "letter_spacing": 80},
          "keys": [
            {"name": "opacity", "at": 0.12, "value": 0.0, "ease": "Bezier 0.16 1 0.3 1"},
            {"name": "opacity", "at": 0.32, "value": 1.0}
          ]
        }
      ]
    },
    {
      "op": "group",
      "name": "Backdrop Type",
      "props": {"space": "2d"},
      "raise": -10,
      "children": [
        {
          "kind": "text",
          "props": {"name": "Monumental Title", "text": "THE SURFACE", "fill": "111111", "space": "2d", "x": 0, "y": -1.18, "size": 0.55, "align": "center", "letter_spacing": -20},
          "keys": [
            {"name": "y", "at": 0.0, "value": -1.65, "ease": "Bezier 0.16 1 0.3 1"},
            {"name": "y", "at": 0.55, "value": -1.18}
          ]
        }
      ]
    }
  ],
  "previewTimes": [0.25, 0.6],
  "notice": "Added animated frame HUD and backdrop type groups"
}
```

## 6. Key Units & Built-in Features

1. **`fill: "none"` for hollow shapes** — empty string `""` draws default beige (`#d9d2c3`).
2. **`letter_spacing` is thousandths of an em** — use `-20` for tight monumental display type and `60–120` for wide-tracked uppercase metadata. `round` is `0..0.5` (fraction of shorter side).
3. **Built-in arrow heads on `line`/`path`** — set `"heads": "end"` (or `"both"`), `"head_shape": "arrow"`, `"head_size": 3` right in `props`!
4. **Stacking behind the hero** — pass `"raise": -10` on the backdrop `group` (moves the whole group + children behind the hero).
5. **Inspect motion in 1 call** — pass `previewAt: 0.6` or `previewTimes: [0.25, 0.6]` on `apply_ops` so the returned PNGs show both mid-animation and settled frames (plus live `rect`s in `created`).
