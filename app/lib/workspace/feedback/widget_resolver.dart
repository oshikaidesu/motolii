// Resolves any window coordinate into the exact Flutter widget chain, ValueKey,
// bounding box, and (in debug builds) Dart source file:line:column so an AI
// agent can jump straight to the responsible line with zero codebase hunting.
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'package:motolii/workspace/feedback/ux_telemetry.dart'
    show classifyWindowZone;

/// Resolved source location for a widget instance (debug builds only).
class SourceSite {
  const SourceSite({
    required this.widgetName,
    required this.file,
    required this.line,
    this.column,
  });

  final String widgetName;
  final String file;
  final int line;
  final int? column;

  String get shortLocation => '$file:$line';

  Map<String, Object?> toJson() => {
    'widget': widgetName,
    'file': file,
    'line': line,
    if (column != null) 'column': column,
  };
}

/// Complete hit-test resolution under a mark or pointer coordinate.
class ResolvedTarget {
  const ResolvedTarget({
    required this.point,
    required this.zone,
    required this.widgetName,
    this.keyLabel,
    this.bounds,
    this.chain = const [],
    this.sources = const [],
  });

  final Offset point;
  final String zone;
  final String widgetName;
  final String? keyLabel;
  final Rect? bounds;
  final List<String> chain;
  final List<SourceSite> sources;

  String get primarySource =>
      sources.isNotEmpty ? sources.first.shortLocation : '';

  String get compactSummary {
    final buf = StringBuffer(widgetName);
    if (keyLabel != null && keyLabel!.isNotEmpty) {
      buf.write(' ($keyLabel)');
    }
    if (bounds != null) {
      buf.write(' [${bounds!.width.round()}×${bounds!.height.round()}]');
    }
    if (primarySource.isNotEmpty) {
      buf.write(' · $primarySource');
    }
    return buf.toString();
  }

  Map<String, Object?> toJson() => {
    'x': point.dx.round(),
    'y': point.dy.round(),
    'zone': zone,
    'widget': widgetName,
    if (keyLabel != null) 'key': keyLabel,
    if (bounds != null)
      'bounds': {
        'x': bounds!.left.round(),
        'y': bounds!.top.round(),
        'w': bounds!.width.round(),
        'h': bounds!.height.round(),
      },
    'chain': chain,
    'sources': [for (final s in sources) s.toJson()],
  };
}

// Generic layout/gesture/docking-wrapper widgets skipped when surfacing Motolii targets.
const _frameworkWrappers = <String>{
  'Align',
  'AnimatedBuilder',
  'Builder',
  'Center',
  'ClipRect',
  'ClipRRect',
  'ColoredBox',
  'Column',
  'ConstrainedBox',
  'Container',
  'CustomPaint',
  'DecoratedBox',
  'DefaultTextStyle',
  'DragTarget',
  'ExcludeFocus',
  'Expanded',
  'Flexible',
  'Focus',
  'FocusScope',
  'GestureDetector',
  'IgnorePointer',
  'KeyedSubtree',
  'LayoutBuilder',
  'ListenableBuilder',
  'Listener',
  'MetaData',
  'MouseRegion',
  'NotificationListener',
  'Offstage',
  'Opacity',
  'Padding',
  'Positioned',
  'RawGestureDetector',
  'RepaintBoundary',
  'RichText',
  'Row',
  'Semantics',
  'SizeChangedLayoutNotifier',
  'SizedBox',
  'Stack',
  'Transform',
  'ValueListenableBuilder',
};

bool _isTransparentDropOverlay(Widget w) {
  final name = _cleanWidgetType(w.runtimeType.toString());
  return name == 'MetaData' ||
      name == 'DragTarget' ||
      name == 'TabsDropAnchorWidget' ||
      name == 'DockingTabs' ||
      name == 'IgnorePointer';
}

