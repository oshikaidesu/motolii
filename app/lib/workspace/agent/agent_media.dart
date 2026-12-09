// Modern visual media widgets for the ACP Agent pane: image thumbnail cards
// with extracted HEX color swatches, inline 16:9 agent/tool preview frames,
// and an overlay lightbox for inspecting images at full resolution.
import 'dart:convert' show base64Decode;

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/agent/agent_files.dart' show fileImageProvider;
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;

/// One visual item shown in the composer, user bubble, tool card, or live strip.
class AgentMediaItem {
  const AgentMediaItem({
    this.path,
    this.base64,
    this.label = '',
    this.badge = '',
    this.swatches = const [],
  });

  final String? path;
  final String? base64;
  final String label;
  final String badge;
  final List<int> swatches;

  bool get hasImage =>
      (path != null && path!.isNotEmpty) ||
      (base64 != null && base64!.isNotEmpty);

  String get displayName {
    if (label.isNotEmpty) return label;
    if (path != null && path!.isNotEmpty) return path!.split('/').last;
    return 'Image';
  }
}

const _maxDecodedBase64 = 64;
final _decodedBase64Cache = <String, MemoryImage>{};

/// Resolves an [ImageProvider] from either a local file path or base64 payload.
/// Reuses decoded [MemoryImage] instances so Flutter's ImageCache hits across streaming rebuilds.
ImageProvider? resolveAgentMediaProvider(AgentMediaItem item) {
  if (item.path case final p? when p.isNotEmpty) {
    if (fileImageProvider(p) case final img?) return img;
  }
  if (item.base64 case final b64? when b64.isNotEmpty) {
    final cached = _decodedBase64Cache.remove(b64);
    if (cached != null) {
      _decodedBase64Cache[b64] = cached;
      return cached;
    }
    try {
      final bytes = base64Decode(b64);
      final img = MemoryImage(bytes);
      _decodedBase64Cache[b64] = img;
      while (_decodedBase64Cache.length > _maxDecodedBase64) {
        _decodedBase64Cache.remove(_decodedBase64Cache.keys.first);
      }
      return img;
    } catch (_) {
      return null;
    }
  }
  return null;
}

/// Compact visual thumbnail card used in the composer attachment tray and user
/// message galleries. Shows the real image, extracted palette strip, and an
/// optional remove button.
class AgentAttachmentCard extends StatelessWidget {
  const AgentAttachmentCard({
    super.key,
    required this.item,
    this.width = 86,
    this.height = 66,
    this.onRemove,
    this.onOpen,
    this.onBadgeTap,
  });

  final AgentMediaItem item;
  final double width;
  final double height;
  final VoidCallback? onRemove;
  final VoidCallback? onOpen;
  final VoidCallback? onBadgeTap;

