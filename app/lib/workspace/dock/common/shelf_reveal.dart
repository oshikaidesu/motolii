// Keeps a selected shelf tile visible above the footer when a footer or related drawer opens.
import 'package:flutter/widgets.dart';

/// Smoothly scrolls the nearest [Scrollable] just enough to keep [context]
/// clear of a newly opened footer or expanded related-items drawer.
void revealSelectedTile(
  BuildContext context, {
  Duration duration = const Duration(milliseconds: 140),
  Curve curve = Curves.easeOutCubic,
}) {
  if (!context.mounted) return;
  if (Scrollable.maybeOf(context) == null) return;
  Scrollable.ensureVisible(
    context,
    alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
    duration: duration,
    curve: curve,
  );
}

/// Wraps a shelf tile so selecting it—or expanding a footer drawer while it is
/// selected—scrolls it clear of the bottom footer, matching Media's behavior.
class ShelfScrollReveal extends StatefulWidget {
  const ShelfScrollReveal({
    super.key,
    required this.selected,
    required this.footerOpen,
    this.revealVersion = 0,
    this.identity,
    required this.child,
  });

  /// Whether this tile is the shelf's selected item.
  final bool selected;

  /// Whether the shelf footer is currently mounted in the layout.
  final bool footerOpen;

  /// Incremented when the footer grows taller (e.g. expanding a `Similar` drawer)
  /// so an already-selected bottom tile scrolls clear of the expanded footer.
  final int revealVersion;

  /// Optional stable item id so recycled grid cells never mistake another item's
  /// pending reveal for their own.
  final Object? identity;

  final Widget child;

  @override
  State<ShelfScrollReveal> createState() => _ShelfScrollRevealState();
}

class _ShelfScrollRevealState extends State<ShelfScrollReveal> {
  bool _pendingReveal = false;
  bool _scheduled = false;

  void _scheduleReveal() {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted || !widget.selected || !widget.footerOpen) return;
      revealSelectedTile(context);
    });
  }

  @override
  void didUpdateWidget(ShelfScrollReveal old) {
    super.didUpdateWidget(old);
    if (old.identity != widget.identity) {
      _pendingReveal = false;
    }
    if (!widget.selected) {
      _pendingReveal = false;
      return;
    }
    final justSelected = !old.selected && widget.selected;
    final footerJustOpened = !old.footerOpen && widget.footerOpen;
    final drawerExpanded =
        old.revealVersion != widget.revealVersion && widget.footerOpen;

    if (justSelected) {
      if (widget.footerOpen) {
        _pendingReveal = false;
        _scheduleReveal();
      } else {
        // Wait for deferred footers (ShelfContext.foot) to open before scrolling.
        _pendingReveal = true;
      }
      return;
    }
    if ((_pendingReveal && widget.footerOpen) ||
        footerJustOpened ||
        drawerExpanded) {
      _pendingReveal = false;
      _scheduleReveal();
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
