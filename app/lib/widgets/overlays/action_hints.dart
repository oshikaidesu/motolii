// Universal, zero-ceremony contextual action hints (Blender-style bottom bar) shared by Flutter UI and Vism scripts.
import 'package:flutter/foundation.dart'
    show ChangeNotifier, ValueListenable, ValueNotifier, listEquals, mapEquals;
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:flutter/widgets.dart';

import 'package:motolii/base/host_platform.dart' show hostIsMacOS;

/// Standardized input glyph / keycap shown beside a hint verb in [ActionHintBar].
enum HintInput {
  none,
  lmb,
  dblClick,
  rmb,
  mmb,
  drag,
  scroll,
  shift,
  alt,
  cmd,
  space,
  esc,
  enter,
  del,
  arrows,
  key;

  /// Parses short string tokens used by Vism JSON (`"drag"`, `"dbl"`, `"rmb"`, `"shift"`, `"G"`, etc.).
  static (HintInput, String) parse(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return (HintInput.none, '');
    return switch (trimmed.toLowerCase()) {
      'lmb' || 'click' || 'tap' || 'left' => (HintInput.lmb, ''),
      'dbl' ||
      'dblclick' ||
      'double' ||
      'doubleclick' ||
      '2x' => (HintInput.dblClick, ''),
      'rmb' || 'right' || 'rightclick' || 'menu' => (HintInput.rmb, ''),
      'mmb' || 'middle' || 'middleclick' => (HintInput.mmb, ''),
      'drag' || 'scrub' || 'move' => (HintInput.drag, ''),
      'scroll' || 'wheel' => (HintInput.scroll, ''),
      'shift' || 'shift+drag' => (HintInput.shift, ''),
      'alt' || 'opt' || 'option' || 'alt+drag' => (HintInput.alt, ''),
      'cmd' || 'ctrl' || 'meta' || 'mod' => (HintInput.cmd, ''),
      'space' => (HintInput.space, ''),
      'esc' || 'escape' => (HintInput.esc, ''),
      'enter' || 'return' => (HintInput.enter, ''),
      'del' || 'delete' || 'backspace' => (HintInput.del, ''),
      'arrows' || 'arrow' || 'nudge' => (HintInput.arrows, ''),
      _ => (HintInput.key, trimmed),
    };
  }

  /// OS-aware compact text badge for keyboard inputs (mouse inputs paint custom vector glyphs).
  String keycapText(String customKey) => switch (this) {
    HintInput.shift => '⇧',
    HintInput.alt => hostIsMacOS ? '⌥' : 'Alt',
    HintInput.cmd => hostIsMacOS ? '⌘' : 'Ctrl',
    HintInput.space => 'Space',
    HintInput.esc => 'Esc',
    HintInput.enter => '↵',
    HintInput.del => hostIsMacOS ? '⌫' : 'Del',
    HintInput.arrows => '←→',
    HintInput.key => customKey,
    _ => '',
  };
}

