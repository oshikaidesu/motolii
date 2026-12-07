# Signals & Morph — Unix 統一信号・連続/離散モーフィング設計

起点シンボル：`DocSample` / `EvalCtx` / `doc_sample` (`engine/document/evaluate/value_at.{h,cpp}`)、`core::Transition` / `core::Keyframe` (`engine/core/document.h`)、`doc_key_word` (`engine/document/edit/keys_put.cpp`)。

## コア抽象（専用 `Macros` パネルを置かない Unix パイプ）

```text
keyframe(layer, name, at, value, easing)   ──▶  Base DocSample(a, b, u, how)
signals (per-layer word pipe stack)        ──▶  | pipe[0] | pipe[1] | ...  ──▶  DocSample(a, b, u, how)
```

1. **静止画と動画の統合**：定数プロパティは `a == b, u == 0` の単一 `DocSample` に縮退する（ゼロコスト・単一評価）。
2. **離散値も連続・モーフ対象**：`core::Keyframe` は数値（`double`）と離散/文字列（`word`）を同じ SQLite `keyframe` テーブルに保持し、`easing` 先頭の遷移指定（`step` / `crossfade` / `morph` / `lag` / `scramble`）で $a \to b$ の渡し方をユーザが選べる。コアは値の中身を知らず `(a, b, u, how)` だけを返し、混ぜ方は末端の消費側が決める。
3. **1 本の汎用 `signals` パイプ**（1 行 1 段、同プロパティへの積層可、先頭 `!` で非破壊ミュート）：
   - `<prop> [!]<+|*|=> <lo> <hi> <source> [args...]`
   - `<prop> [!]~ <how> <to_word> <lo> <hi> <source> [args...]`（キーフレーム無しでも任意の離散値を `a → to_word` モーフ）
   - `<source>`: `wave` / `audio` / `midi` / `osc` / `lipsync` / `ref`（同レイヤー `0`・別レイヤー直接参照、循環深度 8 ガード）/ `index`（`EvalCtx.index/count`）/ `field`（`EvalCtx.x/y` 空間減衰）
   - 既定演算子 `+` は **相対加算（Base + ΣMod）** で、キーフレームや手動編集を壊さない。
4. **C FFI 境界**：`motolii_key_word` / `motolii_word_at` / `motolii_sample`（TSV `"kind\ta\tb\tu\thow"`）のみを追加し、既存 `motolii_number` / `motolii_word` と共存する。
