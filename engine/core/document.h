#ifndef MOTOLII_CORE_DOCUMENT_H_
#define MOTOLII_CORE_DOCUMENT_H_
// CoreDocument: fast in-memory composition model, live drag overlays, and
// DAG version tracking. SQLite (Doc::file + sqlite3session in document/undo.cpp)
// owns crash-safe autosave persistence, atomic transactions, and undo/redo.

#include <array>
#include <cstdint>
#include <functional>
#include <map>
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

// Transition mode between two keyframed or signal-morphed states.
enum class Transition : uint8_t {
  Auto = 0,
  Step = 1,
  Crossfade = 2,
  Morph = 3,
  Lag = 4,
  Scramble = 5,
  Quantum = 6,  // Conflict-driven spatiotemporal blue-noise binary collapse
  Ising = 7,    // Critical Ising / spinodal phase separation (fractal solid)
  Cell = 8,     // Voronoi fault-line winner-takes-all solid subtraction
  Ortho = 9,    // Orthogonal multiplication (structure/edge x chroma/tone)
  Lift = 10,    // Compiler Spatial Lifting: A's GPU field drives B's scalar params per-pixel
  Causal = 11,  // Non-commutative causal inversion: (A->B) vs (B->A) commutator phase split
};

struct Keyframe {
  double time = 0.0;
  double value = 0.0;
  std::string word;
  bool isWord = false;
  std::string easing;
  Transition transition = Transition::Auto;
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
    return (hasNumeric || hasWord) &&
           (keyframes.size() > 1 ||
            (!keyframes.empty() && keyframes.back().time != 0.0) ||
            hasExplicitEasing);
  }
  size_t key_count() const {
    if (!hasNumeric && !hasWord) return 0;
    return keyframes.empty() ? 1u : keyframes.size();
  }
  double key_time(size_t i) const {
    return keyframes.empty() ? 0.0 : keyframes[i].time;
  }
  double key_value(size_t i) const {
    return keyframes.empty() ? number : keyframes[i].value;
  }
  const std::string& key_word(size_t i) const {
    return keyframes.empty() ? word : keyframes[i].word;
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

// Fast in-memory composition model, non-destructive live drag overlays, and
// per-property/effect version tracking for the DAG. Persistence, atomic
// transactions, and cross-session undo/redo live in SQLite (`Doc::file` +
// `sqlite3session` in `document/undo.cpp`).
class CoreDocument {
 public:
  CoreDocument();

  CompositionSettings& settings() { return settings_; }
  const CompositionSettings& settings() const { return settings_; }

  uint64_t revision() const { return revision_; }
  uint64_t structure_version() const { return structureVersion_; }

  bool has_layer(int layerId) const;
  // Returns the live overlay layer if present, else the committed layer.
  const Layer* layer(int layerId) const;
  // Always returns the untouched committed layer (never polluted by live drags).
  const Layer* committed_layer(int layerId) const;
  const std::map<int, Layer>& layers() const { return layers_; }
  const std::vector<int>& layer_order() const { return order_; }

  // Non-destructive live drag/preview overlays: `layer()` and `eval_*()` read
  // overlays transparently, while `committed_layer()`, `layers()`, and
  // `sync_layer()` strictly operate on committed state.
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
  bool sync_easings(
      const std::unordered_map<std::string, std::string>& easings);

  // Direct in-place committed property mutations (zero whole-layer PropertyMap
  // deep copies) with per-property/layer/document version bumping.
  bool mutate_layer_property(
      int layerId, const std::string& key,
      const std::function<bool(PropertyMap&, const std::string&)>& mutate,
      const std::function<void(Layer&, uint64_t& versionClock,
                               bool& structChanged)>& onMeta = nullptr);
  std::vector<std::string> mutate_layer_properties(
      int layerId,
      const std::function<std::vector<std::string>(PropertyMap&)>& mutate);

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
  bool property_is_animated(int layerId, const std::string& name) const;

 private:
  bool apply_layer_diff(Layer& dst, const Layer& prev, int explicitId,
                        const std::string& kind, const std::string& name,
                        int parent, LayerSpace space, bool postProcess,
                        double start, double duration, bool visible,
                        const std::vector<EffectStep>& effects,
                        const PropertyMap& properties, bool& structChanged);
  void touch_document();
  void touch_structure();

  CompositionSettings settings_;
  std::vector<int> order_;
  std::map<int, Layer> layers_;
  std::map<int, Layer> overlays_;
  std::unordered_map<std::string, std::string> easings_;
  uint64_t revision_ = 1;
  uint64_t structureVersion_ = 1;
  uint64_t versionClock_ = 1;
};

}  // namespace motolii::core

#endif  // MOTOLII_CORE_DOCUMENT_H_
