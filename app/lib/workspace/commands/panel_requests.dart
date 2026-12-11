// Requests one panel makes of another: the timeline's view, a rename, the render and size boxes, the shelf search.
// Each is a notifier the asked panel listens to, so no panel imports the panel it asks.
import 'package:flutter/foundation.dart' show ValueNotifier;

/// Instance-owned panel request channels attached to a [WorkspaceController].
class PanelRequests {
  /// A request to the timeline about its own view: zoom or loop. The timeline keeps that state itself.
  /// The string names the request and the int counts requests so that repeating one still notifies listeners.
  final timelineRequest = ValueNotifier<(String, int)>(('', 0));
  void requestTimeline(String what) =>
      timelineRequest.value = (what, timelineRequest.value.$2 + 1);

  /// Asks the selected layer's row to start renaming.
  final renameRequested = ValueNotifier<int>(0);

  /// The marker (locator) selected by a click on its flag, as its time and name.
  /// Cmd+R renames it and Delete removes it.
  final selectedMarker = ValueNotifier<(double, String)?>(null);

  /// Cmd+R and the Render button both open the export settings before a video is written.
  final renderRequested = ValueNotifier<int>(0);

  /// Set to true to open the size box once the window shows a new project.
  /// The chip resets it to false when it opens the box.
  final sizeBoxRequested = ValueNotifier<bool>(false);

  /// True while the Document Settings (`SizeChip`) modal is currently open,
  /// so an engine `refit()` reopen restores it instead of silently closing it.
  bool sizeBoxOpen = false;

  /// Bumped when another panel (the Inspector's Add Effect) asks for the search field to take focus.
  /// The search field on screen takes focus. If there is none yet, the next one to be built does.
  final dockSearchAsked = ValueNotifier<int>(0);

  /// Whether a request is still waiting for a search field to be built.
  bool dockSearchAwaited = false;

  /// Asks the shelf's search field to take focus and select its text.
  void askDockSearch() {
    dockSearchAwaited = true;
    dockSearchAsked.value++;
  }

  /// Clears session-scoped request state when switching or detaching projects.
  /// Set [keepPendingDialogs] when joining a newly created project whose size box was just requested.
  void reset({bool keepPendingDialogs = false}) {
    selectedMarker.value = null;
    dockSearchAwaited = false;
    if (!keepPendingDialogs) {
      sizeBoxRequested.value = false;
      sizeBoxOpen = false;
    }
  }

  void dispose() {
    timelineRequest.dispose();
    renameRequested.dispose();
    selectedMarker.dispose();
    renderRequested.dispose();
    sizeBoxRequested.dispose();
    dockSearchAsked.dispose();
  }
}
