// Golden: modernized ACP Agent pane with attached reference thumbnails,
// STYLE/DETAIL/LAYOUT mode badges, extracted palette bars, inline 2x2 tool
// previews, agent reply images, and the Live View context strip.
// Run with:
//   flutter test --no-pub --dart-define=MOTOLII_RUN_EVERY_TEST=yes --update-goldens test/golden/agent_pane_golden_test.dart
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:acpd_io/acpd_io.dart' show AcpAgentConfig;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/workspace/agent/acp_chat_session.dart';
import 'package:motolii/workspace/agent/agent_pane.dart';
import 'package:motolii/workspace/agent/layer_code.dart' show ReferenceMode;

import '../main_tests_only.dart';

Future<String> _writePosterPng(Directory dir, String name) async {
  final rec = ui.PictureRecorder();
  final c = ui.Canvas(rec, const Rect.fromLTWH(0, 0, 320, 220));
  c.drawRect(
    const Rect.fromLTWH(0, 0, 320, 220),
    ui.Paint()..color = const Color(0xFF14181E),
  );
  c.drawRRect(
    RRect.fromRectAndRadius(
      const Rect.fromLTWH(16, 18, 128, 184),
      const Radius.circular(6),
    ),
    ui.Paint()..color = const Color(0xFFF3EFE6),
  );
  c.drawRect(
    const Rect.fromLTWH(28, 52, 102, 24),
    ui.Paint()..color = const Color(0xFFF5E633),
  );
  c.drawRect(
    const Rect.fromLTWH(28, 96, 80, 12),
    ui.Paint()..color = const Color(0xFF20252E),
  );
  c.drawRect(
    const Rect.fromLTWH(162, 26, 136, 98),
    ui.Paint()..color = const Color(0xFF283447),
  );
  c.drawCircle(
    const Offset(230, 75),
    30,
    ui.Paint()..color = const Color(0xFF69B0AC),
  );
  c.drawRect(
    const Rect.fromLTWH(162, 140, 136, 56),
    ui.Paint()..color = const Color(0xFFDC9FB4),
  );
  final img = await rec.endRecording().toImage(320, 220);
  final bytes = (await img.toByteData(format: ui.ImageByteFormat.png))!.buffer
      .asUint8List();
  img.dispose();
  final file = File('${dir.path}/$name');
  await file.writeAsBytes(bytes);
  return file.path;
}

Future<String> _writeSheetPng(Directory dir, String name) async {
  final rec = ui.PictureRecorder();
  final c = ui.Canvas(rec, const Rect.fromLTWH(0, 0, 480, 270));
  c.drawRect(
    const Rect.fromLTWH(0, 0, 480, 270),
    ui.Paint()..color = const Color(0xFF0E0F12),
  );
  const cells = [
    (Rect.fromLTWH(6, 6, 231, 126), Color(0xFFF4F0E6), Color(0xFF4285F4)),
    (Rect.fromLTWH(243, 6, 231, 126), Color(0xFFF4F0E6), Color(0xFF69B0AC)),
    (Rect.fromLTWH(6, 138, 231, 126), Color(0xFFF4F0E6), Color(0xFFE8B64A)),
    (Rect.fromLTWH(243, 138, 231, 126), Color(0xFF1A1D24), Color(0xFFC6E854)),
  ];
  for (final (i, cell) in cells.indexed) {
    final (r, bg, fg) = cell;
    c.drawRect(r, ui.Paint()..color = bg);
    c.drawRect(
      Rect.fromLTWH(r.left + 18, r.top + 28, 72, 20),
      ui.Paint()..color = const Color(0xFF222733),
    );
    c.drawRect(
      Rect.fromLTWH(r.left + 18, r.top + 76, 64, 30),
      ui.Paint()..color = const Color(0xFFDC9FB4),
    );
    c.drawCircle(
      Offset(r.left + 150 + i * 8, r.top + 64),
      26,
      ui.Paint()..color = fg,
    );
    c.drawRect(
      Rect.fromLTWH(r.left + 6, r.top + 6, 48, 16),
      ui.Paint()..color = const Color(0xCC000000),
    );
  }
  final img = await rec.endRecording().toImage(480, 270);
  final bytes = (await img.toByteData(format: ui.ImageByteFormat.png))!.buffer
      .asUint8List();
  img.dispose();
  final file = File('${dir.path}/$name');
  await file.writeAsBytes(bytes);
  return file.path;
}

