# Motolii ユーザーマニュアル：コード・`.vism/` バンドル・インスペクターの使い方

Motolii は **「インスペクター（触って詰める）」** と **「Code タブ（書いて拡張する）」** をシームレスに行き来するためのモーショングラフィックス環境です。
このガイドでは、エフェクトやエクスプレッションの**配置ルール**と、**迷わず使いこなすためのインスペクター機能**をまとめています。

---

## 1. ファイルの置き方：基本は「1 ファイル」、育ったら「`.vism/` バンドル」

Motolii の棚（`shelves/` およびユーザーフォルダ `~/Library/Application Support/Motolii/`）では、**「カテゴリ分けのフォルダ」と「1 アイテムの箱」を拡張子の有無で明確に区別**します。

| 種類 | フォルダ / ファイル名 | 役割 |
|---|---|---|
| **単純な 1 ファイル** | `bounce_in.js`, `Blur.fs` など | フォルダ不要。ネットで見つけたコードを 1 ファイル置くだけで即動く。解説は同フォルダの `meta.yaml` に `guide: \|` で書ける |
| **カテゴリフォルダ** | `blur/`, `array/`, `text/`（**拡張子なし**） | 100% 分類用フォルダ。`effects/`・`expressions/`・`relations/`・`create/` のどこでも自由にサブフォルダを切れる |
| **バンドル（複合アイテム）** | `Field.vism/`（**`.vism` 拡張子つきフォルダ**） | 1 アイテムの箱。コード本体・カスタム UI・解説・サンプルをすべて 1 箇所に閉じ込める |

```text
shelves/expressions/
  bounce_in.js            ← 単純な式は 1 ファイルのまま（フォルダも JSON も不要）
  array/                  ← 拡張子なし ＝ 普通のカテゴリフォルダ
    Field.vism/           ← 拡張子あり ＝ 1 アイテムのバンドル（中へ散らからない）
      main.js             # コード本体（.js / .fs / .wgsl / .css）
      ui.js               # カスタムカード UI（任意）
      README.md           # インスペクターの ? から開くガイド（任意）
      preview.png         # シェルフのサムネイル（任意）
      example.json        # 動く最小例 / Try Example 用レシピ（任意）
      vism.json           # 複数ステップ連結や名前上書きをしたい時だけ（任意）
```

### `.vism/` バンドルの自動解決ルール

`vism.json` を書かなくても、フォルダの中に標準名で置くだけで動きます：

- **表示名**: フォルダ名から `.vism` を除いた名前（例: `Field.vism/` → `Field`）。`vism.json` に `"name"` がある場合はそちらを優先。
- **コード本体**: `vism.json` の `"steps"` があればその順で実行。無ければ `main.js` / `main.fs` / `main.wgsl` / `main.css`（または `<名前>.js` 等）を自動検出。
- **カスタム UI**: `vism.json` の `"ui"`、無ければ `ui.js` / `card.ui.js` / `<名前>.ui.js` を自動検出。
- **ドキュメント**: 優先順は `Foo.vism/README.md`（手書き翻訳 `README.<lang>.md` を優先）＞ 同フォルダ `meta.yaml` の `guide: |` ＞ コード先頭 1 行コメント。アプリ内設定（`Settings → Workspace → Language`）の言語と異なる場合はガイド内の **`Translate`**（自動翻訳 ON 時は自動）でオフライン翻訳されます（`./engine/deps/bergamot.sh` でビルドするクロスプラットフォーム Bergamot エンジン＋Mozilla 公式モデル自動取得、コードブロック・`` `パラメータ名` `` は自動保護＆ローカルキャッシュ）。
- **動く最小例**: `example.json` があればガイド内に **`Try Example`** ボタンが出現し、ワンクリックで効いている状態を再現できます。

> **既存の単体 sidecar や外部リポジトリとの互換**
> - 従来の `Foo.js` + `Foo.ui.js` や `vism.json` 入りフォルダはそのまま動きます。
> - `shelves/aviutl_scripts/<作者__プラグイン名>/` のような外部パッケージに入っている `README.md` も、そのままインスペクターの **`?`** で読めます。

---

## 2. インスペクターの見方：黙って「無変化」にしない仕組み

