---
name: motolii-scene
description: >
  Exact Motolii MCP command language (`apply_ops`, `get_scene`, `render_frame`), full-frame stage
  coordinate system, and how to translate SVG, CSS, JS, and shader knowledge directly into live
  Motolii layers. Read before editing any Motolii scene.
---

# Motolii Scene & MCP Command Language

You are editing a **live Motolii motion-graphics stage** via MCP tools (`get_scene`, `apply_ops`, `render_frame`, `read_layer_cards`, `reload_file`). Never write standalone HTML pages, Tailwind, React, or PDFs — translate your visual and coding skills directly into Motolii primitives below.

## 1. Full Stage Frame & Coordinates (Read `comp` from `get_scene` first)

- Origin `(0, 0)` is the **center** of the frame; `+x` is **RIGHT**, `+y` is **UP**.
- Full visible frame bounds in stage units (on 16:9 1920×1080):
  - `x`: `comp.left .. comp.right` (`≈ -2.858 .. +2.858`, `comp.stageWidth ≈ 5.716`)
  - `y`: `comp.bottom .. comp.top` (`≈ -1.608 .. +1.608`, `comp.stageHeight ≈ 3.215`)
  - 5% safe margin: `comp.safeLeft .. comp.safeRight`, `comp.safeBottom .. comp.safeTop`
- Every existing layer in `get_scene` reports `rect: {left, right, bottom, top}` in stage units so you can measure open space around the hero precisely.

## 2. Translating Web / Code Skills into Motolii Primitives

| What you want to make | How to build it in Motolii |
|---|---|
| Titles, micro-labels, captions, vertical/horizontal type | Native `text` layer (`add` `kind:"text"`). Prefer fonts from the project's `Fonts/` folder. |
| Solid plates, inverted black bars, hollow frames, simple shapes | Native `shape` layer (`add` `kind:"shape"`, `file:"rect"` / `line` / `circle` / `star` / `polygon` / `ring` / `arc` / `arrow` / `path`). |
| Dense vector ornaments (hairline grids, crosshairs `+`, corner brackets, barcodes, checker patterns, dotted matrices, arrows `↗ ↙`, concentric rings) | Write one crisp **`.svg`** with `viewBox="0 0 1920 1080"` into `$ownFolder/programs/fx/<id>/deco.svg`, then `add(kind:"image", file:"<path>.svg")` with `space:"2d"`, `x:0`, `y:0`, **`scale_x: comp.fullFrameImageScale`, `scale_y: comp.fullFrameImageScale`**. |
| Per-letter / per-word kinetic text animation | Native `key` keyframes, a `.css` animation file (`fx`), or a `.js` expression (`say` `name:"script"`). |
| Post-effects (halftone, CRT, glitch, bloom, blur, distortion) | Attach a `.fs` / `.wgsl` shader via `fx` (use `list_shelves` only when you actually want a shelf shader/preset). |

## 3. Exact `apply_ops` Cookbook (Single Atomic Undo Step)

Layer IDs: `0` = Stage, `-1` = most recently added layer in this `apply_ops` call, `>0` = existing layer ID from `get_scene`.

```json
{
  "ops": [
    {"op": "add", "kind": "text", "file": ""},
    {"op": "say", "layer": -1, "name": "name", "word": "Hero Title"},
    {"op": "say", "layer": -1, "name": "text", "word": "THE SURFACE"},
    {"op": "say", "layer": -1, "name": "file", "word": "/abs/path/to/Font.otf"},
    {"op": "say", "layer": -1, "name": "fill", "word": "111111"},
    {"op": "say", "layer": -1, "name": "space", "word": "2d"},
    {"op": "say", "layer": -1, "name": "align", "word": "center"},
    {"op": "set", "layer": -1, "name": "size", "value": 0.42},
    {"op": "set", "layer": -1, "name": "x", "value": 0.0},
    {"op": "set", "layer": -1, "name": "y", "value": -1.25},
    {"op": "raise", "layer": -1, "value": -10}
  ],
  "notice": "Added backdrop title"
}
```

### Hollow outline-only frame (critical)
```json
[
  {"op": "add", "kind": "shape", "file": "rect"},
  {"op": "say", "layer": -1, "name": "space", "word": "2d"},
  {"op": "say", "layer": -1, "name": "fill", "word": "none"},
  {"op": "say", "layer": -1, "name": "stroke", "word": "111111"},
  {"op": "set", "layer": -1, "name": "stroke_width", "value": 2},
  {"op": "set", "layer": -1, "name": "scale_x", "value": 5.14},
  {"op": "set", "layer": -1, "name": "scale_y", "value": 2.89}
]
```

### Keyframes, stacking, and cleanup
- **Stack order:** `{"op":"raise","layer":id,"value":-10}` sends a layer behind the hero; positive brings it forward.
- **Keyframes:** `{"op":"key","layer":id,"name":"y","at":0.0,"value":-1.8,"ease":"Bezier 0.2 0 0.2 1"}`
- **Stage backdrop (`layer: 0`):** `say` `behind:"colour"`, `background:"f4f4f0"` (or `"0b1018 1e3a5f"` + `background_gradient:"linear"` + `set` `background_angle`).
- **All verbs:** `add`, `set`, `say`, `raise`, `key`, `fx`, `pivot`, `explode` (`letters|strokes`), `outline`, `remove`, `select`, `time`, `play`, `undo`, `redo`, `create`, `psd`, `later`. Call `get_host_reference(topic:"ops")` if you need the full property list.

## 4. Traps to Avoid (Never grep engine C++ source)

1. **`fill: ""` is NOT transparent** — empty fill draws default beige (`#d9d2c3`). Always use `fill: "none"` for hollow shapes.
2. **Colors have NO `#`** — 6-digit hex only (`111111`, `f4f4f0`, `ff2a2a`).
3. **No `tall` property** — shape aspect uses `wide` (width/height) and overall size uses `scale_x` / `scale_y`.
4. **Full-frame `.svg` / `image` scale** — an image defaults to height `1.0` stage unit (only ~31% of a 16:9 frame). Multiply by `comp.fullFrameImageScale` (`comp.stageHeight`, `≈ 3.215`) on both `scale_x` and `scale_y` so a `1920x1080` SVG aligns 1:1 with the full frame.
5. **Do not `set` new `js_*` params in the same `apply_ops` batch as attaching the script/shader** — put initial values in the code defaults.
