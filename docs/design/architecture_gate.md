# Motolii アーキテクチャ・ゲート規約

全コミットは `./tools/gate.sh`（`ast-grep scan`・`path_check.py`・`invariant_police.py`・`arch_stats.py`・`jscpd`・`dart analyze`）を通過すること。
`tools/gate_baseline.json` の上限緩和および `engine/tools/rules/*.yml` の baseline 緩和は禁止（引き下げ方向のみ許可）。

## 1. 唯一の GPU テクスチャハンドル（凍結契約）
- 正本：`engine/gpu/shared_image.h`（`motolii::SharedImage`）
- すべての表現（動画 / ベクター / テキスト / 3D / シェーダー / AviUtl / AE / Vision / Worker / 書き出し前段）は `SharedImage` だけで入出力し、フレーム中の CPU リードバック（`readPixels` / `MapAsync` / `glReadPixels` / `CVPixelBufferLockBaseAddress`）を増やさない。
- Filament include は 3D PBR/glTF サブシステムに封じ込め（`filament_include_files` ラチェット）、外部 dylib リンク数（`dylib_external_links`）と FFI 関数数（`ffi_exported_functions`）を増やさない。

## 2. レイヤー境界と依存方向（ラチェット契約）
- **App (`app/lib/`)**：
  - `widgets/` → `workspace/` への逆流は **0 件** を恒久維持（`widgets_to_workspace_imports: 0`）。
  - `bridge/` → `storage/io/` 以外の `storage/*`（project/shelf 等）への依存は **0 件** を恒久維持（`bridge_to_high_storage_imports: 0`）。
  - `app/` はプロジェクト正本状態を持たず、すべての読み書きは `engine/entry/motolii.h` を通す。
- **Engine (`engine/`)**：
  - `stage -> community` の直接 include（`stage_to_community_includes`）および `document -> stage` の直接 include（`document_to_stage_includes`）は、リファクタリングに合わせて段階的に引き下げるラチェットで監視する。
  - 1 フォルダ 40 本ルール（`.githooks/path_check.py`）と差分関数複雑度ラチェット（`max_touched_fn_ccn: 40`, `max_touched_fn_nloc: 250`）により、巨大化・詰め込みを防ぐ。
