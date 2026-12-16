#ifndef MOTOLII_DOCUMENT_EVALUATE_EVALUATE_H_
#define MOTOLII_DOCUMENT_EVALUATE_EVALUATE_H_

// Document evaluation entry point, per-layer stage state, and rebuild dependency tracking.

#include <math/mat4.h>
#include <math/vec3.h>
#include <math/vec4.h>
#include <utils/Entity.h>

#include <cstddef>
#include <cstdint>
#include <map>
#include <memory>
#include <string>
#include <string_view>
#include <unordered_map>
#include <unordered_set>
#include <utility>
#include <vector>

#include "base/hash.h"
#include "stage/render/render_stage.h"

namespace filament {
class Camera;
class MaterialInstance;
class Scene;
class View;
}  // namespace filament

namespace motolii {

struct Canvas2D;
struct Doc;
struct Motion;
struct Solid;
class SplatEffect;
struct Video;

// Build dependencies auto-recorded by doc_number/doc_word. 詳細: docs/design/live_updates.md
struct DocBuildDeps {
  std::unordered_map<std::string, double> nums;
  std::unordered_map<std::string, std::string> words;
  std::unordered_map<int, std::unordered_set<std::string>> cross;

  bool touches(int selfLayer, int layer, const std::string& name) const {
    if (layer == selfLayer)
      return nums.count(name) != 0 || words.count(name) != 0;
    const auto it = cross.find(layer);
    return it != cross.end() && it->second.count(name) != 0;
  }
};

using DocUsedSet =
    std::unordered_set<std::string, TransparentStringHash, std::equal_to<>>;

struct DocBuildTrack {
  DocBuildDeps* deps = nullptr;
  DocUsedSet* used = nullptr;
  int layer = -1;
  int pause = 0;
};

inline void doc_note_used(DocBuildTrack& track, int layer, const char* name) {
  if (track.used && layer == track.layer && name && *name) {
    if (track.used->find(std::string_view(name)) == track.used->end())
      track.used->emplace(name);
  }
}

struct DocBuildTrackScope {
  DocBuildTrack& t;
  DocBuildDeps* prevDeps;
  DocUsedSet* prevUsed;
  int prevLayer;
  int prevPause;
  DocBuildTrackScope(DocBuildTrack& track, int layer, DocBuildDeps* deps,
                     DocUsedSet* used = nullptr)
      : t(track),
        prevDeps(track.deps),
        prevUsed(track.used),
        prevLayer(track.layer),
        prevPause(track.pause) {
    t.deps = deps;
    t.used = used;
    t.layer = layer;
    t.pause = 0;
  }
  ~DocBuildTrackScope() {
    t.deps = prevDeps;
    t.used = prevUsed;
    t.layer = prevLayer;
    t.pause = prevPause;
  }
};

struct DocBuildTrackPause {
  DocBuildTrack& t;
  explicit DocBuildTrackPause(DocBuildTrack& track) : t(track) { ++t.pause; }
  ~DocBuildTrackPause() { --t.pause; }
};

struct DocShownLayer {
  std::string of;
  DocBuildDeps deps;
  DocUsedSet used;
  bool eval_used = false;
  Video* video = nullptr;
  Canvas2D* drawn = nullptr;
  Solid* solid = nullptr;
  Mesh* shape = nullptr;
  bool in = true, clipped = false, camera = false, environment = false,
       grains = false;
  // True when crop is baked into geometry so evaluate_clipping skips scissor.
  bool cropPath = false;
  std::shared_ptr<SplatEffect> splatFx;
  std::string splatFxFile;
  filament::MaterialInstance* splatPlain = nullptr;
  bool splatDone = false;
  int run = -1, lies = -1;
  uint16_t blendStride = 128;
  bool wasSolid = false;
  bool sketch = false;
  int sketchFrame = -1;
  int sketchMade = -1;
  filament::math::float3 sketchEye{};
  std::map<int, float> sketchStrong;
  std::vector<SketchShape> sketchShapes;
  std::vector<Canvas2D*> sketchPics;
  std::vector<SketchPaint> sketchPaints;
  size_t sketchParts = 1;
  utils::Entity light;
  double units = 1.0;
  // 2 = 2D camera-locked, 25 = 2.5D billboard, 3 = 3D.
  int space = 3;
  std::string words;
  bool wordsMove = false;
  std::string styles;
  bool stylesMove = false;
  double cel = -2;
  bool celMove = false;
  filament::Scene* scene = nullptr;
  int channel = -1;
  filament::MaterialInstance* look = nullptr;
  std::string customMatFile;
  long long customMatStamp = -1;
  struct PointsFx* pointsFx = nullptr;
  struct Deep {
    uint32_t id;
    Canvas2D* sheet;
    filament::math::float4 box;
  };
  std::vector<Deep> deep;
  std::shared_ptr<Motion> motion;
};

struct DocOnStage {
  struct CutSlot {
    int matte = -1, from = 0;
    const Canvas2D* by = nullptr;
    filament::Texture* tex = nullptr;
    std::string how;
  };
  struct Cut {
    int matte = -1, from = 0;
    const Canvas2D* by = nullptr;
    filament::Texture* tex = nullptr;
    filament::MaterialInstance* look = nullptr;
    std::string how;
    std::vector<CutSlot> extra;
  };
  std::map<int, Cut> cuts;
  std::map<int, DocShownLayer> shown;
  std::map<int, std::pair<std::string, std::string>> drawingKept;
  // Cached video durations for fallback when a source file goes missing.
  std::map<int, float> file_seconds;
  double round = 8.0;
  // Per-layer blend-order stride (1..128) to fit Filament's 15-bit limit.
  uint16_t blendStride = 128;
};

struct DocCopyMaterials {
  std::map<uint32_t, filament::MaterialInstance*> looks, edges;
};

void doc_evaluate(Doc& d, double now);
void doc_register_eval_host();
bool doc_dawn_draw_single_layer(Stage& s, Canvas2D* drawn, Video* video,
                                const filament::math::mat4f& world,
                                const filament::Camera* cam,
                                filament::View* view, WGPUTexture target,
                                uint32_t w, uint32_t h);

// SQL IN-list of rebuild-triggering properties.
inline const char* const doc_making =
    "'kind','file','shape','path','blend','fx','fx_off','keyed','space','begin'"
    ",'duration','speed','text','text_styles','fill','fill_media','fill_rule'"
    ",'wide','points'"
    ",'inner','round','crop_left','crop_top','crop_right','crop_bottom','bloat'"
    ",'zigzag','offset','clip','stroke','stroke_align'"
    ",'strokes','align','copies','letter_"
    "spacing','line_spacing','italic','cap','join','heads','head_size','head_"
    "shape','head_start','dash','dash_gap','dash_offset','metallic','roughness'"
    ",'"
    "reflectance','clear_coat','clear_coat_roughness','sheen','anisotropy','shading','"
    "thickness','light_group','script','copy_fill','gradient','gradient_angle',"
    "'gradient_scale','gradient_spread','wrap','wrap_at','writing','metrics',"
    "'kinsoku','hanging','hyphens','auto_fit','text_locale','font_features',"
    "'font_palette','tab_stops','box_shape','avoid_shape','avoid_pad',"
    "'text_bg','text_bg_mode','text_bg_pad_x','text_bg_pad_y','text_bg_radius',"
    "'copy_on','text_clip','split','ior','"
    "dispersion','swim','dark','vivid','marker','mosh','mosh_with','mosh_at','"
    "group_apply','group_links'";

inline std::string doc_prop_base(const std::string& name) {
  const size_t colon = name.rfind(':');
  return colon == std::string::npos ? name : name.substr(colon + 1);
}

inline bool doc_is_making(const std::string& name) {
  const std::string base = doc_prop_base(name);
  return strstr(doc_making, ("'" + base + "'").c_str()) != nullptr;
}

bool doc_needs_match_for(Doc& d, int layer, const std::string& name);
void doc_attach_stage(Doc& d, Stage& s);
void doc_detach_stage(Doc& d);

struct EvaluatedLayer {
  int layer;
  DocShownLayer* shown;
  bool on, solid;
  double since;
  bool open;
};

struct Evaluation {
  Doc& d;
  Stage& s;
  const double now;
  std::vector<int> lie;
  std::vector<EvaluatedLayer> lies;
  // Contiguous flat (0) / solid (1) runs for depth sorting; -1 if undrawn.
  std::vector<int> runOf, sorts;
  int base = 0;
};

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_EVALUATE_EVALUATE_H_
