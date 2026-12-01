// Free local multilingual System-1 router for ACP & Vism (docs/design/acp_system1_routing.md).
// Uses local multilingual-e5-small INT8 ONNX via Motolii.embedTexts (~2-4 ms, 100+ languages)
// with zero-dependency heuristic fallback when the cache model is not installed.
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:motolii/bridge/motolii_questions.dart';
import 'package:motolii/bridge/motolii_shelves.dart';
import 'package:motolii/storage/agent/agent_files.dart'
    show defaultRouterModelPath, fileExistsOnDisk;
import 'package:motolii/workspace/state/workspace_controller.dart';

/// Scored single choice returned by System-1 routing.
typedef ScoredAxis = ({String label, double score});

/// Structured Turn-0 routing advice injected for ACP agents (normal edits & Vism).
class System1Route {
  const System1Route({
    required this.visual,
    this.visualRunnerUp,
    required this.motion,
    required this.ui,
    this.shelfMatches = const [],
    required this.avoidSvgBruteForce,
    required this.backend,
    this.latencyMs = 0,
  });

  final ScoredAxis visual;
  final ScoredAxis? visualRunnerUp;
  final ScoredAxis motion;
  final ScoredAxis ui;
  final List<ScoredAxis> shelfMatches;
  final bool avoidSvgBruteForce;
  final String backend;
  final int latencyMs;

  /// Compact 3–4 line soft-routing block for ACP Turn 0 (never hard-locks freedom).
  String toPromptBlock() {
    final runner = visualRunnerUp != null
        ? ' (alt: ${visualRunnerUp!.label} ${(visualRunnerUp!.score * 100).round()}%)'
        : '';
    final lines = <String>[
      '[SYSTEM-1 ROUTE ($backend, ${latencyMs}ms — soft guidance, top candidates)]',
      '- Visual: ${visual.label} (${(visual.score * 100).round()}%)$runner | Motion: ${motion.label} (${(motion.score * 100).round()}%) | UI: ${ui.label} (${(ui.score * 100).round()}%)',
      if (shelfMatches.isNotEmpty)
        '- Matching shelf effects: ${shelfMatches.map((m) => m.label).join(', ')}',
      if (avoidSvgBruteForce) '- Strategy: use Motolii native weapons above instead of spamming static SVG shapes; combine existing shelf effects first when matching.',
    ];
    return lines.join('\n');
  }
}

/// Bilingual prototype passages (works across 100+ languages in multilingual-e5-small).
const Map<String, Map<String, String>> system1Prototypes = {
  'visual': {
    'shelf_fx': 'passage: apply existing shelf effects bloom glitch vignette hologram foil swirling particles onto footage / 既存の棚エフェクト（ブルーム・グリッチ・ビネット・ホログラム・粒子）を映像に重ね掛け',
    'shader': 'passage: write custom GPU shader TypeGPU use gpu WGSL GLSL compute filter prism split / TypeGPU・WGSL・GLSLの新しいGPUコンピュートシェーダーフィルターを書く',
    '3d': 'passage: 3D glass cube mesh model camera orbit PBR lighting depth of field / 3D立方体ガラス・3Dカメラ回り込み・ライティング・被写界深度',
    'p5_2d': 'passage: procedural 2D canvas p5.js sketch hand-drawn dashed frame many animated geometric particles / 手描き風点線フレームと多数のランダムな幾何学パーティクルがうねる2Dスケッチ',
    'css': 'passage: CSS card glassmorphism frame UI box backdrop blur CSS @keyframes shine / グラスモーフィズムのカード枠・テロップ背景UI・CSS @keyframes光沢',
    'text': 'passage: kinetic typography animated lyrics text layer per-character bounce wave / 歌詞が1文字ずつ弾んで波打つテキストモーション',
    'svg': 'passage: single minimal static vector geometric logo icon triangle circle / シンプルな静止アイコン・三角形と円のミニマル幾何学ロゴ1個',
  },
  'motion': {
    'physics': 'passage: gravity falling bouncing stacking colliding rigid body physics / 重力で上から落ちて床でバウンドして積み上がる物理シミュレーション',
    'audio': 'passage: music bass beat rhythm audio spectrum reactive step sequencer / 音楽の低音・ビート・リズム・ステップシーケンサーに反応して暴れる',
    'expr': 'passage: per-character staggered bounce wave lyrics text expression motion / 歌詞が1文字ずつ弾んで波打って消えるテキストアニメーション',
    'css': 'passage: CSS @keyframes shine scan transition / CSS @keyframesの光沢スキャンアニメーション',
    'camera': 'passage: 3D camera orbit depth of field focus pull timeline keyframes / カメラが回り込みながら被写界深度でボケるカメラワーク',
    'static':
        'passage: static icon no motion single still logo / 動きのない静止アイコン・ロゴ1個だけ',
  },
  'ui': {
    'vism_panel': 'passage: standalone dockable Vism tool panel with step sequencer 3D preview lighting controls / ビートシーケンサーと3Dプレビュー付きの自作独立操作パネル（Vismパネル）',
    'vism_card': 'passage: reusable Vism FX pack custom inspector card macro for a title or layer / タイトル用のVismパック・複数エフェクトをまとめたカスタムカード',
    'standard': 'passage: direct scene edit animation filter logo or lighting without building a custom Vism panel / 通常のシーン演出・アニメーション・フィルター・ロゴ作成',
  },
};

