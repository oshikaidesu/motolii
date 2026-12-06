#ifndef MOTOLII_STAGE_CANVAS_PATH_OPERATIONS_H_
#define MOTOLII_STAGE_CANVAS_PATH_OPERATIONS_H_

// Path operations on 2D shapes, used by the canvas and by the document.
// The sk_* functions are defined in skia_path_operations.cpp, with Skia. The
// tvg_* functions are defined in thorvg_path_operators.cpp, with ThorVG's
// internal code. Each of those files is built apart because the headers of Skia
// and of ThorVG's internals declare names that clash with ours.
// A path is passed as the arrays of ThorVG's Shape: `cmds` with `cmdsCnt`
// commands and `pts`
// (`ptsCnt` points). Paths that come back are written to vectors that the
// function clears first.

#include <thorvg.h>

#include <array>
#include <cstdint>
#include <string>
#include <vector>

namespace motolii {

// Parses SVG path data into path commands and points. Returns false if the data
// cannot be parsed or is empty.
bool sk_svg(const char* data, std::vector<tvg::PathCommand>& cmds,
            std::vector<tvg::Point>& pts);

// Combines path A (ac, ap) with path B (bc, bp) into `cmds` and `pts`. `op` is
// an SkPathOp value: 0 is A minus B, 1 the intersection, 2 the union and 3 the
// exclusion. Pass `bSimplified = true` when B is already simplified. Returns
// false if the result is empty.
bool sk_op(int op, const tvg::PathCommand* ac, uint32_t acn,
           const tvg::Point* ap, uint32_t apn, const tvg::PathCommand* bc,
           uint32_t bcn, const tvg::Point* bp, uint32_t bpn,
           std::vector<tvg::PathCommand>& cmds, std::vector<tvg::Point>& pts,
           bool bSimplified = false);

// Pre-sampled contour pairs aligned for repeated morph evaluation without
// repeating contour measurement or O(N^2) shift search.
struct PreparedMorph {
  static constexpr int kSamples = 256;
  struct Contour {
    std::array<tvg::Point, kSamples> a{};
    std::array<tvg::Point, kSamples> b{};
    bool hasA = false;
    bool hasB = false;
    bool closed = false;
  };
  std::vector<Contour> contours;
  bool empty() const { return contours.empty(); }
};

PreparedMorph sk_morph_prepare(const tvg::PathCommand* ac, uint32_t acn,
                               const tvg::Point* ap, uint32_t apn,
                               const tvg::PathCommand* bc, uint32_t bcn,
                               const tvg::Point* bp, uint32_t bpn);

bool sk_morph_eval(const PreparedMorph& prep, float t,
                   std::vector<tvg::PathCommand>& cmds,
                   std::vector<tvg::Point>& pts);

// Morphs path A into path B by `t`, from 0 for A to 1 for B. Returns false if
// the result is empty.
bool sk_morph(const tvg::PathCommand* ac, uint32_t acn, const tvg::Point* ap,
              uint32_t apn, const tvg::PathCommand* bc, uint32_t bcn,
              const tvg::Point* bp, uint32_t bpn, float t,
              std::vector<tvg::PathCommand>& cmds,
              std::vector<tvg::Point>& pts);

// Roughens a path: it is cut into pieces about `apart` long and each end is
// moved by up to `far`. `seed` makes the result repeatable. Returns false if
// the result is empty.
bool sk_rough(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
              const tvg::Point* pts, uint32_t ptsCnt, float apart, float far,
              uint32_t seed, std::vector<tvg::PathCommand>& outCmds,
              std::vector<tvg::Point>& outPts);

// Replaces a path by `n` straight-line points per outline. Returns false if the
// result is empty.
bool sk_resample(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
                 const tvg::Point* pts, uint32_t ptsCnt, int n,
                 std::vector<tvg::PathCommand>& outCmds,
                 std::vector<tvg::Point>& outPts);

// Keeps the part of a path between the fractions `from` and `to` of its length,
// as a filled area. Returns false if the result is empty.
bool sk_trim(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
             const tvg::Point* pts, uint32_t ptsCnt, float from, float to,
             std::vector<tvg::PathCommand>& outCmds,
             std::vector<tvg::Point>& outPts);

// Replaces a path by squares of side `cell`. Returns false if the path or
// `cell` is empty.
bool sk_voxel(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
              const tvg::Point* pts, uint32_t ptsCnt, float cell,
              std::vector<tvg::PathCommand>& outCmds,
              std::vector<tvg::Point>& outPts);

// Finds the two ends of each open outline after trimming to the fractions
// `from` and `to`. Writes 8 numbers per outline to `out` (end and start, each
// as x, y, dx, dy) and returns how many outlines were written.
int sk_ends(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
            const tvg::Point* pts, uint32_t ptsCnt, float from, float to,
            std::vector<float>& out);

// Finds `n` places along a path, evenly spaced by length and shifted by the
// fraction `from`. Writes x, y and the direction in radians per place to `out`
// and returns the number of places.
int sk_along(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
             const tvg::Point* pts, uint32_t ptsCnt, int n, float from,
             std::vector<float>& out);

// Returns whether the point x, y lies inside the path. If `far` is not null, it
// receives the distance from the point to the outline.
bool sk_inside(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
               const tvg::Point* pts, uint32_t ptsCnt, float x, float y,
               float* far);

// Batch containment test: builds the SkPath once and writes 1/0 into `out` for
// each `(xy[2*i], xy[2*i+1])` point.
void sk_inside_batch(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
                     const tvg::Point* pts, uint32_t ptsCnt,
                     const std::vector<float>& xy, std::vector<uint8_t>& out);

// Converts a filled path to its stroke outline at center alignment (align 0),
// clips it to the fill interior (align -1, inside) or the fill exterior
// (align 1, outside). `cap` and `join` are ThorVG's StrokeCap/StrokeJoin
// values (-1 uses butt/miter). Returns false if the result is empty.
bool sk_stroke_align(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
                     const tvg::Point* pts, uint32_t ptsCnt, float width,
                     int cap, int join, int align,
                     std::vector<tvg::PathCommand>& outCmds,
                     std::vector<tvg::Point>& outPts);

// Builds a simplified, winding-normalized filled outline of the stroked path
// (center-aligned) for watertight non-overlapping 3D extrusion with fill.
bool sk_stroke_outline(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
                       const tvg::Point* pts, uint32_t ptsCnt, float width,
                       int cap, int join,
                       std::vector<tvg::PathCommand>& outCmds,
                       std::vector<tvg::Point>& outPts);

// Smooths a path's outline by sampling and iteratively relaxing vertices
// (Chaikin/Laplacian blend controlled by `amount` in 0..1). Returns false if
// the result is empty.
bool sk_smooth(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
               const tvg::Point* pts, uint32_t ptsCnt, float amount,
               std::vector<tvg::PathCommand>& outCmds,
               std::vector<tvg::Point>& outPts);

// The sk_svg_* functions read and edit SVG path data like a pen tool.
// Writes the path's anchor points to `xy` as x, y pairs and returns how many
// there are.
int sk_svg_anchors(const char* data, std::vector<float>& xy);

// Returns how the path ends, using Skia's verbs: 0 not read or empty, 1 a move
// alone, 2 a line, 3 a curve, 4 closed. Writes the first point to `fx`, `fy`
// and the number of stretches to `stretches`.
int sk_svg_ends(const char* data, float& fx, float& fy, int& stretches);

// Moves the nth anchor by dx, dy, together with its handles, and writes the new
// path data to `out`. When `falloff > 0`, neighboring anchors and handles within
// `falloff * diagonal` follow with a smooth cosine joint falloff. Returns false
// if `nth` is out of range.
bool sk_svg_move(const char* data, int nth, float dx, float dy,
                 std::string& out, float falloff = 0.f);

// Writes the curves' handles to `xy` as x, y pairs and returns how many there
// are. If `of` is given, it receives the anchor each handle belongs to.
int sk_svg_handles(const char* data, std::vector<float>& xy,
                   std::vector<float>* of = nullptr);

// Moves the nth handle by dx, dy and writes the new path data to `out`. Returns
// false if `nth` is out of range.
bool sk_svg_move_handle(const char* data, int nth, float dx, float dy,
                        std::string& out);

// Edits the path at x, y. A point within `reach` is removed, and a point on the
// outline gets a new point put there. Writes the new path data to `out`.
// Returns 1 if a point was removed, 2 if one was put and 0 if nothing changed.
int sk_svg_edit(const char* data, float x, float y, float reach,
                std::string& out);

// One step in an ordered path-operator stack (may repeat any operator).
// kind: 0 round, 1 bloat, 2 zigzag (a=size, b=ridges, c=smooth), 3 offset,
//       4 rough (a=far, b=apart), 5 resample (a=count), 6 voxel (a=cell),
//       7 smooth (a=amount 0..1).
struct PathOpStep {
  int kind = 0;
  float a = 0.f, b = 0.f, c = 0.f;
  bool operator==(const PathOpStep& o) const {
    return kind == o.kind && a == o.a && b == o.b && c == o.c;
  }
};

// Applies a single ThorVG path operator (kind 0..3: round, bloat, zigzag,
// offset) in raw canvas units to (cmds, pts) and writes the result to
// (outCmds, outPts).
bool tvg_bend_one(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
                  const tvg::Point* pts, uint32_t ptsCnt, int kind, float a,
                  float b, float c, std::vector<tvg::PathCommand>& outCmds,
                  std::vector<tvg::Point>& outPts);

// Finalizes a path onto `shape`, optionally subdividing pieces to `fine`.
void tvg_finalize_path(tvg::Shape* shape, const tvg::PathCommand* cmds,
                       uint32_t cmdsCnt, const tvg::Point* pts, uint32_t ptsCnt,
                       float fine);

// Applies an ordered list of PathOpSteps (both ThorVG and Skia operators) in
// sequence to (pathBy, pathAt), writing the result into `outShape`. Returns
// true when the final step was a voxelization (pure squares).
bool apply_path_steps(tvg::Shape* outShape,
                      std::vector<tvg::PathCommand> pathBy,
                      std::vector<tvg::Point> pathAt,
                      const std::vector<PathOpStep>& steps, float side,
                      float high, float fine);

// Evaluated vector path deformation state for a layer at one point in time.
// Shared across rendering (`evaluate_layers`), Jolt physics (`bodies`), and
// script path queries (`script_reads`) so all three see identical geometry.
struct PathDeform {
  float round = 0.f, bloat = 0.f, zigzag = 0.f, ridges = 5.f, smooth = 0.f,
        offset = 0.f;
  std::vector<PathOpStep> steps;

