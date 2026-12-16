#ifndef MOTOLII_MEDIA_VIDEO_CV_H_
#define MOTOLII_MEDIA_VIDEO_CV_H_
// Exposes already-linked OpenCV 4.12 (imgproc + features2d) to Motolii scripts:
// 2D planar motion tracking, vector contour tracing, and optical flow grid.
#include <cstdint>
#include <string>
#include <utility>
#include <vector>

namespace motolii {

struct CvTrackResult {
  double dx = 0, dy = 0, scale = 1, rotation = 0, confidence = 0;
  int matches = 0;
};

struct CvContoursResult {
  // Each contour is a list of normalized (0..1) image-space points.
  std::vector<std::vector<std::pair<double, double>>> contours;
  std::string svgPath;
};

struct CvFlowGrid {
  int cols = 0, rows = 0;
  // Row-major [vx, vy] pairs in normalized image coordinates per frame.
  std::vector<std::pair<double, double>> vectors;
};

// Estimates 2D translation, scale, and rotation (degrees) from `rgbaRef` to
// `rgbaCur` (both w x h RGBA8). Returns normalized dx/dy in [-1, 1] of image
// dimensions.
CvTrackResult cv_track_frames(const uint8_t* rgbaRef, const uint8_t* rgbaCur,
                              int w, int h);

// Traces foreground/alpha contours from an RGBA8 image into normalized
// polygons and an SVG `d` path string (`threshold` in 0..1, `epsilon` in
// normalized image fraction, e.g. 0.005).
CvContoursResult cv_trace_contours(const uint8_t* rgba, int w, int h,
                                   double threshold = 0.5,
                                   double epsilon = 0.005);

// Computes a `cols x rows` motion vector grid between `rgbaPrev` and `rgbaCur`
// using OpenCV phase correlation per tile.
CvFlowGrid cv_motion_flow(const uint8_t* rgbaPrev, const uint8_t* rgbaCur,
                          int w, int h, int cols = 8, int rows = 6);

}  // namespace motolii

#endif  // MOTOLII_MEDIA_VIDEO_CV_H_
