#ifndef MOTOLII_CORE_DOCUMENT_H_
#define MOTOLII_CORE_DOCUMENT_H_
// In-memory single source of truth for a Motolii composition, with unified
// transactions (live drag, hover preview, undo/redo) and clean SQLite persistence.

#include <cstdint>
#include <map>
#include <optional>
#include <string>
#include <vector>

namespace motolii::core {

enum class LayerSpace : uint8_t {
  Screen2D = 0,
  World25D = 1,
  World3D = 2,
};

struct Keyframe {
  double time = 0.0;
  double value = 0.0;
  std::string easing;
};

struct Property {
  uint64_t version = 1;
  bool isWord = false;
  double number = 0.0;
  std::string word;
  std::vector<Keyframe> keyframes;
  std::string expression;
};

struct EffectStep {
  std::string id;
  std::string file;
  bool enabled = true;
  uint64_t version = 1;
};

struct Layer {
  int id = 0;
  int parent = 0;
  std::string kind = "shape";
  std::string name;
  LayerSpace space = LayerSpace::World25D;
  // Screen2D defaults to overlay (false); World25D/3D participate in camera post-FX.
  bool postProcess = true;
  double start = 0.0;
  double duration = -1.0;
  bool visible = true;
  uint64_t version = 1;
  std::map<std::string, Property> properties;
  std::vector<EffectStep> effects;
};

struct CompositionSettings {
  int width = 1920;
  int height = 1080;
  double frameRate = 60.0;
  double duration = 8.0;
  std::string background = "000000";
  uint64_t version = 1;
};

// Single-owner in-memory project document. All edits—normal edits, live drags,
// and hover previews—mutate this directly inside a transaction so UI and engine
// never drift across shadow copies.
class CoreDocument {
 public:
  CoreDocument();

  CompositionSettings& settings() { return settings_; }
  const CompositionSettings& settings() const { return settings_; }

  uint64_t revision() const { return revision_; }
  uint64_t structure_version() const { return structureVersion_; }

  int add_layer(const std::string& kind, const std::string& name = "",
                LayerSpace space = LayerSpace::World25D);
  bool remove_layer(int layerId);
  bool has_layer(int layerId) const;
  const Layer* layer(int layerId) const;
  const std::vector<int>& layer_order() const { return order_; }

  bool set_parent(int layerId, int parentId);
  bool set_space(int layerId, LayerSpace space);
  bool set_post_process(int layerId, bool enabled);
  bool set_timing(int layerId, double start, double duration);
  bool set_visible(int layerId, bool visible);

  bool set_number(int layerId, const std::string& name, double value);
  bool set_word(int layerId, const std::string& name, const std::string& value);
  bool set_keyframe(int layerId, const std::string& name, double time,
                    double value, const std::string& easing = "");
  bool remove_keyframe(int layerId, const std::string& name, double time);

  std::string add_effect(int layerId, const std::string& file,
                         const std::string& explicitId = "");
  bool remove_effect(int layerId, const std::string& effectId);
  bool set_effect_enabled(int layerId, const std::string& effectId,
                          bool enabled);

  // Translates multiple layers atomically in document units.
  bool translate_layers(const std::vector<int>& layerIds, double dx, double dy,
                        double dz = 0.0, double time = 0.0);

  // Differential sync helpers used when bridging from Doc into CoreDocument:
  // preserves versions of unchanged properties/effects so the DAG skips them.
  bool sync_layer(int explicitId, const std::string& kind,
                  const std::string& name, int parent, LayerSpace space,
                  bool postProcess, double start, double duration, bool visible,
                  const std::vector<EffectStep>& effects,
                  const std::map<std::string, Property>& properties);
  void sync_order_and_prune(const std::vector<int>& order);

  double eval_number(int layerId, const std::string& name, double time,
                     double fallback = 0.0) const;
  std::string eval_word(int layerId, const std::string& name,
                        const std::string& fallback = "") const;
  uint64_t property_version(int layerId, const std::string& name) const;
  bool property_is_animated(int layerId, const std::string& name) const;

  // Unified transaction API for normal edits, live drags, and hover previews.
  // Nested transactions flatten into the outermost transaction.
  void begin_transaction();
  bool commit_transaction();
  bool rollback_transaction();
  bool in_transaction() const { return txDepth_ > 0; }

  bool can_undo() const { return !undoStack_.empty(); }
  bool can_redo() const { return !redoStack_.empty(); }
  bool undo();
  bool redo();

  // Clean SQLite persistence (no legacy schema shims or custom SQLite functions).
  bool save_sqlite(const std::string& path, std::string* error = nullptr) const;
  bool load_sqlite(const std::string& path, std::string* error = nullptr);

 private:
  struct Snapshot {
    CompositionSettings settings;
    std::vector<int> order;
    std::map<int, Layer> layers;
    int nextLayerId = 1;
    int nextEffectId = 1;
  };

  Snapshot capture() const;
  void restore_with_bumped_versions(const Snapshot& target);
  void touch_document();
  void touch_structure();
  void before_mutation();
  void after_auto_mutation();

  CompositionSettings settings_;
  std::vector<int> order_;
  std::map<int, Layer> layers_;
  int nextLayerId_ = 1;
  int nextEffectId_ = 1;
  uint64_t revision_ = 1;
  uint64_t structureVersion_ = 1;
  uint64_t versionClock_ = 1;

  int txDepth_ = 0;
  bool txMutated_ = false;
  std::optional<Snapshot> txBefore_;
  std::vector<Snapshot> undoStack_;
  std::vector<Snapshot> redoStack_;
};

}  // namespace motolii::core

#endif  // MOTOLII_CORE_DOCUMENT_H_