/// Built-in 7-language lexicon matching `supportedAppLanguages` (`en`, `ja`, `ko`, `zh`, `es`, `fr`, `de`).
/// Native code and Vism authors only pass a short verb token like `'apply'` or `'fine'`.
const Map<String, Map<String, String>> actionHintLexicon = {
  'apply': {
    'en': 'Apply',
    'ja': '適用',
    'ko': '적용',
    'zh': '应用',
    'es': 'Aplicar',
    'fr': 'Appliquer',
    'de': 'Anwenden',
  },
  'place': {
    'en': 'Place',
    'ja': '配置',
    'ko': '배치',
    'zh': '放置',
    'es': 'Colocar',
    'fr': 'Placer',
    'de': 'Platzieren',
  },
  'add': {
    'en': 'Add',
    'ja': '追加',
    'ko': '추가',
    'zh': '添加',
    'es': 'Añadir',
    'fr': 'Ajouter',
    'de': 'Hinzufügen',
  },
  'remove': {
    'en': 'Remove',
    'ja': '外す',
    'ko': '제거',
    'zh': '移除',
    'es': 'Quitar',
    'fr': 'Retirer',
    'de': 'Entfernen',
  },
  'delete': {
    'en': 'Delete',
    'ja': '削除',
    'ko': '삭제',
    'zh': '删除',
    'es': 'Eliminar',
    'fr': 'Supprimer',
    'de': 'Löschen',
  },
  'reset': {
    'en': 'Reset',
    'ja': 'リセット',
    'ko': '초기화',
    'zh': '重置',
    'es': 'Restablecer',
    'fr': 'Réinitialiser',
    'de': 'Zurücksetzen',
  },
  'scrub': {
    'en': 'Adjust',
    'ja': '調整',
    'ko': '조절',
    'zh': '调节',
    'es': 'Ajustar',
    'fr': 'Ajuster',
    'de': 'Anpassen',
  },
  'fine': {
    'en': 'Fine',
    'ja': '微調整',
    'ko': '미세 조절',
    'zh': '微调',
    'es': 'Preciso',
    'fr': 'Précis',
    'de': 'Fein',
  },
  'type': {
    'en': 'Type',
    'ja': '入力',
    'ko': '입력',
    'zh': '输入',
    'es': 'Escribir',
    'fr': 'Saisir',
    'de': 'Eingeben',
  },
  'select': {
    'en': 'Select',
    'ja': '選択',
    'ko': '선택',
    'zh': '选择',
    'es': 'Seleccionar',
    'fr': 'Sélectionner',
    'de': 'Auswählen',
  },
  'multiselect': {
    'en': 'Multi-select',
    'ja': '複数選択',
    'ko': '다중 선택',
    'zh': '多选',
    'es': 'Selección múltiple',
    'fr': 'Sélection multiple',
    'de': 'Mehrfachauswahl',
  },
  'rangeselect': {
    'en': 'Range',
    'ja': '範囲選択',
    'ko': '범위 선택',
    'zh': '范围选择',
    'es': 'Rango',
    'fr': 'Plage',
    'de': 'Bereich',
  },
  'move': {
    'en': 'Move',
    'ja': '移動',
    'ko': '이동',
    'zh': '移动',
    'es': 'Mover',
    'fr': 'Déplacer',
    'de': 'Verschieben',
  },
  'pan': {
    'en': 'Pan',
    'ja': 'パン',
    'ko': '이동',
    'zh': '平移',
    'es': 'Desplazar',
    'fr': 'Panoramique',
    'de': 'Schwenken',
  },
  'zoom': {
    'en': 'Zoom',
    'ja': 'ズーム',
    'ko': '확대/축소',
    'zh': '缩放',
    'es': 'Zoom',
    'fr': 'Zoom',
    'de': 'Zoom',
  },
  'orbit': {
    'en': 'Orbit',
    'ja': '回転',
    'ko': '회전',
    'zh': '旋转',
    'es': 'Orbitar',
    'fr': 'Orbiter',
    'de': 'Kreisen',
  },
  'dolly': {
    'en': 'Dolly',
    'ja': '前後移動',
    'ko': '줌 이동',
    'zh': '推拉',
    'es': 'Acercar',
    'fr': 'Travelling',
    'de': 'Dolly',
  },
  'rotate': {
    'en': 'Rotate',
    'ja': '回転',
    'ko': '회전',
    'zh': '旋转',
    'es': 'Rotar',
    'fr': 'Pivoter',
    'de': 'Drehen',
  },
  'scale': {
    'en': 'Scale',
    'ja': '拡大縮小',
    'ko': '크기',
    'zh': '缩放',
    'es': 'Escalar',
    'fr': 'Échelle',
    'de': 'Skalieren',
  },
  'duplicate': {
    'en': 'Duplicate',
    'ja': '複製',
    'ko': '복제',
    'zh': '复制',
    'es': 'Duplicar',
    'fr': 'Dupliquer',
    'de': 'Duplizieren',
  },
  'menu': {
    'en': 'Menu',
    'ja': 'メニュー',
    'ko': '메뉴',
    'zh': '菜单',
    'es': 'Menú',
    'fr': 'Menu',
    'de': 'Menü',
  },
  'cancel': {
    'en': 'Cancel',
    'ja': 'キャンセル',
    'ko': '취소',
    'zh': '取消',
    'es': 'Cancelar',
    'fr': 'Annuler',
    'de': 'Abbrechen',
  },
  'play': {
    'en': 'Play / Pause',
    'ja': '再生 / 停止',
    'ko': '재생 / 일시정지',
    'zh': '播放 / 暂停',
    'es': 'Reproducir',
    'fr': 'Lecture',
    'de': 'Wiedergabe',
  },
  'playhead': {
    'en': 'Scrub time',
    'ja': '再生位置',
    'ko': '시간 이동',
    'zh': '拖动时间',
    'es': 'Tiempo',
    'fr': 'Temps',
    'de': 'Zeit',
  },
  'trim': {
    'en': 'Trim',
    'ja': 'トリム',
    'ko': '트림',
    'zh': '修剪',
    'es': 'Recortar',
    'fr': 'Rogner',
    'de': 'Trimmen',
  },
  'slip': {
    'en': 'Slip media',
    'ja': 'スリップ',
    'ko': '슬립',
    'zh': '滑动素材',
    'es': 'Deslizar',
    'fr': 'Glisser',
    'de': 'Verschieben',
  },
  'keyframe': {
    'en': 'Keyframe',
    'ja': 'キーフレーム',
    'ko': '키프레임',
    'zh': '关键帧',
    'es': 'Fotograma clave',
    'fr': 'Image clé',
    'de': 'Keyframe',
  },
  'paint': {
    'en': 'Paint',
    'ja': '塗る',
    'ko': '칠하기',
    'zh': '绘制',
    'es': 'Pintar',
    'fr': 'Peindre',
    'de': 'Malen',
  },
  'draw': {
    'en': 'Draw',
    'ja': '描画',
    'ko': '그리기',
    'zh': '绘制',
    'es': 'Dibujar',
    'fr': 'Dessiner',
    'de': 'Zeichnen',
  },
  'toggle': {
    'en': 'Toggle',
    'ja': '切替',
    'ko': '전환',
    'zh': '切换',
    'es': 'Alternar',
    'fr': 'Basculer',
    'de': 'Umschalten',
  },
  'snap': {
    'en': 'Snap',
    'ja': 'スナップ',
    'ko': '스냅',
    'zh': '吸附',
    'es': 'Ajustar',
    'fr': 'Aimantation',
    'de': 'Einrasten',
  },
  'nosnap': {
    'en': 'Free move',
    'ja': 'スナップ解除',
    'ko': '스냅 끄기',
    'zh': '取消吸附',
    'es': 'Libre',
    'fr': 'Libre',
    'de': 'Frei',
  },
  'edit': {
    'en': 'Edit',
    'ja': '編集',
    'ko': '편집',
    'zh': '编辑',
    'es': 'Editar',
    'fr': 'Modifier',
    'de': 'Bearbeiten',
  },
  'rename': {
    'en': 'Rename',
    'ja': '名前変更',
    'ko': '이름 변경',
    'zh': '重命名',
    'es': 'Renombrar',
    'fr': 'Renommer',
    'de': 'Umbenennen',
  },
  'open': {
    'en': 'Open',
    'ja': '開く',
    'ko': '열기',
    'zh': '打开',
    'es': 'Abrir',
    'fr': 'Ouvrir',
    'de': 'Öffnen',
  },
  'reorder': {
    'en': 'Reorder',
    'ja': '並べ替え',
    'ko': '순서 변경',
    'zh': '排序',
    'es': 'Reordenar',
    'fr': 'Réorganiser',
    'de': 'Sortieren',
  },
  'nudge': {
    'en': 'Nudge',
    'ja': 'ステップ調整',
    'ko': '미세 이동',
    'zh': '微移',
    'es': 'Paso',
    'fr': 'Pas',
    'de': 'Schritt',
  },
  'setxy': {
    'en': 'Set X / Y',
    'ja': 'X / Y 調整',
    'ko': 'X / Y 설정',
    'zh': '调整 X / Y',
    'es': 'Ajustar X / Y',
    'fr': 'Régler X / Y',
    'de': 'X / Y setzen',
  },
  'movepoint': {
    'en': 'Move point',
    'ja': 'ポイントを移動',
    'ko': '포인트 이동',
    'zh': '移动控制点',
    'es': 'Mover punto',
    'fr': 'Déplacer le point',
    'de': 'Punkt bewegen',
  },
  'movestop': {
    'en': 'Move stop',
    'ja': '色を移動',
    'ko': '정지점 이동',
    'zh': '移动色标',
    'es': 'Mover parada',
    'fr': 'Déplacer arrêt',
    'de': 'Stopp bewegen',
  },
  'movepin': {
    'en': 'Move pin',
    'ja': 'ピンを移動',
    'ko': '핀 이동',
    'zh': '移动定位点',
    'es': 'Mover pin',
    'fr': 'Déplacer épingle',
    'de': 'Pin bewegen',
  },
  'threshold': {
    'en': 'Threshold',
    'ja': 'しきい値',
    'ko': '임계값',
    'zh': '阈值',
    'es': 'Umbral',
    'fr': 'Seuil',
    'de': 'Schwelle',
  },
  'interact': {
    'en': 'Interact',
    'ja': '直接操作',
    'ko': '직접 조작',
    'zh': '直接操作',
    'es': 'Interactuar',
    'fr': 'Interagir',
    'de': 'Steuern',
  },
  'preview': {
    'en': 'Preview',
    'ja': 'プレビュー',
    'ko': '미리보기',
    'zh': '预览',
    'es': 'Vista previa',
    'fr': 'Aperçu',
    'de': 'Vorschau',
  },
  'replace': {
    'en': 'Replace',
    'ja': '差し替え',
    'ko': '교체',
    'zh': '替换',
    'es': 'Reemplazar',
    'fr': 'Remplacer',
    'de': 'Ersetzen',
  },
  'fill': {
    'en': 'Fill shape',
    'ja': 'シェイプ塗り',
    'ko': '도형 채우기',
    'zh': '填充形状',
    'es': 'Rellenar',
    'fr': 'Remplir',
    'de': 'Füllen',
  },
  'assign': {
    'en': 'Assign',
    'ja': '割り当て',
    'ko': '지정',
    'zh': '指定',
    'es': 'Asignar',
    'fr': 'Assigner',
    'de': 'Zuweisen',
  },
  'pickcolor': {
    'en': 'Pick color',
    'ja': '色を選択',
    'ko': '색상 선택',
    'zh': '选色',
    'es': 'Elegir color',
    'fr': 'Choisir couleur',
    'de': 'Farbe wählen',
  },
  'constrain': {
    'en': 'Constrain',
    'ja': '軸固定 / 正円',
    'ko': '비율 고정',
    'zh': '锁定比例',
    'es': 'Restringir',
    'fr': 'Contraindre',
    'de': 'Beschränken',
  },
  'selecttool': {
    'en': 'Select tool',
    'ja': '選択ツールへ',
    'ko': '선택 도구',
    'zh': '切回选择工具',
    'es': 'Herramienta selección',
    'fr': 'Outil sélection',
    'de': 'Auswahlwerkzeug',
  },
  'run': {
    'en': 'Apply code',
    'ja': '反映',
    'ko': '반영',
    'zh': '应用代码',
    'es': 'Aplicar',
    'fr': 'Appliquer',
    'de': 'Anwenden',
  },
  'coarse': {
    'en': '10× Coarse',
    'ja': '10× 粗調整',
    'ko': '10× 크게',
    'zh': '10× 粗调',
    'es': '10× Rápido',
    'fr': '10× Rapide',
    'de': '10× Grob',
  },
  'done': {
    'en': 'Done',
    'ja': '完了',
    'ko': '완료',
    'zh': '完成',
    'es': 'Listo',
    'fr': 'Terminer',
    'de': 'Fertig',
  },
  'scrollrows': {
    'en': 'Scroll rows',
    'ja': '縦スクロール',
    'ko': '세로 스크롤',
    'zh': '垂直滚动',
    'es': 'Desplazar filas',
    'fr': 'Défiler lignes',
    'de': 'Zeilen scrollen',
  },
  'hscroll': {
    'en': 'Scroll time',
    'ja': '横スクロール',
    'ko': '가로 스크롤',
    'zh': '水平滚动',
    'es': 'Desplazar tiempo',
    'fr': 'Défiler temps',
    'de': 'Zeit scrollen',
  },
  'mirror': {
    'en': 'Mirror',
    'ja': '対称',
    'ko': '대칭',
    'zh': '对称',
    'es': 'Espejo',
    'fr': 'Symétrie',
    'de': 'Spiegeln',
  },
  'bend': {
    'en': 'Bend curve',
    'ja': 'カーブ変形',
    'ko': '곡선 조절',
    'zh': '弯曲曲线',
    'es': 'Curvar',
    'fr': 'Courber',
    'de': 'Kurve biegen',
  },
  'hold': {
    'en': 'Hold to compare',
    'ja': '長押しで比較',
    'ko': '길게 눌러 비교',
    'zh': '按住对比',
    'es': 'Mantener',
    'fr': 'Maintenir',
    'de': 'Halten',
  },
  'fullsize': {
    'en': 'Full canvas',
    'ja': '画面いっぱいに作成',
    'ko': '전체 화면 생성',
    'zh': '全画布创建',
    'es': 'Lienzo completo',
    'fr': 'Plein cadre',
    'de': 'Volle Größe',
  },
  'focus': {
    'en': 'Focus',
    'ja': 'フォーカス',
    'ko': '초점',
    'zh': '对焦',
    'es': 'Enfocar',
    'fr': 'Mise au point',
    'de': 'Fokus',
  },
  'foldall': {
    'en': 'Fold all',
    'ja': '全開閉',
    'ko': '모두 접기',
    'zh': '全部折叠',
    'es': 'Plegar todo',
    'fr': 'Tout plier',
    'de': 'Alle falten',
  },
  'clear': {
    'en': 'Clear',
    'ja': 'クリア',
    'ko': '지우기',
    'zh': '清除',
    'es': 'Limpiar',
    'fr': 'Effacer',
    'de': 'Leeren',
  },
  'dock': {
    'en': 'Dock / Split',
    'ja': 'タブ移動 / 分割',
    'ko': '탭 이동 / 분할',
    'zh': '停靠 / 分屏',
    'es': 'Acoplar / Dividir',
    'fr': 'Ancrer / Diviser',
    'de': 'Andocken / Teilen',
  },
  'resize': {
    'en': 'Resize',
    'ja': 'サイズ変更',
    'ko': '크기 조절',
    'zh': '调整大小',
    'es': 'Redimensionar',
    'fr': 'Redimensionner',
    'de': 'Größe ändern',
  },
  'mute': {
    'en': 'Mute',
    'ja': 'ミュート',
    'ko': '음소거',
    'zh': '静音',
    'es': 'Silenciar',
    'fr': 'Muet',
    'de': 'Stumm',
  },
  'close': {
    'en': 'Close',
    'ja': '閉じる',
    'ko': '닫기',
    'zh': '关闭',
    'es': 'Cerrar',
    'fr': 'Fermer',
    'de': 'Schließen',
  },
  'create': {
    'en': 'Create',
    'ja': '作成',
    'ko': '생성',
    'zh': '创建',
    'es': 'Crear',
    'fr': 'Créer',
    'de': 'Erstellen',
  },
  'settings': {
    'en': 'Settings',
    'ja': '設定',
    'ko': '설정',
    'zh': '设置',
    'es': 'Ajustes',
    'fr': 'Réglages',
    'de': 'Einstellungen',
  },
  'tab': {
    'en': 'Open as tab',
    'ja': 'タブで開く',
    'ko': '탭으로 열기',
    'zh': '作为标签打开',
    'es': 'Abrir en pestaña',
    'fr': 'Ouvrir en onglet',
    'de': 'Als Tab öffnen',
  },
  'scrubtime': {
    'en': 'Scrub / work area',
    'ja': '再生位置 / 範囲',
    'ko': '시간 / 작업 영역',
    'zh': '拖动时间 / 工作区',
    'es': 'Tiempo / rango',
    'fr': 'Temps / zone',
    'de': 'Zeit / Bereich',
  },
  'vzoom': {
    'en': 'Vertical drag to zoom',
    'ja': '縦ドラッグでズーム',
    'ko': '세로 드래그로 줌',
    'zh': '纵向拖动缩放',
    'es': 'Arrastre vertical: zoom',
    'fr': 'Glisser vertical : zoom',
    'de': 'Vertikal ziehen: Zoom',
  },
  'pick': {
    'en': 'Pick',
    'ja': '確定',
    'ko': '선택',
    'zh': '选取',
    'es': 'Elegir',
    'fr': 'Choisir',
    'de': 'Wählen',
  },
};

