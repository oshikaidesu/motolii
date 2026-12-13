# Motolii ゼロコピー・引き算アーキテクチャ規約（並列ワーカー凍結契約）

全ワーカー・全コミットは `./tools/gate.sh` と `ast-grep scan`（`app/`・`engine/`）を必ず通過すること。
`tools/gate_baseline.json` の上限緩和および `engine/tool/rules/*.yml` の baseline 行追加は禁止。

## 1. 唯一の GPU テクスチャハンドル（凍結契約）
- 正本：`engine/gpu/shared_image.h`（`motolii::SharedImage`）
- すべての表現（動画 / ベクター / テキスト / 3D / シェーダー / AviUtl / AE / Vision / Worker / 書き出し前段）は `SharedImage` だけで入出力し、フレーム中の CPU リードバック（`readPixels` / `MapAsync` / `glReadPixels` / `CVPixelBufferLockBaseAddress`）を増やさない。

## 2. 上半分の契約保全（翻訳グルー禁止）
- `app/lib/`（UI）、`app/lib/bridge/`（5,085 行）、`engine/document/` のコマンド・座標系・棚・ホバー・カード仕様を別設計へ書き換えない。
- 行数ラチェット：`engine` 本番（`<= 117,328` 行）と `app/lib/bridge/`（`<= 5,085` 行）は引き算方向のみ許可。

## 3. 破壊の 2 Wave とファイル所有境界
- **Wave 1A（4 並列・非重複）**：周辺 47 ファイルから Filament 依存と CPU コピーを除去し `SharedImage` に統一
  1. `W1A-community`：`engine/community/{aviutl,after_effects_plugin,vision,worker}/`
  2. `W1A-media`：`engine/media/video_*`, `engine/preview/playback_cache.*`
  3. `W1A-canvas`：`engine/stage/canvas/`, `engine/gpu/{thorvg_on_dawn,compute_interop}.*`
  4. `W1A-fx`：`engine/stage/effects/`, `engine/stage/layer_effects/`
- **Wave 1B（中枢 Filament 完全撤去）**：`engine/stage/render/`, `engine/stage/live.*`, `engine/document/{evaluate,match,edit}/`, `engine/entry/render_thread*`, `engine/CMakeLists.txt` から Filament を完全削除（`filament_include_files: 80 -> 0`）。
- **Wave 2（動的モジュール分離・並列）**：`v2-experiment` の `engine/include/motolii_module.h` 境界を土台に、44 ライブラリ直リンクを `mod_*.dylib` へ分離（`dylib_external_links: 44 -> <= 20`）。
