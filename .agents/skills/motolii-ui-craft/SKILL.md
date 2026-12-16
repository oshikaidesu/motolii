---
name: motolii-ui-craft
description: >-
  Motolii cross-platform desktop UI craft rules (Flutter on macOS, Windows, Linux)
  pairing Apple HIG design principles with Pro Creative App aesthetics.
  Activate whenever designing, reviewing, or modifying Motolii app UI, controls,
  inspector cards, dialogs, or tool panels.
---

# Motolii UI Craft (Cross-Platform Pro Apps × Flutter)

Motolii is a **cross-platform desktop** (macOS, Windows, Linux) motion-graphics instrument in Flutter — dark, dense, quiet, and precise like Pro Creative Apps (Motion, Final Cut Pro, Logic Pro, Ableton, Blender), never a consumer mobile app or a Web SaaS dashboard.

Read [`DESIGN.md`](../../../DESIGN.md) for visual/motion tokens and [`UX.md`](../../../UX.md) for interaction flows, Breadboarding, modal/Esc contracts, and 4-state completeness before designing or modifying any UI.

## 1. Use `apple-design` for *principles*, implement in cross-platform Flutter

Before designing or reviewing any screen or shared control, read the relevant Apple HIG pages in `~/.agents/skills/apple-design/references/`:
- Always: `hig/{designing-for-macos,dark-mode,layout,typography}.md`, `cross-platform` (`.md`)
- As needed: `hig/{buttons,toggles,segmented-controls,popovers,offering-help,toolbars}.md`

**Cross-platform rule:** Take Apple HIG's *information design and component discipline* (hierarchy, contrast, control roles, Popovers, Segmented Controls) and render everything with **pure cross-platform Flutter** and Motolii's tokens (`WindowTokens`, `InspectorSkin`, `Grey`, `TextStyles`, `Shape`). Never rely on macOS-only native chrome, platform blur/vibrancy, or OS-specific assumptions.

## 2. Structural discipline (never just tweak colors)

- **Pick the right component, not `Chip` for everything.**
  - Exclusive choices (`Full / 1080p / 720p`) → **`Segmented`** (`subtle: true` for secondary options).
  - Card guides (`?`) → **Open inline above the card's sliders first** (`CodeGuideView(compact: true)` — read first, then tweak parameters directly below) with a quiet **`Open in Code ↗`** link to hand off long/editable guides to the Code tab.
  - `.vism/` bundle files (`main.js`, `ui.js`, `example.json`, `README.md`) → **Code tab vertical notebook cells with no hidden back-side tabs**: every file exists vertically (`CodeSubCell`, processing steps expanded by default, auxiliary files folded), while the 26px cell header shows horizontally scrollable jump/unfold buttons (`CodeCellFileStrip`) so nothing loses overview.
  - Language preference → **App-wide `Settings → Workspace → Language`** (`WindowFile.language` / `WindowFile.autoTranslate`) — never per-card `EN | JA` switches.
  - Card-level single action (empty code card, `+ Stroke`, `+ Operator`) → quiet full-width hairline row or inline text action matching `Fill`/`Text` (`Colors ↗`, `Fonts ↗`).
  - Status / subject labels → borderless text + semantic dot or `2px` bar (`ChipLook.status` / `ChipLook.flat`).
- **Content leads; chrome recedes.** Sliders and editable parameters stay at the top of Inspector cards; secondary hints sit quietly below or inline.
- **One accent, spent sparingly.** Reserve lime (`WindowTokens.accent`) for at most 1–2 focal elements per view (`buttons.md › Style`). Secondary controls stay monochromatic with clear hover and **pressed** states (`buttons.md › Best practices`).
- **Same role, one primitive.** Never hand-roll one-off button/chip containers inside cards or panels; use `app/lib/widgets/primitives/controls.dart`.

## 3. Non-verbal shape craft & anti-text-bias

LLM reviewers systematically over-reward explicit English text labels and under-value visual affordance. Before designing or critiquing signal controls, popovers, or custom inspector cards, read [references/tactile-shape-craft.md](references/tactile-shape-craft.md) (distilling WWDC *Fluid Interfaces* / *Animate with springs*, *Material 3 Expressive* shape morphing, and Teenage Engineering / direct-manipulation principles):

- **Draw the math, don't name the math:** Replace word-pill walls (waveforms, beat envelopes, math ops, routing modes, shape lists) with 1-stroke vector glyphs, live mini-curves, and interactive bars; keep full names in tooltips and `semanticLabel`.
- **No redundant micro-headers:** Do not stack prose labels (`Shape`, `Motion Metric`, `Cycle Options`, `Reset Range`) above controls whose visual geometry already explains them.
- **Greeking check:** For non-trivial UI reviews, inspect a **text-masked (Greeking) disposable snapshot** (`./app/tool/snap.sh` or live `marionette_flutter`) first so reviewers judge silhouette, affordance, and tactile geometry without reading words (never commit static PNG golden tests).

## 4. AI Slop Ban List (reject on sight)

1. **No left-colored-stripe callout banners** (`border-left: 2-3px solid warning/accent` inside a rounded dark box).
2. **No box-in-box-in-box nesting.** Separate with negative space, a single `1px` hairline, or a floating **Popover**.
3. **No decorative status dots on action buttons.** A colored dot means *live state* or *layer kind* — never "click me".
4. **No `ALL CAPS` micro-headers with wide letter-spacing** (`GUIDE`, `TIPS`, `STATUS`).
5. **No nested scrollboxes or floating overlays covering sliders** for Inspector guides — keep them as clean, full-bleed inline reading sections (`CodeGuideView(compact: true)` above the sliders, with `Open in Code ↗` for deep reading).
6. **No translucent neon-tinted alert washes** (`accent.withValues(alpha: 0.12)` banners). Keep surfaces flat and opaque (`WindowTokens` / `Grey`).
7. **No Macro-card popovers or special-purpose wire/morph panels.** Keep `ValuesCard` + `Keyframe / ease` as the universal surface (clean discrete buttons + tactile press bounce, zero hidden border drags).
8. **No Mystery-Meat abstract icons.** Keep universal geometry wordless (`host_cards.dart` previews, canonical shapes), but always pair abstract metrics, units, and destructive actions with clear labels or standard Motolii glyphs.

## 5. Review & verification loop

1. **Breadboard & No-New-UI check first (`UX.md` §2–§3).** Before writing new controls or panels, write a 5–10 line `Place → Affordance → Connection` flow and compare against a zero-new-UI alternative.
2. **Measure, don't hand-wave.** Verify contrast (≥ 4.5:1 normal, target ≥ 7:1 for small dark-mode text per Apple HIG dark-mode guidelines), Light/Dark parity via `Grey` tokens, and `app/test/ux_invariants/` (Runtime UI Graph + flow invariants).
3. **Critique & distill (remove one thing).** Run a separate critique/distill pass before finishing any UI change — strip at least one unnecessary border, label, icon, container, or click step.
4. **Verify in tests and visual feedback.** Run `./app/tool/test.sh --main` for contract/invariant coverage (never add `matchesGoldenFile` static golden tests), `./app/tool/snap.sh` for fast disposable Dark/Light PNGs (`app/build/snap/`), and `marionette_flutter` / `cua-driver` for live desktop app inspection.
