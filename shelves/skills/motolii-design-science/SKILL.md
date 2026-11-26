---
name: motolii-design-science
description: >
  Core Design Science (デザイン学) foundations and quantitative visual meter for Motolii —
  Gestalt closure/figure-ground, Arnheim oblique tension, Itten/Albers value-first & area contrast,
  Swiss grid × Japanese Ma (疎密), Hero-derived literary/scholarly/Unicode citations, and `scripts/analyze.py`.
---

# Motolii Design Science (デザイン学コア & 定量計器)

Every visual choice in Motolii should stand on **verifiable perception science**, not vague intuition.

## 1. Five Load-Bearing Laws of Design Science

1. **Gestalt Psychology — Closure & Figure-Ground (`ゲシュタルト：閉合・図と地・重畳`)**
   - **Closure (閉合の法則):** An open corner L-bracket or broken architectural hairline lets the viewer's brain complete the frame cleanly — **never enclose the whole stage in a closed double-rectangle wireframe box** unless a literal UI window is requested.
   - **Figure-Ground Inversion (図と地の反転):** Oversized cropped typography placed **behind** the hero (`place: "back"`) stops acting as "text to read" and becomes **architectural mass (地)**, carving instant Z-depth behind the foreground hero via **Interposition (重畳遠近法)**.
2. **Rudolf Arnheim — Oblique Tension & Orthogonal Anchoring (`斜線力学と直交アンカー`)**
   - Horizontal/vertical lines read as **calm order & stability**; oblique angles (`20°–45°` diagonal sashes, staggered parallelogram slices, tilted frames) inject **velocity and kinetic tension**.
   - **Counterweight Law:** Whenever a bold diagonal cuts across the frame, pin tiny **strictly horizontal/vertical** micro-type or registration marks to opposite corners (`anchor_x: -1` / `1`) so the frame feels razor-sharp instead of chaotic.
3. **Josef Albers & Johannes Itten — Value Skeleton & Contrast of Extension (`明度骨格と面積対比`)**
   - **Value-First Skeleton:** Hierarchy must survive in pure grayscale (`P95 - P05 ≥ 55/100`). Hue is flavor; lightness (`L`) is architecture.
   - **Contrast of Extension (面積対比):** Target **~70% neutral ground : ~15% muted/hero mass : ≤15% vivid accent**, with **0–1 vivid hue** per frame. A tiny 5–12% saturated stamp/slash outweighs half the screen in visual gravity.
4. **Swiss Grid (Müller-Brockmann) × Japanese Ma (`間` & `疎密の対比` & `Type as Texture`)**
   - **Motion graphics ≠ HTML / WCAG web pages!** Ornamental citations, footnotes, coordinates, and Unicode specs do **NOT** need to be comfortably readable body copy — shrink ornamental micro-type drastically (`size: 0.032–0.055`, a **20×–40× scale jump** against monumental backdrop type `1.3–1.9`!).
   - Below reading-copy size, dense micro-text stops competing with the hero and transforms into **razor-sharp architectural texture (テクスチャとしての文字)** — unlocking crisp jewelry-like density (`密`) beside vast calm paper breathing space (`疎` / `Ma`).
   - **Orthogonal Axis Tension (直交軸):** Combine horizontal monumental Latin display type with crisp vertical CJK typography (`writing: "vertical"`) pinned along an outer edge so eye flow locks cleanly in 16:9.
5. **Hero-Derived Diegetic Citations — ZERO Meaningless Filler! (`意味のある引用の原則`)**
   - **NEVER** pad a scene with empty AI filler (`COOL`, `01/04`, `03`, `LIVE FEED`, `SIGNAL`, `SYSTEM`, `V2.0`, `BEYOND`)!
   - **ALWAYS** reverse-engineer every word and micro-code directly from the **actual hero** using real primary sources:
     - **Literary / Naturalist / Scientific Paper Excerpts:** short genuine public-domain quote + author & year (e.g., Charles Darwin *The Voyage of the Beagle* 1839, 宮沢賢治, 夏目漱石, Newton, Euclid — **never fabricate a fake quote and assign it to a real author!**).
     - **Taxonomy, Coordinates & Physical Specs:** binomial Latin name, family, original descriptor & year (e.g., `EUDYPTULA MINOR · FORSTER, 1781`), real geographic coordinates (`38°30′S 145°09′E`), or physical measurements.
     - **Authentic Character / Technical Codes:** actual Unicode code points (`U+1F427`), UTF-8 hex bytes (`F0 9F 90 A7`), or etymology (`εὖ + δύπτης`) — meaningful artifacts rather than arbitrary numbers.

## 2. Quantitative Design-Science Meter (`scripts/analyze.py`)

When evaluating rendered Motolii preview PNGs (or a folder of reference images), run the bundled meter:

```bash
python3 scripts/analyze.py /path/to/frame.png --target jp-ornament
```

It objectively measures **Ground Luminance**, **Albers Value Contrast (`ΔL`)**, **Itten Chroma Ratios (`Neutral : Muted : Vivid`)**, **Vivid Hue Count & Dominant Hue**, **Sobel Edge Orientation (`Orthogonal %` vs `Diagonal %`)**, **Ma Negative-Space %**, **疎密比 (`P90/P50`)**, and **Arnheim Visual Centroid**, flagging concrete mathematical flaws (flat contrast, accent bloat, missing 疎密, or accidental purple/pink slop) before you reply.
