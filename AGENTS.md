# Motolii の開発原則

**最重要モットー：接続部分（グルー・翻訳層）やエンジンの独自実装をとにかく減らし、エンジン側で余計な責任を持たない。判断が揺れる部分はエンジンが勝手に決め打ちせず、随時ユーザが選択できるようにする。**
Motolii の本質は 3D ソフトではなくコンポジットソフトである。オブジェクトごとに独自の環境マップ・シェーダー・表現を持っても問題なく、シーン全体と統合するか個別にするかはオブジェクト別にユーザが選択できるようにする。

ネットで見つけた表現を、そのまま動画に持ち込めること。成果は使う人が表現を使えること ── コード量や機能数ではない。

1. **エンジンは最小コア。表現を最大限そのまま解放する。** エフェクト・式・シェーダー・形状は `shelves/`・外部コード・スクリプト側に置き、エンジンは動かす骨組みだけを持つ。独自の C++ 再実装より既存ランタイム（QuickJS / LuaJIT / ThorVG / Skia / glslang / Dawn Tint / Stylo）で動かす。制限が要るなら元の仕様に従う。
2. **情報を二重に持たない。** コードから UI を作り、変更は元のコードへ書き戻す。アプリに WebView を埋めない。**コードから機械的に分かる構造・一覧表・数値を Markdown に写さない**（構造探索は `codebase-memory-mcp` を使い、入口シンボルは [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) を見る）。
3. **役割を重複させず、既存の汎用口を最初から通す。** Dart は見た目に集中し、押し・重ね・選択・OS 連携は既存ライブラリやエンジンに任せる。正本はエフェクトのカード（`ValuesCard`）。**Motolii には全プロパティ／全エフェクト／3D 軸（X・Y・Z）／`Each` グループ／複数選択を横断する汎用口（`doc_number`＋`EvalCtx`・`signals`・`doc_knows`・`doc_shown_of`・`InspectorNumberField`／`ValuesCard`）がすでにある。新機能を Transform 専用・2D 専用・単体専用に決め打ちして後から汎用化せず、最初から既存の汎用口に載せる。**
4. **小さく直す・交換しやすくする。** 外部コード（`shelves/`・`engine/third_party/`）、パッチ（`engine/deps/patches/<lib>/`）、アダプタ（`engine/community/`）を分離。命名は After Effects・Filament・Flutter・Blender の言葉（番号名・3文字略語は禁止）。自前は 1 フォルダ 40 本まで。
5. **実際に動かして確かめる。** 静的解析・テストだけでなく、見える出力（実アプリ・使い捨てスナップ `./app/tool/snap.sh`・映像）で確認する。

コメント規約：**コードから読み取れない「理由」だけ**を 1〜2 行（ファイル先頭は役割 1 行）。コードの言い換え・UAT番号・他社比較・過去不具合の経緯は消す。長い契約説明は `docs/design/<領域>.md` に移し `// 詳細: docs/design/xxx.md` を 1 行。

---

## 画面操作 & UI 検証

- **デザインシステム・モーション力学の正本**：[`DESIGN.md`](DESIGN.md)（トークン・M3 Expressive Spatial/Effects 力学・コントラスト基準・AI Slop 禁止事項）。
- **UI 検証の正本**：自動検証は `./app/tool/test.sh --main`（静的 PNG ゴールデンテスト `matchesGoldenFile` は禁止・`tools/invariant_police.py` で機械拒否）。見た目の確認には使い捨てヘッドレス撮影（`./app/tool/snap.sh` → `app/build/snap/`）または実アプリの `marionette_flutter`（`marionette_mcp`: スクショ・操作・`get_logs`・`hot_reload`）／`cua-driver` を使う。
- **実アプリ操作（ドラッグ・スクラブ等）**：**Cua Driver**（`cua-driver` MCP）のみ使用。組み込み computer-use やスクリーンショット代替は使わない（macOS アクセシビリティ・画面収録付与済み）。

---

## 確かめ方・後始末

始める前に `git config core.hooksPath .githooks`。出力は `engine/out/`・`app/build/`・`docs/internal/` の外に出さない。ビルドは 1 本ずつ。手を止める前にコミットし、使い終わった worktree とブランチは消す。詳細：[docs/TESTING.md](docs/TESTING.md)。

| いつ | コマンド |
|---|---|
| 常時（Dart） | `cd app && flutter analyze` ＋ `./app/tool/test.sh`（変更関連のみ `--no-pub`） |
| 常時（C++） | `./engine/check_syntax.sh`（変更ファイル＋依存先のみ。全体は `--all`） |
| コミット前 | `./app/tool/test.sh --main` ＋ `python3 .githooks/path_check.py --all` |
| 全 Flutter テスト | `./app/tool/test.sh --all` |
| C++ ユニットテスト | `engine/build.sh test [module]` |
| ミューテーション検査 | `cd app && mutation_test -b <xml>`（現在 Quality A: `inspector_sync.dart`・`inspector_values.dart`・`field_selection.dart`） |

- **機械ガード**：`./tools/gate.sh`（`ast-grep scan` ＋ `tools/invariant_police.py --ratchet` ＋構造ラチェット）、`motolii.h` 変更時は `cd app && dart run ffigen --config ffigen.yaml`、配布対象は `packaging/bundle_manifest.json` を正本とする。ASan+UBSan は `engine/build.sh sanitize [filter]`。
- **無言揉み消し禁止の 4 不変条件（警察）**：①連続パラメータの `0 → ±ε` でライティング・描画経路をポップさせない、②キーフレーム付き `0` と静的 `0`・ライブドラッグと確定値を一致させる、③パス操作／ストローク／押し出し／ベベル／グラデで初期枠に無言クリッピングしない、④`2.5D` はコンプカメラ向き Billboard（3D 押し出し・回転・ライティング併用可）とし Edit View で向きを消さない。エンジン変更時は `./engine/build.sh test InvariantPolice` で検証する。
- **独立検証ルール**：セキュリティ境界（sandbox・FFI・Lua・QuickJS）・配布スクリプト・ライフサイクル変更時は、修正後に文脈を分けた独立ブラインド検証を 1 パス挟む。
