---
name: motolii-choreography
description: >
  Professional motion choreography for Motolii — cutting clutter, parallel vs sequenced gestures,
  exact Bezier timing curves, non-uniform staggers, reading holds, and living ambient motion.
---

# Motolii Motion Choreography

*(Distilled from `emilkowalski/skills` `choreograph` [MIT] and `whaleyxbt/claude-motion` `motion-design` [MIT].)*

## 1. Core Posture: One Gesture, Not a Metronome Queue

- **Cut moving parts and run the remaining ones in parallel.** If 12 elements trickle in one-by-one at `i * 0.1s`, it feels slow and mechanical. Group secondary accents to land together as ONE crisp gesture.
- **Uniform stagger is forbidden.** Vary timing by hierarchy: the hero / primary headline lands first with authority (`0.45–0.65s`), secondary accents snap in tighter (`0.20–0.32s`) overlapping the tail of the hero's arrival (never wait for full stop!).
- **One entrance per container.** Never animate a `group`'s full entrance AND also long-stagger every child inside it.

## 2. Proven Bezier Curve Palette

| Feel | Exact Motolii `ease` string | Use for |
|---|---|---|
| Decisive arrival | `"Bezier 0.16 1 0.3 1"` | Entrances, scale/slide reveals, `trim` draw-ons (`1 → 0`) |
| Crisp exit | `"Bezier 0.6 0 0.9 0.35"` | Exits (half the duration of entrance: `0.25–0.40s`) |
| State shift / glide | `"Bezier 0.65 0 0.35 1"` | Reframing, camera moves, layout transitions |
| Tactile pop / landing | `"Bezier 0.55 0 0.2 1.12"` | One hero accent / badge snap (use sparingly!) |
| Linear (no `ease`) | omit `ease` | Continuous drift, slow rotation, ticking counters ONLY |

## 3. Timing, Holds & Living Atmosphere

- **Reading holds:** Never flash readable copy too fast! Hold settled copy for at least `1.0s` (add `~0.25s` per word past three).
- **Nothing is dead-still:** After the intro settles (`~0.6s`), keep the frame alive with subtle continuous motion — slow drift (`x`/`y` by `0.05–0.15` over `3–5s`), gentle rotation on a graphic emblem, `trim_offset` glide, or a live shader/grain effect.
- **Motivated motion over flat fades:** Combine position slide + slight scale (`0.94 → 1.0`) or `trim` (`1.0 → 0.0`) or `crop_bottom`/`clip` reveal instead of plain `opacity 0 → 1` on everything.
- **Group array choreography:** For 4+ repeated elements (bars, dots, kinetic stacks), attach a `.js` expression with `each(i, n, t, k, at)` to the parent `group` instead of hand-writing 40 identical keyframes.