/// Built-in 7-language one-line summaries for every workspace pane, Home, and shipped Vism panel.
/// Native panes and Vism panels pass a short key (or custom string / locale map) into [PaneSummary].
const Map<String, Map<String, String>> paneSummaryLexicon = {
  'media': {
    'en': 'Browse and place project & disk media',
    'ja': 'プロジェクト・ローカル素材を閲覧・配置',
    'ko': '프로젝트 및 로컬 미디어 탐색·배치',
    'zh': '浏览并放置项目与本地素材',
    'es': 'Explorar y colocar medios del proyecto',
    'fr': 'Parcourir et placer les médias',
    'de': 'Projekt- & lokale Medien platzieren',
  },
  'effects': {
    'en': 'Apply layer/shader effects and looks',
    'ja': 'エフェクト・シェーダー・ルックを適用',
    'ko': '레이어·셰이더 이펙트와 룩 적용',
    'zh': '应用图层与着色器效果及外观',
    'es': 'Aplicar efectos, shaders y looks',
    'fr': 'Appliquer effets, shaders et looks',
    'de': 'Effekte, Shader und Looks anwenden',
  },
  'fonts': {
    'en': 'Pick fonts and composite script rules',
    'ja': 'フォント選択と合成フォント設定',
    'ko': '글꼴 선택 및 합성 글꼴 규칙',
    'zh': '选择字体与复合字形规则',
    'es': 'Elegir fuentes y reglas compuestas',
    'fr': 'Choisir polices et règles composites',
    'de': 'Schriften & Mischschrift-Regeln wählen',
  },
  'colors': {
    'en': 'Edit fills, gradients, and palettes',
    'ja': '塗り・グラデ編集とカラーパレット',
    'ko': '채우기·그라데이션 편집과 팔레트',
    'zh': '编辑填充、渐变与调色板',
    'es': 'Editar rellenos, degradados y paletas',
    'fr': 'Éditer fonds, dégradés et palettes',
    'de': 'Füllungen, Verläufe & Paletten bearbeiten',
  },
  'create': {
    'en': 'Add layers, 3D, materials & expressions',
    'ja': 'レイヤー・3D・質感・式を追加',
    'ko': '레이어·3D·재질·표현식 추가',
    'zh': '添加图层、3D、材质与表达式',
    'es': 'Añadir capas, 3D, materiales y expresiones',
    'fr': 'Ajouter calques, 3D, matières et expressions',
    'de': 'Ebenen, 3D, Materialien & Ausdrücke hinzufügen',
  },
  'looks': {
    'en': 'Save, manage, and apply looks & elements',
    'ja': 'ルックとエレメントを保存・管理・適用',
    'ko': '룩과 엘리먼트 저장·관리·적용',
    'zh': '保存、管理并应用外观与元素',
    'es': 'Guardar, gestionar y aplicar looks y elementos',
    'fr': 'Enregistrer, gérer et appliquer looks et éléments',
    'de': 'Looks & Elemente speichern, verwalten und anwenden',
  },
  'stage': {
    'en': 'Draw, move, and frame layers on canvas',
    'ja': 'キャンバス上でレイヤーを描画・操作',
    'ko': '캔버스에서 레이어 그리기·이동·프레이밍',
    'zh': '在画布上绘制、移动与构图图层',
    'es': 'Dibujar, mover y encuadrar capas',
    'fr': 'Dessiner, déplacer et cadrer sur le canevas',
    'de': 'Ebenen auf der Bühne zeichnen & bewegen',
  },
  'camera view': {
    'en': 'View-only preview through active camera',
    'ja': 'アクティブカメラのプレビュー（閲覧専用）',
    'ko': '활성 카메라 기준 보기 전용 미리보기',
    'zh': '当前活动摄像机的只读预览',
    'es': 'Vista previa de solo lectura de la cámara activa',
    'fr': 'Aperçu lecture seule de la caméra active',
    'de': 'Nur-Ansicht der aktiven Kamera',
  },
  'inspector': {
    'en': 'Edit selected layer cards & stage props',
    'ja': '選択レイヤーとステージの設定を編集',
    'ko': '선택 레이어 카드와 스테이지 속성 편집',
    'zh': '编辑所选图层卡片与舞台属性',
    'es': 'Editar tarjetas de capa y ajustes de escena',
    'fr': 'Modifier les cartes du calque et de la scène',
    'de': 'Ebenen-Karten & Bühneneigenschaften bearbeiten',
  },
  'agent': {
    'en': 'Chat with ACP agents to inspect or edit',
    'ja': 'ACPエージェントと対話・シーン編集',
    'ko': 'ACP 에이전트와 대화·장면 편집',
    'zh': '与 ACP 代理对话以检查或编辑场景',
    'es': 'Chatear con agentes ACP para inspeccionar o editar',
    'fr': 'Discuter avec des agents ACP pour inspecter ou éditer',
    'de': 'Mit ACP-Agenten chatten, prüfen oder bearbeiten',
  },
  'timeline': {
    'en': 'Play, order layers, trim bars & keys',
    'ja': '再生・レイヤー順・尺とキーを編集',
    'ko': '재생, 레이어 순서, 길이 및 키프레임 편집',
    'zh': '播放、排序图层、修剪时长与关键帧',
    'es': 'Reproducir, ordenar capas, recortar y claves',
    'fr': 'Lire, ordonner calques, rogner et images clés',
    'de': 'Wiedergabe, Ebenenfolge, Trimmen & Keyframes',
  },
  'code': {
    'en': 'Edit layer shader, script & guide cells',
    'ja': 'レイヤーの式・シェーダー・ガイドを編集',
    'ko': '레이어 셰이더·스크립트·가이드 셀 편집',
    'zh': '编辑图层着色器、脚本与指南单元',
    'es': 'Editar shaders, scripts y guías por celda',
    'fr': 'Éditer shaders, scripts et guides par cellule',
    'de': 'Shader-, Skript- & Guide-Zellen bearbeiten',
  },
  'ease': {
    'en': 'Shape keyframe easing curves & stacks',
    'ja': 'キーフレームのイージング曲線を編集',
    'ko': '키프레임 이징 곡선 및 프리셋 편집',
    'zh': '调整关键帧缓动曲线与预设',
    'es': 'Ajustar curvas de suavizado de claves',
    'fr': 'Sculpter les courbes d’interpolation',
    'de': 'Keyframe-Easing-Kurven & Presets formen',
  },
  'depth': {
    'en': 'Top-down camera focus & focal radar',
    'ja': 'カメラ焦点と焦点距離の俯瞰レーダー',
    'ko': '카메라 초점과 초점거리 상단 레이더',
    'zh': '俯视摄像机焦点与焦距雷达',
    'es': 'Radar cenital de enfoque y distancia focal',
    'fr': 'Radar zénithal de mise au point et focale',
    'de': 'Kamera-Fokus & Brennweiten-Radar von oben',
  },
  'tool panel': {
    'en': 'Launch built-in tools & Vism panels',
    'ja': '内蔵ツールと Vism パネルを開く',
    'ko': '내장 도구와 Vism 패널 열기',
    'zh': '启动内置工具与 Vism 面板',
    'es': 'Abrir herramientas y paneles Vism',
    'fr': 'Ouvrir les outils intégrés et panneaux Vism',
    'de': 'Integrierte Tools & Vism-Panels starten',
  },
  'blend': {
    'en': 'Edit layer blend modes & track mattes',
    'ja': '全レイヤーの描画モードとマットを編集',
    'ko': '레이어 블렌드 모드와 트랙 매트 편집',
    'zh': '编辑图层混合模式与轨道遮罩',
    'es': 'Editar modos de fusión y mates de pista',
    'fr': 'Modifier modes de fusion et caches de piste',
    'de': 'Mischmodi & Track-Mattes bearbeiten',
  },
  'align': {
    'en': 'Align & distribute layers on canvas',
    'ja': 'レイヤーを整列・等間隔配置',
    'ko': '레이어 정렬 및 균등 배치',
    'zh': '对齐与等距分布图层',
    'es': 'Alinear y distribuir capas en el lienzo',
    'fr': 'Aligner et répartir les calques',
    'de': 'Ebenen ausrichten & gleichmäßig verteilen',
  },
  'home': {
    'en': 'Open, create, export projects & settings',
    'ja': 'プロジェクト管理・サンプル・設定',
    'ko': '프로젝트 열기·생성·내보내기 및 설정',
    'zh': '打开、新建、导出项目与设置',
    'es': 'Abrir, crear, exportar proyectos y ajustes',
    'fr': 'Ouvrir, créer, exporter des projets et réglages',
    'de': 'Projekte öffnen, erstellen, exportieren & Einstellungen',
  },
  'auto lyric': {
    'en': 'Animate, split & beat-sync lyric text',
    'ja': '歌詞テキストのアニメーション・分解・拍同期',
    'ko': '가사 텍스트 애니메이션·분할·박자 동기화',
    'zh': '歌词文本动画、拆分与节拍同步',
    'es': 'Animar, dividir y sincronizar letras al pulso',
    'fr': 'Animer, découper et synchroniser les paroles',
    'de': 'Songtexte animieren, teilen & zum Beat synchronisieren',
  },
  'data driver': {
    'en': 'Bind sample CSV rows & ticker/bar rigs',
    'ja': 'サンプル CSV の行送り・データ連携',
    'ko': '샘플 CSV 행 전환 및 데이터 리그',
    'zh': '绑定示例 CSV 行与数据驱动联动',
    'es': 'Vincular filas CSV de muestra y rigs de datos',
    'fr': 'Lier des lignes CSV d’exemple et rigs de données',
    'de': 'Beispiel-CSV-Zeilen & Daten-Rigs verknüpfen',
  },
  'keyframe rig': {
    'en': 'Duplicate, mark, unkey & jump by beat',
    'ja': '複製・マーカー・キー削除・拍移動',
    'ko': '복제·마커·키 삭제·박자 점프',
    'zh': '复制、标记、删帧与按拍跳转',
    'es': 'Duplicar, marcar, quitar claves y saltar por pulso',
    'fr': 'Dupliquer, marquer, dé-clé et sauter au tempo',
    'de': 'Duplizieren, markieren, Keys löschen & im Takt springen',
  },
  'quick rig': {
    'en': 'Snap anchor, fill swatch & signal rigs',
    'ja': 'アンカー・塗り・オーディオ/回転リグ',
    'ko': '앵커 스냅·색상 채우기·시그널 리그',
    'zh': '吸附锚点、填色与信号联动',
    'es': 'Ancla, muestras de color y rigs de señal',
    'fr': 'Ancrage, nuancier et rigs de signaux',
    'de': 'Anker, Farbfelder & Signal-Rigs anwenden',
  },
  'stagger': {
    'en': 'Offset or align selected layer starts',
    'ja': '選択レイヤーの開始位置をずらす・揃える',
    'ko': '선택 레이어 시작 시간 순차 오프셋·정렬',
    'zh': '错开或对齐所选图层的起始时间',
    'es': 'Escalonar o alinear inicios de capas',
    'fr': 'Décaler ou aligner le début des calques',
    'de': 'Startzeiten gewählter Ebenen staffeln oder ausrichten',
  },
  'vism showcase': {
    'en': 'Interactive Vism UI gallery (demo only)',
    'ja': 'Vism UI 部品の体験デモ（編集なし）',
    'ko': 'Vism UI 구성요소 체험 데모 (편집 없음)',
    'zh': 'Vism UI 组件交互演示（仅预览）',
    'es': 'Galería interactiva Vism UI (solo demo)',
    'fr': 'Galerie interactive Vism UI (démo uniquement)',
    'de': 'Interaktive Vism-UI-Galerie (nur Demo)',
  },
};