  @override
  Widget build(BuildContext context) {
    final provider = resolveAgentMediaProvider(item);
    final open = onOpen ?? () => showAgentImageLightbox(context, item);
    if (provider == null) {
      return _filePill();
    }
    return Pressable(
      onTap: open,
      cursor: SystemMouseCursors.click,
      builder: (context, hot) => Container(
        width: Shape.z(width),
        height: Shape.z(height),
        decoration: BoxDecoration(
          color: WindowTokens.card,
          borderRadius: Shape.round(WindowTokens.radius + 2),
          border: Border.all(
            color: hot ? WindowTokens.accentInk : WindowTokens.line,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Image(
              image: provider,
              fit: BoxFit.cover,
              filterQuality: FilterQuality.medium,
              errorBuilder: (_, _, _) => Center(
                child: Text(
                  item.displayName,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyles.micro(Grey.g56),
                ),
              ),
            ),
            // Subtle bottom scrim with extracted palette bar + filename.
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                padding: EdgeInsets.fromLTRB(
                  Shape.s(4),
                  Shape.s(3),
                  Shape.s(4),
                  Shape.s(3),
                ),
                color: Grey.g00.withValues(alpha: 0.72),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (item.swatches.isNotEmpty) ...[
                      Row(
                        children: [
                          for (final argb in item.swatches.take(5))
                            Expanded(
                              child: Container(
                                height: Shape.z(3),
                                margin: EdgeInsets.only(right: Shape.s(1)),
                                decoration: BoxDecoration(
                                  color: Color(argb),
                                  borderRadius: Shape.round(1.5),
                                ),
                              ),
                            ),
                        ],
                      ),
                      SizedBox(height: Shape.s(2)),
                    ],
                    Text(
                      item.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyles.micro(Grey.g95)
                          .copyWith(fontSize: TextStyles.px(8.5)),
                    ),
                  ],
                ),
              ),
            ),
            if (item.badge.isNotEmpty)
              Positioned(
                left: Shape.s(4),
                top: Shape.s(4),
                child: onBadgeTap != null
                    ? Pressable(
                        onTap: onBadgeTap,
                        cursor: SystemMouseCursors.click,
                        builder: (_, hot) =>
                            _badgePill(item.badge, highlighted: hot),
                      )
                    : _badgePill(item.badge),
              ),
            if (onRemove != null)
              Positioned(
                right: Shape.s(3),
                top: Shape.s(3),
                child: Pressable(
                  onTap: onRemove,
                  cursor: SystemMouseCursors.click,
                  builder: (_, closeHot) => Container(
                    width: Shape.z(16),
                    height: Shape.z(16),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: closeHot
                          ? Role.error
                          : Grey.g00.withValues(alpha: 0.76),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: Grey.g95.withValues(alpha: 0.25),
                        width: 0.7,
                      ),
                    ),
                    child: Text(
                      '×',
                      style: TextStyles.micro(Grey.g100)
                          .copyWith(fontSize: TextStyles.px(10), height: 1.0),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _filePill() => Container(
    padding: EdgeInsets.symmetric(horizontal: Shape.s(7), vertical: Shape.s(4)),
    decoration: BoxDecoration(
      color: WindowTokens.card,
      borderRadius: Shape.round(WindowTokens.radius),
      border: Border.all(color: WindowTokens.line),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          item.displayName,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyles.micro(Grey.g91),
        ),
        if (onRemove != null) ...[
          SizedBox(width: Shape.s(5)),
          Pressable(
            onTap: onRemove,
            builder: (_, h) =>
                Text('×', style: TextStyles.micro(h ? Grey.g95 : Grey.g56)),
          ),
        ],
      ],
    ),
  );
}

/// Inline preview card for images inside agent replies and tool cards (e.g.
/// 2x2 contact sheets, onion-skin trajectories, rendered stage stills, or
/// analyzed reference posters). Clickable to open full-size lightbox.
class AgentInlinePreview extends StatelessWidget {
  const AgentInlinePreview({
    super.key,
    required this.item,
    this.maxHeight = 200,
    this.onOpen,
  });

