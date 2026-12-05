# Tabs & Panels

[日本語](TABS.ja.md)

Visual guide to every tab and panel in Motolii. Any tab can be dragged to dock elsewhere; every shelf shares a search bar, filter chips, and hover-animated tiles.

![Motolii window overview: shelves on the left, Stage in the center, Timeline at the bottom, and Inspector on the right](pictures/tabs/window.jpg)

| Area | Tabs |
|---|---|
| Left (Shelves) | [Media](#media) · [Effects](#effects) · [Fonts](#fonts) · [Colors](#colors) · [Create](#create) · [Looks](#looks) |
| Center | [Stage](#stage) · [Camera View](#camera-view) |
| Bottom | [Timeline](#timeline) · [Code](#code) · [Ease](#ease) |
| Right | [Inspector](#inspector) · [Agent](#agent) · [Depth](#depth) · [Tool Panel](#tool-panel) ([Blend](#blend), [Align](#align)) |
| Chrome | [Top bar](#top-bar) · [Workspaces](#workspaces) · [Home](#home) |

---

## Shelves

### Media
<img src="pictures/tabs/media.jpg" width="240" align="right">

Project & filesystem browser with folder tree, grid/list toggle, asset-type filters, and **Place / Replace / Fill shape** actions. Also imports XDTS exposure sheets (CLIP STUDIO PAINT, OpenToonz) as cel layers.
<br clear="right">

### Effects
<img src="pictures/tabs/effects.jpg" width="240" align="right">

1,300+ bundled effects plus user `.fs`/`.wgsl`/AviUtl2 scripts and native AE plugins (`ae_plugins/`, hot-detected without restart).
- **Live hover preview & scrub:** Hovering previews the effect live on Stage; moving across the tile scrubs its primary parameter.
- **Organization & tags:** Places (All, Recent, Favorites, In This Video, Mine, Packs, shareable Decks), requirement badges, and auto visual/capability tags (`#blur`, `#glitch`, `#warp`, `#color`, `#edge`, `#motion`, `#time`, `#sound`, `#ae`, `#gpu`, custom tags).
- **Visual Map:** Switch Grid → **Map** to browse effects laid out by visual similarity (CLIP / color embeddings via t-SNE).
<br clear="right">

<p>
<img src="pictures/tabs/effects_wide.jpg" width="49%">
<img src="pictures/tabs/effects_map.jpg" width="49%">
</p>

### Fonts
<img src="pictures/tabs/fonts.jpg" width="240" align="right">

Installed fonts rendered in their own typefaces, with **Title / Body** theme roles, script/style filters, non-Latin badge, and Grid / List / **Map** (FontCLIP similarity) views.
<br clear="right">

<p>
<img src="pictures/tabs/fonts_wide.jpg" width="49%">
<img src="pictures/tabs/fonts_map.jpg" width="49%">
</p>

### Colors
<img src="pictures/tabs/colors.jpg" width="240" align="right">

Hue ring, hex input, native macOS screen eyedropper (**Sample**), **Photo** palette extraction, Grid / **Bento** palettes, and Solid / Gradient / None modes (applies to selected character range on text layers).
<br clear="right">

### Create
<img src="pictures/tabs/create.jpg" width="240" align="right">

Layers (Text, Camera, Adjustment, Shapes, 3D Solids, Lights, timeline **Environment** HDR rooms), PBR Materials, multi-layer Recipes, Expressions (becomes a **Relation** when applied to multiple selected layers), and saved pasted code snippets.
<br clear="right">

### Looks
<img src="pictures/tabs/looks.jpg" width="240" align="right">

Reusable presets combining a layer's effects and parameter values (built-in Gold, Brass, Neon Edges, Long Shadow, plus user-saved looks).
<br clear="right">

---

## Center

### Stage
![Stage](pictures/tabs/stage.jpg)

Direct viewport manipulation: tools (`V` Select, `M` Move, `R` Rect, `E` Ellipse, `P` Pen, `T` Text, `B` pressure Brush with `Smooth` stabilization, `C` Camera), Safe Areas, Grid, **Alpha** checkerboard, **Snapshot** hold-compare, draggable ruler guides, motion paths, navigator minimap, and 3D Boxcam gizmo.

### Camera View
![Camera View](pictures/tabs/camera_view.jpg)

Clean final framing through the active camera with no gizmos or selection overlays.

---

## Bottom

### Timeline
![Timeline](pictures/tabs/timeline.jpg)

Layer bars (move, trim, slip edit, hide, solo, lock), inline keyframes, easing curves, video filmstrips, audio waveforms, tap-tempo **BPM** beat grid, draggable markers, frame cache bar, and overview scrollbar.

### Code
![Code](pictures/tabs/code.jpg)

Notebook-style code editor synced live with Inspector cards (one cell per card; `.vism/` bundles expand as nested vertical sub-cells). Includes live AE expression readout/errors, autocomplete + engine-queried **Functions** sidebar, **+ New expression**, and **Add to shelf**.

### Ease
<img src="pictures/tabs/ease.jpg" width="320" align="right">

Interactive cubic Bézier curve editor with **stackable easing cards**, hover-animated presets, and single-line formula files in `ease/`.
<br clear="right">

---

## Right

### Inspector
<img src="pictures/tabs/inspector.jpg" width="280" align="right">

All layer properties generated dynamically into collapsible cards (`Transform` with 27-point anchor grid, `Text` range styles, `Fill`, `Blending`, `Paths`, `Media`, `Camera`, `Light`, `Material`, effect cards, `Macros`, etc.).
- **Multi-column blocks & impact highlighting:** Parameters flow into compact scrubbable blocks color-coded by visual impact (high-impact controls highlighted; low-impact stay neutral).
- **Zero-guesswork card headers:** Hover the 18×18 mini PV preview to recall what an effect does, use 1-click prerequisite/gate hints when an effect starts dormant, click `?` for inline guides, or `</>` to jump to Code.
<br clear="right">

<p>
<img src="pictures/tabs/inspector_weights.jpg" width="32%">
<img src="pictures/tabs/inspector_wide.jpg" width="66%">
</p>

### Agent
<img src="pictures/tabs/agent.jpg" width="280" align="right">

ACP AI agent panel supporting Claude Agent, Codex, Gemini CLI, Cursor, etc. Automatically shares scene state, Stage preview, selected layer cards/code copies (shelf originals stay untouched), and applies multi-layer edits in 1 undo step. See [ACP Tutorial](ACP_TUTORIAL.ja.md).
<br clear="right">

### Depth
<img src="pictures/tabs/depth.jpg" width="280" align="right">

World-fixed XZ radar showing layer slabs, camera frustum, DOF band, and Z-target lock-on. Click a slab to focus; drag focus plane or FOV handles directly. See [Camera Guide](CAMERA.ja.md).
<br clear="right">

### Tool Panel
<img src="pictures/tabs/tool_panel.jpg" width="280" align="right">

Launcher for built-in utilities (**Blend**, **Align**) and **Vism custom panels** (`+ New Vism`, `Import`, `Folder`; see [Custom Cards Spec](CUSTOM_CARDS.md)).
<br clear="right">

#### Blend
<img src="pictures/tabs/blend.jpg" width="280" align="right">

Stack overview of layer blend modes represented as overlapping circles.
<br clear="right">

#### Align
<img src="pictures/tabs/align.jpg" width="280" align="right">

Align selected layers to canvas edges or centers by visible bounds.
<br clear="right">

---

## Chrome

### Top bar
![Top bar](pictures/tabs/top_bar.jpg)

Home button, named Undo/Redo, composition size & FSR preview popover, **Standard / Code** workspace switcher, zoom, light/dark toggle, CPU/GPU load meter, last-saved indicator, and **Render** export (MP4, ProRes 4444 / HEVC `.mov`, GIF, PNG/JPEG sequences).

### Workspaces
Switchable presets (**Standard** and **Code**; data-driven via [`shelves/workspaces/code.layout`](../shelves/workspaces/code.layout)) with per-workspace layout memory.

![Code workspace: Agent on the left, Code in the center, Stage on the right, and Timeline at the bottom](pictures/tabs/code_workspace.jpg)

### Home
![Home](pictures/tabs/home.jpg)

**Continue editing** card, bundled **SAMPLES**, searchable/sortable project grid with batch export, **New Project**, and project folder switcher (default `~/Movies/Motolii`).