/// One-line pane/tool identity & summary displayed on the left side of [ActionHintBar].
@immutable
class PaneSummary {
  const PaneSummary(this.title, this.summary, {this.localized});

  /// Builds a [PaneSummary] for a Vism custom panel from optional `render(ctx)` `about`
  /// (string or `{ en, ja, ... }` map), `// --about:` metadata, and built-in lexicon fallback.
  factory PaneSummary.fromVism(
    String title, {
    Object? about,
    String fallbackAbout = '',
  }) {
    if (about is Map) {
      final map = ActionHint._stringMap(about);
      if (map.isNotEmpty) {
        return PaneSummary(
          title,
          map['en'] ?? map.values.first,
          localized: map,
        );
      }
    }
    if (about is String && about.trim().isNotEmpty) {
      return PaneSummary(title, about.trim());
    }
    final key = title.trim().toLowerCase();
    if (paneSummaryLexicon.containsKey(key)) {
      return PaneSummary(title, key);
    }
    return PaneSummary(title, fallbackAbout.trim());
  }

  final String title;

  /// Either a key in [paneSummaryLexicon] (`'effects'`, `'stage'`) or a plain fallback sentence.
  final String summary;

  /// Optional inline `{ 'en': '...', 'ja': '...' }` overrides (e.g. from Vism scripts).
  final Map<String, String>? localized;

