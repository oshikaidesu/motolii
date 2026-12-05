# `shelves/` — 同梱アセットとユーザーコンテンツ配置ガイド

[English](README.md)

同梱アセットは `shelves/`、自作・追加ファイルは**ユーザーフォルダ**（再起動不要で即反映、同梱と同名ならユーザー側優先）に配置します：
- **macOS:** `~/Library/Application Support/Motolii/`
- **Windows:** `%APPDATA%\Motolii\`
- **変更:** 環境変数 `MOTOLII_OWN`

`.vism/` バンドルは [`docs/GUIDE_VISM_AND_INSPECTOR.md`](../docs/GUIDE_VISM_AND_INSPECTOR.md)、外部フォーマットの公式仕様・WESL 属性・安全弁は [`docs/CODING.ja.md`](../docs/CODING.ja.md)、ホスト API（`layer()`, `stage`, `audio`, `midi`）は [`docs/design/expression_host_api.md`](../docs/design/expression_host_api.md) と [`motolii-host.d.ts`](motolii-host.d.ts) を参照してください。

## フォルダ・配置先一覧

| フォルダ | 表示先 | 対象ファイル・形式 | 表示名 |
|---|---|---|---|
| `effects/` | Effects タブ | `.wgsl`・`.fs`（ISF）・`*.tgpu.js`・`.js`（three.js）・`.mjs`・`.json`（Filament 設定）。サブフォルダは管理用のみ（AE 準拠の `blur/` `color/` `distort/` `generate/` `stylize/` `transition/` `key/` `utility/` `move/` `geometry/` `glitch/`。`sources/` は改名不可）。 | `// 名前:` またはファイル名（`.fs` は常にファイル名） |
| `ae_plugins/` | Effects タブ（サブフォルダがパック） | ユーザー配置／シンボリックリンクの `.plugin`（macOS）/ `.aex`（Windows）。非同梱。[`docs/AFTER_EFFECTS.ja.md`](../docs/AFTER_EFFECTS.ja.md) 参照。 | ファイル名 stem（`_` を空白化） |
| `aviutl_scripts/` | Effects タブ（パッケージがパック） | 無改変の AviUtl2 パッケージ（`.anm2` / `.obj2` / `@`）を `<作者>__<パッケージ>/` に配置＋`LICENSE`・`SOURCE.txt`。 | スクリプト名＆`--label:`、パック名は `__` 以降 |
| `create/` | Create タブ（Recipes。`function each` 付きは Expression にも表示） | `// make` レシピ、Cavalry 点配置、裸の p5.js スケッチ（`.js`）。サブフォルダ：`shapes/` `cavalry/` `repeats/` `over_footage/`。 | `// 名前:`（裸 p5 はファイル名） |
| `expressions/` | Create タブ（Expression） | `function each`（`.js`）、裸の AE 式（`.js`、任意 `// --property:position\|rotation\|scale\|opacity`）、CodePen CSS `@keyframes`（`.css`＋任意 `.html`）。 | `// 名前:` |
| `relations/` | Create タブ（Expression） | 複数レイヤー連動 `function relate` / `function force`（`.js`）。 | `// 名前:` またはファイル名 |
| `looks/` | Effects / Looks タブ | 保存した `.motolii` ＋ `.png` サムネイル。 | ファイル名そのまま |
| `solids/` | 3D ジオメトリ | three.js `BufferGeometry` を返す `export function solid(k)`（`k.w`, `k.h`＋パラメータ）。 | `// 名前:` |
| `ease/` | Ease 棚 | `.way` イージング数式（1 行目 `// 名前:`、本体は `a`, `b`, `u`, `p1`〜`p4`, `bezier()`, `way()`）。 | `// 名前:` またはファイル名 |
| `workspaces/` | トップバー切替 | `code.layout`。 | `Code` |
| `skins/` | `View › Skin` メニュー | テーマフォルダ（`theme.xml`・画像・フォント。[`skins/README.ja.md`](skins/README.ja.md)）。 | フォルダ名 |
| `extensions/` | 棚には非表示 | `hydra/get.sh`（AGPL-3.0 の `hydra-synth` をユーザー側 `extensions/hydra/` へ取得）。 | — |

- **ファイル配置ではなく `⌘V` 貼り付けで使えるもの：** Shadertoy・GLSL Sandbox・twigl・Bonzomatic・p5.js・three.js TSL・Paper.js・Two.js・Dwitter・tixy・Turtletoy・Hydra・CSS `@keyframes`・裸の AE 式。
- 旧フォルダ名（`recipes/`・`animators/`・`ways/`）も後方互換で読み込みます。

---

## Motolii ネイティブスクリプトの契約

