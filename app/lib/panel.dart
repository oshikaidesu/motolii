export 'bridge/engine_paths.dart'; // Where the engine, the shelves and the project to open are on disk
export 'bridge/motolii.dart'; // What a panel is made of, in one import. This line: the document, read and written (docs/app/BRIDGE.md)
export 'bridge/motolii_document.dart';
export 'bridge/motolii_moment.dart';
export 'bridge/motolii_questions.dart';
export 'bridge/motolii_shelves.dart';
export 'bridge/motolii_watch.dart';
export 'bridge/motolii_writes.dart';
export 'skin/hex_color.dart'; // colorOfHex: a colour as the project writes it, rrggbb or rrggbbaa
export 'skin/tokens.dart'; // the look: TextStyles (text), Grey, Role, Shape (sizes), Motion (motion). A panel writes no number of its own
export 'widgets/primitives/controls.dart'; // Pressable (the one press), IconPress, Badge, Chip and ChipLook, Segmented
export 'widgets/primitives/number_field.dart' show NumberField; // a number: scrubbed, typed, wheeled; it never limits what is typed
export 'widgets/gestures/text_gestures.dart'
    show TypedField; // a word typed, said once
export 'widgets/primitives/mini_slider.dart'
    show MiniSlider; // a slider of one or two handles
export 'widgets/painting/paint_helpers.dart'
    show glyph; // a picture drawn by a function
export 'widgets/painting/glyphs.dart'
    show
        Glyph,
        GlyphKind,
        Glyphs; // a mark by its name; a skin's SVG of that name wins
export 'widgets/gestures/two_finger_gestures.dart'; // a trackpad's two fingers and the wheel
export 'workspace/state/workspace_controller.dart'
    show WorkspaceController; // the window's state
export 'workspace/state/layer.dart'
    show Layer; // a layer as the window lists it
export 'workspace/state/workspace_scope.dart'
    show
        WorkspaceAspect,
        WorkspaceScope; // how a widget reaches the window's state
export 'widgets/primitives/panel_header.dart'
    show PanelHeader; // a panel's header
export 'skin/window_tokens.dart'
    show WindowTokens; // the window's sizes and colours
export 'workspace/state/window/pane.dart'
    show
        Pane,
        PaneStrip; // a tab: its name, its mark, its body, where it starts
export 'workspace/workspace.dart' show Workspace; // the window
export 'workspace/inspector_feed/panel.dart'
    show LayerCards; // a layer's cards as the engine declares them
export 'widgets/overlays/context_menu.dart'
    show ContextMenu, ContextMenuItem; // a right-click menu
export 'workspace/dock/common/shelf_tile.dart'
    show ShelfTile, ShelfGrid; // a tile and a grid of tiles
export 'storage/io/json_file.dart'
    show fileKeep, fileJson, fileList; // a small file the window keeps
