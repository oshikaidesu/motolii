# Vism パック・グループ配列処理・察する ACP 設計

ユーザー向け：[GUIDE_VISM_AND_INSPECTOR.md](../GUIDE_VISM_AND_INSPECTOR.md)。起点シンボル：`doc_fx_steps_with_ids`, `doc_expressions_fx`, `doc_cards_of`, `motolii_card_ui_file`, `doc_place`。

## 1. Vism パック（`vism.json`）

1 フォルダに `vism.json`・`*.ui.js`・複数ステップ（`.js` / `.wgsl` / `.fs` / `.css` 混在可）を束ねる。

```json
{ "name": "Kinetic Aura", "about": "...", "ui": "KineticAura.ui.js", "steps": ["motion.js", "aura.wgsl"] }
```

- **1 エントリ契約**：レイヤー `fx` には `id6:/.../vism.json` を 1 単位で格納（ON/OFF・並替・削除・複製が 1 操作）。`ui` 省略時は `<folder>.ui.js` / `card.ui.js` を探索。
- **透過展開**：エンジンは `doc_expressions_fx`（Expression 系）と `doc_fx_steps_with_ids` / `doc_fx_drawn`（描画系）へパック ID 付きで展開。パラメータ名は `js_<stem>_<knob>` に従い、非衝突時は短縮名も解決。
- **二面 UI**：Inspector（`ValuesCard`）には 1 枚の Vism カード＋下部 `> Parameters` 折りたたみとして集約（キーフレーム・Macro `○` 接続維持）。Code パネルでは親セル配下に `UI` と各 `steps` を縦積みサブセル（入れ子 Notebook）として展開し保存即リロード。単体エフェクト・`panels/*.js` とは完全後方互換。

## 2. グループレイヤー × 配列処理（`each(i, n, t, k, at)`）

- 親が `kind == "group"`（または子を持つ `shape == "null"`）かつ Expression を持つとき、直下子レイヤー配列 `[0..n-1]` を `doc_expressions_lay` で 1 フレーム 1 回評価し `d.place_cache` へキャッシュ。
- 各子 `i` は `doc_place` で `laid[i]` の変形・行列・不透明度を合成（子自身のキーフレーム・エフェクト・親 `copies` とも合成）。

## 3. 察する ACP

- 空画面に定型カードや裏プロンプトを露出しない。コンポーザーは状況依存 1 行プレースホルダー＋0ms ローカル検知時のみ最大 2 個の極小チップ。
- `WorkspaceController` の直近操作リングバッファ（最新 8 件）を送信コンテキストへ自動添付し、主語ゼロの短文（「ちょっと強い」等）の意図を補完。
- ガイド優先順：レイヤー／グループ固有 UI は **Inspector Vism（`.ui.js` / `vism.json`）** を第一選択、複数レイヤー横断ツールのみ `panels/*.js`。
