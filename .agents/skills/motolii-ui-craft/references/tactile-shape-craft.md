# Tactile & Non-Verbal Shape Craft (Anti-Text-Bias Reference)

Creative instruments fail when agents turn them into English-labeled SaaS forms. Vision-language models naturally reward explicit text labels because OCR tokens feel high-certainty. This reference anchors Motolii's UI reviews in **geometry, direct manipulation, and expressive path morphs** instead of prose.

## 1. Primary Design Principles

> **Responsibility Boundary:**
> - **Effect Inspector (`ValuesCard`)** edits ONLY this effect's current values (crisp discrete buttons + tactile press bounce; **never** morphing between button options, **never** hidden 3px border drags, **never** 5-tab Macro Popovers).
> - **Selected Wire / Transition Inspector** is the **sole** owner of morphing & connection parameters (direct-manipulation stage preview for Arc/Swap, clear units & labels for non-iconic metrics).
> - **Timeline** owns time & directional X-Ray wires (**zero** permanent numeric fields).

### Clean Tactile Craft Without Mystery-Meat Cryptography
- **Draw what is universal; label what is abstract:** Canonical shapes (`○ ★ ⬡ ◇`), waveforms, `+ × =`, and direct-manipulation stage previews work wordlessly. Abstract metrics (`Speed / Accel / Impact`), units (`u/s`, `°`), and destructive actions (`Disconnect / ×`) MUST never be hidden behind cryptic 12px glyphs.
- **No invisible gestures:** Never hide interactive dragging inside a 3px decorative sparkline or make a discrete segmented bar look half-shifted like a layout bug. If a user can drag it, give it an obvious handle on the picture itself (e.g., dragging the morphed object directly along its flight Arc).
- **3-Layer Navigation (0px clutter at rest):** Hover illuminates counterparts; clicking a parameter's top-right wire pill opens a whisper-thin link strip (inspect wire / mute / disconnect); Timeline X-Ray draws directional arrows routed cleanly clear of unrelated rows.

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