  /// Resolves the localized 1-line summary for [lang].
  String resolve([String? lang]) {
    final code = (lang ?? ActionHintsController._languageResolver())
        .toLowerCase();
    final map = localized;
    if (map != null && map.isNotEmpty) {
      final exact = map[code] ?? map['en'] ?? map.values.first;
      return _lookupSummary(exact, code);
    }
    final bySummary = _lookupSummary(summary, code);
    if (bySummary.isNotEmpty) return bySummary;
    final byTitle = paneSummaryLexicon[title.trim().toLowerCase()];
    if (byTitle != null) return byTitle[code] ?? byTitle['en'] ?? '';
    return '';
  }

  static String _lookupSummary(String raw, String code) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final entry = paneSummaryLexicon[trimmed.toLowerCase()];
    if (entry != null) {
      return entry[code] ?? entry['en'] ?? trimmed;
    }
    return trimmed;
  }

  @override
  bool operator ==(Object other) =>
      other is PaneSummary &&
      other.title == title &&
      other.summary == summary &&
      mapEquals(other.localized, localized);

  @override
  int get hashCode => Object.hash(
    title,
    summary,
    localized == null ? null : Object.hashAll(localized!.entries),
  );
}

/// One gesture/key → localized label entry displayed in the bottom [ActionHintBar].
@immutable
class ActionHint {
  const ActionHint(
    this.input,
    this.verb, {
    this.customKey = '',
    this.localized,
  });