  final AgentMediaItem item;
  final double maxHeight;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final provider = resolveAgentMediaProvider(item);
    if (provider == null) return const SizedBox.shrink();
    final open = onOpen ?? () => showAgentImageLightbox(context, item);
    return Pressable(
      onTap: open,
      cursor: SystemMouseCursors.click,
      builder: (context, hot) => Container(
        decoration: BoxDecoration(
          color: WindowTokens.well,
          borderRadius: Shape.round(WindowTokens.radius + 2),
          border: Border.all(
            color: hot ? WindowTokens.accentInk : WindowTokens.line,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: Shape.z(108),
                maxHeight: Shape.z(maxHeight),
              ),
              child: ColoredBox(
                color: WindowTokens.ground,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    SizedBox(
                      width: double.infinity,
                      child: Image(
                        image: provider,
                        fit: BoxFit.contain,
                        filterQuality: FilterQuality.medium,
                        errorBuilder: (_, _, _) => const SizedBox.shrink(),
                      ),
                    ),
                    if (item.badge.isNotEmpty)
                      Positioned(
                        left: Shape.s(6),
                        top: Shape.s(6),
                        child: _badgePill(item.badge),
                      ),
                    if (hot)
                      Positioned(
                        right: Shape.s(6),
                        top: Shape.s(6),
                        child: _badgePill('EXPAND'),
                      ),
                  ],
                ),
              ),
            ),
            if (item.label.isNotEmpty || item.swatches.isNotEmpty)
              Container(
                padding: EdgeInsets.symmetric(
                  horizontal: Shape.s(7),
                  vertical: Shape.s(4),
                ),
                decoration: BoxDecoration(
                  color: WindowTokens.card,
                  border: Border(top: BorderSide(color: WindowTokens.line)),
                ),
                child: Row(
                  children: [
                    if (item.swatches.isNotEmpty) ...[
                      for (final argb in item.swatches.take(6))
                        Container(
                          width: Shape.z(9),
                          height: Shape.z(9),
                          margin: EdgeInsets.only(right: Shape.s(3)),
                          decoration: BoxDecoration(
                            color: Color(argb),
                            borderRadius: Shape.round(2),
                            border: Border.all(
                              color: Grey.g95.withValues(alpha: 0.25),
                              width: 0.6,
                            ),
                          ),
                        ),
                      SizedBox(width: Shape.s(4)),
                    ],
                    Expanded(
                      child: Text(
                        item.label.isNotEmpty ? item.label : item.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyles.micro(Grey.g63),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Small live-view thumbnail shown in the context strip above the composer so
/// the user always sees the exact stage / sheet the agent is currently looking at.
class AgentLiveViewThumb extends StatelessWidget {
  const AgentLiveViewThumb({super.key, required this.item});

  final AgentMediaItem item;

  @override
  Widget build(BuildContext context) {
    final provider = resolveAgentMediaProvider(item);
    if (provider == null) return const SizedBox.shrink();
    return Pressable(
      onTap: () => showAgentImageLightbox(context, item),
      cursor: SystemMouseCursors.click,
      builder: (context, hot) => Container(
        width: Shape.z(44),
        height: Shape.z(26),
        decoration: BoxDecoration(
          color: WindowTokens.well,
          borderRadius: Shape.round(WindowTokens.chipRadius),
          border: Border.all(
            color: hot ? WindowTokens.accentInk : WindowTokens.line,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Image(
          image: provider,
          fit: BoxFit.cover,
          filterQuality: FilterQuality.medium,
          errorBuilder: (_, _, _) => const SizedBox.shrink(),
        ),
      ),
    );
  }
}

/// Crisp vector chevron for collapsible thinking/tool cards (avoids font-missing glyphs).
class AgentChevron extends StatelessWidget {
  const AgentChevron({
    super.key,
    required this.expanded,
    required this.color,
    this.size = 10,
  });

  final bool expanded;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: Shape.z(size),
    height: Shape.z(size),
    child: CustomPaint(
      painter: _ChevronPainter(expanded: expanded, color: color),
    ),
  );
}

class _ChevronPainter extends CustomPainter {
  const _ChevronPainter({required this.expanded, required this.color});
  final bool expanded;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final path = Path();
    if (expanded) {
      path
        ..moveTo(size.width * 0.22, size.height * 0.35)
        ..lineTo(size.width * 0.5, size.height * 0.68)
        ..lineTo(size.width * 0.78, size.height * 0.35);
    } else {
      path
        ..moveTo(size.width * 0.35, size.height * 0.22)
        ..lineTo(size.width * 0.68, size.height * 0.5)
        ..lineTo(size.width * 0.35, size.height * 0.78);
    }
    canvas.drawPath(path, p);
  }

  @override
  bool shouldRepaint(covariant _ChevronPainter old) =>
      old.expanded != expanded || old.color != color;
}

Widget _badgePill(String label, {bool highlighted = false}) => Container(
  padding: EdgeInsets.symmetric(horizontal: Shape.s(5), vertical: Shape.s(1.5)),
  decoration: BoxDecoration(
    color: highlighted ? WindowTokens.accent : Grey.g00.withValues(alpha: 0.78),
    borderRadius: Shape.round(WindowTokens.chipRadius),
    border: Border.all(
      color: highlighted
          ? WindowTokens.accent
          : Grey.g95.withValues(alpha: 0.22),
      width: 0.7,
    ),
  ),
  child: Text(
    label,
    style: TextStyles.micro(highlighted ? WindowTokens.onAccent : Grey.g95)
        .copyWith(
          fontSize: TextStyles.px(8.5),
          fontWeight: FontWeight.w700,
          letterSpacing: 0.3,
        ),
  ),
);

/// Opens an overlay lightbox showing [item] at full window fit with palette
/// HEX readout and Escape / backdrop dismiss.
void showAgentImageLightbox(BuildContext context, AgentMediaItem item) {
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  final provider = resolveAgentMediaProvider(item);
  if (overlay == null || provider == null) return;
  late OverlayEntry entry;
  void close() {
    if (entry.mounted) entry.remove();
  }

  entry = OverlayEntry(
    builder: (ctx) => Focus(
      autofocus: true,
      onKeyEvent: (_, ev) {
        if (ev.logicalKey == LogicalKeyboardKey.escape) {
          close();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: GestureDetector(
        onTap: close,
        child: Container(
          color: Grey.g00.withValues(alpha: 0.84),
          alignment: Alignment.center,
          padding: EdgeInsets.all(Shape.s(28)),
          child: GestureDetector(
            onTap: () {},
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1120, maxHeight: 760),
              child: Container(
                decoration: BoxDecoration(
                  color: WindowTokens.body,
                  borderRadius: Shape.round(WindowTokens.radius * 2),
                  border: Border.all(color: WindowTokens.line),
                  boxShadow: WindowTokens.lift,
                ),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(
                      padding: EdgeInsets.symmetric(
                        horizontal: Shape.s(12),
                        vertical: Shape.s(8),
                      ),
                      decoration: BoxDecoration(
                        color: WindowTokens.card,
                        border: Border(
                          bottom: BorderSide(color: WindowTokens.line),
                        ),
                      ),
                      child: Row(
                        children: [
                          if (item.badge.isNotEmpty) ...[
                            _badgePill(item.badge),
                            SizedBox(width: Shape.s(8)),
                          ],
                          Expanded(
                            child: Text(
                              item.displayName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyles.name(Grey.g95),
                            ),
                          ),
                          if (item.swatches.isNotEmpty) ...[
                            for (final argb in item.swatches.take(6))
                              Padding(
                                padding: EdgeInsets.only(right: Shape.s(6)),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Container(
                                      width: Shape.z(10),
                                      height: Shape.z(10),
                                      decoration: BoxDecoration(
                                        color: Color(argb),
                                        borderRadius: Shape.round(2),
                                        border: Border.all(
                                          color: Grey.g95.withValues(
                                            alpha: 0.28,
                                          ),
                                          width: 0.6,
                                        ),
                                      ),
                                    ),
                                    SizedBox(width: Shape.s(3)),
                                    Text(
                                      '#${argb.toUnsigned(32).toRadixString(16).padLeft(8, '0').substring(2)}',
                                      style: TextStyles.micro(Grey.g76),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                          Pressable(
                            onTap: close,
                            cursor: SystemMouseCursors.click,
                            builder: (_, h) => Container(
                              padding: EdgeInsets.symmetric(
                                horizontal: Shape.s(7),
                                vertical: Shape.s(2),
                              ),
                              decoration: BoxDecoration(
                                color: h
                                    ? WindowTokens.raised
                                    : WindowTokens.well,
                                borderRadius: Shape.round(
                                  WindowTokens.chipRadius,
                                ),
                                border: Border.all(color: WindowTokens.line),
                              ),
                              child: Text(
                                'Close (Esc)',
                                style: TextStyles.micro(
                                  h ? Grey.g100 : Grey.g76,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Flexible(
                      child: Container(
                        color: WindowTokens.ground,
                        padding: EdgeInsets.all(Shape.s(12)),
                        child: InteractiveViewer(
                          minScale: 0.5,
                          maxScale: 4.0,
                          child: Image(
                            image: provider,
                            fit: BoxFit.contain,
                            filterQuality: FilterQuality.high,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  overlay.insert(entry);
}
