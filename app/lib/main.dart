// App entry point. Opens the project named by the MOTOLII_DOC environment variable, or the last one opened.
// See bridge/engine_paths.dart.
import 'dart:async';
import 'dart:developer' show log;

import 'package:flutter/foundation.dart'
    show FlutterError, PlatformDispatcher, kDebugMode;
import 'package:flutter/widgets.dart';
import 'package:marionette_flutter/marionette_flutter.dart';

import 'package:motolii/bridge/engine_paths.dart';
import 'package:motolii/bridge/worker_status.dart';
import 'package:motolii/skin/theme.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/storage/io/disk.dart' show readBytesAsync;
import 'package:motolii/storage/io/window_shade.dart';
import 'package:motolii/storage/media/guide_translator.dart'
    show GuideTranslator;
import 'package:motolii/storage/media/script_files.dart'
    show relativeImageProvider;
import 'package:motolii/storage/project/window_settings.dart' show WindowFile;
import 'package:motolii/widgets/custom_ui/panel_style.dart'
    show bindRelativePanelImageLoader;
import 'package:motolii/widgets/overlays/action_hints.dart'
    show ActionHintsController;
import 'package:motolii/widgets/painting/font_files.dart'
    show bindFontFileReader;
import 'package:motolii/workspace/workspace.dart';

void main() {
  final marionetteLogs = kDebugMode ? PrintLogCollector() : null;
  void recordLog(String source, String message, [StackTrace? stack]) {
    marionetteLogs?.addLog(
      stack == null ? '[$source] $message' : '[$source] $message\n$stack',
    );
  }

  // Catch widget-tree errors (layout, build, paint).
  // presentError keeps the default formatted console dump; log() also sends to DevTools.
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    final message = details.exceptionAsString();
    recordLog('flutter', message, details.stack);
    log(
      message,
      name: 'flutter',
      error: details.exception,
      stackTrace: details.stack,
    );
  };
  // Catch platform-channel and async errors the zone does not reach.
  PlatformDispatcher.instance.onError = (error, stack) {
    recordLog('platform', '$error', stack);
    log('$error', name: 'platform', error: error, stackTrace: stack);
    return false; // Let the platform also handle it (crash reporter etc.).
  };
  runZonedGuarded(
    () {
      if (kDebugMode) {
        MarionetteBinding.ensureInitialized(
          MarionetteConfiguration(logCollector: marionetteLogs),
        );
      } else {
        WidgetsFlutterBinding.ensureInitialized();
      }
      ColorTheme.bindSettings(get: WindowFile.get, set: WindowFile.set);
      ColorTheme.setSkinRoots(shelves: motoliiShelves, own: motoliiOwn);
      ActionHintsController.bindLanguage(
        resolve: GuideTranslator.targetLanguage,
        revision: WindowFile.languageRevision,
      );
      bindRelativePanelImageLoader(relativeImageProvider);
      bindFontFileReader(readBytesAsync);
      ExternalWorkers.syncSavedOverrides(
        (id) => WindowFile.get('WorkerPath_$id'),
      );
      // Size decoded image cache to hold ~150 concurrently animated 16-frame
      // 192px tiles without LRU eviction thrashing while browsing large shelves.
      PaintingBinding.instance.imageCache
        ..maximumSize = 2400
        ..maximumSizeBytes = 192 << 20;
      void pushShade() => syncWindowShade(Grey.light);
      Grey.shade.addListener(pushShade);
      ColorTheme.shadeSaid.addListener(pushShade);
      pushShade();
      runApp(
        WidgetsApp(
          color: DarkGrey.black,
          debugShowCheckedModeBanner: false,
          builder: (c, _) =>
              Workspace(document: motoliiDoc, skipHome: motoliiSkipHome),
        ),
      );
    },
    (error, stack) {
      recordLog('zone', '$error', stack);
      log('$error', name: 'zone', error: error, stackTrace: stack);
    },
    zoneSpecification: marionetteLogs == null
        ? null
        : ZoneSpecification(
            print: (self, parent, zone, line) {
              parent.print(zone, line);
              marionetteLogs.addLog(line);
            },
          ),
  );
}
