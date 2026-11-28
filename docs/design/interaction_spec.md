# Motolii 操作仕様まとめ（Interaction Spec）

後から操作仕様を見直したり変更したくなった時に、ルールと変更先コード（正本ファイル）を 1 箇所から引けるようにまとめたリファレンスです。  
詳細なジェスチャ規約は [`../app/GESTURES.md`](../app/GESTURES.md)、数値定数の正本は [`app/lib/widgets/gestures.dart`](../../app/lib/widgets/gestures.dart) にあります（定数値を二重管理しないため、数値自体はコード側を正本とします）。

## 基本方針

- **現代の多数派ツール（Figma / Blender / DaVinci / macOS 標準）に揃える。** 古い専用ツールの直感に反するクセは持ち込まない。
- **同じ見た目の操作は、どのパネルでも同じ意味にする。**
- **誤爆・データ消失を防ぐ。** 変換中 IME の `Enter` / `Esc` 保護、ロック中レイヤーの全経路防御、ドラッグ中断の原状回復・1 ドラッグ 1 Undo を徹底する。

---

## 1. 修飾キー（アプリ横断の統一ルール）

| 修飾キー | 意味 | 正本コード |
|---|---|---|
| **Shift** | **粗調整（10×）**（数値スクラブ／矢印・タイムライン移動・ノブ）／ 拘束（縦横比・軸ロック・45°・15°）／ 範囲選択 | `app/lib/widgets/number_field_state.dart` (`dragRate`), `app/lib/widgets/gestures.dart` (`Gestures.coarse`, `nudgeShift`), `app/lib/inspector/macros/macro_knob.dart` |
| **Option / Alt** | **微調整（0.1×）**（数値スクラブ／矢印・ノブ）／ **クリックで初期値リセット**（数値欄）／ 中心基準リサイズ | `app/lib/widgets/number_field_state.dart` (`dragRate`, `_onUp`), `app/lib/widgets/gestures.dart` (`Gestures.fine`) |
| **Cmd（Win/Linux は Ctrl）** | 複数選択の追加・解除トグル（macOS の `Control+クリック` は右クリック用なので混ぜない）／ タイムラインスナップの一時解除 ／ ショートカット | `app/lib/widgets/picks.dart` (`clickKeys`), `app/lib/workspace/commands/keymap.dart` (`activatorOf`), `app/lib/workspace/timeline/timeline.dart` (`_snapTo`) |

---

## 2. キーボード・フォーカス・モーダル・IME

| 仕様 | 振る舞い | 正本コード |
|---|---|---|
| **テキスト／コード編集中** | グローバルなファイル操作・Undo/Redo（`_allowedInTextInput`）以外はワークスペース側へ流さない。`⌥←/⌥→`（単語移動）・`⌘D`・`⌘[/]` 等はエディタが受け取る。 | `app/lib/workspace/commands/keymap.dart` (`_Command`) |
| **Home 画面・モーダル表示中** | 背景ワークスペースのショートカットを完全遮断。`Esc` / `⌘.` で閉じる（`CrashDialog` 等も閉じる経路に関わらず片付けを実行）。 | `app/lib/workspace/workspace.dart`, `app/lib/widgets/modal_card.dart` (`ModalCard.isAnyOpen`), `app/lib/workspace/window/home.dart`, `app/lib/workspace/window/crash_dialog.dart` |
| **Window メニューとメニュー有効状態** | `Window` メニューから閉じた常設ペインをいつでも再表示＋`Reset Layout` で既定レイアウト復元。メニューバーの各項目は選択状態・文脈に応じてグレーアウトし、`Hide`/`Show` ラベルも動的に切り替わる。 | `app/lib/workspace/commands/menu_items.dart`, `app/lib/workspace/window/panes.dart`, `app/lib/workspace/state/panel_layout.dart` |
| **日本語 IME 変換中（`composing`）** | `Enter` で誤送信・誤確定しない、`Esc` でモーダルごと閉じない。 | `app/lib/workspace/agent/agent_composer.dart`, `app/lib/widgets/modal_card.dart` (`isImeComposing`), `app/lib/widgets/number_field_state.dart`, `app/lib/workspace/dock/common/shelf_search_field.dart` |
| **Esc でフォーカス解除** | 非編集の数値欄・空の検索欄で `Esc` を押すとフォーカスを外してワークスペースへ戻す。`TypedField` も既定 `escapes: true`。 | `app/lib/widgets/number_field_state.dart`, `app/lib/workspace/dock/common/shelf_search_field.dart`, `app/lib/widgets/text_gestures.dart` |
| **コピー＆ペースト優先順** | アプリ内コピー（レイヤー／キーフレーム／カット）時に OS クリップボードのテキスト＋ファイル一覧をスナップショット。OS 側が新しく変わっていなければアプリ内コピーを優先する。 | `app/lib/workspace/workspace.dart` (`snapshotOsClipboard`), `app/lib/workspace/commands/command_edit.dart` |

