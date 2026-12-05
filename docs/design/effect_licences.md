# Effect Licences and Attribution

起点シンボル：`ShelfMeta` (`app/lib/storage/shelf_meta.dart`), `writeCreditsFile` (`app/lib/workspace/state/effect_credits.dart`), `CardMetaRow` (`app/lib/inspector/card_meta_row.dart`)。

## 原則：Credit at the exit, not at the shelf

- **編集中は邪魔しない**：エフェクトカードには **by author**（作者名）のみ表示し、ライセンス警告や比較ラベルで表現の自由を遮らない。
- **出口で完全な帰属を出力する**：
  - **書き出し**：出力動画の横に `_credits.txt` を生成（`[Your Effects]` → `[motolii]` → `[Community]` をライセンス別グループ化、コミュニティ作品のみ `author`・`license`・`source` を記載）。
  - **共有 / パック**：`.motolii` や `.motoliipack` に帰属情報を同梱して受け手へ渡す。
  - **自作品登録**：`meta.yaml` に `origin: self` を記録。

## `origin` 解決ルール

| `origin` | 意味 | 自動判定（`meta.yaml` 未指定時） |
|---|---|---|
| `builtin` | Motolii 公式同梱 | `author == "motolii"` |
| `community` | 第三者作品（同梱・追加） | その他すべて／メタデータなし |
| `self` | ユーザー自作 | `meta.yaml` で明示指定 |

## 同梱物とユーザー持込の境界

- **同梱（`shelves/`）**：商用利用可能ライセンス（MIT, CC0, Unlicense 等）のみ。隣に `meta.yaml` 必須。
- **ユーザー持込（⌘V 貼付・`ae_plugins/`・Hydra 等の外部取得スクリプト）**：Motolii はバイナリや非商用/GPL/無表記作品を同梱しない。出典形式のみ記録してレシートへ出し、利用判断はユーザーに委ねる。
