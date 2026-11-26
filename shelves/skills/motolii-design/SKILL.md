---
name: motolii-design
description: >
  Graphic design, editorial/brutalist typography, hero-surrounding poster composition, color
  discipline, and motion timing for 1920x1080 Motolii scenes. Pure visual craft with zero web/PDF
  boilerplate.
---

# Motolii Graphic & Motion Design Craft

*(Distilled from open graphic/motion craft principles: Anthropic `canvas-design` [Apache-2.0], Swiss/Industrial Brutalism [Apache-2.0 / MIT], and LottieFiles `motion-design` [MIT], adapted purely for Motolii's 1920×1080 stage.)*

## 1. Co-Creation Composition: Human Places the Hero, Agent Dresses the Frame

When the user has already placed a central hero (3D solid, glass object, shape, photo), treat it as sacred and design a **full-frame, 3-tier editorial architecture** across `comp.left..comp.right` and `comp.bottom..comp.top`:

1. **Behind-Hero Monumental Type (`raise` negative so it sits behind the hero):**
   - Oversized, ultra-tight uppercase display typography spanning the bottom edge or full width (`SEE / BEYOND / THE SURFACE`).
   - Letting the hero overlap — or refract through 3D glass — the massive letters creates instant depth and editorial authority.
2. **Perimeter Micro-Metadata (anchored near `safeTop`, `safeBottom`, `safeLeft`, `safeRight`):**
   - Sparse uppercase index markers (`01/04`, `2026`, `REV 2.6`, `&!`, short keywords) aligned along strict horizontal/vertical grid tracks, never bunched around `(0,0)`.
   - Punctuate corners or grid intersections with bold geometric directional arrows (`↗`, `↙`, `«`) or registration marks (`+`).
3. **Mid-Field Callouts & Vector Density (in open pockets outside the hero's `rect`):**
   - Combine 1–2 inverted high-contrast black-bar labels (black `rect` + white uppercase text), sharp 90° hollow boxed tags (`fill:"none"` + 1–2px `stroke`), staggered short phrases, or a single crisp full-frame `.svg` overlay carrying hairline grids, corner ticks, dotted matrices, checker accents, or barcodes.

## 2. Visual Craft Floor (No AI Slop)

- **Commit to a tight palette (2–3 colors max):** Match the existing backdrop and hero. Example Light Swiss Print: off-white paper `#f4f4f0` + carbon ink `#111111` + one sharp accent (`#ff2a2a`, `#1b2fd8`, or `#b8ff00`). Example Dark Telemetry: matte charcoal `#0e0f12` + crisp off-white `#eaeaea` + one accent.
- **Ban default AI clichés:** Never add unrequested pink/cyan blurry neon glow onto white text, never stack random soft gradients, and never leave unaligned floating text colliding with the hero's mid-tones.
- **Extreme typographic scale contrast:** Giant monumental display text (tight tracking, compressed line-height) paired with tiny clinical uppercase metadata (wide tracking). Rarely use more than 2 font families; **always check and prefer the project's `Fonts/` folder first**.
- **Sharp geometry & intentional negative space:** Favor crisp 90° corners and clean whitespace pockets; high density in micro-label clusters works *because* it contrasts with generous open breathing room elsewhere.

## 3. Motion & Timing Discipline (When Animating)

- **Fast, decisive beats:** Micro-elements & labels `0.18–0.30s`; hero entrances & typography reveals `0.35–0.60s`; camera/mood transitions `0.70–1.10s`.
- **Easing curves (`key` `ease`):**
  - Snappy editorial entrance (decelerate): `Bezier 0.16 1 0.3 1` or `Bezier 0.22 1 0.36 1`
  - Crisp exit (accelerate): `Bezier 0.4 0 1 1`
  - Smooth symmetric shift: `Bezier 0.4 0 0.2 1`
- **Choreography:** Lead with the hero or backdrop title, then stagger perimeter metadata and graphic ticks by `0.04–0.08s` (`2–5` frames at 60fps) so the frame locks together like a precision instrument. Never animate every element linearly at the same timestamp.

## 4. Visual Verification Loop

After applying ops, call **`render_frame`** and inspect the actual PNG like an art director:
- Does the composition use the **entire frame** (`left..right`, `top..bottom`) cleanly without dead clipping or cramped centering?
- Is every small label legible with strong contrast and clear separation from the hero silhouette?
- If anything looks off, refine in one focused `apply_ops` pass and verify once more.
