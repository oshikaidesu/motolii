// One-click starter prompts shown in an empty AgentPane conversation.
part of 'agent_pane.dart';

/// Starter prompts shown before the first message so a new user can try Motolii's ACP workflow in one click.
typedef AgentStarter = ({String id, String title, String prompt});

const agentStarterPrompts = <AgentStarter>[
  (
    id: 'jp-wave',
    title: '波打つ日本語タイトル',
    prompt: '選択中レイヤーのテキストが1文字ずつ波打つエクスプレッションを作って',
  ),
  (
    id: 'custom-card',
    title: 'カスタムカード付きエフェクト',
    prompt: '選択中レイヤーにグリッチ風シェーダー（.fs）とカスタム操作カード（.ui.js）を作って',
  ),
  (
    id: 'audio-bounce',
    title: '音に反応して弾む動き',
    prompt: '音声の音量に合わせて選択中レイヤーが弾むエクスプレッションを作って',
  ),
  (
    id: 'tool-panel',
    title: 'Tool Panel 用ツール',
    prompt: '選択中レイヤーを整列・複製する QuickJS ツールパネル（shelves/panels/）を作って',
  ),
];

/// Returns context-aware starter prompts tailored to what the user is editing right now.
List<AgentStarter> startersFor(WorkspaceController ws) {
  if (!projectOpen(ws) || ws.layers.isEmpty) {
    return const [
      (
        id: 'empty-brainstorm',
        title: '作品の方向性を相談する',
        prompt: 'これから作る映像の構成や演出の方向性を一緒に壁打ちしたい。いくつか面白そうな切り口を提案して（まだシーンは作らなくてOK）',
      ),
      (
        id: 'empty-title',
        title: 'タイトル演出をゼロから組む',
        prompt: '今いる時刻から4秒の日本語タイトルイントロを、背景・光・気持ちいい登場モーション付きで作って',
      ),
      (
        id: 'empty-3d-phys',
        title: '3D＋物理で弾むシーン',
        prompt: '3Dガラスオブジェクトとライト・カメラを置いて、ビートに合わせて物理で弾むシーンを作って',
      ),
      (
        id: 'empty-audio',
        title: '音・ビートに反応する演出',
        prompt: '音やビートに合わせてシェイプや光が気持ちよく反応するシーンを組んで',
      ),
    ];
  }
  if (ws.stretches.isNotEmpty) {
    return const [
      (
        id: 'ease-overshoot',
        title: 'この動きを気持ちよく弾ませる',
        prompt: '今選んでいる区間の動きに、キレのあるオーバーシュートと余韻を付けて',
      ),
      (
        id: 'ease-follow',
        title: '他レイヤーを遅延追従させる',
        prompt: 'この動きに合わせて関連レイヤーが少し遅れて追従する式を付けて',
      ),
      ...agentStarterPrompts,
    ].take(4).toList();
  }
  if (ws.isolatedGroup != null) {
    return const [
      (
        id: 'focus-rig',
        title: 'このグループを自動リグ',
        prompt: 'フォーカス中のグループ内のパーツに適切な pivot と親子関係、遅延揺れエクスプレッションを組んで',
      ),
      (
        id: 'focus-look',
        title: 'グループの色と光を整える',
        prompt: 'このグループ内の色バランス・グロー・質感を見やすく一体感のある見た目に整えて',
      ),
      (
        id: 'focus-motion',
        title: '自然な待機＆反応モーション',
        prompt: 'このグループに呼吸や揺れなどの自然なループモーションを付けて',
      ),
      (
        id: 'focus-check',
        title: 'パーツのズレを視覚チェック',
        prompt: '複数フレームを描画して、関節のズレや重なり順の破綻があれば直して',
      ),
    ];
  }
  if (ws.many.length > 1) {
    return const [
      (
        id: 'multi-stagger',
        title: '順番にずらして登場させる',
        prompt: '選択中のレイヤーを今の再生位置から順番に気持ちよくスタガー登場させて',
      ),
      (
        id: 'multi-rig',
        title: '親子＆連動リグを組む',
        prompt: '選択中のレイヤーを先頭リーダーに連動する親子・遅延追従リグにして',
      ),
      (
        id: 'multi-array',
        title: 'グループ化して配列アニメ',
        prompt: '選択中のレイヤー群をグループ化して配列モーション（each）で動かして',
      ),
      (
        id: 'multi-layout',
        title: 'レイアウトと重なりを整える',
        prompt: '選択中のレイヤーの配置・サイズ・バランスを画面に気持ちよく整えて',
      ),
    ];
  }
  final sel = ws.layer;
  if (sel != null && sel.kind == LayerKind.text) {
    return const [
      (
        id: 'text-critique',
        title: 'この文字の演出を相談する',
        prompt: '今のテキストの見た目・配置・視認性を見て、もっと映える演出案を3つ提案して（まだ変更しないで）',
      ),
      (
        id: 'text-wave',
        title: '1文字ずつ波打つ演出',
        prompt: 'このテキストが今の再生位置から1文字ずつ波打って登場する式を付けて',
      ),
      (
        id: 'text-gg',
        title: 'GG 輪郭分解×ビート登場',
        prompt: 'このテキストを strokes で輪郭パーツ分解して、リズムに合わせて弾け飛ぶ登場演出にして',
      ),
      (
        id: 'text-fx',
        title: '質感・グロー演出を足す',
        prompt: 'このテキストに映えるグローや質感エフェクトを重ねて',
      ),
    ];
  }
  return const [
    (
      id: 'scene-critique',
      title: '今のカットを相談・講評してもらう',
      prompt: '今のシーンの見た目・テンポ・構成を見て、良くなっている点ともう一段良くする具体的な演出案を3つ提案して（まだ変更しないで）',
    ),
    (
      id: 'scene-next-cut',
      title: 'ここからの展開を一緒に考える',
      prompt: '今の再生位置から次にどう繋ぐと気持ちいいか、Motoliiの表現を活かした展開案を一緒に考えて',
    ),
    (
      id: 'shader-fx',
      title: 'グリッチ・質感シェーダーを足す',
      prompt: '選択中レイヤーに映えるグリッチや質感シェーダー（.fs / .wgsl）を付けて',
    ),
    (
      id: 'audio-bounce',
      title: '音に反応して弾む動き',
      prompt: '音声の音量に合わせて選択中レイヤーが弾むエクスプレッションを作って',
    ),
  ];
}

