---
name: motolii-reference-transfer
description: >
  Extract reusable visual grammar from any reference poster, Pinterest pin, film still, or moodboard
  (never copying original logos, text, or people) and transpose it into a live Motolii scene —
  or save the extracted grammar as a reusable custom Motolii style skill.
---

# Motolii Reference Style Transfer

*(Distilled from `jiemianduan/poster-style-transfer` [MIT], `howardz27/poster-generator-skill` [MIT], and `rohitg00/awesome-claude-design` [MIT] for live Motolii scenes.)*

Extract **visual grammar**, NEVER source content. Preserve the reference's design system while rebuilding subject matter, copy, symbols, and motion for the user's actual theme.

## 1. Pick the Mode

1. **Direct Scene Transfer** *(user gives reference image(s) + a Motolii scene or topic)*: extract the spec silently, build in Motolii via `apply_ops`, score the rendered PNG against the Fidelity Rubric below, and refine once if below 85/100.
2. **Style Spec / Save as Reusable Skill** *(user says "この雰囲気をスキルにして" / "analyze this style")*: output a compact Style Spec (or write a reusable `SKILL.md` under `shelves/skills/style-<name>/SKILL.md` or the user's skills folder) without copying any source copy or imagery.

When multiple references are given, designate ONE primary reference for layout/typography and note which secondary cue (color or texture) comes from another — never muddy contradictions into an average.

## 2. Extract Grammar in 6 Quantitative Steps

Use **relative canvas percentages and ratios**, never vague words like "big title at the top":

1. **Archetype (pick 1 primary + optional secondary):**
   `Typography-led` · `Hero-object / 3D-surreal` · `Editorial-grid` · `Collage` · `Cinematic-narrative` · `Minimal-symbol` · `Japanese Ma` · `Risograph / Print` · `Swiss / Constructivist`
2. **Layout Skeleton & Reading Path:**
   Margins (% of frame), grid columns or asymmetry axis, negative-space zone, and exact zone footprints (e.g., *"headline occupies upper-left 42% × 22%; hero anchors lower-right 55%"*).
3. **Typography Behavior (map to Motolii `.ttf`/`.otf` fonts):**
   Voice contrast (e.g., condensed grotesque vs high-contrast italic serif vs mono caption), scale ratio (`lead : sub : micro`, e.g., `6 : 2 : 1`), tracking (`letter_spacing`), alignment + `anchor_x`, vertical vs horizontal axis, and whether type sits **behind** (`place: "back"`) or overlaps the hero with a `blend` mode.
4. **Hero Mechanism:**
   Scale, crop, silhouette, grounding (floating, framed, bleeding off edge), and layering relationship with type — NEVER the reference's specific person, product, or proprietary artwork.
5. **Color Area Ratios & Contrast Roles:**
   Express as proportions: e.g., `65% warm cream (#faf8f2) + 25% sumi ink (#14110d) + 10% vermilion accent (#b32418)`. Check where the single highest-contrast accent lands.
6. **Graphic Language & Surface Finish:**
   Repeating devices (hairline `path` rules, solid pill/stamp blocks, tilted tags, big numerals), corner radius (`0` sharp vs rounded), and surface cues (grain, halftone, `multiply` overprint, radial chromatic edge, glass refraction).

## 3. Separate Constants from Variables (Before Calling `apply_ops`)

- **Hard Lock (5–8 rules — losing these breaks recognition):** layout skeleton & margins, title footprint & overlap depth, hero scale/crop, color area ratios, type voice contrast, surface/blend treatment.
- **Soft Lock (3–5 adaptable rules):** secondary label count, line breaks to fit new copy length, accent hue shift if harmonizing with an existing hero.
- **Must Replace (zero leakage):** every word, logo, brand mark, person, character, and unique illustration from the reference.

## 4. Translate Still Reference → Living Motion

Static posters have implied energy. Pick the matching Tone Cell from `motolii-choreography`:
- Swiss / Gallery / Japanese Ma → **Calm + Sharp** or **Calm + Soft** (masked slide, `trim 1→0` hairline, zero bounce, slow ambient drift).
- Risograph / Constructivist / Acid PV → **Kinetic + Sharp** or **Kinetic + Soft** (punchy `Bezier 0.16 1 0.3 1` snaps, rhythmic cuts, subtle jitter/grain).

## 5. Weighted Fidelity Gate (Inspect Rendered PNG!)

Score your rendered Motolii PNG against the extracted grammar (target **≥ 85/100**; reject & revise if **Layout**, **Typography**, or **Hero** scores **< 70**):

| Dimension | Weight | What to verify on the PNG |
|---|---:|---|
| Layout skeleton | 25 | Zones, margins, asymmetry, negative space match the lock |
| Typography system | 20 | Scale jump, alignment, tracking, behind/front overlap match |
| Hero mechanism | 20 | Hero scale, crop, silhouette, and depth order match |
| Color ratios | 15 | Ground / dominant / accent proportions and value contrast match |
| Graphic language | 10 | Device density, stroke weight, sharp vs soft geometry match |
| Surface & finish | 10 | Blend modes, grain/print/shader feel match without muddying |

Fix the lowest high-weight dimension first in one surgical `apply_ops(op: "update")`. Never pile on extra decoration to disguise a weak layout skeleton.