/// Walks the live RenderObject subtree from [rootBox] to find the deepest
/// meaningful RenderBox containing [localPos], piercing transparent drag-drop
/// overlays (such as docking's TabsDropAnchorWidget > DragTarget > MetaData).
({Element element, RenderBox box})? _deepestHitAt(
  RenderBox rootBox,
  Offset localPos,
) {
  if (!kDebugMode) return null;
  ({Element element, RenderBox box, int depth, double area})? best;

  void visit(RenderObject node, int depth) {
    if (!node.attached) return;
    // Skip hidden tabs/panels (Offstage / invisible Opacity) so background shelves never hijack hits.
    if (node is RenderOffstage && node.offstage) return;
    if (node is RenderOpacity && node.opacity <= 0) return;
    if (node is RenderBox) {
      if (!node.hasSize) return;
      final bounds = _boundsIn(node, rootBox);
      if (bounds == null || !bounds.contains(localPos)) return;
      final el = _elementOf(node);
      if (el != null) {
        if (_isFeedbackInternal(el.widget)) return;
        if (!_isTransparentDropOverlay(el.widget)) {
          final area = bounds.width * bounds.height;
          final name = _cleanWidgetType(el.widget.runtimeType.toString());
          final meaningful =
              !_frameworkWrappers.contains(name) ||
              _formatKey(el.widget.key) != null;
          // Prefer deeper, smaller, meaningful Motolii boxes over broad container wrappers.
          final scoreDepth = depth + (meaningful ? 8 : 0);
          if (best == null ||
              scoreDepth > best!.depth ||
              (scoreDepth == best!.depth && area < best!.area)) {
            best = (element: el, box: node, depth: scoreDepth, area: area);
          }
        }
      }
    }
    node.visitChildren((child) => visit(child, depth + 1));
  }

  visit(rootBox, 0);
  if (best == null) return null;
  return (element: best!.element, box: best!.box);
}

/// Performs a live hit-test at [localPos] (in [rootBox]'s coordinate space, or
/// view-global coordinates when [rootBox] is null) and returns the nearest
/// meaningful widget, its bounds, parent chain, and debug source file:line.
ResolvedTarget resolveTargetAt(
  BuildContext context,
  Offset localPos,
  Size windowSize, {
  RenderBox? rootBox,
}) {
  final zone = classifyWindowZone(localPos, windowSize);
  // RenderObject.debugCreator is debug-only, so skip tree walks and hit-tests in release/profile builds.
  if (!kDebugMode) {
    return ResolvedTarget(point: localPos, zone: zone, widgetName: zone);
  }
  Element? leafElement;
  RenderBox? leafBox;

  try {
    if (rootBox != null && rootBox.attached && rootBox.hasSize) {
      final deep = _deepestHitAt(rootBox, localPos);
      if (deep != null) {
        leafElement = deep.element;
        leafBox = deep.box;
      }
    }
    if (leafElement == null) {
      final boxResult = BoxHitTestResult();
      final viewId = View.maybeOf(context)?.viewId;
      if (viewId != null) {
        RendererBinding.instance.hitTestInView(boxResult, localPos, viewId);
      }
      for (final entry in boxResult.path) {
        final target = entry.target;
        if (target is RenderBox && target.attached) {
          final el = _elementOf(target);
          if (el != null &&
              !_isFeedbackInternal(el.widget) &&
              !_isTransparentDropOverlay(el.widget)) {
            leafElement = el;
            leafBox = target;
            break;
          }
        }
      }
    }
  } catch (_) {
    // Hit-testing during layout transitions must never crash the app.
  }

  if (leafElement == null) {
    return ResolvedTarget(point: localPos, zone: zone, widgetName: zone);
  }

  final chain = <String>[];
  final sources = <SourceSite>[];
  final seenFiles = <String>{};
  String? bestName;
  String? bestKey;
  Rect? bestBounds = _boundsIn(leafBox, rootBox);

  Element? cursor = leafElement;
  for (var depth = 0; cursor != null && depth < 96; depth++) {
    final w = cursor.widget;
    if (_isFeedbackInternal(w)) {
      cursor = _parentOf(cursor);
      continue;
    }
    final name = _cleanWidgetType(w.runtimeType.toString());
    final keyStr = _formatKey(w.key);
    final site = kDebugMode ? _sourceSiteOf(cursor, name) : null;
    final isProjectWidget = site != null;
    final isPrivateFramework = name.startsWith('_') && !isProjectWidget;
    final isMeaningful =
        isProjectWidget ||
        (!isPrivateFramework && !_frameworkWrappers.contains(name)) ||
        keyStr != null;

    if (bestKey == null && keyStr != null && !isPrivateFramework) {
      bestKey = keyStr;
      final ro = cursor.renderObject;
      if (ro is RenderBox && ro.attached && ro.hasSize) {
        bestBounds = _boundsIn(ro, rootBox) ?? bestBounds;
      }
    }
    // Prefer the nearest project-owned widget over Flutter SDK internals (e.g. _Editable -> TextNotebook).
    if ((bestName == null &&
            !isPrivateFramework &&
            !_frameworkWrappers.contains(name)) ||
        (isProjectWidget &&
            sources.isEmpty &&
            !_frameworkWrappers.contains(name))) {
      bestName = name;
      final ro = cursor.renderObject;
      if (ro is RenderBox && ro.attached && ro.hasSize) {
        bestBounds = _boundsIn(ro, rootBox) ?? bestBounds;
      }
    }

    if (isMeaningful && chain.length < 12) {
      final entry = keyStr != null ? '$name[$keyStr]' : name;
      if (chain.isEmpty || chain.last != entry) {
        chain.add(entry);
      }
    }

    if (site != null && sources.length < 4) {
      final dedupe = '${site.file}:${site.line}';
      if (seenFiles.add(dedupe)) {
        sources.add(site);
      }
    }

    if (name == 'Workspace' || name == 'HomeWindow') break;
    cursor = _parentOf(cursor);
  }

  return ResolvedTarget(
    point: localPos,
    zone: zone,
    widgetName:
        bestName ?? _cleanWidgetType(leafElement.widget.runtimeType.toString()),
    keyLabel: bestKey,
    bounds: bestBounds,
    chain: chain.reversed.toList(),
    sources: sources,
  );
}

