# Signals, Wires & Morphing — 責任分離の正本（白紙再定義）

起点シンボル：`DocSample` / `EvalCtx` / `doc_sample` (`engine/document/evaluate/value_at.{h,cpp}`)、`core::Transition` / `core::Keyframe` (`engine/core/document.h`)、`Interp` (`engine/motion/easing_curves.h`)、`doc_key_word` (`engine/document/edit/keys_put.cpp`)。

## 3 つの明確な責任境界（混ぜない）

| 領域 | 唯一の責任 | 絶対に持たない責任 |
|---|---|---|
| **Effect Inspector（`ValuesCard`）** | 選んだ **1 つのオブジェクト／エフェクトの「いまの値」** を高密度・直感的に編集する（ボタンは普通に 1 クリックで選ぶ。押した瞬間の弾みだけ触覚的に可愛くする） | **モーフィングの責任**（ボタン途中の `0.42` 止め・ズレたピル）、底面 3px 波線の隠しドラッグ、5 タブのマクロカード |
| **Timeline** | **時間（いつ・どう動くか）とレイヤー間の関係**（バー、Last-Touched の 1 本の曲線、向き付き X-Ray 配線） | 常設の数値入力欄（第 2 のインスペクター化） |
| **Selected Wire / Transition Inspector** | **モーフィングと接続の唯一の正本**。選んだ 1 本の紐（オブジェクト間モーフ `A → B` または値駆動 `Ball → Rotation`）やキーフレーム区間の補間・Arc・Swap・レンジだけを編集する | 他レイヤーの設定フォーム、複数接続の一括マトリクス |

---

## 具体ルール

1. **Effect Inspector（`ValuesCard`）の静けさと発見性**
   - `Segmented` は通常の高密度な離散選択（押下時の隣接スクイーズ＋角丸モーフによる手触りのみ）。
   - 外部駆動中のパラメータは、**読み取り専用のライブ波インジケータ**＋**右上のクリック可能な接続ピル（入口を一本化）** のみ表示する。
   - 右上ピルをクリックすると、極薄の接続メニュー（その紐を単一 Inspector で開く `↗`・Mute・切断）が出る。
2. **モーフィングは「間（区間・重なり・紐）」が持つ**
   - 同一トラックで A と B を重ねる（Overlap）か、間に無関係レイヤーがある場合は端から端へ **向き付き矢印の紐** を引く。
   - 選んだ 1 本のモーフ紐は、**プレビュー上の図形自体を直接上下（Arc）・左右（Swap タイミング）にドラッグ**して編集できる（暗号アイコンのスライダーを増やさない）。
   - 常時 2 状態を混ぜておきたい場合は、既存エフェクトのボタンに押し込まず、明示的な `Mix / Morph` 値を持つ独立カード／グループで扱う。
3. **非言語 UI と初見発見性のバランス**
   - 図形そのもの（`○ ★ ⬡ ◇`・波形・`+ × =`・直接ドラッグできる飛行プレビュー）は言葉なしで伝える。
   - 抽象概念（`Speed / Accel / Impact`、入力単位 `u/s`・出力単位 `°`、切断 `×`）は暗号アイコンにせず、短い 1 語・単位・馴染みある記号で初見発見性を守る。
4. **エンジン表現（`signals` パイプ & C FFI）**
   - 1 行 1 段の非破壊パイプ（先頭 `!` でミュート、既定 `+` は `Base + ΣDepth` 相対加算）：
     - `<prop> [!]<+|*|=> <lo> <hi> <source> [args...]`
     - `<prop> [!]~ <how> <to_word> <lo> <hi> <source> [args...]`
   - `sin` / `random` / `elastic` / `bounce` / `steps` の周期・物理曲線は `easing_curves.h` の `ease` に帰属する。
   - C FFI 境界：`motolii_key_word` / `motolii_word_at` / `motolii_sample`（TSV `"kind\ta\tb\tu\thow"`）。
