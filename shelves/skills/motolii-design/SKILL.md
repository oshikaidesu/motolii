---
name: motolii-design
description: >
  Graphic design, editorial/brutalist typography, animated native shape framing, hero-surrounding
  poster composition, color discipline, and motion timing for 1920x1080 Motolii scenes.
---

# Motolii Graphic & Motion Design Craft

*(Distilled from open graphic/motion craft principles: Anthropic `canvas-design` [Apache-2.0], Swiss/Industrial Brutalism [Apache-2.0 / MIT], and LottieFiles `motion-design` [MIT], tailored purely for live, animated Motolii timelines.)*

## 1. Co-Creation Composition: Human Places the Hero, Agent Brings the Frame to Life

When the user has placed a central hero (3D solid, glass object, shape, photo), treat it as sacred and build a **full-frame, animated 3-tier editorial layout** organized cleanly into **1–2 group layers** across `comp.left..comp.right` and `comp.bottom..comp.top`:

1. **Behind-Hero Monumental Type (`op: "group"`, `raise: -10`):**
   - Oversized, tight-leading uppercase display typography spanning the bottom edge or full width *behind* the hero (`SEE / BEYOND / THE SURFACE`) so the hero overlaps — or refracts through 3D glass — the massive letters.
   - Animate its arrival with a decisive rise or clip (`0.40–0.60s`, `Bezier 0.16 1 0.3 1`).
2. **Animated Native Frame & Perimeter Metadata (`op: "group"`, `space: "2d"`):**
   - Draw crisp outer/inner structural frames, hairline dividers, corner brackets, and geometric arrows (`↗`, `↙`) using **native `shape` layers (`rect` / `line` / `path`) with `fill: "none"` + `stroke` + `trim` (`1 → 0`, where `1` = hidden and `0` = full)** so lines draw in smoothly and remain editable in the user's timeline.
   - Anchor sparse uppercase index markers (`01/04`, `2026`, `REV 2.6`, `&!`, short keywords) near `safeTop`, `safeBottom`, `safeLeft`, `safeRight` along aligned grid tracks — never bunched near `(0, 0)`.
3. **Mid-Field Callouts (in open pockets outside the hero's `rect`):**
   - Add 1–2 inverted high-contrast black-bar labels (sharp black `rect` + white uppercase `text`), hollow 1–2px boxed tags, or staggered short phrases with subtle entrance keyframes (`0.04–0.08s` stagger).

## 2. Visual Craft Floor (No AI Slop)

- **Commit to a tight 2–3 color palette:** Match the existing backdrop and hero (e.g., Light Swiss Print: off-white `#f4f4f0` + carbon ink `#111111` + one sharp accent; Dark Telemetry: charcoal `#0e0f12` + off-white `#eaeaea` + one accent).
- **Ban default AI clichés:** No unrequested blurry pink/cyan neon glow on white text, no random soft gradients, no tiny low-contrast text colliding with the hero's busy mid-tones.
- **Extreme typographic scale contrast:** Monumental tight-tracked display type paired with tiny wide-tracked uppercase metadata. Use at most 2 font families; if `Project fonts:` are listed in the prompt use those directly, otherwise omit `file` (never search disk with Find/Glob).
- **Sharp geometry & breathing room:** Prefer crisp 90° corners, clean negative space, and deliberate alignment across the entire frame.

## 3. Motion & Timing Discipline

- **Always animate structural ornaments cleanly** (at current playhead or starting at `0.0s`) unless the user explicitly asks for a static frame:
  - Hairlines / frames (`trim: 1 → 0`, where `1` = hidden, `0` = full): `0.35–0.55s`, `Bezier 0.16 1 0.3 1`
  - Micro-labels / inverted badges (`opacity` / slight `y` slide): `0.18–0.30s`, staggered `0.04–0.08s` apart
  - Hero / monumental backdrop type: `0.40–0.65s`, `Bezier 0.16 1 0.3 1`
- Pass `previewAt` on `apply_ops` (after the entrance settles, e.g. `0.6s`) so you immediately see the finished, landed composition in the returned PNG!