---

## 3. 数値入力・インスペクタ・シェルフ

| 仕様 | 振る舞い | 正本コード |
|---|---|---|
| **数値欄（`NumberField`）** | クリック（動かさず離す）＝数値入力（全選択）／ 横ドラッグ＝スクラブ ／ `⌥+クリック`・右クリック＝初期値リセット（複数フィールド選択時は全件リセット）／ 不正値入力は赤枠表示。単位（`%` 等）は `unit` へ分離して手入力と衝突させない。 | `app/lib/widgets/number_field_state.dart`, `app/lib/inspector/controls/inspector_number_field.dart`, `app/lib/workspace/window/settings/settings_pages.dart` |
| **Text カードの範囲スタイル** | 文字範囲選択中のリセットはレイヤー全体ではなく範囲スタイルのみを既定値に戻す。右マージンレールはドラッグで折り返し幅調整・タップで Wrap モード循環（`Col` 含む）。 | `app/lib/inspector/text/text_body.dart`, `app/lib/inspector/text/text_notebook.dart` |
| **図形・直接操作コントロール** | `AngleDial`・`_PadGlyph`・`FillPreview`・`BlendPreview`・`MatteWell`・`MacroKnob`・`ColorWheel` は左クリック限定（右クリック保護）、ドラッグ中の `Esc`／キャンセルで開始値へ復元し Undo を汚さない。 | `app/lib/inspector/controls/angle_dial.dart`, `app/lib/inspector/controls/parameter_tile.dart`, `app/lib/inspector/fill/fill_preview.dart`, `app/lib/inspector/blend/blend_preview.dart`, `app/lib/inspector/macros/macro_knob.dart`, `app/lib/workspace/dock/colors/color_wheel.dart` |
| **シェルフ（Media / Effects / Fonts / Colors / Looks）** | Media は Grid/List 共通でダブルクリック配置・D&D・複数選択ハイライト対応。Fonts は Grid/List/Map でクリック仕様統一（テキスト選択時は即適用、未選択時はダブルクリック／D&D で新規配置）、右クリックから `Star`・`Tags…` 編集可能。ユーザータグ（`~/.motolii/tags.json`）は `canonicalShelfTagId` で正規化し、`ShelfTags.shared`（`ChangeNotifier`）経由でシェルフ・Inspector・ACP へ即時同期する。全棚（`ShelfGrid` / Looks / Media ツリー / Colors）にスクロールバーと仮想化を備え、18 件超の `FilterChips` は検索付き `+N` ポップオーバーへ集約する。Colors は `Saved` / `In Video` / `Palettes` / `Gradients` に分離し、色クリックで `In Video` が変わっても他セクションの Bento 配置が動かない。 | `app/lib/workspace/dock/media/file_tile.dart`, `app/lib/workspace/dock/media/media_shelf.dart`, `app/lib/workspace/dock/fonts/fonts_shelf.dart`, `app/lib/workspace/dock/fonts/font_tile.dart`, `app/lib/workspace/dock/fonts/font_dot.dart`, `app/lib/workspace/dock/colors/colors_shelf.dart`, `app/lib/workspace/dock/colors/color_bento.dart`, `app/lib/workspace/dock/looks/looks_shelf.dart`, `app/lib/workspace/dock/common/filter_chips.dart`, `app/lib/workspace/shelf/shelf_tile.dart`, `app/lib/storage/shelf_tags_file.dart`, `app/lib/workspace/dock/common/shelf_tags.dart`, `app/lib/workspace/dock/shelf_pane.dart`, `app/lib/inspector/card_meta_row.dart` |
| **FX / Font 地図（XO × Obsidian オープンワールド）** | 視覚特徴を主軸（カテゴリ重みは控えめな 0.18〜0.22＋穏やかな中心引力）にシームレスなオープンワールドとして配置し、矩形 AABB 衝突解消で**重なりゼロ**を保証しながら 16:9 実サムネ／実フォントベクターを空間カリング付きで直接表示する。一定以上拡大（可視 28 件以下・幅 68px 以上）すると地図上のエフェクトサムネがライブ再生される。ホバー拡大ルーペで周囲を塞がず、下部の固定高さ XO プレビュー帯（幅 520px 未満の縦長タブでは 2 段コンパクト配置）へ鮮明プレビュー＋類似列を常駐させ、地図上では Obsidian 式の近隣リンクと拡大時の名前表示を行う。地域ピルクリックで該当エリアへカメラ移動、端の地域も中央へパン可能。**ホバー・クリック・リサイズでノード座標やカメラ位置は飛ばない**（空間固定）。 | `app/lib/workspace/dock/map/shelf_map_view.dart`, `app/lib/workspace/dock/map/shelf_map.dart`, `app/lib/workspace/dock/map/spread.dart`, `app/lib/workspace/dock/effects/effects_controller.dart`, `app/lib/workspace/dock/effects/effect_map_pane.dart`, `app/lib/workspace/dock/fonts/fonts_shelf.dart` |
| **大量データ対応（N = 500 基準）** | Inspector は 6 カード以上で検索フィルタ＋`Fold all/Expand` を表示し `ListView.builder` 仮想化。Timeline 左列は可視行カリング・3 桁番号幅確保・縦スクロールバー・レイヤー検索フィルタ対応。ACP 会話ログ・ContextMenu（32 件超）・Home 画面も `ListView.builder` 仮想化（Home は 18 件単位の逐次サムネ読込＋`BENTO`/`LIST` 切替対応）。 | `app/lib/inspector/inspector_panel.dart`, `app/lib/workspace/timeline/timeline_labels_view.dart`, `app/lib/workspace/timeline/timeline_labels.dart`, `app/lib/workspace/timeline/timeline_tracks_view.dart`, `app/lib/workspace/timeline/timeline_rows.dart`, `app/lib/widgets/forms/base_controls.dart`, `app/lib/workspace/agent/agent_pane.dart`, `app/lib/widgets/context_menu.dart`, `app/lib/workspace/window/home.dart`, `app/lib/workspace/window/home_grid.dart` |

