# Vism カスタムインスペクターカード仕様（`*.ui.js`）

[English](CUSTOM_CARDS.md) · [5 分で始めるクイックスタート](VISM_QUICKSTART.ja.md)

任意のエフェクト（`.wgsl` / `.fs` / `.js` / TSL）やエクスプレッション（`shelves/expressions/*.js`）に、**WebView なし・ビルド不要**でネイティブ Flutter UI（**Vism**）を付けられる仕様。

> **API・型定義の正本：** [`shelves/motolii-ui.d.ts`](../shelves/motolii-ui.d.ts)（[`shelves/jsconfig.json`](../shelves/jsconfig.json) で IDE 補完。メンバー一覧は二重管理しない）。
> - **カスタムカード（本仕様）：** `<effect>.ui.js`（または `.js` 内 `renderCard(ctx)`）を Inspector の `ValuesCard` 上部へ描画。
> - **カスタムタブ（`shelves/panels/*.js`）：** 共通 `ui.*` で Tool Panel / ドッキングタブを構成（入口は `render(ctx)`・`onAction(action, ctx)`）。

![Vism 8デザインベクトル・ギャラリー](pictures/vism_gallery.jpg)

![Vism Pro 機能ギャラリー](pictures/vism_pro.jpg)

## 1. 配置と最小例

元シェーダー／スクリプトを改変せず同じフォルダに `<stem>.ui.js` を置く（または `.vism/` バンドル内に `ui.js`）。`*.ui.js` は棚一覧から自動除外され、ユーザー棚でも同様に動作する。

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
    hide: ["width", "angle"], // 下部 "> Parameters" 折りたたみへ退避（キーフレーム・Macro ○ は維持）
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

## 2. ライフサイクル契約

- **`renderCard(ctx)`（必須）：** `{ hide?: string[], ui: UiNode }`（または `UiNode` 単体）を返す純粋関数。`ctx` には `card`・`params`（フル名・接頭辞省略名どちらも参照可）・`ranges`・`theme`・`state`（非保存 UI 状態）・`time`・`fps`・`audio`（24 バンド FFT `0..1`）が入る。
- **`onCardAction(action, ctx)`（任意）：** `{ id, value, live }`（ドラッグ中は `live: true`、離した時に 1 Undo に統合）を受け取り `{ set?, say?, state? }`（`null` でキー削除）を返す。省略または `{}` の場合、`id` がパラメータ名（`xy` は `"xParam,yParam"`）と一致すれば直接バインドされる。

## 3. UI プリミティブ・`ui.svg(...)`・マルチハンドル

- **ビルダー一覧（正本：[`shelves/motolii-ui.d.ts`](../shelves/motolii-ui.d.ts)）：** レイアウト（`column`, `row`, `grid`, `section`, `box`, `stack`, `divider`, `spacer`）、表示（`text`, `badge`, `meter`, `swatch`, `image`, `waveform`, `vu`）、操作（`button`, `toggle`, `slider`, `number`, `knob`, `fader`, `select`, `input`, `color`, `xy`, `curve`, `gradient`, `sequencer`, `picker`）、描画（`svg`, `canvas`, `shader`）。
- **`ui.svg(height, markup, { id?, label?, fit? })`：** `flutter_svg` でネイティブ描画。スキン変数（`var(--accent)`, `var(--text)`, `var(--muted)`, `var(--border)`, `var(--surface)`, `var(--well)` 等）と `fit: "contain" | "fill" | "cover"` に対応し、`id` 指定で `{ x, y, phase: "down"|"drag"|"up", shift }` を受け取る。
- **マルチハンドル操作：** `"down"`/`"drag"` 中は掴んでいるハンドル名を `ctx.state` に保持し、`"up"` で `state: { drag: null }` に戻す。
- **下部ヒントバー＆多言語（`hint` / `hints` / `ctx.lang`）：** どの `ui.*` ノードにも `hints: [{ key: "drag", label: { en: "Spread / Wave", ja: "広がり / 波" } }, { key: "shift", label: "fine" }]` を 1 行で渡せ、組み込み語彙（`"apply"`, `"scrub"`, `"fine"`, `"reset"` 等）は 7 言語自動翻訳。`knob`・`slider`・`xy`・`curve`・`sequencer` 等は未指定でも既定ヒントが自動で出る。`ctx.lang` でアプリ言語設定に即時追従。

## 4. 開発フロー・サンドボックス・同梱見本

- **ホットリロード＆復帰：** 保存から約 80 ms で再評価。エラーはカード内バナー表示＋`Retry` で本体は落ちない。
- **サンドボックス制限：** QuickJS **メモリ上限 16 MiB / タイムアウト 500 ms**、ファイル・ネットワークアクセス不可。
- **同梱見本：** [`rigid_body.ui.js`](../shelves/expressions/rigid_body.ui.js), [`wind.ui.js`](../shelves/expressions/wind.ui.js), [`Field.vism/ui.js`](../shelves/expressions/Field.vism/ui.js), [`wave.ui.js`](../shelves/expressions/wave.ui.js), [`rise_to_sound.ui.js`](../shelves/expressions/rise_to_sound.ui.js), [`Scale_Assist.ui.js`](../shelves/expressions/Scale_Assist.ui.js), [`lyric.ui.js`](../shelves/expressions/lyric.ui.js), [`Diagonal Blur.ui.js`](../shelves/effects/blur/Diagonal%20Blur.ui.js)。
