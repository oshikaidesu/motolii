---
name: motolii-choreography
description: >
  Professional motion choreography for Motolii — 4 Tone Cells with exact Bezier curves,
  fast-cut PV act pacing, Dead Motion Diagnostic, parallel vs sequenced gestures, reading holds, and living motion.
---

# Motolii Motion Choreography

*(Distilled from `emilkowalski/skills` [MIT], `iart-ai/motion-design-skills` [MIT], `jangles-byte/atelier` [MIT], `qianqiucn/Chiakis-video-skill` [MIT], and `whaleyxbt/claude-motion` [MIT].)*

## 1. Pick ONE Motion Tone Cell (Matches Your Art Direction)

All layers in a scene should obey ONE coherent physical temperament — never mix lazy floaty fades with comic bounce:

| Tone Cell | Best for | Motolii `ease` (Enter / Exit) | Base dur | Stagger | Hold | Feel |
|---|---|---|---|---|---|---|
| **Calm + Soft** | Gallery, Japanese Ma, Luxury, Criterion | `"Bezier 0.4 0 0.2 1"` / `"Bezier 0.4 0 1 1"` | `0.6–0.9s` | `100–120ms` | `≥ 1.2s` | Gentle glide, scale `0.97→1`, zero overshoot |
| **Calm + Sharp** | Swiss Grid, Minimal Cinema, Editorial | `"Bezier 0.22 1 0.36 1"` / `"Bezier 0.6 0 0.9 0.35"` | `0.4–0.55s` | `50–70ms` | `≥ 1.0s` | Decisive arrival, crisp exits, zero/tiny overshoot |
| **Kinetic + Sharp** | Acid PV, Constructivist, Title Card, Hype | `"Bezier 0.16 1 0.3 1"` / `"Bezier 0.7 0 1 0.3"` | `0.22–0.35s` | `30–45ms` | `0.4–0.8s` | Snap on beat, bold travel, scale `1.12→1` punch |
| **Kinetic + Soft** | Risograph, Tactile Collage, Playful | `"Bezier 0.55 0 0.2 1.12"` / `"Bezier 0.6 0 0.9 0.35"` | `0.35–0.5s` | `60–80ms` | `≥ 0.8s` | Tactile landing on 1 hero beat, secondary follow-through |

*(Omit `ease` = linear ONLY for continuous slow drift, rotation, or ticking counters — NEVER for entrances/exits!)*

## 2. Choreography & Fast-Cut PV Pacing

- **One crisp gesture, not a metronome queue:** cut unnecessary moving parts and run related secondary accents together so they land as ONE gesture overlapping the tail of the hero's arrival (never wait for a full stop).
- **Non-uniform timing carries weight:** big monumental elements take longer (`0.45–0.65s`); tiny labels snap tighter (`0.20–0.30s`); exits run ~25–40% faster than entrances.
- **One entrance per container:** never animate a parent `group`'s full entrance AND also long-stagger every child inside it.
- **4-Act PV / Short-Form Arc (for multi-beat sequences):**
  1. **Hook (0–1.5s):** open already moving — establish palette, focal hero, and tempo immediately.
  2. **Build:** escalate visual rhythm via layered accents, `trim` (`1.0 → 0.0`) paths, or `split: "letters"` / `each()` cascades.
  3. **Impact / Climax:** land the key title or visual inversion (`blend`, scale jump, layout shift) cleanly on the beat.
  4. **Breath / Hold:** hold readable copy `≥ 1.0s` (+`0.25s` per word past three) with subtle living drift (`x`/`y` `0.05–0.12` over `3–5s`, gentle rotation, or live shader grain) so it never freezes dead.
- **Picture changes, not slideshow text:** holding a static canvas while swapping captions reads as a slide deck — shift framing, depth, scale, or background energy between beats.

## 3. Dead Motion Diagnostic (Fix Before Shipping!)

If the animation feels cheap, floaty, or AI-generated, check these 5 killers in order:
1. **Accidental linear tween?** Uniform velocity kills weight — apply the Tone Cell's `Bezier` ease.
2. **Uniform durations everywhere?** Differentiate hero vs secondary vs exit timing so objects feel like real mass.
3. **Everything starts & stops on the exact same frame?** Offset secondary settle by `40–100ms` for natural follow-through.
4. **Overshoot absent (dead) or everywhere (toy ad)?** Reserve overshoot (`Bezier 0.55 0 0.2 1.12`) for **at most 1–2 hero moments**.
5. **Opacity-only floatiness?** Pair `opacity` with motivated spatial origin (short directional slide, subtle scale `0.95→1.0`, `crop_bottom` mask rise, or `trim` `1.0 → 0.0`).
- **Group array choreography:** for 4+ repeated elements, attach a `.js` expression with `each(i, n, t, k, at)` on the parent `group` instead of hand-writing dozens of identical keys.

## 4. Ambient & Continuous Loops (Zero Cheesy Wobble!)

When asked to keep ornaments gently moving continuously:
- **Keep printed structure rock-solid:** NEVER make corner L-brackets, paper frames, barcodes, ISO care icons, or small caption text scale-breathe or pulse opacity — that reads as cheap PowerPoint/AI-slop animation.
- **Animate only 1–2 mechanical/orbital motifs:** slow `Linear` continuous rotation (`0 → ±360°` over `18–36s`, opposite directions on concentric rings or disc emblems), subtle `dash_offset` / `trim_offset` drift along dashed rings, or a single restrained ambient drift (`±0.02–0.05` stage units over `4–6s`).
- **Verify in-place pivots:** check that a layer's `(x, y)` is at its visual center before applying `rotate` or `scale` (every `import_svg` shape and `<use>` group is automatically pivot-centered).
