---
name: motolii-visual-review
description: >
  7-step visual eye critique loop for Motolii — inspect rendered preview PNGs across timestamps
  (`previewTimes` / `render_frame`) using First-Impression, Squint, Grayscale Value, Ma/Negative Space,
  Crop Subtraction, and Dead-Motion checks before finishing.
---

# Motolii Visual Review Loop ("Stunning or It's Not Done")

*(Distilled from `caoxg/claude-skill-aesthetic-foundations` [MIT], `jiemianduan/poster-style-transfer` [MIT], `jangles-byte/atelier` [MIT], and `whaleyxbt/claude-motion` [MIT].)*

Never report a scene as finished without **actually looking at rendered PNGs** at entrance, peak action, and settled hold (`previewTimes: [0.25, 0.7, 2.0]` or `render_frame(times: [...])`).

## Run This 7-Step Eye Sequence (In Order — Macro Before Pixels!)

1. **3-Second First Impression:**
   - Where does your eye hit FIRST? Is it the intended hero/title — or an accidental distraction (loud corner label, oversized rule, wrong color accent)?
   - **Instant Fail Triggers (MUST fix before replying):** thin default `Arial` Latin headline · nested wireframe boxes · hollow capsule `file: "line"` strokes (use `file: "path"`) · fake sci-fi placeholder words (`LIVE FEED`, `01/04`, `SIGNAL`) unrelated to the scene.
2. **Squint Test (Silhouette & 3-Layer Mass):**
   - Mentally blur all fine detail: can you still clearly separate **Hero / Primary Block / Quiet Ground**? If everything flattens into uniform medium-gray noise, push the scale jump (`3×–8×`) or dial secondary layers down.
3. **Grayscale Value Test (Hierarchy Without Hue):**
   - Mentally strip all color to black-and-white: does the visual hierarchy still hold on **lightness contrast alone**, or were two competing hues doing all the work?
4. **Ma / Negative Space Test:**
   - Is the empty area **intentional tension** that lets the hero breathe — or an awkward leftover hole? Never fill intentional breathing room with filler ornaments; instead, reposition weight so empty space feels architectural.
5. **10–20% Crop & Subtraction Test:**
   - Ask: *"What happens if I delete 30% of the decorative rules/labels/badges?"* If the main message gets **stronger**, delete them. Subtraction is design.
6. **Framing, Depth & Motion Continuity (Across `previewTimes`):**
   - Check `warnings` and `created[].rect` for clipped edges (fix with `anchor_x: -1 | 1` + `align`).
   - Confirm backdrop type sits truly **behind** the hero AND **above** any full-frame background wallpaper.
   - Compare multiple timestamps: did `trim` animate `1.0 → 0.0` (drawing ON, not vanishing)? Are entrances decisively eased (no accidental linear/floaty dead motion)?
   - *(If matching a user reference image, also run the 100-pt Fidelity Gate in `motolii-reference-transfer`, target ≥ 85/100.)*
7. **One Concrete Surgical Polish:**
   - State 2–4 specific element moves (e.g., *"drop subhead opacity 1→0.65, push headline size 0.65→0.95, delete redundant bottom rule"*), apply them in **ONE** `apply_ops(op: "update" / "remove")` call, inspect the fresh PNG, and stop only when the frame genuinely stops your thumb.
