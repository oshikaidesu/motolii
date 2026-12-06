// Reads of the document as a whole, and of the engine's own clock and diagnostics. Panels ask here; the engine is held only by the state.
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/bridge/motolii_moment.dart';
import 'package:motolii/bridge/motolii_watch.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

/// Whether the window is connected to an engine. False for the sample document.
bool isConnected(WorkspaceController ws) => ws.inside != null;

/// The time of the frame the stage last drew, in seconds. Null when not connected.
double? documentNow(WorkspaceController ws) => ws.inside?.now;

/// Canvas points per stage unit at z = 0. Null when not connected.
double? documentPoint(WorkspaceController ws) => ws.inside?.point;

/// The project's frame rate in frames per second. Null when not connected.
int? documentRate(WorkspaceController ws) => ws.inside?.rate;

/// How long the project has been worked on, in whole seconds. Null when not connected.
int? documentEdited(WorkspaceController ws) => ws.inside?.edited;

/// Samples process CPU %, busiest-core CPU %, and system RAM % via Rust `sysinfo`. Null when not connected.
({int cpu, int peak, int ram})? systemLoadNow(WorkspaceController ws) =>
    ws.inside?.systemLoad();
