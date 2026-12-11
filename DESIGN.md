# Motolii Design System (`DESIGN.md`)

> Single source of truth for Motolii's desktop UI language, visual tokens, and motion physics.
> Numeric values and concrete colors live in code — never copy raw tables here (`AGENTS.md` Rule 2).
> Code SSOT: [`app/lib/skin/tokens.dart`](app/lib/skin/tokens.dart), [`app/lib/skin/motion.dart`](app/lib/skin/motion.dart), [`app/lib/skin/window_tokens.dart`](app/lib/skin/window_tokens.dart), [`app/lib/skin/inspector_tokens.dart`](app/lib/skin/inspector_tokens.dart), [`app/lib/widgets/primitives/controls.dart`](app/lib/widgets/primitives/controls.dart).

---

## 1. Visual Thesis & Identity

Motolii is a **quiet, dense, precision compositing instrument** built in Flutter for macOS, Windows, and Linux — in the lineage of Apple Motion, Final Cut Pro, Logic Pro, Ableton Live, and Blender.

- **Stage-first calm:** The chrome recedes into strict achromatic neutrality so the user's video, shaders, and typography hold 100% of the visual energy.
- **Direct manipulation over forms:** Draw the math instead of naming it (gizmos, waveforms, color bento tiles, live thumbnails, 2D similarity map).
- **One universal surface:** Inspector parameters, keyframes, signals, and Each groups all flow through `ValuesCard` + shared primitives in `app/lib/widgets/primitives/`.

---

## 2. Surface & Color Semantics

Code SSOT: [`DarkGrey`](app/lib/skin/tokens.dart), [`Grey`](app/lib/skin/tokens.dart), [`Accent`](app/lib/skin/tokens.dart), [`WindowTokens`](app/lib/skin/window_tokens.dart), [`InspectorSkin`](app/lib/skin/inspector_tokens.dart).

- **Achromatic Neutral Ramp (`R = G = B`):** UI chrome never carries an opinionated tint by default, so color grading and shader evaluation are never biased.
- **Five-step Depth Hierarchy:** `ground` (panel gutter) → `body` (pane canvas) → `well` (recessed input/track) → `card` (content container) → `raised` (hover/elevated control). In Light mode the ramp inverts cleanly while preserving every semantic role; custom skins remap all steps automatically through HCT tone interpolation (`Grey._made`).
- **One Accent Rule:** `Accent.fill` (lime) is reserved strictly for active selection, playhead, and primary confirmation. Text/lines use `Accent.ink` (automatically darkened in Light mode). Keyframes use `Accent.key`.
- **Category Tones:** Layer kinds (`WindowTokens.tone*`) and card families (`InspectorSkin.tone*`) use muted, distinguishable hues so folded stacks read by hue before title.
- **Contrast Floor Contract (WCAG AA / Apple HIG):**
  - Every readable label, dim caption, and alert color MUST achieve **≥ 4.5:1** against `body`, `well`, and `card` in **both Dark and Light modes** (target **≥ 7:1** for primary Dark text).
  - Never hardcode a single hex color for semantic states that appear in both Dark and Light modes — route through `Grey`, `Accent`, or `WindowTokens`.
  - Enforced automatically by [`app/test/skin/motion_and_contrast_test.dart`](app/test/skin/motion_and_contrast_test.dart).

---

## 3. Typography & Spatial Density

Code SSOT: [`TextStyles`](app/lib/skin/tokens.dart), [`Shape`](app/lib/skin/tokens.dart), [`WindowTokens`](app/lib/skin/window_tokens.dart).

- **Type Stack:** `Inter` with bundled `Noto Sans JP` + platform UI fallback. Numeric readouts (`TextStyles.value`) use `FontFeature.tabularFigures()` in the sans face so digits never jitter during 60fps scrubs; monospace (`TextStyles.code`) is reserved for actual code/expressions.
- **Casing Discipline:** Use Title Case or Sentence Case. Never use `ALL CAPS` micro-headers with wide letter-spacing (`letterSpacing >= 0.8`).
- **Dense Desktop Geometry:** Tight gutters (`WindowTokens.gutter`), edge-to-edge tiling for containers, and concentric corner radii (`innerRadius = controlRadius - 2px`) for interactive controls.
- **Hit Targets:** Minimum 20×20 logical px on desktop (`IconPress` default 20px, `Chip` 20px, `Segmented` 20–26px), scaling cleanly with `Shape.z` / `Shape.s`.

