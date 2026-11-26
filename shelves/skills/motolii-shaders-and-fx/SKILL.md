---
name: motolii-shaders-and-fx
description: >
  Use Motolii's built-in shader shelves (`.fs`/`.wgsl`), calibrated optical post-processing
  (midtone film grain, radial chromatic aberration, hue-matched restrained glow), blend modes,
  3D materials, and live p5.js generative layers.
---

# Motolii Shaders, Optical Finish & Built-in FX

*(Distilled from `jangles-byte/atelier` [MIT], `gokayfem/shader-skills` [MIT], and `whaleyxbt/claude-motion` [MIT] for Motolii's live engine.)*

## 1. Use Built-in Shelves Before Reinventing

Motolii ships real-time `.fs` / `.wgsl` / AviUtl / AE effects and animators.
- Call `list_shelves(kind: "effects", query: "grain")` (or `"glow"`, `"blur"`, `"halftone"`, `"glitch"`, `"chromatic"`, `"vignette"`, `"noise"`, `"bloom"`, `"outline"`, `"wave"`) to grab exact shelf paths you can attach in one line via `fx: "/abs/path/effect.fs"`.
- Check `list_shelves(kind: "animators")` for ready-made motion expressions.

## 2. Cinema & Print Finish (Optical Rules That Make Vectors Look Expensive)

Raw flat shapes + plain text read as PowerPoint. Elevate the scene with **1–2 restrained, physically grounded treatments**:

- **Blend modes (`props.blend`)** on graphic shapes/type:
  - `"multiply"` for tactile risograph/print ink overprint on paper grounds.
  - `"difference"` for bold editorial/acid optical inversion across a hero.
  - `"screen"` / `"add"` for light beams and luminous accents; `"overlay"` / `"soft_light"` for atmospheric integration.
- **3D Material depth (`props.shading`)**: give a hero shape/solid `"shading": "glass"` (`ior: 1.45, dispersion: 0.12`) or `"lacquer"` / `"lit"` (`metallic`, `roughness`, `scale_z`) so backdrop typography refracts or reflects right through it.
- **Animated Midtone Film Grain** *(when writing custom `.fs` post-process)*:
  - Must be **animated** (`TIME` — static grain reads as a dirty monitor) and **midtone-weighted** (`float w = 4.0 * lum * (1.0 - lum);`, peaking in midtones and vanishing in pure blacks/whites, `amount ~0.02–0.06`). Bonus: kills smooth gradient banding automatically.
- **Radial Chromatic Aberration** *(edge-weighted, never uniform!)*:
  - Scale RGB offset by distance squared from center (`vec2 d = uv - 0.5; vec2 off = d * dot(d, d) * amount;`, `amount ~0.01–0.04`). Uniform aberration reads as a broken codec. Keep it subtle enough that it is felt only when toggled off.
- **Glow / Bloom Restraint Rules:**
  - Glow is a **spotlight, not a material** — max 1–2 glowing elements per scene.
  - **Inherit the element's hue** (never slap a muddy white halo on colored elements).
  - Keep radius tight and opacity restrained; if the glow reads as a separate shape instead of light, halve it. Light paper themes almost never earn glow.

## 3. Custom Shaders & Engine Guardrail

- Write concise `.fs`/`.wgsl` shaders or live `.js` p5.js generative layers (`add(kind: "image", file: "...js")`) for procedural fields, halftone, liquid warp, or reactive graphics, then verify compile status with `reload_file`.
- **Restraint:** never stack 5 heavy effects that muddle the hero — pick **at most 1–2** treatments that serve the chosen aesthetic world.
- **No same-turn `js_*` `set`:** never `set` newly created `js_*` shader params in the same undo group as attaching `fx` — put clean defaults directly in the shader/script header.
