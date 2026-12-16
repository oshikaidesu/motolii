# Motolii の開発原則

**最重要モットー：グルー層やエンジン独自実装をとにかく減らし、判断が揺れる部分はエンジンが決め打ちせずユーザが選べるようにする。**
Motolii の本質は 3D ソフトではなくコンポジットソフトであり、ネットで見つけた表現をそのまま動画に持ち込めることが成果（コード量や機能数ではない）。オブジェクトごとの環境マップ・シェーダー・表現をシーン全体と統合するか個別にするかも、ユーザが選択できるようにする。

## 5 原則

1. **最小コア・既存ランタイム優先**：エフェクト・式・シェーダー・形状は `shelves/` や外部スクリプトに置き、エンジンは動かす骨組みだけを持つ。独自 C++ 再実装より既存ランタイム（QuickJS / LuaJIT / ThorVG / Skia / glslang / Dawn Tint / Stylo）を使う。
2. **情報を二重に持たない**：コードから UI を作り変更は元コードへ書き戻す。WebView を埋めない。**コードから機械的に分かる構造・一覧表・数値を Markdown に写さない**。
3. **既存の汎用口を最初から通す**：Dart は見た目に集中し、操作基盤は既存ライブラリとエンジンに任せる。新機能を Transform 専用・2D 専用・単体専用に決め打ちせず、既存の汎用口（`EvalCtx`・`signals`・`ValuesCard`／`InspectorNumberField` 等）に最初から載せる。
4. **小さく直し、交換しやすくする**：外部コード（`shelves/`・`engine/third_party/`）・パッチ（`engine/deps/patches/<lib>/`）・アダプタ（`engine/community/`）を分離。命名は After Effects / Filament / Flutter / Blender の語彙を使い、番号名・3 文字略語を避ける。自前コードは 1 フォルダ 40 本まで。
5. **実際に動かして確かめる**：静的解析・テストだけでなく、見える出力（使い捨てスナップ・実アプリ・映像）で確認する。

> **コメント規約**：コードから読めない「理由」だけ 1〜2 行（ファイル先頭は役割 1 行）。言い換え・UAT 番号・他社比較・過去不具合の経緯は書かない。長い契約は `docs/design/<領域>.md` へ移し `// 詳細: docs/design/xxx.md` を 1 行だけ置く。

## 入口マップ（正本）

- **構造探索**：`codebase-memory-mcp` ＋ [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md)
- **UI・デザイン・UX**：[`DESIGN.md`](DESIGN.md)（トークン・力学・AI Slop 禁止） / [`UX.md`](UX.md)
- **テスト・検証コマンド一覧**：[`docs/TESTING.md`](docs/TESTING.md)
- **配布対象**：[`packaging/bundle_manifest.json`](packaging/bundle_manifest.json)

## UI・実アプリ検証

- **自動テスト**：`./app/tool/test.sh --main`。**静的 PNG ゴールデンテスト（`matchesGoldenFile`）は禁止**（`tools/invariant_police.py` で機械拒否）。
- **使い捨て見た目確認**：`./app/tool/snap.sh [filter]`（`app/build/snap/` に Retina PNG を出力・Git にはコミットしない）。
- **実アプリ確認**：ウィジェット操作・スクショ・ログ・`hot_reload` は `marionette_flutter`（`marionette_mcp`）、OS ネイティブ操作（ドラッグ・スクラブ・ファイルダイアログ等）は **`cua-driver` MCP のみ**を使う（組み込み computer-use や別スクショ手段は使わない）。

## 必須ゲート・不変条件・後始末

- **最小検証**：Dart は `cd app && flutter analyze` ＋ `./app/tool/test.sh`、C++ は `./engine/check_syntax.sh`。コミット前は `./tools/gate.sh` ＋ `./app/tool/test.sh --main`（エンジン変更時は `engine/build.sh test InvariantPolice`、`motolii.h` 変更時は `cd app && dart run ffigen --config ffigen.yaml`）。全一覧は [`docs/TESTING.md`](docs/TESTING.md)。
- **無言揉み消し禁止の 4 不変条件（警察）**：
  1. 連続パラメータの `0 → ±ε` でライティング・描画経路をポップさせない
  2. キーフレーム付き `0` と静的 `0`・ライブドラッグと確定値を一致させる
  3. パス操作／ストローク／押し出し／ベベル／グラデで初期枠に無言クリッピングしない
  4. `2.5D` はコンプカメラ向き Billboard（3D 押し出し・回転・ライティング併用可）とし Edit View で向きを消さない
- **独立ブラインド検証**：セキュリティ境界（sandbox・FFI・Lua・QuickJS）・配布スクリプト・ライフサイクル変更時は、修正後に文脈を分けた独立検証を 1 パス挟む。
- **運用・後始末**：開始前に `git config core.hooksPath .githooks`。生成物は `engine/out/`・`app/build/` の外に出さない。ビルドは 1 本ずつ。手を止める前にコミットし、使い終わった worktree とブランチを消す。
