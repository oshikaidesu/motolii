---
name: motolii-jp-ornament
description: >
  Empirical Japanese Kinetic Graphic Ornamentation (JP PV / 同人装丁 / エディトリアル装飾)
  distilled from quantitative analysis of 74 curated references — light matte paper grounds,
  70:15:15 single-accent discipline, diagonal slash × orthogonal anchoring, monumental behind-hero type,
  vertical CJK margins, and hero-derived literary/scholarly/Unicode citations.
---

# Motolii JP Graphic Ornamentation (`装飾` Style System)

*(Empirical grammar distilled from 74 curated JP MV/PV & graphic-design references, grounded in `motolii-design-science`.)*

## 1. Role Boundary First: You Are Supporting Ornament (`補助の原則`)

When the user already placed a **hero** (illustration, character, 3D model, footage) and asks for decoration/ornamentation (`装飾` / タイポ / 仕上げ):
- **DO NOT add giant hero-scale masses** (screen-spanning diagonal sashes, thick slice bars, huge opaque color blocks, or competing shapes) — those carry the same visual weight as the hero and belong to the **user** to design.
- **Stay strictly supportive:** frame and elevate the user's hero using whisper-quiet behind-hero ghost typography (`place: "back"`), razor-thin hairlines & open corner L-brackets (`0.75–1.1px`), orthogonal vertical CJK, tiny registration marks (`+`, `//////`, `0.03` pips), and micro-engraved literary/scholarly/Unicode citations (`size: 0.032–0.055`).
- Only build full-bleed diagonal sashes, arch slabs, or bold background blocks when the user **explicitly asks** for a full background/poster/slash design from scratch.

## 2. Hard Quantitative Signature (The Empirical DNA)

- **Canvas:** **Light matte paper / studio off-white** (`f4f5f7`, `f5f4ef`, `eceef2`, luminance `L ≈ 85–95`) in most pieces; occasional deep ink (`111216`) only when matching a dark hero/stage.
- **Color Restraint:** Neutral ground & calm sumi ink (`161922`) carry the structure; use **at most 1 restrained accent hue** derived from the hero ONLY in tiny micro-details (`1px` rule, `0.03` pips, micro-etymology, or small title — **≤ 3–5% area** in supporting mode, ≤ 15% when explicitly building a full graphic background). Avoid default AI purple/magenta.
- **疎密の対比 & 極小装飾スケール (`Type as Texture — NOT HTML!`):**
  - **Ornamental text does NOT need to be read!** Shrink archival citations, literary excerpts, Unicode/UTF-8 bytes, and taxonomy columns down to **`size: 0.032–0.052`** (razor-sharp micro-engraving, **20×–40× smaller** than monumental backdrop type `1.3–1.8`), with ultra-fine hairlines (`stroke_width: 0.8–1.1`), tiny pips (`wide/tall: 0.028–0.038`), and slim tag bars (`tall: 0.085–0.11`).
  - Keeping micro-ornaments genuinely tiny opens vast calm paper `Ma` (`≥ 30–55%`) while making tight micro-clusters look crisp, dense, and unmistakably graphic (never slide-deck / HTML text!).

## 2. Five Proven Archetypes (Pick 1, or Combine 1 Primary + 1 Secondary)

1. **A — Quiet Architectural / Swiss-Ma (`余白・スイス図面型`)**
   - Wide matte ground (`Ma 40–65%`), thin `path` coordinate grid/hairlines, open Gestalt L-brackets at corners, crisp serif/grotesk specimen headline, tiny accent dot/bar.
2. **B — Diagonal Sash & Kinetic Slice (`斜めスラッシュ・スライス型`)**
   - Wide angled color sash (`shape` `rect`, `wide: 7.5, tall: 1.05, rotate: -24`) OR 3–5 staggered parallel diagonal bars slicing **behind** the hero (`place: "back"`), anchored by opposite-corner vertical CJK + hairline labels (`place: "front"`).
3. **C — Monumental Type Sandwich (`巨大タイポ挟み型`)**
   - Full-width condensed/serif Latin display word (`DIN Condensed Bold` / `Impact` / `NewYork`, `size: 1.05–1.45`, `letter_spacing: -25`) spanning **behind** the hero (`place: "back"`), contrasted with a razor-sharp foreground vertical Japanese title (`writing: "vertical"`) or overlapping bottom-edge accent word (`place: "front"`).
