# Vism Custom Inspector Card Specification (`*.ui.js`)

[日本語](CUSTOM_CARDS.ja.md) · [Vism 5-Minute Quickstart (JA)](VISM_QUICKSTART.ja.md)

Attach native Flutter Inspector card UIs (**Vism**) to any Motolii effect (`.wgsl`, `.fs`, `.js`, TSL) or expression (`shelves/expressions/*.js`) with **zero WebView and zero build step**.

> **Authoritative API & type definitions:** [`shelves/motolii-ui.d.ts`](../shelves/motolii-ui.d.ts) (auto-loaded via [`shelves/jsconfig.json`](../shelves/jsconfig.json) for IDE autocomplete; do not duplicate parameter tables here).
> - **Custom Cards (this spec):** `<effect>.ui.js` sidecar (or `renderCard(ctx)` in a `.js` effect) rendered atop an Inspector `ValuesCard`.
> - **Custom Tabs (`shelves/panels/*.js`):** Composition-wide tools in Tool Panel / dockable tabs using the same `ui.*` builders with `render(ctx)` and `onAction(action, ctx)`.

![Vism 8 Design Vectors Gallery](pictures/vism_gallery.jpg)

![Vism Pro Capabilities Gallery](pictures/vism_pro.jpg)

## 1. File Discovery & Minimal Example

Place `<stem>.ui.js` beside `<stem>.fs` / `.wgsl` / `.js` (or put `ui.js` inside a `.vism/` bundle). `*.ui.js` files are hidden from shelves; user shelf files follow the same layout.

```js
function renderCard(ctx) {
  const width = Number(ctx.params.width ?? 0.25);
  const angle = Number(ctx.params.angle ?? 0);
  const svg = `<svg viewBox="0 0 280 88">
    <circle cx="140" cy="44" r="34" fill="none" stroke="var(--border)" stroke-width="1"/>
    <line x1="140" y1="44" x2="${140 + Math.cos(Math.PI * angle) * width * 34}"
          y2="${44 + Math.sin(Math.PI * angle) * width * 34}" stroke="var(--accent)" stroke-width="2"/>
  </svg>`;
  return {
    hide: ["width", "angle"], // tucked into collapsible "> Parameters" (keyframes & Macros stay reachable)
    ui: ui.column([
      ui.svg(88, svg, { id: "compass", label: "Blur Vector" }),
      ui.row([ui.button("Horiz", "preset:h"), ui.button("Vert", "preset:v"), ui.button("Off", "preset:off")]),
    ]),
  };
}

function onCardAction(action, ctx) {
  if (action.id === "compass" && action.value) {
    const nx = (Number(action.value.x) - 0.5) / 0.25, ny = (Number(action.value.y) - 0.5) / 0.42;
    return { set: { width: Math.min(1, Math.hypot(nx, ny)), angle: Math.atan2(ny, nx) / Math.PI } };
  }
  if (action.id === "preset:h") return { set: { width: 0.25, angle: 0 } };
  if (action.id === "preset:v") return { set: { width: 0.25, angle: 0.5 } };
  if (action.id === "preset:off") return { set: { width: 0 } };
  return {};
}
```

## 2. Lifecycle Contract

- **`renderCard(ctx)` (required):** Pure function returning `{ hide?: string[], ui: UiNode }` (or a bare `UiNode`). `ctx` provides `card`, `params` (accessible by full or prefix-stripped short name), `ranges`, `theme`, `state` (ephemeral UI state), `time`, `fps`, and `audio` (24-band FFT `0..1`).
- **`onCardAction(action, ctx)` (optional):** Receives `{ id, value, live }` (`live: true` while dragging, coalesced into 1 undo step on release) and returns `{ set?, say?, state? }` (`null` deletes a state key). If omitted or `{}`, any control whose `id` matches a parameter name (or `"xParam,yParam"` for `xy`) binds directly.

## 3. UI Primitives, `ui.svg(...)` & Multi-Handle Dragging

- **Builders (see [`shelves/motolii-ui.d.ts`](../shelves/motolii-ui.d.ts)):** Layout (`column`, `row`, `grid`, `section`, `box`, `stack`, `divider`, `spacer`), Display (`text`, `badge`, `meter`, `swatch`, `image`, `waveform`, `vu`), Controls (`button`, `toggle`, `slider`, `number`, `knob`, `fader`, `select`, `input`, `color`, `xy`, `curve`, `gradient`, `sequencer`, `picker`), Visual (`svg`, `canvas`, `shader`).
- **`ui.svg(height, markup, { id?, label?, fit? })`:** Native `flutter_svg` rendering; supports skin tokens (`var(--accent)`, `var(--text)`, `var(--muted)`, `var(--border)`, `var(--surface)`, `var(--well)`, etc.), `fit: "contain" | "fill" | "cover"`, and interactive pointer events `{ x, y, phase: "down"|"drag"|"up", shift }` when `id` is set.
- **Multi-handle dragging:** Store the grabbed handle in `ctx.state` during `"down"`/`"drag"` and clear on `"up"` (`state: { drag: null }`).
- **Bottom hint bar & localization (`hint` / `hints` / `ctx.lang`):** Any `ui.*` node accepts `hints: [{ key: "drag", label: { en: "Spread / Wave", ja: "広がり / 波" } }, { key: "shift", label: "fine" }]` (built-in verbs auto-localize to all 7 app languages; `knob`/`slider`/`xy`/`curve`/`sequencer` emit defaults automatically). Read `ctx.lang` to follow Settings → Language live.

## 4. Workflow, Sandbox & Reference Examples

- **Hot reload & recovery:** Saves reload in ~80 ms without restart; errors show inline with `Retry` and never crash the app.
- **Sandbox:** QuickJS runs with a **16 MiB memory cap**, **500 ms interrupt timeout**, and zero filesystem/network access.
- **Bundled templates:** [`rigid_body.ui.js`](../shelves/expressions/rigid_body.ui.js), [`wind.ui.js`](../shelves/expressions/wind.ui.js), [`Field.vism/ui.js`](../shelves/expressions/Field.vism/ui.js), [`wave.ui.js`](../shelves/expressions/wave.ui.js), [`rise_to_sound.ui.js`](../shelves/expressions/rise_to_sound.ui.js), [`Scale_Assist.ui.js`](../shelves/expressions/Scale_Assist.ui.js), [`lyric.ui.js`](../shelves/expressions/lyric.ui.js), [`Diagonal Blur.ui.js`](../shelves/effects/blur/Diagonal%20Blur.ui.js).
