# ACP / Vism 無料ローカル System-1 ルーティング設計

起点シンボル：`motolii_embed_texts` (`engine/entry/calls/calls_map.cpp`), `embedTexts` (`app/lib/bridge/motolii_questions.dart`), `shelf_curation.dart`, `engine/deps/router_model.py`。

## 目的と方式選定の理由

20 種超の表現世界と 300 本超の棚から ACP（System 2）が「全部 SVG 力技」「既存棚があるのに自作」へ逃げるのを、**完全無料・オフライン・API キー不要・多言語**の Turn 0 ソフトルーティングで抑止する。

- **選定モデル**：`intfloat/multilingual-e5-small`（MIT, INT8 ONNX ~120 MB）。Apple Silicon 実測（ONNX Runtime 4 threads）：**2〜4 ms/query**、日本語 91.7%・英語 100%・棚 Top-3 全的中・5 言語ゼロショット 4/5。
- **不採用の理由**：ゼロショット分類ヘッド（`laya-multilingual` 62 ms・`Qwen3-0.6B` 400 ms）は位置バイアスが強く、複数棚選抜で全スロットが先頭候補へ崩壊した。埋め込みコサイン類似度は位置バイアスゼロで「武器ルーティング」と「棚 Top-K 選抜」を 1 推論で同時解決できる。

## 統合契約

1. **Turn 0 ソフトルーティング（`[SYSTEM-1 ROUTE]`）**：`layer_code.dart` がユーザー発話を 1 回埋め込み、4 軸（`visual` / `motion` / `ui` / `shelf_top_k`）の上位候補を確率付き提案として添付。ハード強制はせず、雑談など低信頼時は固定バイアスを注入しない。
2. **配布境界（オプトイン・依存ゼロ）**：本体には重みを同梱せず、`~/Library/Caches/Motolii/models/multilingual_e5_small_int8.onnx` へオプトイン配置。未配置時は `motolii_embed_texts` が `0` を返し、既存の FTS5 + WordNet + ルールベースへ透過フォールバック。
3. **既存基盤流用**：`engine/third_party/onnxruntime`（1.31.1）を `clip_b32.onnx` / `fontclip_b32.onnx` と共用し、Python/Node/外部サーバーを増やさない。
