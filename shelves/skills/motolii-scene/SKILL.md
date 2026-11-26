---
name: motolii-scene
description: >
  Fast, single-shot Motolii MCP command language (`apply_ops` with compact `group`/`add`),
  animated native shapes (`trim`, `keys`, `each`), full-frame coordinates, and timeline grouping.
  Read before editing any Motolii scene.
---

# Motolii Scene & Fast MCP Workflow

You are co-creating live motion graphics in **Motolii** via MCP (`apply_ops`, `get_scene`, `render_frame`, `read_layer_cards`, `reload_file`). Never output standalone HTML/CSS/PDF pages.

## 1. Speed Rule: 1–2 Round-Trips Total

- The user's message ALREADY contains **`stage.png`**, **full stage frame bounds**, **every layer's position & bounding box**, and **project `Fonts/` paths**.
- **Do NOT waste turns** calling `get_scene`, `read_layer_cards`, `list_shelves`, or shell `ls` before your first edit unless you are genuinely missing information.
- Build the entire graphic/motion addition in **ONE compact `apply_ops` call** using `op: "group"` with nested `children` and inline `say`/`set`/`keys`/`raise`.
- **`apply_ops` automatically returns the rendered preview PNG** (`preview: true` by default) and `created` layer IDs — inspect that returned PNG directly instead of calling `render_frame` separately! Only do a 2nd polish pass if the preview shows an actual overlap or framing issue.

## 2. Full Stage Frame & Coordinates

- Origin `(0, 0)` is the exact center; `+x` is RIGHT, `+y` is UP.
- On 16:9 (1920×1080): full frame `x = -2.858 .. +2.858` (width `5.716`), `y = -1.608 .. +1.608` (height `3.215`); 5% safe margin `x = -2.572 .. +2.572`, `y = -1.447 .. +1.447`. Always check the exact numbers given in the prompt or `comp` from `get_scene`.

## 3. Keep the Timeline Clean: Always Wrap Ornaments in Group Layers!

Adding 5–15 frame lines, corner ticks, arrows, and micro-labels as top-level layers clogs the user's timeline.
**Always organize related additions into 1–2 named groups** (e.g., `"Frame & HUD"`, `"Backdrop Type"`) using `op: "group"` with nested `children` (or `layers: [id1, id2]` to group existing layers). That way the timeline stays collapsible, tidy, and easy for the human to tweak together.

## 4. Animated Native Primitives First (Better than Static SVG!)

Prefer **animated native Motolii `shape` + `text` layers inside a `group`** over static SVG overlays so everything moves cleanly AND stays editable by the user in the timeline & Inspector:

| Element | Best Motolii native build (animated + editable!) |
|---|---|
| Frames, hairlines, dividers | `shape` (`rect` / `line`) with `fill: "none"`, `stroke`, `stroke_width` + **`trim` (`0 → 1`)** keyframe animation (`Bezier 0.16 1 0.3 1`) so borders draw themselves cleanly! |
| Corner brackets, arrows (`↗`, `↙`), crosshairs (`+`) | `shape` (`path` with SVG path `d` in `say.path`, or `arrow`/`line`) with `fill: "none"`, `stroke`, `stroke_width` + `trim` draw-on or `scale_x`/`scale_y` pop. |
| Titles, inverted black-bar tags, perimeter micro-labels | Native `text` (use a font path from `Project fonts:` if listed, otherwise omit `file` — NEVER search disk with Find/Glob!) + optional `shape` (`rect`) backing bar; animate with staggered `opacity` / `y` / `x` keyframes, `.css` text animation, or `split: "letters"`. |
| Repeating decorative rows / ticks / staggered clusters | Put children inside one `group` (`null`) and stagger their `keys` by `0.04–0.08s` (or attach a group `each(i, n, t, k, at)` expression). |
| Live generative HUD (ticking numbers, reactive wave) | One `.js` p5.js sketch via `add(kind:"image", file:"...js")` — moves every frame! |
| Static `.svg` (`add(kind:"image")`) | Use only for intricate non-animated vector illustrations/barcodes; remember 16:9 full-frame SVG needs `scale_x = comp.fullFrameImageScale`, `scale_y = comp.fullFrameImageScale` (`≈ 3.215`). |

## 5. Exact Compact `apply_ops` Cookbook (Single Atomic Undo Step)

```json
{
  "ops": [
    {
      "op": "group",
      "name": "Frame & HUD",
      "say": {"space": "2d"},
      "children": [
        {
          "kind": "shape",
          "file": "rect",
          "say": {"name": "Outer Frame", "fill": "none", "stroke": "111111", "space": "2d"},
          "set": {"x": 0, "y": 0, "scale_x": 5.14, "scale_y": 2.89, "stroke_width": 2},
          "keys": [
            {"name": "trim", "at": 0.0, "value": 0.0, "ease": "Bezier 0.16 1 0.3 1"},
            {"name": "trim", "at": 0.5, "value": 1.0}
          ]
        },
        {
          "kind": "text",
          "say": {"name": "Index 01", "text": "01/04 · INDEX", "fill": "111111", "space": "2d"},
          "set": {"x": -2.42, "y": 1.38, "size": 0.11, "align": 0},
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
      "say": {"space": "2d"},
      "raise": -10,
      "children": [
        {
          "kind": "text",
          "say": {"name": "Monumental Title", "text": "THE SURFACE", "fill": "111111", "space": "2d"},
          "set": {"x": 0, "y": -1.18, "size": 0.55, "align": 0.5},
          "keys": [
            {"name": "y", "at": 0.0, "value": -1.65, "ease": "Bezier 0.16 1 0.3 1"},
            {"name": "y", "at": 0.55, "value": -1.18}
          ]
        }
      ]
    }
  ],
  "notice": "Added animated frame HUD and backdrop type groups"
}
```

## 6. Traps to Avoid (Never grep engine C++ source)

1. **`fill: "none"` for hollow shapes** — empty string `""` draws default beige (`#d9d2c3`).
2. **Colors have NO `#`** — 6-digit hex only (`111111`, `f4f4f0`, `ff2a2a`).
3. **No `tall` property** — use `wide` (width/height ratio) and `scale_x` / `scale_y`.
4. **Stacking behind the hero** — pass `"raise": -10` on the backdrop `group` (propagates cleanly to its children so the whole group sits behind the hero!).
5. **Keyframes at `at: 0`** — if you animate `trim` or `opacity` from `0` at `t=0`, also check `previewAt` (e.g. `previewAt: 0.6`) on `apply_ops` so the returned PNG shows the settled hero frame instead of the blank `t=0` start!