  const ActionHint.lmb(this.verb, {this.localized})
    : input = HintInput.lmb,
      customKey = '';
  const ActionHint.dblClick(this.verb, {this.localized})
    : input = HintInput.dblClick,
      customKey = '';
  const ActionHint.rmb(this.verb, {this.localized})
    : input = HintInput.rmb,
      customKey = '';
  const ActionHint.mmb(this.verb, {this.localized})
    : input = HintInput.mmb,
      customKey = '';
  const ActionHint.drag(this.verb, {this.localized})
    : input = HintInput.drag,
      customKey = '';
  const ActionHint.scroll(this.verb, {this.localized})
    : input = HintInput.scroll,
      customKey = '';
  const ActionHint.shift(this.verb, {this.localized})
    : input = HintInput.shift,
      customKey = '';
  const ActionHint.alt(this.verb, {this.localized})
    : input = HintInput.alt,
      customKey = '';
  const ActionHint.cmd(this.verb, {this.localized})
    : input = HintInput.cmd,
      customKey = '';
  const ActionHint.space(this.verb, {this.localized})
    : input = HintInput.space,
      customKey = '';
  const ActionHint.esc(this.verb, {this.localized})
    : input = HintInput.esc,
      customKey = '';
  const ActionHint.enter(this.verb, {this.localized})
    : input = HintInput.enter,
      customKey = '';
  const ActionHint.del(this.verb, {this.localized})
    : input = HintInput.del,
      customKey = '';
  const ActionHint.arrows(this.verb, {this.localized})
    : input = HintInput.arrows,
      customKey = '';
  const ActionHint.key(this.customKey, this.verb, {this.localized})
    : input = HintInput.key;
  const ActionHint.text(this.verb, {this.localized})
    : input = HintInput.none,
      customKey = '';

  final HintInput input;
  final String customKey;

  /// Either a built-in lexicon key (`'apply'`, `'fine'`) or a fallback display string.
  final String verb;

  /// Optional inline `{ 'en': '...', 'ja': '...' }` overrides (also used by Vism JSON).
  final Map<String, String>? localized;

  /// Resolves the display label for [lang] (defaults to the bound app language).
  String resolve([String? lang]) {
    final code = (lang ?? ActionHintsController._languageResolver())
        .toLowerCase();
    final map = localized;
    if (map != null && map.isNotEmpty) {
      final exact = map[code] ?? map['en'] ?? map.values.first;
      return _lookupLexicon(exact, code);
    }
    return _lookupLexicon(verb, code);
  }

