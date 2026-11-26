---
name: motolii-aesthetic-styles
description: >
  10 curated non-SaaS graphic, editorial, print, and cinema art-direction worlds for Motolii
  (Swiss, Japanese Ma, Risograph, Chiaroscuro/A24, Criterion Archival, Constructivist, Museum Gallery,
  Acid PV, Industrial Blueprint, Tactile Collage) plus 2-style Remix Arbitration and 60-30-10 color rules.
---

# Motolii Aesthetic Worlds & Remix Playbook

*(Distilled from `rohitg00/awesome-claude-design` [MIT], `howardz27/poster-generator-skill` [MIT], `jangles-byte/atelier` [MIT], and `caoxg/claude-skill-aesthetic-foundations` [MIT] for Motolii.)*

Commit to **ONE** world below — or **remix at most TWO** with explicit arbitration (never blend 3+ into mud). Every font below is a verified Motolii `.ttf`/`.otf` family (never `.ttc`).

## 1. Ten Curated Visual Worlds

1. **Swiss / International Grid**
   - *DNA:* Strict implied grid, asymmetric balance, massive scale contrast (`6×+` between headline and micro label), objective authority.
   - *Type & Palette:* `DIN Condensed Bold` or `Arial Black` + `SFNS`; near-monochrome (`f5f4f0` / `111111`) + 1 saturated primary (`e62b1e` / `1b3bff` / `d8ff00`).
   - *Motion:* Exact, zero bounce (`Bezier 0.22 1 0.36 1`). *Failure mode:* timid `1.5×` size contrast looks like a plain slide.
2. **Japanese Ma (間) & Vertical Editorial**
   - *DNA:* Emptiness IS the main subject (`60–80%` active negative space), off-center focal weight, poetic quietness.
   - *Type & Palette:* Vertical `writing: "vertical"` (`Arial Unicode` or project CJK `.ttf`/`.otf`) counterbalanced by crisp serif (`NewYork` / `BigCaslon`) or condensed numeral; washi cream (`f4f0e8`), sumi ink (`181615`), indigo (`1c2b4a`), single vermilion seal (`c83226`).
   - *Motion:* Slow breath, delicate `trim` hairlines. *Failure mode:* tourist clichés (fake brush fonts, red sun circles, crowded zen ornaments).
3. **Risograph / Indie Zine Print**
   - *DNA:* Tactile 2–3 ink overprint on warm paper, playful blocks, slight intentional offset/misregistration.
   - *Type & Palette:* `Arial Black` / `DIN Alternate Bold` + `SFNSMono`; warm off-white paper (`f7f3e8`) + 2 vivid inks (`f237a1` fluo pink + `2c40a7` soy blue, or `ff5c28` + `147a6c`) using `blend: "multiply"` where shapes overlap + subtle grain/halftone shader.
   - *Motion:* Crisp stepped or tactile pop. *Failure mode:* glossy corporate gradients or 6+ ink colors.
4. **Chiaroscuro / A24 Cinema**
   - *DNA:* Theatrical light-vs-shadow slabs, film-poster boldness, razor-sharp `round: 0` geometry.
   - *Type & Palette:* High-contrast serif (`NewYorkItalic` / `Bodoni 72 Smallcaps Book` / `BigCaslon`) or bold nameplate (`DIN Condensed Bold`); deep ink black (`080808`) & paper white (`f7f5f0`), with **one decisive crimson/amber note (`eb2323` / `ff5d1f`) appearing ONCE per frame**.
   - *Motion:* Confident glides, long reading holds, zero bounce. *Failure mode:* two red accents competing in the same frame.
5. **Criterion Archival / Warm Editorial**
   - *DNA:* Curated film-library gravitas — warm paper tone + spine-of-book catalog metadata strip.
   - *Type & Palette:* `NewYork` / `Georgia Bold Italic` display + `SFNSMono` wide-tracked (`letter_spacing: 120`) catalog tags (year, chapter, edition); warm cream (`faf8f2`), charcoal ink (`1a1614`), archival red stamp (`b32418`) — or dark mirror (`14110d` / `f4f0e6`).
   - *Motion:* Calm page-turn ease (`Bezier 0.4 0 0.2 1`), hairline rule draw-on (`trim: 1→0`).