---

## 4. Motion Physics Scheme

Code SSOT: [`app/lib/skin/motion.dart`](app/lib/skin/motion.dart) (re-exported from `tokens.dart`).

Motolii pairs **Material 3 Expressive spring physics** with **Apple HIG *Fluid Interfaces***, tuned tighter than mobile so dense pro desktop tools stay crisp and never feel toy-like.

### Spatial vs. Effects Split (Mandatory)

| System | Used For | Physics | Tokens (`Motion.*`) |
|---|---|---|---|
| **Spatial** (underdamped spring) | Position, size, scale press, pill slide, disclosure rotation, card reorder, bento reflow, map camera | Real `SpringDescription` (`mass = 1`), subtle overshoot (`+0.5%` to `+3.8%`) | `spatialFast` (`k=800, ζ=0.72`), `spatialDefault` (`k=420, ζ=0.80`), `spatialSlow` (`k=240, ζ=0.86`) |
| **Effects** (critically damped) | Background color, hover tint, opacity, border ink, switch track fill | Critically damped `SpringDescription` (`ζ = 1.0`), **0% overshoot** | `effectsFast` (`k=1600, ζ=1.0`), `effectsDefault` (`k=800, ζ=1.0`) |

### Non-Negotiable Motion Rules

1. **Never bounce color or opacity:** `AnimatedContainer` / `AnimatedOpacity` driving ink/fill/alpha MUST use `Motion.effects*` — never `Motion.spatial*`.
2. **Feedback belongs to the press:** Tactile controls compress on pointer-down (`Motion.pressScale`) and spring back on release; hover stays quiet.
3. **Interruptible & velocity-preserving:** Gesture-driven animations (`AnimationController`) use `Motion.simulation(...)` so rapid re-triggers inherit velocity and never block user input.
4. **Reduced Motion first-class:** Every animated widget MUST pass through `Motion.durOf(context, ...)` and `Motion.curveOf(context, ...)`, collapsing to `Duration.zero` / `Curves.linear` whenever `MediaQuery.disableAnimationsOf(context)` is enabled.
5. **No ad-hoc magic durations:** Never write raw `Duration(milliseconds: 120)` + `Curves.easeOut` for UI transitions; pick the semantic `Motion` token.

---

## 5. Component Grammar & Anti-Patterns

Code SSOT: [`app/lib/widgets/primitives/`](app/lib/widgets/primitives/), [`app/lib/widgets/overlays/`](app/lib/widgets/overlays/), [`app/lib/widgets/painting/app_glyphs.dart`](app/lib/widgets/painting/app_glyphs.dart).

- **Reuse before building:** Reach for `Pressable`, `IconPress`, `Chip` (`tool` / `action` / `status` / `readout` / `flat` / `tag` / `word`), `Segmented`, `PopSwitch`, `DisclosureTriangle`, `ModalCard`, `CardMore`, and `ValuesCard`.
- **Vector Glyphs Only:** Every structural icon (`⋮`, `⋯`, pin, close, check, eye) MUST be painted via `AppGlyphs` / `Canvas` — never raw Unicode punctuation in `Text` that breaks into `[NO GLYPH]` tofu across fonts/platforms.
- **AI Slop Ban List:**
  - No left-colored accent stripes on cards.
  - No decorative box-in-box nesting or empty cards.
  - No status dots on action buttons.
  - No `ALL CAPS` micro-headers with wide letter-spacing.
  - No translucent neon accent washes over grey chrome.
  - No Mystery-Meat abstract icons without clear geometry or terse label.

---

## 6. Visual Verification Loop

- **Golden SSOT:** Run `cd app && flutter test --dart-define=MOTOLII_RUN_EVERY_TEST=yes test/golden/` and visually inspect PNGs in `app/test/golden/goldens/` in both Dark and Light modes.
- **Automated Guards:** `app/test/skin/motion_and_contrast_test.dart` verifies spring boundaries, zero Effects overshoot, and WCAG AA contrast ratios on every run of `./app/tool/test.sh --main`.
- **Live Feel Check:** Use `cua-driver` MCP only when verifying live drags, scrubs, or spring feel in the running desktop app.