  static String _lookupLexicon(String raw, String code) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final key = trimmed.toLowerCase();
    final entry = actionHintLexicon[key];
    if (entry != null) {
      return entry[code] ?? entry['en'] ?? trimmed;
    }
    return trimmed;
  }

  /// Parses one Vism JSON hint entry:
  /// - `"reset"` -> `[ActionHint.text("reset")]`
  /// - `{ "en": "Angle", "ja": "角度" }` -> localized text hint
  /// - `{ "key": "drag", "label": "fine" | { "en": "...", "ja": "..." } }` -> structured key+label hint
  static ActionHint? fromJson(Object? raw) {
    if (raw is String) {
      final s = raw.trim();
      if (s.isEmpty) return null;
      return ActionHint.text(s);
    }
    if (raw is! Map) return null;
    final hasStructured = raw.containsKey('label') || raw.containsKey('key');
    if (!hasStructured) {
      final map = _stringMap(raw);
      if (map.isEmpty) return null;
      return ActionHint(
        HintInput.none,
        map['en'] ?? map.values.first,
        localized: map,
      );
    }
    final (input, customKey) = HintInput.parse(raw['key']?.toString() ?? '');
    final rawLabel = raw['label'];
    if (rawLabel is Map) {
      final map = _stringMap(rawLabel);
      if (map.isEmpty) return null;
      return ActionHint(
        input,
        map['en'] ?? map.values.first,
        customKey: customKey,
        localized: map,
      );
    }
    final label = rawLabel?.toString().trim() ?? '';
    if (label.isEmpty) return null;
    return ActionHint(input, label, customKey: customKey);
  }

  /// Parses `hints` (array) and/or `hint` (string or locale map) from a Vism node JSON map.
  static List<ActionHint> parseNodeHints(Map raw) {
    final out = <ActionHint>[];
    final rawHints = raw['hints'];
    if (rawHints is List) {
      for (final item in rawHints) {
        final parsed = ActionHint.fromJson(item);
        if (parsed != null) out.add(parsed);
      }
    }
    if (out.isEmpty && raw['hint'] != null) {
      final parsed = ActionHint.fromJson(raw['hint']);
      if (parsed != null) out.add(parsed);
    }
    return out;
  }

  static Map<String, String> _stringMap(Map raw) => {
    for (final e in raw.entries)
      if (e.key != null && e.value != null && e.value.toString().isNotEmpty)
        e.key.toString().toLowerCase(): e.value.toString(),
  };

  @override
  bool operator ==(Object other) =>
      other is ActionHint &&
      other.input == input &&
      other.customKey == customKey &&
      other.verb == verb &&
      mapEquals(other.localized, localized);

  @override
  int get hashCode => Object.hash(
    input,
    customKey,
    verb,
    localized == null ? null : Object.hashAll(localized!.entries),
  );
}

/// Global lightweight stack of active hover/context hints fed into [ActionHintBar].
/// Nested [HintRegion]s automatically resolve to the innermost hovered widget.
class ActionHintsController extends ChangeNotifier {
  static String Function() _languageResolver = () => 'en';
  static Listenable? _languageRevision;

  /// Binds the app-wide language resolver and revision notifier (called once at startup).
  static void bindLanguage({
    required String Function() resolve,
    required Listenable revision,
  }) {
    _languageRevision?.removeListener(instance._onLanguageChanged);
    _languageResolver = resolve;
    _languageRevision = revision;
    revision.addListener(instance._onLanguageChanged);
    instance._onLanguageChanged();
  }

  ActionHintsController._({bool listenSettings = true, String? initialLanguage})
    : _language = ValueNotifier<String>(
        initialLanguage ?? _languageResolver(),
      ) {
    if (listenSettings) {
      _languageRevision?.addListener(_onLanguageChanged);
    }
  }

  /// Creates an isolated controller for previews or tests without touching global state.
  factory ActionHintsController.detached({
    List<ActionHint> baseline = const [],
    PaneSummary? baselinePane,
    String? language,
  }) =>
      ActionHintsController._(listenSettings: false, initialLanguage: language)
        ..setBaseline(baseline)
        ..setBaselinePane(baselinePane);

  static final ActionHintsController instance = ActionHintsController._();

  final List<({Object token, List<ActionHint> hints})> _stack = [];
  final List<({Object token, PaneSummary summary})> _paneStack = [];
  List<ActionHint> _baseline = const [];
  PaneSummary? _baselinePane;
  final ValueNotifier<String> _language;
  bool _notifyScheduled = false;

