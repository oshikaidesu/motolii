#ifndef MOTOLII_DOCUMENT_EVALUATE_PLACE_H_
#define MOTOLII_DOCUMENT_EVALUATE_PLACE_H_
// Layer placement transforms, copy layout caches, and connecting lines.

#include <math/mat4.h>
#include <math/vec2.h>
#include <math/vec3.h>

#include <functional>
#include <map>
#include <string>
#include <tuple>
#include <unordered_map>
#include <utility>
#include <vector>

#include "base/math_util.h"
#include "community/absent_motion/absent_motion.h"
#include "shelf/fx_entry.h"
#include "stage/render/render_stage.h"

namespace motolii {

struct Doc;
struct DocScript;

struct DocOwnedScript {
  int owner = 0;
  DocScript* script = nullptr;
};

struct DocCopyContext {
  int copy = 0, n = 1;
  bool has_at = false;
  filament::math::double3 at{0.0};
};

struct DocPlaceCache {
  struct Scripted {
    double at = -1, own = -1, speed = 1.0;
    int made = -1;
    std::string from;
    std::vector<ScriptCopy> copies;
  };
  std::map<int, Scripted> scripted;
  std::unordered_map<int, std::vector<double>> talls;
  struct Placing {
    bool laid = false;
    std::vector<DocOwnedScript> scs;
    std::string from;
    double absentAt = -1e300;
    std::vector<AbsentEffect> absent;
    bool childrenReady = false;
    std::vector<int> children;
  };
  std::unordered_map<int, Placing> placing;
  bool evaluating = false;
  std::map<int, std::pair<filament::math::float2, float>> halves;
  struct Along {
    double at = -1.0, key = 0.0;
    const void* of = nullptr;
    std::vector<float> each;
  };
  std::map<int, Along> along;
  std::map<std::tuple<int, double, long long>, filament::math::double3> tracks;
};

inline filament::math::mat4 rot_deg(double deg, filament::math::double3 axis) {
  return filament::math::mat4::rotation(deg_to_rad(deg), axis);
}

inline filament::math::mat4 euler_zyx_deg(double rx, double ry, double rz) {
  return rot_deg(rz, {0, 0, 1}) * rot_deg(ry, {0, 1, 0}) *
         rot_deg(rx, {1, 0, 0});
}

filament::math::double3 doc_motion_path_offset(Doc& d, int layer, double at);
filament::math::double3 doc_position(Doc& d, int layer, double at);
double doc_stage_pixel(Doc& d, int layer, double at);
filament::math::double3 doc_anchor(Doc& d, int layer, double at,
                                   filament::math::float2 half, float deep);
filament::math::mat4 doc_place(Doc& d, int layer, double now, int deeper = 0,
                               int copy = 0, bool member = false);
filament::math::mat4 doc_place_rest(Doc& d, int layer, double now, int copy);
std::vector<ScriptCopy> doc_copies_laid(Doc& d, int layer, int n, double said);
bool doc_group_array_copy(Doc& d, int child, double said, ScriptCopy* out);
std::vector<filament::math::mat4> doc_joins(Doc& d, int layer, double now);
// Destroys material instances with matte shapes so Filament releases their textures.
void doc_unshape(Stage& s,
                 const std::function<bool(const Stage::Renderable&)>& which);
std::vector<float> doc_sound_now(Doc& d, int layer, const std::string& file,
                                 const std::string& name, bool fft, int wide);

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_EVALUATE_PLACE_H_
