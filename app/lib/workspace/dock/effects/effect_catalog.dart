// What the Effects shelf lists. The entries are the shelf's effects as plain data (a tile to draw, whether it is on, what a press does); effectListing
// is the pure part of the shelf: from the entries, the search words, the place, the chip and the decks it works out what is shown, in what order,
// and the counts the places and chips display. It draws nothing and changes nothing.
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:motolii/workspace/dock/common/shelf_tags.dart';
import 'package:motolii/workspace/state/extensions/tiles/effect_decks_store.dart';
import 'package:motolii/workspace/state/extensions/tiles/tile_review.dart';
import 'package:motolii/workspace/shelf/shelf_context.dart';
import 'package:motolii/workspace/state/extensions/custom_panel/custom_panel_service.dart'
    show hasCustomCardUi;
import 'package:motolii/workspace/state/effects.dart';
import 'package:motolii/workspace/state/document/engine_access.dart'
    show ownFolder;
import 'package:motolii/workspace/state/media/shelf_reads.dart';

/// Expressive visual/creative tags promoted to the front of chips and footer rows.
const _expressiveTags = <String>{
  'blur',
  'glow',
  'color',
  'glitch',
  'warp',
  'edge',
  'motion',
  'stylize',
  '3d',
  'distort',
  'light',
  'retro',
  'film',
  'pixel',
  'grain',
  'noise',
  'halftone',
  'crt',
  'vhs',
  'kaleidoscope',
  'mirror',
  'shadow',
  'outline',
  'mask',
  'gradient',
  'chromatic',
  'bloom',
  'vignette',
  'mosaic',
  'dither',
  'sketch',
  'toon',
  'wave',
  'ripple',
  'zoom',
  'spin',
  'trail',
  'echo',
  'rgb',
  'neon',
  'particles',
  'smoke',
  'fire',
  'water',
  'glass',
  'refract',
  'tile',
  'grid',
  'ascii',
  'duotone',
  'lut',
  'grade',
  'exposure',
  'contrast',
  'hue',
  'saturation',
  'sharpen',
  'denoise',
  'chroma',
  'key',
  'fade',
  'wipe',
  'dissolve',
};

/// Implementation/source meta tags demoted behind visual tags.
const _technicalMetaTags = <String>{
  'time',
  'generator',
  'pass',
  'multipass',
  'persistent',
  'buffer',
  'feedback-pass',
  'isf',
  'glsl',
  'wgsl',
  'sksl',
  'shader',
  'vism',
  'custom-ui',
  'sashimono',
  'absentmotion',
  'shaderlab',
  'aviutl',
  'vidvox',
  'builtin',
  'utility',
  'input',
  'image',
  'float',
  'bool',
  'point2d',
  'color4',
};

const _nameStopWords = <String>{
  'the',
  'and',
  'for',
  'with',
  'from',
  'effect',
  'filter',
  'shader',
  'layer',
  'sashimono',
  'absentmotion',
  'vidvox',
  'v2',
  'fx',
  'am',
  'sl',
};

/// Priority bucket for displaying an effect tag: 0 = expressive visual, 1 = normal, 2 = technical meta.
int effectTagPriority(String tag) {
  final bare = tag.startsWith('#')
      ? tag.substring(1).toLowerCase()
      : tag.toLowerCase();
  if (_expressiveTags.contains(bare)) return 0;
  if (_technicalMetaTags.contains(bare)) return 2;
  return 1;
}

/// Picks up to [max] curated tags for the compact footer row, prioritizing visual tags
/// over technical noise (`#time`, `#generator`, `#pass`).
List<String> pickCuratedFooterTags(Iterable<String> rawTags, {int max = 4}) {
  final unique = <String>{};
  for (final t in rawTags) {
    final clean = t.trim().toLowerCase().replaceFirst(RegExp(r'^#'), '');
    if (clean.isNotEmpty) unique.add(clean);
  }
  if (unique.isEmpty) return const [];
  final ordered = unique.toList()
    ..sort((a, b) {
      final p = effectTagPriority(a).compareTo(effectTagPriority(b));
      if (p != 0) return p;
      return a.compareTo(b);
    });
  return ordered.take(max).toList(growable: false);
}

