# カメラ & 空間モデル設計（2D / 2.5D / 3D・Boxcam・焼き込み注目・重ねブレンド）

ユーザー向け操作ガイドは [CAMERA.ja.md](../CAMERA.ja.md)。起点シンボル：`doc_camera_frame_world` / `doc_blended_camera_of` (`engine/document/evaluate/camera.cpp`), `doc_carry` (`engine/document/edit/hold.cpp`), `camera_gestures.dart`, `camera_view.dart`, `depth_lens.dart`。

## 1. 空間モデル（`space`）

- **`2.5D`（既定）**：ワールド空間の平面レイヤー。本番カメラ（`s.film`）へ正対追従。
- **`2D`**：完全スクリーン固定（カメラ位置・FOV の影響ゼロ）。`2.5D / 3D` の間に挟まったらタイムライン順を絶対優先して 3D 層を区切る。`d.camera.rig` は Filament `mShiftCS = shift * 2` と等方スケールに厳密一致。
- **`3D`**：Z バッファ・照明を持つ立体レイヤー。

## 2. カメラ契約（C++ SSOT）

1. **単一幾何正本 `doc_camera_frame_world`**：カメラの `(x, y, z)` はステージ中央 `(0, 0, 0)` 原点の **額縁中心（`look`）**。`parentRot` は Gram-Schmidt 直交化＋$\det > 0$ 右手系正規化＋`Each` グループ回転統合。`frameCenter = look - 2*shift_x*right - 2*shift_y*up` を `d.camera.rig`・GPU ギズモ・`doc_gizmo`・`doc_point` の 4 箇所で共有し、`doc_place`（カメラ子レイヤー）も同じ `look` と Y-X-Z 順を使う。
2. **ワンショット注目＝`x, y, z` 焼き込み（`camera_frame_layer`）**：Camera View × `C` のクリックはターゲットへ紐付けず、親空間 `(x, y, z)` へ通常の `Bezier 0.42 0 0.58 1`（既定 `0.4s`、`Shift` で `0s` カット）キーペアを焼き込む（`2d` は明示拒否）。
3. **Unity Cinemachine 式重ねカメラブレンド（`doc_blended_camera_of`）**：`opacity` を `"camera"` に解放。現在時刻のアクティブカメラを下から上へ `w = clamp(opacity, 0, 1)` でブレンド（`look` 線形・`round` 最短経路クォータニオン `slerp`・`far/fov/shift` 線形・`perspective ↔ orthographic` 望遠等価ドリーズーム補間・`aperture` は錯乱円比例 `1/f` 補間・`focus` 実距離解決後補間）。タイムラインの汎用バー上角フェードハンドル（`BarFadeHit`）が既存 `opacity` キーを直接編集する。
4. **追従カメラ & Z 注目（`camera_add_follow` / `camera_lock_target` / `camera_release_target`）**：`Add Follow Camera` は現在本番構図を引き継ぎつつ追従カメラ＋`0.4s` フェードインを追加。`camera_lock_target` は既定 `keep_framing = true`（構図維持、中央へ寄せたいときのみ `Center`）、未キー軸は `t=0 Hold` 保全、`doc_camera_target_anchor` は `Free ↔ Track` 非 `Hold` 区間で端点ワールド直接補間し `key_moves` / `bar_shift` ライブオーバーレイに追従。
5. **Boxcam 専用エンジン操作口（`doc_carry`）**：`doc_hold` はロック中レイヤーを即拒否。Camera View パンは `cam_pan`（`-dx, -dy`）、Edit View 四隅は `cam_frame`（ray-plane）、ロールは `cam_roll`（ray-plane 連続非ジャンプ角、Camera View `Option+ドラッグ` 共通）。`camera_align_to_view`（Match View）は親回転考慮の Y-X-Z 3 軸分解＋`distance * focal / 45`＋Z 注目オフセット維持＋`Replace` シグナル保護。
6. **Inspector 2 層整理（`ValuesCard` 正本）**：`CameraBody`（`drawn = {'target'}`）に Track バー（キーダイヤ・`Missing`・`Center`）・実操作 3D ジンバル・`24/35/50/85/Ortho`＋`DOF Off → f/2.8` を置き、`focus`/`blur_level` を `Depth of Field` 折りたたみ（`LinkTo.depth`）、`projection`/`shift_x`/`shift_y` を `Lens & Projection` 折りたたみへ収納。`Parameter.def` は `m.usual` 基準で `InspectorFold` にアクティブ印を表示。`TransformBody` は Z 注目中 `Offset`、カメラ時は `Blend` にラベル切替。
