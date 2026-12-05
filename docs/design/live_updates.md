# リアルタイム更新と自動ビルド依存追跡

連続操作（スライダー・カラー・ステージ変形・タイムライン移動）を **ドラッグ中 SQLite 書き込み 0 回で 60fps 反映し、リリース時のみ 1 Undo コミット** する設計。
起点シンボル：`DocHeld` / `doc_hold` (`hold.h`), `DocBuildDeps` (`evaluate.h`), `doc_needs_match_for`, `LiveEdit` (`live_edit.dart`)。

## 1. メモリ Carry（`DocHeld`）

- ドラッグ中の数値（`tried`）・文字列/色（`said`）・バー移動（`bar_from_start`）・キー移動（`key_moves`）はメモリオーバーレイに保持し、`doc_number()` / `doc_word()` が SQLite より先に読む。
- `doc_let_go(d, true)` で 1 Undo コミット、`doc_let_go(d, false)` で即キャンセル復帰。
- `keyframe` 以外の連続編集（Ease カーブ、テキスト部分色等）は `LiveEdit.move`（未コミット SQLite トランザクション）→ `LiveEdit.done` で 1 Undo コミット。

## 2. 自動ビルド依存追跡（`DocBuildDeps`）

「再ビルド（`doc_match`）が必要か、軽量評価（`doc_evaluate`）だけで済むか」を手書きリストで二重管理しない。

- `build_layer()` 中に `DocBuildTrackScope` が有効になり、`doc_number` / `doc_word` の読み込みを `DocShownLayer::deps`（自レイヤー `nums`/`words`・他レイヤー `cross`）へ自動記録。
- 共通入口 `doc_needs_match_for` が 4 箇所で再利用される：ドラッグ中（`doc_carry*`）、キャンセル時（`doc_let_go`）、差分ビルド絞り込み（`deps_stale`）、SQLite コミット／Undo 後（`changeset_is_eval_only`）。
- 60fps インプレース更新できる初期値読み出し（`stroke_width`, パスオペレータ等）のみ `DocBuildTrackPause` で記録を除外（はみ出し時のみ `s.bentOverflow = true` で 1 回拡張再ビルド）。画面下を読む `blend` は `flat.mat` がライブ混合するため `deps.words.erase("blend")`。

## 3. 新プロパティ／新ドラッグ UI の追加ルール

- **新プロパティ追加**：`match_*` で読めば自動で再ビルド対象、`evaluate_*` のみなら自動で 60fps パスに乗る（手書きリスト追記不要）。`<6-hex>:prop` 形式のインスタンス接頭辞も `doc_prop_base()` が自動解決。
- **インプレース 60fps 昇格**：`canvas_change.cpp` 等に更新関数を追加し、ビルド側の初回サイズ計算だけ `DocBuildTrackPause` で囲む（書き忘れても安全側の自動再ビルドに倒れる）。
- **Flutter 側カスタムドラッグ**：`WorkspaceController.live`（`hold(layer, scrub: true)` → `update`/`updateWord` → `letGo()`）を使えばゼロ SQLite・1 Undo・Esc キャンセルが自動適用される。
