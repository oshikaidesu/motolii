---
name: motolii-vernacular-marks
description: >
  Japanese packaging-back, CD/media back-cover, and neo-industrial micro-graphics for Motolii —
  hero-specific parodies of プラ/recycling/boxed-kanji/chamfer-pill/oval/barcode marks,
  manifest spec blocks, and razor-thin horizontal micro-info strips generated natively via `scripts/make_marks.py`.
---

# Motolii Vernacular Packaging & Media Micro-Graphics

Everyday Japanese packaging-back and physical media marks (CD backs, recycling/handling symbols, boxed Kanji, spec manifest blocks, barcodes, horizontal info strips) inject **instant tactile density and authentic meaning** without competing with the hero.

## 1. Core Aesthetic Rules (Pure Supporting Micro-Density)

- **Uniform micro cap-height (`size: 0.036–0.056`):** Icons, boxed Kanji, recycling loops, and stacked 2-line specs share one tight optical height so they read as a crisp printed strip — never oversized clip art!
- **Monochrome calm ink:** Render the entire strip in ONE quiet tone (`6a707c` cool print gray or `1c202a` sumi ink on light paper; `c8ccd4` on dark stages), reserving accent color (`d91e2a` / hero-sampled tone) ONLY for 4 tiny corner L-brackets or 1 micro-dot.
- **100% Hero-Derived — NEVER Copy Real Brand Logos:** Re-encode the hero's real attributes into familiar industrial mark grammar:
  - **Boxed 1-Kanji (`kanji_box`):** `[鳥]` (penguin), `[音]` (audio), `[光]` (3D/shader), `[海]` (ocean), `[記]` (archive)
  - **プラ-style Open Loop (`pla_mark`):** wrap a 2–3 char hero code (`488` = NDC ornithology, `Em` = *Eudyptula minor*, `A4`)
  - **Triangular Recycle Loop (`recycle_tri`):** wrap a real measurement (`33` / `CM`, `60` / `FPS`, `44` / `kHz`)
  - **Right-Chamfered Pill (`chamfer_pill`):** `[ 1781 /` (paper year), `[ U+1F427 /`, `[ RAW /`
  - **Oval Emblem (`oval_badge`):** `( !!! )`, `( 488 )`, `( S38° )`
  - **Manifest Spec Block (`spec_block`):** Small geometric icon + `南極標本™` + 1px underline + real physical specs (`38°30'S / 145°09'E`) + 2-column realistic archival filenames (`darwin_1839.txt`, `forster_1781.pdf`, `u1f427.utf8`, `checksum.md5`)
  - **Deterministic Barcode (`barcode`):** Variable-width crisp bars derived from the hero's Unicode/title string!
  - **Horizontal Micro-Info Strip:** Chain 5–7 of these micro-modules along a single horizontal baseline near the bottom or top margin (`y ≈ -1.26` or `+1.30`), separated by hairline connectors (`—`), chevrons (`>>>`), and 2px colon pips (`- :`).

## 2. Procedural Generator (`scripts/make_marks.py`)

Generate exact, ready-to-apply Motolii `apply_ops` children (native `shape` `path`/`rect` + `text`, animatable with `trim: 1→0` and `opacity` — zero external PNGs!):

```bash
python3 scripts/make_marks.py --demo-json
```

Or import its helpers (`pla_mark`, `recycle_tri_mark`, `kanji_box`, `chamfer_pill`, `oval_badge`, `spec_block`, `barcode_bars`, `info_strip_demo`) directly when assembling an `apply_ops` payload. Always verify the rendered PNG so no mark collides with the hero or clips the safe margin.
