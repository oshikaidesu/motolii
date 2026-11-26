---
name: motolii-shaders-and-fx
description: >
  Use Motolii's built-in shader shelves (`.fs`/`.wgsl`), film grain, chromatic aberration,
  bloom, halftone, glitch, blend modes, and live p5.js generative layers for cinematic texture and atmosphere.
---

# Motolii Shaders, Texture & Built-in FX

*(Distilled from `gokayfem/shader-skills` [MIT] and `whaleyxbt/claude-motion` [MIT] for Motolii's live engine.)*

## 1. Use Built-in Shelves Before Reinventing!

Motolii ships a huge library of real-time `.fs` / `.wgsl` / AviUtl / AE effects and animators.
- Call `list_shelves(kind: "effects", query: "grain")` (or `"glow"`, `"blur"`, `"halftone"`, `"glitch"`, `"chromatic"`, `"vignette"`, `"noise"`, `"bloom"`, `"outline"`, `"wave"`) to discover exact paths you can attach in one line via `fx: "/abs/path/effect.fs"`!
- Check `list_shelves(kind: "animators")` for ready-made motion expressions!

## 2. Cinema & Print Finish (Make Vectors Feel Expensive)

Raw flat shapes + plain text often look sterile ("PowerPoint"). Elevate the scene with **1–2 restrained surface/atmosphere layers**:
- **Blend modes (`props.blend`)** on graphic shapes/type: `"multiply"` for print ink feel, `"screen"` / `"add"` for light/glow, `"difference"` for avant-garde editorial inversion, `"overlay"` / `"soft_light"` for atmospheric integration.
- **3D Material depth (`props.shading`)**: give a hero shape or solid `"shading": "glass"` (`ior: 1.45, dispersion: 0.12`) or `"lacquer"` / `"lit"` (`metallic`, `roughness`, `scale_z`) so backdrop typography refracts right through it!
- **Custom `.fs` / `.wgsl` shader or live `.js` p5.js sketch**: when you want animated halftone, film grain, liquid distortion, aurora mesh, or reactive generative graphics, write a concise `.fs`/`.wgsl`/`.js` file and attach it via `fx` or `add(kind: "image", file: "...js")`, then verify compile status with `reload_file`.

## 3. Restraint Rule

- Never stack 5 heavy shaders that muddle the hero. Pick **at most 1–2 subtle texture/optical treatments** (e.g., subtle grain or chromatic edge) that serve the chosen art direction.
- Never `set` newly created `js_*` shader params in the same undo group as attaching `fx` — put clean defaults directly in the shader/script header.
