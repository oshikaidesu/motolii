# エフェクト実行パイプライン設計

> 原則：棚のシェーダー（WGSL / ISF / TSL）は元のコードのまま動かし、表現の自由やはみ出しを握りつぶさず、実行基盤だけで多段エフェクトを 60fps 圏内へ押し込む。シェーダー側ディレクティブは [shelves/README.ja.md](../../shelves/README.ja.md)。
> 起点シンボル：`StageFxCache` (`screen_pool.h`), `wgsl_frontend.h`, `screen_fuse.cpp`, `layer_fx.cpp`, `moment_fx.cpp`, `dawn_pass.h`。

## 確定アーキテクチャと罠

1. **Stage 横断キャッシュ＆プール（`StageFxCache`）**
   - `Program` / `DescriptorSetLayout` / `BufferObject` をエフェクト単位で 1 回だけコンパイル共有し、同一フレーム内は単調スロット割当で uniform を分離。
   - `DEPTH24`・ピンポン `scratch`・非永続 ISF ターゲット・レイヤー `st.shot` / `st.between[0]`（`PooledLayerSlot`）を `std::deque`（生ポインタ安定性維持）でプール管理し、カット切替時の再確保スパイクを防ぐ。
   - **罠**：`st.shot`（`Renderer::render(v)` 出力先）は Filament フレームグラフと競合するため、同一フレーム内で別レイヤーと共有してはならない（非表示・範囲外で初めて返却）。
   - 最終パスが非永続かつ同サイズの ISF は `directFinal` で出力先へ直描画しコピー 1 パス省略。
2. **連続ポイントワイズ WGSL の自動 1 パス融合**
   - 非ループ・単一テクスチャ・単一サンプリングの WGSL（SkSL 変換・ユーザー WGSL・TSL・単一パス自己参照 ISF）を `screen_analyze_pointwise` で自動検出し 1 本に融合。先頭の `linear → sRGB`（またはフラット 2D `foldFlat`）と末尾の `sRGB → linear` も畳み込む。Dawn 拒否時は個別パスへフォールバック。
3. **パラメータ一括評価**
   - コンパイル時に `FieldKind` とドキュメント参照キーを事前解決し、`s.aim` 内の単一 `d.lock` で一括取得。静止判定で詰めた `paramBuf` をそのまま描画へ流用し 2 重評価を排除。
4. **実滲み半径ベースのタイト領域化・カリング・ゼロ強度バイパス**
   - `SpillKind`（`Zero` / `FixedPx` / `ParamPx` / `Unbounded`）を自動分類（未知・`--spill`・`--alpha`・ジェネレータは安全側 `Unbounded`）。作者は `// --pad:...` / `// --bypass:<param>`（ISF `"PAD"` / `"BYPASS"`）で明示参加可能。
   - 有界余白は 64px 量子化してリサイズ連発を防止。ISF を含むスタックは `room` を既定マージンに保ち `RENDERSIZE` 不変のまま `e.sides` のみ絞る。マット参照元でない不可視・画面外レイヤーはカリング、静止レイヤーは `usesTime`＋入力ハッシュで 0 パス再利用。
5. **共有 AudioLink バス（`SharedAudioLink`）**
   - Stage 全体で 1 フレーム 1 回更新の共有 `128×8 R16F` テクスチャ（`// --sound@audioLink:...` / ISF `"TYPE": "audioLink"`）。`wgsl_frame_wrap`（Tint AST）は `@binding(0)` 主入力のみ `frameRect` 変換するため補助テクスチャは `[0, 1]` UV のまま読める。
6. **フラット 2D 単体レイヤーの `renderLayer` バイパス**
   - 単一コピー・正対 2D `Canvas2D`（3D 厚み・ライト・wear・cut・別シート輪郭・文字分割・エミッシブ・シザー・グループマスク親・skew なし）は Filament `Renderer::render(v)` と `st.shot` を丸ごと省き、ThorVG のストレート sRGB テクスチャを `flatRect` から WGSL へ直入力（暗部 8bit 量子化劣化も解消）。
7. **純 Dawn パス & バインドグループ再利用（`engine/gpu/dawn_pass.cpp`）**
   - 同一テクスチャ・サンプラ・バッファ組に対するバインドグループ／パイプラインを再利用し、定常フレームのパイプライン停止を排除。
   - **罠**：テクスチャ破棄・プール回収・リサイズ時にはキャッシュ世代を必ず無効化し、ハンドル再利用による誤参照を構造的に防ぐ。