final _licenseOrSourceInParens = RegExp(
  r'\b(MIT|BSD|GPL|LGPL|AGPL|Apache(?:[\s-]?2(?:\.0)?)?|MPL|ISC|CC0|Unlicense|Public Domain|Copyright)\b'
  r'|©|\(c\)|github\.com|gitlab\.com|shadertoy\.com|shelves/|engine/|src/|lib/'
  r'|\.(?:py|cpp|h|js|mjs|ts|wgsl|fs|glsl|anm2|lua)\b'
  r"|Alight Motion's|Sashimono Edit's|AbsentMotion's|Shader Lab's|Canvalry's|three\.js|pixi-filters|VIDVOX",
  caseSensitive: false,
);
final _slugInParens = RegExp(r'^[a-z0-9]+_[a-z0-9_]+(?:[\s,;].*)?$');
final _innerParens = RegExp(r'\(([^()]*)\)');
final _innerBrackets = RegExp(r'\[([^\[\]]*)\]');
final _trailingBuilderClause = RegExp(
  r"(?:,\s*|;\s*|\.\s+|\s+)?(?:"
  r"made an ISF effect by|"
  r"its SkSL made WGSL by|"
  r"by three\.js's own builder|"
  r"moved by its own|"
  r"only these head lines added|"
  r"its fragment shader's lines|"
  r"from shelves/|"
  r"ported from|"
  r"converted from|"
  r"as it is\b"
  r").*$",
  caseSensitive: false,
);
final _attributionColonTail = RegExp(
  r":\s*(?:pixi-filters|three\.js|d3-force|AbsentMotion|Shader Lab|Sashimono Edit|Canvalry|VIDVOX|Copyright|MIT|BSD|GPL|Apache).*$",
  caseSensitive: false,
);
final _leadingSourcePrefix = RegExp(
  r"^(?:Sashimono Edit's|AbsentMotion's|Shader Lab's|Alight Motion's|Canvalry's|VIDVOX's)\s*",
  caseSensitive: false,
);
final _passOrTechNoise = RegExp(
  r'^(?:pass\s*\d*|passindex\b.*|applies\s+(?:to\s+selected\s+layer|to\s+layers\s+below|look\s+to\s+selected\s+layer)|adds\s+look\s+on\s+a\s+new\s+layer)$',
  caseSensitive: false,
);
final _residualLicenseOrPath = RegExp(
  r'(?:\b(?:MIT|BSD|GPL|LGPL|AGPL|Apache(?:[\s-]?2(?:\.0)?)?|Copyright)\b|©|https?://|github\.com|shelves/|engine/|src/|\.(?:py|cpp|wgsl|fs|js)\b).*$',
  caseSensitive: false,
);

