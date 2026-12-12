# Motolii カメラガイド — Boxcam 額縁 × 焼き込みフォーカス × 重ねカメラブレンド

Motolii のカメラは 6 自由度を手打ちせず、**額縁を被写体に合わせる（Boxcam）→ クリックで `Position` へ焼き込みパン（Frame Layer）→ 追従やアングル切替は新規カメラを重ねて `Blend (Opacity)` フェードイン** で制御する。設計詳細は [design/camera_target_mode.md](design/camera_target_mode.md)。

## 1. 4 つの仕組み

1. **額縁中心モデル（Boxcam）**：カメラの `Position (X, Y, Z)` はレンズではなく **ピント面の額縁中心（ステージ中央 `(0, 0, 0)` 基準）**。`Distance` が枠サイズ、`Rotation Z` がロール、`Rotation X / Y` が額縁固定の回り込み。`Focus Distance = 0` で額縁面へ自動ピント。
2. **ワンショット注目（`Frame Layer`＝位置焼き込み）**：Camera View でレイヤーをクリックするとターゲットへ紐付けず、通常の `Position X / Y / Z` に `0.4s Ease In-Out` パンを焼き込む（`Shift+クリック` で即カット）。ターゲットのフレームイン演出を邪魔せず、タイムラインの通常イージング区間で自在に調整できる。
3. **重ねカメラブレンド（Unity Cinemachine 方式）**：複数カメラをタイムラインに重ね、カメラバー上端のフェードハンドル（または `Blend / Opacity` キー）で `0% → 100%` にフェードイン／アウトすると、位置・クォータニオン姿勢・距離・FOV・平行投影・DOF がシームレスにブレンドされる。右クリック **`Add Follow Camera`** で現在構図を保ったまま対象追従カメラ＋`0.4s` フェードインを一発追加できる。
4. **`Edit View` & `Match View` & `Depth` レーダー**：`Shift+C` で外から額縁を掴む `Edit View` へ切替（極細視錐台ヘアライン表示、`F` で額縁フォーカス、`Two Views` で Camera View 並列）。好みの角度で **`Match View`（`Option+C`）** を押すと構図・オフセットを保ったまま正対する。

## 2. クイック操作リファレンス

| 場面 | 操作 | 動作 |
|---|---|---|
| **ショートカット** | `C` / `Shift+C` / `Option+C` / `F` / `Esc` | カメラツール / `Edit View` 切替 / `Match View` / Edit View 額縁フォーカス / Select 復帰（Z 注目は解除しない） |
| **Camera View × `C`** | レイヤークリック（`Shift` でカット） / ドラッグ / `Shift`+ドラッグ / `Option`+ドラッグ / ホイール | `x,y,z` 焼き込み注目（`0.4s Ease`） / 世界を掴んでパン / 3D 回り込み / 画面ロール（`+Shift` 15°） / `Distance` ドリー |
| **Edit View 額縁** | 四隅 / 上辺ノブ / 額縁内・中央ドット | 枠サイズ（`Distance`） / ロール（`Rotation Z`） / 額縁移動（未選択でも 1 ドラッグ即操作） |
| **Edit View 背景** | ドラッグ / `Shift` or `Space`+ドラッグ / ホイール | 作業視点（`s.god`）オービット / 作業視点パン / 作業視点ドリー |
| **右クリック** | `Frame Layer (Camera)` / `Add Follow Camera` / `Track with Camera` | 位置焼き込みパン / 追従カメラ追加（`0.4s` フェードイン付き） / 構図維持 Z 注目ロック |
| **Timeline カメラバー** | バー上端左右の角を横ドラッグ | `Blend (Opacity)` フェードイン／フェードアウト（Cinemachine カメラブレンド） |
| **Camera Inspector** | Track バー / 3D ジンバル / `24·35·50·85·Ortho` / `DOF` / 折りたたみ | 追従管理＋`Center` / 実カメラ回転ドラッグ / レンズ切替 / `f/2.8` ボケ開始 / `Depth of Field`（`Depth ↗`）・`Lens & Projection` |