/// Clickable starter prompt cards under the empty-conversation intro.
class AgentStarterPrompts extends StatelessWidget {
  const AgentStarterPrompts({super.key, required this.onPick, this.prompts});

  final void Function(String prompt) onPick;
  final List<AgentStarter>? prompts;

  @override
  Widget build(BuildContext context) {
    final items = prompts ?? agentStarterPrompts;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        WindowTokens.inset,
        0,
        WindowTokens.inset,
        WindowTokens.inset,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'TRY ASKING',
            style: TextStyles.micro(Grey.g56)
                .copyWith(fontWeight: FontWeight.w700, letterSpacing: .4),
          ),
          SizedBox(height: Shape.s(6)),
          for (final s in items)
            Padding(
              padding: EdgeInsets.only(bottom: Shape.s(6)),
              child: Pressable(
                key: ValueKey('agent-starter-${s.id}'),
                onTap: () => onPick(s.prompt),
                builder: (context, h) => Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: Shape.s(8),
                    vertical: Shape.s(6),
                  ),
                  decoration: BoxDecoration(
                    color: h ? WindowTokens.well : WindowTokens.card,
                    borderRadius: Shape.round(WindowTokens.radius),
                    border: Border.all(
                      color: h ? Accent.fill : WindowTokens.line,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        s.title,
                        style: TextStyles.name(
                          h ? Grey.g100 : Grey.g91,
                          11,
                          FontWeight.w600,
                        ),
                      ),
                      SizedBox(height: Shape.s(2)),
                      Text(
                        s.prompt,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyles.micro(Grey.g63),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
