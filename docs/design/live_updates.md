# リアルタイム更新と自動ビルド依存追跡

連続操作（スライダードラッグ、カラーホイール、ステージ移動・変形、タイムラインのバー／キーフレーム移動）を **ドラッグ中は SQLite に一切書き込まず 60fps で反映し、リリース時だけ 1 Undo ステップでコミットする** 仕組みと、**新しいプロパティを追加しても手書きリストの保守なしで自動的に最適なリアルタイム更新が選ばれる** 設計の記録。

---

## 1. 設計の柱

1. **ドラッグ中はメモリ保持（`DocHeld`）のみで SQLite 非書き込み**
   - 数値（`DocHeld::tried`）・文字列／色（`DocHeld::said`）・タイムラインバー移動（`bar_from_start`）・キーフレーム移動（`key_moves`）はすべてエンジン側のメモリオーバーレイに保持する。
   - `doc_number()` と `doc_word()` が SQLite キャッシュより先に `d.held` を読むため、エンジン全体が自動的にドラッグ中の値で評価される。
   - リリース時（`doc_let_go(d, true)`）に 1 つの Undo ステップとして SQLite へ一括コミットし、キャンセル時（`doc_let_go(d, false)`）はメモリを捨てるだけで即座に元へ戻る。
2. **ビルド依存の自動追跡（`DocBuildDeps`）**
   - 「どのプロパティ変更がレイヤー再ビルド（`doc_match`）を必要とし、どれが軽量評価（`doc_evaluate`）だけで済むか」を手書きリストで二重管理しない。
   - `build_layer()` 実行中に実際に読まれたプロパティを実行時に自動記録し、ドラッグ中・キャンセル時・SQLite コミット後（`undo.cpp`）のすべてがその記録を参照して自動分岐する。

---

## 2. 自動ビルド依存追跡（`DocBuildDeps`）の流れ

```
build_layer()
  └─ DocBuildTrackScope が d.build_track を有効化
       ├─ doc_number() / doc_word() の読み込みをすべて自動記録
       │    ├─ 対象レイヤー自身 → DocShownLayer::deps.nums / words
       │    └─ 他レイヤー参照   → DocShownLayer::deps.cross[otherLayer]
       └─ ライブ更新関数で後から変更できる初期値読み出しのみ
            DocBuildTrackPause で記録を一時停止
```

記録された `DocShownLayer::deps` は、次の 4 箇所で共通に使われる（判定入口は `doc_needs_match_for` 1 つ）：

| タイミング | 実装箇所 | 動き |
|---|---|---|
| ドラッグ中（数値・文字列／色） | `engine/document/edit/hold.cpp` (`doc_carry` / `doc_carry_word`) | `doc_needs_match_for` が真なら即 `doc_match`、偽なら `doc_evaluate` のみ |
| ドラッグキャンセル | `engine/document/edit/time_edit.cpp` (`doc_let_go`) | プレビュー中にビルド依存プロパティを触っていれば `doc_match`、そうでなければ `doc_evaluate` |
| 再ビルド対象レイヤーの絞り込み | `engine/document/match/match_layers.cpp` (`deps_stale`) | ビルド時に記録した値と現在値（`d.held` 込み）を比較し、変わったレイヤーだけ再ビルド |
| SQLite コミット・Undo/Redo 後 | `engine/document/undo.cpp` (`changeset_is_eval_only`) | SQLite changeset が触った全行がどのレイヤーの `deps` にも触れず構造変更でもなければ、`doc_match` を飛ばして `doc_forget_keys` + `doc_evaluate` |

- `DocBuildTrackPause` で除外されている初期値読み出し（`stroke_width` / `*:stroke_width`、パスオペレータの `round` / `bloat` / `zigzag` / `offset` 等）は、通常時は ThorVG インプレース更新（`stroke_at` / `bend_at`）またはメッシュ再カット（`cut_at`）で 60fps 動作し、テクスチャからはみ出したときだけ `s.bentOverflow = true` が 1 回だけシートを拡張再ビルドする。
- 例外として、`blend` のうち画面下を読むブレンドモード同士（`doc_blend_way`）は `flat.mat` がライブで混ぜるため、`layer_words` で `deps.words.erase("blend")` している。

---

## 3. SQLite 書き込み経路の全体像

