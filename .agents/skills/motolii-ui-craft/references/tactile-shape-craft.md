# Tactile & Non-Verbal Shape Craft (Anti-Text-Bias Reference)

Creative instruments fail when agents turn them into English-labeled SaaS forms or bolt on special-purpose macro/wire panels. Vision-language models naturally reward explicit text labels because OCR tokens feel high-certainty. This reference anchors Motolii's UI craft in **minimal universal `ValuesCard` controls, tactile physics, and first-time discoverability**.

## 1. Core Principles

- **Universal primitives, zero special-purpose UI:** Keep `ValuesCard` + `Keyframe / ease` as the sole UI surface. Never invent 5-tab Macro popovers, custom wire cards, or hidden 3px border drag gestures when an ordinary `ValuesCard` + existing engine parameters already solve it.
- **Tactile press craft (WWDC *Fluid Interfaces* · *Animate with springs* · *Material 3 Expressive*):**
  - Feedback belongs to the **press**, not the release: quiet and dense at rest, subtle spring neighbor-squeeze & corner morph on press (`Segmented`, `Motion.spatialCurve` for geometry, `Motion.effectsCurve` for ink/opacity).
- **Balance geometry vs. clarity (no Mystery-Meat icons):**
  - Universal geometry (canonical shapes, waveforms, direct-manipulation stage previews in `host_cards.dart`) speaks without words.
  - Abstract concepts (metrics, units, destructive actions) must never hide behind cryptic 12px glyphs — pair them with a terse 1-word label, unit, or standard Motolii icon (e.g. bin for remove).
- **Kill redundant chrome & micro-headers:** Strip duplicate summaries, redundant box-in-box nesting, and prose headers above self-evident controls.

## 2. Anti-Text-Bias & Novice Verification

1. **Greeking check (anti-text-bias):** Mask text runs in a disposable UI snapshot (`./app/tool/snap.sh` or live `marionette_flutter`) with neutral bars while keeping vectors, borders, and controls sharp to expose text-bar walls and weak visual hierarchy.
2. **Zero-knowledge novice check (anti-mystery-meat):** Show the unmasked PNG to a blind reviewer given ZERO design docs or code; any gesture or icon that fails first-time discoverability must be simplified or removed.
