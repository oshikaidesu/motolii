// Collapsible ACP thought card with offline app-language auto-translation via GuideTranslator.
import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:naked_ui/naked_ui.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/io/bounded_map.dart' show putBounded;
import 'package:motolii/storage/media/guide_translator.dart'
    show
        GuideTranslateResult,
        GuideTranslator,
        detectGuideLanguage,
        protectMarkdown;
import 'package:motolii/storage/project/window_settings.dart' show WindowFile;
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;
import 'package:motolii/widgets/primitives/disclosure_triangle.dart'
    show DisclosureTriangle;

/// Debounce window while a thought entry is actively streaming chunks.
Duration thoughtTranslationDebounce = const Duration(milliseconds: 650);

/// Detects the primary language of an agent thought, tolerating quoted user
/// phrases in another script (e.g. an English thought quoting Japanese input)
/// as well as Japanese thoughts referencing unquoted filenames or identifiers.
String detectThoughtLanguage(String text) {
  final cleaned = protectMarkdown(text).masked;
  final jpKana = RegExp(r'[\u3040-\u309F\u30A0-\u30FF]')
      .allMatches(cleaned)
      .length;
  final hangul = RegExp(r'[\uAC00-\uD7AF]').allMatches(cleaned).length;
  final cjk = RegExp(r'[\u4E00-\u9FFF]').allMatches(cleaned).length;
  // Strip filenames/paths/snake_case identifiers so Japanese technical thoughts
  // mentioning `agent_composer.dart` aren't misread as English prose.
  final withoutPaths = cleaned.replaceAll(
    RegExp(r'[A-Za-z0-9_./:-]*[_./:][A-Za-z0-9_./:-]+'),
    ' ',
  );
  final proseWords = RegExp(r'\b[A-Za-z]{2,}\b').allMatches(withoutPaths);
  var wordCount = 0;
  var proseChars = 0;
  for (final m in proseWords) {
    wordCount++;
    proseChars += m.end - m.start;
  }
  final nonLatin = jpKana + hangul + cjk;
  if (wordCount >= 6 && proseChars >= 24 && proseChars > nonLatin * 2) {
    return 'en';
  }
  return detectGuideLanguage(text);
}

/// Clears the in-memory thought translation cache (for tests).
void clearThoughtTranslationCache() => _ThoughtTranslationQueue.clear();

class _ThoughtJob {
  _ThoughtJob(this.key, this.text, this.src, this.dst);

  final String key;
  final String text;
  final String src;
  final String dst;
  final Completer<GuideTranslateResult> done =
      Completer<GuideTranslateResult>();
}

/// Bounded in-memory LRU cache + serialized LIFO queue so scrolling or streaming
/// thoughts never spawns parallel Bergamot subprocesses or flickers on rebuild.
class _ThoughtTranslationQueue {
  static const _maxEntries = 240;
  static final _cache = <String, String>{};
  static final _pending = <_ThoughtJob>[];
  static final _inFlight = <String, Future<GuideTranslateResult>>{};
  static bool _draining = false;

  static String _key(String src, String dst, String text) =>
      '$src->$dst\n$text';

  static String? lookup(String src, String dst, String text) {
    final k = _key(src, dst, text);
    final hit = _cache.remove(k);
    if (hit != null) _cache[k] = hit;
    return hit;
  }

  static void _remember(String key, String translated) {
    putBounded(
      _cache,
      key,
      translated,
      maxEntries: _maxEntries,
      refreshOrder: true,
    );
  }

  static Future<GuideTranslateResult> enqueue(
    String text, {
    required String src,
    required String dst,
  }) {
    final k = _key(src, dst, text);
    final cached = lookup(src, dst, text);
    if (cached != null) {
      return Future.value((text: cached, error: null, needsModel: false));
    }
    final active = _inFlight[k];
    if (active != null) return active;
    final job = _ThoughtJob(k, text, src, dst);
    _pending.add(job);
    final future = job.done.future;
    _inFlight[k] = future;
    _drain();
    return future;
  }

  static void _drain() {
    if (_draining) return;
    _draining = true;
    unawaited(_drainLoop());
  }

  static Future<void> _drainLoop() async {
    try {
      while (_pending.isNotEmpty) {
        // LIFO: prioritize the newest / visible thought the user is reading.
        final job = _pending.removeLast();
        try {
          final res = await GuideTranslator.translateMarkdown(
            job.text,
            fromLang: job.src,
            toLang: job.dst,
          );
          if (res.text != null && res.text!.isNotEmpty) {
            _remember(job.key, res.text!);
          }
          if (!job.done.isCompleted) job.done.complete(res);
        } catch (e) {
          if (!job.done.isCompleted) {
            job.done.complete((text: null, error: '$e', needsModel: false));
          }
        } finally {
          _inFlight.remove(job.key);
        }
      }
    } finally {
      _draining = false;
    }
  }