4. **D — Arch Portal & Tilted Frame Stack (`アーチ窓・傾斜フレーム型`)**
   - Repeating arched cutouts (`shape` `path`), offset solid shadow blocks, or 2–3 gently tilted frames (`rotate: ±6..14°`) framing the hero with true overlap depth.
5. **E — Graphic Stamp / Ticker Strip (`テープ・反転スタンプ型`)**
   - Crisp solid inverted pill/stamp tags (black/accent `rect` + white text), repeating horizontal ticker/citation band, diagonal hatch marks (`///` via `path`), `+` registration crosses, concentric `ring` targets, and `■ ■ ■ □` step pips.

## 3. Mandatory Multi-Plane Sandwich (Motolii `apply_ops` Structure)

Always separate into **2–3 clean named `group`s** (`space: "2d"`):
- **Group 1 (`place: "back"`, behind hero & above stage wallpaper):** Diagonal accent sash / staggered bars + monumental cropped Latin title (`DIN Condensed Bold` or `NewYork`) + optional subtle architectural grid `path` (`opacity: 0.14–0.22`).
- **Hero (middle plane):** The subject image/3D object/artwork — never obscured across its face or key silhouette!
- **Group 2 (`place: "front"`, in front of hero):** Vertical Japanese name (`writing: "vertical"`, `anchor_x: -1` or `1`), genuine literary/scholarly quote block (`NewYorkItalic` or `SFNS`), Unicode/taxonomy micro-specs (`SFNSMono`, `letter_spacing: 90–140`), open L-brackets, `+` crosses, inverted accent stamp, and `trim` (`1.0 → 0.0`) hairline pointers.

## 4. Hero-Derived Copy Law (STRICT — Zero Empty Filler!)

**NEVER** write fake words (`COOL`, `03`, `01/04`, `LIVE FEED`, `SIGNAL`, `DESIGN`). Reverse-engineer EVERY string from the hero:
- **Monumental backdrop word:** Hero's real Latin binomial, concept word, or work title (e.g., `EUDYPTULA` for a little penguin).
- **Vertical Japanese edge text:** Authentic Japanese name or thematic phrase (`コガタペンギン`).
- **Literary / Paper Citation:** Real public-domain quote + author & year (e.g., Charles Darwin *The Voyage of the Beagle* 1839: `"In diving, its little wings are used as fins"`), never fabricated quotes.
- **Micro-codes:** Real Unicode code points (`U+1F427`), UTF-8 hex (`F0 9F 90 A7`), geographic coordinates (`38°30′S 145°09′E`), or taxonomy (`FORSTER, 1781 · SPHENISCIDAE`).

## 5. Lightweight RALF Skeleton Retrieval (`layouts/catalog.json` + `scripts/match_layout.py`)

Before hand-guessing ornament coordinates, match the current stage hero against the bundled anonymous skeleton catalog (plus any user-saved personal skeletons in `~/Library/Application Support/Motolii/layouts/`):

```bash
python3 scripts/match_layout.py /path/to/stage.png --top 3 --json
```
*(Or pass `--hero-rect "left,bottom,right,top"` directly from `get_scene`.)*

It measures the hero's silhouette centroid, facing direction, polarity, and checks **0% slot-to-hero collision** in ~30 ms, returning exact ready-to-fill Motolii slot coordinates (`specimen_tag`, `literary_quote`, `vertical_cjk`, `unicode_spec`, `backdrop_ghost`). Fill those slots with hero-derived citations, apply in ONE `apply_ops`, and verify!

## 6. Motion Cadence & Quantitative Self-Check

- **Entrance:** Use **Calm + Sharp** (`Bezier 0.22 1 0.36 1`) for Swiss-Ma / Monumental Type, or **Kinetic + Sharp** (`Bezier 0.16 1 0.3 1`) for dynamic counterweights. Draw hairlines with `trim: 1.0 → 0.0`, slide backdrop ghost type cleanly into place, then keep subtle living ambient drift so nothing freezes dead.
- **Verify visually + quantitatively:** Inspect `previewTimes: [0.25, 0.75, 2.0]` PNGs and run `motolii-design-science/scripts/analyze.py <png> --target jp-ornament` when tuning!
