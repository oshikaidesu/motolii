#ifndef MOTOLII_CORE_DOCUMENT_H_
#define MOTOLII_CORE_DOCUMENT_H_
// In-memory project model (single runtime source of truth for reads,
// evaluation, DAG, and edits); SQLite persists projects and session history.

#include <array>
#include <cstdint>
#include <functional>
#include <map>
#include <optional>
#include <string>
#include <string_view>
#include <unordered_map>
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
  // Cached built-in Interp::Kind (1 = Linear) + 8 parameters and custom easing
  // text so hot-path readers stay O(1) without coupling motolii_core to
  // motolii_motion.
  uint8_t interpKind = 1;
  std::array<double, 8> interpParams{};
  std::string ownEasing;
};

struct Property {
  uint64_t version = 1;
  bool isWord = false;
  bool hasWord = false;
  bool hasNumeric = false;
  bool hasExplicitEasing = false;
  double number = 0.0;
  std::string word;
  std::vector<Keyframe> keyframes;
  std::string expression;
  std::string loop;

  bool is_keyed() const {
    return hasNumeric &&
           (keyframes.size() > 1 ||
            (!keyframes.empty() && keyframes.back().time != 0.0) ||
            hasExplicitEasing);
  }
  size_t key_count() const {
    if (!hasNumeric) return 0;
    return keyframes.empty() ? 1u : keyframes.size();
  }
  double key_time(size_t i) const {
    return keyframes.empty() ? 0.0 : keyframes[i].time;
  }
  double key_value(size_t i) const {
    return keyframes.empty() ? number : keyframes[i].value;
  }
};

inline bool is_keyed_track(const Property& p) { return p.is_keyed(); }

using PropertyMap = std::map<std::string, Property, std::less<>>;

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
  PropertyMap properties;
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

// In-memory project model and single runtime source of truth for reads,
// evaluation, DAG, and edits. In live Doc sessions, core_bridge mutates this
// first and flushes to SQLite (`Doc::file`) for file persistence and
// cross-session undo/history (`undo_step`/`history_step`); standalone
// CoreDocument also offers built-in transactions, undo/redo, and save/load.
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
  // Returns the live overlay layer if present, else the committed layer.
  const Layer* layer(int layerId) const;
  // Always returns the untouched committed layer (never polluted by live drags).
  const Layer* committed_layer(int layerId) const;
  const std::map<int, Layer>& layers() const { return layers_; }
  const std::vector<int>& layer_order() const { return order_; }

  // Non-destructive live drag/preview overlays: `layer()` and `eval_*()` read
  // overlays transparently, while `committed_layer()`, `layers()`,
  // `sync_layer()`, and `save_sqlite()` strictly operate on committed state.
  bool set_live_overlay(int explicitId, const std::string& kind,
                        const std::string& name, int parent, LayerSpace space,
                        bool postProcess, double start, double duration,
                        bool visible, const std::vector<EffectStep>& effects,
                        const PropertyMap& properties);
  bool clear_live_overlay(int layerId);
  void clear_all_live_overlays();
  bool has_live_overlay(int layerId) const;
  bool has_any_live_overlay() const { return !overlays_.empty(); }

  const std::unordered_map<std::string, std::string>& easings() const {
    return easings_;
  }
  const std::string* find_easing(std::string_view name) const;
  void set_easing(const std::string& name, const std::string& expression);
  void remove_easing(const std::string& name);
  void clear_easings();
  bool sync_easings(
      const std::unordered_map<std::string, std::string>& easings);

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

  // Direct single-source property mutations (no undo stack push; bumps
  // property/layer/document versions for reactive DAG invalidation).
  void ensure_layer_exists(int layerId, const std::string& kind = "shape");
  bool upsert_numeric_key(int layerId, const std::string& name, double time,
                          double value,
                          const std::string* explicitEasing = nullptr);
  bool set_property_word(int layerId, const std::string& name,
                         const std::string& value);
  bool erase_property(int layerId, const std::string& name);
  bool erase_keyframe_at(int layerId, const std::string& name, double time);

  std::string add_effect(int layerId, const std::string& file,
                         const std::string& explicitId = "");
  bool remove_effect(int layerId, const std::string& effectId);
  bool set_effect_enabled(int layerId, const std::string& effectId,
                          bool enabled);

  // Translates multiple layers atomically in document units.
  bool translate_layers(const std::vector<int>& layerIds, double dx, double dy,
                        double dz = 0.0, double time = 0.0);

  // Differential sync helpers: preserves versions of unchanged properties and
  // effects so the DAG skips them. Supports layer 0 (stage/composition props).
  bool sync_layer(int explicitId, const std::string& kind,
                  const std::string& name, int parent, LayerSpace space,
                  bool postProcess, double start, double duration, bool visible,
                  const std::vector<EffectStep>& effects,
                  const PropertyMap& properties);
  void sync_order_and_prune(const std::vector<int>& order,
                            const std::vector<int>* keepIds = nullptr);
  void set_layer_order(const std::vector<int>& order);
  bool erase_layer_entry(int layerId);

  double eval_number(int layerId, const std::string& name, double time,
                     double fallback = 0.0) const;
  std::string eval_word(int layerId, const std::string& name,
                        const std::string& fallback = "") const;
  uint64_t property_version(int layerId, const std::string& name) const;
  bool property_is_animated(int layerId, const std::string& name) const;

  // Standalone transaction API for headless/unit CoreDocument workflows.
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
    std::unordered_map<std::string, std::string> easings;
    int nextLayerId = 1;
    int nextEffectId = 1;
  };

  bool apply_layer_diff(Layer& dst, const Layer& prev, int explicitId,
                        const std::string& kind, const std::string& name,
                        int parent, LayerSpace space, bool postProcess,
                        double start, double duration, bool visible,
                        const std::vector<EffectStep>& effects,
                        const PropertyMap& properties, bool& structChanged);
  Snapshot capture() const;
  void restore_with_bumped_versions(const Snapshot& target);
  void touch_document();
  void touch_structure();
  void before_mutation();
  void after_auto_mutation();

  CompositionSettings settings_;
  std::vector<int> order_;
  std::map<int, Layer> layers_;
  std::map<int, Layer> overlays_;
  std::unordered_map<std::string, std::string> easings_;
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