6. **Constructivist / Diagonal Kinetic**
   - *DNA:* Urgent campaign energy, bold diagonal momentum (`rotate: -8..-18`), massive solid geometric slabs against condensed type.
   - *Type & Palette:* `Impact` / `DIN Condensed Bold`; cream (`f2ead8`), charcoal (`141414`), decisive signal red (`d92323`) or ochre (`e6a817`).
   - *Motion:* Hard-out snaps (`Bezier 0.16 1 0.3 1`), bold wipe/slide entrances. *Failure mode:* unreadable tilted tiny copy (keep details horizontal!).
7. **Museum Label / Gallery Luxury**
   - *DNA:* The hero object/3D sculpture owns the room; typography acts as obsessive wall text.
   - *Type & Palette:* `NewYork` or `SFNS` with wide tracking (`140–200`) at tiny scale (`0.08–0.11`) pinned cleanly to one corner (`anchor_x: -1` or `1`); gallery plinth tones (`efede8` or `111113`), zero or hairline accent.
   - *Motion:* Ultra-restrained slow parallax & focus settle. *Failure mode:* no dominant focal hero — one massive object is mandatory.
8. **Acid / Chromatic Club & Fast-Cut PV**
   - *DNA:* Experimental music-visual energy where oversized type & graphic forms optically collide with the hero.
   - *Type & Palette:* `Arial Black` / `DIN Condensed Bold` / `Impact` with `blend: "difference"`, `"screen"`, or `"overlay"`, paired with bold vectors (`star`, `cog`, `ring`, `spiral`, `chamfer`) and edge-weighted chromatic aberration + animated grain.
   - *Motion:* Beat-synced fast cuts, punchy overshoots on 1 hero beat, kinetic letter splits (`split: "letters"`).
9. **Industrial / Technical Blueprint** *(ONLY when the brief asks for engineering/HUD/specs)*
   - *DNA:* Engineering-drawing honesty: crisp 1–2px `path` hairlines, real contextual readouts, zero nested double-rectangle boxes.
   - *Type & Palette:* `DIN Alternate Bold` + `SFNSMono`; graphite (`14161a`) or blueprint blue (`133463`) + safety orange (`ff5500`).
   - *Motion:* Plotter draw-on (`trim: 1→0`), crisp linear ticks only on numeric counters.
10. **Organic / Tactile Collage**
    - *DNA:* Human-made cutout warmth: overlapping scale jumps, subtle imperfect tilt (`rotate: ±1.5..3`), warm paper/film surface.
    - *Type & Palette:* `BigCaslon` / `Georgia Bold Italic` + `SFNS`; warm terracotta/sand/olive naturals + 1 vivid focal accent.
    - *Motion:* Slightly playful settle (`Bezier 0.55 0 0.2 1.12`) with soft follow-through.

## 2. Two-Style Remix Arbitration

Want something fresher than a single label? Blend **2 worlds** (e.g., *Criterion Archival 55% × Japanese Ma 45%*, or *Swiss Grid 60% × Risograph Print 40%*) and explicitly decide **3 arbitration slots** before building:
1. **Surface winner:** Which world sets the ground color, negative space, and texture?
2. **Type winner:** Which world sets the headline voice vs metadata voice?
3. **Accent & motion winner:** Which world supplies the **single** accent color and Bezier temperament?

## 3. Color Discipline (Works Across Every World)

- **60–30–10 dominance:** ~60% neutral ground/breathing space, ~30% hero/secondary mass, ≤ 10% full-chroma accent. A frame that is 40% accent has no accent.
- **Value-first hierarchy (Grayscale test):** Lightness (value) builds hierarchy; hue is flavor. Two saturated colors of equal lightness collapse into mud when squinted at.
- **One loudest color per frame:** Never give two unrelated elements full-chroma competing hues.
