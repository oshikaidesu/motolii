# カメラ & 空間モデル設計（2D / 2.5D / 3D・Boxcam・Z 注目・Depth レーダー）

ユーザー向け操作ガイドは [CAMERA.ja.md](../CAMERA.ja.md)。起点シンボル：`doc_view_camera_of` (`engine/document/evaluate/camera.cpp`), `camera_gestures.dart`, `depth.dart`。

## 1. 空間モデル（`space`）

- **`2.5D`（既定）**：ワールド空間の平面レイヤー。カメラ（パン・ズーム・ロール・視差）に追従。
- **`2D`**：完全スクリーン固定（カメラ位置・FOV の影響ゼロ）。`2.5D / 3D` の間に挟まったらタイムライン順を絶対優先して 3D 層を区切る。`facing_cam = d.working_camera.on ? s.camera : s.film` で表示中カメラへ正対追従。
- **`3D`**：Z バッファ・照明を持つ立体レイヤー。
- **`2.5D ↔ 2D` 切替**：現在フレームのスクリーン上の見た目（位置・大きさ・回転）をそのまま逆変換／ベイクして **1px も飛ばさず 1 Undo** で切替。

## 2. カメラ契約

1. **額縁中心モデル（Boxcam 互換）**：カメラの `(x, y, z)` はレンズではなく **ピント面の額縁中心（`look`）**。`eye = look + R_y(rotate_y) * R_x(rotate_x) * R_z(rotate) * (0, 0, kStageBack * distance)`。`focal_length` 既定 45 mm、`focus == 0` の自動ピントは `length(eye - look)`。カメラ未配置時は 1920×1080 固定枠と同等。
2. **ライブ追従 Z 注目（`target` プロパティ, 型 `"thing"`）**：ターゲット ID をキーフレーム可能で保持し、評価時はワールド座標をリアルタイム参照（キー間はイージング補間、再帰ガードあり）。`doc_number` は `"thing"` を離散ステップ評価する。解除時は現在フレームの座標を `(x, y, z)` へベイクしてジャンプ防止。
3. **通常タイムライン統合**：専用ワールドタイムラインは持たず、通常レイヤーバー＋キーフレーム＋上優先カメラルールで完結。
4. **`3D View`（`Shift+C`）& `Match View`（`Option+C`）**：既定の Stage は本番カメラ（`s.film`）、`3D View` ON 時のみ作業カメラ（`s.god`）で `seen.look` を周回。3D View ギズモは純粋 Boxcam 額縁のみ（四角錐・後方 `eye` ハンドルなし）。`Match View` は `distance`・位置・`target`・`rotate` を保持したまま `rotate_y / rotate_x` のみ正対し、`Animate all` に関係なく現在時刻へキー記録（初回 `t > 0` は `t = 0` も自動保持）。
5. **FPS レーダー型 Depth パネル**：ワールド固定 XZ 俯瞰マップ上に空間レイヤー・カメラ視界コーン・DOF 帯・Z 注目リングを描画。正本 `Camera` カードは Inspector に 1 つだけ置き、Depth 側は光学サマリに専念。
