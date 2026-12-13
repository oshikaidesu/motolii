#ifndef MOTOLII_COMMUNITY_ABSENT_MOTION_ABSENT_MOTION_H_
#define MOTOLII_COMMUNITY_ABSENT_MOTION_ABSENT_MOTION_H_

// AbsentMotion adapter for motion, repeat, text, line-end, drawing, and shutter effects (px, y-down, deg CW).
#include <cstdint>
#include <string>
#include <utility>
#include <vector>

namespace motolii {

struct AbsentEffect {
  std::string id;
  std::vector<std::pair<std::string, std::vector<float>>> params;
};

struct AbsentMoved {
  double x = 0, y = 0, z = 0, rotate = 0, scale_x = 1, scale_y = 1;
};

AbsentMoved absent_motion(const std::vector<AbsentEffect>& effects,
                          int64_t thing, double startMs, double endMs,
                          double nowMs);

float absent_opacity(const std::vector<AbsentEffect>& effects, int64_t thing,
                     double startMs, double endMs, double nowMs);

bool absent_text_on(const std::vector<AbsentEffect>& effects);

std::string absent_text(const std::vector<AbsentEffect>& effects, int64_t thing,
                        double startMs, double endMs, double nowMs, int fps,
                        std::string text);

// cap: 0 butt, 1 round, 2 square; join: 0 miter, 1 round, 2 bevel.
std::string absent_line_end(float x, float y, float dx, float dy, float r,
                            float width, int cap, int join, const char* style);

// strokes: ';'-delimited (tool 0=pen/1=brush/2=fill/3=eraser, width, x, y, pressure...).
// together=true unions pieces via SkPathOps (always forced when an eraser is present).
std::string absent_drawing(const std::string& strokes,
                           const std::vector<AbsentEffect>& effects,
                           int64_t thing, double startMs, double endMs,
                           double nowMs, bool together);

// Outputs shutter duration in seconds (`open`) and whether motion smears (`moves`).
bool absent_shutter(const std::vector<AbsentEffect>& effects, int64_t thing,
                    double startMs, double endMs, double nowMs, int fps,
                    double* open, bool* moves);

struct AbsentCopy {
  double x = 0, y = 0, rotate = 0, scale = 1, alpha = 1;
};

std::vector<AbsentCopy> absent_copies(const std::vector<AbsentEffect>& effects,
                                      int64_t thing, double startMs,
                                      double endMs, double nowMs, float wide,
                                      float high, float atX, float atY,
                                      float reach);

// Evaluates bounce, elastic, cyclic, random, step, or elasticStep easing (up to 8 params).
double absent_ease(const char* type, const double* p, int n, double u);

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_ABSENT_MOTION_ABSENT_MOTION_H_
