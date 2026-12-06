// Font specimen sheet, similar-font/effect discovery, and user-tag curation
// for ACP agents. Reuses Motolii's existing Fonts service, ThorVG glyph drawing,
// and ~/.motolii/tags.json without duplicating shelf storage.
import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart'
    show
        FontWeight,
        Offset,
        Paint,
        RRect,
        Radius,
        Rect,
        TextDirection,
        TextPainter,
        TextSpan,
        TextStyle;

import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/bridge/motolii_shelves.dart';
import 'package:motolii/skin/tokens.dart' show DarkGrey;
import 'package:motolii/storage/agent/agent_files.dart' show writeAgentBytes;
import 'package:motolii/storage/shelf/shelf_tags_file.dart'
    show ownTagsOf, readOwnTagsMap;
import 'package:motolii/workspace/state/media/fonts_service.dart'
    show fontFileTags, readFontFiles;
import 'package:motolii/workspace/state/media/pictures_service.dart'
    show typePicturesOf;
import 'package:motolii/workspace/state/workspace_controller.dart';

/// Metadata for one font candidate exposed to ACP.
typedef AgentFontEntry = ({
  String family,
  String path,
  String? script,
  Set<String> coreTags,
  Set<String> userTags,
  bool coversSample,
});

/// Metadata for one effect candidate when ranking similar shelf items.
typedef AgentEffectEntry = ({
  String name,
  String path,
  String about,
  Set<String> tags,
  Set<String> userTags,
});

double _jaccard(Set<String> a, Set<String> b) {
  if (a.isEmpty || b.isEmpty) return 0.0;
  final inter = a.intersection(b).length;
  if (inter == 0) return 0.0;
  return inter / a.union(b).length;
}

/// Pure ranking helper for font browsing and "find similar fonts" queries.
List<AgentFontEntry> rankFonts(
  List<AgentFontEntry> all, {
  String query = '',
  String similarTo = '',
  int limit = 24,
}) {
  final q = query.trim().toLowerCase();
  final sim = similarTo.trim().toLowerCase();

  AgentFontEntry? anchor;
  if (sim.isNotEmpty) {
    for (final f in all) {
      if (f.family.toLowerCase() == sim ||
          f.path.toLowerCase() == sim ||
          f.path.split('/').last.toLowerCase() == sim) {
        anchor = f;
        break;
      }
    }
    anchor ??= all
        .where((f) => f.family.toLowerCase().contains(sim))
        .firstOrNull;
  }

  final scored = <(AgentFontEntry, double)>[];
  for (final f in all) {
    if (anchor != null && f.path == anchor.path) continue;
    final allTags = {...f.coreTags, ...f.userTags};
    if (q.isNotEmpty) {
      final hay = '${f.family} ${f.script ?? ''} ${allTags.join(' ')}'
          .toLowerCase();
      final words = q.split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
      if (!words.every(hay.contains)) continue;
    }
    var score = f.coversSample ? 1.0 : 0.0;
    if (anchor != null) {
      final anchorTags = {...anchor.coreTags, ...anchor.userTags};
      score += _jaccard(anchorTags, allTags) * 3.0;
      if (anchor.script == f.script) score += 0.6;
      // Reward shared style traits (serif/sans/mono/script/bold/light).
      for (final trait in const [
        'serif',
        'sans',
        'mono',
        'script',
        'bold',
        'light',
      ]) {
        if (anchor.coreTags.contains(trait) && f.coreTags.contains(trait)) {
          score += 0.35;
        }
      }
    } else if (f.userTags.isNotEmpty) {
      score += 0.25;
    }
    scored.add((f, score));
  }
  scored.sort((a, b) {
    final c = b.$2.compareTo(a.$2);
    if (c != 0) return c;
    return a.$1.family.toLowerCase().compareTo(b.$1.family.toLowerCase());
  });
  return [for (final (f, _) in scored.take(limit)) f];
}

