# Stage（ビューポート・作業カメラ・Skia ギズモ）設計契約

関連：[camera_target_mode.md](camera_target_mode.md)。起点シンボル：`desk_marks` (`engine/stage/live.cpp`), `sync_desk_marks` (`engine/entry/render_thread.cpp`), `desk_lay` (`engine/stage/render/render_stage.cpp`), `StageView` (`app/lib/workspace/stage/stage_view.dart`)。

## 1. 正本モデル（Blender 型カメラ分離 × Figma/Google スライド型キャンバス）

1. **作業ビューと撮影画角の分離**
   - **Stage（作業台）** はコンポジション枠（書き出し画角）の外側（ペーストボード）を含めて自由にパン・ズームできる作業空間。超横長（絵巻等）の全レイヤー範囲＋余裕マージンまで到達でき、1% までズームアウト・`Fit All` で全体を一望できる。
   - **ステージ全体 FX（`vizOver`）有効時**も、コンポ外（ペーストボード）は作業ビューとしてそのまま描画し、コンポ枠内にのみ FX 適用済みの最終画角を合成する（FX の有無で枠外の素材が消えない）。
   - **Edit View（`working_camera`）** はカメラレイヤーの有無によらず起動でき、任意注視点 `focus[3]`（`"yaw pitch dist [fx fy fz]"`）でパン＆周回できる。カメラレイヤー未配置時は既定コンポ枠を仮想 Boxcam 枠として描画する。
   - **Camera View** は撮影カメラ（`s.film`）の最終出力画角のみを映す（ギズモ非表示）。

## 2. Skia Graphite による単一 Overlay Pass（Flutter 二重リンク禁止）

- 実アプリ稼働時（`desk` テクスチャ有効時）、映像と同一 GPU バッファ（`Live::shared[i]`）上に **`SkiaGraphiteHost`（`desk_marks`）が 1 パスで全 Stage ギズモを描画**する。
  - 対象：ペーストボード薄暗幕（約 30%）＋コンポ 1pt 枠線、グリッド、セーフエリア、ガイド線、カメラ（Boxcam）枠、Z 注目ロック枠、親枠、ピボット、複数選択枠＋結合枠＋ラッソ、パス頂点＆ベジェハンドル、クロップ暗幕＆ハンドル、スナップ線、ホバー枠、選択枠＆ハンドル（角丸コーナー・辺バー・回転ノブ・アンカー）。
  - 同一フレームの最新評価（`sync_desk_marks`）から直接描くため、パン／ズーム／ドラッグ／再生時のフレームズレが原理的に起きない。
- Flutter 側の `ViewPainter` / `PickMarks` / `PointsPainter` は **エンジンなしテスト時のフォールバック専用** とし、`hasDesk == true` では二重描画しない。
- **ギズモの見た目規約（Google スライド型）**：太い黒縁（`_legible`）を禁止し、1〜1.25pt のクリーンな単色線＋白塗り（`#FFFFFF`）＆細枠のハンドルに統一する。
