# タブ・パネル一覧

[English](TABS.md)

Motolii の全タブ・パネルのビジュアルガイド。タブはドラッグで自由に配置変更でき、すべての棚は検索欄・フィルターチップ・ホバー再生タイルを共通で備える。

![Motolii ウィンドウ全体：左に棚、中央に Stage、下に Timeline、右に Inspector](pictures/tabs/window.jpg)

| エリア | タブ |
|---|---|
| 左（棚） | [Media](#media) · [Effects](#effects) · [Fonts](#fonts) · [Colors](#colors) · [Create](#create) · [Looks](#looks) |
| 中央 | [Stage](#stage) · [Camera View](#camera-view) |
| 下 | [Timeline](#timeline) · [Code](#code) · [Ease](#ease) |
| 右 | [Inspector](#inspector) · [Agent](#agent) · [Depth](#depth) · [Tool Panel](#tool-panel) ([Blend](#blend), [Align](#align)) |
| 枠・共通 | [Top bar](#top-bar) · [Workspaces](#workspaces) · [Home](#home) |

---

## 棚（Shelves）

### Media
<img src="pictures/tabs/media.jpg" width="240" align="right">

プロジェクトとローカルのファイルブラウザ。フォルダツリー・グリッド/リスト切替・種別フィルター・**配置 / 置換 / シェイプ塗り**に対応。XDTS タイムシート（CLIP STUDIO PAINT / OpenToonz）のセル展開も対応。
<br clear="right">

### Effects
<img src="pictures/tabs/effects.jpg" width="240" align="right">

1,300 以上の同梱エフェクトに加え、ユーザー配置の `.fs`/`.wgsl`/AviUtl2 スクリプトやネイティブ AE プラグイン（`ae_plugins/`、再起動不要）を一覧表示。
- **ホバー仮適用＆スクラブ**：タイルにカーソルを乗せると Stage 上に即仮適用され、タイル上の横移動で主要パラメータをライブスクラブできる。
- **整理とタグ**：All / Recent / Favorites / In This Video / Mine / パック / 共有可能デッキ、要件バッジ、自動視覚・機能タグ（`#blur`, `#glitch`, `#warp`, `#color`, `#edge`, `#motion`, `#time`, `#sound`, `#ae`, `#gpu`, カスタムタグ）。
- **Visual Map**：Grid → **Map** で視覚的類似度（CLIP / 色特徴の t-SNE 配置）から直感的に探索。
<br clear="right">

<p>
<img src="pictures/tabs/effects_wide.jpg" width="49%">
<img src="pictures/tabs/effects_map.jpg" width="49%">
</p>

### Fonts
<img src="pictures/tabs/fonts.jpg" width="240" align="right">

実書体プレビュー付きフォント棚。**Title / Body** ロール、書記体系・スタイルフィルター、非ラテンバッジ、Grid / List / **Map**（FontCLIP 類似マップ）表示に対応。
<br clear="right">

<p>
<img src="pictures/tabs/fonts_wide.jpg" width="49%">
<img src="pictures/tabs/fonts_map.jpg" width="49%">
</p>

### Colors
<img src="pictures/tabs/colors.jpg" width="240" align="right">

色相環、Hex 入力、macOS ネイティブスポイト（**Sample**）、画像からの配色抽出（**Photo**）、Grid / **Bento** パレット、単色 / グラデーション / なし切替（テキスト選択範囲のみ適用可）。
<br clear="right">

### Create
<img src="pictures/tabs/create.jpg" width="240" align="right">

各種レイヤー（Text / Camera / Adjustment / Shape / 3D Solid / Light / タイムライン制御対応 **Environment** HDR 環境）、PBR マテリアル、レシピ、式（複数レイヤー選択時は **Relation**）、貼り付けコードのスニペット棚。
<br clear="right">

### Looks
<img src="pictures/tabs/looks.jpg" width="240" align="right">

レイヤーのエフェクトと値一式を保存・再利用するプリセット棚（同梱 Gold / Brass / Neon Edges 等＋ユーザー保存）。
<br clear="right">

---

## 中央

### Stage
![Stage](pictures/tabs/stage.jpg)

直接操作ビューポート。ツール（`V` 選択 / `M` 移動 / `R` 矩形 / `E` 楕円 / `P` ペン / `T` テキスト / `B` 筆圧＆手ブレ補正 `Smooth` ブラシ / `C` カメラ）、セーフエリア、グリッド、**Alpha** 透過確認、**Snapshot** 比較、ガイド、モーションパス、ミニマップ、3D Boxcam ギズモを搭載。

### Camera View
![Camera View](pictures/tabs/camera_view.jpg)

ギズモや選択枠を除いた本番カメラ視点のクリーンプレビュー。

---

## 下

### Timeline
![Timeline](pictures/tabs/timeline.jpg)

レイヤーバー（移動・トリム・スリップ編集・非表示・ソロ・ロック）、キーフレーム、イージング曲線、動画フィルムストリップ、音声波形、タップテンポ **BPM** ビートグリッド、マーカー、キャッシュバーを搭載。

### Code
![Code](pictures/tabs/code.jpg)

Inspector カードと即時同期するノートブック型コードエディタ（`.vism/` バンドルは縦積みサブセルで展開）。AE 式の評価値・エラー表示、補完＋エンジン照会型 **Functions** サイドバー、**+ New expression**、**Add to shelf** に対応。

### Ease
<img src="pictures/tabs/ease.jpg" width="320" align="right">

3 次ベジェカーブ編集パネル。同一区間への **スタック適用**、ホバー再生プリセット、`ease/` の 1 行数式ファイルに対応。
<br clear="right">

---

## 右

### Inspector
<img src="pictures/tabs/inspector.jpg" width="280" align="right">

選択レイヤーの全プロパティを動的カードで表示（27 点アンカー付き `Transform`・範囲スタイル `Text`・`Fill`・`Blending`・`Paths`・`Media`・`Camera`・`Light`・`Material`・エフェクト・`Macros` 等）。
- **多列ブロック＆重要度ハイライト**：幅に応じて自動多列化するスクラブ可能ブロック。視覚的影響の大きい操作子を和色ハイライトで強調。
- **迷わない見出し**：18×18 ミニ PV サムネへのホバーで効きを即思い出し、前提・ゲート未開放時は 1 クリック有効化ヒントを表示。`?` でインラインガイド、`</>` で Code タブへ直行。
<br clear="right">

<p>
<img src="pictures/tabs/inspector_weights.jpg" width="32%">
<img src="pictures/tabs/inspector_wide.jpg" width="66%">
</p>

### Agent
<img src="pictures/tabs/agent.jpg" width="280" align="right">

ACP 対応 AI エージェントパネル（Claude Agent / Codex / Gemini CLI / Cursor 等）。シーン状態・Stage 画像・選択レイヤーのコードコピーを自動共有し、複数レイヤー編集を 1 Undo で適用。詳細：[ACP チュートリアル](ACP_TUTORIAL.ja.md)。
<br clear="right">

### Depth
<img src="pictures/tabs/depth.jpg" width="280" align="right">

ワールド固定 XZ レーダー。レイヤースラブ・カメラ視界コーン・DOF 帯・Z 注目リングを表示し、クリックでピント合わせ・ハンドルドラッグで DOF/画角調整。詳細：[カメラガイド](CAMERA.ja.md)。
<br clear="right">

### Tool Panel
<img src="pictures/tabs/tool_panel.jpg" width="280" align="right">

組み込みツール（**Blend** / **Align**）と **Vism カスタムパネル** のランチャー（`+ New Vism` / `Import` / `Folder`、詳細：[カスタムカード仕様](CUSTOM_CARDS.ja.md)）。
<br clear="right">

#### Blend
<img src="pictures/tabs/blend.jpg" width="280" align="right">

レイヤースタックのブレンドモードを重ね円で一覧・切替。
<br clear="right">

#### Align
<img src="pictures/tabs/align.jpg" width="280" align="right">

選択レイヤーを可視バウンディング基準でキャンバス端・中央へ整列。
<br clear="right">

---

## 枠・共通（Chrome）

### Top bar
![Top bar](pictures/tabs/top_bar.jpg)

ホーム復帰、操作名付き Undo/Redo、コンポサイズ＆FSR プレビュー設定、**Standard / Code** 切替、ズーム、ダーク/ライト切替、CPU/GPU 負荷メーター、最終保存時刻、**Render** 書き出し（MP4 / ProRes 4444・HEVC `.mov` / GIF / PNG・JPEG 連番）。

### Workspaces
**Standard** と **Code** の 2 プリセット（[`shelves/workspaces/code.layout`](../shelves/workspaces/code.layout)）をトップバーから切替、配置変更は個別記憶。

![Code ワークスペース：左に Agent、中央に Code、右に Stage、下に Timeline](pictures/tabs/code_workspace.jpg)

### Home
![Home](pictures/tabs/home.jpg)

**Continue editing** カード、同梱 **SAMPLES**、検索・並替・一括書き出し対応プロジェクト一覧、**New Project**、保存先フォルダ切替（既定 `~/Movies/Motolii`）。
