# コーディング・シェーダーリファレンス

[English](CODING.md)

Motolii は独自言語仕様を作りません。**外部フォーマットの構文・API の正本はすべて元の公式仕様・リポジトリにあります**。このページには以下だけを書きます：
1. 各フォーマットを動かす公式ランタイム（および現時点で残っている翻訳・シム層の一覧）
2. Motolii 固有の接点（UI 属性・パイプライン／安全弁ディレクティブ・外部 IDE 連携）

---

## 1. 公式ランタイムと残存する翻訳層

すべての形式が同じ Filament + Dawn コンポジットワールドに同居します。**直結**は構文翻訳なし、**橋渡し**は Dawn や共有 3D ワールドへ載せるために現時点で残っている翻訳・シム層（今後さらに薄くしたい対象）です。

| フォーマット | 公式仕様・リポジトリ | Motolii の実行基盤 | Motolii 側の翻訳・シム |
|---|---|---|---|
| **WGSL**（`.wgsl`） | [W3C WGSL](https://www.w3.org/TR/WGSL/)・[WESL `wgsl-play`](https://wesl-lang.dev/docs/wgsl-play) | [Dawn](https://dawn.googlesource.com/dawn)（[Filament](https://github.com/google/filament) 経由） | **直結。** UI 属性（`@range` 等）のみ同幅スペース置換。UI 以外の uniform 型もそのまま通過。 |
| **CSS `@keyframes`・SVG** | [W3C CSS](https://www.w3.org/Style/CSS/)・[Blitz](https://github.com/DioxusLabs/blitz) | [Stylo](https://github.com/servo/stylo)（Rust）＋ [ThorVG](https://github.com/thorvg/thorvg) | **直結。** 標準 CSS ルールやカスタムプロパティをネイティブ評価。 |
| **Lottie**（`.json`） | [Lottie Spec](https://lottie.github.io/lottie-spec/) | [ThorVG](https://github.com/thorvg/thorvg)（＋ JerryScript） | **直結。** 埋め込み式もベイクせずランタイム評価。 |
| **AE プラグイン**（`.plugin`・`.aex`） | [potistudio/aexlo](https://github.com/potistudio/aexlo) | 隔離ワーカー `motolii_ae_worker` | **直結（IPC）。** 無改変バイナリを別プロセスで実行（RGBA8 パイプ＋任意 FSR 1.0 Half プレビュー）。詳細は [`AFTER_EFFECTS.ja.md`](AFTER_EFFECTS.ja.md)。 |
| **AE エクスプレッション** | [Adobe AE 式](https://helpx.adobe.com/after-effects/using/expression-basics.html)・[lottie-web](https://github.com/airbnb/lottie-web) | `lottie-web` バイトコード（[QuickJS-ng](https://github.com/quickjs-ng/quickjs)） | **直結＋ホスト結線。** `lottie-web` 本家の `ExpressionManager` をプロジェクトへ接続。 |
| **Motolii JS**（`expressions/`・`relations/`・`solids/`） | [leva](https://github.com/pmndrs/leva)・[Jolt](https://github.com/jrouwe/JoltPhysics)・[d3-force-3d](https://github.com/vasturiano/d3-force-3d)・[three.js](https://github.com/mrdoob/three.js) | [QuickJS-ng](https://github.com/quickjs-ng/quickjs) | **直結。** 各公式プロパティ名（`leva`・Jolt の `mass`/`force`/`friction`・`BufferGeometry`）をそのまま使用。ホスト型定義：[`shelves/motolii-host.d.ts`](../shelves/motolii-host.d.ts)。 |
| **字幕**（`.ass`・`.srt`・`.vtt`・`.lrc`） | [libass](https://github.com/libass/libass)・[FFmpeg](https://ffmpeg.org/) | FFmpeg → libass | **直結。** |
| **ISF（`.fs`）・Web GLSL**（Shadertoy / GLSL Sandbox / twigl / Bonzomatic） | [Vidvox ISF](https://docs.isf.video/)・[Khronos GLSL](https://github.com/KhronosGroup/glslang) | `glslang` → SPIR-V → Dawn `Tint` → WGSL | **橋渡し（GPU 統一）。** GLSL / ISF 入力とパスを Dawn 用 WGSL へ変換（`engine/community/isf/`・`engine/community/sites/`）。 |
| **AviUtl2**（`.anm2`・`.obj2`） | AviUtl2 LuaJIT ＋ HLSL | [LuaJIT](https://luajit.org/) ＋ `glslang`（HLSL）→ `Tint` → WGSL | **橋渡し。** AviUtl2 の `obj` API を Motolii テクスチャへ接続し、内蔵 HLSL を WGSL へ変換（`engine/community/aviutl/`）。 |
| **p5.js / Three.js / Paper.js / Two.js / Hydra / TSL** | [p5.js](https://github.com/processing/p5.js)・[three.js](https://github.com/mrdoob/three.js)・[Hydra](https://github.com/hydra-synth/hydra) | 公式 JS（QuickJS-ng）＋ `glslang` AST → Filament `matc` | **橋渡し（共有 3D ワールド）。** ブラウザ隔離ではなく Motolii の共有 Filament シーンに同居させるためのヘッドレス DOM/Canvas/Mesh シム（`engine/third_party/js/p5/stand/`）。 |

---

## 2. Motolii 固有の接点

### ネイティブ WGSL の UI 属性とパイプラインディレクティブ

`var<uniform>` 構造体に [WESL `wgsl-play`](https://wesl-lang.dev/docs/wgsl-play) 準拠の属性を直接書けます：
- `@range(min, max[, step[, 初期値...]])`（`f32` / `i32` / `u32` / `vec2` / `vec3` / `vec4`）
- `@toggle([初期値])`、`@color(r, g, b[, a])`、`@point(x, y)`
- `@group("名前")` / `@group()`、`@label("表示名")`（標準 WGSL の `@group(0)` とは衝突しません）
- `@auto` — エンジン自動供給フィールド（`time`, `frame`, `aspect`, `resolution`, `frameRect`, `passRect`, `passindex`, `screen`, `layer`, `duration`）

ファイル先頭のパイプライン設定コメント：
- `// 名前: 説明`、`// --label:カテゴリ`、`// --about:説明`、`// --tag:タグ1 タグ2`
- `// --spill`（領域外描画許可） / `// --alpha`（アルファ置換） / `// --pad:<指定>` / `// --bypass:<パラメータ>`
- `// --feedback[:N]`（前フレーム永続 RGBA16F バッファを `@binding(2)` へ供給。`:N` はシーク時の因果ロールアップ窓）
- `// --pass@名前:persistent,fine,幅,高さ`（マルチパス。`fine=1` は RGBA16F、`s0.5` は相対倍率、名前空欄が最終出力）
- `// --picture@名前:ラベル`、`// --image@名前:ファイル`、`// --history@枚数:倍率`、`// --sound@audioLink:AudioLink,audiolink,128`
- `// --compute[:N]`（コンピュートパス。頂点変形 `@compute` のバッファ番号は [`shelves/README.ja.md`](../shelves/README.ja.md) 参照）

実例：[`shelves/effects/stylize/halo_glow.wgsl`](../shelves/effects/stylize/halo_glow.wgsl)。旧来の `// --track@` ヘッダも互換維持しています。

### ネイティブ JS（`leva`）と安全弁ディレクティブ

`expressions/`・`relations/`・`solids/` では標準 [`leva`](https://github.com/pmndrs/leva)（`const knobs = { ... }`）を使えます。`each` / `relate` / `force` / `solid` の契約は [`shelves/README.ja.md`](../shelves/README.ja.md)、ホスト API は [`shelves/motolii-host.d.ts`](../shelves/motolii-host.d.ts) を参照してください。

p5.js / Three.js スクリプトの安全弁は固定制限ではなく、先頭コメントで上書きできます（数値は **`0` で無制限**）：
- `// --shader_material:keep`（既定）または `// --shader_material:skip`
- `// --max_parts:N`（`48`）、`// --max_points:N`（`20000`）、`// --max_copies:N`（`1000`）
- `// --max_history_mb:N`（`400`）、`// --max_bitmap_mb:N`（`300`）、`// --memory_limit_mb:N`（`2048`）
- `// --timeout_ms:N`（`2000`、`0` で無効）、`// --video_width:N`（`0` で動画の元の解像度）

---

## 3. Code タブと外部 IDE 連携

- **ヘッダ折り畳み：** 先頭 3 行以上の `// --` は 1 行に折り畳まれ、保存時は常に全体が書き戻されます。
- **外部 IDE で開く（`🔗`）：** `$VISUAL` / `$EDITOR` → Cursor / VS Code / Zed / Windsurf / Antigravity → OS 標準の順で起動。同梱・共有ファイルはレイヤー別に自動複製（copy-on-write）され、外部保存で Stage がホットリロードします。
- **AE プラグインのホットリロード：** `.plugin` / `.aex` を外部再ビルドすると隔離ワーカーが自動再起動して反映されます。
