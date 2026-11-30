# Field

Spatial radial falloff for copy arrays, split text, and group child layers. Scales, rotates, and pushes (or pulls) items near the field center.

## Quick Tips

1. **Needs multiple items**: Increase `Copies`, set text `Split` to `Letters`, or apply to a Group with child layers.
2. **Stack order matters**: Place `Field` **after** layout expressions (`Row`, `Around`, `wave`, etc.) so distances are measured from the laid-out positions.
3. **Animate the center**: Drag the center dot in the card map (or keyframe `At X` / `At Y`) to sweep a ripple across copies.

## Parameters

- **Sphere / Ring**: `Sphere` peaks at the center; `Ring` peaks on a ring of radius `Size` with width `Ring`.
- **Size**: Falloff radius (`0` disables the field).
- **Grow**: Scale boost inside the field (`+` enlarges, `-` shrinks).
- **Push**: `+` pushes items outward; `-` pulls them inward.
- **Turn (Advanced)**: Rotation angle in degrees inside the field.