/// Pure ranking helper for finding similar shelf effects by tags and description.
List<AgentEffectEntry> rankSimilarEffects(
  List<AgentEffectEntry> all, {
  String similarTo = '',
  int limit = 16,
}) {
  final sim = similarTo.trim().toLowerCase();
  if (sim.isEmpty) return all.take(limit).toList();

  AgentEffectEntry? anchor;
  for (final e in all) {
    if (e.name.toLowerCase() == sim || e.path.toLowerCase() == sim) {
      anchor = e;
      break;
    }
  }
  anchor ??= all.where((e) => e.name.toLowerCase().contains(sim)).firstOrNull;
  if (anchor == null) return all.take(limit).toList();

  Set<String> wordsOf(String s) =>
      RegExp(r'[a-z0-9]{3,}')
          .allMatches(s.toLowerCase())
          .map((m) => m.group(0)!)
          .toSet();
  final anchorTags = {...anchor.tags, ...anchor.userTags};
  final anchorWords = wordsOf('${anchor.name} ${anchor.about}');

  final scored = <(AgentEffectEntry, double)>[];
  for (final e in all) {
    if (e.name == anchor.name && e.path == anchor.path) continue;
    final eTags = {...e.tags, ...e.userTags};
    final eWords = wordsOf('${e.name} ${e.about}');
    final s =
        _jaccard(anchorTags, eTags) * 2.5 + _jaccard(anchorWords, eWords) * 1.5;
    if (s > 0.0) scored.add((e, s));
  }
  scored.sort((a, b) => b.$2.compareTo(a.$2));
  return [for (final (e, _) in scored.take(limit)) e];
}

/// Summarizes the selected layer's active font and effects together with their
/// current user tags so ACP can naturally offer tagging or similar alternatives.
List<String> selectedAssetSummary(WorkspaceController ws) {
  final m = ws.inside;
  final sel = ws.selected;
  if (m == null || sel == null) return const [];
  final lines = <String>[];
  final kind = m.word(sel, 'kind');
  if (kind == 'text') {
    final rawFont = m.word(sel, 'file');
    final fontPath = rawFont.isNotEmpty ? m.whole(rawFont) : '';
    final family = fontPath.isNotEmpty
        ? fontPath
              .split('/')
              .last
              .replaceFirst(
                RegExp(r'\.(ttf|otf|ttc|otc)$', caseSensitive: false),
                '',
              )
        : 'NotoSansJP-Regular';
    final displayFamily = fontPath.isNotEmpty
        ? family
        : 'NotoSansJP-Regular (Default)';
    final core = fontPath.isNotEmpty
        ? (fontFileTags(ws, fontPath).toList()..sort())
        : const <String>[];
    final user = ownTagsOf('Fonts', family).toList()..sort();
    lines.add(
      '- Active font on selected text: "$displayFamily" (tag key: "$family")'
      '${core.isNotEmpty ? ' [style: ${core.join(', ')}]' : ''}'
      '${user.isNotEmpty ? ' [user tags: ${user.map((t) => '#$t').join(' ')}]' : ' [no user tags yet]'}',
    );
  }
  final fx = ws.fxOf(sel);
  if (fx.isNotEmpty) {
    final parts = <String>[];
    for (final raw in fx) {
      final path = raw.contains(':')
          ? raw.substring(raw.indexOf(':') + 1)
          : raw;
      final item = m.item(path);
      final name =
          item?.name ??
          path
              .split('/')
              .last
              .replaceFirst(
                RegExp(r'\.(fs|wgsl|js|css|json)$', caseSensitive: false),
                '',
              );
      final user = ownTagsOf('Effects', name).toList()..sort();
      parts.add(
        '"$name"${user.isNotEmpty ? ' (${user.map((t) => '#$t').join(' ')})' : ' (untagged)'}',
      );
    }
    lines.add('- Active effect(s) on selected layer: ${parts.join(', ')}.');
  }
  return lines;
}

/// Reads available fonts from Motolii's Fonts service, enriches with CoreText +
/// user tags, checks glyph coverage for [sampleText], and ranks them.
Future<({List<AgentFontEntry> items, int total, String sample})>
browseFontsForAgent(
  WorkspaceController ws, {
  String query = '',
  String similarTo = '',
  String sampleText = '',
  int limit = 20,
}) async {
  final m = ws.inside;
  if (m == null) {
    return (items: const <AgentFontEntry>[], total: 0, sample: sampleText);
  }
  var sample = sampleText.trim();
  if (sample.isEmpty &&
      ws.selected != null &&
      m.word(ws.selected!, 'kind') == 'text') {
    final t = m.word(ws.selected!, 'text').replaceAll('\n', ' ').trim();
    if (t.isNotEmpty) {
      sample = t.length > 24 ? t.substring(0, 24) : t;
    }
  }
  if (sample.isEmpty) sample = 'Motolii あいう 123';

  final read = await readFontFiles(ws, 'Hamburgefonstiv');
  if (!identical(ws.inside, m) || m.isClosed) {
    return (items: const <AgentFontEntry>[], total: 0, sample: sample);
  }
  final ownMap = readOwnTagsMap();
  final entries = <AgentFontEntry>[];
  for (final f in read.fonts) {
    final core = fontFileTags(ws, f.path);
    final user = {...?ownMap['Fonts|${f.family}']};
    final lacks = m.fontLacks(f.path, sample).$1;
    entries.add((
      family: f.family,
      path: f.path,
      script: f.script,
      coreTags: core,
      userTags: user,
      coversSample: lacks.isEmpty,
    ));
  }
  final ranked = rankFonts(
    entries,
    query: query,
    similarTo: similarTo,
    limit: limit,
  );
  return (items: ranked, total: entries.length, sample: sample);
}

