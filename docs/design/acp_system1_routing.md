# ACP / Vism 無料ローカル System 1 ルーティング設計（多言語対応）

Motolii は 20 種類以上の表現世界（ISF `.fs` / WGSL / TypeGPU `.tgpu.js` / Three.js TSL / p5.js / AE 式 / `each()` / CSS `@keyframes` / Filament 3D / Jolt 物理 / Vism パネル＆カード）と 300 本超の棚エフェクトを解放しています。

選択肢が広いほど、ACP エージェント（System 2）は「どの武器の組み合わせが最適か」で迷い、**手癖の「全部 SVG 力技」や「既存棚があるのにゼロから自前実装」**に逃げやすくなります。

このドキュメントは、**完全無料・API キー不要・オフライン・多言語（100+ 言語）**で ACP 全般と Vism パック設計を最適解へ導く **System 1（超高速判断・検索層）** の実測比較と統合設計をまとめたものです。

---

## 1. 実測ベンチマーク（Apple Silicon / 無料ローカル OSS 3 方式）

同一タスク（日本語 10 ケース / 24 判定、英語 5 ケース / 12 判定、棚 3 本同時選抜 Part B）で 3 つの商用フリーなローカル手法を比較実測しました（プローブ出力先：`engine/out/laya_probe/`）。

| 候補モデル | ライセンス | パラメータ / サイズ | 日本語 (24 判定) | 英語 (12 判定) | 棚 3 本同時選抜 (Part B) | 中央値レイテンシ |
|---|---|---|---:|---:|---|---:|
| **`intfloat/multilingual-e5-small`**（プロトタイプ埋め込み） | **MIT** | **118M**（FP32 471 MB / INT8 ~120 MB） | **22/24 (91.7%)**<br>視覚軸 **10/10 (100%)** | **12/12 (100.0%)** | **Top-3 全的中**<br>`Holospot Prism` / `Bloom` / `Swirl Particles` | **8.4〜9.4 ms** |
| `convaiinnovations/laya-multilingual`（System 1 エンコーダ） | Apache 2.0 | 322M（614 MB） | 18/24 (75.0%)<br>`ui` 軸 10/10 | — | 3 枠とも先頭候補に崩壊 | 62 ms |
| `Qwen/Qwen3-0.6B`（AnyJev 1-token ロジット） | Apache 2.0 | 600M（1.5 GB FP16） | 15/24 (62.5%) | 7/12 (58.3%) | 3 枠とも同一候補に崩壊 | 383〜410 ms |

### 追加の 5 言語ゼロショット確認（`multilingual-e5-small`・英語プロトタイプのみ）
韓国語・中国語・スペイン語・フランス語・ドイツ語の 5 言語を、**英語プロトタイプ記述のみ（翻訳辞書ゼロ）**でテストした結果、**4/5 的中・中央値 7.5 ms** でした（KO 3D / ES 棚エフェクト / FR 歌詞文字 / DE CSS が 1 発的中）。

### 実測から分かった設計上の教訓
1. **ゼロショット分類ヘッド（Laya / 小型 LLM の 1-token ロジット）は位置バイアスとラベル偏りが強い**：
   特に 1 つの要望から複数エフェクトを抜き出す場面（Vism の棚組み合わせ）では、文頭の単語や特定ラベルに全スロットが吸い寄せられます。
2. **多言語埋め込み（`multilingual-e5-small`）は「武器ルーティング」と「棚 300+ 本の Top-K 選抜」を 1 回の 9 ms 推論で同時解決できる**：
   位置バイアスが構造上ゼロで、入力クエリを 1 回ベクトル化するだけで、事前計算済みの「武器プロトタイプ行列」と「棚メタデータ行列」の両方に内積（コサイン類似度）を取れます。
3. **Motolii の既存基盤をそのまま流用できる**：
   Motolii はすでに `engine/third_party/onnxruntime`（1.31.1）と `~/Library/Caches/Motolii/models/*.onnx`（`clip_b32.onnx` / `fontclip_b32.onnx`、`engine/deps/likeness_models.py`）を持っているため、Python も Node.js も外部サーバーも増やさずに組み込めます。

---

## 2. Motolii × ACP × Vism 統合アーキテクチャ（C 案：入口ルーティング＋実機採点）

