# Procedural Flow & Engine–UI Boundary Alignment

Motolii が目指す「ユーザーによる未知の拡張性（レイヤー・文字・3D を手続き的・意図的に組んで動かせる動線）」を、自由のまま散らかさずに開くための整頓契約。

## 1. 正本（Single Source of Truth）の分離

1. **状態の正本 ＝ エンジン（SQLite + 構造化スキーマ）**
   - 値・キーフレーム・Signal 配線・グループ構造はエンジンが唯一の正本を持つ。
   - Flutter（`app/`）はエンジン固有のミニ言語文字列を再パースしない方向へ寄せ、エンジンが返す構造化データとスキーマを描画・編集コマンド送信するだけに徹する。
2. **ロジックの正本 ＝ 外部コードファイル**
   - エンジン ↔ UI の境界に露出するのは **`params` スキーマ**（名前・型・範囲・初期値）のみ。
   - 数値編集・キーフレーム・Signal 接続は SQLite 側の値を更新し、コード本体の編集（ロジック改造）と混同しない。

## 2. 言語の序列（標準 2 本柱 vs 互換入力）

- **標準（新しく書く・改造する・配る）**
  - **JS（QuickJS-ng）**：意図で構造や動きを変える制御（`each`・シーングラフ操作・データ処理・Vism UI）。
  - **WGSL（Dawn WebGPU）**：ピクセル・頂点・フィードバック・大量粒子などの GPU 計算（配管はエンジンが隠蔽）。
- **互換入力（そのまま貼って資産を活かす）**
  - AviUtl2 / AE プラグイン＆式 / Shadertoy / TSL / p5.js / CSS(Stylo) / Cavalry / Lottie / PSD / GLB。
  - 既存の `shelves/` 公開ファイル名は変更せず後方互換を維持する。

## 3. 単一エレベーター（昇格ラダー）

すべてのレイヤー・数値フィールド・グループで例外フロアを作らず、同じ階段で登れるようにする：

```text
触る (Inspector / Stage / Group)
  └─▶ 繋ぐ (どの数値欄からも Signal 接続・カード内インライン編集)
        └─▶ 意図を書く (Signal / Group から JS 制御セルへ昇格)
              └─▶ 質感・操作盤を足す (WGSL + Vism)
```

## 4. 整頓の実装状況

1. **Step 1（完了）**：複合軸 `.x/.y` と `compact` の Signal 開放、通常カード Signal フッターのインライン展開編集、`Group(Each)` への非破壊 `Delay / From` 統一。
2. **Step 2（完了）**：`signals_eval.cpp` へ `ease=<spec>`（オーバーシュート非クランプ）と 1 フレ立ち上がり `pulse=<thr>` を追加し、`motolii_schema_json().signals` を唯一の正本スキーマとして UI へ同期（FFI 増分 0）。
3. **Step 3（完了）**：通常カードの Signal 展開行に `JS ↗` 昇格、`Group(Each)` に `JS Motion ↗` を追加し、Signal → JS `each()` への非破壊昇格動線を開通。
4. **Step 4（完了）**：Code タブの新規作成を `JS Motion`・`WGSL Shader`・`WGSL Mesh`（`@compute` 頂点変形）へ整理し、WGSL 1 行 `// --feedback[:N]`（永続 RGBA16F 前フレームバッファ＋因果ロールアップ＋`frameRect` 自動整合）、`Text` の非破壊 `split: contours`（外輪郭＋穴ペアリングによる部首・画数分解）、および GPU `@compute` 頂点変形の Tint リフレクション・`@binding(16)` 近傍ピンポン状態・`@auto audio/beat/grid` 供給（Cloth Wind / Water Ripple）を開通。
