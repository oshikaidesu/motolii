# Macros — ユニバーサル信号モジュレーション設計

起点シンボル：`doc_number` (`engine/document/evaluate/value_at.cpp`), `MacroKnob` (`app/lib/inspector/macros/macro_knob.dart`)。

## コア抽象（入力と出力の完全直交化）

`[入力ソース (0..1): Knob / Audio / MIDI / Layer / Wave] ──▶ [レンジ写像 (Min..Max, 反転可, 1:N)] ──▶ [任意の数値プロパティ]`

- 入力（`macro_sources` + `macro_1..8`）と出力（`macro_map`）を分離し、ソースを `Knob ⇄ Audio ⇄ Wave` と差し替えても下流接続・`Min..Max`・元キーフレームを一切失わない。
- 評価は `doc_number()` の 1 箇所のみに集約。個別シェーダーや Transform 評価器はマクロを意識せず自動的に対応する。Audio/MIDI は既存のキャッシュ付きリーダー（`sound_of` / `sound_wave` / `midi_of`）を再利用。

## UI 導線 & Easing `Cyclic` との境界

- **3 速度マッピング**：近距離はプラグ `○` の D&D、スクロール先は `○` クリックで単発アーム、複数 FX 跨ぎは `Map` モードで連続クリック接続。接続先フィールド下端にインライン可動域バンドを描画し、詳細数値は `Ranges` / `Vars` に畳む。
- **Easing `Cyclic` との違い**：`Cyclic` は 2 キーフレーム区間の補間、Macros `Wave` はキーフレーム不要の連続駆動＋1:N 同時出力＋ソース即時切替。

## 不変条件

- **ドキュメント単位保存**：`macro_map` の `Min`/`Max` はエンジン内部単位で保存し、UI のみ `propScale` 換算。
- **1 プロパティ 1 駆動元**：同一プロパティへの再接続は上書き（二重駆動禁止）。
- **循環参照の安全停止**：`Layer` ソース相互参照はスレッドローカル再帰深度上限で有限収束。
- **キャッシュ整合とライブ追従**：`macro_sources` 有効時はキーフレーム無しでも再生・スクラブに追従更新。パース結果は `DocValueCache` に保持し `doc_forget` / `doc_forget_keys` で必ず破棄。