  static void clear() {
    _cache.clear();
  }
}

String _previewSnippet(String raw) {
  for (final line in raw.split('\n')) {
    final cleaned = line
        .replaceFirst(RegExp(r'^\s*(?:#{1,6}\s+|[-*+>\d.]+\s+)'), '')
        .replaceAll('**', '')
        .replaceAll('`', '')
        .trim();
    if (cleaned.isNotEmpty) return cleaned;
  }
  return '';
}

/// Renders one `Said.thought` entry with calm disclosure chrome and automatic
/// offline translation into the configured app language ([GuideTranslator]).
class AgentThoughtCard extends StatefulWidget {
  const AgentThoughtCard({
    super.key,
    required this.text,
    required this.expanded,
    required this.onExpandedChanged,
    this.streaming = false,
  });

  final String text;
  final bool expanded;
  final ValueChanged<bool> onExpandedChanged;
  final bool streaming;

  @override
  State<AgentThoughtCard> createState() => _AgentThoughtCardState();
}

class _AgentThoughtCardState extends State<AgentThoughtCard> {
  String? _translated;
  String? _translatedSource;
  String? _translatedLang;
  String? _needsModelPair;
  String? _downloadError;
  bool _busy = false;
  bool _downloading = false;
  bool _showOriginal = false;
  Timer? _debounce;
  int _gen = 0;

  @override
  void initState() {
    super.initState();
    WindowFile.revision.addListener(_onPrefsChanged);
    _syncFromCacheOrSchedule(immediate: !widget.streaming);
  }

  @override
  void didUpdateWidget(covariant AgentThoughtCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) {
      _syncFromCacheOrSchedule(immediate: !widget.streaming);
    } else if (oldWidget.streaming && !widget.streaming) {
      _syncFromCacheOrSchedule(immediate: true);
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    WindowFile.revision.removeListener(_onPrefsChanged);
    super.dispose();
  }

  void _onPrefsChanged() {
    if (!mounted) return;
    final target = GuideTranslator.targetLanguage();
    if (_translatedLang != target || !GuideTranslator.autoTranslate) {
      setState(() {
        _translated = null;
        _translatedSource = null;
        _translatedLang = null;
        _needsModelPair = null;
        _downloadError = null;
        _showOriginal = false;
      });
      _syncFromCacheOrSchedule(immediate: !widget.streaming);
    } else {
      setState(() {});
    }
  }

  void _syncFromCacheOrSchedule({required bool immediate}) {
    if (!GuideTranslator.autoTranslate) {
      _debounce?.cancel();
      return;
    }
    final trimmed = widget.text.trim();
    if (trimmed.isEmpty) {
      _debounce?.cancel();
      return;
    }
    final dst = GuideTranslator.targetLanguage();
    final src = detectThoughtLanguage(trimmed);
    if (src == dst) {
      _debounce?.cancel();
      if (_translated != null || _needsModelPair != null) {
        _translated = null;
        _translatedSource = null;
        _translatedLang = null;
        _needsModelPair = null;
      }
      return;
    }
    if (_translatedLang == dst &&
        _translatedSource == trimmed &&
        _translated != null) {
      _debounce?.cancel();
      return;
    }
    final cached = _ThoughtTranslationQueue.lookup(src, dst, trimmed);
    if (cached != null) {
      _debounce?.cancel();
      _translated = cached;
      _translatedSource = trimmed;
      _translatedLang = dst;
      _needsModelPair = null;
      _busy = false;
      return;
    }
    if (immediate || thoughtTranslationDebounce == Duration.zero) {
      _debounce?.cancel();
      unawaited(_runTranslate(trimmed, src, dst));
    } else if (!(_debounce?.isActive ?? false)) {
      // Non-starving throttle while streaming: translates steadily at ~650ms cadence
      // instead of resetting forever on continuous token chunks.
      _debounce = Timer(thoughtTranslationDebounce, () {
        if (!mounted) return;
        final latest = widget.text.trim();
        if (latest.isEmpty) return;
        final latestDst = GuideTranslator.targetLanguage();
        final latestSrc = detectThoughtLanguage(latest);
        if (latestSrc == latestDst) return;
        unawaited(_runTranslate(latest, latestSrc, latestDst));
      });
    }
  }

