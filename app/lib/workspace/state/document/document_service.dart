// Whether a document is open in the engine. Panels ask here, not the engine.
import 'package:motolii/workspace/state/workspace_controller.dart';

bool documentOpen(WorkspaceController ws) => ws.inside != null;