---

## 4. ステージ・カメラ・ツールパネル

| 仕様 | 振る舞い | 正本コード |
|---|---|---|
| **パン／ズーム** | 2 本指トラックパッドに加え、マウス単体でも**中ボタンドラッグ**および **Stage Navigator ミニマップのクリック／ドラッグ**でパン可能。 | `app/lib/workspace/stage/stage_view.dart`, `app/lib/workspace/stage/stage_navigator.dart` |
| **ハンドル／選択** | 初期位置（中央）のアンカーハンドルも `'body'` に隠されず掴める。Shift/Cmd クリック時の微細手ブレでも複数選択を維持。ラッソは Esc キャンセルで元選択を保持。クロップモードはレイヤー／ツール切替で自動解除。 | `app/lib/workspace/stage/stage_drag.dart`, `app/lib/workspace/stage/stage_pointer.dart`, `app/lib/workspace/stage/stage_view.dart` |
| **描画ツール（Pen / Brush / Shape）** | ペンは `Mask` オプション対応、Esc で `_penWay` も破棄、ハンドル引き中の Shift で配置済みアンカーを動かさない。ブラシは 1 ストロークごとに選択ツールへ戻さず、直線モードは開始時 Shift で固定。楕円 `Centre` とテキストのプレビューは実生成と一致。 | `app/lib/workspace/stage/draw_tools.dart`, `app/lib/workspace/stage/stage_previews.dart` |
| **カメラ** | `Pick Target` は描画ツールより最優先。ホイール・ドリー待機タイマーは次ドラッグ／キャンセル時に即時フラッシュ。Orbit モードの `Shift+ドラッグ` パンは専用 `cam_pan` で軸ロックと衝突させない。`freeEye` の Esc で視点復元。カメラツールから新規作成した時はカメラツールを維持。 | `app/lib/workspace/stage/camera_gestures.dart`, `app/lib/workspace/stage/stage.dart`, `app/lib/workspace/stage/stage_pointer.dart` |
| **Ease / CustomPanel** | CustomPanel の連続 `live: true` ドラッグは単一 Undo グループに統合し、`onTapUp` 化で `onPanStart` との二重発火を防止、XY パッドは内側パディング込みで座標一致。Ease 数値欄の Esc 後はポインタ解放まで `onChange` を抑止し、`Waves`/`Steps` の `0` 除算を防止。 | `app/lib/workspace/tool_panel/custom_panel/js_panel_tool.dart`, `app/lib/workspace/state/custom_panel_service.dart`, `app/lib/widgets/custom_ui/panel_renderer.dart`, `app/lib/widgets/custom_ui/panel_audio_widgets.dart`, `app/lib/workspace/tool_panel/ease/ease_tool_state.dart`, `app/lib/workspace/tool_panel/ease/ease_handle.dart`, `app/lib/workspace/tool_panel/ease/ease_numbers.dart` |

