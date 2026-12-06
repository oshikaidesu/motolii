// What the Fonts shelf asks the engine to do: set a text layer's font, clear composite class overrides, or add a text layer.
import 'package:motolii/inspector/text/text_ranges.dart' show styleClass;
import 'package:motolii/widgets/text_gestures.dart'
    show textClassPicked, wordsPicked;
import 'package:motolii/workspace/dock/fonts/composite_presets.dart';
import 'package:motolii/workspace/dock/fonts/font_file.dart';
import 'package:motolii/workspace/dock/fonts/fonts_controller.dart';
import 'package:motolii/workspace/shelf/shelf_context.dart';
import 'package:motolii/workspace/state/media/fonts_service.dart';

/// What the Fonts shelf asks the engine to do: set the font of a text layer (or a composite class slot),
/// clear composite overrides, and add a new text layer. The engine calls are in state (fonts_service.dart).
class FontCommands {
  /// [c] is the shelf as it is built now, and [fonts] what the shelf keeps between builds.
  FontCommands(this.c, this.fonts);

  /// The shelf's context: the project, the shelf's memory and a way to rebuild the shelf.
  final ShelfContext c;

  /// The fonts used lately and pending composite assignments are noted here.
  final FontsController fonts;

  void _report(String key, bool done, String why) =>
      c.set(() => done ? c.mem.trouble.remove(key) : c.mem.trouble[key] = why);

  /// Sets the font on the selected text layer, on its selected letters, or on the active composite class slot.
  /// When no text layer is selected: assigns the active pending composite class slot if one is picked,
  /// otherwise adds a new text layer in that font.
  void setFont(FontFile f) {
    final path = f.path;
    if (path == null || path.isEmpty) return;
    fonts.used(f.family);
    if (!selectedIsText(c.ws)) {
      final cls = textClassPicked.value;
      if (cls != null && cls.isNotEmpty) {
        fonts.setPendingClassFont(cls, path);
        c.set(() {});
        return;
      }
      addIn(path);
      return;
    }
    setFontOnSelection(
      c.ws,
      path,
      picked: wordsPicked.value,
      charClass: textClassPicked.value,
      told: (done, why) => _report(f.family, done, why),
    );
  }

  /// Removes the per-class font override for [charClass] so it inherits the Base font again.
  void clearClass(String charClass) {
    if (!selectedIsText(c.ws)) {
      fonts.clearPendingClassFont(charClass);
      c.set(() {});
      return;
    }
    clearFontClassOnSelection(
      c.ws,
      charClass,
      told: (done, why) => _report('composite', done, why),
    );
  }

  /// Removes all per-class font overrides on the selected text layer (or pending setup).
  void clearAllClasses(Iterable<String> classes) {
    if (!selectedIsText(c.ws)) {
      fonts.clearPendingClassFonts();
      c.set(() {});
      return;
    }
    clearAllFontClassesOnSelection(
      c.ws,
      classes,
      told: (done, why) => _report('composite', done, why),
    );
  }

  /// Applies a composite font preset (Base + all character classes) atomically in one undo step,
  /// or stages it as pending composite setup when no text layer is selected.
  void applyPreset(CompositeFontPreset preset) {
    if (!selectedIsText(c.ws)) {
      fonts.applyPendingPreset(preset.base, preset.classes);
      c.set(() {});
      return;
    }
    applyCompositePresetOnSelection(
      c.ws,
      basePath: preset.base,
      classFonts: preset.classes,
      allClasses: compositePresetSlotIds,
      told: (done, why) => _report('composite', done, why),
    );
  }

  /// Adds a text layer in the given font at the playhead, applying any pending composite rules, and selects it.
  void addIn(String font) {
    final effectiveBase = fonts.pendingBaseFont ?? font;
    var textStyles = '';
    for (final MapEntry(:key, :value) in fonts.pendingClassFonts.entries) {
      textStyles = styleClass(textStyles, key, 'font-family', "'$value'");
    }
    fonts.clearPendingClassFonts();
    addTextIn(
      c.ws,
      effectiveBase,
      (done, why) => _report('role', done, why),
      textStyles: textStyles,
    );
  }

  /// Sets the font file of the text layer [layer] to [face].
  void setFace(int layer, String face) => setLayerFace(c.ws, layer, face);
}
