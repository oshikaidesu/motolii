---
name: motolii-visual-review
description: >
  Brutal visual self-critique loop for Motolii — inspect rendered preview PNGs across multiple
  timestamps (`previewTimes` / `render_frame`), catch cheesy clichés, clipping, or depth bugs, and polish via `op:"update"`.
---

# Motolii Visual Review Loop ("Stunning or It's Not Done")

*(Distilled from `whaleyxbt/claude-motion` `review-loop` [MIT] and `charlie947/motion-graphics-skills` [MIT].)*

Never report a scene as finished without **actually looking at the rendered PNGs** at entrance, peak action, and settled hold (`previewTimes: [0.25, 0.7, 2.0]` or `render_frame(times: [...])`).

## Brutal 6-Point Critique Checklist

1. **Would this stop your thumb?**
   - Be honest: does it look like a real designer made it, or does it look like a generic AI wireframe template?
   - **Instant fail triggers (MUST rebuild before replying):**
     - Boring thin default `Arial` headlines
     - Pointless nested black rectangular boxes
     - Hollow capsule `file: "line"` strokes (replace with `file: "path"` strokes or bold shapes!)
     - Fake placeholder words (`LIVE FEED`, `01/04`, `SIGNAL`, `SEE BEYOND`) unrelated to the actual scene
2. **Focal Point & Hierarchy:**
   - Is there ONE unmistakable visual hero and clear size contrast (`3x–8x` between display and micro text)?
   - Shrink the image mentally to phone width: does the main title + hero still read cleanly?
3. **Depth & Layer Stacking:**
   - Is backdrop typography truly **behind** the hero AND **above** any full-frame background wallpaper?
   - Does any foreground element awkwardly slice across the hero's key detail?
4. **Framing & Safe Margins:**
   - Check `warnings` and `created[].rect` from `apply_ops` — did any text clip the edge because `anchor_x` was left at `0` instead of `-1` / `1`?
5. **Motion Continuity (Check Multiple Timestamps!):**
   - Compare `previewTimes` frames: did `trim` animate `1.0 → 0.0` (drawing ON, not disappearing!)? Are all layers visible at the expected beat (`start` correct)?
6. **Surgical Polish:**
   - Fix every spotted flaw in ONE fast `apply_ops` (`op: "update"` / `"remove"` / `"add"`), inspect the new PNG, and stop only when the frame genuinely looks sharp.
