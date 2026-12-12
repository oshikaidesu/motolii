#ifndef MOTOLII_DOCUMENT_EVALUATE_PLACE_H_
#define MOTOLII_DOCUMENT_EVALUATE_PLACE_H_
// place.h: computes where each layer, and each copy of a layer, is placed on
// the stage, and the lines that join copies.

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

#include "community/absent_motion/absent_motion.h"
#include "community/quickjs/script.h"
#include "stage/render/render_stage.h"

namespace motolii {

struct Doc;
struct DocScript;

// One expression script paired with the layer owning its parameters (the layer
// itself, or an `Each` group applying its fx per member).
struct DocOwnedScript {
  int owner = 0;
  DocScript* script = nullptr;
};

// The copy doc_place is placing now. What a behavior gives is for that copy.
struct DocCopyContext {
  // Which copy, out of n copies.
  int copy = 0, n = 1;
  // Where that copy lies on the stage once laid out, valid when has_at is
  // true. A behavior's falloff weighs it.
  bool has_at = false;
  filament::math::double3 at{0.0};
};

// What placing the layers has worked out and keeps: some of it for one time
// only, some until the project changes.
struct DocPlaceCache {
  // Copies laid out by a layer's script, per layer. from: the files that laid
  // them out, see doc_expressions_said.
  struct Scripted {
    double at = -1, own = -1, speed = 1.0;
    int made = -1;
    std::string from;
    std::vector<ScriptCopy> copies;
  };
  // Each layer's copies as its script placed them at one time. Worked out once
  // per frame.
  std::map<int, Scripted> scripted;
  // A layer's copy_tall as numbers.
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
  // What doc_place asks of a layer's effects, which is the same for each of its
  // copies. Asked once per layer while a time is being evaluated, as for talls.
  std::unordered_map<int, Placing> placing;
  // True while one time is being evaluated (doc_evaluate). placing is kept
  // only then.
  bool evaluating = false;
  // A layer's half size and depth (doc_half). Worked out once per time, because
  // all its copies ask for it.
  std::map<int, std::pair<filament::math::float2, float>> halves;
  // A layer's copies laid along another layer's outline: where, worked out once
  // per time.
  struct Along {
    double at = -1.0, key = 0.0;
    const void* of = nullptr;
    std::vector<float> each;
  };
  std::map<int, Along> along;
  // Where a layer was at a tick of a trail's own grid. Worked out once and
  // cleared at every change.
  std::map<std::tuple<int, double, long long>, filament::math::double3> tracks;
};

// Returns the layer's position at time `at`: the (x, y, z) properties as a
// vector, in the parent space the matrices above it work in.
filament::math::double3 doc_position(Doc& d, int layer, double at);

// Returns the size of one document pixel in stage units where `layer` stands
// at time `at`: how many stage units of height a project pixel takes, taking
// the layer's 3D depth (doc_point) into account. Falls back to the stage's
// own height when the composition is not yet sized. Used wherever stage units
// have to meet document pixels — in script copies, expressions, and the
// physics world's metre.
double doc_stage_pixel(Doc& d, int layer, double at);

// Returns the layer's anchor as a point in its own box: the (anchor_x,
// anchor_y, anchor_z) properties at time `at` multiplied by the box's half
// extents (half.x, half.y) and depth (`deep`), which doc_half supplies. This
// is the point about which the layer is placed, rotated and scaled.
filament::math::double3 doc_anchor(Doc& d, int layer, double at,
                                   filament::math::float2 half, float deep);

// Returns the matrix that places `layer` on the stage at time `now`. `deeper`
// is nonzero when the result is wanted before the layer's space (2D, 2.5D or
// 3D) is applied. With `member`, the matrix is for copy number `copy` of the
// layer's copies, shown with that copy's delay. The layer is moved, rotated
// about z, y and x, and scaled, all about its anchor. The anchor is a point of
// the layer's own box: 0 is its middle and 1 is its edge on that side. It is
// keyed as the older `anchor` property was.
filament::math::mat4 doc_place(Doc& d, int layer, double now, int deeper = 0,
                               int copy = 0, bool member = false);
// Returns the `n` copies of `layer` as its script and expressions lay them at
// time `said`, asked anew: nothing is kept, and a rigid body is where its
// expressions put it, not where it has fallen to (bodies.h asks this for
// every frame). Empty when the layer has no expressions, or is being laid.
std::vector<ScriptCopy> doc_copies_laid(Doc& d, int layer, int n, double said);
// Evaluates a parent group's expressions as an array over its direct child
// layers [0..n-1] and writes the child's copy transform/opacity into `out`.
// Returns false if `child` has no expression-bearing group parent.
bool doc_group_array_copy(Doc& d, int child, double said, ScriptCopy* out);
// Returns one matrix per line that joins copies of the layer named by "connect"
// to copies of the layer named by "connect_to", or to other copies of the same
// layer. Each line is stretched along the direction between the two copies and
// gets thinner the farther apart they are. Copies left over are not shown. The
// lines are the layer's own copies, placed like those of any layer and drawn
// with its own fill.
std::vector<filament::math::mat4> doc_joins(Doc& d, int layer, double now);
// Removes the matte shapes selected by `which` from every matte scene and
// destroys them together with their material instances. A material instance
// holds the texture it reads, and Filament will not release that texture while
// the instance exists.
void doc_unshape(Stage& s,
                 const std::function<bool(const Stage::Renderable&)>& which);
// Returns the values of an ISF audio input at the current time (see the sounds
// in screen_fx.h). The sound comes from the layer whose number the effect
// parameter `name` holds, set on the effect's card in the same way as an image
// input. It is read at that layer's own time in its video, counted from the
// layer's start, offset by where the clip begins and scaled by its speed, the
// same as motolii_loudness_over. The audio is decoded once, separately
// (sound_level.h). `fft` selects the spectrum instead of the waveform, and
// `wide` is the number of values wanted. Returns an empty vector, meaning
// silence, when no layer is named or its audio is not yet read.
std::vector<float> doc_sound_now(Doc& d, int layer, const std::string& file,
                                 const std::string& name, bool fft, int wide);

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_EVALUATE_PLACE_H_
