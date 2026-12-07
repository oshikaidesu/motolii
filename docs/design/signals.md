# Signals, Detents & Wires — 単一ルール統一設計

起点シンボル：`DocSample` / `EvalCtx` / `doc_sample` (`engine/document/evaluate/value_at.{h,cpp}`)、`core::Transition` / `core::Keyframe` (`engine/core/document.h`)、`Interp` (`engine/motion/easing_curves.h`)、`doc_key_word` (`engine/document/edit/keys_put.cpp`)。

## 核となる 1 つのルール

> **「押せば点、引けば線（紐）。」**
> すべてのボタンは連続レール上の **Detent（くぼみ）** であり、すべての接続・変調（**Wire / Driver**）はポップアップ・マクロカードではなく、コントロールの **皮膚（On-Skin）** と **選択できる 1 本の紐** として扱う。

1. **全パラメータの連続値化と高密度ボタンの両立**
   - 数値だけでなく `bool` / `enum` / `shape` / `blend` / `mode` もすべて連続値（`DocSample(a, b, u, how)`）で評価する。
   - **押す（クリック）**＝整数 Detent（`0, 1, 2, ...`）へ 1 発スナップ（高密度ボタン UI を維持）。
   - **引く（横ドラッグ／連続駆動）**＝Detent の**間**（例 `0.42`）を連続スライドし、パス変形・クロスフェードで現在地をそのまま可視化する。
   - 静止画は `a == b, u == 0` の単一評価に縮退する（ゼロコスト）。
   - `sin` / `random` / `elastic` / `bounce` / `steps` の周期・物理曲線は `easing_curves.h` の `ease` として線自体に備わる。

2. **Inspector と Timeline の 1 対 1 役割分離（重複ゼロ）**
   - **Inspector（単一選択の正本）**：いま選んだ **1 個**（1 レイヤー、1 重なり、または 1 本の紐）の現在時刻 $t$ の値・ボタン・皮膚レールだけを表示する。5 タブのマクロカード型ポップオーバーは置かない。
   - **Timeline（時間と関係の正本）**：**常設の数値欄を持たない**。バー、Last-Touched の 1 本の曲線（芯＝`Base`、上下の波帯＝外部接続の**変化量 `Depth`**）、およびレイヤー間の X-Ray 紐だけを表示する。

3. **オブジェクト間の空間モーフィング（同じ 1 ルール）**
   - 同一トラック上で A と B のバーを重ねる（Overlap）＝自動のモーフ紐（`u = 0 → 1`）。
   - 間に無関係なレイヤーがある場合は、A の端から離れた行の B の端へ **紐を引く**（重なり区間または隙間を空間飛行）。
   - 空間の飛行（Bounding Box + `Arc` + 最速点スワップ）と中身の混ぜ方（`Path Morph` / `Hero` / `shelves/` シェーダー）を分離し、紐をクリックして単一 Inspector で選択する。

4. **接続の迷子防止（3 層 X-Ray・普段は 0px）**
   - **ホバー（0 クリック）**：ソース ⇄ ターゲットが同時にハイライト＋一時的な接続線。
   - **結び目 1 クリック**：双方向の発着リンク（ジャンプ・Mute・切断・紐の選択のみ。編集フォーム無し）。
   - **Timeline X-Ray（オンデマンド）**：タイムラインのガターに全接続カーブを一時透視し、紐を直接クリック選択できる。

5. **エンジン表現（`signals` パイプ & C FFI）**
   - 1 行 1 段の非破壊パイプ（先頭 `!` でミュート、既定 `+` は `Base + ΣDepth` 相対加算）：
     - `<prop> [!]<+|*|=> <lo> <hi> <source> [args...]`
     - `<prop> [!]~ <how> <to_word> <lo> <hi> <source> [args...]`
   - C FFI 境界：`motolii_key_word` / `motolii_word_at` / `motolii_sample`（TSV `"kind\ta\tb\tu\thow"`）。