Future<ui.Image?> _greyToWhiteImage(Uint8List grey, int w, int h) async {
  final rgba = Uint8List(w * h * 4);
  for (var i = 0; i < w * h; i++) {
    final a = grey[i];
    final o = i * 4;
    rgba[o] = 242;
    rgba[o + 1] = 244;
    rgba[o + 2] = 248;
    rgba[o + 3] = a;
  }
  final c = Completer<ui.Image>();
  ui.decodeImageFromPixels(rgba, w, h, ui.PixelFormat.rgba8888, c.complete);
  return c.future;
}

/// Renders up to 8 fonts as a single dark-mode specimen contact-sheet PNG
/// using Motolii's ThorVG `typePicturesOf` glyph renderer, so both the agent
/// (Vision) and the user (ACP chat card) can visually compare real letterforms.
Future<String?> composeFontSheetPng(
  WorkspaceController ws,
  List<AgentFontEntry> fonts,
  String sampleText,
  String outputPath,
) async {
  final shown = fonts.take(8).toList();
  if (shown.isEmpty) return null;
  const specW = 420;
  const specH = 54;
  final drawn = await typePicturesOf(
    ws,
    [for (final f in shown) f.path],
    sampleText,
    specW,
    specH,
    most: 42,
  );
  final images = <ui.Image?>[];
  try {
    for (final g in drawn) {
      images.add(g == null ? null : await _greyToWhiteImage(g, specW, specH));
    }
    const pad = 14.0;
    const rowH = 74.0;
    const labelW = 240.0;
    const totalW = pad * 2 + labelW + specW + 16.0;
    final totalH = pad * 2 + shown.length * rowH + (shown.length - 1) * 8.0;

    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder, Rect.fromLTWH(0, 0, totalW, totalH));
    canvas.drawRect(
      Rect.fromLTWH(0, 0, totalW, totalH),
      Paint()..color = DarkGrey.g07,
    );

    for (var i = 0; i < shown.length; i++) {
      final f = shown[i];
      final y = pad + i * (rowH + 8.0);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(pad, y, totalW - pad * 2, rowH),
          const Radius.circular(8),
        ),
        Paint()..color = DarkGrey.g13,
      );

      final titleTp = TextPainter(
        text: TextSpan(
          text: f.family,
          style: const TextStyle(
            color: DarkGrey.g95,
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        ellipsis: '…',
      )..layout(maxWidth: labelW - 16);
      titleTp.paint(canvas, Offset(pad + 12, y + 14));

      final tagLine = [
        ...f.userTags.map((t) => '#$t'),
        ...f.coreTags.take(4),
      ].join(' · ');
      if (tagLine.isNotEmpty) {
        final subTp = TextPainter(
          text: TextSpan(
            text: tagLine,
            style: const TextStyle(color: DarkGrey.g63, fontSize: 10.5),
          ),
          textDirection: TextDirection.ltr,
          maxLines: 1,
          ellipsis: '…',
        )..layout(maxWidth: labelW - 16);
        subTp.paint(canvas, Offset(pad + 12, y + 36));
      }

      final img = images[i];
      if (img != null) {
        final dst = Rect.fromLTWH(
          pad + labelW + 4,
          y + (rowH - specH) * 0.5,
          specW.toDouble(),
          specH.toDouble(),
        );
        canvas.drawImageRect(
          img,
          Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
          dst,
          Paint()..filterQuality = ui.FilterQuality.medium,
        );
      }
    }

    final pic = recorder.endRecording();
    final ui.Image outImg;
    try {
      outImg = await pic.toImage(totalW.round(), totalH.round());
    } finally {
      pic.dispose();
    }
    final ByteData? data;
    try {
      data = await outImg.toByteData(format: ui.ImageByteFormat.png);
    } finally {
      outImg.dispose();
    }
    if (data == null) return null;
    await writeAgentBytes(outputPath, data.buffer.asUint8List());
    return outputPath;
  } finally {
    for (final img in images) {
      img?.dispose();
    }
  }
}
