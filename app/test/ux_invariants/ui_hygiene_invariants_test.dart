import 'dart:convert';
import 'dart:io';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/macros/macro_model.dart';
import 'package:motolii/workspace/agent/agent_media.dart';
import 'package:motolii/workspace/timeline/timeline_viewport.dart';

void main() {
  group('UI Hygiene Static Invariants', () {
    test('no MemoryImage(base64Decode(...)) bypasses ImageCache in lib/', () {
      final hits = <String>[];
      for (final entity in Directory('lib').listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final text = entity.readAsStringSync();
        if (text.contains('MemoryImage(base64Decode(')) {
          hits.add(entity.path);
        }
      }
      expect(hits, isEmpty);
    });

    test('shelf moving previews use VSync Ticker, never Timer.periodic', () {
      for (final path in const [
        'lib/workspace/shelf/tile_moving.dart',
        'lib/workspace/shelf/create_preview.dart',
      ]) {
        final text = File(path).readAsStringSync();
        expect(text.contains('Timer.periodic'), isFalse, reason: path);
      }
    });

    test('timeline uses async image reads and unified row offsets', () {
      final cache = File('lib/workspace/timeline/timeline_media_cache.dart')
          .readAsStringSync();
      expect(cache.contains('readImageSync'), isFalse);

      final labels = File('lib/workspace/timeline/timeline_labels_view.dart')
          .readAsStringSync();
      expect(labels.contains('AnimatedPositioned'), isFalse);
      expect(labels.contains('animatedRowOffset'), isTrue);
    });

    test('ShelfMapView never allocates CurvedAnimation in listener', () {
      final map = File('lib/workspace/dock/map/shelf_map_view.dart')
          .readAsStringSync();
      expect(map.contains('CurvedAnimation('), isFalse);
    });

    test('AgentPane does not run situationSummary inside playhead builder', () {
      final pane = [
        'lib/workspace/agent/agent_pane.dart',
        'lib/workspace/agent/agent_pane_chrome.dart',
        'lib/workspace/agent/agent_pane_messages.dart',
      ].map((p) => File(p).readAsStringSync()).join('\n');
      expect(
        RegExp(r'ws\.playhead\.moment[\s\S]{0,160}situationSummary')
            .hasMatch(pane),
        isFalse,
      );
      expect(pane.contains('situationPrefix(ws)'), isTrue);
    });
  });

  group('UI Hygiene Runtime Invariants', () {
    test('resolveAgentMediaProvider caches identical base64 payloads', () {
      // Minimal 1x1 transparent PNG.
      final pngBytes = <int>[
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
        0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
        0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
        0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
        0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
        0x42, 0x60, 0x82,
      ];
      final b64 = base64Encode(pngBytes);
      final a = resolveAgentMediaProvider(AgentMediaItem(base64: b64));
      final b = resolveAgentMediaProvider(AgentMediaItem(base64: b64));
      expect(a, isA<MemoryImage>());
      expect(identical(a, b), isTrue);
    });

    test('TimelineViewport isolates zoom and vertical scroll signals', () {
      final vp = TimelineViewport(() => 600);
      addTearDown(vp.dispose);
      vp.layout(trackWidth: 800, rowsHeight: 200, rows: 30);

      var zoomHits = 0;
      var verticalHits = 0;
      vp.zoomChanged.addListener(() => zoomHits++);
      vp.verticalChanged.addListener(() => verticalHits++);

      vp.scrollBy(120);
      vp.scrollTo(40);
      expect(zoomHits, 0);
      expect(verticalHits, 0);

      vp.scrollRowsBy(60);
      expect(zoomHits, 0);
      expect(verticalHits, 1);

      vp.setZoom(2.0, anchor: 30);
      expect(zoomHits, 1);
      expect(verticalHits, 1);
    });

    test(
      'InspectorValues.setFlags batches multiple flag changes into 1 notify',
      () {
        final doc = InspectorValues(Kind.shape);
        addTearDown(doc.dispose);
        var notifies = 0;
        doc.addListener(() => notifies++);

        doc.setFlags({
          'fold.Transform': true,
          'fold.Style': true,
          'fold.Glow': true,
        });
        expect(notifies, 1);
        expect(doc.flags['fold.Transform'], isTrue);
        expect(doc.flags['fold.Style'], isTrue);
        expect(doc.flags['fold.Glow'], isTrue);
      },
    );

    test('parseMacroMap caches identical raw strings and looks up in O(1)', () {
      const raw = '1 opacity 0 1\n2 rotate -180 180';
      final first = parseMacroMap(raw);
      final second = parseMacroMap(raw);
      expect(identical(first, second), isTrue);
      expect(macroBindingOf(raw, 'rotate')?.slot, 2);
      expect(macroBindingOf(raw, 'missing'), isNull);
    });
  });
}