  void _notify() {
    if (!hasListeners) return;
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.persistentCallbacks ||
        phase == SchedulerPhase.midFrameMicrotasks) {
      if (_notifyScheduled) return;
      _notifyScheduled = true;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        _notifyScheduled = false;
        notifyListeners();
      });
      return;
    }
    notifyListeners();
  }

  /// Current resolved 2-letter language code (rebuilds listeners live when Settings → Language changes).
  ValueListenable<String> get language => _language;

  /// Active hints to render right now (innermost hovered region, else workspace [baseline]).
  List<ActionHint> get current =>
      _stack.isNotEmpty ? _stack.last.hints : _baseline;

  /// Fallback baseline hints shown when no specific [HintRegion] is hovered.
  List<ActionHint> get baseline => _baseline;

  /// Active pane/tool summary under the pointer (innermost [PaneSummaryRegion], else [_baselinePane]).
  PaneSummary? get currentPane =>
      _paneStack.isNotEmpty ? _paneStack.last.summary : _baselinePane;

  /// Fallback pane summary shown when no [PaneSummaryRegion] is hovered.
  PaneSummary? get baselinePane => _baselinePane;

  /// True when a specific widget hover region is overriding the default baseline.
  bool get hasHoverOverride => _stack.isNotEmpty;

  void _onLanguageChanged() {
    final next = _languageResolver();
    if (_language.value != next) {
      _language.value = next;
    }
    _notify();
  }

  /// Refreshes the cached language after the bound language source changes.
  void syncLanguage() => _onLanguageChanged();

  /// Sets the fallback baseline hints shown when no specific [HintRegion] is hovered.
  void setBaseline(List<ActionHint> hints) {
    if (listEquals(_baseline, hints)) return;
    _baseline = List.unmodifiable(hints);
    if (_stack.isEmpty) _notify();
  }

  /// Sets the fallback pane summary shown when no [PaneSummaryRegion] is hovered.
  void setBaselinePane(PaneSummary? summary) {
    if (_baselinePane == summary) return;
    _baselinePane = summary;
    if (_paneStack.isEmpty) _notify();
  }

  /// Registers or updates [summary] for pane hover [token] at the top of the pane stack.
  void enterPane(Object token, PaneSummary summary) {
    final idx = _paneStack.indexWhere((e) => identical(e.token, token));
    if (idx >= 0) {
      if (_paneStack[idx].summary == summary && idx == _paneStack.length - 1) {
        return;
      }
      _paneStack.removeAt(idx);
    }
    _paneStack.add((token: token, summary: summary));
    _notify();
  }

  /// Updates an already-hovered pane [token] in place without changing stack depth.
  void updatePane(Object token, PaneSummary summary) {
    final idx = _paneStack.indexWhere((e) => identical(e.token, token));
    if (idx < 0) return;
    if (_paneStack[idx].summary == summary) return;
    _paneStack[idx] = (token: token, summary: summary);
    if (idx == _paneStack.length - 1) _notify();
  }

  /// Removes [token] from the active pane summary stack.
  void leavePane(Object token) {
    final idx = _paneStack.indexWhere((e) => identical(e.token, token));
    if (idx < 0) return;
    final wasTop = idx == _paneStack.length - 1;
    _paneStack.removeAt(idx);
    if (wasTop) _notify();
  }

  /// Registers or updates [hints] for hover [token] at the top of the active stack.
  void enter(Object token, List<ActionHint> hints) {
    if (hints.isEmpty) {
      leave(token);
      return;
    }
    final idx = _stack.indexWhere((e) => identical(e.token, token));
    if (idx >= 0) {
      if (listEquals(_stack[idx].hints, hints) && idx == _stack.length - 1) {
        return;
      }
      _stack.removeAt(idx);
    }
    _stack.add((token: token, hints: List.unmodifiable(hints)));
    _notify();
  }

  /// Updates an already-hovered [token] in place without changing stack depth.
  void update(Object token, List<ActionHint> hints) {
    final idx = _stack.indexWhere((e) => identical(e.token, token));
    if (idx < 0) return;
    if (hints.isEmpty) {
      _stack.removeAt(idx);
      _notify();
      return;
    }
    if (listEquals(_stack[idx].hints, hints)) return;
    _stack[idx] = (token: token, hints: List.unmodifiable(hints));
    if (idx == _stack.length - 1) _notify();
  }

  /// Removes [token] from the active hover stack (safe to call redundantly on dispose).
  void leave(Object token) {
    final idx = _stack.indexWhere((e) => identical(e.token, token));
    if (idx < 0) return;
    final wasTop = idx == _stack.length - 1;
    _stack.removeAt(idx);
    if (wasTop) _notify();
  }

  /// Clears all hovered regions and pane contexts (for tests or window transitions).
  void clear() {
    if (_stack.isEmpty && _paneStack.isEmpty) return;
    _stack.clear();
    _paneStack.clear();
    _notify();
  }
}

/// One-line hover wrapper that publishes a pane/tool [PaneSummary] to the bottom [ActionHintBar].
class PaneSummaryRegion extends StatefulWidget {
  const PaneSummaryRegion({
    super.key,
    required this.summary,
    required this.child,
    this.enabled = true,
  });

  final PaneSummary summary;
  final Widget child;
  final bool enabled;

  @override
  State<PaneSummaryRegion> createState() => _PaneSummaryRegionState();
}

class _PaneSummaryRegionState extends State<PaneSummaryRegion> {
  final Object _token = Object();
  bool _hovered = false;

  @override
  void didUpdateWidget(PaneSummaryRegion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_hovered) return;
    if (!widget.enabled) {
      ActionHintsController.instance.leavePane(_token);
    } else if (oldWidget.summary != widget.summary) {
      ActionHintsController.instance.updatePane(_token, widget.summary);
    }
  }

  @override
  void dispose() {
    if (_hovered) ActionHintsController.instance.leavePane(_token);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    return MouseRegion(
      hitTestBehavior: HitTestBehavior.translucent,
      onEnter: (_) {
        _hovered = true;
        ActionHintsController.instance.enterPane(_token, widget.summary);
      },
      onExit: (_) {
        _hovered = false;
        ActionHintsController.instance.leavePane(_token);
      },
      child: widget.child,
    );
  }
}

/// One-line hover wrapper that publishes contextual [hints] to the bottom [ActionHintBar].
class HintRegion extends StatefulWidget {
  const HintRegion({
    super.key,
    required this.hints,
    required this.child,
    this.enabled = true,
  });

  final List<ActionHint> hints;
  final Widget child;
  final bool enabled;

  @override
  State<HintRegion> createState() => _HintRegionState();
}

class _HintRegionState extends State<HintRegion> {
  final Object _token = Object();
  bool _hovered = false;

  @override
  void didUpdateWidget(HintRegion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_hovered) return;
    if (!widget.enabled || widget.hints.isEmpty) {
      ActionHintsController.instance.leave(_token);
    } else if (!listEquals(oldWidget.hints, widget.hints)) {
      ActionHintsController.instance.update(_token, widget.hints);
    }
  }

  @override
  void dispose() {
    if (_hovered) ActionHintsController.instance.leave(_token);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled || widget.hints.isEmpty) return widget.child;
    return MouseRegion(
      hitTestBehavior: HitTestBehavior.translucent,
      onEnter: (_) {
        _hovered = true;
        ActionHintsController.instance.enter(_token, widget.hints);
      },
      onExit: (_) {
        _hovered = false;
        ActionHintsController.instance.leave(_token);
      },
      child: widget.child,
    );
  }
}

/// Ergonomic one-liner extension so any Flutter widget can publish bottom-bar hints or pane summaries in place.
extension ActionHintWidgetExt on Widget {
  Widget withHints(List<ActionHint> hints, {bool enabled = true}) =>
      enabled && hints.isNotEmpty
      ? HintRegion(hints: hints, child: this)
      : this;

  Widget withPaneSummary(PaneSummary summary, {bool enabled = true}) =>
      enabled ? PaneSummaryRegion(summary: summary, child: this) : this;
}