  std::array<float, 12> bent_array() const {
    return {round, bloat, zigzag, ridges, smooth, offset,
            0.f,   0.f,   0.f,    0.f,    0.f,    0.f};
  }
  bool is_identity() const {
    return round == 0.f && bloat == 0.f && zigzag == 0.f && offset == 0.f &&
           steps.empty();
  }
  bool matches(const std::array<float, 12>& bent,
               const std::vector<PathOpStep>& bentSteps) const {
    if (steps != bentSteps) return false;
    const bool bentIdentity = bent[0] == 0.f && bent[1] == 0.f &&
                              bent[2] == 0.f && bent[5] == 0.f &&
                              bentSteps.empty();
    if (is_identity() && bentIdentity) return true;
    if (round != bent[0] || bloat != bent[1] || zigzag != bent[2] ||
        offset != bent[5])
      return false;
    if (zigzag != 0.f && (ridges != bent[3] || smooth != bent[4])) return false;
    return true;
  }
};

// Applies After Effects' path operators with ThorVG and replaces the contents
// of `shape` with the result. `round` rounds the corners, as a fraction of the
// shorter side. `bloat` pinches in or bloats out, from -1 to 1. `zigzag` has a
// height, as a fraction of the layer height, and `ridges` per side, smooth or
// sharp. `offset` moves the outline out or in, as a fraction of the height.
// `fine` is the longest piece allowed; a negative value cuts only curves.
void tvg_bend(tvg::Shape* shape, const tvg::PathCommand* cmds, uint32_t cmdsCnt,
              const tvg::Point* pts, uint32_t ptsCnt, float round, float bloat,
              float zigzag, int ridges, bool smooth, float offset, float fine);

// Converts the outline of a path into triangles with the stroker of ThorVG's
// WebGPU engine. `width` is the stroke width, `cap` and `join` are ThorVG's
// StrokeCap and StrokeJoin values, `dash` the length of each dash and gap (0
// for none) starting at `dashFrom`, and `from` and `to` select the part of the
// length to stroke. Writes vertex positions to `xy` as x, y pairs and triangle
// indices to `idx`.
void tvg_edge(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
              const tvg::Point* pts, uint32_t ptsCnt, float width, int cap,
              int join, float dash, float dashFrom, float from, float to,
              std::vector<float>& xy, std::vector<uint32_t>& idx);

// Rasterizes a CSS/Canvas conic gradient (`g[1..6]` affine matrix, `g[7..]`
// five-number stops: offset, r, g, b, a in 0..255) into a `w x h` RGBA8888
// buffer covering canvas bounds `(bx, by, bw, bh)` via Skia SweepGradient.
bool sk_sweep_gradient(int w, int h, float bx, float by, float bw, float bh,
                       const double* g, size_t many, uint8_t* outRgba);

}  // namespace motolii

#endif  // MOTOLII_STAGE_CANVAS_PATH_OPERATIONS_H_
