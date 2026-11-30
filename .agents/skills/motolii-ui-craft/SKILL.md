---
name: motolii-ui-craft
description: >-
  Motolii desktop UI craft rules pairing Apple HIG (apple-design skill) with
  macOS Pro Apps (Motion, Final Cut Pro, Logic Pro, Xcode) aesthetics for Flutter.
  Activate whenever designing, reviewing, or modifying Motolii app UI, controls,
  inspector cards, dialogs, or tool panels.
---

# Motolii UI Craft (Apple Pro Apps × Flutter)

Motolii is a dark, dense desktop motion-graphics instrument — closer to **Apple Motion, Final Cut Pro, Logic Pro, and Xcode** than a consumer iOS app or a Web SaaS dashboard.

## 1. Pair with `apple-design` (Apple HIG ground truth)

Before designing or reviewing any screen or shared control, read the relevant Apple HIG pages in `~/.agents/skills/apple-design/references/`:
- Always: `hig/designing-for-macos.md`, `hig/dark-mode.md`, `hig/layout.md`, `hig/typography.md`, `cross-platform.md`
- As needed: `hig/buttons.md`, `hig/toggles.md`, `hig/segmented-controls.md`, `hig/popovers.md`, `hig/offering-help.md`, `hig/toolbars.md`

Cite specific files/headings when making design calls. Translate Apple terms to Motolii's Flutter tokens (`WindowTokens`, `InspectorSkin`, `Grey`, `TextStyles`, `Shape`).

## 2. Motolii visual baseline (never dilute into generic iOS/Web)

- **Chrome recedes; artwork leads.** Panels are quiet, dense, and monochromatic. Color carries meaning (layer kind, keyframe, active playhead, alert) — never decoration.
- **One accent, spent sparingly.** Reserve lime (`WindowTokens.accent`) for at most 1–2 focal elements per view (`buttons.md › Style`). Secondary selections and toggles stay monochromatic.
- **macOS push-control optics, not dead Web boxes.** Small interactive controls (`Chip`, toolbar actions, buttons) distinguish themselves from readouts via subtle surface elevation, crisp top-edge light in Dark mode (or hairline separation in Light mode), clean hover, and an **explicit pressed state** (`buttons.md › Best practices`).
- **Same role, one primitive.** Never hand-roll one-off button/chip containers inside cards or panels; use or refine `app/lib/widgets/controls.dart`.

## 3. AI Slop Ban List (reject on sight)

1. **No left-colored-stripe callout banners** (`border-left: 2-3px solid warning/accent` inside a rounded dark box). Use a quiet hairline row or inline macOS-style caption + push button instead.
2. **No box-in-box-in-box nesting.** Never stack bordered cards inside Inspector cards. Separate with negative space, a single `1px` hairline, or a floating **Popover**.
3. **No decorative status dots on action buttons.** A colored dot means *live state* or *layer kind* (e.g., camera target, follows selection) — never "this is a primary button". Action buttons use plain text or a clean monochrome glyph.
4. **No `ALL CAPS` micro-headers with wide letter-spacing** (`GUIDE`, `TIPS`, `STATUS`). Use sentence-case or title-case labels in the standard type scale.
5. **No inline article boxes inside the Inspector.** Contextual help/guides belong in a transient **Popover** (`popovers.md › Best practices`, `offering-help.md`) that does not shove cards down the Inspector column.
6. **No translucent neon-tinted alert washes** (`accent.withValues(alpha: 0.12)` banners). Keep surfaces flat and opaque (`app/lib/workspace/README.md`).

## 4. Review & verification loop

1. **Measure, don't hand-wave.** Verify contrast (≥ 4.5:1 normal, target ≥ 7:1 for small dark-mode text per `dark-mode.md`) and Light/Dark parity via `Grey` tokens.
2. **Look for one thing to remove.** Before finishing any UI change, strip at least one unnecessary border, label, icon, or container.
3. **Inspect real Flutter goldens.** Run the relevant `app/test/golden/` test and visually inspect the PNG with `read_file` before presenting to the user.