void main() {
  if (skipUnlessEveryTest()) return;

  testWidgets(
    'agent pane — modern visual conversation, tool sheet, live view, and attachment tray',
    (tester) async {
      late Directory tmp;
      late String refPath;
      late String sheetPath;
      late String stagePath;
      await tester.runAsync(() async {
        tmp = await Directory.systemTemp.createTemp('motolii_agent_golden_');
        refPath = await _writePosterPng(tmp, 'endfield_ref.png');
        sheetPath = await _writeSheetPng(tmp, 'apply_strip_2x2.png');
        stagePath = await _writePosterPng(tmp, 'stage_snapshot.png');
        // Decode FileImages in the real async zone BEFORE pumpWidget so Flutter's
        // imageCache already holds the decoded frames when AgentPane mounts.
        for (final p in [refPath, sheetPath, stagePath]) {
          final stream = FileImage(File(p)).resolve(ImageConfiguration.empty);
          final done = Completer<void>();
          late ImageStreamListener listener;
          listener = ImageStreamListener(
            (_, _) {
              if (!done.isCompleted) done.complete();
              stream.removeListener(listener);
            },
            onError: (_, _) {
              if (!done.isCompleted) done.complete();
              stream.removeListener(listener);
            },
          );
          stream.addListener(listener);
          await done.future.timeout(const Duration(seconds: 5));
        }
      });
      addTearDown(() => tmp.deleteSync(recursive: true));

      const swatches = [
        0xFFF3EFE6,
        0xFF14181E,
        0xFFF5E633,
        0xFF69B0AC,
        0xFFDC9FB4,
      ];
      final session =
          AcpChatSession(
              'Cursor',
              const AcpAgentConfig(command: 'echo'),
              tmp.path,
            )
            ..starting = false
            ..supportsImage = true
            ..sendImages = false
            ..turnMode = AgentTurnMode.edit;
      addTearDown(session.dispose);

      session.entries.addAll([
        Entry(
          Said.you,
          'このリファレンスの色と質感だけ今の構図に移植して（元の星と矩形は残して）',
          const {},
          'Scene (4 layers) · 1.43s',
          null,
          [
            (
              path: refPath,
              base64: null,
              label: 'endfield_ref.png',
              badge: 'STYLE',
              swatches: swatches,
            ),
          ],
          stagePath,
        ),
        Entry(
          Said.thought,
          'Preserve existing 4 layers (text, pink rect, yellow rect, blue star) and transfer palette + industrial hairline details only.',
        ),
        Entry(
          Said.tool,
          '',
          const {
            'title': 'motolii: apply_ops',
            'status': 'completed',
            'locations': [
              {'path': 'programs/fx/_mcp/apply_strip_2x2.png'},
            ],
          },
          '',
          null,
          [
            (
              path: sheetPath,
              base64: null,
              label: '2×2 Contact Sheet + Onion (0.00–2.40s)',
              badge: '2×2 + ONION',
              swatches: const [],
            ),
          ],
        ),
        Entry(Said.agent, '元の4レイヤーの構図を保ったまま、パレットと細線ディテールを反映しました。'),
      ]);
      session.latestVisual = (
        path: sheetPath,
        base64: null,
        label: '2×2 Contact Sheet + Onion (0.00–2.40s)',
        badge: '2×2 + ONION',
        swatches: const [],
      );

      tester.view.physicalSize = const Size(380, 880);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Overlay(
            initialEntries: [
              OverlayEntry(
                builder: (_) => ColoredBox(
                  color: DarkGrey.g07,
                  child: SizedBox(
                    width: 380,
                    height: 880,
                    child: AgentPane(
                      previewSession: session,
                      previewAttachments: [refPath],
                      previewSwatches: {refPath: swatches},
                      previewModes: {refPath: ReferenceMode.style},
                      previewSituation: '荷電性のポリマー · 1.43s · 120 BPM',
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
      // Magpie breathes on a repeating Timer, so pump discrete frames instead of pumpAndSettle.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await expectLater(
        find.byType(AgentPane),
        matchesGoldenFile('goldens/agent_pane_modern.png'),
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );
}
