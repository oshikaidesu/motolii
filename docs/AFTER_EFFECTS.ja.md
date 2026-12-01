# After Effects 資産の持ち込みガイド

[English](AFTER_EFFECTS.md)

After Effects のプラグイン・エクスプレッション・Lottie はすべて公式／上流ランタイムでそのまま動かします。仕様の詳細は各上流リポジトリを参照してください。ここでは Motolii 固有の配置・設定と現時点の差分だけを書きます。

- **ネイティブプラグイン（`.plugin` / `.aex`）：** [potistudio/aexlo](https://github.com/potistudio/aexlo)（隔離ワーカー `motolii_ae_worker`）
- **エクスプレッション：** [airbnb/lottie-web](https://github.com/airbnb/lottie-web) `ExpressionManager`（QuickJS-ng バイトコード）
- **Lottie（`.json`）：** [thorvg/thorvg](https://github.com/thorvg/thorvg)（＋ JerryScript による式ランタイム評価）

---

## 1. ネイティブ After Effects プラグイン（`.plugin` / `.aex`）

Motolii 本体にはサードパーティ製バイナリを同梱しません。所有するプラグインを以下へ配置またはシンボリックリンクしてください（再起動不要）：
- **macOS（Apple Silicon）：** `~/Library/Application Support/Motolii/ae_plugins/`（`.plugin`）
- **Windows（x64・実験的）：** `%APPDATA%\Motolii\ae_plugins\`（`.aex`）
- **変更する場合：** `$MOTOLII_OWN/ae_plugins/`

```bash
mkdir -p "$HOME/Library/Application Support/Motolii/ae_plugins"
ln -s "/Applications/Adobe After Effects 2025/Plug-ins/Plugin Everything" \
      "$HOME/Library/Application Support/Motolii/ae_plugins/Plugin Everything"
```

サブフォルダは Effects タブの**パック**になります（`#ae`・`#cpu`・`#gpu`・`#image` で絞り込み可）。外部で `.plugin` / `.aex` を再ビルドするとワーカーが自動再起動して反映されます。

### プレビュー・タイムアウト・トラブルシュート
- **自動 Half プレビュー＋FSR 1.0：** 編集中に 16 ms を超えたプラグインは自動で 1/2 解像度（`downsample = 1/2`）＋ GPU AMD FSR 1.0 復元へ切り替わります（書き出しは常に 100% Full）。トップバーのサイズ設定から **Auto (FSR)** / **Full** / **Half (FSR)** を手動切替できます。
- **タイムアウト：** プレビュー時は既定 5 秒で打ち切って元画像をパススルーします。環境変数 `MOTOLII_AE_TIMEOUT_MS=<ms>` で上書き可能です（`0` で無制限）。
- **macOS の隔離属性（quarantine）：** Web から落とした未署名 `.plugin` が出ない場合は以下を実行：
  ```bash
  xattr -dr com.apple.quarantine "$HOME/Library/Application Support/Motolii/ae_plugins"
  ```
- **プローブキャッシュの再生成：** `~/Library/Caches/Motolii/ae_plugins/` を削除。
- **現時点の差分（`aexlo` / ホストスイート起因）：** Adobe 独自の組み込みエフェクト、未実装 AEGP API（コンプカメラ・テキストドキュメント・独自モーダル等）が必須のもの、異 OS バイナリ（macOS の `.aex` / Windows の `.plugin`）。

---

## 2. After Effects エクスプレッション

レイヤー選択中に `⌘V` で貼り付けるか、式だけの `.js` を `expressions/` へ配置します（1 行目に `// --property:position|rotation|scale|opacity` を任意指定）。`thisComp`・`thisLayer`・`transform`・`effect`・`text`・`sourceRectAtTime`・`toWorld` / `fromWorld`・`sampleImage`・キーフレームが実プロジェクトへ自動結線されます。

- **現時点の差分：** `sampleImage` はエフェクト適用前のソースピクセルを参照します（`postEffect = true` の GPU 読み戻しは未対応）。座標系の詳細は [`design/expression_host_api.md`](design/expression_host_api.md) を参照。

---

## 3. Lottie アニメーション（`.json`）

`.json` を Stage または Timeline へドラッグ＆ドロップするだけで、ThorVG が埋め込み式（JerryScript）込みでそのまま再生します（Motolii の 3D レイヤー＆カメラ拡張対応）。
