# Motolii へのコントリビューション

[English](CONTRIBUTING.md)

## 参加方法

- **Issue / PR：** 日本語・英語どちらも歓迎。Apache-2.0 または MIT のデュアルライセンスで受け入れます。
- **同梱作品の作者の方へ：** クレジット修正・削除は Issue でお知らせください（[`THIRD_PARTY_NOTICES.md`](../THIRD_PARTY_NOTICES.md)）。
- [行動規範](CODE_OF_CONDUCT.md) を遵守し、脆弱性は非公開で報告してください（[`.github/SECURITY.md`](SECURITY.md)）。

## セットアップと検証

ビルド手順は [`README.ja.md`](../README.ja.md#ビルドと実行)（使い方は [`docs/GUIDE.md`](../docs/GUIDE.md)）を参照し、クローン後に 1 度だけフックを有効化してください：

```bash
git config core.hooksPath .githooks
```

コードベースの全体像と起点シンボルは [`docs/ARCHITECTURE.md`](../docs/ARCHITECTURE.md)（＋`codebase-memory-mcp` や [DeepWiki](https://deepwiki.com/oshikaidesu/motolii) での動的探索）、[`app/README.md`](../app/README.md)、[`engine/README.md`](../engine/README.md) を参照してください。

PR 前の確認（全スイートは [`docs/TESTING.md`](../docs/TESTING.md)）：

```bash
./tools/gate.sh                                      # ast-grep・path_check・invariant_police・境界/複雑度ラチェット・jscpd・dart analyze
cd app && dart format --output=none --set-exit-if-changed . && ../app/tool/test.sh --main
./engine/check_syntax.sh && engine/build.sh test     # engine/ 変更時
```

## 設計原則とガイドライン

[`AGENTS.md`](../AGENTS.md) と共通の原則です：
1. **既存ランタイムでそのまま動かす** — C++ で独自再実装せず、QuickJS-ng・LuaJIT・glslang・Dawn Tint・Stylo・ThorVG・`aexlo` を使う。
2. **独自の値制限を握りつぶさない** — スライダー範囲は表示用。厳密な制限は元の仕様を根拠にする。
3. **WebView なし・情報の二重管理なし** — コードから UI を生成し元コードへ書き戻す（カード正本は `ValuesCard`）。
4. **サードパーティ境界を守る** — 外部資産は未改変＋`LICENSE`・`SOURCE.txt` 必須（ライセンス表記なしの同梱禁止）、パッチは `engine/deps/patches/<lib>/` に分離、[`THIRD_PARTY_NOTICES.md`](../THIRD_PARTY_NOTICES.md) を更新。
5. **コミットメッセージ：** 1 行目 72 文字以内、本文に理由・検証結果・参照元を記載。
6. **用語：** After Effects・Filament・Flutter・Blender の語彙＋`Shelf`・`Skin` を使用。

## 取り組みやすいタスク

| タスク | 起点 | 難易度 |
|---|---|---|
| 未実装の AviUtl2 スクリプト API（`obj.computeshader` 等） | `engine/community/aviutl/aviutl.cpp` | 中〜高 |
| Effects 棚の TSL / WebGPU エフェクト拡充 | `shelves/effects/`, `shelves/runners/dawn_webgpu_runner.mjs` | 中 |
| Linux デスクトップ対応＆DMA-BUF / Vulkan ゼロコピー共有 | `engine/stage/live.h`, `app/` | 高 |
