---
name: motolii-typography
description: >
  Expressive font pairing, real macOS/project display fonts, optical scale contrast,
  tracking/leading units, edge-pinning (`anchor_x`), blend modes, and vertical CJK typography in Motolii.
---

# Motolii Typography Craft

*(Distilled from `jakubkrehel/skills` `better-typography` [MIT] and `whaleyxbt/claude-motion` [MIT] for Motolii.)*

## 1. Never Use Plain Default Arial for Headlines!

Motolii resolves font family names directly to installed font files via `props.file` (e.g. `"file": "DIN Condensed Bold"`). Always use project `Fonts/` first if listed, otherwise pick a **deliberate contrasting pair** (max 2 families per scene):

| Role | Verified `.ttf`/`.otf` macOS font names (`props.file` — NEVER `.ttc`!) | Best for |
|---|---|---|
| Heavy Condensed Display | `"DIN Condensed Bold"`, `"DIN Alternate Bold"`, `"Impact"`, `"Arial Narrow Bold"` | Monumental behind-hero titles, editorial posters, bold kinetic words |
| Ultra-Bold Geometric | `"Arial Black"`, `"Arial Bold"`, `"Arial Rounded Bold"` | Graphic impact, acid/pop titles, color-block callouts |
| High-Contrast Editorial Serif | `"NewYork"`, `"NewYorkItalic"`, `"Bodoni 72 Smallcaps Book"`, `"BigCaslon"`, `"Georgia Bold Italic"` | Luxury, fashion, cinema titles, italic single-word accents |
| Clean Neo-Grotesk / UI | `"SFNS"`, `"SFNSItalic"`, `"SFCompact"` | Apple/minimal cinema captions, clean subtitles |
| Technical / Tabular Mono | `"SFNSMono"`, `"Andale Mono"`, `"Monaco"` | Restraint metadata, timecodes, coordinates (only when justified) |
| Japanese / CJK | `"Arial Unicode"` (or a project `.ttf`/`.otf` CJK font if listed) | Crisp Japanese headlines & vertical `writing: "vertical"` layouts |

**Pairing rule:** Contrast two distinct voices (e.g., `DIN Condensed Bold` + `NewYorkItalic`, or `Arial Black` + `SFNSMono`, or `Impact` + `Bodoni 72 Smallcaps Book`). Two near-identical sans-serifs read as a mistake. Never use `.ttc` files (Motolii loads `.ttf`/`.otf` only).

## 2. Scale, Tracking, Leading & Alignment (Exact Motolii Units)

- **Extreme scale hierarchy (NOT HTML body sizes!):**
  - Monumental backdrop display: `size: 1.10–1.80`
  - Hero foreground title / vertical title: `size: 0.18–0.36`
  - Readable subtitle (only when viewer must read it): `size: 0.09–0.13`
  - **Graphic micro-ornament texture** (literary quotes, paper citations, Unicode/coordinates, margin index): **`size: 0.032–0.055`** — intentionally tiny so it reads as crisp architectural texture and maximizes 疎密 contrast rather than competing like an HTML paragraph!
- **`letter_spacing` is thousandths of an em:**
  - Tight monumental display: `-35` to `-15`
  - Normal body/caption: `0` to `20`
  - Wide micro uppercase: `100` to `200`
- **`line_spacing`:** `0.88–1.0` for stacked display posters; `1.15–1.3` for readable captions.
- **Edge pinning (`anchor_x`):** Text `x` is the box center by default! For flush-left or flush-right composition, ALWAYS set:
  - Left-aligned edge: `"anchor_x": -1, "align": "left"`
  - Right-aligned edge: `"anchor_x": 1, "align": "right"`
  - Centered: `"anchor_x": 0, "align": "center"`
- **Optical integration with hero:** Try `blend: "difference"`, `"multiply"`, `"screen"`, or `"overlay"` on bold display type overlapping a rich gradient or 3D hero!
- **Kinetic letter motion:** Set `split: "letters"` or `"words"` when you want per-character choreography, or attach a `.css` text animation / group `each(i, n, t, k, at)` expression.