double _dot(Float32List a, Float32List b) {
  final n = math.min(a.length, b.length);
  var s = 0.0;
  for (var i = 0; i < n; i++) {
    s += a[i] * b[i];
  }
  return s;
}

List<ScoredAxis> _softmaxScores(
  Float32List queryVec,
  List<(String, Float32List)> bank, {
  double temperature = 14.0,
}) {
  if (bank.isEmpty) return const [];
  final raw = [for (final (_, v) in bank) _dot(queryVec, v) * temperature];
  var maxV = raw.first;
  for (final x in raw) {
    if (x > maxV) maxV = x;
  }
  final exps = [for (final x in raw) math.exp(x - maxV)];
  final sum = exps.fold(0.0, (a, b) => a + b);
  final out = <ScoredAxis>[
    for (var i = 0; i < bank.length; i++)
      (label: bank[i].$1, score: sum > 0 ? exps[i] / sum : 0.0),
  ];
  out.sort((a, b) => b.score.compareTo(a.score));
  return out;
}

/// Pure deterministic scorer over pre-computed L2-normalized embedding vectors.
System1Route routeWithEmbeddings(
  Float32List queryVec,
  Map<String, List<(String, Float32List)>> protoBank, {
  List<(String, Float32List)> shelfBank = const [],
  int topShelfK = 4,
  int latencyMs = 0,
}) {
  final vis = _softmaxScores(queryVec, protoBank['visual'] ?? const []);
  final mot = _softmaxScores(queryVec, protoBank['motion'] ?? const []);
  final ui = _softmaxScores(queryVec, protoBank['ui'] ?? const []);

  final shelfScored = <ScoredAxis>[
    for (final (name, vec) in shelfBank)
      (label: name, score: _dot(queryVec, vec)),
  ]..sort((a, b) => b.score.compareTo(a.score));

  // Keep only shelf items with high semantic similarity near the top match.
  final topScore = shelfScored.isNotEmpty ? shelfScored.first.score : 0.0;
  final topShelf = shelfScored
      .where((s) => s.score >= 0.82 && (topScore - s.score) <= 0.035)
      .take(topShelfK)
      .toList();

  final visualTop = vis.isNotEmpty
      ? vis.first
      : (label: 'shelf_fx', score: 0.5);
  final visualRunner = vis.length > 1 ? vis[1] : null;
  final motionTop = mot.isNotEmpty ? mot.first : (label: 'camera', score: 0.5);
  // Vism UI is opt-in: require a clear margin over `standard` before suggesting
  // a custom Vism panel/card so normal edits stay lean.
  ScoredAxis uiTop = ui.isNotEmpty ? ui.first : (label: 'standard', score: 0.5);
  if (uiTop.label != 'standard') {
    final stdScore = ui
        .where((e) => e.label == 'standard')
        .map((e) => e.score)
        .fold(0.0, (a, b) => math.max(a, b));
    if (uiTop.score - stdScore < 0.05) {
      uiTop = (label: 'standard', score: math.max(stdScore, uiTop.score));
    }
  }

  return System1Route(
    visual: visualTop,
    visualRunnerUp: visualRunner,
    motion: motionTop,
    ui: uiTop,
    shelfMatches: topShelf,
    avoidSvgBruteForce: visualTop.label != 'svg',
    backend: 'onnx',
    latencyMs: latencyMs,
  );
}

