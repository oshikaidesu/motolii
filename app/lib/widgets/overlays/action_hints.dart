// Universal, zero-ceremony contextual action hints (Blender-style bottom bar) shared by Flutter UI and Vism scripts.
import 'package:flutter/foundation.dart'
    show ChangeNotifier, ValueListenable, ValueNotifier, listEquals, mapEquals;
import 'package:flutter/widgets.dart';

import 'package:motolii/storage/io/host_platform.dart' show hostIsMacOS;
import 'package:motolii/storage/media/guide_translator.dart'
    show GuideTranslator;
import 'package:motolii/storage/project/window_settings.dart' show WindowFile;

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
};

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

  /// Resolves the display label for [lang] (defaults to [GuideTranslator.targetLanguage]).
  String resolve([String? lang]) {
    final code = (lang ?? GuideTranslator.targetLanguage()).toLowerCase();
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
  ActionHintsController._({bool listenSettings = true, String? initialLanguage})
    : _language = ValueNotifier<String>(
        initialLanguage ?? GuideTranslator.targetLanguage(),
      ) {
    if (listenSettings) {
      WindowFile.languageRevision.addListener(_onLanguageChanged);
    }
  }

  /// Creates an isolated controller for previews or tests without touching global state.
  factory ActionHintsController.detached({
    List<ActionHint> baseline = const [],
    String? language,
  }) =>
      ActionHintsController._(listenSettings: false, initialLanguage: language)
        ..setBaseline(baseline);

  static final ActionHintsController instance = ActionHintsController._();

  final List<({Object token, List<ActionHint> hints})> _stack = [];
  List<ActionHint> _baseline = const [];
  final ValueNotifier<String> _language;

  /// Current resolved 2-letter language code (rebuilds listeners live when Settings → Language changes).
  ValueListenable<String> get language => _language;

  /// Active hints to render right now (innermost hovered region, else workspace [baseline]).
  List<ActionHint> get current =>
      _stack.isNotEmpty ? _stack.last.hints : _baseline;

  /// True when a specific widget hover region is overriding the default baseline.
  bool get hasHoverOverride => _stack.isNotEmpty;

  void _onLanguageChanged() {
    final next = GuideTranslator.targetLanguage();
    if (_language.value != next) {
      _language.value = next;
    }
    notifyListeners();
  }

  /// Refreshes the cached language (useful in tests after overriding `GuideTranslator.targetLocaleOverride`).
  void syncLanguage() => _onLanguageChanged();

  /// Sets the fallback baseline hints shown when no specific [HintRegion] is hovered.
  void setBaseline(List<ActionHint> hints) {
    if (listEquals(_baseline, hints)) return;
    _baseline = List.unmodifiable(hints);
    if (_stack.isEmpty) notifyListeners();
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
    notifyListeners();
  }

  /// Updates an already-hovered [token] in place without changing stack depth.
  void update(Object token, List<ActionHint> hints) {
    final idx = _stack.indexWhere((e) => identical(e.token, token));
    if (idx < 0) return;
    if (hints.isEmpty) {
      _stack.removeAt(idx);
      notifyListeners();
      return;
    }
    if (listEquals(_stack[idx].hints, hints)) return;
    _stack[idx] = (token: token, hints: List.unmodifiable(hints));
    if (idx == _stack.length - 1) notifyListeners();
  }

  /// Removes [token] from the active hover stack (safe to call redundantly on dispose).
  void leave(Object token) {
    final idx = _stack.indexWhere((e) => identical(e.token, token));
    if (idx < 0) return;
    final wasTop = idx == _stack.length - 1;
    _stack.removeAt(idx);
    if (wasTop) notifyListeners();
  }

  /// Clears all hovered regions (for tests or window transitions).
  void clear() {
    if (_stack.isEmpty) return;
    _stack.clear();
    notifyListeners();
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
      opaque: false,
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

/// Ergonomic one-liner extension so any Flutter widget can publish bottom-bar hints in place.
extension ActionHintWidgetExt on Widget {
  Widget withHints(List<ActionHint> hints, {bool enabled = true}) =>
      enabled && hints.isNotEmpty
      ? HintRegion(hints: hints, child: this)
      : this;
}