bool _isFeedbackInternal(Widget w) {
  final t = w.runtimeType.toString();
  return t.startsWith('Feedback') || t.startsWith('_Feedback');
}

Element? _elementOf(RenderObject ro) {
  if (!kDebugMode) return null;
  final creator = ro.debugCreator;
  if (creator is DebugCreator) return creator.element;
  return null;
}

Element? _parentOf(Element el) {
  Element? parent;
  el.visitAncestorElements((ancestor) {
    parent = ancestor;
    return false;
  });
  return parent;
}

Rect? _boundsIn(RenderBox? box, RenderBox? ancestor) {
  if (box == null || !box.attached || !box.hasSize) return null;
  try {
    final topLeft = box.localToGlobal(Offset.zero, ancestor: ancestor);
    return topLeft & box.size;
  } catch (_) {
    return null;
  }
}

String _cleanWidgetType(String raw) {
  final idx = raw.indexOf('<');
  return idx > 0 ? raw.substring(0, idx) : raw;
}

String? _formatKey(Key? key) {
  if (key is ValueKey) {
    final v = '${key.value}';
    if (v.isEmpty || v.startsWith('Instance of')) return null;
    return v;
  }
  return null;
}

SourceSite? _sourceSiteOf(Element el, String widgetName) {
  if (!kDebugMode) return null;
  try {
    final service = WidgetInspectorService.instance;
    if (!service.isWidgetCreationTracked()) return null;
    final node = el.toDiagnosticsNode();
    final json = node.toJsonMap(
      InspectorSerializationDelegate(
        groupName: 'motolii_feedback',
        summaryTree: false,
        includeProperties: false,
        subtreeDepth: 0,
        addAdditionalPropertiesCallback: (_, _) => const {},
        service: service,
      ),
    );
    final loc = json['creationLocation'];
    if (loc is! Map) return null;
    final rawFile = loc['file']?.toString() ?? '';
    final line = (loc['line'] as num?)?.toInt();
    final col = (loc['column'] as num?)?.toInt();
    if (rawFile.isEmpty || line == null) return null;

    final normalized = _normalizeProjectPath(rawFile);
    if (normalized == null) return null;
    return SourceSite(
      widgetName: widgetName,
      file: normalized,
      line: line,
      column: col,
    );
  } catch (_) {
    return null;
  }
}

/// Keeps only project-owned source paths (dropping Flutter SDK internals) and
/// formats them cleanly as `app/lib/...`.
String? _normalizeProjectPath(String rawUri) {
  var path = rawUri;
  if (path.startsWith('file://')) {
    path = Uri.tryParse(path)?.toFilePath() ?? path.substring(7);
  }
  path = path.replaceAll('\\', '/');
  if (path.contains('/flutter/packages/') || path.contains('/.pub-cache/')) {
    return null;
  }
  final appLib = path.indexOf('/app/lib/');
  if (appLib >= 0) return path.substring(appLib + 1);
  final pkg = path.indexOf('package:motolii/');
  if (pkg >= 0) {
    return 'app/lib/${path.substring(pkg + 'package:motolii/'.length)}';
  }
  final libIdx = path.indexOf('/lib/');
  if (libIdx >= 0) return 'app${path.substring(libIdx)}';
  return null;
}
