# Motolii UX & Interaction Flow Contract (`UX.md`)

> Companion to [`AGENTS.md`](AGENTS.md) (engineering discipline) and [`DESIGN.md`](DESIGN.md) (visual language & motion physics).
> Defines **interaction architecture, user flows, state completeness, and attention budgets** so AI agents preserve calm, discoverable, reversible pro-app UX without inventing ad-hoc panels or dead ends.

---

## 1. Interaction Thesis (Game-UX × Pro Creative Instrument)

Motolii borrows its flow discipline from **Nintendo / Valve discoverability** (*The Gamer's Brain* — Signs → Action → Feedback), **Shape Up Breadboarding**, and **Ableton / Blender / Motion** direct manipulation:

1. **Try before committing (Reversibility):** Hover previews, live scrubs, and 1-step Undo let creators experiment fearlessly. Destructive actions NEVER share a gesture with safe actions (e.g., double-click on a shelf footer applies — never deletes).
2. **Everyday physical action, zero excise:** Follow *Reality-Based Interaction* and Alan Cooper's *Excise* rule. Never add `Apply` / `OK` / `Done` buttons or inline prose instructions ("Double-click to...", "Drag to...") inside panels when direct manipulation (click, double-click, drag, live scrub) already works.
3. **One bottom context bar (`ActionHintBar`):** All gesture/key guidance lives in the single quiet bottom bar using language-independent mouse/key glyphs + 7-language lexicon tokens (`ActionHint` / `.withHints(...)` in Flutter; `hint` / `hints` on any `ui.*` node in Vism, with automatic defaults per control type). Never over-explain in prose; keep cues barrier-free and visual.
4. **Stage holds the attention budget:** Like game-frame readability, brightness, saturation, and motion belong to the user's artwork on Stage. Chrome guides the eye through spatial grouping, contrast hierarchy, and quiet signifiers — never walls of micro-headers or competing accents.
5. **One universal surface first:** Route every new control through existing surfaces (`Stage` direct manipulation, `ValuesCard`, shared shelves, `Timeline`) before creating new chrome.

---

## 2. Placement & Flow Decision Tree (Strict Priority Order)

Before adding UI for any feature, walk this list from top to bottom and stop at the first level that fits:

1. **Direct manipulation on Stage / Timeline / Ease graph** (drag handles, gizmos, scrubbers).
2. **Existing universal surface** (`ValuesCard` + `InspectorNumberField`, existing Shelf tiles/footer, right-click `ContextMenu`).
3. **Inline disclosure or cross-panel handoff (`↗`)** (e.g., inline card guide → `Open in Code ↗`, `Fill` → `Colors ↗`, `Text` → `Fonts ↗`).
4. **Anchored Popover** (`NakedPopover(useRootOverlay: true)`) for compact transient editors (speed, tags, type details).
5. **Modal Dialog** (`ModalCard` only — never raw `Stack` overlays) strictly for document-wide or export tasks (`Document`, `Render`, `Settings`).

---

## 3. Mandatory Pre-Code Breadboard (For Any Multi-Step UX Change)

Before writing UI code for a non-trivial flow, draft a 5–10 line text **Breadboard** (`Place → Affordance → Connection`) plus an explicit **No-New-UI Baseline** option:

```text
[Place] --(Affordance)--> [Next Place / State]   (Exit / Undo path)
```

Check every flow against 5 gates:
- **Reachability:** Every feature is reachable via GUI (not shortcut-only), and every opened/added item (card, exposed control, panel, tool, modal) has an obvious **Close / Hide / Unexpose / Return** path.
- **Steps & Fitts distance:** Minimize panel-to-panel round trips (Left Shelf ↔ Center Stage ↔ Bottom Timeline ↔ Right Inspector).
- **Discoverability (No hidden text / mystery meat):** Every interactive icon carries a `Tip` + ≥ 20×20px hit area; clickable triggers look interactive (hover/bezel/disclosure triangle), never bare muted prose.
- **4-State Completeness:** Every view/panel/dialog handles all 4 states explicitly:
  - **Empty** (0 layers, 0 search hits, 0 3D layers, 0 keyframes): explain *why* it is empty and provide a 1-click recovery CTA (`Clear search`, `Show all`, `+ Add Camera`, etc.).
  - **Loading** (async probe/render/queue): non-blocking progress + visible stop/cancel path.
  - **Active / Populated**: clear primary action vs. quiet secondary controls; multi-select surfaces mixed/partial-lock states honestly.
  - **Error / Refusal**: surface the real engine failure reason (`why`) — never emit optimistic fake success notices before async ops commit.

---

## 4. Global Input, Modal & Shortcut Contracts

1. **Single modal gate (`ModalCard.isAnyOpen`):** Every full-window overlay (`ModalCard`, `HomeSettingsPopover`, feedback mark mode) MUST register through `ModalCard` so background shortcuts, Stage tools, and `PlatformMenuBar` actions cannot bleed through or stack duplicate modals.
2. **Esc hierarchy (Never hijack child overlays or IME):**
   - Active IME composition → cancel IME only (never dismiss parent popover/modal).
   - Open dropdown/menu inside modal → close dropdown only (never use raw global `HardwareKeyboard` handlers to bypass Focus/Shortcuts).
   - Active drag/draw/path/crop on Stage → cancel operation.
   - Idle non-Select tool on Stage (`Brush`, `Camera`, `Rect`, `Ellipse`, `Pen`, `Text`) → return to `Select`.
   - Top-most popover/modal → close and restore previous focus.
3. **Text-input vs. pointer actions:** Keyboard shortcuts yield while typing in text/code fields (`isTextInputFocused()`), EXCEPT mouse clicks on context menus and buttons (which unfocus first and execute — never silently drop clicks).
4. **Menu & shortcut parity:** Menu enabled states stay live with selection/tabs/markers, prefer modifier-bearing shortcuts (`Keymap.menuKeyOf`), and block background-project actions while `Home` is shown.

---

## 5. Headless Verification Loop (Zero Cua-Driver Friction)

Verify UX flows fast and deterministically in code before ever launching the desktop app:

1. **Static Code Graph (`codebase-memory-mcp`):** Check command reachability, undo/reset symmetry, and `ValuesCard` generic-entry compliance.
2. **Runtime UI Graph (`app/test/ux_invariants/`):** Audit Widget + `RenderBox` + `Semantics` + `Tip` across real states for unlabeled controls, sub-20px targets, raw Unicode structural glyphs, overflow, and state transitions.
3. **Blind Critique & Distill Pass:** Review rendered Golden PNGs (with Greeking check) and Semantics graphs in a separate context; strip at least one redundant border, label, or step before merging.
