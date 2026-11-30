# Path Orbit

Distributes copies evenly along the vector outline of any shape or text layer and animates them orbiting around the path.

## Quick Tips

1. **Needs multiple items**: Set `Copies` to 8+ or split text into `Letters`.
2. **Path Layer**: Pick a specific shape/text layer in `Path Layer`, or leave it unset to follow the first shape/text in the stage.
3. **Tangent orientation**: Keep `Align to Tangent` on so each copy rotates along the curve direction.

## Parameters

- **Path Layer**: Source shape or text layer whose outline is sampled.
- **Orbit Speed**: Full loops per second along the path (negative reverses direction).
- **Normal Offset**: Pushes copies outward (`+`) or inward (`-`) perpendicular to the path.
- **Align to Tangent**: Rotates each copy to match the path tangent.
