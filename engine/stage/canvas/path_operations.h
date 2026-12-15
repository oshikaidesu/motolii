#ifndef MOTOLII_STAGE_CANVAS_PATH_OPERATIONS_H_
#define MOTOLII_STAGE_CANVAS_PATH_OPERATIONS_H_

// 2D vector path operations split into Skia (sk_*) and ThorVG (tvg_*) TUs to avoid header clashes.

#include <thorvg.h>

#include <array>
#include <cstdint>
#include <string>
#include <vector>

namespace motolii {

bool sk_svg(const char* data, std::vector<tvg::PathCommand>& cmds,
            std::vector<tvg::Point>& pts);

// SkPathOp: 0 difference, 1 intersect, 2 union, 3 xor.
bool sk_op(int op, const tvg::PathCommand* ac, uint32_t acn,
           const tvg::Point* ap, uint32_t apn, const tvg::PathCommand* bc,
           uint32_t bcn, const tvg::Point* bp, uint32_t bpn,
           std::vector<tvg::PathCommand>& cmds, std::vector<tvg::Point>& pts,
           bool bSimplified = false);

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

bool sk_rough(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
              const tvg::Point* pts, uint32_t ptsCnt, float apart, float far,
              uint32_t seed, std::vector<tvg::PathCommand>& outCmds,
              std::vector<tvg::Point>& outPts);

bool sk_resample(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
                 const tvg::Point* pts, uint32_t ptsCnt, int n,
                 std::vector<tvg::PathCommand>& outCmds,
                 std::vector<tvg::Point>& outPts);

bool sk_trim(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
             const tvg::Point* pts, uint32_t ptsCnt, float from, float to,
             std::vector<tvg::PathCommand>& outCmds,
             std::vector<tvg::Point>& outPts);

bool sk_voxel(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
              const tvg::Point* pts, uint32_t ptsCnt, float cell,
              std::vector<tvg::PathCommand>& outCmds,
              std::vector<tvg::Point>& outPts);

// Writes 8 floats per open contour (end x,y,dx,dy; start x,y,dx,dy) and returns count.
int sk_ends(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
            const tvg::Point* pts, uint32_t ptsCnt, float from, float to,
            std::vector<float>& out);

// Writes n evenly spaced (x, y, angle_rad) triples along path and returns count.
int sk_along(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
             const tvg::Point* pts, uint32_t ptsCnt, int n, float from,
             std::vector<float>& out);
// Like sk_along, with optional per-item arc-length distances (`dists` in path units).
int sk_along_at(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
                const tvg::Point* pts, uint32_t ptsCnt, const float* dists,
                int n, float from, std::vector<float>& out,
                float* outTotal = nullptr, bool* outClosed = nullptr);

bool sk_inside(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
               const tvg::Point* pts, uint32_t ptsCnt, float x, float y,
               float* far);

void sk_inside_batch(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
                     const tvg::Point* pts, uint32_t ptsCnt,
                     const std::vector<float>& xy, std::vector<uint8_t>& out);

bool sk_stroke_outline(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
                       const tvg::Point* pts, uint32_t ptsCnt, float width,
                       int cap, int join,
                       std::vector<tvg::PathCommand>& outCmds,
                       std::vector<tvg::Point>& outPts, float dash = 0.f,
                       float gap = 0.f, float dashFrom = 0.f,
                       float trimFrom = 0.f, float trimTo = 1.f);

bool sk_smooth(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
               const tvg::Point* pts, uint32_t ptsCnt, float amount,
               std::vector<tvg::PathCommand>& outCmds,
               std::vector<tvg::Point>& outPts);

int sk_svg_anchors(const char* data, std::vector<float>& xy);

// Returns end verb: 0 empty, 1 move, 2 line, 3 curve, 4 closed.
int sk_svg_ends(const char* data, float& fx, float& fy, int& stretches);

bool sk_svg_move(const char* data, int nth, float dx, float dy,
                 std::string& out, float falloff = 0.f);

int sk_svg_handles(const char* data, std::vector<float>& xy,
                   std::vector<float>* of = nullptr);

bool sk_svg_move_handle(const char* data, int nth, float dx, float dy,
                        std::string& out);

// Returns 1 if point removed within reach, 2 if inserted on outline, 0 unchanged.
int sk_svg_edit(const char* data, float x, float y, float reach,
                std::string& out);

// kind: 0 round, 1 bloat, 2 zigzag (a=size,b=ridges,c=smooth), 3 offset,
//       4 rough (a=far,b=apart), 5 resample (a=count), 6 voxel (a=cell), 7 smooth (a=amount).
struct PathOpStep {
  int kind = 0;
  float a = 0.f, b = 0.f, c = 0.f;
  bool operator==(const PathOpStep& o) const {
    return kind == o.kind && a == o.a && b == o.b && c == o.c;
  }
};

bool tvg_bend_one(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
                  const tvg::Point* pts, uint32_t ptsCnt, int kind, float a,
                  float b, float c, std::vector<tvg::PathCommand>& outCmds,
                  std::vector<tvg::Point>& outPts);

void tvg_finalize_path(tvg::Shape* shape, const tvg::PathCommand* cmds,
                       uint32_t cmdsCnt, const tvg::Point* pts, uint32_t ptsCnt,
                       float fine);

// Returns true when the final step produced a voxelized path.
bool apply_path_steps(tvg::Shape* outShape,
                      std::vector<tvg::PathCommand> pathBy,
                      std::vector<tvg::Point> pathAt,
                      const std::vector<PathOpStep>& steps, float side,
                      float high, float fine);

// Shared across rendering, physics, and scripts so all see identical deformed geometry.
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

}  // namespace motolii

#endif  // MOTOLII_STAGE_CANVAS_PATH_OPERATIONS_H_
