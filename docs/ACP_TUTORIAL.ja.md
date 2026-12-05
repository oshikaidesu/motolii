# Motolii ACP エージェント活用チュートリアル

右パネル（**Agent** タブ）から ACP（Agent Client Protocol）経由で Claude Code・Codex・Gemini CLI 等を呼び出し、**シーン全体と Stage プレビューを見ながら、親子リグ・キーフレーム・式・シェーダーまで 1 アンドゥ（`Cmd+Z`）で編集**できる。

## 1. 自動連携の仕組み

メッセージ送信時、Motolii はリクエスト専用フォルダへ以下を自動添付する（レイヤー未選択でも動作）：
- **シーン状態 JSON**：解像度・FPS・長さ・`bpm`・マーカー・全レイヤー構造（`parent` / `transform` / `anchor` / `fx` 等）
- **Stage プレビュー画像**：現在のレンダリング結果（Vision 対応モデルが位置・見た目を直接確認）
- **選択レイヤー情報**：Inspector 全カード値とレイヤー専用コードコピー（棚の原本は不変）＋直近操作ログ

エージェントが操作指示 JSON（`ops` 配列）を書き出すと、Motolii が全操作を **1 Undo** で適用しプレビューを更新する。

## 2. 代表ワークフロー

### PSD キャラの Live2D 風オートリグ
1. パーツ分け `.psd` / `.psb` をウィンドウへ D&D（名前・座標・クリッピングマスクを保った親グループに展開）。
2. 必要なら対象グループで **`Shift+S`**（またはダブルクリック）して **Group Focus**（画面中央・正立・100% 表示）へ入り、プレビュー認識精度を上げる（終了は再度 `Shift+S`）。
3. Agent タブで依頼例：
   - *「パーツの見た目をずらさずに `pivot` で関節を設定し、体→頭→目・髪を `parent` 接続、前髪に `layer("頭").at(stage.time - 0.12)` 相当の遅延揺れを付けて 1 アンドゥ適用して」*
4. 再生確認し、やり直しは **`Cmd+Z` 1 回**、微調整はそのまま追加指示。

### テキスト演出（Texflow / GG 分解）& 既存 FX 改造
- テキストに `Texflow` を掛け、`Split Letters`（文字分解）や `GG Strokes`（輪郭分解）した状態で「ビートに合わせて順次登場させて」「このレイヤーの式を低音反応に改造して」と依頼可能。

### X / GitHub / Shader URL の自動取り込み
- **X・GitHub / Gist・Shadertoy・CodePen・Pinterest の URL** を Agent タブへ貼るだけで、投稿・画像・関連リポジトリのシェーダー（`.wgsl` / `.fs` / TypeGPU 等）を回収し、最適な形式へ取り込む。書き出し時にはクレジットファイル（`<出力名>_credits.txt`）に帰属を自動出力（[design/effect_licences.md](design/effect_licences.md)）。

## 3. 主要 `PanelOp`（全型定義は [`shelves/motolii-ui.d.ts`](../shelves/motolii-ui.d.ts)）

`add`（レイヤー追加・直後は `layer: -1` 参照可）・`psd`・`pivot`（見た目 0px 維持の関節移動）・`set`（数値）・`say`（文字列）・`key`（キーフレーム＋イージング）・`fx`（式/シェーダー適用）・`explode`（`letters` / `strokes` 分解）・`outline`・`remove`・`select`・`time`。

> 無料オフラインの多言語 System-1 ルーティング（`multilingual-e5-small`）の設計・ベンチマークは [`docs/design/acp_system1_routing.md`](design/acp_system1_routing.md) を参照。