| 系統 | 対象 UI | 経路 | SQLite 書き込み |
|---|---|---|---|
| **A. メモリ Carry ドラッグ** | Inspector 数値スライダー（`writeNumbers`）、Inspector 文字列（`writeWords`）、カラーホイール／グラデーション（`ColorCommands`）、Stage 移動・拡縮・回転・ハンドル、Timeline バー・キーフレーム、Depth | `doc_hold` → `doc_carry` / `doc_carry_word` / `doc_carry_keys` → `doc_let_go` | ドラッグ中は **0 回**。リリース時のみ 1 Undo コミット |
| **B. トランザクション内ライブ書き込み** | Ease カーブ（`easing` テーブル）、テキスト部分選択色など `keyframe` 単純プロパティ以外の連続編集 | `LiveEdit.move`（`together(1)` → `later(...)` → `show`）→ `LiveEdit.done` | 未コミットトランザクション内で更新し、リリース時に 1 Undo コミット |
| **C. 単発確定操作** | `+ Stroke`、エフェクト追加／削除、トグル、メニュー、フォント・メディア選択、テキスト確定など | `later('set' / 'say' / ...)` | 1 操作 = 1 Undo コミット（`undo.cpp` が自動で `doc_match` / `doc_evaluate` を選択） |

---

## 4. 新機能・新プロパティを追加するときのルール

### 新しいプロパティを追加するとき（基本は何もしなくてよい）
- `match_*`（レイヤービルド側）で普通に `doc_number` / `doc_word` を読むだけで自動的に `deps` に入り、ドラッグ中も確定後も即座にリアルタイム再ビルドされる。**手書きのリスト（`doc_making` や `undo.cpp` 等）へ追記する必要はない。**
- `evaluate_*`（毎フレーム評価側）だけで読むプロパティは自動的に `deps` に入らないため、リビルドゼロの 60fps 高速パスに乗る。
- プレフィックス付きインスタンスプロパティ（`<6-hex>:prop` のように `+ Stroke` や複数エフェクト／オペレータが使う形式）は `doc_prop_base()` が自動でベース名を解決するため、`doc_let_go` のキーフレーム保存（`doc_put`）もそのまま動く。

### ビルド依存プロパティを 60fps インプレース更新へ引き上げたいとき
1. `engine/stage/canvas/canvas_change.cpp` 等にインプレース更新関数（`stroke_at` / `bend_at` 型）を追加し、`evaluate_layers.cpp` から毎フレーム呼ぶ。
2. ビルド側で初回サイズ計算などのために初期値を読む箇所だけを `DocBuildTrackPause` で囲む。
3. 描画範囲がテクスチャ境界を超え得る場合は `canvas_measure_bent()` で `s.bentOverflow = true` を立てる（はみ出し時だけ 1 回シートを拡張する）。

※ `DocBuildTrackPause` を書き忘れても「反映されないバグ」にはならず、安全側（自動再ビルド）に倒れる。

### 新しい連続ドラッグ UI を Flutter 側に追加するとき
- Inspector の標準コントロール（`InspectorNumberField` / `writeNumbers` / `writeWords`）を使う場合は自動で Carry 経路に乗る。
- カスタム UI からドラッグを書く場合は `WorkspaceController.live`（`app/lib/workspace/state/live_edit.dart`）の `hold(layer, scrub: true)` → `update` / `updateWord` → `letGo()` を呼ぶだけで、ゼロ SQLite・1 Undo・Escape キャンセル・ステージオーバーレイ抑制が揃う。

---

## 5. 主な実装とテストの所在

- 依存追跡・判定：`engine/document/evaluate/evaluate.h`, `engine/document/evaluate/value_at.cpp`, `engine/document/match/match_layers.cpp`, `engine/document/undo.cpp`
- メモリ Carry：`engine/document/edit/hold.h`, `engine/document/edit/hold.cpp`, `engine/document/edit/time_edit.cpp`, `engine/entry/calls_later.cpp`
- ライブ Canvas 更新：`engine/stage/canvas/canvas_change.cpp` (`bend_at`, `trim_at`, `stroke_at`), `engine/stage/canvas/canvas_flat.cpp` (`cut_at`)
- Flutter 側ゲートウェイ：`app/lib/workspace/state/live_edit.dart`, `app/lib/workspace/state/inspector/inspector_values.dart`, `app/lib/workspace/dock/colors/color_commands.dart`
- ユニットテスト：`engine/document/edit/hold_overlay_test.cpp`（`HoldOverlay.*`）