### A. Turn 0 入口のソフトルーティング（~10 ms・ACP 全般＋Vism）
ACP 送信時（または URL 取り込み時）、ユーザー入力を 1 回エンコードして以下を並列評価します：

1. **視覚エンジン軸（`visual`）**：`shelf_effects_stack` / `typegpu_or_wgsl` / `filament_3d` / `p5js_2d_sketch` / `css_layout` / `native_text` / `native_shape_svg`
2. **動き駆動軸（`motion`）**：`physics_jolt` / `audio_reactive` / `ae_expr_or_each` / `css_keyframes` / `camera_or_keyframes` / `static`
3. **UI 形式軸（`ui`）**：`vism_panel` / `vism_card` / `standard_card`
4. **棚 Top-K 候補（`shelf_top_k`）**：既存の日本語 WordNet + SQLite FTS5（`engine/library/find.h`）と埋め込み類似度を併用し、該当する既存棚エフェクト（例：`Holospot Prism.fs`, `Swirl Particles.fs`, `Bloom.fs`）を上位 5 本抽出。

**原則：ハード強制せず「確率付き Top-2 提案（Soft Routing）」として Turn 0 へ添える。**
これにより、表現の自由を狭めずに「全部 SVG 力技」「既存棚があるのにゼロから自作」を入口で抑止できます。

### B. Vism 横断パックの探索＆実機ゲート
複数言語を束ねる Vism パック（`vism.json` の `steps`）では、System 2 が候補案を作ったあと、Motolii 自身の既存機能で無料ローカル検証を回せます：
1. **WebGPU 実機描画（20〜40 ms / フレーム）**：複数時刻のフレームをレンダリング。
2. **決定論的ゲート**：静止（フレーム差分ゼロ）・画面見切れ・低コントラスト・透明度崩壊を即検出。
3. **視覚整合スコア**：既存の `clip_b32.onnx`（OpenAI CLIP ViT-B/32）で要望イメージとの整合性をローカル採点し、最適構成を採用。

---

## 3. 多言語展開と配布境界（無料・オプトイン原則）

- **翻訳メンテ不要の多言語検索**：プロトタイプ記述と棚の英語・日本語説明を `passage:` として事前ベクトル化しておけば、英語・日本語・韓国語・中国語・欧州言語のどれで話しかけても同一のベクトル空間で武器と棚が引けます。
- **本体に重みを同梱しない**：`clip_b32.onnx` と同じく `~/Library/Caches/Motolii/models/multilingual_e5_small_int8.onnx`（約 120 MB・MIT）を無料オプトイン取得とし、未導入環境でも既存の FTS5 + WordNet + ルールベースで依存ゼロのまま動作します。
- **課金・API キーによる足払いをしない**：すべてのルーティング・棚検索・実機描画・クレジットレシート（`_credits.txt`）までローカル完全無料で完結させます。

---

## 4. 実装ファイルと実機計測

| ファイル | 役割 |
|---|---|
| `engine/deps/router_model.py` | `intfloat/multilingual-e5-small`（MIT）を INT8 ONNX + Unigram 語彙 TSV として `~/Library/Caches/Motolii/models/` へ出力（PyTorch FP32 との cosine parity `0.9945`） |
| `engine/entry/motolii.h` / `engine/entry/calls_map.cpp` | `motolii_embed_texts()` — 既存の ONNX Runtime 1.31.1 + Unigram Viterbi 分割でバッチ埋め込みを返す（未配置時は `0`） |
| `app/lib/bridge/motolii_questions.dart` | `Motolii.embedTexts()` — `Isolate.run` で UI 非ブロック呼び出し |
| `app/lib/workspace/state/system1_router.dart` | `System1Router` — プロトタイプ＋棚キャッシュ・ソフトルーティング・未配置時のゼロ依存フォールバック |
| `app/lib/workspace/agent/layer_code.dart` / `agent_pane.dart` | `ownedFor(..., userPrompt: text)` で ACP 全ターン（Talk / Edit / Vism）へ `[SYSTEM-1 ROUTE]` をデフォルト自動付与 |

- **C++ FFI 実測レイテンシ（Apple Silicon / ONNX Runtime CPU 4 threads）**：クエリ 1 回 **2〜4 ms**（日本語 5 ケース＋英語 1 ケース 6/6 的中、韓国語 Top-2 的中）。
