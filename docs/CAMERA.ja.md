# Motolii カメラガイド — Boxcam 額縁 × Z 注目 × FPS レーダー

Motolii のカメラは 6 自由度を手打ちせず、**額縁を被写体に合わせる（Boxcam）→ 1 クリックで追従（Z 注目）→ 3D View で角度を見つけて 1 押しで正対（Match View）** で制御する。設計詳細は [design/camera_target_mode.md](design/camera_target_mode.md)。

## 1. 4 つの仕組み

1. **額縁中心モデル（Boxcam）**：カメラの `Position (X, Y, Z)` はレンズではなく **ピント面の額縁中心**。`Distance` が枠サイズ、`Rotation Z` がロール、`Rotation X / Y` が額縁固定の回り込み。`Focus Distance = 0` で額縁面へ自動ピント。
2. **ライブ追従 Z 注目（`Target`）**：レイヤーを 1 クリック（または右クリック → `Focus Camera Here`）で額縁中心が追従。別ターゲットへキー切替するとイージング補間され、解除時もジャンプしない。
3. **`3D View` & `Match View`**：普段の Stage は本番カメラ。`3D View` ON で作業カメラが額縁中心を周回し、純粋な Boxcam 額縁のみ表示。好みの角度で **`Match View`** を押すと位置・サイズ・Z 注目を保ったまま角度だけ正対＋キー自動記録。
4. **Depth パネル（FPS レーダー）**：ワールド固定 XZ トップビュー上に、2.5D/3D レイヤー・カメラ視界コーン（FOV）・被写界深度（DOF）帯・Z 注目リングをリアルタイム表示。

> **Space（`2D` / `2.5D` / `3D`）**：`2D` は背景・テロップ用のカメラ完全固定（タイムライン順優先）、`2.5D`（既定）は視差付き平面、`3D` は立体配置。

## 2. クイック操作リファレンス

| 場面 | 操作 | 動作 |
|---|---|---|
| **ショートカット** | `C` / `Shift+C` / `Option+C` / `Esc` | カメラツール / `3D View` 切替 / `Match View`（正対＋キー記録） / Z 注目解除 |
| **Camera View** | レイヤークリック / ドラッグ / `Shift`+ドラッグ / ホイール | Z 注目ロック・解除 / 額縁中心で 3D 回り込み / 額縁パン / `Distance`（寄り・引き） |
| **Camera View 下部** | `Target: ... ×` / `Flat 0°` | Z 注目解除 / 傾きを 0°/0° の平面 Boxcam へ戻す |
| **`3D View` ON** | 背景ドラッグ / ホイール | 額縁中心でオービット回転 / 作業ビューの寄り・引き |
| **`3D View` 額縁** | 四隅 / 上辺ノブ / 中央ドット | 枠サイズ（`Distance`） / ロール（`Rotation Z`） / 額縁パン |
| **Depth レーダー** | スラブクリック / ピント破線ドラッグ / コーン端ノブ / `×` チップ | 対象へ手動ピント / `Focus Distance` / `Focal Length` / Auto Focus 復帰 |