  Future<void> _runTranslate(String trimmed, String src, String dst) async {
    final gen = ++_gen;
    if (mounted && !_busy) setState(() => _busy = true);
    final res = await _ThoughtTranslationQueue.enqueue(
      trimmed,
      src: src,
      dst: dst,
    );
    if (!mounted || gen != _gen) return;
    setState(() {
      _busy = false;
      if (res.text != null && res.text!.isNotEmpty) {
        _translated = res.text;
        _translatedSource = trimmed;
        _translatedLang = dst;
        _needsModelPair = null;
        _downloadError = null;
      } else if (res.needsModel) {
        _needsModelPair = '$src->$dst';
      }
    });
    // Catch up immediately if more chunks arrived while this translation was in flight.
    final current = widget.text.trim();
    if (current.isNotEmpty && current != trimmed && _needsModelPair == null) {
      _syncFromCacheOrSchedule(immediate: !widget.streaming);
    }
  }

  Future<void> _downloadModel(String src, String dst) async {
    if (_downloading) return;
    setState(() {
      _downloading = true;
      _downloadError = null;
    });
    final err = await GuideTranslator.downloadModel(src, dst);
    if (!mounted) return;
    if (err != null) {
      setState(() {
        _downloading = false;
        _downloadError = err;
      });
      return;
    }
    setState(() {
      _downloading = false;
      _needsModelPair = null;
    });
    await _runTranslate(widget.text.trim(), src, dst);
  }

  @override
  Widget build(BuildContext context) {
    final target = GuideTranslator.targetLanguage();
    final hasTranslation =
        GuideTranslator.autoTranslate &&
        _translated != null &&
        _translatedLang == target;
    final activeText = hasTranslation && !_showOriginal
        ? _translated!
        : widget.text;
    final preview = _previewSnippet(activeText);
    final isJa = target == 'ja';
    final toggleLabel = _showOriginal
        ? (isJa ? '翻訳' : 'Translated')
        : (isJa ? '原文' : 'Original');

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: Shape.s(8),
        vertical: Shape.s(5),
      ),
      decoration: BoxDecoration(
        color: WindowTokens.well,
        borderRadius: Shape.round(WindowTokens.radius + 1),
        border: Border.all(color: WindowTokens.line),
      ),
      child: NakedDisclosure(
        expanded: widget.expanded,
        onExpandedChanged: widget.onExpandedChanged,
        enableFeedback: false,
        builder: (_, state, _) => Row(
          children: [
            DisclosureTriangle(
              open: state.isExpanded,
              color: state.isHovered ? Grey.g91 : Grey.g56,
            ),
            SizedBox(width: Shape.s(4)),
            Text(
              widget.streaming ? 'Thinking…' : 'Thinking',
              style: TextStyles.micro(state.isHovered ? Grey.g91 : Grey.g56),
            ),
            if (!state.isExpanded && preview.isNotEmpty) ...[
              SizedBox(width: Shape.s(6)),
              Expanded(
                child: Text(
                  preview,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyles.micro(Grey.g44),
                ),
              ),
            ] else ...[
              const Spacer(),
              if (state.isExpanded && hasTranslation)
                Pressable(
                  key: const ValueKey('agent-thought-toggle-original'),
                  onTap: () => setState(() => _showOriginal = !_showOriginal),
                  cursor: SystemMouseCursors.click,
                  builder: (_, h) => Padding(
                    padding: EdgeInsets.symmetric(horizontal: Shape.s(3)),
                    child: Text(
                      toggleLabel,
                      style: TextStyles.micro(h ? Grey.g91 : Grey.g44),
                    ),
                  ),
                )
              else if (_busy && !hasTranslation)
                Text('…', style: TextStyles.micro(Grey.g44)),
            ],
          ],
        ),
        panel: Padding(
          padding: EdgeInsets.only(top: Shape.s(5)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                activeText,
                style: TextStyles.micro(Grey.g63).copyWith(height: 1.48),
              ),
              if (_needsModelPair case final pair?
                  when GuideTranslator.autoTranslate) ...[
                SizedBox(height: Shape.s(5)),
                Builder(
                  builder: (_) {
                    final parts = pair.split('->');
                    final src = parts.first;
                    final dst = parts.last;
                    return Pressable(
                      key: const ValueKey('agent-thought-download-model'),
                      onTap: _downloading
                          ? null
                          : () => _downloadModel(src, dst),
                      cursor: _downloading
                          ? MouseCursor.defer
                          : SystemMouseCursors.click,
                      builder: (_, h) => Text(
                        _downloading
                            ? 'Downloading offline translation model ($src→$dst)…'
                            : 'Download offline translation model ($src→$dst)',
                        style: TextStyles.micro(
                          _downloading ? Grey.g56 : (h ? Grey.g95 : Accent.ink),
                        ),
                      ),
                    );
                  },
                ),
              ],
              if (_downloadError case final err?) ...[
                SizedBox(height: Shape.s(4)),
                Text(err, style: TextStyles.micro(Role.error)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