/// Zero-dependency fallback used when the local ONNX model file is not present.
System1Route routeHeuristic(
  String prompt, {
  List<(String, String)> shelfCatalog = const [],
}) {
  final p = prompt.toLowerCase();

  String visual = 'shelf_fx';
  var visualMatched = true;
  if (RegExp(r'typegpu|use gpu|wgsl|glsl|shadertoy|コンピュート|シェーダ').hasMatch(p)) {
    visual = 'shader';
  } else if (RegExp(r'3d|立方体|ガラス|被写界深度|dof|cube|orbit|glb|カメラ').hasMatch(p)) {
    visual = '3d';
  } else if (RegExp(r'p5|手描き|点線|パーティクル|粒子|うねり|canvas|sketch|hud').hasMatch(p)) {
    visual = 'p5_2d';
  } else if (RegExp(r'css|@keyframes|グラスモーフィズム|glassmorphism|flexbox|grid')
      .hasMatch(p)) {
    visual = 'css';
  } else if (RegExp(r'歌詞|文字|テロップ|タイトル|typography|lyric|kinetic').hasMatch(p)) {
    visual = 'text';
  } else if (RegExp(r'アイコン|静止|ロゴ.*1個|static.*icon|minimal.*logo').hasMatch(p)) {
    visual = 'svg';
  } else if (!RegExp(
    r'エフェクト|フィルター|プリズム|ホロ|グリッチ|グロー|effect|filter|prism|glitch|glow',
  ).hasMatch(p)) {
    visualMatched = false;
  }

  String motion = 'camera';
  var motionMatched = true;
  if (RegExp(r'物理|落下|落ちて|バウンド|重力|積み上が|physics|gravity|bounce|jolt')
      .hasMatch(p)) {
    motion = 'physics';
  } else if (RegExp(r'音楽|低音|ビート|リズム|fft|audio|bass|beat|シーケンサ').hasMatch(p)) {
    motion = 'audio';
  } else if (RegExp(r'@keyframes|css.*スキャン|css.*アニメ').hasMatch(p)) {
    motion = 'css';
  } else if (RegExp(r'1文字ずつ|波打|弾み|expression|each\(|エクスプレッション').hasMatch(p)) {
    motion = 'expr';
  } else if (RegExp(r'静止|動かさない|no animation|static').hasMatch(p)) {
    motion = 'static';
  } else if (!RegExp(r'カメラ|パン|ズーム|オービット|動か|アニメ|camera|pan|zoom|motion|anim')
      .hasMatch(p)) {
    motionMatched = false;
  }

  String ui = 'standard';
  if (RegExp(r'vism.*パネル|操作パネル|ツールパネル|tool panel|standalone.*vism|シーケンサー.*パネル')
      .hasMatch(p)) {
    ui = 'vism_panel';
  } else if (RegExp(r'vism|パック|カスタムカード|fx pack').hasMatch(p)) {
    ui = 'vism_card';
  }

  final tokens = RegExp(r'[a-z0-9ぁ-んァ-ヶ一-龠]{2,}')
      .allMatches(p)
      .map((m) => m.group(0)!)
      .toSet();
  final matchedShelf = <ScoredAxis>[];
  for (final (name, about) in shelfCatalog) {
    final hay = '$name $about'.toLowerCase();
    var hits = 0;
    for (final tok in tokens) {
      if (hay.contains(tok)) hits++;
    }
    if (hits > 0) {
      matchedShelf.add((label: name, score: hits / math.max(tokens.length, 1)));
    }
  }
  matchedShelf.sort((a, b) => b.score.compareTo(a.score));

  return System1Route(
    visual: (label: visual, score: visualMatched ? 0.7 : 0.3),
    motion: (label: motion, score: motionMatched ? 0.7 : 0.3),
    ui: (label: ui, score: ui == 'standard' ? 0.5 : 0.7),
    shelfMatches: matchedShelf.take(4).toList(),
    avoidSvgBruteForce: visual != 'svg',
    backend: 'heuristic',
    latencyMs: 0,
  );
}

