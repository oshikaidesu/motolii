# Expression Host API

Motolii のエクスプレッションは **Motolii JS API**（`layer()`, `stage`, `audio`, `midi`）と **After Effects 式コピペ** の 2 通りでプロジェクト全体へアクセスできる。

- **型の正本（メンバー一覧はここを参照、二重管理しない）**：[shelves/motolii-host.d.ts](../../shelves/motolii-host.d.ts)
- **起点シンボル**：`host_prelude.js`, `lottie_shim.js`, `script_reads.cpp`, `panel_script.cpp`

## 最小例

```js
// Motolii JS API（現在時刻は自動、時間ずらしは .at(t)）
function each(i, n, t, k) {
  const lead = layer("Leader").at(stage.time - 0.1);
  const glow = layer("Photo").fx("Bright", "bright");
  return { x: lead.x, y: lead.y + Math.sin(stage.beat * Math.PI * 2) * 0.05, size: 1 + audio.bass * 0.3 + glow * 0.2 };
}
```

```js
// After Effects 式そのまま（// --property:position|rotation|scale|opacity は任意）
thisComp.layer("Leader").transform.position.valueAtTime(time - 0.1)
```

## 座標系・スレッド・制約（コードから読めない契約）

- **座標系**：`layer().x/y/z`・`toWorld`・`stage.camera()` は Motolii ステージ単位（中心原点・Y 上向き）。AE 式内 `position`・`sourceRectAtTime()`・`layer().bounds`・`stage.toScreen()` はコンポピクセル（左上原点・Y 下向き）。`fromWorld`/`toWorld` は画像/動画でソースピクセル、シェイプ/テキストでコンポピクセルを基準に互いに逆変換。
- **時間・優先順**：`thisComp.frameDuration` 等は実プロジェクトの `frame_rate`（既定 60）を使用。既存の `AE.comp(spec, [customLayers])` と `ctx.effect` を渡すレシピはそのまま優先。
- **再帰・スレッド安全**：`layerValue` 系の相互参照は深さ 4 で打ち切り。ホスト API／AE 式参照スクリプトは `project_reads_give` の `asks` 判定によりドキュメント所有スレッド実行へ自動固定。
- **低レベル互換**：`layerValue` / `layerKeys` / `layerNamed` / `getByteFrequencyData` は既存スクリプト互換のため維持。
- **既知の範囲外**：`sampleImage` の `postEffect = true`（GPU エフェクト後の CPU 読み戻し）は未対応。`each()` の書き戻し対象は `ScriptCopy` の 17 項目に限定。
