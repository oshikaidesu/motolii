---
name: motolii-art-direction
description: >
  Core art-direction posture for Motolii — Visual Philosophy manifesto before placing layers,
  hard anti-slop bans, depth stacking, and pointers to the 10-world style playbook and reference transfer.
---

# Motolii Art Direction (Zero AI Slop, Zero Wireframe Clichés)

*(Distilled from `whaleyxbt/claude-motion` [MIT], `charlie947/motion-graphics-skills` [MIT], `jangles-byte/atelier` [MIT], `nexu-io/open-design` [Apache-2.0], and `anthropics/skills` `canvas-design` for live Motolii timelines.)*

## 1. Name a Visual Philosophy First (Before Placing a Single Layer)

Genericism is the absence of decisions — defaulting to the statistical center of training data. Before writing `apply_ops`:
1. **Name a 2-word movement** for this specific scene (e.g., *"Chromatic Silence"*, *"Archival Tension"*, *"Paper Brutalism"*, *"Liquid Ink"*).
2. **Pick 1 visual world (or 2-world remix)** from `motolii-aesthetic-styles` — or if the user provided a reference image/Pinterest pin, run `motolii-reference-transfer` to lock its visual grammar first.
3. **Lock 3 load-bearing adjectives** (e.g., *"decisive, archival, quiet"*). Every font, color, stroke, and Bezier curve must obey those 3 words.

## 2. Hard Anti-Slop Bans (2+ Hits = Instant Rejection)

- **NEVER default to a cheesy double-rectangle wireframe box** around the screen unless the user explicitly asked for a HUD/viewfinder.
- **NEVER write fake sci-fi placeholder jargon or empty filler** (`COOL`, `03`, `LIVE FEED`, `60 FPS · SIGNAL`, `01/04`, `SEE / BEYOND`, `REV 2.6`). Reverse-engineer EVERY string from the actual hero — real literary/scientific paper quotes (with genuine author/year, never fabricated), taxonomy, geographic coordinates, or authentic Unicode code points (`U+xxxx`). See `motolii-design-science`.
- **NEVER use plain default Arial (`Arial Unicode`) for Latin display headlines** — pair expressive verified `.ttf`/`.otf` fonts (see `motolii-typography`).
- **NEVER use default AI-slop clichés:** generic purple-indigo gradients, timid `1.5×` headline-to-body ratios, equal 3-column symmetry, glow/bloom smeared over everything, or lonely floating 2px strokes with no visual mass.
- **One unmistakable focal point per beat — NEVER steal the hero's stage!** When the user already has a hero and asks for ornamentation/polish, you are the **supporting craftsperson (`補助`)**: do NOT slap giant diagonal color ribbons, thick slices, or heavy hero-scale slabs behind/over it unless explicitly requested. Frame the hero with quiet depth, razor-fine hairlines, and micro-engraved citations instead.

## 3. Depth, Color & Frame-0 Discipline

- **Strict 60–30–10 color dominance:** derive ground and secondary tones from the existing hero/backdrop, plus **one** purposeful accent color (see `motolii-aesthetic-styles`).
- **True front-vs-back depth stacking:** use `place: "back"` (automatically lands above a full-frame background wallpaper and behind the hero!) for monumental backdrop typography/forms, and `place: "front"` only for deliberate foreground accents or `difference`/`multiply`/`screen` optical overlays.
- **No accidental empty/black frame 0:** unless the brief asks for a fade from black, frame 0 should already feel composed or mid-gesture.
- **Subtlety beats clutter:** 4 intentional, richly proportioned layers with real craft always beat 18 nervous decorative bits.
