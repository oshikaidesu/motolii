# `.vism/` バンドル & インスペクター活用ガイド

Motolii の棚（`shelves/` および `~/Library/Application Support/Motolii/`）で、**「1 ファイル」「カテゴリフォルダ」「`.vism/` バンドル」** を使い分け、Inspector と Code タブを往復する手順。

## 1. 配置ルール（拡張子の有無で明確分離）

| 種類 | 名前 | 役割 |
|---|---|---|
| **単体ファイル** | 通常の `.js` / `.fs` / `.wgsl` 等 | フォルダ不要。置くだけで即動作。解説は同フォルダ `meta.yaml` の `guide: \|` に書ける |
| **カテゴリフォルダ** | 拡張子なし（例：`blur/`, `array/`） | 分類用フォルダ。どこでも自由にネスト可 |
| **`.vism/` バンドル** | `.vism` 付きフォルダ（例：`Field.vism/`） | コード本体・カスタム UI・解説・サンプルを 1 箱に集約 |

```text
shelves/expressions/
  bounce_in.js
  array/
    Field.vism/
      main.js        # 本体（.js / .fs / .wgsl / .css）
      ui.js          # カスタムカード UI（任意）
      README.md      # Inspector の ? で開くガイド（任意、README.<lang>.md 優先）
      preview.png    # シェルフ用サムネ（任意）
      example.json   # Try Example 用最小レシピ（任意）
      vism.json      # 複数ステップ連結や名前上書き時のみ（任意）
```

- **自動解決**：`vism.json` 無しでもフォルダ名（`.vism` 除去）が表示名、`main.*` が本体、`ui.js` や `*.ui.js` がカスタム UI として自動認識される。従来の単体 sidecar や AviUtl2 パッケージ内 `README.md` も互換維持。
- **ガイド翻訳**：`Settings → Workspace → Language` と言語が異なる場合、ガイド内の **`Translate`**（オフライン Bergamot エンジン、コードブロック・パラメータ名保護）で翻訳可能。

## 2. インスペクター補助機能（無変化で迷わせない）

1. **前提ヒント＋1 クリック修復**：正常時は非表示。配列式なのに単体要素（`[Set copies: 8]` / `[Split letters]`）、必須レイヤー未選択、ゲート型パラメータが OFF（1 クリック有効化）、スライダー 0 個（`[Open Code]`）の時だけカード上部に 1 行ガイドを表示。
2. **入出力サマリー**：コードの関数シグネチャと戻り値から自動抽出（例：`8 copies → x, y, rotate, size`）。
3. **見出し操作**：カード見出しのミニ PV サムネでホバー確認、**`?`** でスライダー直上にガイド展開（`Open in Code ↗` / `Try Example →`）、**`</>`** で Code タブの該当セルへ直行。

## 3. `example.json` 最小書式

```json
{ "label": "8 copies + Radial Field", "copies": 8, "split": "letters", "values": { "field_radius": 0.85 } }
```

- `copies`（単体時のみ適用）・`split`（`"letters"` / `"words"` / `"lines"`、未分割テキスト時のみ）・`values`（短縮名・フル名どちらも可）。

関連：[shelves/README.ja.md](../shelves/README.ja.md) · [docs/design/vism_pack.md](design/vism_pack.md)
