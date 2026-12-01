// Whether a document is open in the engine, and what the engine says of a layer. Panels ask here, not the engine.
import 'package:motolii/workspace/state/workspace_controller.dart';

export 'package:motolii/workspace/state/layers/layer_reads.dart' show layerWord;

bool documentOpen(WorkspaceController ws) => ws.inside != null;