エフェクトや配列操作をかけた直後に「何も起きない・意味が分からない」を防ぐため、カードには 3 つの補助機能があります。

### ① 前提ヒント ＋ ワンクリック修復（必要な時だけ 1 行表示）
カードが正常に効いている時は何も出ません。**効かない条件に引っかかった時だけ**、カード上部に 1 行ヒントと修復ボタンが出ます：

- **配列系エクスプレッション（`function each`）なのに要素が 1 個だけ**
  → `1 item only — needs multiple copies or children` と **`[Set copies: 8]`**（テキストなら **`[Split letters]`** も）ボタンを表示。押すだけで即座に配列が展開されて効きが見えます。
- **必須の参照レイヤー（`Leader` / `Path Layer` / `End Image` 等）が未選択**
  → `Select a <名前> layer below to activate` と誘導。
- **スライダー宣言が 0 個のコードカード**
  → `No sliders declared — open Code or add // --track@` ＋ **`[Open Code]`** ボタンを表示。

### ② 入出力サマリー（コードから自動抽出）
コードの関数シグネチャや戻り値キーから、そのカードが**何を読んで何を動かしているか**を 1 行で表示します（別ファイルの二重管理なし）。
- 例: `8 copies → x, y, rotate, size` / `audio → scale_y` / `Leader → x, y`

### ③ カード見出しの `?`（ガイド）と `</>`（Code へ直行）
- **`?` ボタン**: まずインスペクターのカード内（スライダー直上）にガイドをコンパクト表示します。長い `README.md` を広く読んだり編集したいときは、右上の **`Open in Code ↗`** で Code タブの `Guide` サブセルを展開・推移できます。`example.json` が同梱されていれば **`Try Example →`** で最小動作例をすぐ試せます。
- **`</>` ボタン**: クリック一発で Code タブの該当セル（`.vism/` なら処理ステップを展開・他ファイルも縦一覧表示、ヘッダー 1 行のボタンで各ファイルへ展開＆推移）へジャンプします。

---

## 3. Code ↔ インスペクターの往復ワークフロー

1. **まずは 1 ファイルで書き始める**
   - シェルフからかけるか、Code タブの `+` で新規式を追加。
2. **動かしたい数値だけヘッダに昇格する**
   - コード先頭に 1 行足すだけで、インスペクターにスライダーが生えます（保存即反映）：
     ```js
     // --track@radius:Size,0,4,0.65,0.01
     // --picture@leader:Leader
     ```
   - 詳しいディレクティブ一覧は [shelves/README.ja.md](../shelves/README.ja.md) を参照してください。
3. **使い回したくなったら `.vism/` に包む**
   - UI（`ui.js`）・解説（`README.md`）・サンプル（`example.json`）・複数ステップ（`vism.json`）を `名前.vism/` フォルダ 1 個にまとめれば、配布・削除・移動がフォルダ 1 つで完結します。

---

## 4. `example.json`（動く最小例）の書き方

バンドル内に `example.json` を置くと、インスペクターの `?` ガイドから **`Try Example`** でワンクリック適用できます（対象レイヤーのコピー数やテキスト分割、初期パラメータを「効きが一目で分かる状態」へ整えます）。

```json
{
  "label": "8 copies + Radial Field",
  "copies": 8,
  "split": "letters",
  "values": {
    "field_radius": 0.85,
    "field_size": 0.8,
    "field_push": 0.35
  }
}
```

- `copies`（任意・整数）: レイヤーが単体（`copies <= 1`）かつ未分割・グループ子無しの場合に複製数を設定。
- `split`（任意・`"letters"` / `"words"` / `"lines"`）: 選択レイヤーがテキストで未分割の場合に分割を適用。
- `values`（任意・オブジェクト）: このカードのパラメータへ設定する値（短縮名 `field_radius` でもフル名 `js_field_radius` でも可）。

---

## 関連ドキュメント

- [shelves/README.ja.md](../shelves/README.ja.md) — 全ファイル種別の配置先と `each` / `relate` / `force` / ヘッダディレクティブ仕様
- [docs/design/vism_pack.md](design/vism_pack.md) — エンジン内部の Vism パック展開契約とグループ配列処理
