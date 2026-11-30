# Bringing After Effects Assets to Motolii

[日本語](AFTER_EFFECTS.ja.md)

Motolii executes After Effects plugins, expressions, and Lottie files through upstream runtimes — refer to each upstream project for format details; this page covers only Motolii setup and current gaps.

- **Native plugins (`.plugin` / `.aex`):** [potistudio/aexlo](https://github.com/potistudio/aexlo) in an isolated worker (`motolii_ae_worker`)
- **Expressions:** [airbnb/lottie-web](https://github.com/airbnb/lottie-web) `ExpressionManager` bytecode in QuickJS-ng
- **Lottie (`.json`):** [thorvg/thorvg](https://github.com/thorvg/thorvg) (+ JerryScript runtime expressions)

---

## 1. Native After Effects plugins (`.plugin` / `.aex`)

Motolii never bundles third-party binaries. Place or symlink your own plugins into:
- **macOS (Apple Silicon):** `~/Library/Application Support/Motolii/ae_plugins/` (`.plugin`)
- **Windows (x64, experimental):** `%APPDATA%\Motolii\ae_plugins\` (`.aex`)
- **Override:** `$MOTOLII_OWN/ae_plugins/`

```bash
mkdir -p "$HOME/Library/Application Support/Motolii/ae_plugins"
ln -s "/Applications/Adobe After Effects 2025/Plug-ins/Plugin Everything" \
      "$HOME/Library/Application Support/Motolii/ae_plugins/Plugin Everything"
```

Subfolders appear as **Packs** in the Effects shelf (filterable with `#ae`, `#cpu`, `#gpu`, `#image`). Rebuilding a `.plugin`/`.aex` in place automatically restarts its worker and refreshes the Stage.

### Preview, timeout & troubleshooting
- **Auto Half + FSR 1.0:** Interactive previews exceeding 16 ms drop to Half resolution (`downsample = 1/2`) and upscale on the GPU via AMD FSR 1.0 (exports always render at 100% full resolution). Switch **Auto (FSR)** / **Full** / **Half (FSR)** in the top bar's size popover.
- **Timeout:** Preview frames time out after 5 s by default (passing through the input frame so the editor never freezes). Override with `MOTOLII_AE_TIMEOUT_MS=<ms>` (`0` = unlimited).
- **macOS quarantine:** Unsigned `.plugin` bundles downloaded from the web need:
  ```bash
  xattr -dr com.apple.quarantine "$HOME/Library/Application Support/Motolii/ae_plugins"
  ```
- **Reset probe cache:** Delete `~/Library/Caches/Motolii/ae_plugins/`.
- **Current gaps (from `aexlo` / host suites):** Adobe's private built-in effects, plugins requiring unimplemented AEGP suites (comp cameras, text documents, custom modal dialogs), and cross-OS binaries (`.aex` on macOS / `.plugin` on Windows).

---

## 2. After Effects expressions

Paste an expression onto a selected layer (`⌘V`) or drop a bare `.js` expression into `expressions/` (optional line 1 `// --property:position|rotation|scale|opacity`). Motolii wires `thisComp`, `thisLayer`, `transform`, `effect`, `text`, `sourceRectAtTime`, `toWorld`/`fromWorld`, `sampleImage`, and keyframes to the live project.

- **Current gap:** `sampleImage` reads pre-effect source pixels (`postEffect = true` is not yet wired to GPU readback). See [`design/expression_host_api.md`](design/expression_host_api.md) for coordinate conventions.

---

## 3. Lottie animations (`.json`)

Drag and drop `.json` files onto the Stage or Timeline. ThorVG renders them directly with live JerryScript expression evaluation, plus Motolii's 3D layer & camera extension.
