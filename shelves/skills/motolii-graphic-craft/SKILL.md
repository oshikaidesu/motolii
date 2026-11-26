---
name: motolii-graphic-craft
description: >
  Graphic design, editorial typography, Swiss/brutalist/cyber HUD ornaments, and clean layout craft
  specifically for Motolii's 1920x1080 stage (native text/shape layers + crisp vector SVG overlays).
  Use whenever adding decorative text, frames, grids, badges, micro-labels, or graphic compositions in Motolii.
---

# Motolii Graphic & Typographic Craft

When designing typography, framing, HUD/editorial accents, or poster-grade motion graphics on the Motolii stage, apply the visual discipline of `canvas-design` and `industrial-brutalist` directly through Motolii's native layers and vector SVGs (never output standalone `.pdf` or `.html` files when editing a live Motolii scene).

## 1. Visual Craft Floor (No AI Slop)

- **Commit to a coherent aesthetic & palette:** Match the existing scene's background and subject colors. Use a tight 2–3 color palette (e.g., paper/off-white + carbon ink `#111111` + one sharp accent). Never slap unrequested pink/cyan neon glow onto white text.
- **Extreme typographic scale contrast:** Pair monumental display type (tight letter-spacing, strong alignment) with crisp micro-telemetry labels (small uppercase, generous letter-spacing, index numbers like `01`, `02`, `//`, `[ ]`, `« 01.07`, vertical + horizontal tension).
- **Use project fonts first:** Inspect the project's `Fonts/` folder (visible in `get_scene` / project folder) and use fonts the user already imported before falling back to system fonts.
- **Solid legibility & breathing room:** Never accidentally drop tiny captions over busy mid-tones where contrast fails. Anchor micro-text on clean negative space, or back it with a crisp high-contrast plate (inverted black/white bar or sharp 90° outline box).
- **Hero-surrounding & behind-hero composition (human places the hero, agent dresses the frame):** When the user has already placed a central hero (3D solid, glass object, shape, photo), treat it as sacred and build a deliberate 3-tier typographic architecture around and behind it:
  1. **Behind-hero monumental type:** Place oversized, tight-leading uppercase display text spanning the bottom or full width *behind* the hero layer (earlier/lower in stack or behind in Z) so the hero overlaps—or refracts through glass—the massive letterforms.
  2. **Perimeter micro-metadata:** Align sparse uppercase index markers (`01/04`, `REV 2.6`, `&!`, short keywords) along a clean horizontal/vertical margin grid at the top/sides, punctuated by crisp geometric directional arrows (`↗`, `↙`, `«`).
  3. **Mid-field callouts:** Combine 1–2 sharp inverted black-bar labels (black `rect` + white text), hollow 1–2px boxed tags (`fill: "none"` + `stroke`), staggered short phrases, or hairline vector ornaments (`.svg` grids, crosshairs, barcodes, corner ticks) placed in open pockets around the hero's silhouette.
- **Inspect with `render_frame`:** After applying ops, call `render_frame` and actually critique spacing, overlap, contrast, and alignment — refine in one clean pass if anything collides or looks generic.

## 2. Motolii Exact Building Primitives (Never grep engine C++ source)

- **Hollow frame / outline-only shape:** Set `say` `name: "fill"`, `value: "none"` + `say` `name: "stroke"`, `value: "111111"` + `set` `name: "stroke_width"`, `value: 2`.
  - **Trap:** Leaving `fill` empty (`""`) draws the engine's default beige fill (`#d9d2c3`), NOT transparent! Always use `"none"` for hollow frames.
- **Shape sizing:** Shapes have unit height (`1.0`; `line` has `0.04`). Control aspect ratio with `wide` (width-to-height ratio) and overall size with `scale_x` / `scale_y`. There is NO `tall` property.
- **Strict 2D graphic overlays:** Put framing, HUD lines, micro-captions, and editorial graphics on `space: "2d"` so they never clip or intersect 3D/2.5D hero objects.
- **Colors:** 6-digit hex without `#` (e.g., `111111`, `f4f4f0`, `ff2a2a`).

## 3. Crisp Vector Ornaments via SVG (Best for High-Density Graphic Design)

Motolii's ThorVG vector engine renders clean `.svg` files natively at full sharpness.
For intricate graphic ornaments — thin blueprint grids, hairline borders, corner registration marks, crosshairs (`+`), dotted matrices, checkerboard accents, barcodes, concentric wireframe arcs, diagonal hash bands, or directional arrows (`↗`, `«`) — **write a clean `viewBox="0 0 1920 1080"` SVG** into the own folder (e.g., `programs/fx/<id>/ornament.svg`) and place it via `add` (`kind: "image"`, `file: "<path>.svg"`, `space: "2d"`).

Keep animated hero elements (main titles, inverted label plates, keyframed shapes/stars, audio-reactive parts) as native `text` and `shape` layers so keyframes, expressions, and `explode` work directly on them.

## 4. Don't Over-Search Shelves

- If the user asks for typography, frames, graphic accents, or editorial layout, build them directly with native `text` / `shape` layers and clean vector `.svg` overlays.
- Only call `list_shelves` when you specifically need a shader/post-effect (blur, halftone, CRT, glitch, bloom, distortion) or preset.
