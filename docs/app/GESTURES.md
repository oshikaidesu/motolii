# Gestures & Interaction Spec

Unified input rules across every panel. Shared numeric constants live **only** in `Gestures` (`app/lib/widgets/gestures/gestures.dart`) — never duplicate pixel/ms numbers in docs or panels. Build panels from `app/lib/widgets/` to inherit these rules automatically.

## 1. Cross-app modifiers

| Modifier | Meaning | Source of truth |
|---|---|---|
| **Shift** | **10× coarse** (number scrub/arrows, knobs, timeline nudge) · constrain (aspect, axis, 15°/45°) · range select | `app/lib/widgets/primitives/number_field_state.dart`, `app/lib/widgets/gestures/gestures.dart` |
| **Option / Alt** | **0.1× fine** (scrub/arrows/knobs; scrub passes visible range end) · **click resets number to default** · center resize · fold all siblings | `app/lib/widgets/primitives/number_field_state.dart`, `app/lib/widgets/gestures/gestures.dart` |
| **Cmd** (Ctrl on Win/Linux) | Toggle item in multi-select (never mix macOS `Control+click` right-click) · disable drag snapping · wheel zoom | `app/lib/widgets/primitives/picks.dart`, `app/lib/workspace/commands/keymap.dart`, `app/lib/workspace/timeline/timeline.dart` |

## 2. Focus, keyboard, modals & IME

- **Return / blur** commits text; empty or invalid input keeps old value (invalid shows red border + reason).
- **Escape** discards edits, cancels in-progress drag (restoring initial value with 0 undo steps), closes topmost popover/modal, or returns focus from non-editing number / empty search field to workspace.
- **IME composing protection:** While composing (`isImeComposing`), `Enter` never submits/closes and `Escape` cancels composition only (`app/lib/widgets/overlays/modal_card.dart`, `app/lib/widgets/primitives/number_field_state.dart`, `app/lib/workspace/agent/agent_composer.dart`).
- **Modal & text-input isolation:** While Home or a modal (`ModalCard.isAnyOpen`) is open, workspace shortcuts are blocked. While editing text/code, only global file & undo commands pass through (`_allowedInTextInput` in `keymap.dart`).
- **Clipboard precedence:** Internal copy (layers/keyframes/cuts) snapshots OS clipboard text+files (`snapshotOsClipboard` in `app/lib/workspace/workspace.dart`); paste prefers internal copy unless OS clipboard changed since.

## 3. Pointer, drag, wheel & hover

- **Press:** Buttons/chips fire on release inside. Selection/grab fires on pointer down (never adds undo). Toggles flip immediately. Right-click selects item and opens floating menu (`menuWidth`, `menuRow`) without moving/scrubbing/resetting.
- **Drag (`Gestures.dragSlop`, `Gestures.grab`):** Left-button only on all direct controls (`AngleDial`, pads, `ColorWheel`, `MacroKnob`, `FillPreview`, `BlendPreview`). One drag = one undo step (zero-delta drag leaves no undo). Dragging empty view space draws marquee (or pans in non-selectable views).
- **Numbers (`NumberField`):** Click without moving → select-all typing; horizontal drag or horizontal wheel → scrub; `Option+click` or Delete (focused, not typing) or right-click Reset → default (typed values are never clamped by display range). Units (`%` etc.) stay separated via `unit`.
- **Wheel / trackpad:** Views pan on wheel / two-finger slide, zoom on `Cmd+wheel` (pointer-centered on Stage, playhead-centered on Timeline) or pinch. Mouse-only pan: middle-button drag or Stage Navigator minimap (`stage_navigator.dart`). Two-finger gestures never drag values/handles (`two_finger_gestures.dart`).
- **Hover & frames:** Hover brightens one step (`WindowTokens.raised`); accent color means "on/selected", never hover. List reorder works by dragging header/row (not grip-only) with 2 px accent drop line. Delete never prompts except trashing files on disk.

## 4. Panel-specific invariants

- **Timeline & locks:** Keyframe/stretch selection clears multi-layer selection (`selection.dart`). Closing a group promotes selected hidden children to the group. Locked layers (including inherited parent lock) block all track/label/handle/rename edits (`timeline_hit.dart`). Deleting a selected easing stretch resets it to Linear without deleting keyframes. Audio eye icon toggles `volume` mute without hiding layer.
- **Stage & drawing:** Initial centered anchor handle stays grabbable above `'body'` (`stage_drag.dart`). Pen `Esc` discards `_penWay`; Brush stays active across strokes; Rectangle/Ellipse/Text return to Select after creation (`draw_tools.dart`). `Pick Target` takes priority over draw tools (`camera_gestures.dart`).
- **Shelves & maps:** User tags (`~/.motolii/tags.json`) normalize via `canonicalShelfTagId` and broadcast through `ShelfTags.shared`. Effects/Fonts 2D maps are spatially fixed (hover/click/resize never shift node coordinates or camera; AABB overlap-free; `shelf_map_view.dart`). Large collections (`N = 500`) virtualize via `ListView.builder` (Inspector adds search + Fold/Expand at ≥ 6 cards).
- **ACP Talk mode:** Strictly read-only (blocks `apply_ops`, `reload_file`, `open_panel`, `export_media`, file writes; allows `tag_shelf_item` only; `motolii_mcp_bridge.dart`).

## 5. Standing intentional exceptions

- **Ruler scrubbing:** Snapping is OFF by default and `Shift` turns it ON (inverse of bars/keyframes, matching AE).
- **Work area ends:** Minimum 0.5 s span so the work area cannot collapse out of sight (`ruler_marks.dart`).
- **Angle dial / XY pads:** Angle rotates around pointer; point pad Y increases downward (canvas), size pad Y increases upward (`angle_dial.dart`, `parameter_tile.dart`).
- **Ease tiles / shapes:** Single click applies immediately to the selected stretch (`ease_shelf.dart`, `ease_side.dart`).
- **Inspector keyframe dot:** Click toggles keyframe at playhead rather than editing value (`inspector_number_field.dart`).
- **Show snapshot (Stage):** Momentary hold only (`stage.dart`).
- **Code tab:** No auto-closing brackets; undo belongs to the text field; first edit copies the shelf file instead of overwriting it (`code_field.dart`, `effect_code.dart`).
- **Camera tool drag/wheel:** Orbits / dollies camera rather than panning/zooming 2D view (`camera_gestures.dart`).
