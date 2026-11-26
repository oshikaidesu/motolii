---
name: motolii-art-direction
description: >
  Choose a bold, non-generic art direction for Motolii motion graphics — 5 distinct visual worlds
  (Editorial Cutout, Minimal Cinema, Acid/Chromatic Title, Japanese Vertical Editorial, Technical Telemetry),
  anti-slop rules, color discipline, and real visual composition. Read before designing any scene.
---

# Motolii Art Direction (Zero AI Slop, Zero Wireframe Clichés)

*(Distilled from `whaleyxbt/claude-motion` [MIT], `charlie947/motion-graphics-skills` [MIT], `jakubkrehel/skills` [MIT], and `nexu-io/open-design` [Apache-2.0] for live Motolii timelines.)*

## 1. Hard Anti-Slop Bans (Break These = Instant Rejection)

- **NEVER default to a cheesy black double-rectangle wireframe box** around the screen unless the user explicitly asked for a HUD/viewfinder!
- **NEVER write fake sci-fi placeholder jargon** (`LIVE FEED`, `60 FPS · SIGNAL`, `01/04`, `SEE / BEYOND`, `REV 2.6`) that has nothing to do with the actual subject of the scene! Use real words derived from the user's request or existing hero text.
- **NEVER use thin default Arial (`Arial Unicode`) for display headlines!** Always pair expressive system/project fonts (see `motolii-typography`).
- **Cards, color blocks, depth, and shaders — NOT lonely floating lines.** A couple of bare 2px strokes reads as PowerPoint; give the frame real mass, texture, contrast, or light.
- **One focal point per beat.** Every element either frames the hero, creates depth behind it, or reinforces its story — delete everything else.

## 2. Commit to ONE Visual Direction (Match the Hero & Mood!)

Pick ONE clear direction instead of mashing tropes together:

1. **Editorial Cutout / Kinetic Poster** *(bold, high-energy, magazine / Vox / title card)*
   - Oversized heavy condensed display type (`DIN Condensed Bold`, `Impact`, `Arial Black`) or dramatic high-contrast serif (`NewYorkItalic`, `Bodoni 72 Smallcaps Book`, `Georgia Bold Italic`) cropped tightly or spanning behind the hero (`place: "back"`).
   - High-contrast full-bleed color bands, crisp pill/tag blocks, asymmetric negative space, single electric accent color (`ff3b1f`, `e8ff2a`, `1e3aff`, etc.) — **no enclosing black frame boxes**.
2. **Minimal Cinema / Keynote** *(Apple launch film, luxury product, clean 3D showcase)*
   - Extreme restraint: 1–2 short, surgical lines of crisp geometric type (`SFNS`, `SFCompact`, `NewYork`), generous negative space, **one accent word** carrying the point, subtle `2.5d`/`3d` depth parallax.
   - Zero borders, zero corner ticks, zero clutter — let the hero and light breathe.
3. **Acid / Chromatic / Experimental Title** *(music visual, club, kinetic reel, Y2K/glitch)*
   - Use **blend modes** (`blend: "difference"`, `"screen"`, `"multiply"`, `"overlay"`) so oversized type and bold vector forms (`star`, `cog`, `ring`, `spiral`, `chamfer`) interact optically with the hero!
   - Layer built-in Motolii shaders (`list_shelves(kind: "effects")` — grain, chromatic aberration, halftone, glitch, bloom) so the image feels like analog print or film, not flat vector shapes.
4. **Japanese Graphic / Vertical Editorial** *(東京グラフィック・ポスター・MV)*
   - Pair vertical typography (`writing: "vertical"`, `Arial Unicode` or project CJK `.ttf`/`.otf`) along one edge with bold horizontal Latin display type or oversized numerals (`DIN Condensed Bold` / `Arial Black`) along the opposite axis.
   - Intentional asymmetry, crisp ink-on-paper or deep indigo/vermilion contrast, delicate `path` dividers (never heavy boxes).
5. **Restrained Telemetry / Viewfinder** *(ONLY when user explicitly asks for HUD / UI / tech frame)*
   - Single crisp outer margin OR minimal L-corner brackets (`file: "path"`, `stroke_width: 1.5`), never double-nested rectangles.
   - `SFNSMono` with wide tracking (`letter_spacing: 120`), genuine contextual labels, `anchor_x: -1` / `1` edge pinning.

## 3. Color & Depth Rules

- **Strict 2–3 color palette derived from the existing scene:** sample or harmonize with the hero/backdrop colors, plus **one** purposeful accent color (if everything is accent, nothing is).
- **Depth layering is mandatory:** use `place: "back"` (automatically lands above a full-frame background wallpaper and behind the hero!) for atmospheric monumental type/shapes, and `place: "front"` only for deliberate foreground accents or `difference`/`screen` overlays.
- **No accidental black frame 0:** unless the user wants a fade from black, frame 0 should already look intentional.