---

## 5. タイムライン・選択・ロック

| 仕様 | 振る舞い | 正本コード |
|---|---|---|
| **排他選択とグループ折りたたみ** | キーフレーム／ストレッチ選択時は複数レイヤー選択 (`many`) をクリア。グループを閉じたとき、折りたたまれた子（やそのキー）が選択中なら親グループへ昇格。`⌘⇧A` やレイヤー右クリック Delete ではマーカー／キー選択の残留で誤爆しない。 | `app/lib/workspace/state/selection.dart`, `app/lib/workspace/state/workspace_controller.dart`, `app/lib/workspace/commands/layer_menu.dart` |
| **ロック防御** | ロック中レイヤー（親継承含む）はトラック操作・レーンラベル選択・ストレッチハンドル・ラベル並び替え・ダブルクリックリネームすべて遮断。親ロック中の子の鍵アイコンを押しても二重ロックしない。 | `app/lib/workspace/timeline/timeline_hit.dart`, `app/lib/workspace/timeline/timeline_labels_view.dart` |
| **イージング区間の Cut / Delete** | キーフレーム自体は消さず、イージングを `Linear` に戻す（`Cut` はコピーも行う）。 | `app/lib/workspace/commands/command_edit.dart`, `app/lib/workspace/commands/command_layers.dart` |
| **オーディオフェード・ミュート・スリップ・ルーラー・ズーム** | オーディオ行の目アイコンは `visible` を触らず `volume` ミュート切替（抽出音声の種別を維持）。オーディオフェードは無移動でコミットせず、フェード区間外の既存 `volume` キーフレームを保持。複数レーン跨ぎのキー Shift 選択＆複数レーン選択ストレッチ同時ドラッグに対応。スリップの Esc でプレイヘッドを元に戻す。ルーラーの Esc 後にプレイヘッドスクラブへ化けず、ワークエリア端もグラブオフセット保持＆無変更時は空 Undo を積まない。ズームスライダーはアニメーション無しで即時追従、ステップ移動でも `FollowPlayhead` 追従。 | `app/lib/workspace/timeline/row_flags.dart`, `app/lib/workspace/timeline/timeline_selection.dart`, `app/lib/workspace/state/media/timeline_service.dart`, `app/lib/workspace/timeline/track_drag.dart`, `app/lib/workspace/timeline/ruler_marks.dart`, `app/lib/workspace/timeline/timeline.dart`, `app/lib/workspace/timeline/timeline_header.dart` |

---

## 6. ACP エージェント UI & ツール境界

| 仕様 | 振る舞い | 正本コード |
|---|---|---|
| **Talk モード（読取専用）** | シーン・ファイル改変（`apply_ops`, `reload_file`, `open_panel`, `export_media`, `onWriteTextFile`, `ops.json` 自動適用）を完全遮断。ユーザータグ付け（`tag_shelf_item`）のみ許可。スターターチップも相談系のみ表示。 | `app/lib/workspace/state/motolii_mcp_bridge.dart`, `app/lib/workspace/agent/acp_chat_session.dart`, `app/lib/workspace/agent/agent_pane.dart`, `app/lib/workspace/agent/layer_code.dart` |
| **Vision 画像送信** | 通常ターンは高速テキストのまま。ユーザーが明示添付した画像や `list_shelves(kind: "fonts", preview: true)` のフォント見本帳 PNG は Vision 対応モデルへそのまま画像ブロック送信する。 | `app/lib/workspace/agent/agent_pane.dart`, `app/lib/workspace/agent/layer_code.dart`, `app/lib/workspace/state/motolii_mcp_bridge.dart` |
| **入力・貼り付け・複数セッション** | 日本語 IME 変換中 `Enter` 誤送信を防止。`Cmd/Ctrl+V` 両対応、URL 取込み中は送信ロックし失敗時は URL テキストをそのまま入力欄へ残す。タブ切替時に MCP ブリッジ状態を同期。 | `app/lib/workspace/agent/agent_composer.dart`, `app/lib/workspace/agent/agent_pane.dart` |
| **System-1 ルーティング** | エフェクト説明文はファイルパス（`m.about(path)`）で取得し、雑談など低信頼時は固定推薦バイアスを注入しない。 | `app/lib/workspace/state/system1_router.dart`, `app/lib/workspace/agent/layer_code.dart` |
