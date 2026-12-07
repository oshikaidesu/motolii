# Tactile & Non-Verbal Shape Craft (Anti-Text-Bias Reference)

Creative instruments fail when agents turn them into English-labeled SaaS forms. Vision-language models naturally reward explicit text labels because OCR tokens feel high-certainty. This reference anchors Motolii's UI reviews in **geometry, direct manipulation, and expressive path morphs** instead of prose.

## 1. Primary Design Principles

> **Golden Rule:** *"Every button is a detent on a continuous rail; every wire/driver lives on the control's skin or as a selectable wire — never in a 5-tab Macro Popover."*
> **Interaction Grammar:** **Press = Point (discrete detent snap). Drag = Line (continuous morph / range / wire connection).**

### Continuous Detents & Macro-less On-Skin Modulation (Bitwig · Vital · Phase Plant · Rive · HCI *Tagged Handles*)
- **Buttons are detents, not discrete walls:** Clicking a `Segmented` option snaps cleanly to its integer detent (`0, 1, 2...`) to preserve pro-dense 1-click speed; dragging across segments (or driving continuously) slides fluidly between detents (`0.42`), morphing the pill and vector contour live.
- **No 5-tab Macro Popovers:** Never stuff source tabs, waveform forms, target pickers, and range forms into a floating popup on a target parameter. Keep **Inspector single-object** (1 layer, 1 overlap, or 1 selected wire) and **Timeline number-free** (curves + X-Ray wires only).
- **3-Layer X-Ray (0px at rest):** Hover illuminates counterpart + temporary beam; 1-click on a knot opens a whisper-thin bidirectional jump/mute/unplug list (zero forms); Timeline X-Ray reveals cross-layer wires on demand.
- **Preferred vocabulary:** `Detent` (user-facing: `Snap`), `On-Skin` / `Depth`, `1D/2D Blend`, `Morph / Crossfade / Lag / Step`, `Driver` / `Link` / `Wire`. **Banned trap words:** `Macro`, `Popover Form`, `Modulation Matrix`, `Enum`, `Dropdown`.

### Apple WWDC (`Designing Fluid Interfaces` WWDC18 · `Animate with springs` WWDC23)
- **Feedback belongs to the press, not the release:** Respond immediately on pointer-down (corner morph, neighbor squeeze, subtle detent) so the surface feels physically coupled to the pointer.
- **Non-verbal communication first:** State, readiness, and direction should read through silhouette, motion, and spatial relation before a user reads any word.
- **Spatial vs. Effects motion:** Geometry and layout use interruptible spring-like curves (`Motion.spatialCurve`); color and opacity shifts use brisk non-bouncy curves (`Motion.effectsCurve`).

### Google I/O 2025 (`Material 3 Expressive`)
- **Shape morphing carries state:** Quiet resting dot/rectangle -> active 4-lobe bloat flower, 8-scallop seal, squircle, or wavy rail tells the user what is alive without adding status prose.
- **Connected button groups behave as one organism:** Pressing one segment softly expands it and compresses adjacent segments (`Segmented` neighbor squeeze + pill corner morph).

### Teenage Engineering (OP-1 / OP-XY) & Bret Victor (Direct Manipulation)
- **Draw the math, don't name the math:** A beat pulse, toggle square, trigger spike, step staircase, sine/tri/saw/noise wave, audio spectrum bar, or stage+bus diagram is grasped in <100ms as a 1-stroke vector path. Prefer iconic vector glyphs over 4-6 word-only pills.
- **Live miniature scope at the top:** Any signal or modulation editor should show a real-time geometric preview strip of the active waveform/envelope so every click visibly bends the curve.
- **Playful geometry inside monochrome discipline:** Keep surfaces flat, dense, and quiet (`WindowTokens` / `Grey`). Let *contours* (bloat flowers, scallops, wavy rails, interactive curves) provide warmth and charm rather than loud fills or decorative banners.

## 2. Geometry-Over-Copy Checklist

Apply before approving any inspector card, popover, or shared control:

1. **Replace word rows with 1-stroke glyphs** whenever every choice has a canonical visual shape (beat envelopes, waveforms, audio bands, math operators `+ × =`, mask/bus routing, discrete shape sequences). Keep full descriptive names in `tip` / `semanticLabel`.
2. **Kill redundant micro-headers:** If a row of 5 waveform glyphs or a `[min ——●—— max]` bar already states its own meaning, do not stack an extra `"Shape"`, `"Waveform"`, `"Motion Metric"`, or `"Cycle Options"` header line above it.
3. **Prefer direct-manipulation bars over readout + reset prose:** Show input/output mapping as a visual bar or miniature transfer curve with a compact reset-arc glyph rather than `"Input 0 .. 12"` + `"Reset Range"` text chips.
4. **Use compact icons for secondary actions:** Disconnect/remove, mute/live, and reset actions inside dense popovers should be crisp vector glyphs (unplug/trash, pulsing dot, circular reset arrow) rather than `"Remove"` or `"Reset Range"` word buttons, with clear hover tooltips.
5. **Keep 1-2 short anchor words only where geometry cannot disambiguate** (user layer names like `Ball`, Field Bus names like `rim_energy`, numeric units like `1/8`, `124%`).

## 3. Anti-Text-Bias Verification (Greeking Protocol)

Before declaring a UI pass complete, evaluate a **Greeking PNG** (every `Text` run rendered as a solid neutral bar while all vector paths, glyphs, curves, rails, and containers stay 100% sharp):

1. **Expose text-bar walls:** Any cluster of identical plain rectangles containing only text bars (no shape, curve, or icon differentiation) is a text-dependent UI smell — redesign with geometry.
2. **Test wordless affordance:** Without reading a single word, can a blind reviewer tell:
   - What is live/modulated vs. static?
   - Which controls are interactive vs. decorative?
   - What shape/behavior each picker option represents?
3. **Check visual hierarchy & charm:** Does the eye land cleanly on the live curves, tactile morphing shapes, and active values, without clutter?
4. **Only then review the full unmasked Dark & Light PNGs** for typography, contrast (>= 4.5:1), and tooltip/accessibility completeness.