`.js` 先頭に `//` コメントヘッダ（[ヘッダディレクティブ](#ヘッダディレクティブ)）または [`leva`](https://github.com/pmndrs/leva) の `const knobs = { ... }` を書けます。

### `expressions/` — `function each(i, n, t, k[, at])`
コピー／文字単位で実行（`i` = 0 始まり番号、`n` = 総数、`t` = レイヤー開始からの秒、`k` = パラメータ＋`duration`, `round`, `px`, `wide`, `high`, `id`, `time`、任意 `at` = 累積 `{ x, y, z }`）。
- **戻り値：** `{ x, y, z, size, scale_x, scale_y, scale_z, rotate, rotate_x, rotate_y, opacity, colour }`。複数重ね時は位置・回転が加算、拡縮・不透明度が乗算。
- **剛体物理（Jolt）：** `mass`（`0` はキネマティック）を返すと 2D Jolt Physics が有効（`force: [x, y]`, `gravityFactor`, `restitution`, `friction`、`1 m = 100 px`）。
- **ヘルパー：** `ease(name, u)`、`animate(i, n, t, k, a)`（Cavalry 互換）、`cavalry.random(...)`、`AE.compile` / `AE.run`、および [`motolii-host.d.ts`](motolii-host.d.ts) のホスト API（p5 グローバルは不可、`Math.*` を使用）。

### `relations/` — `function relate(things, t, k[, was])` / `function force(things, t, k)`
複数レイヤー（`things`）を一括制御。p5 数学関数（`sin`, `TWO_PI`, `lerp`, `noise`, `createVector`, `ease`）と `d3-force-3d`（`d3.` 参照時に有効）が使えます。
- 各要素は `i`, `id`, `w`, `h`, `near`（Falloff `0..1`）, `from`（`{ x, y }`）, `x`, `y`, `z`, `size`, `rotate`, `rotate_x`, `rotate_y`, `opacity`（`force` は `vx`, `vy`, `vz`, `home`, `index` を追加）。
- `relate`：`[{ i, ...変更 }]` を返すか直接書き換え。引数 3 つは差分に `near` を自動適用、第 4 引数 `was` は前フレーム状態（60 fps 逐次、`near` は手動）。`lag` トラックでレイヤーごとに Strength 評価時刻をずらせます。
- `force`：60 fps で位置・速度を直接更新（独自プロパティも次フレームに保持）。

### `create/` — `// make` レシピ・p5.js スケッチ
- コメントコマンド：`make <種別> <値>`（先頭レイヤー：`shape rect|circle|polygon|star|line|ring|arc|arrow|squircle|cog|path|spiral|chamfer|null`、`solid ring|gem|cube|ball|sketch`、`picture <パス>`）、`then <種別> <値>`、`set <項目> <値>`（`first`/`before`/`behind`）、`say <項目> <文字列>`（`script this|<レシピ名>|<パス>`）、`here`、`fit fit|fill|stretch`、`key <項目> <秒> <値>`。
- 裸の p5.js スケッチは QuickJS-ng 上の本家 p5.js で 60 fps 実行（`loadImage` は隣接 `<スケッチ名>/` を参照、`p5.sound.min.js` は `engine/third_party/js/p5/addons/` 配置で有効）。

### `@compute` 頂点変形シェーダー（`effects/*.wgsl`）
レイヤーの `solids/` メッシュ（平面は自動で `solids/Plane.js`）を `@compute @workgroup_size(64)`（`global_invocation_id.x` = 頂点番号）で毎フレーム変形します。使用する Group 0 バインディングのみ宣言可能：`0` uniform 構造体（`time`＋パラメータ）、`2` 元頂点（`array<f32>`, xyz）、`4` UV、`6` 出力頂点、`8` 元法線、`10` 出力法線、`12` 元接線（xyzw）。実例：`effects/geometry/tg_simple_points.wgsl`。

---

## ヘッダディレクティブ

1 行目は `// 名前: 説明`。パラメータは `// --<種別>@<変数名>:<ラベル>,...`（コード内では `k.<変数名>`）：

| ディレクティブ | 意味 |
|---|---|
| `// --track@名前:ラベル,最小,最大,初期値[,刻み]` | 数値スライダー |
| `// --check@名前:ラベル,初期値` | チェックボックス（`0` / `1`） |
| `// --select@名前:ラベル,選択肢1,選択肢2,...` | ドロップダウン（先頭が初期値） |
| `// --picture@名前:ラベル` | 他レイヤー画像入力 |
| `// --sound@名前:ラベル,fft,512` / `audiolink,128` | 音声レイヤー入力／Stage 共有 `128×8` R16F AudioLink バス |
| `// --pad:指定` / `// --bypass:パラメータ` | はみ出し余白上界（`0`, `<px>`, `<param>*<scale>+<base>:<cap>`）／`<= 0` で GPU パス省略（ISF JSON: `"PAD"`, `"BYPASS"`） |
| `// --compute[:N]` | WebGPU コンピュートパス（`:N` = 永続 `vec4f` 状態スロット数） |
| `// --group:名前` … `// --group` | 折り畳みグループ |
| `// --macro@名前:ラベル,初期値 -> 対象 最小 最大, ...` | 単一 `0..1` マクロで複数パラメータを連動 |
| `// --label:カテゴリ` / `// --about:説明` / `// --tag:t1 t2` | 棚メタデータ・検索タグ |

WESL の WGSL UI 属性（`@range`, `@color` 等）やスクリプト安全弁ディレクティブ（`--max_parts`, `--timeout_ms`, `--shader_material` 等）は [`docs/CODING.ja.md`](../docs/CODING.ja.md) を参照してください。

## 命名規約・`shelves/` 外のデータ
- **公開済みファイルは改名不可**（プロジェクトはファイル名で解決。サブフォルダ移動は安全）。
- 内部ヘルパーは `shelves/` ではなく `engine/community/` へ配置。
- フォールバックフォント・`gflanguages`・WordNet は `engine/third_party/` にあり、ユーザー側 `fonts/`・`words/` で拡張可能。読み込み箇所は [`docs/ARCHITECTURE.md#where-the-shelves-are-read`](../docs/ARCHITECTURE.md#where-the-shelves-are-read)。