/// Sanitizes raw effect `about` / `DESCRIPTION` metadata into a clean single-line
/// user-facing summary by stripping licenses, copyright notices, port provenance,
/// repo paths, and file-slug parentheticals. Returns `''` when nothing useful remains.
String cleanEffectSummary(String raw, {String? name}) {
  var s = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (s.isEmpty || _passOrTechNoise.hasMatch(s)) return '';

  // Strip leading "<Effect Name>:" echo.
  if (name != null && name.trim().isNotEmpty) {
    final escaped = RegExp.escape(name.trim());
    s = s.replaceFirst(
      RegExp('^$escaped\\s*[:\\-–—]\\s*', caseSensitive: false),
      '',
    );
  } else {
    // Also strip "<Title>: AbsentMotion's ..." style prefixes.
    final colonPrefix = RegExp(
      r"^[^:]{1,40}:\s+(?=(?:Sashimono Edit's|AbsentMotion's|Shader Lab's|Alight Motion's|Canvalry's|VIDVOX's))",
      caseSensitive: false,
    );
    s = s.replaceFirst(colonPrefix, '');
  }

  // Strip innermost parentheticals/brackets containing license, copyright, repo, path, or snake_case slugs.
  for (var pass = 0; pass < 4; pass++) {
    final next = s
        .replaceAllMapped(_innerParens, (m) {
          final inner = m.group(1)!.trim();
          if (inner.isEmpty ||
              _licenseOrSourceInParens.hasMatch(inner) ||
              _slugInParens.hasMatch(inner)) {
            return '';
          }
          return m.group(0)!;
        })
        .replaceAllMapped(_innerBrackets, (m) {
          final inner = m.group(1)!.trim();
          if (inner.isEmpty ||
              _licenseOrSourceInParens.hasMatch(inner) ||
              _slugInParens.hasMatch(inner)) {
            return '';
          }
          return m.group(0)!;
        });
    if (next == s) break;
    s = next;
  }

  s = s.replaceFirst(_attributionColonTail, '');
  s = s.replaceFirst(_trailingBuilderClause, '');
  s = s.replaceFirst(_leadingSourcePrefix, '');
  s = s.replaceFirst(_residualLicenseOrPath, '');
  s = s
      .replaceAll(RegExp(r'\(\s*\)'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceFirst(RegExp(r'^[\s,:;\-–—/]+'), '')
      .replaceFirst(RegExp(r'[\s,:;\-–—/]+$'), '')
      .trim();

  if (s.isEmpty || _passOrTechNoise.hasMatch(s)) return '';

  // Keep a single concise sentence when multi-sentence prose is long.
  if (s.length > 96) {
    final parts = s.split(RegExp(r'(?<=[.。!?])\s+'));
    if (parts.isNotEmpty && parts.first.trim().isNotEmpty) {
      s = parts.first.trim();
    }
  }

  // Drop bare snake_case file slugs or echoes of the effect's own name.
  if (RegExp(r'^[a-z0-9]+_[a-z0-9_]+$').hasMatch(s)) return '';
  if (name != null && name.trim().isNotEmpty) {
    String norm(String v) =>
        v.toLowerCase().replaceAll(RegExp(r'[\s_\-]+'), '');
    if (norm(s) == norm(name)) return '';
  }
  return s;
}

/// Extracts an operational requirement message (e.g. `Needs audio`, `Stops here: ...`)
/// when the effect requires special input or cannot run on the sample; otherwise returns `''`.
String effectRequirementOf({
  required String id,
  required String said,
  ShelfItem? item,
}) {
  final trimmed = said.trim();
  if (trimmed.startsWith('Stops here:') ||
      trimmed.startsWith('Needs:') ||
      trimmed.startsWith('Needs ') ||
      trimmed.startsWith('For ') ||
      trimmed == 'Not on this machine' ||
      trimmed == 'Part of a set') {
    return trimmed;
  }
  if (item != null && item.from == 'screen' && item.same) {
    final stopped = TileReview.stopped(id);
    if (stopped.isNotEmpty) return 'Stops here: $stopped';
    final lacks = TileReview.lacks(id);
    if (lacks.isNotEmpty) return 'Needs $lacks';
    final needs = TileReview.needs('', id);
    if (needs.isNotEmpty) return effectNeedsMessage(needs);
  }
  return '';
}

/// Human-readable short requirement sentence for a [TileReview.needs] token.
String effectNeedsMessage(String needs) => switch (needs) {
  'sound' => 'Needs audio',
  'motion' => 'Needs video or animation',
  'picture' => 'Needs 2 layers',
  'shape' => 'For shapes or cut-outs',
  'behind' => 'Needs backdrop layer',
  'path' => 'For path layers',
  'chain' => 'Part of a set',
  'input' => 'Needs additional input',
  _ => '',
};

/// Whether an effect belongs to discovery Tier 1 (immediately working visual effect).
/// Tier 2 items (`same == true` or missing thumbnail for screen effects) sink below Tier 1.
bool isDiscoveryTier1(ShelfItem? item) {
  if (item == null) return false;
  if (item.from == 'thing') return !item.same;
  return item.picture.isNotEmpty && !item.same;
}

/// Deterministic Murmur3-avalanche mix of `(id, seed)` so each session seed rotates cleanly.
int _shuffleHash(String id, int seed) {
  const mask32 = 4294967295;
  var h = (2166136261 ^ seed) & mask32;
  for (var i = 0; i < id.length; i++) {
    h ^= id.codeUnitAt(i);
    h = (h * 16777619) & mask32;
  }
  h ^= h >> 16;
  h = (h * 2246822507) & mask32;
  h ^= h >> 13;
  h = (h * 3266489909) & mask32;
  h ^= h >> 16;
  return h;
}

/// Tokenizes an effect name (splitting camelCase, underscores, hyphens, punctuation) for similarity matching.
Set<String> effectNameTokens(String name) {
  final spaced = name.replaceAllMapped(
    RegExp(r'([a-z0-9])([A-Z])'),
    (m) => '${m.group(1)} ${m.group(2)}',
  );
  final out = <String>{};
  for (final raw in spaced.toLowerCase().split(
    RegExp(r'[^a-z0-9\u3040-\u9fff]+'),
  )) {
    if (raw.length < 3) continue;
    if (_nameStopWords.contains(raw)) continue;
    out.add(raw);
  }
  return out;
}

bool _isWordBoundaryMatch(String rawText, String lowerText, String needle) {
  var start = 0;
  while (true) {
    final idx = lowerText.indexOf(needle, start);
    if (idx < 0) return false;
    if (idx == 0) return true;
    final prev = lowerText.codeUnitAt(idx - 1);
    final isDelim =
        prev == 32 || prev == 45 || prev == 95 || prev == 47 || prev == 40;
    if (isDelim) return true;
    // CamelCase boundary in original text (e.g. "GaussianBlur" matching "blur").
    if (idx < rawText.length) {
      final curRaw = rawText.codeUnitAt(idx);
      final prevRaw = rawText.codeUnitAt(idx - 1);
      if (curRaw >= 65 && curRaw <= 90 && prevRaw >= 97 && prevRaw <= 122) {
        return true;
      }
    }
    start = idx + 1;
  }
}

/// Computes the 5-tier search match rank for a query (lower = better match):
///   0: exact match
///   1: prefix match
///   2: word-boundary match
///   3: name substring match
///   4: tag match
///   5: description / category match
///   6: fuzzy match (assigned externally for RapidFuzz / WordNet results)
(int tier, int sub) effectSearchRank({
  required String query,
  required String name,
  required String rawName,
  required String label,
  required Set<String> tags,
  required String about,
}) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return (0, 0);
  final nameLower = name.toLowerCase();
  final rawLower = rawName.toLowerCase();

  if (q.startsWith('#')) {
    final bare = q.substring(1).trim();
    if (bare.isEmpty) return (0, 0);
    if (tags.contains(bare)) return (0, 0);
    if (tags.any((t) => t.startsWith(bare))) return (1, 0);
    if (tags.any((t) => _isWordBoundaryMatch(t, t, bare))) return (2, 0);
    if (tags.any((t) => t.contains(bare))) return (3, 0);
    return (5, 0);
  }

  if (nameLower == q || rawLower == q) return (0, 0);
  if (nameLower.startsWith(q) || rawLower.startsWith(q)) return (1, 0);
  if (_isWordBoundaryMatch(name, nameLower, q) ||
      _isWordBoundaryMatch(rawName, rawLower, q)) {
    return (2, 0);
  }
  if (nameLower.contains(q) || rawLower.contains(q)) return (3, 0);

  // Multi-word query where all words appear in the name.
  final words = q.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  if (words.length > 1 &&
      words.every(
        (w) =>
            !w.startsWith('#') &&
            (nameLower.contains(w) || rawLower.contains(w)),
      )) {
    return (3, 1);
  }

  // Tag match tier.
  if (tags.contains(q)) return (4, 0);
  if (tags.any((t) => t.startsWith(q))) return (4, 1);
  if (tags.any((t) => t.contains(q)) ||
      (words.length > 1 && ShelfTags.hit(q, name, tags))) {
    return (4, 2);
  }

  // Description or category match tier.
  if (label.toLowerCase().contains(q)) return (5, 0);
  if (about.toLowerCase().contains(q)) return (5, 1);
  return (5, 2);
}

/// Precomputed IDF + inverted index for fast, map-independent hybrid effect similarity.
/// Score = IDF-weighted tag similarity + same category (+2.5) + name token match (+3.0)
///         + optional map visual proximity bonus (0..2.0).
class EffectSimilarityIndex {
  EffectSimilarityIndex(
    List<EffectEntry> pool, {
    required Set<String> Function(String id) tagsOf,
  }) : _pool = pool {
    final n = math.max(1, pool.length);
    final df = <String, int>{};
    for (var i = 0; i < pool.length; i++) {
      final e = pool[i];
      if (e.id == 'empty:effect') continue;
      final t = tagsOf(e.id);
      _tagsById[e.id] = t;
      for (final tag in t) {
        df[tag] = (df[tag] ?? 0) + 1;
        (_byTag[tag] ??= <int>[]).add(i);
      }
      if (e.label.isNotEmpty) {
        (_byLabel[e.label] ??= <int>[]).add(i);
      }
      final tokens = effectNameTokens(e.name);
      _tokensById[e.id] = tokens;
      for (final tok in tokens) {
        (_byToken[tok] ??= <int>[]).add(i);
      }
    }
    for (final MapEntry(:key, :value) in df.entries) {
      final rawIdf = math.log(n / (1.0 + value));
      final clamped = rawIdf < 0.15 ? 0.15 : rawIdf;
      // Downweight technical meta tags so #time/#generator/#pass don't dominate similarity.
      _idf[key] = effectTagPriority(key) == 2 ? clamped * 0.25 : clamped;
    }
  }

  final List<EffectEntry> _pool;
  final _idf = <String, double>{};
  final _tagsById = <String, Set<String>>{};
  final _tokensById = <String, Set<String>>{};
  final _byTag = <String, List<int>>{};
  final _byLabel = <String, List<int>>{};
  final _byToken = <String, List<int>>{};

  /// IDF weight computed for [tag] across the indexed catalog (exposed for tests).
  double idfOf(String tag) => _idf[tag] ?? 0.0;

  /// Returns up to [limit] effects most similar to [sel], highest hybrid score first.
  /// Results stay semantically coherent whether [mapPlaces] is empty or populated.
  List<EffectEntry> similarTo(
    EffectEntry sel, {
    Map<String, Offset> mapPlaces = const {},
    int limit = 12,
  }) {
    if (sel.id == 'empty:effect' || _pool.length <= 1) return const [];
    final selTags = _tagsById[sel.id] ?? const <String>{};
    final selTokens = _tokensById[sel.id] ?? effectNameTokens(sel.name);
    final candidateIdx = <int>{};
    for (final t in selTags) {
      final list = _byTag[t];
      if (list != null) candidateIdx.addAll(list);
    }
    if (sel.label.isNotEmpty) {
      final list = _byLabel[sel.label];
      if (list != null) candidateIdx.addAll(list);
    }
    for (final tok in selTokens) {
      final list = _byToken[tok];
      if (list != null) candidateIdx.addAll(list);
    }

    // Visual proximity bonus (0..2.0) from top 24 nearest map neighbors when available.
    final mapBonus = <String, double>{};
    final selPos = mapPlaces[sel.id];
    if (selPos != null && mapPlaces.length > 1) {
      final near = <(int idx, String id, double d2)>[];
      for (var i = 0; i < _pool.length; i++) {
        final id = _pool[i].id;
        if (id == sel.id || id == 'empty:effect') continue;
        final pos = mapPlaces[id];
        if (pos == null) continue;
        final dx = pos.dx - selPos.dx;
        final dy = pos.dy - selPos.dy;
        near.add((i, id, dx * dx + dy * dy));
      }
      near.sort((a, b) => a.$3.compareTo(b.$3));
      const maxMapNeighbors = 24;
      final take = math.min(maxMapNeighbors, near.length);
      for (var r = 0; r < take; r++) {
        final (idx, id, _) = near[r];
        mapBonus[id] = 2.0 * (1.0 - r / maxMapNeighbors);
        candidateIdx.add(idx);
      }
    }

    if (candidateIdx.isEmpty) return const [];

    final scored = <(EffectEntry, double)>[];
    for (final idx in candidateIdx) {
      final cand = _pool[idx];
      if (cand.id == sel.id || cand.id == 'empty:effect') continue;
      var score = 0.0;

      // 1. IDF-weighted tag similarity.
      final candTags = _tagsById[cand.id] ?? const <String>{};
      if (selTags.isNotEmpty && candTags.isNotEmpty) {
        var sharedIdf = 0.0;
        var extra = 0;
        for (final t in candTags) {
          if (selTags.contains(t)) {
            sharedIdf += _idf[t] ?? 0.5;
          } else {
            extra++;
          }
        }
        if (sharedIdf > 0) {
          score += sharedIdf / (1.0 + 0.08 * extra);
        }
      }

      // 2. Same category (+2.5).
      if (sel.label.isNotEmpty && cand.label == sel.label) {
        score += 2.5;
      }

      // 3. Name token match (+3.0 for first shared token, +1.5 per extra up to +6.0).
      final candTokens = _tokensById[cand.id] ?? const <String>{};
      if (selTokens.isNotEmpty && candTokens.isNotEmpty) {
        var sharedTokens = 0;
        for (final tok in selTokens) {
          if (candTokens.contains(tok)) sharedTokens++;
        }
        if (sharedTokens > 0) {
          score += math.min(6.0, 3.0 + (sharedTokens - 1) * 1.5);
        }
      }

      // 4. Map visual proximity bonus (0..2.0).
      score += mapBonus[cand.id] ?? 0.0;

      if (score > 0.0) scored.add((cand, score));
    }

    scored.sort((a, b) {
      final c = b.$2.compareTo(a.$2);
      if (c != 0) return c;
      return a.$1.name.toLowerCase().compareTo(b.$1.name.toLowerCase());
    });
    return [for (final (e, _) in scored.take(limit)) e];
  }
}

/// One effect tile of the shelf. The id is a layer effect's name or a file effect's file, since two files can share a name.
/// The label says what it is for, [on] whether it is applied, `apply` what a double-click or a drop on the stage does.
typedef EffectEntry = ({
  String id,
  String name,
  String label,
  Widget Function(bool small, ValueChanged<Offset>? menu) tile,
  bool on,
  VoidCallback apply,
  String said,
});

/// What the shelf shows for its search words, place and chip: every field is read straight from [effectListing].
class EffectListing {
  const EffectListing({
    required this.found,
    required this.all,
    required this.byId,
    required this.recent,
    required this.decks,
    required this.deckIds,
    required this.used,
    required this.packs,
    required this.deck,
    required this.place,
    required this.building,
    required this.here,
    required this.kinds,
    required this.tagChips,
    required this.chip,
    required this.shown,
    required this.known,
    required this.tagsById,
  });

  /// Whether an effect matches the words: its name, its description or its tags.
  final bool Function(String words, EffectEntry e) found;

  /// Every effect that matches the search, the latched one first, then ranked matches and fuzzy fallback.
  final List<EffectEntry> all;
  final Map<String, EffectEntry> byId;

  /// The recently applied ones that match, newest first.
  final List<EffectEntry> recent;

  /// The decks, and the ids each one holds (what was put in, then what its words find).
  final List<EffectDeck> decks;
  final Map<EffectDeck, Set<String>> deckIds;

  /// The ids of the effects in the video, and the number of effects in each pack.
  final Set<String> used;
  final Map<String, int> packs;

  /// The deck the place names, if it names one, and the place itself ('All', 'Recent', '★', 'In video', '@deck' or '/pack').
  final EffectDeck? deck;
  final String place;

  /// Whether a deck is being built on the map, where every effect is listed whatever the place.
  final bool building;

  /// The effects of the place, the counts of their kinds and tags for the chips, the chip in force, and the effects it leaves.
  final List<EffectEntry> here, shown;
  final Map<String, int> kinds;
  final List<MapEntry<String, int>> tagChips;
  final String chip;

  /// Every id the shelf knows now: effects, layer effects, presets and animators.
  final Set<String> known;

  /// Resolved tags per effect id (built-in + user + visual + custom-ui), cached for footer & similarity.
  final Map<String, Set<String>> tagsById;
}

/// Works out what the Effects shelf shows. [every] is all of its effects, [seen] what the engine said about each by id.
EffectListing effectListing({
  required ShelfContext c,
  required ShelfTags tags,
  required List<EffectEntry> every,
  required Map<String, ShelfItem> seen,
}) {
  final ws = c.ws;
  final tagCache = <String, Set<String>>{};
  Set<String> tagsOf(String id) => tagCache.putIfAbsent(
    id,
    () => {
      ...tags.of('Effects', id, seen[id]?.tags ?? const {}),
      if (seen[id]?.from == 'screen') ...TileReview.visualTags('', id),
      if (seen[id]?.from == 'screen' && hasCustomCardUi(ws, id)) ...const [
        'vism',
        'custom-ui',
      ],
    },
  );
  bool found(String q, EffectEntry e) =>
      q.isEmpty ||
      e.name.toLowerCase().contains(q.toLowerCase()) ||
      (seen[e.id]?.name ?? '').toLowerCase().contains(q.toLowerCase()) ||
      (seen[e.id]?.about ?? '').toLowerCase().contains(q.toLowerCase()) ||
      ShelfTags.hit(q, e.name, tagsOf(e.id));

  final qTrim = c.query.trim();
  final hits = [
    for (final e in every)
      if (c.hit(e.name) || (qTrim.isNotEmpty && found(qTrim, e))) e,
  ];
  // 5-tier search ranking: exact -> prefix -> word boundary -> name substring -> tag -> description.
  if (qTrim.isNotEmpty && hits.length > 1) {
    final rankCache = <String, (int, int)>{};
    (int, int) rankOf(EffectEntry e) => rankCache.putIfAbsent(
      e.id,
      () => effectSearchRank(
        query: qTrim,
        name: e.name,
        rawName: seen[e.id]?.name ?? '',
        label: e.label,
        tags: tagsOf(e.id),
        about: seen[e.id]?.about ?? '',
      ),
    );
    hits.sort((a, b) {
      final ra = rankOf(a);
      final rb = rankOf(b);
      final t = ra.$1.compareTo(rb.$1);
      if (t != 0) return t;
      final sub = ra.$2.compareTo(rb.$2);
      if (sub != 0) return sub;
      final tierA = isDiscoveryTier1(seen[a.id]) ? 0 : 1;
      final tierB = isDiscoveryTier1(seen[b.id]) ? 0 : 1;
      if (tierA != tierB) return tierA.compareTo(tierB);
      final len = a.name.length.compareTo(b.name.length);
      if (len != 0) return len;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
  }

  final hit = {for (final e in hits) e.id};
  final asciiQuery = qTrim.runes.every((r) => r < 128);
  final near =
      qTrim.isEmpty ||
          (hits.isNotEmpty && (qTrim.length < 2 || hits.length >= 12))
      ? const <String>[]
      : findIn(
          ws,
          qTrim,
          [
            for (final e in every)
              if (!hit.contains(e.id))
                (
                  e.id,
                  '${e.name} ${e.label} ${tagsOf(e.id).join(' ')}',
                  (seen[e.id]?.about ?? ''),
                ),
          ],
          least: asciiQuery ? (hits.isEmpty ? 52 : 68) : 0,
          limit: 24,
        );
  final first = tags.latched('Effects', c.query),
      latched = every.where((e) => e.id == first).take(1).toList();
  final everyById = {for (final e in every) e.id: e};
  final all = [
    ...latched,
    for (final e in hits)
      if (e.id != first) e,
    for (final id in near)
      if (id != first && everyById.containsKey(id)) everyById[id]!,
  ];
  final byId = {for (final e in all) e.id: e},
      recent = [for (final id in effectRecent()) ?byId[id]];
  final decks = effectDecks(),
      deckIds = {
        for (final d in decks)
          d: {
            ...d.things.map((t) => t.id),
            for (final e in all)
              if (d.words.isNotEmpty && found(d.words, e)) e.id,
          }.difference(d.without),
      };
  final used = ws.fxUsed, packs = <String, int>{};
  final own = ownFolder();
  for (final e in every) {
    if (effectPack(e.id) case final p?) packs[p] = (packs[p] ?? 0) + 1;
  }
  final deck = decks.where((d) => '@${d.name}' == c.mem.fxPlace).firstOrNull;
  final place = deck != null || !c.mem.fxPlace.startsWith('@')
          ? c.mem.fxPlace
          : 'All',
      pack = place.startsWith('/') ? place.substring(1) : null;
  final building =
      c.mem.mapped.contains('Effects') && (deck != null || place == '★');
  final here = place == 'Recent'
      ? recent
      : [
          for (final e in all)
            if (building ||
                switch (place) {
                  '★' => c.starred(e.id),
                  'In video' => used.contains(e.id),
                  'Mine' => e.id.startsWith(own),
                  _ when deck != null => deckIds[deck]!.contains(e.id),
                  _ when pack != null => effectPack(e.id) == pack,
                  _ => true,
                })
              e,
        ];
  final kinds = <String, int>{}, read = <String, int>{};
  for (final e in here) {
    if (e.label.isNotEmpty) kinds[e.label] = (kinds[e.label] ?? 0) + 1;
    for (final t in tagsOf(e.id)) {
      read[t] = (read[t] ?? 0) + 1;
    }
  }
  // Surface expressive visual tags (blur, glow, color, glitch, warp, ...) ahead of
  // implementation meta tags (#time, #generator, #pass).
  final tagChips = [
    for (final t
        in (read.entries.where((t) => t.key != 'transition').toList()
          ..sort((a, b) {
            final p = effectTagPriority(a.key)
                .compareTo(effectTagPriority(b.key));
            if (p != 0) return p;
            final cnt = b.value.compareTo(a.value);
            if (cnt != 0) return cnt;
            return a.key.compareTo(b.key);
          })))
      MapEntry('#${t.key}', t.value),
  ];
  final chip = kinds.containsKey(c.chip) || tagChips.any((t) => t.key == c.chip)
      ? c.chip
      : 'All';
  final shown = [
    for (final e in here)
      if (chip == 'All' ||
          (chip.startsWith('#')
              ? tagsOf(e.id).contains(chip.substring(1))
              : e.label == chip))
        e,
  ];
  // Stratified session-rotation discovery order: working visual effects (Tier 1) shuffle
  // to the top, while unrendered or input-gated effects (Tier 2: same == true) sink below.
  if (qTrim.isEmpty &&
      place != 'Recent' &&
      !c.mem.fxAlpha &&
      shown.length > 1) {
    final seed = c.mem.fxOrderSeed;
    final emptyIdx = shown.indexWhere((e) => e.id == 'empty:effect');
    final emptyEntry = emptyIdx >= 0 ? shown.removeAt(emptyIdx) : null;
    shown.sort((a, b) {
      final tierA = isDiscoveryTier1(seen[a.id]) ? 0 : 1;
      final tierB = isDiscoveryTier1(seen[b.id]) ? 0 : 1;
      if (tierA != tierB) return tierA.compareTo(tierB);
      return _shuffleHash(a.id, seed).compareTo(_shuffleHash(b.id, seed));
    });
    if (emptyEntry != null) shown.insert(0, emptyEntry);
  }
  final known = {
    ...every.map((e) => e.id),
    ...layerEffectsOf(ws).map((e) => e.$1),
    ...presetsOf(ws).map((e) => e.$2),
    ...animatorsOf(ws).map((e) => e.$2),
  };
  return EffectListing(
    found: found,
    all: all,
    byId: byId,
    recent: recent,
    decks: decks,
    deckIds: deckIds,
    used: used,
    packs: packs,
    deck: deck,
    place: place,
    building: building,
    here: here,
    kinds: kinds,
    tagChips: tagChips,
    chip: chip,
    shown: shown,
    known: known,
    tagsById: tagCache,
  );
}