/// Singleton session cache for the local ONNX System-1 router.
class System1Router {
  System1Router._();
  static final System1Router instance = System1Router._();

  String? _loadedModel;
  Map<String, List<(String, Float32List)>>? _protoBank;
  List<(String, Float32List)> _shelfBank = const [];
  int _shelfSignature = 0;

  /// Clears cached embeddings (useful in tests).
  void reset() {
    _loadedModel = null;
    _protoBank = null;
    _shelfBank = const [];
    _shelfSignature = 0;
  }

  /// Routes [userPrompt] using local multilingual-e5-small ONNX (~2-4 ms) when
  /// available, falling back seamlessly to [routeHeuristic].
  Future<System1Route> route(WorkspaceController ws, String userPrompt) async {
    final sw = Stopwatch()..start();
    final m = ws.inside;
    final catalog = <(String, String)>[];
    if (m != null) {
      final seen = <String>{};
      for (final (name, path) in [...m.effects, ...m.layerEffects]) {
        if (name.isEmpty || !seen.add(name)) continue;
        catalog.add((name, m.about(path)));
        if (catalog.length >= 250) break;
      }
    }

    final modelPath = defaultRouterModelPath();
    if (m == null || m.isClosed || !fileExistsOnDisk(modelPath)) {
      return routeHeuristic(userPrompt, shelfCatalog: catalog);
    }

    try {
      if (_loadedModel != modelPath || _protoBank == null) {
        final flatLabels = <(String, String)>[];
        final flatTexts = <String>[];
        for (final entry in system1Prototypes.entries) {
          for (final kv in entry.value.entries) {
            flatLabels.add((entry.key, kv.key));
            flatTexts.add(kv.value);
          }
        }
        if (!identical(ws.inside, m) || m.isClosed) {
          return routeHeuristic(userPrompt, shelfCatalog: catalog);
        }
        final vecs = await m.embedTexts(modelPath, flatTexts);
        if (vecs == null || vecs.length != flatTexts.length) {
          return routeHeuristic(userPrompt, shelfCatalog: catalog);
        }
        final bank = <String, List<(String, Float32List)>>{};
        for (var i = 0; i < flatLabels.length; i++) {
          final (axis, label) = flatLabels[i];
          (bank[axis] ??= []).add((label, vecs[i]));
        }
        _protoBank = bank;
        _loadedModel = modelPath;
        _shelfSignature = 0;
      }

      final sig = Object.hash(
        catalog.length,
        catalog.isEmpty ? '' : catalog.first.$1,
        catalog.isEmpty ? '' : catalog.last.$1,
      );
      if (catalog.isNotEmpty && sig != _shelfSignature) {
        if (!identical(ws.inside, m) || m.isClosed) {
          return routeHeuristic(userPrompt, shelfCatalog: catalog);
        }
        final shelfTexts = [
          for (final (name, about) in catalog)
            'passage: $name${about.isNotEmpty ? ' — $about' : ''}',
        ];
        final sVecs = await m.embedTexts(modelPath, shelfTexts);
        if (sVecs != null && sVecs.length == catalog.length) {
          _shelfBank = [
            for (var i = 0; i < catalog.length; i++) (catalog[i].$1, sVecs[i]),
          ];
          _shelfSignature = sig;
        }
      }

      if (!identical(ws.inside, m) || m.isClosed) {
        return routeHeuristic(userPrompt, shelfCatalog: catalog);
      }
      final qVecs = await m.embedTexts(modelPath, ['query: $userPrompt']);
      if (qVecs == null || qVecs.isEmpty) {
        return routeHeuristic(userPrompt, shelfCatalog: catalog);
      }
      sw.stop();
      return routeWithEmbeddings(
        qVecs.first,
        _protoBank!,
        shelfBank: _shelfBank,
        latencyMs: sw.elapsedMilliseconds,
      );
    } catch (_) {
      return routeHeuristic(userPrompt, shelfCatalog: catalog);
    }
  }
}
